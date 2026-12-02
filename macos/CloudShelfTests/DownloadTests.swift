import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import CloudShelf

/// A file server inside the process: Range, a connection that drops, a server that ignores Range.
nonisolated final class StubFileServer: URLProtocol, @unchecked Sendable {
    struct Seen: Sendable {
        let path: String
        let range: String?
        let authorization: String?
        let ifMatch: String?
        let encoding: String?
    }

    struct State {
        var files: [String: Data] = [:]
        var seen: [Seen] = []
        /// Paths whose next answer stops after this many bytes, then the connection is lost.
        var dropAfter: [String: Int] = [:]
        var ignoreRange = false
        var status: [String: Int] = [:]
        var delay: TimeInterval = 0
        var active = 0
        var mostActive = 0
    }

    static let state = Mutex(State())
    static func reset() { state.withLock { $0 = State() } }
    static func requests(_ path: String) -> [Seen] { state.withLock { $0.seen.filter { $0.path == path } } }

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubFileServer.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "files.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let path = request.url?.path ?? ""
        let range = request.value(forHTTPHeaderField: "Range")
        let (body, drop, ignoreRange, status, delay) = Self.state.withLock { state -> (Data?, Int?, Bool, Int?, TimeInterval) in
            state.seen.append(Seen(path: path, range: range, authorization: request.value(forHTTPHeaderField: "Authorization"),
                                   ifMatch: request.value(forHTTPHeaderField: "If-Match"), encoding: request.value(forHTTPHeaderField: "Accept-Encoding")))
            state.active += 1
            state.mostActive = max(state.mostActive, state.active)
            return (state.files[path], state.dropAfter.removeValue(forKey: path), state.ignoreRange, state.status[path], state.delay)
        }
        defer { Self.state.withLock { $0.active -= 1 } }
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        func respond(_ code: Int, _ headers: [String: String] = [:]) {
            let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        guard let body, status == nil else {
            respond(status ?? 404)
            client?.urlProtocol(self, didLoad: Data(#"{"data":{"error":"missing"}}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        var payload = body
        if let range, !ignoreRange, let start = Int(range.dropFirst("bytes=".count).dropLast()) {
            payload = body.subdata(in: min(start, body.count)..<body.count)
            respond(206, ["Content-Range": "bytes \(start)-\(body.count - 1)/\(body.count)"])
        } else {
            respond(200)
        }
        if let drop {
            client?.urlProtocol(self, didLoad: payload.prefix(drop))
            // Let the bytes reach the task before the connection goes.
            Thread.sleep(forTimeInterval: 0.1)
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }
}

nonisolated private func bytes(_ count: Int, seed: UInt8) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }) }

/// The catalog a test store sees. A test changes it as a refresh would.
nonisolated final class CatalogBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: MediaItem] = [:]
    func withLock<T>(_ body: (inout [String: MediaItem]) -> T) -> T { lock.withLock { body(&items) } }
}

/// The pure rules, from Android's unit tests.
struct DownloadRuleTests {
    private func file(_ id: String, _ size: Int64 = 10, _ sha: String = "aa") -> FileIdentity { FileIdentity(id: id, size: size, sha256: sha) }
    private func record(_ state: DownloadState, _ files: [FileIdentity], local: Set<String> = []) -> DownloadRecord {
        DownloadRecord(state: state, progress: 0.4, error: "old", medium: .game, files: files, local: local)
    }

    @Test func theSameFilesKeepTheirStateAndCopies() {
        let old = record(.cached, [file("cue"), file("bin", 20, "BB")], local: ["cue", "bin"])
        #expect(DownloadRules.reconcile(old, fresh: [file("bin", 20, "bb"), file("cue")]) == old)
    }

    @Test func oneChangedFileMakesTheWholeItemStale() {
        let old = record(.cached, [file("cue"), file("bin", 20, "bb")], local: ["cue", "bin"])
        for fresh in [[file("cue"), file("bin", 20, "cc")], [file("cue"), file("bin", 21, "bb")], [file("cue"), file("bin2", 20, "bb")],
                      [file("cue")], [file("cue"), file("bin", 20, "bb"), file("extra")]] {
            let next = DownloadRules.reconcile(old, fresh: fresh)
            #expect(next?.state == .stale && next?.progress == 0 && next?.error == nil && next?.local.isEmpty == true)
        }
        // Only the CUE was local: still stale. Nothing local: the fresh row, which reads as remote.
        #expect(DownloadRules.reconcile(record(.error, [file("cue"), file("bin")], local: ["cue"]), fresh: [file("cue")])?.state == .stale)
        #expect(DownloadRules.reconcile(record(.error, [file("cue")]), fresh: [file("cue", 11)]) == nil)
        #expect(!DownloadRules.sameFiles([file("a"), file("a")], [file("a"), file("a")]))
    }

