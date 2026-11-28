package com.sblock.cloudshelf.ui

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.feature.books.BookStorage
import com.sblock.cloudshelf.feature.books.EpubArchive
import com.sblock.cloudshelf.feature.games.GameActions
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

/** Opt-in tests against operator-selected catalog items; never start or stop an emulator. */
@RunWith(AndroidJUnit4::class)
class BookAndGameDeviceSmokeTest {
    private val app get() = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as CloudShelfApplication

    @Test fun selectedEpubDownloadsVerifiesAndReopensOffline() = runBlocking {
        val id = InstrumentationRegistry.getArguments().getString("bookId")
        assumeTrue(id != null)
        val item = app.repository.item(id!!).first()!!
        val file = item.primaryFile!!
        val storage = BookStorage(app)
        val first = storage.open(file)
        EpubArchive(first).use { archive ->
            assertTrue(archive.chapters.isNotEmpty())
            archive.chapters.forEach { assertTrue(archive.read(it.path).isNotEmpty()) }
        }
        // An invalid network URL must still succeed using the verified persistent copy.
        assertEquals(first, storage.open(file.copy(contentUrl = "https://offline.invalid/unreachable")))
    }

    @Test fun selectedGameLaunchPreparationPreservesCueAndSiblings() = runBlocking {
        val id = InstrumentationRegistry.getArguments().getString("gameId")
        assumeTrue(id != null)
        val item = app.repository.item(id!!).first()!!
        val intent = GameActions(app).prepareForSave(item).getOrThrow()
        assertTrue(intent.getStringExtra("ROM")!!.endsWith(".cue"))
        assertTrue(intent.getStringExtra("ROM")!!.startsWith("/storage/emulated/0/"))
        assertEquals(item.files.size, intent.clipData!!.itemCount)
    }
}
