import Foundation

// How the catalog JSON becomes the models in Models.swift. The rules are Android's
// (`CloudShelfApi.catalog`, `parsePackageRecord`): an optional field that is missing, null or of
// the wrong type is absent, and never fails the item. Fields Android requires stay required.
// The models encode with their property names, and these decoders read the same names, so
// a catalog saved by `CatalogCache` loads back unchanged.

/// A coding key from any string, so the decoders below can name JSON fields directly.
nonisolated struct CatalogKey: CodingKey, ExpressibleByStringLiteral {
    let stringValue: String
    var intValue: Int? { nil }

    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
    init(stringLiteral value: String) { stringValue = value }
}

nonisolated extension Optional where Wrapped == String {
    /// The string, or nil when it is nil, empty or only white space.
    var nonBlank: String? {
        guard let self, !self.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return self
    }
}

nonisolated extension KeyedDecodingContainer where Key == CatalogKey {
    /// A string, or nil when the field is missing, null or not text.
    func string(_ key: CatalogKey) -> String? {
        try? decodeIfPresent(String.self, forKey: key)
    }

    /// Android's `optNullable`: like `string`, and a blank string is absent too.
    func text(_ key: CatalogKey) -> String? {
        string(key).nonBlank
    }

    /// A number, or a string that holds one. Nil for anything else.
    func double(_ key: CatalogKey) -> Double? {
        if let value = try? decodeIfPresent(Double.self, forKey: key) { return value }
        if let value = string(key).flatMap({ Double($0) }), value.isFinite { return value }
        return nil
    }

    /// A whole number. A fraction is cut off, as `optInt` does.
    func int(_ key: CatalogKey) -> Int? {
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return value }
        return double(key).flatMap { Int(exactly: $0.rounded(.towardZero)) }
    }

    /// The non-blank strings of an array. Nil when the field is not an array of strings.
    func strings(_ key: CatalogKey) -> [String]? {
        (try? decodeIfPresent([String].self, forKey: key))?.filter { Optional($0).nonBlank != nil }
    }

    /// An array of objects, or nil when the field is missing or does not decode.
    func list<T: Decodable>(_ key: CatalogKey, of type: T.Type = T.self) -> [T]? {
        try? decodeIfPresent([T].self, forKey: key)
    }

    /// Android's `optJSONObject`: nil unless the field is a JSON object. A field that is an
    /// object decodes strictly, so its own required fields still count.
    func object<T: Decodable>(_ key: CatalogKey, as type: T.Type = T.self) throws -> T? {
        guard (try? nestedContainer(keyedBy: CatalogKey.self, forKey: key)) != nil else { return nil }
        return try decode(T.self, forKey: key)
    }
}

nonisolated extension MediaFile {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CatalogKey.self)
        self.init(
            id: try c.decode(String.self, forKey: "id"),
            role: try c.decode(String.self, forKey: "role"),
            // Inside a `files` array the last step of the coding path is the entry's index.
            order: c.int("order") ?? decoder.codingPath.last?.intValue ?? 0,
            relativePath: try c.decode(String.self, forKey: "relativePath"),
            name: c.string("name") ?? "",
            mediaType: c.string("mediaType") ?? "application/octet-stream",
            size: try c.decode(Int64.self, forKey: "size"),
            sha256: try c.decode(String.self, forKey: "sha256"),
            contentUrl: try c.decode(URL.self, forKey: "contentUrl"))
    }
}

nonisolated extension PanelBounds {
    /// A missing edge is the edge of the face.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CatalogKey.self)
        self.init(left: c.double("left") ?? 0, top: c.double("top") ?? 0,
                  right: c.double("right") ?? 1, bottom: c.double("bottom") ?? 1)
    }
}

nonisolated extension PackageInfo {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CatalogKey.self)
        func invalid(_ reason: String) -> DecodingError {
            .dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Package record: \(reason)"))
        }
        func panel(_ key: CatalogKey) throws -> PanelBounds? {
            guard let panel = try c.object(key, as: PanelBounds.self) else { return nil }
            guard panel.isValid else { throw invalid("\(key.stringValue) panel is out of bounds") }
            return panel
        }
        guard let identity = c.text("editionIdentity") else { throw invalid("no edition identity") }
        guard let format = c.string("format") else { throw invalid("no format") }
        let sizes = [c.double("widthMm"), c.double("heightMm"), c.double("depthMm")].compactMap { $0 }
        guard sizes.count == 3, sizes.allSatisfy({ $0.isFinite && $0 > 0 }) else { throw invalid("sizes must be positive") }
        let material = Self.enumName(c.string("material") ?? "PLASTIC")
        guard Self.materials.contains(material) else { throw invalid("unknown material \(material)") }
        let provenance = Self.enumName(c.string("provenance") ?? "VERIFIED_FORMAT")
        let source = c.string("source") ?? Self.defaultSource
        guard Optional(source).nonBlank != nil else { throw invalid("blank source") }
        let version = c.int("version") ?? 1
        guard version == 1 else { throw invalid("unsupported version \(version)") }
        self.init(format: Self.enumName(format), widthMm: sizes[0], heightMm: sizes[1], depthMm: sizes[2],
                  material: material, front: try panel("front"), spine: try panel("spine"), back: try panel("back"),
                  editionIdentity: identity,
                  // Import tools write names such as ESTIMATED_FORMAT. The sizes still shape the object.
                  provenance: Self.provenances.contains(provenance) ? provenance : "ESTIMATED",
                  source: source, region: c.text("region"), version: version)
    }
}

