package com.sblock.cloudshelf.feature.comics.reader

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.pdf.PdfDocument as PlatformPdfDocument
import android.net.Uri
import android.os.SystemClock
import android.view.MotionEvent
import android.view.accessibility.AccessibilityNodeInfo
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.ComicReaderActivity
import com.sblock.cloudshelf.data.local.LibraryEntity
import com.sblock.cloudshelf.data.local.MediaFileEntity
import com.sblock.cloudshelf.data.local.MediaItemEntity
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/**
 * Screenshots of the page reader for review by eye: a PDF and a comic at rest, mid-way through a held
 * curl, zoomed and panned, and with the Display panel open on the Pages setting. Real touches go through
 * the window, so this also checks the gestures end to end. Skipped unless run with `pageReview=true`;
 * `reviewName` prefixes the files, which the shell writes to `/data/local/tmp/page-review/`.
 */
@RunWith(AndroidJUnit4::class)
class PageReaderReviewTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = ApplicationProvider.getApplicationContext<Context>()
    private val app = context.applicationContext as CloudShelfApplication
    private val prefix = InstrumentationRegistry.getArguments().getString("reviewName") ?: "review"

    @Test fun pdfAndComicReview() = runBlocking {
        assumeTrue(InstrumentationRegistry.getArguments().getString("pageReview") == "true")
        val settings = app.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE)
        settings.edit().putString("reader_default_mode", ReaderMode.PAGE.name).remove("reader_pages")
            .putString("reader_default_mode_book", ReaderMode.PAGE.name).remove("reader_pages_book").commit()
        review("pdf", pdfItem())
        review("comic", comicItem())
        Unit
    }

    @Test fun zoomedDragPansWithRealTouches() = runBlocking {
        app.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE).edit()
            .putString("reader_default_mode", ReaderMode.PAGE.name).remove("reader_pages").commit()
        ActivityScenario.launch<ComicReaderActivity>(comicItem()).use { scenario ->
            awaitSettled(scenario)
            scenario.onActivity { it.setNativeReaderZoomForTest(2.5f) }
            awaitSettled(scenario)
            val (width, height) = screen(scenario)
            val downAt = SystemClock.uptimeMillis()
            touch(downAt, MotionEvent.ACTION_DOWN, width * .7f, height * .5f)
            for (step in 1..10) {
                SystemClock.sleep(16)
                touch(downAt, MotionEvent.ACTION_MOVE, width * (.7f - step * .03f), height * .5f)
            }
            touch(downAt, MotionEvent.ACTION_UP, width * .4f, height * .5f)
            SystemClock.sleep(500)
            scenario.onActivity {
                val state = it.nativeReaderStateForTest() as NativeReaderUiState.Page
                assertNotEquals("a zoomed drag pans the page", 0f, state.zoom.panXFraction)
                assertTrue("a zoomed drag does not turn", state.pageIndex == 0)
            }
        }
        Unit
    }

    private fun review(kind: String, intent: Intent) {
        ActivityScenario.launch<ComicReaderActivity>(intent).use { scenario ->
            awaitSettled(scenario)
            shot("$kind-rest")
            // The page number, small at the foot of the page, and without it.
            scenario.onActivity { it.setNativeReaderPageNumberForTest(false) }
            SystemClock.sleep(500)
            shot("$kind-number-off")
            scenario.onActivity { it.setNativeReaderPageNumberForTest(true) }
            SystemClock.sleep(500)
            // A held drag from the right edge toward the middle: the curl follows the finger.
            val (width, height) = screen(scenario)
            val downAt = SystemClock.uptimeMillis()
            touch(downAt, MotionEvent.ACTION_DOWN, width * .9f, height * .55f)
            for (step in 1..12) {
                SystemClock.sleep(16)
                touch(downAt, MotionEvent.ACTION_MOVE, width * (.9f - step * .035f), height * (.55f - step * .004f))
            }
            SystemClock.sleep(500)
            shot("$kind-held-curl")
            touch(downAt, MotionEvent.ACTION_UP, width * .48f, height * .5f)
            SystemClock.sleep(700)
            awaitSettled(scenario)
            shot("$kind-after-turn")
            // A comic's dark page lends its edge to the surround.
            if (kind == "comic") {
                scenario.onActivity { it.moveNativeReaderForTest(1) }
                awaitSettled(scenario)
                SystemClock.sleep(500)
                shot("$kind-dark-page")
            }
            // Zoomed in, a drag pans instead of turning.
            var page = 0
            scenario.onActivity {
                page = (it.nativeReaderStateForTest() as NativeReaderUiState.Page).pageIndex
                it.setNativeReaderZoomForTest(2.5f)
            }
            awaitSettled(scenario)
            val panAt = SystemClock.uptimeMillis()
            touch(panAt, MotionEvent.ACTION_DOWN, width * .7f, height * .5f)
            for (step in 1..10) {
                SystemClock.sleep(16)
                touch(panAt, MotionEvent.ACTION_MOVE, width * (.7f - step * .03f), height * .5f)
            }
            touch(panAt, MotionEvent.ACTION_UP, width * .4f, height * .5f)
            SystemClock.sleep(500)
            scenario.onActivity {
                val state = it.nativeReaderStateForTest() as NativeReaderUiState.Page
                assertNotEquals("a zoomed drag pans the page", 0f, state.zoom.panXFraction)
                assertTrue("a zoomed drag does not turn", state.pageIndex == page)
            }
            shot("$kind-zoomed-pan")
            scenario.onActivity { it.setNativeReaderZoomForTest(1f) }
            awaitSettled(scenario)
            // The Display panel, with the Pages setting where two pages fit.
            scenario.onActivity { it.toggleNativeReaderChromeForTest() }
            SystemClock.sleep(600)
            click("Display")
            SystemClock.sleep(800)
            shot("$kind-display")
            if (click("Pages Two")) {
                SystemClock.sleep(1_200)
                shot("$kind-display-two")
                click("Display")
                SystemClock.sleep(400)
                scenario.onActivity { it.toggleNativeReaderChromeForTest() }
                SystemClock.sleep(800)
                shot("$kind-two-pages")
                scenario.onActivity { it.setNativeReaderPagesForTest(PageSpread.AUTO) }
                SystemClock.sleep(500)
            }
        }
    }

    private fun screen(scenario: ActivityScenario<ComicReaderActivity>): Pair<Float, Float> {
        var size = 0f to 0f
        scenario.onActivity { size = it.window.decorView.width.toFloat() to it.window.decorView.height.toFloat() }
        return size
    }

    private fun touch(downAt: Long, action: Int, x: Float, y: Float) {
        val event = MotionEvent.obtain(downAt, SystemClock.uptimeMillis(), action, x, y, 0)
        event.source = android.view.InputDevice.SOURCE_TOUCHSCREEN
        try { instrumentation.sendPointerSync(event) } finally { event.recycle() }
    }

    private fun click(description: String): Boolean {
        val root = instrumentation.uiAutomation.rootInActiveWindow ?: return false
        fun find(node: AccessibilityNodeInfo?): AccessibilityNodeInfo? {
            node ?: return null
            if (node.contentDescription?.toString() == description || node.text?.toString() == description) {
                var target: AccessibilityNodeInfo? = node
                while (target != null && !target.isClickable) target = target.parent
                return target ?: node
            }
            for (index in 0 until node.childCount) find(node.getChild(index))?.let { return it }
            return null
        }
        return find(root)?.performAction(AccessibilityNodeInfo.ACTION_CLICK) == true
    }

    private fun shot(name: String) {
        // The shell writes it, so it outlives the test app, which is uninstalled after the run.
        instrumentation.uiAutomation.executeShellCommand("screencap -p /data/local/tmp/page-review/$prefix-$name.png").close()
        SystemClock.sleep(300)
    }

    private fun awaitSettled(scenario: ActivityScenario<ComicReaderActivity>) {
        repeat(200) {
            var ready = false
            scenario.onActivity { ready = (it.nativeReaderStateForTest() as? NativeReaderUiState.Page)?.isRendering == false }
            if (ready) { SystemClock.sleep(400); return }
            SystemClock.sleep(50)
        }
        throw AssertionError("reader did not settle")
    }

    /** A small book PDF: a title, lines of text and a figure on each page, so the curl has something to show. */
    private suspend fun pdfItem(): Intent {
        val itemId = "review-pdf-" + System.nanoTime()
        val file = context.filesDir.resolve("comics/$itemId.pdf").also { it.parentFile?.mkdirs() }
        val document = PlatformPdfDocument()
        val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        try {
            repeat(6) { index ->
                val page = document.startPage(PlatformPdfDocument.PageInfo.Builder(306, 396, index + 1).create())
                val canvas = page.canvas
                paint.color = Color.BLACK
                paint.textSize = 22f
                canvas.drawText("Chapter ${index + 1}", 30f, 60f, paint)
                paint.textSize = 9f
                for (line in 0 until 22) canvas.drawText("Line ${line + 1} of page ${index + 1}, set as running text in a book.", 30f, 90f + line * 12f, paint)
                paint.color = Color.rgb(60 + index * 30, 110, 180)
                canvas.drawRect(60f, 300f, 246f, 370f, paint)
                document.finishPage(page)
            }
            FileOutputStream(file).use(document::writeTo)
        } finally { document.close() }
        return register(itemId, "book", "Review Book", file, "application/pdf", "CACHED")
    }

    /** A comic of numbered portrait pages, the third drawn on black. */
    private suspend fun comicItem(): Intent {
        val itemId = "review-comic-" + System.nanoTime()
        val archive = context.cacheDir.resolve("$itemId.cbz")
        val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        ZipOutputStream(FileOutputStream(archive)).use { zip ->
            repeat(6) { index ->
                val bitmap = Bitmap.createBitmap(600, 900, Bitmap.Config.ARGB_8888)
                val canvas = Canvas(bitmap)
                val dark = index == 2
                canvas.drawColor(if (dark) Color.rgb(12, 14, 20) else Color.rgb(250, 246, 236))
                paint.color = Color.rgb(200, 60 + index * 25, 60)
                canvas.drawRect(40f, 40f, 560f, 420f, paint)
                paint.color = Color.rgb(60, 120, 200 - index * 20)
                canvas.drawRect(40f, 460f, 290f, 860f, paint)
                canvas.drawRect(310f, 460f, 560f, 860f, paint)
                paint.color = if (dark) Color.WHITE else Color.BLACK
                paint.textSize = 120f
                canvas.drawText("${index + 1}", 260f, 280f, paint)
                val bytes = ByteArrayOutputStream().use { output ->
                    try { bitmap.compress(Bitmap.CompressFormat.PNG, 100, output) } finally { bitmap.recycle() }
                    output.toByteArray()
                }
                zip.putNextEntry(ZipEntry("page-$index.png")); zip.write(bytes); zip.closeEntry()
            }
        }
        return register(itemId, "comic", "Review Comic", archive, "application/vnd.comicbook+zip", "REMOTE")
    }

    private suspend fun register(itemId: String, type: String, title: String, file: File, mediaType: String, state: String): Intent {
        val sha = MessageDigest.getInstance("SHA-256").digest(file.readBytes()).joinToString("") { "%02x".format(it.toInt() and 0xff) }
        val library = "review-$type-library"
        app.database.catalogDao().apply {
            putLibraries(listOf(LibraryEntity(library, "Review", type)))
            putItems(listOf(MediaItemEntity(itemId, library, type, title, title, null, null, null, null, state, if (state == "CACHED") 1f else 0f)))
            putFiles(listOf(MediaFileEntity("file-$itemId", itemId, "primary", 0, file.name, file.name, mediaType, file.length(), sha, "http://127.0.0.1/unreachable", Uri.fromFile(file).toString())))
        }
        return Intent(context, ComicReaderActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            putExtra(ComicReaderActivity.EXTRA_ITEM_ID, itemId)
        }
    }
}
