package com.sblock.cloudshelf.data.local

import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class CatalogDaoDownloadPublicationTest {
    private lateinit var database: CloudShelfDatabase
    private val dao get() = database.catalogDao()

    @Before fun setUp() {
        database = Room.inMemoryDatabaseBuilder(ApplicationProvider.getApplicationContext<Context>(), CloudShelfDatabase::class.java)
            .allowMainThreadQueries()
            .build()
        database.openHelper.writableDatabase.apply {
            execSQL("INSERT INTO libraries (id,name,type) VALUES ('games','Games','game')")
            execSQL("INSERT INTO media_items (id,libraryId,type,title,sortTitle,summary,description,series,number,downloadState,downloadProgress,downloadError) VALUES ('game','games','game','Game','Game',NULL,NULL,NULL,NULL,'REMOTE',0,NULL)")
            execSQL("INSERT INTO media_files (id,itemId,role,ordinal,relativePath,name,mediaType,size,sha256,contentUrl,localUri) VALUES ('disc1','game','primary',0,'disc1.bin','disc1.bin','application/octet-stream',100,'new-a','https://example.test/a',NULL)")
            execSQL("INSERT INTO media_files (id,itemId,role,ordinal,relativePath,name,mediaType,size,sha256,contentUrl,localUri) VALUES ('disc2','game','companion',1,'disc2.bin','disc2.bin','application/octet-stream',101,'new-b','https://example.test/b',NULL)")
            execSQL("INSERT INTO libraries (id,name,type) VALUES ('music','Music','music')")
            execSQL("INSERT INTO media_items (id,libraryId,type,title,sortTitle,summary,description,series,number,downloadState,downloadProgress,downloadError) VALUES ('track','music','music','Track','Track',NULL,NULL,NULL,NULL,'VERIFYING',1,NULL)")
            execSQL("INSERT INTO media_files (id,itemId,role,ordinal,relativePath,name,mediaType,size,sha256,contentUrl,localUri) VALUES ('audio','track','primary',0,'track.flac','track.flac','audio/flac',200,'current-sha','https://example.test/audio',NULL)")
        }
    }

    @After fun tearDown() = database.close()

    @Test fun staleWorkerCannotPublishUrisOrCachedState() = runBlocking {
        val staleSnapshot = listOf(file("disc1", 0, "old-a"), file("disc2", 1, "old-b"))

        assertFalse(dao.publishDownloadedFiles("game", staleSnapshot, mapOf("disc1" to "content://old/a", "disc2" to "content://old/b")))

        assertEquals("REMOTE", dao.item("game")!!.item.downloadState)
        dao.files("game").forEach { assertNull(it.localUri) }
    }

    @Test fun staleComicWorkerCannotPublishSingleUri() = runBlocking {
        val staleSnapshot = listOf(file("disc1", 0, "old-a"), file("disc2", 1, "old-b"))

        assertFalse(dao.publishDownloadedComic("game", staleSnapshot, "disc1", "file:///verified.cbz"))
        assertEquals("REMOTE", dao.item("game")!!.item.downloadState)
        assertNull(dao.files("game").first().localUri)
    }

    @Test fun comicRemovalStatePreventsLateWorkerPublication() = runBlocking {
        val current = dao.files("game")
        dao.setDownloadState("game", "VERIFYING", 1f)
        dao.setDownloadState("game", "REMOTE", 0f)
        assertFalse(dao.setComicDownloadStateIfActive("game", current, "DOWNLOADING", 0.5f))
        assertFalse(dao.setComicDownloadStateIfActive("game", current, "VERIFYING", 1f))
        assertFalse(dao.setComicDownloadStateIfActive("game", current, "ERROR", 0f, "late"))
        assertFalse(dao.publishDownloadedComic("game", current, "disc1", "file:///late.pdf", requireVerifying = true))
        assertEquals("REMOTE", dao.item("game")!!.item.downloadState)
        assertNull(dao.files("game").first().localUri)
    }

    @Test fun currentComicRevisionPublishesAndClearsSingleUri() = runBlocking {
        val current = dao.files("game")
        assertTrue(dao.publishDownloadedComic("game", current, "disc1", "file:///verified.pdf"))
        assertEquals("CACHED", dao.item("game")!!.item.downloadState)
        assertEquals("file:///verified.pdf", dao.files("game").first().localUri)

        val published = dao.files("game")
        assertTrue(dao.clearDownloadedComic("game", published, "disc1"))
        assertEquals("REMOTE", dao.item("game")!!.item.downloadState)
        assertNull(dao.files("game").first().localUri)
    }

    @Test fun bookPackagePublicationRequiresCurrentRevisionWhenWorkerIsVerifying() = runBlocking {
        val current = dao.files("game")
        val localUris = mapOf("disc1" to "file:///book.epub")
        assertFalse(dao.publishDownloadedBookPackage("game", current, "disc1", localUris))
        dao.setDownloadState("game", "VERIFYING", 1f)
        assertTrue(dao.publishDownloadedBookPackage("game", current, "disc1", localUris))
        assertEquals("CACHED", dao.item("game")!!.item.downloadState)
        assertEquals("file:///book.epub", dao.file("disc1")!!.localUri)

        val published = dao.files("game")
        assertTrue(dao.removeDownloadedBook("game", published, "disc1"))
        assertEquals("REMOTE", dao.item("game")!!.item.downloadState)
        assertNull(dao.file("disc1")!!.localUri)
    }

    @Test fun completeBookPackagePublishesAndRemovesEveryLocalMemberAtomically() = runBlocking {
        database.openHelper.writableDatabase.execSQL("UPDATE media_files SET role='narration' WHERE id='disc2'")
        val current = dao.files("game")
        dao.setDownloadState("game", "VERIFYING", 1f)

        assertFalse(dao.publishDownloadedBookPackage("game", current, "disc1", mapOf("disc1" to "file:///book.epub")))
        assertTrue(dao.publishDownloadedBookPackage(
            "game",
            current,
            "disc1",
            mapOf("disc1" to "file:///book.epub", "disc2" to "file:///narration.audio"),
        ))
        assertEquals("CACHED", dao.item("game")!!.item.downloadState)
        assertEquals(listOf("file:///book.epub", "file:///narration.audio"), dao.files("game").map { it.localUri })

        val published = dao.files("game")
        assertTrue(dao.removeDownloadedBook("game", published, "disc1"))
        assertEquals("REMOTE", dao.item("game")!!.item.downloadState)
        dao.files("game").forEach { assertNull(it.localUri) }
    }

    @Test fun gameRemovalStatePreventsLateWorkerPublication() = runBlocking {
        val current = dao.files("game")
        dao.setDownloadState("game", "VERIFYING", 1f)
        dao.setDownloadState("game", "REMOTE", 0f)

        assertFalse(dao.publishDownloadedFiles("game", current, mapOf("disc1" to "content://late/a", "disc2" to "content://late/b")))
        assertEquals("REMOTE", dao.item("game")!!.item.downloadState)
        dao.files("game").forEach { assertNull(it.localUri) }
    }

    @Test fun musicPublicationRequiresCurrentRevisionAndVerifyingState() = runBlocking {
        val current = dao.files("track").single()
        assertFalse(dao.publishDownloadedMusic("track", current.copy(sha256 = "stale"), "file:///stale.flac"))
        assertNull(dao.file("audio")!!.localUri)
        assertTrue(dao.publishDownloadedMusic("track", current, "file:///verified.flac"))
        assertEquals("CACHED", dao.item("track")!!.item.downloadState)
        assertEquals("file:///verified.flac", dao.file("audio")!!.localUri)
        assertTrue(dao.removeDownloadedMusic("track", current))
        assertEquals("REMOTE", dao.item("track")!!.item.downloadState)
        assertNull(dao.file("audio")!!.localUri)
    }

    @Test fun exactGroupedRevisionPublishesAllUrisAndCachedStateAtomically() = runBlocking {
        val current = dao.files("game")
        dao.setDownloadState("game", "VERIFYING", 1f)

        assertTrue(dao.publishDownloadedFiles("game", current, mapOf("disc1" to "content://new/a", "disc2" to "content://new/b")))

        assertEquals("CACHED", dao.item("game")!!.item.downloadState)
        assertEquals(listOf("content://new/a", "content://new/b"), dao.files("game").map { it.localUri })
    }

    private fun file(id: String, ordinal: Int, sha: String) = MediaFileEntity(
        id = id,
        itemId = "game",
        role = if (ordinal == 0) "primary" else "companion",
        ordinal = ordinal,
        relativePath = "$id.bin",
        name = "$id.bin",
        mediaType = "application/octet-stream",
        size = 100L + ordinal,
        sha256 = sha,
        contentUrl = "https://example.test/$id",
    )
}
