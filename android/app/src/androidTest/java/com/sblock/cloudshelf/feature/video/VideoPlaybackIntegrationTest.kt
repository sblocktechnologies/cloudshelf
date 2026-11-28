package com.sblock.cloudshelf.feature.video

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.os.Bundle
import androidx.annotation.OptIn
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.media3.common.C
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.session.MediaController
import androidx.media3.session.SessionCommand
import androidx.media3.session.SessionToken
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.sblock.cloudshelf.VideoPlayerActivity
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import okio.Buffer
import org.json.JSONArray
import org.json.JSONObject
import org.junit.*
import org.junit.Assert.*
import org.junit.runner.RunWith
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.TimeUnit

@RunWith(AndroidJUnit4::class)
@OptIn(UnstableApi::class)
class VideoPlaybackIntegrationTest {
    @get:Rule val compose = createEmptyComposeRule()
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = ApplicationProvider.getApplicationContext<Context>()
    private lateinit var server: MockWebServer
    private var controller: MediaController? = null
    private var scenario: ActivityScenario<VideoPlayerActivity>? = null
    private val originals = mutableMapOf<Pair<String, String>, String?>()
    private val id = "playback-review-item"
    private val series = "playback-review-series"
    private val output get() = File(context.getExternalFilesDir(null), "playback-review").apply { mkdirs() }
    private var sourceBytes = ByteArray(0)
    private var descriptor = JSONObject()
    @Volatile private var sourceStatus = 200
    @Volatile private var subtitleStatus = 200
    @Volatile private var redirect: String? = null

