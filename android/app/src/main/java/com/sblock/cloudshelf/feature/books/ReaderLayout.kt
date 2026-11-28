package com.sblock.cloudshelf.feature.books

import android.content.SharedPreferences
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

internal enum class EpubWritingMode {
    HORIZONTAL_TB,
    VERTICAL_RL,
}

internal enum class PageProgression {
    LTR,
    RTL,
}

internal data class EpubLayoutHints(
    val language: String? = null,
    val writingMode: EpubWritingMode? = null,
    val pageProgression: PageProgression? = null,
)

internal enum class ReaderLayoutSelection(val storedValue: String, val label: String) {
    BOOK_DEFAULT("book", "Book default"),
    HORIZONTAL("horizontal", "Horizontal"),
    VERTICAL_JAPANESE("vertical-ja", "Vertical Japanese");

    companion object {
        fun fromStored(value: String?): ReaderLayoutSelection = entries.firstOrNull {
            it.storedValue == value
        } ?: BOOK_DEFAULT
    }
}

internal data class ResolvedReaderLayout(
    val writingMode: EpubWritingMode,
    val pageProgression: PageProgression,
) {
    val vertical: Boolean get() = writingMode == EpubWritingMode.VERTICAL_RL
    val signature: String get() = "${writingMode.name.lowercase()}|${pageProgression.name.lowercase()}"

    companion object {
        val HORIZONTAL = ResolvedReaderLayout(EpubWritingMode.HORIZONTAL_TB, PageProgression.LTR)
        val VERTICAL_JAPANESE = ResolvedReaderLayout(EpubWritingMode.VERTICAL_RL, PageProgression.RTL)
    }
}

internal fun resolveReaderLayout(
    selection: ReaderLayoutSelection,
    hints: EpubLayoutHints,
): ResolvedReaderLayout = when (selection) {
    ReaderLayoutSelection.HORIZONTAL -> ResolvedReaderLayout(
        EpubWritingMode.HORIZONTAL_TB,
        hints.pageProgression ?: PageProgression.LTR,
    )
    ReaderLayoutSelection.VERTICAL_JAPANESE -> ResolvedReaderLayout.VERTICAL_JAPANESE
    ReaderLayoutSelection.BOOK_DEFAULT -> {
        val japanese = hints.language?.lowercase()?.let { it == "ja" || it.startsWith("ja-") } == true
        val writingMode = hints.writingMode
            ?: if (japanese && hints.pageProgression == PageProgression.RTL) {
                EpubWritingMode.VERTICAL_RL
            } else {
                EpubWritingMode.HORIZONTAL_TB
            }
        val progression = hints.pageProgression
            ?: if (writingMode == EpubWritingMode.VERTICAL_RL) PageProgression.RTL else PageProgression.LTR
        ResolvedReaderLayout(writingMode, progression)
    }
}

/** The layout override is per book. Typography remains the shared reader profile. */
internal class ReaderLayoutPreferences(private val preferences: SharedPreferences) {
    fun read(itemId: String): ReaderLayoutSelection = ReaderLayoutSelection.fromStored(
        preferences.getString(key(itemId), null),
    )

    fun write(itemId: String, selection: ReaderLayoutSelection) {
        preferences.edit().putString(key(itemId), selection.storedValue).apply()
    }

    companion object {
        fun key(itemId: String) = "readerLayout.$itemId"
    }
}

internal const val READER_BODY_FONT_PX = 20

/**
 * Vertical line pitch in whole unzoomed CSS pixels. Android WebView multiplies every length
 * line-height by the text zoom, exactly like font sizes, but never scales margins or padding, so
 * the grid is built from line boxes only and the page script measures the zoomed result.
 */
internal fun verticalLinePitchPx(settings: ReaderSettings): Int =
    (READER_BODY_FONT_PX * settings.lineHeight).roundToInt().coerceAtLeast(1)

/**
 * Lays vertical pages on a whole-line grid inside Chromium. The script measures the rendered line
 * pitch, widens the body padding until the text area holds a whole number of lines, pads replaced
 * blocks and the chapter end to that grid, then scrolls exactly one grid stride per page from the
 * measured reading start. Fixed
 * gutters hide the neighbouring lines that would otherwise peek into the margins. The reader CSS
 * uses !important for body geometry, so every write here must also be !important.
 */
internal fun verticalPageScript(page: Int): String =
    SharedReaderScript.call("CloudShelfReader.verticalPage(${page.coerceAtLeast(0)})")

/**
 * Rounds a horizontal chapter's scroll range up to whole pages. Chromium leaves the body's
 * inline-end padding out of a multi-column body's scrollable overflow, so the range ends one page
 * margin short and WebView clamps the final page short of its column, shifting the text right.
 * A hidden absolute marker, attached to the root rather than the body so it never becomes the
 * body's last child, ends the document exactly on the next page boundary. Run after every reflow.
 * Returns `[pages, pitch]`, pitch being one column stride in device pixels (see [horizontalPagePitch]).
 */
