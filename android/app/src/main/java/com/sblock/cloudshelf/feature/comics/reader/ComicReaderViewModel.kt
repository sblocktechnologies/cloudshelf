package com.sblock.cloudshelf.feature.comics.reader

import android.app.ActivityManager
import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.viewModelScope
import com.sblock.cloudshelf.BuildConfig
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.feature.comics.reader.data.ComicActions
import com.sblock.cloudshelf.feature.comics.reader.data.ComicSourceResolver
import com.sblock.cloudshelf.feature.comics.reader.data.ReaderLayoutSettings
import com.sblock.cloudshelf.feature.comics.reader.data.ReaderProgressStore
import com.sblock.cloudshelf.feature.comics.reader.document.ComicDocument
import com.sblock.cloudshelf.feature.comics.reader.document.ComicDocumentException
import com.sblock.cloudshelf.feature.comics.reader.document.RenderRequest
import com.sblock.cloudshelf.feature.comics.reader.render.BitmapLease
import com.sblock.cloudshelf.feature.comics.reader.render.PreviewRenderer
import com.sblock.cloudshelf.feature.comics.reader.text.TextLayer
import com.sblock.cloudshelf.feature.comics.reader.text.TextLayerStore
import com.sblock.cloudshelf.feature.comics.reader.text.TextLookup
import com.sblock.cloudshelf.feature.books.ReaderPreferences
import com.sblock.cloudshelf.feature.books.ReaderSettings
import com.sblock.cloudshelf.feature.reader.PdfDocumentSummary
import com.sblock.cloudshelf.feature.reader.PdfTextLayer
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlin.coroutines.coroutineContext
import kotlin.math.abs
import kotlin.math.roundToInt

sealed interface NativeReaderUiState {
    data object Loading : NativeReaderUiState
    data class AwaitingViewport(val pageIndex: Int, val pageCount: Int) : NativeReaderUiState
    data class RenderedPage(val pageIndex: Int, val bitmap: BitmapLease, val regionIndex: Int = 0, val renderScale: Float = 1f)
    data class Page(
        val reader: ReaderState,
        val title: String,
        val pages: List<RenderedPage>,
        val zoom: ReaderZoomState,
        val chromeVisible: Boolean,
        val focusRequestId: Int,
        val layout: ReaderLayoutResult,
        val isRendering: Boolean = false,
    ) : NativeReaderUiState {
        val pageIndex: Int get() = reader.pageIndex
        val pageCount: Int get() = reader.pageCount
        val bitmap: BitmapLease get() = pages.firstOrNull { it.pageIndex == reader.pageIndex }?.bitmap ?: pages.first().bitmap
    }
    data class DownloadRequired(
        val itemId: String,
        val expectedSha256: String,
        val title: String,
        val fileName: String,
        val expectedBytes: Long,
        val status: String = "REMOTE",
        val progress: Float = 0f,
        val error: String? = null,
    ) : NativeReaderUiState
    data class Error(
        val message: String,
        val retryable: Boolean,
        val previousPage: Page? = null,
        val failedPageIndex: Int? = null,
        val pageCount: Int? = null,
    ) : NativeReaderUiState
}

class ComicReaderViewModel(application: Application, private val savedState: SavedStateHandle) : AndroidViewModel(application) {
    private val app = application as CloudShelfApplication
    private val preferences = app.getSharedPreferences("cloudshelf_settings", Application.MODE_PRIVATE)
    private val memoryClass = (application.getSystemService(Application.ACTIVITY_SERVICE) as ActivityManager).memoryClass
    private val renderer = PreviewRenderer(minOf(96L * 1024 * 1024, memoryClass.toLong() * 1024 * 1024 / 2))
    private val progressSession = app.progressSync.session()
    // Progress syncs under the item's own kind, so a PDF in a book library shares one position between
    // this reader and the text reader, which saves the same page-based locator.
    private var progressKind = "comic"
    private val progress = ReaderProgressStore(app.database.readerProgressDao(), preferences,
        onSave = { cp -> progressSession.save(cp.itemId, cp.fileSha256.lowercase(), progressKind, org.json.JSONObject()
            .put("page", cp.pageIndex).put("fraction", cp.withinPageFraction).put("mode", cp.mode.name).put("direction", cp.directionOverride?.name ?: "")) },
        onRestore = { id, hash, version -> progressSession.resolved(id, hash.lowercase(), progressKind)?.getJSONObject("locator")?.let { locator ->
            // A locator saved by the text reader has no page layout; keep this device's usual one.
            ReaderCheckpoint(id, hash, version, locator.getInt("page"), locator.optDouble("fraction", 0.0),
                ReaderMode.parse(locator.optString("mode")) ?: defaultMode(),
                runCatching { ReadingDirection.valueOf(locator.optString("direction")) }.getOrNull(), System.currentTimeMillis())
        } },
        defaultModeKey = ::defaultModeKey,
    )
    private val comicActions = ComicActions(application)
    private val layoutSettings = ReaderLayoutSettings(preferences)
    private val resolver = ComicSourceResolver(
        application,
        app.database.catalogDao(),
        renderer,
        preferences.getString("server_url", BuildConfig.SERVER_URL) ?: BuildConfig.SERVER_URL,
        { preferences.getString("access_token", null) },
    )
    private val textLayers = TextLayerStore(
        application,
        { preferences.getString("server_url", BuildConfig.SERVER_URL) ?: BuildConfig.SERVER_URL },
        { preferences.getString("access_token", null) },
    )
    private val mutableState = MutableStateFlow<NativeReaderUiState>(NativeReaderUiState.Loading)
    val state: StateFlow<NativeReaderUiState> = mutableState.asStateFlow()
    /** OCR text boxes for the open document, or null until a layer is known. Never blocks rendering. */
    private val mutableTextLayer = MutableStateFlow<TextLayer?>(null)
    val textLayer: StateFlow<TextLayer?> = mutableTextLayer.asStateFlow()
    /** The text box currently open in the lookup card. */
    private val mutableLookup = MutableStateFlow<TextLookup?>(null)
    val lookup: StateFlow<TextLookup?> = mutableLookup.asStateFlow()
    /** Whether every OCR text box is outlined on the page, a reader preference. */
    private val mutableShowTextBoxes = MutableStateFlow(preferences.getBoolean(PREF_SHOW_TEXT_BOXES, false))
    val showTextBoxes: StateFlow<Boolean> = mutableShowTextBoxes.asStateFlow()
    private var textLayerJob: Job? = null

