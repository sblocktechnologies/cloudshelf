import PDFKit
import SwiftUI

extension MediaFile {
    /// Android's `ReaderLauncher.isPdf`: the media type compares without case.
    var isPDF: Bool { mediaType.lowercased() == "application/pdf" || name.lowercased().hasSuffix(".pdf") }
}

/// Opens a PDF from a book or comics library. Pages are drawn by PDFKit. A book PDF with text also
/// has reflowed text: the server's text edition in the EPUB reader. Which one shows is the Reading
/// layout setting in the reader's Display menu, as on Android. Both keep one place, counted in PDF
/// pages, and sync it under the item's own kind.
struct PDFReaderView: View {
    let item: MediaItem
    @Environment(AppModel.self) private var app
    @State private var localURL: URL?
    @State private var progress: Double = 0
    @State private var message: String?
    @State private var summary: PDFDocumentSummary?
    @State private var choice = PDFViewChoice.pages
    @State private var edition: (url: URL, map: PDFPageMap)?
    @State private var editionMessage: String?
    /// The PDF page being read, reported by whichever view is showing.
    @State private var currentPage: Int?
    /// The page the other view was on at the last switch; nil opens at the synced page.
    @State private var handoff: Int?

    private var sha: String { item.primaryFile?.sha256.lowercased() ?? "" }
    private var kind: String { item.type == .comic ? "comic" : "book" }
    private var choiceKey: String { "pdf.view.\(item.id)" }

    /// Comics stay pictures. A book offers reflowed text when the server can build the edition, or
    /// when one is already cached, which also works offline.
    private var offersText: Bool {
        item.type == .book && (summary?.text.edition == true || PDFTextEdition.cached(sha: sha) != nil)
    }

    private var readingLayout: Binding<PDFViewChoice>? { offersText ? $choice : nil }

    var body: some View {
        Group {
            if let localURL {
                if choice == .text, offersText {
                    if let edition {
                        BookTextEditionView(item: item, url: edition.url, sha: sha,
                                            pdf: PDFTextBinding(map: edition.map, startPage: handoff, pageChanged: { currentPage = $0 },
                                                                readingLayout: readingLayout))
                    } else if let editionMessage {
                        ContentUnavailableView {
                            Label("Could not prepare the reflowed text", systemImage: "exclamationmark.triangle")
                        } description: { Text(editionMessage) } actions: {
                            Button("Show Original Pages") { choice = .pages }
                        }
                    } else {
                        LoadingView(title: "Preparing the reflowed text", detail: "Rebuilding this PDF's text for reading")
                    }
                } else {
                    PDFPagesView(item: item, url: localURL, sha: sha, kind: kind, startPage: handoff,
                                 readingLayout: readingLayout) { currentPage = $0 }
                }
            } else if let message {
                ContentUnavailableView("Could not open this PDF", systemImage: "exclamationmark.triangle", description: Text(message))
            } else {
                LoadingView(title: "Opening \(item.title)", detail: "Downloading the PDF", progress: progress)
            }
        }
        .windowMinSize(width: 600, height: 500)
        .task { await open() }
        .onChange(of: choice) {
            // The other view opens on the page this one was on.
            handoff = currentPage
            UserDefaults.standard.set(choice.rawValue, forKey: choiceKey)
            if choice == .text { Task { await prepareEdition() } }
        }
    }

    private func open() async {
        app.recents.record(item.id)
        guard let file = item.primaryFile else { message = "This item has no file."; return }
        if let saved = UserDefaults.standard.string(forKey: choiceKey), let stored = PDFViewChoice(rawValue: saved) {
            choice = stored
        }
        // A verified offline copy opens without the network.
        if let offline = app.offline.localPrimary(item) {
            localURL = offline
        } else if let client = app.client {
            do {
                localURL = try await Downloads.verifiedCopy(of: file, in: item.type == .comic ? "comics" : "books", client: client) { value in
                    Task { @MainActor in progress = value }
                }
            } catch {
                message = error.localizedDescription
                return
            }
        } else {
            message = APIError.notConfigured.localizedDescription
            return
        }
        if let client = app.client, item.type == .book {
            // A server without PDF tools answers 503; the pages still read.
            summary = try? await client.get("/api/v1/items/\(item.id)/document")
        }
        if choice == .text { await prepareEdition() }
    }

