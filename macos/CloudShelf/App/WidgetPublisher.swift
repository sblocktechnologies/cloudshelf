import AppKit
import CryptoKit
import WidgetKit

/// Keeps the Recent widget's snapshot current: the same Recent shelf the app shows, with covers
/// rendered into the App Group container so the widget never needs the network.
final class WidgetPublisher {
    weak var app: AppModel?
    private var pending: Task<Void, Never>?

    /// Coalesces bursts of opens and refreshes into one write.
    func schedule() {
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await publish()
        }
    }

    private func publish() async {
        guard let app, let container = WidgetSnapshot.container else { return }
        let covers = container.appendingPathComponent("covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: covers, withIntermediateDirectories: true)
        var entries: [WidgetSnapshot.Entry] = []
        var kept = Set<String>()
        for entry in app.recentEntries(limit: 6) {
            guard let target = openTarget(entry, app: app) else { continue }
            var coverFile: String?
            if let url = entry.cover, let loader = app.images {
                let name = SHA256.hash(data: Data(url.absoluteString.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined() + ".png"
                let file = covers.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: file.path) {
                    coverFile = name
                } else if let image = try? await loader.image(url, maxPixel: 420), let png = Self.png(image) {
                    try? png.write(to: file, options: .atomic)
                    coverFile = name
                }
            }
            if let coverFile { kept.insert(coverFile) }
            entries.append(.init(openItemID: target, title: entry.title, subtitle: entry.subtitle,
                                 coverFile: coverFile, aspectRatio: entry.aspectRatio))
        }
        // Covers no longer on the shelf are removed so the container stays small.
        for name in (try? FileManager.default.contentsOfDirectory(atPath: covers.path)) ?? [] where !kept.contains(name) {
            try? FileManager.default.removeItem(at: covers.appendingPathComponent(name))
        }
        let snapshot = WidgetSnapshot(entries: entries, updated: Date())
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: container.appendingPathComponent(WidgetSnapshot.fileName), options: .atomic)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// A tap opens what the shelf's Open would: the item, an album's first track, a series' next episode.
    private func openTarget(_ entry: ShelfEntry, app: AppModel) -> String? {
        switch entry {
        case .item(let item): item.id
        case .album(let album): app.tracks(for: album).first?.id
        case .series(let series): app.nextEpisode(in: series)?.id
        }
    }

    private static func png(_ image: NSImage) -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }
}
