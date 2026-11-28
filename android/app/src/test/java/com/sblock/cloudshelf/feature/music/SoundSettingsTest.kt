package com.sblock.cloudshelf.feature.music

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SoundSettingsTest {
    @Test fun settingsRoundTripAndJunkFallsBackToDefaults() {
        val settings = SoundSettings(loudnessNormalization = false, equalizerEnabled = true, bandLevelsMb = listOf(300, -150, 0, 600, 900), presetName = "Rock", bassBoostStrength = 400, playbackSpeed = 1.25f)

        assertEquals(settings, decodeSoundSettings(encodeSoundSettings(settings)))
        assertEquals(SoundSettings(), decodeSoundSettings(null))
        assertEquals(SoundSettings(), decodeSoundSettings("{"))
        assertEquals(2f, decodeSoundSettings("""{"playbackSpeed":9}""").playbackSpeed)
        assertEquals(1000, decodeSoundSettings("""{"bassBoostStrength":5000}""").bassBoostStrength)
    }

    @Test fun albumGainIsUsedOnlyInAlbumModeAndFallsBackToTrackGain() {
        assertEquals(-4.0, normalizationGainDb(trackGainDb = -4.0, trackPeakDbtp = -3.0, albumGainDb = -6.0, albumPeakDbtp = -2.0, albumMode = false)!!, 1e-9)
        assertEquals(-6.0, normalizationGainDb(trackGainDb = -4.0, trackPeakDbtp = -3.0, albumGainDb = -6.0, albumPeakDbtp = -2.0, albumMode = true)!!, 1e-9)
        assertEquals(-4.0, normalizationGainDb(trackGainDb = -4.0, trackPeakDbtp = -3.0, albumGainDb = null, albumPeakDbtp = null, albumMode = true)!!, 1e-9)
        assertNull(normalizationGainDb(null, null, null, null, albumMode = false))
    }

    @Test fun positiveGainIsLimitedByTruePeakHeadroom() {
        // A quiet track wants +8 dB but peaks at -3 dBTP: only 2 dB fits under the -1 dBTP ceiling.
        assertEquals(2.0, normalizationGainDb(8.0, -3.0, null, null, albumMode = false)!!, 1e-9)
        // Without a peak measurement, never boost.
        assertEquals(0.0, normalizationGainDb(8.0, null, null, null, albumMode = false)!!, 1e-9)
        // A loud track is always allowed to come down.
        assertEquals(-9.5, normalizationGainDb(-9.5, 0.0, null, null, albumMode = false)!!, 1e-9)
    }

    @Test fun gainSplitsIntoVolumeAttenuationOrEnhancerBoost() {
        assertEquals(1f to 0, gainSplit(null))
        assertEquals(1f to 250, gainSplit(2.5))
        val (volume, boost) = gainSplit(-6.0)
        assertEquals(0, boost)
        assertEquals(0.501f, volume, 0.001f)
    }
}
