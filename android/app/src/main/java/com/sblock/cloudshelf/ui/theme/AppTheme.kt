package com.sblock.cloudshelf.ui.theme

import android.app.Activity
import android.content.Context
import android.content.res.Configuration
import android.graphics.drawable.ColorDrawable
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.LocalActivity
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.core.view.WindowCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/*
 * One appearance for the whole app. A theme is a full Material colour scheme. The readers take their
 * page colours from the same theme: the page is the scheme's `background` and the ink is its
 * `onBackground`. So the bar in a book is the bar on the shelf.
 *
 * AppThemeSetting is what the person picked (it adds "Follow Android"). AppTheme is what is drawn.
 */

/** A look the app can wear. Each one colours the shelf, both readers, the bar, panels and dialogs. */
enum class AppTheme(
    val storedValue: String,
    val label: String,
    val dark: Boolean,
    val scheme: ColorScheme,
    /** Links, the selection and the spoken-word highlight on the reading page. */
    val accent: Color,
    /** E-ink screens ghost when a page slides, so this theme always turns pages without animation. */
    val staticTurns: Boolean = false,
) {
    DAYLIGHT("daylight", "Daylight", false, CloudShelfLightScheme, CloudBlue),
    MIDNIGHT("midnight", "Midnight", true, CloudShelfDarkScheme, CloudSky),
    PAPER("paper", "Paper", false, PaperScheme, Color(0xFF765A36)),
    E_INK("eink", "E-ink", false, EInkScheme, Color(0xFF3A3A36), staticTurns = true),
    NIGHT("night", "Night", true, NightScheme, Color(0xFFC9A66B));

    /** The reading page, and the canvas behind every browse screen. */
    val page: Color get() = scheme.background
    /** Body text on [page]. */
    val ink: Color get() = scheme.onBackground

    val pageCss: String get() = page.toCss()
    val inkCss: String get() = ink.toCss()
    val accentCss: String get() = accent.toCss()

    companion object {
        /** The theme a saved page note was drawn in. Notes saved before app themes used the reader's three. */
        fun fromStored(value: Any?): AppTheme = entries.firstOrNull { it.storedValue == value } ?: PAPER
    }
}

private fun Color.toCss(): String = String.format(java.util.Locale.ROOT, "#%06X", toArgb() and 0xFFFFFF)

/** What the person picked: one theme, or light and dark with Android. */
enum class AppThemeSetting(val storedValue: String, val label: String, private val theme: AppTheme?) {
    FOLLOW_ANDROID("follow_android", "Follow Android", null),
    DAYLIGHT(AppTheme.DAYLIGHT),
    MIDNIGHT(AppTheme.MIDNIGHT),
    PAPER(AppTheme.PAPER),
    E_INK(AppTheme.E_INK),
    NIGHT(AppTheme.NIGHT);

    constructor(theme: AppTheme) : this(theme.storedValue, theme.label, theme)

    fun resolve(systemDark: Boolean): AppTheme = theme ?: if (systemDark) AppTheme.MIDNIGHT else AppTheme.DAYLIGHT

    companion object {
        fun fromStored(value: Any?): AppThemeSetting? = entries.firstOrNull { it.storedValue == value }

        /**
         * The setting to start with. [stored] is the app theme, once one has been saved. Before that the
         * only theme was the reader's ([legacyReaderTheme]: paper, eink or night), and it carries over so
         * nobody loses their choice. With neither, the app follows Android as the shelf always did.
         */
        fun initial(stored: Any?, legacyReaderTheme: Any?): AppThemeSetting =
            fromStored(stored) ?: fromStored(legacyReaderTheme) ?: FOLLOW_ANDROID
    }
}

/** The one saved theme setting. Every activity watches [setting], so a change shows everywhere at once. */
object AppThemeStore {
    private const val PREFERENCES = "cloudshelf_settings"
    private const val KEY = "app_theme"
    private const val LEGACY_PREFERENCES = "epub_reader"
    private const val LEGACY_KEY = "readerTheme"

