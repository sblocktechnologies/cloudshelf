import GameController
import SwiftUI
import UIKit

/// The page reader for a comic or a PDF: fixed pages drawn as images. A book PDF with text can switch
/// to the text reader and back (Android's `ReaderLauncher` and the two activities it starts). Both
/// views keep one place, counted in PDF pages.
struct PageReaderHost: View {
    let item: MediaItem

    @Environment(AppModel.self) private var app
    @State private var showsText: Bool
    /// The page the other view was on at the last switch. Nil opens at the saved place.
    @State private var handoff: Int?
    @State private var textPage: Int?
    @State private var edition: (url: URL, map: PDFPageMap)?
    @State private var message: String?
    @State private var visit = 0
    /// Why the text view could not be prepared. It stays on screen with Retry.
    @State private var editionError: String?
    @State private var preparing = PageReaderPreparing.Lines(message: "Preparing the text view", detail: "Rebuilding this PDF's text for reading…")
    @State private var attempt = 0

    init(item: MediaItem) {
        self.item = item
        // A PDF opens as its pages unless this device last read it as text. Comics stay pictures.
        let remembered = UserDefaults.standard.string(forKey: PageLayoutSettings.pdfViewKey(item.id)) == "TEXT"
        _showsText = State(initialValue: remembered && item.type == .book && item.primaryFile?.isPDF == true)
    }

    private var sha: String { item.primaryFile?.sha256.lowercased() ?? "" }

    var body: some View {
        Group {
            if showsText {
                if let edition {
                    BookReaderScreen(item: item, pdf: BookReaderModel.PDFTextSource(url: edition.url, sha: sha, binding: PDFTextBinding(
                        map: edition.map, startPage: handoff, pageChanged: { textPage = $0 },
                        readingLayout: Binding(get: { .text }, set: { if $0 == .pages { showPages(at: textPage) } }))))
                } else {
                    PageReaderPreparing(title: item.title, lines: preparing, error: editionError) {
                        editionError = nil
                        attempt += 1
                    }
                    .task(id: attempt) { await prepareEdition() }
                }
            } else {
                PageReaderScreen(item: item, startPage: handoff, notice: message, onReflow: item.type == .book ? { page in
                    remember("TEXT")
                    handoff = page
                    textPage = page
                    showsText = true
                } : nil)
            }
        }
        .id(visit)
        // A reader the shell brought back and that never showed its pages has nothing to restore later.
        .onDisappear { _ = PageReaderScreen.takeRestoration(item.id) }
    }

    private func remember(_ view: String) {
        _ = PageReaderScreen.takeRestoration(item.id)
        UserDefaults.standard.set(view, forKey: PageLayoutSettings.pdfViewKey(item.id))
        message = nil
        visit += 1
    }

    private func showPages(at page: Int?) {
        remember("PAGES")
        handoff = page
        showsText = false
    }

    /// Opens the text view as Android's `BookReaderActivity` does for a PDF. The server decides
    /// whether a PDF reads well reflowed: its summary is asked first, for at most three seconds, and
    /// the saved one stands in. If it now says no, the cached edition goes and the pages open. The
    /// edition is fetched once; after that the text view opens offline. A failure stays on screen
    /// with Retry and leaves the text view as the remembered one.
    private func prepareEdition() async {
        let itemID = item.id, sha = sha, client = app.client
        let summary = await Self.summary(itemID: itemID, sha: sha, client: client)
        if Task.isCancelled { return }
        if PDFEditionRules.returnsToPages(summary) {
            PDFTextEdition.remove(sha: sha)
            return showPages(at: handoff)
        }
        preparing = PDFEditionRules.loadingLines(cached: PDFTextEdition.cached(sha: sha) != nil)
        do {
            let url: URL
            if let cached = PDFTextEdition.cached(sha: sha) {
                url = cached
            } else if let client {
                url = try await PDFTextEdition.file(itemID: itemID, sha: sha, client: client) { bytes in
                    Task { @MainActor in preparing.detail = "\(BookFiles.byteText(bytes)) downloaded" }
                }
            } else {
                throw APIError.notConfigured
            }
            let map = try? await Task.detached { () -> PDFPageMap? in
                let book = try EpubBook(url: url)
                return PDFPageMap(data: try book.archive.read(PDFPageMap.path), expectedChapters: book.spine.count)
            }.value
            if Task.isCancelled { return }
            guard let map else {
                // An edition without a usable page map cannot keep its place in PDF pages. Android
                // reads it as a plain EPUB, which would sync a chapter under the PDF's hash; here the
                // pages open instead.
                showPages(at: handoff)
                message = "The book is missing its page map."
                return
            }
            edition = (url, map)
        } catch is CancellationError {
        } catch {
            if Task.isCancelled { return }
            let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            editionError = text.isEmpty ? "Could not open this book" : text
        }
    }

