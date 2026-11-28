package com.sblock.cloudshelf.feature.comics.reader

import kotlin.math.abs

data class ReaderZoomState(
    val scale: Float = 1f,
    val panXFraction: Float = 0f,
    val panYFraction: Float = 0f,
) {
    init { require(scale in 1f..ReaderInteraction.MAX_SCALE) }
}

enum class ReaderGestureResult { NONE, PAN, PHYSICAL_LEFT, PHYSICAL_RIGHT }

data class ReaderDrag(
    val deltaX: Float,
    val deltaY: Float,
    val density: Float,
    val zoomScale: Float,
    val atLeftEdge: Boolean,
    val atRightEdge: Boolean,
    val pinched: Boolean = false,
    val cancelled: Boolean = false,
)

object ReaderInteraction {
    const val MAX_SCALE = 8f
    const val DOUBLE_TAP_SCALE = 2.5f
    private const val SWIPE_DP = 64f
    private const val EDGE_HANDOFF_DP = 48f

    fun setScale(state: ReaderZoomState, value: Float): ReaderZoomState = state.copy(
        scale = value.coerceIn(1f, MAX_SCALE),
        panXFraction = if (value <= 1f) 0f else state.panXFraction.coerceIn(-1f, 1f),
        panYFraction = if (value <= 1f) 0f else state.panYFraction.coerceIn(-1f, 1f),
    )

    fun doubleTap(state: ReaderZoomState): ReaderZoomState =
        if (state.scale > 1f) ReaderZoomState() else ReaderZoomState(DOUBLE_TAP_SCALE)

    fun pan(state: ReaderZoomState, dxFraction: Float, dyFraction: Float): ReaderZoomState =
        if (state.scale <= 1f) state else state.copy(
            panXFraction = (state.panXFraction + dxFraction).coerceIn(-1f, 1f),
            panYFraction = (state.panYFraction + dyFraction).coerceIn(-1f, 1f),
        )

    fun arbitrate(drag: ReaderDrag): ReaderGestureResult {
        if (drag.cancelled || drag.pinched || drag.density <= 0f) return ReaderGestureResult.NONE
        if (abs(drag.deltaY) >= abs(drag.deltaX)) return if (drag.zoomScale > 1f) ReaderGestureResult.PAN else ReaderGestureResult.NONE
        val threshold = (if (drag.zoomScale > 1f) EDGE_HANDOFF_DP else SWIPE_DP) * drag.density
        if (abs(drag.deltaX) < threshold) return if (drag.zoomScale > 1f) ReaderGestureResult.PAN else ReaderGestureResult.NONE
        if (drag.zoomScale > 1f) {
            if (drag.deltaX > 0 && !drag.atLeftEdge) return ReaderGestureResult.PAN
            if (drag.deltaX < 0 && !drag.atRightEdge) return ReaderGestureResult.PAN
        }
        return if (drag.deltaX > 0) ReaderGestureResult.PHYSICAL_LEFT else ReaderGestureResult.PHYSICAL_RIGHT
    }
}

enum class ReaderInput { LEFT, RIGHT, UP, DOWN, PAGE_UP, PAGE_DOWN, L1, R1, ACTIVATE, BACK }
enum class ReaderInputCommand { PHYSICAL_LEFT, PHYSICAL_RIGHT, PREVIOUS, NEXT, TOGGLE_CHROME, BACK }

object ReaderInputMapper {
    fun map(input: ReaderInput, direction: ReadingDirection): ReaderInputCommand = when (input) {
        ReaderInput.LEFT -> ReaderInputCommand.PHYSICAL_LEFT
        ReaderInput.RIGHT -> ReaderInputCommand.PHYSICAL_RIGHT
        ReaderInput.UP, ReaderInput.PAGE_UP -> ReaderInputCommand.PREVIOUS
        ReaderInput.DOWN, ReaderInput.PAGE_DOWN -> ReaderInputCommand.NEXT
        ReaderInput.L1 -> if (direction == ReadingDirection.RTL) ReaderInputCommand.NEXT else ReaderInputCommand.PREVIOUS
        ReaderInput.R1 -> if (direction == ReadingDirection.RTL) ReaderInputCommand.PREVIOUS else ReaderInputCommand.NEXT
        ReaderInput.ACTIVATE -> ReaderInputCommand.TOGGLE_CHROME
        ReaderInput.BACK -> ReaderInputCommand.BACK
    }
}
