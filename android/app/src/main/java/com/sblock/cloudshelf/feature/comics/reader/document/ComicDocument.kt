package com.sblock.cloudshelf.feature.comics.reader.document

import com.sblock.cloudshelf.feature.comics.reader.render.BitmapLease
import java.io.Closeable

data class DocumentRevision(val itemId: String, val sha256: String, val manifestVersion: Int)

data class PageInfo(
    val index: Int,
    val id: String,
    val name: String,
    val byteSize: Long,
    val crc32: Long,
    val mediaType: String,
)

data class RenderRequest(val pageIndex: Int, val targetWidth: Int, val targetHeight: Int)

data class RenderResult(val page: PageInfo, val bitmap: BitmapLease)

interface ComicDocument : Closeable {
    val revision: DocumentRevision
    val pageCount: Int
    suspend fun pageInfo(index: Int): PageInfo
    suspend fun render(request: RenderRequest): RenderResult
    /** Width over height of a page, when the document knows it without decoding the page. */
    suspend fun pageAspect(index: Int): Float? = null
}

sealed class ComicDocumentException(message: String, cause: Throwable? = null) : Exception(message, cause) {
    class DownloadRequired(
        val itemId: String,
        val fileId: String,
        val expectedSha256: String,
        val fileName: String,
        val expectedBytes: Long,
    ) : ComicDocumentException("Download required before this PDF can be opened.")
    class Unsupported(message: String) : ComicDocumentException(message)
    class Corrupt(message: String, cause: Throwable? = null) : ComicDocumentException(message, cause)
    class RevisionChanged : ComicDocumentException("This changed on the server. Retry to reopen the current edition.")
    class Remote(message: String, cause: Throwable? = null) : ComicDocumentException(message, cause)
}
