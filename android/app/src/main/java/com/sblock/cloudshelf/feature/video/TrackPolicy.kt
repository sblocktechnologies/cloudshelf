package com.sblock.cloudshelf.feature.video

import java.util.Locale

/** Source identity is file-local. Only semantic intent can cross file revisions. */
data class VideoTrack(
    val id: String,
    val kind: String,
    val title: String = "",
    val rawLanguage: String? = null,
    val codec: String = "",
    val channels: Int = 0,
    val layout: String = "",
    val default: Boolean = false,
    val forced: Boolean = false,
    val dispositions: Map<String, Int> = emptyMap(),
    val external: Boolean = false,
    val sourceIndex: Int? = null,
    val streamId: String? = null,
    val fileId: String = "",
    val revision: String = "",
    val languageKnown: Boolean = true,
    val languageHint: String = "",
    val hintBasis: String = "",
    val mime: String = "",
    val url: String = "",
    val profile: String = "",
    val sampleRate: String = "",
    val pairedFileId: String = "",
) {
    val language: String? get() = normalizeLanguage(rawLanguage)
    val roles: Set<String> get() = dispositions.filterValues { it != 0 }.keys - setOf("default", "forced")
    val commentary: Boolean get() = "comment" in roles || Regex("(?i)\\bcommentary\\b").containsMatchIn(title)
    val description: Boolean get() = "visual_impaired" in roles || "descriptions" in roles
    val sdh: Boolean get() = "hearing_impaired" in roles || "captions" in roles || Regex("(?i)\\b(SDH|CC)\\b").containsMatchIn(title)
    val signs: Boolean get() = forced || Regex("(?i)\\b(signs|songs)\\b").containsMatchIn(title)
    val fullHint: Boolean get() = Regex("(?i)\\bfull (subtitles|dialogue)\\b").containsMatchIn(title)
    val semantic: TrackIntent get() = TrackIntent(language, normalizedTitle(title), roles, forced, sdh, commentary, description, channels, layout)
}

data class TrackIntent(
    val language: String?, val title: String, val roles: Set<String>, val forced: Boolean,
    val sdh: Boolean, val commentary: Boolean, val description: Boolean, val channels: Int, val layout: String,
)

data class PlaybackLanguages(
    val audio: List<String> = emptyList(),
    val subtitles: List<String> = emptyList(),
    val understood: List<String> = emptyList(),
    val always: Boolean = false,
    val captions: Boolean = false,
    val audioDescription: Boolean = false,
    val automaticForced: Boolean = true,
    val preferOriginal: Boolean = false,
)

data class TrackDecision(val track: VideoTrack?, val notice: String = "")

private val languageAliases: Map<String, String> by lazy {
    buildMap {
        Locale.getISOLanguages().forEach { code -> runCatching { Locale(code).isO3Language }.getOrNull()?.let { put(it, code) } }
        putAll(mapOf("fre" to "fr", "ger" to "de", "chi" to "zh", "dut" to "nl", "cze" to "cs", "gre" to "el", "rum" to "ro", "slo" to "sk", "wel" to "cy", "ice" to "is", "per" to "fa", "baq" to "eu", "arm" to "hy", "geo" to "ka", "may" to "ms", "bur" to "my", "alb" to "sq", "mac" to "mk", "tib" to "bo"))
    }
}

fun normalizeLanguage(raw: String?): String? {
    val parts = raw?.trim()?.replace('_', '-')?.lowercase(Locale.ROOT)?.split('-') ?: return null
    if (parts.first() in setOf("", "und", "zxx", "mul")) return null
    return (listOf(languageAliases[parts.first()] ?: parts.first()) + parts.drop(1)).joinToString("-")
}
fun normalizedTitle(value: String): String = value.trim().replace(Regex("\\s+"), " ").lowercase(Locale.ROOT)
fun languageMatches(preference: String, language: String?): Boolean {
    val preferred = normalizeLanguage(preference) ?: return false
    return language != null && (preferred == language ||
        (!preferred.contains('-') && language.startsWith("$preferred-")) ||
        (!language.contains('-') && preferred.startsWith("$language-")))
}

