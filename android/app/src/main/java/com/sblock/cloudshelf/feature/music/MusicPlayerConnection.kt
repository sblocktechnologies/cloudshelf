package com.sblock.cloudshelf.feature.music

import android.content.ComponentName
import android.content.Context
import android.os.Handler
import android.os.Looper
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.google.common.util.concurrent.ListenableFuture
import com.google.common.util.concurrent.MoreExecutors
import com.sblock.cloudshelf.core.model.MediaItem as CatalogItem
import com.sblock.cloudshelf.widget.RecentlyOpenedStore
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/** Everything a transport control needs to render, from one source of truth. */
data class MusicPlayerUiState(
    val connected: Boolean = false,
    val current: MediaItem? = null,
    val queue: List<MediaItem> = emptyList(),
    val index: Int = -1,
    /** True when the control should offer Play; false when it should offer Pause. */
    val showPlay: Boolean = true,
    /** The player intends to play but audio is not flowing yet. */
    val buffering: Boolean = false,
    val positionMs: Long = 0,
    val durationMs: Long = 0,
    val shuffle: Boolean = false,
    val repeatMode: Int = Player.REPEAT_MODE_OFF,
    val hasPrevious: Boolean = false,
    val hasNext: Boolean = false,
    val error: String? = null,
    val speed: Float = 1f,
) {
    val currentId: String? get() = current?.mediaId
    val isPlaying: Boolean get() = !showPlay
    fun isCurrent(trackId: String) = currentId == trackId
}

/**
 * One [MediaController] for the whole app. Screens read [state] and call the commands here, so the
 * mini player, Now Playing, album rows, and shelf never disagree about what the player is doing.
 * Commands sent before the controller connects are queued and run as soon as it does.
 */
class MusicPlayerConnection(private val context: Context) {
    private val handler = Handler(Looper.getMainLooper())
    private val _state = MutableStateFlow(MusicPlayerUiState())
    val state: StateFlow<MusicPlayerUiState> = _state
    private var future: ListenableFuture<MediaController>? = null
    private var controller: MediaController? = null
    private val pending = ArrayDeque<(MediaController) -> Unit>()
    private var retriedErrorFor: String? = null

    private val listener = object : Player.Listener {
        override fun onEvents(player: Player, events: Player.Events) {
            publish(player)
            if (events.contains(Player.EVENT_PLAYBACK_STATE_CHANGED) && player.playbackState == Player.STATE_READY) retriedErrorFor = null
        }

        override fun onPlayerError(error: PlaybackException) {
            val player = controller ?: return
            val trackId = player.currentMediaItem?.mediaId
            publish(player, error.describe())
            // One automatic retry for a dropped connection; after that the user sees the error.
            if (error.isNetwork() && trackId != null && retriedErrorFor != trackId) {
                retriedErrorFor = trackId
                handler.postDelayed({ controller?.let { if (it.playerError != null) it.prepare(); it.play() } }, 1500)
            }
        }
    }

    private val ticker = object : Runnable {
        override fun run() {
            controller?.let { if (it.isPlaying || it.playbackState == Player.STATE_BUFFERING) publish(it) }
            if (_state.value.isPlaying) handler.postDelayed(this, 250)
        }
    }

    /** Idempotent. Connects to the music service and starts publishing state. */
    fun connect() {
        if (future != null) return
        val token = SessionToken(context, ComponentName(context, MusicPlayerService::class.java))
        val built = MediaController.Builder(context, token).buildAsync()
        future = built
        built.addListener({
            val value = runCatching { built.get() }.getOrNull()
            if (value == null) {
                future = null
                return@addListener
            }
            controller = value
            value.addListener(listener)
            publish(value)
            while (pending.isNotEmpty()) pending.removeFirst()(value)
        }, MoreExecutors.directExecutor())
    }

    private fun publish(player: Player, error: String? = player.playerError?.describe()) {
        val playbackState = player.playbackState
        val showPlay = !player.playWhenReady || playbackState == Player.STATE_IDLE || playbackState == Player.STATE_ENDED
        val duration = player.duration.takeIf { it != C.TIME_UNSET && it > 0 }
            ?: player.currentMediaItem?.mediaMetadata?.extras?.getLong(EXTRA_KNOWN_DURATION_MS)?.takeIf { it > 0 } ?: 0
        val wasPlaying = _state.value.isPlaying
        _state.value = MusicPlayerUiState(
            connected = true,
            current = player.currentMediaItem,
            queue = (0 until player.mediaItemCount).map(player::getMediaItemAt),
            index = player.currentMediaItemIndex,
            showPlay = showPlay,
            buffering = player.playWhenReady && playbackState == Player.STATE_BUFFERING,
            positionMs = player.currentPosition.coerceAtLeast(0),
            durationMs = duration,
            shuffle = player.shuffleModeEnabled,
            repeatMode = player.repeatMode,
            hasPrevious = player.hasPreviousMediaItem() || player.currentPosition > 3000,
            hasNext = player.hasNextMediaItem(),
            error = error,
            speed = player.playbackParameters.speed,
        )
        if (!wasPlaying && !showPlay) {
            handler.removeCallbacks(ticker)
            handler.postDelayed(ticker, 250)
        }
    }

