package com.sblock.cloudshelf.feature.comics.reader.ui

import android.graphics.Bitmap
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.assertHasClickAction
import androidx.compose.ui.test.assertHeightIsAtLeast
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.assertIsNotSelected
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.click
import androidx.compose.ui.test.down
import androidx.compose.ui.test.moveBy
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipeUp
import androidx.compose.ui.test.up
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.sblock.cloudshelf.feature.comics.reader.NativeReaderUiState
import com.sblock.cloudshelf.feature.comics.reader.ReaderLayoutResult
import com.sblock.cloudshelf.feature.comics.reader.ReaderMode
import com.sblock.cloudshelf.feature.comics.reader.ReaderRect
import com.sblock.cloudshelf.feature.comics.reader.ReaderState
import com.sblock.cloudshelf.feature.comics.reader.ReaderZoomState
import com.sblock.cloudshelf.feature.comics.reader.ReadingDirection
import com.sblock.cloudshelf.feature.comics.reader.render.Lease
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.atomic.AtomicInteger

@RunWith(AndroidJUnit4::class)
class NativeComicReaderSemanticsTest {
    @get:Rule val compose = createComposeRule()

    @Test fun remotePdfShowsExplicitDownloadGate() {
        val downloads = AtomicInteger()
        compose.setContent {
            NativeComicReaderScreen(
                state = NativeReaderUiState.DownloadRequired("pdf", "a".repeat(64), "PDF Comic", "comic.pdf", 10L * 1024 * 1024),
                onViewport = { _, _, _ -> }, onPrevious = {}, onNext = {}, onPhysicalLeft = {}, onPhysicalRight = {},
                onScrollPage = { _, _ -> }, onMode = {}, onDirection = {}, onZoom = {}, onDoubleTapZoom = {},
                onPan = { _, _ -> }, onToggleChrome = {}, onRetry = {}, onDownload = { downloads.incrementAndGet() }, onBack = {},
            )
        }
        compose.onNodeWithContentDescription("PDF download required").assertIsDisplayed()
        compose.onNodeWithText("Download comic.pdf to read it offline.").assertIsDisplayed()
        compose.onNodeWithText("Download").assertHasClickAction().performClick()
        assertEquals(1, downloads.get())
    }

    @Test fun chromeReflowsAtTwoHundredPercentAndKeepsVisibleGestureEquivalents() {
        val physicalRight = AtomicInteger()
        val bitmap = Bitmap.createBitmap(20, 30, Bitmap.Config.ARGB_8888)
        val lease = Lease(bitmap) { if (!bitmap.isRecycled) bitmap.recycle() }
        val reader = ReaderState("comic", "a".repeat(64), 1, 5, 2, 0.0, ReaderMode.PAGE, ReadingDirection.LTR, null)
        val state = NativeReaderUiState.Page(
            reader, "Accessible comic", listOf(NativeReaderUiState.RenderedPage(2, lease)), ReaderZoomState(), true, 1,
            ReaderLayoutResult(listOf(ReaderRect(0, 0, 320, 600)), false, ReaderMode.PAGE),
        )
        compose.setContent {
            CompositionLocalProvider(LocalDensity provides Density(1f, 2f)) {
                NativeComicReaderScreen(
                    state = state,
                    onViewport = { _, _, _ -> },
                    onPrevious = {},
                    onNext = {},
                    onPhysicalLeft = {},
                    onPhysicalRight = { physicalRight.incrementAndGet() },
                    onScrollPage = { _, _ -> },
                    onMode = {},
                    onDirection = {},
                    onZoom = {},
                    onDoubleTapZoom = {},
                    onPan = { _, _ -> },
                    onToggleChrome = {},
                    onRetry = {},
                    onBack = {},
                )
            }
        }

        compose.mainClock.advanceTimeBy(200)
        compose.waitForIdle()
        // The strip above the bar names the place; the title stands in where a document has no sections.
        compose.onNodeWithText("Accessible comic", substring = true).assertIsDisplayed()
        compose.onNodeWithContentDescription("At page 3 of 5").assertIsDisplayed()
        compose.onAllNodesWithContentDescription("Page 3 of 5")[0].assertIsDisplayed()
        // A controller lands on the bar's first place, which is always Shelf.
        compose.onNodeWithContentDescription("Shelf").assertIsDisplayed().assertHasClickAction().assertHeightIsAtLeast(48.dp).assertIsFocused()
        compose.onNodeWithContentDescription("Page slider").assertExists()
        compose.onNodeWithContentDescription("Display").assertHasClickAction().assertHeightIsAtLeast(48.dp).performClick()

        listOf("Scroll", "Page", "Manga", "Left to right", "Right to left", "Page-turn animation", "Page number").forEach { label ->
            compose.onNodeWithText(label).assertExists()
        }
        // Vertical is the text reader's word for Japanese vertical text; the page reader's layout is Scroll.
        compose.onNodeWithText("Vertical").assertDoesNotExist()
        // Spread is now the Pages setting, and a screen too narrow for two pages does not offer it.
        compose.onNodeWithText("Spread").assertDoesNotExist()
        compose.onNodeWithContentDescription("Pages Two").assertDoesNotExist()
        // The theme is the app's, so a comic offers it too. Its art is still never tinted.
        compose.onNodeWithText("Night").assertExists()
        compose.onNodeWithText("Page").assertIsSelected()
        compose.onNodeWithText("Left to right").assertIsSelected()
        // The Theme group now comes first, so at 200% the zoom row is reached by scrolling the panel.
        compose.onNodeWithContentDescription("Zoom in").performScrollTo()
        val modeBounds = compose.onNodeWithText("Page").fetchSemanticsNode().boundsInRoot
        val zoomBounds = compose.onNodeWithContentDescription("Zoom in").fetchSemanticsNode().boundsInRoot
        compose.onNodeWithContentDescription("Zoom in").assertIsDisplayed().assertHasClickAction().assertHeightIsAtLeast(48.dp)
        assertTrue(modeBounds.bottom <= zoomBounds.top)
        compose.onNodeWithContentDescription("Display").performClick()

        compose.onAllNodesWithContentDescription("Page 3 of 5")[0].performTouchInput {
            down(centerRight)
            moveTo(centerLeft)
            cancel()
        }
        compose.waitForIdle()
        assertEquals(0, physicalRight.get())
    }