    private func prepareEdition() async {
        guard edition == nil, offersText else { return }
        editionMessage = nil
        do {
            let itemID = item.id, sha = sha
            let url: URL
            if let cached = PDFTextEdition.cached(sha: sha) {
                url = cached
            } else if let client = app.client {
                url = try await PDFTextEdition.file(itemID: itemID, sha: sha, client: client)
            } else {
                throw APIError.notConfigured
            }
            let map = try await Task.detached { () -> PDFPageMap? in
                let book = try EpubBook(url: url)
                return PDFPageMap(data: try book.archive.read(PDFPageMap.path), expectedChapters: book.spine.count)
            }.value
            guard let map else { throw ZipArchive.ZipError.missing("its page map") }
            edition = (url, map)
        } catch {
            editionMessage = error.localizedDescription
        }
    }
}

/// One entry of the PDF's own outline, flattened for the contents list.
struct PDFOutlineEntry: Identifiable {
    let id: Int
    let title: String
    let page: Int
    let depth: Int
}

/// The PDFKit view's state, shared between SwiftUI controls and the AppKit view.
@Observable
final class PDFPagesModel {
    var document: PDFDocument?
    var pageIndex = 0
    var pageCount = 0
    var outline: [PDFOutlineEntry] = []
    /// Width over height of the first page, for the Pages rule.
    var pageAspect: Double?
    /// The PDFKit selection of each search hit, by hit index.
    var matchSelections: [Int: PDFSelection] = [:]
    weak var view: PDFView?
    let delegate = ThemedPDFDelegate()

    func load(_ document: PDFDocument) {
        self.document = document
        pageCount = document.pageCount
        if let first = document.page(at: 0) {
            let bounds = first.bounds(for: .cropBox)
            let size = first.rotation % 180 == 0 ? bounds.size : CGSize(width: bounds.height, height: bounds.width)
            if size.height > 0 { pageAspect = size.width / size.height }
        }
        var entries: [PDFOutlineEntry] = []
        func walk(_ node: PDFOutline, depth: Int) {
            for index in 0..<node.numberOfChildren {
                guard let child = node.child(at: index) else { continue }
                if let title = child.label, !title.isEmpty, let page = child.destination?.page {
                    entries.append(PDFOutlineEntry(id: entries.count, title: title, page: document.index(for: page), depth: depth))
                }
                walk(child, depth: depth + 1)
            }
        }
        if let root = document.outlineRoot { walk(root, depth: 0) }
        outline = entries
    }

    /// Puts a theme on every page. PDFKit keeps drawn tiles, so the view takes the document again.
    func apply(_ look: PDFPageLook?) {
        guard let document else { return }
        var changed = false
        for index in 0..<document.pageCount {
            if let page = document.page(at: index) as? ThemedPDFPage, page.look != look { page.look = look; changed = true }
        }
        guard changed, let view, view.document != nil else { return }
        let scale = view.scaleFactor, auto = view.autoScales
        view.document = nil
        view.document = document
        view.autoScales = auto
        if !auto { view.scaleFactor = scale }
        if let page = document.page(at: pageIndex) { view.go(to: page) }
    }

    func go(to page: Int) {
        guard let document, pageCount > 0 else { return }
        let target = min(max(page, 0), pageCount - 1)
        pageIndex = target
        if let view, let destination = document.page(at: target) { view.go(to: destination) }
    }

    /// Forward or back by one screen: a page, or a pair in two-page layout.
    func turn(_ delta: Int) {
        guard let view else { return }
        if delta > 0, view.canGoToNextPage { view.goToNextPage(nil) }
        if delta < 0, view.canGoToPreviousPage { view.goToPreviousPage(nil) }
    }

