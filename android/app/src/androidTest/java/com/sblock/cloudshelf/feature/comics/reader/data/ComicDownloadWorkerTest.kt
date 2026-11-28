package com.sblock.cloudshelf.feature.comics.reader.data

import android.content.Context
import android.net.Uri
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.work.Data
import androidx.work.ListenableWorker
import androidx.work.testing.TestListenableWorkerBuilder
import com.sblock.cloudshelf.data.local.CloudShelfDatabase
import com.sblock.cloudshelf.data.local.LibraryEntity
import com.sblock.cloudshelf.data.local.MediaFileEntity
import com.sblock.cloudshelf.data.local.MediaItemEntity
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.TimeUnit

@RunWith(AndroidJUnit4::class)
class ComicDownloadWorkerTest {
    @Test fun cbzUsesRevisionUniqueWorkAndFormatSuffix() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val file = MediaFileEntity(
            "cbz-file", "cbz-item", "primary", 0, "comic.cbz", "comic.cbz", "application/vnd.comicbook+zip",
            1, "a".repeat(64), "https://example.test/comic.cbz",
        )
        assertTrue(ComicStorage(context).finalFile("cbz-item", file).name.endsWith(".cbz"))
        assertTrue(ComicDownloadWorker.workName("cbz-item", file.sha256).contains(file.sha256))
    }

    @Test fun removalUsesExactItemGrammarAndDeletesVerifiedLegacyCopy() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val storage = ComicStorage(context)
        val foo = comicFile("foo", "a".repeat(64), 6)
        val fooBar = comicFile("foo-bar", "b".repeat(64), 6)
        val fooFinal = storage.finalFile("foo", foo).apply { writeText("cached") }
        val fooBarFinal = storage.finalFile("foo-bar", fooBar).apply { writeText("cached") }
        val legacyDirectory = context.filesDir.resolve("books").also { it.mkdirs() }
        val legacy = legacyDirectory.resolve("foo.cbz").apply { writeText("legacy") }
        legacyDirectory.resolve("foo.sha256").writeText(foo.sha256)

        storage.remove("foo", foo)

        assertTrue(!fooFinal.exists())
        assertTrue(fooBarFinal.exists())
        assertTrue(!legacy.exists())
        assertTrue(!legacyDirectory.resolve("foo.sha256").exists())
        fooBarFinal.delete()
    }

    @Test fun orphanCleanupDeletesOnlyCompleteInactiveRevisions() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val storage = ComicStorage(context)
        val active = comicFile("active", "c".repeat(64), 1)
        val orphan = comicFile("orphan", "d".repeat(64), 1)
        val activeFinal = storage.finalFile("active", active).apply { writeText("x") }
        val orphanFinal = storage.finalFile("orphan", orphan).apply { writeText("x") }
        val resumable = storage.partialFile("orphan", orphan).apply { writeText("p") }

        storage.cleanupOrphans(listOf(active))

        assertTrue(activeFinal.exists())
        assertTrue(!orphanFinal.exists())
        assertTrue(resumable.exists())
        activeFinal.delete()
        resumable.delete()
    }

    @Test fun lowDiskIsReportedBeforeTransfer() {
        try {
            ComicStorage(ApplicationProvider.getApplicationContext()).requireSpace(Long.MAX_VALUE)
            throw AssertionError("Expected low-disk rejection")
        } catch (error: java.io.IOException) {
            assertTrue(error.message!!.contains("storage", true))
        }
    }

    @Test fun runningWorkerCannotRepublishAfterRemoval() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val server = MockWebServer().also { it.start() }
        val itemId = "worker-race-${System.nanoTime()}"
        val bytes = ByteArray(1024 * 1024) { (it % 251).toByte() }
        val sha = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it.toInt() and 0xff) }
        val file = MediaFileEntity("file-$itemId", itemId, "primary", 0, "comic.pdf", "comic.pdf", "application/pdf", bytes.size.toLong(), sha, server.url("/comic.pdf").toString())
        val dao = CloudShelfDatabase.get(context).catalogDao()
        dao.putLibraries(listOf(LibraryEntity("worker-library", "Worker", "comic")))
        dao.putItems(listOf(MediaItemEntity(itemId, "worker-library", "comic", "Worker PDF", "Worker PDF", null, null, null, null)))
        dao.putFiles(listOf(file))
        assertTrue(dao.queueComicDownload(itemId, listOf(file)))
        server.enqueue(MockResponse().setBody(okio.Buffer().write(bytes)).throttleBody(4096, 10, TimeUnit.MILLISECONDS))
        val worker = TestListenableWorkerBuilder<ComicDownloadWorker>(context, inputData = workerInput(itemId, file)).build()

        val running = async(Dispatchers.IO) { worker.doWork() }
        assertTrue(server.takeRequest(5, TimeUnit.SECONDS) != null)
        ComicActions(context).remove(itemId)
        val result = running.await()

        assertTrue(result is ListenableWorker.Result.Failure)
        assertEquals("REMOTE", dao.item(itemId)!!.item.downloadState)
        assertEquals(null, dao.files(itemId).single().localUri)
        assertTrue(!ComicStorage(context).finalFile(itemId, file).exists())
        server.shutdown()
    }

    @Test fun workerVerifiesAtomicallyPublishesAndUsesFormatSuffix() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val server = MockWebServer().also { it.start() }
        val itemId = "worker-${System.nanoTime()}"
        val bytes = "%PDF-1.4\nworker fixture".toByteArray()
        val sha = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it.toInt() and 0xff) }
        val file = MediaFileEntity("file-$itemId", itemId, "primary", 0, "comic.pdf", "comic.pdf", "application/pdf", bytes.size.toLong(), sha, server.url("/comic.pdf").toString())
        val dao = CloudShelfDatabase.get(context).catalogDao()
        dao.putLibraries(listOf(LibraryEntity("worker-library", "Worker", "comic")))
        dao.putItems(listOf(MediaItemEntity(itemId, "worker-library", "comic", "Worker PDF", "Worker PDF", null, null, null, null)))
        dao.putFiles(listOf(file))
        assertTrue(dao.queueComicDownload(itemId, listOf(file)))
        server.enqueue(MockResponse().setBody(okio.Buffer().write(bytes)))
        val worker = TestListenableWorkerBuilder<ComicDownloadWorker>(context, inputData = workerInput(itemId, file)).build()

        val result = worker.doWork()

        assertTrue(result is ListenableWorker.Result.Success)
        val aggregate = dao.item(itemId)!!
        assertEquals("CACHED", aggregate.item.downloadState)
        val uri = aggregate.files.single().localUri!!
        assertTrue(uri.endsWith(".pdf"))
        val published = File(Uri.parse(uri).path!!)
        assertTrue(ComicStorage(context).verifiedPublishedFile(aggregate.files.single()) != null)
        ComicActions(context).remove(itemId)
        assertTrue(!published.exists())
        assertEquals("REMOTE", dao.item(itemId)!!.item.downloadState)
        assertEquals(null, dao.files(itemId).single().localUri)
        server.shutdown()
        Unit
    }

    private fun workerInput(itemId: String, file: MediaFileEntity) = Data.Builder()
        .putString(ComicDownloadWorker.KEY_ITEM_ID, itemId)
        .putString(ComicDownloadWorker.KEY_FILE_ID, file.id)
        .putString(ComicDownloadWorker.KEY_SHA256, file.sha256)
        .build()

    private fun comicFile(itemId: String, sha: String, size: Long) = MediaFileEntity(
        "file-$itemId", itemId, "primary", 0, "$itemId.cbz", "$itemId.cbz", "application/vnd.comicbook+zip",
        size, sha, "https://example.test/$itemId.cbz",
    )
}
