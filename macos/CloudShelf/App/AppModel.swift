import Foundation
import Observation

@Observable
final class AppModel {
    private(set) var config: ServerConfig?
    private(set) var client: APIClient?
    private(set) var images: ImageLoader?

    private(set) var libraries: [Library] = []
    private(set) var catalogs: [String: LibraryCatalog] = [:]
    private(set) var itemsByID: [String: MediaItem] = [:]
    private(set) var isLoading = false
    var lastError: String?
    /// Width over height of artwork that has loaded, so cards match art without a package record.
    var artworkRatios: [URL: Double] = [:]

    let recents = RecentStore()
    let music = MusicPlayer()
    let watch = WatchStore()
    let games = GameLauncher()
    let progress = ProgressSync()
    let activity = ActivityStore()
    let annotations = AnnotationStore()
    let offline = OfflineStore()
    let saves = GameSaveStore(device: ProgressSync.deviceID)
    let widgets = WidgetPublisher()

    /// `loadSaved: false` starts with no server and no cached catalog, for tests that must stay offline.
    init(loadSaved: Bool = true) {
        if loadSaved, let saved = ServerConfig.load() { apply(saved) }
        if loadSaved, let cached = CatalogCache.load() { install(cached) }
        offline.app = self
        widgets.app = self
        saves.client = { [weak self] in self?.client }
        music.app = self
        watch.app = self
        games.app = self
        progress.app = self
        activity.app = self
        annotations.app = self
        music.tracker.app = self
    }

    var isConfigured: Bool { client != nil }

    func apply(_ config: ServerConfig) {
        self.config = config
        let client = APIClient(config: config)
        self.client = client
        images = ImageLoader(client: client)
    }

    func updateConfig(_ config: ServerConfig) throws {
        try config.save()
        apply(config)
        Task { await refresh() }
    }

    func refresh() async {
        guard let client else { lastError = APIError.notConfigured.localizedDescription; return }
        isLoading = true
        defer { isLoading = false }
        do {
            let libs = try await client.libraries()
            var next: [String: LibraryCatalog] = [:]
            try await withThrowingTaskGroup(of: LibraryCatalog.self) { group in
                for lib in libs { group.addTask { try await client.catalog(lib.id) } }
                for try await catalog in group { next[catalog.library.id] = catalog }
            }
            let snapshot = CatalogCache.Snapshot(libraries: libs, catalogs: next)
            install(snapshot)
            try? CatalogCache.save(snapshot)
            lastError = nil
            await music.refreshState()
            await watch.refresh()
            await progress.pull()
            await activity.sync()
            widgets.schedule()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func install(_ snapshot: CatalogCache.Snapshot) {
        libraries = snapshot.libraries
        catalogs = snapshot.catalogs
        itemsByID = Dictionary(snapshot.catalogs.values.flatMap(\.items).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    func items(in libraryID: String) -> [MediaItem] {
        (catalogs[libraryID]?.items ?? []).sorted { $0.sortKey < $1.sortKey }
    }

    func items(of type: MediaType) -> [MediaItem] {
        libraries.filter { $0.type == type }.flatMap { items(in: $0.id) }
    }

    func item(_ id: String) -> MediaItem? { itemsByID[id] }

    func search(_ query: String) -> [MediaItem] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        return itemsByID.values.filter { item in
            [item.title, item.series, item.subtitle, item.media?.music?.album]
                .compactMap { $0?.lowercased() }
                .contains { $0.contains(q) }
        }
        .sorted { $0.sortKey < $1.sortKey }
    }
}

/// Items opened on this Mac, newest first, with the time of each open.
@Observable
final class RecentStore {
    private(set) var opens: [(id: String, at: Date)]
    private let key = "recentlyOpenedAt"

    init() {
        let saved = UserDefaults.standard.dictionary(forKey: key) as? [String: Double] ?? [:]
        opens = saved.map { ($0.key, Date(timeIntervalSince1970: $0.value)) }.sorted { $0.at > $1.at }
    }

    func record(_ id: String) {
        opens.removeAll { $0.id == id }
        opens.insert((id, Date()), at: 0)
        opens = Array(opens.prefix(50))
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: opens.map { ($0.id, $0.at.timeIntervalSince1970) }), forKey: key)
    }
}