    /// Finds each new hit's words on its page for PDFKit, by the same rule the search used.
    func addSelections(for hits: [ReaderSearchHit], query: String) {
        guard let document else { return }
        let needle = SearchText.foldQuery(query)
        var byPage: [Int: [NSRange]] = [:]
        for (index, hit) in hits.enumerated() where matchSelections[index] == nil {
            if byPage[hit.section] == nil, let page = document.page(at: hit.section) {
                byPage[hit.section] = PDFTextIndex.ranges(in: page.string ?? "", needle: needle)
            }
            if let ranges = byPage[hit.section], ranges.indices.contains(hit.occurrence),
               let page = document.page(at: hit.section), let selection = page.selection(for: ranges[hit.occurrence]) {
                matchSelections[index] = selection
            }
        }
    }

    /// Marks every match, the current one more strongly, and shows the current one.
    func showMatches(current: Int?, jump: Bool) {
        guard let view else { return }
        for (index, selection) in matchSelections {
            selection.color = index == current
                ? PlatformColor(srgbRed: 1, green: 0.54, blue: 0.24, alpha: 0.78)
                : PlatformColor(srgbRed: 1, green: 0.79, blue: 0.30, alpha: 0.45)
        }
        view.highlightedSelections = matchSelections.isEmpty ? nil : matchSelections.keys.sorted().compactMap { matchSelections[$0] }
        if jump, let current, let selection = matchSelections[current] {
            view.go(to: selection)
            if let page = selection.pages.first, let document { pageIndex = document.index(for: page) }
        }
    }

    func clearMatches() {
        matchSelections = [:]
        view?.highlightedSelections = nil
    }
}

/// A PDF's page text for search, read from its own copy of the document off the main thread.
nonisolated final class PDFTextIndex: @unchecked Sendable {
    private let url: URL
    private var document: PDFDocument?
    private var texts: [Int: ChapterText] = [:]
    private let lock = NSLock()

    init(url: URL) { self.url = url }

    func hits(page index: Int, needle: [UInt16], limit: Int) -> [ReaderSearchHit] {
        lock.lock()
        defer { lock.unlock() }
        if document == nil { document = PDFDocument(url: url) }
        let text: ChapterText
        if let cached = texts[index] {
            text = cached
        } else {
            guard let page = document?.page(at: index) else { return [] }
            text = ChapterText(display: SearchText.collapse(Array((page.string ?? "").utf16)).text)
            texts[index] = text
        }
        let found = SearchText.occurrences(text.folded, needle)
        return found.prefix(limit).enumerated().map { occurrence, at in
            ReaderSearchHit(section: index, occurrence: occurrence, chapterMatches: found.count,
                            offsetFraction: Double(at) / Double(max(text.folded.count, 1)),
                            snippet: text.snippet(at: at, length: needle.count))
        }
    }

    /// The matches of `needle` in a page's text, as UTF-16 ranges into that text.
    static func ranges(in text: String, needle: [UInt16]) -> [NSRange] {
        let (collapsed, origin) = SearchText.collapse(Array(text.utf16))
        return SearchText.occurrences(SearchText.foldAll(collapsed), needle).map { at in
            let start = origin[at], end = origin[at + needle.count - 1]
            return NSRange(location: start, length: end - start + 1)
        }
    }
}

/// A PDF's pages with the comic reader's layouts, direction, Pages, zoom, keys and bottom bar, plus
/// what PDFKit adds: the outline, search and text selection. A book's pages wear the reader theme.
struct PDFPagesView: View {
    let item: MediaItem
    let url: URL
    let sha: String
    let kind: String
    let startPage: Int?
    var readingLayout: Binding<PDFViewChoice>? = nil
    let pageChanged: (Int) -> Void
    @Environment(AppModel.self) private var app
    @AppStorage(ReaderLayoutMigration.pdfLayoutKey) private var layout = PageLayout.page
    @AppStorage(PageSpread.bookKey) private var bookPages = PageSpread.auto
    @AppStorage(PageSpread.comicKey) private var comicPages = PageSpread.auto
    @CurrentReaderTheme private var theme
    @State private var rightToLeft = false
    @State private var reader = PDFPagesModel()
    @State private var ready = false
    @State private var message: String?
    @State private var showsContents = false
    @State private var search = ReaderSearch()
    @State private var searchIndex: PDFTextIndex?
    @State private var searchDebounce: Task<Void, Never>?
    @State private var searchPresented = false
    @State private var viewSize: CGSize = .zero
    @State private var tracker: ActiveUseTracker?
    @State private var saveTask: Task<Void, Never>?

