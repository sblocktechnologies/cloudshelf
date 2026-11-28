package com.sblock.cloudshelf.ui

import androidx.test.ext.junit.runners.AndroidJUnit4
import com.sblock.cloudshelf.ui.detail.metadataPlainText
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class BookMetadataTextTest {
    @Test fun publisherMarkupIsReadableNotLiteralHtml() {
        val text = metadataPlainText("<B>Humanity&mdash;it&rsquo;s time.</B><BR />&quot;Read this&quot;&#160;")
        assertTrue(text.contains("Humanity—it’s time."))
        assertTrue(text.contains("\"Read this\""))
        assertFalse(text.contains("<B>"))
        assertFalse(text.contains("&mdash;"))
    }
    @Test fun plainMetadataIsPreserved() {
        assertEquals("Little, Brown and Company", metadataPlainText("Little, Brown and Company"))
        assertEquals("9780316595667", metadataPlainText("9780316595667"))
    }
}
