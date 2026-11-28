package com.sblock.cloudshelf.feature.music

import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.data.MusicPlaylist
import com.sblock.cloudshelf.data.MusicState
import com.sblock.cloudshelf.ui.artwork.ArtworkImage
import com.sblock.cloudshelf.ui.collection.CollectionShelf
import com.sblock.cloudshelf.ui.collection.LibraryLayout
import com.sblock.cloudshelf.ui.collection.MediaCard
import com.sblock.cloudshelf.ui.collection.ShelfSelectionHost
import com.sblock.cloudshelf.ui.collection.rememberShelfSelection
import com.sblock.cloudshelf.ui.collection.albumFirstItems
import com.sblock.cloudshelf.ui.collection.alphabeticalTitleSortKey
import com.sblock.cloudshelf.ui.collection.searchableText

internal enum class MusicSort(val label: String) { TITLE("Title"), ARTIST("Artist"), YEAR("Year") }

data class MusicArtist(val libraryId: String, val id: String, val name: String, val albumCount: Int, val artworkUrl: String?)

/** Artists across a set of tracks, ordered by name. */
internal fun musicArtists(tracks: List<MediaItem>): List<MusicArtist> =
    tracks.filter { it.details is MediaDetails.Music }
        .groupBy { it.libraryId to (it.details as MediaDetails.Music).artistId }
        .map { (key, members) ->
            val details = members.first().details as MediaDetails.Music
            MusicArtist(
                libraryId = key.first,
                id = key.second,
                name = details.artist,
                albumCount = members.map { (it.details as MediaDetails.Music).albumId }.distinct().size,
                artworkUrl = members.firstNotNullOfOrNull { it.backdropUrl } ?: members.firstNotNullOfOrNull { it.coverUrl },
            )
        }
        .sortedWith(compareBy({ alphabeticalTitleSortKey(it.name) }, { it.id }))

/** Albums sorted the chosen way, with an optional genre and search filter. */
internal fun sortedAlbums(albums: List<MediaItem>, sort: MusicSort, genre: String?, query: String): List<MediaItem> {
    val filtered = albums.filter { album ->
        val details = album.details as? MediaDetails.Music
        (genre == null || details?.genres?.any { it.equals(genre, ignoreCase = true) } == true) &&
            (query.isBlank() || searchableText(album).contains(query, ignoreCase = true))
    }
    return when (sort) {
        MusicSort.TITLE -> filtered
        MusicSort.ARTIST -> filtered.sortedWith(compareBy({ alphabeticalTitleSortKey((it.details as MediaDetails.Music).artist) }, { alphabeticalTitleSortKey(it.sortTitle) }))
        MusicSort.YEAR -> filtered.sortedWith(compareByDescending<MediaItem> { (it.details as MediaDetails.Music).year ?: Int.MIN_VALUE }.thenBy { alphabeticalTitleSortKey(it.sortTitle) })
    }
}

/** Albums of the tracks played most recently, newest first, from the play history. */
internal fun recentlyPlayedAlbums(history: List<String>, tracks: List<MediaItem>, albums: List<MediaItem>, limit: Int = 12): List<MediaItem> {
    val albumOf = tracks.associate { it.id to ((it.details as? MediaDetails.Music)?.albumId to it.libraryId) }
    val byAlbum = albums.associateBy { ((it.details as MediaDetails.Music).albumId to it.libraryId) }
    return history.mapNotNull { albumOf[it] }.distinct().mapNotNull { byAlbum[it] }.take(limit)
}

