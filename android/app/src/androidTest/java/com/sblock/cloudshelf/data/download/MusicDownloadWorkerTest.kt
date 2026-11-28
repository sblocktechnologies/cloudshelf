package com.sblock.cloudshelf.data.download

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.security.MessageDigest

@RunWith(AndroidJUnit4::class)
class MusicDownloadWorkerTest {
    @Test fun exactSizeAndSha256AreBothRequired() {
        val file = File(InstrumentationRegistry.getInstrumentation().targetContext.cacheDir, "music-verification-test").apply { writeText("complete") }
        try {
            val hash = MessageDigest.getInstance("SHA-256").digest(file.readBytes()).joinToString("") { "%02x".format(it) }
            assertTrue(verifyMusicFile(file, 8, hash))
            assertFalse(verifyMusicFile(file, 7, hash))
            assertFalse(verifyMusicFile(file, 8, "0".repeat(64)))
        } finally {
            file.delete()
        }
    }

    @Test fun resumedRequestsSendRangeAuthenticationAndIdentityEncodingIsCanonical() {
        val server = MockWebServer().also { it.start() }
        try {
            server.enqueue(MockResponse().setResponseCode(206).setHeader("Content-Range", "bytes 4-7/8").setBody("lete"))
            openMusicDownloadConnection(server.url("/track.flac").toString(), 4, "secret").also {
                assertEquals(206, it.responseCode)
                it.disconnect()
            }
            server.takeRequest().apply {
                assertEquals("Bearer secret", getHeader("Authorization"))
                assertEquals("bytes=4-", getHeader("Range"))
                assertEquals("identity", getHeader("Accept-Encoding"))
            }
            assertTrue(MusicStorage.validIdentity("track_123", "a".repeat(64)))
            assertFalse(MusicStorage.validIdentity("../track", "a".repeat(64)))
            assertFalse(MusicStorage.validIdentity("track", "not-a-hash"))
        } finally {
            server.shutdown()
        }
    }
}