    private val mutableSetting = MutableStateFlow(AppThemeSetting.FOLLOW_ANDROID)
    val setting: StateFlow<AppThemeSetting> = mutableSetting.asStateFlow()
    @Volatile private var loaded = false

    /** Reads the saved setting once per process. The first run after an update adopts the reader's theme. */
    fun load(context: Context) {
        if (loaded) return
        synchronized(this) {
            if (loaded) return
            val preferences = context.applicationContext.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
            val stored = preferences.getString(KEY, null)
            val legacy = context.applicationContext.getSharedPreferences(LEGACY_PREFERENCES, Context.MODE_PRIVATE).all[LEGACY_KEY]
            val initial = AppThemeSetting.initial(stored, legacy)
            if (AppThemeSetting.fromStored(stored) == null && initial != AppThemeSetting.FOLLOW_ANDROID) {
                preferences.edit().putString(KEY, initial.storedValue).apply()
            }
            mutableSetting.value = initial
            loaded = true
        }
    }

    fun read(context: Context): AppThemeSetting {
        load(context)
        return mutableSetting.value
    }

    fun write(context: Context, setting: AppThemeSetting) {
        load(context)
        context.applicationContext.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
            .edit().putString(KEY, setting.storedValue).apply()
        mutableSetting.value = setting
    }

    /** The theme to draw with now, for code outside Compose. */
    fun theme(context: Context): AppTheme = read(context).resolve(context.systemDark())
}

internal fun Context.systemDark(): Boolean =
    resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES

/** The theme being drawn. [CloudShelfTheme] provides it. */
val LocalAppTheme = staticCompositionLocalOf { AppTheme.DAYLIGHT }

/**
 * The theme choice, as chips. It is the same control in a reader's Display panel and in the shelf's More
 * panel, and a tap changes the whole app.
 */
@Composable
fun AppThemePicker(modifier: Modifier = Modifier, onPicked: (AppThemeSetting) -> Unit = {}) {
    val context = LocalContext.current
    val current by AppThemeStore.setting.collectAsStateWithLifecycle()
    // One row that scrolls sideways, so the picker stays one line tall on a narrow screen.
    Row(modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        AppThemeSetting.entries.forEach { option ->
            FilterChip(
                selected = current == option,
                onClick = { AppThemeStore.write(context, option); onPicked(option) },
                label = { Text(option.label) },
                modifier = Modifier.semantics { selected = current == option; role = Role.RadioButton },
            )
        }
    }
}

/**
 * Keeps an edge-to-edge window in step with the theme: the colour behind the content and the system
 * bars, and dark or light bar icons. Call it inside [CloudShelfTheme].
 */
@Composable
fun ThemedEdgeToEdge() {
    val activity = LocalActivity.current as? ComponentActivity ?: return
    val theme = LocalAppTheme.current
    DisposableEffect(activity, theme) {
        val canvas = theme.page.toArgb()
        val style = if (theme.dark) SystemBarStyle.dark(canvas) else SystemBarStyle.light(canvas, canvas)
        activity.enableEdgeToEdge(statusBarStyle = style, navigationBarStyle = style)
        activity.window.setBackgroundDrawable(ColorDrawable(canvas))
        activity.rememberLaunchTheme()
        onDispose {}
    }
}

/** The window style that paints this theme before Compose draws (the `window_themes.xml` files under `res/values`). */
val AppTheme.windowStyle: Int get() = when (this) {
    AppTheme.DAYLIGHT -> com.sblock.cloudshelf.R.style.Theme_CloudShelf_Window_Daylight
    AppTheme.MIDNIGHT -> com.sblock.cloudshelf.R.style.Theme_CloudShelf_Window_Midnight
    AppTheme.PAPER -> com.sblock.cloudshelf.R.style.Theme_CloudShelf_Window_Paper
    AppTheme.E_INK -> com.sblock.cloudshelf.R.style.Theme_CloudShelf_Window_Eink
    AppTheme.NIGHT -> com.sblock.cloudshelf.R.style.Theme_CloudShelf_Window_Night
}