    private val pdfStore = app.pdfDocuments
    private val mutableInfo = MutableStateFlow(ReaderDocumentInfo())
    val info: StateFlow<ReaderDocumentInfo> = mutableInfo.asStateFlow()
    /** A PDF's outline and text availability, or null for a comic archive or until the server answers. */
    private val mutableDocument = MutableStateFlow<PdfDocumentSummary?>(null)
    val pdfDocument: StateFlow<PdfDocumentSummary?> = mutableDocument.asStateFlow()
    private val mutableSearch = MutableStateFlow(ReaderSearchState())
    val search: StateFlow<ReaderSearchState> = mutableSearch.asStateFlow()
    private val mutableSelection = MutableStateFlow<ReaderTextSelection?>(null)
    val selection: StateFlow<ReaderTextSelection?> = mutableSelection.asStateFlow()
    // Page-turn animation is the text reader's own setting, so a change made in either reader shows in
    // both. The theme is the app's, and the screen takes it from the composition.
    private val readerPreferences = ReaderPreferences(application.getSharedPreferences("epub_reader", Application.MODE_PRIVATE))
    private val mutableReaderSettings = MutableStateFlow(readerPreferences.read(com.sblock.cloudshelf.ui.theme.AppThemeStore.theme(application)))
    internal val readerSettings: StateFlow<ReaderSettings> = mutableReaderSettings.asStateFlow()
    /** Counts requests to open the reading controls, made by the system Back gesture. */
    private var pdfText: PdfTextLayer? = null
    private var documentJob: Job? = null
    private var searchJob: Job? = null
    private var selectionJob: Job? = null

    private var itemId: String? = null
    private var title = "Reader"
    private var document: ComicDocument? = null
    private var readerState: ReaderState? = null
    private var settledState: ReaderState? = null
    private var zoomState = ReaderZoomState()
    // Untapped, the reader shows the page and its number, like the text reader. A tap brings the header.
    private var chromeVisible = false
    private var focusRequestId = 0
    private var viewportWidth = 0
    private var viewportHeight = 0
    private var viewportDensity = 1f
    private var insets = ReaderInsets()
    private var hinge: ReaderHinge? = null
    private var loadJob: Job? = null
    private var renderJob: Job? = null
    private var prefetchJob: Job? = null
    /** Width over height of the open document's typical page, or null when it cannot tell. */
    private var pageAspect: Float? = null
    /** The Pages setting for the open document's kind. */
    private var pages = PageSpread.AUTO
    /** The page being read when a turn that follows the finger began, until the finger lets go. */
    private var dragOrigin: ReaderState? = null
    /** +1 after a turn forward, -1 after a turn back: the pages ahead on that side are rendered first. */
    private var lastTurn = 1
    private var turnRequestedAt = 0L
    private var renderRequestId = 0L
    private var activeRenderRequestId = 0L
    private var refreshJob: Job? = null
    private var detailJob: Job? = null
    private var saveJob: Job? = null
    private var downloadJob: Job? = null
    private var pendingProgressSave = false
    private var catalogRefreshRequired = false