    @Test func estimateTextMatchesAndroid() {
        #expect(DownloadEstimate.format(bytesPerSecond: 1_700_000, secondsLeft: 500) == "1.7 MB/s · 9 min left")
        #expect(DownloadEstimate.format(bytesPerSecond: 850_000, secondsLeft: 3_700) == "850 KB/s · 1 hr 2 min left")
        #expect(DownloadEstimate.format(bytesPerSecond: 10, secondsLeft: 0) == "1 KB/s · 1 sec left")
        #expect(DownloadEstimate.format(bytesPerSecond: 2_000_000, secondsLeft: 7_200) == "2.0 MB/s · 2 hr left")
        var estimate = DownloadEstimate()
        estimate.update(bytes: 0, total: 10_000_000, now: 100)
        #expect(estimate.text == nil)
        estimate.update(bytes: 500_000, total: 10_000_000, now: 100.5)
        #expect(estimate.text == nil)
        estimate.update(bytes: 2_000_000, total: 10_000_000, now: 101)
        #expect(estimate.text == "2.0 MB/s · 4 sec left")
        estimate.update(bytes: 3_000_000, total: 10_000_000, now: 102)
        #expect(estimate.bytesPerSecond == 2_000_000 * 0.75 + 1_000_000 * 0.25)
        estimate.update(bytes: 1_000, total: 10_000_000, now: 103)
        #expect(estimate.text == nil)
    }

    @Test func labelsSizesAndAlbumState() {
        #expect(DownloadRules.formatBytes(12) == "12 B")
        #expect(DownloadRules.formatBytes(340 * 1024) == "340 KB")
        #expect(DownloadRules.formatBytes(12 * 1024 * 1024) == "12.0 MB")
        #expect(DownloadRules.formatBytes(3 * 1024 * 1024 * 1024 / 2) == "1.5 GB")
        #expect(DownloadRules.statusText(.queued, progress: 0, error: nil, medium: .pages) == "Waiting to download…")
        #expect(DownloadRules.statusText(.downloading, progress: 0.429, error: nil, medium: .pages) == "Downloading 42%")
        #expect(DownloadRules.statusText(.verifying, progress: 1, error: nil, medium: .game) == "Verifying files…")
        #expect(DownloadRules.statusText(.verifying, progress: 1, error: nil, medium: .book) == "Verifying download…")
        #expect(DownloadRules.statusText(.error, progress: 0, error: nil, medium: .music) == "Download failed")
        #expect(DownloadRules.statusText(.stale, progress: 0, error: nil, medium: .music) == nil)
        #expect(DownloadRules.albumState([.cached, .cached]) == .cached)
        #expect(DownloadRules.albumState([.cached, .error, .downloading]) == .error)
        #expect(DownloadRules.albumState([.queued, .downloading, .verifying]) == .verifying)
        #expect(DownloadRules.albumState([.cached, .queued]) == .queued)
        #expect(DownloadRules.albumState([.cached, .remote]) == .stale)
        #expect(DownloadRules.albumState([.remote]) == .remote)
        #expect(DownloadMedium.game.maxRetries == 10 && DownloadMedium.book.maxRetries == 4 && DownloadMedium.pages.maxRetries == 3 && DownloadMedium.music.maxRetries == 0)
        #expect(DownloadRules.backoff(attempt: 1) == .seconds(30) && DownloadRules.backoff(attempt: 2) == .seconds(60) && DownloadRules.backoff(attempt: 30) == .seconds(18_000))
    }
}

/// The download state machine against the in-process file server.
@MainActor @Suite(.serialized)
struct DownloadStoreTests {
    private let config = ServerConfig(baseURL: URL(string: "https://files.test")!, token: "secret")
    private let catalog = CatalogBox()

    init() { StubFileServer.reset() }

    private func item(_ id: String, type: String, files: [(role: String, name: String, data: Data)], sha: [String: String] = [:]) -> MediaItem {
        let list = files.enumerated().map { index, file in
            StubFileServer.state.withLock { $0.files["/\(id)/\(file.name)"] = file.data }
            return """
            {"id":"\(id)-\(index)","role":"\(file.role)","order":\(index),"relativePath":"\(file.name)","name":"\(file.name)",
             "mediaType":"application/octet-stream","size":\(file.data.count),"sha256":"\(sha[file.name] ?? SHA256.hex(file.data))",
             "contentUrl":"https://files.test/\(id)/\(file.name)"}
            """
        }.joined(separator: ",")
        let json = "{\"id\":\"\(id)\",\"libraryId\":\"lib\",\"type\":\"\(type)\",\"title\":\"Title \(id)\",\"files\":[\(list)]}"
        let item = try! JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
        catalog.withLock { $0[id] = item }
        return item
    }

    private func store(_ root: URL = temporaryDirectory()) -> OfflineStore {
        let store = OfflineStore(root: root, transport: RangeTransport(configuration: StubFileServer.configuration))
        let client = APIClient(config: config, session: URLSession(configuration: StubFileServer.configuration))
        store.client = { client }
        let catalog = catalog
        store.catalogItem = { id in catalog.withLock { $0[id] } }
        store.freeBytes = { 1 << 40 }
        store.retryDelay = { _ in .milliseconds(5) }
        return store
    }

