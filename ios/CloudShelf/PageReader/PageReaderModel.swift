import Observation
import SwiftUI
import UIKit

/// The page reader's state and rules, a port of Android's `ComicReaderViewModel`: it opens the
/// document, keeps the one locator, draws the pages on screen and those a turn away, and saves the
/// place. The screen only shows what it publishes.
@Observable
final class PageReaderModel {
    /// One page on screen: its picture and the region it is fitted in.
    struct RenderedPage: Equatable {
        let pageIndex: Int
        let bitmap: PageBitmap
        var regionIndex = 0
        var renderScale: CGFloat = 1

        static func == (a: RenderedPage, b: RenderedPage) -> Bool {
            a.pageIndex == b.pageIndex && a.bitmap === b.bitmap && a.regionIndex == b.regionIndex && a.renderScale == b.renderScale
        }
    }

    /// The pages shown, with the locator and layout they were drawn for.
    struct Screen: Equatable {
        var reader: PageReaderState
        var pages: [RenderedPage]
        var zoom: PageZoom
        var layout: PageLayoutResult
        var isRendering = false

        var pageIndex: Int { reader.pageIndex }
        var pageCount: Int { reader.pageCount }
    }

    struct DownloadPanel: Equatable {
        var title: String
        var fileName: String
        var expectedBytes: Int64
        var status: DownloadState = .remote
        var progress: Double = 0
        var error: String?
    }

    struct ErrorPanel: Equatable {
        var message: String
        var retryable: Bool
        var failedPageIndex: Int?
        var pageCount: Int?
    }

    enum Phase: Equatable {
        case loading
        case awaitingViewport(page: Int, count: Int)
        case download(DownloadPanel)
        case page
        case error(ErrorPanel)
    }

    struct SearchState: Equatable {
        var active = false
        var query = ""
        var searching = false
        var hits: [PageSearchHit] = []
        var current = -1
        var message: String?
    }

    /// A paragraph picked with a long press: its text and where it sits, as page fractions.
    struct TextSelection: Equatable {
        let pageIndex: Int
        let text: String
        let rects: [CGRect]
    }

    struct Lookup: Equatable {
        var pageIndex: Int
        var boxIndex: Int
    }

    struct Banner: Equatable {
        let id = UUID()
        let text: String
    }

    enum Panel { case display, more }

    @ObservationIgnored let app: AppModel
    let itemID: String
    /// A page to open at instead of the saved place: the text view's page, once.
    @ObservationIgnored private var startPage: Int?
    /// True when the shell reopened this reader after the system ended the app. Only then does the
    /// page and zoom kept for that return count, and only once.
    @ObservationIgnored private var restoring: Bool
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let transient: PageTransientStore
    @ObservationIgnored private let settings: PageLayoutSettings
    @ObservationIgnored private let renderer = PageRenderer()
    @ObservationIgnored private let documents = PageDocumentStore()
    @ObservationIgnored private let progressStore: PageProgressStore
    /// Leaves the reader. `toShelf` also returns to the shelf.
    @ObservationIgnored var onClose: (_ toShelf: Bool) -> Void = { _ in }
    /// Switches a book PDF to its reflowed text at a page. Set by the host for a book PDF.
    @ObservationIgnored var onReflow: ((Int) -> Void)?

    private(set) var phase = Phase.loading
    /// The last pages drawn. They stay behind an error panel.
    private(set) var screen: Screen?
    private(set) var title = "Reader"
    private(set) var isBook = false
    private(set) var isPDF = false
    private(set) var chromeVisible = false
    var panel: Panel?
    var contentsVisible = false
    /// The bar place a controller or keyboard has moved to.
    private(set) var focusedPlace: Int?
    private(set) var textLayer: TextLayer?
    private(set) var lookup: Lookup?
    /// Where the open text box is drawn, in screen coordinates. The page view publishes it.
    var lookupAnchor: CGRect?
    private(set) var showTextBoxes: Bool
    private(set) var summary: PageDocumentSummary?
    private(set) var search = SearchState()
    private(set) var selection: TextSelection?
    private(set) var turnAnimation: Bool
    private(set) var pageNumber: Bool
    private(set) var banner: Banner?
    var openNoteID: String?
    private(set) var look = PageLook.plain

    @ObservationIgnored private var item: MediaItem?
    @ObservationIgnored private var document: (any PageDocument)?
    @ObservationIgnored private var pdfText: PageTextLayer?
    @ObservationIgnored private(set) var readerState: PageReaderState?
    @ObservationIgnored private var settledState: PageReaderState?
    @ObservationIgnored private var zoom = PageZoom()
    @ObservationIgnored private var viewport = CGSize.zero
    @ObservationIgnored private var displayScale: CGFloat = 1
    @ObservationIgnored private var insets: (left: CGFloat, right: CGFloat) = (0, 0)
    @ObservationIgnored private var pageAspect: CGFloat?
    @ObservationIgnored private var pages = PageSpread.auto
    /// The page being read when a held turn began, until the finger lets go.
    @ObservationIgnored private var dragOrigin: PageReaderState?
    /// +1 after a turn forward, -1 after a turn back: the pages ahead on that side are drawn first.
    @ObservationIgnored private var lastTurn = 1
    @ObservationIgnored private var renderRequestID = 0
    @ObservationIgnored private var activeRenderRequestID = 0
    @ObservationIgnored private var pendingProgressSave = false
    @ObservationIgnored private var catalogRefreshRequired = false
    @ObservationIgnored private var theme = ReaderTheme.daylight
    @ObservationIgnored private var tracker: ActiveUseTracker?
    @ObservationIgnored private var closed = false

    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var renderTask: Task<Void, Never>?
    @ObservationIgnored private var prefetchTask: Task<Void, Never>?
    @ObservationIgnored private var detailTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    @ObservationIgnored private var extrasTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var selectionTask: Task<Void, Never>?
    @ObservationIgnored private var memoryObserver: (any NSObjectProtocol)?

