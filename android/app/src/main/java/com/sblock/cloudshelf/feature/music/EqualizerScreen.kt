package com.sblock.cloudshelf.feature.music

import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle

/** The device equalizer's bands as vertical sliders, its presets, and bass boost. Saved per device. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun EqualizerScreen(onBack: () -> Unit) {
    val context = LocalContext.current
    val sound by MusicPlayerService.sound.collectAsStateWithLifecycle()
    val info = sound.equalizer
    // Local copy so sliders feel immediate; the service is told on release.
    var levels by remember(sound.settings.bandLevelsMb, info.bandCenterHz.size) {
        mutableStateOf(sound.settings.bandLevelsMb.takeIf { it.size == info.bandCenterHz.size } ?: List(info.bandCenterHz.size) { 0 })
    }
    var bass by remember(sound.settings.bassBoostStrength) { mutableStateOf(sound.settings.bassBoostStrength) }
    LaunchedEffect(Unit) { (context.applicationContext as com.sblock.cloudshelf.CloudShelfApplication).musicPlayer.connect() }
    fun push(settings: SoundSettings) = MusicPlayerService.setSound(context, settings)
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Equalizer") },
                navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back") } },
                actions = {
                    Switch(
                        checked = sound.settings.equalizerEnabled,
                        onCheckedChange = { push(sound.settings.copy(equalizerEnabled = it, bandLevelsMb = levels, bassBoostStrength = bass)) },
                        modifier = Modifier.padding(end = 12.dp).testTag("equalizer-switch"),
                    )
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
            )
        },
    ) { padding ->
        Column(Modifier.padding(padding).fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp, vertical = 12.dp)) {
            if (info.bandCenterHz.isEmpty()) {
                Text(
                    "The equalizer becomes available once a track has started playing on this device.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                return@Column
            }
            Text("Presets", style = MaterialTheme.typography.titleMedium)
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilterChip(
                    selected = sound.settings.equalizerEnabled && sound.settings.presetName == null && levels.all { it == 0 },
                    onClick = { levels = List(info.bandCenterHz.size) { 0 }; push(sound.settings.copy(equalizerEnabled = true, bandLevelsMb = levels, presetName = null)) },
                    label = { Text("Flat") },
                )
                info.presets.forEach { name ->
                    FilterChip(
                        selected = sound.settings.equalizerEnabled && sound.settings.presetName == name,
                        onClick = { MusicPlayerService.usePreset(context, name) },
                        label = { Text(name) },
                    )
                }
            }
            Spacer(Modifier.height(12.dp))
            Text("Bands", style = MaterialTheme.typography.titleMedium)
            Row(Modifier.fillMaxWidth().padding(vertical = 8.dp), horizontalArrangement = Arrangement.SpaceEvenly) {
                info.bandCenterHz.forEachIndexed { index, centerHz ->
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        Text("${levels.getOrNull(index)?.div(100) ?: 0} dB", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        VerticalSlider(
                            value = (levels.getOrNull(index) ?: 0).toFloat(),
                            range = info.minLevelMb.toFloat()..info.maxLevelMb.toFloat(),
                            enabled = sound.settings.equalizerEnabled,
                            onValueChange = { value -> levels = levels.toMutableList().also { it[index] = value.toInt() } },
                            onValueChangeFinished = { push(sound.settings.copy(equalizerEnabled = true, bandLevelsMb = levels, presetName = null)) },
                            height = 200.dp,
                        )
                        Text(if (centerHz >= 1000) "${centerHz / 1000}k" else "$centerHz", style = MaterialTheme.typography.labelSmall)
                    }
                }
            }
            Spacer(Modifier.height(12.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Bass boost", style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f))
                Text("${bass / 10}%", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Slider(
                value = bass.toFloat(),
                onValueChange = { bass = it.toInt() },
                onValueChangeFinished = { push(sound.settings.copy(equalizerEnabled = true, bandLevelsMb = levels, bassBoostStrength = bass)) },
                valueRange = 0f..1000f,
                enabled = sound.settings.equalizerEnabled,
            )
            Spacer(Modifier.height(8.dp))
            TextButton(onClick = { levels = List(info.bandCenterHz.size) { 0 }; bass = 0; push(sound.settings.copy(equalizerEnabled = false, bandLevelsMb = levels, presetName = null, bassBoostStrength = 0)) }) {
                Text("Reset and turn off")
            }
        }
    }
}

/** A slider turned on its side. [height] is the slider's length on screen. */
@Composable
private fun VerticalSlider(
    value: Float,
    range: ClosedFloatingPointRange<Float>,
    enabled: Boolean,
    onValueChange: (Float) -> Unit,
    onValueChangeFinished: () -> Unit,
    height: androidx.compose.ui.unit.Dp,
) {
    Slider(
        value = value,
        onValueChange = onValueChange,
        onValueChangeFinished = onValueChangeFinished,
        valueRange = range,
        enabled = enabled,
        modifier = Modifier
            .graphicsLayer { rotationZ = -90f }
            .layout { measurable, constraints ->
                val placeable = measurable.measure(
                    androidx.compose.ui.unit.Constraints(
                        minWidth = constraints.minHeight, maxWidth = constraints.maxHeight,
                        minHeight = constraints.minWidth, maxHeight = constraints.maxWidth,
                    ),
                )
                layout(placeable.height, placeable.width) {
                    placeable.place(-(placeable.width - placeable.height) / 2, (placeable.width - placeable.height) / 2)
                }
            }
            .width(height)
            .height(40.dp),
    )
}
