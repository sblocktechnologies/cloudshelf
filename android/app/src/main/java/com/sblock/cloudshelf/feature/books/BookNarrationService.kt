package com.sblock.cloudshelf.feature.books

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.ResolvingDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.feature.music.audioSourceRevisionHeader

internal val narrationPlaybackSpeeds = listOf(0.5f, 1f, 1.5f, 2f, 2.5f, 3f)

internal fun normalizedNarrationPlaybackSpeed(value: Float): Float =
    narrationPlaybackSpeeds.firstOrNull { kotlin.math.abs(it - value) < 0.01f } ?: 1f

/** The next supported speed up (direction > 0) or down, held at the ends. */
internal fun steppedNarrationPlaybackSpeed(current: Float, direction: Int): Float {
    val index = narrationPlaybackSpeeds.indexOf(normalizedNarrationPlaybackSpeed(current))
    return narrationPlaybackSpeeds[(index + direction.coerceIn(-1, 1)).coerceIn(narrationPlaybackSpeeds.indices)]
}

/** Background narration owner. The reader observes this session for synchronized highlighting. */
@OptIn(UnstableApi::class)
class BookNarrationService : MediaSessionService() {
    private lateinit var player: ExoPlayer
    private lateinit var session: MediaSession
    private lateinit var activityTracker: com.sblock.cloudshelf.data.PlaybackActivityTracker
    private lateinit var progress: com.sblock.cloudshelf.feature.sync.ProgressSession
    private val checkpointExecutor = java.util.concurrent.Executors.newSingleThreadExecutor()
    private var closing = false
    private val handler = android.os.Handler(android.os.Looper.getMainLooper())
    private val checkpoint = object : Runnable {
        override fun run() {
            savePosition()
            handler.postDelayed(this, 15_000)
        }
    }