    /// The server's summary within three seconds, else the one saved on this device, else nil.
    private static func summary(itemID: String, sha: String, client: APIClient?) async -> PageDocumentSummary? {
        let documents = PageDocumentStore()
        var fresh: PageDocumentSummary?
        if let client {
            fresh = await withTaskGroup(of: PageDocumentSummary?.self) { group in
                group.addTask { try? await documents.refreshSummary(itemID: itemID, sha: sha, client: client) }
                group.addTask {
                    try? await Task.sleep(for: PDFEditionRules.summaryWait)
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
        }
        if let fresh { return fresh }
        return await Task.detached { documents.cachedSummary(sha: sha) }.value
    }
}

/// The rules for opening a PDF's text view, apart from the screen.
nonisolated enum PDFEditionRules {
    static let summaryWait = Duration.seconds(3)

    /// The server knows this PDF and says it has no text edition. With no summary at all the text
    /// view is still tried, since a cached edition opens offline.
    static func returnsToPages(_ summary: PageDocumentSummary?) -> Bool {
        summary.map { !$0.hasTextEdition } ?? false
    }

    static func loadingLines(cached: Bool) -> PageReaderPreparing.Lines {
        cached ? .init(message: "Returning to your book", detail: "Preparing your saved copy…")
            : .init(message: "Preparing the text view", detail: "Rebuilding this PDF's text for reading…")
    }
}

/// The text view of a PDF while its edition is fetched: the book reader's loading screen, with its
/// lines, or its error with Retry.
struct PageReaderPreparing: View {
    nonisolated struct Lines: Equatable, Sendable {
        var message: String
        var detail: String
    }

    let title: String
    let lines: Lines
    var error: String? = nil
    var onRetry: () -> Void = {}
    @Environment(AppModel.self) private var app
    @Environment(\.shellRouter) private var router

    var body: some View {
        let theme = AppThemeStore.shared.theme
        let colors = AppColors(theme)
        ZStack(alignment: .bottom) {
            theme.page.ignoresSafeArea()
            if let error {
                VStack(alignment: .leading, spacing: 12) {
                    Text(error).shelfText(.bodyLarge).foregroundStyle(colors.onBackground)
                        .accessibilityIdentifier("reader-error-message")
                    Button("Retry", action: onRetry)
                        .shelfText(.labelLarge).foregroundStyle(colors.onPrimary)
                        .padding(.horizontal, 24).frame(height: 40).background(colors.primary, in: Capsule())
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("reader-retry")
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                VStack(spacing: 0) {
                    RoundedRectangle(cornerRadius: ShelfShape.extraLarge).fill(colors.secondaryContainer).frame(width: 88, height: 88)
                        .overlay { Image(systemName: "book.fill").font(.system(size: 36)).foregroundStyle(colors.onSecondaryContainer) }
                    Text(lines.message).shelfText(.headlineSmall).multilineTextAlignment(.center).padding(.top, 28)
                        .accessibilityIdentifier("reader-loading")
                    Text(title).shelfText(.titleMedium).foregroundStyle(colors.onSurfaceVariant).lineLimit(2)
                        .multilineTextAlignment(.center).padding(.top, 8)
                    ProgressView().controlSize(.large).padding(.top, 22).padding(.bottom, 12)
                    Text(lines.detail).shelfText(.bodyMedium).foregroundStyle(colors.onSurfaceVariant).multilineTextAlignment(.center)
                        .accessibilityIdentifier("reader-loading-detail")
                }
                .padding(.horizontal, 32).padding(.vertical, 72)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            ShelfBar(onShelf: { if let router { router.returnToShelf(app: app) } else { app.presentedReaderID = nil } })
        }
        .foregroundStyle(colors.onSurface)
        .environment(\.appColors, colors)
        .preferredColorScheme(theme.isDark ? .dark : .light)
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// The page reader's screen (`NativeComicReaderScreen`). It looks and behaves like the text reader:
/// the page alone, edge to edge, with its number, and the bar on a tap in the middle. The surround,
/// the bar and the panels wear the app theme. A book's pages are tinted to it; a comic's art never is.
struct PageReaderScreen: View {
    let item: MediaItem
    var startPage: Int? = nil
    /// Said once when the screen opens: why the text view could not be shown.
    var notice: String? = nil
    var onReflow: ((Int) -> Void)? = nil

    @Environment(AppModel.self) private var app
    @Environment(\.shellRouter) private var router
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: PageReaderModel?

    var body: some View {
        let theme = AppThemeStore.shared.theme
        let colors = AppColors(theme)
        ZStack {
            (model?.surround.map { Color(UIColor(rgb: $0)) } ?? colors.background).ignoresSafeArea()
            if let model { PageReaderContent(model: model) }
        }
        .environment(\.appColors, colors)
        .environment(\.readerChromeTheme, theme)
        .preferredColorScheme(theme.isDark ? .dark : .light)
        .toolbar(.hidden, for: .navigationBar)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            guard model == nil else { return model?.start() ?? () }
            let created = PageReaderModel(app: app, itemID: item.id, startPage: startPage, restoring: Self.takeRestoration(item.id), theme: theme)
            created.onClose = { toShelf in
                if toShelf, let router { router.returnToShelf(app: app) } else { app.presentedReaderID = nil }
            }
            created.onReflow = onReflow
            model = created
            created.start()
            created.open()
            if let notice { created.show(notice) }
        }
        .onDisappear {
            model?.stop()
            model?.destroy()
        }
        .onChange(of: theme) { model?.followTheme(theme) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model?.start() } else { model?.stop() }
        }
    }
}

extension PageReaderScreen {
    /// True, once, when the shell reopened this item after the system ended the app. Any other open
    /// (a tap on the shelf, a switch between pages and text) gets false.
    static func takeRestoration(_ itemID: String) -> Bool {
        guard SceneRestoration.shared.restoredItemID == itemID else { return false }
        SceneRestoration.shared.restoredItemID = nil
        return true
    }
}

extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}

private struct PageReaderContent: View {
    @Bindable var model: PageReaderModel
    @Environment(\.appColors) private var colors
    @Environment(\.displayScale) private var displayScale
    @State private var sliderTarget: Int?
    @State private var cardSize = CGSize.zero
    @State private var areaSize = CGSize.zero

    private var surround: UIColor { model.surround.map { UIColor(rgb: $0) } ?? UIColor(colors.background) }

    var body: some View {
        GeometryReader { root in
            ZStack {
                pageArea(insets: root.safeAreaInsets)
                    .ignoresSafeArea(edges: [.bottom, .horizontal])
                if model.screen != nil {
                    lookupCard
                    if model.search.active { search }
                    if let picked = model.selection { selectionCard(picked) }
                    pageNumber
                }
                if model.barShown { bar }
                if model.contentsVisible, let summary = model.summary, let screen = model.screen {
                    PageContentsDialog(outline: summary.outline, currentPage: screen.pageIndex, onDismiss: { model.contentsVisible = false }) { page in
                        model.contentsVisible = false
                        model.goToPage(page)
                    }
                }
                if let banner = model.banner { bannerView(banner) }
                PageKeys(model: model)
            }
        }
        .foregroundStyle(colors.onBackground)
        // Any controller or keyboard that arrives shows the bar, as any input device does on Android.
        .onReceive(NotificationCenter.default.publisher(for: .GCControllerDidConnect)) { _ in model.requestChromeFocus() }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidConnect)) { _ in model.requestChromeFocus() }
        .onInputCommand { handle($0) }
        .onChange(of: model.openNoteID) { _, note in model.noteCovers(note != nil) }
        .fullScreenCover(item: Binding(get: { model.openNoteID.map(NoteID.init) }, set: { model.openNoteID = $0?.id })) { note in
            PageNoteScreen(noteID: note.id, onShelf: {
                model.openNoteID = nil
                model.close(toShelf: true)
            }, onClose: { model.openNoteID = nil })
        }
    }

    private struct NoteID: Identifiable { let id: String }

    // MARK: The page area

    /// The page runs edge to edge, clear only of the top cutout. The bar lies over its foot when
    /// asked for, so no band ever costs the page height. Only the side insets narrow the pages.
    private func pageArea(insets: EdgeInsets) -> some View {
        ZStack {
            switch model.phase {
            case .loading: PageReaderLoading(label: "Opening")
            case .awaitingViewport(let page, _): PageReaderLoading(label: "Preparing page \(page + 1)")
            case .download(let panel): PageDownloadPanel(panel: panel) { model.downloadRequiredDocument() }
            case .page, .error:
                if let screen = model.screen { canvas(screen) }
                if case .error(let error) = model.phase { PageErrorPanel(error: error) { model.retry() } }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
            areaSize = size
            model.setViewport(size, scale: displayScale, insetLeft: insets.leading, insetRight: insets.trailing)
        }
        .onChange(of: [insets.leading, insets.trailing]) {
            model.setViewport(areaSize, scale: displayScale, insetLeft: insets.leading, insetRight: insets.trailing)
        }
    }

    private func canvas(_ screen: PageReaderModel.Screen) -> some View {
        let search = model.search
        var marks = PageMarks(selection: model.selection)
        for hit in search.hits { marks.matches[hit.page, default: []].append(contentsOf: hit.rects) }
        if search.hits.indices.contains(search.current) { marks.currentMatch = (search.hits[search.current].page, search.hits[search.current].rects) }
        let state = PageCanvasState(screen: screen, title: model.title, marks: marks, lookup: model.lookup, showTextBoxes: model.showTextBoxes,
                                    hasTextLayer: model.textLayer != nil, selectsText: model.hasText, animatesTurns: model.animatesTurns, surround: surround)
        return PageCanvas(model: model, state: state, textLayer: model.textLayer)
    }

    // MARK: Layers over the page

    /// The card sits beside its bubble and follows it while the page scrolls or zooms.
    @ViewBuilder private var lookupCard: some View {
        if let open = model.lookup, let layerPage = model.textLayer?.page(open.pageIndex) {
            GeometryReader { proxy in
                let container = proxy.size
                let origin = LookupCardRules.origin(anchor: model.lookupAnchor, card: cardSize, container: container)
                PageLookupCard(page: layerPage, boxIndex: open.boxIndex, onStep: { model.stepLookup($0) }, onDismiss: { model.closeLookup() })
                    .frame(width: LookupCardRules.cardWidth(container: container))
                    .frame(maxHeight: LookupCardRules.cardMaxHeight(container: container), alignment: .top)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGSize.self, of: { $0.size }) { cardSize = $0 }
                    .offset(x: origin.x, y: origin.y)
                    .opacity(cardSize == .zero ? 0 : 1)
            }
            .ignoresSafeArea()
        }
    }

    private var search: some View {
        ReaderSearchPanel(
            query: model.search.query, searching: model.search.searching,
            results: model.search.hits.map { ReaderSearchResult(place: "Page \($0.page + 1)", snippet: $0.snippet) },
            current: model.search.current, message: model.search.message, placeholder: "Search this document",
            onClose: { model.closeSearch() }, onSearch: { model.runSearch($0) },
            onResult: { model.openSearchHit($0) }, onStep: { model.stepSearchHit($0) })
    }

    private func selectionCard(_ picked: PageReaderModel.TextSelection) -> some View {
        ReaderSelectionCard(place: "Page \(picked.pageIndex + 1)", description: "Selected text from page \(picked.pageIndex + 1)", text: picked.text,
                            onDismiss: { model.clearSelection() },
                            onReflow: model.offersReflow ? { model.reflow(from: picked.pageIndex) } : nil)
    }

    /// The page number sits in the page's bottom margin, clear of the home indicator, while the bar is away.
    @ViewBuilder private var pageNumber: some View {
        if let screen = model.screen, model.pageNumber, !model.barShown, !model.search.active, model.selection == nil {
            let label = PageInteraction.pageNumberText(shown: screen.pages.map(\.pageIndex), current: screen.pageIndex)
            ReaderPageNumberPill(text: label, description: "Page \(screen.pageIndex + 1) of \(screen.pageCount). Show the bar") {
                model.touched()
                model.toggleChrome()
            }
            .padding(.bottom, 3)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }

    private func bannerView(_ banner: PageReaderModel.Banner) -> some View {
        ToastView(text: banner.text)
            .padding(.bottom, model.barShown ? ShelfBar.height + 80 : 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .allowsHitTesting(false)
            .task(id: banner.id) {
                try? await Task.sleep(for: .seconds(3.5))
                model.dismiss(banner)
            }
    }

    // MARK: The bar

    private var hasContents: Bool { model.screen != nil && !(model.summary?.outline.isEmpty ?? true) }
    private var hasSearch: Bool { model.screen != nil && model.hasText }

    /// The bar places a controller can move through: missing ones leave a gap.
    private var places: [Int] {
        [0] + (hasContents ? [1] : []) + (hasSearch ? [2] : []) + (model.screen != nil ? [3, 4] : [])
    }

    private var bar: some View {
        ZStack(alignment: .bottom) {
            if model.panel != nil { BarScrim { model.panel = nil }.ignoresSafeArea() }
            VStack(spacing: 0) {
                if let screen = model.screen {
                    switch model.panel {
                    case .display:
                        BarPanel(title: "Display") {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 14) { PageDisplayPanel(model: model, screen: screen) }
                                    .padding(.horizontal, 20).padding(.bottom, 12)
                            }
                            .frame(maxHeight: 440)
                        }
                    case .more:
                        BarPanel(title: "More") {
                            BarPanelRow(icon: "pencil", label: "Annotate this page") { model.annotatePage() }
                        }
                    case nil:
                        strip(screen)
                    }
                }
                ShelfBar(
                    onShelf: { model.close(toShelf: true) },
                    place: hasContents ? BarAction(label: "Contents", icon: "list.bullet", action: openContents) : nil,
                    onSearch: hasSearch ? { model.openSearch() } : nil,
                    onDisplay: model.screen != nil ? { model.panel = model.panel == .display ? nil : .display } : nil,
                    displaySelected: model.panel == .display,
                    onMore: model.screen != nil ? { model.panel = model.panel == .more ? nil : .more } : nil,
                    moreSelected: model.panel == .more,
                    focusedPlace: InputCommands.shared.isActive ? model.focusedPlace : nil)
            }
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
    }

    private func openContents() {
        model.panel = nil
        model.contentsVisible = true
    }

    /// The strip above the bar: the time, where the reader is, and a slider through the whole
    /// document. While the slider is dragged the label shows where it would land.
    private func strip(_ screen: PageReaderModel.Screen) -> some View {
        let shownPage = sliderTarget ?? screen.pageIndex
        let section = model.summary?.section(at: screen.pageIndex) ?? model.title
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                // The time changes on the minute, as on Android.
                TimelineView(.everyMinute) { timeline in
                    Text("\(timeline.date.formatted(date: .omitted, time: .shortened)) · \(section)")
                        .shelfText(.labelMedium).lineLimit(1).truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("place-chapter")
                }
                Text("\(shownPage + 1) of \(screen.pageCount) · \(PageRaster.progressText(page: shownPage, count: screen.pageCount))")
                    .shelfText(.labelMedium).lineLimit(1).fixedSize()
                    .accessibilityLabel("At page \(shownPage + 1) of \(screen.pageCount)")
                    .accessibilityIdentifier("place-page")
            }
            .padding(.horizontal, 16).padding(.top, 10)
            ReaderPlaceSlider(value: screen.pageIndex, last: screen.pageCount - 1, rightToLeft: screen.reader.resolvedDirection == .rtl,
                              enabled: screen.zoom.scale == 1, onPreview: { sliderTarget = $0 }, onCommit: { model.goToPage($0) })
                .padding(.horizontal, 16)
        }
        .foregroundStyle(colors.onSurface)
        .background(colors.surfaceContainerLow)
    }

