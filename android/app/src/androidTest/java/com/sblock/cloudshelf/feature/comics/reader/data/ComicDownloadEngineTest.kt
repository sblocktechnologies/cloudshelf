package com.sblock.cloudshelf.feature.comics.reader.data

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.sblock.cloudshelf.data.local.MediaFileEntity
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.io.IOException
import java.security.MessageDigest
import java.util.concurrent.TimeUnit

@RunWith(AndroidJUnit4::class)
class ComicDownloadEngineTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()
    private lateinit var server: MockWebServer
    private lateinit var directory: File

    @Before fun setUp() {
        server = MockWebServer().also { it.start() }
        directory = context.cacheDir.resolve("comic-download-test-${System.nanoTime()}").also { it.mkdirs() }
    }

    @After fun tearDown() {
        server.shutdown()
        directory.deleteRecursively()
    }

    @Test fun exactRangeResumePreservesPartialAndSendsAuth() = runBlocking {
        val complete = "abcdef".toByteArray()
        val partial = directory.resolve("comic.pdf.part").apply { writeBytes("abc".toByteArray()) }
        server.enqueue(MockResponse().setResponseCode(206).setHeader("Content-Range", "bytes 3-5/6").setBody("def"))

        ComicDownloadEngine.download(file(complete), partial, "secret") {}

        assertEquals("abcdef", partial.readText())
        server.takeRequest().apply {
            assertEquals("bytes=3-", getHeader("Range"))
            assertEquals("Bearer secret", getHeader("Authorization"))
        }
        Unit
    }

    @Test fun mismatchedRangeStartOrEndIsRejectedWithoutAppending() = runBlocking {
        val complete = "abcdef".toByteArray()
        val partial = directory.resolve("wrong-range.pdf.part").apply { writeBytes("abc".toByteArray()) }
        server.enqueue(MockResponse().setResponseCode(206).setHeader("Content-Range", "bytes 2-5/6").setBody("cdef"))
        try {
            ComicDownloadEngine.download(file(complete), partial, null) {}
            throw AssertionError("Expected Content-Range rejection")
        } catch (_: IOException) {
            assertEquals("abc", partial.readText())
        }

        val wrongEnd = directory.resolve("wrong-end.pdf.part").apply { writeBytes("abc".toByteArray()) }
        server.enqueue(MockResponse().setResponseCode(206).setHeader("Content-Range", "bytes 3-4/6").setBody("def"))
        try {
            ComicDownloadEngine.download(file(complete), wrongEnd, null) {}
            throw AssertionError("Expected Content-Range end rejection")
        } catch (_: IOException) {
            assertEquals("abc", wrongEnd.readText())
        }
    }

    @Test fun corruptExactSizePartialRechecksSpaceForFullDownload() = runBlocking {
        val complete = "abcdef".toByteArray()
        val partial = directory.resolve("corrupt-exact.pdf.part").apply { writeText("xxxxxx") }
        server.enqueue(MockResponse().setBody("abcdef"))
        var required = -1L

        ComicDownloadEngine.download(file(complete), partial, null, { required = it }) {}

        assertEquals(complete.size.toLong(), required)
        assertEquals("abcdef", partial.readText())
    }

    @Test fun cancellationDuringPrefixHashRetainsPartial() = runBlocking {
        val prefix = ByteArray(8 * 1024 * 1024) { (it % 251).toByte() }
        val complete = prefix + byteArrayOf(1)
        val partial = directory.resolve("hash-cancel.pdf.part").apply { writeBytes(prefix) }
        val hashing = CompletableDeferred<Unit>()
        val holdHashing = CompletableDeferred<Unit>()
        val job = async(Dispatchers.IO) {
            ComicDownloadEngine.download(file(complete), partial, null) {
                hashing.complete(Unit)
                holdHashing.await()
            }
        }
        hashing.await()
        job.cancelAndJoin()
        assertEquals(prefix.size.toLong(), partial.length())
    }

    @Test fun ignoredRangeTruncatesAndRestartsFromZero() = runBlocking {
        val complete = "abcdef".toByteArray()
        val partial = directory.resolve("comic.cbz.part").apply { writeBytes("abc".toByteArray()) }
        server.enqueue(MockResponse().setResponseCode(200).setBody("abcdef"))
        server.enqueue(MockResponse().setResponseCode(200).setBody("abcdef"))

        ComicDownloadEngine.download(file(complete, "application/vnd.comicbook+zip"), partial, null) {}

        assertEquals("abcdef", partial.readText())
        assertEquals("bytes=3-", server.takeRequest().getHeader("Range"))
        assertEquals(null, server.takeRequest().getHeader("Range"))
    }

    @Test fun wrongSizeHashAndOversizedResponsesNeverVerify() = runBlocking {
        suspend fun rejected(expected: ByteArray, response: ByteArray, sha: String = sha(expected)) {
            val partial = directory.resolve("${System.nanoTime()}.part")
            server.enqueue(MockResponse().setBody(okio.Buffer().write(response)))
            try {
                ComicDownloadEngine.download(file(expected, sha256 = sha), partial, null) {}
                throw AssertionError("Expected verification failure")
            } catch (_: IOException) {
                assertTrue(partial.length() <= expected.size)
            }
        }
        rejected("abcdef".toByteArray(), "abc".toByteArray())
        rejected("abcdef".toByteArray(), "abcdef".toByteArray(), "0".repeat(64))
        rejected("abcdef".toByteArray(), "abcdefg".toByteArray())
    }

    @Test fun cancellationRetainsResumablePartial() = runBlocking {
        val complete = ByteArray(512 * 1024) { (it % 251).toByte() }
        server.enqueue(MockResponse().setBody(okio.Buffer().write(complete)).throttleBody(4096, 20, TimeUnit.MILLISECONDS))
        val partial = directory.resolve("cancel.pdf.part")
        val received = CompletableDeferred<Unit>()
        val job = async(Dispatchers.IO) { ComicDownloadEngine.download(file(complete), partial, null) { received.complete(Unit) } }
        received.await()
        job.cancelAndJoin()
        assertTrue("partial=${partial.length()} expected=${complete.size}", partial.length() in 1 until complete.size.toLong())
    }

    private fun file(
        bytes: ByteArray,
        mediaType: String = "application/pdf",
        sha256: String = sha(bytes),
    ) = MediaFileEntity(
        "file", "comic", "primary", 0, "comic", if (mediaType == "application/pdf") "comic.pdf" else "comic.cbz",
        mediaType, bytes.size.toLong(), sha256, server.url("/content").toString(),
    )

    companion object {
        private fun sha(bytes: ByteArray): String = MessageDigest.getInstance("SHA-256").digest(bytes)
            .joinToString("") { "%02x".format(it.toInt() and 0xff) }
    }
}
