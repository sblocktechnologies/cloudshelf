package com.sblock.cloudshelf.feature.comics

import androidx.compose.runtime.Composable
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.feature.reader.pageDocumentActions
import com.sblock.cloudshelf.ui.collection.kindLabel
import com.sblock.cloudshelf.ui.detail.MediaDetailLayout
import com.sblock.cloudshelf.ui.detail.displayGenres
import com.sblock.cloudshelf.ui.detail.languageDisplayName
import com.sblock.cloudshelf.ui.detail.sizeFact
import com.sblock.cloudshelf.ui.detail.storedFact

@Composable
fun ComicDetailScreen(item: MediaItem, onBack: () -> Unit, related: List<MediaItem> = emptyList(), onRelated: (MediaItem) -> Unit = {}, onActivity: (() -> Unit)? = null) {
    val details = item.details as? MediaDetails.Comic
    val reading = pageDocumentActions(item)
    val place = details?.volume?.let { "Vol. $it" } ?: details?.number?.let { "Issue ${it.clean()}" }
    MediaDetailLayout(
        item = item,
        onBack = onBack,
        byline = listOfNotNull(details?.series?.takeIf { !it.equals(item.title, ignoreCase = true) }, place, details?.year?.toString())
            .joinToString(" · ").ifBlank { kindLabel(item) },
        primary = reading.primary,
        status = reading.status,
        secondary = reading.secondary,
        more = reading.more,
        facts = listOfNotNull(
            details?.series?.let { "Series" to it },
            details?.volume?.let { "Volume" to it.toString() },
            details?.number?.let { "Issue" to it.clean() },
            details?.publisher?.let { "Publisher" to it },
            details?.year?.let { "Year" to it.toString() },
            details?.pageCount?.let { "Pages" to it.toString() },
            details?.language?.let { "Language" to languageDisplayName(it) },
            details?.readingDirection?.let { "Reads" to readingDirectionName(it) },
            details?.genres?.let(::displayGenres)?.let { "Genre" to it },
            sizeFact(item),
            storedFact(item, !item.primaryFile?.localUri.isNullOrBlank()),
        ),
        related = related,
        onRelated = onRelated,
        onActivity = onActivity,
    )
}

private fun readingDirectionName(value: String): String = when (value.lowercase()) {
    "rtl", "right-to-left" -> "Right to left"
    "ltr", "left-to-right" -> "Left to right"
    else -> value.replaceFirstChar(Char::uppercase)
}

private fun Double.clean(): String = if (this % 1.0 == 0.0) toInt().toString() else toString()
