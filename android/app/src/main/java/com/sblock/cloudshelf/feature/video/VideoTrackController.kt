package com.sblock.cloudshelf.feature.video

import android.content.Context
import android.os.Bundle
import android.view.accessibility.CaptioningManager
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.util.UnstableApi
import org.json.JSONArray
import org.json.JSONObject

@OptIn(UnstableApi::class)
class VideoTrackController(private val context: Context, private val player: Player, private val publish: (Bundle) -> Unit) {
    private val store = context.getSharedPreferences("video_track_preferences", Context.MODE_PRIVATE)
    private var applying = false
    private var rows = emptyList<Row>()
    private var notice = ""
    var failure: String = ""
    private var audioMode = "auto"
    private var textMode = "auto"
    private data class Row(val track: VideoTrack, val group: Tracks.Group?, val index: Int, val status: String) {
        val playable get() = group?.isTrackSupported(index) == true
        val selected get() = group?.isTrackSelected(index) == true
    }
    private fun extras() = player.currentMediaItem?.mediaMetadata?.extras ?: Bundle.EMPTY
    private fun itemKey() = player.currentMediaItem?.mediaId.orEmpty()
    private fun seriesKey() = extras().getString("seriesKey").orEmpty()
    private fun choice(kind: String): JSONObject? {
        val item = store.getString("item:${itemKey()}:$kind", null)
        val series = seriesKey().takeIf { it.isNotBlank() }?.let { store.getString("series:$it:$kind", null) }
        return (item ?: series)?.let { runCatching { JSONObject(it) }.getOrNull() }
    }

    fun preferenceJson(): JSONObject {
        store.getString("languages", null)?.let { return JSONObject(it) }
        val locales = context.resources.configuration.locales
        val device = (0 until locales.size()).map { locales[it].toLanguageTag() }
        val captions = context.getSystemService(CaptioningManager::class.java)
        return JSONObject().put("audio", "").put("subtitles", (listOfNotNull(captions?.locale?.toLanguageTag()) + device).distinct().joinToString(", "))
            .put("understood", device.joinToString(", ")).put("always", false).put("captions", captions?.isEnabled == true)
            .put("audioDescription", false).put("automaticForced", true).put("preferOriginal", false)
    }
    private fun preferences(): PlaybackLanguages {
        val p = preferenceJson()
        fun list(key: String) = p.optString(key).split(',').mapNotNull(::normalizeLanguage).distinct()
        return PlaybackLanguages(list("audio"), list("subtitles"), list("understood"), p.optBoolean("always"), p.optBoolean("captions"), p.optBoolean("audioDescription"), p.optBoolean("automaticForced", true), p.optBoolean("preferOriginal"))
    }

    fun command(args: Bundle) {
        when (args.getString("action")) {
            "preferences" -> {
                val value = runCatching { JSONObject(args.getString("value").orEmpty()) }.getOrNull() ?: return
                store.edit().putString("languages", value.toString()).apply()
            }
            "select" -> {
                // A dialog from the previous episode must not target the new item.
                if (args.getString("item") != itemKey() || args.getString("revision") != extras().getString("revision")) return
                val kind = args.getString("kind")?.takeIf { it in setOf("audio", "text") } ?: return
                val mode = args.getString("mode")?.takeIf { it in setOf("auto", "off", "manual") } ?: return
                if (kind == "audio" && mode == "off") return
                val value = JSONObject().put("mode", mode).put("revision", extras().getString("revision"))
                if (mode == "manual") {
                    val row = rows.singleOrNull { it.track.id == args.getString("track") && it.track.kind == kind && it.playable } ?: return
                    value.put("track", TrackJson.encode(row.track))
                }
                val editor = store.edit()
                if (args.getBoolean("series") && seriesKey().isNotBlank()) {
                    editor.putString("series:${seriesKey()}:$kind", value.toString()).remove("item:${itemKey()}:$kind")
                } else editor.putString("item:${itemKey()}:$kind", value.toString())
                editor.apply()
            }
            else -> return
        }
        resolve()
    }

