package com.sblock.cloudshelf.feature.music

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.PlaylistAdd
import androidx.compose.material.icons.automirrored.outlined.PlaylistPlay
import androidx.compose.material.icons.automirrored.outlined.QueueMusic
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.FavoriteBorder
import androidx.compose.material.icons.outlined.LibraryMusic
import androidx.compose.material.icons.outlined.Person
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.core.model.DownloadState
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.data.MusicPlaylist
import com.sblock.cloudshelf.data.download.MusicDownloadWorker
import com.sblock.cloudshelf.ui.collection.openVerb
import com.sblock.cloudshelf.ui.collection.openVerbIcon
import com.sblock.cloudshelf.ui.detail.DetailAction
import com.sblock.cloudshelf.ui.detail.DetailListRow
import com.sblock.cloudshelf.ui.detail.DetailSection
import com.sblock.cloudshelf.ui.detail.DetailStatus
import com.sblock.cloudshelf.ui.detail.MediaDetailLayout
import com.sblock.cloudshelf.ui.detail.displayGenres
import com.sblock.cloudshelf.ui.detail.formatBytes

private val activeDownloadStates = setOf(DownloadState.QUEUED, DownloadState.DOWNLOADING, DownloadState.VERIFYING)

@Composable
fun MusicDetailScreen(
    item: MediaItem,
    albumTracks: List<MediaItem>,
    favorites: Set<String>,
    playlists: List<MusicPlaylist>,
    onFavorite: (String, Boolean) -> Unit,
    onAddToPlaylist: (MusicPlaylist, List<String>) -> Unit,
    onCreatePlaylistWith: (String, List<String>) -> Unit,
    onMusicState: () -> Unit,
    onArtist: () -> Unit,
    onBack: () -> Unit,
    onActivity: (() -> Unit)? = null,
) {
    val context = LocalContext.current
    var pickerTracks by remember { mutableStateOf<List<String>?>(null) }
    val player = (context.applicationContext as CloudShelfApplication).musicPlayer
    val playerState by player.state.collectAsStateWithLifecycle()
    val details = item.details as? MediaDetails.Music
    val queue = orderedAlbumTracks(albumTracks).ifEmpty { listOf(item) }
    val albumQueued = playerState.queue.isNotEmpty() && playerState.queue.map { it.mediaId }.toSet() == queue.map { it.id }.toSet()
    val cachedCount = queue.count { it.isCached }
    val allCached = cachedCount == queue.size
    val active = queue.any { it.downloadState in activeDownloadStates }
    val playable = queue.any { it.primaryFile != null }
    val artist = details?.albumArtist?.takeIf { it.isNotBlank() } ?: details?.artist?.takeIf { it.isNotBlank() }
    val year = details?.year?.toString() ?: details?.date?.take(4)?.takeIf { it.length == 4 && it.all(Char::isDigit) }
    val seconds = queue.sumOf { (it.details as? MediaDetails.Music)?.durationSeconds ?: 0.0 }
    MediaDetailLayout(
        item = item,
        onBack = onBack,
        byline = listOfNotNull(artist, year, "${queue.size} ${if (queue.size == 1) "track" else "tracks"}").joinToString(" · "),
        primary = DetailAction(
            label = when {
                albumQueued && playerState.isPlaying -> "Pause"
                albumQueued -> "Resume"
                else -> openVerb(item.kind)
            },
            icon = if (albumQueued && playerState.isPlaying) Icons.Filled.Pause else openVerbIcon(item.kind),
            enabled = playable,
        ) { player.play(queue) },
        status = when {
            active -> DetailStatus("Downloading. $cachedCount of ${queue.size} on this device", progress = cachedCount.toFloat() / queue.size)
            else -> queue.firstOrNull { it.downloadState == DownloadState.ERROR }?.let { DetailStatus(it.downloadError ?: "Download failed", isError = true) }
        },
        secondary = listOfNotNull(
            when {
                active -> DetailAction("Cancel download", Icons.Outlined.Close) {
                    queue.filter { it.downloadState in activeDownloadStates }.forEach { MusicDownloadWorker.cancel(context, it.id) }
                }
                !allCached -> DetailAction("Download", Icons.Outlined.Download) { MusicDownloadWorker.enqueueAlbum(context, queue) }
                else -> null
            },
            DetailAction("Add to playlist", Icons.AutoMirrored.Outlined.PlaylistAdd) { pickerTracks = queue.map { it.id } },
        ),
        more = listOfNotNull(
            DetailAction("Play next", Icons.AutoMirrored.Outlined.PlaylistPlay, enabled = playable) { player.playNext(queue) },
            DetailAction("Add to queue", Icons.AutoMirrored.Outlined.QueueMusic, enabled = playable) { player.addToQueue(queue) },
            DetailAction("Artist", Icons.Outlined.Person, onClick = onArtist),
            DetailAction("Music library", Icons.Outlined.LibraryMusic, onClick = onMusicState),
            DetailAction("Remove download", Icons.Outlined.Delete, destructive = true) { MusicDownloadWorker.removeAlbum(context, queue) }
                .takeIf { allCached },
        ),
        facts = listOfNotNull(
            artist?.let { "Artist" to it },
            details?.date?.let { "Released" to it },
            "Tracks" to queue.size.toString(),
            ("Length" to formatAlbumLength(seconds)).takeIf { seconds > 0 },
            details?.genres?.let(::displayGenres)?.let { "Genre" to it },
            details?.codec?.takeIf { it.isNotBlank() }?.let { "Format" to it.uppercase() },
            queue.sumOf { track -> track.files.sumOf { it.size } }.takeIf { it > 0 }?.let { "Size" to formatBytes(it) },
            when {
                allCached -> "Stored" to "On this device"
                cachedCount > 0 -> "Stored" to "$cachedCount of ${queue.size} tracks on this device"
                else -> null
            },
        ),
        // The album is a shelf entry made from its tracks: it has no text or files of its own.
        summary = null,
        showFiles = false,
        onActivity = onActivity,
        activityItemIds = queue.mapTo(mutableSetOf()) { it.id },
        sections = {
            MusicTrackListing(
                queue = queue,
                favorites = favorites,
                playerState = playerState,
                onFavorite = onFavorite,
                onAddToPlaylist = { track -> pickerTracks = listOf(track.id) },
                onPlay = { track -> player.play(queue, track.id) },
                onPlayNext = { track -> player.playNext(listOf(track)) },
                onAddToQueue = { track -> player.addToQueue(listOf(track)) },
                onOffline = { track ->
                    if (track.isCached) MusicDownloadWorker.remove(context, track.id)
                    else if (track.downloadState in activeDownloadStates) MusicDownloadWorker.cancel(context, track.id)
                    else MusicDownloadWorker.enqueue(context, track.id)
                },
            )
        },
    )
    pickerTracks?.let { ids ->
        PlaylistPickerSheet(
            playlists = playlists,
            trackIds = ids,
            onAddTo = { playlist -> onAddToPlaylist(playlist, ids) },
            onCreateAndAdd = { name -> onCreatePlaylistWith(name, ids) },
            onDismiss = { pickerTracks = null },
        )
    }
}

