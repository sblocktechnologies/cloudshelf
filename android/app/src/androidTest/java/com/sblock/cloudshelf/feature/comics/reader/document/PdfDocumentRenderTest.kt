package com.sblock.cloudshelf.feature.comics.reader.document

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Paint
import android.graphics.pdf.PdfDocument as PlatformPdfDocument
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.sblock.cloudshelf.feature.comics.reader.render.PreviewRenderer
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.io.FileOutputStream

@RunWith(AndroidJUnit4::class)
class PdfDocumentRenderTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()

    @Test fun validMixedOrientationPdfRendersThroughSharedBudget() = runBlocking {
        val file = context.cacheDir.resolve("mixed-${System.nanoTime()}.pdf")
        createPdf(file, listOf(300 to 500, 600 to 300))
        val renderer = PreviewRenderer(16L * 1024 * 1024)
        PdfDocument(DocumentRevision("pdf", "a".repeat(64), 1), file, renderer).use { document ->
            assertEquals(2, document.pageCount)
            val portrait = document.render(RenderRequest(0, 600, 600))
            val landscape = document.render(RenderRequest(1, 600, 600))
            assertTrue(portrait.bitmap.value.height > portrait.bitmap.value.width)
            assertTrue(landscape.bitmap.value.width > landscape.bitmap.value.height)
            assertTrue(renderer.residentBytes <= 16L * 1024 * 1024)
            portrait.bitmap.close()
            landscape.bitmap.close()
        }
        renderer.clear()
        file.delete()
        Unit
    }

    @Test fun encryptTokenInCommentDoesNotRejectValidPdf() {
        val file = context.cacheDir.resolve("encrypt-comment-${System.nanoTime()}.pdf")
        createPdf(file, listOf(200 to 300))
        file.appendText("\n% harmless /Encrypt token in a comment\n", Charsets.ISO_8859_1)
        PdfDocument(DocumentRevision("pdf-comment", "c".repeat(64), 1), file, PreviewRenderer(4L * 1024 * 1024)).use {
            assertEquals(1, it.pageCount)
        }
        file.delete()
    }

    @Test fun failedRendererConstructionDoesNotLeakDescriptor() {
        val file = context.cacheDir.resolve("open-failure-${System.nanoTime()}.pdf")
        createPdf(file, listOf(100 to 100))
        val before = File("/proc/self/fd").list()?.size ?: 0
        repeat(20) {
            try {
                PdfDocument(DocumentRevision("pdf", "d".repeat(64), 1), file, PreviewRenderer(4L * 1024 * 1024)) {
                    throw java.io.IOException("injected renderer open failure")
                }
                throw AssertionError("Expected PDF rejection")
            } catch (error: ComicDocumentException.Corrupt) {
                assertTrue(error.message!!.contains("corrupt", true))
            }
        }
        val after = File("/proc/self/fd").list()?.size ?: 0
        assertTrue("before=$before after=$after", after <= before + 2)
        file.delete()
    }

    @Test fun failedRenderRecyclesAllocatedBitmap() {
        var allocated: Bitmap? = null
        try {
            PdfDocument.renderBitmap(100, 100) {
                allocated = it
                throw IllegalStateException("render failed")
            }
            throw AssertionError("Expected render failure")
        } catch (_: IllegalStateException) {
            assertTrue(allocated!!.isRecycled)
        }
    }

    @Test fun malformedProtectedAndZeroPagePdfsAreRejectedTruthfully() {
        val malformed = context.cacheDir.resolve("malformed-${System.nanoTime()}.pdf").apply { writeText("not a pdf") }
        assertRejected(malformed, "corrupt")
        val protected = context.cacheDir.resolve("protected-${System.nanoTime()}.pdf")
        writeProtectedPdf(protected)
        assertRejected(protected, "Password-protected")

        val empty = context.cacheDir.resolve("empty-${System.nanoTime()}.pdf")
        writeZeroPagePdf(empty)
        assertRejected(empty, "pages")
        malformed.delete()
        protected.delete()
        empty.delete()
    }

    private fun assertRejected(file: File, expected: String) {
        try {
            PdfDocument(DocumentRevision("pdf", "b".repeat(64), 1), file, PreviewRenderer(4L * 1024 * 1024))
            throw AssertionError("Expected PDF rejection")
        } catch (error: ComicDocumentException) {
            assertTrue("message=${error.message}", error.message!!.contains(expected, true))
        }
    }

    private fun writeProtectedPdf(file: File) {
        val objects = listOf(
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 300] /Resources << >> >>",
            "<< /Filter /Standard /V 1 /R 2 /Length 40 /O <0000000000000000000000000000000000000000000000000000000000000000> /U <1111111111111111111111111111111111111111111111111111111111111111> /P -4 >>",
        )
        val output = StringBuilder("%PDF-1.4\n")
        val offsets = objects.mapIndexed { index, body ->
            output.length.also { output.append("${index + 1} 0 obj\n$body\nendobj\n") }
        }
        val xrefOffset = output.length
        output.append("xref\n0 5\n0000000000 65535 f \n")
        offsets.forEach { output.append("%010d 00000 n \n".format(it)) }
        output.append("trailer\n<< /Size 5 /Root 1 0 R /Encrypt 4 0 R /ID [<0123456789abcdef0123456789abcdef><0123456789abcdef0123456789abcdef>] >>\n")
        output.append("startxref\n$xrefOffset\n%%EOF\n")
        file.writeText(output.toString(), Charsets.ISO_8859_1)
    }

    private fun writeZeroPagePdf(file: File) {
        val header = "%PDF-1.4\n"
        val first = "1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n"
        val second = "2 0 obj\n<< /Type /Pages /Kids [] /Count 0 >>\nendobj\n"
        val firstOffset = header.toByteArray().size
        val secondOffset = firstOffset + first.toByteArray().size
        val xrefOffset = secondOffset + second.toByteArray().size
        val xref = "xref\n0 3\n0000000000 65535 f \n%010d 00000 n \n%010d 00000 n \n".format(firstOffset, secondOffset)
        val trailer = "trailer\n<< /Size 3 /Root 1 0 R >>\nstartxref\n$xrefOffset\n%%EOF\n"
        file.writeText(header + first + second + xref + trailer, Charsets.ISO_8859_1)
    }

    private fun createPdf(file: File, sizes: List<Pair<Int, Int>>) {
        val document = PlatformPdfDocument()
        try {
            sizes.forEachIndexed { index, (width, height) ->
                val page = document.startPage(PlatformPdfDocument.PageInfo.Builder(width, height, index + 1).create())
                page.canvas.drawColor(Color.WHITE)
                page.canvas.drawRect(10f, 10f, width - 10f, height - 10f, Paint().apply { color = if (index == 0) Color.RED else Color.BLUE })
                document.finishPage(page)
            }
            FileOutputStream(file).use(document::writeTo)
        } finally {
            document.close()
        }
    }
}
