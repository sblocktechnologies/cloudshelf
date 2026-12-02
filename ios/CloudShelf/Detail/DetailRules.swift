import Foundation

/// A fact on a details page: a label and its value.
nonisolated struct DetailFact: Equatable, Sendable {
    var label: String
    var value: String

    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }
}

/// What a download is doing right now: one line under the actions, with a bar when progress is known.
nonisolated struct DetailPageStatus: Equatable, Sendable {
    var text: String
    var progress: Double?
    var isError = false
}

/// The words and facts of the details page, ported from Android's MediaDetailLayout.kt and the
/// per-kind detail screens. Pure, so the tests pin them.
nonisolated enum DetailRules {
    // MARK: Shared helpers

    /// Sizes in 1024 steps: "16.0 MB", "670 KB", "12 B".
    static func formatBytes(_ bytes: Int64) -> String {
        let posix = Locale(identifier: "en_US_POSIX")
        if bytes >= 1_073_741_824 { return String(format: "%.1f GB", locale: posix, Double(bytes) / 1_073_741_824) }
        if bytes >= 1_048_576 { return String(format: "%.1f MB", locale: posix, Double(bytes) / 1_048_576) }
        if bytes >= 1024 { return String(format: "%.0f KB", locale: posix, Double(bytes) / 1024) }
        return "\(bytes) B"
    }

    static func languageDisplayName(_ code: String) -> String {
        switch code.lowercased() {
        case "ja", "ja-jp": return "日本語"
        case "en", "en-us", "en-gb": return "English"
        default:
            let name = Locale(identifier: "en").localizedString(forIdentifier: code) ?? ""
            return name.trimmingCharacters(in: .whitespaces).isEmpty ? code : name
        }
    }

    /// Subject lists from publishers run long and repeat themselves. The first four plain ones.
    static func displayGenres(_ genres: [String]) -> String? {
        var seen = Set<String>()
        let kept = genres.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.contains("--") && seen.insert($0).inserted }
            .prefix(4)
        return kept.isEmpty ? nil : kept.joined(separator: ", ")
    }

    private static let markup = try! NSRegularExpression(pattern: "<[/!A-Za-z]|&(?:#\\d+|#x[0-9A-Fa-f]+|[A-Za-z]+);")
    /// The named entities of HTML 4, which Android's `Html.fromHtml` decodes: Latin-1 and the Greek
    /// letters by their place in Unicode, then the rest one by one.
    private static let entities: [String: String] = {
        var table: [String: String] = [:]
        func run(_ names: String, from start: UInt32) {
            for (offset, name) in names.split(separator: " ").enumerated() where name != "-" {
                if let scalar = Unicode.Scalar(start + UInt32(offset)) { table[String(name)] = String(Character(scalar)) }
            }
        }
        run("nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn sup2 sup3 acute micro para "
            + "middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute "
            + "Ecirc Euml Igrave Iacute Icirc Iuml ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute "
            + "THORN szlig agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml eth ntilde "
            + "ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml", from: 0xa0)
        run("Alpha Beta Gamma Delta Epsilon Zeta Eta Theta Iota Kappa Lambda Mu Nu Xi Omicron Pi Rho - Sigma Tau Upsilon Phi Chi Psi Omega",
            from: 0x391)
        run("alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron pi rho sigmaf sigma tau upsilon phi chi psi omega",
            from: 0x3b1)
        let single: [String: UInt32] = [
            "quot": 0x22, "amp": 0x26, "apos": 0x27, "lt": 0x3c, "gt": 0x3e, "OElig": 0x152, "oelig": 0x153, "Scaron": 0x160,
            "scaron": 0x161, "Yuml": 0x178, "fnof": 0x192, "circ": 0x2c6, "tilde": 0x2dc, "ensp": 0x2002, "emsp": 0x2003,
            "thinsp": 0x2009, "zwnj": 0x200c, "zwj": 0x200d, "lrm": 0x200e, "rlm": 0x200f, "ndash": 0x2013, "mdash": 0x2014,
            "lsquo": 0x2018, "rsquo": 0x2019, "sbquo": 0x201a, "ldquo": 0x201c, "rdquo": 0x201d, "bdquo": 0x201e, "dagger": 0x2020,
            "Dagger": 0x2021, "bull": 0x2022, "hellip": 0x2026, "permil": 0x2030, "prime": 0x2032, "Prime": 0x2033, "lsaquo": 0x2039,
            "rsaquo": 0x203a, "oline": 0x203e, "frasl": 0x2044, "euro": 0x20ac, "trade": 0x2122, "larr": 0x2190, "uarr": 0x2191,
            "rarr": 0x2192, "darr": 0x2193, "harr": 0x2194, "minus": 0x2212, "infin": 0x221e, "asymp": 0x2248, "ne": 0x2260,
            "le": 0x2264, "ge": 0x2265, "spades": 0x2660, "clubs": 0x2663, "hearts": 0x2665, "diams": 0x2666,
        ]
        for (name, value) in single {
            if let scalar = Unicode.Scalar(value) { table[name] = String(Character(scalar)) }
        }
        return table
    }()

    /// Publisher descriptions are HTML. This gives readable plain text: tags dropped, entities
    /// decoded, non-breaking spaces as spaces, three or more line breaks as two.
    static func plainText(_ value: String) -> String {
        guard markup.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil else { return value }
        var text = value.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)</(p|div|h[1-6]|blockquote|ul|ol)\\s*>", with: "\n\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)</li\\s*>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?s)<!--.*?-->", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
        text = decodeEntities(text)
        text = text.replacingOccurrences(of: "\u{a0}", with: " ")
        text = text.replacingOccurrences(of: "\n[ \\t]+", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "[ \\t]+\n", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            result += rest[..<amp]
            let tail = rest[amp...]
            guard let semi = tail.prefix(12).firstIndex(of: ";") else {
                result += "&"
                rest = tail.dropFirst()
                continue
            }
            let name = String(tail[tail.index(after: amp)..<semi])
            var decoded: String?
            if name.hasPrefix("#x") || name.hasPrefix("#X") {
                decoded = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else if name.hasPrefix("#") {
                decoded = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else {
                decoded = entities[name]
            }
            if let decoded {
                result += decoded
                rest = tail[tail.index(after: semi)...]
            } else {
                result += "&"
                rest = tail.dropFirst()
            }
        }
        return result + rest
    }

    /// The text under the actions: the long description when there is one, led by the short
    /// summary if it says something else.
    static func summary(summary: String?, description: String?) -> String? {
        func filled(_ value: String?) -> String? {
            guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return plainText(value)
        }
        let short = filled(summary)
        guard let long = filled(description) else { return short }
        guard let short else { return long }
        var lead = short
        while let last = lead.last, last == "." || last == "…" || last == " " { lead.removeLast() }
        if long.contains(String(lead.prefix(60))) { return long }
        var trimmed = short
        while let last = trimmed.last, last.isWhitespace { trimmed.removeLast() }
        return "\(trimmed)\n\(long)"
    }

    static func summary(_ item: ShelfItem) -> String? { summary(summary: item.summary, description: item.description) }

    static func sizeFact(_ item: ShelfItem) -> DetailFact? {
        item.totalBytes > 0 ? DetailFact("Size", formatBytes(item.totalBytes)) : nil
    }

    /// "On this device" when complete, "Partly on this device" when some file is here, else no row.
    static func storedFact(_ item: ShelfItem, complete: Bool? = nil) -> DetailFact? {
        if complete ?? item.isCached { return DetailFact("Stored", "On this device") }
        return item.files.contains(where: \.isLocal) ? DetailFact("Stored", "Partly on this device") : nil
    }

    /// A file's role as a label: "-" becomes a space and the first letter is upper case.
    static func fileRole(_ role: String) -> String {
        ShelfRules.capitalized(role.replacingOccurrences(of: "-", with: " "))
    }

    /// Android's `formatActivityDuration`: "2h 05m", "12m" or "<1m".
    static func activityDuration(_ seconds: Int) -> String {
        let safe = max(seconds, 0)
        let hours = safe / 3600, minutes = safe % 3600 / 60
        if hours > 0 { return "\(hours)h \(String(format: "%02d", minutes))m" }
        return minutes > 0 ? "\(minutes)m" : "<1m"
    }

    struct Session: Equatable, Sendable {
        var start: Date
        var end: Date
        var activeSeconds: Int
    }

    /// "Time spent": the total, plus this week's time once it is a minute. Hidden under a minute.
    /// The week starts on Monday. A session that crosses its edge counts only its part inside.
    static func timeFact(_ sessions: [Session], now: Date = Date(), calendar: Calendar = .current) -> DetailFact? {
        let all = sessions.reduce(0) { $0 + $1.activeSeconds }
        guard all >= 60 else { return nil }
        var monday = calendar
        monday.firstWeekday = 2
        let today = monday.startOfDay(for: now)
        let back = (monday.component(.weekday, from: today) + 5) % 7
        let weekStart = monday.date(byAdding: .day, value: -back, to: today) ?? today
        let weekEnd = monday.date(byAdding: .day, value: 7, to: weekStart) ?? today
        var week = 0
        for session in sessions {
            let from = max(session.start, weekStart), to = min(session.end, weekEnd)
            guard to > from else { continue }
            let wall = max(session.end.timeIntervalSince(session.start) * 1000, 1)
            let allocated = max(Int(Double(session.activeSeconds) * (to.timeIntervalSince(from) * 1000) / wall), 1)
            week += min(allocated, session.activeSeconds)
        }
        return DetailFact("Time spent", week >= 60 ? "\(activityDuration(all)) · \(activityDuration(week)) this week" : activityDuration(all))
    }

    // MARK: Per kind

    /// Who, when and what, in one line under the title.
    static func byline(_ item: ShelfItem, members: [ShelfItem] = []) -> String? {
        func joined(_ parts: [String?]) -> String? {
            let kept = parts.compactMap { $0 }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            return kept.isEmpty ? nil : kept.joined(separator: " · ")
        }
        switch item.details {
        case .book(let d):
            return joined([d.author, year(d.published)]) ?? "Book"
        case .comic(let d):
            let series = d.series.flatMap { $0.lowercased() == item.title.lowercased() ? nil : $0 }
            let issue = d.volume.map { "Vol. \($0)" } ?? d.number.map { "Issue \(ShelfRules.cleanNumber($0))" }
            return joined([series, issue, d.year.map(String.init)]) ?? "Comic"
        case .game(let d):
            return d.platformName
        case .movie(let d):
            return joined([d.year.map(String.init), "Movie"])
        case .anime(let d):
            let episodes = members.isEmpty ? [item] : members
            let seasons = Set(episodes.compactMap { episode -> Int? in
                if case .anime(let e) = episode.details, e.season != 0 { return e.season }
                return nil
            }).count
            // The year is the box's own episode's, as on Android.
            return joined([d.year.map(String.init), seasons > 1 ? "\(seasons) seasons" : nil,
                           "\(episodes.count) \(episodes.count == 1 ? "episode" : "episodes")"])
        case .music(let d):
            let tracks = members.isEmpty ? [item] : members
            return joined([albumArtist(d), d.year.map(String.init) ?? year(d.date), "\(tracks.count) \(tracks.count == 1 ? "track" : "tracks")"])
        case .notebook(let d):
            return joined(["\(d.pageCount) \(d.pageCount == 1 ? "page" : "pages")",
                           d.paperStyle.isEmpty ? nil : ShelfRules.capitalized(d.paperStyle)]) ?? "Notebook"
        case .unknown:
            return ShelfRules.kindLabel(item)
        }
    }

    /// The four-digit year at the start of a date, or nil.
    static func year(_ date: String?) -> String? {
        guard let date else { return nil }
        let head = date.prefix(4)
        return head.count == 4 && head.allSatisfy(\.isNumber) ? String(head) : nil
    }

    /// The album artist, else the track artist. A blank one does not count.
    static func albumArtist(_ d: ShelfDetails.Music) -> String? {
        func filled(_ value: String?) -> String? { value.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } }
        return filled(d.albumArtist) ?? filled(d.artist)
    }

    static func hasNarration(_ item: ShelfItem) -> Bool { item.files.contains { $0.role == "narration" } }

    /// Android's `offlineComplete` for a book: the book's file is here, and its narration when it has one.
    static func bookComplete(_ item: ShelfItem) -> Bool {
        guard item.primaryFile?.isLocal == true else { return false }
        return item.files.first { $0.role == "narration" }?.isLocal ?? true
    }

    /// What a details page offers for a comic, a book or an unknown item.
    struct DocumentActions: Equatable, Sendable {
        /// The filled button's label. Nil when nothing here reads the file.
        var primary: String?
        /// The round download button's label. Nil hides it.
        var download: String?
        var remove = false
        var showsStatus = false
    }

    /// Android's `epubActions` and `pageDocumentActions`. An EPUB is complete with its narration,
    /// and can be finished. Anything the page reader opens (a comic, a PDF) needs only its own
    /// file. A book that is neither has no actions and no status line.
    static func documentActions(_ item: ShelfItem) -> DocumentActions {
        let active = ShelfRules.downloadActive(item)
        let failed = item.downloadState == .error
        let primaryLocal = item.primaryFile?.isLocal == true
        if item.kind != .comic, ShelfRules.isEPUB(item.primaryFile) {
            let label = failed ? "Retry download" : primaryLocal ? "Finish download" : "Download"
            return DocumentActions(primary: hasNarration(item) ? "Read or listen" : "Read",
                                   download: bookComplete(item) || active ? nil : label,
                                   remove: primaryLocal && !active, showsStatus: true)
        }
        if item.kind == .comic || ShelfRules.isPDF(item.primaryFile) {
            return DocumentActions(primary: "Read", download: primaryLocal || active ? nil : failed ? "Retry download" : "Download",
                                   remove: primaryLocal, showsStatus: true)
        }
        return DocumentActions()
    }

    /// "EPUB with narration", "EPUB" or "PDF".
    static func bookFormat(_ item: ShelfItem) -> String? {
        if ShelfRules.isEPUB(item.primaryFile) { return hasNarration(item) ? "EPUB with narration" : "EPUB" }
        return ShelfRules.isPDF(item.primaryFile) ? "PDF" : nil
    }

    static func readingDirection(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        switch value.lowercased() {
        case "rtl", "right-to-left": return "Right to left"
        case "ltr", "left-to-right": return "Left to right"
        default: return ShelfRules.capitalized(value)
        }
    }

    /// "RetroArch", "Play!", "Dolphin", else the type with "-" as spaces and capitalised.
    static func gameLauncherName(_ type: String) -> String {
        switch type.lowercased() {
        case "retroarch": "RetroArch"
        case "play": "Play!"
        case "dolphin": "Dolphin"
        default: ShelfRules.capitalized(type.replacingOccurrences(of: "-", with: " "))
        }
    }

    /// "N min" or "H hr M min" for an album, in whole minutes with the rest dropped.
    static func length(seconds: Double) -> String {
        let minutes = max(Int(seconds / 60), 1)
        return minutes >= 60 ? "\(minutes / 60) hr \(minutes % 60) min" : "\(minutes) min"
    }

    /// The "Plays in" fact. A PlayStation 2 or GameCube game has nothing to play it on an iPhone
    /// or iPad, and its page says so, so it names no emulator.
    static func playsIn(_ item: ShelfItem, launchType: String) -> String? {
        launchType.isEmpty || !ShelfRules.gamePlayableHere(item) ? nil : gameLauncherName(launchType)
    }

    static func millimetres(_ value: Double) -> String { ShelfRules.cleanNumber((value * 10).rounded() / 10) }

    /// The facts of an item, in Android's order. `members` are an album's tracks or a series' episodes.
    static func facts(_ item: ShelfItem, members: [ShelfItem] = []) -> [DetailFact] {
        var facts: [DetailFact] = []
        func add(_ label: String, _ value: String?) {
            if let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { facts.append(DetailFact(label, value)) }
        }
        func add(_ fact: DetailFact?) { if let fact { facts.append(fact) } }
        switch item.details {
        case .book(let d):
            add("Author", d.author)
            add("Series", d.series.map { series in d.number.map { "\(series) · Book \(ShelfRules.cleanNumber($0))" } ?? series })
            add("Publisher", d.publisher)
            add("Published", d.published.map { String($0.split(separator: "T", maxSplits: 1, omittingEmptySubsequences: false).first ?? "") })
            add("Pages", d.pageCount.map { ShelfRules.isEPUB(item.primaryFile) ? "About \($0)" : "\($0)" })
            add("Language", d.language.map(languageDisplayName))
            add("Genre", displayGenres(d.genres))
            add("ISBN", d.isbn)
            add("Format", bookFormat(item))
            add(sizeFact(item))
            add(storedFact(item, complete: bookComplete(item)))
        case .unknown:
            add("Format", bookFormat(item))
            add(sizeFact(item))
            add(storedFact(item, complete: bookComplete(item)))
        case .comic(let d):
            add("Series", d.series)
            add("Volume", d.volume.map(String.init))
            add("Issue", d.number.map(ShelfRules.cleanNumber))
            add("Publisher", d.publisher)
            add("Year", d.year.map(String.init))
            add("Pages", d.pageCount.map(String.init))
            add("Language", d.language.map(languageDisplayName))
            add("Reads", readingDirection(d.readingDirection))
            add("Genre", displayGenres(d.genres))
            add(sizeFact(item))
            add(storedFact(item, complete: item.primaryFile?.isLocal ?? false))
        case .game(let d):
            add("Platform", d.platformName)
            add("Language", d.language.map(languageDisplayName))
            add("Plays in", playsIn(item, launchType: d.launchType))
            add(sizeFact(item))
            add(storedFact(item))
        case .movie(let d):
            add("Year", d.year.map(String.init))
            add("Length", d.durationSeconds.map { "\($0 / 60) min" })
            add(sizeFact(item))
        case .anime(let d):
            let episodes = members.isEmpty ? [item] : members
            var seasons = Set<Int>()
            for episode in episodes {
                guard case .anime(let e) = episode.details else { continue }
                if e.season != 0 { seasons.insert(e.season) }
            }
            // The year and the languages are the series object's own, the codes as the server gives them.
            add("Year", d.year.map(String.init))
            add("Seasons", seasons.isEmpty ? nil : "\(seasons.count)")
            add("Episodes", "\(episodes.count)")
            add("Audio", d.audioLanguages.joined(separator: ", "))
            add("Subtitles", d.subtitleLanguages.joined(separator: ", "))
        case .music(let d):
            let tracks = members.isEmpty ? [item] : members
            let seconds = tracks.reduce(0.0) { total, track in
                if case .music(let t) = track.details { return total + (t.durationSeconds ?? 0) }
                return total
            }
            let local = tracks.filter(\.isCached).count
            add("Artist", albumArtist(d))
            add("Released", d.date)
            add("Tracks", "\(tracks.count)")
            add("Length", seconds > 0 ? length(seconds: seconds) : nil)
            add("Genre", displayGenres(d.genres))
            add("Format", d.codec?.uppercased())
            add(sizeFact(item))
            if local == tracks.count, local > 0 {
                add("Stored", "On this device")
            } else if local > 0 {
                add("Stored", "\(local) of \(tracks.count) tracks on this device")
            }
        case .notebook(let d):
            add("Pages", "\(d.pageCount)")
            add("Paper", d.paperStyle.isEmpty ? nil : ShelfRules.capitalized(d.paperStyle))
            add("Page size", "\(millimetres(d.pageWidthMm)) × \(millimetres(d.pageHeightMm)) mm")
            add("Binding", d.bindingStyle.isEmpty ? nil : ShelfRules.capitalized(d.bindingStyle))
            add("Cover", d.coverStyle.isEmpty ? nil : ShelfRules.capitalized(d.coverStyle))
        }
        return facts
    }

    /// The status line of a page document (a book or a comic) or a game.
    static func downloadStatus(_ item: ShelfItem, estimate: String? = nil) -> DetailPageStatus? {
        let progress = min(max(item.downloadProgress, 0), 1)
        let game = item.kind == .game
        switch item.downloadState {
        case .queued: return DetailPageStatus(text: "Waiting to download…", progress: game ? progress : nil)
        case .downloading:
            let text = "Downloading \(Int(progress * 100))%" + (game && estimate != nil ? " · \(estimate!)" : "")
            return DetailPageStatus(text: text, progress: progress)
        case .verifying: return DetailPageStatus(text: game ? "Verifying files…" : "Verifying download…", progress: game ? progress : nil)
        case .error: return DetailPageStatus(text: item.downloadError ?? "Download failed", isError: true)
        default: return nil
        }
    }

    /// An album's status: "Downloading. X of Y on this device", or the first track's error.
    static func albumStatus(_ tracks: [ShelfItem]) -> DetailPageStatus? {
        if tracks.contains(where: { ShelfRules.downloadActive($0) }) {
            let local = tracks.filter(\.isCached).count
            return DetailPageStatus(text: "Downloading. \(local) of \(tracks.count) on this device",
                                    progress: tracks.isEmpty ? nil : Double(local) / Double(tracks.count))
        }
        if let error = tracks.first(where: { $0.downloadState == .error }) {
            return DetailPageStatus(text: error.downloadError ?? "Download failed", isError: true)
        }
        return nil
    }

    /// Episodes by season, episode and sort title.
    static func orderedEpisodes(_ episodes: [ShelfItem]) -> [ShelfItem] {
        episodes.sorted { a, b in
            guard case .anime(let x) = a.details, case .anime(let y) = b.details else { return false }
            return (x.season, x.episode, a.sortTitle, a.id) < (y.season, y.episode, b.sortTitle, b.id)
        }
    }

    static func seasonHeading(_ season: Int) -> String { season == 0 ? "Specials and movies" : "Season \(season)" }

    /// "m:ss" for a track: whole seconds, rounded down. A length of 0 shows as "0:00".
    static func trackTime(_ seconds: Double?) -> String? {
        guard let seconds, seconds.isFinite else { return nil }
        let whole = max(Int(seconds), 0)
        return "\(whole / 60):\(String(format: "%02d", whole % 60))"
    }

    /// What stands before a track's title: its number, after "disc." when the album has more than
    /// one disc. A track with no number shows "-", after the disc too.
    static func trackLead(_ d: ShelfDetails.Music) -> String {
        let prefix = (d.discTotal ?? 1) > 1 ? "\(d.discNumber ?? 1)." : ""
        return prefix + (d.trackNumber.map(String.init) ?? "-")
    }

    /// "N min" under an episode: whole minutes, at least one, for any known length.
    static func episodeMinutes(_ seconds: Double?) -> String? {
        seconds.flatMap { $0.isFinite ? "\(max(Int($0 / 60), 1)) min" : nil }
    }
}
