package com.sblock.cloudshelf.feature.comics.reader.ui

import androidx.activity.compose.BackHandler
import androidx.activity.compose.LocalActivity
import androidx.compose.material.icons.automirrored.outlined.Toc
import com.sblock.cloudshelf.ui.chrome.BarAction
import com.sblock.cloudshelf.ui.chrome.BarPanel
import com.sblock.cloudshelf.ui.chrome.BarPanelRow
import com.sblock.cloudshelf.ui.chrome.BarScrim
import com.sblock.cloudshelf.ui.chrome.ShelfBar
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.focusable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.rememberTransformableState
import androidx.compose.foundation.gestures.transformable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import android.graphics.Bitmap
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.tween
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.input.pointer.util.VelocityTracker
import com.sblock.cloudshelf.feature.books.pageCurlDragProgress
import com.sblock.cloudshelf.feature.books.pageCurlReleaseCompletes
import com.sblock.cloudshelf.feature.comics.reader.PageSpread
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.navigationBarsIgnoringVisibility
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material3.BottomSheetDefaults
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Switch
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.ui.graphics.asAndroidColorFilter
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextAlign
import com.sblock.cloudshelf.feature.reader.PageCurlPainter
import com.sblock.cloudshelf.feature.reader.ReaderSearchPanel
import com.sblock.cloudshelf.feature.reader.ReaderPageNumber
import com.sblock.cloudshelf.feature.reader.ReaderPageNumberSwitch
import com.sblock.cloudshelf.feature.reader.ReaderPagesChoice
import com.sblock.cloudshelf.feature.reader.ReaderPlaceSlider
import com.sblock.cloudshelf.feature.reader.ReaderSelectionCard
import com.sblock.cloudshelf.feature.reader.ReaderSwitchRow
import com.sblock.cloudshelf.feature.reader.ReaderSearchResult
import com.sblock.cloudshelf.feature.reader.ReadingLayoutGroup
import com.sblock.cloudshelf.feature.reader.SettingStepper
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.KeyboardArrowDown
import androidx.compose.material.icons.outlined.KeyboardArrowUp
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.ColorMatrix
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.LayoutDirection
import com.sblock.cloudshelf.feature.comics.reader.ReaderDocumentInfo
import com.sblock.cloudshelf.feature.comics.reader.ReaderSearchState
import com.sblock.cloudshelf.feature.comics.reader.ReaderTextSelection
import com.sblock.cloudshelf.feature.reader.PageRect
import com.sblock.cloudshelf.feature.reader.PdfDocumentSummary
import com.sblock.cloudshelf.feature.reader.PdfOutlineItem
import com.sblock.cloudshelf.feature.reader.ReaderControlGroup
import com.sblock.cloudshelf.feature.reader.ReaderSheetHeader
import com.sblock.cloudshelf.feature.reader.AppThemeGroup
import com.sblock.cloudshelf.ui.theme.AppTheme
import com.sblock.cloudshelf.ui.theme.LocalAppTheme
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.ArrowForward
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Remove
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.setValue
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.findRootCoordinates
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.sblock.cloudshelf.DisplayRotationPreference
import com.sblock.cloudshelf.DisplayRotationPreferences
import com.sblock.cloudshelf.feature.comics.reader.DominantPage
import com.sblock.cloudshelf.feature.comics.reader.text.FitHitTest
import com.sblock.cloudshelf.feature.comics.reader.text.TextLayer
import com.sblock.cloudshelf.feature.comics.reader.text.TextLookup
import com.sblock.cloudshelf.feature.comics.reader.text.TextBox
import com.sblock.cloudshelf.feature.comics.reader.text.TextLayerPage
import com.sblock.cloudshelf.feature.comics.reader.text.ViewRect
import com.sblock.cloudshelf.feature.comics.reader.DominantPageTracker
import com.sblock.cloudshelf.feature.comics.reader.NativeReaderUiState
import com.sblock.cloudshelf.feature.comics.reader.PageVisibility
import com.sblock.cloudshelf.feature.comics.reader.ReaderAction
import com.sblock.cloudshelf.feature.comics.reader.ReaderDrag
import com.sblock.cloudshelf.feature.comics.reader.ReaderGestureResult
import com.sblock.cloudshelf.feature.comics.reader.ReaderInteraction
import com.sblock.cloudshelf.feature.comics.reader.ReaderMode
import com.sblock.cloudshelf.feature.comics.reader.ReaderReducer
import com.sblock.cloudshelf.feature.comics.reader.ReaderRect
import com.sblock.cloudshelf.feature.comics.reader.ReaderZoomState
import com.sblock.cloudshelf.feature.comics.reader.ReadingDirection
import com.sblock.cloudshelf.feature.comics.reader.render.BitmapLease
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlin.math.abs
import kotlin.math.roundToInt

/** The open document's text layer and lookup state, reachable from every page image without plumbing. */
private val LocalTextLayer = compositionLocalOf<TextLayer?> { null }
private val LocalOnLookup = compositionLocalOf<(Int, Int) -> Unit> { { _, _ -> } }
private val LocalOnCloseLookup = compositionLocalOf<() -> Unit> { {} }
private val LocalLookup = compositionLocalOf<TextLookup?> { null }
private val LocalShowTextBoxes = compositionLocalOf { false }
private val LocalLookupAnchor = staticCompositionLocalOf<MutableState<LookupAnchor?>> { mutableStateOf(null) }

/** Where the open text box is drawn, in root pixels, published by the page that draws it so the card can sit beside it. */
private data class LookupAnchor(val pageIndex: Int, val boxIndex: Int, val rect: Rect)

private val BoxOutline = Color.White.copy(alpha = .38f)
private val BoxHighlight = Color(0xff8ec5ff)
private val SearchMatch = Color(0xffffc94d)
private val SearchCurrent = Color(0xffff8a3d)

/** Rectangles to tint on a page, as page fractions: search matches and the selected paragraph. */
private class PageMarks(
    val matches: Map<Int, List<PageRect>> = emptyMap(),
    val currentMatch: Pair<Int, List<PageRect>>? = null,
    val selection: ReaderTextSelection? = null,
)

/** How pages are drawn under the current theme: the tint over each page image and the colour around it. */
private class PageLook(
    private val filter: ColorFilter? = null,
    val background: Color = Color.Black,
    val animateTurns: Boolean = false,
    /** A dark theme turns light paper dark. Photos and figures on it are kept the right way round, only dimmed. */
    private val keepPictures: Boolean = false,
) {
    /**
     * The tint for one page image. Themes recolour white paper; a page that is already dark (a cover, a
     * book designed on black) is left as its designer made it rather than turned inside out.
     */
    fun filterFor(page: Bitmap): ColorFilter? = filter?.takeIf { isLightPage(page) }

    /** The picture areas of a tinted page, as page fractions, to draw again untinted and dimmed. */
    fun picturesFor(page: Bitmap): List<android.graphics.RectF> =
        if (keepPictures && filterFor(page) != null) pictureAreas(page) else emptyList()
}

/** Pictures in a dark theme are dimmed a little so they sit in the dark page instead of glaring from it. */
private val PictureDim = ColorFilter.colorMatrix(ColorMatrix().apply { setToScale(.82f, .82f, .82f, 1f) })
private val PictureDimPaint = android.graphics.Paint(android.graphics.Paint.FILTER_BITMAP_FLAG).apply {
    colorFilter = android.graphics.ColorMatrixColorFilter(android.graphics.ColorMatrix().apply { setScale(.82f, .82f, .82f, 1f) })
}

private val pictureAreaCache = java.util.WeakHashMap<Bitmap, List<android.graphics.RectF>>()

/**
 * Where the photos, figures and filled charts sit on a page of text, as page fractions. A page of text is
 * paper and ink: nearly every pixel is near white or near black. A picture is mostly mid tones or colour.
 * The page is cut into cells; a cell is a picture cell when most of its samples are mid tone or coloured,
 * and touching picture cells join into one rectangle. Small clusters (a coloured word, a rule) are left to
 * the tint. Cached per bitmap, since a page is drawn many times.
 */
internal fun pictureAreas(page: Bitmap): List<android.graphics.RectF> {
    synchronized(pictureAreaCache) { pictureAreaCache[page]?.let { return it } }
    val areas = if (page.isRecycled || page.width < 64 || page.height < 64) emptyList() else findPictureAreas(page)
    synchronized(pictureAreaCache) { pictureAreaCache[page] = areas }
    return areas
}

private fun findPictureAreas(page: Bitmap): List<android.graphics.RectF> {
    val columns = 24
    val rows = (columns * page.height / page.width).coerceIn(16, 48)
    val picture = Array(rows) { BooleanArray(columns) }
    for (row in 0 until rows) for (column in 0 until columns) {
        var busy = 0
        for (y in 0 until 5) for (x in 0 until 5) {
            val pixel = page.getPixel(
                ((column + (x + .5f) / 5f) * page.width / columns).toInt().coerceIn(0, page.width - 1),
                ((row + (y + .5f) / 5f) * page.height / rows).toInt().coerceIn(0, page.height - 1),
            )
            val r = android.graphics.Color.red(pixel); val g = android.graphics.Color.green(pixel); val b = android.graphics.Color.blue(pixel)
            val luma = (r * 3 + g * 6 + b) / 10
            val chroma = maxOf(r, g, b) - minOf(r, g, b)
            if (luma in 40..215 || chroma > 48) busy++
        }
        picture[row][column] = busy >= 15
    }
    val seen = Array(rows) { BooleanArray(columns) }
    val areas = ArrayList<android.graphics.RectF>()
    for (row in 0 until rows) for (column in 0 until columns) {
        if (!picture[row][column] || seen[row][column]) continue
        var top = row; var bottom = row; var left = column; var right = column; var cells = 0
        val queue = ArrayDeque<Int>().apply { add(row * columns + column) }
        seen[row][column] = true
        while (queue.isNotEmpty()) {
            val cell = queue.removeFirst(); val r = cell / columns; val c = cell % columns
            cells++; top = minOf(top, r); bottom = maxOf(bottom, r); left = minOf(left, c); right = maxOf(right, c)
            for ((dr, dc) in listOf(-1 to 0, 1 to 0, 0 to -1, 0 to 1)) {
                val nr = r + dr; val nc = c + dc
                if (nr in 0 until rows && nc in 0 until columns && picture[nr][nc] && !seen[nr][nc]) { seen[nr][nc] = true; queue.add(nr * columns + nc) }
            }
        }
        if (cells < 6) continue
        // Half a cell of margin, so a picture's soft edge is not left half inverted.
        areas += android.graphics.RectF(
            ((left - .5f) / columns).coerceAtLeast(0f), ((top - .5f) / rows).coerceAtLeast(0f),
            ((right + 1.5f) / columns).coerceAtMost(1f), ((bottom + 1.5f) / rows).coerceAtMost(1f),
        )
    }
    return areas
}

