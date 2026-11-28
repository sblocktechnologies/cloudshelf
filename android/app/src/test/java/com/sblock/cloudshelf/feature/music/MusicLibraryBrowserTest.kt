package com.sblock.cloudshelf.feature.music

import com.sblock.cloudshelf.core.model.DownloadState
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaFile
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import com.sblock.cloudshelf.data.MusicPlaylist
import com.sblock.cloudshelf.data.MusicState
import com.sblock.cloudshelf.data.local.MusicPlayHistoryEntity
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MusicLibraryBrowserTest {
    private val tracks = listOf(
        track("a1", "album-a", "Arlo", "artist-arlo", 1),
        track("a2", "album-a", "Arlo", "artist-arlo", 2),
        track("b1", "album-b", "Bea", "artist-bea", 1),
    )
    private val state = MusicState(
        favorites = setOf("b1"),
        playlists = listOf(MusicPlaylist("p1", "Drive", listOf("a2", "b1"), "", "")),
        history = listOf(MusicPlayHistoryEntity(1, "b1", "2026-10-17T00:00:00Z"), MusicPlayHistoryEntity(2, "a1", "2026-10-16T00:00:00Z")),
    )

    @Test fun rootListsTheFiveFoldersAndTheyExpand() {
        val root = browseChildren(MusicBrowseIds.ROOT, tracks, state)

        assertEquals(listOf("recent", "albums", "artists", "playlists", "favorites"), root.map { it.id })
        assertTrue(root.all { it.browsable })
        assertEquals(listOf("album:music:album-a", "album:music:album-b"), browseChildren(MusicBrowseIds.ALBUMS, tracks, state).map { it.id })
        assertEquals(listOf("a1", "a2"), browseChildren("album:music:album-a", tracks, state).map { it.id })
        assertEquals(listOf("artist:music:artist-arlo", "artist:music:artist-bea"), browseChildren(MusicBrowseIds.ARTISTS, tracks, state).map { it.id })
        assertEquals(listOf("album:music:album-a"), browseChildren("artist:music:artist-arlo", tracks, state).map { it.id })
        assertEquals(listOf("playlist:p1"), browseChildren(MusicBrowseIds.PLAYLISTS, tracks, state).map { it.id })
        assertEquals(listOf("a2", "b1"), browseChildren("playlist:p1", tracks, state).map { it.id })
        assertEquals(listOf("b1"), browseChildren(MusicBrowseIds.FAVORITES, tracks, state).map { it.id })
        assertEquals(listOf("b1", "a1"), browseChildren(MusicBrowseIds.RECENT, tracks, state).map { it.id })
        assertTrue(browseChildren("nonsense", tracks, state).isEmpty())
    }

    @Test fun tracksArePlayableWithTheirCatalogIdAndItemsResolve() {
        val track = browseChildren("album:music:album-a", tracks, state).first()

        assertEquals("a1", track.id)
        assertTrue(!track.browsable)
        assertEquals("https://example/a1", track.track?.primaryFile?.contentUrl)
        assertEquals("Drive", browseItem("playlist:p1", tracks, state)?.title)
        assertEquals("a2", browseItem("a2", tracks, state)?.id)
        assertNull(browseItem("album:music:missing", tracks, state))
    }

    @Test fun aSingleTrackExpandsToItsAlbumAndFoldersExpandToTracks() {
        val (album, start) = resolvePlayable(listOf("a2"), tracks, state)
        assertEquals(listOf("a1", "a2"), album.map { it.id })
        assertEquals(1, start)

        assertEquals(listOf("a2", "b1"), resolvePlayable(listOf("playlist:p1"), tracks, state).first.map { it.id })
        assertEquals(listOf("a1", "a2"), resolvePlayable(listOf("artist:music:artist-arlo"), tracks, state).first.map { it.id })
        assertEquals(listOf("b1", "a1"), resolvePlayable(listOf("b1", "missing", "a1"), tracks, state).first.map { it.id })
        assertTrue(resolvePlayable(listOf("missing"), tracks, state).first.isEmpty())
    }

    @Test fun voiceSearchPrefersAlbumThenArtistThenTrack() {
        val tracks = listOf(track("a2", "x", "Mitski", "m", 2), track("a1", "x", "Mitski", "m", 1), track("b1", "y", "Other", "o", 1))

        assertEquals(listOf("a1", "a2"), searchPlayable("album X", tracks).map { it.id })
        assertEquals(listOf("a1", "a2"), searchPlayable("mitski", tracks).map { it.id })
        assertEquals(listOf("b1"), searchPlayable("Track b1", tracks).map { it.id })
        assertEquals(3, searchPlayable("  ", tracks).size)
        assertTrue(searchPlayable("nothing", tracks).isEmpty())
    }

    private fun track(id: String, albumId: String, artist: String, artistId: String, number: Int) = MediaItem(
        id, "music", MediaKind.MUSIC, "Track $id", "Track $id", null, null, emptyMap(),
        listOf(MediaFile(id, "primary", 0, "$id.mp3", "$id.mp3", "audio/mpeg", 10, id.padEnd(64, '0'), "https://example/$id")),
        MediaDetails.Music(artist, null, artistId, "Album $albumId", null, albumId, artist, number, 2, 1, 1, 2024, "2024", emptyList(), 60.0, "mp3"),
        DownloadState.REMOTE,
    )
}
