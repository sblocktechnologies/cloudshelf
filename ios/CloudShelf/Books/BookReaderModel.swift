import Foundation
import Observation
import SwiftUI
import UIKit
import WebKit

/// Whether a detached part of a book (its narration, its timed illustrations) is there to use.
enum ReaderFeatureLoadState {
    case unavailable, loading, ready, failed
}

/// The text reader: reflowed text with the reader's own typography, for EPUBs and for the text
/// edition of a PDF. A port of Android's `BookReaderActivity`. It shows one chapter at a time in a
/// locked-down web view (`BookPageView`), keeps the place as a settled bookmark (chapter, fraction,
/// first words) and syncs it on the `book` stream. The screen (`BookReaderScreen`) draws what this
/// holds and calls back into it.
@Observable
final class BookReaderModel {
    // MARK: The book

    @ObservationIgnored let app: AppModel
    let item: MediaItem
    /// Set when the book is a PDF's text edition: places are PDF pages, and the file is already here.
    @ObservationIgnored let pdfSource: PDFTextSource?
    /// Leaves the reader. `toShelf` also pops the screens under it back to the shelf.
    @ObservationIgnored var onClose: (_ toShelf: Bool) -> Void = { _ in }

    /// A PDF's text edition, fetched by the page reader's host, and how it ties to the PDF.
    struct PDFTextSource {
        let url: URL
        /// The PDF's SHA-256: the content the place is synced under.
        let sha: String
        let binding: PDFTextBinding
    }

    private(set) var book: EpubBook?
    /// Set when the book is a PDF's text edition: ties chapter positions to PDF pages.
    private(set) var pdfPages: PDFPageMap?
    var title = "CloudShelf reader"
    var loadingMessage = "Getting your book ready"
    var loadingDetail = "Checking the offline copy…"
    var loadingProgress: Double?
    var error: String?
    private(set) var chapter = 0
    private(set) var settings = ReaderSettings()
    private(set) var layoutSelection = ReaderLayoutSelection.bookDefault
    private(set) var layout = ResolvedReaderLayout.horizontal

    // MARK: Chrome

    var showChapters = false
    /// The Display panel is open above the bar.
    private(set) var showControls = false
    /// The More panel is open above the bar.
    var showMore = false
    /// Untapped, the page shows only its number, like a printed book. A tap brings the bar.
    var showHeader = false
    /// A short message that goes by itself, where Android shows a toast.
    private(set) var banner: Banner?
    struct Banner: Equatable {
        let id = UUID()
        let text: String
        let long: Bool
    }

    // MARK: Search

    var searchOpen = false
    private(set) var searchQuery = ""
    private(set) var searching = false
    private(set) var searchHits: [ReaderSearchHit] = []
    private(set) var searchCurrent = -1
    private(set) var searchMessage: String?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var searchIndex: BookSearchIndex?
    /// The result to show once its chapter has loaded and settled.
    @ObservationIgnored private var pendingSearchJump: ReaderSearchHit?

    // MARK: Page state

    @ObservationIgnored private(set) var pageView: BookPageView?
    @ObservationIgnored private let navigationDelegate = BookNavigationDelegate()
    @ObservationIgnored private(set) var revision = ""
    @ObservationIgnored private var tracker: ActiveUseTracker?
    /// True while a chapter is loading or settling: bookmark writes, turns and long presses wait.
    @ObservationIgnored var loadingPage = false {
        didSet { if pageSettled == loadingPage { pageSettled = !loadingPage } }
    }
    /// The page is at rest on its place. Assistive tools and tests read it from the page number.
    private(set) var pageSettled = false
    @ObservationIgnored var documentReady = false
    @ObservationIgnored private(set) var navigationGeneration = 0
    @ObservationIgnored private(set) var expectedURL: URL?
    /// The anchor a followed link pointed at, to turn to once its chapter settles.
    @ObservationIgnored private var restoreFragment: String?
    /// Last settled logical bookmark; never recomputed from a view in the middle of a resize.
    @ObservationIgnored var restorePosition = 0.0
    @ObservationIgnored private(set) var chapterWeights: [Int] = []
    private(set) var progress = 0.0
    private(set) var currentPage = 1
    /// The whole-book page a turn lands on, shown as the curl starts; `currentPage` waits for the turn to settle.
    private(set) var turnPageNumber: Int?
    @ObservationIgnored private var pendingTurnPageNumber: Int?
    private(set) var chapterPages = 1
    /// Page numbers count the whole book. Chapters laid out at this layout count their real pages,
    /// the rest are estimated from their text; saved per book and layout as chapters are read.
    private(set) var chapterPageOffset = 0
    private(set) var bookPages = 1
    @ObservationIgnored private var measuredLayout = ""
    @ObservationIgnored private(set) var measuredChapterPages: [Int: Int] = [:]
    var shownPage: Int { turnPageNumber ?? (chapterPageOffset + currentPage) }
    @ObservationIgnored private var reflowGeneration = 0
    @ObservationIgnored private var settleTask: Task<Void, Never>?

    private struct TurnOrigin {
        let chapter: Int
        let page: Int
        let fraction: Double
    }
    private var turnOrigin: TurnOrigin?
    /// Where the turn under way started. The strip shows this place until the turn lands.
    var turnOriginPlace: (chapter: Int, fraction: Double)? { turnOrigin.map { ($0.chapter, $0.fraction) } }
    @ObservationIgnored private var restoringCancelledTurn = false
    /// Turns asked for while another turn was still under way, oldest first.
    @ObservationIgnored private var queuedTurns: [Bool] = []

    /// The place as text: the count of characters before the first one on the page (`pageStart` in
    /// cloudshelf-reader.js). Unlike `restorePosition`, a share of this screen's page count, it lands
    /// another screen, font or fold on the same words. It holds while `restorePosition` is the value it
    /// was taken with; any other navigation sets a new fraction and so drops it.
    struct TextPlace {
        var chapter: Int
        var offset: Int
        var pageIndex: Int
        var lastPage: Int
        var fraction: Double
    }
    @ObservationIgnored private(set) var textPlace: TextPlace?
    @ObservationIgnored private var textPlaceRequest = 0

    /// The Pages setting. Books share one with the page reader, so a PDF keeps its choice when it
    /// switches between its pages and its reflowed text.
    private(set) var textPages = PageSpread.auto
    /// Pages on screen now: 1, or 2 facing pages. A turn, a page number and the place count whole screens.
    private(set) var textColumns = 1
    /// The screen is wide enough for two pages, so Display offers the Pages choice.
    private(set) var canShowTwoPages = false
    /// The first chapter waits for the page's size, so it is laid out once with the right number of pages.
    @ObservationIgnored private var chapterLoadRequested = false
    /// The whole-book page the slider is being dragged to, while it is.
    var sliderTarget: Int?
    /// A paragraph picked with a long press: its text and where it is.
    struct SelectedParagraph: Equatable {
        let text: String
        let place: String
        let page: Int
        /// The word ordinals and texts of the paragraph, for a highlight. Empty when the page gave none.
        var words: [(ordinal: Int, text: String)] = []

        static func == (lhs: SelectedParagraph, rhs: SelectedParagraph) -> Bool { lhs.text == rhs.text && lhs.place == rhs.place && lhs.page == rhs.page }
    }
    var selectedParagraph: SelectedParagraph?
    /// A picture opened with a double tap, zoomable over the page.
    var zoomedImage: UIImage?
    @ObservationIgnored private var wasStopped = false

