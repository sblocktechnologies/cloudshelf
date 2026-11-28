package com.sblock.cloudshelf.feature.reader

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Download
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.platform.LocalContext
import com.sblock.cloudshelf.core.model.DownloadState
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.feature.comics.reader.data.ComicActions
import com.sblock.cloudshelf.ui.collection.openVerb
import com.sblock.cloudshelf.ui.collection.openVerbIcon
import com.sblock.cloudshelf.ui.detail.DetailAction
import com.sblock.cloudshelf.ui.detail.DetailStatus
import kotlinx.coroutines.launch

/** What a book or comic download is doing, for the line under a details screen's actions. */
internal fun downloadStatus(item: MediaItem): DetailStatus? = when (item.downloadState) {
    DownloadState.QUEUED -> DetailStatus("Waiting to download…")
    DownloadState.DOWNLOADING -> item.downloadProgress.coerceIn(0f, 1f).let { DetailStatus("Downloading ${(it * 100).toInt()}%", progress = it) }
    DownloadState.VERIFYING -> DetailStatus("Verifying download…")
    DownloadState.ERROR -> DetailStatus(item.downloadError ?: "Download failed", isError = true)
    else -> null
}

/** True while a download is queued, running or being verified. */
internal val MediaItem.downloadActive: Boolean
    get() = downloadState in setOf(DownloadState.QUEUED, DownloadState.DOWNLOADING, DownloadState.VERIFYING)

/** The actions a details screen shows for something that can be read. */
internal class ReadingActions(
    val primary: DetailAction,
    val status: DetailStatus?,
    val secondary: List<DetailAction>,
    val more: List<DetailAction>,
)

/**
 * Read, download and remove for anything the page reader opens: a comic, or a PDF from any library.
 * They share one verified offline store, so the actions and their states are the same everywhere.
 */
@Composable
internal fun pageDocumentActions(item: MediaItem): ReadingActions {
    val context = LocalContext.current
    val actions = remember { ComicActions(context.applicationContext) }
    val scope = rememberCoroutineScope()
    val primaryCached = !item.primaryFile?.localUri.isNullOrBlank()
    return ReadingActions(
        primary = DetailAction(openVerb(item.kind), openVerbIcon(item.kind)) { ReaderLauncher.open(context, item) },
        status = downloadStatus(item),
        secondary = listOfNotNull(
            DetailAction(if (item.downloadState == DownloadState.ERROR) "Retry download" else "Download", Icons.Outlined.Download) {
                scope.launch { actions.download(item.id) }
            }.takeIf { !primaryCached && !item.downloadActive },
        ),
        more = listOfNotNull(
            DetailAction("Remove download", Icons.Outlined.Delete, destructive = true) { scope.launch { actions.remove(item.id) } }
                .takeIf { primaryCached },
        ),
    )
}
