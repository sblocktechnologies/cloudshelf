package com.sblock.cloudshelf

import org.junit.Assert.assertEquals
import org.junit.Test

class TextPageLabelTest {
    @Test fun onePageShowsTheScreenNumber() {
        assertEquals("1", textPageLabel(1, 1))
        assertEquals("12", textPageLabel(12, 1))
    }
    @Test fun twoPagesShowThePairLikeFacingPages() {
        assertEquals("1–2", textPageLabel(1, 2))
        assertEquals("3–4", textPageLabel(2, 2))
        assertEquals("19–20", textPageLabel(10, 2))
    }
}
