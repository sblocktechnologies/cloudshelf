import SwiftUI

enum Theme {
    static let shelf = Color(red: 0.24, green: 0.17, blue: 0.11)
    #if os(macOS)
    static let background = Color(red: 0.07, green: 0.07, blue: 0.08)
    static let gold = Color(red: 0.86, green: 0.69, blue: 0.32)
    static let offline = Color(red: 0.36, green: 0.78, blue: 0.45)
    #else
    // On iOS every screen wears the app theme, as on Android: the page, the selection edge and
    // the on-device mark come from the current scheme.
    static var background: Color { AppThemeStore.shared.colors.background }
    static var gold: Color { AppThemeStore.shared.colors.primary }
    static var offline: Color { AppThemeStore.shared.colors.tertiary }
    #endif
}

/// One object on a shelf: a single item, or a grouped album or series.
enum ShelfEntry: Hashable, Identifiable {
    case item(MediaItem)
    case album(AlbumRef)
    case series(SeriesRef)

    /// The media type the entry belongs to, for per-type shelf quotas.
    var kindKey: String {
        switch self {
        case .item(let i): "\(i.type)"
        case .album: "music"
        case .series: "anime"
        }
    }

    var id: String {
        switch self {
        case .item(let i): "item:\(i.id)"
        case .album(let a): "album:\(a.id)"
        case .series(let s): "series:\(s.id)"
        }
    }

    var title: String {
        switch self {
        case .item(let i): i.title
        case .album(let a): a.title
        case .series(let s): s.title
        }
    }

    var subtitle: String? {
        switch self {
        case .item(let i): i.subtitle
        case .album(let a): a.artist
        case .series(let s): s.year.map(String.init)
        }
    }

    var cover: URL? {
        switch self {
        case .item(let i): i.cover
        case .album(let a): a.cover
        case .series(let s): s.cover
        }
    }

    var aspectRatio: Double {
        switch self {
        case .item(let i): i.aspectRatio
        case .album: 1
        case .series(let s): s.aspectRatio
        }
    }

    var spine: URL? {
        switch self {
        case .item(let i): i.spine
        case .album(let a): a.spine
        case .series(let s): s.spine
        }
    }

    var spinePanel: PanelBounds? {
        switch self {
        case .item(let i): i.package?.spine
        case .album(let a): a.spinePanel
        case .series(let s): s.spinePanel
        }
    }

    var size: PhysicalSize {
        switch self {
        case .item(let i): PhysicalSize.of(i)
        case .album(let a): a.size
        case .series(let s): s.size
        }
    }

    /// The value a NavigationLink pushes to show this object's detail page.
    var navigationValue: AnyHashable {
        switch self {
        case .item(let i): i
        case .album(let a): a
        case .series(let s): s
        }
    }
}

/// A cover drawn as a physical object: never stretched, with a lit edge and a soft shadow.
struct MediaCard: View {
    let entry: ShelfEntry
    var height: CGFloat = 220
    var showsTitle = true

    @Environment(AppModel.self) private var app
    @State private var hovering = false

    /// A declared package wins; otherwise the loaded art decides, clamped to sane shapes.
    private var ratio: Double {
        if case .item(let item) = entry, item.package?.widthMm != nil { return entry.aspectRatio }
        if let url = entry.cover, let loaded = app.artworkRatios[url] { return min(max(loaded, 0.5), 1.6) }
        return entry.aspectRatio
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverArt(url: entry.cover, title: entry.title, aspectRatio: ratio, maxPixel: Int(height * 2))
                .frame(height: height)
                .scaleEffect(hovering ? 1.04 : 1, anchor: .bottom)
                .shadow(color: .black.opacity(hovering ? 0.6 : 0.45), radius: hovering ? 14 : 8, y: hovering ? 8 : 5)
                .overlay(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 2).fill(hovering ? Theme.gold : .clear)
                        .frame(height: 3).offset(y: 8)
                }
                .overlay(alignment: .bottomTrailing) { OfflineDot(entry: entry).padding(6) }
            if showsTitle {
                Text(entry.title).font(.callout.weight(.medium)).lineLimit(1)
                if let subtitle = entry.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .frame(width: height * ratio)
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.spring(duration: 0.25)) { hovering = h } }
    }
}

