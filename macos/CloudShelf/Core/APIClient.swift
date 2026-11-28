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

    static func load() -> ServerConfig? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(ServerConfig.self, from: data)
    }

    func save() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: Self.directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: Self.directory.path)
        let data = try JSONEncoder().encode(self)
        try data.write(to: Self.fileURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.fileURL.path)
    }
}

nonisolated enum APIError: LocalizedError {
    case status(Int, String)
    case notConfigured

    var errorDescription: String? {
        switch self {
        case .status(let code, let body):
            body.isEmpty ? "The server answered \(code)." : "The server answered \(code): \(body.prefix(200))"
        case .notConfigured: "Add the server address and token in Settings."
        }
    }

    var statusCode: Int? {
        if case .status(let code, _) = self { return code }
        return nil
    }
}

/// Thin client for the CloudShelf v1 API. Every request carries the bearer token.
nonisolated final class APIClient: Sendable {
    let config: ServerConfig
    let session: URLSession

    /// For tests against a throwaway local server with its own certificate.
    init(config: ServerConfig, session: URLSession) {
        self.config = config
        self.session = session
    }

    init(config: ServerConfig) {
        self.config = config
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = Self.sharedCache
        configuration.requestCachePolicy = .useProtocolCachePolicy
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.timeoutIntervalForRequest = 60
        session = URLSession(configuration: configuration)
    }

    /// Artwork URLs are versioned and immutable, so a large disk cache makes the shelf instant.
    static let sharedCache: URLCache = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CloudShelf/http", isDirectory: true)
        return URLCache(memoryCapacity: 64 << 20, diskCapacity: 2 << 30, directory: dir)
    }()

    var authHeaders: [String: String] {
        config.token.isEmpty ? [:] : ["Authorization": "Bearer \(config.token)"]
    }

    func url(_ path: String) -> URL {
        URL(string: path, relativeTo: config.baseURL)!.absoluteURL
    }

    func request(_ url: URL, method: String = "GET") -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        for (key, value) in authHeaders { request.setValue(value, forHTTPHeaderField: key) }
        return request
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) || http.statusCode == 304 else {
            throw APIError.status(http.statusCode, String(decoding: data, as: UTF8.self))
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
        let data = try await data(url)
        return try JSONDecoder().decode(Envelope<T>.self, from: data).data
    }

    @discardableResult
    func send(_ method: String, _ path: String, json: (any Encodable)? = nil,
              headers: [String: String] = [:]) async throws -> Data {
        var req = request(url(path), method: method)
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
        try await get("/api/v1/libraries/\(libraryID)/items")
    }

    func comicPages(_ itemID: String) async throws -> ComicPages {
        try await get("/api/v1/items/\(itemID)/pages")
    }
}
