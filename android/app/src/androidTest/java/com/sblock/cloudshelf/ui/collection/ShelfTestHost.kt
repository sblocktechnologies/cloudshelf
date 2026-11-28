package com.sblock.cloudshelf.ui.collection

import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import com.sblock.cloudshelf.core.model.MediaItem

/**
 * One shelf the way a screen with several shelves holds it: its own selection, the action row
 * at its foot, and the app's open and download actions.
 */
@Composable
internal fun TestShelf(
    title: String,
    subtitle: String,
    items: List<MediaItem>,
    layout: LibraryLayout,
    onOpen: (MediaItem) -> Unit = {},
    onDownload: (MediaItem) -> Unit = {},
    onDetails: (MediaItem) -> Unit = {},
) {
    val selection = rememberShelfSelection(title)
    CompositionLocalProvider(LocalShelfItemActions provides ShelfItemActions(onOpen, onDownload)) {
        ShelfSelectionHost(selection, items, onDetails, Modifier.fillMaxSize()) { primary, _ ->
            CollectionShelf(title, subtitle, items, layout, selection = selection, onPrimary = primary)
        }
    }
}
