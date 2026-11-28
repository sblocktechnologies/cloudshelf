package com.sblock.cloudshelf.data.download

import org.junit.Assert.assertEquals
import org.junit.Test

class DownloadErrorMessageTest {
    @Test
    fun keepsTheExceptionMessage() {
        assertEquals("Server returned HTTP 503", downloadErrorMessage(java.io.IOException("Server returned HTTP 503")))
    }

    @Test
    fun namesExceptionsWithoutAMessage() {
        // SingleDocumentFile.renameTo throws this with no message; it used to show only "Download failed".
        assertEquals("Download failed (UnsupportedOperationException)", downloadErrorMessage(UnsupportedOperationException()))
    }
}
