import SwiftUI
import UniformTypeIdentifiers
import WebKit

@Observable
final class EpubReaderModel {
    var chapter = 0
    var page = 0
    var pageCount = 1
    var ready = false
    weak var webView: WKWebView?
    var pendingFraction: Double?
    /// The synced text place to open at, when the saved place has one. `pendingFraction` is its fallback.
    var pendingOffset: Int?
    var pendingFragment: String?
    /// Runs after every chapter load settles on its first page.
    var onReady: (() -> Void)?
    /// Runs after the chapter is laid out again (a new size, theme, text size or Pages choice).
    var onLayout: (() -> Void)?
    /// A text selection was made (or cleared, with nil).
    var onSelection: ((SelectionAnchor?) -> Void)?
    /// A highlight was clicked, at a point in the web view.
    var onAnnotationClick: ((String, CGPoint) -> Void)?
    /// A picture was double-clicked; the argument is its address in the book.
    var onPicture: ((String) -> Void)?

    /// How far into the chapter the page is, as Android writes it: the page over the last page, so the
    /// last page is 1. It is restored with `round(fraction × lastPage)`.
    var fraction: Double { pageCount > 1 ? Double(page) / Double(pageCount - 1) : 0 }

    func run(_ js: String) {
        webView?.evaluateJavaScript(js, in: nil, in: .defaultClient, completionHandler: nil)
    }
}

struct EpubReaderView: View {
    let item: MediaItem
    let url: URL
    let sha: String
    /// Set when the book is a PDF's text edition: `sha` is then the PDF's, and places are PDF pages.
    var pdf: PDFTextBinding? = nil
    @Environment(AppModel.self) private var app
    @State private var book: EpubBook?
    @State private var model = EpubReaderModel()
    @State private var message: String?
    @State private var showsContents = false
    @AppStorage("book.fontScale") private var fontScale = 100.0
    @CurrentReaderTheme private var theme
    @AppStorage(PageSpread.bookKey) private var pages = PageSpread.auto
    @AppStorage("book.illustrations") private var showsIllustrations = false
    @State private var layoutChoice = BookLayoutChoice.automatic
    @State private var narration: NarrationController?
    @State private var illustrations: IllustrationManifest?
    @State private var narrationMarkupReady = false
    @State private var narrationNotice: String?
    @State private var lastHighlight: (chapter: Int, word: Int)?
    @State private var rsvp: RsvpSession?
    @State private var continueRsvpAfterLoad = false
    @State private var selection: SelectionAnchor?
    @State private var editing: (id: String, point: CGPoint)?
    @State private var noteTarget: NoteTarget?
    @State private var showsAnnotations = false
    @State private var pendingWord: Int?
    /// The size of the page area, which decides one or two pages.
    @State private var pageSize: CGSize = .zero
    @State private var search = ReaderSearch()
    @State private var searchIndex: BookSearchIndex?
    @State private var searchDebounce: Task<Void, Never>?
    /// The hit to turn to once its chapter has painted its marks.
    @State private var pendingSearchJump: ReaderSearchHit?
    @State private var searchPresented = false
    @State private var picture: PlatformImage?
    /// Each chapter's share of the book's text, for whole-book page numbers and the slider.
    @State private var weights: [Int] = []
    /// Pages each chapter has at the current layout, once laid out.
    @State private var measured: [Int: Int] = [:]
    @State private var measuredSignature = ""

    /// What the note editor is writing for: a new selection or an existing annotation.
    private struct NoteTarget: Identifiable {
        let id = UUID()
        let quote: String
        let text: String
        let save: (String) -> Void
    }
    @FocusState private var focused: Bool

    /// The writing mode and page direction, by Android's rule (`resolveReaderLayout`).
    private var layout: ResolvedReaderLayout {
        ResolvedReaderLayout.resolve(layoutChoice.selection, hints: book?.layoutHints ?? EpubLayoutHints())
    }

    private var vertical: Bool { layout.vertical }

    /// Right-to-left books turn forward with the left arrow.
    private var rightToLeft: Bool { layout.pageProgression == .rtl }

    private var pagesRule: ReaderPagesRule.Result {
        ReaderPagesRule.calculate(width: pageSize.width, height: pageSize.height, pageAspect: ReaderPagesRule.textPageAspect, pages: pages)
    }

    private var columns: Int { pagesRule.showsTwo ? 2 : 1 }

