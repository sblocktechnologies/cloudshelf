package com.sblock.cloudshelf.feature.music

import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.layout.Arrangement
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
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.DragHandle
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.MutableFloatState
import androidx.compose.runtime.MutableIntState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.ui.artwork.ArtworkImage
import kotlin.math.roundToInt

/** A playlist, or Favorites: a cover mosaic, play and shuffle, and rows you can drag and remove. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PlaylistScreen(
    name: String,
    tracks: List<MediaItem>,
    editable: Boolean,
    synced: Boolean,
    playerState: MusicPlayerUiState,
    onBack: () -> Unit,
    onPlay: (String?) -> Unit,
    onShuffle: () -> Unit,
    onPlayNext: () -> Unit,
    onAddToQueue: () -> Unit,
    onRename: (String) -> Unit,
    onDelete: () -> Unit,
    onMove: (Int, Int) -> Unit,
    onRemove: (MediaItem) -> Unit,
    onOpenTrack: (MediaItem) -> Unit,
) {
    var menu by remember { mutableStateOf(false) }
    var renaming by remember { mutableStateOf(false) }
    var confirmingDelete by remember { mutableStateOf(false) }
    val listState = rememberLazyListState()
    val dragging = remember { mutableIntStateOf(-1) }
    val dragOffset = remember { mutableFloatStateOf(0f) }
    val totalSeconds = tracks.sumOf { (it.details as? MediaDetails.Music)?.durationSeconds ?: 0.0 }
    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        BoxWithConstraints {
            val margin = if (maxWidth < 600.dp) 16.dp else 24.dp
            Column(Modifier.fillMaxSize()) {
                TopAppBar(
                    title = { Text(name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back") } },
                    actions = {
                        if (editable) {
                            IconButton(onClick = { menu = true }) { Icon(Icons.Filled.MoreVert, "More") }
                            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                                DropdownMenuItem(text = { Text("Rename") }, onClick = { menu = false; renaming = true })
                                DropdownMenuItem(text = { Text("Delete playlist") }, onClick = { menu = false; confirmingDelete = true })
                            }
                        }
                    },
                    colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                )
                LazyColumn(Modifier.fillMaxSize().testTag("playlist-screen"), state = listState, contentPadding = PaddingValues(bottom = 24.dp)) {
                    item(key = "header") {
                        Row(Modifier.fillMaxWidth().padding(horizontal = margin, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                            CoverMosaic(tracks.mapNotNull { it.coverUrl }.distinct().take(4), 120.dp)
                            Column(Modifier.weight(1f)) {
                                Text(name, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
                                Text(
                                    "${tracks.size} ${if (tracks.size == 1) "track" else "tracks"} · ${formatPlaybackTime((totalSeconds * 1000).toLong())}" + if (!synced) " · not synced yet" else "",
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    style = MaterialTheme.typography.bodyMedium,
                                )
                                Spacer(Modifier.height(10.dp))
                                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                    Button(onClick = { onPlay(null) }, enabled = tracks.isNotEmpty()) { Text("Play") }
                                    OutlinedButton(onClick = onShuffle, enabled = tracks.isNotEmpty()) { Text("Shuffle") }
                                }
                            }
                        }
                        Row(Modifier.fillMaxWidth().padding(horizontal = margin), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            OutlinedButton(onClick = onPlayNext, enabled = tracks.isNotEmpty(), modifier = Modifier.weight(1f)) { Text("Play next") }
                            OutlinedButton(onClick = onAddToQueue, enabled = tracks.isNotEmpty(), modifier = Modifier.weight(1f)) { Text("Add to queue") }
                        }
                        if (tracks.isEmpty()) {
                            Text(
                                if (editable) "Nothing here yet. Add tracks from an album or the queue." else "Tap the heart on a track to keep it here.",
                                Modifier.padding(horizontal = margin, vertical = 24.dp),
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        } else if (editable) {
                            Text("Hold a row to reorder", Modifier.padding(horizontal = margin, vertical = 8.dp), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                    itemsIndexed(tracks, key = { index, track -> "$index:${track.id}" }) { index, track ->
                        val current = playerState.isCurrent(track.id)
                        val rowModifier = if (editable) {
                            Modifier.longPressReorder(index, tracks.size, listState, dragging, dragOffset, onMove)
                        } else {
                            Modifier
                        }
                        Surface(
                            onClick = { onPlay(track.id) },
                            color = if (current) MaterialTheme.colorScheme.primaryContainer.copy(alpha = .45f) else Color.Transparent,
                            modifier = rowModifier.fillMaxWidth(),
                        ) {
                            Row(Modifier.padding(start = margin, end = 4.dp, top = 6.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                Text(
                                    if (current) (if (playerState.isPlaying) "▶" else "❚❚") else "${index + 1}",
                                    Modifier.width(26.dp),
                                    style = MaterialTheme.typography.labelMedium,
                                    color = if (current) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                                ArtworkImage(track.coverUrl, null, Modifier.size(44.dp).clip(RoundedCornerShape(4.dp)), contentScale = ContentScale.Crop)
                                Column(Modifier.weight(1f)) {
                                    Text(track.title, maxLines = 1, overflow = TextOverflow.Ellipsis, fontWeight = if (current) FontWeight.SemiBold else FontWeight.Normal, color = if (current) MaterialTheme.colorScheme.primary else Color.Unspecified)
                                    val details = track.details as? MediaDetails.Music
                                    Text(
                                        listOfNotNull(details?.artist, details?.album).joinToString(" · "),
                                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                                TextButton(onClick = { onOpenTrack(track) }) { Text("Album") }
                                IconButton(onClick = { onRemove(track) }) { Icon(Icons.Outlined.Close, if (editable) "Remove from playlist" else "Remove from favorites", tint = MaterialTheme.colorScheme.onSurfaceVariant) }
                                if (editable) Icon(Icons.Outlined.DragHandle, "Drag to reorder", Modifier.width(32.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }
                    }
                }
            }
        }
    }
    if (renaming) PlaylistNameDialog("Rename playlist", name, "Save", onConfirm = onRename) { renaming = false }
    if (confirmingDelete) {
        AlertDialog(
            onDismissRequest = { confirmingDelete = false },
            title = { Text("Delete this playlist?") },
            text = { Text("The tracks stay in your library.") },
            confirmButton = { TextButton(onClick = { confirmingDelete = false; onDelete() }) { Text("Delete") } },
            dismissButton = { TextButton(onClick = { confirmingDelete = false }) { Text("Cancel") } },
        )
    }
}

/** Long press lifts a row; releasing drops it where it was dragged to. Shared by playlists and the queue. */
internal fun Modifier.longPressReorder(
    index: Int,
    count: Int,
    listState: LazyListState,
    dragging: MutableIntState,
    dragOffset: MutableFloatState,
    onMove: (Int, Int) -> Unit,
): Modifier {
    val lifted = dragging.intValue == index
    return this
        .zIndex(if (lifted) 1f else 0f)
        .graphicsLayer { translationY = if (lifted) dragOffset.floatValue else 0f }
        .pointerInput(index, count) {
            detectDragGesturesAfterLongPress(
                onDragStart = { dragging.intValue = index; dragOffset.floatValue = 0f },
                onDragEnd = {
                    val rowHeight = listState.layoutInfo.visibleItemsInfo.firstOrNull { it.index == index + 1 }?.size
                        ?: listState.layoutInfo.visibleItemsInfo.lastOrNull()?.size ?: 1
                    val target = (index + (dragOffset.floatValue / rowHeight).roundToInt()).coerceIn(0, count - 1)
                    if (target != index) onMove(index, target)
                    dragging.intValue = -1; dragOffset.floatValue = 0f
                },
                onDragCancel = { dragging.intValue = -1; dragOffset.floatValue = 0f },
            ) { change, drag -> change.consume(); dragOffset.floatValue += drag.y }
        }
}
