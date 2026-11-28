package com.sblock.cloudshelf.feature.video

import android.os.Bundle
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import org.json.JSONObject

@Composable
fun VideoPlaybackControls(
    snapshot: String, command: (Bundle) -> Unit, external: () -> Unit, modifier: Modifier = Modifier,
    /** Counts taps on the bar's Tracks place, which opens the audio and subtitle choices. */
    tracksRequests: Int = 0,
    /** Counts taps on the bar's More place, which shows or hides the playback status. */
    statusRequests: Int = 0,
) {
    val data = remember(snapshot) { runCatching { JSONObject(snapshot) }.getOrDefault(JSONObject()) }
    var showTracks by remember { mutableStateOf(false) }
    var showPreferences by remember { mutableStateOf(false) }
    var showStatus by remember { mutableStateOf(false) }
    var details by remember { mutableStateOf<String?>(null) }
    var forSeries by remember { mutableStateOf(false) }
    fun action(name: String) = command(Bundle().apply { putString("action", name) })
    var handledTracks by remember { mutableStateOf(tracksRequests) }
    var handledStatus by remember { mutableStateOf(statusRequests) }
    androidx.compose.runtime.LaunchedEffect(tracksRequests) { if (tracksRequests != handledTracks) { handledTracks = tracksRequests; showTracks = true } }
    androidx.compose.runtime.LaunchedEffect(statusRequests) { if (statusRequests != handledStatus) { handledStatus = statusRequests; showStatus = !showStatus } }
    val statusOpen = showStatus || data.optString("failure").isNotBlank()
    // Nothing sits at the top while a video plays. The status only appears when asked for from the bar's
    // More place, or when something has gone wrong or needs saying.
    if (statusOpen || data.optString("notice").isNotBlank()) Surface(modifier, color = MaterialTheme.colorScheme.surface.copy(alpha = 0.94f)) {
        Column(Modifier.padding(horizontal = 8.dp)) {
            if (statusOpen) {
                Text("${data.optString("source", "Direct")} · ${data.optString("state", "Loading")}", style = MaterialTheme.typography.labelLarge, modifier = Modifier.padding(top = 8.dp))
                val values = data.optJSONArray("tracks")
                val selected = (0 until (values?.length() ?: 0)).map { values!!.getJSONObject(it) }.filter { it.optBoolean("selected") }
                Text(selected.joinToString("\n") { "${it.optString("kind")}: ${it.optString("title").ifBlank { it.optString("id") }}" }.ifBlank { "No selected tracks yet" }, style = MaterialTheme.typography.bodySmall)
                Text(listOf(data.optString("sourceNotice"), data.optString("notice"), data.optString("failure")).filter { it.isNotBlank() }.joinToString("\n"), style = MaterialTheme.typography.bodySmall)
                Row {
                    TextButton(onClick = { action("retry") }) { Text("Retry") }
                    TextButton(onClick = { action("cancel") }) { Text("Cancel loading") }
                    TextButton(onClick = external) { Text("External player") }
                }
            } else if (data.optString("notice").isNotBlank()) {
                Text(data.optString("notice"), style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(bottom = 4.dp))
            }
        }
    }
    if (showTracks) AlertDialog(
        onDismissRequest = { showTracks = false }, title = { Text("Audio and subtitles") },
        text = {
            Column {
                if (data.optBoolean("hasSeries")) Row(Modifier.clickable { forSeries = !forSeries }) {
                    Checkbox(forSeries, { forSeries = it }); Text("Remember for this series", Modifier.padding(top = 12.dp))
                }
                Text("Otherwise, choices apply to this item only.", style = MaterialTheme.typography.bodySmall)
                LazyColumn(Modifier.weight(1f, fill = false)) {
                    for (kind in listOf("text", "audio")) {
                        item { Text(if (kind == "text") "Subtitles (${data.optString("textMode", "auto")})" else "Audio (${data.optString("audioMode", "auto")})", style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(top = 12.dp)) }
                        fun choose(mode: String, track: String = "") {
                            command(Bundle().apply {
                                putString("action", "select"); putString("item", data.optString("item")); putString("revision", data.optString("revision"))
                                putString("kind", kind); putString("mode", mode); putString("track", track); putBoolean("series", forSeries)
                            })
                        }
                        item { TextButton(onClick = { choose("auto") }) { Text("Auto") } }
                        if (kind == "text") item { TextButton(onClick = { choose("off") }) { Text("Off (including forced)") } }
                        val values = data.optJSONArray("tracks")
                        val tracks = (0 until (values?.length() ?: 0)).map { values!!.getJSONObject(it) }.filter { it.optString("kind") == kind }
                        if (tracks.isEmpty()) item { Text("No tracks discovered yet", style = MaterialTheme.typography.bodySmall) }
                        items(tracks, key = { "$kind:${it.optString("id")}" }) { row ->
                            val track = TrackJson.decode(row)
                            val description = trackDescription(track) + "\n" + row.optString("status")
                            Column(Modifier.fillMaxWidth().clickable {
                                if (row.optBoolean("playable")) choose("manual", track.id) else details = description + "\nTry a compatible external player. No conversion or track substitution will run automatically."
                            }.padding(vertical = 8.dp)) {
                                Text((if (row.optBoolean("selected")) "✓ " else "") + track.title.ifBlank { "Track ${track.id}" }, style = MaterialTheme.typography.titleSmall)
                                Text(description, style = MaterialTheme.typography.bodySmall)
                            }
                            HorizontalDivider()
                        }
                    }
                    item { Text("ASS: basic styles and positions only. No full animation, karaoke or attached-font fidelity. PGS uses native bitmaps, not OCR. Audio/video decoding depends on the device and output route.", style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 12.dp)) }
                }
            }
        },
        confirmButton = { TextButton(onClick = { showTracks = false }) { Text("Done") } },
        dismissButton = { TextButton(onClick = { showPreferences = true }) { Text("Languages") } },
    )
    if (showPreferences) LanguagePreferencesDialog(data.optJSONObject("preferences") ?: JSONObject(), onDismiss = { showPreferences = false }) { value ->
        command(Bundle().apply { putString("action", "preferences"); putString("value", value.toString()) }); showPreferences = false
    }
    details?.let { text -> AlertDialog(onDismissRequest = { details = null }, title = { Text("Track details") }, text = { Text(text) }, confirmButton = { TextButton(onClick = { details = null }) { Text("OK") } }) }
}

