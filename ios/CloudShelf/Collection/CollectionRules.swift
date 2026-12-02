import Foundation
import Observation

/// How a collection's objects are laid out (`LibraryLayout` on Android).
nonisolated enum LibraryLayout: String, CaseIterable, Sendable {
    case covers, spines, details
}

/// The rules of the Collections, collection and Search screens that are not the shelf's own
/// (`CollectionScreens.kt`, `MediaPresentation.kt`, `MediaCards.kt`).
nonisolated enum CollectionRules {
    /// The plural name on a kind pill and under a collection's name.
    static func kindName(_ kind: ShelfKind) -> String {
        switch kind {
        case .game: "Games"
        case .comic: "Comics"
        case .book: "Books"
        case .movie: "Movies"
        case .anime: "Anime"
        case .music: "Music"
        case .notebook: "Notebooks"
        case .unknown: "Other"
        }
    }

    /// The server's kind names are the shelf's own.
    static func kind(of type: MediaType) -> ShelfKind { ShelfKind(rawValue: type.rawValue) ?? .unknown }

    /// An SF Symbol for a kind pill. Nil kind is All.
    static func kindSymbol(_ kind: ShelfKind?) -> String {
        switch kind {
        case .game: "gamecontroller"
        case .movie, .anime: "film"
        case .music: "music.note.list"
        case .book, .comic: "book"
        default: "square.grid.2x2"
        }
    }

    static func defaultLayout(_ kind: ShelfKind) -> LibraryLayout { kind == .music ? .spines : .covers }

    /// The kinds present, in the order they first appear.
    static func availableKinds(_ items: [ShelfItem]) -> [ShelfKind] {
        var seen = Set<ShelfKind>()
        return items.compactMap { seen.insert($0.kind).inserted ? $0.kind : nil }
    }

    /// The count beside a shelf's title: "N pieces", "N albums" for music, and for a comic
    /// collection with series "N pieces · M series".
    static func shelfSubtitle(kind: ShelfKind, _ collection: [ShelfItem]) -> String {
        let noun = kind == .music ? "album" : "piece"
        let count = "\(collection.count) \(collection.count == 1 ? noun : noun + "s")"
        let series = Set(collection.compactMap { item -> String? in
            if case .comic(let d) = item.details { return d.series }
            return nil
        }).count
        return kind == .comic && series > 0 ? "\(count) · \(series) series" : count
    }

    static func recentSubtitle(_ recent: [ShelfItem]) -> String { "\(recent.count) recently opened" }
    static func recentlyAddedSubtitle(_ added: [ShelfItem]) -> String { "\(added.count) newest in the catalog" }

    /// "X of Y editions", or albums in a music collection.
    static func countLine(visible: Int, all: Int, kind: ShelfKind) -> String {
        "\(visible) of \(all) \(kind == .music ? "albums" : "editions")"
    }

    /// The line under the toolbar while Offline is on.
    static func offlineSummary(editions: Int, bytes: Int64) -> String {
        editions == 0
            ? "Nothing is downloaded yet. Download an item from its details screen to keep it on this device."
            : "Available without a connection: \(editions) \(editions == 1 ? "edition" : "editions") · \(formatBytes(bytes))"
    }

    /// One decimal on 1024 steps. The details page has its own format.
    static func formatBytes(_ bytes: Int64) -> String {
        let value = Double(bytes)
        if bytes >= 1_073_741_824 { return String(format: "%.1f GB", value / 1_073_741_824) }
        if bytes >= 1_048_576 { return String(format: "%.1f MB", value / 1_048_576) }
        if bytes >= 1024 { return String(format: "%.1f KB", value / 1024) }
        return "\(bytes) B"
    }

    // MARK: Cover shelf sizes

    /// The width of a reference 140 mm book on a cover shelf.
    static func coverBaseWidth(width: Double) -> Double { width < 600 ? 64 : width < 840 ? 78 : 86 }
    static func coverStageHeight(width: Double) -> Double { width < 600 ? 104 : 144 }
    static func coverSpacing(width: Double) -> Double { width < 600 ? 8 : 12 }
    static let coverHeadroom = 10.0
    static let coverWidthFraction = 0.94
    static let coverInset = 6.0
    static let selectedCoverScale = 1.065

    static func shelfObjectWidth(widthMm: Double, base: Double) -> Double { base * widthMm / 140 }

    /// A row of wide packages (CD cases, cartons) would stand far below the stage. Such a row grows
    /// until its tallest object fills the stage. A row whose tallest object already reaches three
    /// quarters of it keeps its physical scale. `objects` are each card's width and face ratio.
    static func coverShelfScale(_ objects: [(width: Double, ratio: Double)], stageHeight: Double) -> Double {
        let tallest = objects.map { (object: $0, height: ($0.width - coverInset) * coverWidthFraction / $0.ratio) }.max { $0.height < $1.height }
        guard let tallest, tallest.height > 0, tallest.height < stageHeight * 0.75 else { return 1 }
        return (stageHeight * tallest.object.ratio / coverWidthFraction + coverInset) / tallest.object.width
    }

    /// The space under a cover row: titles show only for music.
    static func coverMetadataHeight(showsMusic: Bool, compact: Bool, fontScale: Double) -> Double {
        showsMusic ? (compact ? 48 : 52) * max(fontScale, 1) + 18 : 18
    }

    // MARK: Grid and rows

    static func gridCell(width: Double) -> Double { width < 600 ? 104 : width < 840 ? 128 : 140 }
    static func gridSpacing(width: Double) -> Double { width < 600 ? 8 : 14 }

    /// Fits every package ratio inside the details row's 58 point stage.
    static func detailThumbnail(ratio: Double, maxSize: Double = 58) -> (width: Double, height: Double) {
        ratio >= 1 ? (maxSize, maxSize / ratio) : (maxSize * ratio, maxSize)
    }

    /// What VoiceOver says for a card: its description, and when selected what a second activation does.
    static func spokenLabel(_ item: ShelfItem, selected: Bool) -> String {
        let base = ShelfRules.cardDescription(item)
        return selected ? "\(base), selected, \(ShelfRules.selectedActionDescription(item))" : base
    }
}

