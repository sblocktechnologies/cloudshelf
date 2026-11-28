package com.sblock.cloudshelf.feature.books

import java.text.BreakIterator
import java.util.Locale
import org.json.JSONObject

internal const val DEFAULT_RSVP_WPM = 250
internal const val MIN_RSVP_WPM = 100
internal const val MAX_RSVP_WPM = 600
internal const val RSVP_WPM_STEP = 25
internal const val RSVP_FOCUS_ANCHOR = .30f

internal data class RsvpToken(
    val index: Int,
    val text: String,
    val sentenceStart: Int,
    val sentenceEnd: Int,
    val pauseWeight: Int,
    val page: Int,
    val visualBreak: Boolean,
)

internal data class RsvpWindow(
    val total: Int,
    val start: Int,
    val tokens: List<RsvpToken>,
) {
    fun token(index: Int): RsvpToken? = tokens.getOrNull(index - start)?.takeIf { it.index == index }
}

internal data class RsvpFocusParts(val before: String, val focus: String, val after: String)
internal data class RsvpInstallResult(val count: Int, val visible: Int)

internal fun normalizedRsvpWpm(value: Int): Int =
    ((value.coerceIn(MIN_RSVP_WPM, MAX_RSVP_WPM) + RSVP_WPM_STEP / 2) / RSVP_WPM_STEP) * RSVP_WPM_STEP

internal fun rsvpWordScale(
    beforeWidth: Float,
    focusWidth: Float,
    afterWidth: Float,
    totalWidth: Float,
    anchorFraction: Float = RSVP_FOCUS_ANCHOR,
): Float {
    if (totalWidth <= 0f) return 1f
    val anchor = totalWidth * anchorFraction.coerceIn(.05f, .95f)
    val halfFocus = focusWidth.coerceAtLeast(0f) / 2f
    val leftScale = anchor / (beforeWidth.coerceAtLeast(0f) + halfFocus).coerceAtLeast(1f)
    val rightScale = (totalWidth - anchor) / (afterWidth.coerceAtLeast(0f) + halfFocus).coerceAtLeast(1f)
    return minOf(1f, leftScale, rightScale).coerceAtLeast(.01f)
}

internal fun rsvpNarrationPosition(wordStartsMs: LongArray?, tokenCount: Int?, tokenIndex: Int): Long? =
    wordStartsMs?.takeIf { it.size == tokenCount }?.getOrNull(tokenIndex)

internal fun rsvpDisplayMillis(token: RsvpToken, wordsPerMinute: Int): Long {
    val base = 60_000.0 / normalizedRsvpWpm(wordsPerMinute)
    val multiplier = when (token.pauseWeight.coerceIn(0, 4)) {
        1 -> 1.25
        2 -> 1.5
        3 -> 2.0
        4 -> 2.5
        else -> 1.0
    }
    return (base * multiplier).toLong().coerceAtLeast(50L)
}

internal fun rsvpFocusParts(value: String): RsvpFocusParts {
    if (value.isEmpty()) return RsvpFocusParts("", "", "")
    val iterator = BreakIterator.getCharacterInstance(Locale.ROOT)
    iterator.setText(value)
    val boundaries = mutableListOf(0)
    var boundary = iterator.next()
    while (boundary != BreakIterator.DONE) {
        boundaries += boundary
        boundary = iterator.next()
    }
    if (boundaries.size < 2) return RsvpFocusParts("", value, "")
    val lexical = (0 until boundaries.lastIndex).filter { index ->
        val part = value.substring(boundaries[index], boundaries[index + 1])
        part.codePoints().anyMatch { Character.isLetterOrDigit(it) }
    }
    val focusGrapheme = if (lexical.isEmpty()) 0 else lexical[(lexical.size * .35).toInt().coerceIn(0, lexical.lastIndex)]
    val start = boundaries[focusGrapheme]
    val end = boundaries[focusGrapheme + 1]
    return RsvpFocusParts(value.substring(0, start), value.substring(start, end), value.substring(end))
}

internal fun rsvpSentenceTokens(window: RsvpWindow?, token: RsvpToken?): List<RsvpToken> {
    if (window == null || token == null || token.sentenceStart < window.start ||
        token.sentenceEnd >= window.start + window.tokens.size) return emptyList()
    return (token.sentenceStart..token.sentenceEnd).mapNotNull(window::token)
}

internal fun rsvpSentenceText(window: RsvpWindow?, token: RsvpToken?): String =
    rsvpSentenceTokens(window, token).joinToString(" ") { it.text }

private fun decodeJavascriptString(result: String?): String? {
    val raw = result?.trim().orEmpty()
    if (raw.isEmpty() || raw == "null") return null
    return if (raw.startsWith('"')) runCatching { JSONObject("{\"value\":$raw}").getString("value") }.getOrNull() else raw
}

internal fun decodeRsvpInstallResult(result: String?): RsvpInstallResult? = runCatching {
    val json = JSONObject(decodeJavascriptString(result) ?: return@runCatching null)
    if (json.has("error")) return@runCatching null
    val count = json.getInt("count")
    RsvpInstallResult(count, json.getInt("visible").coerceIn(0, (count - 1).coerceAtLeast(0)))
}.getOrNull()

internal fun decodeRsvpWindow(result: String?): RsvpWindow? = runCatching {
    val json = JSONObject(decodeJavascriptString(result) ?: return@runCatching null)
    val total = json.getInt("total")
    val start = json.getInt("start")
    val values = json.getJSONArray("tokens")
    require(total in 1..100_000 && start in 0 until total && values.length() <= 512)
    val tokens = List(values.length()) { offset ->
        val value = values.getJSONObject(offset)
        val index = value.getInt("index")
        require(index == start + offset && index < total)
        RsvpToken(
            index = index,
            text = value.getString("text").take(512),
            sentenceStart = value.getInt("sentenceStart").coerceIn(0, total - 1),
            sentenceEnd = value.getInt("sentenceEnd").coerceIn(0, total - 1),
            pauseWeight = value.getInt("pauseWeight").coerceIn(0, 4),
            page = value.getInt("page").coerceAtLeast(0),
            visualBreak = value.optBoolean("visualBreak", false),
        ).also { require(it.text.isNotBlank() && it.sentenceStart <= index && it.sentenceEnd >= index) }
    }
    RsvpWindow(total, start, tokens)
}.getOrNull()

/** Builds the RSVP token index over the narration word spans, from the shared reader script. */
internal fun rsvpInstallScript(): String = SharedReaderScript.call("CloudShelfReader.installRsvp()")

internal fun rsvpWindowScript(center: Int): String =
    "window.CloudShelfReader ? CloudShelfReader.rsvpWindow(${center.coerceAtLeast(0)}) : ''"