    /** Opens [itemId]. [startPage] is a zero-based page to open at instead of the saved place. */
    fun open(itemId: String, startPage: Int? = null) {
        if (this.itemId == itemId && document != null) return
        this.itemId = itemId
        loadJob?.cancel()
        renderJob?.cancel()
        prefetchJob?.cancel()
        refreshJob?.cancel()
        detailJob?.cancel()
        downloadJob?.cancel()
        textLayerJob?.cancel()
        documentJob?.cancel()
        searchJob?.cancel()
        selectionJob?.cancel()
        mutableTextLayer.value = null
        mutableLookup.value = null
        mutableDocument.value = null
        mutableSearch.value = ReaderSearchState()
        mutableSelection.value = null
        pdfText = null
        document?.close()
        document = null
        settledState = null
        dragOrigin = null
        pendingProgressSave = false
        publishState(NativeReaderUiState.Loading)
        loadJob = viewModelScope.launch {
            var opened: ComicDocument? = null
            var downloadStatus = "REMOTE"
            var downloadProgress = 0f
            var downloadError: String? = null
            try {
                val snapshot = withContext(Dispatchers.IO) { app.database.catalogDao().item(itemId) }
                title = snapshot?.item?.title ?: "Reader"
                val isBook = snapshot?.item?.type == "book"
                val isPdf = snapshot?.files?.sortedBy { it.ordinal }?.let { files -> files.firstOrNull { it.role == "primary" } ?: files.firstOrNull() }
                    ?.let { it.mediaType.equals("application/pdf", true) || it.name.endsWith(".pdf", true) } == true
                progressKind = if (isBook) "book" else "comic"
                pages = layoutSettings.pages(isBook)
                mutableInfo.value = ReaderDocumentInfo(itemId, isBook, isPdf)
                mutableReaderSettings.value = readerPreferences.read(com.sblock.cloudshelf.ui.theme.AppThemeStore.theme(getApplication()))
                downloadStatus = snapshot?.item?.downloadState ?: "REMOTE"
                downloadProgress = snapshot?.item?.downloadProgress ?: 0f
                downloadError = snapshot?.item?.downloadError
                // Remote progress is worth a short wait, but a slow server or a sync already holding the
                // outbox lock must not keep the reader on "Opening comic". The refresh keeps running in
                // the background and the reader opens with the best progress it has.
                val refresh = viewModelScope.launch { runCatching { app.progressSync.refresh() } }
                withTimeoutOrNull(PROGRESS_REFRESH_WAIT_MILLIS) { refresh.join() }
                val active = withContext(Dispatchers.IO) { resolver.open(itemId) }
                opened = active
                var restored = progress.restore(
                    itemId, active.revision.sha256, active.pageCount, active.revision.manifestVersion,
                    snapshot?.comic?.readingDirection,
                )
                if (savedState.get<String>(KEY_ITEM_ID) == itemId && savedState.get<String>(KEY_SHA).equals(active.revision.sha256, true)) {
                    restored = restored.copy(
                        pageIndex = (savedState.get<Int>(KEY_PAGE) ?: restored.pageIndex).coerceIn(0, restored.pageCount - 1),
                        withinPageFraction = (savedState.get<Double>(KEY_FRACTION) ?: restored.withinPageFraction).coerceIn(0.0, 1.0),
                    )
                    zoomState = ReaderZoomState(
                        scale = (savedState.get<Float>(KEY_SCALE) ?: 1f).coerceIn(1f, ReaderInteraction.MAX_SCALE),
                        panXFraction = (savedState.get<Float>(KEY_PAN_X) ?: 0f).coerceIn(-1f, 1f),
                        panYFraction = (savedState.get<Float>(KEY_PAN_Y) ?: 0f).coerceIn(-1f, 1f),
                    )
                } else {
                    zoomState = ReaderZoomState()
                    // Coming from the text view: open at the page being read there.
                    if (startPage != null && startPage != restored.pageIndex) {
                        restored = restored.copy(pageIndex = startPage.coerceIn(0, restored.pageCount - 1), withinPageFraction = 0.0)
                        pendingProgressSave = true
                    }
                }
                pageAspect = typicalPageAspect(active)
                lastTurn = 1
                document = active
                readerState = restored
                settledState = restored
                catalogRefreshRequired = false
                publishState(NativeReaderUiState.AwaitingViewport(restored.pageIndex, restored.pageCount))
                renderCurrent()
                if (isPdf) loadPdfDocument(itemId, active.revision.sha256) else loadTextLayer(itemId, active.revision.sha256)
            } catch (_: CancellationException) {
                opened?.takeIf { it !== document }?.close()
                throw CancellationException()
            } catch (required: ComicDocumentException.DownloadRequired) {
                val state = NativeReaderUiState.DownloadRequired(
                    required.itemId, required.expectedSha256, title, required.fileName, required.expectedBytes,
                    downloadStatus, downloadProgress, downloadError,
                )
                publishState(state)
                // A PDF is read from its own file, so opening one fetches it straight away, like a book.
                // After a failed download the reader waits for Retry instead of looping.
                if (downloadStatus in ACTIVE_DOWNLOAD_STATES) observeRequiredDownload(state, enqueue = false)
                else if (downloadStatus != "ERROR") observeRequiredDownload(state, enqueue = true)
            } catch (error: Exception) {
                opened?.takeIf { it !== document }?.close()
                publishState(NativeReaderUiState.Error(message(error), error !is ComicDocumentException.Unsupported))
            }
        }
    }

    private fun loadTextLayer(itemId: String, documentSha256: String) {
        textLayerJob = viewModelScope.launch {
            runCatching { textLayers.cached(documentSha256) }.getOrNull()?.let { cached ->
                if (document?.revision?.sha256.equals(documentSha256, ignoreCase = true)) mutableTextLayer.value = cached
            }
            runCatching { textLayers.refresh(itemId, documentSha256) }.getOrNull()?.let { fresh ->
                if (document?.revision?.sha256.equals(documentSha256, ignoreCase = true)) {
                    mutableTextLayer.value = fresh
                    mutableLookup.value = null
                }
            }
        }
    }

    // A manga layout chosen for comics must not carry over to a PDF book, so each kind remembers its own.
    private fun defaultModeKey(): String = layoutSettings.modeKey(progressKind == "book")

    private fun defaultMode(): ReaderMode = layoutSettings.defaultMode(progressKind == "book")

    /** Loads a PDF's outline and text availability: the cached copy at once, then a refresh. Never blocks pages. */
    private fun loadPdfDocument(itemId: String, documentSha256: String) {
        documentJob = viewModelScope.launch {
            fun current() = document?.revision?.sha256.equals(documentSha256, ignoreCase = true)
            runCatching { pdfStore.cachedSummary(documentSha256) }.getOrNull()?.let { if (current()) mutableDocument.value = it }
            runCatching { pdfStore.refreshSummary(itemId, documentSha256) }.getOrNull()?.let { if (current()) mutableDocument.value = it }
        }
    }