struct CoverArt: View {
    let url: URL?
    let title: String
    let aspectRatio: Double
    var maxPixel: Int = 600

    var body: some View {
        RemoteImage(url: url, maxPixel: maxPixel) {
            GeneratedCover(title: title)
        }
        .aspectRatio(aspectRatio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(alignment: .leading) {
            // A narrow lit spine edge so flat art reads as an object.
            LinearGradient(colors: [.white.opacity(0.22), .black.opacity(0.25), .clear],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: 7)
                .clipShape(RoundedRectangle(cornerRadius: 3))
        }
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.white.opacity(0.08)))
    }
}

/// Title card used when an item has no usable cover.
struct GeneratedCover: View {
    let title: String

    var body: some View {
        let hue = Double(abs(title.hashValue % 360)) / 360
        ZStack {
            LinearGradient(colors: [Color(hue: hue, saturation: 0.45, brightness: 0.42),
                                    Color(hue: hue, saturation: 0.55, brightness: 0.22)],
                           startPoint: .top, endPoint: .bottom)
            Text(title)
                .font(.system(.headline, design: .serif))
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.9))
                .padding(10)
        }
    }
}

struct CoverGrid: View {
    let entries: [ShelfEntry]
    var cardHeight: CGFloat = 220

    init(items: [MediaItem], cardHeight: CGFloat = 220) {
        entries = items.map(ShelfEntry.item)
        self.cardHeight = cardHeight
    }

    init(entries: [ShelfEntry], cardHeight: CGFloat = 220) {
        self.entries = entries
        self.cardHeight = cardHeight
    }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: cardHeight * 0.72, maximum: cardHeight * 1.05), spacing: 24, alignment: .bottom)],
                  alignment: .leading, spacing: 28) {
            ForEach(entries) { entry in
                EntryLink(entry: entry) { MediaCard(entry: entry, height: cardHeight) }
            }
        }
    }
}

/// Click opens details. The context menu opens the content directly.
struct EntryLink<Label: View>: View {
    let entry: ShelfEntry
    @ViewBuilder var label: () -> Label
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        NavigationLink(value: entry.navigationValue) { label() }
            .buttonStyle(.plain)
            .contextMenu { EntryMenu(entry: entry) }
    }
}

/// The shared context menu for a shelf object: open it, and keep or drop an offline copy.
struct EntryMenu: View {
    let entry: ShelfEntry
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open") { app.open(entry, openWindow: openWindow) }
        let items = app.offlineItems(for: entry)
        if !items.isEmpty {
            let offline = app.offline
            switch offline.state(of: items) {
            case .all:
                Button("Remove Download", role: .destructive) { offline.remove(items) }
            case .some:
                Button("Download Remaining") { offline.enqueue(items) }
                Button("Remove Download", role: .destructive) { offline.remove(items) }
            case .none:
                if offline.isTransferring(items) {
                    Button("Cancel Download") { offline.cancel(items) }
                } else {
                    Button("Download") { offline.enqueue(items) }
                }
            }
        }
    }
}

extension AppModel {
    /// The catalog items behind a shelf object that can be kept on this Mac: the item itself,
    /// or every track of an album. Video streams only, so series have none.
    func offlineItems(for entry: ShelfEntry) -> [MediaItem] {
        switch entry {
        case .item(let item): item.supportsOffline ? [item] : []
        case .album(let album): tracks(for: album)
        case .series: []
        }
    }
}

/// Shows what is on this Mac: a green download badge when complete, a half badge when only some
/// tracks are, and a progress ring while downloading. Used on covers, spines and lists.
struct OfflineBadge: View {
    let items: [MediaItem]
    var size: CGFloat = 16
    @Environment(AppModel.self) private var app

