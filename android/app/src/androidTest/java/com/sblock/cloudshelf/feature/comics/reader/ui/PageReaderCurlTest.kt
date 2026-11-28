package com.sblock.cloudshelf.feature.comics.reader.ui

import android.graphics.Bitmap
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.assertIsNotSelected
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.click
import androidx.compose.ui.test.pinch
import androidx.compose.ui.Modifier
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.sblock.cloudshelf.feature.comics.reader.NativeReaderUiState
import com.sblock.cloudshelf.feature.comics.reader.PageSpread
import com.sblock.cloudshelf.feature.comics.reader.ReaderLayoutResult
import com.sblock.cloudshelf.feature.comics.reader.ReaderMode
import com.sblock.cloudshelf.feature.comics.reader.ReaderRect
import com.sblock.cloudshelf.feature.comics.reader.ReaderState
import com.sblock.cloudshelf.feature.comics.reader.ReaderZoomState
import com.sblock.cloudshelf.feature.comics.reader.ReadingDirection
import com.sblock.cloudshelf.feature.comics.reader.render.Lease
import com.sblock.cloudshelf.ui.theme.AppTheme
import com.sblock.cloudshelf.ui.theme.LocalAppTheme
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.util.Collections
import java.util.concurrent.atomic.AtomicInteger

/**
 * The page reader's curl follows the finger, as the text reader's does. These drive the screen with a
 * stand-in for the view model that moves to the next page as soon as a drag lifts the page, so the
 * destination is drawn under the curl, and goes back when the page falls back.
 */
@RunWith(AndroidJUnit4::class)
class PageReaderCurlTest {
    @get:Rule val compose = createComposeRule()

    private val width = android.content.res.Resources.getSystem().displayMetrics.widthPixels
    private val height = 900
    private val red = android.graphics.Color.rgb(220, 30, 30)
    private val blue = android.graphics.Color.rgb(30, 60, 220)
    private val bitmaps = mutableListOf<Bitmap>()

    private val begins = Collections.synchronizedList(mutableListOf<Boolean>())
    private val ends = Collections.synchronizedList(mutableListOf<Boolean>())
    private val physicalLeft = AtomicInteger()
    private val physicalRight = AtomicInteger()
    private val pans = AtomicInteger()
    private val pagesPicked = Collections.synchronizedList(mutableListOf<PageSpread>())

    private fun page(index: Int, color: Int): NativeReaderUiState.RenderedPage {
        // The page has the region's shape, so it fills the screen from edge to edge.
        val bitmap = Bitmap.createBitmap(width / 10, height / 10, Bitmap.Config.ARGB_8888).apply { eraseColor(color) }
        bitmaps += bitmap
        return NativeReaderUiState.RenderedPage(index, Lease(bitmap) { })
    }

    private fun state(
        index: Int,
        color: Int,
        zoom: Float = 1f,
        mode: ReaderMode = ReaderMode.PAGE,
        layout: ReaderLayoutResult = ReaderLayoutResult(listOf(ReaderRect(0, 0, width, height)), false, mode),
    ) = NativeReaderUiState.Page(
        ReaderState("curl-comic", "e".repeat(64), 1, 6, index, 0.0, mode, ReadingDirection.LTR, null),
        "Curl comic", listOf(page(index, color)), ReaderZoomState(scale = zoom), false, 0, layout,
    )

    /** Shows the reader with turns animated. A drag that lifts the page moves the stand-in reader on. */
    private fun show(initial: NativeReaderUiState.Page, animate: Boolean = true, theme: AppTheme = AppTheme.DAYLIGHT) {
        var current by mutableStateOf(initial)
        val origin = initial
        compose.setContent {
            CompositionLocalProvider(LocalAppTheme provides theme) {
                Box(Modifier.fillMaxSize().testTag("reader")) {
                    NativeComicReaderScreen(
                        state = current,
                        onViewport = { _, _, _ -> }, onPrevious = {}, onNext = {},
                        onPhysicalLeft = { physicalLeft.incrementAndGet() },
                        onPhysicalRight = { physicalRight.incrementAndGet() },
                        onScrollPage = { _, _ -> }, onMode = {}, onDirection = {}, onZoom = {}, onDoubleTapZoom = {},
                        onPan = { _, _ -> pans.incrementAndGet() }, onToggleChrome = {}, onRetry = {}, onBack = {},
                        animateTurns = animate,
                        extras = ReaderExtras(
                            onPages = { pagesPicked += it },
                            onBeginDragTurn = { liftsRight ->
                                begins += liftsRight
                                current = state(origin.pageIndex + if (liftsRight) 1 else -1, blue)
                                true
                            },
                            onEndDragTurn = { lands ->
                                ends += lands
                                if (!lands) current = origin
                            },
                        ),
                    )
                }
            }
        }
        compose.waitForIdle()
    }

