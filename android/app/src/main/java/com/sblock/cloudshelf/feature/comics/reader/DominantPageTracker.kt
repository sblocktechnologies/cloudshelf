package com.sblock.cloudshelf.feature.comics.reader

data class PageVisibility(
    val pageIndex: Int,
    val visiblePixels: Int,
    val totalPixels: Int,
    val topOffsetPixels: Int,
    val viewportPixels: Int = totalPixels,
)
data class DominantPage(val pageIndex: Int, val withinPageFraction: Double, val visibleFraction: Double)

object DominantPageTracker {
    const val MIN_VISIBLE_FRACTION = 0.55
    const val SETTLE_MILLIS = 250L

    fun select(values: List<PageVisibility>): DominantPage? = values.asSequence()
        .filter { it.totalPixels > 0 && it.viewportPixels > 0 && it.visiblePixels >= 0 }
        .map {
            val viewablePixels = minOf(it.totalPixels, it.viewportPixels)
            val visible = (it.visiblePixels.toDouble() / viewablePixels).coerceIn(0.0, 1.0)
            val within = (-it.topOffsetPixels.toDouble() / it.totalPixels).coerceIn(0.0, 1.0)
            DominantPage(it.pageIndex, within, visible)
        }
        .filter { it.visibleFraction >= MIN_VISIBLE_FRACTION }
        .maxWithOrNull(compareBy<DominantPage> { it.visibleFraction }.thenBy { -it.pageIndex })
}
