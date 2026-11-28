package com.sblock.cloudshelf.feature.books

import org.junit.Assert.*
import org.junit.Test

class PageTurnTest {
    @Test fun horizontalSwipesChooseReadingDirection() {
        assertEquals(1, pageSwipeDirection(-240f, 25f, 48f))
        assertEquals(-1, pageSwipeDirection(240f, 25f, 48f))
    }
    @Test fun tapsVerticalAndDiagonalGesturesDoNotTurnPages() {
        assertEquals(0, pageSwipeDirection(20f, 0f, 48f))
        assertEquals(0, pageSwipeDirection(30f, 300f, 48f))
        assertEquals(0, pageSwipeDirection(240f, 240f, 48f))
    }
    @Test fun forwardAndBackwardCurlEdgesMirrorExactly() {
        for (progress in listOf(0f, .1f, .5f, .9f, 1f)) {
            val forward = pageCurlEdgeX(1000f, progress, true)
            val backward = pageCurlEdgeX(1000f, progress, false)
            assertEquals(1000f, forward + backward, .001f)
        }
        assertEquals(1000f, pageCurlEdgeX(1000f, 0f, true), 0f)
        assertEquals(0f, pageCurlEdgeX(1000f, 1f, true), 0f)
        assertEquals(0f, pageCurlEdgeX(1000f, 0f, false), 0f)
        assertEquals(1000f, pageCurlEdgeX(1000f, 1f, false), 0f)
    }
    @Test fun curlReleaseCompletesOrCancelsAtStableThresholds() {
        assertFalse(pageCurlReleaseCompletes(.35f, 899f))
        assertTrue(pageCurlReleaseCompletes(.36f, 0f))
        assertTrue(pageCurlReleaseCompletes(.08f, 900f))
        assertFalse(pageCurlReleaseCompletes(.079f, 4000f))
        assertFalse(pageCurlReleaseCompletes(0f, 0f))
    }
    @Test fun curlProgressTracksFingerAndClampsToViewport() {
        assertEquals(0f, pageCurlDragProgress(-10f, 1000), 0f)
        assertEquals(.25f, pageCurlDragProgress(250f, 1000), 0f)
        assertEquals(1f, pageCurlDragProgress(1200f, 1000), 0f)
        assertEquals(0f, pageCurlDragProgress(100f, 0), 0f)
    }
    @Test fun pageStepsOverlapAndClampAtChapterBoundaries() {
        assertEquals(940, nextPageOffset(0, 3000, 1000, 60, true))
        assertEquals(0, nextPageOffset(940, 3000, 1000, 60, false))
        assertEquals(3000, nextPageOffset(2820, 3000, 1000, 60, true))
        assertEquals(0, nextPageOffset(0, 0, 1000, 60, true))
    }
    @Test fun extremeFontSizesCannotPreventProgress() {
        assertTrue(nextPageOffset(0, 3000, 1000, 2000, true) > 0)
        assertEquals(0, nextPageOffset(0, 0, 0, 0, false))
        assertEquals(Int.MAX_VALUE, nextPageOffset(Int.MAX_VALUE - 5, Int.MAX_VALUE, 1000, 60, true))
    }
    @Test fun turnTargetPageNumberIsKnownAsTheTurnStarts() {
        assertEquals(5, turnTargetPageNumber(3, 9, true))
        assertEquals(3, turnTargetPageNumber(3, 9, false))
        assertEquals(1, turnTargetPageNumber(9, 9, true))
        assertNull(turnTargetPageNumber(0, 9, false))
    }
}