    fun transition() {
        failure = ""
        rows = runCatching { TrackJson.inventory(JSONObject(extras().getString("inventory", "{}"))) }.getOrDefault(emptyList()).map { Row(it, null, 0, "Not yet assessed") }
        notice = "Assessing tracks"
        // No stale overrides and no forced text/audio selection before policy assessment.
        player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
            .clearOverridesOfType(C.TRACK_TYPE_AUDIO).clearOverridesOfType(C.TRACK_TYPE_TEXT)
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true).setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, true).build()
        updateStatus()
    }

    fun resolve() {
        if (applying || player.currentTracks.isEmpty) { updateStatus(); return }
        applying = true
        try {
            val sources = runCatching { TrackJson.inventory(JSONObject(extras().getString("inventory", "{}"))) }.getOrDefault(emptyList())
            val runtime = player.currentTracks.groups.filter { it.type == C.TRACK_TYPE_AUDIO || it.type == C.TRACK_TYPE_TEXT }.flatMap { group ->
                (0 until group.length).map { index ->
                    val f = group.getTrackFormat(index)
                    Triple(group, index, VideoTrack(f.id ?: "runtime:${group.type}:${player.currentTracks.groups.indexOf(group)}:$index", if (group.type == C.TRACK_TYPE_AUDIO) "audio" else "text",
                        title = f.label.orEmpty(), rawLanguage = f.language, codec = codecForMime(if (f.sampleMimeType == "application/x-media3-cues") f.codecs else f.sampleMimeType), channels = f.channelCount.coerceAtLeast(0),
                        default = f.selectionFlags and C.SELECTION_FLAG_DEFAULT != 0, forced = f.selectionFlags and C.SELECTION_FLAG_FORCED != 0,
                        dispositions = roleDispositions(f.roleFlags), languageKnown = false, mime = f.sampleMimeType.orEmpty()))
                }
            }
            val matched = runtime.associate { (group, index, track) -> (group to index) to matchRuntimeTrack(track, sources, runtime.map { it.third }) }
            val result = mutableListOf<Row>()
            sources.forEach { source ->
                val entry = runtime.singleOrNull { matched[it.first to it.second]?.id == source.id }
                val status = when {
                    entry == null && source.external && extras().getString("sourceMode") == "Local" -> "Unavailable in this path: sidecar not stored locally or not supported"
                    entry == null -> "Unavailable in this path: extractor omitted track or metadata match is ambiguous"
                    !entry.first.isTrackSupported(entry.second) -> "Unsupported by this renderer/device"
                    source.codec in setOf("ass", "ssa") -> "Limited fidelity: basic ASS only; no attached fonts, animation or karaoke"
                    else -> "Available (rendering still needs validation)"
                }
                result += Row(source, entry?.first, entry?.second ?: 0, status)
            }
            runtime.filter { matched[it.first to it.second] == null }.forEach { (group, index, track) ->
                result += Row(track.copy(id = "runtime:${track.id}:${player.currentTracks.groups.indexOf(group)}:$index", rawLanguage = null, languageHint = track.rawLanguage.orEmpty(), hintBasis = "extractor report; source match unavailable"), group, index,
                    if (group.isTrackSupported(index)) "Available; source metadata unverified" else "Unsupported by this renderer/device")
            }
            rows = result
            val available = rows.filter { it.playable }.map { it.track }
            val prefs = preferences()
            val messages = mutableListOf<String>()
            fun decide(kind: String, auto: () -> TrackDecision): VideoTrack? {
                val saved = choice(kind)
                val mode = saved?.optString("mode", "auto") ?: "auto"
                if (kind == "audio") audioMode = mode else textMode = mode
                if (mode == "off") return null
                if (mode == "manual") {
                    val selected = saved?.optJSONObject("track")?.let(TrackJson::decode)
                    if (selected != null) {
                        val pool = available.filter { it.kind == kind }
                        val exact = if (saved.optString("revision") == extras().getString("revision")) pool.singleOrNull { it.id == selected.id && it.revision == selected.revision } else null
                        val semantic = TrackPolicy.manual(selected.semantic, pool)
                        if (exact != null || semantic != null) return exact ?: semantic
                    }
                    messages += "Saved $kind choice is missing, ambiguous or unsupported. Intent retained; Auto applies to this item."
                }
                val resultAuto = auto()
                if (resultAuto.notice.isNotBlank()) messages += resultAuto.notice
                return resultAuto.track
            }
            val audio = decide("audio") { TrackPolicy.audio(available.filter { it.kind == "audio" }, prefs) }
            val text = decide("text") { TrackPolicy.subtitles(available.filter { it.kind == "text" }, audio, prefs) }
            val builder = player.trackSelectionParameters.buildUpon()
            for ((type, selected) in listOf(C.TRACK_TYPE_AUDIO to audio, C.TRACK_TYPE_TEXT to text)) {
                builder.clearOverridesOfType(type).setTrackTypeDisabled(type, selected == null)
                val row = rows.singleOrNull { it.track.id == selected?.id && it.track.kind == selected.kind }
                if (row?.group != null) builder.setOverrideForType(TrackSelectionOverride(row.group.mediaTrackGroup, row.index))
            }
            val parameters = builder.build()
            if (parameters != player.trackSelectionParameters) player.trackSelectionParameters = parameters
            notice = messages.joinToString("\n")
        } finally { applying = false }
        updateStatus()
    }

    fun updateStatus() {
        val value = JSONObject().put("item", itemKey()).put("revision", extras().getString("revision")).put("source", extras().getString("sourceMode", "Direct"))
            .put("sourceNotice", extras().getString("sourceNotice", "")).put("notice", notice).put("failure", failure)
            .put("audioMode", audioMode).put("textMode", textMode).put("preferences", preferenceJson()).put("hasSeries", seriesKey().isNotBlank())
            .put("state", when (player.playbackState) { Player.STATE_BUFFERING -> "Buffering"; Player.STATE_READY -> if (player.isPlaying) "Playing" else "Paused"; Player.STATE_ENDED -> "Ended"; else -> "Loading / stopped" })
            .put("bufferedMs", player.totalBufferedDuration).put("positionMs", player.currentPosition)
            .put("tracks", JSONArray(rows.map { row -> TrackJson.encode(row.track).put("status", row.status).put("playable", row.playable).put("selected", row.selected) }))
        publish(Bundle().apply { putString(SNAPSHOT, value.toString()) })
    }

    companion object {
        const val COMMAND = "cloudshelf.video.tracks"
        const val SNAPSHOT = "videoTracks"
        fun roleDispositions(flags: Int): Map<String, Int> = buildMap {
            for ((flag, key) in listOf(C.ROLE_FLAG_MAIN to "main", C.ROLE_FLAG_ALTERNATE to "alternate", C.ROLE_FLAG_COMMENTARY to "comment", C.ROLE_FLAG_DUB to "dub", C.ROLE_FLAG_SUPPLEMENTARY to "supplementary", C.ROLE_FLAG_CAPTION to "captions", C.ROLE_FLAG_DESCRIBES_VIDEO to "visual_impaired", C.ROLE_FLAG_DESCRIBES_MUSIC_AND_SOUND to "hearing_impaired")) if (flags and flag != 0) put(key, 1)
        }
        fun roleFlags(track: VideoTrack): Int {
            var result = 0
            for ((flag, key) in listOf(C.ROLE_FLAG_MAIN to "main", C.ROLE_FLAG_ALTERNATE to "alternate", C.ROLE_FLAG_COMMENTARY to "comment", C.ROLE_FLAG_DUB to "dub", C.ROLE_FLAG_SUPPLEMENTARY to "supplementary", C.ROLE_FLAG_CAPTION to "captions", C.ROLE_FLAG_DESCRIBES_VIDEO to "visual_impaired", C.ROLE_FLAG_DESCRIBES_MUSIC_AND_SOUND to "hearing_impaired")) if ((track.dispositions[key] ?: 0) != 0) result = result or flag
            return result
        }
    }
}
