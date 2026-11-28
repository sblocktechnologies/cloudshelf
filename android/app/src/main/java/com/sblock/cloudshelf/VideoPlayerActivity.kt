package com.sblock.cloudshelf

import com.sblock.cloudshelf.ui.theme.applySavedWindowTheme
import com.sblock.cloudshelf.ui.chrome.openShelf
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.navigationBarsIgnoringVisibility
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.windowInsetsPadding
import android.app.PictureInPictureParams
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.util.Rational
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.ui.Alignment
import androidx.media3.session.SessionCommand
import com.sblock.cloudshelf.feature.video.VideoTrackController
import com.sblock.cloudshelf.feature.video.VideoPlaybackControls
import com.sblock.cloudshelf.feature.video.VideoShareProvider
import android.app.AlertDialog
import android.content.ClipData
import android.net.Uri
import androidx.compose.material3.Surface
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.lifecycleScope
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import androidx.media3.ui.PlayerView
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.feature.video.VideoPlayerService
import com.sblock.cloudshelf.ui.theme.CloudShelfTheme
import kotlinx.coroutines.launch

@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
class VideoPlayerActivity : ComponentActivity() {
    private var controller by mutableStateOf<MediaController?>(null)
    private var controllerFuture: com.google.common.util.concurrent.ListenableFuture<MediaController>? = null
    private var playRequested = false
    private var snapshot by mutableStateOf("{}")
    private var inPip by mutableStateOf(false)
    /** The player's own controls are on screen, so the bar is too. */
    private var controlsShown by mutableStateOf(true)
    private var tracksRequests by mutableStateOf(0)
    private var statusRequests by mutableStateOf(0)
    private var handingOff = false

    override fun onCreate(savedInstanceState: Bundle?) {
        // The saved theme from the window's first frame: no flash of Android's colours on a cold start.
        applySavedWindowTheme()
        super.onCreate(savedInstanceState)
        DisplayRotationPreferences.apply(this)
        val token = SessionToken(this, android.content.ComponentName(this, VideoPlayerService::class.java))
        controllerFuture = MediaController.Builder(this, token).setListener(object : MediaController.Listener {
            override fun onExtrasChanged(controller: MediaController, extras: Bundle) { snapshot = extras.getString(VideoTrackController.SNAPSHOT, "{}") }
        }).buildAsync().also { future ->
            future.addListener({
                runCatching { future.get() }.onSuccess { connected ->
                    controller = connected
                    snapshot = connected.sessionExtras.getString(VideoTrackController.SNAPSHOT, "{}")
                    if (!playRequested && connected.mediaItemCount == 0) startPlayback()
                }
            }, ContextCompat.getMainExecutor(this))
        }
        if (savedInstanceState == null) startPlayback()
        setContent {
            CloudShelfTheme {
                // The bar and panels wear the app theme. The picture always sits on black.
                Surface(Modifier.fillMaxSize(), color = androidx.compose.ui.graphics.Color.Black) {
                    Box(Modifier.fillMaxSize()) {
                        // The picture keeps clear of where the bar comes and goes, so showing it never resizes the video.
                        @OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
                        val barSpace = if (inPip) Modifier else Modifier
                            .windowInsetsPadding(WindowInsets.navigationBarsIgnoringVisibility.only(WindowInsetsSides.Bottom))
                            .padding(bottom = com.sblock.cloudshelf.ui.chrome.BAR_HEIGHT)
                        AndroidView(
                            modifier = Modifier.fillMaxSize().then(barSpace),
                            factory = { context -> PlayerView(context).apply {
                                useController = true; keepScreenOn = true
                                setShowBuffering(PlayerView.SHOW_BUFFERING_ALWAYS)
                                setErrorMessageProvider { error -> android.util.Pair(error.errorCode, com.sblock.cloudshelf.feature.video.playbackErrorMessage(error.errorCode)) }
                                findViewById<android.view.View>(androidx.media3.ui.R.id.exo_settings)?.visibility = android.view.View.GONE
                                setControllerVisibilityListener(PlayerView.ControllerVisibilityListener { visibility -> controlsShown = visibility == android.view.View.VISIBLE })
                            } },
                            update = { it.player = controller },
                        )
                        if (!inPip) VideoPlaybackControls(snapshot, command = { args -> controller?.sendCustomCommand(SessionCommand(VideoTrackController.COMMAND, Bundle.EMPTY), args) }, external = ::openExternal,
                            modifier = Modifier.align(Alignment.TopCenter).fillMaxWidth().statusBarsPadding(),
                            tracksRequests = tracksRequests, statusRequests = statusRequests)
                        // The same bar as everywhere else, on screen with the player's own controls: Shelf,
                        // then this screen's settings (audio and subtitles) and More (source, retry, another player).
                        if (!inPip && controlsShown) com.sblock.cloudshelf.ui.chrome.ShelfBar(
                            onShelf = { openShelf(); finish() },
                            onDisplay = { tracksRequests++ },
                            displayLabel = "Tracks",
                            onMore = { statusRequests++ },
                            modifier = Modifier.align(Alignment.BottomCenter),
                        )
                    }
                }
            }
        }
    }

