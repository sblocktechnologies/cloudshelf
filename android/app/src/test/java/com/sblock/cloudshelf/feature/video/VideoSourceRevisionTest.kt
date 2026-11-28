package com.sblock.cloudshelf.feature.video

import org.junit.Assert.*
import org.junit.Test

class VideoSourceRevisionTest {
    @Test fun everyRemoteOpenUsesTheImmutableSelectedKey() {
        val hash = "a".repeat(64)
        for (scheme in listOf("http", "https")) repeat(3) {
            assertEquals("\"sha256-$hash\"", videoSourceRevisionHeader(scheme, "video-sha256:$hash"))
        }
    }
    @Test fun invalidSelectedRevisionFailsClosedButLocalAndSeparateSidecarsAreUnaffected() {
        assertThrows(IllegalArgumentException::class.java) { videoSourceRevisionHeader("https", "video-sha256:unknown") }
        assertThrows(IllegalArgumentException::class.java) { videoSourceRevisionHeader("https", "unscoped") }
        assertNull(videoSourceRevisionHeader("content", "video-sha256:unknown"))
        assertNull(videoSourceRevisionHeader("file", null))
        assertNull(videoSourceRevisionHeader("https", null))
    }
}
