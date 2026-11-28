package com.sblock.cloudshelf.feature.comics.reader.render

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import androidx.exifinterface.media.ExifInterface
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import kotlin.coroutines.coroutineContext
import kotlin.math.ceil

@JvmInline value class PreviewKey(val value: String)

typealias BitmapLease = Lease<Bitmap>

class PreviewRenderer(private val maxCacheBytes: Long) {
    init { require(maxCacheBytes >= 32) { "Preview cache must fit eight pixels" } }
    private val renderMutex = Mutex()
    private val cache = ByteBudgetCache<PreviewKey, Bitmap>(
        maxBytes = maxCacheBytes,
        sizeOf = { it.allocationByteCount.toLong() },
        dispose = { if (!it.isRecycled) it.recycle() },
    )

    suspend fun render(key: PreviewKey, file: File, targetWidth: Int, targetHeight: Int): BitmapLease {
        var producedLease: BitmapLease? = null
        try {
            return withContext(Dispatchers.IO) {
                require(targetWidth > 0 && targetHeight > 0) { "Viewport dimensions must be positive" }
                renderMutex.withLock {
                    coroutineContext.ensureActive()
                    val exif = runCatching { ExifInterface(file).let { it.rotationDegrees to it.isFlipped } }.getOrDefault(0 to false)
                    val needsTransform = exif.first != 0 || exif.second
                    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    BitmapFactory.decodeFile(file.path, bounds)
                    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) throw IllegalArgumentException("Page image is corrupt or unsupported")
                    val orientedWidth = if (exif.first % 180 == 0) bounds.outWidth else bounds.outHeight
                    val orientedHeight = if (exif.first % 180 == 0) bounds.outHeight else bounds.outWidth
                    val decodeBudget = if (needsTransform) maxCacheBytes / 16 else maxCacheBytes / 8
                    val sample = previewSampleSize(orientedWidth, orientedHeight, targetWidth, targetHeight, decodeBudget)
                    val cacheKey = PreviewKey("${key.value}:$targetWidth:$targetHeight:$sample:${exif.first}:${exif.second}")
                    cache.acquire(cacheKey)?.let {
                        producedLease = it
                        return@withLock it
                    }
                    val decodedWidth = (orientedWidth.toLong() + sample - 1) / sample
                    val decodedHeight = (orientedHeight.toLong() + sample - 1) / sample
                    val estimatedBytes = decodedWidth * decodedHeight * 4
                    val estimatedPeakBytes = if (needsTransform) estimatedBytes * 2 else estimatedBytes
                    if (!cache.reserve(estimatedPeakBytes)) throw IllegalStateException("Visible bitmap still occupies the preview memory budget")
                    val options = BitmapFactory.Options().apply {
                        inSampleSize = sample
                        inPreferredConfig = Bitmap.Config.ARGB_8888
                    }
                    coroutineContext.ensureActive()
                    val decoded = BitmapFactory.decodeFile(file.path, options)
                        ?: throw IllegalArgumentException("Page image could not be decoded")
                    var oriented = decoded
                    try {
                        coroutineContext.ensureActive()
                        if (needsTransform) {
                            val decodedBytes = decoded.allocationByteCount.toLong()
                            if (decodedBytes > maxCacheBytes / 2 || !cache.reserve(decodedBytes * 2)) {
                                throw IllegalStateException("EXIF transformation exceeds the preview memory budget")
                            }
                            val matrix = Matrix().apply {
                                if (exif.second) postScale(-1f, 1f)
                                if (exif.first != 0) postRotate(exif.first.toFloat())
                            }
                            oriented = Bitmap.createBitmap(decoded, 0, 0, decoded.width, decoded.height, matrix, true)
                            coroutineContext.ensureActive()
                            if (oriented !== decoded && !decoded.isRecycled) decoded.recycle()
                        }
                        if (oriented.allocationByteCount.toLong() > maxCacheBytes || !cache.reserve(oriented.allocationByteCount.toLong())) {
                            throw IllegalStateException("Decoded bitmap exceeded the preview memory reservation")
                        }
                        coroutineContext.ensureActive()
                        oriented.prepareToDraw()
                        cache.put(cacheKey, oriented).also { producedLease = it }
                    } catch (error: Exception) {
                        if (!decoded.isRecycled) decoded.recycle()
                        if (oriented !== decoded && !oriented.isRecycled) oriented.recycle()
                        throw error
                    }
                }
            }
        } catch (cancelled: CancellationException) {
            producedLease?.close()
            throw cancelled
        }
    }

    suspend fun renderGenerated(key: PreviewKey, width: Int, height: Int, create: suspend () -> Bitmap): BitmapLease {
        require(width > 0 && height > 0)
        val expectedBytes = width.toLong() * height * 4
        if (expectedBytes !in 1..maxCacheBytes) throw IllegalStateException("Rendered page exceeds the preview memory budget")
        var producedLease: BitmapLease? = null
        try {
            return withContext(Dispatchers.IO) {
                renderMutex.withLock {
                    coroutineContext.ensureActive()
                    val cacheKey = PreviewKey("${key.value}:generated:$width:$height")
                    cache.acquire(cacheKey)?.let {
                        producedLease = it
                        return@withLock it
                    }
                    if (!cache.reserve(expectedBytes)) throw IllegalStateException("Visible bitmap still occupies the preview memory budget")
                    val bitmap = create()
                    try {
                        coroutineContext.ensureActive()
                        if (bitmap.width != width || bitmap.height != height || bitmap.allocationByteCount.toLong() > expectedBytes) {
                            throw IllegalStateException("Generated bitmap did not match its memory reservation")
                        }
                        // Start the texture upload now, so the page's first frame does not wait for it.
                        bitmap.prepareToDraw()
                        cache.put(cacheKey, bitmap).also { producedLease = it }
                    } catch (error: Exception) {
                        if (!bitmap.isRecycled) bitmap.recycle()
                        throw error
                    }
                }
            }
        } catch (cancelled: CancellationException) {
            producedLease?.close()
            throw cancelled
        }
    }

    internal val residentBytes: Long get() = cache.sizeBytes

    fun onTrimMemory(level: Int) {
        if (level >= android.content.ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW) cache.clear()
    }

    fun clear() = cache.clear()

    companion object {
        fun previewSampleSize(sourceWidth: Int, sourceHeight: Int, targetWidth: Int, targetHeight: Int, maxBytes: Long = Long.MAX_VALUE): Int {
            require(sourceWidth > 0 && sourceHeight > 0 && targetWidth > 0 && targetHeight > 0)
            val maxWidth = targetWidth.toLong() * 3 / 2
            val maxHeight = targetHeight.toLong() * 3 / 2
            var sample = 1
            while (
                ceil(sourceWidth.toDouble() / sample) > maxWidth ||
                ceil(sourceHeight.toDouble() / sample) > maxHeight ||
                exceedsArgbBudget(
                    (sourceWidth.toLong() + sample - 1) / sample,
                    (sourceHeight.toLong() + sample - 1) / sample,
                    maxBytes,
                )
            ) sample *= 2
            return sample
        }

        private fun exceedsArgbBudget(width: Long, height: Long, maxBytes: Long): Boolean =
            maxBytes < 4 || width > (maxBytes / 4) / height
    }
}
