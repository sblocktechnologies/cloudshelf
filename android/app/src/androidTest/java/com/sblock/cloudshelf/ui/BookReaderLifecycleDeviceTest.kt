package com.sblock.cloudshelf.ui

import android.content.Context
import android.content.Intent
import android.content.pm.ActivityInfo
import android.view.MotionEvent
import android.view.ViewGroup
import android.os.SystemClock
import androidx.lifecycle.Lifecycle
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.room.withTransaction
import com.sblock.cloudshelf.BookReaderActivity
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.DisplayRotationPreference
import com.sblock.cloudshelf.DisplayRotationPreferences
import com.sblock.cloudshelf.data.local.LibraryEntity
import com.sblock.cloudshelf.data.local.MediaItemEntity
import com.sblock.cloudshelf.data.local.MediaFileEntity
import com.sblock.cloudshelf.feature.books.BookPageView
import com.sblock.cloudshelf.feature.books.PageProgression
import com.sblock.cloudshelf.feature.books.ReaderFont
import com.sblock.cloudshelf.feature.books.ReaderLayoutPreferences
import com.sblock.cloudshelf.feature.books.ReaderLayoutSelection
import com.sblock.cloudshelf.feature.books.ReaderPreferences
import com.sblock.cloudshelf.feature.books.ReaderSettings
import com.sblock.cloudshelf.ui.theme.AppTheme
import com.sblock.cloudshelf.ui.theme.AppThemeSetting
import com.sblock.cloudshelf.ui.theme.AppThemeStore
import com.sblock.cloudshelf.feature.books.sha256
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlin.math.abs

/** Opt-in with -e readerFixture true. Isolated generated offline EPUB, never a user's book.
 * Exercises real reader lifecycle without changing device rotation, networking or app settings.
 * Deletes only this invocation's unique catalog/file/bookmark fixtures in finally.
 */
@RunWith(AndroidJUnit4::class)
class BookReaderLifecycleDeviceTest {
    private val instrumentation get() = InstrumentationRegistry.getInstrumentation()
    private val context get() = instrumentation.targetContext
    private fun field(name: String) = BookReaderActivity::class.java.getDeclaredField(name).apply { isAccessible = true }
    /** Reads a plain field or a Compose-delegated state property. */
    private fun readState(a: BookReaderActivity, name: String): Any? {
        val plain = runCatching { field(name).get(a) }.getOrNull()
        if (plain != null && plain !is androidx.compose.runtime.State<*>) return plain
        val delegate = runCatching { field("$name\$delegate").get(a) }.getOrNull() ?: plain
        return (delegate as? androidx.compose.runtime.State<*>)?.value ?: delegate
    }
    private fun pages(a: BookReaderActivity) = field("pageView").get(a) as BookPageView
    private fun chapter(a: BookReaderActivity) = BookReaderActivity::class.java.getDeclaredMethod("getChapter")
        .apply { isAccessible = true }.invoke(a) as Int
    private fun invoke(a: BookReaderActivity, name: String, type: Class<*>, value: Any) =
        BookReaderActivity::class.java.getDeclaredMethod(name, type).apply { isAccessible = true }.invoke(a, value)
    private fun invoke(a: BookReaderActivity, name: String) =
        BookReaderActivity::class.java.getDeclaredMethod(name).apply { isAccessible = true }.invoke(a)
    private fun goTo(a: BookReaderActivity, chapter: Int, end: Boolean = false) =
        BookReaderActivity::class.java.getDeclaredMethod("goTo", Int::class.javaPrimitiveType, Boolean::class.javaPrimitiveType,
            Boolean::class.javaPrimitiveType).apply { isAccessible = true }.invoke(a, chapter, end, false)
    private fun waitReady(scenario: ActivityScenario<BookReaderActivity>) {
        val deadline = SystemClock.uptimeMillis() + 20000
        var ready = false
        var state = ""
        while (!ready && SystemClock.uptimeMillis() < deadline) {
            scenario.onActivity {
                val view = field("pageView").get(it) as BookPageView?
                ready = view != null && !field("loadingPage").getBoolean(it) && !view.turning
                state = "pageView=${view != null} loading=${field("loadingPage").getBoolean(it)} turning=${view?.turning}" +
                    " documentReady=${field("documentReady").getBoolean(it)} page=${view?.page?.pageIndex}/${view?.page?.lastPage}" +
                    " size=${view?.page?.width}x${view?.page?.height}"
            }
            SystemClock.sleep(100)
        }
        if (!ready) {
            val samples = StringBuilder()
            repeat(8) {
                scenario.onActivity {
                    val view = pages(it).page
                    val range = android.webkit.WebView::class.java.getDeclaredMethod("computeHorizontalScrollRange")
                        .apply { isAccessible = true }.invoke(view) as Int
                    samples.append(" last=${view.lastPage}/range=$range/scrollX=${view.scrollX}")
                }
                SystemClock.sleep(50)
            }
            state += " | samples:$samples | " + runCatching { verticalDiagnostics(scenario) }.getOrElse { "diagnostics failed: $it" }
        }
        assertTrue("Reader must settle: $state", ready)
        SystemClock.sleep(350)
    }
    private fun waitRsvp(scenario: ActivityScenario<BookReaderActivity>) {
        val deadline = SystemClock.uptimeMillis() + 10000
        var ready = false
        while (!ready && SystemClock.uptimeMillis() < deadline) {
            scenario.onActivity {
                ready = readState(it, "rsvpToken") != null && !(readState(it, "rsvpLoading") as Boolean)
            }
            SystemClock.sleep(50)
        }
        assertTrue("Rapid reader must prepare a word", ready)
    }
    private fun assertFraction(s: ActivityScenario<BookReaderActivity>, expected: Float) {
        s.onActivity {
            val v = pages(it).page
            assertTrue("Fraction $expected must survive reflow, got ${v.pageFraction} (${v.pageIndex}/${v.lastPage})",
                abs(expected - v.pageFraction) <= .51f / v.lastPage.coerceAtLeast(1) + .005f)
            assertEquals(0, v.scrollY)
        }
    }
    /** The place the reader saves for the page shown: the count of characters before its first one (pageStart). */
    private fun firstWords(s: ActivityScenario<BookReaderActivity>): Int {
        var page = 0
        s.onActivity { page = pages(it).page.pageIndex }
        return js(s, "CloudShelfReader.pageStart($page)").toInt().also { assertTrue("The page must start with text", it >= 0) }
    }
    /**
     * A reflow keeps the place by its first words (9fe3718), not by a share of the page count: the
     * page shown must hold the character that started the saved page. On a new page count that is
     * not always the same share, so this replaces [assertFraction] wherever the layout changes.
     */
    private fun assertFirstWords(s: ActivityScenario<BookReaderActivity>, offset: Int) {
        var page = 0
        var last = 0
        s.onActivity { page = pages(it).page.pageIndex; last = pages(it).page.lastPage; assertEquals(0, pages(it).page.scrollY) }
        val holder = js(s, "CloudShelfReader.pageOfOffset($offset)").toInt()
        assertEquals("The first words (character $offset) must survive reflow on page $page/$last", holder, page)
    }
    /** Runs a window manager command as the shell, as `adb shell wm ...` would, and waits for it. */
    private fun wm(command: String) {
        instrumentation.uiAutomation.executeShellCommand("wm $command").use { java.io.FileInputStream(it.fileDescriptor).readBytes() }
    }

