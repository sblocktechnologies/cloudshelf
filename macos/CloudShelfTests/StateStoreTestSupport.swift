import Foundation
@testable import CloudShelf

/// A stubbed CloudShelf server for the state store tests. Each instance answers on its own host name,
/// so tests can run in parallel. Nothing leaves the process.
nonisolated final class StateStubServer: @unchecked Sendable {
    struct Request: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data

        /// "PUT /api/v1/...".
        var line: String { "\(method) \(path)" }
        var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
        func header(_ name: String) -> String? {
            headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
    }

    struct Response: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()

        /// `{"data": <json>}`.
        static func data(_ json: String, status: Int = 200, headers: [String: String] = [:]) -> Response {
            Response(status: status, headers: headers, body: Data("{\"data\":\(json)}".utf8))
        }

        static func status(_ status: Int, error: String? = nil) -> Response {
            Response(status: status, body: error.map { Data("{\"data\":{\"error\":\"\($0)\"}}".utf8) } ?? Data())
        }
    }

    typealias Handler = @Sendable (Request) async throws -> Response

    /// What an unreachable server looks like to the client.
    static let offline = URLError(.notConnectedToInternet)

    let host = UUID().uuidString.lowercased() + ".stub"
    private let lock = NSLock()
    private var handler: Handler
    private var seen: [Request] = []

    init(_ handler: @escaping Handler = { _ in throw StateStubServer.offline }) {
        self.handler = handler
        StateStubProtocol.register(self)
    }

    deinit { StateStubProtocol.unregister(host) }

    var requests: [Request] { lock.withLock { seen } }
    var lines: [String] { requests.map(\.line) }

    func respond(_ handler: @escaping Handler) { lock.withLock { self.handler = handler } }
    func goOffline() { respond { _ in throw StateStubServer.offline } }

    var client: APIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StateStubProtocol.self]
        return APIClient(config: ServerConfig(baseURL: URL(string: "http://\(host)")!, token: "test-token"),
                         session: URLSession(configuration: configuration))
    }

    fileprivate func handle(_ request: Request) async throws -> Response {
        let handler = lock.withLock {
            seen.append(request)
            return self.handler
        }
        return try await handler(request)
    }
}

nonisolated final class StateStubProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var servers: [String: () -> StateStubServer?] = [:]

    static func register(_ server: StateStubServer) {
        lock.withLock { servers[server.host] = { [weak server] in server } }
    }

    static func unregister(_ host: String) {
        lock.withLock { servers[host] = nil }
    }

    private static func server(for request: URLRequest) -> StateStubServer? {
        guard let host = request.url?.host else { return nil }
        return lock.withLock { servers[host]?() }
    }

    override class func canInit(with request: URLRequest) -> Bool { server(for: request) != nil }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let server = Self.server(for: request), let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let stubbed = StateStubServer.Request(method: request.httpMethod ?? "GET", path: url.path(percentEncoded: true),
                                              headers: request.allHTTPHeaderFields ?? [:], body: Self.body(of: request))
        // The loading system keeps this protocol alive and allows client calls from any thread.
        nonisolated(unsafe) let this = self
        Task.detached {
            do {
                let response = try await server.handle(stubbed)
                let http = HTTPURLResponse(url: url, statusCode: response.status, httpVersion: "HTTP/1.1", headerFields: response.headers)!
                this.client?.urlProtocol(this, didReceive: http, cacheStoragePolicy: .notAllowed)
                this.client?.urlProtocol(this, didLoad: response.body)
                this.client?.urlProtocolDidFinishLoading(this)
            } catch {
                this.client?.urlProtocol(this, didFailWithError: error)
            }
        }
    }

    /// URLSession hands a protocol the body as a stream.
    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

/// Holds a stubbed request open until the test lets it go.
nonisolated struct StubGate: Sendable {
    private let held = AsyncStream<Void>.makeStream()
    private let opened = AsyncStream<Void>.makeStream()

    /// Call inside a handler: reports that the request arrived, then waits for `open()`.
    func hold() async {
        held.continuation.yield()
        for await _ in opened.stream { break }
    }

    /// Returns once a request is waiting in `hold()`.
    func waitUntilHeld() async {
        for await _ in held.stream { break }
    }

    func open() { opened.continuation.yield() }
}

/// A fresh folder under the system temp folder, removed by the caller or left to the system.
nonisolated func stateStoreTempFolder() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("cloudshelf-state-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
