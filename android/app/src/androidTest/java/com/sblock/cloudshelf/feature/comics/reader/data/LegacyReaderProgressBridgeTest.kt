package com.sblock.cloudshelf.feature.comics.reader.data

import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.sblock.cloudshelf.data.local.CloudShelfDatabase
import com.sblock.cloudshelf.data.local.ReaderProgressEntity
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class LegacyReaderProgressBridgeTest {
    private lateinit var database: CloudShelfDatabase
    private lateinit var bridge: LegacyReaderProgressBridge

    @Before fun setUp() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        database = Room.inMemoryDatabaseBuilder(context, CloudShelfDatabase::class.java)
            .allowMainThreadQueries()
            .build()
        database.openHelper.writableDatabase.apply {
            execSQL("INSERT INTO libraries (id,name,type) VALUES ('comics','Comics','comic')")
            execSQL("INSERT INTO media_items (id,libraryId,type,title,sortTitle,summary,description,series,number,downloadState,downloadProgress,downloadError) VALUES ('comic','comics','comic','Comic','Comic',NULL,NULL,NULL,NULL,'REMOTE',0,NULL)")
            execSQL("INSERT INTO media_files (id,itemId,role,ordinal,relativePath,name,mediaType,size,sha256,contentUrl,localUri) VALUES ('comic-file','comic','primary',0,'comic.cbz','comic.cbz','application/vnd.comicbook+zip',42,'revision-sha','https://example.test/comic',NULL)")
        }
        val preferences = context.getSharedPreferences("legacy-progress-test", Context.MODE_PRIVATE)
        preferences.edit().clear().commit()
        bridge = LegacyReaderProgressBridge(database.readerProgressDao(), preferences)
    }

    @After fun tearDown() {
        database.close()
    }

    @Test fun oneBasedWebProgressImportsAsZeroBasedRoomProgressAndSeedsFallback() {
        assertEquals(true, bridge.importProgress("comic", 7, 5, "manga"))
        val native = bridge.nativeProgress("comic")!!

        val saved = database.readerProgressDao().progress("comic", "revision-sha")!!
        assertEquals(4, saved.pageIndex)
        assertEquals("MANGA", saved.mode)
        assertEquals(5, JSONObject(native).getInt("page"))
        assertEquals("manga", JSONObject(native).getString("layout"))
    }

    @Test fun nativeFallbackRoundTripPreservesScrollFractionWhenLocatorAndModeMatch() {
        database.readerProgressDao().put(ReaderProgressEntity("comic", "revision-sha", 1, 2, .75, "SCROLL", null, 10))
        val native = JSONObject(bridge.nativeProgress("comic")!!)

        assertEquals(true, bridge.importProgress("comic", native.getInt("page"), 10, native.getString("layout")))

        assertEquals(.75, database.readerProgressDao().progress("comic", "revision-sha")!!.withinPageFraction, 0.0)
    }

    @Test fun changedWebLocatorResetsNativeScrollFraction() {
        database.readerProgressDao().put(ReaderProgressEntity("comic", "revision-sha", 1, 2, .75, "SCROLL", null, 10))
        assertEquals(true, bridge.importProgress("comic", 4, 10, "scroll"))
        assertEquals(0.0, database.readerProgressDao().progress("comic", "revision-sha")!!.withinPageFraction, 0.0)
    }

    @Test fun invalidOrUnknownLegacyStateIsIgnored() {
        bridge.importProgress("../comic", 1, 1, "scroll")
        bridge.importProgress("comic", 1, 0, "scroll")
        bridge.importProgress("comic", 1, 1, "unknown")
        assertNull(database.readerProgressDao().latest("comic"))
    }

    @Test fun globalLayoutRoundTripsThroughNativePreference() {
        assertEquals(true, bridge.importLayout("single"))
        assertEquals("single", bridge.nativeLayout())
        assertEquals(false, bridge.importLayout("invalid"))
        assertEquals("single", bridge.nativeLayout())
        assertEquals(true, bridge.setLayout("manga"))
        assertEquals("manga", bridge.nativeLayout())
    }
}
