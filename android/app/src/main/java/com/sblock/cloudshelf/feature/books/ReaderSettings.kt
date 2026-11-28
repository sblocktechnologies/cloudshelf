package com.sblock.cloudshelf.feature.books

import android.content.SharedPreferences
import com.sblock.cloudshelf.ui.theme.AppTheme

internal enum class ReaderFont(val storedValue: String, val label: String, val cssFamily: String) {
    SERIF("serif", "Serif", "serif"),
    SANS_SERIF("sans", "Sans", "sans-serif");

    companion object {
        fun fromStored(value: Any?): ReaderFont = entries.firstOrNull { it.storedValue == value } ?: SERIF
    }
}

/**
 * How the text reader draws a book. [theme] is the app theme the page is drawn in. It is not a reader
 * preference: it comes from AppThemeStore, which the whole app shares.
 */
internal data class ReaderSettings(
    val theme: AppTheme = AppTheme.PAPER,
    val textZoom: Int = 110,
    val lineHeightPercent: Int = 145,
    val pageMarginPx: Int = 32,
    val font: ReaderFont = ReaderFont.SERIF,
    val animationEnabled: Boolean = true,
    val rsvpWordsPerMinute: Int = DEFAULT_RSVP_WPM,
    /**
     * A small page number in the page's bottom margin, in both readers. On by default: it now costs the
     * page no band of its own, and it is the one sign of the place that stays on screen.
     */
    val pageNumber: Boolean = true,
) {
    val effectiveAnimationEnabled: Boolean get() = animationEnabled && !theme.staticTurns
    val lineHeight: Float get() = lineHeightPercent / 100f
    val noteSignature: String get() = listOf(
        theme.storedValue, textZoom, lineHeightPercent, pageMarginPx, font.storedValue,
    ).joinToString("|")

    fun normalized() = copy(
        textZoom = textZoom.coerceIn(MIN_TEXT_ZOOM, MAX_TEXT_ZOOM),
        lineHeightPercent = lineHeightPercent.coerceIn(MIN_LINE_HEIGHT, MAX_LINE_HEIGHT),
        pageMarginPx = pageMarginPx.coerceIn(MIN_PAGE_MARGIN, MAX_PAGE_MARGIN),
        rsvpWordsPerMinute = normalizedRsvpWpm(rsvpWordsPerMinute),
    )

    fun toPreferenceValues(): Map<String, Any> = mapOf(
        ReaderPreferences.TEXT_ZOOM to textZoom,
        ReaderPreferences.LINE_HEIGHT to lineHeightPercent,
        ReaderPreferences.PAGE_MARGIN to pageMarginPx,
        ReaderPreferences.FONT to font.storedValue,
        ReaderPreferences.PAGE_ANIMATION to animationEnabled,
        ReaderPreferences.RSVP_WORDS_PER_MINUTE to rsvpWordsPerMinute,
        ReaderPreferences.PAGE_NUMBER to pageNumber,
    )

    companion object {
        const val MIN_TEXT_ZOOM = 70
        const val MAX_TEXT_ZOOM = 200
        const val MIN_LINE_HEIGHT = 120
        const val MAX_LINE_HEIGHT = 200
        const val MIN_PAGE_MARGIN = 16
        const val MAX_PAGE_MARGIN = 64
        val lineHeightChoices = listOf(125, 145, 165, 185)
        val pageMarginChoices = listOf(20, 26, 32, 40, 48)

        fun fromPreferenceValues(values: Map<String, *>, theme: AppTheme = AppTheme.PAPER): ReaderSettings = ReaderSettings(
            theme = theme,
            textZoom = values[ReaderPreferences.TEXT_ZOOM] as? Int ?: 110,
            lineHeightPercent = values[ReaderPreferences.LINE_HEIGHT] as? Int ?: 145,
            pageMarginPx = values[ReaderPreferences.PAGE_MARGIN] as? Int ?: 32,
            font = ReaderFont.fromStored(values[ReaderPreferences.FONT]),
            animationEnabled = values[ReaderPreferences.PAGE_ANIMATION] as? Boolean ?: true,
            rsvpWordsPerMinute = values[ReaderPreferences.RSVP_WORDS_PER_MINUTE] as? Int ?: DEFAULT_RSVP_WPM,
            pageNumber = values[ReaderPreferences.PAGE_NUMBER] as? Boolean ?: true,
        ).normalized()
    }
}

/**
 * One global reader profile is shared by all books. Per-book bookmark keys stay separate. The theme is
 * not kept here: the old `readerTheme` key is read once by AppThemeStore and then left alone.
 */
internal class ReaderPreferences(private val preferences: SharedPreferences) {
    /** The saved typography and page-turn choices, to be drawn in [theme]. */
    fun read(theme: AppTheme): ReaderSettings = ReaderSettings.fromPreferenceValues(preferences.all, theme)

    fun write(settings: ReaderSettings) {
        val normalized = settings.normalized()
        preferences.edit()
            .putInt(TEXT_ZOOM, normalized.textZoom)
            .putInt(LINE_HEIGHT, normalized.lineHeightPercent)
            .putInt(PAGE_MARGIN, normalized.pageMarginPx)
            .putString(FONT, normalized.font.storedValue)
            .putBoolean(PAGE_ANIMATION, normalized.animationEnabled)
            .putInt(RSVP_WORDS_PER_MINUTE, normalized.rsvpWordsPerMinute)
            .putBoolean(PAGE_NUMBER, normalized.pageNumber)
            .apply()
    }

    companion object {
        const val TEXT_ZOOM = "textZoom"
        const val LINE_HEIGHT = "lineHeightPercent"
        const val PAGE_MARGIN = "pageMarginPx"
        const val FONT = "fontFamily"
        const val PAGE_ANIMATION = "pageAnimation"
        const val RSVP_WORDS_PER_MINUTE = "rsvpWordsPerMinute"
        /** The page number at the foot of the page, shared by both readers and every book. */
        const val PAGE_NUMBER = "pageNumber"
        val settingKeys = setOf(TEXT_ZOOM, LINE_HEIGHT, PAGE_MARGIN, FONT, PAGE_ANIMATION, RSVP_WORDS_PER_MINUTE, PAGE_NUMBER)
    }
}