    // MARK: Keys

    /// Android's key map. While the bar shows, the direction keys move through it instead of
    /// turning pages, and the activate key presses the marked place.
    private func handle(_ command: InputCommand) -> Bool {
        guard model.openNoteID == nil, !model.search.active else { return false }
        // Only the first press counts, as on Android. A held key or button does nothing more.
        if InputCommands.shared.isRepeat { return true }
        model.touched()
        let chrome = model.screen != nil && model.chromeVisible
        switch command {
        // The shoulders are not direction keys: they turn pages while the bar shows too.
        case .l1: perform(.l1)
        case .r1: perform(.r1)
        case .left, .right, .up, .down:
            if chrome || model.screen == nil {
                if model.focusedPlace == nil { model.requestChromeFocus() } else if command == .left || command == .right { model.moveFocus(command == .left ? -1 : 1, available: places) }
                return true
            }
            perform(command == .left ? .left : command == .right ? .right : command == .up ? .up : .down)
        case .confirm:
            if chrome || model.screen == nil, let place = model.focusedPlace {
                activate(place)
            } else {
                perform(.activate)
            }
        // X and Menu are not reader keys on Android.
        case .menu: break
        case .back:
            perform(.back)
        }
        return true
    }

    private func perform(_ input: PageInput) {
        switch PageInputMapper.map(input, direction: model.resolvedDirection) {
        case .physicalLeft: model.physicalLeft()
        case .physicalRight: model.physicalRight()
        case .previous: model.move(-1)
        case .next: model.move(1)
        case .toggleChrome: if model.screen != nil { model.toggleChrome() }
        case .back: model.back()
        }
    }