    @Test fun repeatedNextInputRemainsAvailableWhileRequestedPageIsRendering() {
        val next = AtomicInteger()
        val bitmap = Bitmap.createBitmap(20, 30, Bitmap.Config.ARGB_8888)
        val lease = Lease(bitmap) { if (!bitmap.isRecycled) bitmap.recycle() }
        val reader = ReaderState("comic", "d".repeat(64), 1, 20, 1, 0.0, ReaderMode.PAGE, ReadingDirection.LTR, null)
        val state = NativeReaderUiState.Page(
            reader, "Rapid comic", listOf(NativeReaderUiState.RenderedPage(0, lease)), ReaderZoomState(), true, 0,
            // The page spans the screen: the turn zones are thirds of the screen, not of the page.
            ReaderLayoutResult(listOf(ReaderRect(0, 0, android.content.res.Resources.getSystem().displayMetrics.widthPixels, 600)), false, ReaderMode.PAGE), isRendering = true,
        )
        compose.setContent {
            NativeComicReaderScreen(
                state = state,
                onViewport = { _, _, _ -> }, onPrevious = {}, onNext = {},
                onPhysicalLeft = {}, onPhysicalRight = { next.incrementAndGet() }, onScrollPage = { _, _ -> }, onMode = {}, onDirection = {},
                onZoom = {}, onDoubleTapZoom = {}, onPan = { _, _ -> }, onToggleChrome = {}, onRetry = {}, onBack = {},
            )
        }

        // Taps on the right edge of the page keep turning while the requested page is still rendering,
        // each one the moment the finger lifts.
        repeat(4) {
            compose.onNodeWithContentDescription("Page 1 of 20").performTouchInput { click(centerRight.copy(x = centerRight.x - 10f)) }
            compose.waitForIdle()
            assertEquals(it + 1, next.get())
            compose.mainClock.advanceTimeBy(400)
        }
        compose.waitForIdle()
        assertEquals(4, next.get())
        lease.close()
    }

