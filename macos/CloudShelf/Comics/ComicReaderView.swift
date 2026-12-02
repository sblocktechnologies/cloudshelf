import SwiftUI

/// A text box opened for lookup.
struct TextLookup: Equatable {
    let page: Int
    let box: Int
}

/// Where each displayed page is drawn, in the reader's coordinate space.
private struct PageFramesKey: PreferenceKey {
    static let defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

struct ComicReaderView: View {
    let item: MediaItem
    @Environment(AppModel.self) private var app
    @AppStorage(ReaderLayoutMigration.comicLayoutKey) private var layout = PageLayout.page
    @AppStorage(PageSpread.comicKey) private var pagesChoice = PageSpread.auto
    @CurrentReaderTheme private var theme
    /// Width over height of the comic's pages, once the first one has loaded.
    @State private var pageAspect: Double?
    @State private var readerSize: CGSize = .zero
    @AppStorage("comic.outlineBoxes") private var outlineBoxes = false
    @State private var pages: [ComicPage] = []
    @State private var sha = ""
    @State private var index = 0
    @State private var rightToLeft = false
    @State private var message: String?
    @State private var showsChrome = true
    @State private var scrolledPage: Int?
    @State private var isLocal = false
    @State private var textLayer: TextLayer?
    @State private var lookup: TextLookup?
    @State private var pageFrames: [Int: CGRect] = [:]
    @State private var zoom: CGFloat = 1
    @State private var zoomBase: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var panBase: CGSize = .zero
    @FocusState private var focused: Bool

