import Foundation

/// Server address and bearer token. Stored in an owner-only file, never in UserDefaults.
nonisolated struct ServerConfig: Codable, Equatable, Sendable {
    var baseURL: URL
    var token: String

    static let defaultURL = URL(string: "http://127.0.0.1:8765")!

    /// The app's data folder. `CLOUDSHELF_DATA_DIR` in the environment replaces it, so a trial run
    /// against another server keeps its settings, caches and downloads apart from the normal ones.
    static var directory: URL {
        if let override = ProcessInfo.processInfo.environment["CLOUDSHELF_DATA_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CloudShelf", isDirectory: true)
    }

    static var fileURL: URL { directory.appendingPathComponent("server.json") }

    /// True when `CLOUDSHELF_DATA_DIR` moved the data folder. Such a run keeps its token in its own
    /// `server.json`, so trial runs and tests never touch the Keychain.
    static var usesDataDirectoryOverride: Bool {
        !(ProcessInfo.processInfo.environment["CLOUDSHELF_DATA_DIR"] ?? "").isEmpty
    }

    static func load() -> ServerConfig? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        #if os(macOS)
        return try? JSONDecoder().decode(ServerConfig.self, from: data)
        #else
        // On iOS the token is in the Keychain and the file holds the address only.
        guard var config = try? JSONDecoder().decode(ServerConfig.self, from: data) else { return nil }
        if !usesDataDirectoryOverride, config.token.isEmpty { config.token = ServerTokenKeychain.read() ?? "" }
        return config
        #endif
    }

    func save() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: Self.directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: Self.directory.path)
        #if os(macOS)
        let data = try JSONEncoder().encode(self)
        #else
        var stored = self
        if !Self.usesDataDirectoryOverride {
            try ServerTokenKeychain.write(token)
            stored.token = ""
        }
        let data = try JSONEncoder().encode(stored)
        #endif
        try data.write(to: Self.fileURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.fileURL.path)
    }
}

nonisolated enum APIError: LocalizedError {
    case status(Int, String)
    case notConfigured

    var errorDescription: String? {
        switch self {
        case .status(let code, let body): Self.message(status: code, body: body)
        case .notConfigured: "Add the server address and token in Settings."
        }
    }

    /// The server's own words when the body carries `data.error`, else Android's plain line.
    static func message(status: Int, body: String) -> String {
        let root = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]
        let error = (root?["data"] as? [String: Any])?["error"] as? String
        return error.nonBlank ?? "CloudShelf returned HTTP \(status)"
    }

    var statusCode: Int? {
        if case .status(let code, _) = self { return code }
        return nil
    }

    /// The line a failed refresh shows. A server that cannot be reached reads the same on every
    /// platform, in Android's words, and not as the system's text for the network error.
    static func refreshText(_ error: any Error) -> String {
        error is URLError ? "Could not reach CloudShelf" : error.localizedDescription
    }
}