/** True when a page is mostly light, judged from a handful of pixels spread over it. */
private fun isLightPage(page: Bitmap): Boolean {
    if (page.isRecycled || page.width < 8 || page.height < 8) return true
    var total = 0L
    var samples = 0
    for (row in 1..8) {
        for (column in 1..8) {
            val pixel = page.getPixel(page.width * column / 9, page.height * row / 9)
            total += (android.graphics.Color.red(pixel) * 3 + android.graphics.Color.green(pixel) * 6 + android.graphics.Color.blue(pixel)) / 10
            samples++
        }
    }
    return total / samples >= 128
}

/** The colour along the left and right edges of a dark page, or null for a light page or a busy edge. */
private fun darkPageEdgeColor(page: Bitmap): Color? {
    if (page.isRecycled || page.width < 16 || page.height < 16 || isLightPage(page)) return null
    val samples = ArrayList<Int>(32)
    for (row in 1..16) {
        val y = page.height * row / 17
        samples += page.getPixel(page.width / 40, y)
        samples += page.getPixel(page.width - 1 - page.width / 40, y)
    }
    // The middle value of each channel, so a ruled line or a frame crossing the edge does not shift it.
    fun middle(channel: (Int) -> Int) = samples.map(channel).sorted()[samples.size / 2]
    val red = middle(android.graphics.Color::red)
    val green = middle(android.graphics.Color::green)
    val blue = middle(android.graphics.Color::blue)
    // An edge of many colours is artwork, not a ground: leave the surround alone.
    val near = samples.count {
        kotlin.math.abs(android.graphics.Color.red(it) - red) + kotlin.math.abs(android.graphics.Color.green(it) - green) + kotlin.math.abs(android.graphics.Color.blue(it) - blue) <= 60
    }
    return if (near * 4 >= samples.size * 3) Color(red, green, blue) else null
}

private val LocalPageMarks = compositionLocalOf { PageMarks() }
private val LocalPageLook = compositionLocalOf { PageLook() }
private val LocalOnSelectText = compositionLocalOf<((Int, Float, Float) -> Unit)?> { null }

/**
 * How a theme recolours a book's drawn page image, so a PDF page matches the text reader's page. A dark
 * theme maps white paper to its page colour and black ink to its ink colour. A light theme tints white
 * paper to its page colour and leaves the ink. E-ink leaves the page exactly as it is.
 */
private fun pageTint(theme: AppTheme): ColorFilter? {
    if (theme == AppTheme.E_INK) return null
    val page = theme.page
    val ink = theme.ink
    return ColorFilter.colorMatrix(ColorMatrix(
        if (theme.dark) floatArrayOf(
            page.red - ink.red, 0f, 0f, 0f, ink.red * 255f,
            0f, page.green - ink.green, 0f, 0f, ink.green * 255f,
            0f, 0f, page.blue - ink.blue, 0f, ink.blue * 255f,
            0f, 0f, 0f, 1f, 0f,
        ) else floatArrayOf(
            page.red, 0f, 0f, 0f, 0f,
            0f, page.green, 0f, 0f, 0f,
            0f, 0f, page.blue, 0f, 0f,
            0f, 0f, 0f, 1f, 0f,
        ),
    ))
}

/**
 * What the reader offers beyond turning pages. Every callback has a default so previews and tests can
 * leave them out. [onReflow] and [onNote] are null when the document has no reflowed text or the page
 * cannot be annotated, which hides their controls.
 */
class ReaderExtras internal constructor(
    val onGoToPage: (Int) -> Unit = {},
    val onTurnAnimation: (Boolean) -> Unit = {},
    /** The Pages setting: how many pages share the screen in Page and Manga layout. */
    val onPages: (PageSpread) -> Unit = {},
    /**
     * A drag has started a turn that follows the finger, toward the left page edge when the argument is
     * true (the finger moves left). Returns false when there is no page that way; the drag then does nothing.
     */
    val onBeginDragTurn: (Boolean) -> Boolean = { false },
    /** The finger let go of that turn: true when it lands, false when the page falls back. */
    val onEndDragTurn: (Boolean) -> Unit = {},
    val onOpenSearch: () -> Unit = {},
    val onCloseSearch: () -> Unit = {},
    val onSearch: (String) -> Unit = {},
    val onSearchHit: (Int) -> Unit = {},
    val onStepSearch: (Int) -> Unit = {},
    val onSelectText: (Int, Float, Float) -> Unit = { _, _, _ -> },
    val onClearSelection: () -> Unit = {},
    val onReflow: ((Int?) -> Unit)? = null,
    val onNote: (() -> Unit)? = null,
    /** The Page number setting, shared with the text reader. */
    val onPageNumber: (Boolean) -> Unit = {},
)

/** What is open above the bar. */
private enum class ReaderPanel { DISPLAY, MORE }