    @ObservationIgnored private var destroyed = false
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    // MARK: Narration, illustrations, rapid reader (see BookReaderModel+Listening.swift)

    var narration: NarrationManifest?
    var narrationLoadState = ReaderFeatureLoadState.unavailable
    var illustrationLoadState = ReaderFeatureLoadState.unavailable
    var narrationMessage: String?
    var illustrationMessage: String?
    var narrationPlaying = false
    var narrationStartPending = false
    @ObservationIgnored var narrationStartGeneration = 0
    @ObservationIgnored var readerFeatureGeneration = 0
    var narrationPositionMs: Int64 = 0
    var narrationSpeed = 1.0
    var illustrations: IllustrationManifest?
    var illustrationMode = false
    @ObservationIgnored var requestedIllustrationMode = false
    @ObservationIgnored var narrationAudioSha256: String?
    @ObservationIgnored var lastNarrationWord = -1
    @ObservationIgnored var lastNarrationChapter = -1
    @ObservationIgnored var narrationMarkupReady = false
    @ObservationIgnored var readerMovedSinceNarration = false
    @ObservationIgnored var resumeAudioPositionMs: Int64 = 0
    @ObservationIgnored var narrationTimer: Timer?

    var rsvpMode = false
    var rsvpPlaying = false
    var rsvpListening = false
    var rsvpLoading = false
    var rsvpMessage: String?
    var rsvpToken: RsvpToken?
    var rsvpWindow: RsvpWindow?
    var rsvpIndex = 0
    @ObservationIgnored var rsvpPendingIndex: Int?
    @ObservationIgnored var rsvpNarrationNeedsSeek = false
    @ObservationIgnored var rsvpRequestGeneration = 0
    @ObservationIgnored var rsvpLastSyncedPage = -1
    @ObservationIgnored var rsvpTick: DispatchWorkItem?

    // MARK: Notes and highlights

    /// A pen note to show over the reader, by its id.
    var openNoteID: String?
    var showAnnotations = false
    /// A highlight tapped on the page, for its edit bar.
    var editingAnnotationID: String?
    @ObservationIgnored var paintedAnnotations = 0
    @ObservationIgnored var pendingAnnotationWord: Int?

    // MARK: Preferences

    /// Android keeps these in its `epub_reader` preferences. Here they are defaults keys with that prefix.
    static let prefix = "epub_reader."
    @ObservationIgnored let defaults: UserDefaults
    func key(_ name: String) -> String { Self.prefix + name }
    func bookKey(_ name: String) -> String { Self.prefix + revision + "." + name }

    static func readSettings(_ defaults: UserDefaults, theme: ReaderTheme) -> ReaderSettings {
        var values: [String: Any] = [:]
        for key in ReaderSettings.settingKeys { values[key] = defaults.object(forKey: prefix + key) }
        return ReaderSettings.from(preferenceValues: values, theme: theme)
    }

    private func writeSettings() {
        for (key, value) in settings.preferenceValues { defaults.set(value, forKey: self.key(key)) }
    }

    init(app: AppModel, item: MediaItem, theme: ReaderTheme, pdf: PDFTextSource? = nil, defaults: UserDefaults = .standard) {
        self.app = app
        self.item = item
        self.pdfSource = pdf
        self.defaults = defaults
        settings = Self.readSettings(defaults, theme: theme)
        textPages = PageSpread(rawValue: defaults.string(forKey: PageSpread.bookKey) ?? "") ?? .auto
        narrationSpeed = NarrationMath.normalizedSpeed(defaults.object(forKey: key(Self.narrationSpeedKey)) as? Double ?? 1)
        navigationDelegate.onFinished = { [weak self] url in self?.pageFinished(url) }
        navigationDelegate.onFailed = { [weak self] url in self?.pageFailed(url) }
    }

    static let narrationSpeedKey = "narrationPlaybackSpeed"

    // MARK: Opening