    private static let space = "comic-reader"
    private static let zoomRange: ClosedRange<CGFloat> = 1...4

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // The art is never tinted; the space around it wears the reader theme.
                theme.page.ignoresSafeArea()
                if pages.isEmpty {
                    if let message { Text(message).foregroundStyle(.secondary) } else { LoadingView(title: "Opening \(item.title)") }
                } else if layout == .scroll {
                    scrollReader(width: geo.size.width)
                } else {
                    pagedReader(size: geo.size)
                }
                textOverlay(size: geo.size)
            }
            .onAppear { readerSize = geo.size }
            .onChange(of: geo.size) { readerSize = geo.size }
            .coordinateSpace(.named(Self.space))
            .onPreferenceChange(PageFramesKey.self) { pageFrames = $0 }
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .named(Self.space)) { click($0, width: geo.size.width) }
            .gesture(MagnifyGesture()
                .onChanged { setZoom(zoomBase * $0.magnification, in: geo.size) }
                .onEnded { _ in zoomBase = zoom })
            .simultaneousGesture(DragGesture(minimumDistance: 4)
                .onChanged { value in
                    guard zoom > 1, layout != .scroll else { return }
                    pan = clampedPan(CGSize(width: panBase.width + value.translation.width,
                                            height: panBase.height + value.translation.height), in: geo.size)
                }
                .onEnded { _ in panBase = pan })
        }
        .overlay(alignment: .bottom) { if showsChrome && !pages.isEmpty { chrome } }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { turn(rightToLeft ? 1 : -1); return .handled }
        .onKeyPress(.rightArrow) { turn(rightToLeft ? -1 : 1); return .handled }
        .onKeyPress(.space) { turn(1); return .handled }
        .onKeyPress(.home) { go(to: 0); return .handled }
        .onKeyPress(.end) { go(to: pages.count - 1); return .handled }
        .onKeyPress(.escape) {
            guard lookup != nil else { return .ignored }
            lookup = nil
            return .handled
        }
        .toolbar {
            Menu {
                ReaderThemePicker()
                Picker("Layout", selection: $layout) { ForEach(PageLayout.allCases) { Text($0.rawValue).tag($0) } }
                if layout == .page && pagesRule.canShowTwo { PagesPicker(pages: $pagesChoice) }
                Toggle("Right to Left", isOn: $rightToLeft)
            } label: { Label("Display", systemImage: "textformat.size") }
            .help("Theme, layout, pages and direction")
            if textLayer != nil {
                Toggle(isOn: $outlineBoxes) { Label("Outline Text Boxes", systemImage: "text.viewfinder") }
                    .help("Outline every OCR text box. Click a box to look it up.")
            }
            ControlGroup {
                Button { stepZoom(0.5) } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
                    .keyboardShortcut("=")
                Button { stepZoom(-0.5) } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
                    .keyboardShortcut("-")
                Button { resetZoom() } label: { Label("Actual Size", systemImage: "1.magnifyingglass") }
                    .keyboardShortcut("0")
            } label: { Label("Zoom", systemImage: "magnifyingglass") }
        }
        .task { await load() }
        .onAppear { focused = true }
        .onChange(of: index) {
            prefetch(); scheduleSave(); tracker?.touch()
            // A page turn closes the card; in scroll mode it stays while its page is on screen.
            if layout != .scroll { lookup = nil; pan = .zero; panBase = .zero }
        }
        .onChange(of: layout) { scheduleSave(); lookup = nil; resetZoom() }
        .onChange(of: pageFrames.keys.sorted()) { if let lookup, pageFrames[lookup.page] == nil { self.lookup = nil } }
        .onDisappear {
            Task { await save() }
            tracker?.stop()
            if isLocal { LocalComicArchives.shared.close(sha: sha) }
        }
    }

    // MARK: Paged

    private var pagesRule: ReaderPagesRule.Result {
        ReaderPagesRule.calculate(width: readerSize.width, height: readerSize.height, pageAspect: pageAspect, pages: pagesChoice)
    }

    private var spreads: [[Int]] {
        layout == .page && pagesRule.showsTwo ? comicSpreads(pageCount: pages.count) : pages.indices.map { [$0] }
    }

    private var currentSpread: [Int] {
        spreads.first { $0.contains(index) } ?? [index]
    }

    private func pagedReader(size: CGSize) -> some View {
        let shown = rightToLeft ? currentSpread.reversed() : currentSpread
        return HStack(spacing: 0) {
            ForEach(shown, id: \.self) { i in
                pageView(i)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: shown.count == 2 ? (i == shown.first ? .trailing : .leading) : .center)
            }
        }
        .frame(width: size.width, height: size.height)
        .scaleEffect(zoom)
        .offset(pan)
    }

    /// One page, reporting where it is drawn so clicks and outlines can find its text boxes.
    private func pageView(_ i: Int) -> some View {
        ComicPageImage(page: pages[i])
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: PageFramesKey.self, value: [i: proxy.frame(in: .named(Self.space))])
                }
            }
    }

    private func turn(_ delta: Int) {
        let all = spreads
        guard let at = all.firstIndex(where: { $0.contains(index) }) else { return }
        let next = min(max(at + delta, 0), all.count - 1)
        index = all[next].first ?? index
        scrolledPage = index
    }

    private func go(to page: Int) {
        guard !pages.isEmpty else { return }
        index = min(max(page, 0), pages.count - 1)
        scrolledPage = index
    }

    // MARK: Scroll

    private func scrollReader(width: CGFloat) -> some View {
        ScrollView(zoom > 1 ? [.vertical, .horizontal] : .vertical) {
            LazyVStack(spacing: 4) {
                ForEach(pages, id: \.number) { page in
                    pageView(page.number)
                        .frame(width: min(1100, width) * zoom)
                        .id(page.number)
                }
            }
            .scrollTargetLayout()
            .frame(minWidth: width)
        }
        .scrollPosition(id: $scrolledPage, anchor: .top)
        .onChange(of: scrolledPage) { _, new in if let new, new != index { index = new } }
        .onAppear { scrolledPage = index }
    }

    // MARK: Clicks, zoom and text lookup

    /// A click on a text box opens its lookup. With a card open, a miss only closes it.
    /// Otherwise the outer thirds turn pages and the middle shows or hides the controls.
    private func click(_ location: CGPoint, width: CGFloat) {
        if let hit = textHit(at: location) {
            lookup = hit
            return
        }
        if lookup != nil {
            lookup = nil
            return
        }
        guard layout != .scroll else { withAnimation { showsChrome.toggle() }; return }
        let x = location.x / max(width, 1)
        if x < 0.33 { turn(rightToLeft ? 1 : -1) }
        else if x > 0.67 { turn(rightToLeft ? -1 : 1) }
        else { withAnimation { showsChrome.toggle() } }
    }

    private func textHit(at location: CGPoint) -> TextLookup? {
        guard let textLayer else { return nil }
        for (pageIndex, frame) in pageFrames {
            guard let page = textLayer.page(pageIndex) else { continue }
            let drawn = PageGeometry.fitted(CGSize(width: page.width, height: page.height), in: frame)
            if let fraction = PageGeometry.fractions(of: location, in: drawn), let box = page.hitTest(fraction) {
                return TextLookup(page: pageIndex, box: box)
            }
        }
        return nil
    }

    private func drawnFrame(_ pageIndex: Int) -> (page: TextLayerPage, drawn: CGRect)? {
        guard let page = textLayer?.page(pageIndex), let frame = pageFrames[pageIndex] else { return nil }
        return (page, PageGeometry.fitted(CGSize(width: page.width, height: page.height), in: frame))
    }

    @ViewBuilder private func textOverlay(size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            if outlineBoxes {
                ForEach(pageFrames.keys.sorted(), id: \.self) { pageIndex in
                    if let frame = drawnFrame(pageIndex) {
                        ForEach(frame.page.boxes.indices, id: \.self) { i in
                            let rect = PageGeometry.rect(of: frame.page.boxes[i], on: frame.page, drawn: frame.drawn)
                            RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.gold.opacity(0.45), lineWidth: 1)
                                .frame(width: rect.width, height: rect.height)
                                .offset(x: rect.minX, y: rect.minY)
                        }
                    }
                }
            }
            if let lookup, let frame = drawnFrame(lookup.page), frame.page.boxes.indices.contains(lookup.box) {
                let page = frame.page
                let rect = PageGeometry.rect(of: page.boxes[lookup.box], on: page, drawn: frame.drawn)
                RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.gold, lineWidth: 2.5)
                    .frame(width: rect.width + 6, height: rect.height + 6)
                    .offset(x: rect.minX - 3, y: rect.minY - 3)
                let origin = TextLookupCard.origin(for: rect, in: size)
                TextLookupCard(page: page, boxIndex: lookup.box,
                               step: { delta in
                                   if let next = page.step(from: lookup.box, by: delta) {
                                       self.lookup = TextLookup(page: lookup.page, box: next)
                                   }
                               },
                               close: { self.lookup = nil })
                    .id("\(lookup.page)-\(lookup.box)")
                    .offset(x: origin.x, y: origin.y)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .allowsHitTesting(lookup != nil)
    }

    private func setZoom(_ value: CGFloat, in size: CGSize) {
        zoom = min(max(value, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        pan = clampedPan(pan, in: size)
        panBase = pan
    }

    private func stepZoom(_ delta: CGFloat) {
        zoom = min(max(zoom + delta, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        zoomBase = zoom
        if zoom == 1 { pan = .zero; panBase = .zero }
    }

    private func resetZoom() {
        zoom = 1; zoomBase = 1; pan = .zero; panBase = .zero
    }

    /// Keeps a zoomed page covering the window: pan at most half the overflow each way.
    private func clampedPan(_ value: CGSize, in size: CGSize) -> CGSize {
        let maxX = (zoom - 1) * size.width / 2, maxY = (zoom - 1) * size.height / 2
        return CGSize(width: min(max(value.width, -maxX), maxX), height: min(max(value.height, -maxY), maxY))
    }

    // MARK: Chrome

    private var chrome: some View {
        ReaderPlaceBar(value: index, last: pages.count - 1, rightToLeft: rightToLeft, offline: isLocal,
                       label: { "\(pageLabel(spreadOf($0))) / \(pages.count)" },
                       onCommit: { go(to: $0) })
            .padding(.bottom, 8)
    }

    private func spreadOf(_ page: Int) -> [Int] {
        layout == .scroll ? [page] : (spreads.first { $0.contains(page) } ?? [page])
    }

    // MARK: Loading and progress

    @State private var tracker: ActiveUseTracker?

    private func load() async {
        tracker = ActiveUseTracker(app: app, itemID: item.id, kind: .read)
        tracker?.start()
        app.recents.record(item.id)
        rightToLeft = item.media?.comic?.isRightToLeft ?? false
        do {
            let loaded: [ComicPage]
            if let local = app.offline.localPrimary(item), let file = item.primaryFile {
                // A verified offline CBZ reads in place, in the server's page order, with no network.
                let documentSha = file.sha256
                loaded = try await Task.detached { try LocalComicArchives.shared.register(sha: documentSha, url: local) }.value
                sha = documentSha.lowercased()
                isLocal = true
            } else {
                guard let client = app.client else { message = APIError.notConfigured.localizedDescription; return }
                let manifest = try await client.comicPages(item.id)
                sha = manifest.documentSha256
                // Streamed pages come as screen-sized JPEGs; originals stay for downloads.
                loaded = manifest.pages.sorted { $0.number < $1.number }.map { $0.screenSized(maxEdge: ComicPageImage.streamEdge) }
            }
            if let cached = TextLayerStore.cached(sha: sha) { textLayer = cached }
            await app.progress.pull()
            if let saved = app.progress.locator(itemID: item.id, kind: "comic", content: sha) {
                index = min(max(saved.page, 0), max(loaded.count - 1, 0))
                if let synced = ReaderSyncMode.read(saved.mode) { layout = synced }
                // A direction override made on any device carries over; empty means the comic's default.
                if saved.direction == "RTL" || ReaderSyncMode.forcesRightToLeft(saved.mode) { rightToLeft = true }
                else if saved.direction == "LTR" { rightToLeft = false }
            }
            scrolledPage = index
            pages = loaded
            prefetch()
            await learnPageShape()
            await refreshTextLayer()
        } catch {
            message = error.localizedDescription
        }
    }

    /// The comic's page shape, from the page being read, so Auto can choose one or two pages.
    private func learnPageShape() async {
        guard let loader = app.images, pages.indices.contains(index),
              let image = try? await loader.image(pages[index].url, maxPixel: ComicPageImage.maxPixel),
              image.size.height > 0 else { return }
        pageAspect = image.size.width / image.size.height
    }

    /// Refreshes the layer after pages are showing, so lookups never delay rendering.
    private func refreshTextLayer() async {
        guard let client = app.client, !sha.isEmpty else { return }
        switch await TextLayerStore.refresh(itemID: item.id, sha: sha, client: client) {
        case .updated(let layer): textLayer = layer
        case .removed: textLayer = nil; lookup = nil
        case .unchanged: break
        }
    }

    @State private var prefetchTask: Task<Void, Never>?

    /// Fetches pages in reading order, nearest first: the next ten, then two back. Each page turn
    /// replaces the plan; loads already under way finish and are shared by the image loader.
    private func prefetch() {
        guard let loader = app.images, !pages.isEmpty else { return }
        let maxPixel = ComicPageImage.maxPixel
        let order = (1...10).map { index + $0 } + [index - 1, index - 2]
        let urls = order.filter(pages.indices.contains).map { pages[$0].url }
        prefetchTask?.cancel()
        prefetchTask = Task.detached(priority: .utility) {
            for url in urls {
                guard !Task.isCancelled else { return }
                _ = try? await loader.image(url, maxPixel: maxPixel)
            }
        }
    }

    @State private var saveTask: Task<Void, Never>?

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await save()
        }
    }

    private func save() async {
        guard !sha.isEmpty, !pages.isEmpty else { return }
        let isDefault = rightToLeft == (item.media?.comic?.isRightToLeft ?? false)
        let locator = SyncLocator(page: index, fraction: 0, mode: ReaderSyncMode.write(layout),
                                  direction: isDefault ? "" : (rightToLeft ? "RTL" : "LTR"))
        await app.progress.save(itemID: item.id, kind: "comic", content: sha, locator: locator)
    }
}

struct ComicPageImage: View {
    let page: ComicPage
    static let maxPixel = 2800

    /// The page size to stream: this Mac's tallest screen in pixels plus a little headroom,
    /// capped at the decode size. About 1,800 px on a MacBook Air, which keeps pages near 1 MB.
    static var streamEdge: Int {
        let tallest = Platform.tallestScreenPixels
        return min(maxPixel, Int(tallest * 1.1))
    }

    var body: some View {
        RemoteImage(url: page.url, maxPixel: Self.maxPixel) {
            Color.black.aspectRatio(0.7, contentMode: .fit).overlay(ProgressView())
        }
    }
}
