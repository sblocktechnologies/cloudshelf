import Foundation
import Observation
import SwiftUI

// The seam between the shared catalog, downloads and players and the iOS shelf and details
// page. Everything the shelf knows about an item comes through here, as a `ShelfItem`.

extension ShelfItem {
    /// The shared catalog item as the shelf sees it. `local` says a verified copy of all its
    /// files is on the device.
    init(_ item: MediaItem, state: ShelfDownloadState = .remote, progress: Double = 0, error: String? = nil, local: Bool = false) {
        let kind = ShelfKind(rawValue: item.type.rawValue) ?? .unknown
        let media = item.media
        var details = ShelfDetails.unknown
        switch kind {
        case .game:
            let game = media?.game
            details = .game(.init(platformId: game?.platformId ?? "", platformName: game?.platformName ?? "Game",
                                  launchType: game?.launch?.type ?? "", language: game?.language))
        case .comic:
            let c = media?.comic
            details = .comic(.init(series: c?.series ?? item.series, number: c?.number, volume: c?.volume, publisher: c?.publisher,
                                   year: c?.year, pageCount: c?.pageCount, readingDirection: c?.readingDirection,
                                   genres: c?.genres ?? [], language: c?.language))
        case .book:
            let b = media?.book
            details = .book(.init(author: b?.author, series: b?.series ?? item.series, number: b?.number, publisher: b?.publisher,
                                  published: b?.published, language: b?.language, isbn: b?.isbn, genres: b?.genres ?? [],
                                  pageCount: b?.pageCount))
        case .music:
            if let m = media?.music, let albumId = m.albumId {
                details = .music(.init(artist: m.artist ?? "", artistId: m.artistId ?? "", album: m.album ?? item.title,
                                       albumSort: m.albumSort, albumId: albumId, albumArtist: m.albumArtist,
                                       trackNumber: m.trackNumber, discNumber: m.discNumber, discTotal: m.discTotal, year: m.year, date: m.date,
                                       genres: m.genres ?? [], durationSeconds: m.durationSeconds, codec: m.codec))
            }
        case .anime:
            if let a = media?.anime, let seriesId = a.seriesId {
                details = .anime(.init(series: a.series ?? item.series ?? item.title, seriesId: seriesId, season: a.season ?? 1,
                                       episode: a.episode ?? 0, episodeTitle: a.episodeTitle, year: a.year,
                                       durationSeconds: a.durationSeconds, container: a.container, videoCodec: a.videoCodec,
                                       audioLanguages: a.audioLanguages, subtitleLanguages: a.subtitleLanguages))
            }
        case .notebook:
            if let n = media?.notebook {
                details = .notebook(.init(description: n.description, coverColor: n.coverColor ?? "", coverStyle: n.coverStyle ?? "",
                                          bindingStyle: n.bindingStyle ?? "", pageWidthMm: n.pageWidthMm, pageHeightMm: n.pageHeightMm,
                                          paperStyle: n.paperStyle ?? "", pageCount: n.pageCount))
            }
        case .movie:
            // Android's catalog gives a movie no year and no length.
            details = .movie(.init(year: nil, durationSeconds: nil))
        case .unknown:
            break
        }
        self.init(id: item.id, libraryId: item.libraryId, kind: kind, title: item.title, sortTitle: item.sortTitle ?? item.title,
                  summary: item.summary, description: item.description, artwork: item.assets ?? [:],
                  files: item.files.sorted { $0.order < $1.order }.map {
                      ShelfFile(id: $0.id, role: $0.role, order: $0.order, name: $0.name, mediaType: $0.mediaType, size: $0.size,
                                sha256: $0.sha256, isLocal: local)
                  },
                  details: details, downloadState: state, downloadProgress: progress, downloadError: error,
                  packageRecord: nil,
                  addedAt: item.addedDate.map { Int64($0.timeIntervalSince1970 * 1000) })
        packageRecord = Self.packageRecord(item.package, identity: editionIdentity)
    }

    /// The server's package record. The catalog decoder already refuses one without an edition identity.
    private static func packageRecord(_ info: PackageInfo?, identity: String) -> PackageRecord? {
        guard let info, let format = info.format, let width = info.widthMm, let height = info.heightMm, let depth = info.depthMm
        else { return nil }
        func panel(_ bounds: PanelBounds?) -> PackagePanel {
            guard let bounds else { return .full }
            let panel = PackagePanel(left: bounds.left, top: bounds.top, right: bounds.right, bottom: bounds.bottom)
            return panel.isValid ? panel : .full
        }
        let kind = PhysicalPackageKind(rawValue: format) ?? .generic
        let fallback: PackageMaterial =
            kind.isPrint ? .paper : kind.isCarton ? .carton : kind.isJewelCase ? .clearPlastic
            : kind == .collectionSleeve ? .collection : .plastic
        let record = PackageRecord(editionIdentity: info.editionIdentity ?? identity, format: format, widthMm: width,
                                   heightMm: height, depthMm: depth,
                                   material: info.material.flatMap(PackageMaterial.init(rawValue:)) ?? fallback,
                                   provenance: PackageProvenance(name: info.provenance) ?? .estimated,
                                   source: info.source ?? PackageInfo.defaultSource, region: info.region,
                                   front: panel(info.front), spine: panel(info.spine), back: panel(info.back))
        return record.isValid ? record : nil
    }
}