    @Test fun verticalDragOnRenderedScrollPageAdvancesDominantPage() {
        val selectedPage = AtomicInteger(-1)
        val firstBitmap = Bitmap.createBitmap(200, 300, Bitmap.Config.ARGB_8888)
        val secondBitmap = Bitmap.createBitmap(200, 300, Bitmap.Config.ARGB_8888)
        val firstLease = Lease(firstBitmap) { if (!firstBitmap.isRecycled) firstBitmap.recycle() }
        val secondLease = Lease(secondBitmap) { if (!secondBitmap.isRecycled) secondBitmap.recycle() }
        val reader = ReaderState("scroll-comic", "b".repeat(64), 1, 3, 0, 0.0, ReaderMode.SCROLL, ReadingDirection.LTR, null)
        val state = NativeReaderUiState.Page(
            reader,
            "Scrollable comic",
            listOf(
                NativeReaderUiState.RenderedPage(0, firstLease),
                NativeReaderUiState.RenderedPage(1, secondLease),
            ),
            ReaderZoomState(),
            false,
            0,
            ReaderLayoutResult(listOf(ReaderRect(0, 0, 320, 600)), false, ReaderMode.SCROLL),
        )
        compose.setContent {
            CompositionLocalProvider(LocalDensity provides Density(1f, 1f)) {
                NativeComicReaderScreen(
                    state = state,
                    onViewport = { _, _, _ -> },
                    onPrevious = {},
                    onNext = {},
                    onPhysicalLeft = {},
                    onPhysicalRight = {},
                    onScrollPage = { page, _ -> selectedPage.set(page) },
                    onMode = {},
                    onDirection = {},
                    onZoom = {},
                    onDoubleTapZoom = {},
                    onPan = { _, _ -> },
                    onToggleChrome = {},
                    onRetry = {},
                    onBack = {},
                )
            }
        }

        compose.mainClock.advanceTimeBy(500)
        compose.waitForIdle()
        compose.onNodeWithContentDescription("Page 1 of 3").performTouchInput { swipeUp(durationMillis = 500) }
        compose.waitUntil(timeoutMillis = 3_000) { selectedPage.get() > 0 }
        assertTrue(selectedPage.get() > 0)
        firstLease.close()
        secondLease.close()
    }

    @Test fun settledScrollDoesNotSnapWhenReaderStateEchoesTheDominantPage() {
        val reported = AtomicInteger(-1)
        val bitmaps = List(3) { Bitmap.createBitmap(200, 300, Bitmap.Config.ARGB_8888) }
        val leases = bitmaps.map { bitmap -> Lease(bitmap) { if (!bitmap.isRecycled) bitmap.recycle() } }
        val initial = NativeReaderUiState.Page(
            ReaderState("flow-comic", "d".repeat(64), 1, 3, 0, 0.0, ReaderMode.SCROLL, ReadingDirection.LTR, null),
            "Flowing comic",
            leases.mapIndexed { index, lease -> NativeReaderUiState.RenderedPage(index, lease) },
            ReaderZoomState(),
            false,
            0,
            ReaderLayoutResult(listOf(ReaderRect(0, 0, 320, 600)), false, ReaderMode.SCROLL),
        )
        var state by mutableStateOf(initial)
        var showing by mutableStateOf(true)
        compose.setContent {
            if (showing) CompositionLocalProvider(LocalDensity provides Density(1f, 1f)) {
                NativeComicReaderScreen(
                    state = state,
                    onViewport = { _, _, _ -> },
                    onPrevious = {},
                    onNext = {},
                    onPhysicalLeft = {},
                    onPhysicalRight = {},
                    // Mirror the view model: the settled dominant page is written back into ReaderState.
                    onScrollPage = { page, fraction ->
                        state = state.copy(reader = state.reader.copy(pageIndex = page, withinPageFraction = fraction))
                        reported.set(page)
                    },
                    onMode = {},
                    onDirection = {},
                    onZoom = {},
                    onDoubleTapZoom = {},
                    onPan = { _, _ -> },
                    onToggleChrome = {},
                    onRetry = {},
                    onBack = {},
                )
            }
        }

        compose.mainClock.advanceTimeBy(500)
        compose.waitForIdle()
        val secondPage = compose.onNodeWithContentDescription("Page 2 of 3")
        val before = secondPage.fetchSemanticsNode().boundsInRoot.top
        // A slow 250 px drag that stops before lifting, so no fling carries the list further. Page 2 then
        // covers most of the viewport with its top still below the viewport edge, which is exactly the
        // locator whose echo used to scroll page 2 to the top of the screen.
        compose.onNodeWithContentDescription("Page 1 of 3").performTouchInput {
            down(center)
            repeat(10) { moveBy(Offset(0f, -25f), delayMillis = 40) }
            advanceEventTime(400)
            up()
        }
        compose.waitUntil(timeoutMillis = 3_000) { reported.get() == 1 }
        compose.mainClock.advanceTimeBy(1_500)
        compose.waitForIdle()
        val after = secondPage.fetchSemanticsNode().boundsInRoot.top
        assertEquals(1, state.reader.pageIndex)
        assertEquals(0.0, state.reader.withinPageFraction, 0.0)
        assertTrue("Page 2 must stay where the drag left it, top=$after before=$before", after > before - 300f && after < before - 150f)
        // Take the list off screen before letting go of its images, as the view model does.
        showing = false
        compose.waitForIdle()
        leases.forEach { it.close() }
    }

