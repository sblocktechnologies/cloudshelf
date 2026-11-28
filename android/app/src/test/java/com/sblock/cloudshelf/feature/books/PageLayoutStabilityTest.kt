package com.sblock.cloudshelf.feature.books

import org.junit.Assert.*
import org.junit.Test

class PageLayoutStabilityTest {
    private val portrait = PageLayout(1248, 1800, 20, 100)
    @Test fun waitsForConsecutiveIdenticalLayoutSamples() {
        val stable = PageLayoutStability()
        assertFalse(stable.observe(portrait))
        assertFalse(stable.observe(portrait))
        assertTrue(stable.observe(portrait))
    }
    @Test fun viewportAndFontAndPageCountChangesResetReadiness() {
        val stable = PageLayoutStability()
        for (layout in listOf(portrait, portrait.copy(width = 1848), portrait.copy(height = 2200),
            portrait.copy(textZoom = 130), portrait.copy(lastPage = 25))) {
            assertFalse(stable.observe(layout))
            assertFalse(stable.observe(layout))
            assertTrue(stable.observe(layout))
        }
    }
    @Test fun unmeasuredViewCannotSettleAndInvalidatesPriorSamples() {
        val stable = PageLayoutStability()
        repeat(2) { assertFalse(stable.observe(portrait)) }
        repeat(5) { assertFalse(stable.observe(portrait.copy(width = 0))) }
        assertFalse(stable.observe(portrait))
        assertFalse(stable.observe(portrait))
        assertTrue(stable.observe(portrait))
    }
    @Test fun invalidBookmarksDoNotCrashOrProduceInvalidProgress() {
        for (invalid in listOf(Float.NaN, Float.POSITIVE_INFINITY, Float.NEGATIVE_INFINITY)) {
            assertEquals(0, pageIndexForFraction(invalid, 20))
            assertEquals(0f, bookProgress(listOf(10, 90), 0, invalid), 0f)
        }
        assertEquals(0, pageIndexForFraction(-1f, 20))
        assertEquals(20, pageIndexForFraction(2f, 20))
    }
}
