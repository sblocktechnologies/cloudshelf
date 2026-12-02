import Foundation

// The track rules of Android's `TrackPolicy.kt` and `TrackJson.kt`, as pure functions. A track's
// identity belongs to one file. Only what a track means can cross to another episode.

/// One audio or text track of a file, as the server's inventory describes it.
nonisolated struct VideoTrack: Hashable, Sendable {
    var id: String
    /// `audio` or `text`.
    var kind: String
    var title = ""
    var rawLanguage: String?
    var codec = ""
    var channels = 0
    var layout = ""
    var isDefault = false
    var forced = false
    var dispositions: [String: Int] = [:]
    var external = false
    var sourceIndex: Int?
    var streamId: String?
    var fileId = ""
    var revision = ""
    var languageKnown = true
    var languageHint = ""
    var hintBasis = ""
    var mime = ""
    /// Never saved and never shown.
    var url = ""
    var profile = ""
    var sampleRate = ""
    var pairedFileId = ""

    var language: String? { TrackLanguage.normalize(rawLanguage) }
    var roles: Set<String> { Set(dispositions.filter { $0.value != 0 }.keys).subtracting(["default", "forced"]) }
    var commentary: Bool { roles.contains("comment") || Self.word("commentary", in: title) }
    var description: Bool { roles.contains("visual_impaired") || roles.contains("descriptions") }
    var sdh: Bool { roles.contains("hearing_impaired") || roles.contains("captions") || Self.word("(SDH|CC)", in: title) }
    var signs: Bool { forced || Self.word("(signs|songs)", in: title) }
    var fullHint: Bool { Self.word("full (subtitles|dialogue)", in: title) }
    var semantic: TrackIntent {
        TrackIntent(language: language, title: TrackLanguage.normalizedTitle(title), roles: roles, forced: forced, sdh: sdh,
                    commentary: commentary, description: description, channels: channels, layout: layout)
    }

    private static func word(_ pattern: String, in text: String) -> Bool {
        text.range(of: "\\b\(pattern)\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }
}

/// What a track means, apart from where it sits in one file.
nonisolated struct TrackIntent: Hashable, Sendable {
    var language: String?
    var title: String
    var roles: Set<String>
    var forced: Bool
    var sdh: Bool
    var commentary: Bool
    var description: Bool
    var channels: Int
    var layout: String
}

/// The language preferences, as normalized tags in order.
nonisolated struct PlaybackLanguages: Hashable, Sendable {
    var audio: [String] = []
    var subtitles: [String] = []
    var understood: [String] = []
    var always = false
    var captions = false
    var audioDescription = false
    var automaticForced = true
    var preferOriginal = false
}

nonisolated struct TrackDecision: Hashable, Sendable {
    var track: VideoTrack?
    var notice = ""
}

nonisolated enum TrackLanguage {
    /// Three-letter codes to two-letter ones: the system's table, then the bibliographic names.
    private static let aliases: [String: String] = {
        var map: [String: String] = [:]
        for code in Locale.LanguageCode.isoLanguageCodes {
            guard let two = code.identifier(.alpha2), let three = code.identifier(.alpha3) else { continue }
            map[three] = two
        }
        for (three, two) in ["fre": "fr", "ger": "de", "chi": "zh", "dut": "nl", "cze": "cs", "gre": "el", "rum": "ro", "slo": "sk",
                             "wel": "cy", "ice": "is", "per": "fa", "baq": "eu", "arm": "hy", "geo": "ka", "may": "ms", "bur": "my",
                             "alb": "sq", "mac": "mk", "tib": "bo"] {
            map[three] = two
        }
        return map
    }()

    /// Trimmed, `_` to `-`, lower case, a three-letter language as its two-letter code. Script and
    /// region stay. `und`, `zxx`, `mul` and nothing mean unknown.
    static func normalize(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-")
            .lowercased(with: Locale(identifier: "en_US_POSIX")).components(separatedBy: "-")
        guard let first = parts.first, !["", "und", "zxx", "mul"].contains(first) else { return nil }
        return ([aliases[first] ?? first] + parts.dropFirst()).joined(separator: "-")
    }

    static func normalizedTitle(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .lowercased(with: Locale(identifier: "en_US_POSIX"))
    }

    /// Equal, or one side is the bare language of the other. `zh` matches `zh-hant-tw`; `pt-BR` does not match `pt-pt`.
    static func matches(_ preference: String, _ language: String?) -> Bool {
        guard let preferred = normalize(preference), let language else { return false }
        return preferred == language
            || (!preferred.contains("-") && language.hasPrefix("\(preferred)-"))
            || (!language.contains("-") && preferred.hasPrefix("\(language)-"))
    }

    /// A comma-separated list of tags, normalized, each once.
    static func list(_ value: String) -> [String] {
        var seen: Set<String> = []
        return value.components(separatedBy: ",").compactMap(normalize).filter { seen.insert($0).inserted }
    }
}

nonisolated enum TrackPolicy {
    /// The track of another episode that means the same as a saved manual choice, or nil.
    static func manual(_ intent: TrackIntent, _ candidates: [VideoTrack]) -> VideoTrack? {
        // An unknown language or an empty title cannot identify a translation across episodes.
        guard intent.language != nil, !intent.title.isEmpty else { return nil }
        let matches = candidates.filter {
            let key = $0.semantic
            return key.language == intent.language && key.title == intent.title && key.roles == intent.roles
                && key.forced == intent.forced && key.sdh == intent.sdh && key.commentary == intent.commentary && key.description == intent.description
        }
        // A codec change must not defeat a same-dub match.
        if matches.count == 1 { return matches[0] }
        let exact = matches.filter { $0.channels == intent.channels && $0.layout == intent.layout }
        return exact.count == 1 ? exact[0] : nil
    }

    static func audio(_ candidates: [VideoTrack], _ prefs: PlaybackLanguages) -> TrackDecision {
        let safe = candidates.filter { !$0.commentary && (prefs.audioDescription || !$0.description) }
        if safe.isEmpty {
            return TrackDecision(track: nil, notice: "No supported main audio. Choose a track; alternative roles will not be selected automatically.")
        }
        let preferred = prefs.audio.lazy.map { lang in safe.filter { TrackLanguage.matches(lang, $0.language) } }.first { !$0.isEmpty }
        let pool = preferred ?? safe
        let best = first(of: pool) { track in
            [prefs.audioDescription && track.description,
             prefs.preferOriginal ? track.roles.contains("original") : track.isDefault,
             prefs.preferOriginal ? track.isDefault : track.roles.contains("original")]
        }!
        let missed = !prefs.audio.isEmpty && preferred == nil
        let name = best.title.isEmpty ? (best.rawLanguage ?? "unknown audio") : best.title
        return TrackDecision(track: best, notice: missed ? "Preferred audio language unavailable. Using \(name)." : "")
    }

    static func subtitles(_ candidates: [VideoTrack], audio: VideoTrack?, _ prefs: PlaybackLanguages) -> TrackDecision {
        let needDialogue = prefs.always || prefs.captions || audio == nil || !prefs.understood.contains { TrackLanguage.matches($0, audio?.language) }
        if !needDialogue && !prefs.automaticForced { return TrackDecision() }
        let pool = candidates.filter { !$0.commentary && (needDialogue ? !$0.signs : $0.signs) }
        for lang in prefs.subtitles {
            let choices = pool.filter { track in
                TrackLanguage.matches(lang, track.language) && (needDialogue || prefs.understood.contains { TrackLanguage.matches($0, track.language) })
            }
            if let best = first(of: choices, by: { [$0.sdh == prefs.captions, $0.fullHint, $0.isDefault] }) { return TrackDecision(track: best) }
        }
        return TrackDecision(track: nil, notice: needDialogue ? "No matching dialogue subtitles. Open Tracks or change language preferences." : "")
    }

    /// The first track in file order among those with the best keys, each key true before false.
    private static func first(of tracks: [VideoTrack], by keys: (VideoTrack) -> [Bool]) -> VideoTrack? {
        var best: (track: VideoTrack, keys: [Bool])?
        for track in tracks {
            let value = keys(track)
            guard let current = best else { best = (track, value); continue }
            for (new, old) in zip(value, current.keys) where new != old {
                if new { best = (track, value) }
                break
            }
        }
        return best?.track
    }
}

/// The inventory JSON of a playback descriptor, and a saved track in Android's shape.
nonisolated enum TrackJSON {
    typealias Object = [String: Any]

    static func object(_ json: String) -> Object { (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? Object ?? [:] }

    static func string(_ object: Object) -> String {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// One track per audio and subtitle stream, then sidecar files an older server lists without one.
    static func inventory(_ data: Object) -> [VideoTrack] {
        let delivery = (data["sourceTextTracks"] as? [Object]) ?? (data["textTracks"] as? [Object]) ?? []
        var files: [(id: String, file: Object)] = []
        // A converted copy of an embedded track is never a new track.
        for file in delivery where !text(file, "fileId").hasPrefix("stream-") {
            let id = text(file, "fileId")
            if let index = files.firstIndex(where: { $0.id == id }) { files[index].file = file } else { files.append((id, file)) }
        }
        func file(_ id: String) -> Object? { files.first { $0.id == id }?.file }
        var result: [VideoTrack] = []
        for (key, kind) in [("audioStreams", "audio"), ("subtitleStreams", "text")] {
            for s in data[key] as? [Object] ?? [] {
                let external = bool(s, "external")
                let fileId = external ? text(s, "fileId") : text(data, "fileId")
                let f = external ? file(fileId) : nil
                let codec = text(s, "codec")
                let raw = bool(s, "languageKnown") ? nullable(s, "rawLanguage") : nullable(s, "rawLanguage") ?? nullable(s, "language")
                let dispositions = (s["dispositions"] as? Object ?? [:]).mapValues { ($0 as? NSNumber)?.intValue ?? 0 }
                let revision = external ? (s["fileSha256"] != nil ? text(s, "fileSha256") : f.map { text($0, "fileSha256") } ?? "") : text(data, "fileSha256")
                result.append(VideoTrack(
                    id: external ? "sidecar:\(fileId)" : "\(kind):\(int(s, "index"))", kind: kind,
                    title: text(s, "title"), rawLanguage: raw, codec: codec,
                    channels: int(s, "channels"), layout: text(s, "channelLayout"),
                    isDefault: bool(s, "default"), forced: bool(s, "forced"), dispositions: dispositions,
                    external: external, sourceIndex: int(s, "index"), streamId: nullable(s, "streamId"),
                    fileId: fileId, revision: revision,
                    languageKnown: bool(s, "languageKnown"), languageHint: text(s, "languageHint"), hintBasis: text(s, "hintBasis"),
                    mime: external && data["sourceTextTracks"] == nil ? "text/vtt" : subtitleMime(codec), url: f.map { text($0, "url") } ?? "",
                    profile: text(s, "profile"), sampleRate: text(s, "sampleRate"), pairedFileId: text(s, "pairedFileId")))
            }
        }
        // Older servers can have sidecars without inventory entries.
        for (id, file) in files where !result.contains(where: { $0.external && $0.fileId == id }) {
            result.append(VideoTrack(id: "sidecar:\(id)", kind: "text", title: text(file, "name"), codec: "webvtt", external: true, fileId: id,
                                     revision: text(file, "fileSha256"), languageKnown: false, mime: "text/vtt", url: text(file, "url")))
        }
        return result
    }

    /// A track as it is saved with a manual choice. No URL is ever stored.
    static func encode(_ track: VideoTrack) -> Object {
        var value: Object = [
            "id": track.id, "kind": track.kind, "title": track.title, "rawLanguage": track.rawLanguage ?? NSNull(), "codec": track.codec,
            "channels": track.channels, "layout": track.layout, "default": track.isDefault, "forced": track.forced,
            "dispositions": track.dispositions, "external": track.external, "fileId": track.fileId, "revision": track.revision,
            "languageKnown": track.languageKnown, "languageHint": track.languageHint, "hintBasis": track.hintBasis, "mime": track.mime,
            "profile": track.profile, "sampleRate": track.sampleRate, "pairedFileId": track.pairedFileId,
        ]
        if let index = track.sourceIndex { value["sourceIndex"] = index }
        if let streamId = track.streamId { value["streamId"] = streamId }
        return value
    }

    static func decode(_ s: Object) -> VideoTrack? {
        guard let id = s["id"] as? String, let kind = s["kind"] as? String else { return nil }
        return VideoTrack(
            id: id, kind: kind, title: text(s, "title"), rawLanguage: nullable(s, "rawLanguage"), codec: text(s, "codec"),
            channels: int(s, "channels"), layout: text(s, "layout"), isDefault: bool(s, "default"), forced: bool(s, "forced"),
            dispositions: (s["dispositions"] as? Object ?? [:]).mapValues { ($0 as? NSNumber)?.intValue ?? 0 },
            external: bool(s, "external"), sourceIndex: (s["sourceIndex"] as? NSNumber)?.intValue, streamId: nullable(s, "streamId"),
            fileId: text(s, "fileId"), revision: text(s, "revision"), languageKnown: bool(s, "languageKnown"),
            languageHint: text(s, "languageHint"), hintBasis: text(s, "hintBasis"), mime: text(s, "mime"),
            profile: text(s, "profile"), sampleRate: text(s, "sampleRate"), pairedFileId: text(s, "pairedFileId"))
    }

    static func subtitleMime(_ codec: String) -> String {
        switch codec.lowercased() {
        case "ass", "ssa": "text/x-ssa"
        case "srt", "subrip": "application/x-subrip"
        case "webvtt", "vtt": "text/vtt"
        case "hdmv_pgs_subtitle", "pgs": "application/pgs"
        case "mov_text", "tx3g": "application/x-quicktime-tx3g"
        case "ttml": "application/ttml+xml"
        default: ""
        }
    }

    // org.json's lenient readers: a missing member is "", 0 or false.

    static func text(_ object: Object, _ key: String) -> String {
        switch object[key] {
        case let value as String: value
        case let value as NSNumber: value.stringValue
        default: ""
        }
    }

    static func int(_ object: Object, _ key: String) -> Int {
        switch object[key] {
        case let value as NSNumber: value.intValue
        case let value as String: Int(value) ?? 0
        default: 0
        }
    }

    static func bool(_ object: Object, _ key: String, default fallback: Bool = false) -> Bool {
        switch object[key] {
        case let value as NSNumber: value.boolValue
        case let value as String: value.lowercased() == "true" ? true : value.lowercased() == "false" ? false : fallback
        default: fallback
        }
    }

    static func nullable(_ object: Object, _ key: String) -> String? {
        let value = text(object, key)
        return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
    }
}

nonisolated enum TrackText {
    /// The lines under a track's title in the Tracks dialog.
    static func description(_ track: VideoTrack, locale: Locale = .current) -> String {
        var lines: [String] = []
        if let language = track.language {
            lines.append("\(locale.localizedString(forIdentifier: language) ?? language) [\(track.rawLanguage ?? "")] → \(language)")
        } else {
            let detail = track.rawLanguage.map { " (\($0))" } ?? (track.languageKnown ? " (tag absent)" : " (source tag unavailable)")
            lines.append("Language unknown\(detail)")
        }
        lines.append("\(track.codec.isEmpty ? "Unknown codec" : track.codec) · \(track.external ? "external" : "embedded") · \(track.id)")
        if track.channels > 0 {
            lines.append("\(track.channels) channels \(track.layout) \(track.profile) \(track.sampleRate.isEmpty ? "" : "\(track.sampleRate) Hz")")
        }
        if !track.pairedFileId.isEmpty { lines.append("Bitmap pair with \(track.pairedFileId); this playback path is not supported") }
        let flags = (track.isDefault ? ["default"] : []) + (track.forced ? ["forced"] : []) + track.roles.sorted()
        if !flags.isEmpty { lines.append(flags.joined(separator: ", ")) }
        if track.signs && !track.forced { lines.append("Signs/songs hint from title; not verified") }
        if track.fullHint { lines.append("Dialogue hint from title; not verified") }
        if track.sdh && !track.roles.contains("captions") && !track.roles.contains("hearing_impaired") { lines.append("Accessibility hint from title; not verified") }
        if !track.languageHint.isEmpty { lines.append("Hint: \(track.languageHint) (\(track.hintBasis))") }
        return lines.joined(separator: "\n")
    }
}