    private suspend fun pdfTextLayer(): PdfTextLayer? {
        pdfText?.let { return it }
        val id = itemId ?: return null
        val sha = document?.revision?.sha256 ?: return null
        return pdfStore.textLayer(id, sha)?.also { if (document?.revision?.sha256.equals(sha, ignoreCase = true)) pdfText = it }
    }

    fun openSearch() {
        mutableSelection.value = null
        mutableSearch.value = mutableSearch.value.copy(active = true)
    }

    fun closeSearch() {
        searchJob?.cancel()
        mutableSearch.value = ReaderSearchState()
    }

    /** Searches the whole document. Results arrive in [search]; the first one is not opened until chosen. */
    fun search(query: String) {
        searchJob?.cancel()
        val trimmed = query.trim()
        if (trimmed.length < 2) {
            mutableSearch.value = ReaderSearchState(active = true, query = query)
            return
        }
        mutableSearch.value = ReaderSearchState(active = true, query = query, searching = true)
        searchJob = viewModelScope.launch {
            val layer = runCatching { pdfTextLayer() }.getOrNull()
            if (layer == null) {
                mutableSearch.value = ReaderSearchState(active = true, query = query, message = "Search needs the server the first time. Try again when it is reachable.")
                return@launch
            }
            val hits = withContext(Dispatchers.Default) { layer.search(trimmed) }
            mutableSearch.value = ReaderSearchState(
                active = true, query = query, hits = hits,
                message = if (hits.isEmpty()) "No matches" else null,
            )
        }
    }

    /** Opens search result [index] and remembers it as the current one. */
    fun openSearchHit(index: Int) {
        val state = mutableSearch.value
        val hit = state.hits.getOrNull(index) ?: return
        mutableSearch.value = state.copy(current = index)
        goToPage(hit.page)
    }

    fun stepSearchHit(delta: Int) {
        val state = mutableSearch.value
        if (state.hits.isEmpty()) return
        openSearchHit(if (state.current < 0) 0 else (state.current + delta).mod(state.hits.size))
    }

    /** Picks the paragraph under a long press, given as fractions of page [pageIndex]. */
    fun selectTextAt(pageIndex: Int, fractionX: Float, fractionY: Float) {
        if (!mutableInfo.value.isPdf) return
        selectionJob?.cancel()
        selectionJob = viewModelScope.launch {
            val page = runCatching { pdfTextLayer() }.getOrNull()?.page(pageIndex) ?: return@launch
            val block = page.blockAt(fractionX, fractionY) ?: return@launch
            val text = page.blockText(block)
            if (text.isNotBlank()) mutableSelection.value = ReaderTextSelection(pageIndex, text, page.blockRects(block))
        }
    }

    fun clearSelection() { mutableSelection.value = null }

    /** Jumps to a page from the slider, the contents list or a search result, in any layout. */
    fun goToPage(pageIndex: Int) {
        val current = readerState ?: return
        val updated = ReaderReducer.reduce(current, ReaderAction.SelectPage(pageIndex))
        if (updated.pageIndex == current.pageIndex && updated.withinPageFraction == current.withinPageFraction) return
        readerState = updated
        zoomState = ReaderZoomState()
        mutableLookup.value = null
        mutableSelection.value = null
        pendingProgressSave = true
        publishRequestedPage()
        renderCurrent()
    }

    fun setTurnAnimation(enabled: Boolean) = updateReaderSettings { it.copy(animationEnabled = enabled) }

    /** The Page number setting, shared with the text reader through the same preferences. */
    fun setPageNumber(shown: Boolean) = updateReaderSettings { it.copy(pageNumber = shown) }

    private fun updateReaderSettings(change: (ReaderSettings) -> ReaderSettings) {
        val updated = change(mutableReaderSettings.value).normalized()
        if (updated == mutableReaderSettings.value) return
        mutableReaderSettings.value = updated
        readerPreferences.write(updated)
    }


    /** Opens the lookup card on a text box, or moves it there. The reader state, progress, and rendering do not change. */
    fun openLookup(pageIndex: Int, boxIndex: Int) {
        val page = mutableTextLayer.value?.page(pageIndex) ?: return
        if (boxIndex !in page.boxes.indices) return
        mutableLookup.value = TextLookup(pageIndex, boxIndex)
    }

    fun closeLookup() { mutableLookup.value = null }

    /** Steps to the previous or next box on the same page in manga reading order. */
    fun stepLookup(delta: Int) {
        val current = mutableLookup.value ?: return
        val page = mutableTextLayer.value?.page(current.pageIndex) ?: return
        page.step(current.boxIndex, delta)?.let { target -> mutableLookup.value = current.copy(boxIndex = target) }
    }

    fun setShowTextBoxes(show: Boolean) {
        if (mutableShowTextBoxes.value == show) return
        mutableShowTextBoxes.value = show
        preferences.edit().putBoolean(PREF_SHOW_TEXT_BOXES, show).apply()
    }

    fun setViewport(width: Int, height: Int, density: Float = 1f) {
        if (width <= 0 || height <= 0 || density <= 0f) return
        if (width == viewportWidth && height == viewportHeight && density == viewportDensity) return
        viewportWidth = width
        viewportHeight = height
        viewportDensity = density
        renderCurrent()
    }

    fun setInsets(value: ReaderInsets) {
        if (insets == value) return
        insets = value
        renderCurrent()
    }

    fun setHinge(value: ReaderHinge?) {
        if (hinge == value) return
        hinge = value
        renderCurrent()
    }

    fun move(delta: Int) = navigate(if (delta >= 0) ReaderAction.Next else ReaderAction.Previous)
    fun physicalLeft() = navigate(ReaderAction.PhysicalLeft)
    fun physicalRight() = navigate(ReaderAction.PhysicalRight)

