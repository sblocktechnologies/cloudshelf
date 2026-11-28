package com.sblock.cloudshelf.feature.comics.reader

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ReaderLayoutPolicyTest {
    @Test fun `two pages use two panes only when each is at least 240dp`() {
        assertTrue(policy(1080, 800, 2f, ReaderMode.PAGE, PageSpread.TWO).showTwoPages)
        assertTrue(policy(1080, 800, 2f, ReaderMode.PAGE, PageSpread.TWO).canShowTwo)
        assertFalse(policy(900, 800, 2f, ReaderMode.PAGE, PageSpread.TWO).showTwoPages)
        assertFalse(policy(900, 800, 2f, ReaderMode.PAGE, PageSpread.TWO).canShowTwo)
        assertFalse(policy(1080, 800, 2f, ReaderMode.PAGE).showTwoPages)
        assertFalse(policy(1080, 800, 2f, ReaderMode.PAGE, PageSpread.ONE).showTwoPages)
        // Vertical is one column whatever the setting, so the setting has nothing to do there.
        assertFalse(policy(1080, 800, 2f, ReaderMode.SCROLL, PageSpread.TWO).showTwoPages)
        assertFalse(policy(1080, 800, 2f, ReaderMode.SCROLL, PageSpread.TWO).canShowTwo)
    }

    @Test fun `the pages setting decides between one and two facing pages`() {
        val wide = ReaderLayoutInput(ReaderMode.MANGA, 1972, 1100, 2.625f, pageAspect = 2f / 3f)
        assertTrue(ReaderLayoutPolicy.calculate(wide).showTwoPages)
        assertFalse(ReaderLayoutPolicy.calculate(wide.copy(pages = PageSpread.ONE)).showTwoPages)
        assertEquals(PageSpread.ONE, ReaderLayoutPolicy.calculate(wide.copy(pages = PageSpread.ONE)).pages)
        // A near-square screen: Auto keeps one page at full height, Two puts two smaller pages side by side.
        val square = ReaderLayoutInput(ReaderMode.PAGE, 2176, 1812, 2.625f, pageAspect = .7f)
        assertFalse(ReaderLayoutPolicy.calculate(square).showTwoPages)
        val two = ReaderLayoutPolicy.calculate(square.copy(pages = PageSpread.TWO))
        assertTrue(two.showTwoPages)
        // Facing pages meet at the spine in the middle of the screen.
        assertEquals(two.contentRegions[0].right, two.contentRegions[1].left)
        assertEquals(1088, two.contentRegions[0].right)
        // Without a page shape, two pages share the screen in halves.
        val halves = ReaderLayoutPolicy.calculate(ReaderLayoutInput(ReaderMode.PAGE, 1200, 800, 2f, pages = PageSpread.TWO))
        assertEquals(listOf(ReaderRect(0, 0, 600, 800), ReaderRect(600, 0, 1200, 800)), halves.contentRegions)
    }

    @Test fun `safe drawing insets constrain content`() {
        val result = ReaderLayoutPolicy.calculate(ReaderLayoutInput(
            ReaderMode.PAGE, 800, 1000, 2f, ReaderInsets(20, 30, 40, 50),
        ))
        assertEquals(ReaderRect(20, 30, 760, 950), result.contentRegions.single())
    }

    @Test fun `vertical separating hinge creates two safe panes`() {
        val result = ReaderLayoutPolicy.calculate(ReaderLayoutInput(
            ReaderMode.MANGA, 1200, 800, 2f,
            hinge = ReaderHinge(ReaderRect(590, 0, 610, 800), ReaderHingeOrientation.VERTICAL, true, true),
        ))
        // Auto uses both halves of a screen the fold splits, like an open book.
        assertTrue(result.showTwoPages)
        assertEquals(listOf(ReaderRect(0, 0, 590, 800), ReaderRect(610, 0, 1200, 800)), result.contentRegions)
    }

    @Test fun `narrow fold fallback preserves selected two pages and locator is external`() {
        val result = ReaderLayoutPolicy.calculate(ReaderLayoutInput(
            ReaderMode.PAGE, 700, 1000, 2f,
            hinge = ReaderHinge(ReaderRect(340, 0, 360, 1000), ReaderHingeOrientation.VERTICAL, true, true),
            pages = PageSpread.TWO,
        ))
        assertFalse(result.showTwoPages)
        assertEquals(ReaderMode.PAGE, result.selectedMode)
        assertEquals(PageSpread.TWO, result.pages)
        assertEquals(1, result.contentRegions.size)
    }

    @Test fun `relayout cannot move logical progress`() {
        val reader = ReaderReducer.restore("comic", "a".repeat(64), 9, ReaderMode.PAGE).copy(pageIndex = 5, withinPageFraction = .6)
        val wide = ReaderLayoutPolicy.calculate(ReaderLayoutInput(reader.mode, 1400, 900, 2f, locator = reader.pageIndex, pageAspectRatios = listOf(.7f, .8f)))
        val narrow = ReaderLayoutPolicy.calculate(ReaderLayoutInput(reader.mode, 700, 1200, 2f, locator = reader.pageIndex, pageAspectRatios = listOf(.7f, .8f)))
        assertEquals(5, wide.logicalLocator)
        assertEquals(5, narrow.logicalLocator)
        assertEquals(5, reader.pageIndex)
        assertEquals(.6, reader.withinPageFraction, 0.0)
    }

    @Test fun `horizontal hinge chooses larger content region`() {
        val result = ReaderLayoutPolicy.calculate(ReaderLayoutInput(
            ReaderMode.PAGE, 800, 1200, 2f,
            hinge = ReaderHinge(ReaderRect(0, 300, 800, 340), ReaderHingeOrientation.HORIZONTAL, true, true),
        ))
        assertEquals(ReaderRect(0, 340, 800, 1200), result.contentRegions.single())
    }

    @Test fun `horizontal hinge prevents wide spread and manga from crossing hinge`() {
        for (mode in listOf(ReaderMode.PAGE, ReaderMode.MANGA)) {
            val result = ReaderLayoutPolicy.calculate(ReaderLayoutInput(
                mode, 1200, 1200, 2f,
                hinge = ReaderHinge(ReaderRect(0, 590, 1200, 610), ReaderHingeOrientation.HORIZONTAL, true, true),
                pages = PageSpread.TWO,
            ))
            assertFalse(result.showTwoPages)
            assertEquals(ReaderRect(0, 0, 1200, 590), result.contentRegions.single())
            assertEquals(mode, result.selectedMode)
        }
    }

    @Test fun `layouts for different locators share geometry so scroll pages survive a locator change`() {
        val first = ReaderLayoutPolicy.calculate(ReaderLayoutInput(ReaderMode.SCROLL, 1848, 2448, 2.5f, locator = 3))
        val next = ReaderLayoutPolicy.calculate(ReaderLayoutInput(ReaderMode.SCROLL, 1848, 2448, 2.5f, locator = 4))
        assertTrue(first != next)
        assertTrue(first.sameGeometry(next))
        val resized = ReaderLayoutPolicy.calculate(ReaderLayoutInput(ReaderMode.SCROLL, 1080, 2448, 2.5f, locator = 4))
        assertFalse(first.sameGeometry(resized))
    }

    @Test fun `page mode shows two facing pages on a wide screen and one on a tall one`() {
        // The unfolded Fold on its side: two portrait pages fit at full height and meet at the spine.
        val wide = ReaderLayoutPolicy.calculate(ReaderLayoutInput(ReaderMode.PAGE, 1972, 1100, 2.625f, pageAspect = 2f / 3f))
        assertTrue(wide.showTwoPages)
        assertEquals(listOf(ReaderRect(253, 0, 986, 1100), ReaderRect(986, 0, 1719, 1100)), wide.contentRegions)
        // Upright, a second page would halve the first, so it stays one page.
        val tall = ReaderLayoutPolicy.calculate(ReaderLayoutInput(ReaderMode.PAGE, 1248, 1820, 2.625f, pageAspect = 2f / 3f))
        assertFalse(tall.showTwoPages)
        assertEquals(ReaderRect(0, 0, 1248, 1820), tall.contentRegions.single())
    }

    @Test fun `page mode keeps one page for landscape pages and for documents of unknown shape`() {
        assertFalse(ReaderLayoutPolicy.calculate(ReaderLayoutInput(ReaderMode.PAGE, 1972, 1100, 2.625f, pageAspect = 4f / 3f)).showTwoPages)
        assertFalse(ReaderLayoutPolicy.calculate(ReaderLayoutInput(ReaderMode.PAGE, 1972, 1100, 2.625f)).showTwoPages)
        assertFalse(ReaderLayoutPolicy.calculate(ReaderLayoutInput(ReaderMode.SCROLL, 1972, 1100, 2.625f, pageAspect = 2f / 3f)).showTwoPages)
    }

    private fun policy(width: Int, height: Int, density: Float, mode: ReaderMode, pages: PageSpread = PageSpread.AUTO) =
        ReaderLayoutPolicy.calculate(ReaderLayoutInput(mode, width, height, density, pages = pages))
}
