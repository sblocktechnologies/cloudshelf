package com.sblock.cloudshelf.feature.music

import org.junit.Assert.assertEquals
import org.junit.Test

class LyricsTest {
    @Test fun activeLineIsTheLastOneAtOrBeforeThePosition() {
        val times = listOf<Long?>(0, 2500, 5000, null, 9000)

        assertEquals(-1, activeLyricIndex(listOf(1000, 2000), 500))
        assertEquals(0, activeLyricIndex(times, 0))
        assertEquals(1, activeLyricIndex(times, 4999))
        assertEquals(2, activeLyricIndex(times, 5000))
        assertEquals(2, activeLyricIndex(times, 8999))
        assertEquals(4, activeLyricIndex(times, 60_000))
        assertEquals(-1, activeLyricIndex(emptyList(), 10))
    }
}