    private fun navigate(action: ReaderAction) {
        // A key or a tap while a held turn settles: the held turn's page stands.
        if (dragOrigin != null) endDragTurn(commit = true)
        turnTo(action)
    }

    /** Moves to the page [action] leads to and starts drawing it. Returns false when there is none. */
    private fun turnTo(action: ReaderAction): Boolean {
        val current = readerState ?: return false
        if (zoomState.scale > 1f) return false
        val updated = ReaderReducer.reduce(current, action, twoPages = layoutFor(current).showTwoPages)
        if (updated == current) return false
        lastTurn = if (updated.pageIndex >= current.pageIndex) 1 else -1
        turnRequestedAt = android.os.SystemClock.uptimeMillis()
        readerState = updated
        mutableLookup.value = null
        mutableSelection.value = null
        // Turning the page puts the header away, as in the text reader: the page is what you came for.
        chromeVisible = false
        pendingProgressSave = true
        publishRequestedPage()
        renderCurrent()
        return true
    }

    /**
     * Starts a page turn that follows the finger: the reader moves to the page beyond the curl at once,
     * so it is drawn and waiting underneath, but the place is not saved until the finger lets go and
     * [endDragTurn] says the turn lands. [physicalRight] is a drag toward the left, lifting the right edge.
     * Returns false when there is no page that way, or a turn cannot follow the finger here.
     */
    fun beginDragTurn(physicalRight: Boolean): Boolean {
        val current = readerState ?: return false
        if (dragOrigin != null || current.mode == ReaderMode.SCROLL || zoomState.scale > 1f) return false
        if (!turnTo(if (physicalRight) ReaderAction.PhysicalRight else ReaderAction.PhysicalLeft)) return false
        dragOrigin = current
        return true
    }

    /** The finger let go of a turn begun by [beginDragTurn]: it lands when [commit], else the reader goes back. */
    fun endDragTurn(commit: Boolean) {
        val origin = dragOrigin ?: return
        dragOrigin = null
        if (commit) {
            // The page was drawn while the finger held it: save the place now.
            settledState?.takeIf { it == readerState && pendingProgressSave }?.let(::scheduleProgressSave)
            return
        }
        lastTurn = if (origin.pageIndex >= (readerState?.pageIndex ?: origin.pageIndex)) 1 else -1
        readerState = origin
        // The page it came from is still in the cache, one turn back.
        publishRequestedPage()
        renderCurrent()
    }

    fun setPages(value: PageSpread) {
        if (pages == value) return
        pages = value
        layoutSettings.setPages(progressKind == "book", value)
        zoomState = ReaderZoomState()
        publishRequestedPage()
        renderCurrent()
    }

    fun selectScrollPage(pageIndex: Int, withinPageFraction: Double) {
        val current = readerState ?: return
        if (current.mode != ReaderMode.SCROLL || zoomState.scale > 1f) return
        val updated = ReaderReducer.reduce(current, ReaderAction.SelectPage(pageIndex, withinPageFraction))
        if (updated.pageIndex == current.pageIndex && updated.withinPageFraction == current.withinPageFraction) return
        readerState = updated
        pendingProgressSave = true
        publishRequestedPage()
        renderCurrent()
    }

    fun setMode(mode: ReaderMode) {
        val current = readerState ?: return
        if (current.mode == mode) return
        readerState = ReaderReducer.reduce(current, ReaderAction.SetMode(mode))
        zoomState = ReaderZoomState()
        layoutSettings.setDefaultMode(progressKind == "book", mode)
        pendingProgressSave = true
        publishRequestedPage()
        renderCurrent()
    }

    fun setDirection(direction: ReadingDirection?) {
        val current = readerState ?: return
        if (current.directionOverride == direction) return
        readerState = ReaderReducer.reduce(current, ReaderAction.SetDirectionOverride(direction))
        pendingProgressSave = true
        publishRequestedPage()
        renderCurrent()
    }

    fun toggleChrome() {
        chromeVisible = !chromeVisible
        if (chromeVisible) focusRequestId++
        publishTransientState()
    }

    /** Puts the bar away. Returns false when it was not showing. */
    fun hideChrome(): Boolean {
        if (!chromeVisible) return false
        chromeVisible = false
        publishTransientState()
        return true
    }

    fun requestChromeFocus() {
        chromeVisible = true
        focusRequestId++
        publishTransientState()
    }

    fun setZoom(scale: Float) {
        val updated = ReaderInteraction.setScale(zoomState, scale)
        if (updated == zoomState) return
        zoomState = updated
        persistTransient()
        publishTransientState()
        detailJob?.cancel()
        detailJob = viewModelScope.launch { delay(120); renderCurrent() }
    }

    fun doubleTapZoom() {
        zoomState = ReaderInteraction.doubleTap(zoomState)
        persistTransient()
        publishTransientState()
        renderCurrent()
    }

    fun panBy(deltaXPixels: Float, deltaYPixels: Float) {
        if (viewportWidth <= 0 || viewportHeight <= 0) return
        zoomState = ReaderInteraction.pan(zoomState, deltaXPixels / viewportWidth, deltaYPixels / viewportHeight)
        persistTransient()
        publishTransientState()
    }

    fun resetZoom(): Boolean {
        if (zoomState.scale == 1f && zoomState.panXFraction == 0f && zoomState.panYFraction == 0f) return false
        zoomState = ReaderZoomState()
        persistTransient()
        publishTransientState()
        renderCurrent()
        return true
    }