    private fun pixel(x: Int, y: Int): Int = compose.onNodeWithTag("reader").captureToImage().asAndroidBitmap().getPixel(x, y)

    private fun assertColor(expected: Int, actual: Int, what: String) {
        val distance = kotlin.math.abs(android.graphics.Color.red(expected) - android.graphics.Color.red(actual)) +
            kotlin.math.abs(android.graphics.Color.green(expected) - android.graphics.Color.green(actual)) +
            kotlin.math.abs(android.graphics.Color.blue(expected) - android.graphics.Color.blue(actual))
        assertTrue("$what: expected ${Integer.toHexString(expected)}, got ${Integer.toHexString(actual)}", distance < 60)
    }

    @After fun release() {
        bitmaps.forEach { if (!it.isRecycled) it.recycle() }
    }

    @Test fun heldCurlFollowsTheFingerWithTheNextPageBelowAndLandsPastTheThreshold() {
        show(state(2, red))
        val y = height / 2f
        compose.onNodeWithTag("reader").performTouchInput {
            down(Offset(width * .92f, y))
            repeat(12) { moveBy(Offset(-width * .045f, 0f), delayMillis = 30) }
        }
        compose.waitForIdle()
        // The drag lifted the page from its right edge and the reader moved on underneath at once.
        assertEquals(listOf(true), begins.toList())
        assertEquals(emptyList<Boolean>(), ends.toList())
        // Held still well past any turn timeout, the curl stays with the finger.
        compose.mainClock.advanceTimeBy(2_000)
        compose.waitForIdle()
        assertEquals(emptyList<Boolean>(), ends.toList())
        // The outgoing page stays where it was on the left; the next page shows where the sheet has lifted.
        assertColor(red, pixel((width * .15f).toInt(), y.toInt()), "outgoing page left of the curl")
        assertColor(blue, pixel((width * .97f).toInt(), y.toInt()), "next page under the lifted corner")
        // A slow release past a third of the way lands the turn, and no tap or swipe turns it again.
        compose.onNodeWithTag("reader").performTouchInput { advanceEventTime(1_500); up() }
        compose.waitForIdle()
        assertEquals(listOf(true), ends.toList())
        compose.mainClock.advanceTimeBy(1_000)
        compose.waitForIdle()
        assertColor(blue, pixel((width * .15f).toInt(), y.toInt()), "next page once the turn has landed")
        assertEquals(0, physicalLeft.get() + physicalRight.get())
    }

    @Test fun shortSlowDragFallsBackToTheSamePage() {
        show(state(2, red))
        val y = height / 2f
        compose.onNodeWithTag("reader").performTouchInput {
            down(Offset(width * .9f, y))
            repeat(6) { moveBy(Offset(-width * .025f, 0f), delayMillis = 40) }
            advanceEventTime(600)
            up()
        }
        compose.waitForIdle()
        assertEquals(listOf(true), begins.toList())
        assertEquals(listOf(false), ends.toList())
        compose.mainClock.advanceTimeBy(1_000)
        compose.waitForIdle()
        // Back flat on the page it started from, with nothing left of the curl.
        assertColor(red, pixel((width * .97f).toInt(), y.toInt()), "the same page after falling back")
        assertEquals(0, physicalLeft.get() + physicalRight.get())
    }

    @Test fun quickShortSwipeCompletes() {
        show(state(2, red))
        compose.onNodeWithTag("reader").performTouchInput {
            down(Offset(width * .9f, height / 2f))
            repeat(3) { moveBy(Offset(-width * .05f, 0f), delayMillis = 16) }
            up()
        }
        compose.waitForIdle()
        assertEquals(listOf(true), begins.toList())
        assertEquals(listOf(true), ends.toList())
    }