    private func settle(_ store: OfflineStore, _ item: MediaItem, until done: (DownloadState) -> Bool) async {
        for _ in 0..<400 where !done(store.downloadState(item)) { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func aGameDownloadsEveryFileVerifiesAndPublishes() async throws {
        let game = item("game", type: "game", files: [("primary", "Game.cue", bytes(300, seed: 1)), ("disc-data", "Game.bin", bytes(70_000, seed: 2))])
        let store = store()
        #expect(store.downloadState(game) == .remote && store.stored(game) == .none)
        await store.download(game)
        #expect(store.downloadState(game) == .cached && store.isDownloaded(game) && store.stored(game) == .complete)
        #expect(try Data(contentsOf: store.localURL(for: game.files[1], of: game)) == bytes(70_000, seed: 2))
        #expect(store.localPrimary(game)?.lastPathComponent == "Game.cue")
        let seen = try #require(StubFileServer.requests("/game/Game.bin").first)
        #expect(seen.authorization == "Bearer secret" && seen.encoding == "identity" && seen.range == nil)
        #expect(store.downloadedIDs() == ["game"] && store.bytesOnDisk(itemID: "game") >= 70_300)
        // A second tap does nothing.
        store.enqueue([game])
        #expect(StubFileServer.requests("/game/Game.bin").count == 1)
        // A new store on the same folder still has it.
        #expect(self.store(store.root).downloadState(game) == .cached)
    }

    @Test func anInterruptedDownloadResumesWithRangeAfterARelaunch() async throws {
        let data = bytes(50_000, seed: 3)
        let track = item("track", type: "music", files: [("primary", "Song.flac", data)])
        StubFileServer.state.withLock { $0.dropAfter["/track/Song.flac"] = 12_345 }
        let root = temporaryDirectory()
        let first = store(root)
        await first.download(track)
        // Music does not retry by itself. The bytes stay for the next try.
        #expect(first.downloadState(track) == .error)
        #expect(first.error(track)?.isEmpty == false && first.statusText(track) == first.error(track))
        let partial = root.appendingPathComponent("track/.\(SHA256.hex(data)).part")
        #expect(try Data(contentsOf: partial).count == 12_345)

        let relaunched = store(root)
        #expect(relaunched.downloadState(track) == .error)
        await relaunched.download(track)
        #expect(relaunched.downloadState(track) == .cached)
        #expect(StubFileServer.requests("/track/Song.flac").map(\.range) == [nil, "bytes=12345-"])
        #expect(try Data(contentsOf: #require(relaunched.localPrimary(track))) == data)
        #expect(!FileManager.default.fileExists(atPath: partial.path))
    }

    @Test func workQueuedWhenTheAppStoppedStartsAgain() async throws {
        let data = bytes(40_000, seed: 4)
        let comic = item("comic", type: "comic", files: [("primary", "Vol.cbz", data)])
        let root = temporaryDirectory()
        // As the app left it: the item was downloading, with 9,000 bytes on disk.
        try FileManager.default.createDirectory(at: root.appendingPathComponent("comic"), withIntermediateDirectories: true)
        try data.prefix(9_000).write(to: root.appendingPathComponent("comic/.\(SHA256.hex(data)).part"))
        let ledger = ["comic": DownloadRecord(state: .downloading, progress: 0.2, medium: .pages, files: comic.files.map(FileIdentity.init))]
        try JSONEncoder().encode(ledger).write(to: root.appendingPathComponent(".downloads.json"))
        let store = store(root)
        #expect(store.downloadState(comic) == .downloading && store.pendingIDs() == ["comic"])
        store.resume()
        await settle(store, comic) { $0 == .cached }
        #expect(store.downloadState(comic) == .cached)
        #expect(StubFileServer.requests("/comic/Vol.cbz").map(\.range) == ["bytes=9000-"])
    }

    @Test func aServerThatIgnoresRangeStartsOver() async throws {
        let data = bytes(30_000, seed: 5)
        let track = item("t2", type: "music", files: [("primary", "A.mp3", data)])
        let root = temporaryDirectory()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("t2"), withIntermediateDirectories: true)
        try Data(repeating: 9, count: 5_000).write(to: root.appendingPathComponent("t2/.\(SHA256.hex(data)).part"))
        StubFileServer.state.withLock { $0.ignoreRange = true }
        let store = store(root)
        await store.download(track)
        #expect(store.downloadState(track) == .cached)
        #expect(try Data(contentsOf: #require(store.localPrimary(track))) == data)
    }

    @Test func aWrongHashDeletesTheBytesAndAGameRetriesTenTimes() async throws {
        // Ten retries after the first run, as Android's `runAttemptCount < 10` allows: eleven runs.
        let game = item("bad", type: "game", files: [("primary", "Bad.gba", bytes(2_000, seed: 6))], sha: ["Bad.gba": String(repeating: "ab", count: 32)])
        let store = store()
        store.enqueue([game])
        await settle(store, game) { _ in StubFileServer.requests("/bad/Bad.gba").count >= 11 }
        try? await Task.sleep(for: .milliseconds(150))
        #expect(StubFileServer.requests("/bad/Bad.gba").count == 11)
        #expect(store.downloadState(game) == .error && store.error(game) == "SHA-256 verification failed for Bad.gba")
        #expect(!store.isDownloaded(game))
        let left = try FileManager.default.contentsOfDirectory(atPath: store.folder(for: game).path)
        #expect(left.isEmpty)
    }

    @Test func aFailureWaitingToRetryIsTriedAgainAfterARelaunch() async throws {
        let game = item("later", type: "game", files: [("primary", "Later.gba", bytes(2_000, seed: 11))])
        StubFileServer.state.withLock { $0.status["/later/Later.gba"] = 503 }
        let root = temporaryDirectory()
        let first = store(root)
        first.retryDelay = { _ in .seconds(300) }
        first.enqueue([game])
        await settle(first, game) { $0 == .error }
        #expect(first.downloadState(game) == .error && StubFileServer.requests("/later/Later.gba").count == 1)
        // A refresh in the same run leaves the waiting retry alone.
        first.resume()
        #expect(first.downloadState(game) == .error)

        // The next launch reads the saved state. The rest of the backoff still counts.
        StubFileServer.state.withLock { $0.status["/later/Later.gba"] = nil }
        let early = store(root)
        early.resume()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(early.downloadState(game) == .error && StubFileServer.requests("/later/Later.gba").count == 1)
        early.cancel([game])

        // Once the backoff has passed, a launch goes on at once, with the attempt counted.
        let waiting = ["later": DownloadRecord(state: .error, error: "x", medium: .game, files: game.files.map(FileIdentity.init), attempts: 1,
                                               retryPending: true, retryAt: Date().addingTimeInterval(300))]
        try JSONEncoder().encode(waiting).write(to: root.appendingPathComponent(".downloads.json"))
        let second = store(root)
        second.now = { Date().addingTimeInterval(301) }
        #expect(second.downloadState(game) == .error)
        second.resume()
        await settle(second, game) { $0 == .cached }
        #expect(second.downloadState(game) == .cached && second.isDownloaded(game))

        // A failure that will not retry stays failed after a relaunch. Music never retries.
        let denied = item("denied2", type: "music", files: [("primary", "D2.gba", bytes(100, seed: 12))])
        StubFileServer.state.withLock { $0.status["/denied2/D2.gba"] = 403 }
        await second.download(denied)
        let third = store(root)
        third.resume()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(third.downloadState(denied) == .error && StubFileServer.requests("/denied2/D2.gba").count == 1)
    }

    @Test func aRefusalIsNotRetriedAndAComicWaitsQueuedWithItsMessage() async throws {
        let denied = item("denied", type: "music", files: [("primary", "D.gba", bytes(100, seed: 7))])
        StubFileServer.state.withLock { $0.status["/denied/D.gba"] = 403 }
        let store = store()
        await store.download(denied)
        #expect(store.error(denied) == "CloudShelf returned HTTP 403" && StubFileServer.requests("/denied/D.gba").count == 1)

        let comic = item("busy", type: "comic", files: [("primary", "B.cbz", bytes(100, seed: 8))])
        StubFileServer.state.withLock { $0.status["/busy/B.cbz"] = 503 }
        store.retryDelay = { _ in .seconds(30) }
        store.enqueue([comic])
        await settle(store, comic) { _ in store.error(comic) != nil }
        #expect(store.downloadState(comic) == .queued && store.error(comic) == "Server returned HTTP 503")
        store.cancel([comic])
        #expect(store.downloadState(comic) == .remote)

        let full = item("full", type: "comic", files: [("primary", "F.cbz", bytes(100, seed: 9))])
        store.freeBytes = { 10 }
        await store.download(full)
        #expect(store.downloadState(full) == .error && store.error(full) == "Not enough storage to download this comic")
        #expect(StubFileServer.requests("/full/F.cbz").isEmpty)
    }

    @Test func removeDuringATransferCannotPublish() async throws {
        let game = item("slow", type: "game", files: [("primary", "S.gba", bytes(5_000, seed: 10))])
        StubFileServer.state.withLock { $0.delay = 0.3 }
        let store = store()
        store.enqueue([game])
        await settle(store, game) { $0 == .downloading }
        store.remove(game)
        #expect(store.downloadState(game) == .remote)
        try await Task.sleep(for: .milliseconds(600))
        #expect(store.downloadState(game) == .remote && !store.isDownloaded(game))
        #expect(!FileManager.default.fileExists(atPath: store.localURL(for: game.files[0], of: game).path))
    }

    @Test func cancelKeepsTheBytesAndMusicRunsOneTrackAtATime() async throws {
        let tracks = (0..<4).map { item("album-\($0)", type: "music", files: [("primary", "T\($0).mp3", bytes(3_000, seed: UInt8(20 + $0)))]) }
        StubFileServer.state.withLock { $0.delay = 0.05 }
        let store = store()
        store.enqueue(tracks)
        #expect(store.isTransferring(tracks) && store.downloadState(of: tracks) != .cached)
        #expect(tracks.map(store.downloadState).filter { $0 == .queued }.count >= 3)
        store.cancel([tracks[3]])
        for track in tracks.prefix(3) { await settle(store, track) { $0 == .cached } }
        #expect(StubFileServer.state.withLock { $0.mostActive } == 1)
        #expect(store.downloadState(of: tracks) == .stale && store.state(of: tracks) == .some)
        #expect(store.downloadState(tracks[3]) == .remote && StubFileServer.requests("/album-3/T3.mp3").isEmpty)
        #expect(abs(store.progress(of: tracks) - 0.75) < 0.001)
        store.remove(tracks)
        #expect(store.state(of: tracks) == .none && store.downloadedIDs().isEmpty)
    }

    @Test func aChangedRevisionIsStaleAndDownloadsAgain() async throws {
        let old = bytes(4_000, seed: 30), new = bytes(4_500, seed: 31)
        let comicV1 = item("rev-comic", type: "comic", files: [("primary", "C.cbz", old)])
        let gameV1 = item("rev-game", type: "game", files: [("primary", "G.gba", old)])
        let gone = item("gone-track", type: "music", files: [("primary", "X.mp3", old)])
        let store = store()
        for item in [comicV1, gameV1, gone] { await store.download(item) }
        #expect(store.downloadedIDs().count == 3)

        // The next refresh brings new files for two items, and one item has left the catalog.
        let comicV2 = item("rev-comic", type: "comic", files: [("primary", "C.cbz", new)])
        let gameV2 = item("rev-game", type: "game", files: [("primary", "G.gba", new)])
        catalog.withLock { $0["gone-track"] = nil }
        store.catalogChanged()
        #expect(store.downloadState(comicV2) == .remote && store.downloadState(gameV2) == .stale)
        #expect(!store.isDownloaded(comicV2) && !store.isDownloaded(gameV2) && store.localPrimary(gameV2) == nil)
        // Old comic and music bytes go at once. The game's stay until its next download.
        #expect(!FileManager.default.fileExists(atPath: store.folder(for: comicV2).path))
        #expect(!FileManager.default.fileExists(atPath: store.root.appendingPathComponent("gone-track").path))
        #expect(try Data(contentsOf: store.localURL(for: gameV2.files[0], of: gameV2)) == old)

        await store.download(gameV2)
        #expect(store.downloadState(gameV2) == .cached)
        #expect(try Data(contentsOf: #require(store.localPrimary(gameV2))) == new)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.folder(for: gameV2).path).filter { $0.hasPrefix(".verified-") }.count == 1)
    }

    @Test func aCatalogChangeDuringATransferPublishesNothing() async throws {
        let v1 = item("mid", type: "game", files: [("primary", "M.gba", bytes(6_000, seed: 40))])
        StubFileServer.state.withLock { $0.delay = 0.3 }
        let store = store()
        store.enqueue([v1])
        await settle(store, v1) { $0 == .downloading }
        let v2 = item("mid", type: "game", files: [("primary", "M.gba", bytes(6_100, seed: 41))])
        store.catalogChanged()
        try await Task.sleep(for: .milliseconds(600))
        #expect(store.downloadState(v2) == .remote && !store.isDownloaded(v2) && store.error(v2) == nil)
    }

    private func epub(_ id: String) throws -> Data {
        let dir = temporaryDirectory()
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("META-INF"), withIntermediateDirectories: true)
        try Data(#"<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="package.opf"/></rootfiles></container>"#.utf8)
            .write(to: dir.appendingPathComponent("META-INF/container.xml"))
        try Data(#"<package xmlns="http://www.idpf.org/2007/opf"><manifest><item id="c" href="c0.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c"/></spine></package>"#.utf8)
            .write(to: dir.appendingPathComponent("package.opf"))
        try Data("<html><body><p>words \(id)</p></body></html>".utf8).write(to: dir.appendingPathComponent("c0.xhtml"))
        let archive = dir.appendingPathComponent("book.epub")
        try TestZip.make(archive, in: dir, paths: ["META-INF/container.xml", "package.opf", "c0.xhtml"])
        return try Data(contentsOf: archive)
    }

    private func publishManifests(_ id: String, epubSha: String, audio: Data, images: [Data]) {
        let audioSha = SHA256.hex(audio)
        let narration = """
        {"data":{"version":1,"itemId":"\(id)","sourceSha256":"\(epubSha)","title":"T","narrator":"N",
         "audio":{"url":"https://files.test/\(id)/narration/audio","mediaType":"audio/mp4","size":\(audio.count),"sha256":"\(audioSha)","durationMs":60000},
         "chapters":[{"index":0,"href":"c0.xhtml","title":"One","wordStartsMs":[0,500],"wordEndsMs":[400,900],"sentenceEnds":[1]}]}}
        """
        let list = images.enumerated().map { index, data in
            "{\"id\":\"img-\(index)\",\"mediaType\":\"image/jpeg\",\"size\":\(data.count),\"sha256\":\"\(SHA256.hex(data))\",\"timeMs\":\(1000 * (index + 1)),\"chapterIndex\":0,\"alt\":\"Picture \(index)\",\"url\":\"https://files.test/\(id)/illustrations/img-\(index)\"}"
        }.joined(separator: ",")
        let illustrations = "{\"data\":{\"version\":1,\"itemId\":\"\(id)\",\"sourceSha256\":\"\(epubSha)\",\"audioSha256\":\"\(audioSha)\",\"audioDurationMs\":60000,\"title\":\"T\",\"images\":[\(list)]}}"
        StubFileServer.state.withLock { state in
            state.files["/api/v1/items/\(id)/narration"] = Data(narration.utf8)
            state.files["/api/v1/items/\(id)/illustrations"] = images.isEmpty ? nil : Data(illustrations.utf8)
            state.files["/\(id)/narration/audio"] = audio
            for (index, data) in images.enumerated() { state.files["/\(id)/illustrations/img-\(index)"] = data }
        }
    }

    @Test func aNarratedBookDownloadsAsOnePackageAndUpgradesInPlace() async throws {
        let book = try epub("narrated"), audio = bytes(20_000, seed: 50), first = bytes(900, seed: 51), second = bytes(950, seed: 52)
        let item = item("narrated", type: "book", files: [("primary", "Book.epub", book), ("narration", "Book.m4b", audio)])
        publishManifests("narrated", epubSha: SHA256.hex(book), audio: audio, images: [first])
        // The audio fails the first time: the EPUB is local, the book is not complete.
        StubFileServer.state.withLock { $0.status["/narrated/narration/audio"] = 404 }
        let store = store()
        await store.download(item)
        #expect(store.downloadState(item) == .error && store.error(item) == "Offline media download returned HTTP 404")
        #expect(store.isLocal(item.files[0], of: item) && !store.isLocal(item.files[1], of: item) && store.stored(item) == .partly)
        #expect(store.narrationPackage(for: item) == nil)

        StubFileServer.state.withLock { $0.status = [:] }
        await store.download(item)
        #expect(store.downloadState(item) == .cached)
        let package = try #require(store.narrationPackage(for: item))
        #expect(try Data(contentsOf: package.audioFile) == audio && package.audioFile.lastPathComponent == "narration.audio")
        #expect(package.narration.audio.url == package.audioFile && package.audioMediaType == "audio/mp4")
        let image = try #require(package.illustrations?.images.first)
        #expect(image.url.isFileURL && image.url.lastPathComponent == "00000-\(SHA256.hex(first).prefix(24)).jpg")
        #expect(try Data(contentsOf: image.url) == first)
        #expect(StubFileServer.requests("/narrated/narration/audio").last?.ifMatch == "\"sha256-\(SHA256.hex(audio))\"")
        #expect(StubFileServer.requests("/narrated/Book.epub").count == 1)
        let marker = try JSONSerialization.jsonObject(with: Data(contentsOf: package.audioFile.deletingLastPathComponent().appendingPathComponent("package.json"))) as? [String: Any]
        #expect(marker?["itemId"] as? String == "narrated" && marker?["sourceSha256"] as? String == SHA256.hex(book))
        #expect(((marker?["narration"] as? [String: Any])?["audio"] as? [String: Any])?["url"] == nil)

        // The server gains a second picture: only that picture is fetched.
        publishManifests("narrated", epubSha: SHA256.hex(book), audio: audio, images: [first, second])
        let audioRequests = StubFileServer.requests("/narrated/narration/audio").count
        let client = APIClient(config: config, session: URLSession(configuration: StubFileServer.configuration))
        let prepared = try await NarrationPackages.prepare(itemID: "narrated", sourceSha256: SHA256.hex(book), client: client)
        let config = config
        let upgraded = try await NarrationPackages.download(prepared, itemFolder: store.folder(for: item), transport: store.transport,
                                                            authorization: { OfflineStore.authorization(for: $0, config: config) }, freeBytes: 1 << 40, progress: { _ in })
        #expect(upgraded.illustrations?.images.count == 2)
        #expect(StubFileServer.requests("/narrated/narration/audio").count == audioRequests)
        #expect(StubFileServer.requests("/narrated/illustrations/img-0").count == 1 && StubFileServer.requests("/narrated/illustrations/img-1").count == 1)
        #expect(store.narrationPackage(for: item)?.illustrations?.images.count == 2)
        store.remove(item)
        #expect(store.narrationPackage(for: item) == nil && !FileManager.default.fileExists(atPath: store.folder(for: item).path))
    }

    @Test func bookChecksAndOpeningABookKeepsIt() async throws {
        let notEpub = item("fake", type: "book", files: [("primary", "Fake.epub", bytes(500, seed: 60))])
        let store = store()
        await store.download(notEpub)
        #expect(store.downloadState(notEpub) == .error && store.error(notEpub) == "This file is not a readable EPUB")

        let data = try epub("opened")
        let book = item("opened", type: "book", files: [("primary", "Open.epub", data)])
        let url = try await store.open(book)
        #expect(try Data(contentsOf: url) == data)
        // One file, now local: the book is downloaded, and a second open asks the server nothing.
        #expect(store.isDownloaded(book) && store.downloadState(book) == .cached)
        _ = try await store.open(book)
        #expect(StubFileServer.requests("/opened/Open.epub").count == 1)
        #expect(OfflineStore.authorization(for: URL(string: "https://other.test/x")!, config: config) == nil)
        #expect(OfflineStore.authorization(for: URL(string: "https://FILES.test:443/x")!, config: config) == ["Authorization": "Bearer secret"])
        #expect(DownloadMedium(book) == .book && DownloadMedium(notEpub) == .book)
    }

    // MARK: Parity fixes

    @Test func idsHashesAndNamesFromTheCatalogNeverBecomePathsUnchecked() async throws {
        let root = temporaryDirectory().appendingPathComponent("Offline")
        let outside = root.deletingLastPathComponent().appendingPathComponent("keep.txt")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: outside)
        let store = store(root)
        let climbing = item("..", type: "comic", files: [("primary", "C.cbz", bytes(100, seed: 70))])
        await store.download(climbing)
        #expect(store.downloadState(climbing) == .error && store.error(climbing) == "Invalid comic ID")
        let named = item("named", type: "game", files: [("primary", "../escape.gba", bytes(100, seed: 71))])
        await store.download(named)
        #expect(store.error(named) == "Invalid catalog identity")
        let hashed = item("hashed", type: "music", files: [("primary", "T.mp3", bytes(100, seed: 72))], sha: ["T.mp3": "../../x"])
        await store.download(hashed)
        #expect(store.error(hashed) == "Invalid catalog identity")
        await #expect(throws: DownloadFailure(message: "Invalid book identity")) {
            _ = try await store.open(self.item("a/b", type: "book", files: [("primary", "B.epub", bytes(100, seed: 73))]))
        }
        // Nothing was asked of the server, and Remove cannot reach outside the folder.
        #expect(StubFileServer.state.withLock { $0.seen.isEmpty })
        store.remove(itemID: "..")
        store.remove(climbing)
        #expect(FileManager.default.fileExists(atPath: outside.path) && FileManager.default.fileExists(atPath: root.path))
        #expect(!FileManager.default.fileExists(atPath: root.deletingLastPathComponent().appendingPathComponent("escape.gba").path))
        #expect(store.folder(for: climbing).deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL)
        #expect(!NarrationPackages.validID("abc\n") && !NarrationPackages.validHash(String(repeating: "a", count: 64) + "\n"))
        #expect(NarrationPackages.validID("45f35e82758bbd520fa69fc6") && !NarrationPackages.validID("") && !NarrationPackages.validID("."))
        #expect(OfflineStore.safeName("Game (USA).bin") && !OfflineStore.safeName("..") && !OfflineStore.safeName("a/b") && !OfflineStore.safeName(""))
    }

