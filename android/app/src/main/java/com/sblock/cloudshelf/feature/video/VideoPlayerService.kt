package com.sblock.cloudshelf.feature.video

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.upstream.DefaultLoadErrorHandlingPolicy
import androidx.media3.session.SessionCommand
import androidx.media3.session.SessionResult
import android.os.Bundle
import android.util.Log
import androidx.media3.common.Tracks
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import com.sblock.cloudshelf.BuildConfig
import com.sblock.cloudshelf.data.api.artworkAuthorizationHeader
import okhttp3.OkHttpClient
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import com.sblock.cloudshelf.CloudShelfApplication
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONArray
import org.json.JSONObject

@OptIn(UnstableApi::class)
class VideoPlayerService : MediaSessionService() {
    private lateinit var player: ExoPlayer
    private lateinit var session: MediaSession
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val shaById = mutableMapOf<String, String>()
    private val durationById = mutableMapOf<String, Double>()
    private lateinit var tracks: VideoTrackController
    private val progressMutex = Mutex()
    private var playGeneration = 0
    private var activeItemId: String? = null
    private val readyIds = mutableSetOf<String>()
    private lateinit var activityTracker: com.sblock.cloudshelf.data.PlaybackActivityTracker

    override fun onCreate() {
        super.onCreate()
        activityTracker = com.sblock.cloudshelf.data.PlaybackActivityTracker(application as CloudShelfApplication, com.sblock.cloudshelf.data.ActivityKind.WATCH)
        val settings = getSharedPreferences("cloudshelf_settings", MODE_PRIVATE)
        val client = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false).addNetworkInterceptor { chain ->
            val request = chain.request()
            val auth = artworkAuthorizationHeader(settings.getString("server_url", BuildConfig.SERVER_URL).orEmpty(), settings.getString("access_token", null), request.url.toString())
            val builder = request.newBuilder().removeHeader("Authorization")
            if (auth != null) builder.header("Authorization", auth)
            chain.proceed(builder.build())
        }.build()
        val http = OkHttpDataSource.Factory(client).setUserAgent("CloudShelf Android")
        val dataSource = androidx.media3.datasource.ResolvingDataSource.Factory(DefaultDataSource.Factory(this, http)) { spec ->
            val header = videoSourceRevisionHeader(spec.uri.scheme, spec.key)
            if (header == null) spec else spec.buildUpon().setHttpRequestHeaders(spec.httpRequestHeaders + ("If-Match" to header)).build()
        }
        val selector = androidx.media3.exoplayer.trackselection.DefaultTrackSelector(this).apply {
            parameters = buildUponParameters().setExceedRendererCapabilitiesIfNecessary(false).build()
        }
        player = ExoPlayer.Builder(this).setTrackSelector(selector).setSeekBackIncrementMs(10_000).setSeekForwardIncrementMs(10_000)
            .setMediaSourceFactory(DefaultMediaSourceFactory(dataSource).setLoadErrorHandlingPolicy(DefaultLoadErrorHandlingPolicy(3))).build()
            .apply { setAudioAttributes(AudioAttributes.DEFAULT, true) }
        tracks = VideoTrackController(this, player) { if (::session.isInitialized) session.setSessionExtras(it) }
        player.trackSelectionParameters = player.trackSelectionParameters.buildUpon().setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true).setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, true).build()
        player.addAnalyticsListener(object : androidx.media3.exoplayer.analytics.AnalyticsListener {
            override fun onLoadError(eventTime: androidx.media3.exoplayer.analytics.AnalyticsListener.EventTime, loadEventInfo: androidx.media3.exoplayer.source.LoadEventInfo, mediaLoadData: androidx.media3.exoplayer.source.MediaLoadData, error: java.io.IOException, wasCanceled: Boolean) {
                val sidecar = player.currentMediaItem?.localConfiguration?.subtitleConfigurations?.firstOrNull { it.uri == loadEventInfo.uri }
                if (sidecar != null && !wasCanceled) {
                    tracks.failure = "Subtitle ${sidecar.label ?: sidecar.id ?: "sidecar"} could not load or parse. Audio/video may continue. Retry or choose another track. No converted substitute was added."
                    tracks.updateStatus()
                }
            }
        })
        player.addListener(object : Player.Listener {
            override fun onPlayerError(error: PlaybackException) {
                player.currentMediaItem?.mediaId?.let(readyIds::remove)
                val httpError = generateSequence(error as Throwable?) { it.cause }.filterIsInstance<androidx.media3.datasource.HttpDataSource.InvalidResponseCodeException>().firstOrNull()
                val explanation = when (httpError?.responseCode) {
                    401, 403 -> "Authentication failed. Reconnect in app settings, then Retry."
                    412 -> "Source revision changed. The saved checkpoint was retained. Refresh the library before selecting another edition."
                    404, 410 -> "Remote source is missing. Refresh the library; no transcode will run."
                    else -> playbackErrorMessage(error.errorCode)
                }
                tracks.failure = "${error.errorCodeName}: $explanation"
                // Never log an exception message, URI, bearer header or subtitle dialogue.
                Log.w("VideoPlayback", "code=${error.errorCodeName} item=${player.currentMediaItem?.mediaId} revision=${shaById[player.currentMediaItem?.mediaId]} position=${player.currentPosition} support=${player.currentTracks.groups.map { it.type to it.isSupported }}")
                tracks.updateStatus()
            }
            override fun onTracksChanged(currentTracks: Tracks) {
                val video = currentTracks.groups.filter { it.type == C.TRACK_TYPE_VIDEO }
                if (video.isNotEmpty() && video.none { it.isSupported } && !player.trackSelectionParameters.disabledTrackTypes.contains(C.TRACK_TYPE_VIDEO)) {
                    player.pause()
                    tracks.failure = "Video format exceeds this device's reported capabilities. Video is unavailable in this path. Use a compatible external player. No video conversion was started."
                }
                tracks.resolve()
            }
            override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
                val nextId = mediaItem?.mediaId
                if (player.isPlaying) activityTracker.playing(nextId)
                val previousId = activeItemId
                if (reason == Player.MEDIA_ITEM_TRANSITION_REASON_AUTO && previousId != null) saveCompleted(previousId)
                activeItemId = nextId
                if (player.playbackState == Player.STATE_READY && player.playerError == null) nextId?.let(readyIds::add)
                tracks.transition()
                rememberCurrentDuration()
            }
            override fun onEvents(player: Player, events: Player.Events) { rememberCurrentDuration(); tracks.updateStatus() }
            override fun onPlaybackStateChanged(playbackState: Int) {
                if (playbackState == Player.STATE_IDLE) readyIds.clear()
                if (playbackState == Player.STATE_READY && player.playerError == null) player.currentMediaItem?.mediaId?.let(readyIds::add)
                if (playbackState == Player.STATE_ENDED) saveProgress(completed = true)
            }
            override fun onIsPlayingChanged(isPlaying: Boolean) {
                if (isPlaying) activityTracker.playing(player.currentMediaItem?.mediaId) else activityTracker.stopped()
                if (!isPlaying && player.playbackState != Player.STATE_ENDED) saveProgress()
            }
        })
        session = MediaSession.Builder(this, player).setId("video").setCallback(object : MediaSession.Callback {
            override fun onConnect(session: MediaSession, controller: MediaSession.ControllerInfo): MediaSession.ConnectionResult {
                val base = super.onConnect(session, controller)
                return MediaSession.ConnectionResult.AcceptedResultBuilder(session)
                    .setAvailableSessionCommands(base.availableSessionCommands.buildUpon().apply {
                        if (controller.uid == applicationInfo.uid) add(SessionCommand(VideoTrackController.COMMAND, Bundle.EMPTY))
                    }.build()).build()
            }
            override fun onCustomCommand(session: MediaSession, controller: MediaSession.ControllerInfo, customCommand: SessionCommand, args: Bundle): ListenableFuture<SessionResult> {
                if (controller.uid != applicationInfo.uid || customCommand.customAction != VideoTrackController.COMMAND) return Futures.immediateFuture(SessionResult(androidx.media3.session.SessionError.ERROR_NOT_SUPPORTED))
                when (args.getString("action")) {
                    "retry" -> retryCurrent()
                    "cancel" -> { ++playGeneration; player.pause(); player.stop() }
                    else -> tracks.command(args)
                }
                tracks.updateStatus()
                return Futures.immediateFuture(SessionResult(SessionResult.RESULT_SUCCESS))
            }
        }).build()
        scope.launch { while (isActive) { delay(15_000); withContext(Dispatchers.Main) { if (player.isPlaying) saveProgress() } } }
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession = session

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_PLAY) play(intent)
        else if (player.mediaItemCount == 0) restorePlaybackIntent()?.let(::play)
        super.onStartCommand(intent, flags, startId)
        return START_STICKY
    }

    private fun play(intent: Intent) {
        val ids = intent.getStringArrayListExtra(EXTRA_IDS).orEmpty()
        val fallbackUrls = intent.getStringArrayListExtra(EXTRA_URLS).orEmpty()
        val titles = intent.getStringArrayListExtra(EXTRA_TITLES).orEmpty()
        val series = intent.getStringArrayListExtra(EXTRA_SERIES).orEmpty()
        val hashes = intent.getStringArrayListExtra(EXTRA_HASHES).orEmpty()
        val durations = intent.getDoubleArrayExtra(EXTRA_DURATIONS) ?: doubleArrayOf()
        val count = listOf(ids.size, fallbackUrls.size, titles.size, series.size, hashes.size).min()
        if (count == 0) return
        saveProgress()
        player.pause()
        val request = ++playGeneration
        val start = intent.getIntExtra(EXTRA_START, 0).coerceIn(0, count - 1)
        val requestedResume = intent.getLongExtra(EXTRA_RESUME_MS, C.TIME_UNSET)
        val playWhenReady = intent.getBooleanExtra(EXTRA_PLAY_WHEN_READY, true)
        scope.launch {
            val repository = (application as CloudShelfApplication).videoStateRepository
            val selectedDescriptor = if (isLocal(fallbackUrls[start])) null else runCatching { repository.playback(ids[start]) }.getOrNull()
                ?.takeIf { it.fileSha256.equals(hashes[start], true) }
            val media = (0 until count).map { index ->
                buildMediaItem(ids[index], fallbackUrls[index], titles[index], series[index], hashes[index], if (index == start) selectedDescriptor else null)
            }
            val resume = requestedResume // The selected edition stays fixed, including descriptor failure or mismatch.
            withContext(Dispatchers.Main) {
                if (request != playGeneration) return@withContext
                readyIds.clear()
                shaById.clear()
                durationById.clear()
                (0 until count).forEach { index ->
                    shaById[ids[index]] = hashes[index]
                    durations.getOrNull(index)?.takeIf { it > 0 }?.let { durationById[ids[index]] = it * 1000.0 }
                }
                persistQueue(ids, fallbackUrls, titles, series, ids.map { shaById[it].orEmpty() }, durations, start, resume, playWhenReady)
                player.setMediaItems(media, start, resume)
                player.prepare()
                player.playWhenReady = playWhenReady
            }
            for (index in 0 until count) {
                if (index == start || request != playGeneration || isLocal(fallbackUrls[index])) continue
                val descriptor = runCatching { repository.playback(ids[index]) }.getOrNull()
                    ?.takeIf { it.fileSha256.equals(hashes[index], true) } ?: continue
                val replacement = buildMediaItem(ids[index], fallbackUrls[index], titles[index], series[index], hashes[index], descriptor)
                withContext(Dispatchers.Main) {
                    if (request != playGeneration) return@withContext
                    // Do not change the revision recorded for media already playing.
                    if (player.currentMediaItemIndex != index) {
                        player.replaceMediaItem(index, replacement)
                    }
                }
            }
        }
    }

    private suspend fun buildMediaItem(id: String, fallbackUrl: String, title: String, series: String, sha: String, descriptor: com.sblock.cloudshelf.data.api.RemoteVideoPlayback?): MediaItem {
        val local = isLocal(fallbackUrl)
        val cache = VideoInventoryStore(this)
        val inventoryJson = descriptor?.inventoryJson ?: cache.load(id, sha) ?: "{}"
        if (descriptor != null) runCatching { cache.save(id, inventoryJson) }
        val inventory = TrackJson.inventory(JSONObject(inventoryJson))
        val catalog = (application as CloudShelfApplication).database.catalogDao().item(id)
        val sidecars = inventory.filter { it.external }.mapNotNull { track ->
            val url = if (local) catalog?.files?.singleOrNull { it.id == track.fileId && it.sha256 == track.revision }?.localUri else track.url
            val oversized = (catalog?.files?.singleOrNull { it.id == track.fileId }?.size ?: 0L) > 16 * 1024 * 1024
            if (url.isNullOrBlank() || oversized || track.mime !in setOf(MimeTypes.TEXT_VTT, MimeTypes.APPLICATION_SUBRIP, MimeTypes.TEXT_SSA, MimeTypes.APPLICATION_TTML)) null else {
                MediaItem.SubtitleConfiguration.Builder(Uri.parse(url)).setMimeType(track.mime).setId("sidecar:${track.fileId}")
                    .setLabel(track.title.ifBlank { "Subtitle ${track.fileId}" }).setLanguage(track.rawLanguage)
                    .setSelectionFlags((if (track.default) C.SELECTION_FLAG_DEFAULT else 0) or (if (track.forced) C.SELECTION_FLAG_FORCED else 0))
                    .setRoleFlags(VideoTrackController.roleFlags(track)).build()
            }
        }
        val sourceNotice = buildList {
            if (inventory.isEmpty()) add("Source inventory unavailable. Extractor metadata is unverified; missing MKV language can be reported as English by Media3.")
            if (local && inventory.any { it.external } && sidecars.size < inventory.count { it.external }) add("Some sidecars are not available locally. No remote subtitles will be fetched.")
            if (!local && descriptor == null) add("Playback descriptor unavailable. Using catalog source and cached inventory.")
            if (descriptor != null && !descriptor.fileSha256.equals(sha, true)) add("Source revision changed. Previous resume position was not used.")
        }.joinToString("\n")
        return MediaItem.Builder().setMediaId(id).setUri(if (local) fallbackUrl else descriptor?.directUrl ?: fallbackUrl)
            .setCustomCacheKey(if (local) null else "video-sha256:${sha.lowercase()}")
            .setMimeType(descriptor?.directMediaType ?: catalog?.files?.firstOrNull { it.role == "primary" }?.mediaType)
            .setSubtitleConfigurations(sidecars)
            .setMediaMetadata(MediaMetadata.Builder().setTitle(title).setArtist(series).setIsPlayable(true).setExtras(Bundle().apply {
                putString("inventory", inventoryJson); putString("revision", sha)
                putString("seriesKey", catalog?.anime?.seriesId ?: JSONObject(inventoryJson).optString("seriesId"))
                putString("sourceMode", if (local) "Local" else "Remote direct"); putString("sourceNotice", sourceNotice)
            }).build()).build()
    }

    private fun isLocal(url: String): Boolean = Uri.parse(url).scheme in setOf("content", "file")

    private fun persistQueue(ids: List<String>, urls: List<String>, titles: List<String>, series: List<String>, hashes: List<String>, durations: DoubleArray, start: Int, resume: Long, playWhenReady: Boolean) {
        val value = JSONObject()
            .put("ids", JSONArray(ids)).put("urls", JSONArray(urls)).put("titles", JSONArray(titles))
            .put("series", JSONArray(series)).put("hashes", JSONArray(hashes)).put("durations", JSONArray(durations.toList()))
            .put("start", start).put("resume", resume).put("playWhenReady", playWhenReady)
        getSharedPreferences(PLAYBACK_PREFERENCES, MODE_PRIVATE).edit().putString(PLAYBACK_QUEUE, value.toString()).apply()
    }

    private fun canCheckpoint(): Boolean = player.currentMediaItem?.mediaId in readyIds && player.playerError == null &&
        player.playbackState in setOf(Player.STATE_READY, Player.STATE_ENDED)

    private fun persistPlaybackPosition() {
        if (!canCheckpoint()) return
        val raw = getSharedPreferences(PLAYBACK_PREFERENCES, MODE_PRIVATE).getString(PLAYBACK_QUEUE, null) ?: return
        val value = runCatching { JSONObject(raw) }.getOrNull() ?: return
        val ids = value.optJSONArray("ids")
        val hashes = value.optJSONArray("hashes")
        if (ids != null && hashes != null) for (index in 0 until ids.length()) shaById[ids.optString(index)]?.let { hashes.put(index, it) }
        value.put("start", player.currentMediaItemIndex.coerceAtLeast(0))
            .put("resume", player.currentPosition.coerceAtLeast(0))
            .put("playWhenReady", player.playWhenReady && player.playbackState != Player.STATE_ENDED)
        getSharedPreferences(PLAYBACK_PREFERENCES, MODE_PRIVATE).edit().putString(PLAYBACK_QUEUE, value.toString()).apply()
    }

    private fun restorePlaybackIntent(): Intent? {
        val raw = getSharedPreferences(PLAYBACK_PREFERENCES, MODE_PRIVATE).getString(PLAYBACK_QUEUE, null) ?: return null
        val value = runCatching { JSONObject(raw) }.getOrNull() ?: return null
        fun strings(name: String): ArrayList<String> {
            val array = value.optJSONArray(name) ?: return arrayListOf()
            return ArrayList((0 until array.length()).map { array.optString(it) })
        }
        val durationValues = value.optJSONArray("durations")
        val durations = DoubleArray(durationValues?.length() ?: 0) { durationValues?.optDouble(it) ?: 0.0 }
        return Intent(this, VideoPlayerService::class.java).setAction(ACTION_PLAY)
            .putStringArrayListExtra(EXTRA_IDS, strings("ids")).putStringArrayListExtra(EXTRA_URLS, strings("urls"))
            .putStringArrayListExtra(EXTRA_TITLES, strings("titles")).putStringArrayListExtra(EXTRA_SERIES, strings("series"))
            .putStringArrayListExtra(EXTRA_HASHES, strings("hashes")).putExtra(EXTRA_DURATIONS, durations)
            .putExtra(EXTRA_START, value.optInt("start")).putExtra(EXTRA_RESUME_MS, value.optLong("resume"))
            .putExtra(EXTRA_PLAY_WHEN_READY, value.optBoolean("playWhenReady", false))
    }

    private fun retryCurrent() {
        if (player.mediaItemCount == 0) return
        val position = player.currentPosition
        val index = player.currentMediaItemIndex
        val playWhenReady = player.playWhenReady
        val items = (0 until player.mediaItemCount).map(player::getMediaItemAt)
        tracks.failure = ""
        readyIds.clear()
        player.setMediaItems(items, index, position)
        player.prepare()
        player.playWhenReady = playWhenReady
    }

    private fun rememberCurrentDuration() {
        val itemId = player.currentMediaItem?.mediaId ?: return
        player.duration.takeIf { it > 0 && it != C.TIME_UNSET }?.let { durationById[itemId] = it.toDouble() }
    }

    private fun saveCompleted(itemId: String) {
        if (itemId !in readyIds) return
        val durationMs = durationById[itemId] ?: return
        val sha = shaById[itemId] ?: return
        writeProgress(itemId, sha, durationMs / 1000.0, durationMs / 1000.0, true)
    }

    private fun saveProgress(completed: Boolean = false) {
        if (!canCheckpoint()) return
        persistPlaybackPosition()
        val itemId = player.currentMediaItem?.mediaId ?: return
        val duration = player.duration.takeIf { it > 0 && it != C.TIME_UNSET } ?: return
        durationById[itemId] = duration.toDouble()
        val position = if (completed) duration else player.currentPosition.coerceAtLeast(0)
        val sha = shaById[itemId] ?: return
        writeProgress(itemId, sha, position / 1000.0, duration / 1000.0, completed)
    }

    private fun writeProgress(itemId: String, sha: String, position: Double, duration: Double, completed: Boolean) {
        scope.launch {
            progressMutex.withLock {
                (application as CloudShelfApplication).videoStateRepository.update(itemId, sha, position, duration, completed)
            }
        }
    }

    private fun progressSnapshot(): ProgressSnapshot? {
        if (!canCheckpoint()) return null
        val itemId = player.currentMediaItem?.mediaId ?: return null
        val duration = player.duration.takeIf { it > 0 && it != C.TIME_UNSET } ?: return null
        val sha = shaById[itemId] ?: return null
        return ProgressSnapshot(itemId, sha, player.currentPosition.coerceIn(0, duration) / 1000.0, duration / 1000.0, player.playbackState == Player.STATE_ENDED)
    }

    override fun onTaskRemoved(rootIntent: Intent?) { saveProgress(); super.onTaskRemoved(rootIntent) }
    override fun onDestroy() {
        activityTracker.stopped()
        persistPlaybackPosition()
        val finalProgress = progressSnapshot()
        scope.cancel()
        if (finalProgress != null) runBlocking(Dispatchers.IO) {
            (application as CloudShelfApplication).videoStateRepository.saveLocal(finalProgress.itemId, finalProgress.sha, finalProgress.position, finalProgress.duration, finalProgress.completed)
        }
        session.release()
        player.release()
        super.onDestroy()
    }

    private data class ProgressSnapshot(val itemId: String, val sha: String, val position: Double, val duration: Double, val completed: Boolean)

    companion object {
        private const val ACTION_PLAY = "com.sblock.cloudshelf.video.PLAY"
        private const val EXTRA_IDS = "ids"
        private const val EXTRA_URLS = "urls"
        private const val EXTRA_TITLES = "titles"
        private const val EXTRA_SERIES = "series"
        private const val EXTRA_HASHES = "hashes"
        private const val EXTRA_START = "start"
        private const val EXTRA_DURATIONS = "durations"
        private const val EXTRA_RESUME_MS = "resume"
        private const val EXTRA_PLAY_WHEN_READY = "playWhenReady"
        private const val PLAYBACK_PREFERENCES = "cloudshelf_video_playback"
        private const val PLAYBACK_QUEUE = "queue"

        fun play(context: Context, ids: ArrayList<String>, urls: ArrayList<String>, titles: ArrayList<String>, series: ArrayList<String>, hashes: ArrayList<String>, durations: DoubleArray, start: Int, resumeMs: Long) {
            context.startService(Intent(context, VideoPlayerService::class.java).setAction(ACTION_PLAY)
                .putStringArrayListExtra(EXTRA_IDS, ids).putStringArrayListExtra(EXTRA_URLS, urls)
                .putStringArrayListExtra(EXTRA_TITLES, titles).putStringArrayListExtra(EXTRA_SERIES, series)
                .putStringArrayListExtra(EXTRA_HASHES, hashes).putExtra(EXTRA_DURATIONS, durations).putExtra(EXTRA_START, start).putExtra(EXTRA_RESUME_MS, resumeMs)
                .putExtra(EXTRA_PLAY_WHEN_READY, true))
        }
    }
}
