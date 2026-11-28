package com.sblock.cloudshelf.feature.comics.reader.document

import android.content.Context
import android.graphics.Bitmap
import androidx.test.core.app.ApplicationProvider
import androidx.exifinterface.media.ExifInterface
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.sblock.cloudshelf.feature.comics.reader.render.PreviewKey
import com.sblock.cloudshelf.feature.comics.reader.render.PreviewRenderer
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

@RunWith(AndroidJUnit4::class)
class CbzDocumentRenderTest {
    @Test fun previewIsViewportSampledAndVisibleLeaseSurvivesMemoryTrim() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val source = context.cacheDir.resolve("render-source-${System.nanoTime()}.png")
        Bitmap.createBitmap(2400, 3600, Bitmap.Config.ARGB_8888).useBitmap { bitmap ->
            FileOutputStream(source).use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        }
        val archive = context.cacheDir.resolve("render-${System.nanoTime()}.cbz")
        ZipOutputStream(FileOutputStream(archive)).use { output ->
            output.putNextEntry(ZipEntry("page.png"))
            source.inputStream().use { it.copyTo(output) }
            output.closeEntry()
        }
        val sha = MessageDigest.getInstance("SHA-256").digest(archive.readBytes()).joinToString("") { "%02x".format(it.toInt() and 0xff) }
        val renderer = PreviewRenderer(16L * 1024 * 1024)
        CbzDocument(DocumentRevision("comic", sha, 1), archive, context.cacheDir.resolve("reader-render-test"), renderer).use { document ->
            val result = document.render(RenderRequest(0, 400, 600))
            assertTrue(result.bitmap.value.width <= 600)
            assertTrue(result.bitmap.value.height <= 900)
            renderer.onTrimMemory(android.content.ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW)
            assertFalse(result.bitmap.value.isRecycled)
            result.bitmap.close()
            assertTrue(result.bitmap.value.isRecycled)
        }
    }

    @Test fun exifOrientationAndZoomDetailStayInsideSharedLeaseBudget() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val source = context.cacheDir.resolve("exif-${System.nanoTime()}.jpg")
        Bitmap.createBitmap(400, 800, Bitmap.Config.ARGB_8888).useBitmap { bitmap ->
            FileOutputStream(source).use { bitmap.compress(Bitmap.CompressFormat.JPEG, 95, it) }
        }
        ExifInterface(source).apply {
            setAttribute(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_ROTATE_90.toString())
            saveAttributes()
        }
        val renderer = PreviewRenderer(8L * 1024 * 1024)
        val fit = renderer.render(PreviewKey("exif"), source, 100, 100)
        val detail = renderer.render(PreviewKey("exif"), source, 800, 800)
        assertTrue(fit.value.width > fit.value.height)
        assertTrue(detail.value.width >= fit.value.width)
        assertTrue(renderer.residentBytes <= 8L * 1024 * 1024)
        assertFalse(fit.value.isRecycled)
        fit.close()
        detail.close()
        renderer.clear()
        source.delete()
        Unit
    }

    private inline fun Bitmap.useBitmap(block: (Bitmap) -> Unit) {
        try { block(this) } finally { recycle() }
    }
}
