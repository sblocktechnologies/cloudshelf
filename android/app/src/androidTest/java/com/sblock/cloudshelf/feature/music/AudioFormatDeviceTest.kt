package com.sblock.cloudshelf.feature.music

import android.os.Handler
import android.os.Looper
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Every format the server accepts must decode on this device through the same ExoPlayer the
 * music service uses. Each fixture is a two-second 440 Hz tone played at five percent volume.
 * A failing format names the one that needs a decoder extension or a server fallback.
 */
@RunWith(AndroidJUnit4::class)
class AudioFormatDeviceTest {
    private val formats = listOf("tone.mp3", "tone.flac", "tone.opus", "tone.m4a", "tone.aiff", "tone.wav")

    @Test fun fixturesArePresent() {
        val assets = InstrumentationRegistry.getInstrumentation().context.assets.list("audio").orEmpty().toSet()
        assertEquals(formats.toSet(), assets)
    }

    /** The server accepts AIFF, but Media3 has no AIFF extractor. The roadmap's server transcode fallback closes this. */
    private val knownGaps = setOf("tone.aiff")

    @Test fun everySupportedFormatReachesReadyAndPlays() {
        val failures = (formats - knownGaps).mapNotNull { name -> playFixture(name)?.let { "$name: $it" } }
        assertTrue("Formats that did not play:\n" + failures.joinToString("\n"), failures.isEmpty())
    }

    /** Fails once a known gap plays on the device, so it moves back into the list above. */
    @Test fun knownGapsStillNeedTheServerFallback() {
        val nowPlaying = knownGaps.filter { playFixture(it) == null }
        assertTrue("These now play on the device; remove them from knownGaps: $nowPlaying", nowPlaying.isEmpty())
    }

    private fun playFixture(name: String): String? {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        // Fixtures live in the test APK; copy one into the app's cache so ExoPlayer reads a plain file.
        val file = java.io.File(instrumentation.targetContext.cacheDir, "format-$name")
        instrumentation.context.assets.open("audio/$name").use { input -> file.outputStream().use { input.copyTo(it) } }
        val handler = Handler(Looper.getMainLooper())
        val ready = CountDownLatch(1)
        var error: PlaybackException? = null
        var player: ExoPlayer? = null
        handler.post {
            player = ExoPlayer.Builder(instrumentation.targetContext).build().apply {
                volume = 0.05f
                addListener(object : Player.Listener {
                    override fun onPlaybackStateChanged(playbackState: Int) {
                        if (playbackState == Player.STATE_READY) ready.countDown()
                    }
                    override fun onPlayerError(playbackError: PlaybackException) { error = playbackError; ready.countDown() }
                })
                setMediaItem(MediaItem.fromUri(android.net.Uri.fromFile(file)))
                prepare()
                play()
            }
        }
        val becameReady = ready.await(15, TimeUnit.SECONDS)
        var position = 0L
        if (becameReady && error == null) {
            Thread.sleep(1200)
            val read = CountDownLatch(1)
            handler.post { position = player?.currentPosition ?: 0; read.countDown() }
            read.await(5, TimeUnit.SECONDS)
        }
        val release = CountDownLatch(1)
        handler.post { player?.release(); release.countDown() }
        release.await(5, TimeUnit.SECONDS)
        file.delete()
        return when {
            error != null -> "${error!!.errorCodeName}: ${error!!.message}"
            !becameReady -> "never became ready"
            position < 500 -> "position only ${position}ms after 1.2s"
            else -> null
        }
    }
}
