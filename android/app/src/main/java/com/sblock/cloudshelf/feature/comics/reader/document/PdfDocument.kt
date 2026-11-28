package com.sblock.cloudshelf.feature.comics.reader.document

import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import com.sblock.cloudshelf.feature.comics.reader.render.PreviewKey
import com.sblock.cloudshelf.feature.comics.reader.render.PreviewRenderer
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import kotlin.math.floor
import kotlin.math.min
import kotlin.math.sqrt

/** Seekable raster PDF document. PdfRenderer and its pages are owned serially by this session. */
class PdfDocument(
    override val revision: DocumentRevision,
    private val file: File,
    private val previewRenderer: PreviewRenderer,
    private val rendererFactory: (ParcelFileDescriptor) -> PdfRenderer = ::PdfRenderer,
) : ComicDocument {
    private val mutex = Mutex()
    private val descriptor: ParcelFileDescriptor
    private val pdf: PdfRenderer
    @Volatile private var closed = false

    init {
        var openedDescriptor: ParcelFileDescriptor? = null
        var openedPdf: PdfRenderer? = null
        try {
            if (!hasPdfHeader(file)) throw ComicDocumentException.Corrupt("PDF header is missing or corrupt.")
            val candidateDescriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
            openedDescriptor = candidateDescriptor
            val candidatePdf = rendererFactory(candidateDescriptor)
            openedPdf = candidatePdf
            if (candidatePdf.pageCount <= 0) throw ComicDocumentException.Corrupt("PDF contains no pages.")
            descriptor = candidateDescriptor
            pdf = candidatePdf
        } catch (error: Exception) {
            runCatching { openedPdf?.close() }
            runCatching { openedDescriptor?.close() }
            when {
                error is ComicDocumentException -> throw error
                // An encrypted PDF that still opens (a publisher's copy restriction with no password) reads
                // normally. Only one the renderer refuses is reported as protected.
                error is SecurityException || isPasswordFailure(error) || hasTrailerEncryptionReference(file) ->
                    throw ComicDocumentException.Unsupported("Password-protected PDF is not supported.")
                else -> throw ComicDocumentException.Corrupt("PDF is corrupt or unsupported.", error)
            }
        }
    }

    override val pageCount: Int get() = pdf.pageCount

    override suspend fun pageInfo(index: Int): PageInfo = withContext(Dispatchers.IO) {
        requireIndex(index)
        PageInfo(index, "pdf-$index", "Page ${index + 1}", file.length(), 0, "application/pdf")
    }

    override suspend fun render(request: RenderRequest): RenderResult = withContext(Dispatchers.IO) {
        requireIndex(request.pageIndex)
        val info = pageInfo(request.pageIndex)
        mutex.withLock {
            check(!closed) { "PDF document is closed" }
            pdf.openPage(request.pageIndex).use { page ->
                val dimensions = fittedDimensions(page.width, page.height, request.targetWidth, request.targetHeight)
                val lease = previewRenderer.renderGenerated(
                    PreviewKey("${revision.sha256}:pdf:${request.pageIndex}"),
                    dimensions.first,
                    dimensions.second,
                ) {
                    renderBitmap(dimensions.first, dimensions.second) { bitmap ->
                        bitmap.eraseColor(Color.WHITE)
                        val matrix = Matrix().apply {
                            postScale(dimensions.first.toFloat() / page.width, dimensions.second.toFloat() / page.height)
                        }
                        page.render(bitmap, null, matrix, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    }
                }
                RenderResult(info, lease)
            }
        }
    }

    override suspend fun pageAspect(index: Int): Float? = withContext(Dispatchers.IO) {
        requireIndex(index)
        mutex.withLock {
            check(!closed) { "PDF document is closed" }
            pdf.openPage(index).use { page -> if (page.width > 0 && page.height > 0) page.width.toFloat() / page.height else null }
        }
    }

    override fun close() {
        if (closed) return
        runBlocking {
            mutex.withLock {
                if (closed) return@withLock
                closed = true
                pdf.close()
                descriptor.close()
            }
        }
    }

    private fun requireIndex(index: Int) {
        if (index !in 0 until pageCount) throw IndexOutOfBoundsException("Page $index")
    }

    companion object {
        private const val MAX_PAGE_BYTES = 12L * 1024 * 1024

        internal fun fittedDimensions(sourceWidth: Int, sourceHeight: Int, targetWidth: Int, targetHeight: Int): Pair<Int, Int> {
            require(sourceWidth > 0 && sourceHeight > 0 && targetWidth > 0 && targetHeight > 0)
            var scale = min(targetWidth.toDouble() / sourceWidth, targetHeight.toDouble() / sourceHeight)
            scale = scale.coerceAtLeast(1.0 / maxOf(sourceWidth, sourceHeight))
            val requestedPixels = sourceWidth.toDouble() * sourceHeight * scale * scale
            val maxPixels = MAX_PAGE_BYTES / 4.0
            if (requestedPixels > maxPixels) scale *= sqrt(maxPixels / requestedPixels)
            return floor(sourceWidth * scale).toInt().coerceAtLeast(1) to floor(sourceHeight * scale).toInt().coerceAtLeast(1)
        }

        private fun hasPdfHeader(file: File): Boolean {
            if (!file.isFile || file.length() < 5) return false
            return file.inputStream().use { input ->
                val prefix = ByteArray(minOf(1024, file.length().toInt()))
                val count = input.read(prefix)
                count >= 5 && prefix.copyOf(count).toString(Charsets.ISO_8859_1).contains("%PDF-")
            }
        }

        private fun hasTrailerEncryptionReference(file: File): Boolean = runCatching {
            RandomAccessFile(file, "r").use { input ->
                val sampleSize = minOf(128 * 1024L, input.length()).toInt()
                input.seek(input.length() - sampleSize)
                val tail = ByteArray(sampleSize).also { input.readFully(it) }.toString(Charsets.ISO_8859_1)
                val trailer = tail.substringAfterLast("trailer", missingDelimiterValue = "")
                    .substringBefore("startxref")
                Regex("/Encrypt\\s+\\d+\\s+\\d+\\s+R").containsMatchIn(trailer)
            }
        }.getOrDefault(false)

        internal fun renderBitmap(width: Int, height: Int, render: (Bitmap) -> Unit): Bitmap {
            val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            return try {
                render(bitmap)
                bitmap
            } catch (error: Throwable) {
                bitmap.recycle()
                throw error
            }
        }

        private fun isPasswordFailure(error: Exception): Boolean {
            val message = error.message.orEmpty().lowercase()
            return message.contains("password") || message.contains("encrypted")
        }
    }
}
