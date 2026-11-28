package com.sblock.cloudshelf.feature.music

import androidx.compose.foundation.background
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
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.ui.artwork.ArtworkImage
import com.sblock.cloudshelf.ui.collection.MediaCard
import com.sblock.cloudshelf.ui.collection.ShelfSelectionHost
import com.sblock.cloudshelf.ui.collection.rememberShelfSelection

/** One artist: their poster as the backdrop, every album, and play or shuffle everything. */
@Composable
fun ArtistScreen(
    name: String,
    albums: List<MediaItem>,
    tracks: List<MediaItem>,
    backdropUrl: String?,
    onBack: () -> Unit,
    onAlbum: (MediaItem) -> Unit,
    onPlayAll: (Boolean) -> Unit,
    onPlayNext: () -> Unit,
    onAddToQueue: () -> Unit,
) {
    val selection = rememberShelfSelection(name)
    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        ShelfSelectionHost(selection, albums, onAlbum, Modifier.fillMaxSize()) { primary, rowHeight ->
        BoxWithConstraints {
            val compact = maxWidth < 600.dp
            val margin = if (compact) 16.dp else 24.dp
            val columns = (maxWidth / if (compact) 150.dp else 180.dp).toInt().coerceAtLeast(2)
            val backdropHeight = if (compact) 240.dp else 300.dp
            LazyColumn(Modifier.fillMaxSize().testTag("artist-screen"), contentPadding = PaddingValues(bottom = 24.dp + rowHeight)) {
                item(key = "backdrop") {
                    Box(Modifier.fillMaxWidth().height(backdropHeight)) {
                        ArtworkImage(backdropUrl ?: albums.firstNotNullOfOrNull { it.coverUrl }, name, Modifier.fillMaxSize(), contentScale = ContentScale.Crop, alpha = .9f)
                        Box(Modifier.fillMaxSize().background(Brush.verticalGradient(listOf(Color.Black.copy(alpha = .35f), Color.Transparent, MaterialTheme.colorScheme.background))))
                        IconButton(onClick = onBack, Modifier.padding(4.dp).align(Alignment.TopStart)) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back", tint = Color.White) }
                        Column(Modifier.align(Alignment.BottomStart).padding(horizontal = margin, vertical = 10.dp)) {
                            Text(name, style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.SemiBold)
                            Text(
                                "${albums.size} ${if (albums.size == 1) "album" else "albums"} · ${tracks.size} ${if (tracks.size == 1) "track" else "tracks"}",
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                style = MaterialTheme.typography.bodyMedium,
                            )
                        }
                    }
                }
                item(key = "actions") {
                    Row(Modifier.fillMaxWidth().padding(horizontal = margin, vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(onClick = { onPlayAll(false) }, enabled = tracks.isNotEmpty(), modifier = Modifier.weight(1f)) { Text("Play all") }
                        OutlinedButton(onClick = { onPlayAll(true) }, enabled = tracks.isNotEmpty(), modifier = Modifier.weight(1f)) { Text("Shuffle") }
                    }
                    Row(Modifier.fillMaxWidth().padding(horizontal = margin), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(onClick = onPlayNext, enabled = tracks.isNotEmpty(), modifier = Modifier.weight(1f)) { Text("Play next") }
                        OutlinedButton(onClick = onAddToQueue, enabled = tracks.isNotEmpty(), modifier = Modifier.weight(1f)) { Text("Add to queue") }
                    }
                    Spacer(Modifier.height(8.dp))
                }
                items(albums.chunked(columns), key = { row -> row.joinToString(",") { it.id } }) { row ->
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
