package com.sblock.cloudshelf.ui.collection

import org.junit.Assert.assertEquals
import org.junit.Test

class CoverShelfScaleTest {
    // A CD case (142 x 125 mm) and a bound book (140.7 x 210 mm) on a compact shelf: 64 dp per 140 mm, 104 dp stage.
    private val cd = 64f * 142f / 140f to 1.136f
    private val book = 64f * 140.7f / 140f to .67f

    @Test fun aRowOfAlbumsGrowsUntilItsCoversFillTheStage() {
        val scale = coverShelfScale(listOf(cd, cd), 104f)
        val (width, ratio) = cd
        assertEquals(104f, (width * scale - 6f) * .94f / ratio, .01f)
    }

    @Test fun aRowWithABookKeepsItsPhysicalScale() {
        assertEquals(1f, coverShelfScale(listOf(book, cd), 104f), 0f)
        assertEquals(1f, coverShelfScale(listOf(book), 104f), 0f)
    }

    @Test fun anEmptyRowKeepsItsScale() {
        assertEquals(1f, coverShelfScale(emptyList(), 104f), 0f)
    }
}
