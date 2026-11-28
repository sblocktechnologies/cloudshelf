package com.sblock.cloudshelf.feature.books

import com.sblock.cloudshelf.feature.reader.SearchText
import org.junit.Assert.*
import org.junit.Test

class BookSearchTest {
    @Test fun foldingIgnoresCaseSpacesAndInvisibleMarks() {
        assertEquals("the cat", SearchText.foldQuery("  The\u00a0\n  CAT "))
        assertEquals("shelf", SearchText.foldQuery("she\u00adlf\u200b"))
        assertTrue(SearchText.searchable("ab"))
        assertFalse(SearchText.searchable("a"))
        assertTrue("One kanji is worth searching", SearchText.searchable("猫"))
    }

    @Test fun chapterTextIsTheBodyWithoutRubyScriptsOrTags() {
        val text = ChapterText.parse(
            "<?xml version='1.0'?><html><head><title>Not this</title><style>p{}</style></head>" +
                "<body class='x'><h1>Chapter&#160;One</h1><p>Fish &amp; <b>chips</b></p>" +
                "<p><ruby>漢字<rt>かんじ</rt></ruby>を読む</p><script>var hidden = 1</script><!-- note -->" +
                "<a id='n1'/><p>Last &#x263A; &unknown;</p></body></html>",
        )
        assertEquals("Chapter\u00a0OneFish & chips漢字を読むLast ☺ &unknown;".let { SearchText.collapse(it).first }, text.display)
        assertEquals(text.display.length, text.folded.length)
        assertFalse(text.display.contains("Not this"))
        assertFalse(text.display.contains("かんじ"))
        assertFalse(text.display.contains("hidden"))
        assertEquals(listOf(text.folded.indexOf("漢字を")), SearchText.occurrences(text.folded, SearchText.foldQuery("漢字を")))
    }

    @Test fun snippetsSeparateParagraphsAndMarkWhereTheyWereCut() {
        val words = (1..40).joinToString(" ") { "word$it" }
        val text = ChapterText.parse("<body><p>$words</p><p>Second paragraph with the needle in it.</p></body>")
        val at = text.folded.indexOf("needle")
        val snippet = text.snippet(at, "needle".length)
        assertTrue(snippet, snippet.startsWith("…"))
        assertTrue("A new paragraph reads as a space: $snippet", snippet.contains("word40 Second"))
        assertTrue(snippet.contains("needle"))
    }

    @Test fun occurrencesCountLeftToRightWithoutOverlap() {
        assertEquals(listOf(0, 2), SearchText.occurrences("aaaa", "aa"))
        val ranges = SearchText.matchRanges("Cat, CAT and  the cat", "cat")
        assertEquals(listOf(0..2, 5..7, 18..20), ranges)
        assertEquals(listOf(4..16), SearchText.matchRanges("say Hello   world", "hello world"))
    }

    @Test fun aTapOrSwipeDuringATurnAsksForOneMoreTurn() {
        fun gesture(x: Float, dx: Float, dy: Float = 0f, ms: Long = 80, progression: PageProgression = PageProgression.LTR) =
            queuedTurnGesture(x, dx, dy, ms, 1000, 8f, 48f, 400, progression)
        assertEquals(true, gesture(900f, 2f))
        assertEquals(false, gesture(100f, -3f))
        assertNull("The middle third does not turn", gesture(500f, 0f))
        assertNull("A long press does not turn", gesture(900f, 0f, ms = 600))
        assertEquals(true, gesture(800f, -200f))
        assertEquals(false, gesture(200f, 200f))
        assertNull("A vertical drag does not turn", gesture(500f, 10f, 200f))
        // Vertical Japanese runs right to left: the left side and a left-to-right swipe go on.
        assertEquals(true, gesture(100f, 0f, progression = PageProgression.RTL))
        assertEquals(true, gesture(200f, 200f, progression = PageProgression.RTL))
    }
}