/**
 * Call before `super.onCreate`. The window starts in the saved theme instead of Android's light or dark
 * colour, so a cold start shows no flash before Compose draws. Follow Android keeps the manifest theme,
 * which already follows the system.
 */
fun Activity.applySavedWindowTheme() {
    val setting = AppThemeStore.read(this)
    if (setting != AppThemeSetting.FOLLOW_ANDROID) setTheme(setting.resolve(systemDark()).windowStyle)
    rememberLaunchTheme(setting)
}

/**
 * On Android 13 and later the system draws the launch screen before the app runs, in a style it keeps
 * between launches. Point it at the saved theme (or back at the manifest's, for Follow Android).
 */
fun Activity.rememberLaunchTheme(setting: AppThemeSetting = AppThemeStore.read(this)) {
    if (android.os.Build.VERSION.SDK_INT < 33) return
    runCatching {
        splashScreen.setSplashScreenTheme(
            if (setting == AppThemeSetting.FOLLOW_ANDROID) android.content.res.Resources.ID_NULL
            else setting.resolve(systemDark()).windowStyle,
        )
    }
}

/** For a window that manages its own system bars (the readers): the colours behind and on those bars. */
fun Activity.applyThemeWindowColors(theme: AppTheme, lightBarFlags: Boolean = true) {
    val canvas = theme.page.toArgb()
    window.setBackgroundDrawable(ColorDrawable(canvas))
    rememberLaunchTheme()
    @Suppress("DEPRECATION")
    window.statusBarColor = canvas
    @Suppress("DEPRECATION")
    window.navigationBarColor = canvas
    if (lightBarFlags) WindowCompat.getInsetsController(window, window.decorView).apply {
        isAppearanceLightStatusBars = !theme.dark
        isAppearanceLightNavigationBars = !theme.dark
    }
}

/*
 * The three reading themes as full schemes. Paper and Night keep the page and ink colours the text
 * reader has always had. Every text colour keeps at least 4.5:1 on every surface; AppThemeTest checks it.
 */

internal val PaperScheme = lightColorScheme(
    primary = Color(0xFF6B5030),
    onPrimary = Color.White,
    primaryContainer = Color(0xFFEBD9B8),
    onPrimaryContainer = Color(0xFF2E2110),
    inversePrimary = Color(0xFFD8B67C),
    secondary = Color(0xFF65573F),
    onSecondary = Color.White,
    secondaryContainer = Color(0xFFDCC59A),
    onSecondaryContainer = Color(0xFF2B2212),
    tertiary = Color(0xFF2A6344),
    onTertiary = Color.White,
    tertiaryContainer = Color(0xFFCFE3CF),
    onTertiaryContainer = Color(0xFF0F2A1B),
    background = Color(0xFFF6F0E4),
    onBackground = Color(0xFF332F29),
    surface = Color(0xFFF9F4EA),
    onSurface = Color(0xFF332F29),
    surfaceVariant = Color(0xFFE0D4BD),
    onSurfaceVariant = Color(0xFF5C5346),
    surfaceTint = Color(0xFF6B5030),
    inverseSurface = Color(0xFF37332F),
    inverseOnSurface = Color(0xFFF6F0E4),
    surfaceDim = Color(0xFFDCCFB7),
    surfaceBright = Color(0xFFFFFBF3),
    surfaceContainerLowest = Color(0xFFFFFBF3),
    surfaceContainerLow = Color(0xFFF0E8D8),
    surfaceContainer = Color(0xFFEBE1CE),
    surfaceContainerHigh = Color(0xFFE4D9C3),
    surfaceContainerHighest = Color(0xFFDCCFB7),
    outline = Color(0xFF7D715F),
    outlineVariant = Color(0xFFCFC2AA),
    error = Color(0xFFA8281E),
    onError = Color.White,
    errorContainer = Color(0xFFF3D9D2),
    onErrorContainer = Color(0xFF410E0B),
    scrim = Color.Black,
)

