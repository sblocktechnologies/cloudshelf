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
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    /// Width over height of artwork that has loaded, so cards match art without a package record.
    var artworkRatios: [URL: Double] = [:]

    #if !os(macOS)
    /// What the iOS root view presents over the shelf. See `showReader` in `Core/Platform.swift`.
    var presentedReaderID: String?
    var showsNowPlaying = false
    #endif

    let recents = RecentStore()
    let music = MusicPlayer()
    let watch = WatchStore()
    let games = GameLauncher()
    let progress = ProgressSync()
    let activity = ActivityStore()
    let annotations = AnnotationStore()
    let offline = OfflineStore()
    /// Offline-first video watch state and notebook page drafts, for the video and notebook screens.
    let watchState = WatchStateStore()
    let notebookDrafts = NotebookDraftStore()
    let saves = GameSaveStore(device: ProgressSync.deviceID)
    let widgets = WidgetPublisher()

    /// `loadSaved: false` starts with no server and no cached catalog, for tests that must stay offline.
    init(loadSaved: Bool = true) {
        if loadSaved, let saved = ServerConfig.load() { apply(saved) }
        if loadSaved, let cached = CatalogCache.load() { install(cached) }
        offline.app = self
        widgets.app = self
        recents.describe = { [weak self] id in self?.item(id).map { ($0.title, $0.cover?.absoluteString) } }
        recents.onRecord = { [weak self] in self?.widgets.schedule() }
        #if !os(macOS)
        if loadSaved { DownloadNotifications.shared.attach(offline) }
        #endif
        // The Now playing widget's buttons. See `MusicWidgetViews.swift`.
        if loadSaved {
            MusicWidgetControl.handler = { [weak self] command in
                guard let music = self?.music else { return }
                switch command {
                case .previous: music.previous()
                case .toggle: await self?.widgets.musicToggle()
                case .next: music.next()
                }
            }
        }
        saves.client = { [weak self] in self?.client }
        music.app = self
        watch.app = self
        games.app = self
        progress.app = self
        activity.app = self
        annotations.app = self
        music.tracker.app = self
        watchState.client = { [weak self] in self?.client }
        watchState.itemExists = { [weak self] in self?.item($0) != nil }
        // Every local video checkpoint also goes to the `video` progress stream, as on Android.
        watchState.onLocal = { [weak self] row in
            self?.progress.saveInBackground(itemID: row.itemId, kind: "video", content: row.fileSha256.lowercased(),
                                            locator: SyncLocator(page: 0, fraction: 0, position: row.positionSeconds,
                                                                 duration: row.durationSeconds, completed: row.completed))
        }
        notebookDrafts.client = { [weak self] in self?.client }
        // Downloads that were queued or running when the app last stopped go on.
        if loadSaved, !needsServerSetup { offline.resume() }
    }

    var isConfigured: Bool { client != nil }

    /// Android's `needsServerSetup`: true until both a server address and an access token are saved.
    /// On iOS the address travels in a device backup and the token does not, so a restored device
    /// has a server and no token.
    var needsServerSetup: Bool {
        guard let config else { return true }
        return config.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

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

    /// Refreshes the catalog and then the synced state, with Android's rules.
    ///
    /// Every library the server lists is fetched whole. A library that answered is installed and
    /// saved even when another failed; only after all of them answered are libraries the server no
    /// longer lists removed and stale downloads cleaned up. The last saved catalog stays on screen
    /// throughout, so the shelf and downloaded items work with no connection. `silent` is for the
    /// refresh on returning to the app: no spinner, and a failure leaves `lastError` alone.
    func refresh(silent: Bool = false) async {
        guard let client else { if !silent { lastError = APIError.notConfigured.localizedDescription }; return }
        if let refreshing { await refreshing.value; return }
        if !silent { isLoading = true }
        let task = Task { await runRefresh(client, silent: silent) }
        refreshing = task
        await task.value
        refreshing = nil
        isLoading = false
    }

    private func runRefresh(_ client: APIClient, silent: Bool) async {
        do {
            let libs = try await client.libraries()
            var fetched: [String: LibraryCatalog] = [:]
            var failure: (any Error)?
            await withTaskGroup(of: Result<LibraryCatalog, any Error>.self) { group in
                for lib in libs { group.addTask { do { return .success(try await client.catalog(lib.id)) } catch { return .failure(error) } } }
                for await result in group {
                    switch result {
                    case .success(let catalog): fetched[catalog.library.id] = catalog
                    case .failure(let error): failure = failure ?? error
                    }
                }
            }
            let complete = failure == nil
            // Part-way: libraries that answered are updated and nothing is removed.
            let known = Set(libs.map(\.id))
            let snapshot = CatalogCache.Snapshot(
                libraries: complete ? libs : libs.filter { fetched[$0.id] != nil || catalogs[$0.id] != nil } + libraries.filter { !known.contains($0.id) },
                catalogs: complete ? fetched : catalogs.merging(fetched) { _, new in new })
            install(snapshot)
            try? CatalogCache.save(snapshot)
            if let failure { throw failure }
            lastError = nil
            offline.catalogChanged()
            offline.resume()
            // `-downloadItem ITEM_ID` queues one download once the catalog is here, for checks without taps.
            if let id = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["downloadItem"] as? String, let item = item(id) {
                offline.enqueue([item])
            }
            await music.refreshState()
            await watch.refresh()
            await notebookDrafts.retryDirtyDrafts()
            Task { await progress.refresh() }
            await activity.sync()
            widgets.schedule()
        } catch {
            if !silent || libraries.isEmpty { lastError = APIError.refreshText(error) }
            offline.resume()
            // Progress and activity sync do not wait on the catalog, as in Android's `onResume`.
            Task { await progress.refresh() }
            await activity.sync()
        }
    }

    /// What a failed refresh says. The rule is `APIError.refreshText`.
    nonisolated static func refreshMessage(_ error: any Error) -> String { APIError.refreshText(error) }

    func install(_ snapshot: CatalogCache.Snapshot) {
        libraries = snapshot.libraries.sortedByName()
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

/// Items opened on this device, newest first: Android's `RecentlyOpenedStore`. Each entry keeps
/// the title and cover of its item, for the widgets. Never synced.
@Observable
final class RecentStore {
    private(set) var entries: [RecentlyOpenedItem]
    /// The title and cover address of an item, from the catalog. Set by the app's model.
    @ObservationIgnored var describe: (String) -> (title: String, cover: String?)? = { _ in nil }
    /// Runs after every recorded open. The widgets redraw from it.
    @ObservationIgnored var onRecord: () -> Void = {}
    @ObservationIgnored private let defaults: UserDefaults
    /// Android's preferences file and key, joined.
    static let key = "recently_opened_widget.items"
    private static let oldKey = "recentlyOpenedAt"

    var opens: [(id: String, at: Date)] {
        entries.map { ($0.id, Date(timeIntervalSince1970: Double($0.openedAt) / 1000)) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let saved = defaults.string(forKey: Self.key) {
            entries = RecentlyOpened.decode(saved)
        } else {
            // Builds before the widgets kept only the time of each open.
            let old = defaults.dictionary(forKey: Self.oldKey) as? [String: Double] ?? [:]
            entries = RecentlyOpened.decode(RecentlyOpened.encode(old.map {
                RecentlyOpenedItem(id: $0.key, title: "", coverUrl: nil, openedAt: Int64($0.value * 1000))
            }.sorted { ($0.openedAt, $0.id) > ($1.openedAt, $1.id) }))
        }
    }

    func record(_ id: String, at date: Date = Date()) {
        let known = describe(id)
        let title = known?.title ?? entries.first { $0.id == id }?.title ?? ""
        entries = RecentlyOpened.update(entries, opened: RecentlyOpenedItem(
            id: id, title: title.isEmpty ? RecentlyOpened.untitled : title, coverUrl: known?.cover,
            openedAt: Int64((date.timeIntervalSince1970 * 1000).rounded())))
        defaults.set(RecentlyOpened.encode(entries), forKey: Self.key)
        onRecord()
    }
}
