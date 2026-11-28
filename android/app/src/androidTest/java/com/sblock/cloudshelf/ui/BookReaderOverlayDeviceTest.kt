package com.sblock.cloudshelf.ui

import android.content.Intent
import android.os.SystemClock
import android.webkit.WebView
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.sblock.cloudshelf.BookReaderActivity
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

/** Opt-in with -e itemId ID for an already downloaded review book. Does not turn pages. */
@RunWith(AndroidJUnit4::class)
class BookReaderOverlayDeviceTest {
    @Test fun controlsDoNotChangePageGeometryOrScrollPosition() {
        val id = InstrumentationRegistry.getArguments().getString("itemId").orEmpty()
        assumeTrue(id.isNotEmpty())
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val webField = BookReaderActivity::class.java.getDeclaredField("webView").apply { isAccessible = true }
        val loadingField = BookReaderActivity::class.java.getDeclaredField("loadingPage").apply { isAccessible = true }
        val controls = BookReaderActivity::class.java.getDeclaredMethod("setControlsVisible", Boolean::class.javaPrimitiveType).apply { isAccessible = true }
        fun geometry(view: WebView): List<Int> {
            val origin = IntArray(2).also { view.getLocationOnScreen(it) }
            return listOf(origin[0], origin[1], view.width, view.height, view.scrollX, view.scrollY, view.settings.textZoom)
        }
        ActivityScenario.launch<BookReaderActivity>(Intent(instrumentation.targetContext, BookReaderActivity::class.java).putExtra("itemId", id)).use { scenario ->
            var loaded = false
            val deadline = SystemClock.uptimeMillis() + 15000
            while (!loaded && SystemClock.uptimeMillis() < deadline) {
                scenario.onActivity { loaded = webField.get(it) != null && !loadingField.getBoolean(it) }
                SystemClock.sleep(100)
            }
            assertTrue("Review book must be available offline and finish pagination", loaded)
            var before = emptyList<Int>()
            scenario.onActivity { before = geometry(webField.get(it) as WebView) }
            for (visible in listOf(true, false, true, false)) {
                scenario.onActivity { controls.invoke(it, visible) }
                SystemClock.sleep(600)
                instrumentation.waitForIdleSync()
                scenario.onActivity { assertEquals("Controls must overlay, never reflow", before, geometry(webField.get(it) as WebView)) }
            }
        }
    }
}
