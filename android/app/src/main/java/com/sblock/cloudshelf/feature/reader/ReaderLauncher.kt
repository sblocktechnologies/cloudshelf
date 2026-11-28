package com.sblock.cloudshelf.feature.reader

import android.content.Context
import android.content.Intent
import com.sblock.cloudshelf.BookReaderActivity
import com.sblock.cloudshelf.ComicReaderActivity
import com.sblock.cloudshelf.core.model.MediaFile
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import com.sblock.cloudshelf.widget.RecentlyOpenedStore

/** How a PDF is shown: its pages as printed, or its text reflowed like an EPUB. */
enum class PdfView { PAGES, TEXT }

/** The reading engine an item opens in. */
enum class ReaderEngine {
    /** Fixed pages drawn as images: CBZ comics and PDFs. Zoom, spreads and continuous scroll. */
    PAGES,

    /** Reflowed text: EPUBs, and a PDF's text edition. Typography, themes and the rapid reader. */
    TEXT,
}

/**
 * The one way into reading. Shelves, detail screens, widgets and the readers themselves all open an item
 * through here, so every route picks the same engine and a PDF remembers the view it was last read in.
 */
object ReaderLauncher {
    const val EXTRA_ITEM_ID = "itemId"

    /** Zero-based PDF page to open at, passed when the reader switches between Pages and Text. */
    const val EXTRA_PAGE = "page"

    fun isPdf(file: MediaFile?): Boolean = file != null &&
        (file.mediaType.equals("application/pdf", ignoreCase = true) || file.name.endsWith(".pdf", ignoreCase = true))

    fun isEpub(file: MediaFile?): Boolean = file != null &&
        (file.mediaType.equals("application/epub+zip", ignoreCase = true) || file.name.endsWith(".epub", ignoreCase = true))

    /** The engine [item] opens in, or null when nothing here can read it. [pdfView] is the remembered view of a PDF. */
    fun engineFor(item: MediaItem, pdfView: PdfView = PdfView.PAGES): ReaderEngine? {
        val file = item.primaryFile
        return when (item.kind) {
            MediaKind.COMIC -> ReaderEngine.PAGES
            MediaKind.BOOK, MediaKind.UNKNOWN -> when {
                isPdf(file) -> if (pdfView == PdfView.TEXT) ReaderEngine.TEXT else ReaderEngine.PAGES
                isEpub(file) -> ReaderEngine.TEXT
                else -> null
            }
            else -> null
        }
    }

    fun canRead(item: MediaItem): Boolean = engineFor(item) != null

    fun intent(context: Context, itemId: String, engine: ReaderEngine, page: Int? = null): Intent {
        val intent = when (engine) {
            ReaderEngine.PAGES -> Intent(context, ComicReaderActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP)
            ReaderEngine.TEXT -> Intent(context, BookReaderActivity::class.java)
        }.putExtra(EXTRA_ITEM_ID, itemId)
        if (page != null) intent.putExtra(EXTRA_PAGE, page)
        return intent
    }

    /** Opens [item] where it was last read and records it as recently opened. False when it cannot be read. */
    fun open(context: Context, item: MediaItem): Boolean {
        val engine = engineFor(item, pdfView(context, item.id)) ?: return false
        RecentlyOpenedStore.record(context, item)
        context.startActivity(intent(context, item.id, engine))
        return true
    }

    fun pdfView(context: Context, itemId: String): PdfView =
        preferences(context).getString(viewKey(itemId), null)?.let { stored -> PdfView.entries.firstOrNull { it.name == stored } } ?: PdfView.PAGES

    fun rememberPdfView(context: Context, itemId: String, view: PdfView) {
        preferences(context).edit().putString(viewKey(itemId), view.name).apply()
    }

    private fun viewKey(itemId: String) = "pdfView.$itemId"
    private fun preferences(context: Context) = context.getSharedPreferences("reader", Context.MODE_PRIVATE)
}
