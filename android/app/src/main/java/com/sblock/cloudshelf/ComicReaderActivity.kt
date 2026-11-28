package com.sblock.cloudshelf

import com.sblock.cloudshelf.ui.theme.applySavedWindowTheme
import android.hardware.input.InputManager
import android.os.Bundle
import android.view.KeyEvent
import android.view.View
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.addCallback
import androidx.activity.compose.setContent
import androidx.activity.viewModels
import androidx.compose.runtime.getValue
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import androidx.window.layout.FoldingFeature
import androidx.window.layout.WindowInfoTracker
import com.sblock.cloudshelf.feature.comics.reader.ComicReaderViewModel
import com.sblock.cloudshelf.feature.comics.reader.NativeReaderUiState
import com.sblock.cloudshelf.feature.comics.reader.ReaderHinge
import com.sblock.cloudshelf.feature.comics.reader.ReaderHingeOrientation
import com.sblock.cloudshelf.feature.comics.reader.ReaderHingePosture
import com.sblock.cloudshelf.feature.comics.reader.ReaderInsets
import com.sblock.cloudshelf.feature.comics.reader.ReaderInput
import com.sblock.cloudshelf.feature.comics.reader.ReaderInputCommand
import com.sblock.cloudshelf.feature.comics.reader.ReaderInputMapper
import com.sblock.cloudshelf.feature.comics.reader.ReaderMode
import com.sblock.cloudshelf.feature.comics.reader.ReaderRect
import com.sblock.cloudshelf.feature.comics.reader.ReadingDirection
import com.sblock.cloudshelf.feature.comics.reader.ui.NativeComicReaderScreen
import com.sblock.cloudshelf.feature.comics.reader.ui.ReaderExtras
import com.sblock.cloudshelf.feature.reader.PageNotes
import com.sblock.cloudshelf.feature.reader.PdfView
import com.sblock.cloudshelf.feature.reader.ReaderEngine
import com.sblock.cloudshelf.feature.reader.ReaderLauncher
import com.sblock.cloudshelf.ui.chrome.openShelf
import com.sblock.cloudshelf.ui.theme.CloudShelfTheme
import com.sblock.cloudshelf.ui.theme.applyThemeWindowColors
import kotlinx.coroutines.launch

/**
 * The page reader: fixed pages drawn as images, for CBZ comics and for PDFs from any library. A PDF
 * with text can switch to the text reader ([BookReaderActivity]) and back; both keep the same place.
 */
