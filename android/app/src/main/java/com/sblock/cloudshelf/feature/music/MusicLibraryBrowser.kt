package com.sblock.cloudshelf.feature.music

import android.net.Uri
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem as CatalogItem
import com.sblock.cloudshelf.data.MusicState
import com.sblock.cloudshelf.ui.collection.albumFirstItems
import com.sblock.cloudshelf.ui.collection.alphabeticalTitleSortKey

/**
 * The browse tree Android Auto, Wear, and Assistant see. Folders carry prefixed IDs; tracks use
 * their catalog ID, the same ID the rest of the app queues, so a browsed track is playable as is.
 */
internal object MusicBrowseIds {
    const val ROOT = "root"
    const val RECENT = "recent"
    const val ALBUMS = "albums"
    const val ARTISTS = "artists"
    const val PLAYLISTS = "playlists"
    const val FAVORITES = "favorites"
    const val ALBUM = "album:"
    const val ARTIST = "artist:"
    const val PLAYLIST = "playlist:"
    fun album(libraryId: String, albumId: String) = "$ALBUM$libraryId:$albumId"
    fun artist(libraryId: String, artistId: String) = "$ARTIST$libraryId:$artistId"
    fun playlist(id: String) = "$PLAYLIST$id"
}

/** A node of the browse tree: a folder, or a playable track carrying its catalog item. */
internal data class BrowseEntry(val id: String, val title: String, val subtitle: String? = null, val artworkUrl: String? = null, val track: CatalogItem? = null) {
    val browsable: Boolean get() = track == null
}

private fun entry(track: CatalogItem) = BrowseEntry(track.id, track.title, (track.details as MediaDetails.Music).artist, track.coverUrl, track)

internal fun browseRoot(): BrowseEntry = BrowseEntry(MusicBrowseIds.ROOT, "CloudShelf")

/** Children of a browse folder; empty for unknown IDs and for tracks. */
internal fun browseChildren(parentId: String, tracks: List<CatalogItem>, state: MusicState): List<BrowseEntry> {
    val music = playableTracks(tracks)
    return when {
        parentId == MusicBrowseIds.ROOT -> listOf(
            BrowseEntry(MusicBrowseIds.RECENT, "Recently played"),
            BrowseEntry(MusicBrowseIds.ALBUMS, "Albums"),
            BrowseEntry(MusicBrowseIds.ARTISTS, "Artists"),
            BrowseEntry(MusicBrowseIds.PLAYLISTS, "Playlists"),
            BrowseEntry(MusicBrowseIds.FAVORITES, "Favorites"),
        )
        parentId == MusicBrowseIds.RECENT -> {
            val byId = music.associateBy { it.id }
            state.history.map { it.trackId }.distinct().mapNotNull(byId::get).take(50).map(::entry)
        }
        parentId == MusicBrowseIds.ALBUMS -> albumFirstItems(music).map(::albumFolder)
        parentId == MusicBrowseIds.ARTISTS -> musicArtists(music).map { artist ->
            BrowseEntry(MusicBrowseIds.artist(artist.libraryId, artist.id), artist.name, "${artist.albumCount} ${if (artist.albumCount == 1) "album" else "albums"}", artist.artworkUrl)
        }
        parentId == MusicBrowseIds.PLAYLISTS -> state.playlists.map { playlist ->
            val covers = playlist.trackIds.mapNotNull { id -> music.firstOrNull { it.id == id }?.coverUrl }
            BrowseEntry(MusicBrowseIds.playlist(playlist.id), playlist.name, "${playlist.trackIds.size} tracks", covers.firstOrNull())
        }
        parentId == MusicBrowseIds.FAVORITES -> {
            val byId = music.associateBy { it.id }
            state.favorites.mapNotNull(byId::get).sortedWith(compareBy({ alphabeticalTitleSortKey(it.sortTitle) }, { it.id })).map(::entry)
        }
        parentId.startsWith(MusicBrowseIds.ALBUM) -> albumTracks(parentId, music).map(::entry)
        parentId.startsWith(MusicBrowseIds.ARTIST) -> {
            val (libraryId, artistId) = parentId.removePrefix(MusicBrowseIds.ARTIST).split(":", limit = 2).let { it[0] to it.getOrElse(1) { "" } }
            albumFirstItems(music.filter { it.libraryId == libraryId && (it.details as MediaDetails.Music).artistId == artistId }).map(::albumFolder)
        }
        parentId.startsWith(MusicBrowseIds.PLAYLIST) -> {
            val byId = music.associateBy { it.id }
            state.playlists.firstOrNull { it.id == parentId.removePrefix(MusicBrowseIds.PLAYLIST) }?.trackIds.orEmpty().mapNotNull(byId::get).map(::entry)
        }
        else -> emptyList()
    }
}

/** One browse item by ID: a folder or a playable track. */
internal fun browseItem(mediaId: String, tracks: List<CatalogItem>, state: MusicState): BrowseEntry? {
    if (mediaId == MusicBrowseIds.ROOT) return browseRoot()
    playableTracks(tracks).firstOrNull { it.id == mediaId }?.let { return entry(it) }
    val parent = when {
        mediaId.startsWith(MusicBrowseIds.ALBUM) -> MusicBrowseIds.ALBUMS
        mediaId.startsWith(MusicBrowseIds.ARTIST) -> MusicBrowseIds.ARTISTS
        mediaId.startsWith(MusicBrowseIds.PLAYLIST) -> MusicBrowseIds.PLAYLISTS
        else -> MusicBrowseIds.ROOT
    }
    return browseChildren(parent, tracks, state).firstOrNull { it.id == mediaId }
}

