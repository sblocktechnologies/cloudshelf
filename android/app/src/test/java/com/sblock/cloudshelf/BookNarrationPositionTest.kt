package com.sblock.cloudshelf

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class BookNarrationPositionTest {
    @Test fun visibleWordRangeDecodesWebViewResult() {
        assertEquals(VisibleNarrationWords(12, 47), decodeVisibleNarrationWords("\"12:47\""))
        assertNull(decodeVisibleNarrationWords("\"47:12\""))
        assertNull(decodeVisibleNarrationWords("null"))
    }

    @Test fun illustrationCountdownTracksTheCurrentSceneInterval() {
        assertEquals(IllustrationCountdown(1_000, 0.5f, false), illustrationCountdown(3_000, listOf(2_000, 4_000)))
        assertEquals(IllustrationCountdown(0, 1f, true), illustrationCountdown(4_000, listOf(2_000, 4_000)))
        assertNull(illustrationCountdown(1_000, emptyList()))
        assertNull(illustrationCountdown(1_000, listOf(2_000, 2_000)))
    }

    @Test fun narrationPageDecodesOnlyAValidNativePage() {
        assertEquals(8, decodeNarrationPage("8", 50))
        assertEquals(8, decodeNarrationPage("\"8\"", 50))
        assertNull(decodeNarrationPage("51", 50))
        assertNull(decodeNarrationPage("null", 50))
    }

    @Test fun visiblePageStartsAtItsFirstWordWhenSavedAudioIsElsewhere() {
        val starts = longArrayOf(1_000, 2_000, 3_000, 4_000, 5_000)
        val ends = longArrayOf(1_800, 2_800, 3_800, 4_800, 5_800)

        assertEquals(
            3_000L,
            narrationTargetForVisibleWords(starts, ends, VisibleNarrationWords(2, 3), 1_500),
        )
    }

    @Test fun pausedAudioResumesExactlyWhenItIsStillOnVisiblePage() {
        val starts = longArrayOf(1_000, 2_000, 3_000, 4_000, 5_000)
        val ends = longArrayOf(1_800, 2_800, 3_800, 4_800, 5_800)

        assertEquals(
            3_450L,
            narrationTargetForVisibleWords(starts, ends, VisibleNarrationWords(2, 3), 3_450),
        )
    }

    @Test fun rapidReaderWordTimingAdvancesIllustrationsWithoutPlayingAudio() {
        val starts = longArrayOf(1_000, 2_000, 3_000)
        assertEquals(2_000L, illustrationTimelinePosition(1, 3, starts, 900, 800))
        assertEquals(1_000L, illustrationTimelinePosition(1, 4, starts, 900, 800))
        assertEquals(0L, illustrationTimelinePosition(1, 3, null, 900, 800))
    }

    @Test fun ordinaryIllustrationModeUsesTheLiveOrResumableAudioPosition() {
        assertEquals(900L, illustrationTimelinePosition(null, null, null, 900, 800))
        assertEquals(800L, illustrationTimelinePosition(null, null, null, 0, 800))
    }

    @Test fun invalidVisibleRangeDoesNotProduceASeekPosition() {
        assertNull(
            narrationTargetForVisibleWords(
                longArrayOf(1_000),
                longArrayOf(1_800),
                VisibleNarrationWords(1, 1),
                null,
            ),
        )
    }
}
