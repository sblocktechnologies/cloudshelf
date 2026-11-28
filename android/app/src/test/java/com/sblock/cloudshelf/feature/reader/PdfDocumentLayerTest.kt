package com.sblock.cloudshelf.feature.reader

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PdfDocumentLayerTest {
    private val sha = "b".repeat(64)

    // One page, 1000 by 2000 units, two blocks. Words are 100 wide with 20 between them.
    private val layer = PdfTextLayer.parse(JSONObject("""
        {"apiVersion":"cloudshelf/v1","data":{"version":1,"documentSha256":"${sha.uppercase()}","pageCount":2,"unitsPerPoint":10,"pages":[
          {"index":0,"width":1000,"height":2000,"lines":[
            {"box":[100,100,460,140],"text":"The quick brown","words":[100,200,220,320,340,460],"block":0},
            {"box":[100,150,340,190],"text":"fox jum-","words":[100,200,220,340],"block":0},
            {"box":[100,200,200,240],"text":"ped.","words":[100,200],"block":0},
            {"box":[100,400,320,440],"text":"Second block","words":[100,200,220,320],"block":1}
          ]},
          {"index":1,"width":1000,"height":2000,"lines":[
            {"box":[100,100,320,140],"text":"Quick again","words":[100,200,220,320],"block":0}
          ]}
        ]}}
    """.trimIndent()))

    @Test fun parsesPagesLinesAndWords() {
        assertEquals(sha, layer.documentSha256)
        val page = checkNotNull(layer.page(0))
        assertEquals(4, page.lines.size)
        assertEquals(3, page.lines[0].wordCount)
        assertNull(layer.page(5))
    }

    @Test fun blockAtFindsTheParagraphUnderAPoint() {
        val page = checkNotNull(layer.page(0))
        assertEquals(0, page.blockAt(0.2f, 0.06f))
        assertEquals(1, page.blockAt(0.2f, 0.21f))
        assertNull(page.blockAt(0.9f, 0.9f))
    }

    @Test fun blockTextJoinsLinesAndClosesHyphenatedWords() {
        val page = checkNotNull(layer.page(0))
        assertEquals("The quick brown fox jumped.", page.blockText(0))
        assertEquals(3, page.blockRects(0).size)
        // A line-end hyphen before a lower-case letter is taken as a split word. A real compound broken
        // at its hyphen loses it; that is the accepted cost of reading split words whole.
        assertEquals("wellknown fact", PdfTextPage.joinLines(listOf("well-", "known fact")))
        assertEquals("a - b", PdfTextPage.joinLines(listOf("a -", "b")))
        assertEquals("Mary- Ann", PdfTextPage.joinLines(listOf("Mary-", "Ann")))
    }

    @Test fun findReturnsWordAlignedRectanglesAndIgnoresCase() {
        val page = checkNotNull(layer.page(0))
        val matches = page.find("QUICK")
        assertEquals(1, matches.size)
        val rect = matches.single().single()
        assertEquals(0.22f, rect.left, 0.0001f)
        assertEquals(0.32f, rect.right, 0.0001f)
        assertEquals(0.05f, rect.top, 0.0001f)
        assertEquals(0.07f, rect.bottom, 0.0001f)
        assertTrue(page.find("zebra").isEmpty())
        assertTrue(page.find("  ").isEmpty())
    }

    @Test fun findFollowsAPhraseAcrossALineBreak() {
        val match = checkNotNull(layer.page(0)).find("brown fox").single()
        assertEquals(2, match.size)
        assertEquals(0.34f, match[0].left, 0.0001f)
        assertEquals(0.46f, match[0].right, 0.0001f)
        assertEquals(0.1f, match[1].left, 0.0001f)
        assertEquals(0.2f, match[1].right, 0.0001f)
    }

    @Test fun searchListsHitsInPageOrderWithSnippets() {
        val hits = layer.search("quick")
        assertEquals(listOf(0, 1), hits.map { it.page })
        assertTrue(hits[0].snippet.contains("quick brown"))
        // The snippet closes the word the page breaks at a line end.
        assertTrue(layer.search("fox").single().snippet.contains("fox jumped."))
        assertTrue(layer.search("q").isEmpty())
        assertEquals(1, layer.search("quick", limit = 1).size)
    }

    @Test fun summaryKeepsOnlyOutlineEntriesInsideTheDocument() {
        val summary = PdfDocumentSummary.parse(JSONObject("""
            {"data":{"version":1,"documentSha256":"$sha","pageCount":10,"unitsPerPoint":10,"pageSizes":[],
             "outline":[{"title":"One","page":0,"level":0},{"title":"  ","page":1,"level":0},{"title":"Deep","page":4,"level":1},{"title":"Lost","page":10,"level":0}],
             "text":{"available":true,"words":900,"pages":9,"edition":true}}}
        """.trimIndent()))
        assertEquals(listOf("One", "Deep"), summary.outline.map { it.title })
        assertTrue(summary.hasText && summary.hasTextEdition)
        assertEquals("One", summary.sectionAt(3))
        assertEquals("Deep", summary.sectionAt(9))
        val scan = PdfDocumentSummary.parse(JSONObject("""{"version":1,"documentSha256":"$sha","pageCount":3,"outline":[],"text":{"available":false,"edition":false}}"""))
        assertFalse(scan.hasText || scan.hasTextEdition)
        assertNull(scan.sectionAt(0))
    }
}
