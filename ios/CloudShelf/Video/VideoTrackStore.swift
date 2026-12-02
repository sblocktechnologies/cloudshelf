import CryptoKit
import Foundation
import UIKit

/// Language preferences and saved track choices, under Android's names (`video_track_preferences`):
/// `languages`, `item:<itemId>:<audio|text>` and `series:<seriesId>:<audio|text>`. They stay on this device.
struct VideoTrackStore {
    static let prefix = "video_track_preferences."
    var defaults: UserDefaults = .standard
    /// The device's languages, most wanted first. Tests replace it.
    var deviceLanguages: () -> [String] = { Locale.preferredLanguages }
    var captionsEnabled: () -> Bool = { UIAccessibility.isClosedCaptioningEnabled }

    /// The preferences as Android's JSON. Until they are saved once they come from the device: no
    /// audio order (the file's default), the device's languages for subtitles and as understood, and
    /// the system's caption switch.
    func preferenceJSON() -> TrackJSON.Object {
        if let saved = defaults.string(forKey: Self.prefix + "languages") {
            let value = TrackJSON.object(saved)
            if !value.isEmpty { return value }
        }
        let device = deviceLanguages()
        return ["audio": "", "subtitles": device.joined(separator: ", "), "understood": device.joined(separator: ", "), "always": false,
                "captions": captionsEnabled(), "audioDescription": false, "automaticForced": true, "preferOriginal": false]
    }

    func preferences() -> PlaybackLanguages {
        let p = preferenceJSON()
        return PlaybackLanguages(audio: TrackLanguage.list(TrackJSON.text(p, "audio")), subtitles: TrackLanguage.list(TrackJSON.text(p, "subtitles")),
                                 understood: TrackLanguage.list(TrackJSON.text(p, "understood")), always: TrackJSON.bool(p, "always"),
                                 captions: TrackJSON.bool(p, "captions"), audioDescription: TrackJSON.bool(p, "audioDescription"),
                                 automaticForced: TrackJSON.bool(p, "automaticForced", default: true), preferOriginal: TrackJSON.bool(p, "preferOriginal"))
    }

    func savePreferences(_ value: TrackJSON.Object) {
        defaults.set(TrackJSON.string(value), forKey: Self.prefix + "languages")
    }

    /// The saved choice for a kind: this item's, else its series'.
    func choice(itemID: String, seriesID: String, kind: String) -> TrackJSON.Object? {
        let item = defaults.string(forKey: Self.prefix + "item:\(itemID):\(kind)")
        let series = seriesID.isEmpty ? nil : defaults.string(forKey: Self.prefix + "series:\(seriesID):\(kind)")
        guard let raw = item ?? series else { return nil }
        let value = TrackJSON.object(raw)
        return value.isEmpty ? nil : value
    }

    /// Saves Auto, Off or a manual track. For the series when asked and the item has one, which also
    /// forgets the item's own choice. Audio cannot be Off.
    @discardableResult
    func saveChoice(itemID: String, seriesID: String, revision: String, kind: String, mode: String, track: VideoTrack?, forSeries: Bool) -> Bool {
        guard ["audio", "text"].contains(kind), ["auto", "off", "manual"].contains(mode), !(kind == "audio" && mode == "off") else { return false }
        var value: TrackJSON.Object = ["mode": mode, "revision": revision]
        if mode == "manual" {
            guard let track, track.kind == kind else { return false }
            value["track"] = TrackJSON.encode(track)
        }
        if forSeries, !seriesID.isEmpty {
            defaults.set(TrackJSON.string(value), forKey: Self.prefix + "series:\(seriesID):\(kind)")
            defaults.removeObject(forKey: Self.prefix + "item:\(itemID):\(kind)")
        } else {
            defaults.set(TrackJSON.string(value), forKey: Self.prefix + "item:\(itemID):\(kind)")
        }
        return true
    }

    nonisolated struct Outcome: Equatable, Sendable {
        var audio: VideoTrack?
        var text: VideoTrack?
        var audioMode = "auto"
        var textMode = "auto"
        var notice = ""
    }

