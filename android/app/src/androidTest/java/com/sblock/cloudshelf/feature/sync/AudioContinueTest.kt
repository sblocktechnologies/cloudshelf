package com.sblock.cloudshelf.feature.sync

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaFile
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import com.sblock.cloudshelf.feature.music.MusicPlayerService
import org.junit.Assert.*
import kotlinx.coroutines.flow.first
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.UUID
import java.util.concurrent.TimeUnit

@RunWith(AndroidJUnit4::class)
class AudioContinueTest {
    private val fixtureLibrary = "audio-continue-fixtures"

    /** The music service plays catalog tracks by id, so a fixture track must be in the local catalog. */
    private fun seed(app: CloudShelfApplication, item: MediaItem) = kotlinx.coroutines.runBlocking {
        val file = item.files.single()
        val music = item.details as MediaDetails.Music
        app.database.catalogDao().apply {
            putLibraries(listOf(com.sblock.cloudshelf.data.local.LibraryEntity(fixtureLibrary, "Audio fixtures", "music")))
            putItems(listOf(com.sblock.cloudshelf.data.local.MediaItemEntity(item.id, fixtureLibrary, "music", item.title, item.sortTitle, null, null, null, null)))
            putFiles(listOf(com.sblock.cloudshelf.data.local.MediaFileEntity(file.id, item.id, file.role, file.order, file.relativePath, file.name, file.mediaType, file.size, file.sha256, file.contentUrl, file.localUri)))
            putMusic(listOf(com.sblock.cloudshelf.data.local.MusicEntity(item.id, music.artist, null, music.artistId, music.album, null, music.albumId, null, 1, 1, 1, 1, null, null, "", music.durationSeconds, null)))
        }
        // Wait until the catalog the service reads has the track.
        app.repository.allItems.first { items -> items.any { it.id == item.id } }
    }

    private fun unseed(app: CloudShelfApplication, item: MediaItem) = kotlinx.coroutines.runBlocking {
        app.database.catalogDao().apply { clearFiles(item.id); clearMusic(item.id); removeAllItems(fixtureLibrary) }
    }

    @Test fun changedRemoteEditionCannotPublishAFalseZero() = rejectedSourcePreservesProgress(412)
    @Test fun redirectsDoNotReceiveCredentialsOrPublishProgress() = rejectedSourcePreservesProgress(302)
    @Test fun aPreviouslyReadySourceCannotPublishZeroWhenReprepareIsRejected() = rejectedSourcePreservesProgress(412, previouslyReady = true)

