package com.sblock.cloudshelf.feature.music

import com.sblock.cloudshelf.core.model.DownloadState
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaFile
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import org.junit.Assert.assertEquals
import org.junit.Test

class MusicDetailScreenTest {
    @Test fun orderedAlbumTracksKeepsTheCompleteMultiDiscListing() {
        val input = (1..24).map { number ->
            val disc = if (number <= 12) 1 else 2
            track(id = "track-$number", number = if (disc == 1) number else number - 12, disc = disc)
        }.reversed()

        val ordered = orderedAlbumTracks(input)

        assertEquals(24, ordered.size)
        assertEquals("track-1", ordered.first().id)
        assertEquals("track-12", ordered[11].id)
        assertEquals("track-13", ordered[12].id)
        assertEquals("track-24", ordered.last().id)
    }

    private fun track(id: String, number: Int, disc: Int) = MediaItem(
        id = id,
        libraryId = "music",
        kind = MediaKind.MUSIC,
        title = "Track $id",
        sortTitle = id,
        summary = null,
        description = null,
        artwork = emptyMap(),
        files = listOf(
            MediaFile(
                id = "$id-file",
                role = "primary",
                order = 0,
                relativePath = "$id.mp3",
                name = "$id.mp3",
                mediaType = "audio/mpeg",
                size = 10,
                sha256 = id.padEnd(64, '0'),
                contentUrl = "https://example/$id",
            ),
        ),
        details = MediaDetails.Music(
            artist = "Artist",
            artistSort = null,
            artistId = "artist",
            album = "Album",
            albumSort = null,
            albumId = "album",
            albumArtist = "Artist",
            trackNumber = number,
            trackTotal = 24,
            discNumber = disc,
            discTotal = 2,
            year = 2024,
            date = "2024",
            genres = emptyList(),
            durationSeconds = 60.0,
            codec = "mp3",
        ),
        downloadState = DownloadState.REMOTE,
    )
}
