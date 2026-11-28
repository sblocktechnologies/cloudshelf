package com.sblock.cloudshelf.feature.comics.reader.data

import android.content.Context
import android.net.Uri
import com.sblock.cloudshelf.data.local.CatalogDao
import com.sblock.cloudshelf.data.local.MediaFileEntity
import com.sblock.cloudshelf.feature.comics.reader.document.CbzDocument
import com.sblock.cloudshelf.feature.comics.reader.document.ComicDocument
import com.sblock.cloudshelf.feature.comics.reader.document.ComicDocumentException
import com.sblock.cloudshelf.feature.comics.reader.document.DocumentRevision
import com.sblock.cloudshelf.feature.comics.reader.document.PdfDocument
import com.sblock.cloudshelf.feature.comics.reader.document.RemoteCbzDocument
import com.sblock.cloudshelf.feature.comics.reader.render.PreviewRenderer
import java.io.File

class ComicSourceResolver(
    private val context: Context,
    private val dao: CatalogDao,
    private val renderer: PreviewRenderer,
    private val serverBaseUrl: String,
    private val token: () -> String?,
) {
    private val storage = ComicStorage(context)

    suspend fun open(itemId: String): ComicDocument {
        if (!itemId.matches(Regex("[A-Za-z0-9_-]{1,128}"))) throw ComicDocumentException.Unsupported("Invalid item ID.")
        val aggregate = dao.item(itemId) ?: throw ComicDocumentException.Unsupported("This item is not in the library.")
        val primary = aggregate.files.sortedBy { it.ordinal }.firstOrNull { it.role == "primary" } ?: aggregate.files.minByOrNull { it.ordinal }
            ?: throw ComicDocumentException.Unsupported("This item has no readable file.")
        val format = storage.format(primary)
        // Comics are CBZ or PDF. A book opens here only as a PDF; EPUBs belong to the text reader.
        val readable = aggregate.item.type == "comic" || aggregate.item.type == "book" && format == ComicFileFormat.PDF
        if (!readable) throw ComicDocumentException.Unsupported("This item cannot be opened in the page reader.")
        return when (format) {
            ComicFileFormat.PDF -> openPdf(itemId, primary)
            ComicFileFormat.CBZ -> openCbz(itemId, primary, aggregate.files)
            null -> throw ComicDocumentException.Unsupported("This format is not supported.")
        }
    }

    private suspend fun openCbz(itemId: String, primary: MediaFileEntity, expectedFiles: List<MediaFileEntity>): ComicDocument {
        val cacheRoot = File(context.cacheDir, "reader-pages")
        storage.verifiedPublishedFile(primary)?.let {
            return CbzDocument(DocumentRevision(itemId, primary.sha256, 1), it, cacheRoot, renderer)
        }
        storage.verifiedLegacyFile(itemId, primary)?.let { legacy ->
            if (!dao.publishDownloadedComic(itemId, expectedFiles, primary.id, Uri.fromFile(legacy).toString())) {
                throw ComicDocumentException.RevisionChanged()
            }
            return CbzDocument(DocumentRevision(itemId, primary.sha256, 1), legacy, cacheRoot, renderer)
        }
        val metrics = context.resources.displayMetrics
        val edge = RemoteCbzDocument.streamEdge(maxOf(metrics.widthPixels, metrics.heightPixels))
        return RemoteCbzDocument.open(itemId, primary.sha256, serverBaseUrl, token, cacheRoot, renderer, edge)
    }

    private fun openPdf(itemId: String, primary: MediaFileEntity): ComicDocument {
        val local = storage.verifiedPublishedFile(primary) ?: throw ComicDocumentException.DownloadRequired(
            itemId, primary.id, primary.sha256, primary.name, primary.size,
        )
        return PdfDocument(DocumentRevision(itemId, primary.sha256, 1), local, renderer)
    }
}
