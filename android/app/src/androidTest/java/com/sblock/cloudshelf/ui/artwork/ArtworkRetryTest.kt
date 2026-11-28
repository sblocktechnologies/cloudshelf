package com.sblock.cloudshelf.ui.artwork

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.activity.ComponentActivity
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.lifecycle.Lifecycle
import androidx.test.core.app.ApplicationProvider
import coil.EventListener
import coil.ImageLoader
import coil.request.ImageRequest
import com.sblock.cloudshelf.data.api.artworkCacheDefaults
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import okio.Buffer
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

class ArtworkRetryTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()

    @Test fun returningToForegroundRetriesAMissingImage() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val recovered = AtomicBoolean(false)
        val server = MockWebServer().apply {
            dispatcher = object : Dispatcher() {
                override fun dispatch(request: RecordedRequest): MockResponse {
                    if (!recovered.get()) return MockResponse().setResponseCode(503)
                    val bytes = ByteArrayOutputStream().use { output ->
                        Bitmap.createBitmap(8, 8, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.RED) }
                            .compress(Bitmap.CompressFormat.PNG, 100, output)
                        output.toByteArray()
                    }
                    return MockResponse().setHeader("Content-Type", "image/png").setBody(Buffer().write(bytes))
                }
            }
            start()
        }
        val loader = ImageLoader.Builder(context).artworkCacheDefaults().build()
        val bitmap = AtomicReference<Bitmap?>()
        // MockWebServer.url() looks up the host name, which StrictMode forbids on the main thread.
        val url = server.url("/foreground").toString()
        try {
            compose.setContent {
                ArtworkRetryScope {
                    val loaded = rememberArtworkBitmap(url, imageLoader = loader)
                    SideEffect { bitmap.set(loaded) }
                }
            }
            compose.waitUntil(10_000) { server.requestCount > 0 }
            compose.activityRule.scenario.moveToState(Lifecycle.State.CREATED)
            recovered.set(true)
            compose.activityRule.scenario.moveToState(Lifecycle.State.RESUMED)
            compose.waitUntil(10_000) { bitmap.get() != null }
            val count = server.requestCount
            compose.activityRule.scenario.moveToState(Lifecycle.State.CREATED)
            compose.activityRule.scenario.moveToState(Lifecycle.State.RESUMED)
            compose.waitForIdle()
            assertEquals(count, server.requestCount)
        } finally {
            loader.shutdown()
            server.shutdown()
        }
    }

    @Test fun retryEventsReloadFailuresButNotSuccessfulImages() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val server = MockWebServer()
        val recovered = AtomicBoolean(false)
        val starts = AtomicInteger()
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                if (request.path!!.contains("missing") && !recovered.get()) return MockResponse().setResponseCode(503)
                val color = if (request.path!!.contains("replacement")) Color.BLUE else Color.RED
                val bytes = ByteArrayOutputStream().use { output ->
                    Bitmap.createBitmap(8, 8, Bitmap.Config.ARGB_8888).apply { eraseColor(color) }
                        .compress(Bitmap.CompressFormat.PNG, 100, output)
                    output.toByteArray()
                }
                return MockResponse().setHeader("Content-Type", "image/png").setBody(Buffer().write(bytes))
            }
        }
        server.start()
        val loader = ImageLoader.Builder(context).artworkCacheDefaults()
            .eventListener(object : EventListener {
                override fun onStart(request: ImageRequest) { starts.incrementAndGet() }
            }).build()
        val generation = mutableLongStateOf(0L)
        val missingURL = mutableStateOf(server.url("/missing").toString())
        val missing = AtomicReference<Bitmap?>()
        val successful = AtomicReference<Bitmap?>()
        try {
            compose.setContent {
                CompositionLocalProvider(LocalArtworkRetryGeneration provides generation.longValue) {
                    val failedBitmap = rememberArtworkBitmap(missingURL.value, imageLoader = loader)
                    val goodBitmap = rememberArtworkBitmap(server.url("/good").toString(), imageLoader = loader)
                    SideEffect { missing.set(failedBitmap); successful.set(goodBitmap) }
                }
            }
            compose.waitUntil(10_000) { successful.get() != null && server.requestCount == 2 }
            compose.waitForIdle()
            assertNull(missing.get())
            assertEquals(2, starts.get())
            val original = successful.get()
            recovered.set(true)
            compose.runOnIdle { generation.longValue++ }
            compose.waitUntil(10_000) { missing.get() != null }
            assertSame(original, successful.get())
            assertEquals(3, starts.get())
            // Another foreground/connectivity event must leave both successes alone.
            compose.runOnIdle { generation.longValue++ }
            compose.waitForIdle()
            assertEquals(3, starts.get())
            // A changed URL is a new image and must replace the displayed bitmap.
            compose.runOnIdle { missingURL.value = server.url("/replacement").toString() }
            compose.waitUntil(10_000) { missing.get()?.getPixel(0, 0) == Color.BLUE }
            assertEquals(4, starts.get())
        } finally {
            loader.shutdown()
            server.shutdown()
        }
    }
}
