package com.sblock.cloudshelf.feature.music

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.data.api.CloudShelfApi
import com.sblock.cloudshelf.data.api.RemoteLyrics
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Lyrics per track, fetched once per process. A track without lyrics is remembered as empty. */
class LyricsStore(private val api: CloudShelfApi) {
    private val cache = java.util.concurrent.ConcurrentHashMap<String, java.util.Optional<RemoteLyrics>>()

    suspend fun lyrics(itemId: String): Result<RemoteLyrics?> = withContext(Dispatchers.IO) {
        cache[itemId]?.let { return@withContext Result.success(it.orElse(null)) }
        runCatching { api.musicLyrics(itemId) }.onSuccess { cache[itemId] = java.util.Optional.ofNullable(it) }
    }
}

/** The index of the synced line that is current at [positionMs], or -1 before the first line. */
internal fun activeLyricIndex(timesMs: List<Long?>, positionMs: Long): Int {
    var active = -1
    timesMs.forEachIndexed { index, time ->
        if (time != null && time <= positionMs) active = index
    }
    return active
}

/** Synced lines follow playback and seek on tap; plain lyrics just scroll. */
@Composable
internal fun LyricsPanel(itemId: String, positionMs: Long, onSeek: (Long) -> Unit, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val store = (context.applicationContext as CloudShelfApplication).lyricsStore
    var result by remember(itemId) { mutableStateOf<Result<RemoteLyrics?>?>(null) }
    LaunchedEffect(itemId) { result = store.lyrics(itemId) }
    val listState = rememberLazyListState()
    var followed by remember(itemId) { mutableStateOf(-1) }
    Box(modifier.testTag("lyrics-panel"), contentAlignment = Alignment.Center) {
        val outcome = result
        when {
            outcome == null -> CircularProgressIndicator()
            outcome.isFailure -> Text("Lyrics could not be loaded.", color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
            outcome.getOrNull() == null -> Text("No lyrics for this track.", color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
            else -> {
                val lyrics = outcome.getOrNull()!!
                val synced = lyrics.kind == "synced"
                val active = if (synced) activeLyricIndex(lyrics.lines.map { it.timeMs }, positionMs) else -1
                LaunchedEffect(active) {
                    if (synced && active >= 0 && active != followed) {
                        followed = active
                        listState.animateScrollToItem((active - 2).coerceAtLeast(0))
                    }
                }
                LazyColumn(Modifier.fillMaxSize(), state = listState, contentPadding = PaddingValues(horizontal = 24.dp, vertical = 32.dp)) {
                    itemsIndexed(lyrics.lines) { index, line ->
                        val current = index == active
                        Column(
                            Modifier.fillMaxWidth()
                                .then(if (synced && line.timeMs != null) Modifier.clickable { onSeek(line.timeMs) } else Modifier)
                                .padding(vertical = 6.dp),
                        ) {
                            Text(
                                line.text.ifBlank { "♪" },
                                style = if (synced) MaterialTheme.typography.titleLarge else MaterialTheme.typography.bodyLarge,
                                fontWeight = if (current) FontWeight.Bold else FontWeight.Normal,
                                color = when {
                                    current -> MaterialTheme.colorScheme.primary
                                    synced && (active < 0 || index > active) -> MaterialTheme.colorScheme.onSurfaceVariant
                                    synced -> MaterialTheme.colorScheme.onSurface.copy(alpha = .55f)
                                    else -> MaterialTheme.colorScheme.onSurface
                                },
                                textAlign = if (synced) TextAlign.Center else TextAlign.Start,
                                modifier = Modifier.fillMaxWidth(),
                            )
                        }
                    }
                }
            }
        }
    }
}
