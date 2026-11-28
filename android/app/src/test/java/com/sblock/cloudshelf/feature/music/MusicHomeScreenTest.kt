package com.sblock.cloudshelf.feature.music

import com.sblock.cloudshelf.core.model.DownloadState
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaFile
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import com.sblock.cloudshelf.ui.collection.albumFirstItems
import org.junit.Assert.assertEquals
import org.junit.Test

class MusicHomeScreenTest {
    private val tracks = listOf(
        track("a1", "Zebra", "album-a", "Arlo", "artist-arlo", 1, 2001, listOf("Jazz")),
        track("a2", "Apple", "album-a", "Arlo", "artist-arlo", 2, 2001, listOf("Jazz")),
        track("b1", "Mango", "album-b", "Bea", "artist-bea", 1, 2010, listOf("Pop", "Jazz")),
        track("c1", "Kiwi", "album-c", "Arlo", "artist-arlo", 1, 1999, listOf("Folk")),
    )
    private val albums = albumFirstItems(tracks)

    @Test fun artistsAreGroupedByIdWithAlbumCounts() {
        val artists = musicArtists(tracks)

        assertEquals(listOf("Arlo", "Bea"), artists.map { it.name })
        assertEquals(listOf(2, 1), artists.map { it.albumCount })
        assertEquals("artist-arlo", artists.first().id)
    }

    @Test fun albumsSortByTitleArtistOrYearAndFilterByGenreAndSearch() {
        assertEquals(listOf("Album album-a", "Album album-b", "Album album-c"), sortedAlbums(albums, MusicSort.TITLE, null, "").map { it.title })
        assertEquals(listOf("Album album-b", "Album album-a", "Album album-c"), sortedAlbums(albums, MusicSort.YEAR, null, "").map { it.title })
        assertEquals(listOf("Album album-a", "Album album-c", "Album album-b"), sortedAlbums(albums, MusicSort.ARTIST, null, "").map { it.title })
        assertEquals(listOf("Album album-a", "Album album-b"), sortedAlbums(albums, MusicSort.TITLE, "jazz", "").map { it.title })
        assertEquals(listOf("Album album-b"), sortedAlbums(albums, MusicSort.TITLE, null, "bea").map { it.title })
    }

    @Test fun recentlyPlayedAlbumsFollowHistoryWithoutRepeats() {
        val recent = recentlyPlayedAlbums(listOf("b1", "a2", "b1", "a1", "missing", "c1"), tracks, albums)

        assertEquals(listOf("album-b", "album-a", "album-c"), recent.map { (it.details as MediaDetails.Music).albumId })
        assertEquals(2, recentlyPlayedAlbums(listOf("b1", "a2", "c1"), tracks, albums, limit = 2).size)
    }

    private fun track(id: String, title: String, albumId: String, artist: String, artistId: String, number: Int, year: Int, genres: List<String>) = MediaItem(
        id, "music", MediaKind.MUSIC, title, title, null, null, mapOf("cover" to listOf("https://example/$albumId.jpg")),
        listOf(MediaFile(id, "primary", 0, "$id.mp3", "$id.mp3", "audio/mpeg", 10, id.padEnd(64, '0'), "https://example/$id")),
        MediaDetails.Music(artist, null, artistId, "Album $albumId", null, albumId, artist, number, 2, 1, 1, year, year.toString(), genres, 60.0, "mp3"),
        DownloadState.REMOTE,
    )
}
