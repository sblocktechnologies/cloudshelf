package com.sblock.cloudshelf.feature.comics.reader

data class ReaderInsets(val left: Int = 0, val top: Int = 0, val right: Int = 0, val bottom: Int = 0)
data class ReaderRect(val left: Int, val top: Int, val right: Int, val bottom: Int) {
    val width: Int get() = (right - left).coerceAtLeast(0)
    val height: Int get() = (bottom - top).coerceAtLeast(0)
}
enum class ReaderHingeOrientation { VERTICAL, HORIZONTAL }
enum class ReaderHingePosture { FLAT, HALF_OPENED }
data class ReaderHinge(
    val bounds: ReaderRect,
    val orientation: ReaderHingeOrientation,
    val separating: Boolean,
    val occluding: Boolean,
    val posture: ReaderHingePosture = ReaderHingePosture.FLAT,
)
data class ReaderLayoutInput(
    val mode: ReaderMode,
    val widthPx: Int,
    val heightPx: Int,
    val density: Float,
    val insets: ReaderInsets = ReaderInsets(),
    val hinge: ReaderHinge? = null,
    val pageAspectRatios: List<Float> = emptyList(),
    val locator: Int = 0,
    /** Width over height of the document's typical page, when the document can tell. */
    val pageAspect: Float? = null,
    /** How many pages share the screen in Page and Manga layout. */
    val pages: PageSpread = PageSpread.AUTO,
)
data class ReaderLayoutResult(
    val contentRegions: List<ReaderRect>,
    val showTwoPages: Boolean,
    val selectedMode: ReaderMode,
    val logicalLocator: Int = 0,
    /** The screen has room for two pages in this layout, so the Pages setting does something. */
    val canShowTwo: Boolean = false,
    /** The Pages setting this layout was calculated for. */
    val pages: PageSpread = PageSpread.AUTO,
) {
    /** True when both layouts place pages identically, whatever locator each was calculated for. */
    fun sameGeometry(other: ReaderLayoutResult): Boolean =
        contentRegions == other.contentRegions && showTwoPages == other.showTwoPages && selectedMode == other.selectedMode
}

/** Pure fold/hinge policy. Layout changes never alter the logical locator. */
object ReaderLayoutPolicy {
    private const val MIN_SPREAD_PANE_DP = 240f
    private const val FACING_PAGE_MIN_SHARE = .95f

    fun calculate(input: ReaderLayoutInput): ReaderLayoutResult {
        require(input.widthPx > 0 && input.heightPx > 0 && input.density > 0f)
        val safe = ReaderRect(
            input.insets.left,
            input.insets.top,
            input.widthPx - input.insets.right,
            input.heightPx - input.insets.bottom,
        )
        val hinge = input.hinge?.takeIf { it.separating || it.occluding }
        val regions = when (hinge?.orientation) {
            ReaderHingeOrientation.VERTICAL -> listOf(
                ReaderRect(safe.left, safe.top, hinge.bounds.left.coerceIn(safe.left, safe.right), safe.bottom),
                ReaderRect(hinge.bounds.right.coerceIn(safe.left, safe.right), safe.top, safe.right, safe.bottom),
            ).filter { it.width > 0 && it.height > 0 }
            ReaderHingeOrientation.HORIZONTAL -> {
                val above = ReaderRect(safe.left, safe.top, safe.right, hinge.bounds.top.coerceIn(safe.top, safe.bottom))
                val below = ReaderRect(safe.left, hinge.bounds.bottom.coerceIn(safe.top, safe.bottom), safe.right, safe.bottom)
                listOf(if (above.height >= below.height) above else below)
            }
            null -> listOf(safe)
        }
        val aspect = input.pageAspect?.takeIf { it.isFinite() && it > 0f }
        val minimumPane = MIN_SPREAD_PANE_DP * input.density
        val splitByHinge = hinge?.orientation == ReaderHingeOrientation.VERTICAL && regions.size == 2
        // Two pages need two panes of at least 240 dp, and never straddle a horizontal fold.
        val roomForTwo = input.mode != ReaderMode.SCROLL && when {
            hinge?.orientation == ReaderHingeOrientation.HORIZONTAL -> false
            splitByHinge -> regions.all { it.width >= minimumPane }
            else -> safe.width >= minimumPane * 2
        }
        // Auto fills a wide screen with two facing pages when showing both costs a page no size, and uses
        // both halves of a screen that a fold already splits, like an open book.
        val facingPagesFit = aspect != null &&
            minOf(safe.width / 2f / aspect, safe.height.toFloat()) >= minOf(safe.width / aspect, safe.height.toFloat()) * FACING_PAGE_MIN_SHARE
        val wantTwo = when (input.pages) {
            PageSpread.ONE -> false
            PageSpread.TWO -> true
            PageSpread.AUTO -> facingPagesFit || splitByHinge
        }
        val canUseTwo = roomForTwo && wantTwo
        val resultRegions = when {
            canUseTwo && regions.size == 2 -> regions
            canUseTwo -> {
                // Facing pages meet at the spine, like an open book, when the page shape is known.
                val middle = safe.left + safe.width / 2
                val pageWidth = aspect?.let { minOf(safe.width / 2f, safe.height * it).toInt().coerceAtLeast(1) } ?: (safe.width / 2)
                listOf(
                    ReaderRect(if (aspect != null) middle - pageWidth else safe.left, safe.top, middle, safe.bottom),
                    ReaderRect(middle, safe.top, if (aspect != null) middle + pageWidth else safe.right, safe.bottom),
                )
            }
            regions.size == 2 -> listOf(regions.maxBy { it.width })
            else -> regions
        }
        return ReaderLayoutResult(resultRegions, canUseTwo, input.mode, input.locator, roomForTwo, input.pages)
    }
}
