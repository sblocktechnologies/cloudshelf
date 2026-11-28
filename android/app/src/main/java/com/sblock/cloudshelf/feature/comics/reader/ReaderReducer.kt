package com.sblock.cloudshelf.feature.comics.reader

object ReaderReducer {
    fun restore(
        itemId: String,
        fileSha256: String,
        pageCount: Int,
        defaultMode: ReaderMode,
        metadataDirection: ReadingDirection = ReadingDirection.LTR,
        exactCheckpoint: ReaderCheckpoint? = null,
        previousRevisionCheckpoint: ReaderCheckpoint? = null,
        manifestVersion: Int = 1,
    ): ReaderState {
        require(pageCount > 0) { "A reader document must contain at least one page" }
        val sameDocumentCheckpoint = exactCheckpoint?.takeIf {
            it.itemId == itemId && it.fileSha256.equals(fileSha256, ignoreCase = true)
        }
        val exact = sameDocumentCheckpoint?.takeIf { it.manifestVersion == manifestVersion }
        val locatorSeed = exact ?: sameDocumentCheckpoint ?: previousRevisionCheckpoint?.takeIf { it.itemId == itemId }
        return ReaderState(
            itemId = itemId,
            fileSha256 = fileSha256,
            manifestVersion = manifestVersion,
            pageCount = pageCount,
            pageIndex = clamp(locatorSeed?.pageIndex ?: 0, pageCount),
            withinPageFraction = if (exact != null) normalizeFraction(exact.withinPageFraction) else 0.0,
            mode = exact?.mode ?: defaultMode,
            metadataDirection = metadataDirection,
            directionOverride = exact?.directionOverride,
        )
    }

    /**
     * [twoPages] says two facing pages are on screen, so a turn steps a pair at a time: pages 1 and 2,
     * then 3 and 4. The first page is never shown alone.
     */
    fun reduce(state: ReaderState, action: ReaderAction, twoPages: Boolean = false): ReaderState = when (action) {
        ReaderAction.Next -> navigate(state, 1, twoPages)
        ReaderAction.Previous -> navigate(state, -1, twoPages)
        ReaderAction.PhysicalLeft -> navigate(state, if (state.resolvedDirection == ReadingDirection.RTL) 1 else -1, twoPages)
        ReaderAction.PhysicalRight -> navigate(state, if (state.resolvedDirection == ReadingDirection.RTL) -1 else 1, twoPages)
        is ReaderAction.SelectPage -> state.copy(
            pageIndex = clamp(action.pageIndex, state.pageCount),
            withinPageFraction = normalizeFraction(action.withinPageFraction),
        )
        is ReaderAction.SetMode -> state.copy(mode = action.mode, withinPageFraction = 0.0)
        is ReaderAction.SetDirectionOverride -> state.copy(directionOverride = action.direction)
    }

    fun spreadPages(state: ReaderState): SpreadPages {
        val first = (state.pageIndex / 2) * 2
        val second = (first + 1).takeIf { it < state.pageCount }
        return if (state.resolvedDirection == ReadingDirection.LTR) {
            SpreadPages(leftPageIndex = first, rightPageIndex = second)
        } else {
            SpreadPages(leftPageIndex = second, rightPageIndex = first)
        }
    }

    private fun navigate(state: ReaderState, delta: Int, twoPages: Boolean): ReaderState {
        if (!twoPages || state.mode == ReaderMode.SCROLL) {
            val target = clamp(state.pageIndex + delta, state.pageCount)
            return if (target == state.pageIndex) state else state.copy(pageIndex = target, withinPageFraction = 0.0)
        }
        val currentSlot = state.pageIndex / 2
        val finalSlot = (state.pageCount - 1) / 2
        val targetSlot = (currentSlot + delta).coerceIn(0, finalSlot)
        if (targetSlot == currentSlot) return state
        val withinSlot = state.pageIndex % 2
        val target = (targetSlot * 2 + withinSlot).coerceAtMost(state.pageCount - 1)
        return state.copy(pageIndex = target, withinPageFraction = 0.0)
    }

    private fun clamp(index: Int, pageCount: Int): Int = index.coerceIn(0, pageCount - 1)

    private fun normalizeFraction(value: Double): Double = if (value.isFinite()) value.coerceIn(0.0, 1.0) else 0.0
}
