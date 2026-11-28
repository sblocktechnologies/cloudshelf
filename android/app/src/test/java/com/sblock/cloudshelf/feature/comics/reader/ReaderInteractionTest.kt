package com.sblock.cloudshelf.feature.comics.reader

import org.junit.Assert.assertEquals
import org.junit.Test

class ReaderInteractionTest {
    @Test fun `double tap toggles fit and high detail`() {
        val zoomed = ReaderInteraction.doubleTap(ReaderZoomState())
        assertEquals(2.5f, zoomed.scale)
        assertEquals(ReaderZoomState(), ReaderInteraction.doubleTap(zoomed))
    }

    @Test fun `pinch clamps scale and reset clears normalized pan`() {
        var state = ReaderInteraction.setScale(ReaderZoomState(), 20f)
        assertEquals(8f, state.scale)
        state = ReaderInteraction.pan(state, 2f, -2f)
        assertEquals(1f, state.panXFraction)
        assertEquals(-1f, state.panYFraction)
        assertEquals(ReaderZoomState(), ReaderInteraction.setScale(state, 1f))
    }

    @Test fun `fit swipe turns once while vertical diagonal pinch and cancellation do not`() {
        assertEquals(ReaderGestureResult.PHYSICAL_RIGHT, gesture(dx = -80f))
        assertEquals(ReaderGestureResult.NONE, gesture(dx = -80f, dy = 90f))
        assertEquals(ReaderGestureResult.NONE, gesture(dx = -80f, pinched = true))
        assertEquals(ReaderGestureResult.NONE, gesture(dx = -80f, cancelled = true))
    }

    @Test fun `zoom drag pans until a new gesture starts at edge and crosses handoff`() {
        assertEquals(ReaderGestureResult.PAN, gesture(dx = -200f, zoom = 3f, right = false))
        assertEquals(ReaderGestureResult.PAN, gesture(dx = -40f, zoom = 3f, right = true))
        assertEquals(ReaderGestureResult.PHYSICAL_RIGHT, gesture(dx = -60f, zoom = 3f, right = true))
    }

    @Test fun `input mapping reverses shoulder semantics for RTL`() {
        assertEquals(ReaderInputCommand.PREVIOUS, ReaderInputMapper.map(ReaderInput.L1, ReadingDirection.LTR))
        assertEquals(ReaderInputCommand.NEXT, ReaderInputMapper.map(ReaderInput.L1, ReadingDirection.RTL))
        assertEquals(ReaderInputCommand.PREVIOUS, ReaderInputMapper.map(ReaderInput.PAGE_UP, ReadingDirection.RTL))
        assertEquals(ReaderInputCommand.TOGGLE_CHROME, ReaderInputMapper.map(ReaderInput.ACTIVATE, ReadingDirection.LTR))
    }

    private fun gesture(
        dx: Float,
        dy: Float = 0f,
        zoom: Float = 1f,
        left: Boolean = false,
        right: Boolean = false,
        pinched: Boolean = false,
        cancelled: Boolean = false,
    ) = ReaderInteraction.arbitrate(ReaderDrag(dx, dy, 1f, zoom, left, right, pinched, cancelled))
}
