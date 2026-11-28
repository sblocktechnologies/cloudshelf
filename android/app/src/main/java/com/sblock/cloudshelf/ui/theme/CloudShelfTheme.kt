package com.sblock.cloudshelf.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** The Daylight and Midnight themes' colours. Physical materials define their own colors. */
val CloudBlue = Color(0xFF0B57D0)
val CloudSky = Color(0xFF8AB4FF)
val CloudLightCanvas = Color(0xFFF7F9FD)
val CloudDarkCanvas = Color(0xFF07111F)
private val CloudOfflineLight = Color(0xFF246B4F)
private val CloudOfflineDark = Color(0xFF71D3A7)

/** Shared geometry keeps browsing and details aligned at each width. */
object CloudShelfTokens {
    val space1 = 4.dp
    val space2 = 8.dp
    val space3 = 12.dp
    val space4 = 16.dp
    val space5 = 20.dp
    val space6 = 24.dp
    val space8 = 32.dp
    val compactMargin = 16.dp
    val mediumMargin = 24.dp
    val expandedMargin = 32.dp
    val controlHeight = 44.dp
    val cardRadius = 6.dp
    val panelRadius = 14.dp
    val maxContentWidth = 1200.dp
}

internal val CloudShelfLightScheme = lightColorScheme(
    primary = CloudBlue,
    onPrimary = Color.White,
    primaryContainer = Color(0xFFD9E7FF),
    onPrimaryContainer = Color(0xFF071B3E),
    secondary = Color(0xFF35658C),
    onSecondary = Color.White,
    secondaryContainer = Color(0xFFD5E9F8),
    onSecondaryContainer = Color(0xFF102B40),
    tertiary = CloudOfflineLight,
    onTertiary = Color.White,
    background = CloudLightCanvas,
    onBackground = Color(0xFF101828),
    surface = Color(0xFFFCFDFF),
    onSurface = Color(0xFF101828),
    surfaceVariant = Color(0xFFE5EAF2),
    onSurfaceVariant = Color(0xFF505A68),
    surfaceContainerLowest = Color.White,
    surfaceContainerLow = Color(0xFFF1F5FA),
    surfaceContainer = Color(0xFFEBF0F7),
    surfaceContainerHigh = Color(0xFFE3E9F2),
    surfaceContainerHighest = Color(0xFFDAE2ED),
    outline = Color(0xFF6E7887),
    outlineVariant = Color(0xFFC5CEDA),
    error = Color(0xFFB3261E),
    errorContainer = Color(0xFFF9DEDC),
    onErrorContainer = Color(0xFF410E0B),
    scrim = Color.Black,
)

internal val CloudShelfDarkScheme = darkColorScheme(
    primary = CloudSky,
    onPrimary = Color(0xFF002D67),
    primaryContainer = Color(0xFF0B3D91),
    onPrimaryContainer = Color(0xFFD9E7FF),
    secondary = Color(0xFF91C9F2),
    onSecondary = Color(0xFF12354E),
    secondaryContainer = Color(0xFF244B68),
    onSecondaryContainer = Color(0xFFD5E9F8),
    tertiary = CloudOfflineDark,
    onTertiary = Color(0xFF08271B),
    background = CloudDarkCanvas,
    onBackground = Color(0xFFEAF1FA),
    surface = Color(0xFF0D1828),
    onSurface = Color(0xFFEAF1FA),
    surfaceVariant = Color(0xFF243247),
    onSurfaceVariant = Color(0xFFBAC5D4),
    surfaceContainerLowest = Color(0xFF050C16),
    surfaceContainerLow = Color(0xFF091422),
    surfaceContainer = Color(0xFF0D1929),
    surfaceContainerHigh = Color(0xFF152237),
    surfaceContainerHighest = Color(0xFF1C2B42),
    outline = Color(0xFF8793A5),
    outlineVariant = Color(0xFF34445A),
    error = Color(0xFFFFB4AB),
    errorContainer = Color(0xFF68201D),
    onErrorContainer = Color(0xFFFFDAD5),
    scrim = Color.Black,
)

private val shelfTypography = Typography(
    displaySmall = TextStyle(fontFamily = FontFamily.Serif, fontWeight = FontWeight.Normal, fontSize = 36.sp, lineHeight = 39.sp, letterSpacing = (-0.3).sp),
    headlineLarge = TextStyle(fontFamily = FontFamily.Serif, fontWeight = FontWeight.SemiBold, fontSize = 27.sp, lineHeight = 31.sp, letterSpacing = (-0.15).sp),
    headlineMedium = TextStyle(fontFamily = FontFamily.Serif, fontWeight = FontWeight.Medium, fontSize = 22.sp, lineHeight = 27.sp),
    headlineSmall = TextStyle(fontFamily = FontFamily.Serif, fontWeight = FontWeight.Medium, fontSize = 19.sp, lineHeight = 23.sp),
    titleLarge = TextStyle(fontFamily = FontFamily.SansSerif, fontWeight = FontWeight.SemiBold, fontSize = 17.sp, lineHeight = 22.sp),
    titleMedium = TextStyle(fontFamily = FontFamily.SansSerif, fontWeight = FontWeight.SemiBold, fontSize = 15.sp, lineHeight = 20.sp),
    bodyLarge = TextStyle(fontFamily = FontFamily.SansSerif, fontWeight = FontWeight.Normal, fontSize = 15.sp, lineHeight = 21.sp),
    bodyMedium = TextStyle(fontFamily = FontFamily.SansSerif, fontWeight = FontWeight.Normal, fontSize = 13.sp, lineHeight = 18.sp),
    labelLarge = TextStyle(fontFamily = FontFamily.SansSerif, fontWeight = FontWeight.Medium, fontSize = 13.sp, lineHeight = 18.sp),
    labelMedium = TextStyle(fontFamily = FontFamily.SansSerif, fontWeight = FontWeight.Medium, fontSize = 11.sp, lineHeight = 15.sp, letterSpacing = .55.sp),
    labelSmall = TextStyle(fontFamily = FontFamily.SansSerif, fontWeight = FontWeight.Medium, fontSize = 10.sp, lineHeight = 13.sp, letterSpacing = 1.5.sp),
)

private val shelfShapes = Shapes(
    extraSmall = RoundedCornerShape(6.dp),
    small = RoundedCornerShape(8.dp),
    medium = RoundedCornerShape(10.dp),
    large = RoundedCornerShape(14.dp),
    extraLarge = RoundedCornerShape(18.dp),
)

/**
 * The app's look. With no arguments it wears the saved app theme and follows every change to it, so a
 * theme picked in one screen recolours the others at once. [theme] pins one look. [darkTheme] pins
 * Midnight or Daylight, for previews and tests.
 */
@Composable
fun CloudShelfTheme(
    darkTheme: Boolean? = null,
    theme: AppTheme? = null,
    content: @Composable () -> Unit,
) {
    val context = LocalContext.current
    val setting by remember(context) { AppThemeStore.load(context); AppThemeStore.setting }.collectAsState()
    val resolved = theme
        ?: darkTheme?.let { if (it) AppTheme.MIDNIGHT else AppTheme.DAYLIGHT }
        ?: setting.resolve(isSystemInDarkTheme())
    CompositionLocalProvider(LocalAppTheme provides resolved) {
        MaterialTheme(
            colorScheme = resolved.scheme,
            typography = shelfTypography,
            shapes = shelfShapes,
            content = content,
        )
    }
}