/** The music library as sections: recently played, playlists, artists, albums, with sort and genre filters. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MusicHomeScreen(
    title: String,
    tracks: List<MediaItem>,
    state: MusicState,
    onBack: () -> Unit,
    onAlbum: (MediaItem) -> Unit,
    onArtist: (MusicArtist) -> Unit,
    onPlaylist: (String) -> Unit,
    onCreatePlaylist: (String) -> Unit,
    onPlayAll: (List<MediaItem>, Boolean) -> Unit,
) {
    var search by rememberSaveable { mutableStateOf("") }
    var sortName by rememberSaveable { mutableStateOf(MusicSort.TITLE.name) }
    var genre by rememberSaveable { mutableStateOf("") }
    var creating by remember { mutableStateOf(false) }
    val sort = MusicSort.entries.firstOrNull { it.name == sortName } ?: MusicSort.TITLE
    val albums = remember(tracks) { albumFirstItems(tracks) }
    val artists = remember(tracks) { musicArtists(tracks) }
    val genres = remember(albums) { albums.flatMap { (it.details as MediaDetails.Music).genres }.map { it.trim() }.filter { it.isNotBlank() }.distinct().sortedBy { it.lowercase() } }
    val visibleAlbums = remember(albums, sort, genre, search) { sortedAlbums(albums, sort, genre.takeIf { it.isNotBlank() }, search) }
    val recent = remember(state.history, tracks, albums) { recentlyPlayedAlbums(state.history.map { it.trackId }, tracks, albums) }
    val byId = remember(tracks) { tracks.associateBy { it.id } }
    val browsing = search.isNotBlank() || genre.isNotBlank()
    val selection = rememberShelfSelection(title)
    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        ShelfSelectionHost(selection, albums, onAlbum, Modifier.fillMaxSize()) { primary, rowHeight ->
        BoxWithConstraints {
            val compact = maxWidth < 600.dp
            val margin = if (compact) 16.dp else 24.dp
            val columns = (maxWidth / if (compact) 150.dp else 180.dp).toInt().coerceAtLeast(2)
            Column(Modifier.fillMaxSize()) {
                TopAppBar(
                    title = { Text(title, style = MaterialTheme.typography.titleLarge, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back") } },
                    actions = {
                        TextButton(onClick = { onPlayAll(tracks, true) }, enabled = tracks.isNotEmpty()) { Text("Shuffle all") }
                    },
                    colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                )
                LazyColumn(Modifier.fillMaxSize().testTag("music-home"), contentPadding = PaddingValues(bottom = 24.dp + rowHeight)) {
                    item(key = "search") {
                        OutlinedTextField(
                            search,
                            { search = it },
                            Modifier.fillMaxWidth().padding(horizontal = margin, vertical = 8.dp),
                            placeholder = { Text("Search albums, artists, genres") },
                            singleLine = true,
                        )
                        Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = margin), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            MusicSort.entries.forEach { option ->
                                FilterChip(selected = sort == option, onClick = { sortName = option.name }, label = { Text(option.label) })
                            }
                            if (genres.isNotEmpty()) {
                                Box(Modifier.width(1.dp).height(32.dp).background(MaterialTheme.colorScheme.outlineVariant))
                                genres.forEach { value ->
                                    FilterChip(selected = genre.equals(value, true), onClick = { genre = if (genre.equals(value, true)) "" else value }, label = { Text(value) })
                                }
                            }
                        }
                    }
                    if (!browsing && recent.isNotEmpty()) {
                        item(key = "recent") {
                            CollectionShelf(
                                title = "Recently played", subtitle = "${recent.size} albums", collection = recent, layout = LibraryLayout.COVERS,
                                selection = selection, shelfKey = "recent", onPrimary = primary,
                            )
                        }
                    }
                    if (!browsing) {
                        item(key = "playlists-header") { SectionHeader("Playlists", margin) { TextButton(onClick = { creating = true }) { Icon(Icons.Outlined.Add, null, Modifier.size(18.dp)); Spacer(Modifier.width(4.dp)); Text("New") } } }
                        item(key = "favorites") {
                            val favoriteTracks = state.favorites.mapNotNull(byId::get)
                            PlaylistRow(
                                name = "Favorites",
                                count = favoriteTracks.size,
                                covers = favoriteTracks.mapNotNull { it.coverUrl }.distinct().take(4),
                                icon = { Icon(Icons.Filled.Favorite, null, tint = MaterialTheme.colorScheme.primary) },
                                margin = margin,
                                onClick = { onPlaylist(FAVORITES_PLAYLIST_ID) },
                            )
                        }
                        items(state.playlists, key = { "playlist-${it.id}" }) { playlist ->
                            PlaylistRow(
                                name = playlist.name + if (playlist.isLocal) " · not synced yet" else "",
                                count = playlist.trackIds.size,
                                covers = playlist.trackIds.mapNotNull { byId[it]?.coverUrl }.distinct().take(4),
                                icon = null,
                                margin = margin,
                                onClick = { onPlaylist(playlist.id) },
                            )
                        }
                        if (artists.isNotEmpty()) {
                            item(key = "artists-header") { SectionHeader("Artists", margin) { Text("${artists.size}", color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.labelSmall) } }
                            item(key = "artists") {
                                LazyRow(contentPadding = PaddingValues(horizontal = margin), horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                                    items(artists, key = { "${it.libraryId}:${it.id}" }) { artist -> ArtistBubble(artist) { onArtist(artist) } }
                                }
                            }
                        }
                    }
                    item(key = "albums-header") {
                        SectionHeader(if (browsing) "Results" else "Albums", margin) {
                            Text("${visibleAlbums.size} of ${albums.size}", color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.labelSmall)
                        }
                    }
                    if (visibleAlbums.isEmpty()) {
                        item(key = "empty") {
                            Text("No albums match.", Modifier.padding(horizontal = margin, vertical = 24.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                    items(visibleAlbums.chunked(columns), key = { row -> row.joinToString(",") { it.id } }) { row ->
                        Row(Modifier.fillMaxWidth().padding(horizontal = margin, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                            row.forEach { album ->
                                MediaCard(
                                    album, { selection.tap("albums", album, primary) }, Modifier.weight(1f),
                                    selected = selection.isSelected("albums", album),
                                    onFocused = { selection.select("albums", album.id) },
                                )
                            }
                            repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
                        }
                    }
                }
            }
        }
        }
    }
    if (creating) PlaylistNameDialog("New playlist", "", "Create", onConfirm = onCreatePlaylist) { creating = false }
}

internal const val FAVORITES_PLAYLIST_ID = "favorites"

@Composable
private fun SectionHeader(title: String, margin: androidx.compose.ui.unit.Dp, trailing: @Composable () -> Unit) {
    Row(Modifier.fillMaxWidth().padding(start = margin, end = margin - 4.dp, top = 14.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, style = MaterialTheme.typography.headlineSmall, modifier = Modifier.weight(1f))
        trailing()
    }
}

@Composable
private fun PlaylistRow(name: String, count: Int, covers: List<String>, icon: (@Composable () -> Unit)?, margin: androidx.compose.ui.unit.Dp, onClick: () -> Unit) {
    Surface(onClick = onClick, color = androidx.compose.ui.graphics.Color.Transparent, modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.padding(horizontal = margin, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            CoverMosaic(covers, 52.dp)
            Column(Modifier.weight(1f)) {
                Text(name, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text("$count ${if (count == 1) "track" else "tracks"}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            icon?.invoke()
        }
    }
}

/** Up to four covers in a square, like a stack of discs. */
@Composable
internal fun CoverMosaic(covers: List<String>, size: androidx.compose.ui.unit.Dp) {
    Box(Modifier.size(size).clip(RoundedCornerShape(size / 10)).background(MaterialTheme.colorScheme.surfaceContainerHighest)) {
        when {
            covers.isEmpty() -> Unit
            covers.size < 4 -> ArtworkImage(covers.first(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
            else -> Column(Modifier.fillMaxSize()) {
                Row(Modifier.weight(1f)) { ArtworkImage(covers[0], null, Modifier.weight(1f).fillMaxSize(), contentScale = ContentScale.Crop); ArtworkImage(covers[1], null, Modifier.weight(1f).fillMaxSize(), contentScale = ContentScale.Crop) }
                Row(Modifier.weight(1f)) { ArtworkImage(covers[2], null, Modifier.weight(1f).fillMaxSize(), contentScale = ContentScale.Crop); ArtworkImage(covers[3], null, Modifier.weight(1f).fillMaxSize(), contentScale = ContentScale.Crop) }
            }
        }
    }
}

@Composable
private fun ArtistBubble(artist: MusicArtist, onClick: () -> Unit) {
    Column(Modifier.width(92.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Surface(onClick = onClick, shape = CircleShape, color = MaterialTheme.colorScheme.surfaceContainerHighest, modifier = Modifier.size(84.dp)) {
            ArtworkImage(artist.artworkUrl, artist.name, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        }
        Spacer(Modifier.height(6.dp))
        Text(artist.name, style = MaterialTheme.typography.labelMedium, maxLines = 2, overflow = TextOverflow.Ellipsis, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
        Text("${artist.albumCount} ${if (artist.albumCount == 1) "album" else "albums"}", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}
