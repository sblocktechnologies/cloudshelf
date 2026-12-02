import Foundation

/// The kinds Android's `MediaKind` has. The shared `MediaType` has no movie yet.
nonisolated enum ShelfKind: String, Hashable, Sendable, CaseIterable {
    case game, comic, movie, anime, book, music, notebook, unknown
}

/// Android's `DownloadState`.
nonisolated enum ShelfDownloadState: Hashable, Sendable {
    case remote, queued, downloading, verifying, cached, stale, error
}

nonisolated struct ShelfFile: Hashable, Sendable, Identifiable {
    var id: String
    var role: String = "primary"
    var order: Int = 0
    var name: String = ""
    var mediaType: String = ""
    var size: Int64 = 0
    var sha256: String = ""
    /// Android's `localUri != null`: a verified copy of this file is on the device.
    var isLocal = false
}

/// Android's `MediaDetails`, one case per kind.
nonisolated enum ShelfDetails: Hashable, Sendable {
    struct Game: Hashable, Sendable {
        var platformId: String
        var platformName: String
        var launchType: String = ""
        var language: String?
    }

    struct Comic: Hashable, Sendable {
        var series: String?
        var number: Double?
        var volume: Int?
        var publisher: String?
        var year: Int?
        var pageCount: Int?
        var readingDirection: String?
        var genres: [String] = []
        var language: String?
    }

    struct Movie: Hashable, Sendable {
        var year: Int?
        var durationSeconds: Int?
    }

    struct Anime: Hashable, Sendable {
        var series: String
        var seriesId: String
        var season: Int = 1
        var episode: Int = 0
        var episodeTitle: String?
        var year: Int?
        var durationSeconds: Double?
        var container: String?
        var videoCodec: String?
        var audioLanguages: [String] = []
        var subtitleLanguages: [String] = []
    }

    struct Book: Hashable, Sendable {
        var author: String?
        var series: String?
        var number: Double?
        var publisher: String?
        var published: String?
        var language: String?
        var isbn: String?
        var genres: [String] = []
        var pageCount: Int?
    }

    struct Music: Hashable, Sendable {
        var artist: String
        var artistId: String = ""
        var album: String
        var albumSort: String?
        var albumId: String
        var albumArtist: String?
        var trackNumber: Int?
        var discNumber: Int?
        var discTotal: Int?
        var year: Int?
        var date: String?
        var genres: [String] = []
        var durationSeconds: Double?
        var codec: String?
    }

    struct Notebook: Hashable, Sendable {
        var description: String?
        var coverColor: String = ""
        var coverStyle: String = ""
        var bindingStyle: String = ""
        var pageWidthMm: Double
        var pageHeightMm: Double
        var paperStyle: String = ""
        var pageCount: Int
    }

    case game(Game), comic(Comic), movie(Movie), anime(Anime), book(Book), music(Music), notebook(Notebook)
    case unknown
}

/// One catalog item as the shelf and the details page see it: Android's `MediaItem`, with the
/// download state already folded in. An album or a series is one of these too, made by
/// `ShelfRules.albumFirstItems` from its tracks or episodes, with the representative track's id.
nonisolated struct ShelfItem: Hashable, Sendable, Identifiable {
    var id: String
    var libraryId: String
    var kind: ShelfKind
    var title: String
    var sortTitle: String
    var summary: String?
    var description: String?
    var artwork: [String: [URL]] = [:]
    var files: [ShelfFile] = []
    var details: ShelfDetails = .unknown
    var downloadState: ShelfDownloadState = .remote
    var downloadProgress: Double = 0
    var downloadError: String?
    var packageRecord: PackageRecord?
    /// Epoch milliseconds when the item entered the server catalog, if known.
    var addedAt: Int64?

    var coverURL: URL? { artwork["cover"]?.first }
    var spineURL: URL? { artwork["spine"]?.first }
    var primaryFile: ShelfFile? { files.first { $0.role == "primary" } ?? files.first }
    var isCached: Bool { !files.isEmpty && files.allSatisfy(\.isLocal) }
    var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

    /// `<libraryId>:<albumId>` for music, `<libraryId>:<seriesId>` for anime, else `<libraryId>:<id>`.
    var editionIdentity: String {
        switch details {
        case .music(let m): "\(libraryId):\(m.albumId)"
        case .anime(let a): "\(libraryId):\(a.seriesId)"
        default: "\(libraryId):\(id)"
        }
    }
}
