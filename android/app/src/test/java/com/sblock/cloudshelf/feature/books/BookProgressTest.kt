package com.sblock.cloudshelf.feature.books

import org.junit.Assert.*
import org.junit.Test

class BookProgressTest {
    @Test fun wholeBookProgressUsesTextWeights() {
        assertEquals(0f, bookProgress(listOf(10, 90), 0, 0f), .0001f)
        assertEquals(.1f, bookProgress(listOf(10, 90), 1, 0f), .0001f)
        assertEquals(.55f, bookProgress(listOf(10, 90), 1, .5f), .0001f)
        assertEquals(1f, bookProgress(listOf(10, 90), 1, 1f), .0001f)
    }
    @Test fun ignoresMarkupAndStyleForEstimatedLength() {
        assertEquals(10L, chapterTextWeight("<html><head><title>Ignored</title></head><body><style>p{color:black}</style><p>Hello world</p></body></html>"))
        assertEquals(1L, chapterTextWeight("<img src='cover.jpg'/>"))
    }
    @Test fun bookmarkRestorationSnapsToWholePages() {
        assertEquals(0, pageIndexForFraction(0f, 8))
        assertEquals(4, pageIndexForFraction(.5f, 8))
        assertEquals(8, pageIndexForFraction(1f, 8))
        assertEquals(0, pageIndexForFraction(.8f, 0))
    }
    @Test fun progressRemainsBoundedForEmptyOrInvalidWeights() {
        assertEquals(0f, bookProgress(emptyList(), 0, 0f), 0f)
        assertEquals(1f, bookProgress(listOf(0, -1), 10, 4f), 0f)
    }
    @Test fun wholeBookPagesCountMeasuredChaptersAndEstimateTheRest() {
        // Chapter 1 measured at 10 pages for 1000 characters: 100 per page, so 500 and 2000 estimate 5 and 20.
        val weights = listOf(500L, 1000L, 2000L)
        assertEquals(0, pagesBeforeChapter(weights, mapOf(1 to 10), 0))
        assertEquals(5, pagesBeforeChapter(weights, mapOf(1 to 10), 1))
        assertEquals(15, pagesBeforeChapter(weights, mapOf(1 to 10), 2))
        assertEquals(35, bookPageCount(weights, mapOf(1 to 10)))
        // Once laid out, a chapter counts its real pages: the next chapter starts right after its last page.
        assertEquals(17, pagesBeforeChapter(weights, mapOf(0 to 7, 1 to 10), 2))
    }
    @Test fun aOnePageCoverDoesNotSetTheTextPerPage() {
        // A cover (almost no text, one page) opened first: the rest still count a page each, not 300,000.
        val book = listOf(1L, 300_000L, 200_000L)
        assertEquals(3, bookPageCount(book, mapOf(0 to 1)))
        // Once a full chapter is measured, it sets the estimate and the cover keeps its one page.
        assertEquals(501, bookPageCount(book, mapOf(0 to 1, 1 to 300)))
    }
    @Test fun wholeBookPagesStayPositiveWithoutMeasurements() {
        assertEquals(2, pagesBeforeChapter(listOf(5L, 9L, 1L), emptyMap(), 2))
        assertEquals(1, bookPageCount(emptyList(), emptyMap()))
        assertEquals(1, pagesBeforeChapter(listOf(1L, 1000L), mapOf(1 to 1, 7 to 3), 1))
        assertEquals(6, pagesBeforeChapter(listOf(0L, -1L, 4L), mapOf(2 to 4), 10))
    }

    @Test fun bookPagePositionIsTheInverseOfThePageNumbers() {
        val weights = listOf(10L, 30L, 20L)
        val measured = mapOf(0 to 2, 1 to 6)
        // Chapter 0 holds pages 0 and 1, chapter 1 pages 2 to 7, chapter 2 (estimated at 5 text a page) 8 to 11.
        assertEquals(0 to 0f, bookPagePosition(weights, measured, 0))
        assertEquals(0 to 1f, bookPagePosition(weights, measured, 1))
        assertEquals(1 to 0f, bookPagePosition(weights, measured, 2))
        assertEquals(1, bookPagePosition(weights, measured, 5).first)
        assertEquals(.6f, bookPagePosition(weights, measured, 5).second, .0001f)
        assertEquals(2 to 0f, bookPagePosition(weights, measured, 8))
        assertEquals(2 to 1f, bookPagePosition(weights, measured, 11))
        assertEquals(2 to 1f, bookPagePosition(weights, measured, 99))
        for (page in 0 until bookPageCount(weights, measured)) {
            val (chapter, fraction) = bookPagePosition(weights, measured, page)
            val within = pageIndexForFraction(fraction, pagesInChapter(weights, measured, chapter) - 1)
            assertEquals("page $page", page, pagesBeforeChapter(weights, measured, chapter) + within)
        }
    }
}
