package com.sblock.cloudshelf.feature.notebooks

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class NotebookInkTest {
    @Test fun pointerCoordinatesNormalizeToPageMillimetresAndClampPressure() {
        val point = normalizeInkPoint(50f, 25f, 100f, 100f, 200f, 300f, 1.4f)
        assertEquals(100f, point.x, .001f)
        assertEquals(75f, point.y, .001f)
        assertEquals(1f, point.pressure!!, .001f)

        assertNull(normalizeInkPoint(0f, 0f, 0f, 0f, 200f, 300f, Float.NaN).pressure)
    }

    @Test fun paperGeometryUsesConfiguredMillimetreSpacing() {
        assertEquals(listOf(7f, 14f, 21f, 28f), paperLinePositions(30f, 7f))
        assertEquals(148f / 210f, pageAspectRatio(148f, 210f), .0001f)
        assertEquals(emptyList<Float>(), paperLinePositions(30f, 0f))
    }
}