    @Test func aComicTheReaderCannotOpenIsRefusedAndAComicRunsFourTimes() async throws {
        let rar = item("rar", type: "comic", files: [("primary", "Old.cbr", bytes(100, seed: 74))])
        let store = store()
        await store.download(rar)
        #expect(store.downloadState(rar) == .error && store.error(rar) == "Unsupported comic format")
        #expect(StubFileServer.requests("/rar/Old.cbr").isEmpty)

        let comic = item("four", type: "comic", files: [("primary", "F.cbz", bytes(100, seed: 75))])
        StubFileServer.state.withLock { $0.status["/four/F.cbz"] = 404 }
        store.enqueue([comic])
        await settle(store, comic) { $0 == .error }
        #expect(StubFileServer.requests("/four/F.cbz").count == 4 && store.error(comic) == "Server returned HTTP 404")
    }

    @Test func failuresReadAsOnAndroidForEachMedium() async throws {
        let store = store()
        store.retryDelay = { _ in .seconds(300) }
        let game = item("g-status", type: "game", files: [("primary", "G.gba", bytes(100, seed: 76))])
        StubFileServer.state.withLock { $0.status["/g-status/G.gba"] = 403 }
        store.enqueue([game])
        await settle(store, game) { $0 == .error }
        #expect(store.error(game) == "Server returned HTTP 403 instead of a resumable range")
        store.cancel([game])

        let track = item("m-hash", type: "music", files: [("primary", "M.mp3", bytes(100, seed: 77))], sha: ["M.mp3": String(repeating: "cd", count: 32)])
        await store.download(track)
        #expect(store.error(track) == "Downloaded SHA-256 did not match catalog")

        let data = bytes(300, seed: 78)
        let book = item("b-status", type: "book", files: [("primary", "B.epub", data)])
        StubFileServer.state.withLock { $0.status["/b-status/B.epub"] = 503 }
        await store.download(book)
        // Android's EPUB download does not retry an HTTP failure.
        #expect(store.error(book) == "Book download failed (HTTP 503)" && StubFileServer.requests("/b-status/B.epub").count == 1)
        await #expect(throws: DownloadFailure(message: "Book download failed (HTTP 503)")) { _ = try await store.open(book) }
        let wrong = item("b-hash", type: "book", files: [("primary", "W.epub", data)], sha: ["W.epub": String(repeating: "ef", count: 32)])
        await #expect(throws: DownloadFailure(message: "Book checksum did not match; please retry")) { _ = try await store.open(wrong) }

        typealias F = DownloadFailure
        #expect(F.transfer(.interrupted, medium: .pages, name: "c.cbz", expected: 10, received: 4) == F(message: "Expected 10 bytes but received 4", retries: true))
        #expect(F.transfer(.tooLong, medium: .pages, name: "c.cbz", expected: 10, received: 10).message == "Download exceeded expected size")
        #expect(F.transfer(.invalidRange, medium: .pages, name: "", expected: 0, received: 0).message == "Invalid Content-Range")
        #expect(F.transfer(.unexpectedRange, medium: .pages, name: "", expected: 0, received: 0).message == "Unexpected Content-Range")
        #expect(F.transfer(.unexpectedRange, medium: .game, name: "", expected: 0, received: 0) == F(message: "Server returned an invalid Content-Range", retries: true))
        #expect(F.transfer(.interrupted, medium: .game, name: "", expected: 0, received: 0).message == "Download interrupted; the completed bytes will resume automatically")
        #expect(F.transfer(.tooLong, medium: .book, name: "", expected: 0, received: 0) == F(message: "Book download is larger than its catalog size"))
        #expect(F.transfer(.interrupted, medium: .book, name: "", expected: 0, received: 0) == F(message: "Book download is incomplete"))
        #expect(F.transfer(.status(500), medium: .music, name: "", expected: 0, received: 0) == F(message: "CloudShelf returned HTTP 500"))
        #expect(F.transfer(.interrupted, medium: .music, name: "", expected: 9, received: 3).message == "Downloaded size did not match catalog")
        #expect(F.transfer(.tooLong, medium: .music, name: "", expected: 9, received: 3).message == "Download exceeded catalog size")
        #expect(F.size("a.gba", medium: .game, expected: 2, received: 1) == F(message: "Size verification failed for a.gba", retries: true))
        #expect(F.hash("a.cbz", medium: .pages) == F(message: "SHA-256 verification failed for a.cbz", retries: true))
        let request = TransferRequest(key: "k", url: URL(string: "https://files.test/x")!, size: 100, partial: temporaryDirectory())
        #expect(request.contentRangeError("bytes 40-99/100", offset: 40) == nil)
        #expect(request.contentRangeError("bytes 0-99/100", offset: 40) == .unexpectedRange)
        #expect(request.contentRangeError(nil, offset: 40) == .invalidRange && request.contentRangeError("items 1-2/3", offset: 40) == .invalidRange)
    }