object TrackPolicy {
    fun manual(intent: TrackIntent, candidates: List<VideoTrack>): VideoTrack? {
        // Unknown language or an empty title cannot identify a translation across episodes.
        if (intent.language == null || intent.title.isBlank()) return null
        val matches = candidates.filter {
            val key = it.semantic
            key.language == intent.language && key.title == intent.title && key.roles == intent.roles &&
                key.forced == intent.forced && key.sdh == intent.sdh && key.commentary == intent.commentary && key.description == intent.description
        }
        if (matches.size == 1) return matches.single() // A codec change must not defeat a same-dub match.
        return matches.filter { it.channels == intent.channels && it.layout == intent.layout }.singleOrNull()
    }

    fun audio(candidates: List<VideoTrack>, prefs: PlaybackLanguages): TrackDecision {
        val safe = candidates.filter { !it.commentary && (prefs.audioDescription || !it.description) }
        if (safe.isEmpty()) return TrackDecision(null, "No supported main audio. Choose a track; alternative roles will not be selected automatically.")
        val preferred = prefs.audio.asSequence().map { lang -> safe.filter { languageMatches(lang, it.language) } }.firstOrNull { it.isNotEmpty() }
        val pool = preferred ?: safe
        val best = pool.sortedWith(compareByDescending<VideoTrack> { prefs.audioDescription && it.description }
            .thenByDescending { if (prefs.preferOriginal) "original" in it.roles else it.default }
            .thenByDescending { if (prefs.preferOriginal) it.default else "original" in it.roles }).first()
        return TrackDecision(best, if (prefs.audio.isNotEmpty() && preferred == null) "Preferred audio language unavailable. Using ${best.title.ifBlank { best.rawLanguage ?: "unknown audio" }}." else "")
    }

    fun subtitles(candidates: List<VideoTrack>, audio: VideoTrack?, prefs: PlaybackLanguages): TrackDecision {
        val needDialogue = prefs.always || prefs.captions || audio == null || prefs.understood.none { languageMatches(it, audio.language) }
        if (!needDialogue && !prefs.automaticForced) return TrackDecision(null)
        val pool = candidates.filter { !it.commentary && if (needDialogue) !it.signs else it.signs }
        for (lang in prefs.subtitles) {
            val choices = pool.filter { languageMatches(lang, it.language) && (needDialogue || prefs.understood.any { known -> languageMatches(known, it.language) }) }
            val best = choices.sortedWith(compareByDescending<VideoTrack> { it.sdh == prefs.captions }
                .thenByDescending { it.fullHint }.thenByDescending { it.default }).firstOrNull()
            if (best != null) return TrackDecision(best)
        }
        return TrackDecision(null, if (needDialogue) "No matching dialogue subtitles. Open Tracks or change language preferences." else "")
    }
}

/** Match attributes in both directions. Never treat a ffprobe index as a Media3 ID. */
fun matchRuntimeTrack(runtime: VideoTrack, sources: List<VideoTrack>, runtimes: List<VideoTrack>): VideoTrack? {
    fun matches(source: VideoTrack, candidate: VideoTrack): Boolean {
        if (source.kind != candidate.kind) return false
        if (source.external) return candidate.id == "sidecar:${source.fileId}"
        if (candidate.id.startsWith("sidecar:")) return false
        if (normalizedTitle(source.title) != normalizedTitle(candidate.title)) return false
        if (source.codec != candidate.codec || source.forced != candidate.forced || source.default != candidate.default) return false
        if (source.kind == "audio" && source.channels > 0 && candidate.channels != source.channels) return false
        // The MKV extractor substitutes eng for an absent tag. Source metadata wins.
        return source.language == null || source.language == candidate.language
    }
    val source = sources.filter { matches(it, runtime) }.singleOrNull() ?: return null
    return source.takeIf { runtimes.count { matches(source, it) } == 1 }
}
