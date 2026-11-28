package com.sblock.cloudshelf.feature.books

import org.junit.Assert.assertEquals
import org.junit.Test

class BookNarrationSpeedTest {
    @Test fun supportedSpeedsAreExactHalfSteps() {
        assertEquals(listOf(0.5f, 1f, 1.5f, 2f, 2.5f, 3f), narrationPlaybackSpeeds)
    }

    @Test fun storedSpeedMustBeSupported() {
        narrationPlaybackSpeeds.forEach { assertEquals(it, normalizedNarrationPlaybackSpeed(it)) }
        listOf(Float.NaN, 0f, 0.75f, 3.5f).forEach {
            assertEquals(1f, normalizedNarrationPlaybackSpeed(it))
        }
    }

    @Test fun stepsMoveOneSpeedAndHoldAtTheEnds() {
        assertEquals(1.5f, steppedNarrationPlaybackSpeed(1f, 1))
        assertEquals(0.5f, steppedNarrationPlaybackSpeed(1f, -1))
        assertEquals(0.5f, steppedNarrationPlaybackSpeed(0.5f, -1))
        assertEquals(3f, steppedNarrationPlaybackSpeed(3f, 1))
        assertEquals(1.5f, steppedNarrationPlaybackSpeed(0.75f, 1))
    }
}