nonisolated extension GameLaunch {
    /// What a game with no `launch` object gets.
    static let standard = GameLaunch(type: "retroarch", contentFileId: nil, suggestedCore: nil)

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CatalogKey.self)
        self.init(type: c.string("type") ?? Self.standard.type, contentFileId: c.string("contentFileId"),
                  suggestedCore: c.text("suggestedCore"))
    }
}

nonisolated extension GameDetails {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CatalogKey.self)
        let platformId = c.string("platformId")
        self.init(platformId: platformId, platformName: c.string("platformName") ?? platformId,
                  language: c.text("language"), launch: try c.object("launch", as: GameLaunch.self) ?? .standard)
    }
}

nonisolated extension ComicDetails {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CatalogKey.self)
        self.init(series: c.text("series"), number: c.double("number"), volume: c.int("volume"),
                  publisher: c.text("publisher"), year: c.int("year"), pageCount: c.int("pageCount"),
                  readingDirection: c.text("readingDirection"), language: c.text("language"), genres: c.strings("genres"))
    }
}

nonisolated extension BookDetails {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CatalogKey.self)
        self.init(author: c.text("author"), series: c.text("series"), number: c.double("number"),
                  publisher: c.text("publisher"), published: c.text("published"), language: c.text("language"),
                  isbn: c.text("isbn"), pageCount: c.int("pageCount"), genres: c.strings("genres"))
    }
}

nonisolated extension Loudness {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CatalogKey.self)
        self.init(trackGainDb: c.double("trackGainDb"), trackPeakDbtp: c.double("trackPeakDbtp"),
                  albumGainDb: c.double("albumGainDb"), albumPeakDbtp: c.double("albumPeakDbtp"))
    }
}

nonisolated extension MusicDetails {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CatalogKey.self)
        self.init(artist: c.string("artist") ?? "Unknown Artist", artistSort: c.text("artistSort"),
                  artistId: c.string("artistId"), album: c.string("album") ?? "Unknown Album",
                  albumSort: c.text("albumSort"), albumId: c.string("albumId"), albumArtist: c.text("albumArtist"),
                  trackNumber: c.int("trackNumber"), trackTotal: c.int("trackTotal"), discNumber: c.int("discNumber"),
                  discTotal: c.int("discTotal"), year: c.int("year"), date: c.text("date"), genres: c.strings("genres"),
                  durationSeconds: c.double("durationSeconds"), codec: c.text("codec"),
                  loudness: try c.object("loudness"),
                  // Lyrics with no kind are no lyrics, as on Android.
                  lyrics: try? c.decodeIfPresent(LyricsSummary.self, forKey: "lyrics"))
    }
}

nonisolated extension AnimeDetails {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CatalogKey.self)
        self.init(kind: c.string("kind") ?? "movie", series: c.string("series"), seriesId: c.string("seriesId"),
                  season: c.int("season"), seasonId: c.string("seasonId"), episode: c.int("episode"),
                  episodeEnd: c.int("episodeEnd"), episodeTitle: c.text("episodeTitle"), year: c.int("year"),
                  durationSeconds: c.double("durationSeconds"), container: c.text("container"),
                  videoStreams: c.list("videoStreams"), audioStreams: c.list("audioStreams"),
                  subtitleStreams: c.list("subtitleStreams"))
    }
}

nonisolated extension NotebookDetails {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CatalogKey.self)
        self.init(description: c.text("description"), coverColor: c.string("coverColor"), coverStyle: c.string("coverStyle"),
                  bindingStyle: c.string("bindingStyle"),
                  pageWidthMm: try c.decode(Double.self, forKey: "pageWidthMm"),
                  pageHeightMm: try c.decode(Double.self, forKey: "pageHeightMm"),
                  paperStyle: c.string("paperStyle"), lineSpacingMm: c.double("lineSpacingMm"),
                  pageCount: try c.decode(Int.self, forKey: "pageCount"), revision: c.int("revision"),
                  updatedAt: c.text("updatedAt"))
    }
}

nonisolated extension MediaDetails {
    static let empty = MediaDetails(game: nil, comic: nil, book: nil, music: nil, anime: nil, notebook: nil)

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CatalogKey.self)
        self.init(game: try c.object("game"), comic: try c.object("comic"), book: try c.object("book"),
                  music: try c.object("music"), anime: try c.object("anime"), notebook: try c.object("notebook"))
    }
}