    @androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
    private fun rejectedSourcePreservesProgress(status: Int, previouslyReady: Boolean = false) {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val app = ApplicationProvider.getApplicationContext<CloudShelfApplication>()
        val preferences = app.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE)
        val oldUrl = preferences.getString("server_url", null)
        val key = progressSyncPreferenceKey("https://audio-fixture.invalid")
        val had = preferences.contains(key); val enabled = preferences.getBoolean(key, false)
        preferences.edit().putString("server_url", "https://audio-fixture.invalid").putBoolean(key, false).commit()
        var controller: MediaController? = null
        fun main(block: () -> Unit) = instrumentation.runOnMainSync(block)
        okhttp3.mockwebserver.MockWebServer().use { server ->
            server.start()
            val reject = java.util.concurrent.atomic.AtomicBoolean(!previouslyReady)
            val media = instrumentation.context.assets.open("playback/simple.mkv").use { it.readBytes() }
            server.dispatcher = object : okhttp3.mockwebserver.Dispatcher() {
                override fun dispatch(request: okhttp3.mockwebserver.RecordedRequest) = if (reject.get()) okhttp3.mockwebserver.MockResponse().setResponseCode(status)
                    .setHeader("Location", "http://127.0.0.1:1/must-not-follow").setBody("Fixture rejects this source")
                else okhttp3.mockwebserver.MockResponse().setHeader("Content-Type", "video/x-matroska").setBody(okio.Buffer().write(media))
            }
            val id = "audio-revision-${UUID.randomUUID()}"; val hash = sha256(media)
            val details = MediaDetails.Music("Fixture", null, "fixture", "Fixture", null, "fixture", null, 1, 1, 1, 1, null, null, emptyList(), 12.0, "fixture")
            val item = MediaItem(id, "fixture", MediaKind.MUSIC, "Fixture", "Fixture", null, null, emptyMap(),
                listOf(MediaFile("file", "primary", 0, "fixture.mkv", "fixture.mkv", "video/x-matroska", 1, hash, server.url("/fixture.mkv").toString())), details)
            try {
                check(app.progressSync.origin() == "https://audio-fixture.invalid") { "Run audio fixtures in their own instrumentation process." }
                seed(app, item)
                if (!previouslyReady) app.progressSync.session().save(id, hash, "audio", org.json.JSONObject().put("position", 6).put("duration", 12).put("completed", false))
                main { MusicPlayerService.play(app, listOf(item), id) }
                var future: com.google.common.util.concurrent.ListenableFuture<MediaController>? = null
                main { future = MediaController.Builder(app, SessionToken(app, ComponentName(app, MusicPlayerService::class.java))).buildAsync() }
                controller = future!!.get(10, TimeUnit.SECONDS)
                if (previouslyReady) {
                    var ready = false
                    val readyDeadline = System.currentTimeMillis() + 10000
                    while (!ready && System.currentTimeMillis() < readyDeadline) { main { ready = controller!!.playbackState == androidx.media3.common.Player.STATE_READY }; Thread.sleep(50) }
                    assertTrue("The first source must really prepare", ready)
                    main { controller!!.pause(); controller!!.seekTo(6000) }
                    val saveDeadline = System.currentTimeMillis() + 5000
                    while ((app.progressSync.session().local(id, hash, "audio")?.getJSONObject("locator")?.getDouble("position") ?: -1.0) !in 5.99..6.01 && System.currentTimeMillis() < saveDeadline) Thread.sleep(50)
                    assertEquals(6.0, app.progressSync.session().local(id, hash, "audio")!!.getJSONObject("locator").getDouble("position"), 0.01)
                    reject.set(true)
                    main { controller!!.stop(); controller!!.seekTo(0); controller!!.prepare(); controller!!.play() }
                }
                var error: Throwable? = null
                val deadline = System.currentTimeMillis() + 10000
                while (error == null && System.currentTimeMillis() < deadline) { main { error = controller!!.playerError }; Thread.sleep(50) }
                assertNotNull("The rejected source must fail playback; requests=${server.requestCount}", error)
                val request = server.takeRequest(5, TimeUnit.SECONDS)!!
                assertEquals("\"sha256-$hash\"", request.getHeader("If-Match"))
                assertTrue("An unrelated source must not receive the server credential", request.getHeader("Authorization") == null)
                assertEquals("Reject the HTTP response, not a redirected connection failure", androidx.media3.common.PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS, (error as androidx.media3.common.PlaybackException).errorCode)
                main { controller!!.release(); controller = null; app.stopService(Intent(app, MusicPlayerService::class.java)) }
                Thread.sleep(250)
                assertEquals(6.0, app.progressSync.session().local(id, hash, "audio")!!.getJSONObject("locator").getDouble("position"), 0.01)
            } finally {
                main { controller?.release(); app.stopService(Intent(app, MusicPlayerService::class.java)) }
                unseed(app, item)
                preferences.edit().also { if (oldUrl == null) it.remove("server_url") else it.putString("server_url", oldUrl) }
                    .also { if (had) it.putBoolean(key, enabled) else it.remove(key) }.commit()
            }
        }
    }
    @Test fun positionSurvivesServiceCloseAndOrdinaryPlayStillStartsAtZero() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val app = ApplicationProvider.getApplicationContext<CloudShelfApplication>()
        val preferences = app.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE)
        val oldUrl = preferences.getString("server_url", null)
        val syncKey = progressSyncPreferenceKey("https://audio-fixture.invalid")
        val hadEnabled = preferences.contains(syncKey); val enabled = preferences.getBoolean(syncKey, false)
        // This test never uses a live catalog or server. Missing catalog history
        // is rejected locally, and the media source is this test's private copy.
        preferences.edit().putString("server_url", "https://audio-fixture.invalid").putBoolean(syncKey, false).commit()
        val id = "audio-fixture-${UUID.randomUUID()}"
        val file = File(app.noBackupFilesDir, "$id.mkv")
        instrumentation.context.assets.open("playback/simple.mkv").use { input -> file.outputStream().use(input::copyTo) }
        val hash = sha256(file.readBytes())
        val details = MediaDetails.Music("Fixture", null, "fixture", "Fixture", null, "fixture", null, 1, 1, 1, 1, null, null, emptyList(), 12.021, "fixture")
        val item = MediaItem(id, "fixture", MediaKind.MUSIC, "Fixture", "Fixture", null, null, emptyMap(),
            listOf(MediaFile("file", "primary", 0, "fixture.mkv", "fixture.mkv", "video/x-matroska", file.length(), hash, "", Uri.fromFile(file).toString())), details)
        var controller: MediaController? = null
        fun main(block: () -> Unit) = instrumentation.runOnMainSync(block)
        fun await(predicate: () -> Boolean) { repeat(100) { if (predicate()) return; Thread.sleep(50) }; fail("Audio fixture condition was not reached") }
        try {
            check(app.progressSync.origin() == "https://audio-fixture.invalid") { "Run this fixture in a fresh instrumentation process, never against another initialized server profile." }
            seed(app, item)
            main { MusicPlayerService.play(app, listOf(item), id) }
            var future: com.google.common.util.concurrent.ListenableFuture<MediaController>? = null
            main { future = MediaController.Builder(app, SessionToken(app, ComponentName(app, MusicPlayerService::class.java))).buildAsync() }
            controller = future!!.get(10, TimeUnit.SECONDS)
            await { var ready = false; main { ready = controller!!.duration > 0 }; ready }
            main { controller!!.pause(); controller!!.seekTo(4000) }
            await { app.progressSync.session().local(id, hash, "audio")?.getJSONObject("locator")?.optDouble("position")?.let { it in 3.9..4.1 } == true }
            main { controller!!.release(); controller = null; app.stopService(Intent(app, MusicPlayerService::class.java)) }
            Thread.sleep(250)
            val scope = app.progressSync.session().scope
            val restarted = SyncOutbox(File(app.noBackupFilesDir, "sync-outbox"), scope)
            val saved = restarted.localRecords(id, "audio", hash).single().getJSONObject("locator").getDouble("position")
            assertEquals(4.0, saved, 0.1)
            main { MusicPlayerService.play(app, listOf(item), id, (saved * 1000).toLong()) }
            main { future = MediaController.Builder(app, SessionToken(app, ComponentName(app, MusicPlayerService::class.java))).buildAsync() }
            controller = future!!.get(10, TimeUnit.SECONDS)
            await { var ready = false; main { ready = controller!!.duration > 0 && controller!!.currentPosition >= 3900 }; ready }
            main { controller!!.pause(); MusicPlayerService.play(app, listOf(item), id) }
            await { var zero = false; main { zero = controller!!.currentPosition < 1000 }; zero }
        } finally {
            main { controller?.release(); app.stopService(Intent(app, MusicPlayerService::class.java)) }
            Thread.sleep(250)
            unseed(app, item)
            file.delete()
            preferences.edit().also { if (oldUrl == null) it.remove("server_url") else it.putString("server_url", oldUrl) }.also { if (hadEnabled) it.putBoolean(syncKey, enabled) else it.remove(syncKey) }.commit()
        }
    }
}