/** Greys only, with selected things drawn as solid dark shapes: nothing here depends on telling hues apart. */
internal val EInkScheme = lightColorScheme(
    primary = Color(0xFF20201E),
    onPrimary = Color(0xFFF2F2EF),
    primaryContainer = Color(0xFFD0D0CB),
    onPrimaryContainer = Color(0xFF1A1A18),
    inversePrimary = Color(0xFFE6E6E2),
    secondary = Color(0xFF3A3A36),
    onSecondary = Color(0xFFF2F2EF),
    secondaryContainer = Color(0xFF2E2E2B),
    onSecondaryContainer = Color(0xFFF2F2EF),
    tertiary = Color(0xFF2C4A3A),
    onTertiary = Color.White,
    tertiaryContainer = Color(0xFFD0D0CB),
    onTertiaryContainer = Color(0xFF1A1A18),
    background = Color(0xFFF2F2EF),
    onBackground = Color(0xFF20201E),
    surface = Color(0xFFF5F5F2),
    onSurface = Color(0xFF20201E),
    surfaceVariant = Color(0xFFD8D8D3),
    onSurfaceVariant = Color(0xFF454541),
    surfaceTint = Color(0xFF20201E),
    inverseSurface = Color(0xFF2E2E2B),
    inverseOnSurface = Color(0xFFF2F2EF),
    surfaceDim = Color(0xFFD5D5D0),
    surfaceBright = Color.White,
    surfaceContainerLowest = Color.White,
    surfaceContainerLow = Color(0xFFE9E9E5),
    surfaceContainer = Color(0xFFE4E4E0),
    surfaceContainerHigh = Color(0xFFDDDDD9),
    surfaceContainerHighest = Color(0xFFD5D5D0),
    outline = Color(0xFF5E5E59),
    outlineVariant = Color(0xFFB9B9B4),
    error = Color(0xFF7A1F17),
    onError = Color.White,
    errorContainer = Color(0xFFE2D3D0),
    onErrorContainer = Color(0xFF3B0B07),
    scrim = Color.Black,
)

internal val NightScheme = darkColorScheme(
    primary = Color(0xFFD8B67C),
    onPrimary = Color(0xFF33260F),
    primaryContainer = Color(0xFF5C4722),
    onPrimaryContainer = Color(0xFFF3DFB8),
    inversePrimary = Color(0xFF6B5030),
    secondary = Color(0xFFCDBE9F),
    onSecondary = Color(0xFF352D1C),
    secondaryContainer = Color(0xFF6E5A34),
    onSecondaryContainer = Color(0xFFF7EACB),
    tertiary = Color(0xFF8FD0AA),
    onTertiary = Color(0xFF0B2A1B),
    tertiaryContainer = Color(0xFF28483A),
    onTertiaryContainer = Color(0xFFC9EBD6),
    background = Color(0xFF2B2926),
    onBackground = Color(0xFFE7DDC9),
    surface = Color(0xFF2F2C29),
    onSurface = Color(0xFFE7DDC9),
    surfaceVariant = Color(0xFF4D4740),
    onSurfaceVariant = Color(0xFFCFC4B0),
    surfaceTint = Color(0xFFD8B67C),
    inverseSurface = Color(0xFFE7DDC9),
    inverseOnSurface = Color(0xFF2B2926),
    surfaceDim = Color(0xFF211F1D),
    surfaceBright = Color(0xFF4A443E),
    surfaceContainerLowest = Color(0xFF211F1D),
    surfaceContainerLow = Color(0xFF33302C),
    surfaceContainer = Color(0xFF37332F),
    surfaceContainerHigh = Color(0xFF403B36),
    surfaceContainerHighest = Color(0xFF4A443E),
    outline = Color(0xFF9C917F),
    outlineVariant = Color(0xFF5A534B),
    error = Color(0xFFFFB4AB),
    onError = Color(0xFF561E19),
    errorContainer = Color(0xFF68201D),
    onErrorContainer = Color(0xFFFFDAD5),
    scrim = Color.Black,
)