    init(app: AppModel, itemID: String, startPage: Int? = nil, restoring: Bool = false, theme: ReaderTheme, defaults: UserDefaults = .standard) {
        self.app = app
        self.itemID = PageFormat.isValidItemID(itemID) ? itemID : ""
        self.startPage = startPage.flatMap { $0 >= 0 ? $0 : nil }
        self.restoring = restoring
        self.defaults = defaults
        transient = PageTransientStore(defaults)
        self.theme = theme
        settings = PageLayoutSettings(defaults)
        progressStore = PageProgressStore(defaults)
        showTextBoxes = settings.showTextBoxes
        turnAnimation = settings.turnAnimation
        pageNumber = settings.pageNumber
        let renderer = renderer
        memoryObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            Task { await renderer.clear() }
        }
    }

    // MARK: Derived

    var progressKind: String { isBook ? "book" : "comic" }
    var resolvedDirection: PageDirection { (screen?.reader ?? readerState)?.resolvedDirection ?? .ltr }
    /// Page turns animate: the setting is on and the theme is not E-ink.
    var animatesTurns: Bool { turnAnimation && theme != .eink }
    var turnAnimationLocked: Bool { theme == .eink }
    var hasText: Bool { isPDF && summary?.hasText == true }
    /// Only a PDF from a book library can be reflowed; comics stay pictures.
    var offersReflow: Bool { isPDF && isBook && onReflow != nil && summary?.hasTextEdition == true }
    var documentSha256: String? { document?.revision.sha256 }
    /// The page being read, for the text view to open at.
    var currentPageIndex: Int? { (settledState ?? readerState)?.pageIndex }
    /// The colour around the pages: a dark designed page lends its edge colour.
    var surround: UInt32? { screen?.pages.first?.bitmap.darkEdge }
    /// With a page open the bar comes on a tap. Before one is open it stays, so there is always a
    /// way back to the shelf. Search and a selection use the foot of the screen themselves.
    var barShown: Bool { screen != nil ? chromeVisible && !search.active && selection == nil : true }

    // MARK: Opening

    func open() {
        guard document == nil else { return }
        cancelWork()
        textLayer = nil
        lookup = nil
        summary = nil
        search = SearchState()
        selection = nil
        pdfText = nil
        settledState = nil
        dragOrigin = nil
        pendingProgressSave = false
        phase = .loading
        loadTask = Task { await load() }
    }

    private func cancelWork() {
        for task in [loadTask, renderTask, prefetchTask, detailTask, downloadTask, extrasTask, searchTask, selectionTask] { task?.cancel() }
        renderTask = nil
    }

    private func load() async {
        let id = itemID
        guard !id.isEmpty, let item = app.item(id) else {
            phase = .error(ErrorPanel(message: id.isEmpty ? "Invalid item ID." : "This item is not in the library.", retryable: false))
            return
        }
        self.item = item
        title = item.title
        isBook = item.type == .book
        let primary = item.primaryFile
        isPDF = primary?.isPDF ?? false
        pages = settings.pages(book: isBook)
        turnAnimation = settings.turnAnimation
        pageNumber = settings.pageNumber
        look = PageLook.of(theme: theme, isBook: isBook)
        if tracker == nil {
            tracker = ActiveUseTracker(app: app, itemID: id, kind: .read)
            tracker?.start()
        }
        app.recents.record(id)
        // Another device's place is worth a short wait. The pass keeps running after it.
        await app.progress.pull(wait: ProgressSync.readerWait)
        if Task.isCancelled { return }
        do {
            let opened = try await resolve(item)
            if Task.isCancelled { return }
            var restored = restore(document: opened, item: item)
            // Android keeps these in the activity's saved state, which exists only while the system
            // can bring that activity back. Here they are read for that one return and then dropped,
            // so an old page can never stand in for a newer synced place on a later open.
            let kept = transient.take(itemID: id, sha256: opened.revision.sha256, restoring: restoring)
            restoring = false
            if let kept {
                // The app was ended with this document open: come back to the same page and zoom.
                restored.pageIndex = min(max(kept.page ?? restored.pageIndex, 0), restored.pageCount - 1)
                restored.withinPageFraction = min(max(kept.fraction ?? restored.withinPageFraction, 0), 1)
                zoom = PageZoom(scale: min(max(CGFloat(kept.scale), 1), PageInteraction.maxScale),
                                panX: min(max(CGFloat(kept.panX), -1), 1), panY: min(max(CGFloat(kept.panY), -1), 1))
            } else {
                zoom = PageZoom()
                // Coming from the text view: open at the page being read there.
                if let page = startPage, page != restored.pageIndex {
                    restored.pageIndex = min(max(page, 0), restored.pageCount - 1)
                    restored.withinPageFraction = 0
                    pendingProgressSave = true
                }
            }
            startPage = nil
            pageAspect = await typicalPageAspect(opened)
            if Task.isCancelled { return }
            lastTurn = 1
            document = opened
            readerState = restored
            settledState = restored
            catalogRefreshRequired = false
            phase = .awaitingViewport(page: restored.pageIndex, count: restored.pageCount)
            renderCurrent()
            loadExtras(item: item, sha: opened.revision.sha256)
        } catch PageDocumentError.downloadRequired {
            guard let primary else { return }
            let state = app.offline.downloadState(item)
            let panel = DownloadPanel(title: title, fileName: primary.name, expectedBytes: primary.size, status: state,
                                      progress: app.offline.progress(item), error: app.offline.error(item))
            phase = .download(panel)
            // A PDF is read from its own file, so opening one fetches it straight away. After a
            // failed download the reader waits for Retry instead of looping.
            if state.isActive { observeDownload(enqueue: false) } else if state != .error { observeDownload(enqueue: true) }
        } catch is CancellationError {
        } catch {
            phase = .error(ErrorPanel(message: Self.message(error), retryable: (error as? PageDocumentError)?.retryable ?? true))
        }
    }

    /// Android's `ComicSourceResolver`: a CBZ reads from its download or streams; a PDF needs its file.
    private func resolve(_ item: MediaItem) async throws -> any PageDocument {
        guard let primary = item.primaryFile else { throw PageDocumentError.unsupported("This item has no readable file.") }
        let format = PageFormat.of(primary)
        // Android's `ReaderLauncher.engineFor`: an item of unknown kind with a PDF reads like a book's.
        guard item.type == .comic || ((item.type == .book || item.type == .unknown) && format == .pdf) else {
            throw PageDocumentError.unsupported("This item cannot be opened in the page reader.")
        }
        let revision = PageRevision(itemID: item.id, sha256: primary.sha256, manifestVersion: 1)
        let renderer = renderer
        // Android checks the copy on the device at every open. Here its length is checked: a copy of
        // the wrong length is not read. The download itself was verified by its SHA-256.
        let local = app.offline.localPrimary(item)
        let sound = local.map { Self.hasLength($0, primary.size) } ?? false
        switch format {
        case .pdf:
            guard let local, sound else {
                // A damaged copy goes, so the download panel can fetch the file again.
                if local != nil { app.offline.remove(item) }
                throw PageDocumentError.downloadRequired
            }
            return try await Task.detached { try PdfPageDocument(revision: revision, url: local, renderer: renderer) }.value
        case .cbz:
            if let local, sound {
                return try await Task.detached { try LocalCbzDocument(revision: revision, url: local, renderer: renderer) }.value
            }
            guard let client = app.client else { throw PageDocumentError.remote(APIError.notConfigured.localizedDescription) }
            let native = UIScreen.main.nativeBounds
            let edge = PageRaster.streamEdge(displayLongestPixels: Int(max(native.width, native.height)))
            return try await RemoteCbzDocument.open(itemID: item.id, expectedSha256: primary.sha256, client: client, renderer: renderer, maxEdge: edge)
        case nil:
            throw PageDocumentError.unsupported("This format is not supported.")
        }
    }

    /// True when the file is there and is exactly as long as the catalog says.
    nonisolated static func hasLength(_ url: URL, _ size: Int64) -> Bool {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) == size } ?? false
    }

    /// The restore rule: another device's later place or this device's own for the exact file, else
    /// the page of the newest place saved for another revision of the item.
    private func restore(document: any PageDocument, item: MediaItem) -> PageReaderState {
        let revision = document.revision
        let defaultMode = settings.defaultMode(book: isBook)
        let synced = app.progress.locator(itemID: item.id, kind: progressKind, content: revision.sha256).map { locator in
            // A locator saved by the text reader has no page layout; keep this device's usual one.
            PageCheckpoint(itemID: item.id, fileSha256: revision.sha256, manifestVersion: revision.manifestVersion, pageIndex: locator.page,
                           withinPageFraction: locator.fraction, mode: PageReaderMode.parse(locator.mode) ?? defaultMode,
                           directionOverride: locator.direction.flatMap(PageDirection.init(rawValue:)))
        }
        let exact = synced ?? progressStore.progress(itemID: item.id, sha256: revision.sha256)
        let direction = item.media?.comic?.readingDirection?.lowercased()
        let metadata: PageDirection = direction == "right-to-left" || direction == "rtl" ? .rtl : .ltr
        let state = PageReaderReducer.restore(itemID: item.id, fileSha256: revision.sha256, pageCount: document.pageCount, defaultMode: defaultMode,
                                              metadataDirection: metadata, exactCheckpoint: exact,
                                              previousRevisionCheckpoint: progressStore.latest(itemID: item.id), manifestVersion: revision.manifestVersion)
        if exact == nil || exact?.manifestVersion != revision.manifestVersion { save(state) }
        return state
    }

    /// The shape of a page from the middle of the document, where a cover or a foldout does not mislead.
    private func typicalPageAspect(_ source: any PageDocument) async -> CGFloat? {
        let count = source.pageCount
        var aspects: [CGFloat] = []
        var seen = Set<Int>()
        for index in [count / 2, count / 2 + 1, min(2, count - 1)] where index >= 0 && index < count && seen.insert(index).inserted {
            if let aspect = await source.pageAspect(index) { aspects.append(aspect) }
        }
        aspects.sort()
        return aspects.isEmpty ? nil : aspects[aspects.count / 2]
    }

    /// A PDF's outline and text, or a comic's text layer: the cached copy at once, then a refresh.
    /// Never blocks pages.
    private func loadExtras(item: MediaItem, sha: String) {
        let client = app.client
        let documents = documents
        extrasTask = Task {
            let current: @MainActor () -> Bool = { [weak self] in self?.document?.revision.sha256.lowercased() == sha.lowercased() }
            if isPDF {
                if let cached = await Task.detached(operation: { documents.cachedSummary(sha: sha) }).value, current() { summary = cached }
                if let client, let fresh = try? await documents.refreshSummary(itemID: item.id, sha: sha, client: client), current() { summary = fresh }
            } else {
                if let cached = await Task.detached(operation: { TextLayerStore.cached(sha: sha) }).value, current() { textLayer = cached }
                guard let client else { return }
                switch await TextLayerStore.refresh(itemID: item.id, sha: sha, client: client) {
                case .updated(let fresh):
                    if current() {
                        textLayer = fresh
                        lookup = nil
                    }
                case .removed:
                    if current() {
                        textLayer = nil
                        lookup = nil
                    }
                case .unchanged: break
                }
            }
        }
    }

    // MARK: A PDF that needs its file

    func downloadRequiredDocument() {
        guard case .download = phase else { return }
        observeDownload(enqueue: true)
    }

    /// Follows the item's download. When the file is on the device the reader opens it by itself.
    private func observeDownload(enqueue: Bool) {
        guard downloadTask == nil || downloadTask?.isCancelled == true, let item else { return }
        let expected = item.primaryFile?.sha256.lowercased()
        downloadTask = Task {
            defer { downloadTask = nil }
            if enqueue { app.offline.enqueue([item]) }
            while !Task.isCancelled {
                guard case .download(var panel) = phase else { return }
                let now = app.item(item.id)
                let revisionChanged = now?.primaryFile?.sha256.lowercased() != expected
                let state = app.offline.downloadState(item)
                if !revisionChanged {
                    panel.status = state
                    panel.progress = app.offline.progress(item)
                    panel.error = app.offline.error(item)
                    if phase != .download(panel) { phase = .download(panel) }
                }
                if revisionChanged || (state == .cached && app.offline.localPrimary(item) != nil) {
                    document = nil
                    open()
                    return
                }
                if state == .error || (!state.isActive && state != .cached && !enqueue) { return }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    func retry() {
        if catalogRefreshRequired {
            phase = .loading
            loadTask?.cancel()
            loadTask = Task {
                await app.refresh(silent: true)
                if Task.isCancelled { return }
                document = nil
                await load()
            }
        } else if document == nil {
            open()
        } else {
            renderCurrent()
        }
    }

    // MARK: Viewport and theme

    /// The page area in points, the screen's scale, and the side insets that narrow it.
    func setViewport(_ size: CGSize, scale: CGFloat, insetLeft: CGFloat, insetRight: CGFloat) {
        guard size.width > 0, size.height > 0, scale > 0 else { return }
        if size == viewport, scale == displayScale, insets.left == insetLeft, insets.right == insetRight { return }
        viewport = size
        displayScale = scale
        insets = (insetLeft, insetRight)
        renderCurrent()
    }

    /// The app theme changed: a book's pages are drawn again in it.
    func followTheme(_ next: ReaderTheme) {
        theme = next
        let updated = PageLook.of(theme: next, isBook: isBook)
        guard updated != look else { return }
        look = updated
        renderCurrent()
    }

    private func layout(for state: PageReaderState) -> PageLayoutResult {
        PageLayoutPolicy.calculate(PageLayoutInput(mode: state.mode, width: max(viewport.width, 1), height: max(viewport.height, 1),
                                                   insetLeft: insets.left, insetRight: insets.right, pageAspect: pageAspect, pages: pages))
    }

    // MARK: Turning

    func move(_ delta: Int) { navigate(delta >= 0 ? .next : .previous) }
    func physicalLeft() { navigate(.physicalLeft) }
    func physicalRight() { navigate(.physicalRight) }

    private func navigate(_ action: PageReaderAction) {
        // A key or a tap while a held turn settles: the held turn's page stands.
        if dragOrigin != nil { endDragTurn(commit: true) }
        turn(to: action)
    }

    /// Moves to the page an action leads to and starts drawing it. False when there is none.
    @discardableResult
    private func turn(to action: PageReaderAction) -> Bool {
        guard let current = readerState, zoom.scale <= 1 else { return false }
        let updated = PageReaderReducer.reduce(current, action, twoPages: layout(for: current).showsTwoPages)
        guard updated != current else { return false }
        lastTurn = updated.pageIndex >= current.pageIndex ? 1 : -1
        readerState = updated
        lookup = nil
        selection = nil
        // Turning the page puts the bar away: the page is what you came for.
        setChrome(false)
        pendingProgressSave = true
        publishRequestedPage()
        renderCurrent()
        return true
    }

    /// Starts a turn that follows the finger: the reader moves to the page beyond the curl at once,
    /// so it is drawn and waiting underneath, but the place is not saved until the turn lands.
    /// `physicalRight` is a drag toward the left, lifting the right edge.
    func beginDragTurn(physicalRight: Bool) -> Bool {
        guard let current = readerState, dragOrigin == nil, current.mode != .scroll, zoom.scale <= 1 else { return false }
        guard turn(to: physicalRight ? .physicalRight : .physicalLeft) else { return false }
        dragOrigin = current
        return true
    }

    /// The finger let go of a held turn: it lands when `commit`, else the reader goes back.
    func endDragTurn(commit: Bool) {
        guard let origin = dragOrigin else { return }
        dragOrigin = nil
        if commit {
            // The page was drawn while the finger held it: save the place now.
            if let settled = settledState, settled == readerState, pendingProgressSave { scheduleProgressSave(settled) }
            return
        }
        lastTurn = origin.pageIndex >= (readerState?.pageIndex ?? origin.pageIndex) ? 1 : -1
        readerState = origin
        // The page it came from is still in the cache, one turn back.
        publishRequestedPage()
        renderCurrent()
    }

    /// Jumps to a page from the slider, the contents list or a search result, in any layout.
    func goToPage(_ pageIndex: Int) {
        guard let current = readerState else { return }
        let updated = PageReaderReducer.reduce(current, .selectPage(pageIndex))
        guard updated.pageIndex != current.pageIndex || updated.withinPageFraction != current.withinPageFraction else { return }
        readerState = updated
        zoom = PageZoom()
        lookup = nil
        selection = nil
        pendingProgressSave = true
        publishRequestedPage()
        renderCurrent()
    }

    /// The scroll list reports the page that fills most of the screen.
    func selectScrollPage(_ pageIndex: Int, fraction: Double) {
        guard let current = readerState, current.mode == .scroll, zoom.scale <= 1 else { return }
        let updated = PageReaderReducer.reduce(current, .selectPage(pageIndex, fraction: fraction))
        guard updated.pageIndex != current.pageIndex || updated.withinPageFraction != current.withinPageFraction else { return }
        readerState = updated
        pendingProgressSave = true
        publishRequestedPage()
        renderCurrent()
    }

    // MARK: Layout settings

    func setMode(_ mode: PageReaderMode) {
        guard let current = readerState, current.mode != mode else { return }
        readerState = PageReaderReducer.reduce(current, .setMode(mode))
        zoom = PageZoom()
        settings.setDefaultMode(book: isBook, mode)
        pendingProgressSave = true
        publishRequestedPage()
        renderCurrent()
    }

    func setDirection(_ direction: PageDirection) {
        guard let current = readerState, current.directionOverride != direction else { return }
        readerState = PageReaderReducer.reduce(current, .setDirectionOverride(direction))
        pendingProgressSave = true
        publishRequestedPage()
        renderCurrent()
    }

    func setPages(_ value: PageSpread) {
        guard pages != value else { return }
        pages = value
        settings.setPages(book: isBook, value)
        zoom = PageZoom()
        publishRequestedPage()
        renderCurrent()
    }

    func setTurnAnimation(_ enabled: Bool) {
        turnAnimation = enabled
        settings.setTurnAnimation(enabled)
    }

    func setPageNumber(_ shown: Bool) {
        pageNumber = shown
        settings.setPageNumber(shown)
    }

    func setShowTextBoxes(_ show: Bool) {
        guard showTextBoxes != show else { return }
        showTextBoxes = show
        settings.setShowTextBoxes(show)
    }

    // MARK: The bar

    private func setChrome(_ visible: Bool) {
        chromeVisible = visible
        if !visible {
            panel = nil
            focusedPlace = nil
        }
    }

    func toggleChrome() { setChrome(!chromeVisible) }

    /// Puts the bar away. False when it was not showing.
    @discardableResult
    func hideChrome() -> Bool {
        guard chromeVisible else { return false }
        setChrome(false)
        return true
    }

    /// A controller or keyboard arrived, or pressed a direction: the bar shows with Shelf marked.
    func requestChromeFocus() {
        chromeVisible = true
        if focusedPlace == nil { focusedPlace = 0 }
    }

    func moveFocus(_ delta: Int, available: [Int]) {
        guard !available.isEmpty else { return }
        let index = available.firstIndex(of: focusedPlace ?? 0) ?? 0
        focusedPlace = available[min(max(index + delta, 0), available.count - 1)]
    }

    func clearFocus() { focusedPlace = nil }

    // MARK: Zoom

    func setZoom(_ scale: CGFloat) {
        let updated = PageInteraction.setScale(zoom, scale)
        guard updated != zoom else { return }
        zoom = updated
        persistTransient()
        publishTransient()
        detailTask?.cancel()
        // The page is drawn again at its new size once the pinch rests.
        detailTask = Task {
            try? await Task.sleep(for: .milliseconds(120))
            if !Task.isCancelled { renderCurrent() }
        }
    }

    func doubleTapZoom() {
        zoom = PageInteraction.doubleTap(zoom)
        persistTransient()
        publishTransient()
        renderCurrent()
    }

    func pan(dx: CGFloat, dy: CGFloat) {
        guard viewport.width > 0, viewport.height > 0 else { return }
        let updated = PageInteraction.pan(zoom, dxFraction: dx / viewport.width, dyFraction: dy / viewport.height)
        guard updated != zoom else { return }
        zoom = updated
        persistTransient()
        publishTransient()
    }

    @discardableResult
    func resetZoom() -> Bool {
        guard zoom != PageZoom() else { return false }
        zoom = PageZoom()
        persistTransient()
        publishTransient()
        renderCurrent()
        return true
    }

    // MARK: Search and selection (a PDF with text)

    private func pdfTextLayer() async -> PageTextLayer? {
        if let pdfText { return pdfText }
        guard let sha = document?.revision.sha256 else { return nil }
        let layer = await documents.textLayer(itemID: itemID, sha: sha, client: app.client)
        if document?.revision.sha256 == sha { pdfText = layer }
        return layer
    }

    func openSearch() {
        selection = nil
        panel = nil
        search.active = true
    }

    func closeSearch() {
        searchTask?.cancel()
        search = SearchState()
    }

    /// Searches the whole document. The first result is not opened until chosen.
    func runSearch(_ query: String) {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf16.count >= 2 else {
            search = SearchState(active: true, query: query)
            return
        }
        search = SearchState(active: true, query: query, searching: true)
        searchTask = Task {
            guard let layer = await pdfTextLayer() else {
                if !Task.isCancelled {
                    search = SearchState(active: true, query: query, message: "Search needs the server the first time. Try again when it is reachable.")
                }
                return
            }
            let hits = await Task.detached { layer.search(trimmed) }.value
            if Task.isCancelled { return }
            search = SearchState(active: true, query: query, hits: hits, message: hits.isEmpty ? "No matches" : nil)
        }
    }

    func openSearchHit(_ index: Int) {
        guard search.hits.indices.contains(index) else { return }
        search.current = index
        goToPage(search.hits[index].page)
    }

    func stepSearchHit(_ delta: Int) {
        guard !search.hits.isEmpty else { return }
        let count = search.hits.count
        openSearchHit(search.current < 0 ? 0 : ((search.current + delta) % count + count) % count)
    }

    /// Picks the paragraph under a long press, given as fractions of a page.
    func selectText(pageIndex: Int, at fraction: CGPoint) {
        guard hasText else { return }
        selectionTask?.cancel()
        selectionTask = Task {
            guard let page = await pdfTextLayer()?.page(pageIndex), !Task.isCancelled, let block = page.block(at: fraction) else { return }
            let text = page.blockText(block)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                selection = TextSelection(pageIndex: pageIndex, text: text, rects: page.blockRects(block))
            }
        }
    }

    func clearSelection() { selection = nil }

    func reflow(from page: Int? = nil) {
        guard let target = page ?? currentPageIndex, let onReflow else { return }
        flushProgress()
        clearTransient()
        onReflow(target)
    }

    // MARK: Manga text lookup

    /// Opens the lookup card on a text box, or moves it there. The place does not change.
    func openLookup(pageIndex: Int, boxIndex: Int) {
        guard let page = textLayer?.page(pageIndex), page.boxes.indices.contains(boxIndex) else { return }
        let next = Lookup(pageIndex: pageIndex, boxIndex: boxIndex)
        if next != lookup { lookupAnchor = nil }
        lookup = next
    }

    func closeLookup() {
        lookup = nil
        lookupAnchor = nil
    }

    /// Steps to the previous or next box on the same page in manga reading order.
    func stepLookup(_ delta: Int) {
        guard let current = lookup, let target = textLayer?.page(current.pageIndex)?.step(from: current.boxIndex, by: delta) else { return }
        lookupAnchor = nil
        lookup = Lookup(pageIndex: current.pageIndex, boxIndex: target)
    }

    // MARK: Page notes

    /// Hands the picture of the page being read to the pen note. One note per page of a file
    /// revision, however large the page was drawn.
    func annotatePage() {
        panel = nil
        guard let document, let state = settledState ?? readerState, let shown = screen else { return }
        let region = shown.layout.regions.first ?? CGRect(origin: .zero, size: viewport)
        let width = max(Int(region.width * displayScale), 1), height = max(Int(region.height * displayScale), 1)
        let title = title, bookID = itemID
        Task {
            do {
                // The note keeps the page as drawn, without the theme's tint.
                let bitmap = try await document.render(page: state.pageIndex, targetWidth: width, targetHeight: height, look: .plain)
                let id = PageNoteStore.fixedNoteID(documentSha256: document.revision.sha256, pageIndex: state.pageIndex)
                let note = PageNoteStore.FixedNote(bookID: bookID, title: title, documentSha256: document.revision.sha256, page: state.pageIndex,
                                                   pageCount: state.pageCount, width: bitmap.width, height: bitmap.height)
                try await Task.detached {
                    try PageNoteStore.prepareFixedNote(id: id, note: note) {
                        guard let data = UIImage(cgImage: bitmap.image).pngData() else { throw PageDocumentError.corrupt("The page could not be saved as a picture") }
                        return data
                    }
                }.value
                flushProgress()
                openNoteID = id
            } catch {
                show("Could not prepare page notes: \(Self.message(error))")
            }
        }
    }

    func show(_ text: String) { banner = Banner(text: text) }
    func dismiss(_ shown: Banner) { if banner == shown { banner = nil } }

    // MARK: Back, keys and leaving

    /// One step back: an open panel, a selection, search, zoom, the bar, then the reader itself.
    func back() {
        touched()
        if contentsVisible { contentsVisible = false; return }
        if panel != nil { panel = nil; return }
        if lookup != nil { closeLookup(); return }
        if selection != nil { selection = nil; return }
        if search.active { closeSearch(); return }
        if resetZoom() { return }
        if screen != nil, hideChrome() { return }
        close(toShelf: false)
    }

    func close(toShelf: Bool) {
        guard !closed else { return }
        flushProgress()
        clearTransient()
        destroy()
        onClose(toShelf)
    }

    func touched() { tracker?.touch() }

    /// The reader is on screen: the screen stays awake and reading time counts.
    func start() {
        guard !closed else { return }
        tracker?.start()
        UIApplication.shared.isIdleTimerDisabled = true
    }

    /// The reader left the screen: the place is saved at once.
    func stop() {
        tracker?.stop()
        flushProgress()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// A pen note opened over the reader, or closed. The note screen does not keep the screen awake.
    func noteCovers(_ covered: Bool) {
        guard !closed else { return }
        UIApplication.shared.isIdleTimerDisabled = !covered
    }

    func destroy() {
        guard !closed else { return }
        closed = true
        cancelWork()
        saveTask?.cancel()
        if pendingProgressSave { flushProgress() }
        tracker?.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        if let memoryObserver { NotificationCenter.default.removeObserver(memoryObserver) }
        let renderer = renderer
        Task { await renderer.clear() }
    }

    // MARK: Progress

    private func save(_ state: PageReaderState) {
        let checkpoint = state.checkpoint(updatedAt: Int64(Date().timeIntervalSince1970 * 1000))
        // Android's locator, field for field. The server rejects anything else.
        app.progress.saveInBackground(itemID: checkpoint.itemID, kind: progressKind, content: checkpoint.fileSha256.lowercased(),
                                      locator: Self.locator(for: checkpoint))
        progressStore.put(checkpoint)
    }

    static func locator(for checkpoint: PageCheckpoint) -> SyncLocator {
        SyncLocator(page: checkpoint.pageIndex, fraction: checkpoint.withinPageFraction, mode: checkpoint.mode.rawValue,
                    direction: checkpoint.directionOverride?.rawValue ?? "")
    }

    /// The place is saved a second after its page is drawn. A newer one replaces a waiting one.
    private func scheduleProgressSave(_ state: PageReaderState) {
        pendingProgressSave = false
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { save(state) }
        }
    }

    func flushProgress() {
        // Mid-way through a held turn the place is still the page the turn started from.
        guard let state = dragOrigin ?? settledState else { return }
        saveTask?.cancel()
        save(state)
        pendingProgressSave = false
        persistTransient()
    }

    // MARK: Drawing

    private func renderCurrent() {
        guard document != nil, readerState != nil, viewport.width > 0, viewport.height > 0 else { return }
        renderRequestID += 1
        if renderTask != nil { return }
        startRender(renderRequestID)
    }

    /// The pages on screen at a state, each with the region it is drawn in.
    private func pagesFor(_ state: PageReaderState, _ layout: PageLayoutResult) -> [(index: Int, region: Int)] {
        if state.mode == .scroll {
            return [state.pageIndex, state.pageIndex - 1, state.pageIndex + 1].filter { $0 >= 0 && $0 < state.pageCount }.map { ($0, 0) }
        }
        if layout.showsTwoPages {
            let spread = PageReaderReducer.spreadPages(state)
            return [spread.left.map { ($0, 0) }, spread.right.map { ($0, 1) }].compactMap { $0 }
        }
        return [(state.pageIndex, 0)]
    }

    private func renderPage(_ source: any PageDocument, _ layout: PageLayoutResult, index: Int, region regionIndex: Int, scale: CGFloat, look: PageLook) async throws -> RenderedPage {
        try Task.checkCancellation()
        let region = layout.regions.indices.contains(regionIndex) ? layout.regions[regionIndex] : layout.regions[0]
        let bitmap = try await source.render(page: index, targetWidth: max(Int((region.width * displayScale * scale).rounded()), 1),
                                             targetHeight: max(Int((region.height * displayScale * scale).rounded()), 1), look: look)
        return RenderedPage(pageIndex: index, bitmap: bitmap, regionIndex: regionIndex, renderScale: scale)
    }

    /// Runs one render at a time and conflates repeated requests to the newest locator.
    private func startRender(_ requestID: Int) {
        guard let source = document, let state = readerState, viewport.width > 0, viewport.height > 0 else { return }
        let layout = layout(for: state)
        let wanted = pagesFor(state, layout)
        let scale = zoom.scale
        let look = look
        activeRenderRequestID = requestID
        renderTask = Task {
            defer {
                if activeRenderRequestID == requestID {
                    renderTask = nil
                    if requestID != renderRequestID { startRender(renderRequestID) }
                }
            }
            let stale: @MainActor () -> Bool = { [weak self] in self?.document !== source || self?.readerState != state }
            do {
                if state.mode == .scroll {
                    // Scroll is a continuous flow. Pages near the new locator that are already on
                    // screen stay while the missing ones are drawn, so the list never flashes or reflows.
                    let reusable = screen.flatMap { $0.reader.itemID == state.itemID && $0.reader.fileSha256 == state.fileSha256 && $0.layout.sameGeometry(layout) && screenLook == look ? $0.pages : nil } ?? []
                    let retained = reusable.filter { $0.renderScale == scale && abs($0.pageIndex - state.pageIndex) <= Self.scrollRetainDistance }
                    let kept = Set(retained.map(\.pageIndex))
                    var fresh: [RenderedPage] = []
                    if !kept.contains(state.pageIndex) { fresh.append(try await renderPage(source, layout, index: state.pageIndex, region: 0, scale: scale, look: look)) }
                    if stale() { return }
                    published(state, retained + fresh, layout, look)
                    for (index, region) in wanted.dropFirst() where !kept.contains(index) {
                        do {
                            let page = try await renderPage(source, layout, index: index, region: region, scale: scale, look: look)
                            if stale() { return }
                            guard var current = screen else { return }
                            current.pages.append(page)
                            screen = current
                        } catch PageDocumentError.revisionChanged {
                            throw PageDocumentError.revisionChanged
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            // A neighbour that cannot be drawn says so when the reader reaches it.
                        }
                    }
                } else {
                    var drawn: [RenderedPage] = []
                    for (index, region) in wanted { drawn.append(try await renderPage(source, layout, index: index, region: region, scale: scale, look: look)) }
                    if stale() { return }
                    // A comic that cannot tell its page shape learns it from the first page drawn.
                    // When that changes the layout, the pages are drawn again before any shows.
                    if pageAspect == nil, let learned = Self.learnedPageAspect(drawn) {
                        pageAspect = learned
                        if !self.layout(for: state).sameGeometry(layout) {
                            renderRequestID += 1
                            return
                        }
                    }
                    published(state, drawn, layout, look)
                    prefetchTurns(source, state, layout, look)
                }
            } catch is CancellationError {
            } catch {
                if stale() { return }
                if case PageDocumentError.revisionChanged = error {
                    document = nil
                    catalogRefreshRequired = true
                }
                phase = .error(ErrorPanel(message: Self.message(error), retryable: true, failedPageIndex: state.pageIndex, pageCount: state.pageCount))
            }
        }
    }

    @ObservationIgnored private var screenLook = PageLook.plain

    private func published(_ state: PageReaderState, _ pages: [RenderedPage], _ layout: PageLayoutResult, _ look: PageLook) {
        settledState = state
        if pendingProgressSave && dragOrigin == nil { scheduleProgressSave(state) }
        screenLook = look
        screen = Screen(reader: state, pages: pages, zoom: zoom, layout: layout)
        phase = .page
        persistTransient()
    }

    /// Draws the pages one and two turns ahead and one turn back into the cache, so a turn shows
    /// its page at once. The side the reader is travelling toward goes first.
    private func prefetchTurns(_ source: any PageDocument, _ state: PageReaderState, _ layout: PageLayoutResult, _ look: PageLook) {
        guard zoom.scale == 1 else { return }
        prefetchTask = Task {
            // It waits until the turn onto this page has finished playing, so the curl stays smooth.
            try? await Task.sleep(for: .seconds(PageCurlRules.prefetchDelaySeconds))
            let ahead: PageReaderAction = lastTurn >= 0 ? .next : .previous
            let behind: PageReaderAction = lastTurn >= 0 ? .previous : .next
            func step(_ from: PageReaderState, _ action: PageReaderAction) -> PageReaderState {
                PageReaderReducer.reduce(from, action, twoPages: layout.showsTwoPages)
            }
            let first = step(state, ahead)
            var targets: [PageReaderState] = []
            for target in [first, step(first, ahead), step(state, behind)] where target != state && !targets.contains(target) { targets.append(target) }
            for target in targets {
                for (index, region) in pagesFor(target, layout) {
                    if Task.isCancelled || document !== source || readerState != state || zoom.scale != 1 { return }
                    _ = try? await renderPage(source, layout, index: index, region: region, scale: 1, look: look)
                }
            }
        }
    }

    /// A portrait page's shape from its drawn image. A landscape image is often a double page.
    private static func learnedPageAspect(_ rendered: [RenderedPage]) -> CGFloat? {
        for page in rendered where page.bitmap.width > 0 && page.bitmap.height > 0 {
            let aspect = CGFloat(page.bitmap.width) / CGFloat(page.bitmap.height)
            if aspect <= 1 { return aspect }
        }
        return nil
    }

    /// Publishes the requested locator at once, keeping the last pages drawn.
    private func publishRequestedPage() {
        guard var current = screen else { return }
        current.reader = readerState ?? current.reader
        current.zoom = zoom
        current.isRendering = true
        screen = current
    }

    private func publishTransient() {
        guard var current = screen else { return }
        current.reader = readerState ?? current.reader
        current.zoom = zoom
        screen = current
    }

    // MARK: What survives the app being ended

    private func persistTransient() {
        guard let state = settledState, !closed else { return }
        transient.write(PageTransientStore.Saved(page: state.pageIndex, fraction: state.withinPageFraction, scale: Double(zoom.scale),
                                                 panX: Double(zoom.panX), panY: Double(zoom.panY)),
                        itemID: state.itemID, sha256: state.fileSha256)
    }

    /// A reader closed on purpose opens next time at its saved place, not at a remembered zoom.
    private func clearTransient() { transient.clear() }

    private static let scrollRetainDistance = 2

    private static func message(_ error: any Error) -> String {
        let text = error.localizedDescription
        return text.isEmpty ? "This could not be opened." : text
    }
}

/// The page and zoom of the open reader, kept so that a reader the system ended comes back as it was
/// (Android's `SavedStateHandle` keys). They are good for that one return only: `take` hands them
/// out when the shell is restoring the reader, and always removes them.
nonisolated struct PageTransientStore {
    struct Saved: Equatable {
        var page: Int?
        var fraction: Double?
        var scale = 1.0
        var panX = 0.0
        var panY = 0.0
    }

    static let itemID = "reader.itemId", sha = "reader.sha256", page = "reader.page", fraction = "reader.fraction"
    static let scale = "reader.scale", panX = "reader.panX", panY = "reader.panY"
    let defaults: UserDefaults

    init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    func write(_ saved: Saved, itemID: String, sha256: String) {
        defaults.set(itemID, forKey: Self.itemID)
        defaults.set(sha256, forKey: Self.sha)
        defaults.set(saved.page, forKey: Self.page)
        defaults.set(saved.fraction, forKey: Self.fraction)
        defaults.set(saved.scale, forKey: Self.scale)
        defaults.set(saved.panX, forKey: Self.panX)
        defaults.set(saved.panY, forKey: Self.panY)
    }

    func clear() {
        for key in [Self.itemID, Self.sha, Self.page, Self.fraction, Self.scale, Self.panX, Self.panY] { defaults.removeObject(forKey: key) }
    }

    /// What was kept for this exact file, when the reader is being restored. Nil on any other open.
    /// Either way nothing is left behind.
    func take(itemID: String, sha256: String, restoring: Bool) -> Saved? {
        defer { clear() }
        guard restoring, defaults.string(forKey: Self.itemID) == itemID, defaults.string(forKey: Self.sha)?.lowercased() == sha256.lowercased() else { return nil }
        return Saved(page: defaults.object(forKey: Self.page) as? Int, fraction: defaults.object(forKey: Self.fraction) as? Double,
                     scale: defaults.double(forKey: Self.scale), panX: defaults.double(forKey: Self.panX), panY: defaults.double(forKey: Self.panY))
    }
}

/// This device's saved places, one per file revision of an item (Android's `reader_progress` table).
/// It gives the page to open a new revision at, and the place while sync is off.
nonisolated struct PageProgressStore {
    static let key = "reader_progress"
    let defaults: UserDefaults

    init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func rows(_ itemID: String) -> [[String: Any]] {
        (defaults.dictionary(forKey: Self.key)?[itemID] as? [[String: Any]]) ?? []
    }

    private static func checkpoint(_ itemID: String, _ row: [String: Any]) -> PageCheckpoint? {
        guard let sha = row["sha"] as? String, let page = row["page"] as? Int, let mode = PageReaderMode.parse(row["mode"] as? String) else { return nil }
        return PageCheckpoint(itemID: itemID, fileSha256: sha, manifestVersion: row["manifest"] as? Int ?? 1, pageIndex: page,
                              withinPageFraction: row["fraction"] as? Double ?? 0, mode: mode,
                              directionOverride: (row["direction"] as? String).flatMap(PageDirection.init(rawValue:)),
                              updatedAt: (row["updatedAt"] as? NSNumber)?.int64Value ?? 0)
    }

    func progress(itemID: String, sha256: String) -> PageCheckpoint? {
        rows(itemID).first { ($0["sha"] as? String)?.lowercased() == sha256.lowercased() }.flatMap { Self.checkpoint(itemID, $0) }
    }

    /// The newest place of any revision of the item.
    func latest(itemID: String) -> PageCheckpoint? {
        rows(itemID).compactMap { Self.checkpoint(itemID, $0) }.max { ($0.updatedAt, $1.fileSha256) < ($1.updatedAt, $0.fileSha256) }
    }

    func put(_ checkpoint: PageCheckpoint) {
        var all = defaults.dictionary(forKey: Self.key) ?? [:]
        var rows = (all[checkpoint.itemID] as? [[String: Any]] ?? []).filter { ($0["sha"] as? String)?.lowercased() != checkpoint.fileSha256.lowercased() }
        var row: [String: Any] = ["sha": checkpoint.fileSha256, "manifest": checkpoint.manifestVersion, "page": checkpoint.pageIndex,
                                  "fraction": checkpoint.withinPageFraction, "mode": checkpoint.mode.rawValue, "updatedAt": NSNumber(value: checkpoint.updatedAt)]
        if let direction = checkpoint.directionOverride { row["direction"] = direction.rawValue }
        rows.append(row)
        // A handful of revisions is plenty: the oldest go.
        all[checkpoint.itemID] = Array(rows.suffix(4))
        defaults.set(all, forKey: Self.key)
    }
}
