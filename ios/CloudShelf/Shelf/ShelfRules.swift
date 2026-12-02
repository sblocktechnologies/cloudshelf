import Foundation

/// The shelf's rules, ported from Android's MediaPresentation.kt, ImmersiveShelfScreen.kt,
/// ShelfSelection.kt and RecentShelf.kt. Pure functions, so the tests pin them.
nonisolated enum ShelfRules {
    // MARK: Shelf objects

    /// One object per item that is not music or anime, one per album and one per series, in
    /// alphabetical order. An album or series is its representative track or episode with the
    /// group's title, artwork, files and download state.
    static func albumFirstItems(_ items: [ShelfItem], query: String = "", offlineOnly: Bool = false) -> [ShelfItem] {
        let blank = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        func matches(_ item: ShelfItem) -> Bool { blank || searchableText(item).localizedCaseInsensitiveContains(query) }
        let plain = items.filter { $0.kind != .music && $0.kind != .anime && (!offlineOnly || $0.isCached) && matches($0) }

        var seriesOrder: [String] = []
        var seriesGroups: [String: [ShelfItem]] = [:]
        var albumOrder: [String] = []
        var albumGroups: [String: [ShelfItem]] = [:]
        for item in items {
            switch (item.kind, item.details) {
            case (.anime, .anime(let d)):
                let key = "\(item.libraryId)\u{0}\(d.seriesId)"
                if seriesGroups[key] == nil { seriesOrder.append(key) }
                seriesGroups[key, default: []].append(item)
            case (.music, .music(let d)):
                let key = "\(item.libraryId)\u{0}\(d.albumId)"
                if albumGroups[key] == nil { albumOrder.append(key) }
                albumGroups[key, default: []].append(item)
            default: break
            }
        }

        let series: [ShelfItem] = seriesOrder.compactMap { key in
            let episodes = seriesGroups[key] ?? []
            if !episodes.contains(where: matches) || (offlineOnly && !episodes.allSatisfy(\.isCached)) { return nil }
            let ordered = episodes.sorted { a, b in
                guard case .anime(let x) = a.details, case .anime(let y) = b.details else { return false }
                return (x.season, x.episode, a.sortTitle, a.id) < (y.season, y.episode, b.sortTitle, b.id)
            }
            var object = ordered.first { $0.coverURL != nil } ?? ordered[0]
            guard case .anime(let detail) = object.details else { return nil }
            let seasons = Set(episodes.compactMap { item -> Int? in
                if case .anime(let d) = item.details { return d.season }
                return nil
            })
            object.title = detail.series
            object.sortTitle = detail.series
            object.summary = "\(seasons.count) seasons · \(episodes.count) videos"
            object.files = ordered.flatMap(\.files)
            return object
        }

        let albums: [ShelfItem] = albumOrder.compactMap { key in
            let tracks = albumGroups[key] ?? []
            if !tracks.contains(where: matches) || (offlineOnly && !tracks.allSatisfy(\.isCached)) { return nil }
            let ordered = orderedAlbumTracks(tracks)
            var object = ordered.first { $0.coverURL != nil } ?? ordered[0]
            guard case .music(var details) = object.details else { return nil }
            var artwork: [String: [URL]] = [:]
            for track in ordered {
                for (role, urls) in track.artwork { artwork[role, default: []].append(contentsOf: urls) }
            }
            artwork = artwork.mapValues { urls in
                Array(Set(urls)).sorted { $0.absoluteString < $1.absoluteString }
            }
            let state: ShelfDownloadState =
                ordered.allSatisfy(\.isCached) ? .cached
                : ordered.contains { $0.downloadState == .error } ? .error
                : ordered.contains { $0.downloadState == .verifying } ? .verifying
                : ordered.contains { $0.downloadState == .downloading } ? .downloading
                : ordered.contains { $0.downloadState == .queued } ? .queued
                : ordered.contains(where: \.isCached) ? .stale : .remote
            let total = max(ordered.reduce(Int64(0)) { $0 + $1.totalBytes }, 1)
            let completed = ordered.reduce(Int64(0)) { $0 + Int64(Double($1.totalBytes) * min(max($1.downloadProgress, 0), 1)) }
            let artist = details.albumArtist ?? details.artist
            object.title = details.album
            object.sortTitle = details.albumSort ?? details.album
            object.summary = "\(artist) · \(ordered.count) \(ordered.count == 1 ? "track" : "tracks")"
            object.artwork = artwork
            object.files = ordered.flatMap(\.files)
            details.artist = artist
            object.details = .music(details)
            object.downloadState = state
            object.downloadProgress = Double(completed) / Double(total)
            object.downloadError = ordered.lazy.compactMap(\.downloadError).first
            return object
        }

        return (plain + series + albums).sorted { a, b in
            (alphabeticalTitleSortKey(a.sortTitle), a.sortTitle.lowercased(), a.id)
                < (alphabeticalTitleSortKey(b.sortTitle), b.sortTitle.lowercased(), b.id)
        }
    }

    /// An album's tracks by disc, track number, sort title and id.
    static func orderedAlbumTracks(_ tracks: [ShelfItem]) -> [ShelfItem] {
        tracks.sorted { a, b in
            guard case .music(let x) = a.details, case .music(let y) = b.details else { return false }
            return (x.discNumber ?? 1, x.trackNumber ?? Int.max, a.sortTitle, a.id)
                < (y.discNumber ?? 1, y.trackNumber ?? Int.max, b.sortTitle, b.id)
        }
    }

    /// A leading "The" is skipped when sorting. The shown title keeps it.
    static func alphabeticalTitleSortKey(_ value: String) -> String {
        let title = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard title.lowercased().hasPrefix("the ") else { return title.lowercased() }
        let rest = String(title.dropFirst(4)).drop { $0.isWhitespace }
        return (rest.isEmpty ? title : String(rest)).lowercased()
    }

    /// Libraries in server order, each one's objects alphabetical, then objects of unknown libraries.
    static func allCollectionShelfItems(libraryIDs: [String], items: [ShelfItem]) -> [ShelfItem] {
        let editions = albumFirstItems(items)
        let byLibrary = Dictionary(grouping: editions, by: \.libraryId)
        let known = libraryIDs.flatMap { byLibrary[$0] ?? [] }
        let knownIDs = Set(libraryIDs)
        return known + editions.filter { !knownIDs.contains($0.libraryId) }
    }

    // MARK: Words

    static func kindLabel(_ item: ShelfItem) -> String {
        switch item.kind {
        case .game:
            if case .game(let d) = item.details { return d.platformName }
            return "Game"
        case .comic: return "Comic"
        case .book: return "Book"
        case .movie: return "Movie"
        case .anime: return "Video series"
        case .music: return "Album"
        case .notebook: return "Notebook"
        case .unknown: return "Media"
        }
    }

    static func subtitle(_ item: ShelfItem) -> String? {
        switch item.details {
        case .game(let d): return d.platformName
        case .comic(let d):
            return distinct([d.series, d.number.map { "Issue \(cleanNumber($0))" }]).joined(separator: " · ")
        case .book(let d): return distinct([d.author, d.series]).joined(separator: " · ")
        case .movie(let d): return d.year.map(String.init)
        case .anime(let d):
            // As on Android, a series shows its representative episode's line, not its summary.
            return ["Season \(d.season)", d.episode > 0 ? "Episode \(d.episode)" : nil, d.year.map(String.init)]
                .compactMap { $0 }.joined(separator: " · ")
        case .music(let d):
            if let summary = item.summary { return summary }
            return distinct([d.albumArtist ?? d.artist, d.album].map { $0.isEmpty ? nil : $0 }).joined(separator: " · ")
        case .notebook(let d):
            return "\(d.pageCount) pages · \(capitalized(d.paperStyle)) · \(capitalized(d.bindingStyle))"
        case .unknown: return item.summary
        }
    }

    private static let releaseSuffix = try! NSRegularExpression(
        pattern: #"\s*(?:\((?:Japan|USA|Europe|World|Korea|Australia|Canada|Brazil|Asia|J|U|E|Rev(?:ision)?\s*\d+|NDSi Enhanced)\)|\[(?:!|b\d*|h\d*|f\d*|t\d*|C)\])\s*$"#,
        options: [.caseInsensitive])

    /// The title without release and dump tags at its end. Search and the catalog keep them.
    static func shelfTitle(_ item: ShelfItem) -> String { shelfTitle(item.title) }

    static func shelfTitle(_ raw: String) -> String {
        var title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while true {
            let range = NSRange(title.startIndex..., in: title)
            var cleaned = releaseSuffix.stringByReplacingMatches(in: title, range: range, withTemplate: "")
            while let last = cleaned.last, last.isWhitespace { cleaned.removeLast() }
            if cleaned == title || cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return title }
            title = cleaned
        }
    }

    static func searchableText(_ item: ShelfItem) -> String {
        var parts: [String?] = [item.title, item.summary, item.description]
        switch item.details {
        case .comic(let d): parts += [d.series, d.publisher, d.year.map(String.init)] + d.genres
        case .book(let d): parts += [d.author, d.series, d.publisher, d.published, d.isbn, d.language] + d.genres
        case .game(let d): parts.append(d.platformName)
        case .movie(let d): parts.append(d.year.map(String.init))
        case .anime(let d):
            parts += [d.series, d.episodeTitle ?? "", "\(d.series) season \(d.season) episode \(d.episode)",
                      d.container ?? "", d.videoCodec ?? ""] + d.audioLanguages + d.subtitleLanguages
        case .music(let d): parts += [d.artist, d.album, d.albumArtist ?? "", d.date ?? "", d.codec ?? ""] + d.genres
        case .notebook(let d):
            parts += [d.paperStyle, d.bindingStyle, d.coverStyle, "\(d.pageWidthMm) \(d.pageHeightMm)", "notebook"]
        case .unknown: break
        }
        return parts.compactMap { $0 }.joined(separator: " ")
    }

    /// What VoiceOver says for a card: title, subtitle, kind and download state, without repeats.
    static func cardDescription(_ item: ShelfItem) -> String {
        var parts = [item.title]
        if let line = subtitle(item), !line.trimmingCharacters(in: .whitespaces).isEmpty { parts.append(line) }
        parts.append(kindLabel(item))
        switch item.downloadState {
        case .downloading: parts.append("Downloading \(percent(item)) percent")
        case .verifying: parts.append("Verifying download")
        case .error: parts.append("Download failed")
        default: break
        }
        var seen = Set<String>()
        return parts.filter { seen.insert($0).inserted }.joined(separator: ", ")
    }

    /// The one word for starting an item, the same on the shelf and on its details page.
    static func openVerb(_ kind: ShelfKind) -> String {
        switch kind {
        case .book, .comic, .unknown: "Read"
        case .music, .anime, .movie, .game: "Play"
        case .notebook: "Open"
        }
    }

    static func openVerbSymbol(_ kind: ShelfKind) -> String {
        switch kind {
        case .book, .comic, .unknown: "book"
        case .music, .anime, .movie, .game: "play.fill"
        case .notebook: "pencil"
        }
    }

    // MARK: The filled button

    enum Primary: Equatable, Sendable { case none, download, open, details }

    static func isPDF(_ file: ShelfFile?) -> Bool {
        guard let file else { return false }
        return file.mediaType.lowercased() == "application/pdf" || file.name.lowercased().hasSuffix(".pdf")
    }

    static func isEPUB(_ file: ShelfFile?) -> Bool {
        guard let file else { return false }
        return file.mediaType.lowercased() == "application/epub+zip" || file.name.lowercased().hasSuffix(".epub")
    }

    static func canRead(_ item: ShelfItem) -> Bool {
        switch item.kind {
        case .comic: true
        case .book, .unknown: isPDF(item.primaryFile) || isEPUB(item.primaryFile)
        default: false
        }
    }

    /// A game that is not fully on the device. On iOS only one that something here can run.
    static func canDownload(_ item: ShelfItem, gamesOpenHere: (ShelfItem) -> Bool = gamePlayableHere) -> Bool {
        item.kind == .game && !item.isCached && gamesOpenHere(item)
    }

    static func downloadActive(_ item: ShelfItem) -> Bool {
        [.queued, .downloading, .verifying].contains(item.downloadState)
    }

    /// PS2 and GameCube games have nothing to run them on an iPhone or iPad.
    static func gamePlayableHere(_ item: ShelfItem) -> Bool {
        guard case .game(let d) = item.details else { return false }
        return !["ps2", "gc", "gamecube"].contains(d.platformId.lowercased())
    }

    /// Android's rule. `gamesOpenHere` is the iOS seam: a game on the device can be opened only
    /// when something here can take it.
    static func canOpen(_ item: ShelfItem, gamesOpenHere: (ShelfItem) -> Bool = gamePlayableHere) -> Bool {
        switch item.kind {
        case .game: item.isCached && gamesOpenHere(item)
        case .book, .unknown: canRead(item)
        case .movie: false
        case .comic, .anime, .music, .notebook: true
        }
    }

    /// What the filled button does, and so what a tap on a selected item does.
    static func primary(_ item: ShelfItem) -> Primary {
        if downloadActive(item) { return .none }
        if canDownload(item) { return .download }
        if canOpen(item) { return .open }
        return .details
    }

    static func primaryLabel(_ item: ShelfItem) -> String {
        if item.downloadState == .queued { return "Waiting…" }
        if item.downloadState == .verifying { return "Verifying…" }
        if downloadActive(item) { return "Downloading \(percent(item))%" }
        if canDownload(item) { return "Download" }
        if canOpen(item) { return openVerb(item.kind) }
        return "Details"
    }

    static func primarySymbol(_ item: ShelfItem) -> String {
        if canDownload(item) || downloadActive(item) { return "arrow.down.circle" }
        return canOpen(item) ? openVerbSymbol(item.kind) : "info.circle"
    }

    /// What a second activation does, for the spoken description of a selected object.
    static func selectedActionDescription(_ item: ShelfItem) -> String {
        if downloadActive(item) { return "downloading" }
        if canDownload(item) { return "activate again to download" }
        if canOpen(item) { return "activate again to \(openVerb(item.kind).lowercased())" }
        return "activate again for details"
    }

    /// The quiet line under the title: the subtitle, or the kind when there is none.
    static func aboutLine(_ item: ShelfItem) -> String {
        if let line = subtitle(item), !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return line }
        return kindLabel(item)
    }

    // MARK: Recent and Recently Added

    static let recentLimit = 50
    static let recentlyAddedPerKind = 5

    private static func objectKey(_ item: ShelfItem) -> String {
        switch item.details {
        case .music(let d): "music:\(item.libraryId):\(d.albumId)"
        case .anime(let d): "anime:\(item.libraryId):\(d.seriesId)"
        default: "item:\(item.id)"
        }
    }

    private static func newestFirst(_ a: (ShelfItem, Int64), _ b: (ShelfItem, Int64)) -> Bool {
        if a.1 != b.1 { return a.1 > b.1 }
        return (a.0.sortTitle, a.0.id) < (b.0.sortTitle, b.0.id)
    }

    /// The shelf objects opened most recently, newest first. `lastOpened` is epoch milliseconds
    /// per item id, from the on-device history and from activity sessions.
    static func recentlyOpened(lastOpened: [String: Int64], items: [ShelfItem], limit: Int = recentLimit) -> [ShelfItem] {
        if lastOpened.isEmpty || items.isEmpty { return [] }
        let objects = Dictionary(albumFirstItems(items).map { (objectKey($0), $0) }, uniquingKeysWith: { a, _ in a })
        var byObject: [String: (ShelfItem, Int64)] = [:]
        for item in items {
            guard let openedAt = lastOpened[item.id], let object = objects[objectKey(item)] else { continue }
            if let current = byObject[object.id], current.1 >= openedAt { continue }
            byObject[object.id] = (object, openedAt)
        }
        return byObject.values.sorted(by: newestFirst).prefix(limit).map(\.0)
    }

    /// The shelf objects that entered the catalog most recently, newest first, keeping at least
    /// the newest few of each kind. Chapters of one comic series count as one object.
    static func recentlyAdded(_ items: [ShelfItem], limit: Int = recentLimit, perKind: Int = recentlyAddedPerKind) -> [ShelfItem] {
        if !items.contains(where: { $0.addedAt != nil }) { return [] }
        let objects = Dictionary(albumFirstItems(items).map { (objectKey($0), $0) }, uniquingKeysWith: { a, _ in a })
        var byObject: [String: (ShelfItem, Int64)] = [:]
        for item in items {
            guard let addedAt = item.addedAt, let object = objects[objectKey(item)] else { continue }
            var key = objectKey(item)
            if case .comic(let d) = item.details, let series = d.series, !series.trimmingCharacters(in: .whitespaces).isEmpty {
                key = "comic:\(item.libraryId):\(series)"
            }
            if let current = byObject[key], current.1 >= addedAt { continue }
            byObject[key] = (object, addedAt)
        }
        let ranked = byObject.values.sorted(by: newestFirst)
        var kept: [ShelfKind: Int] = [:]
        var reserved = ranked.filter { pair in
            kept[pair.0.kind, default: 0] += 1
            return kept[pair.0.kind]! <= perKind
        }
        reserved = Array(reserved.prefix(limit))
        let reservedIDs = Set(reserved.map(\.0.id))
        let rest = ranked.filter { !reservedIDs.contains($0.0.id) }.prefix(limit - reserved.count)
        return (reserved + rest).sorted(by: newestFirst).map(\.0)
    }

    // MARK: Related items

    /// Same series first, then the rest of the same library in catalog order, without the item.
    static func relatedItems(_ item: ShelfItem, in items: [ShelfItem], limit: Int = 12) -> [ShelfItem] {
        let sameLibrary = items.filter { $0.id != item.id && $0.libraryId == item.libraryId }
        var sameSeries: [ShelfItem] = []
        switch item.details {
        case .comic(let d):
            if let series = d.series {
                sameSeries = sameLibrary.filter {
                    if case .comic(let other) = $0.details { return other.series?.lowercased() == series.lowercased() }
                    return false
                }
            }
        case .book(let d):
            if let series = d.series {
                sameSeries = sameLibrary.filter {
                    if case .book(let other) = $0.details { return other.series?.lowercased() == series.lowercased() }
                    return false
                }
            }
        case .notebook(let d):
            sameSeries = sameLibrary.filter {
                if case .notebook(let other) = $0.details { return other.paperStyle == d.paperStyle }
                return false
            }
        default: break
        }
        var seen = Set<String>()
        return Array((sameSeries + sameLibrary).filter { seen.insert($0.id).inserted }.prefix(limit))
    }

    /// The episode Play on a series starts with: the shelf object's own episode, as on Android,
    /// else the first by season and episode.
    static func seriesStart(_ object: ShelfItem, episodes: [ShelfItem]) -> ShelfItem? {
        if let own = episodes.first(where: { $0.id == object.id }) { return own }
        return episodes.min { a, b in
            guard case .anime(let x) = a.details, case .anime(let y) = b.details else { return false }
            return (x.season, x.episode, a.sortTitle, a.id) < (y.season, y.episode, b.sortTitle, b.id)
        }
    }

    // MARK: Small helpers

    static func percent(_ item: ShelfItem) -> Int { Int(min(max(item.downloadProgress, 0), 1) * 100) }

    /// How full the bar at the foot of a cover is, or nil when it has none: only a download that
    /// is running or being verified shows one.
    static func coverBarProgress(_ item: ShelfItem) -> Double? {
        guard item.downloadState == .downloading || item.downloadState == .verifying else { return nil }
        return min(max(item.downloadProgress, 0), 1)
    }

    static func cleanNumber(_ value: Double) -> String {
        value.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(value)) : String(value)
    }

    static func capitalized(_ value: String) -> String {
        value.prefix(1).uppercased() + value.dropFirst()
    }

    private static func distinct(_ values: [String?]) -> [String] {
        var seen = Set<String>()
        return values.compactMap { $0 }.filter { seen.insert($0).inserted }
    }
}