    private var defaultRightToLeft: Bool { item.media?.comic?.isRightToLeft ?? false }
    private var isBook: Bool { item.type == .book }

    private var pages: Binding<PageSpread> { isBook ? $bookPages : $comicPages }

    private var pagesRule: ReaderPagesRule.Result {
        ReaderPagesRule.calculate(width: viewSize.width, height: viewSize.height, pageAspect: reader.pageAspect, pages: pages.wrappedValue)
    }

    private var showsTwo: Bool { layout == .page && pagesRule.showsTwo }

    /// Book pages take the theme; a comic's art is never tinted.
    private var look: PDFPageLook? { isBook ? PDFPageLook.forBook(theme) : nil }

    var body: some View {
        ZStack {
            theme.page.ignoresSafeArea()
            if ready {
                PDFKitView(model: reader, layout: layout, twoPages: showsTwo, rightToLeft: rightToLeft,
                           background: PlatformColor(theme.page)) { key in handle(key) }
                    .background { GeometryReader { geo in Color.clear.onAppear { viewSize = geo.size }.onChange(of: geo.size) { viewSize = geo.size } } }
            } else if let message {
                Text(message).foregroundStyle(.secondary)
            } else {
                LoadingView(title: "Opening \(item.title)")
            }
        }
        .safeAreaInset(edge: .bottom) { if ready { placeBar } }
        .searchable(text: Bindable(search).query, isPresented: $searchPresented, placement: .toolbar, prompt: "Search this document")
        .onSubmit(of: .search) { startSearch() }
        .onChange(of: search.query) { scheduleSearch() }
        .onChange(of: search.hits.count) {
            reader.addSelections(for: search.hits, query: search.lastQuery)
            reader.showMatches(current: search.current, jump: false)
        }
        .inspector(isPresented: Bindable(search).showsResults) {
            ReaderSearchResults(search: search, sectionTitle: { "Page \($0 + 1)" }) { openHit($0) }
                .inspectorColumnWidth(min: 240, ideal: 300, max: 420)
        }
        .background { Button("Find") { searchPresented = true }.keyboardShortcut("f").opacity(0).frame(width: 0, height: 0).accessibilityHidden(true) }
        .toolbar {
            Button { showsContents.toggle() } label: { Label("Contents", systemImage: "list.bullet") }
                .disabled(reader.outline.isEmpty)
                .popover(isPresented: $showsContents) { contents }
            ReaderSearchControls(search: search) { delta in if let index = search.step(delta) { openHit(index) } }
            Menu {
                ReaderThemePicker()
                if let readingLayout { ReadingLayoutPicker(choice: readingLayout) }
                Picker("Layout", selection: $layout) { ForEach(PageLayout.allCases) { Text($0.rawValue).tag($0) } }
                if layout == .page && pagesRule.canShowTwo { PagesPicker(pages: pages) }
                Toggle("Right to Left", isOn: $rightToLeft)
            } label: { Label("Display", systemImage: "textformat.size") }
            .help("Theme, reading layout, layout, pages and direction")
            ControlGroup {
                Button { reader.view?.zoomIn(nil) } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
                    .keyboardShortcut("=")
                Button { reader.view?.zoomOut(nil) } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
                    .keyboardShortcut("-")
                Button { reader.view?.autoScales = true } label: { Label("Actual Size", systemImage: "1.magnifyingglass") }
                    .keyboardShortcut("0")
            } label: { Label("Zoom", systemImage: "magnifyingglass") }
        }
        .task { await load() }
        .onChange(of: reader.pageIndex) { scheduleSave(); tracker?.touch(); pageChanged(reader.pageIndex) }
        .onChange(of: layout) { scheduleSave() }
        .onChange(of: rightToLeft) { scheduleSave() }
        .onChange(of: look) { reader.apply(look) }
        .onDisappear {
            Task { await save() }
            tracker?.stop()
        }
    }

