package com.sblock.cloudshelf.feature.music

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.SkipNext
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.rememberSwipeToDismissBoxState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.sblock.cloudshelf.ui.artwork.ArtworkImage

/**
 * The persistent bar above the navigation. Shows while a queue exists, even when paused. Swipe it
 * sideways or tap Close while paused to stop and close it. Closing keeps the saved queue, as the
 * service does for a queue left paused for [IDLE_QUEUE_TIMEOUT_MS]; Clear in the queue sheet empties it.
 */
@Composable
fun MusicMiniPlayer(player: MusicPlayerConnection, onOpen: () -> Unit, applyNavigationInset: Boolean = false) {
    val state by player.state.collectAsStateWithLifecycle()
    val item = state.current ?: return
    val insetModifier = if (applyNavigationInset) {
        Modifier.windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom))
    } else {
        Modifier
    }
    // Keyed by track so a new queue never inherits a half-finished dismissal.
    val dismiss = androidx.compose.runtime.key(item.mediaId) {
        rememberSwipeToDismissBoxState(confirmValueChange = {
            if (it != SwipeToDismissBoxValue.Settled) player.close()
            it != SwipeToDismissBoxValue.Settled
        })
    }
    SwipeToDismissBox(dismiss, backgroundContent = {}, modifier = insetModifier) {
        Surface(
            color = MaterialTheme.colorScheme.surfaceContainerHigh,
            tonalElevation = 4.dp,
            modifier = Modifier.fillMaxWidth().clickable(onClick = onOpen).testTag("music-mini-player"),
        ) {
            Column {
                Row(
                    Modifier.padding(start = 12.dp, end = 4.dp, top = 6.dp, bottom = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    ArtworkImage(
                        item.mediaMetadata.artworkUri?.toString(),
                        null,
                        Modifier.size(46.dp).clip(RoundedCornerShape(4.dp)),
                        contentScale = ContentScale.Crop,
                    )
                    Column(Modifier.weight(1f)) {
                        Text(item.mediaMetadata.title?.toString().orEmpty(), maxLines = 1, overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.Medium)
                        Text(
                            state.error ?: item.mediaMetadata.artist?.toString().orEmpty(),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            style = MaterialTheme.typography.bodySmall,
                            color = if (state.error != null) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    PlayPauseButton(state, onClick = player::playPause, size = 40.dp, iconSize = 28.dp)
                    if (state.showPlay) {
                        IconButton(onClick = player::close, modifier = Modifier.testTag("music-mini-close")) {
                            Icon(Icons.Filled.Close, "Close player, keep the queue")
                        }
                    } else {
                        IconButton(onClick = player::next, enabled = state.hasNext) {
                            Icon(Icons.Filled.SkipNext, "Next")
                        }
                    }
                }
                val progress = if (state.durationMs > 0) (state.positionMs.toFloat() / state.durationMs).coerceIn(0f, 1f) else 0f
                LinearProgressIndicator(
                    progress = { progress },
                    modifier = Modifier.fillMaxWidth().height(2.dp),
                    trackColor = MaterialTheme.colorScheme.surfaceContainerHighest,
                    drawStopIndicator = {},
                )
            }
        }
    }
}

/**
 * Play or pause from the shared state: Pause shows as soon as the player intends to play, with a
 * buffering ring until audio flows, so a second tap never undoes the first.
 */
@Composable
internal fun PlayPauseButton(
    state: MusicPlayerUiState,
    onClick: () -> Unit,
    size: Dp,
    iconSize: Dp,
    modifier: Modifier = Modifier,
    filled: Boolean = false,
) {
    val label = if (state.showPlay) "Play" else "Pause"
    Box(modifier.size(size), contentAlignment = Alignment.Center) {
        if (filled) {
            Surface(
                onClick = onClick,
                enabled = state.connected,
                shape = androidx.compose.foundation.shape.CircleShape,
                color = MaterialTheme.colorScheme.primary,
                contentColor = MaterialTheme.colorScheme.onPrimary,
                modifier = Modifier.size(size).semantics { contentDescription = label }.testTag("play-pause"),
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Icon(if (state.showPlay) Icons.Filled.PlayArrow else Icons.Filled.Pause, null, Modifier.size(iconSize))
                }
            }
        } else {
            IconButton(onClick = onClick, enabled = state.connected, modifier = Modifier.size(size).testTag("play-pause")) {
                Icon(if (state.showPlay) Icons.Filled.PlayArrow else Icons.Filled.Pause, label, Modifier.size(iconSize))
            }
        }
        AnimatedVisibility(visible = state.buffering) {
            CircularProgressIndicator(
                modifier = Modifier.size(size),
                strokeWidth = 2.dp,
                color = if (filled) MaterialTheme.colorScheme.onPrimary else MaterialTheme.colorScheme.primary,
            )
        }
    }
}