/// The speed and time left of a running download. Android's DownloadEstimate.kt.
nonisolated struct ShelfDownloadEstimate: Equatable, Sendable {
    var bytesPerSecond: Int64
    var secondsRemaining: Int64

    /// "1.7 MB/s · 9 min left".
    var text: String {
        let speed = bytesPerSecond >= 1_000_000
            ? String(format: "%.1f MB/s", locale: Locale(identifier: "en_US_POSIX"), Double(bytesPerSecond) / 1_000_000)
            : "\(max(bytesPerSecond / 1000, 1)) KB/s"
        let remaining: String
        if secondsRemaining < 60 {
            remaining = "\(max(secondsRemaining, 1)) sec left"
        } else if secondsRemaining < 3600 {
            remaining = "\(Int64((Double(secondsRemaining) / 60).rounded(.up))) min left"
        } else {
            let hours = secondsRemaining / 3600
            let minutes = Int64((Double(secondsRemaining % 3600) / 60).rounded(.up))
            remaining = minutes == 0 ? "\(hours) hr left" : "\(hours) hr \(minutes) min left"
        }
        return "\(speed) · \(remaining)"
    }
}

/// Samples a download's progress into an estimate: a new speed sample needs 750 ms and more
/// bytes, and the speed is smoothed 75 percent old, 25 percent new.
nonisolated struct ShelfDownloadEstimator: Sendable {
    private var previousBytes: Int64 = 0
    private var previousTime: Int64 = 0
    private var smoothedSpeed = 0.0
    private(set) var estimate: ShelfDownloadEstimate?

    /// `now` is a steady clock in milliseconds, above zero.
    mutating func sample(state: ShelfDownloadState, progress: Double, totalBytes: Int64, now: Int64) {
        guard state == .downloading else {
            self = ShelfDownloadEstimator()
            return
        }
        let total = max(totalBytes, 1)
        let bytes = Int64(min(max(progress, 0), 1) * Double(total))
        if previousTime == 0 || bytes < previousBytes {
            previousBytes = bytes
            previousTime = now
            estimate = nil
            return
        }
        let elapsed = now - previousTime
        let added = bytes - previousBytes
        guard elapsed >= 750, added > 0 else { return }
        let current = Double(added) * 1000 / Double(elapsed)
        smoothedSpeed = smoothedSpeed == 0 ? current : smoothedSpeed * 0.75 + current * 0.25
        let remaining = max(total - bytes, 0)
        estimate = ShelfDownloadEstimate(bytesPerSecond: max(Int64(smoothedSpeed.rounded()), 1),
                                    secondsRemaining: max(Int64((Double(remaining) / smoothedSpeed).rounded()), 0))
        previousBytes = bytes
        previousTime = now
    }
}