    /**
     * [wide] lays the screen out like the unfolded Fold (2176 x 1812 at the emulator's density) for the
     * whole test and puts the size back after. [illustrated] puts a picture at the head of chapter 0.
     */
    private fun withBook(
        vertical: Boolean = false,
        source: File? = null,
        wide: Boolean = false,
        illustrated: Boolean = false,
        test: (ActivityScenario<BookReaderActivity>) -> Unit,
    ) {
        assumeTrue(InstrumentationRegistry.getArguments().getString("readerFixture") == "true")
        val app = context.applicationContext as CloudShelfApplication
        val id = "reader-test-${UUID.randomUUID()}"
        val scratch = File(context.cacheDir, "$id.epub")
        val prefs = context.getSharedPreferences("epub_reader", Context.MODE_PRIVATE)
        val settingsPrefs = context.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE)
        val oldPages = settingsPrefs.getString(com.sblock.cloudshelf.feature.comics.reader.data.ReaderLayoutSettings(settingsPrefs).pagesKey(true), null)
        val originalSettings = ReaderPreferences.settingKeys.associateWith { prefs.all[it] }
        val oldHint = prefs.all["swipeHintShown"] as? Boolean
        val oldRtlHint = prefs.all["swipeHintShown.rtl"] as? Boolean
        var hash = ""
        var offline: File? = null
        try {
            if (source != null) source.copyTo(scratch) else ZipOutputStream(scratch.outputStream()).use { zip ->
                fun entry(path: String, bytes: ByteArray) { zip.putNextEntry(ZipEntry(path)); zip.write(bytes); zip.closeEntry() }
                fun entry(path: String, text: String) = entry(path, text.toByteArray())
                if (illustrated) entry("pic.png", java.io.ByteArrayOutputStream().also { out ->
                    val picture = android.graphics.Bitmap.createBitmap(480, 320, android.graphics.Bitmap.Config.ARGB_8888)
                    android.graphics.Canvas(picture).apply {
                        drawColor(android.graphics.Color.rgb(40, 110, 170))
                        drawCircle(240f, 160f, 110f, android.graphics.Paint().apply { color = android.graphics.Color.rgb(250, 200, 60) })
                    }
                    picture.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, out)
                }.toByteArray())
                entry("META-INF/container.xml", "<container><rootfiles><rootfile full-path='book.opf'/></rootfiles></container>")
                val metadata = if (vertical) "<metadata><dc:language>ja-JP</dc:language></metadata>" else ""
                val progression = if (vertical) " page-progression-direction='rtl'" else ""
                entry("book.opf", "<package xmlns='http://www.idpf.org/2007/opf' xmlns:dc='http://purl.org/dc/elements/1.1/'>$metadata<manifest>" +
                    (0..2).joinToString("") { "<item id='c$it' href='c$it.xhtml' media-type='application/xhtml+xml'/>" } +
                    (if (illustrated) "<item id='pic' href='pic.png' media-type='image/png'/>" else "") +
                    "</manifest><spine$progression>" + (0..2).joinToString("") { "<itemref idref='c$it'/>" } + "</spine></package>")
                for (c in 0..2) {
                    val text = if (vertical) "これは縦書きの読書位置を確かめるための文章です。順番どおりに読めることを確認します。"
                        else "Read each line in order and keep your place. "
                    val picture = if (illustrated && c == 0) "<p><img src='pic.png' alt='Fixture picture'/></p>" else ""
                    entry("c$c.xhtml", "<html><head><title>Fixture $id</title></head><body><h1>Chapter $c</h1>$picture" +
                        (0..39).joinToString("") { p -> "<p>CHAPTER-$c PARAGRAPH-$p. " + text.repeat(5) + "</p>" } + "</body></html>")
                }
            }
            hash = sha256(scratch)
            offline = File(context.filesDir, "epubs/$hash.epub").apply { parentFile!!.mkdirs(); check(!exists()); scratch.copyTo(this) }
            runBlocking { app.database.withTransaction {
                val dao = app.database.catalogDao()
                dao.putLibraries(listOf(LibraryEntity(id, "Reader test (temporary)", "book")))
                dao.putItems(listOf(MediaItemEntity(id, id, "book", id, id, null, null, null, null)))
                dao.putFiles(listOf(MediaFileEntity(id, id, "primary", 0, "fixture.epub", "fixture.epub", "application/epub+zip",
                    offline!!.length(), hash, "https://offline.invalid/fixture.epub")))
            } }
            val defaults = ReaderSettings(textZoom = 100).toPreferenceValues()
            val setup = prefs.edit().putBoolean("swipeHintShown", true).putBoolean("swipeHintShown.rtl", true)
            defaults.forEach { (key, value) -> when (value) {
                is String -> setup.putString(key, value)
                is Int -> setup.putInt(key, value)
                is Boolean -> setup.putBoolean(key, value)
            } }
            check(setup.commit())
            check(settingsPrefs.edit().remove(com.sblock.cloudshelf.feature.comics.reader.data.ReaderLayoutSettings(settingsPrefs).pagesKey(true)).commit())
            if (wide) { wm("size 2176x1812"); SystemClock.sleep(1500) }
            ActivityScenario.launch<BookReaderActivity>(Intent(context, BookReaderActivity::class.java).putExtra("itemId", id)).use {
                waitReady(it)
                it.onActivity { a ->
                    val settings = pages(a).page.settings
                    assertTrue(settings.javaScriptEnabled)
                    assertFalse(settings.allowFileAccess)
                    assertFalse(settings.allowContentAccess)
                    assertTrue(settings.blockNetworkLoads)
                }
                test(it)
            }
        } finally {
            if (wide) wm("size reset")
            val pagesKey = com.sblock.cloudshelf.feature.comics.reader.data.ReaderLayoutSettings(settingsPrefs).pagesKey(true)
            settingsPrefs.edit().apply { if (oldPages == null) remove(pagesKey) else putString(pagesKey, oldPages) }.commit()
            runBlocking { app.database.withTransaction {
                app.database.openHelper.writableDatabase.execSQL("DELETE FROM libraries WHERE id = ?", arrayOf(id))
            } }
            offline?.delete(); scratch.delete()
            val edit = prefs.edit().remove("$hash.chapter").remove("$hash.pageFraction").remove("$hash.position")
                .remove("$hash.rsvpChapter").remove("$hash.pageCounts").remove("$hash.rsvpPage").remove("$hash.rsvpWord")
                .remove(ReaderLayoutPreferences.key(id))
            originalSettings.forEach { (key, value) -> when (value) {
                is String -> edit.putString(key, value)
                is Int -> edit.putInt(key, value)
                is Boolean -> edit.putBoolean(key, value)
                else -> edit.remove(key)
            } }
            if (oldHint == null) edit.remove("swipeHintShown") else edit.putBoolean("swipeHintShown", oldHint)
            if (oldRtlHint == null) edit.remove("swipeHintShown.rtl") else edit.putBoolean("swipeHintShown.rtl", oldRtlHint)
            check(edit.commit())
        }
    }

    private fun assertPageNumberAtTheFoot(s: ActivityScenario<BookReaderActivity>, shot: String) {
        instrumentation.waitForIdleSync()
        SystemClock.sleep(500)
        val automation = instrumentation.getUiAutomation(android.app.UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES)
        automation.serviceInfo = automation.serviceInfo.apply {
            flags = flags or android.accessibilityservice.AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS
        }
        fun find(node: android.view.accessibility.AccessibilityNodeInfo?): android.view.accessibility.AccessibilityNodeInfo? {
            if (node == null) return null
            if (node.contentDescription?.startsWith("Page ") == true) return node
            for (i in 0 until node.childCount) find(node.getChild(i))?.let { return it }
            return null
        }
        // The accessibility tree fills in shortly after UiAutomation connects.
        var label: android.view.accessibility.AccessibilityNodeInfo? = null
        val deadline = SystemClock.uptimeMillis() + 10_000
        while (label == null && SystemClock.uptimeMillis() < deadline) {
            label = automation.windows.firstNotNullOfOrNull { find(it.root) } ?: find(automation.rootInActiveWindow)
            if (label == null) SystemClock.sleep(250)
        }
        assertNotNull("The page number must be on screen", label)
        val bounds = android.graphics.Rect().also { label!!.getBoundsInScreen(it) }
        var width = 0; var height = 0; var safeBottom = 0; var cutoutTop = 0
        s.onActivity { a ->
            val decor = a.window.decorView
            width = decor.width; height = decor.height
            val insets = androidx.core.view.WindowInsetsCompat.toWindowInsetsCompat(decor.rootWindowInsets, decor)
            val nav = insets.getInsetsIgnoringVisibility(androidx.core.view.WindowInsetsCompat.Type.navigationBars())
            val cutout = insets.getInsetsIgnoringVisibility(androidx.core.view.WindowInsetsCompat.Type.displayCutout())
            safeBottom = height - maxOf(nav.bottom, cutout.bottom)
            cutoutTop = cutout.top
        }
        val detail = "label $bounds, screen ${width}x$height, safe bottom $safeBottom, cutout top $cutoutTop"
        assertTrue("The page number must sit in the bottom band: $detail", bounds.top > height * 0.9f && bounds.top > cutoutTop)
        assertTrue("The page number must clear the navigation bar and cutout: $detail", bounds.bottom <= safeBottom)
        assertEquals("The page number must be centered: $detail", width / 2f, bounds.exactCenterX(), 2f)
        automation.takeScreenshot()?.let { bitmap ->
            File(context.getExternalFilesDir(null), "$shot.png").outputStream().use {
                bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it)
            }
        }
        android.util.Log.i("SHELF-11", "$shot: $detail")
    }

    @Test fun pageNumberSitsAtTheFootInsideTheSafeArea() = withBook { s -> assertPageNumberAtTheFoot(s, "page-number-horizontal") }

    @Test fun verticalPageNumberSitsAtTheFootInsideTheSafeArea() = withBook(vertical = true) { s ->
        s.onActivity { assertTrue(pages(it).readerLayout.vertical) }
        assertPageNumberAtTheFoot(s, "page-number-vertical")
    }

    /** The number Compose last drew in the bottom band, read from its semantics tree. */
    private fun shownPageNumber(a: BookReaderActivity): Int? {
        fun roots(view: android.view.View): Sequence<androidx.compose.ui.node.RootForTest> = sequence {
            if (view is androidx.compose.ui.node.RootForTest) yield(view)
            if (view is android.view.ViewGroup) for (i in 0 until view.childCount) yieldAll(roots(view.getChildAt(i)))
        }
        fun nodes(node: androidx.compose.ui.semantics.SemanticsNode): Sequence<androidx.compose.ui.semantics.SemanticsNode> =
            sequenceOf(node) + node.children.asSequence().flatMap { nodes(it) }
        return roots(a.window.decorView).flatMap { nodes(it.semanticsOwner.unmergedRootSemanticsNode) }
            .firstNotNullOfOrNull { node: androidx.compose.ui.semantics.SemanticsNode ->
                val key = androidx.compose.ui.semantics.SemanticsProperties.ContentDescription
                val labels: List<String> = if (key in node.config) node.config[key] else emptyList()
                labels.firstOrNull { label: String -> label.startsWith("Page ") }
            }?.removePrefix("Page ")?.substringBefore(" ")?.substringBefore("–")?.toIntOrNull() // A pair reads "3–4"; its first page.
    }

    /** SHELF-16: taps and swipes, both ways; the number must change while the curl is still turning. */
    private fun assertPageNumberChangesWithTheTurn(s: ActivityScenario<BookReaderActivity>, label: String) {
        s.onActivity { pages(it).animateTurns = true; pages(it).page.openPage(3) }
        SystemClock.sleep(300); waitReady(s)
        val report = StringBuilder()
        val late = mutableListOf<String>()
        for (swipe in listOf(false, true)) for (forward in listOf(true, false, true, false)) {
            var from = 0
            var rtl = false
            s.onActivity { from = pages(it).page.pageIndex + 1; rtl = pages(it).readerLayout.pageProgression == PageProgression.RTL }
            val expected = from + if (forward) 1 else -1
            // Sample on every drawn frame, registered with the turn itself (a later onActivity waits for an idle
            // main thread, which can be after the curl): when the band first shows the new number, when the curl
            // ends, and the longest gap between frames while it turns.
            var shownAt = -1L
            var curlAt = -1L
            var settledAt = -1L
            var longestFrameMs = 0L
            val done = java.util.concurrent.CountDownLatch(1)
            val started = SystemClock.uptimeMillis()
            s.onActivity {
                var sawTurn = false
                var lastFrame = 0L
                val choreographer = android.view.Choreographer.getInstance()
                choreographer.postFrameCallback(object : android.view.Choreographer.FrameCallback {
                    override fun doFrame(frameTimeNanos: Long) {
                        val now = SystemClock.uptimeMillis() - started
                        val frameMs = frameTimeNanos / 1_000_000
                        if (lastFrame > 0 && settledAt < 0) longestFrameMs = maxOf(longestFrameMs, frameMs - lastFrame)
                        lastFrame = frameMs
                        if (shownAt < 0 && shownPageNumber(it) == expected) shownAt = now
                        if (pages(it).turning) { if (!sawTurn) curlAt = now; sawTurn = true } else if (sawTurn && settledAt < 0) settledAt = now
                        if ((shownAt >= 0 && settledAt >= 0) || now > 3000) done.countDown()
                        else choreographer.postFrameCallback(this)
                    }
                })
                if (!swipe) invoke(it, "turnPage", Boolean::class.javaPrimitiveType!!, forward)
                else {
                    val target = pages(it)
                    // Next is a right-to-left drag in LTR books and left-to-right in vertical Japanese books.
                    val physicalLeft = forward != rtl
                    val (x0, x1, x2) = if (physicalLeft) Triple(.88f, .58f, .18f) else Triple(.12f, .42f, .82f)
                    val downAt = SystemClock.uptimeMillis()
                    fun send(action: Int, x: Float, elapsed: Long) {
                        val input = MotionEvent.obtain(downAt, downAt + elapsed, action, target.width * x, target.height * .25f, 0)
                        target.dispatchTouchEvent(input); input.recycle()
                    }
                    send(MotionEvent.ACTION_DOWN, x0, 0)
                    send(MotionEvent.ACTION_MOVE, x1, 35)
                    send(MotionEvent.ACTION_UP, x2, 70)
                }
            }
            done.await(4, java.util.concurrent.TimeUnit.SECONDS)
            waitReady(s)
            val kind = (if (swipe) "swipe" else "tap") + (if (forward) " next" else " back")
            report.append("$kind $from->$expected: curl from ${curlAt}ms, number at ${shownAt}ms, curl done at ${settledAt}ms, longest frame ${longestFrameMs}ms; ")
            // The new number must be drawn within two frames of the curl's first frame, long before it lands.
            if (curlAt < 0 || shownAt < 0 || settledAt < 0 || shownAt > curlAt + 34 || shownAt >= settledAt) late += kind
            s.onActivity { assertEquals("$kind must land on $expected", expected, pages(it).page.pageIndex + 1) }
        }
        android.util.Log.i("SHELF-16", "$label: $report")
        assertTrue("The page number must change as the turn starts ($label): $report", late.isEmpty())
    }

    @Test fun pageNumberChangesWithTheTurn() = withBook { s -> assertPageNumberChangesWithTheTurn(s, "horizontal") }

    @Test fun verticalPageNumberChangesWithTheTurn() = withBook(vertical = true) { s ->
        val chromium = Regex("Chrome/(\\d+)").find(verticalDiagnostics(s))?.groupValues?.get(1)?.toIntOrNull() ?: 0
        assumeTrue("Vertical pagination needs a WebView newer than Chromium 58, found $chromium", chromium >= 80)
        assertPageNumberChangesWithTheTurn(s, "vertical")
    }

    /** SHELF-17: the number counts the whole book, so it carries on across chapter starts and back. */
    private fun assertPageNumberCountsTheWholeBook(s: ActivityScenario<BookReaderActivity>, label: String) {
        fun shot(name: String) {
            instrumentation.waitForIdleSync(); SystemClock.sleep(400)
            instrumentation.uiAutomation.takeScreenshot()?.let { bitmap ->
                File(context.getExternalFilesDir(null), "whole-book-$label-$name.png").outputStream().use {
                    bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it)
                }
            }
        }
        val report = StringBuilder()
        var before = 0
        for (c in 0..1) {
            s.onActivity { goTo(it, c, end = true) }
            waitReady(s); SystemClock.sleep(300)
            var last = 0
            s.onActivity { last = pages(it).page.lastPage + 1; before = shownPageNumber(it) ?: -1 }
            report.append("chapter $c ends on $before ($last pages); ")
            if (c == 0) assertEquals("Chapter 0's last page ($label)", last, before)
            if (c == 0) shot("c0-last")
            // The tap shows the next chapter's first page as the curl starts, then keeps it once it settles.
            var during = 0
            s.onActivity { invoke(it, "turnPage", Boolean::class.javaPrimitiveType!!, true) }
            // A tap first copies the page off the screen, a frame or two, and the number changes as the curl starts.
            val numberDeadline = SystemClock.uptimeMillis() + 1_000
            do {
                s.onActivity { during = readState(it, "turnPageNumber") as? Int ?: -1 }
                if (during == -1) SystemClock.sleep(16)
            } while (during == -1 && SystemClock.uptimeMillis() < numberDeadline)
            waitReady(s); SystemClock.sleep(300)
            var after = 0
            var landed = -1
            s.onActivity { after = shownPageNumber(it) ?: -1; landed = chapter(it) * 1000 + pages(it).page.pageIndex }
            report.append("next shows $during while turning, $after in chapter ${landed / 1000}; ")
            assertEquals("Turn lands on chapter ${c + 1}'s first page ($label)", (c + 1) * 1000, landed)
            assertEquals("Number as the turn starts ($label): $report", before + 1, during)
            assertEquals("Number after the turn ($label): $report", before + 1, after)
            if (c == 0) shot("c1-first")
            s.onActivity { invoke(it, "turnPage", Boolean::class.javaPrimitiveType!!, false) }
            waitReady(s); SystemClock.sleep(300)
            var back = 0
            s.onActivity { back = shownPageNumber(it) ?: -1 }
            assertEquals("Back across the chapter start ($label): $report", before, back)
        }
        var total = 0
        s.onActivity { total = readState(it, "bookPages") as Int }
        android.util.Log.i("SHELF-17", "$label: $report total $total")
        assertTrue("The book's page count must cover the pages read ($label): $report total $total", total > before)
    }

    @Test fun pageNumberCountsTheWholeBook() = withBook { s -> assertPageNumberCountsTheWholeBook(s, "horizontal") }

    @Test fun verticalPageNumberCountsTheWholeBook() = withBook(vertical = true) { s ->
        val chromium = Regex("Chrome/(\\d+)").find(verticalDiagnostics(s))?.groupValues?.get(1)?.toIntOrNull() ?: 0
        assumeTrue("Vertical pagination needs a WebView newer than Chromium 58, found $chromium", chromium >= 80)
        assertPageNumberCountsTheWholeBook(s, "vertical")
    }

    @Test fun pageViewKeepsTheScreenOnWhileTheBookIsVisible() = withBook { s ->
        val keepOn = android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
        s.onActivity { assertTrue(it.window.attributes.flags and keepOn != 0) }
        s.moveToState(Lifecycle.State.CREATED)
        s.onActivity { assertTrue(it.window.attributes.flags and keepOn == 0) }
        s.moveToState(Lifecycle.State.RESUMED)
        waitReady(s)
        s.onActivity { assertTrue(it.window.attributes.flags and keepOn != 0) }
    }

    @Test fun rapidReaderStartsPausedAndPausesAgainAcrossLifecycleAndRecreation() = withBook { s ->
        s.onActivity { invoke(it, "enterRsvpMode") }
        waitRsvp(s)
        var cursor = -1
        s.onActivity {
            assertTrue(readState(it, "rsvpMode") as Boolean)
            assertFalse(readState(it, "rsvpPlaying") as Boolean)
            cursor = readState(it, "rsvpIndex") as Int
            invoke(it, "toggleRsvpPlayback")
            assertTrue(readState(it, "rsvpPlaying") as Boolean)
            assertTrue(it.window.attributes.flags and android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0)
        }

        s.moveToState(Lifecycle.State.CREATED)
        s.moveToState(Lifecycle.State.RESUMED)
        waitRsvp(s)
        s.onActivity {
            assertFalse(readState(it, "rsvpPlaying") as Boolean)
            assertTrue(it.window.attributes.flags and android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0)
        }

        s.recreate()
        waitReady(s)
        waitRsvp(s)
        s.onActivity {
            assertTrue(readState(it, "rsvpMode") as Boolean)
            assertFalse(readState(it, "rsvpPlaying") as Boolean)
            assertTrue((readState(it, "rsvpIndex") as Int) >= cursor)
            invoke(it, "exitRsvpMode")
            assertFalse(readState(it, "rsvpMode") as Boolean)
        }
    }

    @Test fun readerRotationOffersSystemAutoAndCurrentLockPolicies() = withBook { s ->
        val preferences = context.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE)
        val hadOriginal = preferences.contains("display_rotation")
        val original = preferences.getString("display_rotation", null)
        try {
            s.onActivity { activity ->
                val expected = listOf(
                    DisplayRotationPreference.FOLLOW_ANDROID to ActivityInfo.SCREEN_ORIENTATION_FULL_USER,
                    DisplayRotationPreference.ALWAYS_ROTATE to ActivityInfo.SCREEN_ORIENTATION_FULL_SENSOR,
                    DisplayRotationPreference.LOCK_CURRENT to ActivityInfo.SCREEN_ORIENTATION_LOCKED,
                )
                expected.forEach { (preference, orientation) ->
                    DisplayRotationPreferences.writeAndApply(activity, preference)
                    assertEquals(preference, DisplayRotationPreferences.read(activity))
                    assertEquals(orientation, activity.requestedOrientation)
                }
            }
        } finally {
            val edit = preferences.edit()
            if (hadOriginal) edit.putString("display_rotation", original) else edit.remove("display_rotation")
            check(edit.commit())
            s.onActivity { DisplayRotationPreferences.apply(it) }
        }
    }

    @Test fun longChapterTurnsChangeRenderedContentInBothDirections() = withBook { s ->
        fun image(): IntArray {
            var x = 0; var y = 0; var width = 0; var height = 0
            s.onActivity {
                val v = pages(it).page
                val origin = IntArray(2); v.getLocationOnScreen(origin)
                x = origin[0]; y = origin[1]; width = v.width; height = v.height
            }
            val screen = checkNotNull(instrumentation.uiAutomation.takeScreenshot())
            return try { IntArray(width * height).also { screen.getPixels(it, 0, width, x, y, width, height) } }
                finally { screen.recycle() }
        }
        for (animated in listOf(true, false)) {
            s.onActivity { pages(it).animateTurns = animated; assertTrue(pages(it).page.lastPage >= 8) }
            for (forward in listOf(true, false)) {
                val targets = if (forward) (1..8).toList() else (7 downTo 0).toList()
                var previous = image()
                for (target in targets) {
                    s.onActivity {
                        invoke(it, "turnPage", Boolean::class.javaPrimitiveType!!, forward)
                        if (!animated) assertFalse("Static turns must not allocate a snapshot", pages(it).hasTurnBitmap)
                    }
                    SystemClock.sleep(650); waitReady(s)
                    s.onActivity { assertEquals(target, pages(it).page.pageIndex); assertEquals(0, pages(it).page.scrollY) }
                    val next = image()
                    assertFalse("Text pixels must change, not only the footer/animation", previous.contentEquals(next))
                    previous = next
                }
            }
        }
    }

    @Test fun dragKeepsTheOutgoingPixelsFixedWhileTheDestinationIsLiveBelowTheCurl() = withBook { s ->
        var previewPage = 0
        fun drag(vararg xRatios: Float, durationMs: Long = 180) {
            require(xRatios.size >= 2)
            val downAt = SystemClock.uptimeMillis()
            xRatios.forEachIndexed { index, ratio ->
                s.onActivity {
                    val target = pages(it)
                    val action = when (index) {
                        0 -> MotionEvent.ACTION_DOWN
                        xRatios.lastIndex -> MotionEvent.ACTION_UP
                        else -> MotionEvent.ACTION_MOVE
                    }
                    val event = MotionEvent.obtain(
                        downAt, downAt + durationMs * index / xRatios.lastIndex,
                        action, target.width * ratio, target.height * .5f, 0,
                    )
                    target.dispatchTouchEvent(event)
                    event.recycle()
                }
                if (index in 1 until xRatios.lastIndex) {
                    SystemClock.sleep(80)
                    s.onActivity {
                        val target = pages(it)
                        assertTrue("The restored page curl must track the finger", target.turning)
                        assertTrue(target.hasTurnBitmap)
                        assertTrue(target.hasFrozenPage)
                        assertFalse("The frozen outgoing page obscured the destination", target.hasVisibleFrozenPage)
                        assertEquals("The destination page was not prepared below the curl", previewPage, target.page.pageIndex)
                        assertEquals(0f, target.page.translationX, 0f)
                    }
                }
            }
        }

        var start = 0
        s.onActivity {
            val p = pages(it)
            p.page.openPage(2)
            start = p.page.pageIndex
            assertTrue(p.page.lastPage >= start + 2)
        }
        previewPage = start + 1
        drag(.86f, .54f, .30f)
        waitReady(s)
        s.onActivity {
            assertEquals(start + 1, pages(it).page.pageIndex)
            assertFalse(pages(it).hasTurnBitmap)
        }

        previewPage = start
        drag(.14f, .46f, .72f)
        waitReady(s)
        s.onActivity {
            assertEquals(start, pages(it).page.pageIndex)
            assertFalse(pages(it).hasTurnBitmap)
        }

        previewPage = start + 1
        drag(.86f, .48f, .82f, .82f)
        waitReady(s)
        s.onActivity {
            assertEquals("Dragging back must leave the outgoing page unchanged", start, pages(it).page.pageIndex)
            assertFalse(pages(it).turning)
            assertFalse(pages(it).hasTurnBitmap)
        }
    }

    /**
     * Chromium-side check. Every paragraph line fragment on screen must sit on the same line
     * grid phase as the first one, and no fragment may extend past the text area by more than
     * its font metric overshoot, so a line can never be cut by a page edge.
     */
    private val verticalGridProbe = """
        (function(){
          const grid = window.__csVerticalGrid || {};
          const width = document.documentElement.clientWidth;
          const pitch = grid.pitch || 0;
          const left = grid.originRight === undefined ? 0 : (width - grid.originRight - grid.stride);
          const right = grid.originRight === undefined ? width : (width - grid.originRight);
          const overshoot = pitch > 0 ? (pitch - (grid.fontSize || 0)) / 2 + 2 : 0.5;
          let clipped = 0;
          let phase = null;
          let drift = 0;
          const detail = [];
          const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          while (walker.nextNode()) {
            const node = walker.currentNode;
            if (!node.nodeValue.trim() || !node.parentNode.closest('p')) continue;
            const range = document.createRange();
            range.selectNodeContents(node);
            for (const rect of range.getClientRects()) {
              if (rect.right <= 0 || rect.left >= width) continue;
              if (rect.right > left + 0.5 && rect.left < right - 0.5 && (rect.left < left - overshoot || rect.right > right + overshoot)) {
                clipped++;
                if (detail.length < 3) detail.push(Math.round(rect.left) + ':' + Math.round(rect.right) + '=' + node.nodeValue.trim().slice(0, 8) + '@' + Math.round(left) + '-' + Math.round(right));
              }
              if (pitch > 0) {
                const centre = (rect.left + rect.right) / 2;
                let offset = (right - centre) % pitch;
                if (phase === null) phase = offset;
                let delta = offset - phase;
                delta -= pitch * Math.round(delta / pitch);
                drift = Math.max(drift, Math.abs(delta));
              }
            }
          }
          const heading = document.querySelector('h1').getBoundingClientRect();
          return [getComputedStyle(document.documentElement).writingMode, getComputedStyle(document.documentElement).textOrientation,
            document.documentElement.scrollWidth, width, window.scrollX, grid.stride || 0, pitch, grid.lastPage === undefined ? -1 : grid.lastPage,
            clipped, heading.left >= left - 0.5 && heading.right <= right + 0.5 ? 1 : 0, drift.toFixed(2), detail.join(' ') || '-', grid.start || 0, window.innerWidth].join('|');
        })()
    """.trimIndent()

    private val verticalDiagnosticsProbe = """
        (function(){
          const r = (e) => { const b = e.getBoundingClientRect(); return Math.round(b.left) + '..' + Math.round(b.right); };
          const here = window.scrollX;
          window.scrollTo(-1e9, 0); const min = window.scrollX;
          window.scrollTo(1e9, 0); const max = window.scrollX;
          window.scrollTo(here, 0);
          const vv = window.visualViewport;
          return 'scrollX=' + here + ' range=' + min + '..' + max + ' inner=' + window.innerWidth + ' client=' + document.documentElement.clientWidth +
            ' scrollW=' + document.documentElement.scrollWidth + ' html=' + r(document.documentElement) + ' body=' + r(document.body) +
            ' h1=' + r(document.querySelector('h1')) + ' p0=' + r(document.querySelector('p')) + ' vv=' + (vv ? vv.width + '@' + vv.offsetLeft + 'x' + vv.scale : 'none') +
            ' padL=' + getComputedStyle(document.body).paddingLeft + ' padR=' + getComputedStyle(document.body).paddingRight + ' ua=' + navigator.userAgent.replace(/.*Chrome\//, 'Chrome/').replace(/ .*/, '') +
            ' ready=' + document.readyState + ' grid=' + JSON.stringify(window.__csVerticalGrid || null) +
            ' h1lh=' + getComputedStyle(document.querySelector('h1')).lineHeight +
            ' before=' + getComputedStyle(document.querySelector('h1'), '::before').lineHeight + '/' + getComputedStyle(document.querySelector('h1'), '::before').display + '/' + JSON.stringify(getComputedStyle(document.querySelector('h1'), '::before').content);
        })()
    """.trimIndent()

    private fun verticalDiagnostics(s: ActivityScenario<BookReaderActivity>): String {
        val output = AtomicReference<String>()
        val measured = CountDownLatch(1)
        s.onActivity { pages(it).page.evaluateJavascript(verticalDiagnosticsProbe) { result -> output.set(result.trim('"')); measured.countDown() } }
        measured.await(5, TimeUnit.SECONDS)
        return output.get() ?: "no diagnostics"
    }

    private fun verticalGrid(s: ActivityScenario<BookReaderActivity>): List<String> {
        val geometry = AtomicReference<String>()
        val measured = CountDownLatch(1)
        s.onActivity {
            pages(it).page.evaluateJavascript(verticalGridProbe) { result -> geometry.set(result.trim('"')); measured.countDown() }
        }
        assertTrue("Vertical CSS geometry was not measured", measured.await(5, TimeUnit.SECONDS))
        return geometry.get().split('|')
    }

    @Test fun verticalJapaneseUsesNegativeScrollRightSwipeAndPersistentOverride() = withBook(vertical = true) { s ->
        // Chrome 58, the stock API 26 emulator WebView, lays the vertical-rl root box beyond its own
        // maximum scroll offset, so the chapter start is unreachable there. Real devices update WebView.
        val chromium = Regex("Chrome/(\\d+)").find(verticalDiagnostics(s))?.groupValues?.get(1)?.toIntOrNull() ?: 0
        assumeTrue("Vertical pagination needs a WebView newer than Chromium 58, found $chromium", chromium >= 80)
        val parts = verticalGrid(s)
        assertEquals("vertical-rl", parts[0])
        assertEquals("mixed", parts[1])
        assertTrue("Vertical chapter must overflow horizontally", parts[2].toInt() > parts[3].toInt())
        assertEquals("Android must not inflate the layout viewport beyond the device width: " + verticalDiagnostics(s),
            parts[3].toFloat(), parts[13].toFloat(), 1.5f)
        val start = parts[12].toFloat()
        assertEquals("Reading must start where the body's right edge meets the viewport: " + verticalDiagnostics(s), start, parts[4].toFloat(), 0.5f)
        val stride = parts[5].toFloat()
        val pitch = parts[6].toFloat()
        assertTrue("Chromium must report a measured line grid", pitch > 0f && stride >= pitch)
        assertEquals("Page stride must be a whole number of lines", 0f, stride % pitch, 0.01f)
        assertEquals("Page 0 must not cut any vertical line: " + parts.joinToString("|"), "0", parts[8])
        assertTrue("Page 0 lines must share one grid phase, drift " + parts[10], parts[10].toFloat() < 1.5f)
        assertEquals("Chapter heading must be on the first page", "1", parts[9])

        s.onActivity {
            val layout = pages(it).readerLayout
            assertTrue(layout.vertical)
            assertEquals(PageProgression.RTL, layout.pageProgression)
            assertTrue(pages(it).page.lastPage >= 3)
            assertEquals(0, pages(it).page.pageIndex)
            // Chromium mirrors vertical-rl offsets into View.scrollX as physical pixels from the far
            // end, so the Chromium-side probe above is the authoritative position check.
            assertTrue("Vertical test must exercise the animated turn path", pages(it).animateTurns)

            val target = pages(it)
            val downAt = SystemClock.uptimeMillis()
            for ((action, ratio, elapsed) in listOf(
                Triple(MotionEvent.ACTION_DOWN, .14f, 0L),
                Triple(MotionEvent.ACTION_MOVE, .48f, 45L),
                Triple(MotionEvent.ACTION_UP, .86f, 90L),
            )) {
                val event = MotionEvent.obtain(
                    downAt, downAt + elapsed, action,
                    target.width * ratio, target.height * .5f, 0,
                )
                target.dispatchTouchEvent(event)
                event.recycle()
            }
        }
        SystemClock.sleep(300)
        waitReady(s)
        s.onActivity {
            assertEquals(1, pages(it).page.pageIndex)
            assertEquals(parts[7].toInt(), pages(it).page.lastPage)
        }
        val advanced = verticalGrid(s)
        assertEquals("Page 1 must sit exactly one grid stride past the reading start", start - stride, advanced[4].toFloat(), 0.5f)
        assertEquals("Page 1 must not cut any vertical line: " + advanced.joinToString("|"), "0", advanced[8])
        assertTrue("Page 1 lines must share one grid phase, drift " + advanced[10], advanced[10].toFloat() < 1.5f)
        assertEquals("Chapter heading must have left the viewport", "0", advanced[9])
        s.onActivity { assertEquals(0, pages(it).page.scrollY) }

        // Reader options must re-lay the grid: larger text and looser leading both reload the document.
        s.onActivity { invoke(it, "changeTextSize", Int::class.javaPrimitiveType!!, 150) }
        waitReady(s)
        val larger = verticalGrid(s)
        assertTrue("Larger text must widen the line pitch, got ${larger[6]} after $pitch", larger[6].toFloat() > pitch)
        assertEquals("Larger text must keep whole-line strides", 0f, larger[5].toFloat() % larger[6].toFloat(), 0.01f)
        assertEquals("Larger text must not cut any vertical line: " + larger.joinToString("|"), "0", larger[8])
        assertTrue("Larger text lines must share one grid phase, drift " + larger[10], larger[10].toFloat() < 1.5f)
        s.onActivity { invoke(it, "changeLineHeight", Int::class.javaPrimitiveType!!, 185) }
        waitReady(s)
        val looser = verticalGrid(s)
        assertTrue("Looser leading must widen the line pitch, got ${looser[6]} after ${larger[6]}", looser[6].toFloat() > larger[6].toFloat())
        assertEquals("Looser leading must not cut any vertical line: " + looser.joinToString("|"), "0", looser[8])
        assertTrue("Looser leading lines must share one grid phase, drift " + looser[10], looser[10].toFloat() < 1.5f)

        // Rapid reading maps every word to a vertical grid page, not to the horizontal column formula.
        s.onActivity { invoke(it, "enterRsvpMode") }
        waitRsvp(s)
        s.onActivity {
            assertTrue(readState(it, "rsvpMode") as Boolean)
            val window = readState(it, "rsvpWindow") as com.sblock.cloudshelf.feature.books.RsvpWindow
            val pagesOfWords = window.tokens.map { token -> token.page }
            val lastPage = pages(it).page.lastPage
            assertTrue("RSVP window must cover several words", pagesOfWords.size > 50)
            assertTrue("RSVP word pages must stay inside the chapter, got ${pagesOfWords.max()} of $lastPage", pagesOfWords.all { p -> p in 0..lastPage })
            assertEquals("RSVP word pages must not decrease along the text", pagesOfWords, pagesOfWords.sorted())
            assertTrue("RSVP word pages must advance beyond page 1 in vertical text", pagesOfWords.last() > pagesOfWords.first())
            invoke(it, "exitRsvpMode")
            assertFalse(readState(it, "rsvpMode") as Boolean)
        }
        waitReady(s)
        s.onActivity { invoke(it, "changeTextSize", Int::class.javaPrimitiveType!!, 100) }
        waitReady(s)
        s.onActivity { invoke(it, "changeLineHeight", Int::class.javaPrimitiveType!!, 145) }
        waitReady(s)
        s.onActivity { invoke(it, "changeReaderLayout", ReaderLayoutSelection::class.java, ReaderLayoutSelection.HORIZONTAL) }
        waitReady(s)
        s.onActivity { assertFalse(pages(it).readerLayout.vertical) }
        s.recreate()
        waitReady(s)
        s.onActivity { assertFalse("Per-book horizontal override must survive recreation", pages(it).readerLayout.vertical) }
    }

    @Test fun heldCurlStaysInteractivePastTheNavigationTimeout() = withBook { s ->
        var start = 0
        var downAt = 0L
        fun send(action: Int, x: Float, elapsed: Long) = s.onActivity {
            val target = pages(it)
            if (action == MotionEvent.ACTION_DOWN) downAt = SystemClock.uptimeMillis()
            val input = MotionEvent.obtain(downAt, downAt + elapsed, action, target.width * x, target.height * .5f, 0)
            target.dispatchTouchEvent(input); input.recycle()
        }
        s.onActivity { pages(it).page.openPage(2); start = pages(it).page.pageIndex }
        send(MotionEvent.ACTION_DOWN, .86f, 0)
        send(MotionEvent.ACTION_MOVE, .54f, 90)
        SystemClock.sleep(3500)
        s.onActivity { assertTrue("A held curl must not time out under the finger", pages(it).turning) }
        send(MotionEvent.ACTION_UP, .30f, 3600)
        waitReady(s)
        s.onActivity { assertEquals(start + 1, pages(it).page.pageIndex) }
    }

    @Test fun quickReleasedSwipeCompletes() = withBook { s ->
        var start = 0
        s.onActivity {
            val target = pages(it)
            start = target.page.pageIndex
            val downAt = SystemClock.uptimeMillis()
            fun send(action: Int, x: Float, elapsed: Long) {
                val input = MotionEvent.obtain(
                    downAt, downAt + elapsed, action,
                    target.width * x, target.height * .25f, 0,
                )
                target.dispatchTouchEvent(input); input.recycle()
            }
            send(MotionEvent.ACTION_DOWN, .88f, 0)
            send(MotionEvent.ACTION_MOVE, .58f, 35)
            send(MotionEvent.ACTION_UP, .18f, 70)
        }
        SystemClock.sleep(200)
        waitReady(s)
        s.onActivity {
            assertEquals(start + 1, pages(it).page.pageIndex)
            assertFalse(pages(it).hasTurnBitmap)
        }
    }

    @Test fun untouchedOutgoingPixelsStayStableWhileTheDestinationIsPrepared() = withBook { s ->
        s.onActivity { pages(it).page.openPage(2) }
        SystemClock.sleep(400)
        var viewportWidth = 0
        fun stablePixels(): IntArray {
            var x = 0; var y = 0; var height = 0
            s.onActivity {
                val view = pages(it)
                val origin = IntArray(2)
                view.getLocationOnScreen(origin)
                x = origin[0]; y = origin[1]; viewportWidth = view.width; height = view.height
            }
            val screen = checkNotNull(instrumentation.uiAutomation.takeScreenshot())
            return try {
                IntArray(viewportWidth * height).also {
                    screen.getPixels(it, 0, viewportWidth, x, y, viewportWidth, height)
                }
            } finally { screen.recycle() }
        }
        var displayedPage = 0
        var lockedScrollX = 0
        s.onActivity {
            displayedPage = BookReaderActivity::class.java.getDeclaredMethod("getCurrentPage")
                .apply { isAccessible = true }.invoke(it) as Int
            lockedScrollX = pages(it).page.scrollX
        }
        val before = stablePixels()
        var downAt = 0L
        fun event(action: Int, xRatio: Float, yRatio: Float, elapsed: Long) {
            s.onActivity {
                val target = pages(it)
                if (action == MotionEvent.ACTION_DOWN) downAt = SystemClock.uptimeMillis()
                val input = MotionEvent.obtain(
                    downAt, downAt + elapsed, action,
                    target.width * xRatio, target.height * yRatio, 0,
                )
                target.dispatchTouchEvent(input); input.recycle()
            }
        }
        event(MotionEvent.ACTION_DOWN, .92f, .18f, 0)
        event(MotionEvent.ACTION_MOVE, .915f, .184f, 30)
        val beforeInterception = stablePixels()
        assertArrayEquals("Chromium compositor-panned before interception", before, beforeInterception)
        s.onActivity {
            assertEquals("WebView moved before the page-turn gesture was intercepted", lockedScrollX, pages(it).page.scrollX)
        }
        event(MotionEvent.ACTION_MOVE, .79f, .20f, 90)
        SystemClock.sleep(180)
        val during = stablePixels()
        var changed = 0
        var inspected = 0
        for (i in before.indices) {
            if (i % viewportWidth >= viewportWidth * .4f) continue
            inspected++
            val a = before[i]; val b = during[i]
            val delta = maxOf(
                kotlin.math.abs(android.graphics.Color.red(a) - android.graphics.Color.red(b)),
                kotlin.math.abs(android.graphics.Color.green(a) - android.graphics.Color.green(b)),
                kotlin.math.abs(android.graphics.Color.blue(a) - android.graphics.Color.blue(b)),
            )
            if (delta > 8) changed++
        }
        assertTrue(
            "The untouched outgoing text shifted: $changed/$inspected pixels changed",
            changed <= inspected / 200,
        )
        s.onActivity {
            assertTrue("The curl must remain interactive", pages(it).turning)
            assertTrue(pages(it).hasTurnBitmap)
            assertTrue(pages(it).hasFrozenPage)
            assertFalse("The frozen outgoing page obscured the destination", pages(it).hasVisibleFrozenPage)
            assertEquals("The next page must be live below the curl", lockedScrollX + stride(pages(it).page), pages(it).page.scrollX)
            assertEquals(0f, pages(it).page.translationX, 0f)
            assertEquals(
                displayedPage,
                BookReaderActivity::class.java.getDeclaredMethod("getCurrentPage")
                    .apply { isAccessible = true }.invoke(it) as Int,
            )
        }
        event(MotionEvent.ACTION_MOVE, .90f, .20f, 180)
        event(MotionEvent.ACTION_UP, .90f, .20f, 220)
        waitReady(s)
        s.onActivity { assertEquals(2, pages(it).page.pageIndex); assertFalse(pages(it).hasTurnBitmap) }
    }

    @Test fun interactiveCurlReviewFrame() {
        assumeTrue(InstrumentationRegistry.getArguments().getString("curlReview") == "true")
        val fromBottom = InstrumentationRegistry.getArguments().getString("curlReviewBottom") == "true"
        withBook { s ->
            s.onActivity { pages(it).page.openPage(2) }
            SystemClock.sleep(350)
            var downAt = 0L
            fun event(action: Int, xRatio: Float, yRatio: Float, elapsed: Long) {
                s.onActivity {
                    val target = pages(it)
                    if (action == MotionEvent.ACTION_DOWN) downAt = SystemClock.uptimeMillis()
                    val input = MotionEvent.obtain(
                        downAt, downAt + elapsed, action,
                        target.width * xRatio, target.height * yRatio, 0,
                    )
                    target.dispatchTouchEvent(input)
                    input.recycle()
                }
            }
            val y = if (fromBottom) .78f else .22f
            val dragY = if (fromBottom) .74f else .26f
            event(MotionEvent.ACTION_DOWN, .88f, y, 0)
            event(MotionEvent.ACTION_MOVE, .48f, dragY, 120)
            SystemClock.sleep(250)
            val image = checkNotNull(instrumentation.uiAutomation.takeScreenshot())
            try {
                val name = if (fromBottom) "static-drag-review-bottom.png" else "static-drag-review.png"
                val file = File(checkNotNull(context.getExternalFilesDir(null)), name)
                file.outputStream().use { check(image.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it)) }
            } finally { image.recycle() }
            event(MotionEvent.ACTION_MOVE, .84f, dragY, 240)
            event(MotionEvent.ACTION_UP, .84f, dragY, 280)
            waitReady(s)
            s.onActivity { assertEquals(2, pages(it).page.pageIndex); assertFalse(pages(it).hasTurnBitmap) }
        }
    }

    @Test fun failedTurnTimeoutAndViewportChangeReleaseTemporaryBitmap() = withBook { s ->
        var fraction = 0f
        s.onActivity { pages(it).page.openPage(pages(it).page.lastPage / 2) }
        SystemClock.sleep(400)
        s.onActivity {
            val p = pages(it)
            fraction = p.page.pageFraction
            p.beginTurn(true) // Deliberately never reveal a destination.
            assertTrue(p.turning)
            assertTrue(p.hasTurnBitmap)
        }
        SystemClock.sleep(3200)
        waitReady(s)
        s.onActivity { assertFalse(pages(it).hasTurnBitmap) }
        assertFraction(s, fraction)
        val place = firstWords(s)

        s.onActivity {
            val p = pages(it)
            p.beginTurn(true)
            assertTrue(p.hasTurnBitmap)
            p.page.layoutParams = p.page.layoutParams.apply { width = (p.width * .72f).toInt() }
        }
        SystemClock.sleep(1200)
        waitReady(s)
        s.onActivity { assertFalse(pages(it).hasTurnBitmap) }
        assertFirstWords(s, place)
    }

    @Test fun resizePreservesBookmarkAndPageTurns() = withBook { s ->
        var fraction = 0f
        s.onActivity {
            val v = pages(it).page
            v.openPage(v.lastPage / 2)
        }
        SystemClock.sleep(400)
        s.onActivity { fraction = pages(it).page.pageFraction }
        val place = firstWords(s)
        for (small in listOf(true, false)) {
            s.onActivity {
                val p = pages(it)
                p.page.layoutParams = p.page.layoutParams.apply {
                    width = if (small) (p.width * .68).toInt() else ViewGroup.LayoutParams.MATCH_PARENT
                    height = if (small) (p.height * .72).toInt() else ViewGroup.LayoutParams.MATCH_PARENT
                }
            }
            SystemClock.sleep(1200); waitReady(s)
            assertFirstWords(s, place)
        }
        // Back at full size: the same words are the same page, so the share is the one saved too.
        assertFraction(s, fraction)
        s.recreate(); waitReady(s); assertFraction(s, fraction)
    }

    @Test fun rapidFontChangesAndRecreationPreserveBookmark() = withBook { s ->
        var fraction = 0f
        s.onActivity { pages(it).page.openPage(pages(it).page.lastPage / 2) }
        SystemClock.sleep(400)
        s.onActivity { fraction = pages(it).page.pageFraction }
        for (zoom in listOf(120, 80, 150, 90, 110)) {
            s.onActivity { invoke(it, "changeTextSize", Int::class.javaPrimitiveType!!, zoom) }
            SystemClock.sleep(60)
        }
        waitReady(s); assertFraction(s, fraction)
        var restored = 0f
        s.onActivity { restored = pages(it).page.pageFraction; assertEquals(110, pages(it).page.settings.textZoom) }
        s.recreate(); waitReady(s); assertFraction(s, restored)
    }

    @Test fun themesAndTypographyPersistWithoutMovingTheBookmarkOrWeakeningSandbox() = withBook { s ->
        var fraction = 0f
        s.onActivity { pages(it).page.openPage(pages(it).page.lastPage / 2) }
        SystemClock.sleep(400)
        s.onActivity { fraction = pages(it).page.pageFraction }

        fun change(name: String, type: Class<*>, value: Any) {
            s.onActivity {
                BookReaderActivity::class.java.getDeclaredMethod(name, type).apply { isAccessible = true }.invoke(it, value)
            }
            waitReady(s)
            assertFraction(s, fraction)
            s.onActivity {
                val web = pages(it).page
                assertTrue(web.settings.javaScriptEnabled)
                assertFalse(web.settings.allowFileAccess)
                assertFalse(web.settings.allowContentAccess)
                assertTrue(web.settings.blockNetworkLoads)
            }
        }

        val themeBefore = AppThemeStore.setting.value
        change("changeTheme", AppThemeSetting::class.java, AppThemeSetting.E_INK)
        s.onActivity { assertFalse("E-ink must turn pages statically", pages(it).animateTurns) }
        change("changeTheme", AppThemeSetting::class.java, AppThemeSetting.MIDNIGHT)
        change("changeTheme", AppThemeSetting::class.java, AppThemeSetting.NIGHT)
        change("changeLineHeight", Int::class.javaPrimitiveType!!, 165)
        change("changePageMargin", Int::class.javaPrimitiveType!!, 40)
        change("changeFontFamily", ReaderFont::class.java, ReaderFont.SANS_SERIF)
        change("changeTextSize", Int::class.javaPrimitiveType!!, 130)
        change("changeAnimationEnabled", Boolean::class.javaPrimitiveType!!, false)
        s.onActivity { assertFalse(pages(it).animateTurns) }

        // The theme is saved as the app theme, in the app settings, not with the reader's typography.
        assertEquals(AppThemeSetting.NIGHT, AppThemeStore.setting.value)
        assertEquals("night", context.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE).getString("app_theme", null))
        AppThemeStore.write(context, themeBefore)
        val persisted = ReaderPreferences(context.getSharedPreferences("epub_reader", Context.MODE_PRIVATE)).read(AppTheme.NIGHT)
        assertEquals(130, persisted.textZoom)
        assertEquals(165, persisted.lineHeightPercent)
        assertEquals(40, persisted.pageMarginPx)
        assertEquals(ReaderFont.SANS_SERIF, persisted.font)
        assertFalse(persisted.animationEnabled)

        s.recreate(); waitReady(s); assertFraction(s, fraction)
        s.onActivity {
            assertEquals(130, pages(it).page.settings.textZoom)
            assertFalse(pages(it).animateTurns)
        }
    }

    @Test fun recreationDuringPendingReflowKeepsLastSettledBookmark() = withBook { s ->
        var fraction = 0f
        s.onActivity { pages(it).page.openPage(pages(it).page.lastPage / 2) }
        SystemClock.sleep(400)
        s.onActivity {
            fraction = pages(it).page.pageFraction
            invoke(it, "changeTextSize", Int::class.javaPrimitiveType!!, 150)
        }
        s.recreate(); waitReady(s); assertFraction(s, fraction)
        s.onActivity { assertEquals(150, pages(it).page.settings.textZoom) }
    }

    @Test fun recreationDuringChapterLoadKeepsRequestedChapterAndEnd() = withBook { s ->
        s.onActivity { goTo(it, 1, true) }
        s.recreate(); waitReady(s)
        s.onActivity { assertEquals(1, chapter(it)); assertEquals(pages(it).page.lastPage, pages(it).page.pageIndex) }
    }

    @Test fun chapterBoundariesAndRapidNavigationRemainConsistent() = withBook { s ->
        s.onActivity { goTo(it, 1, true) }; waitReady(s)
        s.onActivity {
            assertEquals(pages(it).page.lastPage, pages(it).page.pageIndex)
            invoke(it, "turnPage", Boolean::class.javaPrimitiveType!!, true)
        }
        waitReady(s)
        s.onActivity { assertEquals(2, chapter(it)); assertEquals(0, pages(it).page.pageIndex)
            invoke(it, "turnPage", Boolean::class.javaPrimitiveType!!, false) }
        waitReady(s)
        s.onActivity { assertEquals(1, chapter(it)); assertEquals(pages(it).page.lastPage, pages(it).page.pageIndex) }
        s.onActivity { invoke(it, "changeTextSize", Int::class.javaPrimitiveType!!, 130); goTo(it, 0); goTo(it, 2); goTo(it, 0) }
        waitReady(s)
        s.onActivity { assertEquals(0, chapter(it)); assertEquals(0, pages(it).page.pageIndex)
            invoke(it, "turnPage", Boolean::class.javaPrimitiveType!!, false) }
        waitReady(s)
        s.onActivity { assertEquals(0, chapter(it)); assertEquals(0, pages(it).page.pageIndex); goTo(it, 2, true) }
        waitReady(s)
        s.onActivity { invoke(it, "turnPage", Boolean::class.javaPrimitiveType!!, true) }
        waitReady(s)
        s.onActivity { assertEquals(2, chapter(it)); assertEquals(pages(it).page.lastPage, pages(it).page.pageIndex) }
    }

    // Fast flipping: every tap or swipe made while a page is turning counts, in order, once.

    private fun waitTurnsDone(s: ActivityScenario<BookReaderActivity>) {
        val deadline = SystemClock.uptimeMillis() + 20000
        var done = false
        var state = ""
        while (!done && SystemClock.uptimeMillis() < deadline) {
            s.onActivity {
                val view = pages(it)
                val queued = (field("queuedTurns").get(it) as Collection<*>).size
                done = queued == 0 && !view.turning && !view.capturingTurn && !field("loadingPage").getBoolean(it)
                state = "queued=$queued turning=${view.turning} capturing=${view.capturingTurn} page=${view.page.pageIndex}"
            }
            SystemClock.sleep(50)
        }
        assertTrue("Queued turns must all finish: $state", done)
        waitReady(s)
    }

    /** Sends [count] quick taps on the side that goes on, [gapMs] apart, as a reader flipping fast would. */
    private fun quickTaps(s: ActivityScenario<BookReaderActivity>, count: Int, forward: Boolean, gapMs: Long = 70) {
        repeat(count) {
            s.onActivity {
                val target = pages(it)
                val rtl = target.readerLayout.pageProgression == PageProgression.RTL
                val x = target.width * (if (forward != rtl) .9f else .1f)
                val downAt = SystemClock.uptimeMillis()
                fun send(action: Int, elapsed: Long) {
                    val input = MotionEvent.obtain(downAt, downAt + elapsed, action, x, target.height * .5f, 0)
                    target.dispatchTouchEvent(input); input.recycle()
                }
                send(MotionEvent.ACTION_DOWN, 0)
                send(MotionEvent.ACTION_UP, 40)
            }
            SystemClock.sleep(gapMs)
        }
    }

    private fun assertQuickTapsTurnThatManyPages(s: ActivityScenario<BookReaderActivity>) {
        s.onActivity { pages(it).animateTurns = true }
        var start = 0
        s.onActivity { start = pages(it).page.pageIndex }
        var turnsSeen = 0
        s.onActivity { pages(it).onTurnCommitted.let { previous -> pages(it).onTurnCommitted = { turnsSeen++; previous?.invoke() } } }
        quickTaps(s, 5, forward = true)
        waitTurnsDone(s)
        s.onActivity { assertEquals("Five quick taps turn exactly five pages", start + 5, pages(it).page.pageIndex) }
        assertEquals("Each tap is one turn, none doubled", 5, turnsSeen)
        quickTaps(s, 3, forward = false, gapMs = 40)
        waitTurnsDone(s)
        s.onActivity { assertEquals("Three quick taps back turn exactly three pages", start + 2, pages(it).page.pageIndex) }
        // Mixed: a swipe and taps while the first turn plays.
        s.onActivity {
            val target = pages(it)
            val rtl = target.readerLayout.pageProgression == PageProgression.RTL
            invoke(it, "turnPage", Boolean::class.javaPrimitiveType!!, true)
            val downAt = SystemClock.uptimeMillis()
            val (x0, x1) = if (rtl) .15f to .75f else .85f to .25f
            fun send(action: Int, x: Float, elapsed: Long) {
                val input = MotionEvent.obtain(downAt, downAt + elapsed, action, target.width * x, target.height * .4f, 0)
                target.dispatchTouchEvent(input); input.recycle()
            }
            send(MotionEvent.ACTION_DOWN, x0, 0)
            send(MotionEvent.ACTION_MOVE, (x0 + x1) / 2, 30)
            send(MotionEvent.ACTION_UP, x1, 60)
        }
        quickTaps(s, 2, forward = true, gapMs = 30)
        waitTurnsDone(s)
        s.onActivity { assertEquals("A turn, a swipe and two taps make four pages", start + 6, pages(it).page.pageIndex) }
    }

    @Test fun quickTapsTurnExactlyThatManyPages() = withBook { s -> assertQuickTapsTurnThatManyPages(s) }

    @Test fun verticalQuickTapsTurnExactlyThatManyPages() = withBook(vertical = true) { s -> assertQuickTapsTurnThatManyPages(s) }

    @Test fun quickTapsCarryOnIntoTheNextChapter() = withBook { s ->
        s.onActivity { pages(it).animateTurns = true; goTo(it, 0, true) }
        waitReady(s)
        s.onActivity { assertEquals(pages(it).page.lastPage, pages(it).page.pageIndex) }
        quickTaps(s, 3, forward = true, gapMs = 50)
        waitTurnsDone(s)
        s.onActivity {
            assertEquals("The taps cross into chapter 2 and go on in it", 1, chapter(it))
            assertEquals(2, pages(it).page.pageIndex)
        }
    }

    // Search: the whole book, offline, with the match marked on its page.

    private fun js(s: ActivityScenario<BookReaderActivity>, expression: String): String {
        val output = AtomicReference<String>()
        val done = CountDownLatch(1)
        s.onActivity {
            pages(it).page.evaluateJavascript(com.sblock.cloudshelf.feature.books.SharedReaderScript.call(expression)) { result ->
                output.set(result); done.countDown()
            }
        }
        assertTrue("Script must answer", done.await(5, TimeUnit.SECONDS))
        return output.get().trim('"')
    }

    @Suppress("UNCHECKED_CAST")
    private fun hits(a: BookReaderActivity) = readState(a, "searchHits") as List<com.sblock.cloudshelf.feature.books.BookSearchHit>

    private fun search(s: ActivityScenario<BookReaderActivity>, query: String) {
        s.onActivity { invoke(it, "openSearch"); invoke(it, "runSearch", String::class.java, query) }
        val deadline = SystemClock.uptimeMillis() + 15000
        var busy = true
        while (busy && SystemClock.uptimeMillis() < deadline) {
            s.onActivity { busy = readState(it, "searching") as Boolean }
            SystemClock.sleep(50)
        }
        assertFalse("Search must finish", busy)
    }

    private fun open(s: ActivityScenario<BookReaderActivity>, step: Int? = null, index: Int = 0) {
        s.onActivity {
            if (step == null) invoke(it, "openSearchHit", Int::class.javaPrimitiveType!!, index)
            else invoke(it, "stepSearchHit", Int::class.javaPrimitiveType!!, step)
        }
        SystemClock.sleep(300)
        waitReady(s)
        val deadline = SystemClock.uptimeMillis() + 5000
        var pending = true
        while (pending && SystemClock.uptimeMillis() < deadline) {
            s.onActivity { pending = readState(it, "pendingSearchJump") != null }
            SystemClock.sleep(50)
        }
        assertFalse("The jump to the result must complete", pending)
        SystemClock.sleep(250)
    }

    /**
     * The current match's box on screen, as "left,right,top,bottom,viewportWidth", from the painted
     * highlight. Native WebView scrolling moves the visual viewport, so the box is measured against it.
     */
    private fun currentMatchBox(s: ActivityScenario<BookReaderActivity>): List<Float> = js(s,
        "(function(){const h=CSS.highlights.get('cs-search-current');if(!h||!h.size)return '';" +
            "const r=[...h][0].getClientRects()[0];const dx=window.scrollX-visualViewport.pageLeft;" +
            "return [r.left+dx,r.right+dx,r.top,r.bottom,visualViewport.width].join(',')})()",
    ).split(',').mapNotNull { it.toFloatOrNull() }

    private fun assertCurrentMatchOnScreen(s: ActivityScenario<BookReaderActivity>, what: String) {
        val box = currentMatchBox(s)
        assertEquals("$what: one current match is marked", 5, box.size)
        val (left, right, _, _, width) = box
        var place = ""
        s.onActivity { place = "page=${pages(it).page.pageIndex}/${pages(it).page.lastPage} scrollX=${pages(it).page.scrollX} width=${pages(it).page.width}" }
        assertTrue("$what: the match must be on the visible page, box=$box $place scroll=${js(s, "String(window.scrollX)")}", left >= 0f && right <= width + .5f)
        assertTrue("$what: exactly one current mark: ${js(s, "CloudShelfReader.searchMarks()")}",
            js(s, "CloudShelfReader.searchMarks()").endsWith(":1"))
    }

    private fun assertSearchFindsJumpsAndSteps(s: ActivityScenario<BookReaderActivity>, label: String) {
        // One place in the whole book, in the last chapter.
        search(s, "chapter-2 paragraph-33")
        s.onActivity {
            assertEquals("$label: one match", 1, hits(it).size)
            assertEquals(2, hits(it)[0].chapter)
            assertTrue(hits(it)[0].snippet, hits(it)[0].snippet.contains("CHAPTER-2 PARAGRAPH-33"))
        }
        open(s)
        s.onActivity {
            assertEquals("$label: the result opens its chapter", 2, chapter(it))
            assertTrue("$label: and a page inside it", pages(it).page.pageIndex > 0)
        }
        assertCurrentMatchOnScreen(s, "$label single")
        // Several places in every chapter: next and previous go through them in book order and wrap.
        search(s, "PARAGRAPH-1")
        var perChapter = 0
        s.onActivity {
            val found = hits(it)
            perChapter = found.count { hit -> hit.chapter == 0 }
            assertEquals("$label: PARAGRAPH-1 and 10 to 19 in each of three chapters", 33, found.size)
            assertEquals(listOf(0, 1, 2), found.map { hit -> hit.chapter }.distinct())
        }
        open(s, index = 0)
        var first = 0
        s.onActivity { assertEquals(0, chapter(it)); first = pages(it).page.pageIndex }
        assertCurrentMatchOnScreen(s, "$label first")
        repeat(perChapter - 1) { open(s, step = 1) }
        s.onActivity {
            assertEquals(0, chapter(it))
            assertTrue("$label: the chapter's last match is further on", pages(it).page.pageIndex > first)
        }
        assertCurrentMatchOnScreen(s, "$label last in chapter")
        open(s, step = 1)
        s.onActivity { assertEquals("$label: next goes on to the next chapter", 1, chapter(it)) }
        assertCurrentMatchOnScreen(s, "$label next chapter")
        open(s, step = -1)
        s.onActivity { assertEquals("$label: previous comes back", 0, chapter(it)) }
        open(s, index = 0)
        open(s, step = -1)
        s.onActivity { assertEquals("$label: previous from the first wraps to the last", 2, chapter(it)) }
        assertCurrentMatchOnScreen(s, "$label wrapped")
        // Closing search takes the marks off the page.
        s.onActivity { invoke(it, "closeSearch") }
        SystemClock.sleep(200)
        assertEquals("0:0", js(s, "CloudShelfReader.searchMarks()"))
    }

    @Test fun searchFindsJumpsHighlightsAndSteps() = withBook { s -> assertSearchFindsJumpsAndSteps(s, "horizontal") }

    @Test fun verticalSearchFindsJumpsHighlightsAndSteps() = withBook(vertical = true) { s ->
        val chromium = Regex("Chrome/(\\d+)").find(verticalDiagnostics(s))?.groupValues?.get(1)?.toIntOrNull() ?: 0
        assumeTrue("Vertical paging needs a current WebView", chromium >= 100)
        assertSearchFindsJumpsAndSteps(s, "vertical")
        // Japanese words, not only the Latin markers.
        search(s, "paragraph-7. これは縦書き")
        s.onActivity { assertEquals("Once in each chapter", listOf(0, 1, 2), hits(it).map { hit -> hit.chapter }) }
        open(s, index = 1)
        s.onActivity { assertEquals(1, chapter(it)) }
        assertCurrentMatchOnScreen(s, "vertical Japanese")
        search(s, "順番どおり")
        s.onActivity { assertEquals("Five times a paragraph is more than the cap", com.sblock.cloudshelf.feature.books.BookSearchIndex.MAX_HITS, hits(it).size) }
    }

    @Test fun searchKeepsTheSandbox() = withBook { s ->
        search(s, "read each line")
        open(s)
        s.onActivity {
            val settings = pages(it).page.settings
            assertTrue(settings.javaScriptEnabled)
            assertFalse(settings.allowFileAccess)
            assertFalse(settings.allowContentAccess)
            assertTrue(settings.blockNetworkLoads)
            assertFalse(settings.domStorageEnabled)
            assertEquals(BookReaderActivity::class.java.name, it.javaClass.name)
            assertEquals("A capped search says so", com.sblock.cloudshelf.feature.books.BookSearchIndex.MAX_HITS, hits(it).size)
        }
    }

    /** Opt-in with -e searchReview NAME: screenshots of search (results, a highlighted match) for review by eye. */
    private fun searchReview(vertical: Boolean) {
        val name = InstrumentationRegistry.getArguments().getString("searchReview")
        assumeTrue(name != null)
        withBook(vertical = vertical) { s ->
            val folder = context.getExternalFilesDir("search-review")!!.apply { mkdirs() }
            val layout = if (vertical) "vertical" else "horizontal"
            fun shot(what: String) {
                instrumentation.waitForIdleSync(); SystemClock.sleep(700)
                val screen = checkNotNull(instrumentation.uiAutomation.takeScreenshot())
                File(folder, "$name-$layout-$what.png").outputStream().use { screen.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it) }
                screen.recycle()
                // Held so a host-side screencap can take it too: the app's files go when the test app is removed.
                android.util.Log.i("SearchReview", "HOLD $name-$layout-$what")
                SystemClock.sleep(5000)
            }
            search(s, if (vertical) "paragraph-1" else "PARAGRAPH-1")
            shot("results")
            open(s, index = 4)
            shot("match")
        }
    }

    @Test fun searchReviewHorizontal() = searchReview(vertical = false)

    @Test fun searchReviewVertical() = searchReview(vertical = true)

    /** Opt-in with -e probeEpub NAME: an EPUB pushed to the app's external files directory.
     * Opens the last page of every chapter and checks that it sits on a whole page offset. */
    @Test fun lastPageOfEveryChapterSitsOnAWholePage() {
        val name = InstrumentationRegistry.getArguments().getString("probeEpub").orEmpty()
        assumeTrue(name.isNotEmpty())
        val source = File(context.getExternalFilesDir(null), name)
        assertTrue("Missing ${source.path}", source.isFile)
        withBook(source = source) { s ->
            var count = 0
            s.onActivity { count = (readState(it, "archive") as com.sblock.cloudshelf.feature.books.EpubArchive).chapters.size }
            val failures = mutableListOf<String>()
            val shotChapter = InstrumentationRegistry.getArguments().getString("probeShotChapter")?.toIntOrNull()
            if (shotChapter != null) {
                s.onActivity { goTo(it, shotChapter) }
                waitReady(s)
                var last = 0
                s.onActivity { last = pages(it).page.lastPage }
                for (page in listOf(0, 1, last / 2, last - 1, last).distinct()) {
                    s.onActivity { pages(it).page.openPage(page) }
                    SystemClock.sleep(800)
                    val shot = instrumentation.uiAutomation.takeScreenshot()
                    File(context.getExternalFilesDir(null), "probe-c$shotChapter-p$page.png").outputStream().use {
                        shot.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it)
                    }
                }
                return@withBook
            }
            for (chapter in 0 until count) {
                s.onActivity { goTo(it, chapter, end = true) }
                waitReady(s)
                val geometry = AtomicReference("")
                val measured = CountDownLatch(1)
                s.onActivity { pages(it).page.evaluateJavascript(
                    "(function(){const r=document.documentElement,b=document.body;return [r.scrollWidth,r.clientWidth,b.scrollWidth," +
                        "b.getBoundingClientRect().width,window.innerWidth,devicePixelRatio,window.scrollX,getComputedStyle(b,'::after').width," +
                        "getComputedStyle(b).columnWidth,getComputedStyle(b).columnGap,getComputedStyle(b).paddingLeft," +
                        "Array.from(b.lastElementChild.getClientRects()).map(r=>r.left.toFixed(1)+'-'+r.right.toFixed(1)).slice(-3).join('/')," +
                        "b.lastElementChild.tagName,visualViewport.width,visualViewport.scale].join(' ')})()",
                ) { result -> geometry.set(result.trim('"')); measured.countDown() } }
                measured.await(5, TimeUnit.SECONDS)
                s.onActivity {
                    val view = pages(it).page
                    val range = android.webkit.WebView::class.java.getDeclaredMethod("computeHorizontalScrollRange")
                        .apply { isAccessible = true }.invoke(view) as Int
                    val stride = stride(view)
                    val expected = view.lastPage * stride
                    val line = "chapter $chapter: page ${view.pageIndex}/${view.lastPage} scrollX=${view.scrollX} " +
                        "expected=$expected width=${view.width} stride=$stride range=$range css=[${geometry.get()}]"
                    android.util.Log.i("ReaderProbe", line)
                    if (abs(view.scrollX - expected) > 2) failures += line
                }
            }
            assertTrue("Misaligned last pages:\n" + failures.joinToString("\n"), failures.isEmpty())
        }
    }

    // Reader parity: Pages, the slider, the page number, selection and picture zoom.

    private fun columns(a: BookReaderActivity) = readState(a, "textColumns") as Int

    /** One horizontal page in pixels: Chromium's column stride, which can be a pixel or two wider than the view (SHELF-21). */
    private fun stride(view: com.sblock.cloudshelf.feature.books.BookPageView.PageWebView) =
        view.horizontalPagePitch.takeIf { it > 0 } ?: view.width

    /** A Compose-delegated state's value, null included. */
    private fun stateOf(a: BookReaderActivity, name: String): Any? =
        (field("$name\$delegate").get(a) as androidx.compose.runtime.State<*>).value

    private fun setPages(s: ActivityScenario<BookReaderActivity>, pages: com.sblock.cloudshelf.feature.comics.reader.PageSpread) {
        s.onActivity {
            BookReaderActivity::class.java.getDeclaredMethod("changeTextPages", com.sblock.cloudshelf.feature.comics.reader.PageSpread::class.java)
                .apply { isAccessible = true }.invoke(it, pages)
        }
        SystemClock.sleep(400); waitReady(s)
    }

    @Suppress("UNCHECKED_CAST")
    private fun setState(a: BookReaderActivity, name: String, value: Any?) {
        (field("$name\$delegate").get(a) as androidx.compose.runtime.MutableState<Any?>).value = value
    }

    /** Semantics nodes of every Compose root in the window. */
    private fun semantics(a: BookReaderActivity): Sequence<androidx.compose.ui.semantics.SemanticsNode> {
        fun roots(view: android.view.View): Sequence<androidx.compose.ui.node.RootForTest> = sequence {
            if (view is androidx.compose.ui.node.RootForTest) yield(view)
            if (view is ViewGroup) for (i in 0 until view.childCount) yieldAll(roots(view.getChildAt(i)))
        }
        fun nodes(node: androidx.compose.ui.semantics.SemanticsNode): Sequence<androidx.compose.ui.semantics.SemanticsNode> =
            sequenceOf(node) + node.children.asSequence().flatMap { nodes(it) }
        return roots(a.window.decorView).flatMap { nodes(it.semanticsOwner.unmergedRootSemanticsNode) }
    }

    private fun described(a: BookReaderActivity, prefix: String) = semantics(a).firstOrNull { node ->
        val key = androidx.compose.ui.semantics.SemanticsProperties.ContentDescription
        (if (key in node.config) node.config[key] else emptyList()).any { it.startsWith(prefix) }
    }

    /** A drag that holds the curl under the finger for a while before it lets go, on the side that goes on. */
    private fun heldDrag(s: ActivityScenario<BookReaderActivity>, forward: Boolean) {
        var downAt = 0L
        var rtl = false
        s.onActivity { downAt = SystemClock.uptimeMillis(); rtl = pages(it).readerLayout.pageProgression == PageProgression.RTL }
        val physicalLeft = forward != rtl
        val xs = if (physicalLeft) listOf(.9f, .8f, .65f, .5f, .35f, .2f) else listOf(.1f, .2f, .35f, .5f, .65f, .8f)
        xs.forEachIndexed { index, x ->
            s.onActivity {
                val target = pages(it)
                val action = if (index == 0) MotionEvent.ACTION_DOWN else MotionEvent.ACTION_MOVE
                val input = MotionEvent.obtain(downAt, SystemClock.uptimeMillis(), action, target.width * x, target.height * .5f, 0)
                target.dispatchTouchEvent(input); input.recycle()
            }
            SystemClock.sleep(if (index == 2) 350 else 40)
        }
        s.onActivity {
            val target = pages(it)
            val input = MotionEvent.obtain(downAt, SystemClock.uptimeMillis(), MotionEvent.ACTION_UP, target.width * xs.last(), target.height * .5f, 0)
            target.dispatchTouchEvent(input); input.recycle()
        }
        waitTurnsDone(s)
    }

    private fun assertTwoPageTurnsMoveAPair(s: ActivityScenario<BookReaderActivity>, label: String) {
        setPages(s, com.sblock.cloudshelf.feature.comics.reader.PageSpread.TWO)
        s.onActivity {
            assertEquals("$label: two pages on the wide screen", 2, columns(it))
            assertTrue("$label: the Pages choice is offered", readState(it, "canShowTwoPages") as Boolean)
        }
        if (!label.startsWith("vertical")) {
            val (columnWidth, gap, width) = js(s, "(function(){const c=getComputedStyle(document.body);" +
                "return [parseFloat(c.columnWidth),parseFloat(c.columnGap),visualViewport.width].join(',')})()").split(',').map { it.toFloat() }
            assertEquals("$label: a pair of columns is one viewport", width, 2 * (columnWidth + gap), 2f)
        } else {
            val grid = js(s, "(function(){const g=window.__csVerticalGrid;return [g.lines,getComputedStyle(document.documentElement)" +
                ".getPropertyValue('--cs-spine-left'),document.documentElement.clientWidth].join(',')})()").split(',')
            assertEquals("$label: an even number of lines, half a page each: $grid", 0, grid[0].trim().toInt() % 2)
            val spine = grid[1].trim().removeSuffix("px").toFloat()
            val width = grid[2].trim().toFloat()
            assertTrue("$label: the spine sits near the middle: $grid", abs(spine - width / 2) < width * .1f)
        }
        // A tap turns a whole pair.
        s.onActivity { pages(it).animateTurns = true; invoke(it, "turnPage", Boolean::class.javaPrimitiveType!!, true) }
        waitTurnsDone(s)
        s.onActivity {
            assertEquals("$label: one turn, one pair", 1, pages(it).page.pageIndex)
            if (!pages(it).readerLayout.vertical) assertEquals("$label: a pair is one viewport", stride(pages(it).page), pages(it).page.scrollX)
        }
        // A held curl turns a pair, both ways.
        heldDrag(s, forward = true)
        s.onActivity { assertEquals("$label: the held curl lands on the next pair", 2, pages(it).page.pageIndex) }
        heldDrag(s, forward = false)
        s.onActivity { assertEquals("$label: and back", 1, pages(it).page.pageIndex) }
        // Quick taps queue whole pairs, none lost or doubled.
        assertQuickTapsTurnThatManyPages(s)
        // A chapter ends on a whole pair.
        s.onActivity { goTo(it, 0, end = true) }
        waitReady(s)
        s.onActivity {
            val view = pages(it).page
            assertEquals("$label: the chapter's last pair", view.lastPage, view.pageIndex)
            if (!pages(it).readerLayout.vertical) assertEquals("$label: ends on a whole pair", view.lastPage * stride(view), view.scrollX)
        }
        // The page number names both pages of the pair ("3–4") and carries on into the next chapter.
        var last = 0
        s.onActivity { last = shownPageNumber(it) ?: -1 }
        s.onActivity { invoke(it, "turnPage", Boolean::class.javaPrimitiveType!!, true) }
        waitTurnsDone(s)
        s.onActivity {
            assertEquals("$label: into chapter 1", 1, chapter(it))
            assertEquals("$label: its first pair", 0, pages(it).page.pageIndex)
            assertEquals("$label: the number goes on by a pair", last + 2, shownPageNumber(it))
        }
    }

    @Test fun twoPagesTurnAsPairs() = withBook(wide = true) { s -> assertTwoPageTurnsMoveAPair(s, "horizontal") }

    @Test fun verticalTwoPagesTurnAsPairs() = withBook(vertical = true, wide = true) { s ->
        val chromium = Regex("Chrome/(\\d+)").find(verticalDiagnostics(s))?.groupValues?.get(1)?.toIntOrNull() ?: 0
        assumeTrue("Vertical paging needs a current WebView", chromium >= 100)
        assertTwoPageTurnsMoveAPair(s, "vertical")
    }

    @Test fun twoPagesSearchFindsTheMatchOnItsPair() = withBook(wide = true) { s ->
        setPages(s, com.sblock.cloudshelf.feature.comics.reader.PageSpread.TWO)
        s.onActivity { assertEquals(2, columns(it)) }
        assertSearchFindsJumpsAndSteps(s, "two pages")
    }

    @Test fun verticalTwoPagesSearchFindsTheMatchOnItsPair() = withBook(vertical = true, wide = true) { s ->
        val chromium = Regex("Chrome/(\\d+)").find(verticalDiagnostics(s))?.groupValues?.get(1)?.toIntOrNull() ?: 0
        assumeTrue("Vertical paging needs a current WebView", chromium >= 100)
        setPages(s, com.sblock.cloudshelf.feature.comics.reader.PageSpread.TWO)
        s.onActivity { assertEquals(2, columns(it)) }
        assertSearchFindsJumpsAndSteps(s, "vertical two pages")
        search(s, "paragraph-7. これは縦書き")
        open(s, index = 1)
        s.onActivity { assertEquals(1, chapter(it)) }
        assertCurrentMatchOnScreen(s, "vertical two pages Japanese")
    }

    /** Auto on the unfolded Fold shows two pages; folding it (a narrow page) and unfolding keep the place. */
    @Test fun autoPagesFollowTheScreenAndKeepThePlace() = withBook(wide = true) { s ->
        s.onActivity { assertEquals("Auto shows two pages on the unfolded Fold", 2, columns(it)) }
        s.onActivity { pages(it).page.openPage(pages(it).page.lastPage / 2) }
        SystemClock.sleep(400); waitReady(s)
        var fraction = 0f
        s.onActivity { fraction = pages(it).page.pageFraction }
        val place = firstWords(s)
        for (narrow in listOf(true, false)) {
            s.onActivity {
                val p = pages(it)
                p.page.layoutParams = p.page.layoutParams.apply {
                    width = if (narrow) (p.width * .45).toInt() else ViewGroup.LayoutParams.MATCH_PARENT
                }
            }
            SystemClock.sleep(1500); waitReady(s)
            s.onActivity { assertEquals("Pages on a ${if (narrow) "narrow" else "wide"} page", if (narrow) 1 else 2, columns(it)) }
            assertFirstWords(s, place)
        }
        assertFraction(s, fraction)
        // One and back to Two, by the setting.
        setPages(s, com.sblock.cloudshelf.feature.comics.reader.PageSpread.ONE)
        s.onActivity { assertEquals(1, columns(it)) }
        assertFirstWords(s, place)
        setPages(s, com.sblock.cloudshelf.feature.comics.reader.PageSpread.TWO)
        s.onActivity { assertEquals(2, columns(it)) }
        assertFirstWords(s, place)
        assertFraction(s, fraction)
        s.recreate(); waitReady(s)
        s.onActivity { assertEquals("The setting survives recreation", 2, columns(it)) }
        assertFirstWords(s, place)
        assertFraction(s, fraction)
        // Books share the setting with the page reader.
        val saved = context.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE).getString("reader_pages_book", null)
        assertEquals("TWO", saved)
    }

    /** The rapid reader starts on the pair being read, and its words keep the pair's number when it closes. */
    @Test fun rapidReaderKeepsThePairInTwoPages() = withBook(wide = true) { s ->
        setPages(s, com.sblock.cloudshelf.feature.comics.reader.PageSpread.TWO)
        s.onActivity { pages(it).page.openPage(2) }
        SystemClock.sleep(400); waitReady(s)
        s.onActivity { assertEquals(2, columns(it)); invoke(it, "enterRsvpMode") }
        waitRsvp(s)
        s.onActivity {
            val token = stateOf(it, "rsvpToken") as com.sblock.cloudshelf.feature.books.RsvpToken
            assertEquals("The first word shown is on the pair being read", 2, token.page)
        }
        // Words far on land on a later pair; leaving the rapid reader keeps that place.
        s.onActivity { BookReaderActivity::class.java.getDeclaredMethod("advanceRsvp", Int::class.javaPrimitiveType, Boolean::class.javaPrimitiveType)
            .apply { isAccessible = true }.invoke(it, 800, false) }
        SystemClock.sleep(800)
        var page = -1
        s.onActivity { page = (stateOf(it, "rsvpToken") as com.sblock.cloudshelf.feature.books.RsvpToken).page }
        assertTrue("Eight hundred words on is a later pair: $page", page > 2)
        s.onActivity { invoke(it, "exitRsvpMode") }
        SystemClock.sleep(500); waitReady(s)
        s.onActivity { assertEquals("The page view opens at that pair", page, pages(it).page.pageIndex) }
    }

    @Test fun pagesChoiceIsHiddenOnANarrowScreen() = withBook { s ->
        s.onActivity {
            assertEquals(1, columns(it))
            assertFalse("A phone held upright has no room for two pages", readState(it, "canShowTwoPages") as Boolean)
        }
        setPages(s, com.sblock.cloudshelf.feature.comics.reader.PageSpread.TWO)
        s.onActivity { assertEquals("Two still shows one page where two do not fit", 1, columns(it)) }
    }

    /** The page number takes no band: the page reaches the safe bottom, and off, the number and its margin go. */
    @Test fun pageNumberIsOptionalAndTakesNoBand() = withBook { s ->
        fun pageBottom(a: BookReaderActivity): Pair<Int, Int> {
            val view = pages(a)
            val location = IntArray(2).also(view::getLocationInWindow)
            val decor = a.window.decorView
            val insets = androidx.core.view.WindowInsetsCompat.toWindowInsetsCompat(decor.rootWindowInsets, decor)
            val nav = insets.getInsetsIgnoringVisibility(androidx.core.view.WindowInsetsCompat.Type.navigationBars())
            val cutout = insets.getInsetsIgnoringVisibility(androidx.core.view.WindowInsetsCompat.Type.displayCutout())
            return (location[1] + view.height) to (decor.height - maxOf(nav.bottom, cutout.bottom))
        }
        var height = 0
        s.onActivity {
            val (bottom, safe) = pageBottom(it)
            assertEquals("The page runs down to the gesture bar, with no band under it", safe, bottom)
            height = pages(it).height
            assertNotNull("The number is on by default", described(it, "Page "))
        }
        assertEquals("24px", js(s, "getComputedStyle(document.body).paddingBottom"))
        s.onActivity { invoke(it, "changePageNumber", Boolean::class.javaPrimitiveType!!, false) }
        SystemClock.sleep(400); waitReady(s)
        s.onActivity {
            assertNull("Off, there is no number", described(it, "Page "))
            assertEquals("The page keeps its size", height, pages(it).height)
            assertFalse(ReaderPreferences(context.getSharedPreferences("epub_reader", Context.MODE_PRIVATE)).read(AppTheme.PAPER).pageNumber)
        }
        assertEquals("Off, the text gets the margin back", "12px", js(s, "getComputedStyle(document.body).paddingBottom"))
        // A tap in the middle still brings the bar.
        s.onActivity {
            val target = pages(it)
            val downAt = SystemClock.uptimeMillis()
            fun send(action: Int, elapsed: Long) {
                val input = MotionEvent.obtain(downAt, downAt + elapsed, action, target.width * .5f, target.height * .5f, 0)
                target.dispatchTouchEvent(input); input.recycle()
            }
            send(MotionEvent.ACTION_DOWN, 0); send(MotionEvent.ACTION_UP, 40)
        }
        SystemClock.sleep(800)
        s.onActivity { assertTrue("A tap in the middle shows the bar", readState(it, "showHeader") as Boolean) }
        s.onActivity { invoke(it, "changePageNumber", Boolean::class.javaPrimitiveType!!, true) }
        SystemClock.sleep(400); waitReady(s)
        s.onActivity { setState(it, "showHeader", false) }
        SystemClock.sleep(300)
        s.onActivity { assertNotNull("On again", described(it, "Page ")) }
    }

    /** The strip's slider runs through the whole book: a drag previews the place and lands on release. */
    @Test fun progressSliderPreviewsAndLandsOnRelease() = withBook { s ->
        s.onActivity { setState(it, "showHeader", true) }
        SystemClock.sleep(500)
        var total = 0
        var bounds: androidx.compose.ui.geometry.Rect? = null
        s.onActivity {
            total = readState(it, "bookPages") as Int
            bounds = described(it, "Page slider")?.boundsInWindow
        }
        assertNotNull("The strip has a slider", bounds)
        assertTrue("The book has pages to slide through: $total", total > 3)
        // Drag to about three quarters: the strip previews, the page stays until the finger lifts.
        val slider = bounds!!
        var downAt = 0L
        fun send(action: Int, fraction: Float) = s.onActivity {
            if (action == MotionEvent.ACTION_DOWN) downAt = SystemClock.uptimeMillis()
            val input = MotionEvent.obtain(downAt, SystemClock.uptimeMillis(), action,
                slider.left + slider.width * fraction, slider.center.y, 0)
            it.window.decorView.dispatchTouchEvent(input); input.recycle()
        }
        send(MotionEvent.ACTION_DOWN, .05f)
        listOf(.2f, .45f, .7f, .75f).forEach { send(MotionEvent.ACTION_MOVE, it); SystemClock.sleep(60) }
        SystemClock.sleep(200)
        s.onActivity {
            assertNotNull("Dragging previews a place", stateOf(it, "sliderTarget"))
            assertEquals("The book has not moved yet", 0, chapter(it))
            assertNotNull("The strip shows the place it would land on", described(it, "At page ${(stateOf(it, "sliderTarget") as Int) + 1} of"))
        }
        send(MotionEvent.ACTION_UP, .75f)
        SystemClock.sleep(500); waitReady(s)
        s.onActivity {
            assertNull(stateOf(it, "sliderTarget"))
            assertTrue("Released, the book moves on", chapter(it) >= 1)
        }
        // The ends: the last page of the book and the first.
        s.onActivity { invoke(it, "goToBookPage", Int::class.javaPrimitiveType!!, 10_000) }
        SystemClock.sleep(400); waitReady(s)
        s.onActivity { assertEquals(2, chapter(it)); assertEquals(pages(it).page.lastPage, pages(it).page.pageIndex) }
        s.onActivity { invoke(it, "goToBookPage", Int::class.javaPrimitiveType!!, 0) }
        SystemClock.sleep(400); waitReady(s)
        s.onActivity { assertEquals(0, chapter(it)); assertEquals(0, pages(it).page.pageIndex) }
        // Within the chapter it turns to the page without reloading.
        s.onActivity { invoke(it, "goToBookPage", Int::class.javaPrimitiveType!!, 2) }
        SystemClock.sleep(400); waitReady(s)
        s.onActivity { assertEquals(0, chapter(it)); assertEquals(2, pages(it).page.pageIndex) }
    }

    private fun longPress(s: ActivityScenario<BookReaderActivity>, x: Float, y: Float) {
        var downAt = 0L
        s.onActivity {
            val target = pages(it)
            downAt = SystemClock.uptimeMillis()
            val input = MotionEvent.obtain(downAt, downAt, MotionEvent.ACTION_DOWN, target.width * x, target.height * y, 0)
            target.dispatchTouchEvent(input); input.recycle()
        }
        SystemClock.sleep(android.view.ViewConfiguration.getLongPressTimeout() + 400L)
        s.onActivity {
            val target = pages(it)
            val input = MotionEvent.obtain(downAt, SystemClock.uptimeMillis(), MotionEvent.ACTION_UP, target.width * x, target.height * y, 0)
            target.dispatchTouchEvent(input); input.recycle()
        }
        SystemClock.sleep(500)
    }

    private fun assertLongPressSelectsAParagraph(s: ActivityScenario<BookReaderActivity>, label: String) {
        s.onActivity { pages(it).page.openPage(2) }
        SystemClock.sleep(300); waitReady(s)
        longPress(s, .5f, .45f)
        s.onActivity {
            val picked = stateOf(it, "selectedParagraph")
            assertNotNull("$label: a long press picks a paragraph", picked)
            val text = picked!!.javaClass.getDeclaredMethod("getText").invoke(picked) as String
            assertTrue("$label: the paragraph's text: $text", text.contains("PARAGRAPH-"))
            assertEquals("$label: the page does not turn", 2, pages(it).page.pageIndex)
            assertNotNull("$label: the card shows", described(it, "Selected text from"))
            assertFalse("$label: the bar steps aside", readState(it, "showHeader") as Boolean)
            assertTrue(pages(it).page.settings.javaScriptEnabled)
            assertFalse(pages(it).page.settings.allowFileAccess)
            assertFalse(pages(it).page.settings.allowContentAccess)
            assertTrue(pages(it).page.settings.blockNetworkLoads)
        }
        assertEquals("$label: the paragraph is marked", "1", js(s, "String(CSS.highlights.get('cs-paragraph').size)"))
        assertEquals("$label: WebView's own selection never starts", "", js(s, "String(getSelection())"))
        // Back puts it away, mark and all, and stays in the book.
        s.onActivity { it.onBackPressedDispatcher.onBackPressed() }
        SystemClock.sleep(300)
        s.onActivity {
            assertNull(stateOf(it, "selectedParagraph"))
            assertFalse(it.isFinishing)
        }
        assertEquals("$label: the mark goes", "false", js(s, "String(CSS.highlights.has('cs-paragraph'))"))
        // Turns still work after a selection.
        s.onActivity { invoke(it, "turnPage", Boolean::class.javaPrimitiveType!!, true) }
        waitTurnsDone(s)
        s.onActivity { assertEquals(3, pages(it).page.pageIndex) }
    }

    @Test fun longPressSelectsAParagraph() = withBook { s -> assertLongPressSelectsAParagraph(s, "horizontal") }

    @Test fun verticalLongPressSelectsAParagraph() = withBook(vertical = true) { s ->
        val chromium = Regex("Chrome/(\\d+)").find(verticalDiagnostics(s))?.groupValues?.get(1)?.toIntOrNull() ?: 0
        assumeTrue("Vertical paging needs a current WebView", chromium >= 100)
        assertLongPressSelectsAParagraph(s, "vertical")
    }

    /** Two taps 100 ms apart, sent together so the main thread's other work cannot stretch the gap. */
    private fun doubleTap(s: ActivityScenario<BookReaderActivity>, x: Float, y: Float) {
        s.onActivity {
            val target = pages(it)
            val start = SystemClock.uptimeMillis()
            for (tap in 0..1) {
                val downAt = start + tap * 100L
                fun send(action: Int, elapsed: Long) {
                    val input = MotionEvent.obtain(downAt, downAt + elapsed, action, x, y, 0)
                    target.dispatchTouchEvent(input); input.recycle()
                }
                send(MotionEvent.ACTION_DOWN, 0); send(MotionEvent.ACTION_UP, 30)
            }
        }
        SystemClock.sleep(900)
    }

    /** A double tap on a picture opens it zoomable; on text it does nothing. Back closes it. */
    @Test fun doubleTapOnAPictureOpensItZoomable() = withBook(illustrated = true) { s ->
        // Measured against the visual viewport: WebView's layout viewport can be wider than the screen.
        val box = js(s, "(function(){const r=document.querySelector('img').getBoundingClientRect(),v=visualViewport;" +
            "return [r.left+r.width/2-v.offsetLeft,r.top+r.height/2-v.offsetTop,v.width,v.height,r.width].join(',')})()").split(',').map { it.toFloat() }
        assertTrue("The picture is drawn: $box", box[4] > 0f)
        var x = 0f
        var y = 0f
        s.onActivity { x = pages(it).page.width * .5f; y = box[1] / box[3] * pages(it).page.height; android.util.Log.i("ParityTest", "picture box $box, tap at $x,$y in ${pages(it).page.width}") }
        doubleTap(s, x, y)
        s.onActivity {
            assertNotNull("The picture opens", stateOf(it, "zoomedImage"))
            assertNotNull(described(it, "Zoomed picture"))
            assertEquals("No turn", 0, pages(it).page.pageIndex)
            assertFalse("No bar", readState(it, "showHeader") as Boolean)
        }
        s.onActivity { it.onBackPressedDispatcher.onBackPressed() }
        SystemClock.sleep(300)
        s.onActivity { assertNull("Back closes it", stateOf(it, "zoomedImage")); assertFalse(it.isFinishing) }
        // On text: nothing new.
        s.onActivity { pages(it).page.openPage(2) }
        SystemClock.sleep(300); waitReady(s)
        s.onActivity { x = pages(it).page.width * .5f; y = pages(it).page.height * .5f }
        doubleTap(s, x, y)
        s.onActivity {
            assertNull("A double tap on text opens nothing", stateOf(it, "zoomedImage"))
            assertEquals(2, pages(it).page.pageIndex)
        }
    }

    /**
     * Opt-in with -e parityReview NAME: screenshots of the reader parity work, written by the shell to
     * /data/local/tmp/parity-review/. [wide] mimics the unfolded Fold.
     */
    private fun parityReview(vertical: Boolean, wide: Boolean) {
        val name = InstrumentationRegistry.getArguments().getString("parityReview")
        assumeTrue(name != null)
        withBook(vertical = vertical, wide = wide, illustrated = !vertical) { s ->
            val layout = (if (vertical) "vertical" else "horizontal") + (if (wide) "-wide" else "-narrow")
            // The shell writes the screenshots, so they outlive the test app, which is removed after the run.
            instrumentation.uiAutomation.executeShellCommand("mkdir -p /data/local/tmp/parity-review").close()
            fun hold(what: String) {
                instrumentation.waitForIdleSync(); SystemClock.sleep(900)
                instrumentation.uiAutomation.executeShellCommand("screencap -p /data/local/tmp/parity-review/$name-$layout-$what.png")
                    .use { java.io.FileInputStream(it.fileDescriptor).readBytes() }
                android.util.Log.i("ParityReview", "shot $name-$layout-$what")
            }
            if (wide) setPages(s, com.sblock.cloudshelf.feature.comics.reader.PageSpread.TWO)
            s.onActivity { pages(it).page.openPage(1) }
            SystemClock.sleep(300); waitReady(s)
            hold("number-on")
            s.onActivity { invoke(it, "changePageNumber", Boolean::class.javaPrimitiveType!!, false) }
            SystemClock.sleep(400); waitReady(s)
            hold("number-off")
            s.onActivity { invoke(it, "changePageNumber", Boolean::class.javaPrimitiveType!!, true) }
            SystemClock.sleep(400); waitReady(s)
            s.onActivity { setState(it, "showHeader", true) }
            hold("slider")
            s.onActivity { invoke(it, "setControlsVisible", Boolean::class.javaPrimitiveType!!, true) }
            hold("display")
            s.onActivity { invoke(it, "setControlsVisible", Boolean::class.javaPrimitiveType!!, false) }
            s.onActivity { setState(it, "showHeader", false) }
            longPress(s, if (wide) .4f else .5f, .45f)
            hold("selection")
            s.onActivity { it.onBackPressedDispatcher.onBackPressed() }
            if (!vertical) {
                s.onActivity { goTo(it, 0) }
                waitReady(s)
                val box = js(s, "(function(){const r=document.querySelector('img').getBoundingClientRect(),v=visualViewport;" +
                    "return [r.left+r.width/2-v.offsetLeft,r.top+r.height/2-v.offsetTop,v.width,v.height].join(',')})()").split(',').map { it.toFloat() }
                var x = 0f
                var y = 0f
                s.onActivity { x = pages(it).page.width * (box[0] / box[2]).coerceIn(.38f, .62f); y = box[1] / box[3] * pages(it).page.height; android.util.Log.i("ParityTest", "picture box $box, tap at $x,$y in ${pages(it).page.width}") }
                doubleTap(s, x, y)
                hold("zoomed-picture")
            }
        }
    }

    @Test fun parityReviewHorizontalNarrow() = parityReview(vertical = false, wide = false)

    @Test fun parityReviewHorizontalWide() = parityReview(vertical = false, wide = true)

    @Test fun parityReviewVerticalWide() = parityReview(vertical = true, wide = true)

    @Test fun parityReviewVerticalNarrow() = parityReview(vertical = true, wide = false)
}