fun trackDescription(track: VideoTrack): String = buildList {
    add(if (track.language == null) "Language unknown${if (track.rawLanguage != null) " (${track.rawLanguage})" else if (track.languageKnown) " (tag absent)" else " (source tag unavailable)"}" else "${java.util.Locale.forLanguageTag(track.language!!).displayName} [${track.rawLanguage}] → ${track.language}")
    add("${track.codec.ifBlank { "Unknown codec" }} · ${if (track.external) "external" else "embedded"} · ${track.id}")
    if (track.channels > 0) add("${track.channels} channels ${track.layout} ${track.profile} ${track.sampleRate.takeIf { it.isNotBlank() }?.let { "$it Hz" }.orEmpty()}")
    if (track.pairedFileId.isNotBlank()) add("Bitmap pair with ${track.pairedFileId}; this playback path is not supported")
    val flags = listOfNotNull("default".takeIf { track.default }, "forced".takeIf { track.forced }) + track.roles.sorted()
    if (flags.isNotEmpty()) add(flags.joinToString(", "))
    if (track.signs && !track.forced) add("Signs/songs hint from title; not verified")
    if (track.fullHint) add("Dialogue hint from title; not verified")
    if (track.sdh && track.roles.none { it in setOf("captions", "hearing_impaired") }) add("Accessibility hint from title; not verified")
    if (track.languageHint.isNotBlank()) add("Hint: ${track.languageHint} (${track.hintBasis})")
}.joinToString("\n")

@Composable
private fun LanguagePreferencesDialog(initial: JSONObject, onDismiss: () -> Unit, save: (JSONObject) -> Unit) {
    var audio by remember { mutableStateOf(initial.optString("audio")) }
    var subtitles by remember { mutableStateOf(initial.optString("subtitles")) }
    var understood by remember { mutableStateOf(initial.optString("understood")) }
    var always by remember { mutableStateOf(initial.optBoolean("always")) }
    var captions by remember { mutableStateOf(initial.optBoolean("captions")) }
    var description by remember { mutableStateOf(initial.optBoolean("audioDescription")) }
    var forced by remember { mutableStateOf(initial.optBoolean("automaticForced", true)) }
    var original by remember { mutableStateOf(initial.optBoolean("preferOriginal")) }
    AlertDialog(onDismissRequest = onDismiss, title = { Text("Playback languages") }, text = {
        LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            item { Text("Ordered language tags, separated by commas. Script and region are kept. Initial defaults use device and caption settings. Manual track choices take priority.", style = MaterialTheme.typography.bodySmall) }
            item { OutlinedTextField(audio, { audio = it }, label = { Text("Audio order (blank: file default)") }) }
            item { OutlinedTextField(subtitles, { subtitles = it }, label = { Text("Subtitle order") }) }
            item { OutlinedTextField(understood, { understood = it }, label = { Text("Understood audio languages") }) }
            item { PreferenceCheck("Prefer identified original audio", original) { original = it } }
            item { PreferenceCheck("Always show dialogue subtitles", always) { always = it } }
            item { PreferenceCheck("Prefer SDH / captions", captions) { captions = it } }
            item { PreferenceCheck("Prefer audio description", description) { description = it } }
            item { PreferenceCheck("Auto forced/signs when dialogue is not needed", forced) { forced = it } }
            item { Text("With Always and captions off, Auto uses dialogue subtitles when audio is not understood. No matching language means no automatic subtitles.", style = MaterialTheme.typography.bodySmall) }
        }
    }, confirmButton = { TextButton(onClick = { save(JSONObject().put("audio", audio).put("subtitles", subtitles).put("understood", understood).put("always", always).put("captions", captions).put("audioDescription", description).put("automaticForced", forced).put("preferOriginal", original)) }) { Text("Save") } }, dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } })
}
@Composable
private fun PreferenceCheck(label: String, checked: Boolean, changed: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().clickable { changed(!checked) }) { Checkbox(checked, changed); Text(label, Modifier.padding(top = 12.dp)) }
}
