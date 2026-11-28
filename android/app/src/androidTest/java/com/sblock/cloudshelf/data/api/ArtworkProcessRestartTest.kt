package com.sblock.cloudshelf.data.api

import android.graphics.Bitmap
import android.graphics.Color
import android.os.Process
import androidx.test.platform.app.InstrumentationRegistry
import coil.ImageLoader
import coil.decode.DataSource
import coil.disk.DiskCache
import coil.request.SuccessResult
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okio.Buffer
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.util.concurrent.atomic.AtomicInteger

/** Run prime then verify in separate instrumentation processes with the same unique run ID. */
@OptIn(coil.annotation.ExperimentalCoilApi::class)
class ArtworkProcessRestartTest {
    @Test fun cachedArtworkAcrossProcessDeath() = runBlocking<Unit> {
        val args = InstrumentationRegistry.getArguments()
        val stage = args.getString("artworkStage")
        assumeTrue("Opt-in two-process test", stage in setOf("prime", "verify"))
        val runID = requireNotNull(args.getString("artworkRun"))
        require(runID.matches(Regex("[a-zA-Z0-9-]{1,64}")))
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val root = File(context.cacheDir, "artwork-process-$runID")
        val fixture = File(root, "urls.txt")
        val cache = DiskCache.Builder().directory(File(root, "cache")).maxSizeBytes(10L * 1024 * 1024).build()
        val networkAttempts = AtomicInteger()
        val client = OkHttpClient.Builder().apply {
            if (stage == "verify") addInterceptor {
                networkAttempts.incrementAndGet()
                throw IOException("Offline verification: network forbidden")
            }
        }.build()
        val loader = ImageLoader.Builder(context).artworkCacheDefaults().diskCache(cache).okHttpClient(client).build()
        try {
            if (stage == "prime") {
                check(!fixture.exists()) { "Use a new artworkRun ID" }
                val server = MockWebServer().apply { start() }
                try {
                    val bytes = ByteArrayOutputStream().use { output ->
                        Bitmap.createBitmap(8, 8, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.RED) }
                            .compress(Bitmap.CompressFormat.PNG, 100, output)
                        output.toByteArray()
                    }
                    val urls = listOf("items/game/assets/cover/0", "items/game/assets/spine/0", "items/game/assets/back/0", "items/comic/pages/0", "notebooks/note/cover")
                        .map { server.url("/api/v1/$it?artworkRevision=${"c".repeat(32)}").toString() }
                    for (url in urls) {
                        server.enqueue(MockResponse().setHeader("Content-Type", "image/png").setHeader("Cache-Control", "private, no-cache").setBody(Buffer().write(bytes)))
                        assertTrue(loader.execute(artworkRequest(context, url, 768)) is SuccessResult)
                    }
                    root.mkdirs()
                    fixture.writeText((listOf(Process.myPid().toString()) + urls).joinToString("\n"))
                    assertEquals(urls.size, server.requestCount)
                } finally { server.shutdown() }
            } else {
                val lines = fixture.readLines()
                assertNotEquals("Verification must use a new app process", lines.first().toInt(), Process.myPid())
                for (url in lines.drop(1)) {
                    val result = loader.execute(artworkRequest(context, url, 1024))
                    assertTrue("Cached artwork missing after process death: $result", result is SuccessResult)
                    assertEquals(DataSource.DISK, (result as SuccessResult).dataSource)
                }
                assertEquals("Cached artwork attempted network validation", 0, networkAttempts.get())
                cache.clear()
                root.deleteRecursively()
            }
        } finally { loader.shutdown() }
    }
}