/**
 * The page reader's screen. It looks and behaves like the text reader: the page and its number, a tap
 * for the header, and the same Reading controls sheet. What a document cannot do is simply not shown.
 * The surround, the bar and the panels wear the app theme. A book's pages are tinted to it; a comic's
 * art is never tinted.
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
internal fun NativeComicReaderScreen(
    state: NativeReaderUiState,
    onViewport: (Int, Int, Float) -> Unit,
    onPrevious: () -> Unit,
    onNext: () -> Unit,
    onPhysicalLeft: () -> Unit,
    onPhysicalRight: () -> Unit,
    onScrollPage: (Int, Double) -> Unit,
    onMode: (ReaderMode) -> Unit,
    onDirection: (ReadingDirection) -> Unit,
    onZoom: (Float) -> Unit,
    onDoubleTapZoom: () -> Unit,
    onPan: (Float, Float) -> Unit,
    onToggleChrome: () -> Unit,
    onRetry: () -> Unit,
    onDownload: () -> Unit = {},
    onBack: () -> Unit,
    textLayer: TextLayer? = null,
    lookup: TextLookup? = null,
    onLookup: (Int, Int) -> Unit = { _, _ -> },
    onStepLookup: (Int) -> Unit = {},
    onCloseLookup: () -> Unit = {},
    showTextBoxes: Boolean = false,
    onShowTextBoxes: (Boolean) -> Unit = {},
    info: ReaderDocumentInfo = ReaderDocumentInfo(),
    pdfDocument: PdfDocumentSummary? = null,
    search: ReaderSearchState = ReaderSearchState(),
    selection: ReaderTextSelection? = null,
    animateTurns: Boolean = false,
    /** A small page number at the foot of the page (the Page number setting). */
    pageNumber: Boolean = false,
    /** Returns to the shelf: the bar's first place. */
    onShelf: () -> Unit = onBack,
    extras: ReaderExtras = ReaderExtras(),
) {
    val density = LocalDensity.current.density
    var panel by remember { mutableStateOf<ReaderPanel?>(null) }
    var contentsVisible by remember { mutableStateOf(false) }
    val marks = remember(search.hits, search.current, selection) {
        PageMarks(
            matches = search.hits.groupBy({ it.page }, { it.rects }).mapValues { it.value.flatten() },
            currentMatch = search.hits.getOrNull(search.current)?.let { it.page to it.rects },
            selection = selection,
        )
    }
    val anchor = remember { mutableStateOf<LookupAnchor?>(null) }
    var rootSize by remember { mutableStateOf(IntSize.Zero) }
    val currentAnchor = anchor.value?.takeIf { it.pageIndex == lookup?.pageIndex && it.boxIndex == lookup.boxIndex }
    // Close the card once its bubble has scrolled off the screen or its page has left the composition.
    LaunchedEffect(lookup, rootSize) {
        if (lookup == null) return@LaunchedEffect
        var anchored = false
        snapshotFlow { anchor.value?.takeIf { it.pageIndex == lookup.pageIndex && it.boxIndex == lookup.boxIndex }?.rect }
            .collect { rect ->
                val visible = rect != null && rootSize.height > 0 && rect.bottom > 0f && rect.top < rootSize.height && rect.right > 0f && rect.left < rootSize.width
                if (visible) anchored = true else if (anchored) onCloseLookup()
            }
    }
    val page = when (state) {
        is NativeReaderUiState.Page -> state
        is NativeReaderUiState.Error -> state.previousPage
        else -> null
    }
    // Everything around the page wears the app theme. Only a book's pages are tinted to it.
    val appTheme = LocalAppTheme.current
    val colors = MaterialTheme.colorScheme
    // A page designed on a dark ground (not white paper) lends its edge colour to the space around it, so
    // a page narrower than the screen reads as filling it instead of sitting between two bars.
    val surroundSource = page?.pages?.firstOrNull()?.bitmap
    val surround = remember(surroundSource) { surroundSource?.let { runCatching { darkPageEdgeColor(it.value) }.getOrNull() } }
    val look = remember(appTheme, info.isBook, animateTurns, surround, colors.background) {
        PageLook(
            filter = if (info.isBook) pageTint(appTheme) else null,
            background = surround ?: colors.background,
            animateTurns = animateTurns && !appTheme.staticTurns,
            keepPictures = info.isBook && appTheme.dark,
        )
    }
    val hasText = info.isPdf && pdfDocument?.hasText == true
    val reflow = extras.onReflow?.takeIf { pdfDocument?.hasTextEdition == true }
    CompositionLocalProvider(
        LocalTextLayer provides textLayer,
        LocalOnLookup provides onLookup,
        LocalOnCloseLookup provides onCloseLookup,
        LocalLookup provides lookup,
        LocalShowTextBoxes provides showTextBoxes,
        LocalLookupAnchor provides anchor,
        LocalPageMarks provides marks,
        LocalPageLook provides look,
        LocalOnSelectText provides (if (hasText) extras.onSelectText else null),
        LocalContentColor provides colors.onBackground,
    ) {
    Box(Modifier.fillMaxSize().background(look.background).onSizeChanged { rootSize = it }) {
        Column(Modifier.fillMaxSize()) {
            // The page runs edge to edge, clear only of a camera cutout. The bar lies over its foot when
            // asked for, so no band ever costs the page height.
            Spacer(Modifier.windowInsetsPadding(WindowInsets.displayCutout.only(WindowInsetsSides.Top)))
            Box(Modifier.weight(1f).fillMaxWidth().onSizeChanged { onViewport(it.width, it.height, density) }) {
                when (state) {
                    NativeReaderUiState.Loading -> ReaderLoading("Opening")
                    is NativeReaderUiState.AwaitingViewport -> ReaderLoading("Preparing page ${state.pageIndex + 1}")
                    is NativeReaderUiState.DownloadRequired -> DownloadPanel(state, onDownload)
                    is NativeReaderUiState.Page -> ReaderContent(
                        state, onPhysicalLeft, onPhysicalRight, onScrollPage, onZoom, onDoubleTapZoom, onPan, onToggleChrome,
                        extras.onBeginDragTurn, extras.onEndDragTurn,
                    )
                    is NativeReaderUiState.Error -> {
                        state.previousPage?.let {
                            ReaderContent(it, onPhysicalLeft, onPhysicalRight, onScrollPage, onZoom, onDoubleTapZoom, onPan, onToggleChrome)
                        }
                        ErrorPanel(state, onRetry)
                    }
                }
            }
        }

        lookup?.let { open ->
            textLayer?.page(open.pageIndex)?.let { layerPage ->
                LookupCardPlacement(currentAnchor?.rect, Modifier.fillMaxSize()) {
                    TextLookupCard(layerPage, open.boxIndex, onStep = onStepLookup, onDismiss = onCloseLookup)
                }
            }
        }
        if (page != null && search.active) SearchOverlay(search, extras)
        if (page != null && selection != null) {
            ReaderSelectionCard(
                place = "Page ${selection.pageIndex + 1}", description = "Selected text from page ${selection.pageIndex + 1}",
                text = selection.text, onDismiss = extras.onClearSelection, onReflow = reflow?.let { open -> { open(selection.pageIndex) } },
            )
        }

        // The bar. With a page open it comes on a tap and goes on the next; before a page is open (loading,
        // downloading, an error) it stays, so there is always a way back to the shelf.
        // Search and a text selection use the foot of the screen themselves, so the bar steps aside for them.
        val barShown = if (page != null) page.chromeVisible && !search.active && selection == null else true
        // The page number sits in the page's bottom margin, clear of the gesture bar, while the bar is away.
        if (page != null && pageNumber && !barShown && !search.active && selection == null) {
            val shown = page.pages.map { it.pageIndex + 1 }.sorted()
            val label = if (shown.size > 1) "${shown.first()}–${shown.last()}" else "${page.pageIndex + 1}"
            ReaderPageNumber(
                label, "Page ${page.pageIndex + 1} of ${page.pageCount}. Show the bar", onClick = onToggleChrome,
                modifier = Modifier.align(Alignment.BottomCenter)
                    .windowInsetsPadding(WindowInsets.navigationBarsIgnoringVisibility.union(WindowInsets.displayCutout).only(WindowInsetsSides.Bottom))
                    .padding(bottom = 3.dp),
            )
        }
        LaunchedEffect(barShown) { if (!barShown) panel = null }
        BackHandler(enabled = panel != null) { panel = null }
        if (barShown) {
            val shelfFocus = remember { FocusRequester() }
            LaunchedEffect(page?.focusRequestId) {
                if ((page?.focusRequestId ?: 0) > 0) {
                    delay(100)
                    runCatching { shelfFocus.requestFocus() }
                }
            }
            if (panel != null) BarScrim({ panel = null }, Modifier.fillMaxSize())
            Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth()) {
                if (page != null) when (panel) {
                    ReaderPanel.DISPLAY -> BarPanel("Display") {
                        DisplayPanel(
                            page = page,
                            onReflow = reflow?.let { open -> { panel = null; open(null) } },
                            onMode = onMode,
                            onPages = extras.onPages,
                            onDirection = onDirection,
                            onZoom = onZoom,
                            animateTurns = animateTurns,
                            turnAnimationLocked = appTheme.staticTurns,
                            onTurnAnimation = extras.onTurnAnimation,
                            pageNumber = pageNumber,
                            onPageNumber = extras.onPageNumber,
                            hasTextLayer = textLayer != null,
                            showTextBoxes = showTextBoxes,
                            onShowTextBoxes = onShowTextBoxes,
                        )
                    }
                    ReaderPanel.MORE -> BarPanel("More") {
                        extras.onNote?.let { note ->
                            BarPanelRow(Icons.Filled.Edit, "Annotate this page") { panel = null; note() }
                        }
                    }
                    null -> PlaceStrip(page, pdfDocument?.sectionAt(page.pageIndex), extras.onGoToPage, colors.surfaceContainerLow, colors.onSurface)
                }
                ShelfBar(
                    onShelf = onShelf,
                    place = { panel = null; contentsVisible = true }.takeIf { page != null && !pdfDocument?.outline.isNullOrEmpty() }
                        ?.let { open -> BarAction("Contents", Icons.AutoMirrored.Outlined.Toc, onClick = open) },
                    onSearch = { panel = null; extras.onOpenSearch() }.takeIf { page != null && hasText },
                    onDisplay = { panel = if (panel == ReaderPanel.DISPLAY) null else ReaderPanel.DISPLAY }.takeIf { page != null },
                    displaySelected = panel == ReaderPanel.DISPLAY,
                    onMore = { panel = if (panel == ReaderPanel.MORE) null else ReaderPanel.MORE }.takeIf { page != null && extras.onNote != null },
                    moreSelected = panel == ReaderPanel.MORE,
                    shelfFocus = shelfFocus,
                )
            }
        }
    }

    if (contentsVisible && page != null && pdfDocument != null) {
        ContentsDialog(
            outline = pdfDocument.outline,
            currentPage = page.pageIndex,
            onDismiss = { contentsVisible = false },
            onSelect = { target -> contentsVisible = false; extras.onGoToPage(target) },
        )
    }
    }
}

/**
 * Places the lookup card beside its bubble: on the roomier side when the screen is wide enough, else
 * below or above it, always inside the screen. Without an anchor it docks at the bottom centre.
 */
@Composable
private fun LookupCardPlacement(anchor: Rect?, modifier: Modifier, content: @Composable () -> Unit) {
    val density = LocalDensity.current
    Layout(content, modifier) { measurables, constraints ->
        val width = constraints.maxWidth
        val height = constraints.maxHeight
        val margin = with(density) { 12.dp.roundToPx() }
        val gap = with(density) { 10.dp.roundToPx() }
        val cardWidth = minOf(with(density) { 400.dp.roundToPx() }, width - 2 * margin).coerceAtLeast(0)
        val cardMaxHeight = minOf((height * .6f).toInt(), height - 2 * margin).coerceAtLeast(0)
        val placeable = measurables.firstOrNull()?.measure(Constraints(maxWidth = cardWidth, maxHeight = cardMaxHeight))
        layout(width, height) {
            placeable ?: return@layout
            val cw = placeable.width
            val ch = placeable.height
            fun clampX(x: Float) = x.toInt().coerceIn(margin, maxOf(margin, width - margin - cw))
            fun clampY(y: Float) = y.toInt().coerceIn(margin, maxOf(margin, height - margin - ch))
            val position = if (anchor == null) {
                IntOffset(clampX((width - cw) / 2f), clampY(height - ch - margin.toFloat()))
            } else {
                val rightFits = anchor.right + gap + cw <= width - margin
                val leftFits = anchor.left - gap - cw >= margin
                val belowFits = anchor.bottom + gap + ch <= height - margin
                val aboveFits = anchor.top - gap - ch >= margin
                val preferLeft = anchor.center.x > width / 2f
                when {
                    preferLeft && leftFits -> IntOffset(clampX(anchor.left - gap - cw), clampY(anchor.center.y - ch / 2f))
                    rightFits -> IntOffset(clampX(anchor.right + gap), clampY(anchor.center.y - ch / 2f))
                    leftFits -> IntOffset(clampX(anchor.left - gap - cw), clampY(anchor.center.y - ch / 2f))
                    belowFits -> IntOffset(clampX(anchor.center.x - cw / 2f), clampY(anchor.bottom + gap))
                    aboveFits -> IntOffset(clampX(anchor.center.x - cw / 2f), clampY(anchor.top - gap - ch))
                    // Nothing fits cleanly: take the side with more room and overlap the bubble as little as possible.
                    anchor.center.y < height / 2f -> IntOffset(clampX(anchor.center.x - cw / 2f), clampY(anchor.bottom + gap))
                    else -> IntOffset(clampX(anchor.center.x - cw / 2f), clampY(anchor.top - gap - ch))
                }
            }
            placeable.place(position)
        }
    }
}

@Composable
private fun ReaderLoading(label: String) {
    Column(
        Modifier.fillMaxSize().semantics { contentDescription = label },
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        CircularProgressIndicator(Modifier.size(32.dp), strokeWidth = 2.dp, color = LocalContentColor.current)
        Spacer(Modifier.height(16.dp))
        Text(label, color = LocalContentColor.current.copy(alpha = .78f), style = MaterialTheme.typography.bodyMedium)
    }
}