    /// Keys match the comic reader: arrows follow the reading direction, Space goes forward.
    private func handle(_ key: PDFKitView.Key) {
        switch key {
        case .left: reader.turn(rightToLeft ? 1 : -1)
        case .right: reader.turn(rightToLeft ? -1 : 1)
        case .space: reader.turn(1)
        case .home: reader.go(to: 0)
        case .end: reader.go(to: reader.pageCount - 1)
        }
    }

    private var contents: some View {
        ScrollViewReader { proxy in
            List(reader.outline) { entry in
                Button {
                    showsContents = false
                    reader.go(to: entry.page)
                } label: {
                    HStack {
                        Text(entry.title).lineLimit(2)
                            .fontWeight(entry.id == currentEntry ? .semibold : .regular)
                        Spacer()
                        Text("\(entry.page + 1)").monospacedDigit().foregroundStyle(.secondary)
                    }
                    .padding(.leading, CGFloat(min(entry.depth, 4)) * 14)
                    .contentShape(Rectangle())
                }
                .id(entry.id)
            }
            .buttonStyle(.plain)
            .panelSize(width: 360, height: 460)
            .onAppear { if let currentEntry { proxy.scrollTo(currentEntry, anchor: .center) } }
        }
    }

    /// The outline entry the current page falls under.
    private var currentEntry: Int? { reader.outline.last { $0.page <= reader.pageIndex }?.id }

    /// The pages on screen for a page: its pair when two are shown (1 and 2, 3 and 4), else itself.
    private func shownPages(_ page: Int) -> [Int] {
        guard showsTwo else { return [page] }
        let first = page - page % 2
        return first + 1 < reader.pageCount ? [first, first + 1] : [first]
    }

    private var placeBar: some View {
        ReaderPlaceBar(value: reader.pageIndex, last: reader.pageCount - 1, rightToLeft: rightToLeft,
                       offline: app.offline.localPrimary(item) != nil,
                       label: { "\(pageLabel(shownPages($0))) / \(reader.pageCount)" },
                       onCommit: { reader.go(to: $0) })
    }

    // MARK: Search

    private func scheduleSearch() {
        searchDebounce?.cancel()
        if search.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            search.clear()
            reader.clearMatches()
            return
        }
        searchDebounce = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            startSearch()
        }
    }

    /// Searches the PDF's own text on this Mac, page by page, by the rule the text reader uses.
    private func startSearch() {
        searchDebounce?.cancel()
        let query = search.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query != search.lastQuery || search.hits.isEmpty else { return }
        let index = searchIndex ?? PDFTextIndex(url: url)
        searchIndex = index
        reader.clearMatches()
        search.start(sections: reader.pageCount) { page, needle, limit in index.hits(page: page, needle: needle, limit: limit) }
    }

    private func openHit(_ index: Int) {
        guard search.hits.indices.contains(index) else { return }
        search.current = index
        reader.addSelections(for: search.hits, query: search.lastQuery)
        reader.showMatches(current: index, jump: true)
        if reader.matchSelections[index] == nil { reader.go(to: search.hits[index].section) }
    }

    // MARK: Loading and progress

    private func load() async {
        tracker = ActiveUseTracker(app: app, itemID: item.id, kind: .read)
        tracker?.start()
        rightToLeft = defaultRightToLeft
        guard let document = PDFDocument(url: url), document.pageCount > 0 else {
            message = "This PDF could not be read."
            return
        }
        guard !document.isLocked else {
            message = "Password-protected PDFs are not supported."
            return
        }
        // Pages are made by the delegate's class, so they can wear the theme.
        document.delegate = reader.delegate
        reader.load(document)
        reader.apply(look)
        await app.progress.pull()
        var page = 0
        if let saved = app.progress.locator(itemID: item.id, kind: kind, content: sha) {
            page = saved.page
            // A record from the text view ("TEXT") carries no page layout, so this Mac keeps its own.
            if let synced = ReaderSyncMode.read(saved.mode) { layout = synced }
            // A direction override made on any device carries over; empty means the document's default.
            if saved.direction == "RTL" || ReaderSyncMode.forcesRightToLeft(saved.mode) { rightToLeft = true }
            else if saved.direction == "LTR" { rightToLeft = false }
        }
        reader.pageIndex = min(max(startPage ?? page, 0), reader.pageCount - 1)
        pageChanged(reader.pageIndex)
        ready = true
    }

    private func scheduleSave() {
        guard ready else { return }
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await save()
        }
    }

    private func save() async {
        guard ready, !sha.isEmpty else { return }
        let locator = SyncLocator(page: reader.pageIndex, fraction: 0, mode: ReaderSyncMode.write(layout),
                                  direction: rightToLeft == defaultRightToLeft ? "" : (rightToLeft ? "RTL" : "LTR"))
        await app.progress.save(itemID: item.id, kind: kind, content: sha, locator: locator)
    }
}