    @Test func anEpubThatDoesNotOpenIsNeverKept() async throws {
        // A real archive with no package: Android's `EpubArchive` refuses it before the copy is published.
        let dir = temporaryDirectory()
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("META-INF"), withIntermediateDirectories: true)
        try Data("<container/>".utf8).write(to: dir.appendingPathComponent("META-INF/container.xml"))
        let archive = dir.appendingPathComponent("broken.epub")
        try TestZip.make(archive, in: dir, paths: ["META-INF/container.xml"])
        let broken = item("broken", type: "book", files: [("primary", "Broken.epub", try Data(contentsOf: archive))])
        let store = store()
        await #expect(throws: DownloadFailure(message: "EPUB package is missing")) { _ = try await store.open(broken) }
        #expect(!store.isLocal(broken.files[0], of: broken) && store.stored(broken) == .none)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.folder(for: broken).path).isEmpty)
        await store.download(broken)
        #expect(store.downloadState(broken) == .error && store.error(broken) == "EPUB package is missing")
    }

    @Test func openingABookWhileItDownloadsSharesOneTransfer() async throws {
        let data = try epub("shared")
        let book = item("shared", type: "book", files: [("primary", "Shared.epub", data)])
        StubFileServer.state.withLock { $0.delay = 0.3 }
        let store = store()
        store.enqueue([book])
        await settle(store, book) { $0 == .downloading }
        let url = try await store.open(book)
        #expect(try Data(contentsOf: url) == data)
        await settle(store, book) { $0 == .cached }
        #expect(store.downloadState(book) == .cached && StubFileServer.requests("/shared/Shared.epub").count == 1)
    }

    @Test func aDownloadedBooksNarrationPackageIsRefreshedInPlace() async throws {
        let book = try epub("fresh"), audio = bytes(20_000, seed: 80), first = bytes(900, seed: 81), second = bytes(950, seed: 82)
        let item = item("fresh", type: "book", files: [("primary", "Book.epub", book), ("narration", "Book.m4b", audio)])
        publishManifests("fresh", epubSha: SHA256.hex(book), audio: audio, images: [])
        let store = store()
        let notices = Mutex(0)
        store.onFinished = { _, _, _ in notices.withLock { $0 += 1 } }
        // No package yet: nothing to refresh.
        store.refreshNarrationPackage(item)
        #expect(store.downloadState(item) == .remote && store.pendingIDs().isEmpty)
        await store.download(item)
        #expect(store.downloadState(item) == .cached && store.narrationPackage(for: item)?.illustrations == nil)

        // The server gains pictures. The refresh fetches them and nothing else, and the book stays downloaded.
        publishManifests("fresh", epubSha: SHA256.hex(book), audio: audio, images: [first, second])
        store.refreshNarrationPackage(item)
        #expect(store.downloadState(item) == .cached && store.isDownloaded(item) && !store.isTransferring([item]))
        for _ in 0..<400 where store.narrationPackage(for: item)?.illustrations?.images.count != 2 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(store.narrationPackage(for: item)?.illustrations?.images.count == 2)
        for _ in 0..<100 where !store.pendingIDs().isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(store.downloadState(item) == .cached && store.pendingIDs().isEmpty && store.error(item) == nil)
        #expect(StubFileServer.requests("/fresh/Book.epub").count == 1 && StubFileServer.requests("/fresh/narration/audio").count == 1)
        #expect(notices.withLock { $0 } == 1)

        // A refresh that fails leaves the book downloaded with the package it had, and says nothing.
        publishManifests("fresh", epubSha: SHA256.hex(book), audio: audio, images: [first])
        StubFileServer.state.withLock { $0.status["/api/v1/items/fresh/narration"] = 404 }
        store.refreshNarrationPackage(item)
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.downloadState(item) == .cached && store.error(item) == nil && store.pendingIDs().isEmpty)
        #expect(store.narrationPackage(for: item)?.illustrations?.images.count == 2 && notices.withLock { $0 } == 1)
        await store.settleBackgroundWork(limit: .seconds(2))
    }

    @Test func foldersNothingAccountsForAreSwept() async throws {
        let track = item("kept", type: "music", files: [("primary", "K.mp3", bytes(500, seed: 83))])
        let store = store()
        await store.download(track)
        let fm = FileManager.default
        let orphan = store.root.appendingPathComponent("gone"), verified = store.root.appendingPathComponent("old-game")
        try fm.createDirectory(at: orphan, withIntermediateDirectories: true)
        try Data(count: 10).write(to: orphan.appendingPathComponent(".abc.part"))
        try fm.createDirectory(at: verified, withIntermediateDirectories: true)
        try Data().write(to: verified.appendingPathComponent(".verified-0123"))
        store.catalogChanged()
        #expect(!fm.fileExists(atPath: orphan.path))
        // A verified copy with no record is kept for the user to remove. The ledger and current items stay.
        #expect(fm.fileExists(atPath: verified.path) && store.isDownloaded(track))
        #expect(fm.fileExists(atPath: store.root.appendingPathComponent(".downloads.json").path))
    }
}
