package com.sblock.cloudshelf.feature.music

import android.media.audiofx.BassBoost
import android.media.audiofx.Equalizer
import android.media.audiofx.LoudnessEnhancer
import android.util.Log

/**
 * The equalizer, bass boost, and loudness boost attached to the player's audio session.
 * Every call tolerates a device without the effect: the player keeps playing untouched.
 */
internal class AudioEffects(private val audioSessionId: Int) {
    private var equalizer: Equalizer? = runCatching { Equalizer(0, audioSessionId) }.onFailure { Log.w(TAG, "No equalizer", it) }.getOrNull()
    private var bassBoost: BassBoost? = runCatching { BassBoost(0, audioSessionId) }.onFailure { Log.w(TAG, "No bass boost", it) }.getOrNull()
    private var loudness: LoudnessEnhancer? = runCatching { LoudnessEnhancer(audioSessionId) }.onFailure { Log.w(TAG, "No loudness enhancer", it) }.getOrNull()

    val info: EqualizerInfo = equalizer?.let { eq ->
        runCatching {
            EqualizerInfo(
                bandCenterHz = (0 until eq.numberOfBands).map { eq.getCenterFreq(it.toShort()) / 1000 },
                minLevelMb = eq.bandLevelRange[0].toInt(),
                maxLevelMb = eq.bandLevelRange[1].toInt(),
                presets = (0 until eq.numberOfPresets).map { eq.getPresetName(it.toShort()) },
            )
        }.getOrNull()
    } ?: EqualizerInfo()

    /** The band levels a named preset would set, so the UI can show them. */
    fun presetLevels(name: String): List<Int>? {
        val eq = equalizer ?: return null
        val index = info.presets.indexOf(name).takeIf { it >= 0 } ?: return null
        return runCatching {
            eq.usePreset(index.toShort())
            (0 until eq.numberOfBands).map { eq.getBandLevel(it.toShort()).toInt() }
        }.getOrNull()
    }

    fun apply(settings: SoundSettings) {
        equalizer?.let { eq ->
            runCatching {
                if (settings.equalizerEnabled && settings.bandLevelsMb.size == eq.numberOfBands.toInt()) {
                    settings.bandLevelsMb.forEachIndexed { band, level ->
                        eq.setBandLevel(band.toShort(), level.coerceIn(info.minLevelMb, info.maxLevelMb).toShort())
                    }
                }
                eq.enabled = settings.equalizerEnabled
            }.onFailure { Log.w(TAG, "Equalizer apply failed", it) }
        }
        bassBoost?.let { boost ->
            runCatching {
                val strength = settings.bassBoostStrength.coerceIn(0, 1000)
                if (strength > 0 && boost.strengthSupported) boost.setStrength(strength.toShort())
                boost.enabled = settings.equalizerEnabled && strength > 0
            }.onFailure { Log.w(TAG, "Bass boost apply failed", it) }
        }
    }

    /** Positive loudness gain in millibels; zero disables the enhancer so it adds no processing. */
    fun setLoudnessBoost(gainMb: Int) {
        loudness?.let { enhancer ->
            runCatching {
                if (gainMb > 0) {
                    enhancer.setTargetGain(gainMb.coerceAtMost(1200))
                    enhancer.enabled = true
                } else {
                    enhancer.enabled = false
                }
            }.onFailure { Log.w(TAG, "Loudness boost failed", it) }
        }
    }

    fun release() {
        runCatching { equalizer?.release() }; equalizer = null
        runCatching { bassBoost?.release() }; bassBoost = null
        runCatching { loudness?.release() }; loudness = null
    }

    private companion object { const val TAG = "AudioEffects" }
}
