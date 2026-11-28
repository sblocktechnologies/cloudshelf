package com.sblock.cloudshelf.ui.theme

import androidx.compose.material3.ColorScheme
import androidx.compose.ui.graphics.Color
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.pow

class AppThemeTest {
    private fun ColorScheme.surfaces() = listOf(
        background, surface, surfaceContainerLowest, surfaceContainerLow, surfaceContainer,
        surfaceContainerHigh, surfaceContainerHighest, surfaceVariant,
    )

    @Test fun textMeetsBodyContrastOnEverySurfaceInEveryTheme() {
        AppTheme.entries.forEach { theme ->
            val scheme = theme.scheme
            val text = mapOf(
                "onSurface" to scheme.onSurface,
                "onBackground" to scheme.onBackground,
                "onSurfaceVariant" to scheme.onSurfaceVariant,
                "primary" to scheme.primary,
                "tertiary" to scheme.tertiary,
                "error" to scheme.error,
            )
            scheme.surfaces().forEach { surface ->
                text.forEach { (name, color) ->
                    assertTrue("${theme.label}: $name on $surface is ${contrast(color, surface)}", contrast(color, surface) >= 4.5)
                }
            }
            listOf(
                scheme.onPrimary to scheme.primary,
                scheme.onPrimaryContainer to scheme.primaryContainer,
                scheme.onSecondaryContainer to scheme.secondaryContainer,
                scheme.onTertiary to scheme.tertiary,
                scheme.onErrorContainer to scheme.errorContainer,
                scheme.inverseOnSurface to scheme.inverseSurface,
            ).forEach { (content, container) ->
                assertTrue("${theme.label}: $content on $container", contrast(content, container) >= 4.5)
            }
        }
    }

    @Test fun theReadingPageIsReadableInEveryTheme() {
        AppTheme.entries.forEach { theme ->
            assertTrue("${theme.label} ink on page", contrast(theme.ink, theme.page) >= 7.0)
            assertTrue("${theme.label} links on page", contrast(theme.accent, theme.page) >= 4.5)
            assertEquals(theme.scheme.background, theme.page)
        }
    }

    @Test fun theOpenBarPlaceStandsOutWithoutRelyingOnHue() {
        // The bar draws the open place as a pill in `primary` with an `onPrimary` icon, on `surfaceContainerLow`.
        AppTheme.entries.forEach { theme ->
            val scheme = theme.scheme
            assertTrue("${theme.label} pill on bar", contrast(scheme.primary, scheme.surfaceContainerLow) >= 3.0)
            assertTrue("${theme.label} icon on pill", contrast(scheme.onPrimary, scheme.primary) >= 4.5)
        }
    }

    @Test fun readerPageColoursAreUnchangedForTheThreeReadingThemes() {
        assertEquals(listOf("#F6F0E4", "#332F29", "#765A36"), AppTheme.PAPER.run { listOf(pageCss, inkCss, accentCss) })
        assertEquals(listOf("#F2F2EF", "#20201E", "#3A3A36"), AppTheme.E_INK.run { listOf(pageCss, inkCss, accentCss) })
        assertEquals(listOf("#2B2926", "#E7DDC9", "#C9A66B"), AppTheme.NIGHT.run { listOf(pageCss, inkCss, accentCss) })
    }

    @Test fun onlyEInkForcesStaticPageTurns() {
        assertEquals(listOf(AppTheme.E_INK), AppTheme.entries.filter { it.staticTurns })
    }

    @Test fun followAndroidPicksTheShelfsLightAndDarkLooks() {
        assertEquals(AppTheme.DAYLIGHT, AppThemeSetting.FOLLOW_ANDROID.resolve(systemDark = false))
        assertEquals(AppTheme.MIDNIGHT, AppThemeSetting.FOLLOW_ANDROID.resolve(systemDark = true))
        AppTheme.entries.forEach { theme ->
            val setting = AppThemeSetting.fromStored(theme.storedValue)!!
            assertEquals(theme, setting.resolve(systemDark = false))
            assertEquals(theme, setting.resolve(systemDark = true))
            assertEquals(theme.label, setting.label)
        }
        assertEquals(AppThemeSetting.entries.size, AppThemeSetting.entries.map { it.storedValue }.toSet().size)
    }

    @Test fun theReadersOldThemeCarriesOverOnceAndTheAppThemeThenWins() {
        // Before app themes, the text reader saved paper, eink or night under its own key.
        assertEquals(AppThemeSetting.PAPER, AppThemeSetting.initial(null, "paper"))
        assertEquals(AppThemeSetting.E_INK, AppThemeSetting.initial(null, "eink"))
        assertEquals(AppThemeSetting.NIGHT, AppThemeSetting.initial(null, "night"))
        // Nothing saved anywhere: the app follows Android, as the shelf always did.
        assertEquals(AppThemeSetting.FOLLOW_ANDROID, AppThemeSetting.initial(null, null))
        assertEquals(AppThemeSetting.FOLLOW_ANDROID, AppThemeSetting.initial("junk", 7))
        // Once the app theme is saved, the old key no longer matters.
        assertEquals(AppThemeSetting.MIDNIGHT, AppThemeSetting.initial("midnight", "paper"))
        assertEquals(AppThemeSetting.FOLLOW_ANDROID, AppThemeSetting.initial("follow_android", "night"))
        assertNull(AppThemeSetting.fromStored("unknown"))
    }

    @Test fun aSavedPageNoteKeepsTheThemeItWasDrawnIn() {
        assertEquals(AppTheme.NIGHT, AppTheme.fromStored("night"))
        assertEquals(AppTheme.MIDNIGHT, AppTheme.fromStored("midnight"))
        assertEquals(AppTheme.PAPER, AppTheme.fromStored(""))
    }

    private fun contrast(first: Color, second: Color): Double {
        val a = first.luminance()
        val b = second.luminance()
        return (maxOf(a, b) + .05) / (minOf(a, b) + .05)
    }

    private fun Color.luminance(): Double = .2126 * red.linear() + .7152 * green.linear() + .0722 * blue.linear()

    private fun Float.linear(): Double {
        val value = toDouble()
        return if (value <= .04045) value / 12.92 else ((value + .055) / 1.055).pow(2.4)
    }
}
