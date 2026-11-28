package com.sblock.cloudshelf.feature.books

import kotlin.math.abs

/** Positive means next; reject short/mostly vertical gestures. */
internal fun pageSwipeDirection(dx: Float, dy: Float, minimum: Float): Int = when {
    abs(dx) < minimum || abs(dx) < abs(dy) * 1.5f -> 0
    dx < 0 -> 1
    else -> -1
}

/** Drag distance expressed as a bounded page-curl completion fraction. */
internal fun pageCurlDragProgress(directedDistance: Float, width: Int): Float =
    if (width <= 0) 0f else (directedDistance / width).coerceIn(0f, 1f)

/** A deliberate drag or a short fast swipe completes; dragging back cancels. */
internal fun pageCurlReleaseCompletes(progress: Float, velocityDpPerSecond: Float): Boolean =
    progress.coerceIn(0f, 1f) >= .36f ||
        (progress >= .08f && velocityDpPerSecond >= 900f)

/** The moving fold edge mirrors exactly for forward and backward turns. */
internal fun pageCurlEdgeX(width: Float, progress: Float, forward: Boolean): Float {
    val travelled = width.coerceAtLeast(0f) * progress.coerceIn(0f, 1f)
    return if (forward) width.coerceAtLeast(0f) - travelled else travelled
}

/** One screen with a line of overlap so words cut by the viewport are never skipped. */
internal fun nextPageOffset(current: Int, maximum: Int, viewport: Int, overlap: Int, forward: Boolean): Int {
    val step = (viewport - overlap.coerceIn(0, viewport.coerceAtLeast(0) / 3)).coerceAtLeast(1)
    return (current.toLong() + if (forward) step else -step).coerceIn(0, maximum.coerceAtLeast(0).toLong()).toInt()
}

/** The page number a turn lands on, known before its curl finishes; null when it needs the next chapter's layout. */
internal fun turnTargetPageNumber(pageIndex: Int, lastPage: Int, forward: Boolean): Int? {
    val target = pageIndex + if (forward) 1 else -1
    return when {
        target in 0..lastPage -> target + 1
        forward -> 1
        else -> null
    }
}

/**
 * What a touch made while a page is still turning asks for: true for the next page, false for the
 * previous one, null for nothing. A tap on a side third and a swipe both count, so fast flipping never
 * loses a turn; a tap in the middle or a long press does nothing until the turn is over.
 */
internal fun queuedTurnGesture(
    downX: Float,
    dx: Float,
    dy: Float,
    durationMs: Long,
    width: Int,
    touchSlop: Float,
    minimumSwipe: Float,
    longPressMs: Long,
    progression: PageProgression,
): Boolean? {
    if (abs(dx) <= touchSlop && abs(dy) <= touchSlop) {
        if (durationMs >= longPressMs) return null
        return logicalPageTurnForTap(downX, width, progression)
    }
    val swipe = pageSwipeDirection(dx, dy, minimumSwipe)
    if (swipe == 0) return null
    return logicalForwardForPhysicalLeft(swipe > 0, progression)
}
