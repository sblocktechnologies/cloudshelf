package com.sblock.cloudshelf.ui.collection

import com.sblock.cloudshelf.core.model.DownloadState
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaFile
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class AnimeSeriesPresentationTest {
    @Test fun animeEpisodesCollapseToOneSeriesBoxAndRemainSearchable() {
        val episodes = listOf(episode(2, "A Choice"), episode(1, "Arrival"))
        val boxes = albumFirstItems(episodes)

        assertEquals(1, boxes.size)
        assertEquals("Series", boxes.single().title)
        assertEquals(listOf("episode-2"), relatedItems(episodes[1], episodes).map { it.id })
        assertTrue(albumFirstItems(episodes, query = "choice").isNotEmpty())
    }

    @Test fun partiallyCachedSeriesIsExcludedAndCompleteSeriesCountsEveryFileOffline() {
        val cached = episode(1, "Arrival", cached = true)
        val remote = episode(2, "A Choice")

        assertTrue(albumFirstItems(listOf(cached, remote), offlineOnly = true).isEmpty())

        val complete = albumFirstItems(listOf(cached, episode(2, "A Choice", cached = true)), offlineOnly = true).single()
        assertTrue(complete.isCached)
        assertEquals(2, complete.files.size)
        assertEquals(24L, complete.files.sumOf { it.size })
    }

    private fun episode(number: Int, title: String, cached: Boolean = false): MediaItem {
        val id = "episode-$number"
        return MediaItem(
            id = id,
            libraryId = "anime",
            kind = MediaKind.ANIME,
            title = "Episode $number",
            sortTitle = "Series 1 $number",
            summary = null,
            description = null,
            artwork = emptyMap(),
            files = listOf(
                MediaFile(
                    id = "$id-file",
                    role = "primary",
                    order = 0,
                    relativePath = "$id.mkv",
                    name = "$id.mkv",
                    mediaType = "video/x-matroska",
                    size = 12,
                    sha256 = id.padEnd(64, '0'),
                    contentUrl = "https://example/$id",
                    localUri = if (cached) "content://$id" else null,
                ),
            ),
            details = MediaDetails.Anime(
                "episode", "Series", "series-id", 1, "season-id", number, null, title,
                2024, 1400.0, "matroska", "hevc", listOf("jpn"), listOf("eng"),
            ),
            downloadState = if (cached) DownloadState.CACHED else DownloadState.REMOTE,
            downloadProgress = if (cached) 1f else 0f,
        )
    }
}
