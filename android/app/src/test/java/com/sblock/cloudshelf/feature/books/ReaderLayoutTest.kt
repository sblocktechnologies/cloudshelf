package com.sblock.cloudshelf.feature.books

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ReaderLayoutTest {
    @Test fun explicitSelectionsOverridePublicationHints() {
        val verticalBook = EpubLayoutHints("ja", EpubWritingMode.VERTICAL_RL, PageProgression.RTL)
        assertEquals(
            ResolvedReaderLayout(EpubWritingMode.HORIZONTAL_TB, PageProgression.RTL),
            resolveReaderLayout(ReaderLayoutSelection.HORIZONTAL, verticalBook),
        )
        assertEquals(
            ResolvedReaderLayout.VERTICAL_JAPANESE,
            resolveReaderLayout(ReaderLayoutSelection.VERTICAL_JAPANESE, EpubLayoutHints("en", null, PageProgression.LTR)),
        )
    }

    @Test fun bookDefaultHonorsDeclaredWritingModeAndProgressionIndependently() {
        assertEquals(
            ResolvedReaderLayout(EpubWritingMode.VERTICAL_RL, PageProgression.LTR),
            resolveReaderLayout(
                ReaderLayoutSelection.BOOK_DEFAULT,
                EpubLayoutHints("ja", EpubWritingMode.VERTICAL_RL, PageProgression.LTR),
            ),
        )
        assertEquals(
            ResolvedReaderLayout(EpubWritingMode.HORIZONTAL_TB, PageProgression.RTL),
            resolveReaderLayout(
                ReaderLayoutSelection.BOOK_DEFAULT,
                EpubLayoutHints("ar", EpubWritingMode.HORIZONTAL_TB, PageProgression.RTL),
            ),
        )
    }

    @Test fun japaneseRtlMetadataIsAConservativeVerticalFallback() {
        val resolved = resolveReaderLayout(
            ReaderLayoutSelection.BOOK_DEFAULT,
            EpubLayoutHints(language = "ja-JP", pageProgression = PageProgression.RTL),
        )
        assertTrue(resolved.vertical)
        assertEquals(PageProgression.RTL, resolved.pageProgression)

        val unknown = resolveReaderLayout(
            ReaderLayoutSelection.BOOK_DEFAULT,
            EpubLayoutHints(language = "ja"),
        )
        assertFalse(unknown.vertical)
        assertEquals(PageProgression.LTR, unknown.pageProgression)
    }

    @Test fun rtlProgressionMirrorsGesturesAndCurlEdge() {
        assertTrue(logicalForwardForPhysicalLeft(true, PageProgression.LTR))
        assertFalse(logicalForwardForPhysicalLeft(true, PageProgression.RTL))
        assertTrue(logicalForwardForPhysicalLeft(false, PageProgression.RTL))
        assertFalse(physicalLeftForLogicalForward(true, PageProgression.RTL))
        assertTrue(physicalLeftForLogicalForward(false, PageProgression.RTL))
    }

    @Test fun sideTapsFollowPageProgressionAndMiddleTapRemainsControls() {
        assertEquals(false, logicalPageTurnForTap(10f, 1_000, PageProgression.LTR))
        assertEquals(true, logicalPageTurnForTap(990f, 1_000, PageProgression.LTR))
        assertEquals(true, logicalPageTurnForTap(10f, 1_000, PageProgression.RTL))
        assertEquals(false, logicalPageTurnForTap(990f, 1_000, PageProgression.RTL))
        assertEquals(null, logicalPageTurnForTap(500f, 1_000, PageProgression.RTL))
        assertEquals(null, logicalPageTurnForTap(0f, 0, PageProgression.RTL))
    }

    @Test fun verticalLinePitchIsWholeUnzoomedPixels() {
        assertEquals(29, verticalLinePitchPx(ReaderSettings(textZoom = 100, lineHeightPercent = 145)))
        assertEquals(29, verticalLinePitchPx(ReaderSettings(textZoom = 110, lineHeightPercent = 145)))
        assertEquals(37, verticalLinePitchPx(ReaderSettings(textZoom = 150, lineHeightPercent = 185)))
    }

    @Test fun verticalPageScriptSnapsPagesToMeasuredLineGrid() {
        val script = verticalPageScript(2)
        assertTrue(script.startsWith(SharedReaderScript.library))
        assertTrue(script.endsWith(";CloudShelfReader.verticalPage(2)"))
        assertTrue(script.contains("const pitch = probe.getBoundingClientRect().width / 40"))
        assertTrue(script.contains("let lines = Math.max(1, Math.floor((available + 0.01) / pitch))"))
        assertTrue(script.contains("if (pairs) lines = Math.max(2, lines - (lines % 2))"))
        assertTrue(script.contains("const stride = lines * pitch"))
        assertTrue(script.contains("target.style.setProperty(prop, css, 'important')"))
        assertTrue(script.contains("state.filler = Math.max(0, lastPage * stride - travel)"))
        assertTrue(script.contains("setLength(body, 'padding-left', padLeft + state.filler)"))
        assertTrue(script.contains("const inset = Math.max(0, (pitch - fontSize) / 4)"))
        assertTrue(script.contains("setLength(root, '--cs-gutter-left', Math.max(0, hasRuby ? padLeft + rubyOver : padLeft - inset))"))
        assertTrue(script.contains("setLength(root, '--cs-gutter-right', Math.max(0, hasRuby ? padRight - rubyOver : padRight - inset))"))
        assertTrue(script.contains("const start = window.scrollX + body.getBoundingClientRect().right - width"))
        assertTrue(script.contains("window.scrollTo(start - page * stride, 0)"))
        assertTrue(script.contains("return page + ',' + lastPage"))
        assertFalse(script.contains("0.92"))
    }

    @Test fun verticalPageScriptClampsNegativePageNumbers() {
        assertTrue(verticalPageScript(-4).endsWith(";CloudShelfReader.verticalPage(0)"))
        assertTrue(SharedReaderScript.library.contains("const requested = Math.max(0, Math.floor(Number(requestedPage) || 0))"))
    }

    @Test fun verticalGridEstimatesWholeViewportPagesUntilChromiumReportsTheLineGrid() {
        val grid = ReaderPageGrid(viewportWidth = 1_000, scrollExtent = 3_500, vertical = true)
        assertEquals(1_000, grid.stride)
        assertEquals(3, grid.lastPage)
        assertEquals(0, grid.physicalOffset(0))
        assertEquals(-1_000, grid.physicalOffset(1))
        assertEquals(-2_500, grid.physicalOffset(3))
        assertEquals(1, grid.pageAt(-1_000))
        assertEquals(3, grid.pageAt(-2_500))
    }

    @Test fun horizontalGridRetainsExactViewportPages() {
        val grid = ReaderPageGrid(viewportWidth = 1_000, scrollExtent = 4_000, vertical = false)
        assertEquals(3, grid.lastPage)
        assertEquals(2_000, grid.physicalOffset(2))
        assertEquals(2, grid.pageAt(2_000))
    }

    @Test fun horizontalGridStepsByChromiumsMeasuredColumnStride() {
        // A 1080 px view at density 2.625: Chromium lays out 412 DIPs, 1082 px per column.
        val grid = ReaderPageGrid(viewportWidth = 1_080, scrollExtent = 62_754, vertical = false, pagePitch = 1_082)
        assertEquals(1_082, grid.stride)
        assertEquals(57, grid.lastPage)
        assertEquals(56 * 1_082, grid.physicalOffset(56))
        assertEquals(61_674, grid.physicalOffset(57))
        assertEquals(56, grid.pageAt(56 * 1_082))
        assertEquals(1_000, ReaderPageGrid(1_000, 3_500, vertical = true, pagePitch = 1_002).stride)
    }

    @Test fun pagePitchComesFromTheFillScriptAndIgnoresImplausibleValues() {
        assertEquals(1_082, horizontalPagePitch("[58,1082.0000000000002]", 1_080))
        assertEquals(1_969, horizontalPagePitch("[3,1968.7500001]", 1_968))
        assertEquals(null, horizontalPagePitch("[58,0]", 1_080))
        assertEquals(null, horizontalPagePitch("[58,2160]", 1_080))
        assertEquals(null, horizontalPagePitch("null", 1_080))
        assertEquals(null, horizontalPagePitch("[58,1082]", 0))
    }

    @Test fun storedSelectionValuesAreStableAndUnknownValuesAreSafe() {
        ReaderLayoutSelection.entries.forEach {
            assertEquals(it, ReaderLayoutSelection.fromStored(it.storedValue))
        }
        assertEquals(ReaderLayoutSelection.BOOK_DEFAULT, ReaderLayoutSelection.fromStored("future-value"))
        assertEquals(ReaderLayoutSelection.BOOK_DEFAULT, ReaderLayoutSelection.fromStored(null))
    }

    @Test fun textPagesFollowThePageReadersRule() {
        val auto = com.sblock.cloudshelf.feature.comics.reader.PageSpread.AUTO
        val one = com.sblock.cloudshelf.feature.comics.reader.PageSpread.ONE
        val two = com.sblock.cloudshelf.feature.comics.reader.PageSpread.TWO
        // A phone held upright: no room for two, so the choice is not offered and Two still shows one.
        assertEquals(TextPagesLayout(1, false), textPagesOnScreen(1080, 2200, 2.625f, auto))
        assertEquals(TextPagesLayout(1, false), textPagesOnScreen(1080, 2200, 2.625f, two))
        // The unfolded Fold: two comfortable pages fit side by side.
        assertEquals(TextPagesLayout(2, true), textPagesOnScreen(2176, 1700, 2.625f, auto))
        assertEquals(TextPagesLayout(1, true), textPagesOnScreen(2176, 1700, 2.625f, one))
        // The unfolded Fold held the other way: room for two, but Auto keeps one tall page.
        assertEquals(TextPagesLayout(1, true), textPagesOnScreen(1812, 2060, 2.625f, auto))
        assertEquals(TextPagesLayout(2, true), textPagesOnScreen(1812, 2060, 2.625f, two))
        // A phone on its side.
        assertEquals(TextPagesLayout(2, true), textPagesOnScreen(2400, 1000, 2.625f, auto))
        assertEquals(TextPagesLayout(1, false), textPagesOnScreen(0, 0, 2.625f, auto))
    }
}
