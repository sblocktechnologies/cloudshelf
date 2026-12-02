import Foundation

/// The album grid's sort choices (`MusicSort` in `MusicHomeScreen.kt`).
nonisolated enum MusicSort: String, CaseIterable, Sendable {
    case title, artist, year

    var label: String {
        switch self {
        case .title: "Title"
        case .artist: "Artist"
        case .year: "Year"
        }
    }
}

/// One artist of a library, as the music home's bubbles and the artist screen show it.
nonisolated struct MusicArtist: Hashable, Identifiable, Sendable {
    var libraryId: String
    var artistId: String
    var name: String
    var albumCount: Int
    var artworkURL: URL?

    var id: String { "\(libraryId):\(artistId)" }
}

/// The music screens' rules, ported from `MusicHomeScreen.kt`, `PlaylistScreen.kt` and
/// `MusicDetailScreen.kt`. Pure functions, so the tests pin them.
nonisolated enum MusicBrowse {
    static let favoritesID = "favorites"
    static let recentLimit = 12

    static func music(_ item: ShelfItem) -> ShelfDetails.Music? {
        if case .music(let details) = item.details { return details }
        return nil
    }

    /// Artists by (library, artist ID), named by their first track, ordered by name then ID.
    /// The picture is the first backdrop, else the first cover.
    static func artists(_ tracks: [ShelfItem]) -> [MusicArtist] {
        var order: [String] = []
        var groups: [String: [ShelfItem]] = [:]
        for track in tracks {
            guard let details = music(track) else { continue }
            let key = "\(track.libraryId)\u{0}\(details.artistId)"
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(track)
        }
        return order.compactMap { key -> MusicArtist? in
            guard let members = groups[key], let first = members.first, let details = music(first) else { return nil }
            let backdrop = members.lazy.compactMap { $0.artwork["background"]?.first ?? $0.artwork["backdrop"]?.first }.first
            return MusicArtist(libraryId: first.libraryId, artistId: details.artistId, name: details.artist,
                               albumCount: Set(members.compactMap { music($0)?.albumId }).count,
                               artworkURL: backdrop ?? members.lazy.compactMap(\.coverURL).first)
        }
        .sorted { (ShelfRules.alphabeticalTitleSortKey($0.name), $0.artistId) < (ShelfRules.alphabeticalTitleSortKey($1.name), $1.artistId) }
    }

    /// Trimmed, non-blank, distinct genres of the albums, ordered without case.
    static func genres(_ albums: [ShelfItem]) -> [String] {
        var seen = Set<String>()
        return albums.flatMap { music($0)?.genres ?? [] }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .sorted { $0.lowercased() < $1.lowercased() }
    }

    /// Albums sorted the chosen way, with an optional genre and search filter. Title keeps the
    /// order given. Year is newest first, with unknown years last.
    static func sortedAlbums(_ albums: [ShelfItem], sort: MusicSort, genre: String?, query: String) -> [ShelfItem] {
        let blank = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let filtered = albums.filter { album in
            let details = music(album)
            let genreMatches = genre.map { wanted in details?.genres.contains { $0.caseInsensitiveCompare(wanted) == .orderedSame } == true } ?? true
            return genreMatches && (blank || ShelfRules.searchableText(album).range(of: query, options: .caseInsensitive) != nil)
        }
        func key(_ item: ShelfItem) -> String { ShelfRules.alphabeticalTitleSortKey(item.sortTitle) }
        switch sort {
        case .title:
            return filtered
        case .artist:
            return stable(filtered) {
                (ShelfRules.alphabeticalTitleSortKey(music($0)?.artist ?? ""), key($0)) < (ShelfRules.alphabeticalTitleSortKey(music($1)?.artist ?? ""), key($1))
            }
        case .year:
            return stable(filtered) {
                let (a, b) = (music($0)?.year ?? Int.min, music($1)?.year ?? Int.min)
                return a != b ? a > b : key($0) < key($1)
            }
        }
    }

    private static func stable(_ items: [ShelfItem], _ before: (ShelfItem, ShelfItem) -> Bool) -> [ShelfItem] {
        items.enumerated().sorted { a, b in
            if before(a.element, b.element) { return true }
            if before(b.element, a.element) { return false }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// Albums of the tracks played most recently, newest first, without repeats.
    static func recentlyPlayedAlbums(history: [String], tracks: [ShelfItem], albums: [ShelfItem], limit: Int = recentLimit) -> [ShelfItem] {
        func key(_ item: ShelfItem) -> String? { music(item).map { "\($0.albumId)\u{0}\(item.libraryId)" } }
        var albumOf: [String: String] = [:]
        for track in tracks { albumOf[track.id] = key(track) }
        var byAlbum: [String: ShelfItem] = [:]
        for album in albums { if let key = key(album) { byAlbum[key] = album } }
        var seen = Set<String>()
        return Array(history.compactMap { albumOf[$0] }.filter { seen.insert($0).inserted }.compactMap { byAlbum[$0] }.prefix(limit))
    }

    /// Favorites in Android's order: by track ID, not by when they were added.
    static func favoriteIDs(_ favorites: Set<String>) -> [String] { favorites.sorted() }

    /// The first four distinct covers of a track list, for its mosaic.
    static func covers(_ tracks: [ShelfItem]) -> [URL] {
        var seen = Set<URL>()
        return Array(tracks.compactMap(\.coverURL).filter { seen.insert($0).inserted }.prefix(4))
    }

    static func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }
    static func tracks(_ n: Int) -> String { count(n, "track", "tracks") }
    static func albums(_ n: Int) -> String { count(n, "album", "albums") }

    /// "N tracks · m:ss", with " · not synced yet" for a playlist the server has not seen.
    static func playlistLine(tracks list: [ShelfItem], synced: Bool) -> String {
        let seconds = list.reduce(0.0) { $0 + (music($1)?.durationSeconds ?? 0) }
        return "\(tracks(list.count)) · \(MusicRules.formatPlaybackTime(ms: Int64(seconds * 1000)))" + (synced ? "" : " · not synced yet")
    }

    // MARK: Layout

    static func isCompact(width: Double) -> Bool { width < 600 }
    static func margin(width: Double) -> Double { isCompact(width: width) ? 16 : 24 }
    static let gridGap = 14.0

    /// Album columns: one per 150 points on a narrow screen, per 180 otherwise, never fewer than two.
    static func columns(width: Double) -> Int { max(Int(width / (isCompact(width: width) ? 150 : 180)), 2) }

    /// Now Playing puts the art beside the controls from this width.
    static func nowPlayingIsWide(width: Double) -> Bool { width > 640 }

    static func artSize(width: Double, height: Double) -> Double {
        max(min(nowPlayingIsWide(width: width) ? height * 0.62 : width * 0.74, 420), 0)
    }

    /// The wide Now Playing row, inside its 32 point margins and around its 40 point gap: the art's
    /// box has weight 1 and the controls weight 1.1, held to 520 points. What the cap leaves stays
    /// empty at the end of the row, as in Compose.
    static func nowPlayingColumns(width: Double) -> (art: Double, controls: Double) {
        let free = max(width - 64 - 40, 0)
        return (free / 2.1, min(free * 1.1 / 2.1, 520))
    }

    /// Where a dragged row lands: its index plus the rows it was dragged over, kept inside the list.
    static func dropIndex(from index: Int, offset: Double, rowHeight: Double, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(max(index + Int((offset / max(rowHeight, 1)).rounded()), 0), count - 1)
    }

    // MARK: Words

    /// A chip's speed: "Normal" for 1, else Kotlin's float text and a multiplication sign.
    static func speedLabel(_ speed: Double) -> String {
        if speed == 1 { return "Normal" }
        return (speed == speed.rounded() ? String(format: "%.1f", speed) : "\(speed)") + "×"
    }

    static func bandLabel(_ hz: Double) -> String { hz >= 1000 ? "\(Int(hz) / 1000)k" : "\(Int(hz))" }

    /// What the Sound sheet says beside Equalizer.
    static func equalizerSummary(_ sound: SoundSettings) -> String {
        !sound.equalizerEnabled ? "Off" : sound.presetName ?? "Custom"
    }

    /// "this iPhone" or "this iPad" where Android says "this phone".
    static func downloadMark(_ item: ShelfItem) -> String? {
        if item.isCached { return "On this device" }
        if ShelfRules.downloadActive(item) { return "Downloading" }
        return item.downloadState == .error ? "Download failed" : nil
    }
}