/// Hosts PDFKit's view. Page-turn keys go to the reader so they work as in the comic reader.
struct PDFKitView: PlatformViewRepresentable {
    enum Key { case left, right, space, home, end }

    let model: PDFPagesModel
    let layout: PageLayout
    let twoPages: Bool
    let rightToLeft: Bool
    var background: PlatformColor = .black
    let onKey: (Key) -> Void

    func makePlatformView(context: Context) -> KeyedPDFView {
        let view = KeyedPDFView()
        view.backgroundColor = background
        view.document = model.document
        view.onKey = onKey
        model.view = view
        apply(to: view)
        context.coordinator.observe(view, model: model)
        return view
    }

    func updatePlatformView(_ view: KeyedPDFView, context: Context) {
        view.onKey = onKey
        if view.backgroundColor != background { view.backgroundColor = background }
        apply(to: view)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private func apply(to view: PDFView) {
        let mode: PDFDisplayMode = layout == .scroll ? .singlePageContinuous : (twoPages ? .twoUp : .singlePage)
        guard view.displayMode != mode || view.displaysRTL != rightToLeft || view.displaysAsBook else { return }
        view.displayMode = mode
        // Facing pages pair from the first page, 1 and 2, then 3 and 4, as on Android.
        view.displaysAsBook = false
        view.displaysRTL = rightToLeft
        view.autoScales = true
        // Changing the layout can move PDFKit to another page; go back to the one being read.
        if let page = model.document?.page(at: model.pageIndex) { view.go(to: page) }
    }

    final class Coordinator {
        private var token: NSObjectProtocol?

        func observe(_ view: PDFView, model: PDFPagesModel) {
            token = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak view, weak model] _ in
                MainActor.assumeIsolated {
                    guard let view, let model, let page = view.currentPage, let index = view.document?.index(for: page) else { return }
                    if model.pageIndex != index { model.pageIndex = index }
                }
            }
        }

        isolated deinit {
            if let token { NotificationCenter.default.removeObserver(token) }
        }
    }
}

final class KeyedPDFView: PDFView {
    var onKey: ((PDFKitView.Key) -> Void)?

    // iOS reads a PDF's pages in its own page reader, which has the keys and the tap zones.
    #if os(macOS)
    override func keyDown(with event: NSEvent) {
        // Modified keys (Command-arrow and the like) keep PDFKit's own meaning.
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 123: onKey?(.left)
        case 124: onKey?(.right)
        case 49: onKey?(.space)
        case 115: onKey?(.home)
        case 119: onKey?(.end)
        default: super.keyDown(with: event)
        }
    }
    #endif
}