internal val HORIZONTAL_PAGE_FILL_SCRIPT: String
    get() = SharedReaderScript.call(
        "[CloudShelfReader.fillHorizontalPages(), document.body ? document.body.getBoundingClientRect().width * devicePixelRatio : 0]",
    )

/**
 * The column stride Chromium laid out, in device pixels, from [HORIZONTAL_PAGE_FILL_SCRIPT]'s result.
 * Chromium sizes its viewport in whole DIPs, so a 1080 px view at density 2.625 lays out 412 DIPs,
 * 1082 px: stepping by the view's 1080 px drifts 2 px a page and long chapters show the previous
 * page's last letters at the left edge (SHELF-21). Null when the result is missing or implausible.
 */
internal fun horizontalPagePitch(result: String?, viewportWidth: Int): Int? {
    val values = Regex("-?\\d+(?:\\.\\d+)?").findAll(result.orEmpty()).map { it.value.toDouble() }.toList()
    val pitch = values.getOrNull(1)?.roundToInt() ?: return null
    return pitch.takeIf { viewportWidth > 0 && abs(it - viewportWidth) <= max(4, viewportWidth / 100) }
}

internal fun logicalForwardForPhysicalLeft(
    physicalLeft: Boolean,
    progression: PageProgression,
): Boolean = if (progression == PageProgression.RTL) !physicalLeft else physicalLeft

internal fun physicalLeftForLogicalForward(
    logicalForward: Boolean,
    progression: PageProgression,
): Boolean = if (progression == PageProgression.RTL) !logicalForward else logicalForward

/** Side taps are page turns; the middle remains available for reader controls. */
internal fun logicalPageTurnForTap(
    x: Float,
    width: Int,
    progression: PageProgression,
): Boolean? {
    if (width <= 0) return null
    return when {
        // The same thirds as the page reader: the outer 34% on each side turns, the middle brings the bar.
        x < width * 0.34f -> progression == PageProgression.RTL
        x > width * 0.66f -> progression == PageProgression.LTR
        else -> null
    }
}

/**
 * Maps logical pages to WebView's positive LTR column offsets. For vertical-rl the grid is only a
 * whole-viewport estimate used until Chromium reports the measured line grid through
 * [verticalPageScript]; negative offsets mirror the CSS scroll direction.
 */
internal data class ReaderPageGrid(
    val viewportWidth: Int,
    val scrollExtent: Int,
    val vertical: Boolean,
    /** Chromium's horizontal column stride when measured ([horizontalPagePitch]); 0 means the view width. */
    val pagePitch: Int = 0,
) {
    val travel: Int = (scrollExtent - viewportWidth).coerceAtLeast(0)
    val stride: Int = (if (vertical || pagePitch <= 0) viewportWidth else pagePitch).coerceAtLeast(1)
    val lastPage: Int = when {
        viewportWidth <= 0 -> 0
        vertical -> ceil(travel.toDouble() / stride).toInt()
        else -> (travel.toFloat() / stride).roundToInt()
    }

    fun physicalOffset(page: Int): Int {
        val logical = page.coerceIn(0, lastPage)
        val distance = min(logical.toLong() * stride, travel.toLong()).toInt()
        return if (vertical) -distance else distance
    }

    fun pageAt(physicalOffset: Int): Int {
        if (lastPage == 0) return 0
        val distance = (if (vertical) -physicalOffset else physicalOffset).coerceIn(0, travel)
        if (distance == travel) return lastPage
        return (distance.toFloat() / stride).roundToInt().coerceIn(0, lastPage)
    }
}

/**
 * The shape of a comfortable text page, width over height, a little narrower than a paperback (0.62).
 * The text reader's Pages setting uses the page reader's rule with it (see [textPagesOnScreen]).
 */
internal const val TEXT_PAGE_ASPECT = .6f

/** How many text pages share the screen, and whether the Pages setting can change that here. */
internal data class TextPagesLayout(val columns: Int, val canShowTwo: Boolean)

/**
 * The Pages setting for text, by the page reader's own rule ([ReaderLayoutPolicy]): Two needs room for
 * two panes of 240 dp, and Auto shows two when two pages of [TEXT_PAGE_ASPECT] fit side by side at nearly
 * the height one would have (a phone on its side, the unfolded Fold, a tablet in landscape).
 */
internal fun textPagesOnScreen(
    widthPx: Int,
    heightPx: Int,
    density: Float,
    pages: com.sblock.cloudshelf.feature.comics.reader.PageSpread,
): TextPagesLayout {
    if (widthPx <= 0 || heightPx <= 0 || density <= 0f) return TextPagesLayout(1, false)
    val result = com.sblock.cloudshelf.feature.comics.reader.ReaderLayoutPolicy.calculate(
        com.sblock.cloudshelf.feature.comics.reader.ReaderLayoutInput(
            mode = com.sblock.cloudshelf.feature.comics.reader.ReaderMode.PAGE,
            widthPx = widthPx, heightPx = heightPx, density = density,
            pageAspect = TEXT_PAGE_ASPECT, pages = pages,
        ),
    )
    return TextPagesLayout(if (result.showTwoPages) 2 else 1, result.canShowTwo)
}