class ComicReaderActivity : ComponentActivity() {
    private val viewModel: ComicReaderViewModel by viewModels()
    private val activityTracker by lazy {
        com.sblock.cloudshelf.data.ActiveUseTracker(
            application as CloudShelfApplication,
            intent.getStringExtra(EXTRA_ITEM_ID).orEmpty(),
            com.sblock.cloudshelf.data.ActivityKind.READ,
        )
    }
    private var inputListenerRegistered = false
    private val inputListener = object : InputManager.InputDeviceListener {
        override fun onInputDeviceAdded(deviceId: Int) = viewModel.requestChromeFocus()
        override fun onInputDeviceChanged(deviceId: Int) = viewModel.requestChromeFocus()
        override fun onInputDeviceRemoved(deviceId: Int) = Unit
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        // The saved theme from the window's first frame: no flash of Android's colours on a cold start.
        applySavedWindowTheme()
        super.onCreate(savedInstanceState)
        DisplayRotationPreferences.apply(this)
        val itemId = intent.getStringExtra(EXTRA_ITEM_ID)
        applyImmersiveMode()
        observeInsets()
        onBackPressedDispatcher.addCallback(this) { readerBack() }
        observeFoldingFeature()
        setContent {
            CloudShelfTheme {
                // The window behind the page, seen while the screen opens and under transient system bars.
                val appTheme = com.sblock.cloudshelf.ui.theme.LocalAppTheme.current
                androidx.compose.runtime.LaunchedEffect(appTheme) { applyThemeWindowColors(appTheme, lightBarFlags = false) }
                val state by viewModel.state.collectAsStateWithLifecycle()
                val textLayer by viewModel.textLayer.collectAsStateWithLifecycle()
                val lookup by viewModel.lookup.collectAsStateWithLifecycle()
                val showTextBoxes by viewModel.showTextBoxes.collectAsStateWithLifecycle()
                val info by viewModel.info.collectAsStateWithLifecycle()
                val pdfDocument by viewModel.pdfDocument.collectAsStateWithLifecycle()
                val search by viewModel.search.collectAsStateWithLifecycle()
                val selection by viewModel.selection.collectAsStateWithLifecycle()
                val readerSettings by viewModel.readerSettings.collectAsStateWithLifecycle()
                NativeComicReaderScreen(
                    state = state,
                    textLayer = textLayer,
                    lookup = lookup,
                    onLookup = viewModel::openLookup,
                    onStepLookup = viewModel::stepLookup,
                    onCloseLookup = viewModel::closeLookup,
                    showTextBoxes = showTextBoxes,
                    onShowTextBoxes = viewModel::setShowTextBoxes,
                    onViewport = viewModel::setViewport,
                    onPrevious = { viewModel.move(-1) },
                    onNext = { viewModel.move(1) },
                    onPhysicalLeft = viewModel::physicalLeft,
                    onPhysicalRight = viewModel::physicalRight,
                    onScrollPage = viewModel::selectScrollPage,
                    onMode = viewModel::setMode,
                    onDirection = viewModel::setDirection,
                    onZoom = viewModel::setZoom,
                    onDoubleTapZoom = viewModel::doubleTapZoom,
                    onPan = viewModel::panBy,
                    onToggleChrome = viewModel::toggleChrome,
                    onRetry = viewModel::retry,
                    onDownload = viewModel::downloadRequiredDocument,
                    onBack = ::finish,
                    info = info,
                    pdfDocument = pdfDocument,
                    search = search,
                    selection = selection,
                    animateTurns = readerSettings.animationEnabled,
                    pageNumber = readerSettings.pageNumber,
                    onShelf = { viewModel.flushProgress(); openShelf(); finish() },
                    extras = ReaderExtras(
                        onGoToPage = viewModel::goToPage,
                        onTurnAnimation = viewModel::setTurnAnimation,
                        onPages = viewModel::setPages,
                        onBeginDragTurn = viewModel::beginDragTurn,
                        onEndDragTurn = viewModel::endDragTurn,
                        onOpenSearch = viewModel::openSearch,
                        onCloseSearch = viewModel::closeSearch,
                        onSearch = viewModel::search,
                        onSearchHit = viewModel::openSearchHit,
                        onStepSearch = viewModel::stepSearchHit,
                        onSelectText = viewModel::selectTextAt,
                        onClearSelection = viewModel::clearSelection,
                        // Only a PDF from a book library can be reflowed; comics stay pictures.
                        onReflow = if (info.isPdf && info.isBook) ::openTextView else null,
                        onNote = ::openPageNote,
                        onPageNumber = viewModel::setPageNumber,
                    ),
                )
            }
        }
        // The page to open at comes from the text view and applies once, not after a rotation.
        val startPage = intent.getIntExtra(ReaderLauncher.EXTRA_PAGE, -1).takeIf { it >= 0 && savedInstanceState == null }
        viewModel.open(itemId?.takeIf(ITEM_ID::matches).orEmpty(), startPage)
    }

    /** Switches a PDF to the text reader at [page], or at the page being read. */
    private fun openTextView(page: Int?) {
        val itemId = intent.getStringExtra(EXTRA_ITEM_ID)?.takeIf(ITEM_ID::matches) ?: return
        viewModel.flushProgress()
        ReaderLauncher.rememberPdfView(this, itemId, PdfView.TEXT)
        startActivity(ReaderLauncher.intent(this, itemId, ReaderEngine.TEXT, page ?: viewModel.currentPageIndex()))
        finish()
        @Suppress("DEPRECATION")
        overridePendingTransition(0, 0)
    }