/// The catalog as shelf items, kept current with downloads, the opened history and activity.
/// One per app: screens read its lists and never map the catalog themselves.
@Observable
final class ShelfStore {
    /// Every catalog item, libraries in server order, each in catalog order.
    private(set) var allItems: [ShelfItem] = []
    /// Every edition on the "All collections" shelf.
    private(set) var shelfItems: [ShelfItem] = []
    private(set) var recent: [ShelfItem] = []
    private(set) var recentlyAdded: [ShelfItem] = []
    /// When each item was last opened, in epoch milliseconds: the history behind `recent`.
    private(set) var lastOpened: [String: Int64] = [:]
    private(set) var libraries: [Library] = []
    private(set) var isLoading = false
    private(set) var isConfigured = false
    /// Goes up each time the lists are rebuilt, so views can cache what they derive from them.
    private(set) var version = 0

    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var pending = false
    @ObservationIgnored private var lastBuild = Date.distantPast
    @ObservationIgnored private var byID: [String: ShelfItem] = [:]
    @ObservationIgnored private var objectByMember: [String: ShelfItem] = [:]

    /// Starts following the app's catalog. Safe to call again.
    func attach(_ app: AppModel) {
        guard self.app !== app else { return }
        self.app = app
        rebuild()
    }

    /// The catalog item with this id, with its download state.
    func item(_ id: String) -> ShelfItem? { byID[id] }

    /// The shelf object an id stands for: the item itself, or the album or series of a track or episode.
    func shelfObject(_ id: String) -> ShelfItem? { objectByMember[id] }

    /// The tracks of an album or the episodes of a series, in catalog order. Other items give themselves.
    func members(of object: ShelfItem) -> [ShelfItem] {
        switch object.details {
        case .music(let d):
            allItems.filter {
                if case .music(let other) = $0.details { return $0.libraryId == object.libraryId && other.albumId == d.albumId }
                return false
            }
        case .anime(let d):
            allItems.filter {
                if case .anime(let other) = $0.details { return $0.libraryId == object.libraryId && other.seriesId == d.seriesId }
                return false
            }
        default: [object]
        }
    }

    /// Re-reads the opened history, as Android does when the screen resumes.
    func refreshRecent() { rebuild() }

    private func rebuild() {
        guard let app else { return }
        pending = false
        lastBuild = Date()
        withObservationTracking {
            build(app)
        } onChange: { [weak self] in
            Task { @MainActor in self?.schedule() }
        }
    }

    /// Downloads report progress many times a second. The lists are rebuilt at most five times.
    private func schedule() {
        guard !pending else { return }
        pending = true
        let wait = max(0, 0.2 - Date().timeIntervalSince(lastBuild))
        Task { @MainActor [weak self] in
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            self?.rebuild()
        }
    }

    private func build(_ app: AppModel) {
        let offline = app.offline
        let transfers = offline.transfers
        let touched = Set(offline.downloadedIDs()).union(offline.pendingIDs()).union(Self.folders(offline.root))
        var items: [ShelfItem] = []
        var seen = Set<String>()
        let ordered = app.libraries.map(\.id) + app.catalogs.keys.filter { id in !app.libraries.contains { $0.id == id } }.sorted()
        for libraryID in ordered {
            for item in app.catalogs[libraryID]?.items ?? [] where seen.insert(item.id).inserted {
                // Most items have nothing on the device: only those with a transfer or a folder are asked about.
                guard transfers[item.id] != nil || touched.contains(item.id) else {
                    items.append(ShelfItem(item))
                    continue
                }
                let state = ShelfDownloadState(offline.downloadState(item))
                var mapped = ShelfItem(item, state: state, progress: state == .cached ? 1 : offline.progress(item),
                                       error: offline.error(item), local: state == .cached)
                if state != .cached {
                    let local = Set(item.files.filter { offline.isLocal($0, of: item) }.map(\.id))
                    if !local.isEmpty { mapped.files = mapped.files.map { var file = $0; file.isLocal = local.contains($0.id); return file } }
                }
                items.append(mapped)
            }
        }
        var lastOpened: [String: Int64] = [:]
        for open in app.recents.opens {
            lastOpened[open.id] = max(lastOpened[open.id] ?? .min, Int64(open.at.timeIntervalSince1970 * 1000))
        }
        for session in app.activity.visible {
            lastOpened[session.itemId] = max(lastOpened[session.itemId] ?? .min, Int64(session.startedAt.timeIntervalSince1970 * 1000))
        }

        let shelf = ShelfRules.allCollectionShelfItems(libraryIDs: app.libraries.map(\.id), items: items)
        var objects: [String: ShelfItem] = [:]
        var groups: [String: ShelfItem] = [:]
        for object in shelf {
            objects[object.id] = object
            switch object.details {
            case .music(let d): groups["music:\(object.libraryId):\(d.albumId)"] = object
            case .anime(let d): groups["anime:\(object.libraryId):\(d.seriesId)"] = object
            default: break
            }
        }
        for item in items {
            switch item.details {
            case .music(let d): objects[item.id] = groups["music:\(item.libraryId):\(d.albumId)"]
            case .anime(let d): objects[item.id] = groups["anime:\(item.libraryId):\(d.seriesId)"]
            default: break
            }
        }

        allItems = items
        byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        objectByMember = objects
        shelfItems = shelf
        self.lastOpened = lastOpened
        recent = ShelfRules.recentlyOpened(lastOpened: lastOpened, items: items)
        recentlyAdded = ShelfRules.recentlyAdded(items)
        libraries = app.libraries
        isLoading = app.isLoading
        isConfigured = app.isConfigured
        version += 1
    }
}