    @Before fun setup() {
        // This test modifies only an emulator's test app state. Reject physical devices.
        assertTrue("Emulator required", Build.HARDWARE in setOf("ranchu", "goldfish"))
        context.stopService(Intent(context, VideoPlayerService::class.java))
        server = MockWebServer()
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse = when {
                request.path?.endsWith("/playback") == true -> MockResponse().setBody(JSONObject().put("data", descriptor).toString()).setHeader("Content-Type", "application/json")
                request.path == "/video" -> {
                    val target = redirect
                    if (target != null) MockResponse().setResponseCode(302).setHeader("Location", target)
                    else if (sourceStatus != 200) MockResponse().setResponseCode(sourceStatus)
                    else rangeResponse(request, sourceBytes)
                }
                request.path == "/sidecar" -> if (subtitleStatus != 200) MockResponse().setResponseCode(subtitleStatus) else MockResponse().setBody("not a valid subtitle").setHeader("Content-Type", "text/x-ssa")
                else -> MockResponse().setResponseCode(404)
            }
        }
        server.start()
        preserve("cloudshelf_settings", "server_url"); preserve("cloudshelf_settings", "access_token")
        preserve("cloudshelf_video_playback", "queue"); preserve("video_track_preferences", "languages")
        for (kind in listOf("audio", "text")) {
            preserve("video_track_preferences", "item:$id:$kind"); preserve("video_track_preferences", "series:$series:$kind")
            preserve("video_track_preferences", "item:$id-next:$kind")
        }
        context.getSharedPreferences("cloudshelf_settings", 0).edit().putString("server_url", server.url("/").toString()).putString("access_token", "test-only-token").commit()
        context.getSharedPreferences("video_track_preferences", 0).edit().putString("languages", JSONObject().put("audio", "").put("subtitles", "fr").put("understood", "fr").put("automaticForced", true).toString()).commit()
    }
    private fun preserve(file: String, key: String) {
        val prefs = context.getSharedPreferences(file, 0)
        originals[file to key] = prefs.getString(key, null)
        if (file == "video_track_preferences" && key != "languages") prefs.edit().remove(key).commit()
    }
    @After fun cleanup() {
        scenario?.close()
        onMain { controller?.release(); controller = null }
        context.stopService(Intent(context, VideoPlayerService::class.java))
        Thread.sleep(300)
        originals.forEach { (key, value) -> context.getSharedPreferences(key.first, 0).edit().apply { if (value == null) remove(key.second) else putString(key.second, value) }.commit() }
        server.shutdown()
    }

    @Test fun servicePickerOffManualSeekRetryAndRecreationWithNativeTracks() {
        val file = synthetic()
        launch(file.toURI().toString(), descriptor, queue = true)
        await("five source tracks") { snapshot().tracks().size == 5 && snapshot().tracks().none { it.optString("id").startsWith("runtime:") } }
        await("ready") { onMain { controller!!.playbackState == Player.STATE_READY } }
        onMain { controller!!.pause() }
        choose("text", "off", seriesChoice = true)
        await("true Off") { onMain { controller!!.trackSelectionParameters.disabledTrackTypes.contains(C.TRACK_TYPE_TEXT) } }
        choose("text", "manual", "text:5", true)
        await("forced selected") { selected("text:5") }
        choose("text", "manual", "text:4", true)
        await("SDH selected") { selected("text:4") }
        onMain { controller!!.pause(); controller!!.seekTo(5_000) }
        await("seek") { onMain { controller!!.currentPosition in 4_500..5_500 } }
        assertTrue(selected("text:4"))
        command("retry")
        await("retry ready and selected") { selected("text:4") && onMain { controller!!.playbackState == Player.STATE_READY } }
        assertFalse(onMain { controller!!.playWhenReady })
        assertTrue(onMain { controller!!.currentPosition in 4_500..5_500 })
        scenario!!.recreate()
        await("recreated controller retains choice") { selected("text:4") }
        onMain { controller!!.seekToNextMediaItem() }
        await("next item semantic choice") { snapshot().optString("item") == "$id-next" && selected("text:4") }
        assertFalse(onMain { controller!!.playWhenReady })
        // Source rows include the forced track, unlike the stock subtitle picker.
        compose.onNodeWithText("Tracks").performClick()
        compose.onNodeWithText("Off (including forced)").assertExists()
        compose.onNode(hasScrollAction()).performScrollToNode(hasText("Signs/Songs", substring = true))
        compose.onNodeWithText("Signs/Songs", substring = true).assertExists()
        screenshot("synthetic-picker")
        compose.onNodeWithText("Languages").performClick()
        compose.onNodeWithText("Playback languages").assertExists()
        screenshot("language-preferences")
        compose.onNodeWithText("Cancel", useUnmergedTree = true).performClick()
        compose.onNodeWithText("Done").performClick()
        output.resolve("synthetic-snapshot.json").writeText(snapshot().toString(2))
    }

    @Test fun remoteAuthFailureRetryAndCrossOriginRedirectNeverTranscode() {
        synthetic()
        sourceStatus = 401
        launch(server.url("/video").toString(), descriptor)
        await("authentication error") { snapshot().optString("failure").contains("Authentication failed") }
        onMain { controller!!.pause() }
        sourceStatus = 200
        command("retry")
        await("retry succeeds") { onMain { controller!!.playbackState == Player.STATE_READY } }
        assertFalse(onMain { controller!!.playWhenReady })
        val requests = mutableListOf<RecordedRequest>()
        while (true) requests += server.takeRequest(100, TimeUnit.MILLISECONDS) ?: break
        assertTrue(requests.filter { it.path == "/video" }.all { it.getHeader("Authorization") == "Bearer test-only-token" })
        assertTrue(requests.none { it.path.orEmpty().contains("/hls/") })
        MockWebServer().use { other ->
            other.dispatcher = object : Dispatcher() { override fun dispatch(request: RecordedRequest) = rangeResponse(request, sourceBytes) }
            other.start()
            redirect = other.url("/video").toString()
            command("retry")
            await("redirect rejected without losing the revision boundary") { onMain { controller!!.playerError != null } }
            assertEquals(0, other.requestCount)
        }
        output.resolve("remote-snapshot.json").writeText(snapshot().toString(2))
    }

    @Test fun failedSidecarIsVisibleAndNotReplacedWithConvertedCopy() {
        synthetic()
        val subtitles = descriptor.getJSONArray("subtitleStreams")
        subtitles.put(JSONObject().put("index", 6).put("external", true).put("fileId", "sidecar").put("fileSha256", "sidecar-rev").put("codec", "ass").put("title", "External release").put("language", "fra"))
        descriptor.put("sourceTextTracks", JSONArray().put(JSONObject().put("fileId", "sidecar").put("url", server.url("/sidecar").toString())))
        subtitleStatus = 404
        launch(server.url("/video").toString(), descriptor)
        await("subtitle error is visible") { snapshot().optString("failure").contains("Subtitle External release") }
        assertTrue(snapshot().tracks().any { it.optString("id") == "sidecar:sidecar" })
        assertEquals(1, snapshot().tracks().count { it.optString("title") == "External release" })
        output.resolve("sidecar-error.json").writeText(snapshot().toString(2))
    }

    @Test fun actualE01CompletePickerAndRepresentativeSeeks() {
        val file = output.resolve("E01.mkv")
        Assume.assumeTrue("Supply a read-only E01 test copy in playback-review/E01.mkv", file.isFile)
        val actual = JSONArray(instrumentation.context.assets.open("inventory.json").bufferedReader().use { it.readText() }).getJSONObject(0)
        val sha = actual.getString("revision")
        assertEquals(1_148_342_715L, file.length())
        val inventory = fromProbe(actual, sha)
        context.getSharedPreferences("video_track_preferences", 0).edit().putString("languages", JSONObject().put("audio", "").put("subtitles", "en").put("understood", "en").put("automaticForced", true).toString()).commit()
        launch(Uri.fromFile(file).toString(), inventory)
        await("all original tracks mapped") { snapshot().tracks().size == 18 && snapshot().tracks().none { it.optString("id").startsWith("runtime:") || it.optString("status") == "Not yet assessed" } }
        output.resolve("actual-initial.json").writeText(snapshot().toString(2))
        output.resolve("actual-runtime.json").writeText(onMain {
            JSONArray(controller!!.currentTracks.groups.flatMap { g -> (0 until g.length).map { i ->
                val f = g.getTrackFormat(i)
                JSONObject().put("type", g.type).put("id", f.id).put("label", f.label).put("language", f.language).put("mime", f.sampleMimeType).put("codecs", f.codecs).put("supported", g.isTrackSupported(i))
            } }).toString(2)
        })
        val videoSupported = onMain { controller!!.currentTracks.groups.filter { it.type == C.TRACK_TYPE_VIDEO }.any { it.isSupported } }
        if (!videoSupported) {
            assertTrue(snapshot().optString("failure").contains("Video format exceeds"))
            screenshot("actual-video-unsupported")
            // Test only: isolate original audio/subtitle rendering from the emulator's HEVC gap.
            // This is not an application compatibility path or a video playback claim.
            onMain { controller!!.trackSelectionParameters = controller!!.trackSelectionParameters.buildUpon().setTrackTypeDisabled(C.TRACK_TYPE_VIDEO, true).build() }
            scenario!!.onActivity { activity ->
                // Test-only viewport from the actual source format, since no decoder emits VideoSize.
                val format = controller!!.currentTracks.groups.first { it.type == C.TRACK_TYPE_VIDEO }.getTrackFormat(0)
                activity.findViewById<androidx.media3.ui.AspectRatioFrameLayout>(androidx.media3.ui.R.id.exo_content_frame)
                    ?.setAspectRatio(format.width.toFloat() * format.pixelWidthHeightRatio / format.height)
            }
        }
        assertEquals(14, snapshot().tracks().count { it.optString("kind") == "text" })
        assertEquals(4, snapshot().tracks().count { it.optString("kind") == "audio" })
        for (row in snapshot().tracks()) {
            if (!row.optBoolean("playable")) { assertTrue(row.optString("status").let { it.contains("Unsupported") || it.contains("Unavailable") }); continue }
            choose(row.getString("kind"), "manual", row.getString("id"))
            await("select ${row.getString("id")}") { selected(row.getString("id")) }
        }
        choose("audio", "manual", "audio:1")
        choose("text", "manual", "text:7")
        onMain { controller!!.seekTo(120_000); controller!!.play() }
        await("actual playback ready") { onMain { controller!!.playbackState == Player.STATE_READY && controller!!.currentPosition >= 120_000 } }
        Thread.sleep(1500)
        onMain { controller!!.pause() }
        screenshot(if (videoSupported) "actual-full-120s" else "actual-full-120s-video-disabled")
        choose("text", "manual", "text:18")
        onMain { controller!!.seekTo(120_000); controller!!.play() }
        Thread.sleep(1800)
        onMain { controller!!.pause() }
        screenshot(if (videoSupported) "actual-pgs-120s" else "actual-pgs-120s-video-disabled")
        choose("text", "off")
        await("actual Off") { onMain { controller!!.trackSelectionParameters.disabledTrackTypes.contains(C.TRACK_TYPE_TEXT) } }
        compose.onNodeWithText("Tracks").performClick()
        screenshot("actual-picker")
        compose.onNode(hasScrollAction()).performScrollToNode(hasText("English (Netflix Dub)", substring = true))
        screenshot("actual-audio-picker")
        compose.onNodeWithText("Done").performClick()
        output.resolve("actual-final.json").writeText(snapshot().toString(2))
    }

    private fun synthetic(): File {
        sourceBytes = instrumentation.context.assets.open("playback/simple.mkv").use { it.readBytes() }
        val file = File(context.cacheDir, "playback-simple.mkv").apply { writeBytes(sourceBytes) }
        val sha = MessageDigest.getInstance("SHA-256").digest(sourceBytes).joinToString("") { "%02x".format(it) }
        val probe = JSONObject(instrumentation.context.assets.open("playback/simple-probe.json").bufferedReader().use { it.readText() })
        descriptor = fromProbe(probe, sha).put("directUrl", server.url("/video").toString()).put("directMediaType", "video/x-matroska").put("textTracks", JSONArray())
        return file
    }
    private fun fromProbe(probe: JSONObject, sha: String): JSONObject {
        val result = JSONObject().put("fileId", "source").put("fileSha256", sha).put("seriesId", series)
        val audio = JSONArray(); val text = JSONArray(); val streams = probe.getJSONArray("streams")
        for (i in 0 until streams.length()) {
            val s = streams.getJSONObject(i); val kind = s.optString("codec_type")
            if (kind !in setOf("audio", "subtitle")) continue
            val tags = s.optJSONObject("tags") ?: JSONObject(); val flags = s.optJSONObject("disposition") ?: JSONObject()
            val track = JSONObject().put("index", s.getInt("index")).put("codec", s.getString("codec_name"))
                .put("title", tags.optString("title")).put("rawLanguage", tags.opt("language")).put("languageKnown", true)
                .put("default", flags.optInt("default") != 0).put("forced", flags.optInt("forced") != 0).put("dispositions", flags)
                .put("channels", s.optInt("channels")).put("channelLayout", s.optString("channel_layout"))
            if (kind == "audio") audio.put(track) else text.put(track)
        }
        return result.put("audioStreams", audio).put("subtitleStreams", text)
    }
    private fun launch(url: String, inventory: JSONObject, queue: Boolean = false) {
        val sha = inventory.getString("fileSha256")
        kotlinx.coroutines.runBlocking {
            val dao = (context.applicationContext as com.sblock.cloudshelf.CloudShelfApplication).database.catalogDao()
            dao.putLibraries(listOf(com.sblock.cloudshelf.data.local.LibraryEntity("playback-review-library", "Playback review", "anime")))
            dao.putItems(listOf(id, "$id-next").map { com.sblock.cloudshelf.data.local.MediaItemEntity(it, "playback-review-library", "anime", "Playback review", "Playback review", null, null, series, null) })
        }
        VideoInventoryStore(context).save(id, inventory.toString())
        if (queue) VideoInventoryStore(context).save("$id-next", inventory.toString())
        val ids = if (queue) arrayListOf(id, "$id-next") else arrayListOf(id)
        val intent = Intent(context, VideoPlayerActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            .putStringArrayListExtra("ids", ids).putStringArrayListExtra("urls", ArrayList(ids.map { url }))
            .putStringArrayListExtra("titles", ArrayList(ids.map { "Playback review" })).putStringArrayListExtra("series", ArrayList(ids.map { series }))
            .putStringArrayListExtra("hashes", ArrayList(ids.map { sha })).putExtra("durations", DoubleArray(ids.size) { 12.0 }).putExtra("start", 0)
        scenario = ActivityScenario.launch(intent)
        val future = onMain { MediaController.Builder(context, SessionToken(context, android.content.ComponentName(context, VideoPlayerService::class.java))).buildAsync() }
        controller = future.get(15, TimeUnit.SECONDS)
    }
    private fun choose(kind: String, mode: String, track: String = "", seriesChoice: Boolean = false) {
        val snapshot = snapshot()
        send(Bundle().apply { putString("action", "select"); putString("item", snapshot.optString("item")); putString("revision", snapshot.optString("revision")); putString("kind", kind); putString("mode", mode); putString("track", track); putBoolean("series", seriesChoice) })
    }
    private fun command(action: String) = send(Bundle().apply { putString("action", action) })
    private fun send(args: Bundle) { onMain { controller!!.sendCustomCommand(SessionCommand(VideoTrackController.COMMAND, Bundle.EMPTY), args) }.get(10, TimeUnit.SECONDS) }
    private fun snapshot(): JSONObject = onMain { JSONObject(controller!!.sessionExtras.getString(VideoTrackController.SNAPSHOT, "{}")) }
    private fun JSONObject.tracks(): List<JSONObject> = optJSONArray("tracks")?.let { a -> (0 until a.length()).map(a::getJSONObject) }.orEmpty()
    private fun selected(id: String) = snapshot().tracks().any { it.optString("id") == id && it.optBoolean("selected") }
    private fun await(label: String, predicate: () -> Boolean) {
        val end = System.currentTimeMillis() + 30_000
        while (System.currentTimeMillis() < end) { if (predicate()) return; Thread.sleep(100) }
        output.resolve("failed-snapshot.json").writeText(snapshot().toString(2))
        fail("Timed out: $label; snapshot saved")
    }
    private fun screenshot(name: String) {
        compose.waitForIdle()
        scenario?.onActivity { activity ->
            fun hideControls(view: android.view.View) {
                if (view is androidx.media3.ui.PlayerView) view.hideController()
                else if (view is android.view.ViewGroup) for (i in 0 until view.childCount) hideControls(view.getChildAt(i))
            }
            hideControls(activity.window.decorView)
        }
        instrumentation.waitForIdleSync()
        Thread.sleep(150)
        instrumentation.uiAutomation.takeScreenshot().let { bitmap -> output.resolve("$name.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }; bitmap.recycle() }
    }
    private fun <T> onMain(block: () -> T): T {
        var result: Result<T>? = null
        instrumentation.runOnMainSync { result = runCatching(block) }
        return result!!.getOrThrow()
    }
    private fun rangeResponse(request: RecordedRequest, bytes: ByteArray): MockResponse {
        val offset = request.getHeader("Range")?.substringAfter("bytes=")?.substringBefore('-')?.toIntOrNull() ?: 0
        if (offset >= bytes.size) return MockResponse().setResponseCode(416)
        return MockResponse().setResponseCode(if (request.getHeader("Range") == null) 200 else 206)
            .setHeader("Content-Type", "video/x-matroska").setHeader("Accept-Ranges", "bytes")
            .setHeader("Content-Range", "bytes $offset-${bytes.size - 1}/${bytes.size}").setBody(Buffer().write(bytes, offset, bytes.size - offset))
    }
}
