package com.sblock.cloudshelf.feature.books

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Download
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.platform.LocalContext
import com.sblock.cloudshelf.core.model.DownloadState
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.feature.reader.ReaderLauncher
import com.sblock.cloudshelf.feature.reader.ReadingActions
import com.sblock.cloudshelf.feature.reader.downloadActive
import com.sblock.cloudshelf.feature.reader.downloadStatus
import com.sblock.cloudshelf.feature.reader.pageDocumentActions
import com.sblock.cloudshelf.ui.collection.kindLabel
import com.sblock.cloudshelf.ui.collection.openVerb
import com.sblock.cloudshelf.ui.collection.openVerbIcon
import com.sblock.cloudshelf.ui.detail.DetailAction
import com.sblock.cloudshelf.ui.detail.MediaDetailLayout
import com.sblock.cloudshelf.ui.detail.displayGenres
import com.sblock.cloudshelf.ui.detail.languageDisplayName
import com.sblock.cloudshelf.ui.detail.sizeFact
import com.sblock.cloudshelf.ui.detail.storedFact
import kotlinx.coroutines.launch

/** Book details. An EPUB opens in the text reader; a PDF in the page reader, with a text view when it has text. */
@Composable
fun BookDetailScreen(item: MediaItem, onBack: () -> Unit, related: List<MediaItem> = emptyList(), onRelated: (MediaItem) -> Unit = {}, onActivity: (() -> Unit)? = null) {
    val details = item.details as? MediaDetails.Book
    val file = item.primaryFile
    val epub = ReaderLauncher.isEpub(file)
    val pdf = ReaderLauncher.isPdf(file)
    val narrationFile = item.files.firstOrNull { it.role == "narration" }
    val primaryCached = !file?.localUri.isNullOrBlank()
    val offlineComplete = primaryCached && (narrationFile == null || !narrationFile.localUri.isNullOrBlank())
    val reading = when {
        epub -> epubActions(item, hasNarration = narrationFile != null, primaryCached = primaryCached, offlineComplete = offlineComplete)
        pdf -> pageDocumentActions(item)
        else -> null
    }
    val year = details?.published?.take(4)?.takeIf { it.length == 4 && it.all(Char::isDigit) }
    MediaDetailLayout(
        item = item,
        onBack = onBack,
        byline = listOfNotNull(details?.author, year).joinToString(" · ").ifBlank { kindLabel(item) },
        primary = reading?.primary,
        unavailable = "This format cannot be read here yet.",
        status = reading?.status,
        secondary = reading?.secondary.orEmpty(),
        more = reading?.more.orEmpty(),
        facts = listOfNotNull(
            details?.author?.let { "Author" to it },
            details?.series?.let { series -> "Series" to listOfNotNull(series, details.number?.let { "Book ${it.clean()}" }).joinToString(" · ") },
            details?.publisher?.let { "Publisher" to it },
            details?.published?.let { "Published" to it.substringBefore('T') },
            details?.pageCount?.let { "Pages" to if (epub) "About $it" else it.toString() },
            details?.language?.let { "Language" to languageDisplayName(it) },
            details?.genres?.let(::displayGenres)?.let { "Genre" to it },
            details?.isbn?.let { "ISBN" to it },
            when {
                epub -> "Format" to if (narrationFile != null) "EPUB with narration" else "EPUB"
                pdf -> "Format" to "PDF"
                else -> null
            },
            sizeFact(item),
            storedFact(item, offlineComplete),
        ),
        related = related,
        onRelated = onRelated,
        onActivity = onActivity,
    )
}

/** Read, download and remove for an EPUB. A complete download also takes its narration and illustrations. */
@Composable
private fun epubActions(item: MediaItem, hasNarration: Boolean, primaryCached: Boolean, offlineComplete: Boolean): ReadingActions {
    val context = LocalContext.current
    val actions = remember { BookActions(context.applicationContext) }
    val scope = rememberCoroutineScope()
    val downloadActive = item.downloadActive
    return ReadingActions(
        primary = DetailAction(if (hasNarration) "Read or listen" else openVerb(item.kind), openVerbIcon(item.kind)) { ReaderLauncher.open(context, item) },
        status = downloadStatus(item),
        secondary = listOfNotNull(
            DetailAction(
                when {
                    item.downloadState == DownloadState.ERROR -> "Retry download"
                    primaryCached -> "Finish download"
                    else -> "Download"
                },
                Icons.Outlined.Download,
            ) { actions.download(item.id) }.takeIf { !offlineComplete && !downloadActive },
        ),
        more = listOfNotNull(
            DetailAction("Remove download", Icons.Outlined.Delete, destructive = true) { scope.launch { actions.remove(item.id) } }
                .takeIf { primaryCached && !downloadActive },
        ),
    )
}

private fun Double.clean(): String = if (this % 1.0 == 0.0) toInt().toString() else toString()