nonisolated extension MediaItem {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CatalogKey.self)
        let id = try c.decode(String.self, forKey: "id")
        let type = try c.decode(MediaType.self, forKey: "type")
        let title = try c.decode(String.self, forKey: "title")
        let series = c.text("series")
        let number = c.double("number")
        // By `order`, and by place in the array where two orders are equal.
        let files = try c.decode([MediaFile].self, forKey: "files").enumerated()
            .sorted { ($0.element.order, $0.offset) < ($1.element.order, $1.offset) }.map(\.element)

        // The defaults that need the rest of the item.
        var media = try c.object("media", as: MediaDetails.self)
        if media?.game?.launch?.contentFileId == nil {
            media?.game?.launch?.contentFileId = files.first { $0.role == "primary" }?.id
        }
        if media?.anime?.series == nil { media?.anime?.series = title }
        if type == .comic, media?.comic == nil {
            media = media ?? .empty
            media?.comic = ComicDetails(series: series, number: number, volume: nil, publisher: nil, year: nil,
                                        pageCount: nil, readingDirection: nil, language: nil, genres: nil)
        }
        if type == .book, media?.book == nil {
            media = media ?? .empty
            media?.book = BookDetails(author: nil, series: series, number: nil, publisher: nil, published: nil,
                                      language: nil, isbn: nil, pageCount: nil, genres: nil)
        }

        self.init(id: id, libraryId: try c.decode(String.self, forKey: "libraryId"), type: type, title: title,
                  sortTitle: c.string("sortTitle"), summary: c.text("summary"), description: c.text("description"),
                  series: series, number: number, assets: Self.assets(in: c), files: files, media: media,
                  // A package that does not pass Android's checks is dropped. The item stays.
                  package: try? c.decodeIfPresent(PackageInfo.self, forKey: "package"),
                  addedAt: c.text("addedAt"), mtime: c.int("mtime").map(Int64.init))
    }

    /// `{role: [url, ...]}`. A role that is not a list of strings is skipped, and so is a
    /// string that is not a URL.
    private static func assets(in c: KeyedDecodingContainer<CatalogKey>) -> [String: [URL]]? {
        guard let roles = try? c.nestedContainer(keyedBy: CatalogKey.self, forKey: "assets") else { return nil }
        var assets: [String: [URL]] = [:]
        for role in roles.allKeys {
            guard let urls = try? roles.decode([String].self, forKey: role) else { continue }
            assets[role.stringValue] = urls.compactMap { URL(string: $0) }
        }
        return assets
    }

    /// Lower case for A to Z only, which is all SQLite's `NOCASE` folds.
    static func caseFolded(_ text: String) -> String {
        var folded = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            folded.append((65...90).contains(scalar.value) ? Unicode.Scalar(UInt8(scalar.value + 32)) : scalar)
        }
        return String(folded)
    }

    /// Epoch milliseconds of an RFC 3339 instant, as `java.time.Instant.parse` reads it:
    /// `2025-10-23T06:13:20Z`, with up to nine fraction digits, and `Z` or a numeric offset.
    /// Nil for anything else.
    static func epochMillis(rfc3339 text: String) -> Int64? {
        let bytes = Array(text.utf8)
        var at = 0
        func number(_ count: Int) -> Int? {
            guard at + count <= bytes.count else { return nil }
            var value = 0
            for byte in bytes[at..<at + count] {
                guard (48...57).contains(byte) else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            at += count
            return value
        }
        func skip(_ choices: String) -> UInt8? {
            guard at < bytes.count, choices.utf8.contains(bytes[at]) else { return nil }
            at += 1
            return bytes[at - 1]
        }
        guard let year = number(4), skip("-") != nil, let month = number(2), skip("-") != nil, let day = number(2),
              skip("Tt") != nil, let hour = number(2), skip(":") != nil, let minute = number(2), skip(":") != nil,
              let second = number(2) else { return nil }
        var millis = 0
        if skip(".") != nil {
            let start = at
            while at < bytes.count, (48...57).contains(bytes[at]) { at += 1 }
            guard (1...9).contains(at - start) else { return nil }
            for (place, byte) in bytes[start..<at].prefix(3).enumerated() {
                millis += Int(byte - 48) * [100, 10, 1][place]
            }
        }
        var offsetSeconds = 0
        if let sign = skip("+-") {
            guard let hours = number(2), skip(":") != nil, let minutes = number(2), hours <= 18, minutes <= 59 else { return nil }
            offsetSeconds = (hours * 3600 + minutes * 60) * (sign == UInt8(ascii: "-") ? -1 : 1)
        } else if skip("Zz") == nil {
            return nil
        }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let monthDays = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard at == bytes.count, (1...12).contains(month), (1...monthDays[month - 1]).contains(day),
              hour <= 23, minute <= 59, second <= 59 else { return nil }
        // Days since 1970-01-01 in the proleptic Gregorian calendar.
        let y = month <= 2 ? year - 1 : year
        let era = y / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        let days = era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
        return Int64((days * 86_400 + hour * 3600 + minute * 60 + second - offsetSeconds) * 1000 + millis)
    }
}

nonisolated extension Sequence where Element == Library {
    /// Android lists libraries by name (`ORDER BY name`), not in the server's order.
    func sortedByName() -> [Library] {
        sorted { $0.name < $1.name }
    }
}
