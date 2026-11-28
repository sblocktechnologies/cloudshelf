package com.sblock.cloudshelf.feature.books

import java.io.File
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import org.junit.Assert.*
import org.junit.Test

class EpubArchiveTest {
    @Test fun internalPathsCannotEscapeArchive() {
        assertEquals("OPS/images/cover.jpg", resolveEpubPath("OPS/text/chapter.xhtml", "../images/cover.jpg"))
        assertEquals("OPS/chapter one.xhtml", resolveEpubPath("OPS/package.opf", "chapter%20one.xhtml#start"))
        for (path in listOf("../../secret", "%2e%2e/secret", "https://example.com/x", "//evil/x", "/etc/passwd", "a%5cb", "a%00b")) {
            assertNull(path, resolveEpubPath("", path))
        }
    }

    @Test fun readsSpineAndNavigationWithoutExtractingFiles() {
        val file = epub()
        try {
            EpubArchive(file).use { book ->
                assertEquals(listOf(EpubChapter("OPS/chapter.xhtml", "First chapter", named = true)), book.chapters)
                assertEquals("application/xhtml+xml", book.mediaType(book.chapters[0].path))
                assertTrue(book.read(book.chapters[0].path).isNotEmpty())
                assertThrows(IllegalArgumentException::class.java) { book.read("../secret") }
                assertThrows(IllegalArgumentException::class.java) { book.read("OPS/chapter.xhtml", 2) }
            }
        } finally { file.delete() }
    }

    @Test fun readsNavigationWithPlainDoctypeAndLabelsUnnamedSpineItemsByPosition() {
        val file = epub("PLAIN_DOCTYPE")
        try {
            EpubArchive(file).use { book ->
                assertEquals("First chapter", book.chapters[0].label(0))
                assertTrue(book.chapters[0].named)
            }
        } finally { file.delete() }
        assertEquals("Chapter 7", EpubChapter("OPS/front.xhtml", "front").label(6))
    }

    @Test fun rejectsEncryptionAndXmlEntities() {
        for (extra in listOf("META-INF/encryption.xml", "DOCTYPE")) {
            val file = epub(extra)
            try { assertThrows(Exception::class.java) { EpubArchive(file).close() } } finally { file.delete() }
        }
    }

    @Test fun readsVerticalJapaneseLayoutHintsFromPackageAndStyles() {
        val file = layoutEpub()
        try {
            EpubArchive(file).use { book ->
                assertEquals(
                    EpubLayoutHints("ja-JP", EpubWritingMode.VERTICAL_RL, PageProgression.RTL),
                    book.layoutHints,
                )
            }
        } finally { file.delete() }
    }

    @Test fun writingModeDetectionIgnoresCommentsAndRejectsAmbiguousStyles() {
        assertEquals(EpubWritingMode.VERTICAL_RL, declaredWritingMode("/* writing-mode: horizontal-tb */ body{-epub-writing-mode:vertical-rl}"))
        assertNull(declaredWritingMode("html{writing-mode:vertical-rl}.preview{writing-mode:horizontal-tb}"))
        assertNull(declaredWritingMode("body{color:black}"))
    }

    private fun epub(extra: String = ""): File {
        val file = File.createTempFile("book-test", ".epub")
        ZipOutputStream(file.outputStream()).use { zip ->
            fun entry(name: String, content: String) {
                zip.putNextEntry(ZipEntry(name)); zip.write(content.toByteArray()); zip.closeEntry()
            }
            entry("META-INF/container.xml", """<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OPS/package.opf"/></rootfiles></container>""")
            entry("OPS/package.opf", (if (extra == "DOCTYPE") "<!DOCTYPE package [<!ENTITY x SYSTEM 'file:///etc/passwd'>]>" else "") + """<package xmlns="http://www.idpf.org/2007/opf"><manifest><item id="c" href="chapter.xhtml" media-type="application/xhtml+xml"/><item id="n" href="nav.xhtml" properties="nav" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c"/></spine></package>""")
            entry("OPS/nav.xhtml", (if (extra == "PLAIN_DOCTYPE") "<!DOCTYPE html>\n" else "") + """<html xmlns="http://www.w3.org/1999/xhtml"><body><nav><a href="chapter.xhtml">First chapter</a></nav></body></html>""")
            entry("OPS/chapter.xhtml", "<html><body><p>Readable text</p></body></html>")
            if (extra == "META-INF/encryption.xml") entry(extra, "<encryption/>")
        }
        return file
    }

    private fun layoutEpub(): File {
        val file = File.createTempFile("vertical-book-test", ".epub")
        ZipOutputStream(file.outputStream()).use { zip ->
            fun entry(name: String, content: String) {
                zip.putNextEntry(ZipEntry(name)); zip.write(content.toByteArray()); zip.closeEntry()
            }
            entry("META-INF/container.xml", """<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OPS/package.opf"/></rootfiles></container>""")
            entry("OPS/package.opf", """<package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/"><metadata><dc:language>ja-JP</dc:language></metadata><manifest><item id="c" href="chapter.xhtml" media-type="application/xhtml+xml"/><item id="s" href="book.css" media-type="text/css"/></manifest><spine page-progression-direction="rtl"><itemref idref="c"/></spine></package>""")
            entry("OPS/chapter.xhtml", "<html><head><link rel='stylesheet' href='book.css'/></head><body><p>縦書き</p></body></html>")
            entry("OPS/book.css", "html { -webkit-writing-mode: vertical-rl; }")
        }
        return file
    }
}
