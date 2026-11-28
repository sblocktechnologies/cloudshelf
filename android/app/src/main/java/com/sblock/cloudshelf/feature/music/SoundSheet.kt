package com.sblock.cloudshelf.feature.music

import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.delay

private val SPEEDS = listOf(0.75f, 1f, 1.25f, 1.5f, 2f)
private val SLEEP_MINUTES = listOf(15, 30, 45, 60, 90)

/** Loudness normalization, sleep timer, playback speed, and the way to the equalizer. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun SoundSheet(player: MusicPlayerConnection, onEqualizer: () -> Unit, onDismiss: () -> Unit) {
    val context = LocalContext.current
    val sound by MusicPlayerService.sound.collectAsStateWithLifecycle()
    val state by player.state.collectAsStateWithLifecycle()
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(sound.sleepEndsAtMs) { while (sound.sleepEndsAtMs != null) { now = System.currentTimeMillis(); delay(1000) } }
    ModalBottomSheet(onDismissRequest = onDismiss, modifier = Modifier.testTag("sound-sheet")) {
        Column(Modifier.fillMaxWidth().padding(bottom = 24.dp)) {
            Text("Sound", style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(horizontal = 20.dp, vertical = 4.dp))
            ListItem(
                headlineContent = { Text("Loudness normalization") },
                supportingContent = { Text("Match every album and track to the same level. Uses the album's gain when you play a whole album.") },
                trailingContent = {
                    Switch(
                        checked = sound.settings.loudnessNormalization,
                        onCheckedChange = { MusicPlayerService.setSound(context, sound.settings.copy(loudnessNormalization = it)) },
                        modifier = Modifier.testTag("loudness-switch"),
                    )
                },
            )
            ListItem(
                headlineContent = { Text("Equalizer") },
                supportingContent = {
                    Text(
                        when {
                            !sound.settings.equalizerEnabled -> "Off"
                            sound.settings.presetName != null -> sound.settings.presetName!!
                            else -> "Custom"
                        },
                    )
                },
                trailingContent = { TextButton(onClick = { onDismiss(); onEqualizer() }) { Text("Open") } },
            )
            Text("Sleep timer", style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(horizontal = 20.dp, vertical = 6.dp))
            val endsAt = sound.sleepEndsAtMs
            if (endsAt != null) {
                Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp), verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                    Text("Pausing in ${formatPlaybackTime((endsAt - now).coerceAtLeast(0))}", Modifier.weight(1f), color = MaterialTheme.colorScheme.primary)
                    TextButton(onClick = { MusicPlayerService.setSleepTimer(context, null) }) { Text("Cancel") }
                }
            }
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 20.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                SLEEP_MINUTES.forEach { minutes ->
                    FilterChip(
                        selected = false,
                        onClick = { MusicPlayerService.setSleepTimer(context, System.currentTimeMillis() + minutes * 60_000L) },
                        label = { Text("$minutes min") },
                    )
                }
                FilterChip(
                    selected = false,
                    onClick = {
                        val remaining = (state.durationMs - state.positionMs).coerceAtLeast(1000)
                        MusicPlayerService.setSleepTimer(context, System.currentTimeMillis() + remaining)
                    },
                    enabled = state.durationMs > 0,
                    label = { Text("End of track") },
                )
            }
            Spacer(Modifier.height(10.dp))
            Text("Speed", style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(horizontal = 20.dp, vertical = 6.dp))
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 20.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                SPEEDS.forEach { speed ->
                    FilterChip(
                        selected = kotlin.math.abs(state.speed - speed) < 0.01f,
                        onClick = {
                            player.setSpeed(speed)
                            MusicPlayerService.setSound(context, sound.settings.copy(playbackSpeed = speed))
                        },
                        label = { Text(if (speed == 1f) "Normal" else "${speed}×") },
                    )
                }
            }
        }
    }
}
