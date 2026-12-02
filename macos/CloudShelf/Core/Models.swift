import Foundation

/// Envelope used by every JSON response: `{"apiVersion": "cloudshelf/v1", "data": ...}`.
nonisolated struct Envelope<T: Decodable>: Decodable {
    let data: T
}

/// The server's media kinds. `movie` is a wire name with no screens of its own yet, as on Android.
nonisolated enum MediaType: String, Codable, CaseIterable, Sendable {
    case game, comic, book, music, anime, notebook
    case movie
    case unknown

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = MediaType(rawValue: raw) ?? .unknown
    }

    var displayName: String {
        switch self {
        case .game: "Games"
        case .comic: "Comics"
        case .book: "Books"
        case .music: "Music"
        case .anime: "Video"
        case .movie: "Movies"
        case .notebook: "Notebooks"
        case .unknown: "Other"
        }
    }

    var symbol: String {
        switch self {
        case .game: "gamecontroller"
        case .comic: "book.pages"
        case .book: "books.vertical"
        case .music: "music.note"
        case .anime: "tv"
        case .movie: "film"
        case .notebook: "pencil.and.scribble"
        case .unknown: "square.grid.2x2"
        }
    }
}

nonisolated struct Library: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let type: MediaType
}

nonisolated struct LibraryCatalog: Codable, Sendable {
    let library: Library
    let revision: String
    let items: [MediaItem]
}

nonisolated struct MediaFile: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let role: String
    let order: Int
    let relativePath: String
    let name: String
    let mediaType: String
    let size: Int64
    let sha256: String
    let contentUrl: URL
}

/// Normalized bounds of the art on one face of a package, 0 to 1 from the top left.
nonisolated struct PanelBounds: Codable, Hashable, Sendable {
    let left: Double
    let top: Double
    let right: Double
    let bottom: Double

    /// Android's `PackagePanel` checks: finite, inside 0...1, and not empty.
    var isValid: Bool {
        [left, top, right, bottom].allSatisfy(\.isFinite) && left >= 0 && top >= 0 && right <= 1 && bottom <= 1
            && right > left && bottom > top
    }
}

/// The catalog's `package` record, read the way Android's `parsePackageRecord` reads it. A record
/// that decodes is valid: it has an edition, a format, positive sizes, a known material and
/// version 1. Anything else fails to decode, and `MediaItem` then has no package at all.
nonisolated struct PackageInfo: Codable, Hashable, Sendable {
    /// Upper case with underscores, such as `PS2_KEEP_CASE`.
    let format: String?
    let widthMm: Double?
    let heightMm: Double?
    let depthMm: Double?
    /// One of `PackageInfo.materials`. `PLASTIC` when the server names none.
    let material: String?
    /// A declared panel. Nil when the server sent none, which Android reads as the whole face.
    let front: PanelBounds?
    let spine: PanelBounds?
    let back: PanelBounds?
    /// The edition the record describes. See `MediaItem.editionIdentity`.
    var editionIdentity: String? = nil
    /// `VERIFIED_EDITION`, `VERIFIED_FORMAT` or `ESTIMATED`. Names this app does not know count as `ESTIMATED`.
    var provenance: String? = nil
    /// Where the measurements come from.
    var source: String? = nil
    var region: String? = nil
    var version: Int? = nil

    static let materials: Set<String> = ["PAPER", "CARTON", "PLASTIC", "CLEAR_PLASTIC", "COLLECTION"]
    static let provenances: Set<String> = ["VERIFIED_EDITION", "VERIFIED_FORMAT", "ESTIMATED"]
    static let defaultSource = "Catalog package sidecar"

    /// Android's enum spelling: trimmed, `-` as `_`, upper case.
    static func enumName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "-", with: "_").uppercased()
    }
}

