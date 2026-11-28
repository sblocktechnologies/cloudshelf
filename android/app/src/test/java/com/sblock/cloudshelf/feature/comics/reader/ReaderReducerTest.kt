package com.sblock.cloudshelf.feature.comics.reader

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ReaderReducerTest {
    @Test fun `restore clamps exact checkpoint and preserves its layout`() {
        val checkpoint = checkpoint(page = 99, fraction = 1.4, mode = ReaderMode.MANGA, direction = ReadingDirection.RTL)
        val state = ReaderReducer.restore("comic", SHA, 5, ReaderMode.SCROLL, exactCheckpoint = checkpoint)

        assertEquals(4, state.pageIndex)
        assertEquals(1.0, state.withinPageFraction, 0.0)
        assertEquals(ReaderMode.MANGA, state.mode)
        assertEquals(ReadingDirection.RTL, state.resolvedDirection)
    }

    @Test fun `manifest change uses same document checkpoint only as locator seed`() {
        val oldManifest = checkpoint(page = 3, fraction = .75, mode = ReaderMode.MANGA, direction = ReadingDirection.RTL)
        val state = ReaderReducer.restore(
            itemId = "comic",
            fileSha256 = SHA,
            pageCount = 8,
            defaultMode = ReaderMode.PAGE,
            exactCheckpoint = oldManifest,
            manifestVersion = 2,
        )

        assertEquals(3, state.pageIndex)
        assertEquals(0.0, state.withinPageFraction, 0.0)
        assertEquals(ReaderMode.PAGE, state.mode)
        assertNull(state.directionOverride)
        assertEquals(2, state.manifestVersion)
    }

    @Test fun `checkpoint for another revision seeds only clamped locator`() {
        val old = checkpoint(page = 8, fraction = .75, mode = ReaderMode.MANGA, direction = ReadingDirection.RTL, sha = OLD_SHA)
        val state = ReaderReducer.restore(
            itemId = "comic",
            fileSha256 = SHA,
            pageCount = 4,
            defaultMode = ReaderMode.PAGE,
            previousRevisionCheckpoint = old,
        )

        assertEquals(3, state.pageIndex)
        assertEquals(0.0, state.withinPageFraction, 0.0)
        assertEquals(ReaderMode.PAGE, state.mode)
        assertNull(state.directionOverride)
        assertEquals(SHA, state.checkpoint(50).fileSha256)
    }

    @Test fun `checkpoint for another item never seeds locator`() {
        val other = checkpoint(page = 3).copy(itemId = "other")
        val state = ReaderReducer.restore("comic", SHA, 8, ReaderMode.SCROLL, previousRevisionCheckpoint = other)
        assertEquals(0, state.pageIndex)
    }

    @Test fun `page navigation clamps at both document ends`() {
        var state = state(page = 0, count = 3, mode = ReaderMode.PAGE)
        state = ReaderReducer.reduce(state, ReaderAction.Previous)
        assertEquals(0, state.pageIndex)
        repeat(5) { state = ReaderReducer.reduce(state, ReaderAction.Next) }
        assertEquals(2, state.pageIndex)
    }

    @Test fun `spread navigation preserves locator position within slot`() {
        var state = state(page = 1, count = 8, mode = ReaderMode.PAGE)
        state = ReaderReducer.reduce(state, ReaderAction.Next, twoPages = true)
        assertEquals(3, state.pageIndex)
        state = ReaderReducer.reduce(state, ReaderAction.Previous, twoPages = true)
        assertEquals(1, state.pageIndex)
    }

    @Test fun `spread navigation at full boundary spread does not mutate locator`() {
        val firstUpper = state(page = 1, count = 6, mode = ReaderMode.PAGE).copy(withinPageFraction = .4)
        val finalLower = state(page = 4, count = 6, mode = ReaderMode.PAGE).copy(withinPageFraction = .4)
        val finalUpper = state(page = 5, count = 6, mode = ReaderMode.PAGE).copy(withinPageFraction = .4)

        assertEquals(firstUpper, ReaderReducer.reduce(firstUpper, ReaderAction.Previous, twoPages = true))
        assertEquals(finalLower, ReaderReducer.reduce(finalLower, ReaderAction.Next, twoPages = true))
        assertEquals(finalUpper, ReaderReducer.reduce(finalUpper, ReaderAction.Next, twoPages = true))
    }

    @Test fun `single page fallback navigates every spread and manga page`() {
        for (mode in listOf(ReaderMode.PAGE, ReaderMode.MANGA)) {
            for (start in listOf(0, 1)) {
                val initial = state(page = start, count = 5, mode = mode)
                val next = ReaderReducer.reduce(initial, ReaderAction.Next, twoPages = false)
                assertEquals(start + 1, next.pageIndex)
                assertEquals(start, ReaderReducer.reduce(next, ReaderAction.Previous, twoPages = false).pageIndex)
            }
        }
        val manga = state(page = 2, count = 5, mode = ReaderMode.MANGA)
        assertEquals(3, ReaderReducer.reduce(manga, ReaderAction.PhysicalLeft, twoPages = false).pageIndex)
        assertEquals(1, ReaderReducer.reduce(manga, ReaderAction.PhysicalRight, twoPages = false).pageIndex)
    }

    @Test fun `odd final spread preserves available locator offset`() {
        val upper = state(page = 3, count = 5, mode = ReaderMode.PAGE)
        val final = ReaderReducer.reduce(upper, ReaderAction.Next, twoPages = true)
        assertEquals(4, final.pageIndex)
        assertEquals(final, ReaderReducer.reduce(final, ReaderAction.Next, twoPages = true))
        assertEquals(2, ReaderReducer.reduce(final, ReaderAction.Previous, twoPages = true).pageIndex)
    }

    @Test fun `odd final spread never duplicates a page`() {
        val state = state(page = 4, count = 5, mode = ReaderMode.PAGE)
        assertEquals(SpreadPages(leftPageIndex = 4, rightPageIndex = null), ReaderReducer.spreadPages(state))
    }

    @Test fun `LTR and RTL spreads place lower page on opposite sides`() {
        val ltr = state(page = 1, count = 4, mode = ReaderMode.PAGE)
        val rtl = ltr.copy(directionOverride = ReadingDirection.RTL)
        assertEquals(SpreadPages(0, 1), ReaderReducer.spreadPages(ltr))
        assertEquals(SpreadPages(1, 0), ReaderReducer.spreadPages(rtl))
        assertEquals(1, ltr.pageIndex)
        assertEquals(1, rtl.pageIndex)
    }

    @Test fun `Manga always resolves RTL and reverses physical navigation`() {
        var state = state(page = 2, count = 7, mode = ReaderMode.MANGA).copy(
            metadataDirection = ReadingDirection.LTR,
            directionOverride = ReadingDirection.LTR,
        )
        assertEquals(ReadingDirection.RTL, state.resolvedDirection)
        state = ReaderReducer.reduce(state, ReaderAction.PhysicalLeft, twoPages = true)
        assertEquals(4, state.pageIndex)
        state = ReaderReducer.reduce(state, ReaderAction.PhysicalRight, twoPages = true)
        assertEquals(2, state.pageIndex)
        val firstUpper = state.copy(pageIndex = 1)
        assertEquals(firstUpper, ReaderReducer.reduce(firstUpper, ReaderAction.PhysicalRight, twoPages = true))
    }

    @Test fun `mode and direction changes never rewrite locator`() {
        var state = state(page = 5, count = 9, mode = ReaderMode.PAGE).copy(withinPageFraction = .6)
        state = ReaderReducer.reduce(state, ReaderAction.SetMode(ReaderMode.MANGA))
        assertEquals(5, state.pageIndex)
        assertEquals(0.0, state.withinPageFraction, 0.0)
        state = ReaderReducer.reduce(state, ReaderAction.SetDirectionOverride(ReadingDirection.RTL))
        assertEquals(5, state.pageIndex)
    }

    @Test fun `explicit locator and scroll fraction are clamped deterministically`() {
        var state = state(page = 1, count = 4, mode = ReaderMode.SCROLL)
        state = ReaderReducer.reduce(state, ReaderAction.SelectPage(-3, -.2))
        assertEquals(0, state.pageIndex)
        assertEquals(0.0, state.withinPageFraction, 0.0)
        state = ReaderReducer.reduce(state, ReaderAction.SelectPage(10, 2.0))
        assertEquals(3, state.pageIndex)
        assertEquals(1.0, state.withinPageFraction, 0.0)
        state = ReaderReducer.reduce(state, ReaderAction.SelectPage(2, Double.NaN))
        assertEquals(0.0, state.withinPageFraction, 0.0)
    }

    @Test(expected = IllegalArgumentException::class)
    fun `zero-page documents cannot create reader state`() {
        ReaderReducer.restore("comic", SHA, 0, ReaderMode.PAGE)
    }

    @Test fun `page mode steps a pair at a time only while facing pages are shown`() {
        val start = state(2, 9, ReaderMode.PAGE)
        assertEquals(4, ReaderReducer.reduce(start, ReaderAction.Next, twoPages = true).pageIndex)
        assertEquals(0, ReaderReducer.reduce(start, ReaderAction.Previous, twoPages = true).pageIndex)
        assertEquals(3, ReaderReducer.reduce(start, ReaderAction.Next, twoPages = false).pageIndex)
        assertEquals(3, ReaderReducer.reduce(start, ReaderAction.Next).pageIndex)
        // Vertical scrolls page by page whatever the screen.
        assertEquals(3, ReaderReducer.reduce(state(2, 9, ReaderMode.SCROLL), ReaderAction.Next, twoPages = true).pageIndex)
    }

    @Test fun `a layout saved as Spread reads as Page`() {
        assertEquals(ReaderMode.PAGE, ReaderMode.parse("SPREAD"))
        assertEquals(ReaderMode.MANGA, ReaderMode.parse("MANGA"))
        assertEquals(ReaderMode.SCROLL, ReaderMode.parse("SCROLL"))
        assertNull(ReaderMode.parse("SIDEWAYS"))
        assertNull(ReaderMode.parse(null))
    }

    private fun state(page: Int, count: Int, mode: ReaderMode) = ReaderReducer.restore(
        itemId = "comic", fileSha256 = SHA, pageCount = count, defaultMode = mode,
    ).copy(pageIndex = page)

    private fun checkpoint(
        page: Int,
        fraction: Double = 0.0,
        mode: ReaderMode = ReaderMode.PAGE,
        direction: ReadingDirection? = null,
        sha: String = SHA,
    ) = ReaderCheckpoint("comic", sha, 1, page, fraction, mode, direction, 10)

    companion object {
        private const val SHA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        private const val OLD_SHA = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    }
}
