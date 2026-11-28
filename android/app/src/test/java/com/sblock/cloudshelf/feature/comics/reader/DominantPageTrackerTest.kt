package com.sblock.cloudshelf.feature.comics.reader

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class DominantPageTrackerTest {
    @Test fun `greatest visible page wins only above legacy threshold`() {
        val dominant = DominantPageTracker.select(listOf(
            PageVisibility(3, 550, 1000, -450),
            PageVisibility(4, 800, 1000, 550),
        ))
        assertEquals(4, dominant?.pageIndex)
        assertEquals(0.0, dominant?.withinPageFraction ?: -1.0, 0.0)
    }

    @Test fun `no page below 55 percent is persisted`() {
        assertNull(DominantPageTracker.select(listOf(PageVisibility(2, 549, 1000, -100))))
    }

    @Test fun `within page fraction is normalized from dominant offset`() {
        val dominant = DominantPageTracker.select(listOf(PageVisibility(2, 600, 1000, -400)))
        assertEquals(.4, dominant?.withinPageFraction ?: -1.0, 0.0)
    }

    @Test fun `page taller than viewport can become dominant`() {
        val dominant = DominantPageTracker.select(listOf(PageVisibility(
            pageIndex = 7,
            visiblePixels = 1080,
            totalPixels = 2880,
            topOffsetPixels = -900,
            viewportPixels = 1080,
        )))
        assertEquals(7, dominant?.pageIndex)
        assertEquals(1.0, dominant?.visibleFraction ?: -1.0, 0.0)
        assertEquals(900.0 / 2880.0, dominant?.withinPageFraction ?: -1.0, 0.0)
    }
}
