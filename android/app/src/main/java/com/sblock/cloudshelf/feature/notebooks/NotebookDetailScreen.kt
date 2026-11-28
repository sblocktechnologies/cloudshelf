package com.sblock.cloudshelf.feature.notebooks

import androidx.compose.runtime.Composable
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.ui.collection.kindLabel
import com.sblock.cloudshelf.ui.collection.openVerb
import com.sblock.cloudshelf.ui.collection.openVerbIcon
import com.sblock.cloudshelf.ui.detail.DetailAction
import com.sblock.cloudshelf.ui.detail.MediaDetailLayout

@Composable
fun NotebookDetailScreen(
    item: MediaItem,
    onBack: () -> Unit,
    onOpen: () -> Unit,
    related: List<MediaItem> = emptyList(),
    onRelated: (MediaItem) -> Unit = {},
    onActivity: (() -> Unit)? = null,
) {
    val details = item.details as? MediaDetails.Notebook
    MediaDetailLayout(
        item = item,
        onBack = onBack,
        byline = listOfNotNull(
            details?.let { "${it.pageCount} ${if (it.pageCount == 1) "page" else "pages"}" },
            details?.paperStyle?.displayStyle(),
        ).joinToString(" · ").ifBlank { kindLabel(item) },
        primary = DetailAction(openVerb(item.kind), openVerbIcon(item.kind), onClick = onOpen),
        facts = listOfNotNull(
            details?.let { "Pages" to it.pageCount.toString() },
            details?.let { "Paper" to it.paperStyle.displayStyle() },
            details?.let { "Page size" to "${it.pageWidthMm.clean()} × ${it.pageHeightMm.clean()} mm" },
            details?.let { "Binding" to it.bindingStyle.displayStyle() },
            details?.let { "Cover" to it.coverStyle.displayStyle() },
        ),
        related = related,
        onRelated = onRelated,
        onActivity = onActivity,
    )
}

private fun String.displayStyle(): String = replaceFirstChar { it.uppercase() }
private fun Float.clean(): String = if (this % 1f == 0f) toInt().toString() else toString()