    private func activate(_ place: Int) {
        switch place {
        case 0: model.close(toShelf: true)
        case 1: openContents()
        case 2: model.openSearch()
        case 3: model.panel = model.panel == .display ? nil : .display
        default: model.panel = model.panel == .more ? nil : .more
        }
    }
}

/// Page Up and Page Down, which the app's key commands do not carry.
private struct PageKeys: View {
    let model: PageReaderModel

    var body: some View {
        Group {
            Button("") { turn(.pageUp) }.keyboardShortcut(.pageUp, modifiers: [])
            Button("") { turn(.pageDown) }.keyboardShortcut(.pageDown, modifiers: [])
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func turn(_ input: PageInput) {
        guard model.openNoteID == nil, !model.search.active else { return }
        model.touched()
        model.move(PageInputMapper.map(input, direction: model.resolvedDirection) == .next ? 1 : -1)
    }
}

struct PageReaderLoading: View {
    let label: String

    var body: some View {
        VStack(spacing: 16) {
            ProgressView().controlSize(.large)
            Text(label).shelfText(.bodyMedium).opacity(0.78)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityIdentifier("reader-loading")
    }
}

/// A PDF is read from its own file. This says so while it is fetched, and offers Retry after a failure.
private struct PageDownloadPanel: View {
    let panel: PageReaderModel.DownloadPanel
    let onDownload: () -> Void
    @Environment(\.appColors) private var colors

    var body: some View {
        VStack(spacing: 16) {
            Text(panel.title).shelfText(.titleLarge).lineLimit(2).multilineTextAlignment(.center)
            Text(panel.status.isActive ? "Saving \(panel.fileName) to this \(Platform.device) so it reads offline." : "Download \(panel.fileName) to read it offline.")
                .shelfText(.bodyMedium).foregroundStyle(colors.onSurfaceVariant).multilineTextAlignment(.center)
            Text(PageRaster.formatBytes(panel.expectedBytes)).shelfText(.labelLarge)
            switch panel.status {
            case .queued: Text("Waiting to download").shelfText(.bodyMedium)
            case .downloading:
                let progress = min(max(panel.progress, 0), 1)
                Text("Downloading \(Int((progress * 100).rounded()))%").shelfText(.bodyMedium)
                ProgressView(value: progress).tint(colors.primary)
            case .verifying: Text("Verifying download").shelfText(.bodyMedium)
            case .error: Text(panel.error ?? "Download failed").shelfText(.bodyMedium).foregroundStyle(colors.error).multilineTextAlignment(.center)
            default: EmptyView()
            }
            if !panel.status.isActive {
                Button(panel.status == .error ? "Retry download" : "Download", action: onDownload)
                    .buttonStyle(.plain).shelfText(.labelLarge).foregroundStyle(colors.onPrimary)
                    .padding(.horizontal, 24).frame(minHeight: 48).background(colors.primary, in: Capsule())
                    .accessibilityIdentifier("reader-download")
            }
        }
        .padding(24)
        .frame(maxWidth: 520)
        .foregroundStyle(colors.onSurface)
        .background(colors.surfaceContainerHigh, in: RoundedRectangle(cornerRadius: 20))
        .padding(24)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("PDF download required")
        .accessibilityIdentifier("download-panel")
    }
}

/// What went wrong, over the last good page, with Try again when a second try can help.
private struct PageErrorPanel: View {
    let error: PageReaderModel.ErrorPanel
    let onRetry: () -> Void
    @Environment(\.appColors) private var colors

    var body: some View {
        VStack(spacing: 16) {
            if let page = error.failedPageIndex, let count = error.pageCount { Text("Page \(page + 1) of \(count)").shelfText(.titleMedium) }
            Text(error.message).shelfText(.bodyMedium).foregroundStyle(colors.onSurfaceVariant).multilineTextAlignment(.center)
                .accessibilityIdentifier("reader-error-message")
            if error.retryable {
                Button("Try again", action: onRetry)
                    .buttonStyle(.plain).shelfText(.labelLarge).foregroundStyle(colors.onPrimary)
                    .padding(.horizontal, 24).frame(minHeight: 48).background(colors.primary, in: Capsule())
                    .accessibilityIdentifier("reader-retry")
            }
        }
        .padding(24)
        .frame(maxWidth: 520)
        .foregroundStyle(colors.onSurface)
        .background(colors.surfaceContainerHigh, in: RoundedRectangle(cornerRadius: 20))
        .padding(24)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reader error")
        .accessibilityIdentifier("reader-error")
    }
}

/// The Display panel: how this document is shown. Only what the document supports appears.
private struct PageDisplayPanel: View {
    let model: PageReaderModel
    let screen: PageReaderModel.Screen
    @Environment(\.appColors) private var colors
    @AppStorage(DisplayRotation.key) private var rotation = DisplayRotation.followSystem.rawValue

    var body: some View {
        let reader = screen.reader
        ReaderControlGroup(title: "Theme") {
            AppThemeChips()
            Text("Changes the whole app.").shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant)
        }
        if model.offersReflow {
            ReadingLayoutGroup(reflowed: false, onOriginal: {}, onReflowed: {
                model.panel = nil
                model.reflow()
            })
        }
        ReaderControlGroup(title: "Page layout") {
            FlowLayout(spacing: 8, lineSpacing: 6) {
                ForEach(PageReaderMode.allCases, id: \.self) { mode in
                    ReaderChip(label: mode.label, selected: reader.mode == mode) { model.setMode(mode) }
                        .accessibilityIdentifier("mode-\(mode.rawValue.lowercased())")
                }
            }
            // How many pages share the screen. Never in Scroll, and not on a screen too narrow for two.
            if reader.mode != .scroll, screen.layout.canShowTwo {
                ReaderPagesChoice(pages: screen.layout.pages) { model.setPages($0) }
            }
            if reader.mode == .manga {
                Text("Manga reads right to left.").shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant)
            } else {
                FlowLayout(spacing: 8, lineSpacing: 6) {
                    ReaderChip(label: "Left to right", selected: reader.resolvedDirection == .ltr, description: "Reading direction Left to right") { model.setDirection(.ltr) }
                        .accessibilityIdentifier("direction-ltr")
                    ReaderChip(label: "Right to left", selected: reader.resolvedDirection == .rtl, description: "Reading direction Right to left") { model.setDirection(.rtl) }
                        .accessibilityIdentifier("direction-rtl")
                }
            }
        }
        ReaderControlGroup(title: "Page view") {
            ReaderStepper(label: "Zoom", value: "\(Int((screen.zoom.scale * 100).rounded()))%",
                          decreaseEnabled: screen.zoom.scale > 1, increaseEnabled: screen.zoom.scale < PageInteraction.maxScale,
                          onDecrease: { model.setZoom(screen.zoom.scale / 1.5) }, onIncrease: { model.setZoom(screen.zoom.scale * 1.5) },
                          decreaseDescription: "Zoom out", increaseDescription: "Zoom in")
            if reader.mode != .scroll {
                ReaderSwitchRow(title: "Page-turn animation", checked: model.animatesTurns,
                                subtitle: model.turnAnimationLocked ? "E-ink always uses static turns" : model.turnAnimation ? "On" : "Off",
                                enabled: !model.turnAnimationLocked) { model.setTurnAnimation($0) }
            }
            ReaderSwitchRow(title: "Page number", checked: model.pageNumber,
                            subtitle: model.pageNumber ? "A small number at the foot of the page" : "Off") { model.setPageNumber($0) }
        }
        ReaderControlGroup(title: "Screen rotation") {
            FlowLayout(spacing: 8, lineSpacing: 6) {
                ForEach(DisplayRotation.allCases, id: \.self) { choice in
                    ReaderChip(label: choice.label, selected: DisplayRotation.from(stored: rotation) == choice) {
                        guard DisplayRotation.from(stored: rotation) != choice else { return }
                        DisplayRotationController.writeAndApply(choice)
                    }
                }
            }
        }
        if model.textLayer != nil {
            ReaderControlGroup(title: "Text lookup") {
                ReaderChip(label: "Outline text boxes", selected: model.showTextBoxes) { model.setShowTextBoxes(!model.showTextBoxes) }
                    .accessibilityIdentifier("outline-boxes")
                Text("Tap a speech bubble to see its reading and glosses. Tap a word in the card for its meaning.")
                    .shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant)
            }
        }
    }
}

