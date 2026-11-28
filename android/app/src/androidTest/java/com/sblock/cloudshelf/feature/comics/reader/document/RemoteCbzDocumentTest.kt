package com.sblock.cloudshelf.feature.comics.reader.document

import android.content.Context
import android.graphics.Bitmap
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.sblock.cloudshelf.feature.comics.reader.render.PreviewRenderer
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayOutputStream
import java.net.ServerSocket
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.zip.CRC32

@RunWith(AndroidJUnit4::class)
class RemoteCbzDocumentTest {
    @Test fun canceledDripManifestDisconnectsPromptly() = runBlocking {
        DripHttpServer().use { server ->
            val job = launch(Dispatchers.IO) {
                try {
                    RemoteCbzDocument.open("comic", SHA, server.baseUrl, { null }, cacheDir(), PreviewRenderer(4 * 1024 * 1024))
                } catch (_: CancellationException) {
                    throw CancellationException()
                }
            }
            assertTrue(server.responseStarted.await(5, TimeUnit.SECONDS))
            delay(100)
            job.cancel()
            withTimeout(2_000) { job.join() }
        }
    }

    @Test fun authenticatedManifestRevisionMismatchIsRejected() = runBlocking {
        val response = """{"apiVersion":"cloudshelf/v1","data":{"itemId":"comic","documentSha256":"$OTHER_SHA","manifestVersion":1,"pageCount":1,"pages":[]}}"""
        TestHttpServer(Response(200, response.toByteArray())).use { server ->
            try {
                RemoteCbzDocument.open("comic", SHA, server.baseUrl, { "reader-token" }, cacheDir(), PreviewRenderer(4 * 1024 * 1024))
                throw AssertionError("Expected revision mismatch")
            } catch (_: ComicDocumentException.RevisionChanged) { }
            assertTrue(server.awaitRequests(1).single().contains("Authorization: Bearer reader-token", ignoreCase = true))
        }
    }

    @Test fun remoteManifestHttpErrorIsActionable() = runBlocking {
        TestHttpServer(Response(503, "unavailable".toByteArray())).use { server ->
            try {
                RemoteCbzDocument.open("comic", SHA, server.baseUrl, { null }, cacheDir(), PreviewRenderer(4 * 1024 * 1024))
                throw AssertionError("Expected remote error")
            } catch (error: ComicDocumentException.Remote) {
                assertTrue(error.message!!.contains("503"))
            }
            server.awaitRequests(1)
        }
        Unit
    }

    @Test fun authenticatedRemotePageIsSizeAndCrcCheckedThenRendered() = runBlocking {
        val image = ByteArrayOutputStream().use { output ->
            val bitmap = Bitmap.createBitmap(20, 30, Bitmap.Config.ARGB_8888)
            try { bitmap.compress(Bitmap.CompressFormat.PNG, 100, output) } finally { bitmap.recycle() }
            output.toByteArray()
        }
        val crc = CRC32().apply { update(image) }.value
        val manifest = manifest(image.size, crc)
        TestHttpServer(Response(200, manifest.toByteArray()), Response(200, image, "image/png")).use { server ->
            val document = RemoteCbzDocument.open("comic", SHA, server.baseUrl, { "reader-token" }, cacheDir(), PreviewRenderer(4 * 1024 * 1024))
            val result = document.render(RenderRequest(0, 10, 15))
            assertTrue(result.bitmap.value.width <= 15)
            assertTrue(result.bitmap.value.height <= 23)
            result.bitmap.close()
            document.close()
            assertEquals(2, server.awaitRequests(2).count { it.contains("Authorization: Bearer reader-token", ignoreCase = true) })
        }
    }

    @Test fun revisionConflictCanReopenAgainstRefreshedManifest() = runBlocking {
        val firstManifest = manifest(4, 1)
        val secondManifest = manifest(4, 1).replace(SHA, OTHER_SHA)
        TestHttpServer(Response(200, firstManifest.toByteArray()), Response(409, ByteArray(0)), Response(200, secondManifest.toByteArray())).use { server ->
            val first = RemoteCbzDocument.open("comic", SHA, server.baseUrl, { null }, cacheDir(), PreviewRenderer(4 * 1024 * 1024))
            try {
                first.render(RenderRequest(0, 10, 10))
                throw AssertionError("Expected revision conflict")
            } catch (_: ComicDocumentException.RevisionChanged) { }
            first.close()
            val reopened = RemoteCbzDocument.open("comic", OTHER_SHA, server.baseUrl, { null }, cacheDir(), PreviewRenderer(4 * 1024 * 1024))
            assertEquals(OTHER_SHA, reopened.revision.sha256)
            reopened.close()
            server.awaitRequests(3)
        }
        Unit
    }

