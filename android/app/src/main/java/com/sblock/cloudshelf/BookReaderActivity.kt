package com.sblock.cloudshelf

import com.sblock.cloudshelf.ui.theme.applySavedWindowTheme
import com.sblock.cloudshelf.ui.chrome.openShelf
import androidx.compose.material.icons.automirrored.outlined.Toc
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.view.GestureDetector
import android.view.KeyEvent as AndroidKeyEvent
import android.view.MotionEvent
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.MenuBook
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Headphones
import androidx.compose.material.icons.filled.Image
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Replay10
import androidx.compose.material.icons.filled.Forward10
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Speed
import androidx.compose.material.icons.filled.Tune
import androidx.compose.ui.Alignment
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.view.WindowCompat
import androidx.core.view.doOnLayout
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.lifecycleScope
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import androidx.room.withTransaction
import coil.Coil
import coil.compose.AsyncImage
import coil.request.ImageRequest
import com.sblock.cloudshelf.data.api.CloudShelfApiException
import com.sblock.cloudshelf.data.api.RemoteBookIllustrations
import com.sblock.cloudshelf.data.api.RemoteBookNarration
import com.sblock.cloudshelf.data.api.RemoteBookNarrationChapter
import com.sblock.cloudshelf.feature.reader.PdfPageMap
import com.sblock.cloudshelf.feature.reader.PdfView
import com.sblock.cloudshelf.feature.reader.ReaderControlGroup
import com.sblock.cloudshelf.feature.reader.ReaderEngine
import com.sblock.cloudshelf.feature.reader.ReaderLauncher
import com.sblock.cloudshelf.feature.reader.ReaderSheetHeader
import com.sblock.cloudshelf.feature.reader.ReadingLayoutGroup
import com.sblock.cloudshelf.feature.reader.AppThemeGroup
import com.sblock.cloudshelf.feature.reader.SettingStepper
import com.sblock.cloudshelf.feature.books.HORIZONTAL_PAGE_FILL_SCRIPT
import com.sblock.cloudshelf.feature.books.horizontalPagePitch
import com.sblock.cloudshelf.feature.books.BookDownloadWorker
import com.sblock.cloudshelf.feature.books.BookNarrationService
import com.sblock.cloudshelf.feature.books.BookOfflinePackageStore
import com.sblock.cloudshelf.feature.books.BookStorage
import com.sblock.cloudshelf.feature.books.BookPageView
import com.sblock.cloudshelf.feature.books.BookSearchHit
import com.sblock.cloudshelf.feature.books.BookSearchIndex
import com.sblock.cloudshelf.feature.reader.ReaderSearchPanel
import com.sblock.cloudshelf.feature.reader.ReaderSearchResult
import com.sblock.cloudshelf.feature.reader.SearchText
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.flowOn
import com.sblock.cloudshelf.feature.books.bookPageCount
import com.sblock.cloudshelf.feature.books.bookProgress
import com.sblock.cloudshelf.feature.books.pagesBeforeChapter
import com.sblock.cloudshelf.feature.books.chapterTextWeight
import com.sblock.cloudshelf.feature.books.narrationPlaybackSpeeds
import com.sblock.cloudshelf.feature.books.normalizedNarrationPlaybackSpeed
import com.sblock.cloudshelf.feature.books.steppedNarrationPlaybackSpeed
import com.sblock.cloudshelf.feature.books.pageIndexForFraction
import com.sblock.cloudshelf.feature.books.settledPageFraction
import com.sblock.cloudshelf.feature.books.pageSwipeDirection
import com.sblock.cloudshelf.feature.books.turnTargetPageNumber
import com.sblock.cloudshelf.feature.books.logicalForwardForPhysicalLeft
import com.sblock.cloudshelf.feature.books.logicalPageTurnForTap
import com.sblock.cloudshelf.feature.books.PageLayout
import com.sblock.cloudshelf.feature.books.PageLayoutStability
import com.sblock.cloudshelf.feature.books.ReaderFont
import com.sblock.cloudshelf.feature.books.ReaderLayoutPreferences
import com.sblock.cloudshelf.feature.books.ReaderLayoutSelection
import com.sblock.cloudshelf.feature.books.ResolvedReaderLayout
import com.sblock.cloudshelf.feature.books.ReaderPreferences
import com.sblock.cloudshelf.feature.books.ReaderSettings
import com.sblock.cloudshelf.feature.books.PageProgression
import com.sblock.cloudshelf.feature.books.resolveReaderLayout
import com.sblock.cloudshelf.feature.books.RsvpReaderScreen
import com.sblock.cloudshelf.feature.books.RsvpToken
import com.sblock.cloudshelf.feature.books.RsvpWindow
import com.sblock.cloudshelf.feature.books.RSVP_WPM_STEP
import com.sblock.cloudshelf.feature.books.decodeRsvpInstallResult
import com.sblock.cloudshelf.feature.books.decodeRsvpWindow
import com.sblock.cloudshelf.feature.books.finitePageFraction
import com.sblock.cloudshelf.feature.books.rsvpDisplayMillis
import com.sblock.cloudshelf.feature.books.SharedReaderScript
import com.sblock.cloudshelf.feature.books.rsvpInstallScript
import com.sblock.cloudshelf.feature.books.rsvpNarrationPosition
import com.sblock.cloudshelf.feature.books.rsvpWindowScript
import com.sblock.cloudshelf.feature.books.EpubArchive
import com.sblock.cloudshelf.feature.books.readableEpubHtml
import com.sblock.cloudshelf.feature.books.bookPagePosition
import com.sblock.cloudshelf.feature.books.textPagesOnScreen
import com.sblock.cloudshelf.feature.comics.reader.PageSpread
import com.sblock.cloudshelf.feature.comics.reader.data.ReaderLayoutSettings
import com.sblock.cloudshelf.feature.reader.ReaderPageNumber
import com.sblock.cloudshelf.feature.reader.ReaderPageNumberSwitch
import com.sblock.cloudshelf.feature.reader.ReaderPagesChoice
import com.sblock.cloudshelf.feature.reader.ReaderPlaceSlider
import com.sblock.cloudshelf.feature.reader.ReaderSelectionCard
import com.sblock.cloudshelf.feature.reader.ReaderSwitchRow
import com.sblock.cloudshelf.feature.reader.ZoomedImage
import com.sblock.cloudshelf.ui.detail.RotatableCaseArtwork
import com.sblock.cloudshelf.ui.theme.AppTheme
import com.sblock.cloudshelf.ui.theme.AppThemeSetting
import com.sblock.cloudshelf.ui.theme.AppThemeStore
import com.sblock.cloudshelf.ui.theme.CloudShelfTheme
import java.io.ByteArrayInputStream
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

private enum class ReaderFeatureLoadState { UNAVAILABLE, LOADING, READY, FAILED }

internal data class VisibleNarrationWords(val first: Int, val last: Int)

internal data class IllustrationCountdown(val remainingMs: Long, val progress: Float, val complete: Boolean)

internal fun illustrationCountdown(positionMs: Long, imageTimesMs: List<Long>): IllustrationCountdown? {
    if (imageTimesMs.isEmpty() || imageTimesMs.zipWithNext().any { (left, right) -> left >= right }) return null
    val position = positionMs.coerceAtLeast(0)
    val nextIndex = imageTimesMs.indexOfFirst { it > position }
    if (nextIndex < 0) return IllustrationCountdown(0, 1f, complete = true)
    val start = if (nextIndex == 0) 0L else imageTimesMs[nextIndex - 1]
    val end = imageTimesMs[nextIndex]
    val progress = ((position - start).coerceAtLeast(0).toDouble() / (end - start).coerceAtLeast(1)).toFloat().coerceIn(0f, 1f)
    return IllustrationCountdown((end - position).coerceAtLeast(0), progress, complete = false)
}

internal fun decodeVisibleNarrationWords(result: String?): VisibleNarrationWords? {
    val match = Regex("""^\s*\"?(\d+):(\d+)\"?\s*$""").matchEntire(result.orEmpty()) ?: return null
    val first = match.groupValues[1].toIntOrNull() ?: return null
    val last = match.groupValues[2].toIntOrNull() ?: return null
    return VisibleNarrationWords(first, last).takeIf { it.first <= it.last }
}

private const val READER_LOG = "CloudShelfReader"
private const val SETTLE_FRAME_TIMEOUT_MS = 1500L

internal fun decodeNarrationPage(result: String?, lastPage: Int): Int? =
    result?.trim()?.removeSurrounding("\"")?.toIntOrNull()?.takeIf { it in 0..lastPage }

internal fun narrationTargetForVisibleWords(
    starts: LongArray,
    ends: LongArray,
    visible: VisibleNarrationWords,
    resumablePositionMs: Long?,
): Long? {
    if (starts.isEmpty() || starts.size != ends.size || visible.first !in starts.indices || visible.last !in starts.indices) return null
    val resumed = resumablePositionMs?.takeIf { it in starts[visible.first]..ends[visible.last] }
    return resumed ?: starts[visible.first]
}

/**
 * The text reader: reflowed text with the reader's own typography, for EPUBs and for the text edition
 * of a PDF (an EPUB the server rebuilds from the PDF's text). A PDF can switch to the page reader
 * ([ComicReaderActivity]) and back; both keep the same place, counted in PDF pages.
 * Publication scripts, file access, and network access remain blocked.
 */