    var body: some View {
        let offline = app.offline
        let transferring = items.compactMap { offline.transfers[$0.id] }
        Group {
            if !transferring.isEmpty || offline.isTransferring(items) {
                let done = Double(items.filter(offline.isDownloaded).count)
                let fraction = (done + transferring.reduce(0, +)) / Double(max(items.count, 1))
                ZStack {
                    Circle().stroke(.white.opacity(0.25), lineWidth: 2.5)
                    Circle().trim(from: 0, to: fraction).stroke(Theme.offline, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: size - 2, height: size - 2)
                .help("Downloading")
            } else {
                switch offline.state(of: items) {
                case .all:
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(.white, Theme.offline).help("On this \(Platform.device)")
                case .some:
                    Image(systemName: "circle.lefthalf.filled").foregroundStyle(Theme.offline).help("Partly on this \(Platform.device)")
                case .none:
                    EmptyView()
                }
            }
        }
        .font(.system(size: size))
        .background(Circle().fill(.black.opacity(0.55)).padding(-1.5).opacity(items.isEmpty ? 0 : 1))
    }
}

/// The badge for a shelf object.
struct OfflineDot: View {
    let entry: ShelfEntry
    @Environment(AppModel.self) private var app

    var body: some View {
        let items = app.offlineItems(for: entry)
        if !items.isEmpty && app.offline.state(of: items) != .none || app.offline.isTransferring(items) {
            OfflineBadge(items: items, size: 15)
        }
    }
}

/// A horizontal shelf of objects resting on a wooden ledge.
struct ShelfRow: View {
    let title: String
    let entries: [ShelfEntry]
    var height: CGFloat = 200

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title2.weight(.semibold)).padding(.horizontal, 24)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .bottom, spacing: 22) {
                    ForEach(entries) { entry in
                        EntryLink(entry: entry) { MediaCard(entry: entry, height: height) }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 14)
                .padding(.bottom, 6)
            }
            .scrollClipDisabled()
        }
    }
}

struct CoverGridScreen: View {
    let library: Library
    @Environment(AppModel.self) private var app

    var body: some View {
        ScrollView {
            CoverGrid(items: app.items(in: library.id))
                .padding(24)
        }
        .navigationTitle(library.name)
    }
}

enum HomeLayout: String, CaseIterable, Identifiable {
    case spines = "Spines", covers = "Covers"
    var id: String { rawValue }
}

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("home.layout") private var layout = HomeLayout.spines

    var body: some View {
        Group {
            switch layout {
            case .spines: SpineShelfView()
            case .covers: coverShelves
            }
        }
        .navigationTitle("Home")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Layout", selection: $layout) {
                    ForEach(HomeLayout.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
        }
        .overlay {
            if app.libraries.isEmpty && app.isLoading {
                LoadingView(title: "Loading your library").background(Theme.background)
            }
        }
    }

    private var coverShelves: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                if let error = app.lastError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 24)
                }
                let recent = app.recentEntries()
                if !recent.isEmpty {
                    ShelfRow(title: "Recently opened", entries: recent, height: 230)
                }
                let added = app.recentlyAddedEntries()
                if !added.isEmpty {
                    ShelfRow(title: "Recently added", entries: added, height: 230)
                }
                ForEach(app.libraries) { lib in
                    let entries = app.shelfEntries(for: lib)
                    if !entries.isEmpty {
                        ShelfRow(title: lib.name, entries: Array(entries.prefix(40)))
                    }
                }
            }
            .padding(.vertical, 24)
        }
    }
}

extension AppModel {
    /// Opens a shelf object directly: items open, albums play, and series resume the next episode.
    func open(_ entry: ShelfEntry, openWindow: OpenWindowAction) {
        switch entry {
        case .item(let item): open(item, openWindow: openWindow)
        case .album(let album): music.play(tracks(for: album))
        case .series(let series):
            if let next = nextEpisode(in: series) { open(next, openWindow: openWindow) }
        }
    }

    /// Shelf objects for a library: music groups into albums and video into series.
    func shelfEntries(for library: Library) -> [ShelfEntry] {
        switch library.type {
        case .music: albums(in: library.id).map(ShelfEntry.album)
        case .anime: seriesList(in: library.id).map(ShelfEntry.series)
        default: items(in: library.id).map(ShelfEntry.item)
        }
    }

