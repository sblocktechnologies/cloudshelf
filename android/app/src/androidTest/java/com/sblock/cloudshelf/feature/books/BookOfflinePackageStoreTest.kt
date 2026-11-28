package com.sblock.cloudshelf.feature.books

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.sblock.cloudshelf.data.api.CloudShelfApiException
import com.sblock.cloudshelf.data.api.RemoteBookIllustration
import com.sblock.cloudshelf.data.api.RemoteBookIllustrations
import com.sblock.cloudshelf.data.api.RemoteBookNarration
import com.sblock.cloudshelf.data.api.RemoteBookNarrationAudio
import com.sblock.cloudshelf.data.api.RemoteBookNarrationChapter
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import okio.Buffer
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class BookOfflinePackageStoreTest {
    @Test fun interruptedPackageResumesAndPublishesOnlyAfterEveryMemberVerifies() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val files = File(context.cacheDir, "book-package-${System.nanoTime()}").apply { mkdirs() }
        val server = MockWebServer()
        val audioBytes = ByteArray(8 * 1024 * 1024 + 257) { (it % 251).toByte() }
        val imageBytes = ByteArray(4097) { (it % 193).toByte() }
        val ranges = CopyOnWriteArrayList<String>()
        var failSecondAudioRange = true
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                assertEquals("Bearer test", request.getHeader("Authorization"))
                val source = if (request.path == "/audio") audioBytes else imageBytes
                val expectedHash = digest(source)
                assertEquals("\"sha256-$expectedHash\"", request.getHeader("If-Match"))
                val range = request.getHeader("Range")!!
                ranges += "${request.path}:$range"
                val match = Regex("bytes=(\\d+)-(\\d+)").matchEntire(range)!!
                val start = match.groupValues[1].toInt()
                val end = match.groupValues[2].toInt()
                if (request.path == "/audio" && start > 0 && failSecondAudioRange) {
                    failSecondAudioRange = false
                    return MockResponse().setResponseCode(500)
                }
                val slice = source.copyOfRange(start, end + 1)
                return MockResponse().setResponseCode(206)
                    .setHeader("Content-Range", "bytes $start-$end/${source.size}")
                    .setBody(Buffer().write(slice))
            }
        }
        server.start()
        try {
            val sourceHash = "a".repeat(64)
            val narration = RemoteBookNarration(
                version = 1,
                itemId = "book-1",
                sourceSha256 = sourceHash,
                title = "Book",
                narrator = "Narrator",
                audio = RemoteBookNarrationAudio(server.url("/audio").toString(), "audio/mp4", audioBytes.size.toLong(), digest(audioBytes), 5_000),
                chapters = listOf(RemoteBookNarrationChapter(0, "chapter.xhtml", "Chapter", longArrayOf(0), longArrayOf(100), intArrayOf(0))),
            )
            val illustrations = RemoteBookIllustrations(
                version = 1,
                itemId = "book-1",
                sourceSha256 = sourceHash,
                audioSha256 = narration.audio.sha256,
                audioDurationMs = narration.audio.durationMs,
                title = "Book",
                images = listOf(RemoteBookIllustration("scene-1", server.url("/image").toString(), "image/webp", imageBytes.size.toLong(), digest(imageBytes), 1_000, 0, "Scene")),
            )
            val store = BookOfflinePackageStore(files, { narration }, { illustrations }, { "Bearer test" }, OkHttpClient())
            val prepared = store.prepare("book-1", sourceHash)

            try {
                store.download(prepared)
                fail("Interrupted package must not publish")
            } catch (_: Exception) {
                // The verified first range remains staged for the next attempt.
            }
            assertEquals(null, store.load("book-1", sourceHash, narration.audio.sha256))

            val loaded = store.download(prepared)
            assertNotNull(store.load("book-1", sourceHash, narration.audio.sha256))
            assertEquals("file", android.net.Uri.parse(loaded.narration.audio.url).scheme)
            assertEquals("file", android.net.Uri.parse(loaded.illustrations!!.images.single().url).scheme)
            assertEquals(narration.audio.sha256, sha256(loaded.audioFile))
            val localImage = File(android.net.Uri.parse(loaded.illustrations.images.single().url).path!!)
            assertArrayEquals(imageBytes, localImage.readBytes())
            assertTrue(ranges.count { it == "/audio:bytes=0-8388607" } == 1)
            assertTrue(ranges.count { it.startsWith("/audio:bytes=8388608-") } == 2)
        } finally {
            server.shutdown()
            files.deleteRecursively()
        }
    }

    @Test fun newlyAvailableIllustrationsUpgradePackageWithoutDownloadingAudioAgain() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val files = File(context.cacheDir, "book-package-upgrade-${System.nanoTime()}").apply { mkdirs() }
        val server = MockWebServer()
        val audioBytes = ByteArray(5_001) { (it % 251).toByte() }
        val imageBytes = ByteArray(2_003) { (it % 193).toByte() }
        var audioRequests = 0
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val source = if (request.path == "/audio") audioBytes.also { audioRequests++ } else imageBytes
                val match = Regex("bytes=(\\d+)-(\\d+)").matchEntire(request.getHeader("Range")!!)!!
                val start = match.groupValues[1].toInt()
                val end = match.groupValues[2].toInt()
                return MockResponse().setResponseCode(206)
                    .setHeader("Content-Range", "bytes $start-$end/${source.size}")
                    .setBody(Buffer().write(source.copyOfRange(start, end + 1)))
            }
        }
        server.start()
        try {
            val sourceHash = "b".repeat(64)
            val narration = RemoteBookNarration(
                1, "book-2", sourceHash, "Book", "Narrator",
                RemoteBookNarrationAudio(server.url("/audio").toString(), "audio/mp4", audioBytes.size.toLong(), digest(audioBytes), 5_000),
                listOf(RemoteBookNarrationChapter(0, "chapter.xhtml", "Chapter", longArrayOf(0), longArrayOf(100), intArrayOf(0))),
            )
            val illustrations = RemoteBookIllustrations(
                1, "book-2", sourceHash, narration.audio.sha256, narration.audio.durationMs, "Book",
                listOf(RemoteBookIllustration("scene-1", server.url("/image").toString(), "image/webp", imageBytes.size.toLong(), digest(imageBytes), 1_000, 0, "Scene")),
            )
            var illustrationsAvailable = false
            val store = BookOfflinePackageStore(
                files,
                { narration },
                { if (illustrationsAvailable) illustrations else throw CloudShelfApiException(404, "missing") },
                { "Bearer test" },
                OkHttpClient(),
            )

            val audioOnly = store.download(store.prepare("book-2", sourceHash))
            assertEquals(null, audioOnly.illustrations)
            assertEquals(1, audioRequests)

            illustrationsAvailable = true
            val upgraded = store.download(store.prepare("book-2", sourceHash))
            assertEquals(1, upgraded.illustrations!!.images.size)
            assertEquals(1, audioRequests)
            assertArrayEquals(audioBytes, upgraded.audioFile.readBytes())
        } finally {
            server.shutdown()
            files.deleteRecursively()
        }
    }

    private fun digest(bytes: ByteArray): String = MessageDigest.getInstance("SHA-256")
        .digest(bytes).joinToString("") { "%02x".format(it) }
}
