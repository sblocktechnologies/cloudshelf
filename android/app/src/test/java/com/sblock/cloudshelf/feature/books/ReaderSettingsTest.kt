package com.sblock.cloudshelf.feature.books

import com.sblock.cloudshelf.ui.theme.AppTheme
import org.junit.Assert.*
import org.junit.Test

class ReaderSettingsTest {
    @Test fun everyReaderPreferenceRoundTripsAcrossProcessState() {
        // The theme is the app's, kept by AppThemeStore. The reader keeps only how it sets type and turns pages.
        val expected = ReaderSettings(
            textZoom = 150,
            lineHeightPercent = 165,
            pageMarginPx = 40,
            font = ReaderFont.SANS_SERIF,
            animationEnabled = false,
            rsvpWordsPerMinute = 425,
        )
        assertEquals(expected, ReaderSettings.fromPreferenceValues(expected.toPreferenceValues()))
        assertEquals(ReaderPreferences.settingKeys, expected.toPreferenceValues().keys)
        assertFalse("readerTheme" in ReaderPreferences.settingKeys)
        assertEquals(
            expected.copy(theme = AppTheme.NIGHT),
            ReaderSettings.fromPreferenceValues(expected.toPreferenceValues(), AppTheme.NIGHT),
        )
    }

    @Test fun missingAndInvalidPreferencesUseSafeDefaults() {
        assertEquals(ReaderSettings(), ReaderSettings.fromPreferenceValues(emptyMap<String, Any>()))
        val restored = ReaderSettings.fromPreferenceValues(mapOf(
            ReaderPreferences.TEXT_ZOOM to 900,
            ReaderPreferences.LINE_HEIGHT to -10,
            ReaderPreferences.PAGE_MARGIN to 500,
            ReaderPreferences.FONT to "missing",
            ReaderPreferences.PAGE_ANIMATION to "not-a-boolean",
            ReaderPreferences.RSVP_WORDS_PER_MINUTE to 2_000,
        ))
        assertEquals(ReaderSettings.MAX_TEXT_ZOOM, restored.textZoom)
        assertEquals(ReaderSettings.MIN_LINE_HEIGHT, restored.lineHeightPercent)
        assertEquals(ReaderSettings.MAX_PAGE_MARGIN, restored.pageMarginPx)
        assertEquals(ReaderFont.SERIF, restored.font)
        assertTrue(restored.animationEnabled)
        assertEquals(MAX_RSVP_WPM, restored.rsvpWordsPerMinute)
    }

    @Test fun einkAlwaysUsesStaticTurnsWithoutDiscardingAnimationPreference() {
        val eInk = ReaderSettings(theme = AppTheme.E_INK, animationEnabled = true)
        assertFalse(eInk.effectiveAnimationEnabled)
        assertTrue(eInk.animationEnabled)
        assertTrue(eInk.copy(theme = AppTheme.PAPER).effectiveAnimationEnabled)
        // Only E-ink locks page turns: every other app theme leaves the choice alone.
        AppTheme.entries.filter { it != AppTheme.E_INK }.forEach { assertTrue(eInk.copy(theme = it).effectiveAnimationEnabled) }
        assertFalse(eInk.copy(theme = AppTheme.PAPER, animationEnabled = false).effectiveAnimationEnabled)
    }

    @Test fun annotationSnapshotIdentityChangesWithEveryVisualSetting() {
        val base = ReaderSettings()
        val variants = listOf(
            base.copy(theme = AppTheme.NIGHT),
            base.copy(textZoom = 120),
            base.copy(lineHeightPercent = 165),
            base.copy(pageMarginPx = 40),
            base.copy(font = ReaderFont.SANS_SERIF),
        )
        assertEquals(variants.size, variants.map { it.noteSignature }.toSet().size)
        assertTrue(variants.none { it.noteSignature == base.noteSignature })
        assertEquals(base.noteSignature, base.copy(animationEnabled = false).noteSignature)
        assertEquals(base.noteSignature, base.copy(rsvpWordsPerMinute = 500).noteSignature)
    }

    @Test fun typographyReflowKeepsTheSameLogicalBookmark() {
        val fraction = .537f
        for (settings in listOf(
            ReaderSettings(),
            ReaderSettings(textZoom = 180, lineHeightPercent = 185, pageMarginPx = 48),
            ReaderSettings(font = ReaderFont.SANS_SERIF, theme = AppTheme.NIGHT),
        )) {
            val lastPage = 10 + settings.textZoom / 10 + settings.pageMarginPx / 4 + settings.lineHeightPercent / 20
            val restored = pageIndexForFraction(fraction, lastPage).toFloat() / lastPage
            assertTrue(kotlin.math.abs(restored - fraction) <= .5f / lastPage + .001f)
        }
    }

    @Test fun repeatedReflowsKeepTheBookmarkInsteadOfRoundingItAway() {
        // SHELF-7: six setting changes in a row moved a 0.5 bookmark to 12/22 when each settle saved its rounded page.
        var bookmark = .5f
        for (lastPage in listOf(23, 21, 25, 19, 27, 22)) {
            val page = pageIndexForFraction(bookmark, lastPage)
            bookmark = settledPageFraction(bookmark, page, lastPage)
            assertEquals(.5f, bookmark, 0f)
            assertTrue(kotlin.math.abs(page.toFloat() / lastPage - .5f) <= .5f / lastPage + .001f)
        }
        assertEquals(.6f, settledPageFraction(.5f, 6, 10), 1e-6f)
        assertEquals(0f, settledPageFraction(.5f, 0, 0), 0f)
    }
}
