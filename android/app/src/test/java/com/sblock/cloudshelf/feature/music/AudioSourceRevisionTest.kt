package com.sblock.cloudshelf.feature.music

import org.junit.Assert.*
import org.junit.Test

class AudioSourceRevisionTest {
    @Test fun remoteRangeRequestsPinTheExactEdition() {
        assertEquals("\"sha256-${"a".repeat(64)}\"", audioSourceRevisionHeader("https", "A".repeat(64)))
        assertEquals("\"sha256-${"b".repeat(64)}\"", audioSourceRevisionHeader("http", "b".repeat(64)))
    }
    @Test fun localAndUnknownSourcesDoNotInventAnEdition() {
        assertNull(audioSourceRevisionHeader("content", "a".repeat(64)))
        assertNull(audioSourceRevisionHeader("file", "a".repeat(64)))
        assertNull(audioSourceRevisionHeader("https", "unknown"))
        assertNull(audioSourceRevisionHeader("https", null))
    }
}