    @Test fun remotePageMimeMismatchIsRejectedBeforePublication() = runBlocking {
        val bytes = "page".toByteArray()
        val crc = CRC32().apply { update(bytes) }.value
        TestHttpServer(Response(200, manifest(bytes.size, crc).toByteArray()), Response(200, bytes, "text/html")).use { server ->
            val document = RemoteCbzDocument.open("comic", SHA, server.baseUrl, { null }, cacheDir(), PreviewRenderer(4 * 1024 * 1024))
            try {
                document.render(RenderRequest(0, 10, 10))
                throw AssertionError("Expected MIME error")
            } catch (error: ComicDocumentException.Remote) {
                assertTrue(error.message!!.contains("MIME"))
            }
            server.awaitRequests(2)
        }
        Unit
    }

    @Test fun remotePageCrcMismatchIsRejectedBeforeDecode() = runBlocking {
        val bytes = "not the declared page".toByteArray()
        TestHttpServer(Response(200, manifest(bytes.size, 1).toByteArray()), Response(200, bytes, "image/png")).use { server ->
            val document = RemoteCbzDocument.open("comic", SHA, server.baseUrl, { null }, cacheDir(), PreviewRenderer(4 * 1024 * 1024))
            try {
                document.render(RenderRequest(0, 10, 10))
                throw AssertionError("Expected CRC error")
            } catch (error: ComicDocumentException.Remote) {
                assertTrue(error.message!!.contains("CRC"))
            }
            server.awaitRequests(2)
        }
        Unit
    }

    private fun manifest(size: Int, crc: Long) = """{"apiVersion":"cloudshelf/v1","data":{"itemId":"comic","documentSha256":"$SHA","manifestVersion":1,"pageCount":1,"pages":[{"number":0,"name":"page.png","size":$size,"crc32":$crc,"mediaType":"image/png","url":"/page"}]}}"""

    private fun cacheDir() = ApplicationProvider.getApplicationContext<Context>().cacheDir.resolve("remote-test-${System.nanoTime()}")

    private data class Response(val status: Int, val body: ByteArray, val contentType: String = "application/json")

    private class TestHttpServer(vararg responses: Response) : AutoCloseable {
        private val socket = ServerSocket(0)
        private val requestsReady = CountDownLatch(responses.size)
        private val requests = mutableListOf<String>()
        private val thread = Thread {
            for (response in responses) socket.accept().use { client ->
                val input = client.getInputStream().bufferedReader()
                val lines = mutableListOf<String>()
                while (true) {
                    val line = input.readLine() ?: break
                    if (line.isEmpty()) break
                    lines += line
                }
                synchronized(requests) { requests += lines.joinToString("\n") }
                requestsReady.countDown()
                client.getOutputStream().use { output ->
                    output.write("HTTP/1.1 ${response.status} Test\r\nContent-Type: ${response.contentType}\r\nContent-Length: ${response.body.size}\r\nConnection: close\r\n\r\n".toByteArray())
                    output.write(response.body)
                    output.flush()
                }
            }
        }.apply { start() }
        val baseUrl = "http://127.0.0.1:${socket.localPort}/"
        fun awaitRequests(count: Int): List<String> {
            assertTrue(requestsReady.await(5, TimeUnit.SECONDS))
            return synchronized(requests) { requests.toList() }.also { assertEquals(count, it.size) }
        }
        override fun close() {
            socket.close()
            thread.join(1000)
        }
    }

    private class DripHttpServer : AutoCloseable {
        private val socket = ServerSocket(0)
        val responseStarted = CountDownLatch(1)
        private val thread = Thread {
            try {
                socket.accept().use { client ->
                    val input = client.getInputStream().bufferedReader()
                    while (true) if (input.readLine().isNullOrEmpty()) break
                    val output = client.getOutputStream()
                    output.write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 100000\r\nConnection: close\r\n\r\n".toByteArray())
                    output.flush()
                    responseStarted.countDown()
                    while (true) {
                        output.write('{'.code)
                        output.flush()
                        Thread.sleep(50)
                    }
                }
            } catch (_: Exception) {
                Unit
            }
        }.apply { start() }
        val baseUrl = "http://127.0.0.1:${socket.localPort}/"
        override fun close() {
            socket.close()
            thread.interrupt()
            thread.join(1000)
        }
    }

    companion object {
        private const val SHA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        private const val OTHER_SHA = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    }
}
