package com.sblock.cloudshelf.ui

import android.content.Context
import android.content.Intent
import android.os.SystemClock
import android.view.MotionEvent
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.sblock.cloudshelf.BookReaderActivity
import com.sblock.cloudshelf.feature.books.BookPageView
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

/** Opt-in: -e itemId ID -e chapterIndex N. Requires a downloaded chapter with >= 6 pages.
 * Exercises the actual Next/Previous handler with animation both on and off.
 * Restores this book's bookmark after closing the review activity; no notes or other books changed.
 */
@RunWith(AndroidJUnit4::class)
class BookPaginationDeviceTest {
    @Test fun realVerticalBookAcceptsAnOperatingSystemPageTurnGesture() {
        val args = InstrumentationRegistry.getArguments()
        assumeTrue(args.getString("shellGestureProbe") == "true")
        val id = args.getString("itemId").orEmpty()
        assumeTrue(id.isNotEmpty())
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        val marker = java.io.File(context.cacheDir, "vertical-shell-gesture-ready")
        marker.delete()
        fun field(name: String) = BookReaderActivity::class.java.getDeclaredField(name).apply { isAccessible = true }
        val pagesField = field("pageView")
        val loading = field("loadingPage")
        try {
            ActivityScenario.launch<BookReaderActivity>(Intent(context, BookReaderActivity::class.java).putExtra("itemId", id)).use { scenario ->
                var ready = false
                val loadDeadline = SystemClock.uptimeMillis() + 20000
                while (!ready && SystemClock.uptimeMillis() < loadDeadline) {
                    scenario.onActivity {
                        ready = pagesField.get(it) != null && !loading.getBoolean(it) &&
                            !(pagesField.get(it) as BookPageView).turning
                    }
                    SystemClock.sleep(100)
                }
                assertTrue("Vertical chapter must settle", ready)
                scenario.onActivity {
                    val pages = pagesField.get(it) as BookPageView
                    assertTrue(pages.readerLayout.vertical)
                    pages.page.openPage(0)
                    marker.writeText("${pages.width}x${pages.height}")
                }
                var page = 0
                val gestureDeadline = SystemClock.uptimeMillis() + 15000
                while (page == 0 && SystemClock.uptimeMillis() < gestureDeadline) {
                    scenario.onActivity { page = (pagesField.get(it) as BookPageView).page.pageIndex }
                    SystemClock.sleep(100)
                }
                assertEquals("Operating-system swipe did not advance the real vertical book", 1, page)
                // Optional review window: keep the real book open so the operator can turn and capture more pages.
                SystemClock.sleep(args.getString("lingerMs")?.toLongOrNull()?.coerceIn(0L, 120000L) ?: 0L)
            }
        } finally {
            marker.delete()
        }
    }

    @Test fun realVerticalBookTurnsWithAnimatedRightSwipe() {
        val args = InstrumentationRegistry.getArguments()
        val id = args.getString("itemId").orEmpty()
        assumeTrue(id.isNotEmpty())
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        val prefs = context.getSharedPreferences("epub_reader", Context.MODE_PRIVATE)
        val original = prefs.all.toMap()
        var revision = ""
        fun field(name: String) = BookReaderActivity::class.java.getDeclaredField(name).apply { isAccessible = true }
        val pagesField = field("pageView")
        val loading = field("loadingPage")
        val showControls = BookReaderActivity::class.java.getDeclaredMethod(
            "setControlsVisible", Boolean::class.javaPrimitiveType,
        ).apply { isAccessible = true }
        val controlTurn = BookReaderActivity::class.java.getDeclaredMethod(
            "turnPageFromControls", Boolean::class.javaPrimitiveType,
        ).apply { isAccessible = true }
        try {
            ActivityScenario.launch<BookReaderActivity>(Intent(context, BookReaderActivity::class.java).putExtra("itemId", id)).use { scenario ->
                fun waitLoaded() {
                    var ready = false
                    val deadline = SystemClock.uptimeMillis() + 20000
                    while (!ready && SystemClock.uptimeMillis() < deadline) {
                        scenario.onActivity {
                            ready = pagesField.get(it) != null && !loading.getBoolean(it) &&
                                !(pagesField.get(it) as BookPageView).turning
                        }
                        SystemClock.sleep(100)
                    }
                    assertTrue("Vertical chapter must settle", ready)
                }
                waitLoaded()
                var start = 0
                scenario.onActivity {
                    revision = field("revision").get(it) as String
                    val pages = pagesField.get(it) as BookPageView
                    assertTrue("Selected real book must use vertical layout", pages.readerLayout.vertical)
                    assertTrue("Selected chapter needs at least three pages", pages.page.lastPage >= 2)
                    pages.page.openPage(0)
                    start = pages.page.pageIndex
                    pages.animateTurns = true
                    val downAt = SystemClock.uptimeMillis()
                    fun send(action: Int, ratio: Float, elapsed: Long) {
                        val event = MotionEvent.obtain(
                            downAt, downAt + elapsed, action,
                            pages.width * ratio, pages.height * .5f, 0,
                        )
                        pages.dispatchTouchEvent(event)
                        event.recycle()
                    }
                    send(MotionEvent.ACTION_DOWN, .14f, 0)
                    send(MotionEvent.ACTION_MOVE, .50f, 80)
                    send(MotionEvent.ACTION_UP, .86f, 160)
                }
                SystemClock.sleep(900)
                waitLoaded()
                val offsets = java.util.concurrent.atomic.AtomicReference<String>()
                val measured = java.util.concurrent.CountDownLatch(1)
                scenario.onActivity {
                    val pages = pagesField.get(it) as BookPageView
                    assertEquals(start + 1, pages.page.pageIndex)
                    pages.page.evaluateJavascript(
                        "(function(){ const g = window.__csVerticalGrid || {}; return [window.scrollX, g.start || 0, g.stride || 0].join('|'); })()",
                    ) { result -> offsets.set(result.trim('"')); measured.countDown() }
                }
                assertTrue(measured.await(5, java.util.concurrent.TimeUnit.SECONDS))
                val (scrollX, gridStart, stride) = offsets.get().split('|').map { it.toFloat() }
                assertTrue("Chromium must publish the vertical line grid", stride > 0f)
                assertEquals("Page 2 must sit one grid stride past the reading start", gridStart - stride, scrollX, 0.5f)
                scenario.onActivity { (pagesField.get(it) as BookPageView).page.openPage(start) }
                SystemClock.sleep(300)

                scenario.onActivity {
                    showControls.invoke(it, true)
                    controlTurn.invoke(it, true)
                }
                SystemClock.sleep(900)
                waitLoaded()
                scenario.onActivity {
                    val pages = pagesField.get(it) as BookPageView
                    assertEquals("Next control must advance", start + 1, pages.page.pageIndex)
                    showControls.invoke(it, true)
                    controlTurn.invoke(it, false)
                }
                SystemClock.sleep(900)
                waitLoaded()
                scenario.onActivity {
                    assertEquals("Previous control must return", start, (pagesField.get(it) as BookPageView).page.pageIndex)
                }
            }
        } finally {
            if (revision.isNotEmpty()) {
                val edit = prefs.edit()
                for (suffix in listOf("chapter", "pageFraction")) {
                    val key = "$revision.$suffix"
                    when (val value = original[key]) {
                        is Int -> edit.putInt(key, value)
                        is Float -> edit.putFloat(key, value)
                        null -> edit.remove(key)
                    }
                }
                check(edit.commit())
            }
        }
    }