/// A redirect could carry the bearer token to another address, so none is followed.
nonisolated final class RedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Thin client for the CloudShelf v1 API. Every request carries the bearer token.
nonisolated final class APIClient: Sendable {
    let config: ServerConfig
    let session: URLSession
    /// True when this client made its session and must end it.
    private let ownsSession: Bool

    /// For tests against a throwaway local server with its own certificate.
    init(config: ServerConfig, session: URLSession) {
        self.config = config
        self.session = session
        ownsSession = false
    }

    init(config: ServerConfig) {
        self.config = config
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = Self.sharedCache
        configuration.requestCachePolicy = .useProtocolCachePolicy
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.timeoutIntervalForRequest = 60
        session = Self.session(configuration)
        ownsSession = true
    }

    deinit {
        // A session with a delegate lives until it is ended. Calls still running finish first.
        if ownsSession { session.finishTasksAndInvalidate() }
    }

    /// A session that follows no redirect, as Android's reader, sync and stream clients do. A call
    /// answered with a redirect ends with that answer, so it fails with its 3xx status.
    static func session(_ configuration: URLSessionConfiguration) -> URLSession {
        URLSession(configuration: configuration, delegate: RedirectRefusal(), delegateQueue: nil)
    }

    /// Artwork URLs are versioned and immutable, so a large disk cache makes the shelf instant.
    static let sharedCache: URLCache = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CloudShelf/http", isDirectory: true)
        return URLCache(memoryCapacity: 64 << 20, diskCapacity: 2 << 30, directory: dir)
    }()

    /// What JSON API calls wait for the server before giving up, as on Android. File downloads
    /// and streams keep the session's longer limit.
    static let jsonTimeout: TimeInterval = 30

    var authHeaders: [String: String] {
        Optional(config.token).nonBlank == nil ? [:] : ["Authorization": "Bearer \(config.token)"]
    }

    /// Android's `encodeSegment`: an ID made safe for one step of a path. Letters, digits and
    /// `.-*_` stay, and everything else is percent-encoded, a space as `%20`.
    static func encodeSegment(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-*_")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// Android's join: the saved address without its trailing slashes, then the path. An address
    /// with a path of its own keeps it, as the setup screen's check does.
    func url(_ path: String) -> URL {
        var base = config.baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        return URL(string: base + path) ?? URL(string: path, relativeTo: config.baseURL)!.absoluteURL
    }

    /// Android's `artworkAuthorizationHeader` rule: the token goes only to the server's own origin.
    /// Same scheme (http or https), same host whatever the case, and the same port, where a URL
    /// without one has its scheme's (443 or 80).
    static func sameOrigin(_ url: URL, _ server: URL) -> Bool {
        func origin(_ url: URL) -> (String, String, Int)? {
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = url.host?.lowercased() else { return nil }
            return (scheme, host, url.port ?? (scheme == "https" ? 443 : 80))
        }
        guard let a = origin(url.absoluteURL), let b = origin(server.absoluteURL) else { return false }
        return a == b
    }

    /// The bearer header for a URL, or none when it is another host's.
    func authHeaders(for url: URL) -> [String: String] {
        Self.sameOrigin(url, config.baseURL) ? authHeaders : [:]
    }

    func request(_ url: URL, method: String = "GET") -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        for (key, value) in authHeaders(for: url) { request.setValue(value, forHTTPHeaderField: key) }
        return request
    }

    /// A request for a JSON API route: the bearer token, `Accept: application/json` and the JSON timeout.
    func jsonRequest(_ url: URL, method: String = "GET") -> URLRequest {
        var request = request(url, method: method)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = Self.jsonTimeout
        return request
    }

    /// Android reads `data.error` from the answer to a call that changes something, and from every
    /// notebook call. Any other failed GET reads "CloudShelf returned HTTP N".
    static func readsErrorText(_ request: URLRequest) -> Bool {
        (request.httpMethod ?? "GET").uppercased() != "GET" || request.url?.path.hasPrefix("/api/v1/notebooks/") == true
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) || http.statusCode == 304 else {
            throw APIError.status(http.statusCode, Self.readsErrorText(request) ? String(decoding: data, as: UTF8.self) : "")
        }
        return (data, http)
    }

    func data(_ url: URL) async throws -> Data {
        try await data(for: request(url)).0
    }

    func get<T: Decodable>(_ path: String, as type: T.Type = T.self) async throws -> T {
        try await get(url(path), as: type)
    }

    func get<T: Decodable>(_ url: URL, as type: T.Type = T.self) async throws -> T {
        let data = try await data(for: jsonRequest(url)).0
        return try JSONDecoder().decode(Envelope<T>.self, from: data).data
    }

    @discardableResult
    func send(_ method: String, _ path: String, json: (any Encodable)? = nil,
              headers: [String: String] = [:]) async throws -> Data {
        var req = jsonRequest(url(path), method: method)
        if let json {
            req.httpBody = try JSONEncoder().encode(json)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (key, value) in headers { req.setValue(value, forHTTPHeaderField: key) }
        return try await data(for: req).0
    }

    // MARK: Catalog

    func libraries() async throws -> [Library] {
        try await get("/api/v1/libraries")
    }

    func catalog(_ libraryID: String) async throws -> LibraryCatalog {
        try await get("/api/v1/libraries/\(Self.encodeSegment(libraryID))/items")
    }

    func comicPages(_ itemID: String) async throws -> ComicPages {
        try await get("/api/v1/items/\(Self.encodeSegment(itemID))/pages")
    }
}