/**
 * The album's tracks. A tap plays a track, or pauses the one that is playing. The heart keeps
 * a favorite. Everything else a track can do is behind its own More button.
 */
@Composable
internal fun ColumnScope.MusicTrackListing(
    queue: List<MediaItem>,
    favorites: Set<String>,
    playerState: MusicPlayerUiState,
    onFavorite: (String, Boolean) -> Unit,
    onAddToPlaylist: (MediaItem) -> Unit,
    onPlay: (MediaItem) -> Unit,
    onPlayNext: (MediaItem) -> Unit,
    onAddToQueue: (MediaItem) -> Unit,
    onOffline: (MediaItem) -> Unit,
) {
    DetailSection("Tracks") {
        queue.forEach { track ->
            val trackDetails = track.details as MediaDetails.Music
            val prefix = if ((trackDetails.discTotal ?: 1) > 1) "${trackDetails.discNumber ?: 1}." else ""
            val current = playerState.isCurrent(track.id)
            val favorite = track.id in favorites
            val downloading = track.downloadState in activeDownloadStates
            val hasFile = track.primaryFile != null
            DetailListRow(
                title = track.title,
                leading = if (current) (if (playerState.isPlaying) "▶" else "❚❚") else "$prefix${trackDetails.trackNumber ?: "-"}",
                supporting = listOfNotNull(
                    trackDetails.durationSeconds?.let(::formatDuration),
                    when {
                        track.isCached -> "On this device"
                        downloading -> "Downloading"
                        track.downloadState == DownloadState.ERROR -> "Download failed"
                        else -> null
                    },
                ).joinToString(" · "),
                highlighted = current,
                enabled = hasFile,
                onClickLabel = if (current && playerState.isPlaying) "Pause" else "Play",
                onClick = { onPlay(track) },
            ) {
                IconButton(onClick = { onFavorite(track.id, !favorite) }) {
                    Icon(
                        if (favorite) Icons.Filled.Favorite else Icons.Outlined.FavoriteBorder,
                        if (favorite) "Remove from favorites" else "Add to favorites",
                        tint = if (favorite) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                var menu by remember(track.id) { mutableStateOf(false) }
                Box {
                    IconButton(onClick = { menu = true }) {
                        Icon(Icons.Filled.MoreVert, "More for ${track.title}", tint = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                        DropdownMenuItem(
                            text = { Text("Play next") },
                            leadingIcon = { Icon(Icons.AutoMirrored.Outlined.PlaylistPlay, null) },
                            enabled = hasFile,
                            onClick = { menu = false; onPlayNext(track) },
                        )
                        DropdownMenuItem(
                            text = { Text("Add to queue") },
                            leadingIcon = { Icon(Icons.AutoMirrored.Outlined.QueueMusic, null) },
                            enabled = hasFile,
                            onClick = { menu = false; onAddToQueue(track) },
                        )
                        DropdownMenuItem(
                            text = { Text("Add to playlist") },
                            leadingIcon = { Icon(Icons.AutoMirrored.Outlined.PlaylistAdd, null) },
                            onClick = { menu = false; onAddToPlaylist(track) },
                        )
                        DropdownMenuItem(
                            text = { Text(if (track.isCached) "Remove download" else if (downloading) "Cancel download" else "Download") },
                            leadingIcon = { Icon(if (track.isCached) Icons.Outlined.Delete else if (downloading) Icons.Outlined.Close else Icons.Outlined.Download, null) },
                            onClick = { menu = false; onOffline(track) },
                        )
                    }
                }
            }
        }
    }
}

internal fun orderedAlbumTracks(tracks: List<MediaItem>): List<MediaItem> = tracks.sortedWith(compareBy(
    { (it.details as? MediaDetails.Music)?.discNumber ?: 1 },
    { (it.details as? MediaDetails.Music)?.trackNumber ?: Int.MAX_VALUE },
    { it.sortTitle },
))

private fun formatDuration(seconds: Double): String {
    val total = seconds.toLong().coerceAtLeast(0)
    return "%d:%02d".format(total / 60, total % 60)
}

private fun formatAlbumLength(seconds: Double): String {
    val minutes = (seconds / 60).toLong().coerceAtLeast(1)
    return if (minutes >= 60) "${minutes / 60} hr ${minutes % 60} min" else "$minutes min"
}
