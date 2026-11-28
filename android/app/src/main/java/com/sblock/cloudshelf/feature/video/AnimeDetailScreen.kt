package com.sblock.cloudshelf.feature.video

import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.data.local.VideoWatchStateEntity
import com.sblock.cloudshelf.ui.collection.openVerb
import com.sblock.cloudshelf.ui.collection.openVerbIcon
import com.sblock.cloudshelf.ui.detail.DetailAction
import com.sblock.cloudshelf.ui.detail.DetailListRow
import com.sblock.cloudshelf.ui.detail.DetailSection
import com.sblock.cloudshelf.ui.detail.DetailSubheading
import com.sblock.cloudshelf.ui.detail.MediaDetailLayout

@Composable
fun AnimeDetailScreen(item: MediaItem, episodes: List<MediaItem>, watchState: List<VideoWatchStateEntity>, onBack: () -> Unit, onPlay: (MediaItem, List<MediaItem>) -> Unit, onActivity: (() -> Unit)? = null) {
    val details = item.details as? MediaDetails.Anime ?: return
    val ordered = episodes.sortedWith(compareBy({ (it.details as MediaDetails.Anime).season }, { (it.details as MediaDetails.Anime).episode }, { it.sortTitle }))
    val seasons = ordered.map { (it.details as MediaDetails.Anime).season }.distinct()
    val seasonCount = seasons.count { it != 0 }
    MediaDetailLayout(
        item = item,
        onBack = onBack,
        byline = listOfNotNull(
            details.year?.toString(),
            "$seasonCount seasons".takeIf { seasonCount > 1 },
            "${ordered.size} ${if (ordered.size == 1) "episode" else "episodes"}",
        ).joinToString(" · "),
        primary = ordered.firstOrNull()?.let { first -> DetailAction(openVerb(item.kind), openVerbIcon(item.kind)) { onPlay(first, ordered) } },
        unavailable = "This series has no episodes yet.",
        facts = listOfNotNull(
            details.year?.let { "Year" to it.toString() },
            ("Seasons" to seasonCount.toString()).takeIf { seasonCount > 0 },
            "Episodes" to ordered.size.toString(),
            details.audioLanguages.takeIf { it.isNotEmpty() }?.let { "Audio" to it.joinToString(", ") },
            details.subtitleLanguages.takeIf { it.isNotEmpty() }?.let { "Subtitles" to it.joinToString(", ") },
        ),
        // The series is a shelf entry made from its episodes: it has no text or files of its own.
        summary = null,
        showFiles = false,
        onActivity = onActivity,
        activityItemIds = ordered.mapTo(mutableSetOf()) { it.id },
        sections = {
            if (ordered.isNotEmpty()) DetailSection("Episodes") {
                var season: Int? = null
                for (episode in ordered) {
                    val video = episode.details as MediaDetails.Anime
                    if (season != video.season) {
                        season = video.season
                        if (seasons.size > 1) DetailSubheading(if (video.season == 0) "Specials and movies" else "Season ${video.season}")
                    }
                    val progress = watchState.firstOrNull { it.itemId == episode.id && it.fileSha256.equals(episode.primaryFile?.sha256, true) }
                    val state = when {
                        progress?.completed == true -> "Watched"
                        progress != null -> "${(progress.positionSeconds / 60).toInt()} min in"
                        else -> null
                    }
                    DetailListRow(
                        title = episode.title,
                        leading = video.episode.takeIf { it > 0 }?.toString().orEmpty(),
                        supporting = video.durationSeconds?.let { "${(it / 60).toInt().coerceAtLeast(1)} min" },
                        onClickLabel = "Play",
                        onClick = { onPlay(episode, ordered) },
                    ) {
                        state?.let {
                            Text(it, Modifier.padding(start = 12.dp), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
        },
    )
}
