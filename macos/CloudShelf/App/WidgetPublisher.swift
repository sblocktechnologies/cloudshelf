import CryptoKit
import WidgetKit

/// Keeps the widgets' files current in the App Group container: the opened history with every
/// cover already drawn, and the playing track. The widgets never use the network.
///
/// A redraw follows Android's `RecentWidgetRenderer`: publish at once from the pictures already on
/// disk or a title card, then load each cover and publish again.
final class WidgetPublisher {
    /// Once the model is whole, the Now playing widget is made to match the player. A track left in
    /// the file by a process the system ended goes, as Android clears its widget when the service
    /// is destroyed. A queue the player brought back shows paused.
    weak var app: AppModel? {
        didSet {
            guard app != nil else { return }
            Task { [weak self] in self?.musicLaunched() }
        }
    }
    /// Where the files go. Tests point it at a folder of their own.
    /// Nil while the app hosts unit tests, which give it a folder of their own when they publish.
    /// On a Mac the first write to the shared container can wait on a permission prompt for ever.
    var container: URL? = NSClassFromString("XCTestCase") == nil ? WidgetSnapshot.container : nil
    var reload: (String?) -> Void = { kind in
        if let kind { WidgetCenter.shared.reloadTimelines(ofKind: kind) } else { WidgetCenter.shared.reloadAllTimelines() }
    }
    private var pending: Task<Void, Never>?
    private var music: MusicWidgetSnapshot?
    private var musicCoverURL: URL?
    private var musicRead = false
    /// Pixels per unit of Android's bitmaps: a widget cell on a dense screen is wider than 196 pixels.
    nonisolated static let scale: CGFloat = 2

