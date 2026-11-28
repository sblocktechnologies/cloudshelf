package com.sblock.cloudshelf.feature.music

import android.content.Context
import android.content.Intent
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.ResolvingDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.session.LibraryResult
import androidx.media3.session.MediaLibraryService
import androidx.media3.session.MediaSession
import com.google.common.collect.ImmutableList
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import com.google.common.util.concurrent.SettableFuture
import com.sblock.cloudshelf.data.MusicState
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem as CatalogItem
import com.sblock.cloudshelf.widget.RecentlyOpenedStore
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

/**
 * Owns music playback so queue, audio focus, notification, headset, and lock-screen controls survive
 * the activity. As a library service it also offers the browse tree Android Auto, Wear, and Assistant use.
 */
@OptIn(UnstableApi::class)
class MusicPlayerService : MediaLibraryService() {
    private lateinit var player: ExoPlayer
    private lateinit var session: MediaLibrarySession
    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var lastRecordedTrackId: String? = null
    private val checkpointExecutor = java.util.concurrent.Executors.newSingleThreadExecutor()
    private lateinit var progress: com.sblock.cloudshelf.feature.sync.ProgressSession
    private lateinit var activityTracker: com.sblock.cloudshelf.data.PlaybackActivityTracker
    private val durations = mutableMapOf<String, Long>()
    private val readyKeys = mutableSetOf<String>()
    private fun checkpointKey(item: MediaItem): String? = item.mediaMetadata.extras?.getString("contentSha256")?.lowercase()?.takeIf { it.matches(Regex("[a-f0-9]{64}")) }?.let { "${item.mediaId}:$it" }
    private var closing = false
    private var effects: AudioEffects? = null
    private var settings = SoundSettings()
    private var sleepEndsAt: Long? = null
    private val sleepTick = object : Runnable {
        override fun run() {
            val endsAt = sleepEndsAt ?: return
            val remaining = endsAt - System.currentTimeMillis()
            when {
                remaining <= 0 -> { player.pause(); sleepEndsAt = null; applyGain(); publishSound() }
                else -> {
                    // Fade through the last ten seconds, then restore the normal level once paused.
                    if (remaining < 10_000) player.volume = currentVolume * (remaining / 10_000f)
                    handler.postDelayed(this, 250)
                }
            }
        }
    }
    private var currentVolume = 1f
    private val handler = android.os.Handler(android.os.Looper.getMainLooper())
    private val tick = object : Runnable { override fun run() { checkpoint(); saveQueue(); handler.postDelayed(this, 15000) } }
    private var playedAtMs = 0L
    private val idleClose = Runnable { if (!player.isPlaying && player.mediaItemCount > 0) closeIdleQueue() }

    private fun checkpoint(item: MediaItem? = player.currentMediaItem, position: Long = player.currentPosition, duration: Long = player.duration, completed: Boolean = player.playbackState == Player.STATE_ENDED): java.util.concurrent.Future<*>? {
        if (closing) return null
        item ?: return null
        if (item == player.currentMediaItem && (player.playerError != null || player.playbackState !in setOf(Player.STATE_READY, Player.STATE_ENDED))) return null
        val key = checkpointKey(item)?.takeIf { it in readyKeys } ?: return null
        val hash = item.mediaMetadata.extras!!.getString("contentSha256")!!
        val knownDuration = duration.takeIf { it > 0 } ?: durations[key] ?: return null
        durations[key] = knownDuration
        val seconds = position.coerceIn(0, knownDuration) / 1000.0
        return checkpointExecutor.submit {
            runCatching { progress.save(item.mediaId, hash.lowercase(), "audio", org.json.JSONObject()
                .put("position", seconds).put("duration", knownDuration / 1000.0).put("completed", completed)) }
        }
    }

