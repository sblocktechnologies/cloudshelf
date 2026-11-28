package com.sblock.cloudshelf.ui

import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Rect
import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.lifecycle.Lifecycle
import androidx.test.core.app.ActivityScenario
import androidx.test.espresso.Espresso
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.sblock.cloudshelf.BookNoteActivity
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.security.MessageDigest
import java.util.UUID

/**
 * Page notes under the one bar, on two saved pages this test makes itself and removes afterwards. Touches
 * go in through the window, as a finger or pen would, so they cross the Compose layer over the page.
 */
@RunWith(AndroidJUnit4::class)
class BookNoteBarDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private val book = "note-bar-test-${UUID.randomUUID()}"
    private val folders = mutableListOf<File>()

    @Before fun makeNotes() {
        repeat(2) { page ->
            val key = MessageDigest.getInstance("SHA-256").digest("$book|$page".toByteArray()).joinToString("") { "%02x".format(it) }
            val folder = File(context.filesDir, "book-notes/$key").apply { mkdirs() }
            folders += folder
            val bitmap = Bitmap.createBitmap(600, 800, Bitmap.Config.ARGB_8888).apply { eraseColor(android.graphics.Color.WHITE) }
            File(folder, "page.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
            File(folder, "note.json").writeText(
                JSONObject().put("schemaVersion", 2).put("bookId", book).put("title", "Bar test").put("chapter", 0).put("page", page)
                    .put("label", "Page ${page + 1}").put("theme", "eink").put("layout", "fixed-page")
                    .put("strokes", JSONArray()).toString(),
            )
        }
    }

    @After fun removeNotes() { folders.forEach { it.deleteRecursively() } }

    private fun strokes(): Int = runCatching { JSONObject(File(folders[0], "note.json").readText()).getJSONArray("strokes").length() }.getOrDefault(-1)

    private fun awaitStrokes(expected: Int) {
        val deadline = SystemClock.uptimeMillis() + 5000
        while (SystemClock.uptimeMillis() < deadline && strokes() != expected) SystemClock.sleep(20)
        assertEquals(expected, strokes())
    }

    private fun find(view: View, predicate: (View) -> Boolean): View? {
        if (predicate(view)) return view
        if (view is ViewGroup) for (i in 0 until view.childCount) find(view.getChildAt(i), predicate)?.let { return it }
        return null
    }

    /** A short horizontal line at [fraction] down the page, injected through the window as [tool]. */
    private fun stroke(scenario: ActivityScenario<BookNoteActivity>, fraction: Float, tool: Int) {
        val bounds = pageBounds(scenario)
        val y = bounds.top + bounds.height() * fraction
        val start = SystemClock.uptimeMillis()
        val property = MotionEvent.PointerProperties().apply { id = 0; toolType = tool }
        val source = if (tool == MotionEvent.TOOL_TYPE_STYLUS) InputDevice.SOURCE_STYLUS else InputDevice.SOURCE_TOUCHSCREEN
        val steps = 6
        for (i in 0..steps + 1) {
            val action = when (i) { 0 -> MotionEvent.ACTION_DOWN; steps + 1 -> MotionEvent.ACTION_UP; else -> MotionEvent.ACTION_MOVE }
            val x = bounds.left + bounds.width() * (.3f + .4f * minOf(i, steps) / steps)
            val point = MotionEvent.PointerCoords().apply { this.x = x; this.y = y; pressure = 1f; size = 1f }
            val event = MotionEvent.obtain(start, start + i * 16L, action, 1, arrayOf(property), arrayOf(point), 0, 0, 1f, 1f, 0, 0, source, 0)
            instrumentation.sendPointerSync(event)
            event.recycle()
        }
        instrumentation.waitForIdleSync()
    }

    private fun pageBounds(scenario: ActivityScenario<BookNoteActivity>): Rect {
        val rect = Rect()
        scenario.onActivity { activity ->
            checkNotNull(find(activity.window.decorView) { it.javaClass.simpleName == "InkPage" }).getGlobalVisibleRect(rect)
        }
        return rect
    }

    @Test fun barToolsDrawingAndBackOrder() {
        val intent = Intent(context, BookNoteActivity::class.java).putExtra("noteId", folders[0].name)
        ActivityScenario.launch<BookNoteActivity>(intent).use { scenario ->
            // The bar shows when the note opens.
            compose.onNodeWithContentDescription("Shelf").assertExists()
            val page = pageBounds(scenario)

            // A finger stroke draws through the bar's layer and puts the bar away.
            stroke(scenario, .3f, MotionEvent.TOOL_TYPE_FINGER)
            awaitStrokes(1)
            compose.onNodeWithContentDescription("Shelf").assertDoesNotExist()
            assertEquals("Hiding the bar must not move or resize the page", page, pageBounds(scenario))

            // The band at the foot brings it back without drawing.
            compose.onNodeWithContentDescription("Page 1. Show the bar").performClick()
            compose.onNodeWithContentDescription("Shelf").assertExists()
            assertEquals(1, strokes())

            // A pen stroke draws too, and puts the bar away again.
            stroke(scenario, .6f, MotionEvent.TOOL_TYPE_STYLUS)
            awaitStrokes(2)
            compose.onNodeWithContentDescription("Shelf").assertDoesNotExist()

            // With a panel open, a touch on the page only closes the panel: it never draws.
            compose.onNodeWithContentDescription("Page 1. Show the bar").performClick()
            compose.onNodeWithContentDescription("Pen").performClick()
            compose.onNodeWithContentDescription("Pen panel").assertExists()
            stroke(scenario, .15f, MotionEvent.TOOL_TYPE_FINGER)
            compose.onNodeWithContentDescription("Pen panel").assertDoesNotExist()
            compose.onNodeWithContentDescription("Shelf").assertExists()
            assertEquals(2, strokes())

            // The eraser, chosen in the Pen panel, removes the first line.
            compose.onNodeWithContentDescription("Pen").performClick()
            compose.onNodeWithText("Eraser").performClick()
            Espresso.pressBack()
            compose.onNodeWithContentDescription("Pen panel").assertDoesNotExist()
            stroke(scenario, .3f, MotionEvent.TOOL_TYPE_FINGER)
            awaitStrokes(1)
            compose.onNodeWithContentDescription("Page 1. Show the bar").performClick()
            compose.onNodeWithContentDescription("Pen").performClick()
            compose.onNode(androidx.compose.ui.test.hasText("Pen") and !androidx.compose.ui.test.hasContentDescription("Pen") and androidx.compose.ui.test.hasClickAction()).performClick()
            Espresso.pressBack()

            // Undo in the strip above the bar.
            compose.onNodeWithText("Undo").performClick()
            awaitStrokes(0)

            // Pages lists this book's saved pages; More holds export and the way back.
            compose.onNodeWithContentDescription("Saved pages").performClick()
            compose.waitUntil(5_000) { compose.onAllNodesWithTextExists("Page 2") }
            Espresso.pressBack()
            compose.onNodeWithContentDescription("More").performClick()
            compose.onNodeWithText("Export as PDF").assertExists()
            compose.onNodeWithText("Return to the book").assertExists()

            // Back: the panel, then the bar, then the note.
            Espresso.pressBack()
            compose.onNodeWithContentDescription("More panel").assertDoesNotExist()
            compose.onNodeWithContentDescription("Shelf").assertExists()
            Espresso.pressBack()
            compose.onNodeWithContentDescription("Shelf").assertDoesNotExist()
            Espresso.pressBackUnconditionally()
            val deadline = SystemClock.uptimeMillis() + 5000
            while (SystemClock.uptimeMillis() < deadline && scenario.state != Lifecycle.State.DESTROYED) SystemClock.sleep(20)
            assertEquals(Lifecycle.State.DESTROYED, scenario.state)
        }
    }

    private fun androidx.compose.ui.test.junit4.ComposeTestRule.onAllNodesWithTextExists(text: String): Boolean =
        onAllNodes(androidx.compose.ui.test.hasText(text)).fetchSemanticsNodes().isNotEmpty()
}
