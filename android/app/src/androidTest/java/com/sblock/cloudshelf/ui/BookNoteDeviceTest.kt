package com.sblock.cloudshelf.ui

import android.content.Intent
import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import org.junit.Rule
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.sblock.cloudshelf.BookNoteActivity
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Opt-in on an explicitly created review snapshot; removes only its own test stroke. */
@RunWith(AndroidJUnit4::class)
class BookNoteDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()
    @Test fun penAndSingleFingerFallbackSaveReopenAndUndoWithoutChangingExistingNotes() {
        val key = InstrumentationRegistry.getArguments().getString("noteId").orEmpty()
        assumeTrue(key.matches(Regex("[a-f0-9]{64}")))
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val file = File(context.filesDir, "book-notes/$key/note.json")
        assumeTrue(file.isFile)
        val before = JSONObject(file.readText()).getJSONArray("strokes").toString()
        val count = JSONObject(file.readText()).getJSONArray("strokes").length()
        val intent = Intent(context, BookNoteActivity::class.java).putExtra("noteId", key)
        fun awaitStrokes(expected: Int) {
            val deadline = SystemClock.uptimeMillis() + 5000
            while (SystemClock.uptimeMillis() < deadline) {
                if (runCatching { JSONObject(file.readText()).getJSONArray("strokes").length() == expected }.getOrDefault(false)) return
                SystemClock.sleep(10)
            }
            assertEquals(expected, JSONObject(file.readText()).getJSONArray("strokes").length())
        }
        val bounds = android.graphics.Rect()
        fun find(view: View, predicate: (View) -> Boolean): View? {
            if (predicate(view)) return view
            if (view is ViewGroup) for (i in 0 until view.childCount) find(view.getChildAt(i), predicate)?.let { return it }
            return null
        }
        fun stroke(view: View, tool: Int) {
            val now = SystemClock.uptimeMillis()
            val property = MotionEvent.PointerProperties().apply { id = 0; toolType = tool }
            for ((i,action) in listOf(MotionEvent.ACTION_DOWN, MotionEvent.ACTION_MOVE, MotionEvent.ACTION_UP).withIndex()) {
                val point = MotionEvent.PointerCoords().apply {
                    x = view.width * (.35f + i * .1f); y = view.height * .4f; pressure = 1f; size = 1f
                }
                val event = MotionEvent.obtain(now, now + i * 20, action, 1, arrayOf(property), arrayOf(point),
                    0, 0, 1f, 1f, 0, 0, if (tool == MotionEvent.TOOL_TYPE_STYLUS) InputDevice.SOURCE_STYLUS else InputDevice.SOURCE_TOUCHSCREEN, 0)
                view.dispatchTouchEvent(event); event.recycle()
            }
        }
        ActivityScenario.launch<BookNoteActivity>(intent).use { scenario ->
            scenario.onActivity { activity ->
                val page = checkNotNull(find(activity.window.decorView) { it.javaClass.simpleName == "InkPage" })
                page.getGlobalVisibleRect(bounds)
                stroke(page, MotionEvent.TOOL_TYPE_FINGER)
                awaitStrokes(count + 1)
                stroke(page, MotionEvent.TOOL_TYPE_STYLUS)
                awaitStrokes(count + 2)
            }
            InstrumentationRegistry.getInstrumentation().waitForIdleSync()
            scenario.onActivity { activity ->
                val page = checkNotNull(find(activity.window.decorView) { it.javaClass.simpleName == "InkPage" })
                val after = android.graphics.Rect().also { page.getGlobalVisibleRect(it) }
                assertEquals("Hiding pen tool overlays must not move or shrink the snapshot", bounds, after)
            }
        }
        ActivityScenario.launch<BookNoteActivity>(intent).use { scenario ->
            assertEquals(count + 2, JSONObject(file.readText()).getJSONArray("strokes").length())
            // Undo sits in the strip above the bar, which shows when a note opens.
            compose.onNodeWithText("Undo").performClick()
            awaitStrokes(count + 1)
            compose.onNodeWithText("Undo").performClick()
            awaitStrokes(count)
            assertEquals(before, JSONObject(file.readText()).getJSONArray("strokes").toString())
        }
    }
}