    private fun run(command: (MediaController) -> Unit) {
        val value = controller
        if (value != null) command(value) else {
            pending.addLast(command)
            connect()
        }
    }

    /** Media3's rule: idle prepares, ended restarts, otherwise toggle the intent to play. */
    fun playPause() = run { player ->
        when {
            player.playbackState == Player.STATE_IDLE -> { player.prepare(); player.play() }
            player.playbackState == Player.STATE_ENDED -> { player.seekTo(player.currentMediaItemIndex, C.TIME_UNSET); player.play() }
            player.playWhenReady -> player.pause()
            else -> player.play()
        }
    }

    fun retry() = run { player ->
        player.prepare()
        player.play()
    }

    fun previous() = run { it.seekToPrevious() }
    fun next() = run { it.seekToNextMediaItem() }
    fun seekTo(positionMs: Long) = run { it.seekTo(positionMs.coerceAtLeast(0)) }
    fun seekToIndex(index: Int) = run { player ->
        if (index in 0 until player.mediaItemCount) {
            player.seekToDefaultPosition(index)
            if (player.playbackState == Player.STATE_IDLE) player.prepare()
            player.play()
        }
    }

    fun setShuffle(enabled: Boolean) = run { it.shuffleModeEnabled = enabled }
    fun setSpeed(speed: Float) = run { it.setPlaybackSpeed(speed.coerceIn(0.5f, 2f)) }
    fun cycleRepeat() = run { player ->
        player.repeatMode = when (player.repeatMode) {
            Player.REPEAT_MODE_OFF -> Player.REPEAT_MODE_ALL
            Player.REPEAT_MODE_ALL -> Player.REPEAT_MODE_ONE
            else -> Player.REPEAT_MODE_OFF
        }
    }

    /**
     * Play a collection. With [startItemId], tapping the current track toggles it, tapping another
     * queued track of the same collection jumps to it, and anything else replaces the queue.
     * Without [startItemId], the collection resumes when it is the one already queued.
     */
    fun play(items: List<CatalogItem>, startItemId: String? = null) {
        val playable = playableTracks(items)
        if (playable.isEmpty()) return
        val opened = playable.firstOrNull { it.id == startItemId } ?: playable.first()
        run { player ->
            val queuedIds = (0 until player.mediaItemCount).map { player.getMediaItemAt(it).mediaId }
            when (val action = decidePlayAction(queuedIds, player.currentMediaItem?.mediaId, playable.map { it.id }, startItemId)) {
                PlayAction.Toggle -> playPause()
                is PlayAction.SeekTo -> seekToIndex(action.index)
                is PlayAction.Replace -> {
                    RecentlyOpenedStore.record(context, opened)
                    player.setMediaItems(playable.map(::musicMediaItem), action.startIndex, C.TIME_UNSET)
                    player.prepare()
                    player.play()
                }
            }
        }
    }

    /** Insert after the current track. */
    fun playNext(items: List<CatalogItem>) = run { player ->
        val tracks = playableTracks(items).map(::musicMediaItem)
        if (tracks.isEmpty()) return@run
        if (player.mediaItemCount == 0) {
            player.setMediaItems(tracks)
            player.prepare()
        } else {
            player.addMediaItems(player.currentMediaItemIndex + 1, tracks)
        }
    }

    /** Append to the end of the queue. */
    fun addToQueue(items: List<CatalogItem>) = run { player ->
        val tracks = playableTracks(items).map(::musicMediaItem)
        if (tracks.isEmpty()) return@run
        if (player.mediaItemCount == 0) {
            player.setMediaItems(tracks)
            player.prepare()
        } else {
            player.addMediaItems(tracks)
        }
    }

    fun removeFromQueue(index: Int) = run { if (index in 0 until it.mediaItemCount) it.removeMediaItem(index) }
    fun moveInQueue(from: Int, to: Int) = run { if (from in 0 until it.mediaItemCount && to in 0 until it.mediaItemCount) it.moveMediaItem(from, to) }
    fun clearQueue() = run { it.stop(); it.clearMediaItems() }
    /** Close the mini player but keep the saved queue, as the service does after a long pause. */
    fun close() = MusicPlayerService.close(context)
    fun stop() = run { it.stop() }
}

private fun PlaybackException.isNetwork(): Boolean = errorCode in setOf(
    PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED,
    PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT,
    PlaybackException.ERROR_CODE_IO_UNSPECIFIED,
    PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS,
)

internal fun PlaybackException.describe(): String = when (errorCode) {
    PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED,
    PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT -> "Could not reach CloudShelf"
    PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS -> "CloudShelf refused the stream"
    PlaybackException.ERROR_CODE_IO_FILE_NOT_FOUND -> "The track file is missing"
    PlaybackException.ERROR_CODE_DECODER_INIT_FAILED,
    PlaybackException.ERROR_CODE_DECODING_FAILED,
    PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED -> "This format cannot be decoded on this device"
    PlaybackException.ERROR_CODE_AUDIO_TRACK_INIT_FAILED -> "Audio output is unavailable"
    else -> "Playback stopped: ${errorCodeName.removePrefix("ERROR_CODE_").lowercase().replace('_', ' ')}"
}
