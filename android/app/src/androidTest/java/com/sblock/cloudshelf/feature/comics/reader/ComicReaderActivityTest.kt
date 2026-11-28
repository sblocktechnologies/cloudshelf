package com.sblock.cloudshelf.feature.comics.reader

import android.content.Context
import android.content.Intent
import android.content.pm.ActivityInfo
import android.graphics.Bitmap
import android.graphics.pdf.PdfDocument as PlatformPdfDocument
import android.net.Uri
import android.view.InputDevice
import android.view.KeyEvent
import android.view.WindowManager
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
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeNotNull
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayOutputStream
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

@RunWith(AndroidJUnit4::class)
class ComicReaderActivityTest {
    @Test fun attachedSonyControllerMetadataAndMappedShouldersDriveReader() = runBlocking {
        var controller: InputDevice? = null
        for (deviceId in InputDevice.getDeviceIds()) {
            val candidate = InputDevice.getDevice(deviceId) ?: continue
            if (candidate.vendorId == 1356 && candidate.productId == 1476) {
                controller = candidate
                break
            }
        }
        assumeNotNull(controller)
        val attached = requireNotNull(controller)
        assertEquals("Wireless Controller", attached.name)
        assertTrue(attached.supportsSource(InputDevice.SOURCE_GAMEPAD))
        assertTrue(attached.supportsSource(InputDevice.SOURCE_JOYSTICK))

        val context = ApplicationProvider.getApplicationContext<Context>()
        val app = context.applicationContext as CloudShelfApplication
        app.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE).edit().putString("reader_default_mode", ReaderMode.PAGE.name).remove("reader_pages").commit()
        val itemId = "native-controller-${System.nanoTime()}"
        val archive = context.cacheDir.resolve("$itemId.cbz")
        ZipOutputStream(FileOutputStream(archive)).use { zip ->
            repeat(2) { index ->
                val bytes = ByteArrayOutputStream().use { output ->
                    val bitmap = Bitmap.createBitmap(20, 30, Bitmap.Config.ARGB_8888)
                    try { bitmap.compress(Bitmap.CompressFormat.PNG, 100, output) } finally { bitmap.recycle() }
                    output.toByteArray()
                }
                zip.putNextEntry(ZipEntry("page-$index.png")); zip.write(bytes); zip.closeEntry()
            }
        }
        val sha = MessageDigest.getInstance("SHA-256").digest(archive.readBytes()).joinToString("") { "%02x".format(it.toInt() and 0xff) }
        app.database.catalogDao().apply {
            putLibraries(listOf(LibraryEntity("native-controller-library", "Controller", "comic")))
            putItems(listOf(MediaItemEntity(itemId, "native-controller-library", "comic", "Controller Comic", "Controller Comic", null, null, null, null)))
            putFiles(listOf(MediaFileEntity("native-controller-file-$itemId", itemId, "primary", 0, archive.name, archive.name, "application/vnd.comicbook+zip", archive.length(), sha, "http://127.0.0.1/unreachable", Uri.fromFile(archive).toString())))
        }
        val intent = Intent(context, ComicReaderActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            putExtra(ComicReaderActivity.EXTRA_ITEM_ID, itemId)
        }
        ActivityScenario.launch<ComicReaderActivity>(intent).use { scenario ->
            awaitPage(scenario, 0, ReaderMode.PAGE)
            scenario.onActivity { it.dispatchKeyEvent(controllerKey(attached, KeyEvent.KEYCODE_BUTTON_R1)) }
            awaitPage(scenario, 1, ReaderMode.PAGE)
            scenario.onActivity { it.dispatchKeyEvent(controllerKey(attached, KeyEvent.KEYCODE_BUTTON_L1)) }
            awaitPage(scenario, 0, ReaderMode.PAGE)
        }
        archive.delete()
        Unit
    }

    @Test fun inFlightPdfRevisionChangeReopensDownloadForCurrentSha() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val app = context.applicationContext as CloudShelfApplication
        val itemId = "native-pdf-revision-${System.nanoTime()}"
        val library = LibraryEntity("native-pdf-revision-library", "Native PDFs", "comic")
        val item = MediaItemEntity(itemId, library.id, "comic", "Changing PDF", "Changing PDF", null, null, null, null, "DOWNLOADING", 0.5f)
        fun file(sha: String) = MediaFileEntity("native-pdf-revision-file", itemId, "primary", 0, "comic.pdf", "comic.pdf", "application/pdf", 100, sha, "http://127.0.0.1/unreachable")
        val firstSha = "a".repeat(64)
        val secondSha = "b".repeat(64)
        app.database.catalogDao().apply {
            putLibraries(listOf(library)); putItems(listOf(item)); putFiles(listOf(file(firstSha)))
        }
        val intent = Intent(context, ComicReaderActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            putExtra(ComicReaderActivity.EXTRA_ITEM_ID, itemId)
        }
        ActivityScenario.launch<ComicReaderActivity>(intent).use { scenario ->
            awaitDownloadRequired(scenario, firstSha)
            app.database.catalogDao().replaceLibrary(
                library,
                listOf(item.copy(downloadState = "REMOTE", downloadProgress = 0f)),
                listOf(file(secondSha)),
                emptyList(), emptyList(), emptyList(), emptyList(),
            )
            awaitDownloadRequired(scenario, secondSha)
        }
    }

    @Test fun verifiedPdfSupportsModesRecreationAndOfflineColdReopen() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val app = context.applicationContext as CloudShelfApplication
        app.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE).edit().putString("reader_default_mode", ReaderMode.PAGE.name).remove("reader_pages").commit()
        val itemId = "native-pdf-${System.nanoTime()}"
        val pdf = context.filesDir.resolve("comics/$itemId.pdf").also { it.parentFile?.mkdirs() }
        val platform = PlatformPdfDocument()
        try {
            listOf(300 to 500, 600 to 300, 300 to 500).forEachIndexed { index, size ->
                val page = platform.startPage(PlatformPdfDocument.PageInfo.Builder(size.first, size.second, index + 1).create())
                platform.finishPage(page)
            }
            FileOutputStream(pdf).use(platform::writeTo)
        } finally { platform.close() }
        val sha = MessageDigest.getInstance("SHA-256").digest(pdf.readBytes()).joinToString("") { "%02x".format(it.toInt() and 0xff) }
        app.database.catalogDao().apply {
            putLibraries(listOf(LibraryEntity("native-pdf-library", "Native PDFs", "comic")))
            putItems(listOf(MediaItemEntity(itemId, "native-pdf-library", "comic", "PDF Comic", "PDF Comic", null, null, null, null, "CACHED", 1f)))
            putFiles(listOf(MediaFileEntity("native-pdf-file-$itemId", itemId, "primary", 0, pdf.name, pdf.name, "application/pdf", pdf.length(), sha, "http://127.0.0.1/unreachable", Uri.fromFile(pdf).toString())))
        }
        val intent = Intent(context, ComicReaderActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            putExtra(ComicReaderActivity.EXTRA_ITEM_ID, itemId)
        }
        ActivityScenario.launch<ComicReaderActivity>(intent).use { scenario ->
            awaitPage(scenario, 0, ReaderMode.PAGE)
            for (mode in ReaderMode.entries) {
                scenario.onActivity { it.setNativeReaderModeForTest(mode) }
                awaitPage(scenario, 0, mode)
            }
            scenario.onActivity {
                it.setNativeReaderModeForTest(ReaderMode.PAGE)
                it.moveNativeReaderForTest(1)
            }
            awaitPage(scenario, 1, ReaderMode.PAGE)
            scenario.recreate()
            awaitPage(scenario, 1, ReaderMode.PAGE)
        }
        ActivityScenario.launch<ComicReaderActivity>(intent).use { scenario -> awaitPage(scenario, 1, ReaderMode.PAGE) }
        pdf.delete()
        Unit
    }

    @Test fun modesInputZoomAndRecreationPreserveLogicalLocator() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val app = context.applicationContext as CloudShelfApplication
        app.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE).edit().putString("reader_default_mode", ReaderMode.PAGE.name).remove("reader_pages").commit()
        val itemId = "native-lifecycle-${System.nanoTime()}"
        val archive = context.cacheDir.resolve("$itemId.cbz")
        ZipOutputStream(FileOutputStream(archive)).use { zip ->
            repeat(5) { index ->
                val bytes = ByteArrayOutputStream().use { output ->
                    val bitmap = Bitmap.createBitmap(20 + index, 30, Bitmap.Config.ARGB_8888)
                    try { bitmap.compress(Bitmap.CompressFormat.PNG, 100, output) } finally { bitmap.recycle() }
                    output.toByteArray()
                }
                zip.putNextEntry(ZipEntry("page-$index.png")); zip.write(bytes); zip.closeEntry()
            }
        }
        val sha = MessageDigest.getInstance("SHA-256").digest(archive.readBytes()).joinToString("") { "%02x".format(it.toInt() and 0xff) }
        app.database.catalogDao().apply {
            putLibraries(listOf(LibraryEntity("native-test-library", "Native Test", "comic")))
            putItems(listOf(MediaItemEntity(itemId, "native-test-library", "comic", "Comic", "Comic", null, null, null, null)))
            putFiles(listOf(MediaFileEntity("native-test-file-$itemId", itemId, "primary", 0, archive.name, archive.name, "application/vnd.comicbook+zip", archive.length(), sha, "http://127.0.0.1/unreachable", Uri.fromFile(archive).toString())))
        }
        val intent = Intent(context, ComicReaderActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            putExtra(ComicReaderActivity.EXTRA_ITEM_ID, itemId)
        }
        ActivityScenario.launch<ComicReaderActivity>(intent).use { scenario ->
            awaitPage(scenario, 0, ReaderMode.PAGE)
            lateinit var activity: ComicReaderActivity
            scenario.onActivity {
                activity = it
                assertTrue(it.window.attributes.flags and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0)
            }
            scenario.moveToState(androidx.lifecycle.Lifecycle.State.CREATED)
            InstrumentationRegistry.getInstrumentation().runOnMainSync {
                assertFalse(activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0)
            }
            scenario.moveToState(androidx.lifecycle.Lifecycle.State.RESUMED)
            scenario.onActivity { assertTrue(it.window.attributes.flags and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0) }
            for (mode in ReaderMode.entries) {
                scenario.onActivity { it.setNativeReaderModeForTest(mode) }
                awaitPage(scenario, 0, mode)
            }
            scenario.onActivity {
                it.setNativeReaderModeForTest(ReaderMode.PAGE)
                repeat(4) { _ -> it.moveNativeReaderForTest(1) }
                val requested = it.nativeReaderStateForTest() as NativeReaderUiState.Page
                assertEquals(4, requested.pageIndex)
                assertTrue(requested.isRendering)
            }
            awaitPage(scenario, 4, ReaderMode.PAGE)
            scenario.onActivity { repeat(4) { _ -> it.moveNativeReaderForTest(-1) } }
            awaitPage(scenario, 0, ReaderMode.PAGE)
            // The reader opens with its header put away. With the header showing, the D-pad moves
            // through its buttons instead of turning the page.
            scenario.onActivity {
                it.toggleNativeReaderChromeForTest()
                it.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_DPAD_RIGHT))
            }
            awaitPage(scenario, 0, ReaderMode.PAGE)
            scenario.onActivity {
                it.toggleNativeReaderChromeForTest()
                it.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_DPAD_RIGHT))
            }
            awaitPage(scenario, 1, ReaderMode.PAGE)
            scenario.onActivity {
                it.dispatchKeyEvent(KeyEvent(0L, 0L, KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_DPAD_RIGHT, 1))
            }
            awaitPage(scenario, 1, ReaderMode.PAGE)
            scenario.onActivity {
                it.setNativeReaderZoomForTest(2.5f)
                it.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_DPAD_RIGHT))
            }
            awaitPage(scenario, 1, ReaderMode.PAGE, 2.5f)
            scenario.onActivity {
                it.onBackPressedDispatcher.onBackPressed()
                assertFalse(it.isFinishing)
                // Two pages is the setting that replaced the Spread layout.
                it.setNativeReaderPagesForTest(PageSpread.TWO)
            }
            awaitPage(scenario, 1, ReaderMode.PAGE)
            var spreadExpected = 2
            scenario.onActivity {
                val page = it.nativeReaderStateForTest() as NativeReaderUiState.Page
                spreadExpected = if (page.layout.showTwoPages) 3 else 2
                it.moveNativeReaderForTest(1)
            }
            awaitPage(scenario, spreadExpected, ReaderMode.PAGE)
            scenario.onActivity { it.setNativeReaderModeForTest(ReaderMode.MANGA) }
            awaitPage(scenario, spreadExpected, ReaderMode.MANGA)
            var mangaExpected = spreadExpected + 1
            scenario.onActivity {
                val page = it.nativeReaderStateForTest() as NativeReaderUiState.Page
                mangaExpected = if (page.layout.showTwoPages) 4 else spreadExpected + 1
                it.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_DPAD_LEFT))
                it.setNativeReaderZoomForTest(2.5f)
            }
            awaitPage(scenario, mangaExpected, ReaderMode.MANGA, 2.5f)
            // Turn the device itself. The reader follows the device's rotation (its saved preference), so a
            // requested orientation would be undone the next time the screen is recreated.
            val automation = InstrumentationRegistry.getInstrumentation().uiAutomation
            automation.setRotation(android.app.UiAutomation.ROTATION_FREEZE_90)
            try {
                awaitTwoPageLayout(scenario)
                awaitPage(scenario, mangaExpected, ReaderMode.MANGA, 2.5f)
                scenario.recreate()
                awaitTwoPageLayout(scenario)
                awaitPage(scenario, mangaExpected, ReaderMode.MANGA, 2.5f)
                scenario.onActivity {
                    it.onTrimMemory(android.content.ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW)
                    val page = it.nativeReaderStateForTest() as NativeReaderUiState.Page
                    assertTrue(page.pages.all { rendered -> !rendered.bitmap.value.isRecycled })
                    assertTrue(page.layout.showTwoPages)
                    it.setNativeReaderZoomForTest(1f)
                    it.moveNativeReaderForTest(1)
                }
                awaitPage(scenario, 4, ReaderMode.MANGA)
                scenario.onActivity {
                    val page = it.nativeReaderStateForTest() as NativeReaderUiState.Page
                    assertEquals(1, page.pages.single().regionIndex)
                }
            } finally {
                automation.setRotation(android.app.UiAutomation.ROTATION_FREEZE_0)
                automation.setRotation(android.app.UiAutomation.ROTATION_UNFREEZE)
            }
        }
        ActivityScenario.launch<ComicReaderActivity>(intent).use { cold ->
            awaitPage(cold, 4, ReaderMode.MANGA, 1f)
        }
        archive.delete()
        Unit
    }

    @Test fun heldTurnShowsTheNextPageUnderneathAndSavesOnlyWhereItLands() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val app = context.applicationContext as CloudShelfApplication
        app.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE).edit()
            .putString("reader_default_mode", ReaderMode.PAGE.name).putString("reader_pages", PageSpread.ONE.name).commit()
        val (itemId, archive, intent) = comic("native-held-turn", pages = 6, width = 200, height = 300)
        val sha = sha256(archive)
        ActivityScenario.launch<ComicReaderActivity>(intent).use { scenario ->
            awaitPage(scenario, 0, ReaderMode.PAGE)
            // Nothing lies before the first page, so a drag that way does not lift it.
            scenario.onActivity { assertFalse(it.beginNativeDragTurnForTest(false)) }
            // The finger lifts the page: the next page is drawn at once, under the sheet.
            scenario.onActivity { assertTrue(it.beginNativeDragTurnForTest(true)) }
            awaitPage(scenario, 1, ReaderMode.PAGE)
            // One turn at a time: a second drag waits for the first to settle.
            scenario.onActivity { assertFalse(it.beginNativeDragTurnForTest(true)) }
            // Held past the one-second save delay, the place is still the page the turn started from.
            Thread.sleep(1_600)
            assertEquals(0, app.database.readerProgressDao().progress(itemId, sha)?.pageIndex)
            // Let go short of the threshold: the page falls back.
            scenario.onActivity { it.endNativeDragTurnForTest(false) }
            awaitPage(scenario, 0, ReaderMode.PAGE)
            // Now a turn that lands is saved.
            scenario.onActivity { assertTrue(it.beginNativeDragTurnForTest(true)) }
            awaitPage(scenario, 1, ReaderMode.PAGE)
            scenario.onActivity { it.endNativeDragTurnForTest(true) }
            awaitPage(scenario, 1, ReaderMode.PAGE)
            Thread.sleep(1_600)
            assertEquals(1, app.database.readerProgressDao().progress(itemId, sha)?.pageIndex)
            // A key or tap while a turn is held lets the held turn land and then turns on from there.
            scenario.onActivity {
                assertTrue(it.beginNativeDragTurnForTest(true))
                it.moveNativeReaderForTest(1)
            }
            awaitPage(scenario, 3, ReaderMode.PAGE)
            // Zoomed in, a drag pans the page; it never lifts it.
            scenario.onActivity {
                it.setNativeReaderZoomForTest(2.5f)
                assertFalse(it.beginNativeDragTurnForTest(true))
            }
            awaitPage(scenario, 3, ReaderMode.PAGE, 2.5f)
            // Vertical layout scrolls; it never curls.
            scenario.onActivity {
                it.setNativeReaderZoomForTest(1f)
                it.setNativeReaderModeForTest(ReaderMode.SCROLL)
                assertFalse(it.beginNativeDragTurnForTest(true))
            }
        }
        app.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE).edit()
            .putString("reader_default_mode", ReaderMode.PAGE.name).remove("reader_pages").commit()
        archive.delete()
        Unit
    }

    @Test fun comicsKnowTheirPageShapeAndFollowThePagesSetting() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val app = context.applicationContext as CloudShelfApplication
        // An install from before the setting, with Spread chosen: it opens as Page with two pages.
        app.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE).edit()
            .putString("reader_default_mode", "SPREAD").remove("reader_pages").commit()
        val (_, archive, intent) = comic("native-pages", pages = 6, width = 200, height = 300)
        val automation = InstrumentationRegistry.getInstrumentation().uiAutomation
        ActivityScenario.launch<ComicReaderActivity>(intent).use { scenario ->
            awaitPage(scenario, 0, ReaderMode.PAGE)
            automation.setRotation(android.app.UiAutomation.ROTATION_FREEZE_90)
            try {
                awaitLayout(scenario, twoPages = true, PageSpread.TWO)
                // Auto: a portrait comic page fits twice across a landscape screen at full height, which
                // the reader can only tell because it reads the page shape from the comic's images.
                scenario.onActivity { it.setNativeReaderPagesForTest(PageSpread.AUTO) }
                awaitLayout(scenario, twoPages = true, PageSpread.AUTO)
                scenario.onActivity {
                    val page = it.nativeReaderStateForTest() as NativeReaderUiState.Page
                    assertEquals(listOf(0, 1), page.pages.map { rendered -> rendered.pageIndex }.sorted())
                    // Facing pages meet at the spine.
                    assertEquals(page.layout.contentRegions[0].right, page.layout.contentRegions[1].left)
                }
                scenario.onActivity { it.setNativeReaderPagesForTest(PageSpread.ONE) }
                awaitLayout(scenario, twoPages = false, PageSpread.ONE)
                scenario.onActivity {
                    it.setNativeReaderModeForTest(ReaderMode.MANGA)
                    it.setNativeReaderPagesForTest(PageSpread.TWO)
                }
                awaitLayout(scenario, twoPages = true, PageSpread.TWO)
                scenario.onActivity {
                    // Manga puts the first page on the right.
                    val page = it.nativeReaderStateForTest() as NativeReaderUiState.Page
                    assertEquals(0, page.pages.single { rendered -> rendered.regionIndex == 1 }.pageIndex)
                }
            } finally {
                automation.setRotation(android.app.UiAutomation.ROTATION_FREEZE_0)
                automation.setRotation(android.app.UiAutomation.ROTATION_UNFREEZE)
            }
            // Upright the screen has no room for two, so the reader shows one whatever the setting.
            awaitLayout(scenario, twoPages = false, PageSpread.TWO)
        }
        val saved = app.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE)
        assertEquals("TWO", saved.getString("reader_pages", null))
        saved.edit().putString("reader_default_mode", ReaderMode.PAGE.name).remove("reader_pages").commit()
        archive.delete()
        Unit
    }

    private data class TestComic(val itemId: String, val archive: java.io.File, val intent: Intent)

    /** A local CBZ of plain pages in the catalog, and the intent that opens it. */
    private suspend fun comic(prefix: String, pages: Int, width: Int, height: Int): TestComic {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val app = context.applicationContext as CloudShelfApplication
        val itemId = prefix + "-" + System.nanoTime()
        val archive = context.cacheDir.resolve("$itemId.cbz")
        ZipOutputStream(FileOutputStream(archive)).use { zip ->
            repeat(pages) { index ->
                val bytes = ByteArrayOutputStream().use { output ->
                    val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                    bitmap.eraseColor(android.graphics.Color.rgb((40 * index) % 256, 120, 200))
                    try { bitmap.compress(Bitmap.CompressFormat.PNG, 100, output) } finally { bitmap.recycle() }
                    output.toByteArray()
                }
                zip.putNextEntry(ZipEntry("page-$index.png")); zip.write(bytes); zip.closeEntry()
            }
        }
        val library = prefix + "-library"
        app.database.catalogDao().apply {
            putLibraries(listOf(LibraryEntity(library, "Native Test", "comic")))
            putItems(listOf(MediaItemEntity(itemId, library, "comic", "Comic", "Comic", null, null, null, null)))
            putFiles(listOf(MediaFileEntity("file-$itemId", itemId, "primary", 0, archive.name, archive.name, "application/vnd.comicbook+zip", archive.length(), sha256(archive), "http://127.0.0.1/unreachable", Uri.fromFile(archive).toString())))
        }
        val intent = Intent(context, ComicReaderActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            putExtra(ComicReaderActivity.EXTRA_ITEM_ID, itemId)
        }
        return TestComic(itemId, archive, intent)
    }

    private fun sha256(file: java.io.File): String =
        MessageDigest.getInstance("SHA-256").digest(file.readBytes()).joinToString("") { "%02x".format(it.toInt() and 0xff) }

    private fun awaitLayout(scenario: ActivityScenario<ComicReaderActivity>, twoPages: Boolean, pages: PageSpread) {
        var layout = ""
        repeat(200) {
            var matched = false
            scenario.onActivity { activity ->
                val page = activity.nativeReaderStateForTest() as? NativeReaderUiState.Page
                matched = page?.layout?.showTwoPages == twoPages && page.layout.pages == pages && !page.isRendering &&
                    page.pages.size == (if (twoPages) 2 else 1)
                layout = "${page?.layout} pages=${page?.pages?.map { it.pageIndex }} in ${activity.window.decorView.width}x${activity.window.decorView.height}"
            }
            if (matched) return
            Thread.sleep(50)
        }
        throw AssertionError("expected twoPages=$twoPages with $pages: $layout")
    }

    private fun controllerKey(device: InputDevice, keyCode: Int): KeyEvent = KeyEvent(
        android.os.SystemClock.uptimeMillis(), android.os.SystemClock.uptimeMillis(),
        KeyEvent.ACTION_DOWN, keyCode, 0, 0, device.id, 0, KeyEvent.FLAG_FROM_SYSTEM, InputDevice.SOURCE_GAMEPAD,
    )

    private fun awaitDownloadRequired(scenario: ActivityScenario<ComicReaderActivity>, sha: String) {
        repeat(160) {
            var state: NativeReaderUiState? = null
            scenario.onActivity { state = it.nativeReaderStateForTest() }
            if ((state as? NativeReaderUiState.DownloadRequired)?.expectedSha256 == sha) return
            Thread.sleep(50)
        }
        var state: NativeReaderUiState? = null
        scenario.onActivity { state = it.nativeReaderStateForTest() }
        assertEquals("reader did not reopen current download revision; state=$state", sha, (state as? NativeReaderUiState.DownloadRequired)?.expectedSha256)
    }

    private fun awaitTwoPageLayout(scenario: ActivityScenario<ComicReaderActivity>) {
        var layout = ""
        repeat(160) {
            var twoPages = false
            scenario.onActivity { activity ->
                val page = activity.nativeReaderStateForTest() as? NativeReaderUiState.Page
                twoPages = page?.layout?.showTwoPages == true && page.isRendering == false
                layout = "${page?.layout} in ${activity.window.decorView.width}x${activity.window.decorView.height}"
            }
            if (twoPages) return
            Thread.sleep(50)
        }
        throw AssertionError("landscape must show two pages: $layout")
    }

    private fun awaitPage(
        scenario: ActivityScenario<ComicReaderActivity>,
        expected: Int,
        mode: ReaderMode,
        zoom: Float = 1f,
    ) {
        repeat(160) {
            var page: NativeReaderUiState.Page? = null
            scenario.onActivity { activity -> page = activity.nativeReaderStateForTest() as? NativeReaderUiState.Page }
            if (page?.pageIndex == expected && page?.reader?.mode == mode && page?.layout?.selectedMode == mode &&
                page?.zoom?.scale == zoom && page?.isRendering == false
            ) return
            Thread.sleep(50)
        }
        var state: NativeReaderUiState? = null
        scenario.onActivity { state = it.nativeReaderStateForTest() }
        val page = state as? NativeReaderUiState.Page
        assertEquals("reader did not reach expected state; state=$state", expected, page?.pageIndex)
        assertEquals(mode, page?.reader?.mode)
        assertEquals(zoom, page?.zoom?.scale)
    }
}