extension ShelfStore {
    /// Item folders in the offline store, whatever state they are in.
    fileprivate static func folders(_ root: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
    }
}

extension ShelfDownloadState {
    init(_ state: DownloadState) {
        switch state {
        case .remote: self = .remote
        case .queued: self = .queued
        case .downloading: self = .downloading
        case .verifying: self = .verifying
        case .cached: self = .cached
        case .stale: self = .stale
        case .error: self = .error
        }
    }
}

/// What a shelf can start for an item. Details stays with each screen.
struct ShelfActions {
    var open: (ShelfItem) -> Void = { _ in }
    var download: (ShelfItem) -> Void = { _ in }

    /// The filled button's action, and so what a tap on a selected item does.
    func runPrimary(_ item: ShelfItem, details: (ShelfItem) -> Void) {
        switch ShelfRules.primary(item) {
        case .none: break
        case .download: download(item)
        case .open: open(item)
        case .details: details(item)
        }
    }
}

extension EnvironmentValues {
    /// The open and download actions for every shelf. The root of the app sets them once.
    @Entry var shelfActions = ShelfActions()
    /// The catalog as shelf items. The root of the app makes one and attaches it.
    @Entry var shelfStore = ShelfStore()
}

/// A short message at the foot of the screen, where Android shows a snackbar.
@Observable
final class ShelfMessages {
    static let shared = ShelfMessages()
    private(set) var text: String?
    @ObservationIgnored private var clear: Task<Void, Never>?

    func show(_ message: String) {
        text = message
        clear?.cancel()
        clear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { self?.text = nil }
        }
    }
}

extension AppModel {
    /// Opens a shelf object the way Android's `openFromShelf` does.
    func openFromShelf(_ object: ShelfItem, store: ShelfStore, openWindow: OpenWindowAction) {
        guard ShelfRules.canOpen(object) else {
            ShelfMessages.shared.show("Open More details for available actions")
            return
        }
        switch object.kind {
        case .game:
            // The launcher records the open once the game has started, and shows its own errors.
            guard let item = item(object.id) else { return }
            Task { await games.launch(item) }
        case .comic, .book, .unknown:
            guard ShelfRules.canRead(object), item(object.id) != nil else {
                ShelfMessages.shared.show("This format cannot be read here yet")
                return
            }
            recents.record(object.id)
            widgets.schedule()
            showReader(object.id, openWindow: openWindow)
        case .music:
            // The album's tracks in disc and track order, from the first.
            let tracks = ShelfRules.orderedAlbumTracks(store.members(of: object)).compactMap { item($0.id) }
            // The player decides: the queued album toggles, anything else replaces the queue and records the open.
            guard !tracks.isEmpty else { return }
            music.playCollection(tracks, startID: tracks.contains { $0.id == object.id } ? object.id : nil)
        case .anime:
            // The box's own episode, which is the first with a cover. The player queues the whole series.
            guard let start = ShelfRules.seriesStart(object, episodes: store.members(of: object)).flatMap({ item($0.id) }) else { return }
            open(start, openWindow: openWindow)
        case .notebook:
            guard let item = item(object.id) else { return }
            open(item, openWindow: openWindow)
        case .movie:
            ShelfMessages.shared.show("Playback is not available for this item")
        }
    }

    /// Downloads a game into the app's own storage. There is no folder to choose on iOS.
    func downloadFromShelf(_ object: ShelfItem) {
        guard let item = item(object.id) else { return }
        offline.enqueue([item])
    }

    func shelfActions(store: ShelfStore, openWindow: OpenWindowAction) -> ShelfActions {
        ShelfActions(open: { [weak self] in self?.openFromShelf($0, store: store, openWindow: openWindow) },
                     download: { [weak self] in self?.downloadFromShelf($0) })
    }
}
