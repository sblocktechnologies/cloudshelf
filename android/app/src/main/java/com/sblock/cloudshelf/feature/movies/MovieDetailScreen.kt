package com.sblock.cloudshelf.feature.movies

import androidx.compose.runtime.Composable
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.ui.collection.kindLabel
import com.sblock.cloudshelf.ui.detail.MediaDetailLayout
import com.sblock.cloudshelf.ui.detail.sizeFact

/** Movie-specific behavior stays here while collection browsing remains shared. */
@Composable
fun MovieDetailScreen(item: MediaItem, onBack: () -> Unit, related: List<MediaItem> = emptyList(), onRelated: (MediaItem) -> Unit = {}, onActivity: (() -> Unit)? = null) {
    val details = item.details as? MediaDetails.Movie
    MediaDetailLayout(
        item = item,
        onBack = onBack,
        byline = listOfNotNull(details?.year?.toString(), kindLabel(item)).joinToString(" · "),
        primary = null,
        unavailable = "Playback is not available on this device.",
        facts = listOfNotNull(
            details?.year?.let { "Year" to it.toString() },
            details?.durationSeconds?.let { "Length" to "${it / 60} min" },
            sizeFact(item),
        ),
        related = related,
        onRelated = onRelated,
        onActivity = onActivity,
    )
}