    /** Returns true when Back was consumed by reader state rather than closing the activity. */
    fun consumeBack(): Boolean = when {
        mutableSelection.value != null -> { mutableSelection.value = null; true }
        mutableSearch.value.active -> { closeSearch(); true }
        else -> resetZoom()
    }

    /** The page being read, for the text view to open at. */
    fun currentPageIndex(): Int? = (settledState ?: readerState)?.pageIndex

    fun documentSha256(): String? = document?.revision?.sha256

    fun retry() {
        val id = itemId ?: return
        if (catalogRefreshRequired) {
            publishState(NativeReaderUiState.Loading)
            refreshJob?.cancel()
            refreshJob = viewModelScope.launch {
                try {
                    app.repository.refresh()
                    refreshJob = null
                    this@ComicReaderViewModel.itemId = null
                    open(id)
                } catch (_: CancellationException) {
                    throw CancellationException()
                } catch (error: Exception) {
                    publishState(NativeReaderUiState.Error(message(error), true))
                }
            }
        } else if (document == null) {
            this.itemId = null
            open(id)
        } else renderCurrent()
    }

    fun downloadRequiredDocument() {
        val required = mutableState.value as? NativeReaderUiState.DownloadRequired ?: return
        observeRequiredDownload(required, enqueue = true)
    }

    private fun observeRequiredDownload(required: NativeReaderUiState.DownloadRequired, enqueue: Boolean) {
        if (downloadJob?.isActive == true) return
        downloadJob = viewModelScope.launch {
            try {
                if (enqueue) comicActions.download(required.itemId)
                val completed = app.database.catalogDao().observeItem(required.itemId).first { aggregate ->
                    val item = aggregate?.item ?: return@first true
                    val primary = aggregate.files.sortedBy { it.ordinal }.firstOrNull { it.role == "primary" }
                        ?: aggregate.files.minByOrNull { it.ordinal }
                    val revisionChanged = primary == null || !primary.sha256.equals(required.expectedSha256, true)
                    if (!revisionChanged) publishState(required.copy(
                        status = item.downloadState,
                        progress = item.downloadProgress,
                        error = item.downloadError,
                    ))
                    revisionChanged || item.downloadState == "ERROR" ||
                        item.downloadState == "CACHED" && !primary?.localUri.isNullOrBlank() ||
                        item.downloadState !in ACTIVE_DOWNLOAD_STATES
                }
                val primary = completed?.files?.sortedBy { it.ordinal }?.firstOrNull { it.role == "primary" }
                    ?: completed?.files?.minByOrNull { it.ordinal }
                val shouldReopen = completed == null || primary == null ||
                    !primary.sha256.equals(required.expectedSha256, true) || completed.item.downloadState != "ERROR"
                if (shouldReopen) {
                    this@ComicReaderViewModel.itemId = null
                    open(required.itemId)
                }
            } catch (_: CancellationException) {
                throw CancellationException()
            } catch (error: Exception) {
                publishState(required.copy(status = "ERROR", error = message(error)))
            }
        }
    }

    fun onTrimMemory(level: Int) = renderer.onTrimMemory(level)

    fun flushProgress() {
        // Mid-way through a held turn the place is still the page the turn started from.
        val checkpoint = (dragOrigin ?: settledState)?.checkpoint(System.currentTimeMillis()) ?: return
        runBlocking(Dispatchers.IO) { progress.save(checkpoint) }
        pendingProgressSave = false
        persistTransient()
    }

    private fun renderCurrent() {
        if (document == null || readerState == null || viewportWidth <= 0 || viewportHeight <= 0) return
        val requestId = ++renderRequestId
        if (renderJob?.isActive == true) return
        startRender(requestId)
    }

