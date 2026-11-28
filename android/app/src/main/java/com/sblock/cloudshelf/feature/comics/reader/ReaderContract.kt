package com.sblock.cloudshelf.feature.comics.reader

import com.sblock.cloudshelf.feature.reader.PageRect
import com.sblock.cloudshelf.feature.reader.PdfSearchHit

/**
 * How pages flow. Page and Manga turn pages; Manga reads right to left. How many pages share the
 * screen is a separate setting, [PageSpread]. A Spread layout used to exist: it is Page with Two pages.
 */
enum class ReaderMode {
    SCROLL, PAGE, MANGA;

    companion object {
        /** Reads a saved layout name. "SPREAD", saved before Spread became the Pages setting, reads as Page. */
        fun parse(name: String?): ReaderMode? = when (name) {
            null -> null
            LEGACY_SPREAD -> PAGE
            else -> entries.firstOrNull { it.name == name }
        }

        /** The name the Spread layout was saved under, and that the Mac app still syncs. */
        const val LEGACY_SPREAD = "SPREAD"
    }
}

/**
 * How many pages share the screen in Page and Manga layout. Auto shows two facing pages when both fit at
 * nearly full size, One always one, Two always two when the screen has room for them.
 */
enum class PageSpread { AUTO, ONE, TWO }

enum class ReadingDirection { LTR, RTL }

data class ReaderCheckpoint(
    val itemId: String,
    val fileSha256: String,
    val manifestVersion: Int = 1,
    val pageIndex: Int,
    val withinPageFraction: Double = 0.0,
    val mode: ReaderMode,
    val directionOverride: ReadingDirection? = null,
    val updatedAt: Long,
)

data class ReaderState(
    val itemId: String,
    val fileSha256: String,
    val manifestVersion: Int,
    val pageCount: Int,
    val pageIndex: Int,
    val withinPageFraction: Double,
    val mode: ReaderMode,
    val metadataDirection: ReadingDirection,
    val directionOverride: ReadingDirection?,
) {
    init {
        require(pageCount > 0) { "A reader document must contain at least one page" }
        require(pageIndex in 0 until pageCount) { "Page index must be clamped" }
        require(withinPageFraction in 0.0..1.0) { "Within-page fraction must be normalized" }
    }

    val resolvedDirection: ReadingDirection
        get() = if (mode == ReaderMode.MANGA) ReadingDirection.RTL else directionOverride ?: metadataDirection

    fun checkpoint(updatedAt: Long): ReaderCheckpoint = ReaderCheckpoint(
        itemId = itemId,
        fileSha256 = fileSha256,
        manifestVersion = manifestVersion,
        pageIndex = pageIndex,
        withinPageFraction = withinPageFraction,
        mode = mode,
        directionOverride = directionOverride,
        updatedAt = updatedAt,
    )
}

data class SpreadPages(val leftPageIndex: Int?, val rightPageIndex: Int?)

sealed interface ReaderAction {
    data object Next : ReaderAction
    data object Previous : ReaderAction
    data object PhysicalLeft : ReaderAction
    data object PhysicalRight : ReaderAction
    data class SelectPage(val pageIndex: Int, val withinPageFraction: Double = 0.0) : ReaderAction
    data class SetMode(val mode: ReaderMode) : ReaderAction
    data class SetDirectionOverride(val direction: ReadingDirection?) : ReaderAction
}

/** What kind of document is open, which decides the extras the reader offers. */
data class ReaderDocumentInfo(val itemId: String = "", val isBook: Boolean = false, val isPdf: Boolean = false)

/** The search bar and its results. [current] indexes [hits], or is -1 before a result is chosen. */
data class ReaderSearchState(
    val active: Boolean = false,
    val query: String = "",
    val searching: Boolean = false,
    val hits: List<PdfSearchHit> = emptyList(),
    val current: Int = -1,
    val message: String? = null,
)

/** A paragraph picked on a page with a long press: its text and where it sits, as page fractions. */
data class ReaderTextSelection(val pageIndex: Int, val text: String, val rects: List<PageRect>)
