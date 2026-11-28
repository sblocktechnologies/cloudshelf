package com.sblock.cloudshelf.data.download

import androidx.test.ext.junit.runners.AndroidJUnit4
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class GameDownloadWorkerTest {
    @Test fun everyChunkUsesAnAuthenticatedBoundedRangeWithoutFollowingRedirects() {
        val server = MockWebServer().also { it.start() }
        try {
            server.enqueue(MockResponse().setResponseCode(206).setHeader("Content-Range", "bytes 0-3/8").setBody("comp"))
            server.enqueue(MockResponse().setResponseCode(206).setHeader("Content-Range", "bytes 4-7/8").setBody("lete"))

            openGameDownloadConnection(server.url("/game.iso").toString(), 0, 3, "secret").also {
                assertEquals(206, it.responseCode)
                assertEquals(false, it.instanceFollowRedirects)
                it.disconnect()
            }
            openGameDownloadConnection(server.url("/game.iso").toString(), 4, 7, "secret").also {
                assertEquals(206, it.responseCode)
                it.disconnect()
            }

            server.takeRequest().apply {
                assertEquals("Bearer secret", getHeader("Authorization"))
                assertEquals("bytes=0-3", getHeader("Range"))
            }
            server.takeRequest().apply {
                assertEquals("Bearer secret", getHeader("Authorization"))
                assertEquals("bytes=4-7", getHeader("Range"))
            }
        } finally {
            server.shutdown()
        }
    }

    @Test fun chunkBoundsAndContentRangeCoverTheFileExactly() {
        assertEquals(31L, boundedRangeEnd(0, 100, 32))
        assertEquals(63L, boundedRangeEnd(32, 100, 32))
        assertEquals(99L, boundedRangeEnd(96, 100, 32))
        assertEquals("bytes 96-99/100", expectedContentRange(96, 99, 100))
    }
}
