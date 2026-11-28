package com.sblock.cloudshelf.feature.music

import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.filled.FavoriteBorder
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Repeat
import androidx.compose.material.icons.filled.RepeatOne
import androidx.compose.material.icons.filled.Shuffle
import androidx.compose.material.icons.filled.SkipNext
import androidx.compose.material.icons.filled.SkipPrevious
import androidx.compose.material.icons.outlined.Album
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.DragHandle
import androidx.compose.material.icons.outlined.QueueMusic
import androidx.compose.material.icons.outlined.Lyrics
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import com.sblock.cloudshelf.ui.artwork.ArtworkImage
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.roundToInt

/** Full-screen transport: the disc in the player, with the queue a sheet away. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NowPlayingScreen(
    player: MusicPlayerConnection,
    favorites: Set<String>,
    playlists: List<com.sblock.cloudshelf.data.MusicPlaylist>,
    onFavorite: (String, Boolean) -> Unit,
    onAddToPlaylist: (com.sblock.cloudshelf.data.MusicPlaylist, List<String>) -> Unit,
    onCreatePlaylistWith: (String, List<String>) -> Unit,
    onOpenAlbum: (String) -> Unit,
    onOpenArtist: (String, String) -> Unit,
    onSavePlaylist: (String, List<String>) -> Unit,
    onEqualizer: () -> Unit,
    onBack: () -> Unit,
    /** Counts taps on the bar's Queue place, which opens the queue. */
    queueRequests: Int = 0,
) {
    val state by player.state.collectAsStateWithLifecycle()
    val item = state.current
    var showQueue by rememberSaveable { mutableStateOf(false) }
    var handledQueueRequests by rememberSaveable { mutableStateOf(queueRequests) }
    androidx.compose.runtime.LaunchedEffect(queueRequests) {
        if (queueRequests != handledQueueRequests) {
            handledQueueRequests = queueRequests
            showQueue = true
        }
    }
    var showPicker by rememberSaveable { mutableStateOf(false) }
    var showSound by rememberSaveable { mutableStateOf(false) }
    var showLyrics by rememberSaveable { mutableStateOf(false) }
    var showMenu by remember { mutableStateOf(false) }
    val hasLyrics = item?.mediaMetadata?.extras?.getString(EXTRA_LYRICS_KIND) != null
    var scrubbing by remember { mutableStateOf<Float?>(null) }
    val background = Brush.verticalGradient(
        listOf(MaterialTheme.colorScheme.surfaceContainerHighest, MaterialTheme.colorScheme.surface),
    )
    BoxWithConstraints(Modifier.fillMaxSize().background(background).windowInsetsPadding(WindowInsets.safeDrawing)) {
        val wide = maxWidth > 640.dp
        val artSize = (if (wide) maxHeight * .62f else maxWidth * .74f).coerceAtMost(420.dp)
        Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 2.dp), verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = onBack) { Icon(Icons.Filled.KeyboardArrowDown, "Back") }
                Text(
                    "Now playing",
                    Modifier.weight(1f),
                    textAlign = TextAlign.Center,
                    style = MaterialTheme.typography.labelLarge,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                if (hasLyrics) {
                    IconButton(onClick = { showLyrics = !showLyrics }, modifier = Modifier.testTag("lyrics-toggle")) {
                        Icon(Icons.Outlined.Lyrics, if (showLyrics) "Hide lyrics" else "Show lyrics", tint = if (showLyrics) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                // The queue opens from the bar's second place, where every screen keeps its own list.
                if (!hasLyrics) Spacer(Modifier.size(48.dp))
            }
            if (item == null) {
                Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                    Text("Nothing playing", color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                return@Column
            }
            val art: @Composable () -> Unit = {
                if (showLyrics && hasLyrics) LyricsPanel(item.mediaId, state.positionMs, onSeek = player::seekTo, modifier = Modifier.size(artSize)) else DiscArtwork(
                    item,
                    playing = state.isPlaying,
                    modifier = Modifier.size(artSize).pointerInput(state.hasNext, state.hasPrevious) {
                        var total = 0f
                        detectHorizontalDragGestures(
                            onDragStart = { total = 0f },
                            onDragEnd = { if (total < -80f) player.next() else if (total > 80f) player.previous() },
                        ) { _, dragAmount -> total += dragAmount }
                    },
                )
            }
            val controls: @Composable (Modifier) -> Unit = { modifier ->
                Column(modifier, horizontalAlignment = Alignment.CenterHorizontally) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(
                                item.mediaMetadata.title?.toString().orEmpty(),
                                style = MaterialTheme.typography.titleLarge,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Text(
                                listOfNotNull(item.mediaMetadata.artist?.toString(), item.mediaMetadata.albumTitle?.toString()).joinToString(" · "),
                                style = MaterialTheme.typography.bodyMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        val favorite = item.mediaId in favorites
                        IconButton(onClick = { onFavorite(item.mediaId, !favorite) }) {
                            Icon(
                                if (favorite) Icons.Filled.Favorite else Icons.Filled.FavoriteBorder,
                                if (favorite) "Remove from favorites" else "Add to favorites",
                                tint = if (favorite) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        Box {
                            IconButton(onClick = { showMenu = true }) { Icon(Icons.Filled.MoreVert, "More", tint = MaterialTheme.colorScheme.onSurfaceVariant) }
                            DropdownMenu(expanded = showMenu, onDismissRequest = { showMenu = false }) {
                                DropdownMenuItem(text = { Text("Go to album") }, leadingIcon = { Icon(Icons.Outlined.Album, null) }, onClick = { showMenu = false; onOpenAlbum(item.mediaId) })
                                DropdownMenuItem(text = { Text("Go to artist") }, onClick = {
                                    showMenu = false
                                    val extras = item.mediaMetadata.extras
                                    val library = extras?.getString(EXTRA_LIBRARY_ID)
                                    val artist = extras?.getString(EXTRA_ARTIST_ID)
                                    if (library != null && artist != null) onOpenArtist(library, artist)
                                })
                                DropdownMenuItem(text = { Text("Add to playlist") }, onClick = { showMenu = false; showPicker = true })
                                DropdownMenuItem(text = { Text("Sound") }, leadingIcon = { Icon(Icons.Outlined.Tune, null) }, onClick = { showMenu = false; showSound = true })
                            }
                        }
                    }
                    Spacer(Modifier.height(8.dp))
                    val duration = state.durationMs.coerceAtLeast(1)
                    val shown = scrubbing ?: (state.positionMs.toFloat() / duration).coerceIn(0f, 1f)
                    Slider(
                        value = shown,
                        onValueChange = { scrubbing = it },
                        onValueChangeFinished = {
                            scrubbing?.let { player.seekTo((it * duration).toLong()) }
                            scrubbing = null
                        },
                        enabled = state.durationMs > 0,
                        modifier = Modifier.fillMaxWidth().testTag("seek-bar"),
                    )
                    Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                        val position = (shown * duration).toLong()
                        Text(formatPlaybackTime(position), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        Text("-" + formatPlaybackTime(state.durationMs - position), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    Spacer(Modifier.height(4.dp))
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceEvenly) {
                        IconButton(onClick = { player.setShuffle(!state.shuffle) }, modifier = Modifier.testTag("shuffle")) {
                            Icon(Icons.Filled.Shuffle, if (state.shuffle) "Shuffle on" else "Shuffle off", tint = if (state.shuffle) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        IconButton(onClick = player::previous, enabled = state.hasPrevious, modifier = Modifier.size(56.dp)) {
                            Icon(Icons.Filled.SkipPrevious, "Previous", Modifier.size(36.dp))
                        }
                        PlayPauseButton(state, onClick = player::playPause, size = 72.dp, iconSize = 40.dp, filled = true)
                        IconButton(onClick = player::next, enabled = state.hasNext, modifier = Modifier.size(56.dp)) {
                            Icon(Icons.Filled.SkipNext, "Next", Modifier.size(36.dp))
                        }
                        IconButton(onClick = player::cycleRepeat, modifier = Modifier.testTag("repeat")) {
                            val on = state.repeatMode != Player.REPEAT_MODE_OFF
                            Icon(
                                if (state.repeatMode == Player.REPEAT_MODE_ONE) Icons.Filled.RepeatOne else Icons.Filled.Repeat,
                                when (state.repeatMode) { Player.REPEAT_MODE_ONE -> "Repeat one"; Player.REPEAT_MODE_ALL -> "Repeat all"; else -> "Repeat off" },
                                tint = if (on) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                    val error = state.error
                    if (error != null) {
                        Row(Modifier.fillMaxWidth().padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                            Text(error, Modifier.weight(1f), color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
                            TextButton(onClick = player::retry) { Text("Retry") }
                        }
                    }
                }
            }
            if (wide) {
                Row(Modifier.fillMaxSize().padding(horizontal = 32.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(40.dp)) {
                    Box(Modifier.weight(1f), contentAlignment = Alignment.Center) { art() }
                    controls(Modifier.weight(1.1f).widthIn(max = 520.dp))
                }
            } else {
                Spacer(Modifier.weight(.6f))
                art()
                Spacer(Modifier.weight(1f))
                controls(Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 8.dp))
                Spacer(Modifier.height(16.dp))
            }
        }
    }
    if (showSound) SoundSheet(player, onEqualizer = onEqualizer, onDismiss = { showSound = false })
    if (showPicker && item != null) {
        PlaylistPickerSheet(
            playlists = playlists,
            trackIds = listOf(item.mediaId),
            onAddTo = { playlist -> onAddToPlaylist(playlist, listOf(item.mediaId)) },
            onCreateAndAdd = { name -> onCreatePlaylistWith(name, listOf(item.mediaId)) },
            onDismiss = { showPicker = false },
        )
    }
    if (showQueue) {
        QueueSheet(
            state = state,
            onDismiss = { showQueue = false },
            onJump = player::seekToIndex,
            onRemove = player::removeFromQueue,
            onMove = player::moveInQueue,
            onClear = { player.clearQueue(); showQueue = false },
            onSave = onSavePlaylist,
        )
    }
}

/** The cover with the disc edge showing behind it, slid out a little further while playing. */
@Composable
private fun DiscArtwork(item: MediaItem, playing: Boolean, modifier: Modifier = Modifier) {
    Box(modifier, contentAlignment = Alignment.CenterStart) {
        val discShift = if (playing) .17f else .09f
        Box(
            Modifier.fillMaxHeight(.88f).aspectRatio(1f)
                .align(Alignment.CenterEnd)
                .offset(x = 0.dp)
                .graphicsLayer { translationX = size.width * discShift }
                .shadow(6.dp, CircleShape)
                .clip(CircleShape)
                .background(Brush.sweepGradient(listOf(Color(0xFF2B2B2E), Color(0xFF6A6A70), Color(0xFF2B2B2E), Color(0xFF8A8A92), Color(0xFF2B2B2E)))),
            contentAlignment = Alignment.Center,
        ) {
            Box(Modifier.fillMaxSize(.3f).clip(CircleShape).background(MaterialTheme.colorScheme.surfaceContainerHighest))
            Box(Modifier.fillMaxSize(.09f).clip(CircleShape).background(MaterialTheme.colorScheme.surface))
        }
        Surface(
            shape = RoundedCornerShape(6.dp),
            shadowElevation = 12.dp,
            modifier = Modifier.fillMaxHeight().aspectRatio(1f).zIndex(1f),
        ) {
            ArtworkImage(item.mediaMetadata.artworkUri?.toString(), item.mediaMetadata.albumTitle?.toString(), Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun QueueSheet(
    state: MusicPlayerUiState,
    onDismiss: () -> Unit,
    onJump: (Int) -> Unit,
    onRemove: (Int) -> Unit,
    onMove: (Int, Int) -> Unit,
    onClear: () -> Unit,
    onSave: (String, List<String>) -> Unit,
) {
    val sheet = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val scope = rememberCoroutineScope()
    var saving by remember { mutableStateOf(false) }
    val listState = rememberLazyListState()
    var dragging by remember { mutableIntStateOf(-1) }
    var dragOffset by remember { mutableFloatStateOf(0f) }
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = sheet) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text("Queue", style = MaterialTheme.typography.titleLarge)
                Text("${state.queue.size} ${if (state.queue.size == 1) "track" else "tracks"} · hold to reorder, swipe to remove", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            TextButton(onClick = { saving = true }, enabled = state.queue.isNotEmpty()) { Text("Save") }
            TextButton(onClick = onClear, enabled = state.queue.isNotEmpty()) { Text("Clear") }
        }
        LazyColumn(Modifier.fillMaxWidth().fillMaxHeight(.8f).testTag("queue-list"), state = listState) {
            itemsIndexed(state.queue, key = { index, item -> "$index:${item.mediaId}" }) { index, item ->
                val current = index == state.index
                val isDragged = dragging == index
                QueueRow(
                    item = item,
                    current = current,
                    modifier = Modifier
                        .zIndex(if (isDragged) 1f else 0f)
                        .graphicsLayer { translationY = if (isDragged) dragOffset else 0f }
                        .pointerInput(index, state.queue.size) {
                            detectDragGesturesAfterLongPress(
                                onDragStart = { dragging = index; dragOffset = 0f },
                                onDragEnd = {
                                    val rowHeight = listState.layoutInfo.visibleItemsInfo.firstOrNull { it.index == index }?.size ?: 1
                                    val target = (index + (dragOffset / rowHeight).roundToInt()).coerceIn(0, state.queue.lastIndex)
                                    if (target != index) onMove(index, target)
                                    dragging = -1; dragOffset = 0f
                                },
                                onDragCancel = { dragging = -1; dragOffset = 0f },
                            ) { change, drag -> change.consume(); dragOffset += drag.y }
                        },
                    onClick = { onJump(index) },
                    onRemove = { onRemove(index) },
                )
            }
        }
        LaunchedEffectScrollToCurrent(listState, state.index)
        Spacer(Modifier.height(24.dp))
    }
    if (saving) {
        var name by remember { mutableStateOf("") }
        AlertDialog(
            onDismissRequest = { saving = false },
            title = { Text("Save queue as playlist") },
            text = { OutlinedTextField(name, { name = it }, label = { Text("Name") }, singleLine = true) },
            confirmButton = {
                TextButton(
                    onClick = { onSave(name.trim(), state.queue.map { it.mediaId }); saving = false; scope.launch { sheet.hide(); onDismiss() } },
                    enabled = name.isNotBlank(),
                ) { Text("Save") }
            },
            dismissButton = { TextButton(onClick = { saving = false }) { Text("Cancel") } },
        )
    }
}

@Composable
private fun LaunchedEffectScrollToCurrent(listState: androidx.compose.foundation.lazy.LazyListState, index: Int) {
    androidx.compose.runtime.LaunchedEffect(Unit) { if (index >= 0) listState.scrollToItem((index - 1).coerceAtLeast(0)) }
}

@Composable
private fun QueueRow(item: MediaItem, current: Boolean, modifier: Modifier, onClick: () -> Unit, onRemove: () -> Unit) {
    var swipe by remember(item.mediaId) { mutableFloatStateOf(0f) }
    Surface(
        onClick = onClick,
        color = if (current) MaterialTheme.colorScheme.primaryContainer.copy(alpha = .45f) else Color.Transparent,
        modifier = modifier.fillMaxWidth()
            .graphicsLayer { translationX = swipe; alpha = 1f - (abs(swipe) / 900f).coerceIn(0f, .6f) }
            .pointerInput(item.mediaId) {
                detectHorizontalDragGestures(
                    onDragEnd = { if (abs(swipe) > 160f) onRemove() else swipe = 0f },
                    onDragCancel = { swipe = 0f },
                ) { change, drag -> change.consume(); swipe += drag }
            },
    ) {
        Row(Modifier.padding(start = 12.dp, end = 4.dp, top = 8.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            ArtworkImage(item.mediaMetadata.artworkUri?.toString(), null, Modifier.size(40.dp).clip(RoundedCornerShape(4.dp)), contentScale = ContentScale.Crop)
            Column(Modifier.weight(1f)) {
                Text(item.mediaMetadata.title?.toString().orEmpty(), maxLines = 1, overflow = TextOverflow.Ellipsis, fontWeight = if (current) FontWeight.SemiBold else FontWeight.Normal)
                Text(item.mediaMetadata.artist?.toString().orEmpty(), maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            IconButton(onClick = onRemove) { Icon(Icons.Outlined.Close, "Remove from queue", tint = MaterialTheme.colorScheme.onSurfaceVariant) }
            Icon(Icons.Outlined.DragHandle, "Drag to reorder", Modifier.width(32.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