/// Outer size of a physical object in millimetres: front face width, height, and spine depth.
nonisolated struct PhysicalSize: Codable, Hashable, Sendable {
    let widthMm: Double
    let heightMm: Double
    let depthMm: Double

    /// The declared package when complete, otherwise the same format estimates Android uses.
    static func of(_ item: MediaItem) -> PhysicalSize {
        if let p = item.package, let w = p.widthMm, let h = p.heightMm, let d = p.depthMm, w > 0, h > 0, d > 0 {
            return PhysicalSize(widthMm: w, heightMm: h, depthMm: d)
        }
        return estimate(item)
    }

    static func estimate(_ item: MediaItem) -> PhysicalSize {
        func size(_ height: Double, _ ratio: Double, _ depth: Double) -> PhysicalSize {
            PhysicalSize(widthMm: height * ratio, heightMm: height, depthMm: depth)
        }
        let media = item.media
        switch item.type {
        case .game:
            switch media?.game?.platformId?.lowercased() {
            case "ps2": return size(190, 0.711, 14.06)
            case "psx": return size(125, 1.13, 9.75)
            case "gba": return size(100, 1.59, 23)
            case "nds": return size(124, 1.09, 14.26)
            case "gb", "gbc": return size(125, 0.79, 22.5)
            case "snes": return size(125, 1.38, 31.875)
            case "sfc": return size(190, 105.0 / 190.0, 28)
            default: return size(190, 0.72, 15.2)
            }
        case .comic:
            let pages = Double(min(max(media?.comic?.pageCount ?? 180, 80), 500))
            return size(210, 0.66, 210 * (0.055 + (pages - 80) / 420 * 0.07))
        case .book:
            // Supplied spine art keeps its nominal solid; otherwise thickness follows the page count.
            var depth = 19.95
            if item.spine == nil, let pages = media?.book?.pageCount, pages > 0 {
                depth = 3 + Double(min(max(pages, 48), 1000)) * 0.058
            }
            return size(210, 0.67, depth)
        case .music:
            return size(125, 1.136, 10.4)
        case .notebook:
            guard let n = media?.notebook, n.pageHeightMm > 0 else { return size(210, 0.7, 12) }
            let pages = Double(min(max(n.pageCount, 1), 400))
            return size(n.pageHeightMm, n.pageWidthMm / n.pageHeightMm, n.pageHeightMm * (0.045 + pages / 400 * 0.105))
        case .anime:
            return size(190, 0.675, 17.1)
        case .movie:
            return size(190, 0.675, 13.3)
        case .unknown:
            return size(125, 1, 10.4)
        }
    }
}

nonisolated struct GameLaunch: Codable, Hashable, Sendable {
    /// `retroarch` when the server names no launcher.
    let type: String
    /// The file to hand the emulator. A decoded item fills in its primary file when this is missing.
    var contentFileId: String?
    let suggestedCore: String?
}

nonisolated struct GameDetails: Codable, Hashable, Sendable {
    let platformId: String?
    /// The platform's id when the server sends no name.
    let platformName: String?
    let language: String?
    /// Never nil on a decoded item: a game with no `launch` object gets the defaults.
    var launch: GameLaunch?
}

nonisolated struct ComicDetails: Codable, Hashable, Sendable {
    let series: String?
    let number: Double?
    let volume: Int?
    let publisher: String?
    let year: Int?
    let pageCount: Int?
    let readingDirection: String?
    let language: String?
    let genres: [String]?

    var isRightToLeft: Bool { readingDirection == "right-to-left" }
}

nonisolated struct BookDetails: Codable, Hashable, Sendable {
    let author: String?
    let series: String?
    let number: Double?
    let publisher: String?
    let published: String?
    let language: String?
    let isbn: String?
    /// Exact for PDFs, a print-length estimate for EPUBs.
    let pageCount: Int?
    let genres: [String]?
}

nonisolated struct Loudness: Codable, Hashable, Sendable {
    let trackGainDb: Double?
    let trackPeakDbtp: Double?
    let albumGainDb: Double?
    let albumPeakDbtp: Double?
}

nonisolated struct LyricsSummary: Codable, Hashable, Sendable {
    let kind: String
    let source: String?
}

nonisolated struct MusicDetails: Codable, Hashable, Sendable {
    /// "Unknown Artist" when the server sends none.
    let artist: String?
    let artistSort: String?
    let artistId: String?
    /// "Unknown Album" when the server sends none.
    let album: String?
    let albumSort: String?
    let albumId: String?
    let albumArtist: String?
    let trackNumber: Int?
    let trackTotal: Int?
    let discNumber: Int?
    let discTotal: Int?
    let year: Int?
    /// The release date as tagged, such as `1997-05-21`.
    let date: String?
    let genres: [String]?
    let durationSeconds: Double?
    let codec: String?
    let loudness: Loudness?
    let lyrics: LyricsSummary?
}

nonisolated struct VideoStream: Codable, Hashable, Sendable {
    let codec: String?
    let width: Int?
    let height: Int?
}