    /// Picks the audio and text track for an item from the tracks that can play: a saved choice
    /// first (the same track of the same file, else the one that means the same), else Auto.
    func decide(itemID: String, seriesID: String, revision: String, available: [VideoTrack]) -> Outcome {
        let prefs = preferences()
        var outcome = Outcome()
        var messages: [String] = []
        func decide(_ kind: String, auto: () -> TrackDecision) -> VideoTrack? {
            let saved = choice(itemID: itemID, seriesID: seriesID, kind: kind)
            let mode = saved.map { TrackJSON.text($0, "mode").isEmpty ? "auto" : TrackJSON.text($0, "mode") } ?? "auto"
            if kind == "audio" { outcome.audioMode = mode } else { outcome.textMode = mode }
            if mode == "off" { return nil }
            if mode == "manual" {
                if let saved, let selected = (saved["track"] as? TrackJSON.Object).flatMap(TrackJSON.decode) {
                    let pool = available.filter { $0.kind == kind }
                    let same = pool.filter { $0.id == selected.id && $0.revision == selected.revision }
                    let exact = TrackJSON.text(saved, "revision") == revision && same.count == 1 ? same[0] : nil
                    if let found = exact ?? TrackPolicy.manual(selected.semantic, pool) { return found }
                }
                messages.append("Saved \(kind) choice is missing, ambiguous or unsupported. Intent retained; Auto applies to this item.")
            }
            let result = auto()
            if !result.notice.isEmpty { messages.append(result.notice) }
            return result.track
        }
        outcome.audio = decide("audio") { TrackPolicy.audio(available.filter { $0.kind == "audio" }, prefs) }
        outcome.text = decide("text") { TrackPolicy.subtitles(available.filter { $0.kind == "text" }, audio: outcome.audio, prefs) }
        outcome.notice = messages.joined(separator: "\n")
        return outcome
    }
}

/// Track inventories by item and file revision, kept so the Tracks dialog and the track rules work
/// when the descriptor cannot be fetched (`VideoInventoryStore.kt`). No media bytes.
struct VideoInventoryStore {
    var directory = ServerConfig.directory.appendingPathComponent("video-inventories", isDirectory: true)

    private func file(_ id: String, _ sha: String) -> URL {
        let key = SHA256.hash(data: Data("\(id)\u{0}\(sha)".utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(key).json")
    }

    func save(id: String, json: String) {
        let sha = TrackJSON.text(TrackJSON.object(json), "fileSha256")
        guard !sha.isEmpty else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data(json.utf8).write(to: file(id, sha), options: .atomic)
    }

    func load(id: String, sha: String) -> String? {
        (try? Data(contentsOf: file(id, sha))).map { String(decoding: $0, as: UTF8.self) }
    }

    /// The inventory for an item's current file: the stored one, else one built from the catalog
    /// and stored. So the Tracks dialog and the track rules work before the first descriptor
    /// arrives, as on Android, which writes these at every catalog refresh.
    func load(id: String, sha: String, catalog item: MediaItem?) -> String? {
        if let stored = load(id: id, sha: sha) { return stored }
        guard let item, let built = Self.catalogInventory(item),
              TrackJSON.text(TrackJSON.object(built), "fileSha256").caseInsensitiveCompare(sha) == .orderedSame else { return nil }
        save(id: id, json: built)
        return built
    }

    /// Android's catalog inventory (`CloudShelfApi.parseCatalog`): the item's video metadata with its
    /// primary file's ID and hash, and the subtitle files beside it as `sourceTextTracks`. Nil for
    /// an item with no video metadata or no primary file.
    static func catalogInventory(_ item: MediaItem) -> String? {
        guard let anime = item.media?.anime, let primary = item.files.first(where: { $0.role == "primary" }),
              let encoded = try? JSONEncoder().encode(anime),
              var inventory = (try? JSONSerialization.jsonObject(with: encoded)) as? TrackJSON.Object else { return nil }
        inventory["fileId"] = primary.id
        inventory["fileSha256"] = primary.sha256
        inventory["sourceTextTracks"] = item.files.filter { $0.role == "subtitle" }.map { file -> TrackJSON.Object in
            ["fileId": file.id, "fileSha256": file.sha256, "name": file.name, "url": file.contentUrl.absoluteString, "mediaType": file.mediaType]
        }
        return TrackJSON.string(inventory)
    }
}
