package com.sblock.cloudshelf.feature.video

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.data.local.LibraryEntity
import com.sblock.cloudshelf.data.local.MediaItemEntity
import com.sblock.cloudshelf.feature.sync.progressSyncPreferenceKey
import com.sblock.cloudshelf.feature.sync.sha256
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.*
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.util.UUID
import java.util.concurrent.TimeUnit

@RunWith(AndroidJUnit4::class)
@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
class VideoContinueRevisionTest {
    @Test fun directFallbackChangedDescriptorAndReprepareKeepTheSelectedEdition() = runBlocking {
        assertTrue("Existing emulator only", Build.HARDWARE in setOf("ranchu", "goldfish"))
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val app = ApplicationProvider.getApplicationContext<CloudShelfApplication>()
        fun main(block: () -> Unit) = instrumentation.runOnMainSync(block)
        fun await(label: String, predicate: () -> Boolean) {
            repeat(200) { if (predicate()) return; Thread.sleep(50) }; fail(label)
        }
        val preferences = app.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE)
        val oldUrl = preferences.getString("server_url", null)
        val queue = app.getSharedPreferences("cloudshelf_video_playback", Context.MODE_PRIVATE)
        val oldQueue = queue.getString("queue", null)
        val media = instrumentation.context.assets.open("playback/simple.mkv").use { it.readBytes() }
        val hash = sha256(media); val newHash = sha256("new-edition".toByteArray())
        val library = "video-revision-${UUID.randomUUID()}"
        var controller: MediaController? = null
        MockWebServer().use { server ->
            server.start()
            val origin = server.url("/").toString().trimEnd('/')
            val syncKey = progressSyncPreferenceKey(origin)
            preferences.edit().putString("server_url", origin).putBoolean(syncKey, false).commit()
            try {
                check(app.progressSync.origin().trimEnd('/') == origin) { "Run video revision tests in a fresh instrumentation process." }
                app.database.catalogDao().putLibraries(listOf(LibraryEntity(library, "Disposable video revision", "anime")))
                for (mode in listOf("direct", "fallback", "changed-descriptor", "reprepare", "redirect")) {
                    val id = "$library-$mode"
                    app.database.catalogDao().putItems(listOf(MediaItemEntity(id, library, "anime", "Fixture", "Fixture", null, null, null, null)))
                    app.videoStateRepository.saveLocal(id, hash, 6.0, 12.0, false)
                    val before = app.progressSync.session().local(id, hash, "video")!!.toString()
                    val changed = java.util.concurrent.atomic.AtomicBoolean(mode != "reprepare")
                    val requests = java.util.concurrent.CopyOnWriteArrayList<RecordedRequest>()
                    server.dispatcher = object : Dispatcher() {
                        override fun dispatch(request: RecordedRequest): MockResponse {
                            requests += request
                            if (request.path?.endsWith("/playback") == true) {
                                if (mode == "fallback") return MockResponse().setResponseCode(503)
                                val descriptor = JSONObject().put("fileSha256", if (mode == "changed-descriptor") newHash else hash)
                                    .put("directUrl", server.url("/direct").toString()).put("directMediaType", "video/x-matroska")
                                return MockResponse().setBody(JSONObject().put("data", descriptor).toString())
                            }
                            if (request.path in listOf("/direct", "/fallback")) {
                                if (mode == "redirect") return MockResponse().setResponseCode(302).setHeader("Location", server.url("/must-not-follow"))
                                val expected = "\"sha256-${if (changed.get()) newHash else hash}\""
                                // Normal HTTP semantics: an unpinned old client receives bytes.
                                if (request.getHeader("If-Match")?.let { it != expected } == true) return MockResponse().setResponseCode(412)
                                return MockResponse().setHeader("Content-Type", "video/x-matroska").setBody(okio.Buffer().write(media))
                            }
                            return MockResponse().setResponseCode(503)
                        }
                    }
                    main {
                        VideoPlayerService.play(app, arrayListOf(id), arrayListOf(server.url("/fallback").toString()), arrayListOf("Fixture"), arrayListOf("Fixture"), arrayListOf(hash), doubleArrayOf(12.0), 0, 6000)
                    }
                    var future: com.google.common.util.concurrent.ListenableFuture<MediaController>? = null
                    main { future = MediaController.Builder(app, SessionToken(app, ComponentName(app, VideoPlayerService::class.java))).buildAsync() }
                    controller = future!!.get(10, TimeUnit.SECONDS)
                    if (mode == "reprepare") {
                        await("The original edition must really prepare") { var ready = false; main { ready = controller!!.playbackState == Player.STATE_READY }; ready }
                        main { controller!!.pause() }
                        Thread.sleep(250)
                        app.videoStateRepository.saveLocal(id, hash, 6.0, 12.0, false)
                        changed.set(true)
                        main { controller!!.stop(); controller!!.seekTo(0); controller!!.prepare(); controller!!.play() }
                    }
                    await("Changed source must fail in mode $mode") { var failed = false; main { failed = controller!!.playerError != null }; failed }
                    val sourceRequests = requests.filter { it.path in listOf("/direct", "/fallback") }
                    assertTrue(sourceRequests.isNotEmpty())
                    assertTrue("Every source load must pin the selected edition", sourceRequests.all { it.getHeader("If-Match") == "\"sha256-$hash\"" })
                    assertTrue(requests.none { it.path == "/must-not-follow" })
                    if (mode in listOf("fallback", "changed-descriptor")) assertTrue(sourceRequests.all { it.path == "/fallback" })
                    main { controller!!.release(); controller = null; app.stopService(Intent(app, VideoPlayerService::class.java)) }
                    Thread.sleep(300)
                    assertEquals(6.0, app.database.videoStateDao().state(id)!!.positionSeconds, 0.01)
                    assertEquals(hash, app.database.videoStateDao().state(id)!!.fileSha256)
                    assertEquals(6.0, app.progressSync.session().local(id, hash, "video")!!.getJSONObject("locator").getDouble("position"), 0.01)
                    if (mode != "reprepare") assertEquals("No replacement checkpoint after a failed Continue", before, app.progressSync.session().local(id, hash, "video")!!.toString())
                    assertNull(app.progressSync.session().local(id, newHash, "video"))
                    println("VIDEO_REVISION: $mode pinned ${sourceRequests.size} source requests; prior checkpoint retained")
                }
            } finally {
                main { controller?.release(); app.stopService(Intent(app, VideoPlayerService::class.java)) }
                Thread.sleep(300)
                app.database.catalogDao().removeAllItems(library)
                preferences.edit().remove(syncKey).also { if (oldUrl == null) it.remove("server_url") else it.putString("server_url", oldUrl) }.commit()
                queue.edit().also { if (oldQueue == null) it.remove("queue") else it.putString("queue", oldQueue) }.commit()
            }
        }
    }
}