/** When the reader's held-turn handler last took a touch for itself, by the touch's down time. */
private val LocalHeldTurnTouch = staticCompositionLocalOf { longArrayOf(-1L) }

@Composable
private fun ReaderContent(
    state: NativeReaderUiState.Page,
    onPhysicalLeft: () -> Unit,
    onPhysicalRight: () -> Unit,
    onScrollPage: (Int, Double) -> Unit,
    onZoom: (Float) -> Unit,
    onDoubleTapZoom: () -> Unit,
    onPan: (Float, Float) -> Unit,
    onToggleChrome: () -> Unit,
    onBeginDragTurn: (Boolean) -> Boolean = { false },
    onEndDragTurn: (Boolean) -> Unit = {},
) {
    if (state.reader.mode == ReaderMode.SCROLL) {
        ScrollReader(state, onScrollPage, onPhysicalLeft, onPhysicalRight, onZoom, onDoubleTapZoom, onPan, onToggleChrome)
    } else {
        val look = LocalPageLook.current
        val turn = remember(state.reader.itemId, state.reader.fileSha256) { PageTurn() }
        DisposableEffect(turn) { onDispose { turn.release() } }
        var size by remember { mutableStateOf(IntSize.Zero) }
        // Noticing the new page while composing means the curl covers it from its first frame.
        val turnWindow = LocalActivity.current?.window
        turn.show(state, look) { com.sblock.cloudshelf.feature.reader.TurnFrames.begin(turnWindow, if (state.pages.size > 1) "pages spread" else "pages") }
        // A tap or key turn plays by itself. A held turn follows the finger and settles when it lets go.
        LaunchedEffect(turn.generation) {
            if (turn.outgoing == null || turn.held) return@LaunchedEffect
            animate(0f, 1f, animationSpec = tween(TURN_MILLIS, easing = TurnEasing)) { value, _ -> turn.progress = value }
            turn.finish()
            com.sblock.cloudshelf.feature.reader.TurnFrames.end()
        }
        val currentState by rememberUpdatedState(state)
        val currentLook by rememberUpdatedState(look)
        val beginDragTurn by rememberUpdatedState(onBeginDragTurn)
        val endDragTurn by rememberUpdatedState(onEndDragTurn)
        val onCloseLookup by rememberUpdatedState(LocalOnCloseLookup.current)
        val lookupOpen by rememberUpdatedState(LocalLookup.current != null)
        val gestureDensity = LocalDensity.current.density
        val scope = rememberCoroutineScope()
        val heldTouch = remember { longArrayOf(-1L) }

        /** The finger let go of a held turn: the sheet goes on over when [lands], else falls back flat. */
        fun settle(lands: Boolean) {
            endDragTurn(lands)
            val generation = turn.generation
            scope.launch {
                val from = turn.progress
                val target = if (lands) 1f else 0f
                val millis = (TURN_MILLIS * abs(target - from)).roundToInt().coerceIn(90, TURN_MILLIS)
                animate(from, target, animationSpec = tween(millis, easing = if (lands) TurnEasing else FastOutSlowInEasing)) { value, _ ->
                    if (turn.generation == generation) turn.progress = value
                }
                // Lift the sheet away only once the page meant to be under it is there, so the wrong page
                // never shows for a frame: the next page after a landing, the page it came from after a fall.
                val expected = if (lands) null else turn.outgoingPageIndexes
                withTimeoutOrNull(SETTLE_WAIT_MILLIS) {
                    snapshotFlow { !turn.awaitingDestination && (expected == null || currentState.pages.map { it.pageIndex } == expected) }
                        .first { it }
                }
                if (turn.generation != generation) return@launch
                turn.finish()
                com.sblock.cloudshelf.feature.reader.TurnFrames.end(if (lands) "landed" else "fell back")
            }
        }
        Box(
            Modifier.fillMaxSize().onSizeChanged { size = it }
                .semantics { contentDescription = "${state.title}, ${state.reader.mode.name.lowercase()} mode" }
                // A horizontal drag lifts the page and the curl follows the finger, as in the text reader.
                // It watches touches on the way down, before the pages see them, so it works on a page and
                // beside it alike, and once it holds the page it keeps the touch from the page's own taps,
                // long press and zoom. Zoomed in, a drag pans instead; without animation it turns on lift.
                .pointerInput(Unit) {
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
                        if (!currentLook.animateTurns || currentState.zoom.scale != 1f || turn.held) return@awaitEachGesture
                        val velocity = VelocityTracker()
                        velocity.addPosition(down.uptimeMillis, down.position)
                        var lifting: Boolean? = null
                        var settled = false
                        try {
                            while (true) {
                                val event = awaitPointerEvent(PointerEventPass.Initial)
                                val change = event.changes.firstOrNull { it.id == down.id } ?: break
                                velocity.addPosition(change.uptimeMillis, change.position)
                                val dx = change.position.x - down.position.x
                                val dy = change.position.y - down.position.y
                                val forward = lifting
                                if (forward == null) {
                                    // Not a drag yet: a second finger is a pinch, a still finger a long press,
                                    // an upward or downward one nothing for the curl.
                                    if (!change.pressed || event.changes.count { it.pressed } > 1) break
                                    if (change.uptimeMillis - down.uptimeMillis >= viewConfiguration.longPressTimeoutMillis) break
                                    val slop = viewConfiguration.touchSlop
                                    if (abs(dy) > slop && abs(dy) >= abs(dx)) break
                                    if (abs(dx) <= slop || abs(dx) <= abs(dy) * 1.5f) continue
                                    // The finger moving left lifts the right edge, whichever way the book reads.
                                    val liftsRight = dx < 0f
                                    if (!turn.hold(liftsRight, change.position.y, down.position.y < this.size.height / 2f, currentLook)) break
                                    if (!beginDragTurn(liftsRight)) {
                                        turn.finish()
                                        break
                                    }
                                    com.sblock.cloudshelf.feature.reader.TurnFrames.begin(turnWindow, if (currentState.pages.size > 1) "pages spread drag" else "pages drag")
                                    heldTouch[0] = down.uptimeMillis
                                    lifting = liftsRight
                                }
                                val directed = if (lifting == true) -dx else dx
                                turn.progress = pageCurlDragProgress(directed, this.size.width)
                                turn.touchY = change.position.y
                                if (event.changes.count { it.pressed } > 1) {
                                    // A second finger puts the page back, as in the text reader.
                                    settled = true
                                    settle(false)
                                    break
                                }
                                change.consume()
                                if (!change.pressed) {
                                    val towardTurn = velocity.calculateVelocity().x.let { if (lifting == true) -it else it }
                                    settled = true
                                    settle(pageCurlReleaseCompletes(turn.progress, towardTurn / gestureDensity))
                                    break
                                }
                            }
                        } finally {
                            // The touch was cancelled, or the reader went away under it: put the page back.
                            if (lifting != null && !settled) settle(false)
                        }
                    }
                }
                // Touches beside the pages, which no page took: a tap or swipe there turns the page too.
                // On a wide screen that is where the thumbs rest.
                .pointerInput(Unit) {
                    awaitEachGesture {
                        val down = awaitFirstDown()
                        // A page handles its own touches, including the second tap of a double tap, which
                        // the tap detector leaves unconsumed.
                        val onPage = currentState.pages.any { page ->
                            currentState.layout.contentRegions.getOrNull(page.regionIndex)?.let { region ->
                                down.position.x >= region.left && down.position.x < region.right && down.position.y >= region.top && down.position.y < region.bottom
                            } == true
                        }
                        if (onPage) return@awaitEachGesture
                        var last = down.position
                        var farthest = 0f
                        var several = false
                        do {
                            val event = awaitPointerEvent()
                            several = several || event.changes.count { it.pressed } > 1
                            event.changes.firstOrNull()?.let {
                                last = it.position
                                farthest = maxOf(farthest, (it.position - down.position).getDistance())
                            }
                        } while (event.changes.any { it.pressed })
                        if (several || currentState.zoom.scale != 1f) return@awaitEachGesture
                        // A held turn already did what this touch asked.
                        if (heldTouch[0] == down.uptimeMillis) return@awaitEachGesture
                        if (lookupOpen) { onCloseLookup(); return@awaitEachGesture }
                        val side = if (farthest <= viewConfiguration.touchSlop) {
                            when {
                                down.position.x < this.size.width * .34f -> -1
                                down.position.x > this.size.width * .66f -> 1
                                else -> { onToggleChrome(); 0 }
                            }
                        } else when (ReaderInteraction.arbitrate(ReaderDrag(last.x - down.position.x, last.y - down.position.y, gestureDensity, 1f, false, false))) {
                            ReaderGestureResult.PHYSICAL_LEFT -> -1
                            ReaderGestureResult.PHYSICAL_RIGHT -> 1
                            else -> 0
                        }
                        if (side < 0) onPhysicalLeft() else if (side > 0) onPhysicalRight()
                    }
                },
        ) {
            // Under a held page the next pages are not drawn yet: show the surround, not the old pages twice.
            val hidePages = turn.awaitingDestination
            CompositionLocalProvider(LocalHeldTurnTouch provides heldTouch) {
                state.pages.forEach { page ->
                    val region = state.layout.contentRegions.getOrElse(page.regionIndex) { state.layout.contentRegions.first() }
                    LeasedPageImage(
                        page.bitmap, page.pageIndex, state.pageCount, state.zoom,
                        Modifier.readerRegion(region).graphicsLayer { alpha = if (hidePages) 0f else 1f },
                        onPhysicalLeft, onPhysicalRight, onZoom, onDoubleTapZoom, onPan, onToggleChrome,
                    )
                }
            }
            turn.outgoing?.let { outgoing ->
                val painter = remember { PageCurlPainter() }
                val back = look.background.toArgb()
                val density = LocalDensity.current.density
                Canvas(Modifier.fillMaxSize()) {
                    drawIntoCanvas { canvas ->
                        painter.draw(
                            canvas.nativeCanvas, size.width, size.height, turn.progress,
                            forward = turn.forward, fromTop = turn.fromTop,
                            touchY = turn.touchY.takeIf { it.isFinite() } ?: (size.height * .72f),
                            backColor = back, density = density,
                        ) { outgoing.draw(it, back) }
                    }
                }
            }
            // The spinner is for a page that is really taking a while, not for the instant between asking
            // for a page and showing one that was drawn ahead.
            var slowRender by remember { mutableStateOf(false) }
            LaunchedEffect(state.isRendering) {
                slowRender = false
                if (state.isRendering) { delay(350); slowRender = true }
            }
            if (state.isRendering && slowRender && turn.outgoing == null) {
                CircularProgressIndicator(
                    Modifier.align(Alignment.Center).size(30.dp).background(Color.Black.copy(alpha = .55f), CircleShape).padding(6.dp),
                    color = Color.White,
                    strokeWidth = 2.dp,
                )
            }
        }
    }
}

