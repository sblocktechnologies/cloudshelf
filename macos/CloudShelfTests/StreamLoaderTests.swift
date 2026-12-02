import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import CloudShelf

/// A server inside the process that can answer with a redirect, for the rules about where the
/// bearer token may go. It answers by host: `*.moved.test` redirects to `elsewhere.test`.
nonisolated final class RedirectStub: URLProtocol, @unchecked Sendable {
    struct Seen: Sendable {
        let url: URL
        let authorization: String?
        let ifMatch: String?
        let range: String?
    }

    static let seen = Mutex<[Seen]>([])
    static let files = Mutex<[String: Data]>([:])
    static func requests(host: String) -> [Seen] { seen.withLock { $0.filter { $0.url.host == host } } }

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RedirectStub.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix(".test") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let range = request.value(forHTTPHeaderField: "Range")
        Self.seen.withLock {
            $0.append(Seen(url: url, authorization: request.value(forHTTPHeaderField: "Authorization"),
                           ifMatch: request.value(forHTTPHeaderField: "If-Match"), range: range))
        }
        if url.host?.hasSuffix("moved.test") == true {
            let target = URL(string: "https://elsewhere.test\(url.path)")!
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!
            var next = request
            next.url = target
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
            // A session that refuses the redirect ends with the 302 itself, as a real connection does.
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        guard let body = Self.files.withLock({ $0[url.path] }) else {
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        var payload = body
        var status = 200
        var headers = ["Content-Type": url.pathExtension == "m3u8" ? "application/vnd.apple.mpegurl" : "audio/wav", "Accept-Ranges": "bytes"]
        if let range, range.hasPrefix("bytes=") {
            let parts = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            let start = min(Int(parts[0]) ?? 0, body.count)
            let end = min(parts.count > 1 ? Int(parts[1]) ?? body.count - 1 : body.count - 1, body.count - 1)
            payload = start <= end ? body.subdata(in: start..<(end + 1)) : Data()
            status = 206
            headers["Content-Range"] = "bytes \(start)-\(end)/\(body.count)"
        }
        headers["Content-Length"] = "\(payload.count)"
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Half a second of silence as a WAV file.
nonisolated private func wav() -> Data {
    let samples = 4_000, rate: UInt32 = 8_000
    var data = Data()
    func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    data.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + samples * 2)); data.append(contentsOf: Array("WAVEfmt ".utf8))
    put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(rate); put(rate * 2); put(UInt16(2)); put(UInt16(16))
    data.append(contentsOf: Array("data".utf8)); put(UInt32(samples * 2))
    data.append(Data(count: samples * 2))
    return data
}

@Suite(.serialized)
struct RedirectRuleTests {
    @Test func theAPISessionFollowsNoRedirect() async {
        let client = APIClient(config: ServerConfig(baseURL: URL(string: "https://api.moved.test")!, token: "secret"),
                               session: APIClient.session(RedirectStub.configuration))
        do {
            _ = try await client.data(client.url("/api/v1/items/redirected/pages/1"))
            Issue.record("a redirect must not be followed")
        } catch {
            #expect((error as? APIError)?.statusCode == 302)
        }
        #expect(RedirectStub.requests(host: "api.moved.test").first?.authorization == "Bearer secret")
        #expect(RedirectStub.seen.withLock { $0.filter { $0.url.path == "/api/v1/items/redirected/pages/1" && $0.url.host == "elsewhere.test" } }.isEmpty)
    }

    @Test func streamAddressesAndHeadersFollowAndroidsRule() {
        let config = ServerConfig(baseURL: URL(string: "https://shelf.test:8443")!, token: "secret")
        let own = URL(string: "https://shelf.test:8443/api/v1/items/a/file?x=1")!
        let wrapped = StreamLoader.wrap(own)
        #expect(wrapped?.absoluteString == "cloudshelf-https://shelf.test:8443/api/v1/items/a/file?x=1")
        #expect(wrapped.flatMap(StreamLoader.unwrap) == own)
        #expect(StreamLoader.wrap(URL(fileURLWithPath: "/tmp/a.mp3")) == nil && StreamLoader.unwrap(own) == nil)
        #expect(StreamLoader.unwrap(URL(string: "cloudshelf-ftp://shelf.test/a")!) == nil)
        let pin = ["If-Match": "\"sha256-ab\"", "authorization": "Bearer stolen"]
        #expect(StreamLoader.requestHeaders(for: own, config: config, extra: pin) == ["If-Match": "\"sha256-ab\"", "Authorization": "Bearer secret"])
        // Another host, port or scheme gets the asset's own headers and never the token.
        for other in ["https://cdn.test/a", "https://shelf.test/a", "http://shelf.test:8443/a"] {
            #expect(StreamLoader.requestHeaders(for: URL(string: other)!, config: config, extra: pin) == ["If-Match": "\"sha256-ab\""])
        }
        #expect(StreamLoader.requestHeaders(for: own, config: ServerConfig(baseURL: config.baseURL, token: " "), extra: [:]).isEmpty)
        #expect(StreamLoader.isPlaylist(URL(string: "https://shelf.test/v/master.M3U8")!) && !StreamLoader.isPlaylist(own))
        let playlist = "#EXTM3U\n#EXT-X-MAP:URI=\"https://shelf.test/v/init.mp4\"\nseg-1.m4s\nhttps://cdn.test/seg-2.m4s\n#EXT-X-MEDIA:TYPE=AUDIO,URI=\"audio/a.m3u8\""
        #expect(StreamLoader.rewrite(playlist: playlist)
            == "#EXTM3U\n#EXT-X-MAP:URI=\"cloudshelf-https://shelf.test/v/init.mp4\"\nseg-1.m4s\ncloudshelf-https://cdn.test/seg-2.m4s\n#EXT-X-MEDIA:TYPE=AUDIO,URI=\"audio/a.m3u8\"")
        let failed = NSError(domain: AVFoundationErrorDomain, code: -11800, userInfo: [NSUnderlyingErrorKey: StreamLoader.statusError(412)])
        #expect(StreamLoader.httpStatus(of: failed) == 412 && StreamLoader.httpStatus(of: URLError(.timedOut)) == nil && StreamLoader.httpStatus(of: nil) == nil)
    }

    @Test func aStreamLoadsThroughTheLoaderWithTheTokenOnEveryRequest() async throws {
        RedirectStub.files.withLock { $0["/music/song.wav"] = wav() }
        let client = APIClient(config: ServerConfig(baseURL: URL(string: "https://stream.test")!, token: "secret"), session: URLSession(configuration: RedirectStub.configuration))
        let session = StreamSession(configuration: RedirectStub.configuration)
        let asset = StreamLoader.asset(url: URL(string: "https://stream.test/music/song.wav")!, client: client, headers: ["If-Match": "\"sha256-ab\""], session: session)
        #expect(asset.url.scheme == "cloudshelf-https")
        let duration = try await asset.load(.duration)
        #expect(abs(duration.seconds - 0.5) < 0.05)
        let seen = RedirectStub.requests(host: "stream.test")
        #expect(!seen.isEmpty && seen.allSatisfy { $0.authorization == "Bearer secret" && $0.ifMatch == "\"sha256-ab\"" && $0.range?.hasPrefix("bytes=") == true })

        // The same file from another host: no token goes there.
        let foreign = StreamLoader.asset(url: URL(string: "https://cdn.test/music/song.wav")!, client: client, session: session)
        _ = try await foreign.load(.duration)
        let other = RedirectStub.requests(host: "cdn.test")
        #expect(!other.isEmpty && other.allSatisfy { $0.authorization == nil })
        // A local file needs no loader.
        #expect(StreamLoader.asset(url: URL(fileURLWithPath: "/tmp/a.mp3"), client: client).url.isFileURL)
    }

    @Test func aRedirectedStreamFailsAndTheTokenStaysHome() async throws {
        let client = APIClient(config: ServerConfig(baseURL: URL(string: "https://media.moved.test")!, token: "secret"), session: URLSession(configuration: RedirectStub.configuration))
        let asset = StreamLoader.asset(url: URL(string: "https://media.moved.test/music/moved.wav")!, client: client, session: StreamSession(configuration: RedirectStub.configuration))
        do {
            _ = try await asset.load(.duration)
            Issue.record("a redirected stream must not load")
        } catch {
            #expect(StreamLoader.httpStatus(of: error) == 302)
        }
        #expect(RedirectStub.requests(host: "media.moved.test").first?.authorization == "Bearer secret")
        #expect(RedirectStub.seen.withLock { $0.filter { $0.url.path == "/music/moved.wav" && $0.url.host == "elsewhere.test" } }.isEmpty)
    }

    #if os(iOS)
    @Test func aPDFsTextEditionIsKeptOutsideCaches() {
        let url = PDFTextEdition.cacheURL(sha: "AB")
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].standardizedFileURL.path
        #expect(!url.standardizedFileURL.path.hasPrefix(caches) && url.lastPathComponent == "ab.epub")
        #expect(url.deletingLastPathComponent().standardizedFileURL == ServerConfig.directory.appendingPathComponent("pdf-text").standardizedFileURL)
        #expect((try? url.deletingLastPathComponent().resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) == true)
    }
    #endif
}
