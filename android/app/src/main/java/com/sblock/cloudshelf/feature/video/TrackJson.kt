package com.sblock.cloudshelf.feature.video

import org.json.JSONArray
import org.json.JSONObject

object TrackJson {
    fun inventory(data: JSONObject): List<VideoTrack> {
        val delivery = data.optJSONArray("sourceTextTracks") ?: data.optJSONArray("textTracks") ?: JSONArray()
        val files = (0 until delivery.length()).map { delivery.getJSONObject(it) }.filterNot { it.optString("fileId").startsWith("stream-") }.associateBy { it.optString("fileId") }
        val result = mutableListOf<VideoTrack>()
        for ((key, kind) in listOf("audioStreams" to "audio", "subtitleStreams" to "text")) {
            val streams = data.optJSONArray(key) ?: JSONArray()
            for (i in 0 until streams.length()) {
                val s = streams.getJSONObject(i)
                val external = s.optBoolean("external")
                val fileId = if (external) s.optString("fileId") else data.optString("fileId")
                val f = if (external) files[fileId] else null
                val codec = s.optString("codec")
                val raw = if (s.optBoolean("languageKnown")) s.nullable("rawLanguage") else s.nullable("rawLanguage") ?: s.nullable("language")
                val dispositions = s.optJSONObject("dispositions") ?: JSONObject()
                result += VideoTrack(
                    id = if (external) "sidecar:$fileId" else "$kind:${s.optInt("index")}", kind = kind,
                    title = s.optString("title"), rawLanguage = raw, codec = codec,
                    channels = s.optInt("channels"), layout = s.optString("channelLayout"),
                    default = s.optBoolean("default"), forced = s.optBoolean("forced"),
                    dispositions = dispositions.keys().asSequence().associateWith { dispositions.optInt(it) },
                    external = external, sourceIndex = s.optInt("index"), streamId = s.nullable("streamId"),
                    fileId = fileId, revision = if (external) s.optString("fileSha256", f?.optString("fileSha256").orEmpty()) else data.optString("fileSha256"),
                    languageKnown = s.optBoolean("languageKnown"), languageHint = s.optString("languageHint"), hintBasis = s.optString("hintBasis"),
                    mime = if (external && !data.has("sourceTextTracks")) "text/vtt" else subtitleMime(codec), url = f?.optString("url").orEmpty(),
                    profile = s.optString("profile"), sampleRate = s.optString("sampleRate"), pairedFileId = s.optString("pairedFileId"),
                )
            }
        }
        // Older servers can have sidecars without inventory entries.
        for ((id, file) in files) if (result.none { it.external && it.fileId == id }) result += VideoTrack(
            "sidecar:$id", "text", title = file.optString("name"), codec = "webvtt", external = true, fileId = id,
            revision = file.optString("fileSha256"), languageKnown = false, mime = "text/vtt", url = file.optString("url"),
        )
        return result
    }

    fun encode(track: VideoTrack): JSONObject = JSONObject().put("id", track.id).put("kind", track.kind).put("title", track.title)
        .put("rawLanguage", track.rawLanguage ?: JSONObject.NULL).put("codec", track.codec).put("channels", track.channels)
        .put("layout", track.layout).put("default", track.default).put("forced", track.forced).put("dispositions", JSONObject(track.dispositions))
        .put("external", track.external).put("sourceIndex", track.sourceIndex).put("streamId", track.streamId).put("fileId", track.fileId)
        .put("revision", track.revision).put("languageKnown", track.languageKnown).put("languageHint", track.languageHint).put("hintBasis", track.hintBasis)
        .put("mime", track.mime).put("profile", track.profile).put("sampleRate", track.sampleRate).put("pairedFileId", track.pairedFileId) // No URL in session extras or saved track intent.

    fun decode(s: JSONObject): VideoTrack = VideoTrack(
        s.getString("id"), s.getString("kind"), s.optString("title"), s.nullable("rawLanguage"), s.optString("codec"), s.optInt("channels"), s.optString("layout"),
        s.optBoolean("default"), s.optBoolean("forced"), s.optJSONObject("dispositions")?.let { d -> d.keys().asSequence().associateWith { d.optInt(it) } }.orEmpty(),
        s.optBoolean("external"), if (s.has("sourceIndex") && !s.isNull("sourceIndex")) s.optInt("sourceIndex") else null, s.nullable("streamId"),
        s.optString("fileId"), s.optString("revision"), s.optBoolean("languageKnown"), s.optString("languageHint"), s.optString("hintBasis"), s.optString("mime"),
        profile = s.optString("profile"), sampleRate = s.optString("sampleRate"), pairedFileId = s.optString("pairedFileId"),
    )
}

fun JSONObject.nullable(key: String): String? = if (!has(key) || isNull(key)) null else optString(key).takeIf { it.isNotBlank() }
fun subtitleMime(codec: String): String = when (codec.lowercase()) {
    "ass", "ssa" -> "text/x-ssa"
    "srt", "subrip" -> "application/x-subrip"
    "webvtt", "vtt" -> "text/vtt"
    "hdmv_pgs_subtitle", "pgs" -> "application/pgs"
    "mov_text", "tx3g" -> "application/x-quicktime-tx3g"
    "ttml" -> "application/ttml+xml"
    else -> ""
}
fun codecForMime(mime: String?): String = when (mime) {
    "text/x-ssa" -> "ass"
    "application/x-subrip" -> "subrip"
    "text/vtt" -> "webvtt"
    "application/pgs" -> "hdmv_pgs_subtitle"
    "application/x-quicktime-tx3g" -> "mov_text"
    "application/ttml+xml" -> "ttml"
    "audio/mp4a-latm" -> "aac"
    "audio/ac3" -> "ac3"
    "audio/eac3", "audio/eac3-joc" -> "eac3"
    "audio/opus" -> "opus"
    "audio/vorbis" -> "vorbis"
    "audio/flac" -> "flac"
    "audio/mpeg" -> "mp3"
    "audio/vnd.dts", "audio/vnd.dts.hd", "audio/vnd.dts.uhd;profile=p2" -> "dts"
    "audio/true-hd" -> "truehd"
    "audio/alac" -> "alac"
    "audio/ac4" -> "ac4"
    "application/vobsub" -> "dvd_subtitle"
    "application/dvbsubs" -> "dvb_subtitle"
    else -> mime.orEmpty()
}