class BookReaderActivity : ComponentActivity() {
    private var archive by mutableStateOf<EpubArchive?>(null)
    // Set when the book is a PDF's text edition: ties chapter positions to PDF pages.
    private var pdfPages by mutableStateOf<PdfPageMap?>(null)
    // The PDF page to open at, handed over by the page reader. Used once.
    private var launchPage: Int? = null
    private var wasStopped = false
    /**
     * The place as text: the count of characters before the first one on the page (see pageStart in
     * cloudshelf-reader.js). Unlike [restorePosition], a share of this screen's page count, it lands
     * another screen, font or fold on the same words. It holds while [restorePosition] is the value
     * it was taken with; any other navigation sets a new fraction and so drops it.
     */
    private data class TextPlace(val chapter: Int, val offset: Int, val pageIndex: Int, val lastPage: Int, val fraction: Float)
    private var textPlace: TextPlace? = null
    private var textPlaceRequest = 0
    private var catalogItem by mutableStateOf<com.sblock.cloudshelf.core.model.MediaItem?>(null)
    private var title by mutableStateOf("CloudShelf reader")
    private var loadingMessage by mutableStateOf("Getting your book ready")
    private var loadingDetail by mutableStateOf("Checking the offline copy…")
    private var loadingProgress by mutableStateOf<Float?>(null)
    private var error by mutableStateOf<String?>(null)
    private var chapter by mutableIntStateOf(0)
    private var readerSettings by mutableStateOf(ReaderSettings())
    private var readerLayoutSelection by mutableStateOf(ReaderLayoutSelection.BOOK_DEFAULT)
    private var readerLayout by mutableStateOf(ResolvedReaderLayout.HORIZONTAL)
    private var rotationPreference by mutableStateOf(DisplayRotationPreference.FOLLOW_ANDROID)
    @Volatile private var publicationSettings = ReaderSettings()
    @Volatile private var publicationLayout = ResolvedReaderLayout.HORIZONTAL
    private var showChapters by mutableStateOf(false)
    /** The Display panel is open above the bar. */
    private var showControls by mutableStateOf(false)
    /** The More panel is open above the bar. */
    private var showMore by mutableStateOf(false)
    // Untapped, the top of the page shows only its number, like a printed book. A tap brings the header bar.
    private var showHeader by mutableStateOf(false)
    // Search in the book: the bar's third place. Results come in chapter by chapter from a background search.
    private var searchOpen by mutableStateOf(false)
    private var searchQuery by mutableStateOf("")
    private var searching by mutableStateOf(false)
    private var searchHits by mutableStateOf<List<BookSearchHit>>(emptyList())
    private var searchCurrent by mutableIntStateOf(-1)
    private var searchMessage by mutableStateOf<String?>(null)
    private var searchJob: Job? = null
    private var searchIndex: BookSearchIndex? = null
    // The result to show once its chapter has loaded and settled.
    private var pendingSearchJump: BookSearchHit? = null
    private var webView: WebView? = null
    private var pageView: BookPageView? = null
    private var revision = ""
    private var itemId = ""
    private var narrationAudioSha256: String? = null
    private var activityTracker: com.sblock.cloudshelf.data.ActiveUseTracker? = null
    private var progressSession: com.sblock.cloudshelf.feature.sync.ProgressSession? = null
    private var narration by mutableStateOf<RemoteBookNarration?>(null)
    private var narrationLoadState by mutableStateOf(ReaderFeatureLoadState.UNAVAILABLE)
    private var illustrationLoadState by mutableStateOf(ReaderFeatureLoadState.UNAVAILABLE)
    private var narrationMessage by mutableStateOf<String?>(null)
    private var illustrationMessage by mutableStateOf<String?>(null)
    private var narrationPlaying by mutableStateOf(false)
    private var narrationStartPending by mutableStateOf(false)
    private var narrationStartGeneration = 0L
    private var readerFeatureGeneration = 0L
    private var narrationPositionMs by mutableLongStateOf(0L)
    private var narrationSpeed by mutableFloatStateOf(1f)
    private var illustrations by mutableStateOf<RemoteBookIllustrations?>(null)
    private var illustrationMode by mutableStateOf(false)
    private var requestedIllustrationMode = false
    private var restoredIllustrationMode: Boolean? = null
    private var rsvpMode by mutableStateOf(false)
    private var rsvpPlaying by mutableStateOf(false)
    private var rsvpListening by mutableStateOf(false)
    private var rsvpLoading by mutableStateOf(false)
    private var rsvpMessage by mutableStateOf<String?>(null)
    private var rsvpToken by mutableStateOf<RsvpToken?>(null)
    private var rsvpWindow by mutableStateOf<RsvpWindow?>(null)
    private var rsvpIndex by mutableIntStateOf(0)
    private var rsvpPendingIndex: Int? = null
    private var rsvpNarrationNeedsSeek = false
    private var rsvpRequestGeneration = 0L
    private var rsvpLastSyncedPage = -1
    private var restoredRsvpMode = false
    private var restoredRsvpListening = false
    private var restoredRsvpChapter = 0
    private var restoredRsvpIndex = 0
    private var illustrationTextView: WebView? = null
    private var illustrationNarrationMarkupReady = false
    private var lastIllustrationNarrationWord = -1
    private var lastIllustrationNarrationChapter = -1
    private var narrationController: MediaController? = null
    private var narrationControllerFuture: com.google.common.util.concurrent.ListenableFuture<MediaController>? = null
    private val narrationHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private val rsvpHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private val rsvpTick = Runnable { advanceRsvp(1, fromPlayback = true) }
    private var lastNarrationWord = -1
    private var lastNarrationChapter = -1
    private var narrationMarkupReady = false
    private var readerMovedSinceNarration = false
    private var resumeAudioPositionMs = 0L
    private val narrationTick = object : Runnable {
        override fun run() {
            updateNarrationPlayback()
            narrationHandler.postDelayed(this, if (rsvpMode && rsvpListening) 30 else 100)
        }
    }
    private var loadingPage = false
    private var documentReady = false
    private var navigationGeneration = 0L
    private var expectedUrl = ""
    private var restoreFragment = false
    // Last settled logical bookmark; never recompute it from a viewport mid-resize.
    private var restorePosition = 0f
    private var chapterWeights = emptyList<Long>()
    private var progress by mutableFloatStateOf(0f)
    private var currentPage by mutableIntStateOf(1)
    // The whole-book page a turn lands on, shown as the curl starts; currentPage waits for the turn to settle.
    private var turnPageNumber by mutableStateOf<Int?>(null)
    private var pendingTurnPageNumber: Int? = null
    private var chapterPages by mutableIntStateOf(1)
    // SHELF-17: page numbers count the whole book. Chapters laid out at this layout count their real pages, the
    // rest are estimated from their text (pagesBeforeChapter); saved per book and layout as chapters are read.
    private var chapterPageOffset by mutableIntStateOf(0)
    private var bookPages by mutableIntStateOf(1)
    private var measuredLayout = ""
    private val measuredChapterPages = mutableMapOf<Int, Int>()
    private val shownPage: Int get() = turnPageNumber ?: (chapterPageOffset + currentPage)
    private var reflowGeneration = 0
    private data class TurnOrigin(val chapter: Int, val page: Int, val fraction: Float)
    private var turnOrigin by mutableStateOf<TurnOrigin?>(null)
    private var restoringCancelledTurn = false
    private val positions by lazy { getSharedPreferences("epub_reader", MODE_PRIVATE) }
    private val layoutPreferences by lazy { ReaderLayoutPreferences(positions) }
    // The Pages setting. Books share one with the page reader (reader_pages_book), so a PDF keeps its
    // choice when it switches between its pages and its reflowed text.
    private val layoutSettings by lazy { ReaderLayoutSettings(getSharedPreferences("cloudshelf_settings", MODE_PRIVATE)) }
    private var textPages by mutableStateOf(PageSpread.AUTO)
    /** Pages on screen now: 1, or 2 facing pages. A turn, a page number and the place count whole screens. */
    private var textColumns by mutableIntStateOf(1)
    @Volatile private var publicationColumns = 1
    /** The screen is wide enough for two pages, so Display offers the Pages choice. */
    private var canShowTwoPages by mutableStateOf(false)
    /** The first chapter waits for the page's size, so it is laid out once with the right number of pages. */
    private var chapterLoadRequested = false
    /** The whole-book page the slider is being dragged to, while it is. */
    private var sliderTarget by mutableStateOf<Int?>(null)
    /** A paragraph picked with a long press: its text and where it is. */
    private data class SelectedParagraph(val text: String, val place: String, val page: Int)
    private var selectedParagraph by mutableStateOf<SelectedParagraph?>(null)
    /** A picture opened with a double tap, zoomable over the page. */
    private var zoomedImage by mutableStateOf<android.graphics.Bitmap?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        // The saved theme from the window's first frame: no flash of Android's colours on a cold start.
        applySavedWindowTheme()
        super.onCreate(savedInstanceState)
        rotationPreference = DisplayRotationPreferences.read(this)
        DisplayRotationPreferences.apply(this, rotationPreference)
        readerSettings = ReaderPreferences(positions).read(AppThemeStore.theme(this))
        publicationSettings = readerSettings
        textPages = layoutSettings.pages(book = true)
        narrationSpeed = normalizedNarrationPlaybackSpeed(positions.getFloat(NARRATION_SPEED_KEY, 1f))
        showControls = savedInstanceState?.getBoolean("showControls") ?: false
        showHeader = savedInstanceState?.getBoolean("showHeader") ?: false
        restoredIllustrationMode = savedInstanceState?.takeIf { it.containsKey("illustrationMode") }
            ?.getBoolean("illustrationMode")
        requestedIllustrationMode = restoredIllustrationMode ?: false
        restoredRsvpMode = savedInstanceState?.getBoolean("rsvpMode") ?: false
        restoredRsvpListening = savedInstanceState?.getBoolean("rsvpListening") ?: false
        restoredRsvpChapter = savedInstanceState?.getInt("rsvpChapter") ?: 0
        restoredRsvpIndex = savedInstanceState?.getInt("rsvpIndex") ?: 0
        launchPage = intent.getIntExtra(ReaderLauncher.EXTRA_PAGE, -1).takeIf { it >= 0 && savedInstanceState == null }
        applyReaderColors()
        updateSystemBars()
        connectNarrationController()
        // The page and the chrome around it wear the same app theme, and change in the same frame.
        setContent { CloudShelfTheme(theme = readerSettings.theme) { Reader() } }
        // A theme picked anywhere else (the shelf's More panel, the page reader) reaches this book too.
        lifecycleScope.launch { AppThemeStore.setting.collect { followAppTheme() } }
        loadBook()
    }

    private fun loadBook() {
        error = null
        narrationMessage = null
        illustrationMessage = null
        narration = null
        narrationLoadState = ReaderFeatureLoadState.UNAVAILABLE
        illustrationLoadState = ReaderFeatureLoadState.UNAVAILABLE
        narrationStartPending = false
        narrationStartGeneration++
        readerMovedSinceNarration = true
        illustrations = null
        catalogItem = null
        illustrationMode = false
        illustrationNarrationMarkupReady = false
        lastIllustrationNarrationWord = -1
        lastIllustrationNarrationChapter = -1
        loadingMessage = "Getting your book ready"
        loadingDetail = "Checking the offline copy…"
        loadingProgress = null
        lifecycleScope.launch {
            try {
                val app = application as CloudShelfApplication
                val id = intent.getStringExtra("itemId") ?: error("Book identifier is missing")
                itemId = id
                readerLayoutSelection = layoutPreferences.read(id)
                activityTracker = com.sblock.cloudshelf.data.ActiveUseTracker(app, id, com.sblock.cloudshelf.data.ActivityKind.READ).also {
                    if (lifecycle.currentState.isAtLeast(androidx.lifecycle.Lifecycle.State.STARTED)) it.start()
                }
                progressSession = app.progressSync.session()
                val item = app.repository.item(id).first() ?: error("Book is not in the local catalog; refresh CloudShelf")
                catalogItem = item
                title = item.title
                val file = item.primaryFile ?: error("Book file is missing")
                val isPdf = ReaderLauncher.isPdf(file)
                require(isPdf || ReaderLauncher.isEpub(file)) { "This reader opens EPUB and PDF books" }
                val local = if (isPdf) {
                    // A PDF reads here through its text edition. It is cached after the first fetch, so
                    // the text view then opens offline. The PDF's own download belongs to the page reader.
                    val store = app.pdfDocuments
                    // The server decides whether a PDF reads well reflowed. If it has changed its mind
                    // since this view was last used, go back to the pages instead of showing poor text.
                    val summary = kotlinx.coroutines.withTimeoutOrNull(3_000) { runCatching { store.refreshSummary(id, file.sha256) }.getOrNull() }
                        ?: store.cachedSummary(file.sha256)
                    if (summary != null && !summary.hasTextEdition) {
                        store.removeTextEdition(file.sha256)
                        ReaderLauncher.rememberPdfView(this@BookReaderActivity, id, PdfView.PAGES)
                        startActivity(ReaderLauncher.intent(this@BookReaderActivity, id, ReaderEngine.PAGES, launchPage))
                        finish()
                        return@launch
                    }
                    if (store.cachedTextEdition(file.sha256) == null) {
                        loadingMessage = "Preparing the text view"
                        loadingDetail = "Rebuilding this PDF's text for reading…"
                    } else {
                        loadingMessage = "Returning to your book"
                        loadingDetail = "Preparing your saved copy…"
                    }
                    store.textEdition(id, file.sha256) { downloaded ->
                        withContext(Dispatchers.Main.immediate) { loadingDetail = "${formatFileSize(downloaded)} downloaded" }
                    }
                } else {
                    if (file.localUri.isNullOrBlank()) {
                        loadingMessage = "Saving for offline reading"
                        loadingDetail = "Starting the secure download…"
                        loadingProgress = 0f
                    } else {
                        loadingMessage = "Returning to your book"
                        loadingDetail = "Preparing your saved copy…"
                    }
                    var lastReportedBytes = 0L
                    val progressStep = maxOf(256L * 1024, file.size / 100)
                    BookStorage(app).open(file) { downloaded ->
                        if (downloaded == file.size || downloaded - lastReportedBytes >= progressStep) {
                            lastReportedBytes = downloaded
                            withContext(Dispatchers.Main.immediate) {
                                loadingMessage = "Saving for offline reading"
                                loadingProgress = (downloaded.toDouble() / file.size).toFloat().coerceIn(0f, 1f)
                                loadingDetail = "${formatFileSize(downloaded)} of ${formatFileSize(file.size)} downloaded"
                            }
                        }
                    }
                }
                loadingMessage = "Getting your place ready"
                loadingDetail = "Laying out the first page…"
                loadingProgress = null
                val localUri = Uri.fromFile(local).toString()
                if (!isPdf && (file.localUri != localUri || item.downloadState != com.sblock.cloudshelf.core.model.DownloadState.CACHED)) {
                    app.database.withTransaction {
                        val dao = app.database.catalogDao()
                        val current = dao.files(id)
                        check(current.any { it.id == file.id && it.sha256.equals(file.sha256, true) && it.size == file.size }) {
                            "This book changed while downloading. Refresh the collection and reopen it."
                        }
                        dao.setLocalUri(file.id, localUri)
                        if (current.all { it.id == file.id || it.localUri != null }) dao.setDownloadState(id, "CACHED", 1f)
                    }
                }
                val opened = withContext(Dispatchers.IO) { EpubArchive(local) }
                readerLayout = resolveReaderLayout(readerLayoutSelection, opened.layoutHints)
                publicationLayout = readerLayout
                revision = file.sha256.lowercase()
                requestedIllustrationMode = restoredIllustrationMode
                    ?: positions.getBoolean("$revision.illustrationMode", false)
                chapterWeights = List(opened.chapters.size) { 1L }
                val pageMap = if (!isPdf) null else withContext(Dispatchers.IO) {
                    runCatching { PdfPageMap.parse(org.json.JSONObject(opened.read(PdfPageMap.PATH).toString(Charsets.UTF_8)), opened.chapters.size) }.getOrNull()
                }
                pdfPages = pageMap
                if (isPdf) ReaderLauncher.rememberPdfView(this@BookReaderActivity, id, PdfView.TEXT)
                // Another device's place is worth a short wait, and a longer one while this device has
                // never finished its first download: resuming before it arrives starts the book over.
                if (progressSession != null) {
                    val refresh = lifecycleScope.launch(Dispatchers.IO) { runCatching { app.progressSync.refresh() } }
                    withTimeoutOrNull(app.progressSync.resumeWaitMillis()) { refresh.join() }
                }
                val synced = withContext(Dispatchers.IO) { progressSession?.resolved(id, revision, "book")?.getJSONObject("locator") }
                if (pageMap != null) {
                    // A PDF's place is a PDF page, shared with the page reader and other devices. The exact
                    // spot saved on this device is kept while it is still on that page.
                    val localChapter = positions.getInt("$revision.chapter", 0).coerceIn(0, opened.chapters.lastIndex)
                    val localFraction = finitePageFraction(positions.getFloat("$revision.pageFraction", 0f))
                    val targetPage = launchPage ?: synced?.optInt("page")
                    launchPage = null
                    if (targetPage == null || pageMap.pageAt(localChapter, localFraction) == targetPage) {
                        chapter = localChapter
                        restorePosition = localFraction
                    } else {
                        val position = pageMap.positionOf(targetPage)
                        chapter = position.chapter.coerceIn(0, opened.chapters.lastIndex)
                        restorePosition = position.fraction
                    }
                } else {
                    chapter = (synced?.optInt("page") ?: positions.getInt("$revision.chapter", 0)).coerceIn(0, opened.chapters.lastIndex)
                    restorePosition = finitePageFraction((synced?.optDouble("fraction")?.toFloat())
                        ?: positions.getFloat("$revision.pageFraction", positions.getFloat("$revision.position", 0f)))
                    textPlace = synced?.optInt("offset", -1)?.takeIf { it >= 0 }?.let { TextPlace(chapter, it, -1, -1, restorePosition) }
                }
                if (restoredRsvpMode) chapter = restoredRsvpChapter.coerceIn(0, opened.chapters.lastIndex)
                if (restoredRsvpMode) {
                    rsvpMode = true
                    rsvpListening = restoredRsvpListening
                    rsvpLoading = true
                    rsvpPendingIndex = restoredRsvpIndex.coerceAtLeast(0)
                }
                resumeAudioPositionMs = synced?.takeIf { it.has("audioPositionMs") }
                    ?.optLong("audioPositionMs", 0L)?.coerceAtLeast(0L) ?: 0L
                narrationPositionMs = resumeAudioPositionMs
                positions.edit().putInt("$revision.chapter", chapter).putFloat("$revision.pageFraction", restorePosition).apply()
                archive = opened
                narrationAudioSha256 = item.files.firstOrNull { it.role == "narration" }?.sha256
                loadSecondaryBookData(app, narrationAudioSha256, id, file.sha256, local, opened)
                val hintKey = if (readerLayout.pageProgression == PageProgression.RTL) "swipeHintShown.rtl" else "swipeHintShown"
                if (!positions.getBoolean(hintKey, false)) {
                    val hint = if (readerLayout.pageProgression == PageProgression.RTL) {
                        "Swipe right for the next page, left for the previous page. Tap for controls."
                    } else {
                        "Swipe left for the next page, right for the previous page. Tap for controls."
                    }
                    Toast.makeText(this@BookReaderActivity, hint, Toast.LENGTH_LONG).show()
                    positions.edit().putBoolean(hintKey, true).apply()
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                error = failure.message ?: "Could not open this book"
            }
        }
    }

    private fun loadSecondaryBookData(
        app: CloudShelfApplication,
        audioSha256: String?,
        id: String,
        sourceSha256: String,
        local: java.io.File,
        opened: EpubArchive,
    ) {
        lifecycleScope.launch {
            val weights = runCatching { withContext(Dispatchers.IO) {
                EpubArchive(local).use { backgroundArchive ->
                    backgroundArchive.chapters.map { chapterTextWeight(backgroundArchive.read(it.path).toString(Charsets.UTF_8)) }
                }
            } }.getOrNull()
            if (archive === opened && weights?.size == opened.chapters.size) {
                chapterWeights = weights
                if (measuredLayout.isNotEmpty()) {
                    chapterPageOffset = pagesBeforeChapter(chapterWeights, measuredChapterPages, chapter)
                    bookPages = maxOf(bookPageCount(chapterWeights, measuredChapterPages), chapterPageOffset + chapterPages)
                }
                val fraction = pageView?.page?.pageFraction?.let(::finitePageFraction) ?: restorePosition
                progress = bookProgress(chapterWeights, chapter, fraction)
            }
        }
        if (audioSha256 != null) loadReaderFeatures(app, id, sourceSha256, audioSha256, opened)
        else lifecycleScope.launch(Dispatchers.IO) { BookOfflinePackageStore(app).remove(id) }
        lifecycleScope.launch(Dispatchers.IO) { runCatching { app.progressSync.refresh() } }
    }

    private fun loadReaderFeatures(
        app: CloudShelfApplication,
        id: String,
        sourceSha256: String,
        audioSha256: String,
        opened: EpubArchive,
    ) {
        val generation = ++readerFeatureGeneration
        narration = null
        illustrations = null
        narrationMessage = null
        illustrationMessage = null
        narrationLoadState = ReaderFeatureLoadState.LOADING
        illustrationLoadState = ReaderFeatureLoadState.LOADING
        lifecycleScope.launch {
            val offline = runCatching {
                BookOfflinePackageStore(app).load(id, sourceSha256, audioSha256)
            }.getOrNull()
            val narrationResult = offline?.let { Result.success(it.narration) }
                ?: runCatching { withContext(Dispatchers.IO) { app.bookNarration(id) } }
            if (archive !== opened || generation != readerFeatureGeneration) return@launch
            val loaded = narrationResult.getOrNull()?.takeIf {
                it.itemId == id && it.sourceSha256.equals(sourceSha256, true)
            }
            if (loaded == null) {
                narrationLoadState = ReaderFeatureLoadState.FAILED
                illustrationLoadState = ReaderFeatureLoadState.UNAVAILABLE
                narrationMessage = if (narrationResult.exceptionOrNull() != null) {
                    "Listening could not load. Check the connection and retry."
                } else {
                    "Listening metadata does not match this edition of the book."
                }
                return@launch
            }

            narration = loaded
            narrationLoadState = ReaderFeatureLoadState.READY
            if (resumeAudioPositionMs == 0L) {
                resumeAudioPositionMs = BookNarrationService.savedPosition(this@BookReaderActivity, id, loaded.audio.sha256) ?: 0L
                if (narrationPositionMs == 0L) narrationPositionMs = resumeAudioPositionMs
            }
            narrationController?.takeIf { it.currentMediaItem?.mediaId == id }?.let { controller ->
                controller.setPlaybackSpeed(narrationSpeed)
                if (controller.isPlaying) {
                    readerMovedSinceNarration = false
                    updateNarrationPlayback()
                }
            }
            // The first page can finish before narration metadata arrives. Install the
            // synchronized markup now instead of waiting for another chapter load.
            webView?.takeIf { documentReady && it.url == expectedUrl }?.let(::installNarrationMarkup)
            illustrationTextView?.takeIf { illustrationMode && it.url != null }?.let(::installIllustrationNarrationMarkup)

            val illustrationResult = offline?.illustrations?.let { Result.success(it) }
                ?: runCatching { withContext(Dispatchers.IO) { app.bookIllustrations(id) } }
            if (archive !== opened || generation != readerFeatureGeneration) return@launch
            val packageValue = illustrationResult.getOrNull()?.takeIf {
                validIllustrationPackage(it, id, sourceSha256, loaded)
            }
            illustrations = packageValue
            if (packageValue != null && offline != null && offline.illustrations == null) {
                BookDownloadWorker.enqueue(this@BookReaderActivity, id, refreshDetachedMedia = true)
            }
            when {
                packageValue != null -> {
                    illustrationLoadState = ReaderFeatureLoadState.READY
                    if (requestedIllustrationMode) illustrationMode = true
                    (packageValue.images.lastOrNull { it.timeMs <= narrationPositionMs } ?: packageValue.images.first())
                        .let(::prefetchIllustration)
                }
                offline != null -> {
                    illustrationLoadState = ReaderFeatureLoadState.UNAVAILABLE
                }
                (illustrationResult.exceptionOrNull() as? CloudShelfApiException)?.status == 404 -> {
                    illustrationLoadState = ReaderFeatureLoadState.UNAVAILABLE
                }
                illustrationResult.exceptionOrNull() != null -> {
                    illustrationLoadState = ReaderFeatureLoadState.FAILED
                    illustrationMessage = "Timed illustrations could not load."
                }
                else -> {
                    illustrationLoadState = ReaderFeatureLoadState.FAILED
                    illustrationMessage = "Timed illustrations do not match this recording."
                }
            }
            offline?.illustrations?.let { localPackage ->
                refreshOfflineIllustrations(app, id, sourceSha256, loaded, localPackage, opened, generation)
            }
        }
    }

    private fun validIllustrationPackage(
        value: RemoteBookIllustrations,
        id: String,
        sourceSha256: String,
        narration: RemoteBookNarration,
    ): Boolean = value.version == 1 && value.itemId == id && value.sourceSha256.equals(sourceSha256, true) &&
        value.audioSha256.equals(narration.audio.sha256, true) && value.audioDurationMs == narration.audio.durationMs &&
        value.images.isNotEmpty() && value.images.all { image ->
            image.timeMs in 0 until value.audioDurationMs && image.size > 0 &&
                image.sha256.matches(Regex("[a-fA-F0-9]{64}")) && image.alt.isNotBlank()
        } && value.images.zipWithNext().all { pair -> pair.first.timeMs < pair.second.timeMs }

    private fun sameIllustrationRevision(left: RemoteBookIllustrations, right: RemoteBookIllustrations): Boolean =
        left.sourceSha256.equals(right.sourceSha256, true) && left.audioSha256.equals(right.audioSha256, true) &&
            left.images.size == right.images.size && left.images.indices.all { index ->
                val local = left.images[index]
                val remote = right.images[index]
                local.id == remote.id && local.sha256.equals(remote.sha256, true) && local.size == remote.size &&
                    local.timeMs == remote.timeMs && local.chapterIndex == remote.chapterIndex
            }

    private fun refreshOfflineIllustrations(
        app: CloudShelfApplication,
        id: String,
        sourceSha256: String,
        narration: RemoteBookNarration,
        localPackage: RemoteBookIllustrations,
        opened: EpubArchive,
        generation: Long,
    ) {
        lifecycleScope.launch {
            val remote = runCatching { withContext(Dispatchers.IO) { app.bookIllustrations(id) } }.getOrNull()
                ?.takeIf { validIllustrationPackage(it, id, sourceSha256, narration) }
                ?: return@launch
            if (archive !== opened || generation != readerFeatureGeneration || sameIllustrationRevision(localPackage, remote)) return@launch
            illustrations = remote
            illustrationLoadState = ReaderFeatureLoadState.READY
            (remote.images.lastOrNull { it.timeMs <= narrationPositionMs } ?: remote.images.first()).let(::prefetchIllustration)
            BookDownloadWorker.enqueue(this@BookReaderActivity, id, refreshDetachedMedia = true)
        }
    }

    private fun retryReaderFeatures() {
        val opened = archive ?: return
        if (itemId.isBlank() || revision.isBlank()) return
        val audioSha256 = narrationAudioSha256 ?: return
        loadReaderFeatures(application as CloudShelfApplication, itemId, revision, audioSha256, opened)
    }

    @OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
    @Composable private fun Reader() {
        var currentTime by remember { mutableStateOf(formatCurrentTime()) }
        LaunchedEffect(Unit) {
            while (true) {
                delay(60_000L - (System.currentTimeMillis() % 60_000L))
                currentTime = formatCurrentTime()
            }
        }
        BackHandler(enabled = illustrationMode && !rsvpMode) { applyIllustrationMode(false) }
        // Back closes whatever is open, one thing at a time, then leaves the book: a panel, then the bar.
        BackHandler(enabled = !rsvpMode && !illustrationMode && showHeader && archive != null) { showHeader = false }
        BackHandler(enabled = showControls || showMore) { setControlsVisible(false); showMore = false }
        BackHandler(enabled = rsvpMode) { exitRsvpMode() }
        BackHandler(enabled = searchOpen) { closeSearch() }
        BoxWithConstraints(Modifier.fillMaxSize()) {
        Scaffold(
            containerColor = readerSettings.theme.page,
            contentColor = readerSettings.theme.ink,
            contentWindowInsets = WindowInsets(0, 0, 0, 0),
            topBar = {
                // Nothing lives at the top: only clearance for a camera cutout, so the page never sits under it,
                // and the thin countdown to the next timed illustration.
                if (archive != null) Column {
                    Spacer(Modifier.windowInsetsPadding(WindowInsets.displayCutout.only(WindowInsetsSides.Top)))
                    if (illustrationMode && illustrations != null) IllustrationCountdownBar()
                }
            },
        ) { padding ->
            val book = archive
            when {
                error != null -> Column(Modifier.padding(padding).padding(24.dp)) {
                    Text(error!!)
                    Button(onClick = { loadBook() }) { Text("Retry") }
                }
                book == null -> ReaderLoadingState(Modifier.padding(padding))
                else -> Box(Modifier.padding(padding).fillMaxSize()) {
                    // The page runs to the foot of the screen, clear of the gesture bar and any bottom cutout. The
                    // insets ignore visibility, so the transient system bars never reflow it, and no band below
                    // the page holds the page number: it sits in the page's own bottom margin.
                    AndroidView(modifier = Modifier.fillMaxSize().windowInsetsPadding(
                        WindowInsets.navigationBarsIgnoringVisibility.union(WindowInsets.displayCutout).only(WindowInsetsSides.Bottom),
                    ), factory = { context ->
                    val pages = BookPageView(context, ::turnPage)
                    pageView = pages
                    pages.onTurnCancellationRequested = ::restoreCancelledTurn
                    pages.onTurnFinished = { completed ->
                        if (!completed && restoringCancelledTurn) loadingPage = false
                        restoringCancelledTurn = false
                        turnOrigin = null
                        if (completed) showHeader = false
                        savePosition()
                        // A turn that fell back cancels what was queued behind it; one that landed starts the next.
                        if (!completed) clearQueuedTurns() else if (queuedTurns.isNotEmpty()) startQueuedTurn()
                    }
                    pages.onTurnCommitted = { pendingTurnPageNumber?.let { turnPageNumber = it } }
                    pages.onTurnCancelling = {
                        pendingTurnPageNumber = null
                        turnPageNumber = null
                    }
                    pages.animateTurns = readerSettings.effectiveAnimationEnabled
                    pages.readerLayout = readerLayout
                    pages.setBackgroundColor(readerSettings.theme.page.toArgb())
                    pages.page.apply {
                        webView = this
                        setBackgroundColor(readerSettings.theme.page.toArgb())
                        isHorizontalScrollBarEnabled = false
                        isVerticalScrollBarEnabled = false
                        overScrollMode = android.view.View.OVER_SCROLL_NEVER
                        // App-owned highlighting uses JavaScript. The CSP still blocks publication scripts.
                        val readerWebView = this
                        // A tap on a side third turns the page the moment the finger lifts, as in the page
                        // reader. Waiting to rule out a double tap made each turn start late and swallowed
                        // the second of two quick taps. The middle third still waits, then shows the bar.
                        val taps = GestureDetector(context, object : GestureDetector.SimpleOnGestureListener() {
                            override fun onDown(event: MotionEvent) = true

                            override fun onSingleTapConfirmed(event: MotionEvent): Boolean {
                                if (logicalPageTurnForTap(event.x, readerWebView.width, readerLayout.pageProgression) != null) return true
                                if (selectedParagraph != null) { clearSelection(); return true }
                                if (hitTestResult.type in listOf(WebView.HitTestResult.UNKNOWN_TYPE, WebView.HitTestResult.IMAGE_TYPE)) {
                                    showHeader = !showHeader
                                }
                                return false
                            }

                            // A double tap on a picture, in the middle third as in the page reader, opens it zoomable.
                            // A double tap on text does nothing.
                            override fun onDoubleTap(event: MotionEvent): Boolean {
                                if (logicalPageTurnForTap(event.x, readerWebView.width, readerLayout.pageProgression) != null) return false
                                openImageAt(event.x, event.y)
                                return true
                            }

                            // A long press picks the paragraph under the finger, as in the page reader.
                            override fun onLongPress(event: MotionEvent) = selectParagraphAt(event.x, event.y)

                        })
                        val tapSlop = android.view.ViewConfiguration.get(context).scaledTouchSlop
                        var tapDownX = 0f
                        var tapDownY = 0f
                        var tapDownAt = 0L
                        var tapSeveral = false
                        setOnTouchListener { _, event ->
                            taps.onTouchEvent(event)
                            when (event.actionMasked) {
                                MotionEvent.ACTION_DOWN -> { tapDownX = event.x; tapDownY = event.y; tapDownAt = event.eventTime; tapSeveral = false }
                                MotionEvent.ACTION_POINTER_DOWN -> tapSeveral = true
                                MotionEvent.ACTION_UP -> {
                                    val still = kotlin.math.abs(event.x - tapDownX) <= tapSlop && kotlin.math.abs(event.y - tapDownY) <= tapSlop
                                    val quick = event.eventTime - tapDownAt < android.view.ViewConfiguration.getLongPressTimeout()
                                    if (still && quick && !tapSeveral) {
                                        logicalPageTurnForTap(event.x, readerWebView.width, readerLayout.pageProgression)?.let(::turnPage)
                                    }
                                }
                            }
                            false
                        }
                        settings.javaScriptEnabled = true
                        settings.allowFileAccess = false
                        settings.allowContentAccess = false
                        settings.blockNetworkLoads = true
                        settings.domStorageEnabled = false
                        settings.textZoom = readerSettings.textZoom
                        settings.defaultFontSize = 20
                        settings.useWideViewPort = true
                        settings.builtInZoomControls = false
                        // The reader's own long press picks a paragraph; WebView's selection never starts.
                        setOnLongClickListener { true }
                        isLongClickable = false
                        isHapticFeedbackEnabled = false
                        webViewClient = publicationClient(book)
                        setOnScrollChangeListener { _, _, _, _, _ -> savePosition() }
                        onViewportChanging = { width, height -> viewportChanging(width, height) }
                    }
                    // Lay the first chapter out once the page has its size, with the right number of pages.
                    pages.doOnLayout { laidOut ->
                        if (pageView !== laidOut || chapterLoadRequested) return@doOnLayout
                        updateTextColumns(laidOut.width, laidOut.height)
                        chapterLoadRequested = true
                        loadChapter()
                    }
                    pages
                }, update = { pages ->
                    val color = readerSettings.theme.page.toArgb()
                    pages.setBackgroundColor(color)
                    pages.page.setBackgroundColor(color)
                    pages.animateTurns = readerSettings.effectiveAnimationEnabled
                    pages.readerLayout = readerLayout
                    })
                    // The page number, small, in the page's bottom margin. The bar shows the place when it is up.
                    if (readerSettings.pageNumber && !illustrationMode && !rsvpMode && !showHeader && !searchOpen &&
                        selectedParagraph == null && zoomedImage == null) {
                        ReaderPageNumber(
                            textPageLabel(shownPage, textColumns), "Page ${textPageLabel(shownPage, textColumns)} of ${bookPages * textColumns}. Show the bar", onClick = { showHeader = !showHeader },
                            modifier = Modifier.align(Alignment.BottomCenter).windowInsetsPadding(
                                WindowInsets.navigationBarsIgnoringVisibility.union(WindowInsets.displayCutout).only(WindowInsetsSides.Bottom),
                            ).padding(bottom = 3.dp),
                        )
                    }
                    if (illustrationMode) IllustrationView(showTranscript = !rsvpMode)
                }
            }
        }
        if (rsvpMode && archive != null) {
            RsvpReaderScreen(
                token = rsvpToken,
                window = rsvpWindow,
                settings = readerSettings,
                loading = rsvpLoading,
                playing = if (rsvpListening) narrationPlaying else rsvpPlaying,
                listening = rsvpListening,
                narrationSpeed = narrationSpeed,
                message = rsvpMessage,
                illustrated = illustrationMode && illustrations != null,
                modifier = Modifier
                    .windowInsetsPadding(WindowInsets.displayCutout.only(WindowInsetsSides.Top))
                    .windowInsetsPadding(WindowInsets.navigationBarsIgnoringVisibility.only(WindowInsetsSides.Bottom))
                    .padding(top = if (illustrationMode && illustrations != null) 6.dp else 0.dp, bottom = com.sblock.cloudshelf.ui.chrome.BAR_HEIGHT),
                onTogglePlayback = ::toggleRsvpTransport,
                onMoveWords = { advanceRsvp(it) },
                onMoveSentence = ::moveRsvpToSentence,
                onChangeSpeed = ::changeRsvpSpeed,
                onChangeNarrationSpeed = ::changeNarrationSpeed,
                onKeyCode = ::handleRsvpKey,
            )
        }
        if (searchOpen && archive != null && !rsvpMode) {
            ReaderSearchPanel(
                query = searchQuery,
                searching = searching,
                results = searchHits.map { ReaderSearchResult(chapterLabel(it.chapter), it.snippet) },
                current = searchCurrent,
                message = searchMessage,
                placeholder = "Search this book",
                onClose = ::closeSearch,
                onSearch = ::runSearch,
                onResult = ::openSearchHit,
                onStep = ::stepSearchHit,
                modifier = Modifier.windowInsetsPadding(WindowInsets.displayCutout.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)),
            )
        }
        selectedParagraph?.takeIf { archive != null && !rsvpMode }?.let { picked ->
            ReaderSelectionCard(
                place = picked.place, description = "Selected text from ${picked.place}", text = picked.text,
                onDismiss = ::clearSelection,
                modifier = Modifier.windowInsetsPadding(WindowInsets.navigationBarsIgnoringVisibility.only(WindowInsetsSides.Bottom)),
            )
        }
        zoomedImage?.takeIf { archive != null }?.let { image ->
            ZoomedImage(image, "Picture from ${chapterLabel(chapter)}", onClose = { zoomedImage = null })
        }
        ReaderBar(currentTime)
        }
        if (showChapters && archive != null) AlertDialog(
            onDismissRequest = { showChapters = false },
            title = { Text("Contents") },
            text = { LazyColumn(Modifier.heightIn(max = 480.dp)) {
                itemsIndexed(archive!!.chapters) { index, entry ->
                    TextButton(onClick = { showChapters = false; goTo(index) }, modifier = Modifier.fillMaxWidth()) {
                        Text(if (entry.named) entry.title else "${index + 1}. ${entry.title}", modifier = Modifier.fillMaxWidth())
                    }
                }
            } },
            confirmButton = { TextButton(onClick = { showChapters = false }) { Text("Close") } },
        )
    }

    @Composable private fun IllustrationCountdownBar() {
        val packageValue = illustrations ?: return
        val countdown = illustrationCountdown(readerVisualTimelinePositionMs(), packageValue.images.map { it.timeMs }) ?: return
        Box(Modifier.fillMaxWidth().height(6.dp), contentAlignment = Alignment.Center) {
            LinearProgressIndicator(
                progress = { countdown.progress },
                modifier = Modifier.fillMaxWidth().height(3.dp),
                color = MaterialTheme.colorScheme.primary,
                trackColor = MaterialTheme.colorScheme.surfaceVariant,
            )
        }
    }

    @Composable private fun ReaderFeatureLoadingIcon(icon: ImageVector, description: String) {
        Box(
            Modifier.size(48.dp).semantics { contentDescription = description },
            contentAlignment = Alignment.Center,
        ) {
            CircularProgressIndicator(Modifier.size(30.dp), strokeWidth = 2.dp)
            Icon(icon, null, Modifier.size(15.dp))
        }
    }

    @Composable private fun ReaderFeatureRetryIcon(description: String, retry: () -> Unit) {
        Box(Modifier.size(48.dp).clickable(onClick = retry), contentAlignment = Alignment.Center) {
            Icon(Icons.Default.Refresh, contentDescription = description, modifier = Modifier.size(22.dp))
        }
    }

    @Composable private fun IllustrationView(showTranscript: Boolean) {
        val packageValue = illustrations
        val timelinePosition = readerVisualTimelinePositionMs()
        val current = packageValue?.images?.lastOrNull { it.timeMs <= timelinePosition }
        val next = if (current == null) packageValue?.images?.firstOrNull() else packageValue?.images?.let { images ->
            images.getOrNull(images.indexOf(current) + 1)
        }
        val context = androidx.compose.ui.platform.LocalContext.current
        val book = archive
        LaunchedEffect(current?.id) {
            next?.let { image ->
                Coil.imageLoader(context).enqueue(
                    ImageRequest.Builder(context).data(image.url).memoryCacheKey(image.sha256).diskCacheKey(image.sha256).build(),
                )
            }
        }
        Box(Modifier.fillMaxSize().background(Color.Black)) {
            if (current == null) {
                catalogItem?.let { item ->
                    Box(
                        Modifier.fillMaxSize().padding(bottom = 168.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        RotatableCaseArtwork(
                            item = item,
                            modifier = Modifier.fillMaxWidth(.62f).fillMaxHeight(.72f),
                        )
                    }
                }
            } else {
                val imageRequest = ImageRequest.Builder(context).data(current.url)
                    .memoryCacheKey(current.sha256).diskCacheKey(current.sha256).crossfade(true).build()
                AsyncImage(
                    model = imageRequest,
                    contentDescription = null,
                    contentScale = ContentScale.Crop,
                    alpha = .32f,
                    modifier = Modifier.fillMaxSize().blur(28.dp),
                )
                AsyncImage(
                    model = imageRequest,
                    contentDescription = current.alt,
                    contentScale = ContentScale.Fit,
                    modifier = Modifier.fillMaxSize(),
                )
            }
            if (book != null && showTranscript) AndroidView(
                modifier = Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(168.dp),
                factory = { createIllustrationTextView(book) },
                update = { updateIllustrationTextView(it, book) },
            )
        }
    }

    private fun createIllustrationTextView(book: EpubArchive) = WebView(this).apply {
        illustrationTextView?.takeIf { it !== this }?.destroy()
        illustrationTextView = this
        setBackgroundColor(android.graphics.Color.TRANSPARENT)
        isHorizontalScrollBarEnabled = false
        isVerticalScrollBarEnabled = false
        overScrollMode = android.view.View.OVER_SCROLL_NEVER
        settings.javaScriptEnabled = true
        settings.allowFileAccess = false
        settings.allowContentAccess = false
        settings.blockNetworkLoads = true
        settings.domStorageEnabled = false
        settings.textZoom = readerSettings.textZoom
        settings.defaultFontSize = 20
        settings.useWideViewPort = true
        settings.builtInZoomControls = false
        webViewClient = illustrationPublicationClient(book)
    }

    private fun updateIllustrationTextView(view: WebView, book: EpubArchive) {
        val entry = book.chapters.getOrNull(chapter) ?: return
        view.setBackgroundColor(android.graphics.Color.TRANSPARENT)
        view.settings.textZoom = readerSettings.textZoom
        val url = Uri.parse(resourceUrl(entry.path)).buildUpon()
            .appendQueryParameter("illustrationTranscript", "${chapter}-${readerSettings.noteSignature.hashCode()}")
            .build().toString()
        if (view.tag == url) return
        view.tag = url
        illustrationNarrationMarkupReady = false
        lastIllustrationNarrationWord = -1
        view.loadUrl(url)
    }

    private fun illustrationPublicationClient(book: EpubArchive) = object : WebViewClient() {
        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse {
            val uri = request.url
            if (!isPublicationUri(uri) || request.method != "GET") return denied()
            val path = uri.path?.removePrefix("/") ?: return denied()
            return runCatching {
                val type = book.mediaType(path)
                val bytes = book.read(path)
                val html = type in listOf("text/html", "application/xhtml+xml")
                val result = if (html) readableEpubHtml(bytes.toString(Charsets.UTF_8), publicationSettings).toByteArray() else bytes
                WebResourceResponse(if (html) "text/html" else type, "UTF-8", 200, "OK", mapOf(
                    "Content-Security-Policy" to "default-src 'none'; img-src 'self' data:; style-src 'self' 'unsafe-inline'; font-src 'self'; base-uri 'none'; form-action 'none'; frame-src 'none'",
                    "X-Content-Type-Options" to "nosniff",
                ), ByteArrayInputStream(result))
            }.getOrElse { denied() }
        }

        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = true

        override fun onPageFinished(view: WebView, url: String) {
            if (illustrationTextView !== view || view.url != url || view.tag != url) return
            installIllustrationNarrationMarkup(view)
        }
    }

    @Composable private fun ReaderLoadingState(modifier: Modifier = Modifier) {
        Column(
            modifier.fillMaxSize().padding(horizontal = 32.dp, vertical = 72.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center,
        ) {
            Surface(
                shape = MaterialTheme.shapes.extraLarge,
                color = MaterialTheme.colorScheme.secondaryContainer,
                modifier = Modifier.size(88.dp),
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Icon(Icons.AutoMirrored.Filled.MenuBook, null, Modifier.size(42.dp), tint = MaterialTheme.colorScheme.onSecondaryContainer)
                }
            }
            Spacer(Modifier.height(28.dp))
            Text(loadingMessage, style = MaterialTheme.typography.headlineSmall, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
            Spacer(Modifier.height(8.dp))
            Text(
                title,
                style = MaterialTheme.typography.titleMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 2,
                textAlign = androidx.compose.ui.text.style.TextAlign.Center,
            )
            Spacer(Modifier.height(22.dp))
            loadingProgress?.let { value ->
                LinearProgressIndicator(progress = { value }, Modifier.fillMaxWidth().widthIn(max = 420.dp))
                Spacer(Modifier.height(12.dp))
            } ?: run {
                CircularProgressIndicator(Modifier.size(32.dp), strokeWidth = 3.dp)
                Spacer(Modifier.height(12.dp))
            }
            Text(
                loadingDetail,
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = androidx.compose.ui.text.style.TextAlign.Center,
            )
            if (loadingProgress != null) {
                Spacer(Modifier.height(6.dp))
                Text("The verified copy stays available offline.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }

    /**
     * The bar at the foot of the reader, the same five places as on every other screen: Shelf, Contents,
     * Search (a book has none yet, so the place stays empty), Display and More. Over a page it comes on a
     * tap; while the book loads, and in the rapid reader and with timed illustrations, it stays.
     */
    @OptIn(ExperimentalLayoutApi::class)
    @Composable private fun androidx.compose.foundation.layout.BoxScope.ReaderBar(currentTime: String) {
        val loaded = archive != null
        val pageView = loaded && !rsvpMode && !illustrationMode
        // Search uses the top of the screen and the page below it, so the bar steps aside, as in the page reader.
        val barShown = (!pageView || showHeader) && !searchOpen && selectedParagraph == null && zoomedImage == null
        LaunchedEffect(barShown) { if (!barShown) { showControls = false; showMore = false } }
        if (!barShown) return
        val panel = MaterialTheme.colorScheme.surfaceContainerLow
        val text = MaterialTheme.colorScheme.onSurface
        if (showControls || showMore) {
            com.sblock.cloudshelf.ui.chrome.BarScrim({ setControlsVisible(false); showMore = false }, Modifier.fillMaxSize())
        }
        Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth()) {
            when {
                loaded && showControls && !rsvpMode -> com.sblock.cloudshelf.ui.chrome.BarPanel("Display") {
                    Column(
                        Modifier.fillMaxWidth().heightIn(max = 440.dp).verticalScroll(rememberScrollState())
                            .padding(start = 20.dp, end = 20.dp, bottom = 12.dp),
                        verticalArrangement = Arrangement.spacedBy(14.dp),
                    ) { ReaderAppearanceControls() }
                }
                loaded && showMore -> com.sblock.cloudshelf.ui.chrome.BarPanel("More") {
                    Column(
                        Modifier.fillMaxWidth().heightIn(max = 440.dp).verticalScroll(rememberScrollState()).padding(bottom = 8.dp),
                    ) { ReaderMoreContent() }
                }
                pageView -> Surface(color = panel, contentColor = text, modifier = Modifier.fillMaxWidth()) {
                    Column(Modifier.fillMaxWidth()) {
                        // While the slider is dragged the strip shows where it would land; the book moves on release.
                        val preview = sliderTarget?.let { target -> bookPagePosition(chapterWeights, measuredChapterPages, target) }
                        val placeChapter = preview?.first ?: turnOrigin?.chapter ?: chapter
                        val placeFraction = preview?.second ?: turnOrigin?.fraction ?: restorePosition
                        val placePage = sliderTarget?.plus(1) ?: shownPage
                        val placeProgress = if (preview != null) bookProgress(chapterWeights, preview.first, preview.second) else progress
                        Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                            Text(
                                "$currentTime · ${chapterLabel(placeChapter)}",
                                style = MaterialTheme.typography.labelMedium, maxLines = 1,
                                overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f).padding(end = 12.dp),
                            )
                            Text(
                                // For a PDF, also the printed page this text comes from.
                                (pdfPages?.let { "PDF p. ${it.pageAt(placeChapter, placeFraction) + 1} · " } ?: "") +
                                    "${textPageLabel(placePage, textColumns)} of ${bookPages * textColumns} · ≈${String.format(java.util.Locale.ROOT, "%.1f", placeProgress * 100)}%",
                                style = MaterialTheme.typography.labelMedium, maxLines = 1,
                                modifier = Modifier.semantics { contentDescription = "At page ${textPageLabel(placePage, textColumns)} of ${bookPages * textColumns}" },
                            )
                        }
                        // The page reader's slider, through the whole book in its pages. It runs the way the pages
                        // turn: right to left in a vertical Japanese book.
                        Box(Modifier.padding(horizontal = 16.dp)) {
                            ReaderPlaceSlider(
                                value = shownPage - 1, last = bookPages - 1,
                                rightToLeft = readerLayout.pageProgression == PageProgression.RTL, enabled = true,
                                onPreview = { sliderTarget = it }, onCommit = ::goToBookPage,
                            )
                        }
                    }
                }
            }
            com.sblock.cloudshelf.ui.chrome.ShelfBar(
                onShelf = { openShelf(); finish() },
                place = { setControlsVisible(false); showMore = false; showChapters = true }.takeIf { loaded }
                    ?.let { open -> com.sblock.cloudshelf.ui.chrome.BarAction("Contents", Icons.AutoMirrored.Outlined.Toc, onClick = open) },
                onSearch = { setControlsVisible(false); showMore = false; openSearch() }.takeIf { pageView },
                onDisplay = { showMore = false; setControlsVisible(!showControls) }.takeIf { loaded && !rsvpMode },
                displaySelected = showControls,
                onMore = { setControlsVisible(false); showMore = !showMore }.takeIf { loaded },
                moreSelected = showMore,
            )
        }
    }

    /** The More list: the other ways to take in this book, then notes. Only what this book has appears. */
    @OptIn(ExperimentalLayoutApi::class)
    @Composable private fun ReaderMoreContent() {
        fun close() { showMore = false }
        if (rsvpMode) {
            com.sblock.cloudshelf.ui.chrome.BarPanelRow(Icons.AutoMirrored.Filled.MenuBook, "Return to page view") { close(); exitRsvpMode() }
        } else {
            com.sblock.cloudshelf.ui.chrome.BarPanelRow(Icons.Default.Speed, "Rapid reader", "One word at a time") { close(); showHeader = false; enterRsvpMode() }
        }
        when (narrationLoadState) {
            ReaderFeatureLoadState.READY -> com.sblock.cloudshelf.ui.chrome.BarPanelRow(
                if (narrationPlaying) Icons.Default.Pause else Icons.Default.Headphones,
                when {
                    rsvpMode && rsvpListening -> "Stop listening in rapid reader"
                    rsvpMode -> "Listen in rapid reader"
                    narrationPlaying -> "Pause narration"
                    else -> "Listen from this page"
                },
                selected = narrationPlaying,
            ) { if (!narrationStartPending && (!rsvpMode || !rsvpLoading)) toggleNarration() }
            ReaderFeatureLoadState.FAILED -> com.sblock.cloudshelf.ui.chrome.BarPanelRow(Icons.Default.Refresh, "Retry listening controls") { retryReaderFeatures() }
            else -> Unit
        }
        when (illustrationLoadState) {
            ReaderFeatureLoadState.READY -> com.sblock.cloudshelf.ui.chrome.BarPanelRow(
                if (illustrationMode) Icons.AutoMirrored.Filled.MenuBook else Icons.Default.Image,
                if (illustrationMode) "Show book pages" else "Show timed illustrations",
                selected = illustrationMode,
            ) {
                close()
                showHeader = false
                applyIllustrationMode(!illustrationMode)
                lastIllustrationNarrationWord = -1
            }
            ReaderFeatureLoadState.LOADING -> com.sblock.cloudshelf.ui.chrome.BarPanelRow(Icons.Default.Image, "Checking for timed illustrations…") {}
            ReaderFeatureLoadState.FAILED -> com.sblock.cloudshelf.ui.chrome.BarPanelRow(Icons.Default.Refresh, "Retry timed illustrations") { retryReaderFeatures() }
            ReaderFeatureLoadState.UNAVAILABLE -> Unit
        }
        if (!rsvpMode) com.sblock.cloudshelf.ui.chrome.BarPanelRow(Icons.Default.Edit, "Annotate this page") { close(); openPageNote() }
        Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp).padding(top = 8.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        if (narrationLoadState == ReaderFeatureLoadState.LOADING) {
            ReaderControlGroup("Listening") {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                    Text("Getting narration ready…", style = MaterialTheme.typography.bodyMedium)
                }
            }
        }
        narration?.let { value ->
            ReaderControlGroup("Listening") {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(
                            "${formatNarrationPosition(narrationPositionMs)} of ${formatNarrationPosition(value.audio.durationMs)}",
                            style = MaterialTheme.typography.titleSmall,
                        )
                        if (value.narrator.isNotBlank()) {
                            Text("Read by ${value.narrator}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                    // The speed steps in place, beside the time: a chooser opened under the transport row
                    // landed below the half-open sheet on the unfolded Fold, so the tap seemed to do nothing.
                    val speedIndex = narrationPlaybackSpeeds.indexOf(narrationSpeed)
                    IconButton(onClick = { stepNarrationSpeed(-1) }, enabled = speedIndex > 0,
                        modifier = Modifier.semantics { contentDescription = "Slower" }) {
                        Text("−", style = MaterialTheme.typography.titleLarge)
                    }
                    Text(
                        formatNarrationSpeed(narrationSpeed),
                        Modifier.widthIn(min = 48.dp).semantics { contentDescription = "Listening speed ${formatNarrationSpeed(narrationSpeed)}" },
                        textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                        style = MaterialTheme.typography.labelLarge,
                    )
                    IconButton(onClick = { stepNarrationSpeed(1) }, enabled = speedIndex < narrationPlaybackSpeeds.lastIndex,
                        modifier = Modifier.semantics { contentDescription = "Faster" }) {
                        Text("+", style = MaterialTheme.typography.titleLarge)
                    }
                }
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = { seekNarrationBy(-10_000) }, modifier = Modifier.size(56.dp)) {
                        Icon(Icons.Default.Replay10, "Back 10 seconds")
                    }
                    FilledIconButton(onClick = { toggleNarration() }, modifier = Modifier.size(64.dp)) {
                        Icon(
                            if (narrationPlaying) Icons.Default.Pause else Icons.Default.PlayArrow,
                            if (narrationPlaying) "Pause narration" else "Play narration",
                            modifier = Modifier.size(30.dp),
                        )
                    }
                    IconButton(onClick = { seekNarrationBy(10_000) }, modifier = Modifier.size(56.dp)) {
                        Icon(Icons.Default.Forward10, "Forward 10 seconds")
                    }
                }
            }
        }

        if (narrationMessage != null || illustrationMessage != null) {
            ReaderControlGroup("Needs attention") {
                narrationMessage?.let { ReaderFeatureMessage(it, narrationLoadState == ReaderFeatureLoadState.FAILED) }
                illustrationMessage?.let { ReaderFeatureMessage(it, illustrationLoadState == ReaderFeatureLoadState.FAILED) }
            }
        }

        }
    }

    @Composable private fun ReaderFeatureMessage(message: String, retry: Boolean) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(message, Modifier.weight(1f), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
            if (retry) TextButton(onClick = ::retryReaderFeatures) { Text("Retry") }
        }
    }

    @OptIn(ExperimentalLayoutApi::class)
    @Composable private fun ReaderAppearanceControls() {
        // The app theme. The picker saves it; this book then redraws its page in it.
        AppThemeGroup { followAppTheme() }
        // A PDF read as reflowed text can go back to its pages from the same place it left them.
        if (pdfPages != null) ReadingLayoutGroup(reflowed = true, onOriginal = { setControlsVisible(false); openPagesView() }, onReflowed = {})
        ReaderControlGroup("Page layout") {
            FlowRow(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                ReaderLayoutSelection.entries.forEach { selection ->
                    FilterChip(
                        selected = readerLayoutSelection == selection,
                        onClick = { changeReaderLayout(selection) },
                        label = { Text(selection.label) },
                    )
                }
            }
            Text(
                when (readerLayoutSelection) {
                    ReaderLayoutSelection.BOOK_DEFAULT -> "Uses the publication's language, writing mode, and page direction."
                    ReaderLayoutSelection.HORIZONTAL -> "Uses horizontal lines and keeps the book's page direction when declared."
                    ReaderLayoutSelection.VERTICAL_JAPANESE -> "Japanese lines run top to bottom and pages advance right to left."
                },
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            // The page reader's Pages choice, in the same place, shown only where two pages fit.
            if (canShowTwoPages) ReaderPagesChoice(textPages, ::changeTextPages)
        }
        ReaderControlGroup("Typography") {
            Text("Font", style = MaterialTheme.typography.labelMedium)
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                ReaderFont.entries.forEach { font ->
                    FilterChip(
                        selected = readerSettings.font == font,
                        onClick = { changeFontFamily(font) },
                        label = { Text(font.label) },
                        modifier = Modifier.weight(1f),
                    )
                }
            }
            SettingStepper(
                label = "Text size",
                value = "${readerSettings.textZoom}%",
                decreaseEnabled = readerSettings.textZoom > ReaderSettings.MIN_TEXT_ZOOM,
                increaseEnabled = readerSettings.textZoom < ReaderSettings.MAX_TEXT_ZOOM,
                onDecrease = { changeTextSize(readerSettings.textZoom - 10) },
                onIncrease = { changeTextSize(readerSettings.textZoom + 10) },
            )
            SettingStepper(
                label = "Line spacing",
                value = "${readerSettings.lineHeightPercent}%",
                decreaseEnabled = readerSettings.lineHeightPercent > ReaderSettings.lineHeightChoices.first(),
                increaseEnabled = readerSettings.lineHeightPercent < ReaderSettings.lineHeightChoices.last(),
                onDecrease = { changeLineHeight(adjacentChoice(ReaderSettings.lineHeightChoices, readerSettings.lineHeightPercent, -1)) },
                onIncrease = { changeLineHeight(adjacentChoice(ReaderSettings.lineHeightChoices, readerSettings.lineHeightPercent, 1)) },
            )
        }
        ReaderControlGroup("Page") {
            SettingStepper(
                label = "Side margins",
                value = "${readerSettings.pageMarginPx} px",
                decreaseEnabled = readerSettings.pageMarginPx > ReaderSettings.pageMarginChoices.first(),
                increaseEnabled = readerSettings.pageMarginPx < ReaderSettings.pageMarginChoices.last(),
                onDecrease = { changePageMargin(adjacentChoice(ReaderSettings.pageMarginChoices, readerSettings.pageMarginPx, -1)) },
                onIncrease = { changePageMargin(adjacentChoice(ReaderSettings.pageMarginChoices, readerSettings.pageMarginPx, 1)) },
            )
            ReaderSwitchRow(
                "Page-turn animation", readerSettings.effectiveAnimationEnabled, ::changeAnimationEnabled,
                subtitle = if (readerSettings.theme.staticTurns) "E-ink always uses static turns"
                    else if (readerSettings.animationEnabled) "On" else "Off",
                enabled = !readerSettings.theme.staticTurns,
            )
            ReaderPageNumberSwitch(readerSettings.pageNumber, ::changePageNumber)
        }
        ReaderControlGroup("Screen rotation") {
            FlowRow(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                DisplayRotationPreference.entries.forEach { preference ->
                    FilterChip(
                        selected = rotationPreference == preference,
                        onClick = { changeRotationPreference(preference) },
                        label = { Text(preference.label) },
                    )
                }
            }
        }
    }

    private fun setControlsVisible(visible: Boolean) {
        pageView?.endTurn()
        if (visible) { showHeader = true; showMore = false }
        showControls = visible
        updateSystemBars()
    }

    private fun applyReaderColors() {
        val theme = readerSettings.theme
        val page = theme.page.toArgb()
        window.decorView.setBackgroundColor(page)
        @Suppress("DEPRECATION")
        window.statusBarColor = page
        @Suppress("DEPRECATION")
        window.navigationBarColor = page
        pageView?.setBackgroundColor(page)
        pageView?.page?.setBackgroundColor(page)
        WindowCompat.getInsetsController(window, window.decorView).apply {
            isAppearanceLightStatusBars = !theme.dark
            isAppearanceLightNavigationBars = !theme.dark
        }
    }

    private fun updateSystemBars() {
        WindowCompat.setDecorFitsSystemWindows(window, false)
        WindowCompat.getInsetsController(window, window.decorView).apply {
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            hide(WindowInsetsCompat.Type.systemBars())
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        outState.putBoolean("showControls", showControls)
        outState.putBoolean("showHeader", showHeader)
        outState.putBoolean("illustrationMode", requestedIllustrationMode)
        outState.putBoolean("rsvpMode", rsvpMode)
        outState.putBoolean("rsvpListening", rsvpListening)
        outState.putInt("rsvpChapter", chapter)
        outState.putInt("rsvpIndex", rsvpIndex)
        super.onSaveInstanceState(outState)
    }

    private fun applyIllustrationMode(enabled: Boolean) {
        requestedIllustrationMode = enabled
        illustrationMode = enabled && illustrations != null
        if (revision.isNotBlank()) {
            positions.edit().putBoolean("$revision.illustrationMode", enabled).apply()
        }
    }

    private fun enterRsvpMode() {
        val view = webView
        if (view == null || !documentReady || loadingPage) {
            Toast.makeText(this, "Wait for the page to finish loading.", Toast.LENGTH_SHORT).show()
            return
        }
        setControlsVisible(false)
        markReaderNavigation()
        pageView?.endTurn()
        rsvpMode = true
        rsvpPlaying = false
        rsvpListening = false
        rsvpNarrationNeedsSeek = false
        rsvpLoading = true
        rsvpMessage = null
        rsvpWindow = null
        rsvpToken = null
        val savedChapter = positions.getInt("$revision.rsvpChapter", -1)
        val savedPage = positions.getInt("$revision.rsvpPage", -1)
        rsvpPendingIndex = positions.getInt("$revision.rsvpWord", -1)
            .takeIf { it >= 0 && savedChapter == chapter && savedPage == pageView?.page?.pageIndex }
        rsvpLastSyncedPage = -1
        installRsvpIndex(view)
    }

    private fun exitRsvpMode() {
        pauseRsvp()
        syncRsvpPage(rsvpToken)
        rsvpMode = false
        rsvpListening = false
        rsvpNarrationNeedsSeek = false
        rsvpLoading = false
        rsvpMessage = null
        rsvpWindow = null
        rsvpToken = null
        rsvpPendingIndex = null
        rsvpRequestGeneration++
    }

    private fun installRsvpIndex(view: WebView) {
        if (!rsvpMode || webView !== view || !documentReady || view.url != expectedUrl) return
        val generation = ++rsvpRequestGeneration
        rsvpLoading = true
        view.evaluateJavascript(rsvpInstallScript()) { result ->
            if (!rsvpMode || generation != rsvpRequestGeneration || webView !== view || view.url != expectedUrl) return@evaluateJavascript
            val installed = decodeRsvpInstallResult(result)
            if (installed == null || installed.count <= 0) {
                pauseRsvp()
                rsvpLoading = false
                rsvpMessage = if (installed == null) "This chapter is too large for rapid reading. Use page view instead."
                    else "This chapter has no readable text. Use page view to see its contents."
                return@evaluateJavascript
            }
            val target = (rsvpPendingIndex ?: installed.visible).coerceIn(0, installed.count - 1)
            rsvpPendingIndex = null
            requestRsvpWindow(view, target, generation)
        }
    }

    private fun requestRsvpWindow(view: WebView, target: Int, installGeneration: Long? = null) {
        if (!rsvpMode || webView !== view || view.url != expectedUrl) return
        val generation = installGeneration ?: ++rsvpRequestGeneration
        rsvpHandler.removeCallbacks(rsvpTick)
        rsvpLoading = true
        view.evaluateJavascript(rsvpWindowScript(target)) { result ->
            if (!rsvpMode || generation != rsvpRequestGeneration || webView !== view || view.url != expectedUrl) return@evaluateJavascript
            val loaded = decodeRsvpWindow(result)
            if (loaded == null || loaded.tokens.isEmpty()) {
                pauseRsvp()
                rsvpLoading = false
                rsvpMessage = "Rapid reading could not prepare this chapter."
                return@evaluateJavascript
            }
            val resolved = target.coerceIn(0, loaded.total - 1)
            val value = loaded.token(resolved)
            if (value == null) {
                pauseRsvp()
                rsvpLoading = false
                rsvpMessage = "Rapid reading lost its place. Return to page view and try again."
                return@evaluateJavascript
            }
            rsvpWindow = loaded
            rsvpIndex = resolved
            rsvpToken = value
            updateRsvpProgress(value, loaded.total)
            rsvpLoading = false
            val narrationTokenCount = currentNarrationChapter()?.wordStartsMs?.size
            rsvpMessage = if (rsvpListening && narrationTokenCount != null && narrationTokenCount != loaded.total) {
                "Narration can play, but its word timing does not match this chapter. Rapid reading is paused."
            } else null
            syncRsvpPage(value)
            if (rsvpPlaying && value.visualBreak) {
                pauseRsvp()
                rsvpMessage = "This section includes visual content. Use page view to inspect it, or press Play to continue."
            } else if (rsvpPlaying) scheduleRsvpAdvance(value)
        }
    }

    private fun toggleRsvpTransport() {
        if (rsvpListening) toggleRsvpNarrationPlayback() else toggleRsvpPlayback()
    }

    private fun toggleRsvpPlayback() {
        val token = rsvpToken ?: return
        if (rsvpLoading) return
        if (rsvpPlaying) {
            pauseRsvp()
        } else {
            rsvpMessage = null
            rsvpPlaying = true
            activityTracker?.touch()
            scheduleRsvpAdvance(token)
        }
    }

    private fun toggleRsvpListeningMode() {
        val value = narration ?: return
        if (rsvpListening) {
            narrationStartPending = false
            narrationStartGeneration++
            matchingNarrationController(value)?.pause()
            narrationPlaying = false
            rsvpListening = false
            rsvpNarrationNeedsSeek = false
            rsvpMessage = null
            readerMovedSinceNarration = true
            saveRsvpCursor()
            return
        }
        pauseRsvp()
        rsvpListening = true
        rsvpNarrationNeedsSeek = true
        toggleRsvpNarrationPlayback()
    }

    private fun toggleRsvpNarrationPlayback() {
        val value = narration ?: return
        if (!rsvpListening || rsvpLoading || narrationStartPending) return
        val controller = matchingNarrationController(value)
        if (controller?.playWhenReady == true) {
            controller.pause()
            narrationPlaying = false
            saveRsvpCursor()
            return
        }
        if (controller != null && controller.playerError == null && !rsvpNarrationNeedsSeek) {
            readerMovedSinceNarration = false
            rsvpMessage = null
            controller.setPlaybackSpeed(narrationSpeed)
            controller.play()
            narrationPlaying = true
            return
        }
        val timing = currentNarrationChapter()
        val target = rsvpNarrationPosition(timing?.wordStartsMs, rsvpWindow?.total, rsvpIndex)
        rsvpMessage = if (target == null) {
            "Narration can play, but its word timing does not match this chapter. Rapid reading is paused."
        } else null
        rsvpNarrationNeedsSeek = false
        completeNarrationStart(target ?: narrationPositionForReader())
        narrationPlaying = true
    }

    private fun pauseRsvp() {
        rsvpHandler.removeCallbacks(rsvpTick)
        rsvpPlaying = false
        saveRsvpCursor()
    }

    private fun scheduleRsvpAdvance(token: RsvpToken) {
        rsvpHandler.removeCallbacks(rsvpTick)
        if (!rsvpMode || !rsvpPlaying || rsvpListening || rsvpLoading) return
        rsvpHandler.postAtTime(
            rsvpTick,
            android.os.SystemClock.uptimeMillis() + rsvpDisplayMillis(token, readerSettings.rsvpWordsPerMinute),
        )
    }

    private fun advanceRsvp(delta: Int, fromPlayback: Boolean = false) {
        val window = rsvpWindow ?: return
        val current = rsvpToken ?: return
        if (!fromPlayback) {
            pauseRsvp()
            if (rsvpListening) {
                narration?.let(::matchingNarrationController)?.pause()
                narrationPlaying = false
                rsvpNarrationNeedsSeek = true
            }
        }
        val target = current.index + delta
        when {
            target >= window.total -> moveRsvpChapter(1, fromPlayback)
            target < 0 -> moveRsvpChapter(-1, fromPlayback)
            else -> {
                val value = window.token(target)
                if (value == null) {
                    if (fromPlayback) rsvpPlaying = true
                    requestRsvpWindow(webView ?: return, target)
                } else {
                    rsvpIndex = target
                    rsvpToken = value
                    updateRsvpProgress(value, window.total)
                    syncRsvpPage(value)
                    if (value.index == value.sentenceEnd) saveRsvpCursor()
                    if (fromPlayback && value.visualBreak) {
                        pauseRsvp()
                        rsvpMessage = "This section includes visual content. Use page view to inspect it, or press Play to continue."
                    } else if (fromPlayback && rsvpPlaying) scheduleRsvpAdvance(value)
                }
            }
        }
    }

    private fun moveRsvpToSentence(forward: Boolean) {
        val current = rsvpToken ?: return
        val window = rsvpWindow ?: return
        val target = if (forward) {
            current.sentenceEnd + 1
        } else if (current.index > current.sentenceStart) {
            current.sentenceStart
        } else {
            window.token(current.sentenceStart - 1)?.sentenceStart ?: (current.sentenceStart - 1)
        }
        advanceRsvp(target - current.index)
    }

    private fun moveRsvpChapter(direction: Int, continuePlaying: Boolean) {
        val book = archive ?: return
        val targetChapter = chapter + direction
        if (targetChapter !in book.chapters.indices) {
            pauseRsvp()
            rsvpMessage = if (direction > 0) "End of book" else "Beginning of book"
            return
        }
        rsvpHandler.removeCallbacks(rsvpTick)
        rsvpPlaying = continuePlaying
        rsvpLoading = true
        rsvpMessage = null
        rsvpWindow = null
        rsvpToken = null
        rsvpLastSyncedPage = -1
        rsvpPendingIndex = if (direction > 0) 0 else Int.MAX_VALUE
        chapter = targetChapter
        restorePosition = if (direction > 0) 0f else 1f
        positions.edit().putInt("$revision.chapter", chapter).putFloat("$revision.pageFraction", restorePosition).apply()
        loadChapter()
    }

    private fun updateRsvpProgress(token: RsvpToken, total: Int) {
        val fraction = if (total <= 1) 0f else token.index.toFloat() / (total - 1)
        progress = bookProgress(chapterWeights, chapter, fraction)
    }

    private fun syncRsvpPage(token: RsvpToken?) {
        val value = token ?: return
        val page = pageView?.page ?: return
        if (loadingPage || value.page == rsvpLastSyncedPage) return
        val target = value.page.coerceIn(0, page.lastPage)
        rsvpLastSyncedPage = target
        if (page.pageIndex != target) page.openPage(target) else savePosition()
    }

    private fun saveRsvpCursor() {
        val token = rsvpToken ?: return
        val total = rsvpWindow?.total ?: return
        if (!rsvpMode || revision.isBlank()) return
        val fraction = if (total <= 1) 0f else token.index.toFloat() / (total - 1)
        restorePosition = fraction
        progress = bookProgress(chapterWeights, chapter, fraction)
        positions.edit()
            .putInt("$revision.chapter", chapter)
            .putFloat("$revision.pageFraction", fraction)
            .putInt("$revision.rsvpChapter", chapter)
            .putInt("$revision.rsvpPage", token.page)
            .putInt("$revision.rsvpWord", rsvpIndex)
            .apply()
        if (itemId.isNotEmpty()) runCatching {
            val locator = org.json.JSONObject().put("page", chapter).put("fraction", fraction)
            progressSession?.saveInBackground(itemId, revision, "book", locator)
        }
    }

    private fun changeRsvpSpeed(value: Int) {
        changeReaderSettings(readerSettings.copy(rsvpWordsPerMinute = value), reloadDocument = false)
        if (rsvpPlaying) rsvpToken?.let(::scheduleRsvpAdvance)
    }

    private fun changeRsvpTransportSpeed(direction: Int) {
        if (rsvpListening) {
            stepNarrationSpeed(direction)
        } else {
            changeRsvpSpeed(readerSettings.rsvpWordsPerMinute + direction * RSVP_WPM_STEP)
        }
    }

    private fun changeReaderLayout(selection: ReaderLayoutSelection) {
        if (selection == readerLayoutSelection) return
        if (!loadingPage) savePosition()
        pageView?.endTurn()
        readerLayoutSelection = selection
        if (itemId.isNotEmpty()) layoutPreferences.write(itemId, selection)
        readerLayout = resolveReaderLayout(selection, archive?.layoutHints ?: com.sblock.cloudshelf.feature.books.EpubLayoutHints())
        publicationLayout = readerLayout
        pageView?.readerLayout = readerLayout
        if (archive != null && webView != null) loadChapter()
    }

    private fun changeTextSize(value: Int) = changeReaderSettings(
        readerSettings.copy(textZoom = value), reloadDocument = true,
    )

    private fun changeLineHeight(value: Int) = changeReaderSettings(
        readerSettings.copy(lineHeightPercent = value), reloadDocument = true,
    )

    private fun changePageMargin(value: Int) = changeReaderSettings(
        readerSettings.copy(pageMarginPx = value), reloadDocument = true,
    )

    private fun changeFontFamily(value: ReaderFont) = changeReaderSettings(
        readerSettings.copy(font = value), reloadDocument = true,
    )

    /** Sets the theme of the whole app, and redraws this book in it. */
    private fun changeTheme(value: AppThemeSetting) {
        AppThemeStore.write(this, value)
        followAppTheme()
    }

    /** Redraws the page and the window in the app theme, if it is not the one already shown. */
    private fun followAppTheme() = changeReaderSettings(
        readerSettings.copy(theme = AppThemeStore.theme(this)), reloadDocument = true,
    )

    private fun changeAnimationEnabled(value: Boolean) = changeReaderSettings(
        readerSettings.copy(animationEnabled = value), reloadDocument = false,
    )

    /** The page number on or off. The page's bottom margin changes with it, so the chapter is laid out again. */
    private fun changePageNumber(value: Boolean) = changeReaderSettings(
        readerSettings.copy(pageNumber = value), reloadDocument = true,
    )

    /** The Pages setting: Auto, One or Two. Shared with the page reader for books. */
    private fun changeTextPages(value: PageSpread) {
        if (value == textPages) return
        if (!loadingPage) savePosition()
        textPages = value
        layoutSettings.setPages(true, value)
        val pages = pageView ?: return
        if (updateTextColumns(pages.page.width, pages.page.height) && chapterLoadRequested && archive != null) {
            clearQueuedTurns()
            pages.endTurn()
            loadChapter()
        }
    }

    /** Works out how many pages share a page view of this size; true when that changed. */
    private fun updateTextColumns(width: Int, height: Int): Boolean {
        val layout = textPagesOnScreen(width, height, resources.displayMetrics.density, textPages)
        canShowTwoPages = layout.canShowTwo
        if (layout.columns == textColumns) return false
        textColumns = layout.columns
        publicationColumns = layout.columns
        return true
    }

    /**
     * The page is about to change size (a fold, a rotation, a window resize). When that changes how many
     * pages fit, the chapter is laid out again at the last settled place; otherwise it reflows in place.
     */
    private fun viewportChanging(width: Int, height: Int) {
        if (updateTextColumns(width, height) && chapterLoadRequested && archive != null) {
            clearQueuedTurns()
            pageView?.endTurn()
            loadChapter()
        } else prepareReflow()
    }

    private fun changeRotationPreference(value: DisplayRotationPreference) {
        if (value == rotationPreference) return
        rotationPreference = value
        DisplayRotationPreferences.writeAndApply(this, value)
    }

    private fun changeReaderSettings(value: ReaderSettings, reloadDocument: Boolean) {
        val normalized = value.normalized()
        if (normalized == readerSettings) return
        if (!loadingPage) savePosition()
        pageView?.endTurn()
        readerSettings = normalized
        publicationSettings = normalized
        ReaderPreferences(positions).write(normalized)
        webView?.settings?.textZoom = normalized.textZoom
        pageView?.animateTurns = normalized.effectiveAnimationEnabled
        applyReaderColors()
        if (reloadDocument && archive != null && webView != null) loadChapter()
    }

    private fun adjacentChoice(choices: List<Int>, current: Int, direction: Int): Int =
        if (direction < 0) choices.lastOrNull { it < current } ?: choices.first()
        else choices.firstOrNull { it > current } ?: choices.last()

    private fun turnPageFromControls(forward: Boolean) {
        val pages = pageView ?: return
        setControlsVisible(false)
        pages.post {
            if (pageView !== pages) return@post
            pages.endTurn()
            // A fully rendered page can remain marked busy after an interrupted curl.
            // Explicit buttons are the recovery path and must never stay inert behind that state.
            if (loadingPage && documentReady && pages.page.lastPage > 0) loadingPage = false
            turnPage(forward)
        }
    }

    /**
     * Turns one page. A tap or fling first has the page view copy the page off the screen (a frame or two,
     * off the UI thread) and then turns; a held curl and a turn made while another is still playing go
     * straight through.
     */
    private fun turnPage(forward: Boolean) {
        val pages = pageView ?: return
        if (pages.capturingTurn || (pages.turning && !pages.awaitingInteractiveNavigation) || queuedTurns.isNotEmpty()) {
            // A turn asked for while another is copying or playing is kept, in order, and starts as soon
            // as that one lands, which now lands quickly. Each tap is one page: none is lost or doubled.
            queuedTurns.addLast(forward)
            pages.hurry()
            if (!pages.capturingTurn && !pages.turning) startQueuedTurn()
            return
        }
        if (pages.awaitingInteractiveNavigation || loadingPage) performTurn(forward)
        else pages.captureForTurn {
            if (pageView === pages && !isFinishing && !isDestroyed) performTurn(forward)
        }
    }

    /** Turns asked for while another turn was still under way, oldest first. */
    private val queuedTurns = ArrayDeque<Boolean>()

    /** Starts the oldest queued turn, once the page is free. */
    private fun startQueuedTurn() {
        val pages = pageView ?: return queuedTurns.clear()
        if (queuedTurns.isEmpty() || pages.capturingTurn || pages.turning || isFinishing || isDestroyed) return
        if (loadingPage) return // The settling page reveals and finishes its turn, which starts the next.
        val forward = queuedTurns.removeFirst()
        pages.captureForTurn {
            if (pageView !== pages || isFinishing || isDestroyed) return@captureForTurn
            performTurn(forward)
            // The end of the book: no turn began, so the rest go the same way. Drop them.
            if (!pages.turning) { if (pageAtBoundary(forward)) queuedTurns.clear() else startQueuedTurn() }
        }
    }

    private fun pageAtBoundary(forward: Boolean): Boolean {
        val book = archive ?: return true
        val view = pageView?.page ?: return true
        return if (forward) chapter >= book.chapters.lastIndex && view.pageIndex >= view.lastPage
            else chapter <= 0 && view.pageIndex <= 0
    }

    /** Drops queued turns: the reader is going somewhere else (contents, search, a new layout). */
    private fun clearQueuedTurns() = queuedTurns.clear()

    private fun performTurn(forward: Boolean) {
        val pages = pageView ?: return
        val book = archive ?: return
        val continuesInteractiveTurn = pages.awaitingInteractiveNavigation
        if (pages.turning && !continuesInteractiveTurn) pages.endTurn()
        if (loadingPage) return
        val view = pages.page
        clearSelection()
        val target = view.pageIndex + if (forward) 1 else -1
        // A held curl shows its number when the finger lets go (onTurnCommitted); a tap or fling shows it now.
        pendingTurnPageNumber = turnTargetPageNumber(view.pageIndex, view.lastPage, forward)?.let {
            // Forward past the chapter's last page, the next chapter starts right after this one's pages.
            it + if (target in 0..view.lastPage) chapterPageOffset else chapterPageOffset + view.lastPage + 1
        }
        turnPageNumber = if (continuesInteractiveTurn) null else pendingTurnPageNumber
        if (target in 0..view.lastPage) {
            markReaderNavigation()
            turnOrigin = TurnOrigin(chapter, view.pageIndex, view.pageFraction)
            if (continuesInteractiveTurn) pages.commitInteractiveNavigation() else pages.beginTurn(forward)
            if (queuedTurns.isNotEmpty()) pages.hurry()
            view.openPage(target)
            savePosition()
            pages.revealTurn()
        } else {
            val next = chapter + if (forward) 1 else -1
            if (next !in book.chapters.indices) {
                pendingTurnPageNumber = null
                turnPageNumber = null
                Toast.makeText(this, if (forward) "End of book" else "Beginning of book", Toast.LENGTH_SHORT).show()
                return
            }
            markReaderNavigation()
            turnOrigin = TurnOrigin(chapter, view.pageIndex, view.pageFraction)
            if (continuesInteractiveTurn) pages.commitInteractiveNavigation() else pages.beginTurn(forward)
            if (queuedTurns.isNotEmpty()) pages.hurry()
            goTo(next, atEnd = !forward, keepTurn = true)
        }
    }

    private fun restoreCancelledTurn() {
        val pages = pageView ?: return
        val origin = turnOrigin ?: run { pages.completeCancellation(); return }
        restoringCancelledTurn = true
        restorePosition = origin.fraction
        positions.edit().putInt("$revision.chapter", origin.chapter)
            .putFloat("$revision.pageFraction", origin.fraction).apply()
        if (chapter != origin.chapter || !documentReady) {
            chapter = origin.chapter
            loadChapter()
            return
        }
        loadingPage = true
        pages.page.openPage(origin.page)
        var finished = false
        fun finishRestore() {
            if (finished || pageView !== pages || !pages.awaitingCancellationRestore) return
            finished = true
            loadingPage = false
            savePosition()
            pages.completeCancellation()
        }
        pages.page.postVisualStateCallback(navigationGeneration, object : WebView.VisualStateCallback() {
            override fun onComplete(requestId: Long) = finishRestore()
        })
        pages.page.postDelayed({ finishRestore() }, 400)
    }

    private fun goTo(index: Int, atEnd: Boolean = false, keepTurn: Boolean = false) {
        val book = archive ?: return
        if (index !in book.chapters.indices) return
        markReaderNavigation()
        if (!keepTurn) { clearQueuedTurns(); pageView?.endTurn() }
        chapter = index
        restorePosition = if (atEnd) 1f else 0f
        // An animated destination is speculative until the turn finishes. Keeping the
        // settled locator here also makes process recreation return to the outgoing page.
        if (!keepTurn) {
            positions.edit().putInt("$revision.chapter", chapter)
                .putFloat("$revision.pageFraction", restorePosition).apply()
            if (itemId.isNotEmpty() && revision.isNotEmpty()) runCatching {
                progressSession?.saveInBackground(itemId, revision, "book", progressLocator(chapter, restorePosition))
            }
        }
        loadChapter()
    }

    /** The slider let go at whole-book page [page] (from 0): open that page, in this chapter or another. */
    private fun goToBookPage(page: Int) {
        val book = archive ?: return
        val (target, fraction) = bookPagePosition(chapterWeights, measuredChapterPages, page)
        val index = target.coerceIn(book.chapters.indices)
        val view = pageView?.page
        clearQueuedTurns()
        pageView?.endTurn()
        clearSelection()
        markReaderNavigation()
        if (index == chapter && view != null && documentReady && !loadingPage) {
            val inChapter = (page - chapterPageOffset).coerceIn(0, view.lastPage)
            if (inChapter == view.pageIndex) return
            restorePosition = if (view.lastPage == 0) 0f else inChapter.toFloat() / view.lastPage
            view.openPage(inChapter)
            savePosition()
            return
        }
        chapter = index
        restorePosition = finitePageFraction(fraction)
        positions.edit().putInt("$revision.chapter", chapter).putFloat("$revision.pageFraction", restorePosition).apply()
        if (itemId.isNotEmpty() && revision.isNotEmpty()) runCatching {
            progressSession?.saveInBackground(itemId, revision, "book", progressLocator(chapter, restorePosition))
        }
        loadChapter()
    }

    /** Puts away the paragraph picked with a long press, and its mark on the page. */
    private fun clearSelection() {
        if (selectedParagraph == null) return
        selectedParagraph = null
        webView?.evaluateJavascript(SharedReaderScript.call("CloudShelfReader.clearParagraph()"), null)
    }

    /** A long press: picks the paragraph under the finger and shows it in the selection card. */
    private fun selectParagraphAt(x: Float, y: Float) {
        val view = webView ?: return
        if (loadingPage || !documentReady || pageView?.turning == true || view.width <= 0 || view.height <= 0) return
        val mark = if (readerSettings.theme == AppTheme.E_INK) "rgba(0,0,0,.16)" else "rgba(96,165,250,.30)"
        val colors = org.json.JSONObject().put("mark", mark)
        val script = SharedReaderScript.call("CloudShelfReader.paragraphAt(${x / view.width}, ${y / view.height}, $colors)")
        val generation = navigationGeneration
        view.evaluateJavascript(script) { result ->
            if (generation != navigationGeneration || webView !== view || loadingPage) return@evaluateJavascript
            val json = runCatching { org.json.JSONTokener(result).nextValue() as? String }.getOrNull()?.takeIf { it.isNotBlank() }
                ?: return@evaluateJavascript
            val picked = runCatching { org.json.JSONObject(json) }.getOrNull() ?: return@evaluateJavascript
            val text = picked.optString("text").takeIf { it.isNotBlank() } ?: return@evaluateJavascript
            showHeader = false
            selectedParagraph = SelectedParagraph(text, "${chapterLabel(chapter)}, page ${textPageLabel(shownPage, textColumns)}", picked.optInt("page", pageView?.page?.pageIndex ?: 0))
            view.performHapticFeedback(android.view.HapticFeedbackConstants.LONG_PRESS, android.view.HapticFeedbackConstants.FLAG_IGNORE_VIEW_SETTING)
        }
    }

    /** A double tap: opens the picture under the finger, if there is one, zoomable over the page. */
    private fun openImageAt(x: Float, y: Float) {
        val view = webView ?: return
        val book = archive ?: return
        if (loadingPage || !documentReady || pageView?.turning == true || view.width <= 0 || view.height <= 0) return
        view.evaluateJavascript(SharedReaderScript.call("CloudShelfReader.imageAt(${x / view.width}, ${y / view.height})")) { result ->
            val url = runCatching { org.json.JSONTokener(result).nextValue() as? String }.getOrNull()?.takeIf { it.isNotBlank() }
                ?: return@evaluateJavascript
            val uri = Uri.parse(url)
            if (!isPublicationUri(uri)) return@evaluateJavascript
            val path = uri.path?.removePrefix("/") ?: return@evaluateJavascript
            lifecycleScope.launch {
                val image = withContext(Dispatchers.IO) { runCatching { decodeZoomImage(book.read(path)) }.getOrNull() }
                    ?: return@launch
                if (archive !== book || isFinishing) { image.recycle(); return@launch }
                showHeader = false
                zoomedImage = image
            }
        }
    }

    private fun decodeZoomImage(bytes: ByteArray): android.graphics.Bitmap? {
        val bounds = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
        android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / sample > 4096) sample *= 2
        return android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size,
            android.graphics.BitmapFactory.Options().apply { inSampleSize = sample })
    }

    private fun loadChapter() {
        val book = archive ?: return
        loadingPage = true
        documentReady = false
        narrationMarkupReady = false
        illustrationNarrationMarkupReady = false
        lastNarrationWord = -1
        lastIllustrationNarrationWord = -1
        restoreFragment = false
        selectedParagraph = null
        reflowGeneration++ // Cancel all restores belonging to the previous document.
        // Distinguish A -> B -> A loads: a late onPageFinished(A) must not settle the new A.
        expectedUrl = Uri.parse(resourceUrl(book.chapters[chapter].path)).buildUpon()
            .appendQueryParameter("readerNavigation", (++navigationGeneration).toString()).build().toString()
        pageView?.page?.resetPagePosition()
        webView?.loadUrl(expectedUrl)
    }

    private fun openPageNote() {
        val pages = pageView ?: run {
            Toast.makeText(this, "The page is not ready yet.", Toast.LENGTH_SHORT).show()
            return
        }
        if (loadingPage) {
            Toast.makeText(this, "Wait for the page to finish loading.", Toast.LENGTH_SHORT).show()
            return
        }
        // A completed page remains safe to capture even if the visual turn effect
        // has not released its outgoing snapshot yet.
        if (pages.turning) pages.endTurn()
        savePosition()
        runCatching {
            // Two-page screens and the page number change the picture, so they are part of what a note is of.
            val identity = "page-grid-v3|${readerLayout.signature}|$revision|$chapter|${pages.page.pageIndex}|${readerSettings.noteSignature}|${pages.width}|${pages.height}" +
                (if (textColumns == 2) "|pages2" else "") + (if (!readerSettings.pageNumber) "|nonumber" else "")
            val key = java.security.MessageDigest.getInstance("SHA-256").digest(identity.toByteArray())
                .joinToString("") { "%02x".format(it) }
            val folder = java.io.File(filesDir, "book-notes/$key").apply { mkdirs() }
            val image = java.io.File(folder, "page.png")
            if (!image.exists()) {
                val bitmap = android.graphics.Bitmap.createBitmap(pages.width, pages.height, android.graphics.Bitmap.Config.ARGB_8888)
                try {
                    pages.draw(android.graphics.Canvas(bitmap))
                    val atomic = android.util.AtomicFile(image)
                    val out = atomic.startWrite()
                    try { check(bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, out)); atomic.finishWrite(out) }
                    catch (failure: Exception) { atomic.failWrite(out); throw failure }
                } finally { bitmap.recycle() }
            }
            val note = java.io.File(folder, "note.json")
            if (!note.exists()) note.writeText(org.json.JSONObject()
                .put("schemaVersion", 2).put("bookId", intent.getStringExtra("itemId"))
                .put("title", title).put("revision", revision).put("chapter", chapter)
                .put("page", pages.page.pageIndex).put("chapterPages", chapterPages).put("zoom", readerSettings.textZoom)
                .put("theme", readerSettings.theme.storedValue).put("layout", readerLayout.signature)
                .put("lineHeightPercent", readerSettings.lineHeightPercent)
                .put("pageMarginPx", readerSettings.pageMarginPx).put("fontFamily", readerSettings.font.storedValue)
                .put("width", pages.width).put("height", pages.height)
                // What lies below the page on screen, so the note puts its page in the same place.
                .put("footPx", run {
                    val location = IntArray(2).also(pages::getLocationInWindow)
                    (window.decorView.height - location[1] - pages.height).coerceAtLeast(0)
                })
                .put("createdAt", java.time.Instant.now().toString()).put("strokes", org.json.JSONArray()).toString())
            startActivity(Intent(this, BookNoteActivity::class.java).putExtra("noteId", key))
            @Suppress("DEPRECATION")
            overridePendingTransition(0, 0)
        }.onFailure { Toast.makeText(this, "Could not prepare page notes: ${it.message}", Toast.LENGTH_LONG).show() }
    }

    /** Records this chapter's laid-out pages for the current layout and recomputes the whole-book numbers. */
    private fun updateBookPages(pagesInChapter: Int) {
        val pages = pageView ?: return
        val layout = listOf(readerLayout.signature, readerSettings.textZoom, readerSettings.lineHeightPercent,
            readerSettings.pageMarginPx, readerSettings.font.storedValue, pages.width, pages.height).joinToString("|") +
            (if (textColumns == 2) "|pages2" else "") + (if (!readerSettings.pageNumber) "|nonumber" else "")
        val key = "$revision.pageCounts"
        val saved = runCatching { org.json.JSONObject(positions.getString(key, null) ?: "{}") }.getOrElse { org.json.JSONObject() }
        if (layout != measuredLayout) {
            measuredLayout = layout
            measuredChapterPages.clear()
            saved.optJSONObject(layout)?.let { counts -> counts.keys().forEach { c ->
                c.toIntOrNull()?.let { measuredChapterPages[it] = counts.optInt(c) }
            } }
        }
        if (measuredChapterPages[chapter] != pagesInChapter) {
            measuredChapterPages[chapter] = pagesInChapter
            // Keep only this layout's counts: a fold, rotation or settings change starts a new set.
            val counts = org.json.JSONObject()
            measuredChapterPages.forEach { (c, n) -> counts.put(c.toString(), n) }
            positions.edit().putString(key, org.json.JSONObject().put(layout, counts).toString()).apply()
        }
        chapterPageOffset = pagesBeforeChapter(chapterWeights, measuredChapterPages, chapter)
        bookPages = maxOf(bookPageCount(chapterWeights, measuredChapterPages), chapterPageOffset + pagesInChapter)
    }

    private fun savePosition() {
        val view = pageView?.page ?: return
        if (loadingPage || revision.isEmpty() || pageView?.turning == true) return
        pendingTurnPageNumber = null
        turnPageNumber = null
        val fraction = settledPageFraction(restorePosition, view.pageIndex, view.lastPage)
        restorePosition = fraction
        currentPage = view.pageIndex + 1
        chapterPages = view.lastPage + 1
        updateBookPages(view.lastPage + 1)
        progress = bookProgress(chapterWeights, chapter,
            if (chapter == chapterWeights.lastIndex && view.pageIndex == view.lastPage) 1f else fraction)
        positions.edit().putInt("$revision.chapter", chapter).putFloat("$revision.pageFraction", fraction).apply()
        if (itemId.isNotEmpty()) runCatching {
            val locator = progressLocator(chapter, fraction)
            narrationController?.takeIf { it.currentMediaItem?.mediaId == itemId }?.let {
                locator.put("audioPositionMs", it.currentPosition.coerceAtLeast(0))
            }
            saveWithTextPlace(view, locator, fraction)
        }
    }

    /**
     * Sends a settled page's place with its text place, so another screen opens on the same words.
     * The page is asked for the first character it shows unless that is already known for this page.
     * The answer takes a few milliseconds; if none comes, the place goes without it and other devices
     * fall back to the fraction.
     */
    private fun saveWithTextPlace(view: BookPageView.PageWebView, locator: org.json.JSONObject, fraction: Float) {
        val session = progressSession ?: return
        val id = itemId
        val content = revision
        val page = view.pageIndex
        val last = view.lastPage
        val request = ++textPlaceRequest
        fun send(offset: Int?) {
            if (offset != null) locator.put("offset", offset)
            runCatching { session.saveInBackground(id, content, "book", locator) }
        }
        if (pdfPages != null) { textPlace = null; send(null); return }
        val known = textPlace?.takeIf { it.chapter == chapter && it.pageIndex == page && it.lastPage == last }
        if (known != null) { textPlace = known.copy(fraction = fraction); send(known.offset); return }
        textPlace = null
        val atChapter = chapter
        var answered = false
        fun answer(offset: Int?) {
            if (answered) return
            answered = true
            if (request != textPlaceRequest) return // A later save carries the place.
            if (offset != null && chapter == atChapter && view.pageIndex == page && view.lastPage == last && restorePosition == fraction) {
                textPlace = TextPlace(atChapter, offset, page, last, fraction)
            }
            send(offset)
        }
        view.evaluateJavascript(SharedReaderScript.call("CloudShelfReader.pageStart($page)")) { result ->
            answer(result?.trim()?.toIntOrNull()?.takeIf { it >= 0 })
        }
        view.postDelayed({ answer(null) }, 400)
    }

    /**
     * The synced place. An EPUB's is its chapter and how far into it. A PDF's is its page, which the
     * page reader and other devices understand too; "TEXT" marks that it carries no page layout.
     */
    private fun progressLocator(chapter: Int, fraction: Float): org.json.JSONObject = pdfPages?.let { pages ->
        org.json.JSONObject().put("page", pages.pageAt(chapter, fraction)).put("fraction", 0.0).put("mode", "TEXT")
    } ?: org.json.JSONObject().put("page", chapter).put("fraction", fraction)

    /** Switches a PDF from its text edition to its pages, at the page being read. */
    private fun openPagesView() {
        val pages = pdfPages ?: return
        if (itemId.isEmpty()) return
        pageView?.endTurn()
        savePosition()
        ReaderLauncher.rememberPdfView(this, itemId, PdfView.PAGES)
        startActivity(ReaderLauncher.intent(this, itemId, ReaderEngine.PAGES, pages.pageAt(chapter, restorePosition)))
        finish()
        @Suppress("DEPRECATION")
        overridePendingTransition(0, 0)
    }

    private fun openSearch() {
        showHeader = false
        searchOpen = true
    }

    private fun closeSearch() {
        searchJob?.cancel()
        searchJob = null
        searchOpen = false
        searching = false
        searchQuery = ""
        searchHits = emptyList()
        searchCurrent = -1
        searchMessage = null
        pendingSearchJump = null
        webView?.evaluateJavascript(SharedReaderScript.call("CloudShelfReader.clearSearch()"), null)
    }

    /**
     * Searches the whole book in the background, chapter by chapter, from the archive on this device.
     * Results appear as each chapter is read; the first one is not opened until chosen.
     */
    private fun runSearch(query: String) {
        val book = archive ?: return
        searchJob?.cancel()
        searchQuery = query
        searchHits = emptyList()
        searchCurrent = -1
        pendingSearchJump = null
        val folded = SearchText.foldQuery(query)
        if (!SearchText.searchable(folded)) {
            searching = false
            searchMessage = if (folded.isEmpty()) null else "Type at least two letters"
            paintSearch()
            return
        }
        searchMessage = null
        searching = true
        val index = searchIndex?.takeIf { it.archive === book } ?: BookSearchIndex(book).also { searchIndex = it }
        lateinit var job: Job
        job = lifecycleScope.launch {
            try {
                index.search(query).flowOn(kotlinx.coroutines.Dispatchers.Default).collect { hits ->
                    searchHits = searchHits + hits
                    // Mark this chapter's matches as soon as they are known.
                    if (hits.first().chapter == chapter) paintSearch()
                }
                searchMessage = when {
                    searchHits.isEmpty() -> "No matches"
                    searchHits.size >= BookSearchIndex.MAX_HITS -> "Showing the first ${searchHits.size} matches"
                    else -> null
                }
                paintSearch()
            } finally {
                if (searchJob === job) searching = false
            }
        }
        searchJob = job
    }

    /** Opens result [index]: its chapter, the page holding it, with the match marked. */
    private fun openSearchHit(index: Int) {
        val hit = searchHits.getOrNull(index) ?: return
        searchCurrent = index
        clearQueuedTurns()
        pageView?.let { if (it.turning) it.endTurn() }
        pendingSearchJump = hit
        markReaderNavigation()
        if (hit.chapter == chapter && documentReady && !loadingPage) paintSearch()
        else goTo(hit.chapter)
    }

    private fun stepSearchHit(delta: Int) {
        if (searchHits.isEmpty()) return
        openSearchHit(
            if (searchCurrent < 0) (if (delta < 0) searchHits.lastIndex else 0)
            else (searchCurrent + delta).mod(searchHits.size),
        )
    }

    /**
     * Marks this chapter's matches on the page, the current result more strongly, and turns to the
     * current one when a jump to it is waiting. Runs after every settle, so a new font or size keeps them.
     */
    private fun paintSearch() {
        val view = pageView?.page ?: return
        if (!documentReady || loadingPage) return
        val current = searchHits.getOrNull(searchCurrent)?.takeIf { it.chapter == chapter }
        val jump = pendingSearchJump?.takeIf { it === current }
        val colors = org.json.JSONObject().apply {
            if (readerSettings.theme == AppTheme.E_INK) {
                put("match", "rgba(0,0,0,.16)"); put("current", "#2b2b28"); put("ink", "#ffffff")
            } else {
                put("match", "rgba(255,201,77,.42)"); put("current", "rgba(255,138,61,.78)"); put("ink", "#1d1b16")
            }
        }
        val query = if (searchOpen) searchQuery else ""
        val script = SharedReaderScript.call(
            "CloudShelfReader.search(${org.json.JSONObject.quote(query)}, ${current?.occurrence ?: -1}, " +
                "${current?.chapterMatches ?: -1}, ${current?.offsetFraction ?: 0f}, $colors)",
        )
        val generation = navigationGeneration
        val shownChapter = chapter
        view.evaluateJavascript(script) { result ->
            if (jump == null || pendingSearchJump !== jump || pageView?.page !== view) return@evaluateJavascript
            if (generation != navigationGeneration || shownChapter != chapter || loadingPage) return@evaluateJavascript
            pendingSearchJump = null
            val page = runCatching {
                org.json.JSONObject(org.json.JSONTokener(result).nextValue() as String).optInt("page", -1)
            }.getOrDefault(-1)
            android.util.Log.d(READER_LOG, "search jump chapter=$chapter result=$result from=${view.pageIndex}/${view.lastPage}")
            if (page < 0) return@evaluateJavascript
            if (page != view.pageIndex) {
                pageView?.endTurn()
                view.openPage(page)
            }
            savePosition()
        }
    }

    private fun prepareReflow() {
        clearQueuedTurns()
        loadingPage = true
        pageView?.endTurn()
        settleLayout()
    }

    private fun chapterLabel(index: Int): String =
        archive?.chapters?.getOrNull(index)?.label(index) ?: "Chapter ${index + 1}"

    private fun settleLayout() {
        val view = pageView?.page ?: return
        loadingPage = true
        val generation = ++reflowGeneration
        if (!documentReady) return // onPageFinished will schedule the current document.
        val url = expectedUrl
        val stable = PageLayoutStability()
        fun current() = pageView?.page === view && generation == reflowGeneration &&
            documentReady && expectedUrl == url && view.url == url
        fun layout() = PageLayout(view.width, view.height, view.lastPage, view.settings.textZoom)
        android.util.Log.d(READER_LOG, "settle gen=$generation chapter=$chapter layout=${readerLayout.signature}")
        // Post after native layout/settings changes, then wait for Chromium to acknowledge them.
        view.post {
            if (!current()) return@post
            var measuring = false
            val measure = object : Runnable {
                var anchorChecked = false
                var anchorPage: Int? = null
                override fun run() {
                    if (!current()) return
                    val observed = layout()
                    if (!stable.observe(observed)) { view.postDelayed(this, 50); return }
                    val fraction = if (restoreFragment) view.pageFraction else restorePosition
                    val anchor = textPlace?.takeIf { !restoreFragment && pdfPages == null && it.chapter == chapter && it.fraction == restorePosition }
                    if (anchor != null && !anchorChecked) {
                        // Ask the page which page holds the saved words, then measure again with the answer.
                        anchorChecked = true
                        val script = SharedReaderScript.call("CloudShelfReader.pageOfOffset(${anchor.offset})")
                        view.evaluateJavascript(script) { result ->
                            if (!current()) return@evaluateJavascript
                            anchorPage = result?.trim()?.toIntOrNull()?.takeIf { it >= 0 }
                            view.post(this)
                        }
                        return
                    }
                    val anchored = anchorPage?.takeIf { anchor != null && it <= view.lastPage }
                    if (anchor != null && anchored != null) textPlace = anchor.copy(pageIndex = anchored, lastPage = view.lastPage)
                    val target = anchored ?: pageIndexForFraction(fraction, view.lastPage)
                    android.util.Log.d(READER_LOG, "settle gen=$generation stable lastPage=${observed.lastPage} open=$target anchored=${anchored != null}")
                    view.openPage(target)
                    var finished = false
                    fun finish(source: String) {
                        if (finished || !current()) return
                        finished = true
                        val after = layout()
                        android.util.Log.d(READER_LOG, "settle gen=$generation $source lastPage=${after.lastPage} page=${view.pageIndex}")
                        if (after != observed) { settleLayout(); return }
                        restoreFragment = false
                        loadingPage = false
                        savePosition()
                        if (rsvpMode) syncRsvpPage(rsvpToken)
                        pageView?.revealTurn()
                        if (searchOpen) paintSearch()
                    }
                    view.postVisualStateCallback(generation.toLong(), object : WebView.VisualStateCallback() {
                        override fun onComplete(requestId: Long) = finish("drawn")
                    })
                    // Chromium only reports a visual state once it draws a frame. A page whose pixels did
                    // not change, which happens for the first page of an unscrolled vertical chapter, may
                    // never draw again, so do not let the reader wait forever for that report.
                    view.postDelayed({ finish("timeout") }, SETTLE_FRAME_TIMEOUT_MS)
                }
            }
            fun startMeasuring(source: String) {
                if (measuring || !current()) return
                measuring = true
                android.util.Log.d(READER_LOG, "settle gen=$generation measuring after $source")
                if (readerLayout.vertical) { view.post(measure); return }
                view.evaluateJavascript(HORIZONTAL_PAGE_FILL_SCRIPT) { result ->
                    if (!current()) return@evaluateJavascript
                    horizontalPagePitch(result, view.width)?.let { view.horizontalPagePitch = it }
                    view.post(measure)
                }
            }
            view.postVisualStateCallback(generation.toLong(), object : WebView.VisualStateCallback() {
                override fun onComplete(requestId: Long) = startMeasuring("drawn")
            })
            view.postDelayed({ startMeasuring("timeout") }, SETTLE_FRAME_TIMEOUT_MS)
        }
    }

    private fun connectNarrationController() {
        val token = SessionToken(this, ComponentName(this, BookNarrationService::class.java))
        val future = MediaController.Builder(this, token).buildAsync()
        narrationControllerFuture = future
        future.addListener({
            runCatching { future.get() }.onSuccess { controller ->
                if (isDestroyed) { controller.release(); return@onSuccess }
                narrationController = controller
                controller.addListener(object : Player.Listener {
                    override fun onIsPlayingChanged(isPlaying: Boolean) = updateNarrationPlayback()
                    override fun onMediaItemTransition(mediaItem: androidx.media3.common.MediaItem?, reason: Int) = updateNarrationPlayback()
                    override fun onPlaybackStateChanged(playbackState: Int) = updateNarrationPlayback()
                    override fun onPlayerError(error: androidx.media3.common.PlaybackException) {
                        narrationMessage = "Narration could not continue. Check the connection and try again."
                        updateNarrationPlayback()
                    }
                })
                narrationHandler.removeCallbacks(narrationTick)
                narrationHandler.post(narrationTick)
            }.onFailure {
                if (narration != null) narrationMessage = "Narration controls are not available."
            }
        }, androidx.core.content.ContextCompat.getMainExecutor(this))
    }

    private fun currentNarrationChapter(): RemoteBookNarrationChapter? {
        val path = archive?.chapters?.getOrNull(chapter)?.path ?: return null
        return narration?.chapters?.firstOrNull { it.href == path }
    }

    private fun readerVisualTimelinePositionMs(): Long = illustrationTimelinePosition(
        rsvpIndex = rsvpIndex.takeIf { rsvpMode },
        rsvpTotal = rsvpWindow?.total,
        wordStartsMs = currentNarrationChapter()?.wordStartsMs,
        narrationPositionMs = narrationPositionMs,
        resumeAudioPositionMs = resumeAudioPositionMs,
    )

    private fun narrationPositionForReader(): Long {
        if (resumeAudioPositionMs > 0 && !readerMovedSinceNarration) {
            return resumeAudioPositionMs.also { resumeAudioPositionMs = 0 }
        }
        val timing = currentNarrationChapter() ?: return 0
        if (timing.wordStartsMs.isEmpty()) return 0
        val fraction = pageView?.page?.pageFraction?.let(::finitePageFraction) ?: restorePosition
        val index = (fraction * (timing.wordStartsMs.size - 1)).toInt().coerceIn(timing.wordStartsMs.indices)
        return timing.wordStartsMs[index]
    }

    private fun matchingNarrationController(value: RemoteBookNarration): MediaController? =
        narrationController?.takeIf { controller ->
            controller.currentMediaItem?.mediaId == itemId &&
                controller.currentMediaItem?.mediaMetadata?.extras?.getString("audioSha256").equals(value.audio.sha256, true)
        }

    private fun toggleNarration() {
        if (rsvpMode) {
            toggleRsvpListeningMode()
            return
        }
        val value = narration ?: return
        matchingNarrationController(value)?.takeIf { it.isPlaying }?.let {
            it.pause()
            return
        }
        val generation = ++narrationStartGeneration
        narrationStartPending = true
        narrationMessage = "Preparing this page for listening…"
        resolveNarrationStartFromVisiblePage(generation)
    }

    private fun resolveNarrationStartFromVisiblePage(generation: Long) {
        if (!narrationStartPending || generation != narrationStartGeneration) return
        val timing = currentNarrationChapter()
        val view = webView
        if (timing == null || timing.wordStartsMs.isEmpty() || view == null) {
            completeNarrationStart(narrationPositionForReader())
            return
        }
        if (!documentReady || loadingPage || view.url != expectedUrl) return
        if (!narrationMarkupReady) {
            installNarrationMarkup(view)
            return
        }
        val expected = expectedUrl
        val expectedChapter = chapter
        val script = "window.CloudShelfReader ? CloudShelfReader.visibleWords() : ''"
        view.evaluateJavascript(script) { result ->
            if (!narrationStartPending || generation != narrationStartGeneration || chapter != expectedChapter ||
                webView !== view || view.url != expected) return@evaluateJavascript
            val visible = decodeVisibleNarrationWords(result)
            val value = narration ?: return@evaluateJavascript
            val controller = matchingNarrationController(value)
            val resumable = controller?.takeIf { it.playerError == null }?.currentPosition?.coerceAtLeast(0)
                ?: resumeAudioPositionMs.takeIf { it > 0 }
            val target = visible?.let {
                narrationTargetForVisibleWords(timing.wordStartsMs, timing.wordEndsMs, it, resumable)
            } ?: narrationPositionForReader()
            completeNarrationStart(target)
        }
    }

    private fun completeNarrationStart(positionMs: Long) {
        val value = narration ?: return
        val target = positionMs.coerceIn(0, value.audio.durationMs)
        val controller = matchingNarrationController(value)
        narrationStartPending = false
        resumeAudioPositionMs = 0L
        readerMovedSinceNarration = false
        narrationMessage = null
        if (controller != null && controller.playerError == null) {
            if (kotlin.math.abs(controller.currentPosition - target) > 250L) controller.seekTo(target)
            controller.setPlaybackSpeed(narrationSpeed)
            controller.play()
        } else {
            startNarrationAt(target)
        }
    }

    private fun startNarrationAt(positionMs: Long) {
        val value = narration ?: return
        narrationStartPending = false
        readerMovedSinceNarration = false
        narrationMessage = null
        BookNarrationService.play(
            this, itemId, value.audio.url, value.audio.sha256, revision, value.title, value.narrator, null,
            positionMs.coerceIn(0, value.audio.durationMs), narrationSpeed,
        )
        narrationPlaying = true
        narrationPositionMs = positionMs
    }

    private fun changeNarrationSpeed(value: Float) {
        val speed = normalizedNarrationPlaybackSpeed(value)
        narrationSpeed = speed
        positions.edit().putFloat(NARRATION_SPEED_KEY, speed).apply()
        narrationController?.takeIf { it.currentMediaItem?.mediaId == itemId }?.setPlaybackSpeed(speed)
    }

    private fun stepNarrationSpeed(direction: Int) = changeNarrationSpeed(steppedNarrationPlaybackSpeed(narrationSpeed, direction))

    private fun seekNarrationBy(deltaMs: Long) {
        val value = narration ?: return
        val controller = narrationController
        if (controller?.currentMediaItem?.mediaId == itemId) {
            controller.seekTo((controller.currentPosition + deltaMs).coerceIn(0, value.audio.durationMs))
            updateNarrationPlayback()
        } else {
            startNarrationAt((narrationPositionForReader() + deltaMs).coerceIn(0, value.audio.durationMs))
        }
    }

    private fun markReaderNavigation() {
        readerMovedSinceNarration = true
        narrationStartPending = false
        narrationStartGeneration++
        narrationController?.takeIf { it.currentMediaItem?.mediaId == itemId && it.playWhenReady }?.pause()
    }

    private fun updateNarrationPlayback() {
        val controller = narrationController ?: return
        val current = controller.currentMediaItem?.mediaId == itemId
        narrationPlaying = current && controller.isPlaying
        if (!current) return
        narrationPositionMs = controller.currentPosition.coerceAtLeast(0)
        if (controller.playbackState == Player.STATE_READY && narration != null && !readerMovedSinceNarration) {
            synchronizeNarration(narrationPositionMs)
        }
    }

    private fun synchronizeNarration(positionMs: Long) {
        val value = narration ?: return
        val spoken = value.chapters.filter { it.wordStartsMs.isNotEmpty() }
        if (spoken.isEmpty()) return
        val timing = spoken.lastOrNull { it.wordStartsMs.first() <= positionMs } ?: spoken.first()
        val readerChapter = archive?.chapters?.indexOfFirst { it.path == timing.href } ?: -1
        if (readerChapter < 0) return
        val word = wordAt(timing.wordStartsMs, positionMs)
        if (synchronizeRsvpToNarration(timing, readerChapter, word)) {
            lastNarrationChapter = timing.index
            return
        }
        if (readerChapter != chapter) {
            chapter = readerChapter
            restorePosition = if (timing.wordStartsMs.size <= 1) 0f else word.toFloat() / (timing.wordStartsMs.size - 1)
            loadChapter()
            lastNarrationChapter = timing.index
            return
        }
        val updatePage = documentReady && !loadingPage && narrationMarkupReady &&
            (lastNarrationChapter != timing.index || lastNarrationWord != word)
        val updateIllustrationText = illustrationMode && illustrationNarrationMarkupReady &&
            (lastIllustrationNarrationChapter != timing.index || lastIllustrationNarrationWord != word)
        if (!updatePage && !updateIllustrationText) return
        val script = "window.CloudShelfReader ? CloudShelfReader.highlight($word) : -1"
        if (updatePage) {
            lastNarrationChapter = timing.index
            lastNarrationWord = word
            val view = webView
            val nativePage = pageView?.page
            val expectedUrl = view?.url
            val expectedChapter = chapter
            view?.evaluateJavascript(script) { result ->
                if (nativePage == null || webView !== view || nativePage !== view || view.url != expectedUrl ||
                    chapter != expectedChapter || loadingPage) return@evaluateJavascript
                val targetPage = decodeNarrationPage(result, nativePage.lastPage) ?: return@evaluateJavascript
                if (nativePage.pageIndex != targetPage) nativePage.openPage(targetPage)
                else if (currentPage != targetPage + 1) savePosition()
            }
        }
        if (updateIllustrationText) {
            lastIllustrationNarrationChapter = timing.index
            lastIllustrationNarrationWord = word
            illustrationTextView?.evaluateJavascript(script, null)
        }
    }

    private fun synchronizeRsvpToNarration(
        timing: RemoteBookNarrationChapter,
        readerChapter: Int,
        word: Int,
    ): Boolean {
        if (!rsvpMode || !rsvpListening) return false
        if (readerChapter != chapter) {
            rsvpHandler.removeCallbacks(rsvpTick)
            rsvpPlaying = false
            rsvpLoading = true
            rsvpMessage = null
            rsvpWindow = null
            rsvpToken = null
            rsvpLastSyncedPage = -1
            rsvpPendingIndex = word
            chapter = readerChapter
            restorePosition = if (timing.wordStartsMs.size <= 1) 0f else word.toFloat() / (timing.wordStartsMs.size - 1)
            positions.edit().putInt("$revision.chapter", chapter).putFloat("$revision.pageFraction", restorePosition).apply()
            loadChapter()
            return true
        }
        val window = rsvpWindow ?: return false
        if (timing.wordStartsMs.size != window.total) {
            rsvpMessage = "Narration can play, but its word timing does not match this chapter. Rapid reading is paused."
            return false
        }
        if (rsvpLoading || word == rsvpIndex) return false
        val token = window.token(word)
        if (token == null) {
            requestRsvpWindow(webView ?: return false, word)
            return false
        }
        rsvpNarrationNeedsSeek = false
        rsvpIndex = word
        rsvpToken = token
        updateRsvpProgress(token, window.total)
        syncRsvpPage(token)
        if (token.index == token.sentenceEnd) saveRsvpCursor()
        if (token.visualBreak) {
            narration?.let(::matchingNarrationController)?.pause()
            narrationPlaying = false
            rsvpMessage = "This section includes visual content. Use page view to inspect it, or press Play to continue."
        } else {
            rsvpMessage = null
        }
        return false
    }

    private fun wordAt(starts: LongArray, positionMs: Long): Int {
        var low = 0
        var high = starts.lastIndex
        var found = 0
        while (low <= high) {
            val middle = (low + high) ushr 1
            if (starts[middle] <= positionMs) { found = middle; low = middle + 1 } else high = middle - 1
        }
        return found
    }

    private fun installNarrationMarkup(view: WebView) {
        val timing = currentNarrationChapter()
        if (timing == null || timing.wordStartsMs.isEmpty()) {
            narrationMarkupReady = false
            settleLayout()
            if (narrationStartPending) completeNarrationStart(narrationPositionForReader())
            return
        }
        val script = narrationMarkupScript(illustrationTranscript = false)
        view.evaluateJavascript(script) { result ->
            if (webView !== view || view.url != expectedUrl) return@evaluateJavascript
            narrationMarkupReady = result?.toIntOrNull() == timing.wordStartsMs.size
            if (!narrationMarkupReady) narrationMessage = "Narration can play, but this chapter cannot show synchronized highlighting."
            settleLayout()
            if (narrationStartPending) {
                if (narrationMarkupReady) view.post { resolveNarrationStartFromVisiblePage(narrationStartGeneration) }
                else completeNarrationStart(narrationPositionForReader())
            }
        }
    }

    private fun installIllustrationNarrationMarkup(view: WebView) {
        val path = view.url?.let(Uri::parse)?.path?.removePrefix("/")
        val timing = narration?.chapters?.firstOrNull { it.href == path }
        if (timing == null || timing.wordStartsMs.isEmpty()) {
            illustrationNarrationMarkupReady = false
            return
        }
        val expected = view.url
        view.evaluateJavascript(narrationMarkupScript(illustrationTranscript = true)) { result ->
            if (illustrationTextView !== view || view.url != expected) return@evaluateJavascript
            illustrationNarrationMarkupReady = result?.toIntOrNull() == timing.wordStartsMs.size
            lastIllustrationNarrationWord = -1
            lastIllustrationNarrationChapter = -1
            if (illustrationNarrationMarkupReady && narrationPositionMs > 0L) {
                view.post { synchronizeNarration(narrationPositionMs) }
            }
        }
    }

    private fun narrationMarkupScript(illustrationTranscript: Boolean): String =
        SharedReaderScript.call("CloudShelfReader.installNarration($illustrationTranscript)")

    private fun prefetchIllustration(image: com.sblock.cloudshelf.data.api.RemoteBookIllustration) {
        Coil.imageLoader(this).enqueue(
            ImageRequest.Builder(this).data(image.url).memoryCacheKey(image.sha256).diskCacheKey(image.sha256).build(),
        )
    }

    private fun formatFileSize(bytes: Long): String = android.text.format.Formatter.formatShortFileSize(this, bytes.coerceAtLeast(0))

    private fun formatCurrentTime(): String = android.text.format.DateFormat.getTimeFormat(this).format(java.util.Date())

    private fun formatNarrationSpeed(speed: Float): String = String.format(java.util.Locale.ROOT, "%.1fx", speed)

    private fun formatNarrationPosition(milliseconds: Long): String {
        val totalSeconds = milliseconds.coerceAtLeast(0) / 1000
        val hours = totalSeconds / 3600
        val minutes = totalSeconds % 3600 / 60
        val seconds = totalSeconds % 60
        return if (hours > 0) "%d:%02d:%02d".format(hours, minutes, seconds) else "%d:%02d".format(minutes, seconds)
    }

    private fun publicationClient(book: EpubArchive) = object : WebViewClient() {
        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse {
            val uri = request.url
            if (!isPublicationUri(uri) || request.method != "GET") return denied()
            val path = uri.path?.removePrefix("/") ?: return denied()
            return runCatching {
                val type = book.mediaType(path)
                val bytes = book.read(path)
                val html = type in listOf("text/html", "application/xhtml+xml")
                val result = if (html) readableEpubHtml(
                    bytes.toString(Charsets.UTF_8), publicationSettings, publicationLayout, publicationColumns,
                ).toByteArray() else bytes
                WebResourceResponse(if (html) "text/html" else type, "UTF-8", 200, "OK", mapOf(
                    "Content-Security-Policy" to "default-src 'none'; img-src 'self' data:; style-src 'self' 'unsafe-inline'; font-src 'self'; base-uri 'none'; form-action 'none'; frame-src 'none'",
                    "X-Content-Type-Options" to "nosniff",
                ), ByteArrayInputStream(result))
            }.getOrElse { denied() }
        }

        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
            if (!isPublicationUri(request.url)) {
                Toast.makeText(this@BookReaderActivity, "External links are disabled in the reader", Toast.LENGTH_SHORT).show()
                return true
            }
            val index = book.chapters.indexOfFirst { it.path == request.url.path?.removePrefix("/") }
            if (index < 0) return true
            if (index != chapter) { markReaderNavigation(); chapter = index; restorePosition = 0f }
            loadingPage = true
            documentReady = false
            reflowGeneration++
            expectedUrl = request.url.toString()
            restoreFragment = request.url.fragment != null
            return false
        }

        override fun onPageFinished(view: WebView, url: String) {
            if (webView !== view || view.url != url || expectedUrl != url) return
            documentReady = true
            installNarrationMarkup(view)
            if (rsvpMode) installRsvpIndex(view)
        }

        override fun onReceivedError(
            view: WebView,
            request: WebResourceRequest,
            failure: WebResourceError,
        ) {
            if (!request.isForMainFrame || webView !== view || expectedUrl != request.url.toString()) return
            documentReady = false
            if (pageView?.turning == true && turnOrigin != null && !restoringCancelledTurn) {
                restoreCancelledTurn()
            } else {
                loadingPage = false
                restoringCancelledTurn = false
                turnOrigin = null
                pendingTurnPageNumber = null
                turnPageNumber = null
                pageView?.endTurn()
                Toast.makeText(this@BookReaderActivity, "Could not open this chapter", Toast.LENGTH_SHORT).show()
            }
        }
    }

    private fun handleRsvpKey(keyCode: Int): Boolean {
        when (keyCode) {
            AndroidKeyEvent.KEYCODE_DPAD_CENTER,
            AndroidKeyEvent.KEYCODE_BUTTON_A,
            AndroidKeyEvent.KEYCODE_ENTER,
            AndroidKeyEvent.KEYCODE_SPACE -> toggleRsvpTransport()
            AndroidKeyEvent.KEYCODE_DPAD_LEFT -> advanceRsvp(-5)
            AndroidKeyEvent.KEYCODE_DPAD_RIGHT -> advanceRsvp(5)
            AndroidKeyEvent.KEYCODE_PAGE_UP,
            AndroidKeyEvent.KEYCODE_BUTTON_L1,
            AndroidKeyEvent.KEYCODE_MEDIA_REWIND -> moveRsvpToSentence(false)
            AndroidKeyEvent.KEYCODE_PAGE_DOWN,
            AndroidKeyEvent.KEYCODE_BUTTON_R1,
            AndroidKeyEvent.KEYCODE_MEDIA_FAST_FORWARD -> moveRsvpToSentence(true)
            AndroidKeyEvent.KEYCODE_MINUS,
            AndroidKeyEvent.KEYCODE_NUMPAD_SUBTRACT -> changeRsvpTransportSpeed(-1)
            AndroidKeyEvent.KEYCODE_PLUS,
            AndroidKeyEvent.KEYCODE_EQUALS,
            AndroidKeyEvent.KEYCODE_NUMPAD_ADD -> changeRsvpTransportSpeed(1)
            else -> return false
        }
        return true
    }

    override fun onStart() {
        super.onStart()
        activityTracker?.start()
        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        if (wasStopped) followNewerPlace()
    }

    /**
     * A reader left open while another device read on would show its old place, and its next page
     * turn would save that over the newer one. Back on screen, it asks the server, and reopens at
     * the newer place if another device has one. A place this device has not uploaded yet, as
     * while narration plays in the background, always stays.
     */
    private fun followNewerPlace() {
        val session = progressSession ?: return
        val id = itemId ?: return
        if (archive == null || revision.isEmpty() || rsvpMode) return
        val app = application as CloudShelfApplication
        lifecycleScope.launch {
            val refresh = launch(Dispatchers.IO) { runCatching { app.progressSync.refresh() } }
            withTimeoutOrNull(4_000) { refresh.join() }
            val newer = withContext(Dispatchers.IO) { session.newer(id, revision, "book")?.optJSONObject("locator") } ?: return@launch
            val fraction = pageView?.page?.pageFraction?.let(::finitePageFraction) ?: restorePosition
            val here = progressLocator(chapter, fraction)
            // Another device that opened at this device's place sends it back with its own fraction.
            val sameText = newer.optInt("offset", -1).let { it >= 0 && newer.optInt("page", -1) == chapter && textPlace?.chapter == chapter && textPlace?.offset == it }
            val samePlace = sameText || newer.optInt("page", -1) == here.getInt("page") &&
                kotlin.math.abs(newer.optDouble("fraction", 0.0) - here.getDouble("fraction")) < 0.001
            if (samePlace || rsvpMode || !lifecycle.currentState.isAtLeast(androidx.lifecycle.Lifecycle.State.STARTED)) return@launch
            recreate()
        }
    }

    override fun onStop() {
        wasStopped = true
        activityTracker?.stop()
        window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        super.onStop()
    }

    override fun onUserInteraction() {
        super.onUserInteraction()
        activityTracker?.touch()
    }

    override fun onPause() {
        if (rsvpMode) pauseRsvp()
        val pages = pageView
        val origin = turnOrigin
        if (pages?.shouldRestoreOriginOnInterruption == true && origin != null) {
            // The destination WebView is only a preview while the finger is down. Put
            // the settled locator back before removing the PixelCopy cover.
            restorePosition = origin.fraction
            positions.edit().putInt("$revision.chapter", origin.chapter)
                .putFloat("$revision.pageFraction", origin.fraction).apply()
            pages.endTurn()
            if (chapter != origin.chapter || !documentReady) {
                chapter = origin.chapter
                loadChapter()
            } else {
                pages.page.openPage(origin.page)
            }
            turnOrigin = null
        } else {
            pages?.endTurn()
            turnOrigin = null
        }
        savePosition()
        super.onPause()
    }
    override fun onDestroy() {
        reflowGeneration++
        documentReady = false
        narrationHandler.removeCallbacks(narrationTick)
        rsvpHandler.removeCallbacks(rsvpTick)
        window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val controller = narrationController
        if (controller != null) controller.release() else narrationControllerFuture?.let(MediaController::releaseFuture)
        narrationController = null
        narrationControllerFuture = null
        searchJob?.cancel()
        clearQueuedTurns()
        pageView?.page?.onViewportChanging = null
        pageView?.endTurn()
        pageView = null
        webView?.stopLoading()
        webView?.destroy()
        webView = null
        illustrationTextView?.stopLoading()
        illustrationTextView?.destroy()
        illustrationTextView = null
        archive?.close()
        super.onDestroy()
    }

    companion object {
        private const val HOST = "epub.cloudshelf.invalid"
        private const val NARRATION_SPEED_KEY = "narrationPlaybackSpeed"
        fun intent(context: Context, itemId: String) = ReaderLauncher.intent(context, itemId, ReaderEngine.TEXT)
        private fun resourceUrl(path: String) = Uri.Builder().scheme("https").authority(HOST).path("/$path").build().toString()
        private fun isPublicationUri(uri: Uri) = uri.scheme == "https" && uri.host == HOST && uri.port == -1 && uri.userInfo == null
        private fun denied() = WebResourceResponse("text/plain", "UTF-8", 403, "Blocked", emptyMap(), ByteArrayInputStream("Resource unavailable".toByteArray()))

    }
}

internal fun illustrationTimelinePosition(
    rsvpIndex: Int?,
    rsvpTotal: Int?,
    wordStartsMs: LongArray?,
    narrationPositionMs: Long,
    resumeAudioPositionMs: Long,
): Long {
    if (rsvpIndex != null) {
        if (wordStartsMs != null && wordStartsMs.size == rsvpTotal) {
            wordStartsMs.getOrNull(rsvpIndex)?.let { return it }
        }
        return wordStartsMs?.firstOrNull() ?: 0L
    }
    return narrationPositionMs.takeIf { it > 0 } ?: resumeAudioPositionMs
}

/**
 * The page label for a screen of the text reader. With two pages up, a screen is a pair, so screen 2
 * reads "3–4", as facing pages do in the page reader. The total is pages, not screens.
 */
internal fun textPageLabel(screen: Int, columns: Int): String =
    if (columns == 2) "${screen * 2 - 1}–${screen * 2}" else "$screen"