    @Test fun everyPageAdvancesBeyondVisualViewportAndBack() {
        val args = InstrumentationRegistry.getArguments()
        val id = args.getString("itemId").orEmpty()
        assumeTrue(id.isNotEmpty())
        val chapterIndex = args.getString("chapterIndex")?.toInt() ?: 0
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        val prefs = context.getSharedPreferences("epub_reader", Context.MODE_PRIVATE)
        val original = prefs.all.toMap()
        var revision = ""
        fun field(name: String) = BookReaderActivity::class.java.getDeclaredField(name).apply { isAccessible = true }
        val pagesField = field("pageView")
        val loading = field("loadingPage")
        val turn = BookReaderActivity::class.java.getDeclaredMethod("turnPage", Boolean::class.javaPrimitiveType).apply { isAccessible = true }
        val goTo = BookReaderActivity::class.java.getDeclaredMethod("goTo", Int::class.javaPrimitiveType,
            Boolean::class.javaPrimitiveType, Boolean::class.javaPrimitiveType).apply { isAccessible = true }
        try {
            ActivityScenario.launch<BookReaderActivity>(Intent(context, BookReaderActivity::class.java).putExtra("itemId", id)).use { scenario ->
                fun waitLoaded() {
                    var ready = false
                    val deadline = SystemClock.uptimeMillis() + 20000
                    while (!ready && SystemClock.uptimeMillis() < deadline) {
                        scenario.onActivity { ready = pagesField.get(it) != null && !loading.getBoolean(it) }
                        SystemClock.sleep(100)
                    }
                    assertTrue("Chapter must finish pagination", ready)
                }
                waitLoaded()
                scenario.onActivity { revision = field("revision").get(it) as String; goTo.invoke(it, chapterIndex, false, false) }
                waitLoaded()
                for (animated in listOf(true, false)) {
                    var last = 0
                    scenario.onActivity {
                        val pages = pagesField.get(it) as BookPageView
                        pages.animateTurns = animated
                        pages.page.openPage(0)
                        last = pages.page.lastPage
                        assertTrue("Review chapter needs at least six pages", last >= 5)
                    }
                    SystemClock.sleep(500)
                    // Include the last column: a four-viewport clamp must not trap any page.
                    for (forward in listOf(true, false)) {
                        val targets = if (forward) (1..last).toList() else (last - 1 downTo 0).toList()
                        for (target in targets) {
                            scenario.onActivity { turn.invoke(it, forward) }
                            SystemClock.sleep(650)
                            instrumentation.waitForIdleSync()
                            scenario.onActivity {
                                val pages = pagesField.get(it) as BookPageView
                                assertFalse("Page animation must finish", pages.turning)
                                assertEquals("Settled page, animation=$animated forward=$forward", target, pages.page.pageIndex)
                                assertEquals("Chapter length must stay stable", last, pages.page.lastPage)
                                assertEquals(0, pages.page.scrollY)
                                assertEquals(target * pages.page.width, pages.page.scrollX)
                            }
                        }
                    }
                }
            }
        } finally {
            if (revision.isNotEmpty()) {
                val edit = prefs.edit()
                for (suffix in listOf("chapter", "pageFraction")) {
                    val key = "$revision.$suffix"
                    when (val value = original[key]) {
                        is Int -> edit.putInt(key, value)
                        is Float -> edit.putFloat(key, value)
                        null -> edit.remove(key)
                    }
                }
                check(edit.commit())
            }
        }
    }
}
