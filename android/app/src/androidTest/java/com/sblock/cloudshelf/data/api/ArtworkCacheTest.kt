package com.sblock.cloudshelf.data.api

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import androidx.core.graphics.drawable.toBitmap
import androidx.test.core.app.ApplicationProvider
import coil.ImageLoader
import coil.decode.DataSource
import coil.disk.DiskCache
import coil.request.CachePolicy
import coil.request.ImageRequest
import coil.request.SuccessResult
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okio.Buffer
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.UUID
import java.util.concurrent.TimeUnit

/** Disposable fixtures only. No catalog, preferences, downloads or device network changes. */
@OptIn(coil.annotation.ExperimentalCoilApi::class)
class ArtworkCacheTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()
    private lateinit var directory: File
    private lateinit var loader: ImageLoader
    private lateinit var diskCache: DiskCache
    private lateinit var server: MockWebServer
    private val revision = "a".repeat(32)

    @Before fun setup() {
        directory = File(context.cacheDir, "artwork-cache-test-${UUID.randomUUID()}")
        server = MockWebServer().apply { start() }
        diskCache = DiskCache.Builder().directory(directory).maxSizeBytes(10L * 1024 * 1024).build()
        loader = newLoader()
    }

    private fun newLoader() = ImageLoader.Builder(context)
        .artworkCacheDefaults()
        .diskCache(diskCache)
        .okHttpClient(OkHttpClient.Builder().connectTimeout(1, TimeUnit.SECONDS).readTimeout(1, TimeUnit.SECONDS).retryOnConnectionFailure(false).build())
        .build()

    private fun closeLoader() {
        loader.shutdown()
    }

    @After fun cleanup() {
        closeLoader()
        server.shutdown()
        diskCache.clear()
        directory.deleteRecursively()
    }

    private fun image(color: Int = Color.RED) = MockResponse()
        .setHeader("Content-Type", "image/png")
        .setHeader("Cache-Control", "private, no-cache")
        .setBody(Buffer().write(ByteArrayOutputStream().use { output ->
            Bitmap.createBitmap(8, 8, Bitmap.Config.ARGB_8888).apply { eraseColor(color) }
                .compress(Bitmap.CompressFormat.PNG, 100, output)
            output.toByteArray()
        }))

    @Test fun diskArtworkSurvivesLoaderRestartAndUnavailableServerAcrossSizes() = runBlocking {
        val url = server.url("/api/v1/items/game/assets/cover/0?artworkRevision=$revision").toString()
        server.enqueue(image())
        assertTrue(loader.execute(artworkRequest(context, url, 768)) is SuccessResult)
        assertEquals(1, server.requestCount)
        closeLoader()
        server.shutdown()
        loader = newLoader() // Fresh memory cache; the disk cache is the only remaining source.
        val result = loader.execute(artworkRequest(context, url, 1024))
        assertTrue("Offline artwork failed: $result", result is SuccessResult)
        assertEquals(DataSource.DISK, (result as SuccessResult).dataSource)
        assertEquals(Color.RED, result.drawable.toBitmap().getPixel(0, 0))
    }

    @Test fun realComicSidecarsLoadOnSlowConnectionThenFromDisk() = runBlocking {
        val root = File(context.getExternalFilesDir(null), "artwork-repair")
        val files = (1..5).map { File(root, "Dragon Ball Kanzenban %02d.cover.jpg".format(it)) }
        org.junit.Assume.assumeTrue("Supply the five reviewed comic sidecars on the test emulator", files.all { it.isFile })
        val urls = files.mapIndexed { index, file ->
            assertTrue(file.length() <= 512 * 1024)
            val url = server.url("/api/v1/items/comic-$index/assets/cover/0?artworkRevision=$revision").toString()
            server.enqueue(MockResponse().setHeader("Content-Type", "image/jpeg")
                .setHeader("Cache-Control", "private, max-age=31536000, immutable")
                .setBody(Buffer().write(file.readBytes())).throttleBody(64 * 1024, 200, TimeUnit.MILLISECONDS))
            val result = loader.execute(artworkRequest(context, url, 768))
            assertTrue("Cold comic load failed: $result", result is SuccessResult)
            url
        }
        assertEquals(5, server.requestCount)
        closeLoader()
        server.shutdown()
        loader = newLoader()
        urls.forEach { url ->
            val result = loader.execute(artworkRequest(context, url, 1024))
            assertTrue("Offline comic load failed: $result", result is SuccessResult)
            assertEquals(DataSource.DISK, (result as SuccessResult).dataSource)
        }
    }

    @Test fun imageVersionAndServerOriginAreBothPartOfTheCacheIdentity() = runBlocking {
        val url = server.url("/api/v1/items/game/assets/spine/0?artworkRevision=$revision").toString()
        server.enqueue(image())
        server.enqueue(image(Color.BLUE))
        val first = loader.execute(artworkRequest(context, url)) as SuccessResult
        val next = loader.execute(artworkRequest(context, url.replace(revision, "b".repeat(32)))) as SuccessResult
        assertEquals(Color.RED, first.drawable.toBitmap().getPixel(0, 0))
        assertEquals(Color.BLUE, next.drawable.toBitmap().getPixel(0, 0))
        assertEquals(2, server.requestCount)
        val other = MockWebServer().apply { start() }
        try {
            other.enqueue(image(Color.GREEN))
            val otherURL = other.url("/api/v1/items/game/assets/spine/0?artworkRevision=$revision").toString()
            val result = loader.execute(artworkRequest(context, otherURL)) as SuccessResult
            assertEquals(Color.GREEN, result.drawable.toBitmap().getPixel(0, 0))
            assertEquals(1, other.requestCount)
        } finally { other.shutdown() }
    }

    @Test fun legacyURLsAndNonArtworkRequestsDoNotEnterTheDiskCache() = runBlocking {
        val legacy = server.url("/api/v1/items/game/assets/cover/0").toString()
        val preview = server.url("/api/v1/sync/thumbnail/hash").toString()
        val requests = listOf(artworkRequest(context, legacy), ImageRequest.Builder(context).data(preview).allowHardware(false).build())
        for (request in requests) {
            server.enqueue(image().setHeader("Cache-Control", "no-store"))
            assertTrue(loader.execute(request) is SuccessResult)
        }
        closeLoader()
        loader = newLoader()
        for (request in requests) {
            server.enqueue(image(Color.BLUE))
            val result = loader.execute(request) as SuccessResult
            assertEquals(DataSource.NETWORK, result.dataSource)
            assertEquals(Color.BLUE, result.drawable.toBitmap().getPixel(0, 0))
        }
        assertEquals(4, server.requestCount)
        assertEquals(CachePolicy.DISABLED, artworkRequest(context, legacy).diskCachePolicy)
    }
}