    override fun onCreate() {
        super.onCreate()
        val app = application as CloudShelfApplication
        activityTracker = com.sblock.cloudshelf.data.PlaybackActivityTracker(app, com.sblock.cloudshelf.data.ActivityKind.LISTEN)
        progress = app.progressSync.session()
        val client = okhttp3.OkHttpClient.Builder()
            .followRedirects(false)
            .followSslRedirects(false)
            .addNetworkInterceptor { chain ->
                val request = chain.request()
                val builder = request.newBuilder().removeHeader("Authorization")
                app.playbackAuthorization(request.url.toString())?.let { builder.header("Authorization", it) }
                chain.proceed(builder.build())
            }.build()
        val source = ResolvingDataSource.Factory(
            DefaultDataSource.Factory(this, OkHttpDataSource.Factory(client).setUserAgent("CloudShelf Android")),
        ) { spec ->
            val etag = audioSourceRevisionHeader(spec.uri.scheme, spec.key)
            if (etag == null) spec else spec.buildUpon().setHttpRequestHeaders(spec.httpRequestHeaders + ("If-Match" to etag)).build()
        }
        player = ExoPlayer.Builder(this)
            .setSeekBackIncrementMs(10_000)
            .setSeekForwardIncrementMs(10_000)
            .setMediaSourceFactory(DefaultMediaSourceFactory(source))
            .build()
            .apply {
                setAudioAttributes(AudioAttributes.DEFAULT, true)
                addListener(object : Player.Listener {
                    override fun onIsPlayingChanged(isPlaying: Boolean) {
                        if (isPlaying) activityTracker.playing(currentMediaItem?.mediaId) else activityTracker.stopped()
                        if (!isPlaying) savePosition()
                    }
                    override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
                        if (isPlaying) activityTracker.playing(mediaItem?.mediaId)
                    }
                    override fun onPlaybackStateChanged(playbackState: Int) {
                        if (playbackState == Player.STATE_ENDED) savePosition()
                    }
                })
            }
        session = MediaSession.Builder(this, player).setId("book-narration").build()
        handler.postDelayed(checkpoint, 15_000)
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession = session

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_PLAY) open(intent)
        return super.onStartCommand(intent, flags, startId)
    }

    private fun open(intent: Intent) {
        val itemId = intent.getStringExtra(EXTRA_ITEM_ID).orEmpty()
        val url = intent.getStringExtra(EXTRA_URL).orEmpty()
        val sha256 = intent.getStringExtra(EXTRA_SHA256).orEmpty()
        val sourceSha256 = intent.getStringExtra(EXTRA_SOURCE_SHA256).orEmpty()
        if (itemId.isBlank() || url.isBlank() || !sha256.matches(Regex("[a-fA-F0-9]{64}")) || !sourceSha256.matches(Regex("[a-fA-F0-9]{64}"))) return
        val metadata = MediaMetadata.Builder()
            .setTitle(intent.getStringExtra(EXTRA_TITLE).orEmpty())
            .setArtist(intent.getStringExtra(EXTRA_NARRATOR).orEmpty())
            .setArtworkUri(intent.getStringExtra(EXTRA_ARTWORK)?.takeIf { it.isNotBlank() }?.let(Uri::parse))
            .setIsPlayable(true)
            .setExtras(android.os.Bundle().apply {
                putString("audioSha256", sha256.lowercase())
                putString("sourceSha256", sourceSha256.lowercase())
            })
            .build()
        val media = MediaItem.Builder().setMediaId(itemId).setUri(url).setCustomCacheKey(sha256.lowercase())
            .setMediaMetadata(metadata).build()
        player.setMediaItem(media, intent.getLongExtra(EXTRA_POSITION_MS, 0).coerceAtLeast(0))
        player.setPlaybackSpeed(normalizedNarrationPlaybackSpeed(intent.getFloatExtra(EXTRA_PLAYBACK_SPEED, 1f)))
        player.prepare()
        player.play()
    }

    private fun savePosition() {
        val item = player.currentMediaItem ?: return
        if (player.playbackState !in setOf(Player.STATE_READY, Player.STATE_ENDED) || player.playerError != null) return
        val audioSHA = item.mediaMetadata.extras?.getString("audioSha256").orEmpty()
        val sourceSHA = item.mediaMetadata.extras?.getString("sourceSha256").orEmpty()
        val position = player.currentPosition.coerceAtLeast(0)
        getSharedPreferences(PREFERENCES, MODE_PRIVATE).edit()
            .putString("itemId", item.mediaId)
            .putString("sha256", audioSHA)
            .putLong("positionMs", position)
            .apply()
        if (!closing && sourceSHA.matches(Regex("[a-f0-9]{64}"))) checkpointExecutor.submit {
            val locator = runCatching { progress.resolved(item.mediaId, sourceSHA, "book")?.optJSONObject("locator") }
                .getOrNull()?.let { org.json.JSONObject(it.toString()) }
                ?: org.json.JSONObject().put("page", 0).put("fraction", 0)
            runCatching { progress.save(item.mediaId, sourceSHA, "book", locator.put("audioPositionMs", position)) }
        }
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        savePosition()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        activityTracker.stopped()
        handler.removeCallbacks(checkpoint)
        savePosition()
        closing = true
        checkpointExecutor.shutdown()
        checkpointExecutor.awaitTermination(2, java.util.concurrent.TimeUnit.SECONDS)
        session.release()
        player.release()
        super.onDestroy()
    }

    companion object {
        private const val ACTION_PLAY = "com.sblock.cloudshelf.books.PLAY_NARRATION"
        private const val EXTRA_ITEM_ID = "item_id"
        private const val EXTRA_URL = "url"
        private const val EXTRA_SHA256 = "sha256"
        private const val EXTRA_SOURCE_SHA256 = "source_sha256"
        private const val EXTRA_TITLE = "title"
        private const val EXTRA_NARRATOR = "narrator"
        private const val EXTRA_ARTWORK = "artwork"
        private const val EXTRA_POSITION_MS = "position_ms"
        private const val EXTRA_PLAYBACK_SPEED = "playback_speed"
        private const val PREFERENCES = "cloudshelf_book_narration"

        fun savedPosition(context: Context, itemId: String, sha256: String): Long? {
            val values = context.getSharedPreferences(PREFERENCES, MODE_PRIVATE)
            if (values.getString("itemId", null) != itemId || !values.getString("sha256", null).equals(sha256, true)) return null
            return values.getLong("positionMs", -1).takeIf { it >= 0 }
        }

        fun play(
            context: Context,
            itemId: String,
            url: String,
            sha256: String,
            sourceSha256: String,
            title: String,
            narrator: String,
            artwork: String?,
            positionMs: Long,
            playbackSpeed: Float,
        ) {
            context.startService(Intent(context, BookNarrationService::class.java).setAction(ACTION_PLAY)
                .putExtra(EXTRA_ITEM_ID, itemId).putExtra(EXTRA_URL, url).putExtra(EXTRA_SHA256, sha256)
                .putExtra(EXTRA_SOURCE_SHA256, sourceSha256).putExtra(EXTRA_TITLE, title).putExtra(EXTRA_NARRATOR, narrator).putExtra(EXTRA_ARTWORK, artwork)
                .putExtra(EXTRA_POSITION_MS, positionMs.coerceAtLeast(0))
                .putExtra(EXTRA_PLAYBACK_SPEED, normalizedNarrationPlaybackSpeed(playbackSpeed)))
        }
    }
}
