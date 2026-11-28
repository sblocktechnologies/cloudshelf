package com.sblock.cloudshelf.feature.comics.reader.document

import com.sblock.cloudshelf.feature.comics.reader.render.PreviewKey
import com.sblock.cloudshelf.feature.comics.reader.render.PreviewRenderer
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.isActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File

class CbzDocument(
    override val revision: DocumentRevision,
    archiveFile: File,
    cacheRoot: File,
    private val renderer: PreviewRenderer,
    limits: CbzLimits = CbzLimits(),
) : ComicDocument {
    private val archive = CbzArchive(archiveFile, limits)
    private val pages = MaterializedPageStore(cacheRoot, revision.sha256)
    private val materializeMutex = Mutex()
    override val pageCount: Int get() = archive.entries.size

    override suspend fun pageInfo(index: Int): PageInfo = archive.entries.getOrNull(index)?.let {
        PageInfo(it.index, "${it.index}-${it.crc32}", it.name, it.size, it.crc32, it.mediaType)
    } ?: throw IndexOutOfBoundsException("Page $index")

    override suspend fun render(request: RenderRequest): RenderResult = withContext(Dispatchers.IO) {
        val info = pageInfo(request.pageIndex)
        val context = currentCoroutineContext()
        val materialized = materializeMutex.withLock { archive.materialize(request.pageIndex, pages) { context.isActive } }
        val lease = materialized.use {
            renderer.render(
                PreviewKey("${revision.sha256}:${info.id}"),
                it.file,
                request.targetWidth,
                request.targetHeight,
            )
        }
        RenderResult(info, lease)
    }

    /** Read from the image's header alone, without decoding its pixels. */
    override suspend fun pageAspect(index: Int): Float? = withContext(Dispatchers.IO) {
        val context = currentCoroutineContext()
        materializeMutex.withLock { archive.materialize(index, pages) { context.isActive } }.use { page ->
            val bounds = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
            android.graphics.BitmapFactory.decodeFile(page.file.path, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return@use null
            // A photo of a page may be stored on its side, with the turn in its EXIF data.
            val turned = runCatching {
                androidx.exifinterface.media.ExifInterface(page.file.path).rotationDegrees % 180 != 0
            }.getOrDefault(false)
            if (turned) bounds.outHeight.toFloat() / bounds.outWidth else bounds.outWidth.toFloat() / bounds.outHeight
        }
    }

    override fun close() = archive.close()
}