private const val TURN_MILLIS = 300
/** How long a settled held turn waits for the page that belongs under it before lifting away anyway. */
private const val SETTLE_WAIT_MILLIS = 1_500L
private val TurnEasing = CubicBezierEasing(.2f, .6f, .35f, 1f)

/**
 * Remembers the pages on screen so that, when the reader moves one step, the pages that were showing can
 * lift away as a sheet. It holds its own leases on their images, since the view model lets go of a page
 * the moment the next one is published.
 *
 * A tap or key turn starts when the new pages arrive and plays by itself. A held turn ([hold]) lifts the
 * sheet as soon as the finger drags, before the new pages exist; they arrive underneath while it is held.
 */
private class PageTurn {
    private var shown: List<NativeReaderUiState.RenderedPage> = emptyList()
    private var shownRegions: List<ReaderRect> = emptyList()
    private var shownLocator = -1
    private var shownLayout: com.sblock.cloudshelf.feature.comics.reader.ReaderLayoutResult? = null

    /** The screen as it was before the turn, or null when nothing is turning. */
    var outgoing by mutableStateOf<OutgoingPages?>(null)
        private set
    var forward = true
        private set
    var fromTop = false
        private set
    var generation by mutableIntStateOf(0)
        private set
    /** How far the sheet has lifted: 0 lies flat, 1 is gone. */
    var progress by mutableFloatStateOf(0f)
    /** Where the finger holds the sheet, or NaN for a turn nobody holds. */
    var touchY by mutableFloatStateOf(Float.NaN)
    /** A finger holds the sheet, or it is settling after the finger let go. */
    var held by mutableStateOf(false)
        private set
    /** The pages under a held sheet have not arrived yet. */
    var awaitingDestination by mutableStateOf(false)
        private set
    /** The pages on the sheet, so a fall back can wait until they are under it again. */
    val outgoingPageIndexes: List<Int>? get() = outgoing?.pageIndexes

    fun show(state: NativeReaderUiState.Page, look: PageLook, onTurn: () -> Unit = {}) {
        val indexes = state.pages.map { it.pageIndex }
        if (state.pages.isEmpty() || indexes == shown.map { it.pageIndex } && state.pages.zip(shown).all { (new, old) -> new.bitmap.value === old.bitmap.value }) return
        val locator = state.pages.minOf { it.pageIndex }
        if (held) {
            // The sheet is already up: these are the pages under it.
            awaitingDestination = false
            keep(state, locator, release = true)
            return
        }
        val step = locator - shownLocator
        val turned = shown.isNotEmpty() && indexes != shown.map { it.pageIndex } && step != 0 && kotlin.math.abs(step) <= 2
        if (turned && look.animateTurns && state.zoom.scale == 1f && state.layout.sameGeometry(shownLayout ?: state.layout)) {
            // The sheet is drawn from the page images already on screen: nothing is copied or uploaded.
            outgoing?.release()
            outgoing = OutgoingPages(shown, shownRegions, shown.map { look.filterFor(it.bitmap.value)?.asAndroidColorFilter() }, shown.map { look.picturesFor(it.bitmap.value) })
            // Going on lifts the sheet from the edge the next page comes from: the right edge, or the left for manga.
            forward = (step > 0) != (state.reader.resolvedDirection == ReadingDirection.RTL)
            fromTop = false
            touchY = Float.NaN
            // A fresh turn starts flat. Starting at the last turn's end left the outgoing sheet undrawn for a
            // frame: the new page flashed, then the old page came back to curl away.
            progress = 0f
            generation++
            onTurn()
            keep(state, locator, release = false)
        } else {
            keep(state, locator, release = true)
        }
    }

    /**
     * Lifts the pages on screen as a sheet for the finger to move: from the right edge when [liftsRight].
     * Returns false when there is nothing on screen to lift.
     */
    fun hold(liftsRight: Boolean, y: Float, top: Boolean, look: PageLook): Boolean {
        if (shown.isEmpty()) return false
        outgoing?.release()
        outgoing = OutgoingPages(
            shown.map { it.copy(bitmap = it.bitmap.retain()) }, shownRegions,
            shown.map { look.filterFor(it.bitmap.value)?.asAndroidColorFilter() },
            shown.map { look.picturesFor(it.bitmap.value) },
        )
        forward = liftsRight
        fromTop = top
        touchY = y
        progress = 0f
        held = true
        awaitingDestination = true
        generation++
        return true
    }

    private fun keep(state: NativeReaderUiState.Page, locator: Int, release: Boolean) {
        if (release) shown.forEach { it.bitmap.close() }
        shown = state.pages.map { it.copy(bitmap = it.bitmap.retain()) }
        shownRegions = state.layout.contentRegions
        shownLayout = state.layout
        shownLocator = locator
    }

    fun finish() {
        outgoing?.release()
        outgoing = null
        held = false
        awaitingDestination = false
    }

    fun release() {
        finish()
        shown.forEach { it.bitmap.close() }
        shown = emptyList()
    }
}

/** The pages a turn is lifting away, with the leases that keep their images alive until it ends. */
private class OutgoingPages(
    private val pages: List<NativeReaderUiState.RenderedPage>,
    private val regions: List<ReaderRect>,
    private val filters: List<android.graphics.ColorFilter?>,
    private val pictures: List<List<android.graphics.RectF>> = emptyList(),
) {
    private val source = android.graphics.Rect()
    private val pictureTarget = android.graphics.RectF()
    val pageIndexes: List<Int> get() = pages.map { it.pageIndex }
    private val paint = android.graphics.Paint(android.graphics.Paint.FILTER_BITMAP_FLAG)
    private val target = android.graphics.RectF()

    /** Paints the screen as it was: the surround, then each page fitted in its region. */
    fun draw(canvas: android.graphics.Canvas, background: Int) {
        canvas.drawColor(background)
        pages.forEachIndexed { index, page ->
            val region = regions.getOrElse(page.regionIndex) { regions.firstOrNull() ?: return@forEachIndexed }
            val image = page.bitmap.value
            if (image.isRecycled) return@forEachIndexed
            paint.colorFilter = filters.getOrNull(index)
            val scale = minOf(region.width.toFloat() / image.width, region.height.toFloat() / image.height)
            val width = image.width * scale
            val height = image.height * scale
            val left = region.left + (region.width - width) / 2f
            val top = region.top + (region.height - height) / 2f
            target.set(left, top, left + width, top + height)
            canvas.drawBitmap(image, null, target, paint)
            // Pictures go back on the right way round, as on the resting page.
            pictures.getOrNull(index)?.forEach { area ->
                source.set((area.left * image.width).toInt(), (area.top * image.height).toInt(), (area.right * image.width).toInt(), (area.bottom * image.height).toInt())
                pictureTarget.set(left + area.left * width, top + area.top * height, left + area.right * width, top + area.bottom * height)
                canvas.drawBitmap(image, source, pictureTarget, PictureDimPaint)
            }
        }
    }

    fun release() = pages.forEach { it.bitmap.close() }
}

/** Portrait comic page proportions used before any page of a document has rendered. */
private const val DEFAULT_PAGE_ASPECT = 0.7f