nonisolated struct AudioStream: Codable, Hashable, Sendable {
    let index: Int?
    let codec: String?
    let language: String?
    let title: String?
    let channels: Int?
    // The rest of the server's record, kept so the video track inventory can be built from the catalog.
    var rawLanguage: String? = nil
    var languageKnown: Bool? = nil
    var streamId: String? = nil
    var channelLayout: String? = nil
    var profile: String? = nil
    var sampleRate: String? = nil
    var dispositions: [String: Int]? = nil
    var forced: Bool? = nil
    var `default`: Bool? = nil
}

nonisolated struct SubtitleStream: Codable, Hashable, Sendable {
    let index: Int?
    let codec: String?
    let language: String?
    let title: String?
    // The rest of the server's record, kept so the video track inventory can be built from the catalog.
    var pairedFileId: String? = nil
    var rawLanguage: String? = nil
    var languageKnown: Bool? = nil
    var streamId: String? = nil
    var dispositions: [String: Int]? = nil
    var fileSha256: String? = nil
    var languageHint: String? = nil
    var hintBasis: String? = nil
    var `default`: Bool? = nil
    var forced: Bool? = nil
    var external: Bool? = nil
    var fileId: String? = nil
}

nonisolated struct AnimeDetails: Codable, Hashable, Sendable {
    /// `movie` when the server sends none.
    let kind: String?
    /// The item's title when the server sends none.
    var series: String?
    let seriesId: String?
    let season: Int?
    let seasonId: String?
    let episode: Int?
    /// The last episode of a file that holds several.
    let episodeEnd: Int?
    let episodeTitle: String?
    let year: Int?
    let durationSeconds: Double?
    let container: String?
    let videoStreams: [VideoStream]?
    let audioStreams: [AudioStream]?
    let subtitleStreams: [SubtitleStream]?

    /// The codec of the first video stream.
    var videoCodec: String? { videoStreams?.first?.codec.nonBlank }
    /// The language of every audio stream that names one, in stream order.
    var audioLanguages: [String] { (audioStreams ?? []).compactMap(\.language.nonBlank) }
    /// The language of every subtitle stream that names one, in stream order.
    var subtitleLanguages: [String] { (subtitleStreams ?? []).compactMap(\.language.nonBlank) }
}

nonisolated struct NotebookDetails: Codable, Hashable, Sendable {
    let description: String?
    let coverColor: String?
    let coverStyle: String?
    let bindingStyle: String?
    let pageWidthMm: Double
    let pageHeightMm: Double
    let paperStyle: String?
    let lineSpacingMm: Double?
    let pageCount: Int
    let revision: Int?
    /// When the notebook last changed on the server (RFC 3339).
    let updatedAt: String?
}

nonisolated struct MediaDetails: Codable, Hashable, Sendable {
    var game: GameDetails?
    var comic: ComicDetails?
    var book: BookDetails?
    let music: MusicDetails?
    var anime: AnimeDetails?
    let notebook: NotebookDetails?
}

nonisolated struct MediaItem: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let libraryId: String
    let type: MediaType
    let title: String
    let sortTitle: String?
    let summary: String?
    let description: String?
    let series: String?
    /// The item's place in its series, from the top level of the catalog entry.
    var number: Double? = nil
    let assets: [String: [URL]]?
    let files: [MediaFile]
    let media: MediaDetails?
    let package: PackageInfo?
    /// When the item entered the server catalog (RFC 3339). Servers without `item-added-at` omit it.
    var addedAt: String? = nil
    /// Primary file modification time in Unix seconds, the fallback for `addedAt`.
    var mtime: Int64? = nil

    /// When the item entered the catalog, falling back to the primary file's modification time,
    /// which is also how the server backfills items cataloged before it recorded added times.
    var addedDate: Date? {
        addedAtMillis.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
    }

    /// Android's `catalogAddedAt`, in epoch milliseconds: `addedAt` when it parses, else `mtime`
    /// when positive, else nil.
    var addedAtMillis: Int64? {
        if let addedAt, let millis = MediaItem.epochMillis(rfc3339: addedAt) { return millis }
        if let mtime, mtime > 0 { return mtime * 1000 }
        return nil
    }

    /// What groups tracks into an album and episodes into a series on the shelf:
    /// the library, then the album for music, the series for video, else the item itself.
    var editionIdentity: String {
        let edition: String = switch type {
        case .music: media?.music.map { $0.albumId ?? "" } ?? id
        case .anime: media?.anime.map { $0.seriesId ?? "" } ?? id
        default: id
        }
        return "\(libraryId):\(edition)"
    }

    var cover: URL? { assets?["cover"]?.first }
    var spine: URL? { assets?["spine"]?.first }
    var background: URL? { assets?["background"]?.first }
    /// The first file with the `primary` role, else the first file, both by `order`.
    var primaryFile: MediaFile? {
        files.filter { $0.role == "primary" }.min { $0.order < $1.order } ?? files.min { $0.order < $1.order }
    }
    /// Orders items the way Android's `sortTitle COLLATE NOCASE` does: only A to Z ignore case.
    var sortKey: String { MediaItem.caseFolded(sortTitle ?? title) }

    var subtitle: String? {
        switch type {
        case .music: media?.music?.albumArtist ?? media?.music?.artist
        case .book: media?.book?.author
        case .comic: media?.comic?.publisher ?? series
        case .game: media?.game?.platformName
        case .anime: series
        case .movie: nil
        case .notebook: media?.notebook?.description
        case .unknown: nil
        }
    }

    /// Width over height of the physical object, used to size cards without distorting art.
    var aspectRatio: Double {
        if let w = package?.widthMm, let h = package?.heightMm, w > 0, h > 0 { return w / h }
        switch type {
        case .music: return 1
        case .game: return 0.72
        case .anime, .movie: return 0.7
        case .notebook:
            if let n = media?.notebook, n.pageHeightMm > 0 { return n.pageWidthMm / n.pageHeightMm }
            return 0.7
        default: return 0.68
        }
    }
}