    private fun openPageNote() {
        val page = viewModel.state.value as? NativeReaderUiState.Page ?: return
        val itemId = intent.getStringExtra(EXTRA_ITEM_ID)?.takeIf(ITEM_ID::matches) ?: return
        val sha = viewModel.documentSha256() ?: return
        runCatching {
            // Hold the page image while it is written; the reader may release it at any time.
            val lease = page.bitmap.retain()
            try {
                PageNotes.open(this, itemId, page.title, sha, page.pageIndex, page.pageCount, lease.value)
            } finally {
                lease.close()
            }
        }.onFailure { android.widget.Toast.makeText(this, "Could not prepare page notes: ${it.message}", android.widget.Toast.LENGTH_LONG).show() }
    }

    private fun observeInsets() {
        ViewCompat.setOnApplyWindowInsetsListener(window.decorView) { _, windowInsets ->
            val value = windowInsets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            // The header band and the page number band already keep pages clear of the top and bottom
            // edges, so only side insets (a cutout in landscape) narrow the page area.
            viewModel.setInsets(ReaderInsets(value.left, 0, value.right, 0))
            windowInsets
        }
        ViewCompat.requestApplyInsets(window.decorView)
    }

    private fun observeFoldingFeature() {
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                WindowInfoTracker.getOrCreate(this@ComicReaderActivity).windowLayoutInfo(this@ComicReaderActivity).collect { info ->
                    val feature = info.displayFeatures.filterIsInstance<FoldingFeature>().firstOrNull()
                    viewModel.setHinge(feature?.let {
                        ReaderHinge(
                            bounds = ReaderRect(it.bounds.left, it.bounds.top, it.bounds.right, it.bounds.bottom),
                            orientation = if (it.orientation == FoldingFeature.Orientation.VERTICAL) ReaderHingeOrientation.VERTICAL else ReaderHingeOrientation.HORIZONTAL,
                            separating = it.isSeparating,
                            occluding = it.occlusionType == FoldingFeature.OcclusionType.FULL,
                            posture = if (it.state == FoldingFeature.State.HALF_OPENED) ReaderHingePosture.HALF_OPENED else ReaderHingePosture.FLAT,
                        )
                    })
                }
            }
        }
    }

    private fun applyImmersiveMode() {
        window.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY or
            View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION or
            View.SYSTEM_UI_FLAG_FULLSCREEN or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) applyImmersiveMode()
    }

    override fun onStart() {
        super.onStart()
        activityTracker.start()
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        if (!inputListenerRegistered) {
            (getSystemService(INPUT_SERVICE) as InputManager).registerInputDeviceListener(inputListener, null)
            inputListenerRegistered = true
        }
    }

    override fun onStop() {
        activityTracker.stop()
        viewModel.flushProgress()
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        if (inputListenerRegistered) {
            (getSystemService(INPUT_SERVICE) as InputManager).unregisterInputDeviceListener(inputListener)
            inputListenerRegistered = false
        }
        super.onStop()
    }

    override fun onUserInteraction() {
        super.onUserInteraction()
        activityTracker.touch()
    }

    /**
     * Back closes whatever is open, one thing at a time, then leaves: an open panel (handled in the
     * screen), a selection, search, zoom, the bar, and last the book. The Back gesture, a controller's B
     * button and Escape all do the same.
     */
    private fun readerBack() {
        if (viewModel.consumeBack()) return
        if (viewModel.hideChrome()) return
        finish()
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        val input = event.toReaderInput() ?: return super.onKeyDown(keyCode, event)
        if (event.repeatCount > 0) return true
        if (input in DIRECTIONAL_INPUTS && isChromeVisible()) {
            if (super.onKeyDown(keyCode, event)) return true
            viewModel.requestChromeFocus()
            return true
        }
        val command = ReaderInputMapper.map(input, currentDirection())
        when (command) {
            ReaderInputCommand.PHYSICAL_LEFT -> viewModel.physicalLeft()
            ReaderInputCommand.PHYSICAL_RIGHT -> viewModel.physicalRight()
            ReaderInputCommand.PREVIOUS -> viewModel.move(-1)
            ReaderInputCommand.NEXT -> viewModel.move(1)
            ReaderInputCommand.TOGGLE_CHROME -> {
                if (currentFocus != null && super.onKeyDown(keyCode, event)) return true
                viewModel.toggleChrome()
            }
            ReaderInputCommand.BACK -> onBackPressedDispatcher.onBackPressed()
        }
        return true
    }

    override fun onKeyUp(keyCode: Int, event: KeyEvent): Boolean {
        return when (event.toReaderInput()) {
            null -> super.onKeyUp(keyCode, event)
            ReaderInput.ACTIVATE -> { super.onKeyUp(keyCode, event); true }
            else -> true
        }
    }

    private fun currentDirection(): ReadingDirection = when (val current = viewModel.state.value) {
        is NativeReaderUiState.Page -> current.reader.resolvedDirection
        is NativeReaderUiState.Error -> current.previousPage?.reader?.resolvedDirection ?: ReadingDirection.LTR
        else -> ReadingDirection.LTR
    }

    private fun isChromeVisible(): Boolean = when (val current = viewModel.state.value) {
        is NativeReaderUiState.Page -> current.chromeVisible
        is NativeReaderUiState.Error -> current.previousPage?.chromeVisible == true
        else -> false
    }

    private fun KeyEvent.toReaderInput(): ReaderInput? = when (keyCode) {
        KeyEvent.KEYCODE_DPAD_LEFT -> ReaderInput.LEFT
        KeyEvent.KEYCODE_DPAD_RIGHT -> ReaderInput.RIGHT
        KeyEvent.KEYCODE_DPAD_UP -> ReaderInput.UP
        KeyEvent.KEYCODE_DPAD_DOWN -> ReaderInput.DOWN
        KeyEvent.KEYCODE_PAGE_UP -> ReaderInput.PAGE_UP
        KeyEvent.KEYCODE_PAGE_DOWN -> ReaderInput.PAGE_DOWN
        KeyEvent.KEYCODE_BUTTON_L1 -> ReaderInput.L1
        KeyEvent.KEYCODE_BUTTON_R1 -> ReaderInput.R1
        KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_SPACE, KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_BUTTON_A -> ReaderInput.ACTIVATE
        KeyEvent.KEYCODE_ESCAPE, KeyEvent.KEYCODE_BUTTON_B, KeyEvent.KEYCODE_BACK -> ReaderInput.BACK
        else -> null
    }

    internal fun nativeReaderStateForTest(): NativeReaderUiState = viewModel.state.value
    internal fun moveNativeReaderForTest(delta: Int) = viewModel.move(delta)
    internal fun setNativeReaderModeForTest(mode: ReaderMode) = viewModel.setMode(mode)
    internal fun setNativeReaderZoomForTest(scale: Float) = viewModel.setZoom(scale)
    internal fun setNativeReaderPagesForTest(pages: com.sblock.cloudshelf.feature.comics.reader.PageSpread) = viewModel.setPages(pages)
    internal fun setNativeReaderPageNumberForTest(shown: Boolean) = viewModel.setPageNumber(shown)
    internal fun beginNativeDragTurnForTest(physicalRight: Boolean): Boolean = viewModel.beginDragTurn(physicalRight)
    internal fun endNativeDragTurnForTest(commit: Boolean) = viewModel.endDragTurn(commit)
    internal fun toggleNativeReaderChromeForTest() = viewModel.toggleChrome()

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        viewModel.onTrimMemory(level)
    }

    companion object {
        const val EXTRA_ITEM_ID = "itemId"
        private val ITEM_ID = Regex("[A-Za-z0-9_-]{1,128}")
        private val DIRECTIONAL_INPUTS = setOf(ReaderInput.LEFT, ReaderInput.RIGHT, ReaderInput.UP, ReaderInput.DOWN)
    }
}