    /** Runs one render at a time and conflates repeated requests to the newest locator. */
    private fun startRender(requestId: Long) {
        val activeDocument = document ?: return
        val activeState = readerState ?: return
        if (viewportWidth <= 0 || viewportHeight <= 0) return
        val layout = layoutFor(activeState)
        val pagesToRender = pagesFor(activeState, layout)
        activeRenderRequestId = requestId
        renderJob = viewModelScope.launch {
            val unpublished = mutableListOf<NativeReaderUiState.RenderedPage>()
            suspend fun renderPage(index: Int, regionIndex: Int) = renderPage(activeDocument, layout, index, regionIndex)
            try {
                if (activeState.mode == ReaderMode.SCROLL) {
                    // Scroll mode is a continuous flow. Pages near the new locator that are already on screen
                    // stay published while the missing ones render, instead of dropping to placeholders and
                    // back, which showed as black flashes and reflowed the list under the reader's finger.
                    val retained = (mutableState.value as? NativeReaderUiState.Page)
                        ?.takeIf { it.reader.itemId == activeState.itemId && it.reader.fileSha256 == activeState.fileSha256 && it.layout.sameGeometry(layout) }
                        ?.pages.orEmpty()
                        .filter { it.renderScale == zoomState.scale && abs(it.pageIndex - activeState.pageIndex) <= SCROLL_RETAIN_DISTANCE }
                    val retainedIndexes = retained.map { it.pageIndex }.toSet()
                    if (activeState.pageIndex !in retainedIndexes) unpublished += renderPage(activeState.pageIndex, 0)
                    if (document !== activeDocument || readerState != activeState) return@launch
                    settledState = activeState
                    if (pendingProgressSave && dragOrigin == null) scheduleProgressSave(activeState)
                    publishState(NativeReaderUiState.Page(activeState, title, retained + unpublished, zoomState, chromeVisible, focusRequestId, layout))
                    unpublished.clear()
                    persistTransient()
                    for ((index, regionIndex) in pagesToRender.drop(1).filter { (index, _) -> index !in retainedIndexes }) {
                        try {
                            unpublished += renderPage(index, regionIndex)
                            if (document !== activeDocument || readerState != activeState) return@launch
                            val current = mutableState.value as? NativeReaderUiState.Page ?: return@launch
                            publishState(current.copy(pages = current.pages + unpublished))
                            unpublished.clear()
                        } catch (error: Exception) {
                            coroutineContext.ensureActive()
                            if (error is ComicDocumentException.RevisionChanged) throw error
                        }
                    }
                } else {
                    for ((index, regionIndex) in pagesToRender) unpublished += renderPage(index, regionIndex)
                    if (document !== activeDocument || readerState != activeState) return@launch
                    // A comic that cannot tell its page shape learns it from the first page drawn. When that
                    // changes the layout (two pages fit after all), the pages are drawn again before any shows.
                    if (pageAspect == null) {
                        learnedPageAspect(unpublished)?.let { learned ->
                            pageAspect = learned
                            if (!layoutFor(activeState).sameGeometry(layout)) {
                                renderRequestId++
                                return@launch
                            }
                        }
                    }
                    settledState = activeState
                    if (pendingProgressSave && dragOrigin == null) scheduleProgressSave(activeState)
                    publishState(NativeReaderUiState.Page(activeState, title, unpublished.toList(), zoomState, chromeVisible, focusRequestId, layout))
                    unpublished.clear()
                    persistTransient()
                    if (com.sblock.cloudshelf.BuildConfig.DEBUG && turnRequestedAt != 0L) {
                        android.util.Log.d("TurnFrames", "pages: page ${activeState.pageIndex + 1} ready ${android.os.SystemClock.uptimeMillis() - turnRequestedAt}ms after the turn was asked for")
                        turnRequestedAt = 0L
                    }
                    prefetchTurns(activeDocument, activeState, layout)
                }
            } catch (_: CancellationException) {
                throw CancellationException()
            } catch (error: Exception) {
                coroutineContext.ensureActive()
                if (document !== activeDocument || readerState != activeState) return@launch
                val previous = retainedCurrentPage()
                if (error is ComicDocumentException.RevisionChanged) {
                    document = null
                    catalogRefreshRequired = true
                    activeDocument.close()
                }
                publishState(NativeReaderUiState.Error(message(error), true, previous, activeState.pageIndex, activeState.pageCount))
            } finally {
                unpublished.forEach { it.bitmap.close() }
                if (activeRenderRequestId == requestId) {
                    renderJob = null
                    if (requestId != renderRequestId) startRender(renderRequestId)
                }
            }
        }
    }

    private fun layoutFor(state: ReaderState): ReaderLayoutResult = ReaderLayoutPolicy.calculate(
        ReaderLayoutInput(
            state.mode, viewportWidth.coerceAtLeast(1), viewportHeight.coerceAtLeast(1), viewportDensity, insets, hinge,
            locator = state.pageIndex, pageAspect = pageAspect, pages = pages,
        ),
    )

    /** The pages on screen at [state], each with the region it is drawn in. */
    private fun pagesFor(state: ReaderState, layout: ReaderLayoutResult): List<Pair<Int, Int>> = when {
        state.mode == ReaderMode.SCROLL -> listOf(state.pageIndex, state.pageIndex - 1, state.pageIndex + 1)
            .filter { it in 0 until state.pageCount }
            .map { it to 0 }
        layout.showTwoPages -> ReaderReducer.spreadPages(state).let { spread -> listOfNotNull(
            spread.leftPageIndex?.let { it to 0 },
            spread.rightPageIndex?.let { it to 1 },
        ) }
        else -> listOf(state.pageIndex to 0)
    }

    private suspend fun renderPage(source: ComicDocument, layout: ReaderLayoutResult, index: Int, regionIndex: Int): NativeReaderUiState.RenderedPage {
        coroutineContext.ensureActive()
        val region = layout.contentRegions.getOrElse(regionIndex) { layout.contentRegions.first() }
        val scale = zoomState.scale
        val result = source.render(RenderRequest(
            index,
            (region.width * scale).roundToInt().coerceAtLeast(1),
            (region.height * scale).roundToInt().coerceAtLeast(1),
        ))
        return NativeReaderUiState.RenderedPage(index, result.bitmap, regionIndex, scale)
    }

    /**
     * Renders the pages one turn ahead and one turn back into the page cache, so a turn shows its page at
     * once instead of waiting for it to be drawn. The side the reader is travelling toward goes first.
     */
    private fun prefetchTurns(source: ComicDocument, state: ReaderState, layout: ReaderLayoutResult) {
        if (zoomState.scale != 1f) return
        // An earlier pass is left to finish the page it is drawing: a turn onto that page then finds it
        // ready instead of drawing it a second time. It stops by itself once the reader has moved on.
        prefetchJob = viewModelScope.launch {
            // Drawing a page is heavy work. It waits until the turn onto this page has finished playing,
            // so the two do not compete and the curl stays smooth.
            delay(PREFETCH_DELAY_MILLIS)
            val ahead = if (lastTurn >= 0) ReaderAction.Next else ReaderAction.Previous
            val behind = if (lastTurn >= 0) ReaderAction.Previous else ReaderAction.Next
            fun step(from: ReaderState, action: ReaderAction) =
                ReaderReducer.reduce(from, action, twoPages = layout.showTwoPages)
            // Two turns ahead, so steady page-flipping always finds the next page drawn, then one back.
            val first = step(state, ahead)
            val targets = listOf(first, step(first, ahead), step(state, behind)).filter { it != state }.distinct()
            for (target in targets) {
                for ((index, regionIndex) in pagesFor(target, layout)) {
                    if (document !== source || readerState != state || zoomState.scale != 1f) return@launch
                    try {
                        // The cache keeps the image after this lease closes.
                        renderPage(source, layout, index, regionIndex).bitmap.close()
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        // A page that cannot be drawn ahead reports its error when the reader reaches it.
                    }
                }
            }
        }
    }