    var body: some View {
        ZStack(alignment: .bottom) {
            theme.page.ignoresSafeArea()
            if let book {
                EpubWebView(book: book, model: model, styleJSON: styleJSON, dark: theme.isDark)
                    .background { GeometryReader { geo in Color.clear.onAppear { pageSize = geo.size }.onChange(of: geo.size) { pageSize = geo.size } } }
                    .safeAreaInset(edge: .bottom, spacing: 0) { placeBar }
                if showsIllustrations, let illustrations, let narration {
                    IllustrationOverlay(book: book, narration: narration, manifest: illustrations)
                }
                if let rsvp {
                    RsvpOverlay(session: rsvp, theme: theme) { closeRsvp() }
                }
                annotationBar
                if let picture {
                    ZoomedPicture(image: picture) { self.picture = nil; focused = true }
                }
            } else if let message {
                ContentUnavailableView("Could not open this book", systemImage: "exclamationmark.triangle", description: Text(message))
            } else {
                LoadingView(title: "Opening \(item.title)")
            }
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { turn(rightToLeft ? 1 : -1); return .handled }
        .onKeyPress(.rightArrow) { turn(rightToLeft ? -1 : 1); return .handled }
        .onKeyPress(.space) { turn(1); return .handled }
        .onKeyPress(.pageDown) { turn(1); return .handled }
        .onKeyPress(.pageUp) { turn(-1); return .handled }
        .searchable(text: Bindable(search).query, isPresented: $searchPresented, placement: .toolbar, prompt: "Search this book")
        .onSubmit(of: .search) { startSearch() }
        .onChange(of: search.query) { scheduleSearch() }
        .inspector(isPresented: Bindable(search).showsResults) {
            ReaderSearchResults(search: search, sectionTitle: sectionTitle) { openHit($0) }
                .inspectorColumnWidth(min: 240, ideal: 300, max: 420)
        }
        .background { Button("Find") { searchPresented = true }.keyboardShortcut("f").opacity(0).frame(width: 0, height: 0).accessibilityHidden(true) }
        .toolbar { toolbar }
        .task { await open() }
        .onAppear { focused = true }
        .onChange(of: styleJSON) { model.run("CS.restyle(\(styleJSON))") }
        .onChange(of: layoutChoice) { UserDefaults.standard.set(layoutChoice.rawValue, forKey: "book.layout.\(sha)") }
        .onChange(of: model.page) { scheduleSave(); tracker?.touch() }
        .onChange(of: model.chapter) { scheduleSave() }
        .onChange(of: narration?.isPlaying) { scheduleSave() }
        .onChange(of: bookAnnotations) { Task { await paintAnnotations() } }
        .sheet(item: $noteTarget) { target in
            AnnotationNoteEditor(quote: target.quote, text: target.text, onSave: target.save)
        }
        .onDisappear {
            Task { await save() }
            tracker?.stop()
            narration?.stop()
            rsvp?.pause()
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button { showsContents.toggle() } label: { Label("Contents", systemImage: "list.bullet") }
                .popover(isPresented: $showsContents) { contents }
            ReaderSearchControls(search: search) { stepHit($0) }
            if let narration {
                Button { toggleNarration() } label: {
                    Label(narration.isPlaying ? "Pause Narration" : "Play Narration",
                          systemImage: narration.isPlaying ? "pause.circle.fill" : "headphones")
                }
                .help(narrationNotice ?? narration.lastError ?? "Read along with the narration")
                Menu {
                    Picker("Speed", selection: Binding(get: { narration.speed }, set: { narration.speed = $0 })) {
                        ForEach(NarrationMath.speeds, id: \.self) { Text(String(format: "%.1f×", $0)).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: { Text(String(format: "%.1f×", narration.speed)).monospacedDigit() }
                .help("Narration speed")
                if illustrations != nil {
                    Toggle(isOn: $showsIllustrations) { Label("Illustrations", systemImage: "photo") }
                        .help("Show the illustration for the narration")
                }
            }
            Button { showsAnnotations.toggle() } label: { Label("Annotations", systemImage: "highlighter") }
                .help("Highlights and notes in this book")
                .popover(isPresented: $showsAnnotations) {
                    if let book {
                        AnnotationsPanel(book: book, annotations: bookAnnotations, currentSha: sha,
                                         onJump: { jump(to: $0) }, onDelete: { app.annotations.delete($0.id) })
                    }
                }
            Button { rsvp == nil ? openRsvp() : closeRsvp() } label: { Label("Rapid Reader", systemImage: "eye") }
                .help("Show one word at a time")
            Menu {
                ReaderThemePicker()
                if let readingLayout = pdf?.readingLayout { ReadingLayoutPicker(choice: readingLayout) }
                Picker("Layout", selection: $layoutChoice) { ForEach(BookLayoutChoice.allCases) { Text($0.rawValue).tag($0) } }
                if pagesRule.canShowTwo { PagesPicker(pages: $pages) }
                Divider()
                Button("Larger Text") { fontScale = min(fontScale + 10, 250) }.keyboardShortcut("+")
                Button("Smaller Text") { fontScale = max(fontScale - 10, 60) }.keyboardShortcut("-")
                Button("Default Size") { fontScale = 100 }.keyboardShortcut("0")
            } label: { Label("Display", systemImage: "textformat.size") }
            .help("Theme, layout, pages and text size")
        }
    }

    // MARK: Place bar

    /// Whole-book pages before this chapter, measured or estimated.
    private var pagesBefore: Int { BookPages.pagesBefore(weights: weights, measured: measured, chapter: model.chapter) }

    private var bookPageCount: Int {
        max(BookPages.pageCount(weights: weights, measured: measured), pagesBefore + model.pageCount)
    }

    @ViewBuilder private var placeBar: some View {
        if book != nil {
            ReaderPlaceBar(value: pagesBefore + model.page, last: bookPageCount - 1, rightToLeft: rightToLeft,
                           offline: app.offline.localPrimary(item) != nil,
                           label: { "\(Self.textPageLabel($0 + 1, columns: columns)) / \(bookPageCount * columns)" },
                           caption: placeCaption,
                           onCommit: { goToBookPage($0) })
        }
    }

    /// "5" for one page, "9–10" for the fifth pair of two, as Android names facing text pages.
    static func textPageLabel(_ screen: Int, columns: Int) -> String {
        columns == 2 ? "\(screen * 2 - 1)–\(screen * 2)" : "\(screen)"
    }

    private func placeCaption(_ bookPage: Int) -> String? {
        let place = placeOf(bookPage)
        var parts = [chapterTitle(place.chapter)]
        if let pdf { parts.append("PDF p. \(pdf.map.page(chapter: place.chapter, fraction: BookPages.fraction(page: place.page, of: place.pages)) + 1)") }
        if let narration, narration.isPlaying { parts.append(formatTime(Double(narration.positionMs) / 1000)) }
        return parts.joined(separator: " · ")
    }

    /// A whole-book page as its chapter and page there; the current chapter uses its real page count.
    private func placeOf(_ bookPage: Int) -> (chapter: Int, page: Int, pages: Int) {
        if bookPage >= pagesBefore && bookPage < pagesBefore + model.pageCount {
            return (model.chapter, bookPage - pagesBefore, model.pageCount)
        }
        var known = measured
        known[model.chapter] = model.pageCount
        return BookPages.position(weights: weights.isEmpty ? Array(repeating: 1, count: book?.spine.count ?? 1) : weights,
                                  measured: known, page: bookPage)
    }

    private func goToBookPage(_ bookPage: Int) {
        guard model.ready, rsvp == nil else { return }
        narration?.pause()
        let place = placeOf(bookPage)
        if place.chapter == model.chapter {
            model.run("CS.goTo(\(place.page))")
        } else {
            model.pendingFraction = BookPages.fraction(page: place.page, of: place.pages)
            load(chapter: place.chapter)
        }
    }

    private func chapterTitle(_ chapter: Int) -> String {
        guard let book else { return "" }
        return book.toc.last { book.chapterIndex(for: $0.path).map { $0 <= chapter } ?? false }?.title ?? "Chapter \(chapter + 1)"
    }

    private var layoutSignature: String {
        "\(Int(pageSize.width))x\(Int(pageSize.height))|\(Int(fontScale))|\(columns)|\(vertical)"
    }

    private var measuredKey: String { "book.pageCounts.\(sha.lowercased())" }

    /// Records this chapter's pages at this layout. A new layout starts a new set, kept per book.
    private func recordPages() {
        guard model.ready, pageSize.width > 50 else { return }
        let signature = layoutSignature
        if signature != measuredSignature {
            measuredSignature = signature
            let saved = UserDefaults.standard.dictionary(forKey: measuredKey)
            if saved?["layout"] as? String == signature, let counts = saved?["counts"] as? [String: Int] {
                measured = Dictionary(uniqueKeysWithValues: counts.compactMap { key, value in Int(key).map { ($0, value) } })
            } else {
                measured = [:]
            }
        }
        guard measured[model.chapter] != model.pageCount else { return }
        measured[model.chapter] = model.pageCount
        UserDefaults.standard.set(["layout": signature, "counts": Dictionary(uniqueKeysWithValues: measured.map { (String($0.key), $0.value) })],
                                  forKey: measuredKey)
    }

    private var styleJSON: String {
        let style: [String: Any] = [
            "fontScale": fontScale / 100,
            "background": theme.pageHex,
            "text": theme.inkHex,
            "accent": theme.accentHex,
            "vertical": vertical,
            "columns": columns,
        ]
        let data = (try? JSONSerialization.data(withJSONObject: style, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    private var contents: some View {
        List {
            if let book {
                if book.toc.isEmpty {
                    ForEach(Array(book.spine.enumerated()), id: \.offset) { i, path in
                        Button((path as NSString).lastPathComponent) { jump(chapter: i, fragment: nil) }
                    }
                } else {
                    ForEach(Array(book.toc.enumerated()), id: \.offset) { _, entry in
                        Button(entry.title) {
                            if let i = book.chapterIndex(for: entry.path) { jump(chapter: i, fragment: entry.fragment) }
                        }
                        .padding(.leading, CGFloat(entry.depth) * 12)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .panelSize(width: 320, height: 440)
    }

    // MARK: Search

    private func scheduleSearch() {
        searchDebounce?.cancel()
        if search.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            search.clear()
            pendingSearchJump = nil
            Task { _ = await ReaderEngine.call("CloudShelfReader.clearSearch()", in: model.webView) }
            return
        }
        searchDebounce = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            startSearch()
        }
    }

    /// Searches every chapter of the book on this Mac, so it works offline.
    private func startSearch() {
        guard let book else { return }
        searchDebounce?.cancel()
        let query = search.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query != search.lastQuery || search.hits.isEmpty else { return }
        let index = searchIndex ?? BookSearchIndex(book: book)
        searchIndex = index
        pendingSearchJump = nil
        search.start(sections: book.spine.count) { section, needle, limit in index.hits(chapter: section, needle: needle, limit: limit) }
        Task { await paintSearch() }
    }

    private func sectionTitle(_ chapter: Int) -> String {
        guard let pdf else { return chapterTitle(chapter) }
        let first = pdf.map.chapters.indices.contains(chapter) ? pdf.map.chapters[chapter].firstPage + 1 : nil
        return [chapterTitle(chapter), first.map { "from PDF p. \($0)" }].compactMap { $0 }.joined(separator: " · ")
    }

    private func stepHit(_ delta: Int) {
        if let index = search.step(delta) { openHit(index) }
    }

    /// Goes to a hit: its chapter first if need be, then the page its match is on, marked more strongly.
    private func openHit(_ index: Int) {
        guard search.hits.indices.contains(index), rsvp == nil else { return }
        search.current = index
        let hit = search.hits[index]
        narration?.pause()
        pendingSearchJump = hit
        if hit.section == model.chapter && model.ready {
            Task { await paintSearch() }
        } else {
            model.pendingFraction = hit.offsetFraction
            load(chapter: hit.section)
        }
    }

    /// Marks this chapter's matches, the current hit more strongly, and turns to the current hit when a
    /// jump to it is waiting. Runs after every chapter load and relayout, so marks survive a new size.
    private func paintSearch() async {
        guard model.ready else { return }
        guard search.isActive else {
            await ReaderEngine.call("CloudShelfReader.clearSearch()", in: model.webView)
            return
        }
        let current = search.current.flatMap { search.hits.indices.contains($0) ? search.hits[$0] : nil }
        let here = current?.section == model.chapter ? current : nil
        let query = String(decoding: try! JSONSerialization.data(withJSONObject: [search.lastQuery]), as: UTF8.self).dropFirst().dropLast()
        let call = "CloudShelfReader.search(\(query), \(here?.occurrence ?? -1), \(here?.chapterMatches ?? -1), \(here?.offsetFraction ?? 0), \(theme.searchColorsJSON))"
        let chapter = model.chapter
        guard let json = await ReaderEngine.callString(call, in: model.webView), chapter == model.chapter,
              let jump = pendingSearchJump, jump == here else { return }
        pendingSearchJump = nil
        struct Result: Decodable { let page: Int }
        guard let result = try? JSONDecoder().decode(Result.self, from: Data(json.utf8)), result.page >= 0 else { return }
        if result.page != model.page { model.run("CS.goTo(\(result.page))") }
    }

    // MARK: Pictures

    /// Opens a double-clicked picture zoomable, read from the book on this Mac.
    private func openPicture(_ address: String) {
        guard let book, let url = URL(string: address), url.scheme == EpubSchemeHandler.scheme else { return }
        let path = String((url.path.removingPercentEncoding ?? url.path).dropFirst())
        guard let data = try? book.archive.read(path), let image = PlatformImage(data: data) else { return }
        withAnimation(.easeOut(duration: 0.15)) { picture = image }
    }

    // MARK: Navigation

    private func jump(chapter: Int, fragment: String?) {
        showsContents = false
        narration?.pause()
        model.pendingFragment = fragment
        model.pendingFraction = 0
        load(chapter: chapter)
    }

    /// A page turn by the reader. Manual navigation pauses narration, as on Android.
    private func turn(_ delta: Int) {
        guard let book, model.ready, rsvp == nil, picture == nil else { return }
        narration?.pause()
        let target = model.page + delta
        if target >= 0 && target < model.pageCount {
            model.run("CS.goTo(\(target))")
        } else if delta > 0, model.chapter + 1 < book.spine.count {
            model.pendingFraction = 0
            load(chapter: model.chapter + 1)
        } else if delta < 0, model.chapter > 0 {
            model.pendingFraction = 1
            load(chapter: model.chapter - 1)
        }
    }

    private func load(chapter: Int) {
        guard let book, book.spine.indices.contains(chapter) else { return }
        model.chapter = chapter
        model.ready = false
        model.pendingOffset = nil
        narrationMarkupReady = false
        lastHighlight = nil
        model.webView?.load(URLRequest(url: EpubSchemeHandler.url(for: book.spine[chapter])))
    }

    /// After each chapter settles: install narration markup, then resume RSVP or highlighting.
    private func chapterReady() {
        selection = nil
        editing = nil
        recordPages()
        Task {
            await paintAnnotations()
            await paintSearch()
            if let word = pendingWord {
                pendingWord = nil
                await goToWord(word)
            }
            await installNarrationMarkup()
            if continueRsvpAfterLoad, let rsvp {
                continueRsvpAfterLoad = false
                if await rsvp.install(at: 0) { rsvp.play() }
            } else if let narration, narration.isPlaying {
                await narrationTick(narration.positionMs)
            }
        }
    }

    /// After a relayout: count the pages again and put the search marks back.
    private func chapterLaidOut() {
        recordPages()
        Task { await paintSearch() }
    }

    // MARK: Narration

    private func narrationChapter(forSpine index: Int) -> NarrationChapter? {
        guard let book, let narration else { return nil }
        return narration.manifest.chapters.first { book.chapterIndex(forNarrationHref: $0.href) == index && !$0.wordStartsMs.isEmpty }
    }

    private func installNarrationMarkup() async {
        guard let timing = narrationChapter(forSpine: model.chapter) else { narrationMarkupReady = false; return }
        let count = await ReaderEngine.callInt("CloudShelfReader.installNarration(false)", in: model.webView)
        narrationMarkupReady = count == timing.wordStartsMs.count
        narrationNotice = narrationMarkupReady ? nil : "Narration can play, but this chapter cannot show synchronized highlighting."
    }

    private func toggleNarration() {
        guard let narration else { return }
        if narration.isPlaying { narration.pause(); return }
        app.music.pause()
        Task {
            guard let timing = narrationChapter(forSpine: model.chapter) else {
                // No timing for this page (a cover, say): continue from the saved position.
                narration.play()
                return
            }
            var target: Int64?
            if narrationMarkupReady, let visible = await ReaderEngine.callString("CloudShelfReader.visibleWords()", in: model.webView),
               let colon = visible.firstIndex(of: ":"), let first = Int(visible[..<colon]), let last = Int(visible[visible.index(after: colon)...]) {
                target = NarrationMath.playTarget(starts: timing.wordStartsMs, ends: timing.wordEndsMs,
                                                  first: first, last: last, resumable: narration.positionMs)
            } else if let start = timing.wordStartsMs.first, let end = timing.wordEndsMs.last,
                      !(start...end).contains(narration.positionMs) {
                target = start
            }
            narration.play(from: target)
        }
    }

    /// Keeps the page on the spoken word: follows chapter changes and turns pages as the word moves.
    private func narrationTick(_ positionMs: Int64) async {
        guard let book, let narration, model.ready,
              let timing = NarrationMath.chapter(at: positionMs, chapters: narration.manifest.chapters),
              let spine = book.chapterIndex(forNarrationHref: timing.href) else { return }
        if spine != model.chapter {
            model.pendingFraction = 0
            load(chapter: spine)
            return
        }
        guard narrationMarkupReady, let word = NarrationMath.word(at: positionMs, starts: timing.wordStartsMs),
              lastHighlight?.chapter != spine || lastHighlight?.word != word else { return }
        lastHighlight = (spine, word)
        if let page = await ReaderEngine.callInt("CloudShelfReader.highlight(\(word))", in: model.webView),
           page >= 0, page != model.page {
            model.run("CS.goTo(\(page))")
        }
    }

    // MARK: Rapid reader

    private func openRsvp() {
        guard model.ready else { return }
        narration?.pause()
        let session = RsvpSession()
        session.webView = model.webView
        session.onChapterEnd = { [weak session] in
            guard let book, model.chapter + 1 < book.spine.count else {
                session?.message = "End of the book."
                return
            }
            continueRsvpAfterLoad = true
            model.pendingFraction = 0
            load(chapter: model.chapter + 1)
        }
        rsvp = session
        Task { _ = await session.install() }
    }

    /// Returns to the page holding the current word, which the progress sync then records.
    private func closeRsvp() {
        if let page = rsvp?.token?.page { model.run("CS.goTo(\(page))") }
        rsvp?.pause()
        rsvp = nil
        continueRsvpAfterLoad = false
        focused = true
    }

    // MARK: Annotations

    private var bookAnnotations: [BookAnnotation] { app.annotations.annotations(for: item.id) }

    private var chapterHref: String? {
        guard let book, book.spine.indices.contains(model.chapter) else { return nil }
        return book.spine[model.chapter]
    }

    /// Paints this chapter's annotations for this exact edition.
    private func paintAnnotations() async {
        guard model.ready, let href = chapterHref else { return }
        let paint = bookAnnotations
            .filter { $0.chapterHref == href && $0.contentSha256 == sha.lowercased() }
            .map(\.paint)
        guard let data = try? JSONSerialization.data(withJSONObject: paint) else { return }
        await ReaderEngine.call("CloudShelfReader.paintAnnotations(\(String(decoding: data, as: UTF8.self)))", in: model.webView)
    }

    @ViewBuilder private var annotationBar: some View {
        if let selection {
            AnnotationBar(mode: .selection(selection),
                          onColor: { addAnnotation(selection, color: $0) },
                          onNote: {
                              noteTarget = NoteTarget(quote: selection.quote, text: "") { note in
                                  addAnnotation(selection, color: .yellow, note: note)
                              }
                          },
                          onCopy: { copy(selection.quote) },
                          onDelete: {})
                .position(barPosition(x: selection.rect.midX, top: selection.rect.minY))
        } else if let editing, let annotation = bookAnnotations.first(where: { $0.id == editing.id }) {
            AnnotationBar(mode: .existing(annotation),
                          onColor: { app.annotations.update(annotation.id, color: $0); self.editing = nil },
                          onNote: {
                              noteTarget = NoteTarget(quote: annotation.quote, text: annotation.note ?? "") { note in
                                  app.annotations.update(annotation.id, note: note)
                              }
                              self.editing = nil
                          },
                          onCopy: { copy(annotation.quote); self.editing = nil },
                          onDelete: { app.annotations.delete(annotation.id); self.editing = nil })
                .position(barPosition(x: editing.point.x, top: editing.point.y - 10))
        }
    }

    /// Above the anchor, kept clear of the reader's left edge and top.
    private func barPosition(x: CGFloat, top: CGFloat) -> CGPoint {
        CGPoint(x: max(x, 190), y: max(top - 30, 30))
    }

    private func addAnnotation(_ anchor: SelectionAnchor, color: AnnotationColor, note: String? = nil) {
        guard let href = chapterHref else { return }
        app.annotations.add(itemID: item.id, contentSha256: sha, chapterHref: href, startToken: anchor.startToken,
                            endToken: anchor.endToken, quote: anchor.quote, color: color, note: note)
        selection = nil
        model.run("window.getSelection().removeAllRanges()")
    }

    private func copy(_ text: String) {
        Platform.copy(text)
        selection = nil
    }

    /// Opens the annotation's chapter if needed and turns to the page holding its first word.
    private func jump(to annotation: BookAnnotation) {
        showsAnnotations = false
        guard let book, let chapter = book.spine.firstIndex(of: annotation.chapterHref),
              annotation.contentSha256 == sha.lowercased() else { return }
        narration?.pause()
        if chapter == model.chapter, model.ready {
            Task { await goToWord(annotation.startToken) }
        } else {
            pendingWord = annotation.startToken
            model.pendingFraction = 0
            load(chapter: chapter)
        }
    }

    private func goToWord(_ word: Int) async {
        if let page = await ReaderEngine.callInt("CloudShelfReader.pageOf(CloudShelfReader.wordElement(\(word)))", in: model.webView),
           page >= 0, page != model.page {
            model.run("CS.goTo(\(page))")
        }
    }

    // MARK: Open and progress

    @State private var tracker: ActiveUseTracker?

    private func open() async {
        tracker = ActiveUseTracker(app: app, itemID: item.id, kind: .read)
        tracker?.start()
        model.onReady = { chapterReady() }
        model.onLayout = { chapterLaidOut() }
        model.onPicture = { openPicture($0) }
        model.onSelection = { anchor in
            editing = nil
            selection = anchor
        }
        model.onAnnotationClick = { id, point in
            selection = nil
            editing = (id, point)
        }
        Task { await app.annotations.sync(itemID: item.id) }
        do {
            let opened = try await Task.detached { try EpubBook(url: url) }.value
            guard !opened.spine.isEmpty else { throw ZipArchive.ZipError.missing("readable chapters") }
            if let saved = UserDefaults.standard.string(forKey: "book.layout.\(sha)"), let choice = BookLayoutChoice(rawValue: saved) {
                layoutChoice = choice
            }
            await app.progress.pull()
            var chapter = 0
            let saved = app.progress.locator(itemID: item.id, kind: "book", content: sha)
            if let pdf {
                // A PDF's place is a PDF page, shared with the pages view and other devices. The exact
                // spot last read on this Mac is kept while it is still on that page.
                let target = pdf.startPage ?? saved?.page
                let local = localPDFSpot
                if let local, target == nil || pdf.map.page(chapter: local.chapter, fraction: local.fraction) == target {
                    chapter = min(max(local.chapter, 0), opened.spine.count - 1)
                    model.pendingFraction = local.fraction
                } else if let target {
                    let position = pdf.map.position(of: target)
                    chapter = min(max(position.chapter, 0), opened.spine.count - 1)
                    model.pendingFraction = position.fraction
                }
            } else if let saved {
                chapter = min(max(saved.page, 0), opened.spine.count - 1)
                model.pendingFraction = saved.fraction
                if chapter == saved.page { model.pendingOffset = saved.offset }
            }
            model.chapter = chapter
            book = opened
            Task { await measureChapters(opened) }
            await loadNarration(resumeMs: saved?.audioPositionMs ?? 0)
        } catch {
            message = error.localizedDescription
        }
    }

    /// Narration and illustrations are optional and bound to this exact book and recording.
    private func loadNarration(resumeMs: Int64) async {
        guard let client = app.client,
              let manifest: NarrationManifest = try? await client.get("/api/v1/items/\(item.id)/narration"),
              manifest.sourceSha256.lowercased() == sha.lowercased() else { return }
        let controller = NarrationController(manifest: manifest, itemID: item.id, app: app, resumeMs: resumeMs)
        controller.onTick = { position in Task { await narrationTick(position) } }
        narration = controller
        if model.ready { await installNarrationMarkup() }
        if let images: IllustrationManifest = try? await client.get("/api/v1/items/\(item.id)/illustrations"),
           images.audioSha256.lowercased() == manifest.audio.sha256.lowercased(), !images.images.isEmpty {
            illustrations = images
        }
    }

    /// Weighs every chapter by its text, off the main thread, for whole-book page numbers.
    private func measureChapters(_ opened: EpubBook) async {
        let found = await Task.detached(priority: .utility) {
            opened.spine.map { path in (try? opened.archive.read(path)).map { BookPages.weight(html: String(decoding: $0, as: UTF8.self)) } ?? 1 }
        }.value
        if book === opened { weights = found }
    }

    @State private var saveTask: Task<Void, Never>?

    private var pdfSpotKey: String { "pdf.text.\(sha.lowercased())" }

    /// The chapter and fraction last read in this PDF's text edition on this Mac.
    private var localPDFSpot: PDFPageMap.Position? {
        guard let parts = UserDefaults.standard.string(forKey: pdfSpotKey)?.split(separator: "|"), parts.count == 2,
              let chapter = Int(parts[0]), let fraction = Double(parts[1]) else { return nil }
        return PDFPageMap.Position(chapter: chapter, fraction: fraction)
    }

    private func scheduleSave() {
        guard model.ready else { return }
        if let pdf {
            UserDefaults.standard.set("\(model.chapter)|\(model.fraction)", forKey: pdfSpotKey)
            pdf.pageChanged(pdf.map.page(chapter: model.chapter, fraction: model.fraction))
        }
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await save()
        }
    }

    private func save() async {
        guard book != nil, model.ready else { return }
        var locator = SyncLocator(page: model.chapter, fraction: BookPages.wireFraction(model.fraction))
        // A PDF syncs its page, which the pages view and other devices understand; "TEXT" says the
        // record carries no page layout.
        if let pdf {
            locator = SyncLocator(page: pdf.map.page(chapter: model.chapter, fraction: model.fraction), fraction: 0, mode: "TEXT")
        }
        if let position = narration?.positionMs, position > 0 { locator.audioPositionMs = position }
        if pdf == nil {
            // The first words on the page, which another screen can find whatever its page count.
            let chapter = model.chapter, page = model.page
            if let start = await ReaderEngine.callInt("CS.placeStart()", in: model.webView), start >= 0,
               model.ready, model.chapter == chapter, model.page == page {
                locator.offset = start
            }
        }
        await app.progress.save(itemID: item.id, kind: "book", content: sha, locator: locator)
    }
}

struct EpubWebView: PlatformViewRepresentable {
    let book: EpubBook
    let model: EpubReaderModel
    let styleJSON: String
    /// Whether the reader theme is dark. The page follows it, not macOS: books' own CSS keys on
    /// prefers-color-scheme (Standard Ebooks inverts its title page in dark mode), so a light theme
    /// in a dark Mac would show white letters, outlined in black, on a light page.
    let dark: Bool

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makePlatformView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: EpubWebView.configuration(book: book))
        let controller = view.configuration.userContentController
        controller.add(context.coordinator, contentWorld: .defaultClient, name: "reader")
        controller.addUserScript(EpubScripts.layout(styleJSON: styleJSON))
        controller.addUserScript(AnnotationScripts.listener)
        controller.addUserScript(EpubScripts.pictures)
        view.navigationDelegate = context.coordinator
        view.clearBackground()
        view.setAppearance(dark: dark)
        model.webView = view
        context.coordinator.styleJSON = styleJSON
        view.load(URLRequest(url: EpubSchemeHandler.url(for: book.spine[model.chapter])))
        return view
    }

    func updatePlatformView(_ view: WKWebView, context: Context) {
        view.setAppearance(dark: dark)
        if context.coordinator.styleJSON != styleJSON {
            context.coordinator.styleJSON = styleJSON
            // User scripts are fixed at creation, so new chapters read the current style from here.
            let controller = view.configuration.userContentController
            controller.removeAllUserScripts()
            ReaderEngine.install(in: controller)
            controller.addUserScript(EpubScripts.layout(styleJSON: styleJSON))
            controller.addUserScript(AnnotationScripts.listener)
            controller.addUserScript(EpubScripts.pictures)
        }
    }

    /// A sandboxed configuration that serves the book and installs the shared reader engine.
    /// Publication scripts never run; only the app's own scripts, in their own content world.
    static func configuration(book: EpubBook) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(EpubSchemeHandler(book: book), forURLScheme: EpubSchemeHandler.scheme)
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        ReaderEngine.install(in: config.userContentController)
        return config
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let model: EpubReaderModel
        var styleJSON = ""

        init(model: EpubReaderModel) { self.model = model }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any] else { return }
            switch body["event"] as? String {
            case "selection":
                model.onSelection?(SelectionAnchor(body["anchor"]))
                return
            case "annotation":
                if let id = body["id"] as? String {
                    let x = (body["x"] as? NSNumber)?.doubleValue ?? 0, y = (body["y"] as? NSNumber)?.doubleValue ?? 0
                    model.onAnnotationClick?(id, CGPoint(x: x, y: y))
                }
                return
            case "picture":
                if let src = body["src"] as? String, !src.isEmpty { model.onPicture?(src) }
                return
            default:
                break
            }
            let pages = (body["pages"] as? Int) ?? 1
            let page = (body["page"] as? Int) ?? 0
            model.pageCount = max(pages, 1)
            model.page = min(max(page, 0), model.pageCount - 1)
            if body["event"] as? String == "ready" {
                if let fragment = model.pendingFragment, !fragment.isEmpty {
                    model.pendingFragment = nil
                    model.pendingFraction = nil
                    model.pendingOffset = nil
                    let escaped = fragment.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
                    model.run("CS.goToAnchor('\(escaped)')")
                } else if let fraction = model.pendingFraction {
                    model.pendingFraction = nil
                    if let offset = model.pendingOffset {
                        model.pendingOffset = nil
                        model.run("CS.goToOffset(\(offset), \(fraction))")
                    } else {
                        model.run("CS.goToFraction(\(fraction))")
                    }
                }
                model.ready = true
                model.onReady?()
            } else if body["event"] as? String == "layout", model.ready {
                model.onLayout?()
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            if url.scheme == EpubSchemeHandler.scheme { return .allow }
            // Links out of the book open in the browser instead of the reader.
            if action.navigationType == .linkActivated, ["http", "https", "mailto"].contains(url.scheme ?? "") {
                Platform.open(url)
            }
            return .cancel
        }
    }
}

/// Serves archive entries under a synthetic origin with a restrictive content security policy.
final class EpubSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "cloudshelf-epub"
    let book: EpubBook

    init(book: EpubBook) { self.book = book }

    static func url(for path: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "book"
        components.path = "/" + path
        return components.url!
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let path = String((url.path.removingPercentEncoding ?? url.path).dropFirst())
        do {
            var data = try book.archive.read(path)
            let type = UTType(filenameExtension: (path as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            let mime = path.lowercased().hasSuffix(".xhtml") ? "application/xhtml+xml" : type
            if mime == "text/html", let text = String(data: data, encoding: .utf8) {
                data = Data(EpubMarkup.closingSelfClosedElements(text).utf8)
            }
            let headers = [
                "Content-Type": mime,
                "Content-Length": String(data.count),
                "Content-Security-Policy": "default-src \(Self.scheme): data:; style-src \(Self.scheme): data: 'unsafe-inline'; script-src 'none'; connect-src 'none'; frame-src 'none'; form-action 'none'",
            ]
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
            task.didReceive(response)
            task.didReceive(data)
            task.didFinish()
        } catch {
            task.didFailWithError(error)
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

/// Publication documents are XHTML, where `<a id="note3"/>` is an empty anchor. Chapters named `.htm` or `.html`
/// are served as text/html, and WebKit's HTML parser reads a self-closed non-void element as an unclosed start
/// tag: the anchor swallows the following text, and a self-closed `<span/>`, `<div/>` or `<p/>` swallows the rest
/// of the chapter. Writing an explicit end tag means the same thing in both parsers; void elements such as
/// `<br/>` and `<img/>` are left alone. Android's reader does the same in `closeSelfClosingElements`.
nonisolated enum EpubMarkup {
    private static let voidElements: Set<String> = [
        "area", "base", "basefont", "bgsound", "br", "col", "embed", "frame", "hr", "img", "input", "keygen", "link",
        "meta", "param", "source", "track", "wbr",
    ]

    static func closingSelfClosedElements(_ html: String) -> String {
        let tag = /<([A-Za-z][A-Za-z0-9:_.-]*)((?:\s+[^<>]*?)?)\s*\/>/
        return html.replacing(tag) { match in
            let name = String(match.output.1)
            if voidElements.contains(name.lowercased()) { return String(match.output.0) }
            return "<\(name)\(match.output.2)></\(name)>"
        }
    }
}

enum EpubScripts {
    /// The Mac's page layout over the shared engine. Mac CSS chooses the geometry; paging itself is
    /// `CloudShelfReader.fillHorizontalPages` and `CloudShelfReader.verticalPage`, shared with Android.
    /// Vertical CSS uses the same hooks as Android's reader: gutter variables, `--cs-text-extent`,
    /// `p.cs-indent` and a whole-pixel line pitch.
    static func layout(styleJSON: String) -> WKUserScript {
        let source = """
        (function() {
          const post = (event) => window.webkit.messageHandlers.reader.postMessage({event, page: CS.page, pages: CS.pages});
          const CS = window.CS = { page: 0, pages: 1, style: \(styleJSON) };
          const styleEl = document.createElement('style');
          (document.head || document.documentElement).appendChild(styleEl);
          const scroller = () => document.scrollingElement || document.documentElement;

          CS.css = function(s) {
            const W = window.innerWidth, H = window.innerHeight;
            const M = Math.max(28, Math.round(W * 0.06));
            const fontPx = Math.round(18 * s.fontScale);
            const base = `
              :root { --cloudshelf-page: ${s.background}; --cloudshelf-text: ${s.text}; --cloudshelf-accent: ${s.accent || '#d3aa62'}; }
              html { background: ${s.background} !important; color: ${s.text} !important; margin: 0 !important; padding: 0 !important;
                     height: 100vh !important; }
              html::-webkit-scrollbar { display: none; }
              body { background: transparent !important; color: inherit !important; margin: 0 !important; box-sizing: border-box !important;
                     height: 100vh !important; font-family: -apple-system, "Hiragino Mincho ProN", Georgia, serif;
                     -webkit-hyphens: auto; hyphens: auto; overflow: visible !important; }
              /* iOS enlarges text it judges too small for the screen, which changes the page count. */
              html { -webkit-text-size-adjust: 100% !important; text-size-adjust: 100% !important; }
              a { color: inherit !important; }
              p, li, blockquote, h1, h2, h3, h4, h5, h6, div, span, section { color: inherit !important; background-color: transparent !important; }
              .cs-narration-word { background: color-mix(in srgb, var(--cloudshelf-accent) 58%, var(--cloudshelf-page)) !important;
                     color: var(--cloudshelf-text) !important; border-radius: .18em; -webkit-box-decoration-break: clone; }
            `;
            if (!s.vertical) {
              const cols = s.columns === 2 ? 2 : 1;
              const colWidth = cols === 2 ? (W - 4 * M) / 2 : W - 2 * M;
              return base + `
                html { overflow: hidden !important; writing-mode: horizontal-tb !important; }
                body { width: 100vw !important; padding: ${M}px ${M}px !important; column-width: ${colWidth}px !important;
                       column-gap: ${2 * M}px !important; column-fill: auto !important; writing-mode: horizontal-tb !important;
                       font-size: ${fontPx}px !important; line-height: 1.6; }
                img, svg, video { max-width: 100% !important; max-height: ${H - 2 * M}px !important; object-fit: contain;
                       break-inside: avoid; page-break-inside: avoid; }
              `;
            }
            const L = Math.round(fontPx * 1.8);
            const V = Math.max(28, Math.round(H * 0.05));
            // Two pages of vertical text are one line flow; the page script keeps an even number of lines
            // and places a faint rule at the spine, as on Android.
            const pair = s.columns === 2 ? `
              html { --cs-pages: 2; }
              body::before { content: ""; position: fixed; top: ${V}px; bottom: ${V}px; width: 1px;
                     left: var(--cs-spine-left, 50vw); pointer-events: none; z-index: 2147483646;
                     background: color-mix(in srgb, var(--cloudshelf-text) 22%, transparent); }
            ` : '';
            return base + pair + `
              html { writing-mode: vertical-rl !important; -webkit-writing-mode: vertical-rl !important; text-orientation: mixed !important;
                     overflow-x: auto !important; overflow-y: hidden !important; width: 100% !important; }
              body { width: auto !important; min-width: 100vw !important; max-width: none !important;
                     writing-mode: vertical-rl !important; -webkit-writing-mode: vertical-rl !important; text-orientation: mixed !important;
                     column-width: auto !important; column-count: auto !important; column-fill: auto !important;
                     padding: ${V}px 12px ${V}px 20px !important; font-size: ${fontPx}px !important; line-height: ${L}px !important; }
              body::after { display: none !important; }
              p, li, blockquote { font-size: 1em !important; line-height: ${L}px !important; }
              p, h1, h2, h3, h4, h5, h6, div, section, article, aside, header, footer, blockquote, ul, ol, dl, li, dd, dt,
              figure, figcaption, table, pre, hr { margin-block: 0 !important; padding-block: 0 !important; border-block-width: 0 !important; }
              p { text-align: start !important; }
              p.cs-indent { text-indent: 1em !important; }
              h1, h2, h3, h4, h5, h6 { line-height: ${L * 2}px !important; }
              h1::before, h2::before, h3::before, h4::before, h5::before, h6::before, hr::before,
              h1::after, h2::after, h3::after, h4::after, h5::after, h6::after { content: "\\u200B"; display: block;
                     line-height: ${L}px !important; margin: 0 !important; padding: 0 !important; }
              hr { block-size: auto !important; border: 0 !important; }
              html::before, html::after { content: ""; position: fixed; top: 0; bottom: 0; z-index: 2147483647;
                     pointer-events: none; background: ${s.background}; }
              html::before { left: 0; width: var(--cs-gutter-left, 0px); }
              html::after { right: 0; width: var(--cs-gutter-right, 0px); }
              img, svg { box-sizing: border-box !important; display: block !important;
                     max-width: var(--cs-text-extent, calc(100vw - 40px)) !important; max-height: 100% !important;
                     width: auto !important; height: auto !important; object-fit: contain !important; }
            `;
          };

          // Moves to a page. Vertical pages are measured again on every move, as on Android.
          CS.show = function(n) {
            if (CS.style.vertical) {
              const result = String(CloudShelfReader.verticalPage(Math.max(0, n))).split(',');
              CS.page = parseInt(result[0], 10) || 0;
              CS.pages = (parseInt(result[1], 10) || 0) + 1;
            } else {
              CS.pages = Math.max(1, CloudShelfReader.fillHorizontalPages() || 1);
              CS.page = Math.min(Math.max(0, n), CS.pages - 1);
              scroller().scrollLeft = CS.page * window.innerWidth;
            }
          };

          CS.goTo = function(n, quiet) { CS.show(n); if (!quiet) post('page'); };
          // A fraction is the page over the last page, as on Android: the last page is 1.
          CS.pageOfFraction = function(f) {
            const safe = Number.isFinite(f) ? Math.min(Math.max(f, 0), 1) : 0;
            return Math.round(safe * Math.max(CS.pages - 1, 0));
          };
          CS.goToFraction = function(f) { CS.goTo(CS.pageOfFraction(f)); };
          // A place by its words (CloudShelfReader.pageStart). One opened from another device, or kept
          // through a relayout, is held until the page changes, so opening a book never moves the place.
          CS.placeStart = function() {
            if (CS.held && CS.held.page === CS.page && CS.held.pages === CS.pages) return CS.held.offset;
            return CloudShelfReader.pageStart(CS.page);
          };
          CS.showOffset = function(offset) {
            const page = offset >= 0 ? CloudShelfReader.pageOfOffset(offset) : -1;
            CS.held = null;
            if (page < 0) return false;
            CS.show(page);
            CS.held = { offset: offset, page: CS.page, pages: CS.pages };
            return true;
          };
          CS.goToOffset = function(offset, fraction) {
            if (CS.showOffset(offset)) post('page'); else CS.goToFraction(fraction);
          };
          CS.goToAnchor = function(id) {
            const target = document.getElementById(id) || document.getElementsByName(id)[0];
            CS.goTo(target ? CloudShelfReader.pageOf(target) : 0);
          };

          CS.relayout = function(event) {
            // The view can report zero size before the window lays out; wait for a real one.
            if (window.innerWidth < 50 || window.innerHeight < 50) { setTimeout(() => CS.relayout(event), 100); return; }
            const fraction = CS.pages > 1 ? CS.page / (CS.pages - 1) : 0;
            const start = event === 'ready' ? -1 : CS.placeStart();
            if (!CS.style.vertical && document.body) {
              // Vertical paging writes inline padding; horizontal pages must not inherit it.
              document.body.style.removeProperty('padding-left');
              document.body.style.removeProperty('padding-right');
              delete window.__csVerticalGrid;
            }
            styleEl.textContent = CS.css(CS.style);
            // Measuring forces layout, so a timeout is enough. Animation frames would stall while
            // the window is hidden or covered.
            setTimeout(() => {
              CS.show(0);
              if (!CS.showOffset(start)) CS.show(CS.pageOfFraction(fraction));
              post(event);
            }, 0);
          };

          CS.restyle = function(s) { CS.style = s; CS.relayout('layout'); };

          let resizeTimer;
          window.addEventListener('resize', () => { clearTimeout(resizeTimer); resizeTimer = setTimeout(() => CS.relayout('layout'), 120); });
          const ready = () => CS.relayout('ready');
          if (document.fonts && document.fonts.ready) { document.fonts.ready.then(ready); } else { ready(); }
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)
    }

    /// Mac glue for picture zoom: a double-click on a picture reports its address (the shared engine's
    /// `imageAt`). A double-click on text keeps selecting a word, as everywhere on the Mac.
    static let pictures = WKUserScript(source: """
        (function() {
          if (window.__csPictureListener) return;
          window.__csPictureListener = true;
          document.addEventListener('dblclick', (event) => {
            if (!window.CloudShelfReader) return;
            const src = CloudShelfReader.imageAt(event.clientX / window.innerWidth, event.clientY / window.innerHeight);
            if (src) {
              window.getSelection() && window.getSelection().removeAllRanges();
              window.webkit.messageHandlers.reader.postMessage({ event: 'picture', src: src });
            }
          });
        })();
        """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)
}