    /// Recently opened shelf objects, newest first, matching Android's Recent shelf. An open is an
    /// entry in this Mac's history or the start of an activity session from any device. A track
    /// stands for its album and an episode for its series, and items gone from the catalog drop out.
    func recentEntries(limit: Int = 50) -> [ShelfEntry] {
        var lastOpened: [String: Date] = [:]
        for open in recents.opens { lastOpened[open.id] = max(lastOpened[open.id] ?? .distantPast, open.at) }
        for session in activity.visible { lastOpened[session.itemId] = max(lastOpened[session.itemId] ?? .distantPast, session.startedAt) }
        return newestShelfEntries(lastOpened, limit: limit)
    }

    /// The shelf objects that entered the catalog most recently, newest first, across every
    /// library, matching Android's Recently Added shelf. An album or series counts as added when
    /// its newest track or episode was, and a comic series is one object shown as its newest
    /// chapter. Each media type keeps its newest few objects so one large import cannot push the
    /// other types off the shelf. Items without a known added time are left out.
    func recentlyAddedEntries(limit: Int = 50, perKind: Int = 5) -> [ShelfEntry] {
        var added: [String: Date] = [:]
        var newestChapter: [String: (id: String, at: Date)] = [:]
        for (id, item) in itemsByID {
            guard let date = item.addedDate else { continue }
            if item.type == .comic, let series = item.media?.comic?.series ?? item.series, !series.isEmpty {
                let key = "\(item.libraryId)/\(series)"
                if (newestChapter[key]?.at ?? .distantPast) < date { newestChapter[key] = (id, date) }
            } else {
                added[id] = date
            }
        }
        for chapter in newestChapter.values { added[chapter.id] = chapter.at }
        return keepingNewestOfEachKind(newestShelfEntries(added, limit: .max), kind: \.kindKey, limit: limit, perKind: perKind)
    }

    /// Groups per-item times into shelf objects, keeping each object's newest time, newest first.
    private func newestShelfEntries(_ times: [String: Date], limit: Int) -> [ShelfEntry] {
        guard !times.isEmpty else { return [] }
        var albumsByID: [String: AlbumRef] = [:]
        var seriesByID: [String: SeriesRef] = [:]
        for lib in libraries where lib.type == .music { for a in albums(in: lib.id) { albumsByID[a.id] = a } }
        for lib in libraries where lib.type == .anime { for s in seriesList(in: lib.id) { seriesByID[s.id] = s } }
        var newest: [String: (entry: ShelfEntry, at: Date)] = [:]
        for (id, at) in times {
            guard let item = item(id) else { continue }
            let entry: ShelfEntry
            switch item.type {
            case .music:
                guard let album = albumsByID["\(item.libraryId)/\(item.media?.music?.albumId ?? "")"] else { continue }
                entry = .album(album)
            case .anime:
                guard let series = seriesByID["\(item.libraryId)/\(item.media?.anime?.seriesId ?? "")"] else { continue }
                entry = .series(series)
            default:
                entry = .item(item)
            }
            if (newest[entry.id]?.at ?? .distantPast) < at { newest[entry.id] = (entry, at) }
        }
        return newest.values
            .sorted { $0.at != $1.at ? $0.at > $1.at : $0.entry.title < $1.entry.title }
            .prefix(limit)
            .map(\.entry)
    }
}

/// Keeps `ranked` in order but guarantees each kind its first `perKind` entries within `limit`;
/// the remaining places go to the next entries in rank order.
func keepingNewestOfEachKind<T>(_ ranked: [T], kind: (T) -> String, limit: Int, perKind: Int) -> [T] {
    var seen: [String: Int] = [:]
    var reserved = Set<Int>()
    for (index, entry) in ranked.enumerated() {
        let count = seen[kind(entry), default: 0]
        if count < perKind { reserved.insert(index); seen[kind(entry)] = count + 1 }
    }
    reserved = Set(reserved.sorted().prefix(limit))
    var spare = limit - reserved.count
    return ranked.enumerated().compactMap { index, entry in
        if reserved.contains(index) { return entry }
        guard spare > 0 else { return nil }
        spare -= 1
        return entry
    }
}