/**
 * What to queue when a controller asks for [mediaIds] without full items, as Auto does. A single
 * track that belongs to an album expands to the whole album, starting at that track, so the
 * next button keeps working. Folders expand to their tracks. Unknown IDs are dropped.
 */
internal fun resolvePlayable(mediaIds: List<String>, tracks: List<CatalogItem>, state: MusicState): Pair<List<CatalogItem>, Int> {
    val music = playableTracks(tracks)
    val byId = music.associateBy { it.id }
    if (mediaIds.size == 1) {
        val id = mediaIds.single()
        byId[id]?.let { track ->
            val details = track.details as MediaDetails.Music
            val album = orderedAlbumTracks(music.filter { it.libraryId == track.libraryId && (it.details as MediaDetails.Music).albumId == details.albumId })
            return album to album.indexOfFirst { it.id == id }.coerceAtLeast(0)
        }
        if (id.startsWith(MusicBrowseIds.ALBUM) || id.startsWith(MusicBrowseIds.PLAYLIST) || id == MusicBrowseIds.FAVORITES || id == MusicBrowseIds.RECENT) {
            return browseChildren(id, tracks, state).mapNotNull { byId[it.id] } to 0
        }
        if (id.startsWith(MusicBrowseIds.ARTIST)) {
            return browseChildren(id, tracks, state).flatMap { albumTracks(it.id, music) } to 0
        }
    }
    return mediaIds.mapNotNull(byId::get) to 0
}

/**
 * Tracks for a voice search ("play <query> on CloudShelf"). An album whose title matches plays in
 * order, then an artist's albums, then matching track titles. An empty query plays the library.
 */
internal fun searchPlayable(query: String, tracks: List<CatalogItem>): List<CatalogItem> {
    val music = playableTracks(tracks)
    val byAlbum = { list: List<CatalogItem> ->
        list.groupBy { it.libraryId to (it.details as MediaDetails.Music).albumId }.values.flatMap(::orderedAlbumTracks)
    }
    val wanted = query.trim()
    if (wanted.isEmpty()) return byAlbum(music)
    fun matches(text: String?) = text != null && text.contains(wanted, ignoreCase = true)
    val details = { item: CatalogItem -> item.details as MediaDetails.Music }
    music.filter { matches(details(it).album) }.takeIf { it.isNotEmpty() }?.let { return byAlbum(it) }
    music.filter { matches(details(it).artist) || matches(details(it).albumArtist) }.takeIf { it.isNotEmpty() }?.let { return byAlbum(it) }
    return music.filter { matches(it.title) }
}

private fun albumTracks(albumFolderId: String, music: List<CatalogItem>): List<CatalogItem> {
    val (libraryId, albumId) = albumFolderId.removePrefix(MusicBrowseIds.ALBUM).split(":", limit = 2).let { it[0] to it.getOrElse(1) { "" } }
    return orderedAlbumTracks(music.filter { it.libraryId == libraryId && (it.details as MediaDetails.Music).albumId == albumId })
}

private fun albumFolder(album: CatalogItem): BrowseEntry {
    val details = album.details as MediaDetails.Music
    return BrowseEntry(MusicBrowseIds.album(album.libraryId, details.albumId), album.title, details.artist, album.coverUrl)
}

/** The Media3 item for a browse entry: the shared playable item for a track, a folder otherwise. */
internal fun BrowseEntry.toMediaItem(): MediaItem = track?.let(::musicMediaItem) ?: MediaItem.Builder()
    .setMediaId(id)
    .setMediaMetadata(
        MediaMetadata.Builder()
            .setTitle(title)
            .setSubtitle(subtitle)
            .setArtworkUri(artworkUrl?.let(Uri::parse))
            .setIsBrowsable(true)
            .setIsPlayable(id != MusicBrowseIds.ROOT && id != MusicBrowseIds.ALBUMS && id != MusicBrowseIds.ARTISTS && id != MusicBrowseIds.PLAYLISTS)
            .setMediaType(
                when {
                    id.startsWith(MusicBrowseIds.ALBUM) -> MediaMetadata.MEDIA_TYPE_ALBUM
                    id.startsWith(MusicBrowseIds.ARTIST) -> MediaMetadata.MEDIA_TYPE_ARTIST
                    id.startsWith(MusicBrowseIds.PLAYLIST) || id == MusicBrowseIds.FAVORITES -> MediaMetadata.MEDIA_TYPE_PLAYLIST
                    id == MusicBrowseIds.ALBUMS -> MediaMetadata.MEDIA_TYPE_FOLDER_ALBUMS
                    id == MusicBrowseIds.ARTISTS -> MediaMetadata.MEDIA_TYPE_FOLDER_ARTISTS
                    id == MusicBrowseIds.PLAYLISTS -> MediaMetadata.MEDIA_TYPE_FOLDER_PLAYLISTS
                    else -> MediaMetadata.MEDIA_TYPE_FOLDER_MIXED
                },
            )
            .build(),
    )
    .build()