    private fun startPlayback() {
        if (playRequested) return
        playRequested = true
        lifecycleScope.launch {
            val ids = intent.getStringArrayListExtra(EXTRA_IDS).orEmpty()
            val start = intent.getIntExtra(EXTRA_START, 0).coerceIn(0, (ids.size - 1).coerceAtLeast(0))
            val state = ids.getOrNull(start)?.let { (application as CloudShelfApplication).database.videoStateDao().state(it) }
            val hashes = intent.getStringArrayListExtra(EXTRA_HASHES).orEmpty()
            val checkpoint = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                val id = ids.getOrNull(start); val hash = hashes.getOrNull(start)
                val sync = (application as CloudShelfApplication).progressSync
                runCatching { sync.refresh() }
                if (id == null || hash == null) null else sync.session().resolved(id, hash.lowercase(), "video")?.getJSONObject("locator")
            }
            val resume = if (checkpoint != null) {
                if (checkpoint.optBoolean("completed")) 0L else (checkpoint.getDouble("position") * 1000).toLong().coerceAtLeast(0)
            } else state?.takeIf { !it.completed && it.fileSha256.equals(hashes.getOrNull(start), true) }?.positionSeconds?.times(1000)?.toLong() ?: 0L
            VideoPlayerService.play(this@VideoPlayerActivity, ArrayList(ids), ArrayList(intent.getStringArrayListExtra(EXTRA_URLS).orEmpty()), ArrayList(intent.getStringArrayListExtra(EXTRA_TITLES).orEmpty()), ArrayList(intent.getStringArrayListExtra(EXTRA_SERIES).orEmpty()), ArrayList(hashes), (intent.getDoubleArrayExtra(EXTRA_DURATIONS) ?: doubleArrayOf()), start, resume)
        }
    }

    private fun openExternal() {
        val connected = controller ?: return
        val item = connected.currentMediaItem ?: return
        // MediaController can omit localConfiguration. Use the original local queue URI only for this item.
        val ids = intent.getStringArrayListExtra(EXTRA_IDS).orEmpty()
        val index = ids.indexOf(item.mediaId)
        val raw = intent.getStringArrayListExtra(EXTRA_URLS)?.getOrNull(index)
        val source = raw?.let(Uri::parse)
        if (source?.scheme !in setOf("file", "content")) {
            AlertDialog.Builder(this).setTitle("External playback")
                .setMessage("Remote handoff is not available: generic players cannot safely receive CloudShelf bearer headers. Use a local copy opened with a compatible player. No token will be placed in a URL.").setPositiveButton("OK", null).show()
            return
        }
        AlertDialog.Builder(this).setTitle("Open in another player?")
            .setMessage("Use a compatible installed player, such as VLC. Format and ASS fidelity depend on that player and version. CloudShelf will pause and keep its position. Track choice, start position, sidecars and returned watch progress are not transferred.")
            .setNegativeButton("Cancel", null).setPositiveButton("Choose player") { _, _ ->
                val wasPlaying = connected.playWhenReady
                runCatching {
                    val mime = when (source!!.lastPathSegment?.substringAfterLast('.')?.lowercase()) { "mkv" -> "video/x-matroska"; "webm" -> "video/webm"; else -> "video/*" }
                    val uri = if (source.scheme == "file") VideoShareProvider.grant(this, source, mime) else source
                    contentResolver.openFileDescriptor(uri, "r")?.use { } ?: error("Unreadable source")
                    val view = Intent(Intent.ACTION_VIEW).setDataAndType(uri, mime).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        .apply { clipData = ClipData.newRawUri("Video", uri) }
                    connected.pause()
                    handingOff = true
                    startActivity(Intent.createChooser(view, "Open video"))
                }.onFailure {
                    handingOff = false
                    connected.playWhenReady = wasPlaying
                    AlertDialog.Builder(this).setMessage("No compatible player or readable local grant. CloudShelf is still available.").setPositiveButton("OK", null).show()
                }
            }.show()
    }

    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: android.content.res.Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        inPip = isInPictureInPictureMode
    }

    override fun onResume() { super.onResume(); handingOff = false }

    override fun onStop() {
        if (!isChangingConfigurations && !(Build.VERSION.SDK_INT >= 26 && isInPictureInPictureMode)) controller?.pause()
        super.onStop()
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (!handingOff && Build.VERSION.SDK_INT >= 26 && controller?.isPlaying == true) {
            enterPictureInPictureMode(PictureInPictureParams.Builder().setAspectRatio(Rational(16, 9)).build())
        }
    }

    override fun onDestroy() {
        controller?.release()
        controllerFuture?.takeIf { !it.isDone }?.cancel(true)
        super.onDestroy()
    }

    companion object {
        private const val EXTRA_IDS = "ids"
        private const val EXTRA_URLS = "urls"
        private const val EXTRA_TITLES = "titles"
        private const val EXTRA_SERIES = "series"
        private const val EXTRA_HASHES = "hashes"
        private const val EXTRA_START = "start"
        private const val EXTRA_DURATIONS = "durations"

        fun intent(context: Context, selected: MediaItem, episodes: List<MediaItem>): Intent {
            val playable = (episodes + selected).distinctBy { it.id }.filter { it.details is MediaDetails.Anime && it.primaryFile != null }
                .sortedWith(compareBy({ (it.details as MediaDetails.Anime).season }, { (it.details as MediaDetails.Anime).episode }, { it.sortTitle }))
            return Intent(context, VideoPlayerActivity::class.java)
                .putStringArrayListExtra(EXTRA_IDS, ArrayList(playable.map { it.id }))
                .putStringArrayListExtra(EXTRA_URLS, ArrayList(playable.map { it.primaryFile!!.localUri ?: it.primaryFile!!.contentUrl }))
                .putStringArrayListExtra(EXTRA_TITLES, ArrayList(playable.map { it.title }))
                .putStringArrayListExtra(EXTRA_SERIES, ArrayList(playable.map { (it.details as MediaDetails.Anime).series }))
                .putStringArrayListExtra(EXTRA_HASHES, ArrayList(playable.map { it.primaryFile!!.sha256 }))
                .putExtra(EXTRA_DURATIONS, playable.map { (it.details as MediaDetails.Anime).durationSeconds ?: 0.0 }.toDoubleArray())
                .putExtra(EXTRA_START, playable.indexOfFirst { it.id == selected.id }.coerceAtLeast(0))
        }
    }
}