nonisolated struct ComicPage: Codable, Hashable, Sendable {
    let number: Int
    let name: String
    let mediaType: String
    let size: Int64
    let url: URL
}

extension ComicPage {
    /// The same page asking the server for a JPEG no larger than maxEdge, which turns a 10 to 35 MB
    /// scan into about 2 MB. Servers without the option ignore the parameter and send the original.
    nonisolated func screenSized(maxEdge: Int) -> ComicPage {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return self }
        components.queryItems = (components.queryItems ?? []).filter { $0.name != "maxEdge" } + [URLQueryItem(name: "maxEdge", value: String(maxEdge))]
        return ComicPage(number: number, name: name, mediaType: "image/jpeg", size: size, url: components.url ?? url)
    }
}

nonisolated struct ComicPages: Codable, Sendable {
    let documentSha256: String
    let pageCount: Int
    let pages: [ComicPage]
}

nonisolated struct MusicPlaylist: Codable, Hashable, Identifiable, Sendable {
    let id: String
    var name: String
    var trackIds: [String]
}

nonisolated struct MusicState: Codable, Sendable {
    var favorites: [String]
    var playlists: [MusicPlaylist]
    var history: [MusicHistoryEntry]
}

nonisolated struct MusicHistoryEntry: Codable, Hashable, Sendable {
    let trackId: String
    let playedAt: String?
}

nonisolated struct LyricLine: Codable, Hashable, Sendable {
    let timeMs: Int?
    let text: String
}

nonisolated struct Lyrics: Codable, Sendable {
    let kind: String
    let lines: [LyricLine]
}

nonisolated struct VideoPlayback: Decodable, Sendable {
    let itemId: String
    let fileSha256: String
    let directUrl: URL
    let directMediaType: String?
    let directPlaySupported: Bool?
    let hlsAvailable: Bool?
    let hlsMasterUrl: URL?
    /// HEVC or H.264 copied into fragmented MP4 without re-encoding, for AVFoundation.
    let hlsAppleMasterUrl: URL?
}

nonisolated struct VideoProgress: Codable, Hashable, Sendable {
    let itemId: String
    let fileSha256: String
    let positionSeconds: Double
    let durationSeconds: Double
    let completed: Bool
    let revision: Int
}

nonisolated struct VideoState: Decodable, Sendable {
    let items: [VideoProgress]
}

nonisolated struct InkPoint: Codable, Hashable, Sendable {
    var x: Double
    var y: Double
    var pressure: Double?
}

nonisolated struct InkStroke: Codable, Hashable, Identifiable, Sendable {
    let id: String
    var tool: String
    var color: String
    var width: Double
    var points: [InkPoint]
}

nonisolated struct InkDocument: Codable, Sendable {
    var strokes: [InkStroke]
}

nonisolated struct NotebookPage: Codable, Sendable {
    let notebookId: String
    let pageIndex: Int
    let revision: Int
    let ink: InkDocument
}
