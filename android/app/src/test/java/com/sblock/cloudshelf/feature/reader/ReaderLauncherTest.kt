package com.sblock.cloudshelf.feature.reader

import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaFile
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ReaderLauncherTest {
    private fun item(kind: MediaKind, name: String, mediaType: String = "application/octet-stream") = MediaItem(
        id = "id", libraryId = "library", kind = kind, title = "Title", sortTitle = "title", summary = null, description = null,
        artwork = emptyMap(),
        files = listOf(MediaFile("file", "primary", 0, name, name, mediaType, 10, "c".repeat(64), "https://example.invalid/$name")),
        details = MediaDetails.Movie(null, null),
    )

    @Test fun comicsAlwaysOpenInThePageReader() {
        assertEquals(ReaderEngine.PAGES, ReaderLauncher.engineFor(item(MediaKind.COMIC, "Vol 1.cbz")))
        assertEquals(ReaderEngine.PAGES, ReaderLauncher.engineFor(item(MediaKind.COMIC, "Vol 1.pdf"), PdfView.TEXT))
    }

    @Test fun epubBooksOpenInTheTextReader() {
        assertEquals(ReaderEngine.TEXT, ReaderLauncher.engineFor(item(MediaKind.BOOK, "Book.epub")))
        assertEquals(ReaderEngine.TEXT, ReaderLauncher.engineFor(item(MediaKind.BOOK, "Book", "application/epub+zip")))
    }

    @Test fun pdfBooksOpenInTheViewLastUsed() {
        val pdf = item(MediaKind.BOOK, "Book.PDF")
        assertEquals(ReaderEngine.PAGES, ReaderLauncher.engineFor(pdf))
        assertEquals(ReaderEngine.TEXT, ReaderLauncher.engineFor(pdf, PdfView.TEXT))
        assertEquals(ReaderEngine.PAGES, ReaderLauncher.engineFor(item(MediaKind.BOOK, "Book", "application/pdf")))
    }

    @Test fun otherThingsAreNotReadable() {
        assertNull(ReaderLauncher.engineFor(item(MediaKind.BOOK, "Book.mobi")))
        assertNull(ReaderLauncher.engineFor(item(MediaKind.GAME, "Game.pdf")))
        assertFalse(ReaderLauncher.canRead(item(MediaKind.MUSIC, "Song.mp3")))
        assertTrue(ReaderLauncher.canRead(item(MediaKind.UNKNOWN, "Loose.epub")))
    }
}