@Composable
private fun ScrollReader(
    state: NativeReaderUiState.Page,
    onScrollPage: (Int, Double) -> Unit,
    onPhysicalLeft: () -> Unit,
    onPhysicalRight: () -> Unit,
    onZoom: (Float) -> Unit,
    onDoubleTapZoom: () -> Unit,
    onPan: (Float, Float) -> Unit,
    onToggleChrome: () -> Unit,
) {
    val rendered = state.pages.associateBy { it.pageIndex }
    // ReaderState owns restoration. Do not restore a second, stale list position from Compose save state.
    val listState = remember(state.reader.itemId, state.reader.fileSha256, state.reader.mode) {
        LazyListState(state.pageIndex)
    }
    var programmatic by remember { mutableStateOf(false) }
    var userScrollArmed by remember { mutableStateOf(false) }
    // The locator the list itself reported after its last settled user scroll. ReaderState echoes it back
    // through state.pageIndex and withinPageFraction, and the dominant page's fraction is clamped to zero
    // whenever its top sits below the viewport, so re-scrolling to the echo would snap that page to the
    // top of the screen. Scroll mode is a continuous flow: the list follows ReaderState only for external
    // navigation (restoration, mode changes, keys, controller, slider) and leaves its own scrolls alone.
    var selfReported by remember { mutableStateOf<Pair<Int, Double>?>(null) }
    LaunchedEffect(state.pageIndex, state.reader.withinPageFraction, state.reader.mode) {
        if (selfReported == state.pageIndex to state.reader.withinPageFraction) return@LaunchedEffect
        selfReported = null
        programmatic = true
        listState.scrollToItem(state.pageIndex)
        val itemSize = snapshotFlow {
            listState.layoutInfo.visibleItemsInfo.firstOrNull { it.index == state.pageIndex }?.size ?: 0
        }.first { it > 0 }
        listState.scrollToItem(state.pageIndex, (state.reader.withinPageFraction * itemSize).roundToInt())
        delay(DominantPageTracker.SETTLE_MILLIS)
        programmatic = false
    }
    LaunchedEffect(listState, state.zoom.scale) {
        fun dominant(): DominantPage? {
            val info = listState.layoutInfo
            val start = info.viewportStartOffset
            val end = info.viewportEndOffset
            return DominantPageTracker.select(info.visibleItemsInfo.map { item ->
                val visible = (minOf(item.offset + item.size, end) - maxOf(item.offset, start)).coerceAtLeast(0)
                PageVisibility(item.index, visible, item.size, item.offset - start, end - start)
            })
        }
        fun report(dominant: DominantPage) {
            selfReported = dominant.pageIndex to dominant.withinPageFraction
            onScrollPage(dominant.pageIndex, dominant.withinPageFraction)
        }
        // While the finger or a fling moves the list, report each new dominant page straight away so the
        // view model renders the pages ahead before they reach the viewport. The exact fraction follows
        // once the scroll settles.
        var liveIndex = -1
        snapshotFlow { Triple(listState.isScrollInProgress, listState.firstVisibleItemIndex, listState.firstVisibleItemScrollOffset) }
            .collect { (scrolling, _, _) ->
                if (programmatic || state.zoom.scale != 1f) return@collect
                if (scrolling) {
                    userScrollArmed = true
                    val dominant = dominant() ?: return@collect
                    if (dominant.pageIndex != liveIndex) {
                        liveIndex = dominant.pageIndex
                        report(dominant)
                    }
                } else if (userScrollArmed) {
                    userScrollArmed = false
                    liveIndex = -1
                    dominant()?.let(::report)
                }
            }
    }
    // Pages that have not rendered yet take the proportions of the nearest page that has, so the list
    // does not reflow when their bitmaps arrive. Comic pages in one archive almost always share a size.
    val knownAspects = remember(state.reader.itemId, state.reader.fileSha256) { HashMap<Int, Float>() }
    state.pages.forEach { page ->
        val bitmap = page.bitmap.value
        knownAspects[page.pageIndex] = bitmap.width.toFloat() / bitmap.height.coerceAtLeast(1)
    }
    fun placeholderAspect(index: Int): Float = knownAspects[index]
        ?: knownAspects.minByOrNull { (known, _) -> abs(known - index) }?.value
        ?: DEFAULT_PAGE_ASPECT
    LazyColumn(
        state = listState,
        userScrollEnabled = state.zoom.scale == 1f,
        contentPadding = PaddingValues(vertical = 16.dp),
        modifier = Modifier.fillMaxSize().readerRegion(state.layout.contentRegions.first())
            .semantics { contentDescription = "${state.title}, scroll mode" },
    ) {
        items(count = state.pageCount, key = { it }) { index ->
            val page = rendered[index]
            if (page != null) {
                LeasedPageImage(
                    page.bitmap, index, state.pageCount, state.zoom,
                    Modifier.fillParentMaxWidth().aspectRatio(page.bitmap.value.width.toFloat() / page.bitmap.value.height.coerceAtLeast(1)),
                    onPhysicalLeft, onPhysicalRight, onZoom, onDoubleTapZoom, onPan, onToggleChrome,
                )
            } else {
                Box(
                    Modifier.fillParentMaxWidth().aspectRatio(placeholderAspect(index))
                        .semantics { contentDescription = "Page ${index + 1} of ${state.pageCount}" },
                    contentAlignment = Alignment.Center,
                ) {
                    CircularProgressIndicator(Modifier.size(24.dp), color = LocalContentColor.current.copy(alpha = .62f), strokeWidth = 2.dp)
                }
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun LeasedPageImage(
    bitmap: BitmapLease,
    pageIndex: Int,
    pageCount: Int,
    zoom: ReaderZoomState,
    modifier: Modifier,
    onPhysicalLeft: () -> Unit,
    onPhysicalRight: () -> Unit,
    onZoom: (Float) -> Unit,
    onDoubleTapZoom: () -> Unit,
    onPan: (Float, Float) -> Unit,
    onToggleChrome: () -> Unit,
) {
    val compositionLease = remember(bitmap) { bitmap.retain() }
    DisposableEffect(compositionLease) { onDispose { compositionLease.close() } }
    val density = LocalDensity.current.density
    val currentZoom by rememberUpdatedState(zoom)
    val layerPage by rememberUpdatedState(LocalTextLayer.current?.page(pageIndex))
    val onLookup by rememberUpdatedState(LocalOnLookup.current)
    val onCloseLookup by rememberUpdatedState(LocalOnCloseLookup.current)
    val lookup = LocalLookup.current
    val currentLookup by rememberUpdatedState(lookup)
    val showTextBoxes = LocalShowTextBoxes.current
    val marks = LocalPageMarks.current
    val look = LocalPageLook.current
    val onSelectText by rememberUpdatedState(LocalOnSelectText.current)
    val anchorState = LocalLookupAnchor.current
    val heldTurnTouch = LocalHeldTurnTouch.current
    val openBox = lookup?.takeIf { it.pageIndex == pageIndex }?.let { layerPage?.boxes?.getOrNull(it.boxIndex) }
    // The page publishes where its open box is drawn so the card can sit beside it. Positions are kept out
    // of composition state: scrolling updates the anchor every frame without recomposing the page.
    val lastCoordinates = remember { arrayOfNulls<LayoutCoordinates>(1) }
    fun publishAnchor() {
        val coordinates = lastCoordinates[0]?.takeIf { it.isAttached } ?: return
        val open = currentLookup?.takeIf { it.pageIndex == pageIndex } ?: return
        val textPage = layerPage ?: return
        val box = textPage.boxes.getOrNull(open.boxIndex) ?: return
        val drawn = compositionLease.value
        val z = currentZoom
        val rect = FitHitTest.viewRect(
            box, textPage, coordinates.size.width.toFloat(), coordinates.size.height.toFloat(),
            drawn.width.toFloat(), drawn.height.toFloat(), z.scale, z.panXFraction, z.panYFraction,
        ) ?: return
        val origin = coordinates.localToRoot(Offset.Zero)
        anchorState.value = LookupAnchor(pageIndex, open.boxIndex, Rect(origin.x + rect.left, origin.y + rect.top, origin.x + rect.right, origin.y + rect.bottom))
    }
    SideEffect { publishAnchor() }
    DisposableEffect(pageIndex) {
        onDispose { if (anchorState.value?.pageIndex == pageIndex) anchorState.value = null }
    }
    val transform = rememberTransformableState { zoomChange, panChange, _ ->
        onZoom(currentZoom.scale * zoomChange)
        if (currentZoom.scale > 1f) onPan(panChange.x, panChange.y)
    }
    // A tap on either side third turns the page the moment the finger lifts. Waiting to see whether a
    // second tap follows, as the tap detector must for a double tap, made every turn start late.
    // When this page last settled a touch itself (a side tap or a drag), so the tap detector's later
    // verdict on the same touch is dropped.
    val lastSideTurn = remember { longArrayOf(0L) }
    // The turn zones are thirds of the whole screen, not of one page: with two pages up, the left third
    // goes back and the right third goes on, wherever the page edges fall.
    fun screenSide(offset: Offset, width: Float): Int {
        val coordinates = lastCoordinates[0]?.takeIf { it.isAttached }
        val x = coordinates?.localToRoot(offset)?.x ?: offset.x
        val screenWidth = coordinates?.findRootCoordinates()?.size?.width?.toFloat()?.takeIf { it > 0f } ?: width
        return when {
            x < screenWidth * .34f -> -1
            x > screenWidth * .66f -> 1
            else -> 0
        }
    }
    fun sideTurn(offset: Offset, width: Float, height: Float): Int {
        val z = currentZoom
        if (z.scale != 1f || currentLookup != null) return 0
        val side = screenSide(offset, width).also { if (it == 0) return 0 }
        layerPage?.let { textPage ->
            val drawn = compositionLease.value
            FitHitTest.pageFractions(offset.x, offset.y, width, height, drawn.width.toFloat(), drawn.height.toFloat(), z.scale, z.panXFraction, z.panYFraction)
                ?.let { (fx, fy) -> textPage.hitTest(fx, fy) }
                ?.let { return 0 }
        }
        return side
    }
    Box(
        modifier.transformable(transform, canPan = { currentZoom.scale > 1f })
            .pointerInput(Unit) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    val start = down.position
                    val gestureZoom = currentZoom
                    val startedAtLeft = gestureZoom.panXFraction >= .98f
                    val startedAtRight = gestureZoom.panXFraction <= -.98f
                    var last = start
                    var lastTime = down.uptimeMillis
                    var farthest = 0f
                    var pinched = false
                    var cancelled = false
                    do {
                        // Watched on the way down, before the tap detector can take the lift for itself:
                        // here a lift that arrives already consumed can only be a cancelled touch.
                        val event = awaitPointerEvent(PointerEventPass.Initial)
                        pinched = pinched || event.changes.count { it.pressed } > 1
                        event.changes.firstOrNull()?.let {
                            last = it.position
                            lastTime = it.uptimeMillis
                            farthest = maxOf(farthest, (it.position - start).getDistance())
                        }
                        if (event.changes.none { it.pressed } && event.changes.all { it.isConsumed }) cancelled = true
                    } while (!cancelled && event.changes.any { it.pressed })
                    // The reader's held turn took this touch: it has already turned the page or put it back.
                    if (heldTurnTouch[0] == down.uptimeMillis) return@awaitEachGesture
                    val tapped = !pinched && !cancelled && farthest <= viewConfiguration.touchSlop && lastTime - down.uptimeMillis < viewConfiguration.longPressTimeoutMillis
                    val side = if (tapped) sideTurn(start, size.width.toFloat(), size.height.toFloat()) else 0
                    if (side != 0) {
                        lastSideTurn[0] = android.os.SystemClock.uptimeMillis()
                        if (side < 0) onPhysicalLeft() else onPhysicalRight()
                        return@awaitEachGesture
                    }
                    // The tap detector has no touch slop: it reads a quick swipe as a tap where the finger
                    // lifted. A touch that travelled is a drag and nothing else.
                    if (farthest > viewConfiguration.touchSlop) lastSideTurn[0] = android.os.SystemClock.uptimeMillis()
                    when (ReaderInteraction.arbitrate(ReaderDrag(last.x - start.x, last.y - start.y, density, gestureZoom.scale, startedAtLeft, startedAtRight, pinched, cancelled))) {
                        ReaderGestureResult.PHYSICAL_LEFT -> { if (gestureZoom.scale > 1f) onZoom(1f); onPhysicalLeft() }
                        ReaderGestureResult.PHYSICAL_RIGHT -> { if (gestureZoom.scale > 1f) onZoom(1f); onPhysicalRight() }
                        else -> Unit
                    }
                }
            }
            .pointerInput(Unit) {
                detectTapGestures(
                    // A tap that already turned the page is not also a zoom or a second turn.
                    onDoubleTap = {
                        if (android.os.SystemClock.uptimeMillis() - lastSideTurn[0] > viewConfiguration.doubleTapTimeoutMillis + 250) onDoubleTapZoom()
                    },
                    // A long press on a PDF picks the paragraph under the finger so it can be copied.
                    onLongPress = { offset ->
                        val select = onSelectText ?: return@detectTapGestures
                        val drawn = compositionLease.value
                        val z = currentZoom
                        FitHitTest.pageFractions(
                            offset.x, offset.y, size.width.toFloat(), size.height.toFloat(),
                            drawn.width.toFloat(), drawn.height.toFloat(), z.scale, z.panXFraction, z.panYFraction,
                        )?.let { (fx, fy) -> select(pageIndex, fx, fy) }
                    },
                    onTap = { offset ->
                        if (android.os.SystemClock.uptimeMillis() - lastSideTurn[0] <= viewConfiguration.doubleTapTimeoutMillis + 250) return@detectTapGestures
                        // A tap on an OCR text box opens or moves the lookup at any zoom; the page is drawn with
                        // ContentScale.Fit and then zoomed about its centre, so undo both before hit testing.
                        layerPage?.let { textPage ->
                            val drawn = compositionLease.value
                            val z = currentZoom
                            FitHitTest.pageFractions(
                                offset.x, offset.y, size.width.toFloat(), size.height.toFloat(),
                                drawn.width.toFloat(), drawn.height.toFloat(), z.scale, z.panXFraction, z.panYFraction,
                            )
                                ?.let { (fx, fy) -> textPage.hitTest(fx, fy) }
                                ?.let { box -> onLookup(pageIndex, textPage.indexOf(box)); return@detectTapGestures }
                        }
                        // While a card is open a miss only closes it. Page turns wait until the reader is clear.
                        if (currentLookup != null) {
                            onCloseLookup()
                            return@detectTapGestures
                        }
                        if (currentZoom.scale > 1f) return@detectTapGestures
                        when (screenSide(offset, size.width.toFloat())) {
                            -1 -> onPhysicalLeft()
                            1 -> onPhysicalRight()
                            else -> onToggleChrome()
                        }
                    },
                )
            }
            .clip(RoundedCornerShape(2.dp))
            .onGloballyPositioned { coordinates -> lastCoordinates[0] = coordinates; publishAnchor() }
            .drawWithContent {
                drawContent()
                val drawnPage = compositionLease.value
                fun mark(rects: List<PageRect>, color: Color, alpha: Float) {
                    rects.forEach { rect ->
                        val r = FitHitTest.viewRect(
                            rect.left, rect.top, rect.right, rect.bottom, size.width, size.height,
                            drawnPage.width.toFloat(), drawnPage.height.toFloat(), zoom.scale, zoom.panXFraction, zoom.panYFraction,
                        ) ?: return@forEach
                        val pad = 1.5.dp.toPx()
                        drawRoundRect(color.copy(alpha = alpha), Offset(r.left - pad, r.top - pad), Size(r.width + 2 * pad, r.height + 2 * pad), CornerRadius(3.dp.toPx()))
                    }
                }
                marks.selection?.takeIf { it.pageIndex == pageIndex }?.let { mark(it.rects, BoxHighlight, .28f) }
                marks.matches[pageIndex]?.let { mark(it, SearchMatch, .34f) }
                marks.currentMatch?.takeIf { it.first == pageIndex }?.let { mark(it.second, SearchCurrent, .5f) }
                val textPage = layerPage ?: return@drawWithContent
                if (!showTextBoxes && openBox == null) return@drawWithContent
                val drawn = compositionLease.value
                fun rectOf(box: TextBox): ViewRect? = FitHitTest.viewRect(
                    box, textPage, size.width, size.height, drawn.width.toFloat(), drawn.height.toFloat(),
                    zoom.scale, zoom.panXFraction, zoom.panYFraction,
                )
                val pad = 3.dp.toPx()
                val radius = CornerRadius(6.dp.toPx())
                if (showTextBoxes) {
                    textPage.boxes.forEach { box ->
                        if (box.id == openBox?.id) return@forEach
                        val r = rectOf(box) ?: return@forEach
                        drawRoundRect(BoxOutline, Offset(r.left - pad, r.top - pad), Size(r.width + 2 * pad, r.height + 2 * pad), radius, style = Stroke(1.dp.toPx()))
                    }
                }
                openBox?.let { box ->
                    val r = rectOf(box) ?: return@let
                    val topLeft = Offset(r.left - pad, r.top - pad)
                    val boxSize = Size(r.width + 2 * pad, r.height + 2 * pad)
                    drawRoundRect(BoxHighlight.copy(alpha = .14f), topLeft, boxSize, radius)
                    drawRoundRect(BoxHighlight, topLeft, boxSize, radius, style = Stroke(2.dp.toPx()))
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        Image(
            bitmap = compositionLease.value.asImageBitmap(),
            contentDescription = "Page ${pageIndex + 1} of $pageCount",
            contentScale = ContentScale.Fit,
            colorFilter = remember(compositionLease, look) { look.filterFor(compositionLease.value) },
            modifier = Modifier.fillMaxSize().graphicsLayer {
                scaleX = zoom.scale
                scaleY = zoom.scale
                translationX = zoom.panXFraction * (zoom.scale - 1f) * size.width / 2
                translationY = zoom.panYFraction * (zoom.scale - 1f) * size.height / 2
                clip = true
            }.drawWithContent {
                drawContent()
                // In a dark theme, photos and figures go back on the right way round, dimmed.
                val pictures = look.picturesFor(compositionLease.value)
                if (pictures.isEmpty()) return@drawWithContent
                val image = compositionLease.value
                val fit = minOf(size.width / image.width, size.height / image.height)
                val width = image.width * fit; val height = image.height * fit
                val left = (size.width - width) / 2f; val top = (size.height - height) / 2f
                val bitmap = image.asImageBitmap()
                pictures.forEach { area ->
                    val src = androidx.compose.ui.unit.IntOffset((area.left * image.width).toInt(), (area.top * image.height).toInt())
                    val srcSize = androidx.compose.ui.unit.IntSize(((area.right - area.left) * image.width).toInt(), ((area.bottom - area.top) * image.height).toInt())
                    drawImage(
                        bitmap, srcOffset = src, srcSize = srcSize,
                        dstOffset = androidx.compose.ui.unit.IntOffset((left + area.left * width).toInt(), (top + area.top * height).toInt()),
                        dstSize = androidx.compose.ui.unit.IntSize(((area.right - area.left) * width).toInt(), ((area.bottom - area.top) * height).toInt()),
                        colorFilter = PictureDim,
                    )
                }
            },
        )
    }
}

private fun progressText(page: NativeReaderUiState.Page): String {
    val share = if (page.pageCount > 1) page.pageIndex.toFloat() / (page.pageCount - 1) else 1f
    return String.format(java.util.Locale.ROOT, "%.1f%%", share * 100)
}

/**
 * The strip above the bar: the time, where the reader is, and a slider through the whole document.
 * While the slider is dragged the label shows where it would land; the reader moves on release.
 */
@Composable
private fun PlaceStrip(page: NativeReaderUiState.Page, section: String?, onGoToPage: (Int) -> Unit, container: Color, content: Color) {
    val context = LocalContext.current
    fun now() = android.text.format.DateFormat.getTimeFormat(context).format(java.util.Date())
    var time by remember { mutableStateOf(now()) }
    LaunchedEffect(Unit) {
        while (true) {
            delay(60_000L - (System.currentTimeMillis() % 60_000L))
            time = now()
        }
    }
    var dragTarget by remember(page.reader.itemId) { mutableStateOf<Int?>(null) }
    val shownPage = dragTarget ?: page.pageIndex
    val rightToLeft = page.reader.resolvedDirection == ReadingDirection.RTL
    Surface(color = container, contentColor = content, modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 10.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(
                    "$time · ${section ?: page.title}", style = MaterialTheme.typography.labelMedium, maxLines = 1,
                    overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).padding(end = 12.dp),
                )
                val share = if (page.pageCount > 1) shownPage.toFloat() / (page.pageCount - 1) else 1f
                Text(
                    "${shownPage + 1} of ${page.pageCount} · ${String.format(java.util.Locale.ROOT, "%.1f%%", share * 100)}",
                    style = MaterialTheme.typography.labelMedium, maxLines = 1,
                    modifier = Modifier.semantics { contentDescription = "At page ${shownPage + 1} of ${page.pageCount}" },
                )
            }
            ReaderPlaceSlider(
                value = page.pageIndex, last = page.pageCount - 1, rightToLeft = rightToLeft,
                enabled = page.zoom.scale == 1f, onPreview = { dragTarget = it }, onCommit = onGoToPage,
            )
        }
    }
}

/** The search bar both readers share (see ReaderSearchPanel), listing this document's pages. */
@Composable
private fun SearchOverlay(search: ReaderSearchState, extras: ReaderExtras) {
    val results = remember(search.hits) { search.hits.map { ReaderSearchResult("Page ${it.page + 1}", it.snippet) } }
    ReaderSearchPanel(
        query = search.query,
        searching = search.searching,
        results = results,
        current = search.current,
        message = search.message,
        placeholder = "Search this document",
        onClose = extras.onCloseSearch,
        onSearch = extras.onSearch,
        onResult = extras.onSearchHit,
        onStep = extras.onStepSearch,
    )
}

/** A PDF's table of contents. It opens scrolled to the section being read. */
@Composable
private fun ContentsDialog(outline: List<PdfOutlineItem>, currentPage: Int, onDismiss: () -> Unit, onSelect: (Int) -> Unit) {
    val current = outline.indexOfLast { it.page <= currentPage }
    val listState = rememberLazyListState((current - 2).coerceAtLeast(0))
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Contents") },
        text = {
            LazyColumn(Modifier.heightIn(max = 480.dp), state = listState) {
                itemsIndexed(outline) { index, entry ->
                    Row(
                        Modifier.fillMaxWidth().clickable { onSelect(entry.page) }
                            .padding(start = (entry.level.coerceAtMost(4) * 14).dp, top = 10.dp, bottom = 10.dp)
                            .semantics { selected = index == current },
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Text(
                            entry.title, Modifier.weight(1f), maxLines = 2, overflow = TextOverflow.Ellipsis,
                            style = if (entry.level == 0) MaterialTheme.typography.bodyLarge else MaterialTheme.typography.bodyMedium,
                            fontWeight = if (index == current) FontWeight.SemiBold else null,
                            color = if (index == current) MaterialTheme.colorScheme.primary else Color.Unspecified,
                        )
                        Text("${entry.page + 1}", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Close") } },
    )
}

/** The Display panel's settings: how this document is shown. Only what the document supports appears. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DisplayPanel(
    page: NativeReaderUiState.Page,
    onReflow: (() -> Unit)?,
    onMode: (ReaderMode) -> Unit,
    onPages: (PageSpread) -> Unit,
    onDirection: (ReadingDirection) -> Unit,
    onZoom: (Float) -> Unit,
    animateTurns: Boolean,
    turnAnimationLocked: Boolean,
    onTurnAnimation: (Boolean) -> Unit,
    pageNumber: Boolean,
    onPageNumber: (Boolean) -> Unit,
    hasTextLayer: Boolean,
    showTextBoxes: Boolean,
    onShowTextBoxes: (Boolean) -> Unit,
) {
    val activity = LocalActivity.current
    var rotationPreference by remember(activity) {
        mutableStateOf(activity?.let(DisplayRotationPreferences::read) ?: DisplayRotationPreference.FOLLOW_ANDROID)
    }
    Column(
        Modifier.fillMaxWidth().heightIn(max = 440.dp).verticalScroll(rememberScrollState()).padding(start = 20.dp, end = 20.dp, bottom = 12.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
            run {
                AppThemeGroup()
                onReflow?.let { open -> ReadingLayoutGroup(reflowed = false, onOriginal = {}, onReflowed = open) }
                ReaderControlGroup("Page layout") {
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        ReaderMode.entries.forEach { mode ->
                            val label = when (mode) {
                                // Scroll, not Vertical: in the text reader Vertical means Japanese vertical text.
                                ReaderMode.SCROLL -> "Scroll"
                                ReaderMode.PAGE -> "Page"
                                ReaderMode.MANGA -> "Manga"
                            }
                            FilterChip(
                                selected = page.reader.mode == mode,
                                onClick = { onMode(mode) },
                                label = { Text(label) },
                                modifier = Modifier.semantics { selected = page.reader.mode == mode; role = Role.RadioButton },
                            )
                        }
                    }
                    // How many pages share the screen. Shown only where two could: never in Scroll, and not
                    // on a screen too narrow for two pages side by side.
                    if (page.reader.mode != ReaderMode.SCROLL && page.layout.canShowTwo) {
                        ReaderPagesChoice(page.layout.pages, onPages)
                    }
                    if (page.reader.mode == ReaderMode.MANGA) {
                        Text("Manga reads right to left.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    } else {
                        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            listOf(ReadingDirection.LTR to "Left to right", ReadingDirection.RTL to "Right to left").forEach { (direction, label) ->
                                FilterChip(
                                    selected = page.reader.resolvedDirection == direction,
                                    onClick = { onDirection(direction) },
                                    label = { Text(label) },
                                    modifier = Modifier.semantics {
                                        selected = page.reader.resolvedDirection == direction
                                        role = Role.RadioButton
                                        contentDescription = "Reading direction $label"
                                    },
                                )
                            }
                        }
                    }
                }
                ReaderControlGroup("Page view") {
                    SettingStepper(
                        label = "Zoom",
                        value = "${(page.zoom.scale * 100).roundToInt()}%",
                        decreaseEnabled = page.zoom.scale > 1f,
                        increaseEnabled = page.zoom.scale < ReaderInteraction.MAX_SCALE,
                        onDecrease = { onZoom(page.zoom.scale / 1.5f) },
                        onIncrease = { onZoom(page.zoom.scale * 1.5f) },
                        decreaseDescription = "Zoom out", increaseDescription = "Zoom in",
                    )
                    if (page.reader.mode != ReaderMode.SCROLL) {
                        ReaderSwitchRow(
                            "Page-turn animation", animateTurns && !turnAnimationLocked, onTurnAnimation,
                            subtitle = if (turnAnimationLocked) "E-ink always uses static turns" else if (animateTurns) "On" else "Off",
                            enabled = !turnAnimationLocked,
                        )
                    }
                    ReaderPageNumberSwitch(pageNumber, onPageNumber)
                }
                ReaderControlGroup("Screen rotation") {
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        DisplayRotationPreference.entries.forEach { preference ->
                            FilterChip(
                                selected = rotationPreference == preference,
                                onClick = {
                                    activity?.let { DisplayRotationPreferences.writeAndApply(it, preference) }
                                    rotationPreference = preference
                                },
                                label = { Text(preference.label) },
                                modifier = Modifier.semantics { selected = rotationPreference == preference; role = Role.RadioButton },
                            )
                        }
                    }
                }
                if (hasTextLayer) {
                    ReaderControlGroup("Text lookup") {
                        FilterChip(
                            selected = showTextBoxes,
                            onClick = { onShowTextBoxes(!showTextBoxes) },
                            label = { Text("Outline text boxes") },
                            modifier = Modifier.semantics { selected = showTextBoxes; role = Role.Checkbox },
                        )
                        Text(
                            "Tap a speech bubble to see its reading and glosses. Tap a word in the card for its meaning.",
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
    }
}

@Composable
private fun DownloadPanel(state: NativeReaderUiState.DownloadRequired, onDownload: () -> Unit) {
    Box(Modifier.fillMaxSize().padding(24.dp), contentAlignment = Alignment.Center) {
        Surface(
            modifier = Modifier.fillMaxWidth().sizeIn(maxWidth = 520.dp)
                .semantics { contentDescription = "PDF download required" },
            color = MaterialTheme.colorScheme.surfaceContainerHigh,
            contentColor = MaterialTheme.colorScheme.onSurface,
            shape = RoundedCornerShape(20.dp),
        ) {
            Column(Modifier.padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
                Text(state.title, style = MaterialTheme.typography.titleLarge, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Text(
                    if (state.status in setOf("QUEUED", "DOWNLOADING", "VERIFYING")) "Saving ${state.fileName} to this device so it reads offline."
                    else "Download ${state.fileName} to read it offline.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Text(formatBytes(state.expectedBytes), style = MaterialTheme.typography.labelLarge)
                when (state.status) {
                    "QUEUED" -> Text("Waiting to download")
                    "DOWNLOADING" -> {
                        Text("Downloading ${(state.progress.coerceIn(0f, 1f) * 100).roundToInt()}%")
                        LinearProgressIndicator(progress = { state.progress.coerceIn(0f, 1f) }, modifier = Modifier.fillMaxWidth())
                    }
                    "VERIFYING" -> Text("Verifying download")
                    "ERROR" -> Text(state.error ?: "Download failed", color = MaterialTheme.colorScheme.error)
                }
                if (state.status !in setOf("QUEUED", "DOWNLOADING", "VERIFYING")) {
                    Button(onClick = onDownload, modifier = Modifier.sizeIn(minHeight = 48.dp)) {
                        Text(if (state.status == "ERROR") "Retry download" else "Download")
                    }
                }
            }
        }
    }
}

private fun formatBytes(bytes: Long): String = when {
    bytes >= 1024L * 1024 * 1024 -> "%.1f GiB".format(bytes / (1024.0 * 1024 * 1024))
    bytes >= 1024L * 1024 -> "%.1f MiB".format(bytes / (1024.0 * 1024))
    bytes >= 1024 -> "%.1f KiB".format(bytes / 1024.0)
    else -> "$bytes bytes"
}

@Composable
private fun ErrorPanel(state: NativeReaderUiState.Error, onRetry: () -> Unit) {
    Box(Modifier.fillMaxSize().padding(24.dp), contentAlignment = Alignment.Center) {
        Surface(
            modifier = Modifier.fillMaxWidth().sizeIn(maxWidth = 520.dp).semantics { contentDescription = "Reader error" },
            color = MaterialTheme.colorScheme.surfaceContainerHigh,
            contentColor = MaterialTheme.colorScheme.onSurface,
            shape = RoundedCornerShape(20.dp),
        ) {
            Column(Modifier.padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
                state.failedPageIndex?.let { Text("Page ${it + 1} of ${state.pageCount}", style = MaterialTheme.typography.titleMedium) }
                Text(state.message, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (state.retryable) Button(onClick = onRetry, modifier = Modifier.sizeIn(minHeight = 48.dp)) { Text("Try again") }
            }
        }
    }
}

private fun Modifier.readerRegion(region: ReaderRect): Modifier = layout { measurable, constraints ->
    val width = region.width.coerceAtLeast(1)
    val height = region.height.coerceAtLeast(1)
    val placeable = measurable.measure(constraints.copy(minWidth = width, maxWidth = width, minHeight = height, maxHeight = height))
    layout(constraints.maxWidth, constraints.maxHeight) { placeable.place(region.left, region.top) }
}