    override fun onCreate() {
        super.onCreate()
        val app = application as CloudShelfApplication
        progress = app.progressSync.session()
        activityTracker = com.sblock.cloudshelf.data.PlaybackActivityTracker(app, com.sblock.cloudshelf.data.ActivityKind.LISTEN)
        val client = okhttp3.OkHttpClient.Builder().followRedirects(false).followSslRedirects(false).addNetworkInterceptor { chain ->
            val request = chain.request()
            val builder = request.newBuilder().removeHeader("Authorization")
            app.playbackAuthorization(request.url.toString())?.let { builder.header("Authorization", it) }
            chain.proceed(builder.build())
        }.build()
        val httpFactory = OkHttpDataSource.Factory(client).setUserAgent("CloudShelf Android")
        val dataSource = ResolvingDataSource.Factory(DefaultDataSource.Factory(this, httpFactory)) { spec ->
            val etag = audioSourceRevisionHeader(spec.uri.scheme, spec.key)
            if (etag == null) spec else spec.buildUpon().setHttpRequestHeaders(spec.httpRequestHeaders + ("If-Match" to etag)).build()
        }
        player = ExoPlayer.Builder(this)
            .setSeekBackIncrementMs(10_000)
            .setSeekForwardIncrementMs(10_000)
            .setMediaSourceFactory(DefaultMediaSourceFactory(dataSource))
            .build()
            .apply {
                setAudioAttributes(AudioAttributes.DEFAULT, true)
                setHandleAudioBecomingNoisy(true)
                setWakeMode(C.WAKE_MODE_NETWORK)
                addListener(object : Player.Listener {
                    override fun onPositionDiscontinuity(oldPosition: Player.PositionInfo, newPosition: Player.PositionInfo, reason: Int) {
                        if (reason == Player.DISCONTINUITY_REASON_AUTO_TRANSITION || oldPosition.mediaItem?.let(::checkpointKey) != newPosition.mediaItem?.let(::checkpointKey)) checkpoint(oldPosition.mediaItem, oldPosition.positionMs, oldPosition.mediaItem?.let { checkpointKey(it) }?.let(durations::get) ?: 0, reason == Player.DISCONTINUITY_REASON_AUTO_TRANSITION)
                        checkpoint()
                    }
                    override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
                        com.sblock.cloudshelf.widget.MusicWidgetProvider.update(this@MusicPlayerService, currentMediaItem, playWhenReady)
                    }
                    override fun onPlaybackStateChanged(playbackState: Int) {
                        if (playbackState == Player.STATE_IDLE) readyKeys.clear()
                        if (playbackState == Player.STATE_READY) currentMediaItem?.let(::checkpointKey)?.let(readyKeys::add)
                        checkpoint()
                    }
                    override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
                        applyGain()
                        com.sblock.cloudshelf.widget.MusicWidgetProvider.update(this@MusicPlayerService, mediaItem, playWhenReady)
                        // A buffered playlist transition can stay READY throughout.
                        if (playbackState == Player.STATE_READY) mediaItem?.let(::checkpointKey)?.let(readyKeys::add)
                        if (isPlaying) activityTracker.playing(mediaItem?.mediaId)
                        checkpoint()
                        saveQueue()
                    }
                    override fun onTimelineChanged(timeline: androidx.media3.common.Timeline, reason: Int) { saveQueue(); applyGain() }
                    override fun onShuffleModeEnabledChanged(shuffleModeEnabled: Boolean) { saveQueue() }
                    override fun onRepeatModeChanged(repeatMode: Int) { saveQueue() }
                    override fun onIsPlayingChanged(isPlaying: Boolean) {
                        playedAtMs = System.currentTimeMillis()
                        saveQueue()
                        handler.removeCallbacks(idleClose)
                        if (!isPlaying) handler.postDelayed(idleClose, IDLE_QUEUE_TIMEOUT_MS)
                        com.sblock.cloudshelf.widget.MusicWidgetProvider.update(this@MusicPlayerService, currentMediaItem, playWhenReady)
                        if (isPlaying) activityTracker.playing(currentMediaItem?.mediaId) else activityTracker.stopped()
                        checkpoint()
                        val trackId = currentMediaItem?.mediaId
                        if (isPlaying && !trackId.isNullOrBlank() && trackId != lastRecordedTrackId) {
                            lastRecordedTrackId = trackId
                            serviceScope.launch { runCatching { (application as CloudShelfApplication).musicStateRepository.recordHistory(trackId) } }
                        }
                    }
                })
            }
        session = MediaLibrarySession.Builder(this, player, LibraryCallback()).setId("music").build()
        handler.postDelayed(tick, 15000)
        settings = SoundPreferences.read(this)
        effects = AudioEffects(player.audioSessionId).also { it.apply(settings) }
        player.setPlaybackSpeed(settings.playbackSpeed)
        publishSound()
        restoreQueue()
    }

    /** Album gain when the queue is one album, otherwise track gain; off when normalization is disabled. */
    private fun applyGain() {
        val item = player.currentMediaItem
        val extras = item?.mediaMetadata?.extras
        val albumIds = (0 until player.mediaItemCount).map { player.getMediaItemAt(it).mediaMetadata.extras?.getString(EXTRA_ALBUM_ID) }.distinct()
        val gain = if (settings.loudnessNormalization && extras != null) normalizationGainDb(
            extras.takeIf { it.containsKey(EXTRA_TRACK_GAIN_DB) }?.getDouble(EXTRA_TRACK_GAIN_DB),
            extras.takeIf { it.containsKey(EXTRA_TRACK_PEAK_DBTP) }?.getDouble(EXTRA_TRACK_PEAK_DBTP),
            extras.takeIf { it.containsKey(EXTRA_ALBUM_GAIN_DB) }?.getDouble(EXTRA_ALBUM_GAIN_DB),
            extras.takeIf { it.containsKey(EXTRA_ALBUM_PEAK_DBTP) }?.getDouble(EXTRA_ALBUM_PEAK_DBTP),
            albumMode = albumIds.size == 1 && albumIds.first() != null,
        ) else null
        val (volume, boostMb) = gainSplit(gain)
        currentVolume = volume
        if (sleepEndsAt == null || sleepEndsAt!! - System.currentTimeMillis() >= 10_000) player.volume = volume
        effects?.setLoudnessBoost(boostMb)
    }

    private fun publishSound() {
        soundState.value = SoundState(settings, effects?.info ?: EqualizerInfo(), sleepEndsAt)
    }

    private fun updateSettings(value: SoundSettings) {
        settings = value
        SoundPreferences.write(this, value)
        effects?.apply(value)
        player.setPlaybackSpeed(value.playbackSpeed)
        applyGain()
        publishSound()
    }

    private fun setSleepTimer(endsAt: Long?) {
        handler.removeCallbacks(sleepTick)
        sleepEndsAt = endsAt?.takeIf { it > System.currentTimeMillis() }
        applyGain()
        if (sleepEndsAt != null) handler.post(sleepTick)
        publishSound()
    }

    /** The queue, current index, position, and modes survive process death in private preferences. */
    private fun saveQueue() {
        if (closing || holdSnapshot) return
        if (player.isPlaying) playedAtMs = System.currentTimeMillis()
        val ids = (0 until player.mediaItemCount).map { player.getMediaItemAt(it).mediaId }
        if (ids.isNotEmpty()) idleClosed = false else if (idleClosed) return
        val editor = getSharedPreferences(QUEUE_PREFERENCES, Context.MODE_PRIVATE).edit()
        if (ids.isEmpty()) editor.remove(QUEUE_KEY) else editor.putString(
            QUEUE_KEY,
            encodeQueueSnapshot(QueueSnapshot(ids, player.currentMediaItemIndex, player.currentPosition.coerceAtLeast(0), player.shuffleModeEnabled, player.repeatMode, playedAtMs)),
        )
        editor.apply()
    }

    /** While set, player changes do not overwrite the saved queue. */
    private var holdSnapshot = false

    /**
     * Close the player: when a queue is left paused for [IDLE_QUEUE_TIMEOUT_MS], so the mini player does
     * not linger for days, and when the mini player is closed by hand. The saved queue stays, so system
     * playback resumption can still offer it.
     */
    private fun closeIdleQueue() {
        idleClosed = true
        player.stop()
        player.clearMediaItems()
    }

    /** Set by [closeIdleQueue] until a new queue arrives, so the empty player does not erase the saved one. */
    private var idleClosed = false

    /**
     * Rebuild a recently played queue from the catalog without preparing it, so nothing plays or notifies
     * until Play is tapped. A stale queue is left for system resumption only.
     */
    private fun restoreQueue() {
        val snapshot = decodeQueueSnapshot(getSharedPreferences(QUEUE_PREFERENCES, Context.MODE_PRIVATE).getString(QUEUE_KEY, null)) ?: return
        if (!snapshot.isFresh(System.currentTimeMillis())) return
        serviceScope.launch {
            val catalog = runCatching { (application as CloudShelfApplication).repository.allItems.first() }.getOrNull() ?: return@launch
            val byId = catalog.associateBy { it.id }
            val tracks = playableTracks(snapshot.trackIds.mapNotNull(byId::get))
            if (tracks.isEmpty()) return@launch
            handler.post {
                if (closing || player.mediaItemCount > 0) return@post
                holdSnapshot = true
                playedAtMs = snapshot.playedAtMs
                val index = tracks.indexOfFirst { it.id == snapshot.trackIds.getOrNull(snapshot.index) }.coerceAtLeast(0)
                tracks.forEach { track -> (track.details as MediaDetails.Music).durationSeconds?.takeIf { it > 0 }?.let { durations["${track.id}:${track.primaryFile!!.sha256.lowercase()}"] = (it * 1000).toLong() } }
                player.shuffleModeEnabled = snapshot.shuffle
                player.repeatMode = snapshot.repeatMode
                player.setMediaItems(tracks.map(::musicMediaItem), index, snapshot.positionMs)
                holdSnapshot = false
                handler.postDelayed(idleClose, (snapshot.playedAtMs + IDLE_QUEUE_TIMEOUT_MS - System.currentTimeMillis()).coerceAtLeast(0))
            }
        }
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaLibrarySession = session

    /** Catalog and music state as one snapshot, for browse answers. */
    private fun <T> withLibrary(block: (List<CatalogItem>, MusicState) -> T): ListenableFuture<T> {
        val future = SettableFuture.create<T>()
        serviceScope.launch {
            val app = application as CloudShelfApplication
            val result = runCatching {
                val tracks = app.repository.allItems.first()
                val state = app.musicStateRepository.state.first()
                block(tracks, state)
            }
            result.onSuccess { future.set(it) }.onFailure { future.setException(it) }
        }
        return future
    }

    private inner class LibraryCallback : MediaLibrarySession.Callback {
        /** The app itself, the system, and the car, watch, and Assistant clients. Nothing else may browse. */
        override fun onConnect(session: MediaSession, controller: MediaSession.ControllerInfo): MediaSession.ConnectionResult {
            val allowed = controller.uid == applicationInfo.uid || controller.isTrusted || controller.packageName in TRUSTED_BROWSERS
            return if (allowed) super.onConnect(session, controller) else MediaSession.ConnectionResult.reject()
        }

        override fun onGetLibraryRoot(session: MediaLibrarySession, browser: MediaSession.ControllerInfo, params: LibraryParams?): ListenableFuture<LibraryResult<MediaItem>> =
            Futures.immediateFuture(LibraryResult.ofItem(browseRoot().toMediaItem(), params))

        override fun onGetChildren(session: MediaLibrarySession, browser: MediaSession.ControllerInfo, parentId: String, page: Int, pageSize: Int, params: LibraryParams?): ListenableFuture<LibraryResult<ImmutableList<MediaItem>>> =
            withLibrary { tracks, state ->
                val children = browseChildren(parentId, tracks, state).map { it.toMediaItem() }
                val from = (page * pageSize).coerceAtMost(children.size)
                LibraryResult.ofItemList(ImmutableList.copyOf(children.subList(from, (from + pageSize).coerceAtMost(children.size))), params)
            }

        override fun onGetItem(session: MediaLibrarySession, browser: MediaSession.ControllerInfo, mediaId: String): ListenableFuture<LibraryResult<MediaItem>> =
            withLibrary { tracks, state ->
                browseItem(mediaId, tracks, state)?.let { LibraryResult.ofItem(it.toMediaItem(), null) } ?: LibraryResult.ofError(androidx.media3.session.SessionError.ERROR_BAD_VALUE)
            }

        override fun onAddMediaItems(mediaSession: MediaSession, controller: MediaSession.ControllerInfo, mediaItems: MutableList<MediaItem>): ListenableFuture<MutableList<MediaItem>> {
            // Our own controller sends complete items; other controllers send IDs that need the catalog.
            if (mediaItems.all { it.localConfiguration != null }) return Futures.immediateFuture(mediaItems)
            voiceSearch(mediaItems)?.let { query -> return withLibrary { tracks, _ -> searchPlayable(query, tracks).map(::musicMediaItem).toMutableList() } }
            return withLibrary { tracks, state -> resolvePlayable(mediaItems.map { it.mediaId }, tracks, state).first.map(::musicMediaItem).toMutableList() }
        }

        override fun onSetMediaItems(mediaSession: MediaSession, controller: MediaSession.ControllerInfo, mediaItems: MutableList<MediaItem>, startIndex: Int, startPositionMs: Long): ListenableFuture<MediaSession.MediaItemsWithStartPosition> {
            if (mediaItems.all { it.localConfiguration != null }) return Futures.immediateFuture(MediaSession.MediaItemsWithStartPosition(mediaItems, startIndex, startPositionMs))
            voiceSearch(mediaItems)?.let { query ->
                return withLibrary { tracks, _ -> MediaSession.MediaItemsWithStartPosition(searchPlayable(query, tracks).map(::musicMediaItem), 0, C.TIME_UNSET) }
            }
            return withLibrary { tracks, state ->
                val (items, start) = resolvePlayable(mediaItems.map { it.mediaId }, tracks, state)
                MediaSession.MediaItemsWithStartPosition(items.map(::musicMediaItem), start, if (items.size == mediaItems.size) startPositionMs else C.TIME_UNSET)
            }
        }

        /** Android Auto and Assistant send a voice search as one item with a query and no ID. */
        private fun voiceSearch(mediaItems: List<MediaItem>): String? =
            mediaItems.singleOrNull()?.takeIf { it.mediaId.isEmpty() }?.requestMetadata?.searchQuery

        override fun onPlaybackResumption(mediaSession: MediaSession, controller: MediaSession.ControllerInfo): ListenableFuture<MediaSession.MediaItemsWithStartPosition> {
            val snapshot = decodeQueueSnapshot(getSharedPreferences(QUEUE_PREFERENCES, Context.MODE_PRIVATE).getString(QUEUE_KEY, null))
                ?: return Futures.immediateFailedFuture(UnsupportedOperationException("nothing to resume"))
            return withLibrary { tracks, _ ->
                val byId = playableTracks(tracks).associateBy { it.id }
                val items = snapshot.trackIds.mapNotNull(byId::get)
                if (items.isEmpty()) throw UnsupportedOperationException("nothing to resume")
                val index = items.indexOfFirst { it.id == snapshot.trackIds.getOrNull(snapshot.index) }.coerceAtLeast(0)
                MediaSession.MediaItemsWithStartPosition(items.map(::musicMediaItem), index, snapshot.positionMs)
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_PLAY_QUEUE -> playQueue(intent)
            ACTION_CLOSE -> closeIdleQueue()
            ACTION_TOGGLE -> if (player.playWhenReady) player.pause() else player.play()
            ACTION_PREVIOUS -> player.seekToPreviousMediaItem()
            ACTION_NEXT -> player.seekToNextMediaItem()
            ACTION_SEEK_BACK -> player.seekBack()
            ACTION_SEEK_FORWARD -> player.seekForward()
            ACTION_TOGGLE_SHUFFLE -> player.shuffleModeEnabled = !player.shuffleModeEnabled
            ACTION_TOGGLE_REPEAT -> player.repeatMode = when (player.repeatMode) {
                Player.REPEAT_MODE_OFF -> Player.REPEAT_MODE_ALL
                Player.REPEAT_MODE_ALL -> Player.REPEAT_MODE_ONE
                else -> Player.REPEAT_MODE_OFF
            }
            ACTION_SET_SOUND -> updateSettings(decodeSoundSettings(intent.getStringExtra(EXTRA_SOUND)))
            ACTION_SLEEP_TIMER -> setSleepTimer(intent.getLongExtra(EXTRA_SLEEP_ENDS_AT, -1).takeIf { it > 0 })
            ACTION_PRESET -> {
                val levels = intent.getStringExtra(EXTRA_PRESET)?.let { effects?.presetLevels(it) }
                if (levels != null) updateSettings(settings.copy(equalizerEnabled = true, bandLevelsMb = levels, presetName = intent.getStringExtra(EXTRA_PRESET)))
            }
        }
        return super.onStartCommand(intent, flags, startId)
    }

    private fun playQueue(intent: Intent) {
        val ids = intent.getStringArrayListExtra(EXTRA_IDS).orEmpty()
        if (ids.isEmpty()) return
        checkpoint()
        serviceScope.launch {
            val catalog = runCatching { (application as CloudShelfApplication).repository.allItems.first() }.getOrNull() ?: return@launch
            val byId = catalog.associateBy { it.id }
            val tracks = playableTracks(ids.mapNotNull(byId::get))
            if (tracks.isEmpty()) return@launch
            val start = tracks.indexOfFirst { it.id == intent.getStringExtra(EXTRA_START_ID) }.coerceAtLeast(0)
            val position = intent.getLongExtra(EXTRA_RESUME_MS, 0).coerceAtLeast(0)
            handler.post {
                if (closing) return@post
                readyKeys.clear()
                tracks.forEach { track -> (track.details as MediaDetails.Music).durationSeconds?.takeIf { it > 0 }?.let { durations["${track.id}:${track.primaryFile!!.sha256.lowercase()}"] = (it * 1000).toLong() } }
                lastRecordedTrackId = null
                player.setMediaItems(tracks.map(::musicMediaItem), start, position)
                player.prepare()
                player.play()
            }
        }
    }

    override fun onDestroy() {
        activityTracker.stopped()
        handler.removeCallbacks(tick)
        handler.removeCallbacks(idleClose)
        runCatching { checkpoint()?.get(3, java.util.concurrent.TimeUnit.SECONDS) }
        saveQueue()
        closing = true
        checkpointExecutor.shutdown()
        serviceScope.cancel()
        handler.removeCallbacks(sleepTick)
        com.sblock.cloudshelf.widget.MusicWidgetProvider.update(this, null, false)
        effects?.release()
        effects = null
        soundState.value = SoundState()
        session.release()
        player.release()
        super.onDestroy()
    }

    companion object {
        private const val ACTION_PLAY_QUEUE = "com.sblock.cloudshelf.music.PLAY_QUEUE"
        private const val ACTION_TOGGLE = "com.sblock.cloudshelf.music.TOGGLE"
        private const val ACTION_CLOSE = "com.sblock.cloudshelf.music.CLOSE"
        private const val ACTION_PREVIOUS = "com.sblock.cloudshelf.music.PREVIOUS"
        private const val ACTION_NEXT = "com.sblock.cloudshelf.music.NEXT"
        private const val ACTION_SEEK_BACK = "com.sblock.cloudshelf.music.SEEK_BACK"
        private const val ACTION_SEEK_FORWARD = "com.sblock.cloudshelf.music.SEEK_FORWARD"
        private const val ACTION_TOGGLE_SHUFFLE = "com.sblock.cloudshelf.music.SHUFFLE"
        private const val ACTION_TOGGLE_REPEAT = "com.sblock.cloudshelf.music.REPEAT"
        private const val EXTRA_IDS = "ids"
        private const val EXTRA_START_ID = "start_id"
        private const val EXTRA_RESUME_MS = "resume_ms"
        private val TRUSTED_BROWSERS = setOf(
            "com.google.android.projection.gearhead", // Android Auto
            "com.google.android.wearable.app", // Wear OS companion
            "com.google.android.googlequicksearchbox", // Assistant
            "com.android.systemui",
            "com.android.bluetooth",
            "android",
        )
        private const val QUEUE_PREFERENCES = "music_player_queue"
        private const val QUEUE_KEY = "queue"
        private const val ACTION_SET_SOUND = "com.sblock.cloudshelf.music.SET_SOUND"
        private const val ACTION_SLEEP_TIMER = "com.sblock.cloudshelf.music.SLEEP_TIMER"
        private const val ACTION_PRESET = "com.sblock.cloudshelf.music.PRESET"
        private const val EXTRA_SOUND = "sound"
        private const val EXTRA_SLEEP_ENDS_AT = "sleep_ends_at"
        private const val EXTRA_PRESET = "preset"

        private val soundState = kotlinx.coroutines.flow.MutableStateFlow(SoundState())
        /** Sound settings, the device's equalizer layout, and the sleep timer, as the service applies them. */
        val sound: kotlinx.coroutines.flow.StateFlow<SoundState> = soundState

        fun setSound(context: Context, settings: SoundSettings) =
            context.startService(Intent(context, MusicPlayerService::class.java).setAction(ACTION_SET_SOUND).putExtra(EXTRA_SOUND, encodeSoundSettings(settings)))
        fun usePreset(context: Context, name: String) =
            context.startService(Intent(context, MusicPlayerService::class.java).setAction(ACTION_PRESET).putExtra(EXTRA_PRESET, name))
        /** Pass null to cancel. */
        fun setSleepTimer(context: Context, endsAtMs: Long?) =
            context.startService(Intent(context, MusicPlayerService::class.java).setAction(ACTION_SLEEP_TIMER).putExtra(EXTRA_SLEEP_ENDS_AT, endsAtMs ?: -1L))

        /**
         * Start a queue through a service intent. The app itself uses [MusicPlayerConnection.play];
         * this path remains for widgets and other callers without a connected controller.
         */
        fun play(context: Context, items: List<CatalogItem>, startItemId: String, resumePositionMs: Long = 0) {
            val playable = playableTracks(items)
            if (playable.isEmpty()) return
            val startIndex = playable.indexOfFirst { it.id == startItemId }.coerceAtLeast(0)
            RecentlyOpenedStore.record(context, playable[startIndex])
            val intent = Intent(context, MusicPlayerService::class.java).setAction(ACTION_PLAY_QUEUE)
                .putStringArrayListExtra(EXTRA_IDS, ArrayList(playable.map { it.id }))
                .putExtra(EXTRA_START_ID, playable[startIndex].id)
                .putExtra(EXTRA_RESUME_MS, resumePositionMs.coerceAtLeast(0))
            context.startService(intent)
        }

        /** Stop and close the player, keeping the saved queue for resumption, as an idle close does. */
        fun close(context: Context) = command(context, ACTION_CLOSE)
        fun toggle(context: Context) = command(context, ACTION_TOGGLE)
        fun previous(context: Context) = command(context, ACTION_PREVIOUS)
        fun next(context: Context) = command(context, ACTION_NEXT)
        fun seekBack(context: Context) = command(context, ACTION_SEEK_BACK)
        fun seekForward(context: Context) = command(context, ACTION_SEEK_FORWARD)
        fun toggleShuffle(context: Context) = command(context, ACTION_TOGGLE_SHUFFLE)
        fun toggleRepeat(context: Context) = command(context, ACTION_TOGGLE_REPEAT)

        private fun command(context: Context, action: String) {
            context.startService(Intent(context, MusicPlayerService::class.java).setAction(action))
        }
    }
}
