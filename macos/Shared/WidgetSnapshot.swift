import Foundation

/// The Recent shelf as the widget sees it. The app writes it to the shared App Group container;
/// the widget only reads it, so the widget needs no network access or token.
nonisolated struct WidgetSnapshot: Codable, Sendable {
    nonisolated struct Entry: Codable, Hashable, Sendable {
        /// The catalog item a tap opens: the item itself, an album's first track, or a series' next episode.
        let openItemID: String
        let title: String
        let subtitle: String?
        /// File name of a pre-rendered cover inside the container, if one exists.
        let coverFile: String?
        let aspectRatio: Double
    }

    var entries: [Entry]
    var updated: Date

    /// Set at build time from the signing team (Signing.xcconfig), so each builder gets their own group.
    static let appGroup = Bundle.main.object(forInfoDictionaryKey: "CloudShelfAppGroup") as? String
        ?? "com.sblock.cloudshelf"
    static let fileName = "widget-recent.json"

    static var container: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }

    static func load() -> WidgetSnapshot? {
        guard let url = container?.appendingPathComponent(fileName), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    static func openURL(for itemID: String) -> URL {
        URL(string: "cloudshelf://open/\(itemID)")!
    }

    /// The item ID from a `cloudshelf://open/<id>` link.
    static func itemID(from url: URL) -> String? {
        guard url.scheme == "cloudshelf", url.host == "open" else { return nil }
        let id = url.lastPathComponent
        return id.isEmpty || id == "/" ? nil : id
    }
}