    @Test fun zoomedScrollPageKeepsOneFingerPan() {
        val panEvents = AtomicInteger()
        val selectedPage = AtomicInteger(-1)
        val bitmap = Bitmap.createBitmap(200, 300, Bitmap.Config.ARGB_8888)
        val lease = Lease(bitmap) { if (!bitmap.isRecycled) bitmap.recycle() }
        val reader = ReaderState("zoomed-scroll", "c".repeat(64), 1, 2, 0, 0.0, ReaderMode.SCROLL, ReadingDirection.LTR, null)
        val state = NativeReaderUiState.Page(
            reader,
            "Zoomed scroll comic",
            listOf(NativeReaderUiState.RenderedPage(0, lease)),
            ReaderZoomState(scale = 2.5f),
            false,
            0,
            ReaderLayoutResult(listOf(ReaderRect(0, 0, 320, 600)), false, ReaderMode.SCROLL),
        )
        compose.setContent {
            CompositionLocalProvider(LocalDensity provides Density(1f, 1f)) {
                NativeComicReaderScreen(
                    state = state,
                    onViewport = { _, _, _ -> },
                    onPrevious = {},
                    onNext = {},
                    onPhysicalLeft = {},
                    onPhysicalRight = {},
                    onScrollPage = { page, _ -> selectedPage.set(page) },
                    onMode = {},
                    onDirection = {},
                    onZoom = {},
                    onDoubleTapZoom = {},
                    onPan = { _, _ -> panEvents.incrementAndGet() },
                    onToggleChrome = {},
                    onRetry = {},
                    onBack = {},
                )
            }
        }

        compose.mainClock.advanceTimeBy(500)
        compose.waitForIdle()
        compose.onNodeWithContentDescription("Page 1 of 2").performTouchInput { swipeUp(durationMillis = 500) }
        compose.waitUntil(timeoutMillis = 3_000) { panEvents.get() > 0 }
        assertEquals(-1, selectedPage.get())
        lease.close()
    }

    /** The Page number setting: a small number at the foot of the page while the bar is away, or nothing. */
    @Test fun pageNumberIsSmallOptionalAndShowsTheBar() {
        val toggles = AtomicInteger()
        val bitmap = Bitmap.createBitmap(20, 30, Bitmap.Config.ARGB_8888)
        val lease = Lease(bitmap) { if (!bitmap.isRecycled) bitmap.recycle() }
        val reader = ReaderState("comic", "a".repeat(64), 1, 5, 2, 0.0, ReaderMode.PAGE, ReadingDirection.LTR, null)
        val state = NativeReaderUiState.Page(
            reader, "Numbered comic", listOf(NativeReaderUiState.RenderedPage(2, lease)), ReaderZoomState(), false, 1,
            ReaderLayoutResult(listOf(ReaderRect(0, 0, 320, 600)), false, ReaderMode.PAGE),
        )
        var shown by mutableStateOf(true)
        compose.setContent {
            NativeComicReaderScreen(
                state = state, onViewport = { _, _, _ -> }, onPrevious = {}, onNext = {}, onPhysicalLeft = {}, onPhysicalRight = {},
                onScrollPage = { _, _ -> }, onMode = {}, onDirection = {}, onZoom = {}, onDoubleTapZoom = {},
                onPan = { _, _ -> }, onToggleChrome = { toggles.incrementAndGet() }, onRetry = {}, onBack = {},
                pageNumber = shown,
            )
        }
        compose.waitForIdle()
        val number = compose.onNodeWithContentDescription("Page 3 of 5. Show the bar").assertIsDisplayed().assertHasClickAction()
        val bounds = number.fetchSemanticsNode().boundsInRoot
        val root = compose.onRoot().fetchSemanticsNode().boundsInRoot
        // Small, and at the foot of the screen: no band of its own.
        assertTrue("The number is small: $bounds", bounds.height < 30f * compose.density.density)
        assertTrue("The number sits at the foot: $bounds in $root", bounds.bottom > root.bottom - 60f * compose.density.density)
        number.performClick()
        assertEquals(1, toggles.get())
        shown = false
        compose.waitForIdle()
        compose.onNodeWithContentDescription("Page 3 of 5. Show the bar").assertDoesNotExist()
        lease.close()
    }
}
