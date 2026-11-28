package com.sblock.cloudshelf.feature.reader

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class PdfPageMapTest {
    private val json = """
        {"version":1,"documentSha256":"${"a".repeat(64)}","pageCount":6,"chapters":[
          {"href":"text/c0001.xhtml","firstPage":0,"lastPage":1,"starts":[0,0.4]},
          {"href":"text/c0002.xhtml","firstPage":2,"lastPage":5,"starts":[0,0.25,0.5,0.9]}
        ]}
    """.trimIndent()

    private fun map() = checkNotNull(PdfPageMap.parse(JSONObject(json), expectedChapters = 2))

    @Test fun pageAtFindsThePageHoldingAChapterPosition() {
        val map = map()
        assertEquals(0, map.pageAt(0, 0f))
        assertEquals(0, map.pageAt(0, 0.39f))
        assertEquals(1, map.pageAt(0, 0.4f))
        assertEquals(1, map.pageAt(0, 1f))
        assertEquals(2, map.pageAt(1, 0.1f))
        assertEquals(4, map.pageAt(1, 0.6f))
        assertEquals(5, map.pageAt(1, 1f))
    }

    @Test fun pageAtToleratesBadInput() {
        val map = map()
        assertEquals(0, map.pageAt(-3, Float.NaN))
        assertEquals(5, map.pageAt(99, 2f))
    }

    @Test fun positionOfIsWhereThePageStarts() {
        val map = map()
        assertEquals(PdfPageMap.Position(0, 0f), map.positionOf(0))
        assertEquals(PdfPageMap.Position(0, 0.4f), map.positionOf(1))
        assertEquals(PdfPageMap.Position(1, 0.5f), map.positionOf(4))
        assertEquals(PdfPageMap.Position(1, 0.9f), map.positionOf(99))
        assertEquals(PdfPageMap.Position(0, 0f), map.positionOf(-1))
    }

    @Test fun everyPageRoundTripsThroughItsStart() {
        val map = map()
        for (page in 0 until map.pageCount) {
            val position = map.positionOf(page)
            assertEquals("page $page", page, map.pageAt(position.chapter, position.fraction))
        }
    }

    @Test fun aMapThatDoesNotMatchTheBookIsRejected() {
        assertNotNull(PdfPageMap.parse(JSONObject(json), 2))
        assertNull("wrong chapter count", PdfPageMap.parse(JSONObject(json), 3))
        assertNull("wrong version", PdfPageMap.parse(JSONObject(json.replace("\"version\":1", "\"version\":2")), 2))
        assertNull("pages out of order", PdfPageMap.parse(JSONObject(json.replace("\"firstPage\":2", "\"firstPage\":3")), 2))
        assertNull("missing starts", PdfPageMap.parse(JSONObject(json.replace("[0,0.4]", "[0]")), 2))
        assertNull("pages not covered", PdfPageMap.parse(JSONObject(json.replace("\"pageCount\":6", "\"pageCount\":7")), 2))
    }
}
