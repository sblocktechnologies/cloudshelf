package com.sblock.cloudshelf.ui.theme

import androidx.compose.ui.graphics.toArgb
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith

/** Each theme's window style paints the theme's own page colour, so a cold start shows no other colour first. */
@RunWith(AndroidJUnit4::class)
class WindowThemeTest {
    @Test fun everyWindowStyleMatchesItsTheme() {
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        AppTheme.entries.forEach { theme ->
            val values = context.obtainStyledAttributes(theme.windowStyle, intArrayOf(android.R.attr.windowBackground, android.R.attr.statusBarColor, android.R.attr.navigationBarColor))
            try {
                val page = theme.page.toArgb()
                assertEquals("${theme.label} window background", page, values.getColor(0, 0))
                assertEquals("${theme.label} status bar", page, values.getColor(1, 0))
                assertEquals("${theme.label} navigation bar", page, values.getColor(2, 0))
            } finally { values.recycle() }
        }
    }
}
