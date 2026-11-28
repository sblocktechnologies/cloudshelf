package com.sblock.cloudshelf.widget

import android.content.Intent
import android.net.Uri
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.espresso.Espresso.onIdle
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.ComicReaderActivity
import com.sblock.cloudshelf.MainActivity
import com.sblock.cloudshelf.data.local.ComicEntity
import com.sblock.cloudshelf.data.local.LibraryEntity
import com.sblock.cloudshelf.data.local.MediaFileEntity
import com.sblock.cloudshelf.data.local.MediaItemEntity
import java.io.File
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class RecentlyOpenedWidgetLaunchTest {
    @Test
    fun recentComicTargetLaunchesReaderInsteadOfDetailPage() {
        val context = ApplicationProvider.getApplicationContext<CloudShelfApplication>()
        val id = "widget-direct-comic-${System.nanoTime()}"
        val libraryId = "widget-direct-library"
        val source = File(context.cacheDir, "$id.cbz").apply { writeBytes(byteArrayOf(0x50, 0x4b)) }
        runBlocking {
            val dao = context.database.catalogDao()
            dao.putLibraries(listOf(LibraryEntity(libraryId, "Widget fixture", "comic")))
            dao.putItems(listOf(MediaItemEntity(id, libraryId, "comic", "Widget comic", "Widget comic", null, null, null, null)))
            dao.putFiles(
                listOf(
                    MediaFileEntity(
                        id = "$id-file",
                        itemId = id,
                        role = "primary",
                        ordinal = 0,
                        relativePath = source.name,
                        name = source.name,
                        mediaType = "application/vnd.comicbook+zip",
                        size = source.length(),
                        sha256 = "0".repeat(64),
                        contentUrl = "https://example.invalid/$id.cbz",
                        localUri = Uri.fromFile(source).toString(),
                    ),
                ),
            )
            dao.putComics(listOf(ComicEntity(id, null, null, null, null, null, null, "ltr", "")))
        }

        val intent = Intent(context, MainActivity::class.java)
            .putExtra(EXTRA_WIDGET_ITEM_ID, id)
            .setData(Uri.parse("cloudshelf://recent/$id"))
        ActivityScenario.launch<MainActivity>(intent).use {
            onIdle()
            val instrumentation = InstrumentationRegistry.getInstrumentation()
            val openedReader = waitUntil(8_000) {
                instrumentation.runOnMainSync {
                    resumedActivityIsComicReader = ActivityLifecycleMonitorRegistry.getInstance()
                        .getActivitiesInStage(Stage.RESUMED)
                        .any { activity -> activity is ComicReaderActivity }
                }
                resumedActivityIsComicReader
            }
            assertTrue("Widget target did not launch ComicReaderActivity", openedReader)
        }
    }

    private fun waitUntil(timeoutMs: Long, condition: () -> Boolean): Boolean {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            if (condition()) return true
            Thread.sleep(100)
        }
        return condition()
    }

    private var resumedActivityIsComicReader = false
}
