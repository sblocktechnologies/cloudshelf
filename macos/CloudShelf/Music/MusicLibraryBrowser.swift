import Foundation

/// A node of the music browse tree: a folder, or a playable track with its catalog ID.
nonisolated struct MusicBrowseEntry: Equatable, Sendable {
    var id: String
    var title: String
    var subtitle: String?
    var artwork: URL?
    /// The catalog track, for a playable node. Nil for a folder.
    var trackID: String?

    var browsable: Bool { trackID == nil }
}

/// The browse tree, the "what to queue" rule and the spoken search of Android's
/// `MusicLibraryBrowser.kt`, as pure functions. Folders carry prefixed IDs and tracks use their
/// catalog ID. Nothing shows this tree yet: a car screen or a "play …" intent would be built on it.
nonisolated enum MusicLibraryBrowser {
    static let root = "root", recent = "recent", albums = "albums", artists = "artists", playlists = "playlists", favorites = "favorites"
    static let albumPrefix = "album:", artistPrefix = "artist:", playlistPrefix = "playlist:"
    static let recentLimit = 50

    static func albumID(libraryID: String, albumID: String) -> String { "\(albumPrefix)\(libraryID):\(albumID)" }
    static func artistID(libraryID: String, artistID: String) -> String { "\(artistPrefix)\(libraryID):\(artistID)" }
    static func playlistID(_ id: String) -> String { "\(playlistPrefix)\(id)" }

    /// Favorites, playlists and play history, as the tree reads them.
    struct State: Sendable {
        var favorites: Set<String> = []
        var playlists: [MusicPlaylistRecord] = []
        /// Track IDs, newest first.
        var history: [String] = []
    }

    static func playableTracks(_ items: [MediaItem]) -> [MediaItem] {
        items.filter { $0.media?.music != nil && $0.primaryFile != nil }
    }

    /// Disc, then track number (none last), then sort title.
    static func orderedAlbumTracks(_ tracks: [MediaItem]) -> [MediaItem] {
        tracks.sorted { a, b in
            let x = a.media?.music, y = b.media?.music
            return (x?.discNumber ?? 1, x?.trackNumber ?? Int.max, a.sortTitle ?? a.title, a.id)
                < (y?.discNumber ?? 1, y?.trackNumber ?? Int.max, b.sortTitle ?? b.title, b.id)
        }
    }

    /// A leading "The" does not count when titles are put in order.
    static func alphabeticalKey(_ value: String) -> String {
        let title = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard title.lowercased().hasPrefix("the ") else { return title.lowercased() }
        let rest = String(title.dropFirst(4)).drop { $0.isWhitespace }
        return (rest.isEmpty ? title : String(rest)).lowercased()
    }

    /// The children of a folder. Empty for an unknown ID and for a track.
    static func children(of parentID: String, tracks: [MediaItem], state: State) -> [MusicBrowseEntry] {
        let music = playableTracks(tracks)
        let byID = Dictionary(music.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        switch parentID {
        case root:
            return [MusicBrowseEntry(id: recent, title: "Recently played"), MusicBrowseEntry(id: albums, title: "Albums"),
                    MusicBrowseEntry(id: artists, title: "Artists"), MusicBrowseEntry(id: playlists, title: "Playlists"),
                    MusicBrowseEntry(id: favorites, title: "Favorites")]
        case recent:
            return Array(MusicLocalState.distinct(state.history).compactMap { byID[$0] }.prefix(recentLimit)).map(entry)
        case albums:
            return albumFolders(music)
        case artists:
            return artistFolders(music)
        case playlists:
            return state.playlists.map { playlist in
                MusicBrowseEntry(id: playlistID(playlist.id), title: playlist.name, subtitle: "\(playlist.trackIds.count) tracks",
                                 artwork: playlist.trackIds.lazy.compactMap { byID[$0]?.cover }.first)
            }
        case favorites:
            return state.favorites.compactMap { byID[$0] }
                .sorted { (alphabeticalKey($0.sortTitle ?? $0.title), $0.id) < (alphabeticalKey($1.sortTitle ?? $1.title), $1.id) }.map(entry)
        default:
            if parentID.hasPrefix(albumPrefix) { return albumTracks(parentID, music).map(entry) }
            if parentID.hasPrefix(artistPrefix) {
                let (library, artist) = split(parentID, artistPrefix)
                return albumFolders(music.filter { $0.libraryId == library && ($0.media?.music?.artistId ?? "") == artist })
            }
            if parentID.hasPrefix(playlistPrefix) {
                let id = String(parentID.dropFirst(playlistPrefix.count))
                return (state.playlists.first { $0.id == id }?.trackIds ?? []).compactMap { byID[$0] }.map(entry)
            }
            return []
        }
    }

    /// One node by ID: a folder or a playable track.
    static func item(_ id: String, tracks: [MediaItem], state: State) -> MusicBrowseEntry? {
        if id == root { return MusicBrowseEntry(id: root, title: "CloudShelf") }
        if let track = playableTracks(tracks).first(where: { $0.id == id }) { return entry(track) }
        let parent = id.hasPrefix(albumPrefix) ? albums : id.hasPrefix(artistPrefix) ? artists : id.hasPrefix(playlistPrefix) ? playlists : root
        return children(of: parent, tracks: tracks, state: state).first { $0.id == id }
    }

    /// What to queue for IDs that come without full items. One track of an album becomes the whole
    /// album, starting at that track, so Next keeps working. A folder becomes its tracks. Unknown
    /// IDs are dropped.
    static func resolvePlayable(_ ids: [String], tracks: [MediaItem], state: State) -> (tracks: [MediaItem], start: Int) {
        let music = playableTracks(tracks)
        let byID = Dictionary(music.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if ids.count == 1, let id = ids.first {
            if let track = byID[id] {
                let album = orderedAlbumTracks(music.filter { $0.libraryId == track.libraryId && $0.media?.music?.albumId == track.media?.music?.albumId })
                return (album, max(album.firstIndex { $0.id == id } ?? 0, 0))
            }
            if id.hasPrefix(albumPrefix) || id.hasPrefix(playlistPrefix) || id == favorites || id == recent {
                return (children(of: id, tracks: tracks, state: state).compactMap { byID[$0.id] }, 0)
            }
            if id.hasPrefix(artistPrefix) {
                return (children(of: id, tracks: tracks, state: state).flatMap { albumTracks($0.id, music) }, 0)
            }
        }
        return (ids.compactMap { byID[$0] }, 0)
    }

    /// The tracks for a spoken search. An album whose title matches plays in order, else an
    /// artist's albums, else the tracks whose title matches. An empty query plays the library.
    static func searchPlayable(_ query: String, tracks: [MediaItem]) -> [MediaItem] {
        let music = playableTracks(tracks)
        func byAlbum(_ list: [MediaItem]) -> [MediaItem] {
            var keys: [String] = [], groups: [String: [MediaItem]] = [:]
            for track in list {
                let key = "\(track.libraryId)\u{0}\(track.media?.music?.albumId ?? "")"
                if groups[key] == nil { keys.append(key) }
                groups[key, default: []].append(track)
            }
            return keys.flatMap { orderedAlbumTracks(groups[$0] ?? []) }
        }
        let wanted = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if wanted.isEmpty { return byAlbum(music) }
        func matches(_ text: String?) -> Bool { text?.range(of: wanted, options: .caseInsensitive) != nil }
        let albums = music.filter { matches($0.media?.music?.album) }
        if !albums.isEmpty { return byAlbum(albums) }
        let artists = music.filter { matches($0.media?.music?.artist) || matches($0.media?.music?.albumArtist) }
        if !artists.isEmpty { return byAlbum(artists) }
        return music.filter { matches($0.title) }
    }

    // MARK: Helpers

    private static func entry(_ track: MediaItem) -> MusicBrowseEntry {
        MusicBrowseEntry(id: track.id, title: track.title, subtitle: track.media?.music?.artist, artwork: track.cover, trackID: track.id)
    }

    private static func split(_ id: String, _ prefix: String) -> (String, String) {
        let parts = id.dropFirst(prefix.count).split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        return (parts.first ?? "", parts.count > 1 ? parts[1] : "")
    }

    private static func albumTracks(_ folderID: String, _ music: [MediaItem]) -> [MediaItem] {
        let (library, album) = split(folderID, albumPrefix)
        return orderedAlbumTracks(music.filter { $0.libraryId == library && ($0.media?.music?.albumId ?? "") == album })
    }

    /// One folder per album, by title. The album's artist is its album artist, else the track's.
    private static func albumFolders(_ music: [MediaItem]) -> [MusicBrowseEntry] {
        var keys: [String] = [], groups: [String: [MediaItem]] = [:]
        for track in music {
            let key = "\(track.libraryId)\u{0}\(track.media?.music?.albumId ?? "")"
            if groups[key] == nil { keys.append(key) }
            groups[key, default: []].append(track)
        }
        let folders = keys.compactMap { key -> (sort: String, id: String, entry: MusicBrowseEntry)? in
            let ordered = orderedAlbumTracks(groups[key] ?? [])
            guard let shown = ordered.first(where: { $0.cover != nil }) ?? ordered.first, let details = shown.media?.music else { return nil }
            let album = details.album ?? shown.title
            let covers = ordered.flatMap { $0.assets?["cover"] ?? [] }.sorted { $0.absoluteString < $1.absoluteString }
            return (details.albumSort ?? album, shown.id,
                    MusicBrowseEntry(id: albumID(libraryID: shown.libraryId, albumID: details.albumId ?? ""), title: album,
                                     subtitle: details.albumArtist ?? details.artist, artwork: covers.first))
        }
        return folders.sorted { (alphabeticalKey($0.sort), $0.sort.lowercased(), $0.id) < (alphabeticalKey($1.sort), $1.sort.lowercased(), $1.id) }.map(\.entry)
    }

    /// One folder per artist, by name.
    private static func artistFolders(_ music: [MediaItem]) -> [MusicBrowseEntry] {
        var keys: [String] = [], groups: [String: [MediaItem]] = [:]
        for track in music {
            let key = "\(track.libraryId)\u{0}\(track.media?.music?.artistId ?? "")"
            if groups[key] == nil { keys.append(key) }
            groups[key, default: []].append(track)
        }
        let folders = keys.compactMap { key -> (name: String, id: String, entry: MusicBrowseEntry)? in
            guard let members = groups[key], let first = members.first else { return nil }
            let artist = first.media?.music?.artistId ?? "", name = first.media?.music?.artist ?? ""
            let count = Set(members.map { $0.media?.music?.albumId ?? "" }).count
            return (name, artist, MusicBrowseEntry(id: artistID(libraryID: first.libraryId, artistID: artist), title: name,
                                                   subtitle: "\(count) \(count == 1 ? "album" : "albums")",
                                                   artwork: members.lazy.compactMap(\.background).first ?? members.lazy.compactMap(\.cover).first))
        }
        return folders.sorted { (alphabeticalKey($0.name), $0.id) < (alphabeticalKey($1.name), $1.id) }.map(\.entry)
    }
}
