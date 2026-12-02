import Foundation
import Synchronization
import Testing
@testable import CloudShelf

// The catalog model mapping, the API client rules and the artwork rules, with Android's own
// test cases where it has them (MediaModelsTest, CatalogAddedAtTest, ArtworkRequestTest,
// ArtworkRequestAuthTest).

private func decodeItem(_ fields: String, type: String = "book", title: String = "A",
                        files: String = "[]") throws -> MediaItem {
    let json = #"{"id":"a","libraryId":"l","type":"\#(type)","title":"\#(title)","files":\#(files)\#(fields.isEmpty ? "" : ",")\#(fields)}"#
    return try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
}

private func file(_ id: String, role: String = "primary", _ extra: String = "") -> String {
    #"{"id":"\#(id)","role":"\#(role)","relativePath":"p/\#(id)","size":3,"sha256":"aa","contentUrl":"https://x.test/\#(id)"\#(extra)}"#
}

struct MediaKindTests {
    @Test func mediaKindsRemainExplicit() throws {
        func kind(_ name: String) throws -> MediaType {
            try JSONDecoder().decode([MediaType].self, from: Data(#"["\#(name)"]"#.utf8))[0]
        }
        #expect(try kind("game") == .game)
        #expect(try kind("movie") == .movie)
        #expect(try kind("book") == .book)
        #expect(try kind("notebook") == .notebook)
        #expect(try kind("podcast") == .unknown)
        #expect(try JSONDecoder().decode(Library.self, from: Data(#"{"id":"m","name":"Films","type":"movie"}"#.utf8)).type == .movie)
    }
}

struct CatalogAddedAtTests {
    @Test func addedAtIsParsedAsEpochMillis() throws {
        #expect(try decodeItem(#""addedAt":"2025-10-23T06:13:20Z","mtime":5"#).addedAtMillis == 1_761_200_000_000)
    }

    @Test func olderServersFallBackToPrimaryFileModificationTime() throws {
        #expect(try decodeItem(#""mtime":1700000000"#).addedAtMillis == 1_700_000_000_000)
        #expect(try decodeItem(#""addedAt":"not a time","mtime":1700000000"#).addedAtMillis == 1_700_000_000_000)
        #expect(try decodeItem(#""addedAt":"  ","mtime":1700000000"#).addedAtMillis == 1_700_000_000_000)
    }

    @Test func unknownWhenNeitherIsPresent() throws {
        #expect(try decodeItem(#""mtime":0"#).addedAtMillis == nil)
        #expect(try decodeItem("").addedAtMillis == nil)
        #expect(try decodeItem("").addedDate == nil)
    }

    @Test func fractionalSecondsAndOffsetsParse() throws {
        #expect(MediaItem.epochMillis(rfc3339: "2025-10-23T06:13:20.123Z") == 1_761_200_000_123)
        #expect(MediaItem.epochMillis(rfc3339: "2025-10-23T06:13:20.5Z") == 1_761_200_000_500)
        #expect(MediaItem.epochMillis(rfc3339: "2025-10-23T06:13:20.123456789Z") == 1_761_200_000_123)
        #expect(MediaItem.epochMillis(rfc3339: "2025-10-23T08:13:20+02:00") == 1_761_200_000_000)
        #expect(MediaItem.epochMillis(rfc3339: "2025-10-22T23:13:20.25-07:00") == 1_761_200_000_250)
        #expect(MediaItem.epochMillis(rfc3339: "1970-01-01T00:00:00Z") == 0)
        #expect(MediaItem.epochMillis(rfc3339: "2024-02-29T00:00:00Z") == 1_709_164_800_000)
        #expect(try decodeItem(#""addedAt":"2025-10-23T06:13:20.250Z","mtime":5"#).addedDate
            == Date(timeIntervalSince1970: 1_761_200_000.25))
    }

    @Test func malformedInstantsAreRejected() {
        for text in ["", "2025-10-23", "2025-10-23T06:13:20", "2025-10-23 06:13:20Z", "2025-13-01T00:00:00Z",
                     "2025-02-29T00:00:00Z", "2025-10-23T24:00:00Z", "2025-10-23T06:13:20.Z", "2025-10-23T06:13:20Zx"] {
            #expect(MediaItem.epochMillis(rfc3339: text) == nil, "\(text)")
        }
    }
}

struct CatalogItemMappingTests {
    @Test func commonFieldsTreatBlankAsAbsent() throws {
        let item = try decodeItem(#""summary":"  ","description":"","series":null,"number":2.5,"sortTitle":"a, the""#)
        #expect(item.summary == nil)
        #expect(item.description == nil)
        #expect(item.series == nil)
        #expect(item.number == 2.5)
        #expect(item.sortTitle == "a, the")
        #expect(try decodeItem(#""summary":"Text","series":"S""#).summary == "Text")
        #expect(try decodeItem("").number == nil)
    }

    @Test func fileFieldsHaveAndroidDefaults() throws {
        let files = "[\(file("x", role: "disc-data")),\(file("y", role: "subtitle", #","order":7,"name":"y.srt","mediaType":"text/plain""#))]"
        let item = try decodeItem("", files: files)
        #expect(item.files.map(\.order) == [0, 7])
        #expect(item.files[0].name == "")
        #expect(item.files[0].mediaType == "application/octet-stream")
        #expect(item.files[1].name == "y.srt")
        #expect(item.files[1].mediaType == "text/plain")
    }

    @Test func orderFallsBackToTheArrayIndexAndFilesSortByOrder() throws {
        let item = try decodeItem("", files: "[\(file("late", #","order":5"#)),\(file("second")),\(file("third")),\(file("first", #","order":0"#))]")
        #expect(item.files.map(\.id) == ["first", "second", "third", "late"])
        #expect(item.files.map(\.order) == [0, 1, 2, 5])
    }

    @Test func primaryFileFallsBackToTheFirstFile() throws {
        let none = try decodeItem("", files: "[\(file("b", role: "disc-data", #","order":1"#)),\(file("a", role: "supplemental", #","order":0"#))]")
        #expect(none.primaryFile?.id == "a")
        let some = try decodeItem("", files: "[\(file("a", role: "disc-data")),\(file("b"))]")
        #expect(some.primaryFile?.id == "b")
        #expect(try decodeItem("").primaryFile == nil)
    }

    @Test func artworkMapKeepsOrderAndSkipsBadRoles() throws {
        let item = try decodeItem(#""assets":{"cover":["https://x.test/1","https://x.test/2"],"spine":["https://x.test/s"],"background":["https://x.test/b"],"odd":5}"#)
        #expect(item.assets?["cover"]?.map(\.absoluteString) == ["https://x.test/1", "https://x.test/2"])
        #expect(item.cover?.absoluteString == "https://x.test/1")
        #expect(item.spine?.absoluteString == "https://x.test/s")
        #expect(item.background?.absoluteString == "https://x.test/b")
        #expect(item.assets?["odd"] == nil)
        #expect(try decodeItem("").assets == nil)
    }

    @Test func gameDetailsGetTheirDefaults() throws {
        let files = "[\(file("data", role: "disc-data")),\(file("cue"))]"
        let bare = try decodeItem(#""media":{"game":{"platformId":"psx"}}"#, type: "game", files: files)
        #expect(bare.media?.game?.platformName == "psx")
        #expect(bare.media?.game?.launch?.type == "retroarch")
        #expect(bare.media?.game?.launch?.contentFileId == "cue")
        #expect(bare.media?.game?.launch?.suggestedCore == nil)

        let full = try decodeItem(#""media":{"game":{"platformId":"gba","platformName":"Game Boy Advance","language":"ja","launch":{"type":"dolphin","contentFileId":"data","suggestedCore":" "}}}"#,
                                  type: "game", files: files)
        #expect(full.media?.game?.platformName == "Game Boy Advance")
        #expect(full.media?.game?.language == "ja")
        #expect(full.media?.game?.launch?.type == "dolphin")
        #expect(full.media?.game?.launch?.contentFileId == "data")
        #expect(full.media?.game?.launch?.suggestedCore == nil)
    }

    @Test func comicFallsBackToTheTopLevelSeriesAndNumber() throws {
        let bare = try decodeItem(#""series":"Saga","number":3"#, type: "comic")
        #expect(bare.media?.comic?.series == "Saga")
        #expect(bare.media?.comic?.number == 3)
        let own = try decodeItem(#""series":"Saga","number":3,"media":{"comic":{"series":"Other","number":9,"volume":2,"genres":["a",""," ","b"],"language":"en"}}"#, type: "comic")
        #expect(own.media?.comic?.series == "Other")
        #expect(own.media?.comic?.number == 9)
        #expect(own.media?.comic?.volume == 2)
        #expect(own.media?.comic?.genres == ["a", "b"])
        // Only a comic gets the fallback.
        #expect(try decodeItem(#""series":"Saga","number":3"#, type: "game").media?.comic == nil)
    }

    @Test func bookDetailsReadTheIsbn() throws {
        let book = try decodeItem(#""media":{"book":{"author":"A. Writer","isbn":"9780000000002","pageCount":320,"published":"1999-01-02"}}"#)
        #expect(book.media?.book?.isbn == "9780000000002")
        #expect(book.media?.book?.pageCount == 320)
        // A book with no details still carries the top-level series.
        #expect(try decodeItem(#""series":"Cycle""#).media?.book?.series == "Cycle")
    }

    @Test func musicDetailsGetTheirDefaults() throws {
        let bare = try decodeItem(#""media":{"music":{"artistId":"ar","albumId":"al"}}"#, type: "music")
        #expect(bare.media?.music?.artist == "Unknown Artist")
        #expect(bare.media?.music?.album == "Unknown Album")
        #expect(bare.media?.music?.date == nil)
        #expect(bare.media?.music?.lyrics == nil)

        let full = try decodeItem(#""media":{"music":{"artist":"Band","artistId":"ar","album":"Record","albumId":"al","date":"1997-05-21","year":1997,"trackNumber":4,"genres":["rock"],"loudness":{"trackGainDb":-3.5,"albumPeakDbtp":-0.2},"lyrics":{"kind":"synced"}}}"#, type: "music")
        #expect(full.media?.music?.artist == "Band")
        #expect(full.media?.music?.album == "Record")
        #expect(full.media?.music?.date == "1997-05-21")
        #expect(full.media?.music?.loudness?.trackGainDb == -3.5)
        #expect(full.media?.music?.loudness?.albumPeakDbtp == -0.2)
        #expect(full.media?.music?.lyrics?.kind == "synced")
    }

    @Test func animeDetailsGetTheirDefaultsAndLanguages() throws {
        let bare = try decodeItem(#""media":{"anime":{"seriesId":"s1"}}"#, type: "anime", title: "The Film")
        #expect(bare.media?.anime?.kind == "movie")
        #expect(bare.media?.anime?.series == "The Film")
        #expect(bare.media?.anime?.audioLanguages == [])
        #expect(bare.media?.anime?.videoCodec == nil)

        let full = try decodeItem(#""media":{"anime":{"kind":"episode","series":"Show","seriesId":"s1","season":2,"seasonId":"s1-2","episode":5,"episodeEnd":6,"episodeTitle":"Two Parts","year":2001,"durationSeconds":1440.5,"container":"matroska","videoStreams":[{"codec":"hevc","width":1920,"height":1080},{"codec":"mjpeg"}],"audioStreams":[{"index":1,"language":"jpn"},{"index":2,"language":""},{"index":3,"language":"eng"}],"subtitleStreams":[{"index":4,"codec":"ass","language":"eng"},{"index":5,"codec":"ass"}]}}"#, type: "anime")
        let anime = try #require(full.media?.anime)
        #expect(anime.kind == "episode")
        #expect(anime.series == "Show")
        #expect(anime.episodeEnd == 6)
        #expect(anime.episodeTitle == "Two Parts")
        #expect(anime.container == "matroska")
        #expect(anime.videoCodec == "hevc")
        #expect(anime.audioLanguages == ["jpn", "eng"])
        #expect(anime.subtitleLanguages == ["eng"])
    }

    @Test func notebookDetailsReadUpdatedAt() throws {
        let item = try decodeItem(##""media":{"notebook":{"coverColor":"#204060","pageWidthMm":148,"pageHeightMm":210,"pageCount":40,"revision":3,"lineSpacingMm":7,"updatedAt":"2026-01-02T03:04:05Z"}}"##, type: "notebook")
        #expect(item.media?.notebook?.updatedAt == "2026-01-02T03:04:05Z")
        #expect(item.media?.notebook?.revision == 3)
        #expect(item.media?.notebook?.coverColor == "#204060")
    }

    @Test func wrongTypesInOptionalFieldsDoNotFailTheItem() throws {
        let item = try decodeItem(#""summary":5,"number":"7","mtime":"12","assets":[],"media":{"game":"nope","comic":{"year":"1999","pageCount":12.9,"genres":"x"},"music":7}"#, type: "comic")
        #expect(item.summary == nil)
        #expect(item.number == 7)
        #expect(item.mtime == 12)
        #expect(item.assets == nil)
        #expect(item.media?.game == nil)
        #expect(item.media?.music == nil)
        #expect(item.media?.comic?.year == 1999)
        #expect(item.media?.comic?.pageCount == 12)
        #expect(item.media?.comic?.genres == nil)
    }

    @Test func whatAndroidRequiresStaysRequired() {
        // Android fails the whole catalog on these too.
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(MediaItem.self, from: Data(#"{"libraryId":"l","type":"book","title":"A","files":[]}"#.utf8))
        }
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(MediaItem.self, from: Data(#"{"id":"a","libraryId":"l","type":"book","title":"A"}"#.utf8))
        }
        #expect(throws: (any Error).self) {
            try decodeItem("", files: #"[{"id":"f","role":"primary","relativePath":"p","sha256":"aa","contentUrl":"https://x.test/f"}]"#)
        }
        #expect(throws: (any Error).self) {
            try decodeItem(#""media":{"notebook":{"pageWidthMm":148}}"#, type: "notebook")
        }
    }

    @Test func editionIdentityGroupsAlbumsAndSeries() throws {
        #expect(try decodeItem("").editionIdentity == "l:a")
        #expect(try decodeItem(#""media":{"music":{"artistId":"ar","albumId":"al"}}"#, type: "music").editionIdentity == "l:al")
        #expect(try decodeItem(#""media":{"anime":{"seriesId":"s1"}}"#, type: "anime").editionIdentity == "l:s1")
        // Details of another kind do not count, and a track with no details is its own edition.
        #expect(try decodeItem(#""media":{"music":{"artistId":"ar","albumId":"al"}}"#, type: "game").editionIdentity == "l:a")
        #expect(try decodeItem("", type: "music").editionIdentity == "l:a")
    }

    @Test func itemsSortLikeSQLiteNoCase() throws {
        let titles = ["banana", "Apple", "apple pie", "Zebra", "Éclair", "éclair", "cherry"]
        let items = try titles.map { try decodeItem(#""sortTitle":"\#($0)""#) }
        #expect(items.sorted { $0.sortKey < $1.sortKey }.map(\.sortTitle) == ["Apple", "apple pie", "banana", "cherry", "Zebra", "Éclair", "éclair"])
        #expect(try decodeItem("", title: "No Sort Title").sortKey == "no sort title")
        let libraries = ["Music", "Books", "anime", "Games"].map { Library(id: $0, name: $0, type: .unknown) }
        #expect(libraries.sortedByName().map(\.name) == ["Books", "Games", "Music", "anime"])
    }

    @Test func aCatalogSurvivesTheCacheRoundTrip() throws {
        let json = """
        {"library":{"id":"l","name":"Everything","type":"movie"},"revision":"r1","items":[
          {"id":"g","libraryId":"l","type":"game","title":"Game","sortTitle":"game","summary":"S","number":1,
           "addedAt":"2025-10-23T06:13:20.5Z","mtime":9,"assets":{"cover":["https://x.test/c?artworkRevision=0123456789abcdef0123456789abcdef"]},
           "files":[\(file("bin", role: "disc-data")),\(file("cue"))],
           "media":{"game":{"platformId":"psx"}},
           "package":{"editionIdentity":"l:g","format":"ps1-jewel-case","widthMm":141,"heightMm":125,"depthMm":10,
                      "provenance":"ESTIMATED_FORMAT","region":"JP","spine":{"left":0.1,"right":0.9}}},
          {"id":"c","libraryId":"l","type":"comic","title":"Comic","series":"Saga","number":2,"files":[]},
          {"id":"m","libraryId":"l","type":"music","title":"Track","files":[],"media":{"music":{"artistId":"ar","albumId":"al"}}},
          {"id":"v","libraryId":"l","type":"anime","title":"Film","files":[],"media":{"anime":{"seriesId":"s","subtitleStreams":[{"language":"eng"}]}}},
          {"id":"n","libraryId":"l","type":"notebook","title":"Notes","files":[],"media":{"notebook":{"pageWidthMm":148,"pageHeightMm":210,"pageCount":4,"updatedAt":"2026-01-02T03:04:05Z"}}},
          {"id":"f","libraryId":"l","type":"movie","title":"Movie","files":[]}
        ]}
        """
        let first = try JSONDecoder().decode(LibraryCatalog.self, from: Data(json.utf8))
        let second = try JSONDecoder().decode(LibraryCatalog.self, from: JSONEncoder().encode(first))
        #expect(first.items.count == 6)
        #expect(second.items == first.items)
        #expect(second.library == first.library)
        #expect(second.items[0].package?.format == "PS1_JEWEL_CASE")
        #expect(second.items[0].media?.game?.launch?.contentFileId == "cue")
        #expect(second.items[0].addedAtMillis == 1_761_200_000_500)
        #expect(second.items[5].type == .movie)
    }
}

struct PackageRecordTests {
    private func package(_ body: String) throws -> PackageInfo? {
        try decodeItem(#""package":\#(body)"#).package
    }

    private let sizes = #""widthMm":135,"heightMm":190,"depthMm":14"#

    @Test func aFullRecordIsReadAndNormalized() throws {
        let record = try #require(try package(#"{"editionIdentity":"games:1","format":" ps2-keep-case ","widthMm":135,"heightMm":"190","depthMm":14.06,"material":"clear-plastic","provenance":"verified_edition","source":"Measured","region":"JP","front":{"left":0.1,"top":0.2,"right":0.9,"bottom":0.8},"spine":{"left":0.25},"version":1}"#))
        #expect(record.editionIdentity == "games:1")
        #expect(record.format == "PS2_KEEP_CASE")
        #expect(record.widthMm == 135)
        #expect(record.heightMm == 190)
        #expect(record.depthMm == 14.06)
        #expect(record.material == "CLEAR_PLASTIC")
        #expect(record.provenance == "VERIFIED_EDITION")
        #expect(record.source == "Measured")
        #expect(record.region == "JP")
        #expect(record.front == PanelBounds(left: 0.1, top: 0.2, right: 0.9, bottom: 0.8))
        #expect(record.spine == PanelBounds(left: 0.25, top: 0, right: 1, bottom: 1))
        #expect(record.back == nil)
        #expect(record.version == 1)
    }

    @Test func missingOptionalFieldsGetAndroidDefaults() throws {
        let record = try #require(try package(#"{"editionIdentity":"games:1","format":"GENERIC",\#(sizes),"region":" "}"#))
        #expect(record.material == "PLASTIC")
        #expect(record.provenance == "VERIFIED_FORMAT")
        #expect(record.source == "Catalog package sidecar")
        #expect(record.region == nil)
        #expect(record.version == 1)
        #expect(record.front == nil && record.spine == nil && record.back == nil)
    }

    @Test func unknownProvenanceCountsAsAnEstimate() throws {
        #expect(try package(#"{"editionIdentity":"games:1","format":"GENERIC",\#(sizes),"provenance":"ESTIMATED_FORMAT"}"#)?.provenance == "ESTIMATED")
        #expect(try package(#"{"editionIdentity":"games:1","format":"GENERIC",\#(sizes),"provenance":"estimated"}"#)?.provenance == "ESTIMATED")
    }

    @Test func aMalformedRecordDropsOnlyThePackage() throws {
        let bad = [
            #"{"format":"GENERIC",\#(sizes)}"#,
            #"{"editionIdentity":" ","format":"GENERIC",\#(sizes)}"#,
            #"{"editionIdentity":"games:1",\#(sizes)}"#,
            #"{"editionIdentity":"games:1","format":"GENERIC","widthMm":135,"heightMm":190}"#,
            #"{"editionIdentity":"games:1","format":"GENERIC","widthMm":135,"heightMm":190,"depthMm":0}"#,
            #"{"editionIdentity":"games:1","format":"GENERIC","widthMm":-1,"heightMm":190,"depthMm":14}"#,
            #"{"editionIdentity":"games:1","format":"GENERIC","widthMm":"wide","heightMm":190,"depthMm":14}"#,
            #"{"editionIdentity":"games:1","format":"GENERIC",\#(sizes),"material":"WOOD"}"#,
            #"{"editionIdentity":"games:1","format":"GENERIC",\#(sizes),"source":" "}"#,
            #"{"editionIdentity":"games:1","format":"GENERIC",\#(sizes),"version":2}"#,
            #"{"editionIdentity":"games:1","format":"GENERIC",\#(sizes),"front":{"left":0.6,"right":0.4}}"#,
            #"{"editionIdentity":"games:1","format":"GENERIC",\#(sizes),"spine":{"bottom":1.5}}"#,
            #"{"editionIdentity":"games:1","format":"GENERIC",\#(sizes),"back":{"top":-0.1}}"#,
            #""PS2_KEEP_CASE""#,
            "[]",
            "null",
        ]
        for body in bad {
            let item = try decodeItem(#""summary":"kept","package":\#(body)"#)
            #expect(item.package == nil, "\(body)")
            #expect(item.summary == "kept")
        }
    }

    @Test func aDroppedPackageFallsBackToTheFormatEstimate() throws {
        let item = try decodeItem(#""package":{"format":"GENERIC","widthMm":10,"heightMm":10,"depthMm":10}"#, type: "music")
        #expect(PhysicalSize.of(item) == PhysicalSize.estimate(item))
        #expect(item.aspectRatio == 1)
    }
}

/// Answers requests by host, so tests that run side by side do not see each other's traffic.
nonisolated private final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated struct Reply: Sendable {
        var status = 200
        var body = Data()
    }

    static let replies = Mutex<[String: Reply]>([:])
    static let requests = Mutex<[String: [URLRequest]]>([:])

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }

    static func client(host: String, token: String = "secret", reply: Reply) -> APIClient {
        replies.withLock { $0[host] = reply }
        return APIClient(config: ServerConfig(baseURL: URL(string: "https://\(host)")!, token: token), session: session())
    }

    static func seen(_ host: String) -> [URLRequest] {
        requests.withLock { $0[host] ?? [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let host = request.url?.host ?? ""
        Self.requests.withLock { $0[host, default: []].append(request) }
        let reply = Self.replies.withLock { $0[host] } ?? Reply(status: 404)
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

struct APIClientRuleTests {
    private func client(token: String = "secret") -> APIClient {
        APIClient(config: ServerConfig(baseURL: URL(string: "https://shelf.test:8443")!, token: token), session: StubProtocol.session())
    }

    @Test func idsInPathsArePercentEncoded() {
        #expect(APIClient.encodeSegment("45f35e82758bbd520fa69fc6") == "45f35e82758bbd520fa69fc6")
        #expect(APIClient.encodeSegment("a b+c/d?e#f%") == "a%20b%2Bc%2Fd%3Fe%23f%25")
        #expect(APIClient.encodeSegment("x.y-z_w*~") == "x.y-z_w*%7E")
        #expect(APIClient.encodeSegment("é本") == "%C3%A9%E6%9C%AC")
    }

    @Test func jsonRequestsAskForJSONWithTheBearerTokenAndAndroidTimeout() {
        let request = client().jsonRequest(URL(string: "https://shelf.test:8443/api/v1/libraries")!, method: "PUT")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        #expect(request.timeoutInterval == 30)
        #expect(request.httpMethod == "PUT")
    }

    @Test func aBlankTokenSendsNoBearerHeader() {
        #expect(client(token: "").authHeaders.isEmpty)
        #expect(client(token: "  ").authHeaders.isEmpty)
        #expect(client(token: " ").jsonRequest(URL(string: "https://shelf.test:8443/x")!).value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func fileRequestsKeepTheSessionTimeoutAndSendNoAcceptHeader() {
        let request = client().request(URL(string: "https://shelf.test:8443/api/v1/items/a/file")!)
        #expect(request.value(forHTTPHeaderField: "Accept") == nil)
        #expect(request.timeoutInterval == 60)
    }

    @Test func errorMessagesComeFromTheBodyOrAndroidsLine() {
        #expect(APIError.status(409, #"{"apiVersion":"cloudshelf/v1","data":{"error":"revision conflict"}}"#).errorDescription == "revision conflict")
        #expect(APIError.status(500, "").errorDescription == "CloudShelf returned HTTP 500")
        #expect(APIError.status(502, "<html>Bad Gateway</html>").errorDescription == "CloudShelf returned HTTP 502")
        #expect(APIError.status(400, #"{"data":{"error":"  "}}"#).errorDescription == "CloudShelf returned HTTP 400")
        #expect(APIError.status(400, #"{"data":[]}"#).errorDescription == "CloudShelf returned HTTP 400")
        #expect(APIError.status(412, "x").statusCode == 412)
        #expect(APIError.notConfigured.statusCode == nil)
        #expect(APIError.refreshText(URLError(.notConnectedToInternet)) == "Could not reach CloudShelf")
        #expect(APIError.refreshText(APIError.status(503, "")) == "CloudShelf returned HTTP 503")
        var read = URLRequest(url: URL(string: "https://shelf.test/api/v1/libraries")!)
        #expect(!APIClient.readsErrorText(read))
        read.url = URL(string: "https://shelf.test/api/v1/notebooks/n/pages/0")
        #expect(APIClient.readsErrorText(read))
        read.url = URL(string: "https://shelf.test/api/v1/libraries")
        read.httpMethod = "PUT"
        #expect(APIClient.readsErrorText(read))
    }

    @Test func catalogCallsEncodeTheLibraryAndSendJSONHeaders() async throws {
        let body = #"{"apiVersion":"cloudshelf/v1","data":{"library":{"id":"my lib","name":"L","type":"book"},"revision":"r","items":[]}}"#
        let client = StubProtocol.client(host: "catalog.test", reply: .init(body: Data(body.utf8)))
        let catalog = try await client.catalog("my lib")
        #expect(catalog.library.id == "my lib")
        let request = try #require(StubProtocol.seen("catalog.test").first)
        #expect(request.url?.absoluteString == "https://catalog.test/api/v1/libraries/my%20lib/items")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
    }

    @Test func aFailedReadSaysAndroidsLineAndAFailedWriteTheServersMessage() async {
        let client = StubProtocol.client(host: "failing.test", reply: .init(status: 404, body: Data(#"{"data":{"error":"library not found"}}"#.utf8)))
        do {
            _ = try await client.libraries()
            Issue.record("the call should have failed")
        } catch let error as APIError {
            #expect(error.statusCode == 404)
            #expect(error.localizedDescription == "CloudShelf returned HTTP 404")
        } catch {
            Issue.record("unexpected error \(error)")
        }
        do {
            try await client.send("PUT", "/api/v1/anything")
            Issue.record("the call should have failed")
        } catch {
            #expect((error as? APIError)?.statusCode == 404 && error.localizedDescription == "library not found")
        }
    }

    @Test func notModifiedIsStillNotAnError() async throws {
        let client = StubProtocol.client(host: "unchanged.test", reply: .init(status: 304))
        let (_, response) = try await client.data(for: client.request(URL(string: "https://unchanged.test/api/v1/items/a/text-layer")!))
        #expect(response.statusCode == 304)
    }
}

struct ArtworkRequestTests {
    private let revision = "0123456789abcdef0123456789abcdef"

    @Test func onlyVersionedArtworkRoutesCanUseThePersistentCache() {
        for path in ["items/game/assets/cover/0", "items/game/assets/spine/1", "items/book/pages/0", "notebooks/note/cover"] {
            #expect(ArtworkRequest.isVersionedArtwork("https://server.test/api/v1/\(path)?artworkRevision=\(revision)"), "\(path)")
        }
        let others: [String?] = [
            nil,
            "file:///tmp/cover.png",
            "https://server.test/api/v1/items/game/assets/cover/0",
            "https://server.test/api/v1/notebooks/note/cover?v=1",
            "https://server.test/api/v1/items/book/pages/1?artworkRevision=\(revision)",
            "https://server.test/api/v1/sync/thumbs/hash?artworkRevision=\(revision)",
            "https://server.test/api/v1/items/game/file?artworkRevision=\(revision)",
            "https://server.test/api/v1/items/game/assets/cover/0?artworkRevision=invalid",
        ]
        for url in others {
            #expect(!ArtworkRequest.isVersionedArtwork(url), "\(url ?? "nil")")
        }
    }

    @Test func theRevisionAndPathMustMatchInFull() {
        let upper = revision.uppercased()
        #expect(!ArtworkRequest.isVersionedArtwork("https://server.test/api/v1/items/game/assets/cover/0?artworkRevision=\(upper)"))
        #expect(!ArtworkRequest.isVersionedArtwork("https://server.test/api/v1/items/game/assets/cover/0?artworkRevision=\(revision)0"))
        #expect(!ArtworkRequest.isVersionedArtwork("https://server.test/prefix/api/v1/items/game/assets/cover/0?artworkRevision=\(revision)"))
        #expect(!ArtworkRequest.isVersionedArtwork("https://server.test/api/v1/items/game/assets/cover/0/extra?artworkRevision=\(revision)"))
        #expect(!ArtworkRequest.isVersionedArtwork("cloudshelf-cbz://abc/0?artworkRevision=\(revision)"))
        #expect(ArtworkRequest.isVersionedArtwork("http://server.test:8765/api/v1/items/a%20b/assets/cover/12?maxEdge=4&artworkRevision=\(revision)"))
        #expect(ArtworkRequest.isVersionedArtwork(URL(string: "https://server.test/api/v1/notebooks/note/cover?artworkRevision=\(revision)")))
        #expect(!ArtworkRequest.isVersionedArtwork(nil as URL?))
    }

    @Test func onlyVersionedArtworkIsServedFromDisk() {
        func policy(_ url: String) -> URLRequest.CachePolicy { ArtworkRequest.cachePolicy(for: URL(string: url)!) }
        #expect(policy("https://server.test/api/v1/items/game/assets/cover/0?artworkRevision=\(revision)") == .returnCacheDataElseLoad)
        #expect(policy("https://server.test/api/v1/items/book/pages/0?artworkRevision=\(revision)") == .returnCacheDataElseLoad)
        #expect(policy("https://server.test/api/v1/items/game/assets/cover/0") == .reloadIgnoringLocalCacheData)
        #expect(policy("https://server.test/api/v1/notebooks/note/cover?v=1") == .reloadIgnoringLocalCacheData)
        #expect(policy("https://server.test/api/v1/sync/thumbs/hash?artworkRevision=\(revision)") == .reloadIgnoringLocalCacheData)
        // Reader pages keep HTTP caching.
        #expect(policy("https://server.test/api/v1/items/book/pages/1?artworkRevision=\(revision)") == .useProtocolCachePolicy)
        #expect(policy("https://server.test/api/v1/items/book/pages/14?maxEdge=2400") == .useProtocolCachePolicy)
    }

    @Test func bearerHeaderIsRestrictedToConfiguredOrigin() {
        #expect(ArtworkRequest.authorizationHeader(baseURL: "https://shelf.example:8443", token: "secret",
                                                   artworkURL: "https://shelf.example:8443/api/v1/notebooks/abc/cover?v=2") == "Bearer secret")
        #expect(ArtworkRequest.authorizationHeader(baseURL: "https://shelf.example", token: "secret", artworkURL: "https://evil.example/cover") == nil)
        #expect(ArtworkRequest.authorizationHeader(baseURL: "https://shelf.example", token: "secret", artworkURL: "https://shelf.example:8443/cover") == nil)
        #expect(ArtworkRequest.authorizationHeader(baseURL: "https://shelf.example", token: nil, artworkURL: "https://shelf.example/cover") == nil)
    }

    @Test func originComparesSchemeHostAndEffectivePort() {
        func header(_ base: String, _ artwork: String, token: String? = "secret") -> String? {
            ArtworkRequest.authorizationHeader(baseURL: base, token: token, artworkURL: artwork)
        }
        #expect(header("https://shelf.example", "https://SHELF.example:443/cover") == "Bearer secret")
        #expect(header("http://shelf.example:80", "http://shelf.example/cover") == "Bearer secret")
        #expect(header("https://shelf.example", "/api/v1/items/a/assets/cover/0") == "Bearer secret")
        #expect(header("https://shelf.example", "http://shelf.example/cover") == nil)
        #expect(header("https://shelf.example", "https://shelf.example.evil.test/cover") == nil)
        #expect(header("https://shelf.example", "https://shelf.example@evil.test/cover") == nil)
        #expect(header("https://shelf.example", "file:///tmp/cover.png") == nil)
        #expect(header("ftp://shelf.example", "ftp://shelf.example/cover") == nil)
        #expect(header("https://shelf.example", "https://shelf.example/cover", token: " ") == nil)
    }

    @Test func artworkRequestsCarryThePolicyAndOnlyTheirOwnToken() {
        let client = APIClient(config: ServerConfig(baseURL: URL(string: "https://shelf.test:8443")!, token: "secret"),
                               session: StubProtocol.session())
        let own = client.artworkRequest(URL(string: "https://shelf.test:8443/api/v1/items/a/assets/cover/0?artworkRevision=\(revision)")!)
        #expect(own.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        #expect(own.cachePolicy == .returnCacheDataElseLoad)
        let foreign = client.artworkRequest(URL(string: "https://images.elsewhere.test/cover.jpg")!)
        #expect(foreign.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(foreign.cachePolicy == .reloadIgnoringLocalCacheData)
    }

    @Test func theLoaderSendsTheTokenOnlyToTheServer() async throws {
        let png = try #require(Drawing.image(size: CGSize(width: 4, height: 2)) { rect in
            PlatformColor.red.setFill()
            Drawing.fill(rect)
        }.pngRepresentation)
        let client = StubProtocol.client(host: "art.test", reply: .init(body: png))
        StubProtocol.replies.withLock { $0["cdn.elsewhere.test"] = .init(body: png) }
        let loader = ImageLoader(client: client)

        let own = try await loader.image(URL(string: "https://art.test/api/v1/items/a/assets/cover/0")!, maxPixel: 64)
        #expect(own.size.height > 0 && own.size.width == own.size.height * 2)
        _ = try await loader.image(URL(string: "https://cdn.elsewhere.test/cover.png")!, maxPixel: 64)

        #expect(StubProtocol.seen("art.test").first?.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        let foreign = try #require(StubProtocol.seen("cdn.elsewhere.test").first)
        #expect(foreign.value(forHTTPHeaderField: "Authorization") == nil)

        // A picture of a downloaded narration package is read from its file.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try png.write(to: file)
        let local = try await loader.image(file, maxPixel: 64)
        #expect(local.size.width == local.size.height * 2 && StubProtocol.seen("").isEmpty)
    }

    @Test func decodedImageMemoryIsBoundedByDeviceMemory() {
        #if os(macOS)
        #expect(ImageLoader.memoryLimit() == 512 << 20)
        #else
        #expect(ImageLoader.memoryLimit(physicalMemory: 1 << 30) == 64 << 20)
        #expect(ImageLoader.memoryLimit(physicalMemory: 4 << 30) == 128 << 20)
        #expect(ImageLoader.memoryLimit(physicalMemory: 16 << 30) == 192 << 20)
        #endif
    }
}

struct ArtworkRetryTests {
    private typealias Path = ArtworkRetry.PathState

    @Test func aPathThatBecomesUsableAsksForARetry() {
        #expect(ArtworkRetry.shouldRetry(from: Path(isSatisfied: false), to: Path(isSatisfied: true)))
        #expect(!ArtworkRetry.shouldRetry(from: Path(isSatisfied: true), to: Path(isSatisfied: true)))
        #expect(!ArtworkRetry.shouldRetry(from: Path(isSatisfied: true), to: Path(isSatisfied: false)))
        #expect(!ArtworkRetry.shouldRetry(from: Path(isSatisfied: false), to: Path(isSatisfied: false)))
        // The first report is the baseline.
        #expect(!ArtworkRetry.shouldRetry(from: nil, to: Path(isSatisfied: true)))
    }

    @Test func aNewInterfaceOnAUsablePathAsksForARetry() {
        let wifi = Path(isSatisfied: true, interfaces: ["en0"])
        let withVPN = Path(isSatisfied: true, interfaces: ["en0", "utun4"])
        #expect(ArtworkRetry.shouldRetry(from: wifi, to: withVPN))
        #expect(!ArtworkRetry.shouldRetry(from: withVPN, to: wifi))
        #expect(!ArtworkRetry.shouldRetry(from: wifi, to: Path(isSatisfied: false, interfaces: ["en0", "utun4"])))
    }

    @Test func pathChangesBumpTheGenerationOnlyWhenARetryIsDue() {
        let retry = ArtworkRetry(watching: false)
        retry.pathChanged(to: Path(isSatisfied: true, interfaces: ["en0"]))
        #expect(retry.generation == 0)
        retry.pathChanged(to: Path(isSatisfied: false))
        #expect(retry.generation == 0)
        retry.pathChanged(to: Path(isSatisfied: true, interfaces: ["en0"]))
        #expect(retry.generation == 1)
        retry.pathChanged(to: Path(isSatisfied: true, interfaces: ["en0"]))
        #expect(retry.generation == 1)
        retry.bump()
        #expect(retry.generation == 2)
    }
}