    /// Opens the book: the file, the archive, the layout, the synced place, then the first page.
    /// Narration, illustrations and the chapter weights follow in the background.
    func loadBook() {
        error = nil
        narrationMessage = nil
        illustrationMessage = nil
        narration = nil
        narrationLoadState = .unavailable
        illustrationLoadState = .unavailable
        narrationStartPending = false
        narrationStartGeneration += 1
        readerMovedSinceNarration = true
        illustrations = nil
        illustrationMode = false
        loadingMessage = "Getting your book ready"
        loadingDetail = "Checking the offline copy…"
        loadingProgress = nil
        title = item.title
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            do { try await self?.open() } catch is CancellationError {} catch {
                self?.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                if self?.error?.isEmpty ?? true { self?.error = "Could not open this book" }
            }
        }
    }

    private func open() async throws {
        let id = item.id
        guard !id.isEmpty else { throw EpubError("Book identifier is missing") }
        layoutSelection = .fromStored(defaults.string(forKey: key(ReaderLayoutSelection.key(itemID: id))))
        if tracker == nil {
            tracker = ActiveUseTracker(app: app, itemID: id, kind: .read)
            tracker?.start()
        }
        app.recents.record(id)
        guard let file = item.primaryFile else { throw EpubError("Book file is missing") }
        let local: URL
        let content: String
        if let pdfSource {
            loadingMessage = "Returning to your book"
            loadingDetail = "Preparing your saved copy…"
            local = pdfSource.url
            content = pdfSource.sha
        } else {
            guard BookFiles.isEpub(file) else { throw EpubError("This reader opens EPUB and PDF books") }
            local = try await BookFiles.open(item, file: file, app: app) { [weak self] message, detail, fraction in
                self?.loadingMessage = message
                self?.loadingDetail = detail
                self?.loadingProgress = fraction
            }
            content = file.sha256
        }
        try Task.checkCancellation()
        loadingMessage = "Getting your place ready"
        loadingDetail = "Laying out the first page…"
        loadingProgress = nil
        let opened = try await Task.detached { try EpubBook(url: local) }.value
        try Task.checkCancellation()
        layout = ResolvedReaderLayout.resolve(layoutSelection, hints: opened.layoutHints)
        revision = content.lowercased()
        requestedIllustrationMode = defaults.bool(forKey: bookKey("illustrationMode"))
        chapterWeights = Array(repeating: 1, count: opened.chapters.count)
        // The binding's map was read from this edition. It stands only if it describes these chapters.
        let pageMap = pdfSource.flatMap { $0.binding.map.chapters.count == opened.chapters.count ? $0.binding.map : nil }
        pdfPages = pageMap
        // Another device's place is worth a short wait, and a longer one while this device has never
        // finished its first download: resuming before it arrives starts the book over.
        await app.progress.pull()
        try Task.checkCancellation()
        let synced = app.progress.resolved(itemID: id, kind: "book", content: revision)
        let last = opened.chapters.count - 1
        let localChapter = defaults.object(forKey: bookKey("chapter")) as? Int
        let localFraction = (defaults.object(forKey: bookKey("pageFraction")) as? Double) ?? (defaults.object(forKey: bookKey("position")) as? Double)
        if let pageMap {
            // A PDF's place is a PDF page, shared with the page reader and other devices. The exact
            // spot saved on this device is kept while it is still on that page.
            let chapterHere = min(max(localChapter ?? 0, 0), last)
            let fractionHere = BookPages.finiteFraction(localFraction ?? 0)
            let targetPage = pdfSource?.binding.startPage ?? synced?.page
            if targetPage == nil || pageMap.page(chapter: chapterHere, fraction: fractionHere) == targetPage {
                chapter = chapterHere
                restorePosition = fractionHere
            } else if let targetPage {
                let position = pageMap.position(of: targetPage)
                chapter = min(max(position.chapter, 0), last)
                restorePosition = position.fraction
            }
        } else {
            chapter = min(max(synced?.page ?? localChapter ?? 0, 0), last)
            // Android holds the bookmark as a 32-bit float, so the same value is kept here.
            restorePosition = BookPages.finiteFraction(Double(Float(synced?.fraction ?? localFraction ?? 0)))
            textPlace = synced?.offset.flatMap { $0 >= 0 ? TextPlace(chapter: chapter, offset: $0, pageIndex: -1, lastPage: -1, fraction: restorePosition) : nil }
        }
        resumeAudioPositionMs = max(synced?.audioPositionMs ?? 0, 0)
        narrationPositionMs = resumeAudioPositionMs
        defaults.set(chapter, forKey: bookKey("chapter"))
        defaults.set(restorePosition, forKey: bookKey("pageFraction"))
        book = opened
        narrationAudioSha256 = item.files.first { $0.role == "narration" }?.sha256
        loadSecondaryBookData(opened)
        Task { await app.annotations.sync(itemID: id) }
        let hintKey = key(layout.pageProgression == .rtl ? "swipeHintShown.rtl" : "swipeHintShown")
        if !defaults.bool(forKey: hintKey) {
            show(layout.pageProgression == .rtl
                ? "Swipe right for the next page, left for the previous page. Tap for controls."
                : "Swipe left for the next page, right for the previous page. Tap for controls.", long: true)
            defaults.set(true, forKey: hintKey)
        }
        // A reader that opens again in place (a newer place from another device) has its page already.
        if let pageView, chapterLoadRequested {
            pageView.readerLayout = layout
            loadChapter()
        }
    }


    private func loadSecondaryBookData(_ opened: EpubBook) {
        Task { [weak self] in
            let weights = await Task.detached(priority: .utility) {
                opened.chapters.map { chapter in (try? opened.read(chapter.path)).map { BookPages.weight(html: String(decoding: $0, as: UTF8.self)) } ?? 1 }
            }.value
            guard let self, book === opened, weights.count == opened.chapters.count else { return }
            chapterWeights = weights
            if !measuredLayout.isEmpty {
                chapterPageOffset = BookPages.pagesBefore(weights: chapterWeights, measured: measuredChapterPages, chapter: chapter)
                bookPages = max(BookPages.pageCount(weights: chapterWeights, measured: measuredChapterPages), chapterPageOffset + chapterPages)
            }
            progress = BookPages.progress(weights: chapterWeights, chapter: chapter, fraction: pageView.map { $0.pageFraction } ?? restorePosition)
        }
        if let audio = narrationAudioSha256 { loadReaderFeatures(opened, audioSha256: audio) }
        else { BookNarrationPackages.remove(itemID: item.id, app: app) }
        Task { await app.progress.refresh() }
    }

    /// Shows a short message that goes by itself.
    func show(_ text: String, long: Bool = false) {
        banner = Banner(text: text, long: long)
    }

    func dismissBanner(_ shown: Banner) {
        if banner == shown { banner = nil }
    }

    // MARK: The page view

    /// Builds the page for the open book. The screen calls this once the book is ready.
    func makePageView() -> BookPageView {
        guard let book else { fatalError("The page needs an open book") }
        let configuration = BookWebContent.configuration(book: book) { [weak self] in
            (self?.settings ?? ReaderSettings(), self?.layout ?? .horizontal, self?.textColumns ?? 1)
        }
        let pages = BookPageView(configuration: configuration)
        pageView = pages
        pages.webView.navigationDelegate = navigationDelegate
        pages.onTurn = { [weak self] forward in self?.turnPage(forward) }
        pages.onTurnCancellationRequested = { [weak self] in self?.restoreCancelledTurn() }
        pages.onTurnFinished = { [weak self] completed in self?.turnFinished(completed) }
        pages.onTurnCommitted = { [weak self] in
            guard let self, let pending = pendingTurnPageNumber else { return }
            turnPageNumber = pending
        }
        pages.onTurnCancelling = { [weak self] in
            self?.pendingTurnPageNumber = nil
            self?.turnPageNumber = nil
        }
        pages.onMiddleTap = { [weak self] point in self?.middleTap(at: point) }
        pages.onSideTap = { [weak self] point, forward in self?.sideTap(at: point, forward: forward) }
        pages.onDoubleTap = { [weak self] point in self?.openImage(at: point) }
        pages.onLongPress = { [weak self] point in self?.selectParagraph(at: point) }
        pages.onBack = { [weak self] in self?.back() }
        pages.onInteraction = { [weak self] in self?.tracker?.touch() }
        pages.onScrollChanged = { [weak self] in self?.savePosition() }
        pages.onViewportChanging = { [weak self] size in self?.viewportChanging(size) }
        pages.animateTurns = settings.effectiveAnimationEnabled
        pages.readerLayout = layout
        pages.pageColor = UIColor(settings.theme.page)
        pages.webView.setAppearance(dark: settings.theme.isDark)
        chapterLoadRequested = false
        return pages
    }

    /// The reader's interaction touched the screen somewhere else than the page.
    func touched() { tracker?.touch() }

    private func turnFinished(_ completed: Bool) {
        if !completed && restoringCancelledTurn { loadingPage = false }
        restoringCancelledTurn = false
        turnOrigin = nil
        if completed { showHeader = false }
        savePosition()
        // A turn that fell back cancels what was queued behind it; one that landed starts the next.
        if !completed { clearQueuedTurns() } else if !queuedTurns.isEmpty { startQueuedTurn() }
    }

    // MARK: Display settings

    func setControlsVisible(_ visible: Bool) {
        pageView?.endTurn()
        if visible {
            showHeader = true
            showMore = false
        }
        showControls = visible
    }

    func changeReaderLayout(_ selection: ReaderLayoutSelection) {
        guard selection != layoutSelection else { return }
        if !loadingPage { savePosition() }
        pageView?.endTurn()
        layoutSelection = selection
        defaults.set(selection.rawValue, forKey: key(ReaderLayoutSelection.key(itemID: item.id)))
        layout = ResolvedReaderLayout.resolve(selection, hints: book?.layoutHints ?? EpubLayoutHints())
        pageView?.readerLayout = layout
        if book != nil, pageView != nil { loadChapter() }
    }

    func changeTextSize(_ value: Int) { var next = settings; next.textZoom = value; changeReaderSettings(next, reloadDocument: true) }
    func changeLineHeight(_ value: Int) { var next = settings; next.lineHeightPercent = value; changeReaderSettings(next, reloadDocument: true) }
    func changePageMargin(_ value: Int) { var next = settings; next.pageMarginPx = value; changeReaderSettings(next, reloadDocument: true) }
    func changeFontFamily(_ value: ReaderFont) { var next = settings; next.font = value; changeReaderSettings(next, reloadDocument: true) }
    func changeAnimationEnabled(_ value: Bool) { var next = settings; next.animationEnabled = value; changeReaderSettings(next, reloadDocument: false) }
    /// The page number on or off. The page's bottom margin changes with it, so the chapter is laid out again.
    func changePageNumber(_ value: Bool) { var next = settings; next.pageNumber = value; changeReaderSettings(next, reloadDocument: true) }
    /// Redraws the page in the app theme, if it is not the one already shown.
    func followAppTheme(_ theme: ReaderTheme) { var next = settings; next.theme = theme; changeReaderSettings(next, reloadDocument: true) }

    func changeRsvpSpeed(_ value: Int) {
        var next = settings
        next.rsvpWordsPerMinute = value
        changeReaderSettings(next, reloadDocument: false)
        if rsvpPlaying, let token = rsvpToken { scheduleRsvpAdvance(token) }
    }

    /// The Pages setting: Auto, One or Two. Shared with the page reader for books.
    func changeTextPages(_ value: PageSpread) {
        guard value != textPages else { return }
        if !loadingPage { savePosition() }
        textPages = value
        defaults.set(value.rawValue, forKey: PageSpread.bookKey)
        guard let pages = pageView else { return }
        if updateTextColumns(pages.bounds.size), chapterLoadRequested, book != nil {
            clearQueuedTurns()
            pages.endTurn()
            loadChapter()
        }
    }

    /// Works out how many pages share a page view of this size; true when that changed.
    @discardableResult
    private func updateTextColumns(_ size: CGSize) -> Bool {
        let result = TextPagesLayout.onScreen(width: size.width, height: size.height, pages: textPages)
        canShowTwoPages = result.canShowTwo
        guard result.columns != textColumns else { return false }
        textColumns = result.columns
        return true
    }

    /// The page is about to change size (a rotation, a window resize). When that changes how many
    /// pages fit, the chapter is laid out again at the last settled place; otherwise it reflows in place.
    private func viewportChanging(_ size: CGSize) {
        guard book != nil else { return }
        if !chapterLoadRequested {
            // Lay the first chapter out once the page has its size, with the right number of pages.
            updateTextColumns(size)
            chapterLoadRequested = true
            loadChapter()
            return
        }
        if updateTextColumns(size) {
            clearQueuedTurns()
            pageView?.endTurn()
            loadChapter()
        } else {
            prepareReflow()
        }
    }

    private func changeReaderSettings(_ value: ReaderSettings, reloadDocument: Bool) {
        let normalized = value.normalized()
        guard normalized != settings else { return }
        if !loadingPage { savePosition() }
        pageView?.endTurn()
        settings = normalized
        writeSettings()
        pageView?.animateTurns = normalized.effectiveAnimationEnabled
        pageView?.pageColor = UIColor(normalized.theme.page)
        pageView?.webView.setAppearance(dark: normalized.theme.isDark)
        if reloadDocument, book != nil, pageView != nil, chapterLoadRequested { loadChapter() }
    }

    // MARK: Turning pages

    /// Turns one page. A tap or fling first has the page view copy the page off the screen and then
    /// turns; a held curl and a turn made while another is still playing go straight through.
    func turnPage(_ forward: Bool) {
        guard let pages = pageView, !rsvpMode, zoomedImage == nil else { return }
        if pages.capturingTurn || (pages.turning && !pages.awaitingInteractiveNavigation) || !queuedTurns.isEmpty {
            // A turn asked for while another is copying or playing is kept, in order, and starts as soon
            // as that one lands, which now lands quickly. Each tap is one page: none is lost or doubled.
            queuedTurns.append(forward)
            pages.hurry()
            if !pages.capturingTurn && !pages.turning { startQueuedTurn() }
            return
        }
        if pages.awaitingInteractiveNavigation || loadingPage {
            performTurn(forward)
        } else {
            pages.captureForTurn { [weak self, weak pages] in
                guard let self, let pages, pageView === pages, !destroyed else { return }
                performTurn(forward)
            }
        }
    }

    /// Starts the oldest queued turn, once the page is free.
    private func startQueuedTurn() {
        guard let pages = pageView else { return queuedTurns.removeAll() }
        if queuedTurns.isEmpty || pages.capturingTurn || pages.turning || destroyed { return }
        if loadingPage { return } // The settling page reveals and finishes its turn, which starts the next.
        let forward = queuedTurns.removeFirst()
        pages.captureForTurn { [weak self, weak pages] in
            guard let self, let pages, pageView === pages, !destroyed else { return }
            performTurn(forward)
            // The end of the book: no turn began, so the rest go the same way. Drop them.
            if !pages.turning { if pageAtBoundary(forward) { queuedTurns.removeAll() } else { startQueuedTurn() } }
        }
    }

    private func pageAtBoundary(_ forward: Bool) -> Bool {
        guard let book, let view = pageView else { return true }
        return forward ? chapter >= book.chapters.count - 1 && view.pageIndex >= view.lastPage : chapter <= 0 && view.pageIndex <= 0
    }

    /// Drops queued turns: the reader is going somewhere else (contents, search, a new layout).
    func clearQueuedTurns() { queuedTurns.removeAll() }

    private func performTurn(_ forward: Bool) {
        guard let pages = pageView, let book else { return }
        let continuesInteractiveTurn = pages.awaitingInteractiveNavigation
        if pages.turning && !continuesInteractiveTurn { pages.endTurn() }
        if loadingPage { return }
        clearSelection()
        editingAnnotationID = nil
        let pageIndex = pages.pageIndex, lastPage = pages.lastPage
        let target = pageIndex + (forward ? 1 : -1)
        let inside = target >= 0 && target <= lastPage
        // A held curl shows its number when the finger lets go; a tap or fling shows it now.
        pendingTurnPageNumber = PageTurnRules.turnTargetPageNumber(pageIndex: pageIndex, lastPage: lastPage, forward: forward).map {
            // Forward past the chapter's last page, the next chapter starts right after this one's pages.
            $0 + (inside ? chapterPageOffset : chapterPageOffset + lastPage + 1)
        }
        turnPageNumber = continuesInteractiveTurn ? nil : pendingTurnPageNumber
        if inside {
            markReaderNavigation()
            turnOrigin = TurnOrigin(chapter: chapter, page: pageIndex, fraction: pages.pageFraction)
            if continuesInteractiveTurn { pages.commitInteractiveNavigation() } else { pages.beginTurn(forward: forward) }
            if !queuedTurns.isEmpty { pages.hurry() }
            pages.openPage(target)
            savePosition()
            pages.revealTurn()
        } else {
            let next = chapter + (forward ? 1 : -1)
            guard book.chapters.indices.contains(next) else {
                pendingTurnPageNumber = nil
                turnPageNumber = nil
                show(forward ? "End of book" : "Beginning of book")
                return
            }
            markReaderNavigation()
            turnOrigin = TurnOrigin(chapter: chapter, page: pageIndex, fraction: pages.pageFraction)
            if continuesInteractiveTurn { pages.commitInteractiveNavigation() } else { pages.beginTurn(forward: forward) }
            if !queuedTurns.isEmpty { pages.hurry() }
            goTo(next, atEnd: !forward, keepTurn: true)
        }
    }

    private func restoreCancelledTurn() {
        guard let pages = pageView else { return }
        guard let origin = turnOrigin else { return pages.completeCancellation() }
        restoringCancelledTurn = true
        restorePosition = origin.fraction
        defaults.set(origin.chapter, forKey: bookKey("chapter"))
        defaults.set(origin.fraction, forKey: bookKey("pageFraction"))
        if chapter != origin.chapter || !documentReady {
            chapter = origin.chapter
            loadChapter()
            return
        }
        loadingPage = true
        pages.openPage(origin.page)
        pages.whenDrawn(timeout: 0.4) { [weak self, weak pages] in
            guard let self, let pages, pageView === pages, pages.awaitingCancellationRestore else { return }
            loadingPage = false
            savePosition()
            pages.completeCancellation()
        }
    }

    /// Opens a chapter at its start, or its end when a page turned back into it.
    func goTo(_ index: Int, atEnd: Bool = false, keepTurn: Bool = false) {
        guard let book, book.chapters.indices.contains(index) else { return }
        markReaderNavigation()
        if !keepTurn {
            clearQueuedTurns()
            pageView?.endTurn()
        }
        chapter = index
        restorePosition = atEnd ? 1 : 0
        // An animated destination is speculative until the turn finishes, so the settled place stays.
        if !keepTurn {
            defaults.set(chapter, forKey: bookKey("chapter"))
            defaults.set(restorePosition, forKey: bookKey("pageFraction"))
            saveInBackground(progressLocator(chapter: chapter, fraction: restorePosition))
        }
        loadChapter()
    }

    /// The slider let go at whole-book page `page` (from 0): open that page, in this chapter or another.
    func goToBookPage(_ page: Int) {
        guard let book else { return }
        let (target, fraction) = BookPages.pagePosition(weights: chapterWeights, measured: measuredChapterPages, page: page)
        let index = min(max(target, 0), book.chapters.count - 1)
        clearQueuedTurns()
        pageView?.endTurn()
        clearSelection()
        markReaderNavigation()
        if index == chapter, let view = pageView, documentReady, !loadingPage {
            let inChapter = min(max(page - chapterPageOffset, 0), view.lastPage)
            if inChapter == view.pageIndex { return }
            restorePosition = view.lastPage == 0 ? 0 : Double(Float(inChapter) / Float(view.lastPage))
            view.openPage(inChapter)
            savePosition()
            return
        }
        chapter = index
        restorePosition = BookPages.finiteFraction(fraction)
        defaults.set(chapter, forKey: bookKey("chapter"))
        defaults.set(restorePosition, forKey: bookKey("pageFraction"))
        saveInBackground(progressLocator(chapter: chapter, fraction: restorePosition))
        loadChapter()
    }

    // MARK: Chapters and settling

    func loadChapter() {
        guard let book, let pages = pageView else { return }
        loadingPage = true
        documentReady = false
        narrationMarkupReady = false
        lastNarrationWord = -1
        restoreFragment = nil
        selectedParagraph = nil
        editingAnnotationID = nil
        paintedAnnotations = 0
        reflowGeneration += 1 // Cancel all restores belonging to the previous document.
        // Distinguish A -> B -> A loads: a late answer for the first A must not settle the new A.
        navigationGeneration += 1
        let url = BookSchemeHandler.url(path: book.chapters[chapter].path, navigation: navigationGeneration)
        expectedURL = url
        pages.hasLinks = false
        pages.resetPagePosition()
        pages.webView.load(URLRequest(url: url))
    }

    /// Follows a link tapped on the page. A link out of the book is refused; one to a chapter opens it.
    private func followLink(_ address: String) {
        guard let book, let pages = pageView, let url = URL(string: address) else { return }
        guard BookSchemeHandler.isPublication(url) else {
            show("External links are disabled in the reader")
            return
        }
        guard let index = book.chapterIndex(for: BookSchemeHandler.path(of: url)) else { return }
        if index != chapter {
            markReaderNavigation()
            chapter = index
            restorePosition = 0
        }
        loadingPage = true
        documentReady = false
        reflowGeneration += 1
        navigationGeneration += 1
        let fragment = URLComponents(url: url, resolvingAgainstBaseURL: false)?.fragment
        let target = BookSchemeHandler.url(path: book.chapters[index].path, navigation: navigationGeneration, fragment: fragment)
        expectedURL = target
        restoreFragment = fragment
        narrationMarkupReady = false
        lastNarrationWord = -1
        paintedAnnotations = 0
        pages.hasLinks = false
        pages.resetPagePosition()
        pages.webView.load(URLRequest(url: target))
    }

    private func pageFinished(_ url: URL) {
        guard let pages = pageView, url == expectedURL, pages.webView.url == url else { return }
        documentReady = true
        installNarrationMarkup()
        if rsvpMode { installRsvpIndex() }
        // Whether a side tap has to look for a link first.
        Task {
            let found = try? await pages.webView.evaluateJavaScript("document.querySelector('a[href]') !== null", in: nil, contentWorld: .defaultClient) as? Bool
            if pageView === pages, expectedURL == url { pages.hasLinks = found ?? false }
        }
    }

    private func pageFailed(_ url: URL?) {
        guard let pages = pageView else { return }
        documentReady = false
        if pages.turning, turnOrigin != nil, !restoringCancelledTurn {
            restoreCancelledTurn()
        } else {
            loadingPage = false
            restoringCancelledTurn = false
            turnOrigin = nil
            pendingTurnPageNumber = nil
            turnPageNumber = nil
            pages.endTurn()
            show("Could not open this chapter")
        }
    }

    func prepareReflow() {
        clearQueuedTurns()
        loadingPage = true
        pageView?.endTurn()
        settleLayout()
    }

    func chapterLabel(_ index: Int) -> String { book?.chapterLabel(index) ?? "Chapter \(index + 1)" }

    private static let settleFrameTimeout: TimeInterval = 1.5

    /// Brings a loaded or resized chapter to rest on the saved place: waits for a drawn frame, ends
    /// the chapter on a whole page, samples the layout until three samples agree, opens the page that
    /// holds the saved words (or the saved fraction), and starts over if the layout moved meanwhile.
    func settleLayout() {
        guard let view = pageView else { return }
        loadingPage = true
        reflowGeneration += 1
        let generation = reflowGeneration
        guard documentReady, let url = expectedURL else { return } // The finished load will settle the current document.
        settleTask?.cancel()
        settleTask = Task { [weak self] in await self?.settle(view, generation: generation, url: url) }
    }

    private func drawn(_ view: BookPageView) async {
        await withCheckedContinuation { continuation in
            view.whenDrawn(timeout: Self.settleFrameTimeout) { continuation.resume() }
        }
    }

    private func settle(_ view: BookPageView, generation: Int, url: URL) async {
        func current() -> Bool {
            pageView === view && generation == reflowGeneration && documentReady && expectedURL == url && view.webView.url == url
        }
        func sample() -> PageLayoutSample {
            PageLayoutSample(width: Int(view.bounds.width.rounded()), height: Int(view.bounds.height.rounded()), lastPage: view.lastPage, textZoom: settings.textZoom)
        }
        guard current() else { return }
        await drawn(view)
        guard current() else { return }
        if !layout.vertical {
            _ = await ReaderEngine.call("CloudShelfReader.fillHorizontalPages()", in: view.webView)
            guard current() else { return }
        }
        var stable = PageLayoutStability()
        var anchorChecked = false
        var anchorPage: Int?
        var fragmentPage: Int?
        var fragmentChecked = false
        while true {
            let observed = sample()
            guard stable.observe(observed) else {
                try? await Task.sleep(for: .milliseconds(50))
                guard current() else { return }
                continue
            }
            if let fragment = restoreFragment, !fragmentChecked {
                // A link with an anchor: ask the page which page holds it.
                fragmentChecked = true
                let quoted = String(decoding: (try? JSONEncoder().encode(fragment)) ?? Data("\"\"".utf8), as: UTF8.self)
                let page = (try? await view.webView.evaluateJavaScript("window.CSR ? CSR.pageOfAnchor(\(quoted)) : -1", in: nil, contentWorld: .defaultClient) as? NSNumber)?.intValue
                guard current() else { return }
                fragmentPage = page.flatMap { $0 >= 0 ? $0 : nil }
                continue
            }
            let anchor = textPlace.flatMap { restoreFragment == nil && pdfPages == nil && $0.chapter == chapter && $0.fraction == restorePosition ? $0 : nil }
            if let anchor, !anchorChecked {
                // Ask the page which page holds the saved words, then measure again with the answer.
                anchorChecked = true
                let page = await ReaderEngine.callInt("CloudShelfReader.pageOfOffset(\(anchor.offset))", in: view.webView)
                guard current() else { return }
                anchorPage = page.flatMap { $0 >= 0 ? $0 : nil }
                continue
            }
            let anchored = anchor == nil ? nil : anchorPage.flatMap { $0 <= view.lastPage ? $0 : nil }
            if var anchor, let anchored {
                anchor.pageIndex = anchored
                anchor.lastPage = view.lastPage
                textPlace = anchor
            }
            let target = fragmentPage.map { min($0, view.lastPage) } ?? anchored ?? BookPages.pageIndex(forFraction: restorePosition, lastPage: view.lastPage)
            view.openPage(target)
            await drawn(view)
            guard current() else { return }
            if sample() != observed {
                settleLayout()
                return
            }
            if restoreFragment != nil {
                restoreFragment = nil
                restorePosition = view.pageFraction
            }
            loadingPage = false
            savePosition()
            if rsvpMode { syncRsvpPage(rsvpToken) }
            view.revealTurn()
            if searchOpen { paintSearch() }
            paintAnnotations()
            if !queuedTurns.isEmpty, !view.turning { startQueuedTurn() }
            return
        }
    }

    // MARK: The place

    /// Records this chapter's laid-out pages for the current layout and recomputes the whole-book numbers.
    private func updateBookPages(_ pagesInChapter: Int) {
        guard let pages = pageView else { return }
        let layoutKey = [layout.signature, String(settings.textZoom), String(settings.lineHeightPercent), String(settings.pageMarginPx),
                         settings.font.rawValue, String(Int(pages.bounds.width.rounded())), String(Int(pages.bounds.height.rounded()))].joined(separator: "|")
            + (textColumns == 2 ? "|pages2" : "") + (settings.pageNumber ? "" : "|nonumber")
        let key = bookKey("pageCounts")
        if layoutKey != measuredLayout {
            measuredLayout = layoutKey
            measuredChapterPages.removeAll()
            if let data = defaults.string(forKey: key)?.data(using: .utf8),
               let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let counts = saved[layoutKey] as? [String: Any] {
                for (chapter, count) in counts {
                    if let index = Int(chapter), let number = (count as? NSNumber)?.intValue { measuredChapterPages[index] = number }
                }
            }
        }
        if measuredChapterPages[chapter] != pagesInChapter {
            measuredChapterPages[chapter] = pagesInChapter
            // Keep only this layout's counts: a rotation or settings change starts a new set.
            let counts = Dictionary(uniqueKeysWithValues: measuredChapterPages.map { (String($0.key), $0.value) })
            if let data = try? JSONSerialization.data(withJSONObject: [layoutKey: counts]) {
                defaults.set(String(decoding: data, as: UTF8.self), forKey: key)
            }
        }
        chapterPageOffset = BookPages.pagesBefore(weights: chapterWeights, measured: measuredChapterPages, chapter: chapter)
        bookPages = max(BookPages.pageCount(weights: chapterWeights, measured: measuredChapterPages), chapterPageOffset + pagesInChapter)
    }

    /// Saves the settled page as the place: on this device at once, and to sync with its first words.
    /// Never while a chapter is loading or a page is turning.
    func savePosition() {
        guard let view = pageView, !loadingPage, !revision.isEmpty, !view.turning else { return }
        pendingTurnPageNumber = nil
        turnPageNumber = nil
        let pageIndex = view.pageIndex, lastPage = view.lastPage
        let fraction = BookPages.settledFraction(bookmark: restorePosition, pageIndex: pageIndex, lastPage: lastPage)
        restorePosition = fraction
        if currentPage != pageIndex + 1 { currentPage = pageIndex + 1 }
        if chapterPages != lastPage + 1 { chapterPages = lastPage + 1 }
        updateBookPages(lastPage + 1)
        progress = BookPages.progress(weights: chapterWeights, chapter: chapter,
                                      fraction: chapter == chapterWeights.count - 1 && pageIndex == lastPage ? 1 : fraction)
        defaults.set(chapter, forKey: bookKey("chapter"))
        defaults.set(fraction, forKey: bookKey("pageFraction"))
        var locator = progressLocator(chapter: chapter, fraction: fraction)
        if let position = narrationPositionIfLoaded() { locator.audioPositionMs = max(position, 0) }
        if let pdfPages { pdfSource?.binding.pageChanged(pdfPages.page(chapter: chapter, fraction: fraction)) }
        saveWithTextPlace(view, locator: locator, fraction: fraction)
    }

    /// Sends a settled page's place with its text place, so another screen opens on the same words.
    /// The page is asked for the first character it shows unless that is already known for this page.
    /// The answer takes a few milliseconds; if none comes, the place goes without it and other devices
    /// fall back to the fraction.
    private func saveWithTextPlace(_ view: BookPageView, locator: SyncLocator, fraction: Double) {
        let page = view.pageIndex, last = view.lastPage
        textPlaceRequest += 1
        let request = textPlaceRequest
        func send(_ offset: Int?) {
            var locator = locator
            locator.offset = offset
            saveInBackground(locator)
        }
        if pdfPages != nil {
            textPlace = nil
            return send(nil)
        }
        if var known = textPlace, known.chapter == chapter, known.pageIndex == page, known.lastPage == last {
            known.fraction = fraction
            textPlace = known
            return send(known.offset)
        }
        textPlace = nil
        let atChapter = chapter
        var answered = false
        func answer(_ offset: Int?) {
            guard !answered else { return }
            answered = true
            guard request == textPlaceRequest else { return } // A later save carries the place.
            if let offset, chapter == atChapter, view.pageIndex == page, view.lastPage == last, restorePosition == fraction {
                textPlace = TextPlace(chapter: atChapter, offset: offset, pageIndex: page, lastPage: last, fraction: fraction)
            }
            send(offset)
        }
        Task {
            let start = await ReaderEngine.callInt("CloudShelfReader.pageStart(\(page))", in: view.webView)
            answer(start.flatMap { $0 >= 0 ? $0 : nil })
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { answer(nil) }
    }

    /// The synced place. An EPUB's is its chapter and how far into it. A PDF's is its page, which the
    /// page reader and other devices understand too; "TEXT" marks that it carries no page layout.
    func progressLocator(chapter: Int, fraction: Double) -> SyncLocator {
        if let pdfPages { return SyncLocator(page: pdfPages.page(chapter: chapter, fraction: fraction), fraction: 0, mode: "TEXT") }
        return SyncLocator(page: chapter, fraction: BookPages.wireFraction(fraction))
    }

    /// Every progress write goes through here.
    func saveInBackground(_ locator: SyncLocator) {
        guard !item.id.isEmpty, !revision.isEmpty else { return }
        lastSavedLocator = locator
        app.progress.saveInBackground(itemID: item.id, kind: "book", content: revision, locator: locator)
    }

    /// The last place handed to sync, for tests and the narration checkpoint.
    @ObservationIgnored private(set) var lastSavedLocator: SyncLocator?

    /// Sets the place by hand: the rapid reader and narration move the bookmark with their words.
    func setBookmark(chapter: Int, fraction: Double, persist: Bool) {
        self.chapter = chapter
        restorePosition = fraction
        if persist {
            defaults.set(chapter, forKey: bookKey("chapter"))
            defaults.set(fraction, forKey: bookKey("pageFraction"))
        }
    }

    func setProgress(_ value: Double) { progress = value }

    // MARK: Taps on the page

    private func middleTap(at point: CGPoint) {
        guard let view = pageView else { return }
        if selectedParagraph != nil { return clearSelection() }
        if editingAnnotationID != nil { editingAnnotationID = nil; return }
        guard documentReady, !loadingPage else {
            showHeader.toggle()
            return
        }
        let generation = navigationGeneration
        Task {
            let json = try? await view.webView.evaluateJavaScript("window.CSR ? CSR.hit(\(point.x), \(point.y), \(paintedAnnotations > 0)) : ''",
                                                                  in: nil, contentWorld: .defaultClient) as? String
            guard generation == navigationGeneration, pageView === view else { return }
            let hit = json.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            if let href = Self.linkTarget(hitJSON: json) { return followLink(href) }
            if let id = hit?["annotation"] as? String, !id.isEmpty {
                showHeader = false
                editingAnnotationID = id
                return
            }
            showHeader.toggle()
        }
    }

    /// A tap on a side third of a chapter with links: a link under the finger is followed, as on
    /// Android, where a footnote mark near a line end opens. Anything else turns the page.
    private func sideTap(at point: CGPoint, forward: Bool) {
        guard let view = pageView, documentReady, !loadingPage, !view.turning, !view.capturingTurn, !rsvpMode else { return turnPage(forward) }
        let generation = navigationGeneration
        Task {
            let json = try? await view.webView.evaluateJavaScript("window.CSR ? CSR.hit(\(point.x), \(point.y), false) : ''",
                                                                  in: nil, contentWorld: .defaultClient) as? String
            guard generation == navigationGeneration, pageView === view else { return }
            if let href = Self.linkTarget(hitJSON: json) { return followLink(href) }
            turnPage(forward)
        }
    }

    /// The link in the page's answer to `CSR.hit`, or nil when the point is on none.
    nonisolated static func linkTarget(hitJSON: String?) -> String? {
        guard let hit = hitJSON.flatMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }),
              let href = hit["href"] as? String, !href.isEmpty else { return nil }
        return href
    }

    /// Puts away the paragraph picked with a long press, and its mark on the page.
    func clearSelection() {
        guard selectedParagraph != nil else { return }
        selectedParagraph = nil
        Task { _ = await ReaderEngine.call("CloudShelfReader.clearParagraph()", in: pageView?.webView) }
    }

    /// A long press: picks the paragraph under the finger and shows it in the selection card.
    private func selectParagraph(at point: CGPoint) {
        guard let view = pageView, !loadingPage, documentReady, !view.turning, view.bounds.width > 0, view.bounds.height > 0 else { return }
        let mark = settings.theme == .eink ? "rgba(0,0,0,.16)" : "rgba(96,165,250,.30)"
        let generation = navigationGeneration
        Task {
            // Word markup first: adding it later would break the mark's ranges.
            let call = "(CloudShelfReader.installWordMarkup(), CloudShelfReader.paragraphAt(\(point.x / view.bounds.width), \(point.y / view.bounds.height), {\"mark\":\"\(mark)\"}))"
            guard let json = await ReaderEngine.callString(call, in: view.webView), !json.isEmpty,
                  generation == navigationGeneration, pageView === view, !loadingPage,
                  let picked = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
                  let text = picked["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let words = (try? await view.webView.evaluateJavaScript("window.CSR ? CSR.markedWords() : ''", in: nil, contentWorld: .defaultClient) as? String)
                .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [[Any]] } ?? []
            guard generation == navigationGeneration, pageView === view else { return }
            showHeader = false
            editingAnnotationID = nil
            selectedParagraph = SelectedParagraph(
                text: text, place: "\(chapterLabel(chapter)), page \(textPageLabel(shownPage, columns: textColumns))",
                page: (picked["page"] as? NSNumber)?.intValue ?? view.pageIndex,
                words: words.compactMap { pair in
                    guard pair.count == 2, let ordinal = (pair[0] as? NSNumber)?.intValue, let word = pair[1] as? String else { return nil }
                    return (ordinal, word)
                })
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
    }

    /// A double tap: opens the picture under the finger, if there is one, zoomable over the page.
    private func openImage(at point: CGPoint) {
        guard let view = pageView, let book, !loadingPage, documentReady, !view.turning, view.bounds.width > 0, view.bounds.height > 0 else { return }
        Task {
            guard let address = await ReaderEngine.callString("CloudShelfReader.imageAt(\(point.x / view.bounds.width), \(point.y / view.bounds.height))", in: view.webView),
                  !address.isEmpty, let url = URL(string: address), BookSchemeHandler.isPublication(url) else { return }
            let path = BookSchemeHandler.path(of: url)
            let image = await Task.detached { (try? book.read(path)).flatMap { ReaderZoomImage.decode($0) } }.value
            guard let image, self.book === book, !destroyed else { return }
            showHeader = false
            zoomedImage = image
        }
    }

    // MARK: Search

    func openSearch() {
        showHeader = false
        searchOpen = true
    }

    func closeSearch() {
        searchTask?.cancel()
        searchTask = nil
        searchOpen = false
        searching = false
        searchQuery = ""
        searchHits = []
        searchCurrent = -1
        searchMessage = nil
        pendingSearchJump = nil
        Task { _ = await ReaderEngine.call("CloudShelfReader.clearSearch()", in: pageView?.webView) }
    }

    /// Searches the whole book in the background, chapter by chapter, from the archive on this device.
    /// Results appear as each chapter is read; the first one is not opened until chosen.
    func runSearch(_ query: String) {
        guard let book else { return }
        searchTask?.cancel()
        searchQuery = query
        searchHits = []
        searchCurrent = -1
        pendingSearchJump = nil
        let folded = SearchText.foldQuery(query)
        guard SearchText.searchable(folded) else {
            searching = false
            searchMessage = folded.isEmpty ? nil : "Type at least two letters"
            paintSearch()
            return
        }
        searchMessage = nil
        searching = true
        let index: BookSearchIndex
        if let existing = searchIndex, existing.book === book { index = existing } else {
            index = BookSearchIndex(book: book)
            searchIndex = index
        }
        let chapters = book.chapters.count
        searchTask = Task { [weak self] in
            var total = 0
            for section in 0..<chapters {
                if Task.isCancelled { return }
                let limit = BookSearchIndex.maxHits - total
                let found = await Task.detached(priority: .userInitiated) { index.hits(chapter: section, needle: folded, limit: limit) }.value
                guard let self, !Task.isCancelled else { return }
                guard !found.isEmpty else { continue }
                total += found.count
                searchHits += found
                // Mark this chapter's matches as soon as they are known.
                if section == chapter { paintSearch() }
                if total >= BookSearchIndex.maxHits { break }
            }
            guard let self, !Task.isCancelled else { return }
            searchMessage = searchHits.isEmpty ? "No matches"
                : searchHits.count >= BookSearchIndex.maxHits ? "Showing the first \(searchHits.count) matches" : nil
            searching = false
            paintSearch()
        }
    }

    /// Opens result `index`: its chapter, the page holding it, with the match marked.
    func openSearchHit(_ index: Int) {
        guard searchHits.indices.contains(index) else { return }
        let hit = searchHits[index]
        searchCurrent = index
        clearQueuedTurns()
        if let pages = pageView, pages.turning { pages.endTurn() }
        pendingSearchJump = hit
        markReaderNavigation()
        if hit.section == chapter, documentReady, !loadingPage { paintSearch() } else { goTo(hit.section) }
    }

    func stepSearchHit(_ delta: Int) {
        guard !searchHits.isEmpty else { return }
        let count = searchHits.count
        openSearchHit(searchCurrent < 0 ? (delta < 0 ? count - 1 : 0) : ((searchCurrent + delta) % count + count) % count)
    }

    /// Marks this chapter's matches on the page, the current result more strongly, and turns to the
    /// current one when a jump to it is waiting. Runs after every settle, so a new font or size keeps them.
    func paintSearch() {
        guard let view = pageView, documentReady, !loadingPage else { return }
        let current = searchHits.indices.contains(searchCurrent) && searchHits[searchCurrent].section == chapter ? searchHits[searchCurrent] : nil
        let jump = pendingSearchJump.flatMap { $0 == current ? $0 : nil }
        let query = searchOpen ? searchQuery : ""
        let quoted = String(decoding: (try? JSONEncoder().encode(query)) ?? Data("\"\"".utf8), as: UTF8.self)
        let call = "CloudShelfReader.search(\(quoted), \(current?.occurrence ?? -1), \(current?.chapterMatches ?? -1), \(current?.offsetFraction ?? 0), \(settings.theme.searchColorsJSON))"
        let generation = navigationGeneration, shownChapter = chapter
        Task {
            let json = await ReaderEngine.callString(call, in: view.webView)
            guard let jump, pendingSearchJump == jump, pageView === view,
                  generation == navigationGeneration, shownChapter == chapter, !loadingPage else { return }
            pendingSearchJump = nil
            let page = json.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
                .flatMap { ($0["page"] as? NSNumber)?.intValue } ?? -1
            guard page >= 0 else { return }
            if page != view.pageIndex {
                view.endTurn()
                view.openPage(page)
            }
            savePosition()
        }
    }

    // MARK: PDF text edition

    /// Switches a PDF from its text edition to its pages, at the page being read.
    func openPagesView() {
        guard pdfPages != nil, let binding = pdfSource?.binding else { return }
        pageView?.endTurn()
        savePosition()
        binding.readingLayout?.wrappedValue = .pages
    }

    // MARK: Back, pause and leaving

    /// iOS has no Back button. A swipe in from the left edge closes what is open, one thing at a
    /// time, in Android's order, and then leaves the book.
    func back() {
        if zoomedImage != nil { zoomedImage = nil }
        else if selectedParagraph != nil { clearSelection() }
        else if editingAnnotationID != nil { editingAnnotationID = nil }
        else if searchOpen { closeSearch() }
        else if rsvpMode { exitRsvpMode() }
        else if showControls || showMore { setControlsVisible(false); showMore = false }
        else if showChapters { showChapters = false }
        else if !illustrationMode && showHeader && book != nil { showHeader = false }
        else if illustrationMode { applyIllustrationMode(false) }
        else { onClose(false) }
    }

    /// The reader left the screen: the app went to the background, or another screen covers it.
    func pause() {
        if rsvpMode { pauseRsvp() }
        if let pages = pageView {
            if pages.shouldRestoreOriginOnInterruption, let origin = turnOrigin {
                // The destination page is only a preview while the finger is down. Put the settled
                // place back before the copy of the old page is removed.
                restorePosition = origin.fraction
                defaults.set(origin.chapter, forKey: bookKey("chapter"))
                defaults.set(origin.fraction, forKey: bookKey("pageFraction"))
                pages.endTurn()
                if chapter != origin.chapter || !documentReady {
                    chapter = origin.chapter
                    loadChapter()
                } else {
                    pages.openPage(origin.page)
                }
            } else {
                pages.endTurn()
            }
            turnOrigin = nil
        }
        savePosition()
    }

    func stop() {
        wasStopped = true
        tracker?.stop()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// A pen note opened over the reader, or closed. Android's note screen never keeps the screen
    /// awake; the reader under it does again once the note is put away.
    func noteCovers(_ covered: Bool) {
        guard !wasStopped, !destroyed else { return }
        UIApplication.shared.isIdleTimerDisabled = !covered
    }

    /// The reader is on screen: the screen stays awake, and reading time counts.
    func start() {
        tracker?.start()
        UIApplication.shared.isIdleTimerDisabled = true
        if wasStopped {
            wasStopped = false
            followNewerPlace()
        }
    }

    /// A reader left open while another device read on would show its old place, and its next page
    /// turn would save that over the newer one. Back on screen, it asks the server, and reopens at the
    /// newer place if another device has one. A place this device has not uploaded yet always stays.
    private func followNewerPlace() {
        guard book != nil, !revision.isEmpty, !rsvpMode else { return }
        Task {
            await app.progress.pull(wait: ProgressSync.readerWait)
            guard let newer = app.progress.newer(itemID: item.id, kind: "book", content: revision), !destroyed, !rsvpMode else { return }
            let here = progressLocator(chapter: chapter, fraction: pageView.map { $0.pageFraction } ?? restorePosition)
            // Another device that opened at this device's place sends it back with its own fraction.
            let sameText = (newer.offset ?? -1) >= 0 && newer.page == chapter && textPlace?.chapter == chapter && textPlace?.offset == newer.offset
            let samePlace = sameText || (newer.page == here.page && abs(newer.fraction - here.fraction) < 0.001)
            if samePlace { return }
            reopen()
        }
    }

    /// Opens the book again from its saved and synced place, keeping the page view.
    private func reopen() {
        pageView?.endTurn()
        clearQueuedTurns()
        closeSearch()
        selectedParagraph = nil
        textPlace = nil
        loadBook()
    }

    func destroy() {
        guard !destroyed else { return }
        pause()
        stop()
        destroyed = true
        reflowGeneration += 1
        documentReady = false
        narrationTimer?.invalidate()
        narrationTimer = nil
        rsvpTick?.cancel()
        searchTask?.cancel()
        settleTask?.cancel()
        loadTask?.cancel()
        clearQueuedTurns()
        pageView?.onViewportChanging = nil
        pageView?.endTurn()
        pageView?.webView.stopLoading()
        pageView = nil
        Task { [app] in await app.progress.flush() }
    }
}
