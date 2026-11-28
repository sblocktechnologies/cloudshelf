package com.sblock.cloudshelf.ui.theme

import androidx.compose.ui.graphics.Color
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.pow

class CloudShelfThemeTest {
    @Test fun offlineGreenMeetsSmallTextContrastAcrossThemedSurfaces() {
        val schemes = AppTheme.entries.map { it.scheme }

        schemes.forEach { scheme ->
            val surfaces = listOf(
                scheme.background,
                scheme.surface,
                scheme.surfaceContainerLow,
                scheme.surfaceContainer,
                scheme.surfaceContainerHigh,
                scheme.surfaceContainerHighest,
            )
            surfaces.forEach { surface ->
                assertTrue(
                    "offline ${scheme.tertiary} contrast on $surface",
                    contrastRatio(scheme.tertiary, surface) >= 4.5,
                )
            }
            assertTrue(contrastRatio(scheme.onTertiary, scheme.tertiary) >= 4.5)
        }
    }

    private fun contrastRatio(first: Color, second: Color): Double {
        val firstLuminance = first.relativeLuminance()
        val secondLuminance = second.relativeLuminance()
        return (maxOf(firstLuminance, secondLuminance) + .05) /
            (minOf(firstLuminance, secondLuminance) + .05)
    }

    private fun Color.relativeLuminance(): Double =
        .2126 * red.linearChannel() + .7152 * green.linearChannel() + .0722 * blue.linearChannel()

    private fun Float.linearChannel(): Double {
        val value = toDouble()
        return if (value <= .04045) value / 12.92 else ((value + .055) / 1.055).pow(2.4)
    }
}