    @Test fun dragToTheRightLiftsTheLeftEdge() {
        show(state(2, red))
        val y = height / 2f
        compose.onNodeWithTag("reader").performTouchInput {
            down(Offset(width * .08f, y))
            repeat(10) { moveBy(Offset(width * .045f, 0f), delayMillis = 30) }
        }
        compose.waitForIdle()
        assertEquals(listOf(false), begins.toList())
        assertColor(blue, pixel((width * .03f).toInt(), y.toInt()), "previous page under the lifted left corner")
        assertColor(red, pixel((width * .85f).toInt(), y.toInt()), "outgoing page right of the curl")
        compose.onNodeWithTag("reader").performTouchInput { advanceEventTime(800); up() }
        compose.waitForIdle()
        assertEquals(listOf(true), ends.toList())
    }

    @Test fun sideTapStillTurnsAtOnceOnLift() {
        show(state(2, red))
        compose.onNodeWithTag("reader").performTouchInput { click(Offset(width * .9f, height / 2f)) }
        compose.waitForIdle()
        assertEquals(1, physicalRight.get())
        assertEquals(emptyList<Boolean>(), begins.toList())
    }

    @Test fun zoomedInADragPansAndNeverCurls() {
        show(state(2, red, zoom = 2.5f))
        compose.onNodeWithTag("reader").performTouchInput {
            down(Offset(width * .6f, height / 2f))
            repeat(8) { moveBy(Offset(-width * .03f, 0f), delayMillis = 30) }
            up()
        }
        compose.mainClock.advanceTimeBy(500)
        compose.waitForIdle()
        // The pan itself is checked with real touches in PageReaderReviewTest.zoomedDragPansWithRealTouches.
        assertEquals(emptyList<Boolean>(), begins.toList())
        assertEquals(0, physicalLeft.get() + physicalRight.get())
    }

    @Test fun eInkTurnsOnLiftWithoutACurl() {
        show(state(2, red), theme = AppTheme.E_INK)
        compose.onNodeWithTag("reader").performTouchInput {
            down(Offset(width * .9f, height / 2f))
            repeat(12) { moveBy(Offset(-width * .05f, 0f), delayMillis = 30) }
            up()
        }
        compose.waitForIdle()
        assertEquals(emptyList<Boolean>(), begins.toList())
        assertEquals(1, physicalRight.get())
    }

    @Test fun pinchDoesNotCurl() {
        show(state(2, red))
        compose.onNodeWithTag("reader").performTouchInput {
            pinch(
                Offset(width * .45f, height / 2f), Offset(width * .2f, height / 2f),
                Offset(width * .55f, height / 2f), Offset(width * .8f, height / 2f),
            )
        }
        compose.waitForIdle()
        assertEquals(emptyList<Boolean>(), begins.toList())
        assertEquals(0, physicalLeft.get() + physicalRight.get())
    }

    @Test fun pagesSettingShowsWhereTwoPagesFitAndOffersAutoOneTwo() {
        val wide = ReaderLayoutResult(listOf(ReaderRect(0, 0, width, height)), false, ReaderMode.PAGE, canShowTwo = true, pages = PageSpread.AUTO)
        show(state(2, red, layout = wide).copy(chromeVisible = true))
        compose.onNodeWithContentDescription("Display").performClick()
        compose.onNodeWithContentDescription("Pages Auto").performScrollTo().assertIsSelected()
        compose.onNodeWithContentDescription("Pages One").assertIsNotSelected()
        compose.onNodeWithContentDescription("Pages Two").assertIsNotSelected().performClick()
        compose.waitForIdle()
        assertEquals(listOf(PageSpread.TWO), pagesPicked.toList())
    }

    @Test fun verticalLayoutHasNoPagesSetting() {
        val wide = ReaderLayoutResult(listOf(ReaderRect(0, 0, width, height)), false, ReaderMode.SCROLL, canShowTwo = false)
        show(state(2, red, mode = ReaderMode.SCROLL, layout = wide).copy(chromeVisible = true))
        compose.onNodeWithContentDescription("Display").performClick()
        compose.onNodeWithContentDescription("Pages Auto").assertDoesNotExist()
    }
}