/// A PDF's table of contents. It opens scrolled to the section being read.
private struct PageContentsDialog: View {
    let outline: [PageOutlineItem]
    let currentPage: Int
    let onDismiss: () -> Void
    let onSelect: (Int) -> Void
    @Environment(\.appColors) private var colors

    var body: some View {
        let current = outline.lastIndex { $0.page <= currentPage } ?? -1
        ZStack {
            Color.black.opacity(0.32).ignoresSafeArea().onTapGesture(perform: onDismiss)
            VStack(alignment: .leading, spacing: 0) {
                Text("Contents").shelfText(.headlineSmall).padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 12)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(outline.enumerated()), id: \.offset) { index, entry in
                                Button { onSelect(entry.page) } label: {
                                    HStack(spacing: 12) {
                                        Text(entry.title).shelfText(entry.level == 0 ? .bodyLarge : .bodyMedium)
                                            .fontWeight(index == current ? .semibold : nil)
                                            .foregroundStyle(index == current ? colors.primary : colors.onSurface)
                                            .lineLimit(2).multilineTextAlignment(.leading)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Text("\(entry.page + 1)").shelfText(.labelMedium).foregroundStyle(colors.onSurfaceVariant)
                                    }
                                    .padding(.leading, CGFloat(min(entry.level, 4) * 14)).padding(.vertical, 10)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(index == current ? [.isSelected] : [])
                                .accessibilityIdentifier("contents-\(index)")
                                .id(index)
                            }
                        }
                        .padding(.horizontal, 24)
                    }
                    // As tall as its rows up to 480 points, and shorter where the screen is: a phone on its
                    // side has less room than nine rows, and Close must stay on screen.
                    .frame(maxHeight: min(CGFloat(outline.count) * 44, 480))
                    .onAppear { proxy.scrollTo(max(current - 2, 0), anchor: .top) }
                }
                HStack {
                    Spacer()
                    Button("Close", action: onDismiss)
                        .shelfText(.labelLarge).foregroundStyle(colors.primary).padding(.horizontal, 16).frame(minHeight: 44)
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("contents-close")
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
            .frame(maxWidth: 420)
            .foregroundStyle(colors.onSurface)
            .background(colors.surfaceContainerHigh, in: RoundedRectangle(cornerRadius: 28))
            .padding(32)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("contents-dialog")
        }
    }
}