    /** The shape of a page from the middle of the document, where a cover or a foldout does not mislead. */
    private suspend fun typicalPageAspect(source: ComicDocument): Float? = try {
        val count = source.pageCount
        listOf(count / 2, count / 2 + 1, minOf(2, count - 1)).filter { it in 0 until count }.distinct()
            .mapNotNull { source.pageAspect(it) }.sorted().let { it.getOrNull(it.size / 2) }
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (_: Exception) {
        null
    }

    /** A portrait page's shape from its drawn image. A landscape image is often a double page, so it is not trusted. */
    private fun learnedPageAspect(rendered: List<NativeReaderUiState.RenderedPage>): Float? = rendered.firstNotNullOfOrNull { page ->
        val image = page.bitmap.value
        if (image.isRecycled || image.width <= 0 || image.height <= 0) null
        else (image.width.toFloat() / image.height).takeIf { it <= 1f }
    }

    /** Transfers state ownership while preserving leases reused by a transient state copy. */
    private fun publishState(next: NativeReaderUiState) {
        val previous = mutableState.value
        mutableState.value = next
        val retained = stateLeases(next)
        stateLeases(previous).forEach { lease ->
            if (retained.none { it === lease }) lease.close()
        }
    }

    private fun stateLeases(value: NativeReaderUiState): List<BitmapLease> = when (value) {
        is NativeReaderUiState.Page -> value.pages.map { it.bitmap }
        is NativeReaderUiState.Error -> value.previousPage?.pages?.map { it.bitmap }.orEmpty()
        else -> emptyList()
    }

    private fun scheduleProgressSave(state: ReaderState) {
        pendingProgressSave = false
        saveJob?.cancel()
        saveJob = viewModelScope.launch {
            delay(1_000)
            progress.save(state.checkpoint(System.currentTimeMillis()))
        }
    }

    private fun retainedCurrentPage(): NativeReaderUiState.Page? = when (val current = mutableState.value) {
        is NativeReaderUiState.Page -> current.copy(pages = current.pages.map { it.copy(bitmap = it.bitmap.retain()) })
        is NativeReaderUiState.Error -> current.previousPage?.let { page -> page.copy(pages = page.pages.map { it.copy(bitmap = it.bitmap.retain()) }) }
        else -> null
    }

    /** Publishes the requested locator immediately while retaining the last rendered bitmap. */
    private fun publishRequestedPage() {
        val current = mutableState.value as? NativeReaderUiState.Page ?: return
        publishState(current.copy(
            reader = readerState ?: current.reader,
            zoom = zoomState,
            chromeVisible = chromeVisible,
            focusRequestId = focusRequestId,
            isRendering = true,
        ))
    }

    private fun publishTransientState() {
        val current = mutableState.value as? NativeReaderUiState.Page ?: return
        publishState(current.copy(reader = readerState ?: current.reader, zoom = zoomState, chromeVisible = chromeVisible, focusRequestId = focusRequestId))
    }

    private fun persistTransient() {
        val state = settledState ?: return
        savedState[KEY_ITEM_ID] = state.itemId
        savedState[KEY_SHA] = state.fileSha256
        savedState[KEY_PAGE] = state.pageIndex
        savedState[KEY_FRACTION] = state.withinPageFraction
        savedState[KEY_SCALE] = zoomState.scale
        savedState[KEY_PAN_X] = zoomState.panXFraction
        savedState[KEY_PAN_Y] = zoomState.panYFraction
    }

    private fun releasePage() = stateLeases(mutableState.value).forEach { it.close() }

    private fun message(error: Exception): String = error.message ?: "This could not be opened."

    override fun onCleared() {
        loadJob?.cancel(); renderJob?.cancel(); prefetchJob?.cancel(); refreshJob?.cancel(); detailJob?.cancel(); saveJob?.cancel(); downloadJob?.cancel()
        documentJob?.cancel(); searchJob?.cancel(); selectionJob?.cancel()
        if (pendingProgressSave) flushProgress()
        releasePage()
        document?.close()
        renderer.clear()
        super.onCleared()
    }

    companion object {
        /** A little longer than the page-turn animation. */
        private const val PREFETCH_DELAY_MILLIS = 340L
        /** Rendered scroll pages this far from the locator stay published while neighbours render. */
        private const val SCROLL_RETAIN_DISTANCE = 2
        /** How long opening a comic waits for remote progress before using local progress. */
        private const val PROGRESS_REFRESH_WAIT_MILLIS = 4_000L
        private val ACTIVE_DOWNLOAD_STATES = setOf("QUEUED", "DOWNLOADING", "VERIFYING")
        private const val PREF_SHOW_TEXT_BOXES = "reader_show_text_boxes"
        private const val KEY_ITEM_ID = "reader.itemId"
        private const val KEY_SHA = "reader.sha256"
        private const val KEY_PAGE = "reader.page"
        private const val KEY_FRACTION = "reader.fraction"
        private const val KEY_SCALE = "reader.scale"
        private const val KEY_PAN_X = "reader.panX"
        private const val KEY_PAN_Y = "reader.panY"
    }
}