/// What the Collections screen and each collection's screen remember. Android keeps these in each
/// screen's back stack entry, so they last while the screen is in a stack and no longer: a
/// collection opened again starts with an empty search field. `keep` applies that rule.
@Observable
final class CollectionsModel {
    /// The kind filter of Collections. Nil is All.
    var selectedKind: ShelfKind?
    /// Spines or Covers, for every shelf of Collections at once.
    var layout = LibraryLayout.spines
    var offlineOnly = false
    let selection = ShelfSelectionState()

    private var libraryLayouts: [String: LibraryLayout] = [:]
    private var librarySearches: [String: String] = [:]
    private var libraryOffline: Set<String> = []
    @ObservationIgnored private var librarySelections: [String: ShelfSelectionState] = [:]

    func layout(for library: Library) -> LibraryLayout {
        libraryLayouts[library.id] ?? CollectionRules.defaultLayout(CollectionRules.kind(of: library.type))
    }

    func setLayout(_ layout: LibraryLayout, for library: Library) { libraryLayouts[library.id] = layout }

    func search(for libraryID: String) -> String { librarySearches[libraryID] ?? "" }
    func setSearch(_ text: String, for libraryID: String) { librarySearches[libraryID] = text }

    func offlineOnly(for libraryID: String) -> Bool { libraryOffline.contains(libraryID) }
    func setOfflineOnly(_ on: Bool, for libraryID: String) {
        if on { libraryOffline.insert(libraryID) } else { libraryOffline.remove(libraryID) }
    }

    func selection(for libraryID: String) -> ShelfSelectionState {
        if let existing = librarySelections[libraryID] { return existing }
        let made = ShelfSelectionState()
        librarySelections[libraryID] = made
        return made
    }

    /// Forgets the choices of every screen that has left the stacks. `live` is `ShellRouter.liveRoutes`.
    func keep(_ live: Set<Route>) {
        if !live.contains(.collections) {
            if selectedKind != nil { selectedKind = nil }
            if layout != .spines { layout = .spines }
            if offlineOnly { offlineOnly = false }
            if !selection.isEmpty { selection.clear() }
        }
        let open = Set(live.compactMap { route -> String? in
            if case .library(let id) = route { return id }
            return nil
        })
        if libraryLayouts.keys.contains(where: { !open.contains($0) }) { libraryLayouts = libraryLayouts.filter { open.contains($0.key) } }
        if librarySearches.keys.contains(where: { !open.contains($0) }) { librarySearches = librarySearches.filter { open.contains($0.key) } }
        if !libraryOffline.isSubset(of: open) { libraryOffline.formIntersection(open) }
        librarySelections = librarySelections.filter { open.contains($0.key) }
    }
}