    init() {
        #if os(iOS)
        // The two second wait may not end once the app is suspended, so a waiting redraw runs now.
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
        // The process is going: nothing plays after it, so the widget goes back to its empty text.
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.musicEnded() }
        }
        #endif
    }

    /// Coalesces bursts of opens and refreshes into one write.
    func schedule() {
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            pending = nil
            await publish()
        }
    }

    #if os(iOS)
    private func flush() {
        guard pending != nil else { return }
        pending?.cancel()
        pending = nil
        let background = UIApplication.shared.beginBackgroundTask(withName: "widgets")
        Task {
            await publish()
            UIApplication.shared.endBackgroundTask(background)
        }
    }
    #endif

    // MARK: Recently opened

    /// Writes the history's first eleven entries, as stored: single tracks and episodes, not albums or series.
    func publish() async {
        guard let app else { return }
        await publish(app: app, recents: app.recents)
    }

    func publish(app: AppModel, recents: RecentStore) async {
        guard let container else { return }
        let recent = Array(recents.entries.prefix(WidgetSnapshot.tallLimit))
        let entries = recent.map { item in
            // An entry from before titles were kept takes the catalog's.
            WidgetSnapshot.Entry(itemID: item.id, title: item.title == RecentlyOpened.untitled ? app.item(item.id)?.title ?? item.title : item.title)
        }
        Self.prune(container, keeping: entries)
        for (index, entry) in entries.enumerated() { Self.write(nil, for: entry, position: index, in: container, replacing: false) }
        Self.save(WidgetSnapshot(entries: entries, updated: Date()), in: container)
        reload(nil)

        guard let loader = app.images else { return }
        // The catalog's cover now, else the one kept with the entry. Six seconds each, as on Android.
        let sources = recent.map { app.item($0.id)?.cover ?? $0.coverUrl.flatMap(URL.init(string:)) }
        let covers = await withTaskGroup(of: (Int, CGImage?).self) { group in
            for (index, url) in sources.enumerated() {
                guard let url else { continue }
                group.addTask { (index, await Self.cover(url, loader: loader)) }
            }
            var found: [Int: CGImage] = [:]
            for await (index, image) in group { found[index] = image }
            return found
        }
        guard !covers.isEmpty, recents.entries.prefix(WidgetSnapshot.tallLimit).map(\.id) == recent.map(\.id) else { return }
        for (index, cover) in covers { Self.write(cover, for: entries[index], position: index, in: container, replacing: true) }
        Self.save(WidgetSnapshot(entries: entries, updated: Date()), in: container)
        reload(nil)
    }

    nonisolated private static func cover(_ url: URL, loader: ImageLoader) async -> CGImage? {
        await withTaskGroup(of: CGImage?.self) { group in
            group.addTask { try? await loader.image(url, maxPixel: Int(CGFloat(WidgetCoverRenderer.height) * scale)).platformCGImage }
            group.addTask { try? await Task.sleep(for: .seconds(6)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// Writes one entry's flat and tilted pictures. With no cover, a picture already there is kept
    /// and a missing one is made from the flat picture or the title card.
    nonisolated static func write(_ cover: CGImage?, for entry: WidgetSnapshot.Entry, position: Int, in container: URL, replacing: Bool) {
        let fm = FileManager.default
        let flat = container.appendingPathComponent(WidgetSnapshot.compactFolder).appendingPathComponent(entry.flatFile)
        let tilted = container.appendingPathComponent(WidgetSnapshot.gridFolder).appendingPathComponent(entry.tiltedFile(position: position))
        for folder in [flat, tilted] { try? fm.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true) }
        if let cover, replacing || !fm.fileExists(atPath: flat.path) {
            try? WidgetCoverRenderer.png(cover)?.write(to: flat, options: .atomic)
        } else if !fm.fileExists(atPath: flat.path), let card = WidgetCoverRenderer.titleCard(entry.title, scale: scale) {
            try? WidgetCoverRenderer.png(card)?.write(to: flat, options: .atomic)
        }
        guard replacing || !fm.fileExists(atPath: tilted.path) else { return }
        let source = cover ?? PlatformImage(contentsOfFile: flat.path)?.platformCGImage
        if let source, let drawn = WidgetCoverRenderer.render(source, position: position, scale: scale) {
            try? WidgetCoverRenderer.png(drawn)?.write(to: tilted, options: .atomic)
        }
    }

    /// Pictures of entries that are no longer shown are removed, so the container stays small.
    nonisolated static func prune(_ container: URL, keeping entries: [WidgetSnapshot.Entry]) {
        let keep = [WidgetSnapshot.compactFolder: Set(entries.map(\.flatFile)),
                    WidgetSnapshot.gridFolder: Set(entries.enumerated().map { $1.tiltedFile(position: $0) })]
        for (folder, names) in keep {
            let url = container.appendingPathComponent(folder)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? [] where !names.contains(name) {
                try? FileManager.default.removeItem(at: url.appendingPathComponent(name))
            }
        }
        // The folder of the widget before this one.
        let old = container.appendingPathComponent("covers")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: old.path)) ?? [] where name.hasSuffix(".png") {
            try? FileManager.default.removeItem(at: old.appendingPathComponent(name))
        }
    }

    nonisolated static func save(_ snapshot: WidgetSnapshot, in container: URL) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: container.appendingPathComponent(WidgetSnapshot.fileName), options: .atomic)
    }

    // MARK: Now playing

    /// What the file holds is read once, so the first change is compared with what the widget shows.
    func musicLaunched() {
        guard !musicRead, let container else { return }
        musicRead = true
        if music == nil { music = MusicWidgetSnapshot.load(from: container) }
        musicChanged()
    }

    /// The widget's empty state, whatever the player holds: the process is ending.
    func musicEnded() {
        guard let container else { return }
        musicCoverURL = nil
        writeMusic(nil, in: container)
    }

    /// The widget's Play or Pause. With nothing loaded, Play brings the saved queue back whatever
    /// its age and starts it, as Media3's playback resumption does on Android. The catalog is
    /// waited for first when the app was started for the button and has none yet.
    func musicToggle() async {
        guard let app else { return }
        guard app.music.current == nil else { return app.music.togglePlay() }
        if app.itemsByID.isEmpty { await app.refresh() }
        if app.music.resumeSavedQueue() { app.music.resume() }
    }

    /// Called by the player on every change. Writes only when the widget would look different.
    func musicChanged() {
        guard let app, let container else { return }
        let track = app.music.current
        var next = track.map { MusicWidgetSnapshot(title: $0.title, artist: $0.media?.music?.artist ?? "", playing: app.music.playWhenReady, coverFile: nil) }
        if track?.cover == musicCoverURL { next?.coverFile = music?.coverFile }
        guard next != music else { return }
        let coverChanged = track?.cover != musicCoverURL
        musicCoverURL = track?.cover
        writeMusic(next, in: container)
        guard coverChanged, let url = track?.cover, let loader = app.images else { return }
        Task {
            guard let image = try? await loader.image(url, maxPixel: 256).platformCGImage, musicCoverURL == url, var current = music,
                  let png = WidgetCoverRenderer.png(image) else { return }
            let folder = container.appendingPathComponent(MusicWidgetSnapshot.coverFolder)
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let name = WidgetSnapshot.fileKey(url.absoluteString) + ".png"
            try? png.write(to: folder.appendingPathComponent(name), options: .atomic)
            current.coverFile = name
            writeMusic(current, in: container)
        }
    }

    private func writeMusic(_ snapshot: MusicWidgetSnapshot?, in container: URL) {
        music = snapshot
        let file = container.appendingPathComponent(MusicWidgetSnapshot.fileName)
        if let snapshot, let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: file, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: file)
        }
        reload(MusicWidgetSnapshot.kind)
    }
}
