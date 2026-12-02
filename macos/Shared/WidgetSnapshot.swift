import CryptoKit
import Foundation

/// The opened history as the Recently opened widgets see it. The app writes it to the shared App
/// Group container with every picture already drawn; the widgets only read it, so they need no
/// network access or token.
nonisolated struct WidgetSnapshot: Codable, Sendable {
    nonisolated struct Entry: Codable, Hashable, Sendable {
        /// The catalog item a tap opens: the opened item itself, a single track or episode included.
        let itemID: String
        let title: String
        /// Whether the files below exist. A widget draws a title card for an entry without them.
        var hasPictures = true

        /// The flat cover of the 3×1 widget, inside `covers/compact/`.
        var flatFile: String { WidgetSnapshot.fileKey(itemID) + ".png" }
        /// The tilted cover of the grid widgets for one slot, inside `covers/grid/`.
        func tiltedFile(position: Int) -> String { "\(WidgetSnapshot.fileKey(itemID))-\(position % 5).png" }
    }

    /// Newest first. At most `tallLimit`.
    var entries: [Entry]
    var updated: Date

    /// Covers in the 3×1 and 3×3 widgets, and in the tall one (`WIDGET_LIMIT` and the tall layout on Android).
    static let limit = 5
    static let tallLimit = 11

    /// Set at build time (Signing.xcconfig). The Mac's carries the signing team, so each builder gets
    /// their own group. The iOS one starts with `group.`, as iOS requires.
    static let appGroup = Bundle.main.object(forInfoDictionaryKey: "CloudShelfAppGroup") as? String ?? fallbackGroup
    #if os(iOS)
    static let fallbackGroup = "group.com.sblock.cloudshelf"
    #else
    static let fallbackGroup = "com.sblock.cloudshelf"
    #endif
    static let fileName = "widget-recent.json"
    static let compactFolder = "covers/compact"
    static let gridFolder = "covers/grid"

    static var container: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }

    static func load(from container: URL? = WidgetSnapshot.container) -> WidgetSnapshot? {
        guard let url = container?.appendingPathComponent(fileName), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    /// SHA-256 of the item ID in hex, the name Android gives a cached widget cover.
    static func fileKey(_ itemID: String) -> String {
        SHA256.hash(data: Data(itemID.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func openURL(for itemID: String) -> URL { CloudShelfLink.open(itemID).url }
    /// The link on a widget cover: `openURL` under the saved theme's scheme.
    static func widgetURL(for itemID: String) -> URL { CloudShelfLink.open(itemID).widgetURL }

    /// The item ID from a `cloudshelf://open/<id>` link.
    static func itemID(from url: URL) -> String? {
        if case .open(let id) = CloudShelfLink(url) { return id }
        return nil
    }
}

/// What the Now playing widget shows. Written by the app on every track and play-state change.
nonisolated struct MusicWidgetSnapshot: Codable, Equatable, Sendable {
    var title: String
    var artist: String
    /// True while the player means to play, so also while it buffers, as on Android.
    var playing: Bool
    /// File name of the cover inside the container, if one has been drawn.
    var coverFile: String?

    static let fileName = "widget-music.json"
    static let coverFolder = "music"
    static let kind = "NowPlaying"

    static func load(from container: URL? = WidgetSnapshot.container) -> MusicWidgetSnapshot? {
        guard let url = container?.appendingPathComponent(fileName), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(MusicWidgetSnapshot.self, from: data)
    }
}

/// Every `cloudshelf://` link the app takes. Android has no URL links: its widgets send an explicit
/// intent with the item ID. These carry the same two requests.
nonisolated enum CloudShelfLink: Equatable, Sendable {
    /// Open one item the way a tap on a widget cover does.
    case open(String)
    /// Show the shelf, closing a reader.
    case library
    /// Bring the app forward on whatever it was showing: the widgets' Open and Open Library.
    case app

    static let scheme = "cloudshelf"

    init?(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == Self.scheme || LaunchTheme.name(fromScheme: scheme) != nil,
              let host = url.host?.lowercased() else { return nil }
        switch host {
        // `recent` is the shape of the data URI on Android's widget intents.
        case "open", "recent":
            let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
            guard let id = String(path.drop { $0 == "/" }).removingPercentEncoding, !id.isEmpty,
                  !id.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            self = .open(id)
        case "library": self = .library
        case "app": self = .app
        default: return nil
        }
    }

    var url: URL {
        switch self {
        case .open(let id):
            // As `Uri.encode` on Android: everything but letters, digits and `-._~` is escaped, a slash too.
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            return URL(string: "cloudshelf://open/\(id.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")")!
        case .library: return URL(string: "cloudshelf://library")!
        case .app: return URL(string: "cloudshelf://app")!
        }
    }

    /// The same link under the scheme of a saved theme, so a launch from it shows that theme's
    /// launch screen. See `LaunchTheme`.
    func url(launchTheme: String?) -> URL {
        guard let launchTheme, LaunchTheme.names.contains(launchTheme) else { return url }
        let plain = url.absoluteString
        return URL(string: LaunchTheme.scheme(for: launchTheme) + plain.dropFirst(Self.scheme.count)) ?? url
    }

    /// What a widget puts on its covers and tiles.
    var widgetURL: URL { url(launchTheme: LaunchTheme.saved) }
}

/// The launch screen and the saved theme. iOS draws the launch screen itself, before the app runs,
/// from the app's Info.plist: it cannot read a setting. It can pick a launch screen by the scheme
/// of the link that starts the app (`UIURLToLaunchScreenAssociations`). So the app has one scheme
/// per theme, each tied to a launch screen in that theme's page colour, and the widgets, which
/// know the saved theme, link with it. A start from the Home Screen icon has no link and shows the
/// system's light or dark colour.
nonisolated enum LaunchTheme {
    /// `ReaderTheme`'s raw values. Follow System has no scheme of its own.
    static let names = ["daylight", "midnight", "paper", "eink", "night"]
    static let key = "launch_theme"

    static func scheme(for name: String) -> String { "\(CloudShelfLink.scheme)-\(name)" }

    static func name(fromScheme scheme: String) -> String? {
        names.first { Self.scheme(for: $0) == scheme }
    }

    /// The saved theme as the app last wrote it to the shared defaults, or nil for Follow System.
    /// Only iOS has launch screens.
    static var saved: String? {
        get {
            #if os(iOS)
            UserDefaults(suiteName: WidgetSnapshot.appGroup)?.string(forKey: key).flatMap { names.contains($0) ? $0 : nil }
            #else
            nil
            #endif
        }
        set {
            #if os(iOS)
            UserDefaults(suiteName: WidgetSnapshot.appGroup)?.set(newValue, forKey: key)
            #endif
        }
    }
}
