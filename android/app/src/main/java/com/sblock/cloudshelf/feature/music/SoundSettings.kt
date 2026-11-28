package com.sblock.cloudshelf.feature.music

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.min
import kotlin.math.pow

/** Per-device sound preferences. Band levels are in millibels, as the Android equalizer expects. */
data class SoundSettings(
    val loudnessNormalization: Boolean = true,
    val equalizerEnabled: Boolean = false,
    val bandLevelsMb: List<Int> = emptyList(),
    val presetName: String? = null,
    val bassBoostStrength: Int = 0,
    val playbackSpeed: Float = 1f,
)

/** What the equalizer on this device offers, published by the service once the audio session exists. */
data class EqualizerInfo(
    val bandCenterHz: List<Int> = emptyList(),
    val minLevelMb: Int = -1500,
    val maxLevelMb: Int = 1500,
    val presets: List<String> = emptyList(),
)

/** Published by the service so screens can render the current sound setup. */
data class SoundState(val settings: SoundSettings = SoundSettings(), val equalizer: EqualizerInfo = EqualizerInfo(), val sleepEndsAtMs: Long? = null)

internal object SoundPreferences {
    private const val PREFERENCES = "music_sound"
    private const val KEY = "settings"

    fun read(context: Context): SoundSettings = decodeSoundSettings(context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).getString(KEY, null))

    fun write(context: Context, settings: SoundSettings) {
        context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).edit().putString(KEY, encodeSoundSettings(settings)).apply()
    }
}

internal fun encodeSoundSettings(settings: SoundSettings): String = JSONObject()
    .put("loudnessNormalization", settings.loudnessNormalization)
    .put("equalizerEnabled", settings.equalizerEnabled)
    .put("bandLevelsMb", JSONArray(settings.bandLevelsMb))
    .put("presetName", settings.presetName ?: JSONObject.NULL)
    .put("bassBoostStrength", settings.bassBoostStrength)
    .put("playbackSpeed", settings.playbackSpeed.toDouble())
    .toString()

internal fun decodeSoundSettings(value: String?): SoundSettings = runCatching {
    val json = JSONObject(value ?: return SoundSettings())
    val bands = json.optJSONArray("bandLevelsMb") ?: JSONArray()
    SoundSettings(
        loudnessNormalization = json.optBoolean("loudnessNormalization", true),
        equalizerEnabled = json.optBoolean("equalizerEnabled", false),
        bandLevelsMb = (0 until bands.length()).map { bands.getInt(it) },
        presetName = json.optString("presetName").takeIf { it.isNotBlank() && !json.isNull("presetName") },
        bassBoostStrength = json.optInt("bassBoostStrength").coerceIn(0, 1000),
        playbackSpeed = json.optDouble("playbackSpeed", 1.0).toFloat().coerceIn(0.5f, 2f),
    )
}.getOrDefault(SoundSettings())

/** Headroom kept under full scale so a boosted track cannot clip. */
internal const val LOUDNESS_PEAK_CEILING_DBTP = -1.0

/**
 * The gain to apply for a track, in dB. Album gain is used when the queue is one album so the
 * album's dynamics between songs survive; otherwise the track's own gain. The gain is reduced
 * so the true peak stays under [LOUDNESS_PEAK_CEILING_DBTP]. Null when nothing was measured.
 */
internal fun normalizationGainDb(
    trackGainDb: Double?,
    trackPeakDbtp: Double?,
    albumGainDb: Double?,
    albumPeakDbtp: Double?,
    albumMode: Boolean,
): Double? {
    val (gain, peak) = if (albumMode && albumGainDb != null) albumGainDb to albumPeakDbtp else trackGainDb to trackPeakDbtp
    gain ?: return null
    val limited = if (peak != null) min(gain, LOUDNESS_PEAK_CEILING_DBTP - peak) else min(gain, 0.0)
    return limited.coerceIn(-30.0, 12.0)
}

/** Split a gain into the player's attenuation (volume 0 to 1) and a boost for the loudness enhancer, in millibels. */
internal fun gainSplit(gainDb: Double?): Pair<Float, Int> {
    if (gainDb == null) return 1f to 0
    return if (gainDb <= 0) 10.0.pow(gainDb / 20).toFloat().coerceIn(0f, 1f) to 0 else 1f to (gainDb * 100).toInt()
}
