package com.sblock.cloudshelf.feature.books

/** Ignore transient WebView extents while fonts, images or viewport dimensions are changing. */
internal data class PageLayout(val width: Int, val height: Int, val lastPage: Int, val textZoom: Int)

internal class PageLayoutStability(private val requiredSamples: Int = 3) {
    init { require(requiredSamples > 0) }
    private var previous: PageLayout? = null
    private var samples = 0

    fun observe(layout: PageLayout): Boolean {
        if (layout.width <= 0 || layout.height <= 0) {
            previous = null
            samples = 0
            return false
        }
        samples = if (layout == previous) samples + 1 else 1
        previous = layout
        return samples >= requiredSamples
    }
}
