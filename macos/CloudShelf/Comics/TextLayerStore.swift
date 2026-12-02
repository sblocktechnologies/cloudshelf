import Foundation

/// Disk cache for manga text layers, keyed by the comic's SHA-256 and refreshed with If-None-Match.
/// Loading never blocks page rendering: the reader shows pages first and adds the layer when ready.
nonisolated enum TextLayerStore {
    enum Refresh: Sendable {
        case unchanged
        case updated(TextLayer)
        case removed
    }

    static var directory: URL { ServerConfig.directory.appendingPathComponent("text-layers", isDirectory: true) }

    private static func files(_ sha: String, in directory: URL) -> (json: URL, etag: URL) {
        let name = sha.lowercased().filter(\.isHexDigit)
        return (directory.appendingPathComponent("\(name).json"), directory.appendingPathComponent("\(name).etag"))
    }

    /// The cached layer, if one is stored and still belongs to this document revision.
    static func cached(sha: String, in directory: URL = directory) -> TextLayer? {
        guard let data = try? Data(contentsOf: files(sha, in: directory).json) else { return nil }
        return try? decode(data, sha: sha)
    }

    static func decode(_ data: Data, sha: String) throws -> TextLayer {
        // The route wraps the layer in the usual envelope; a bare layer file is accepted too, as on Android.
        let layer = try (try? JSONDecoder().decode(Envelope<TextLayer>.self, from: data).data)
            ?? (try JSONDecoder().decode(TextLayer.self, from: data))
        guard layer.version == TextLayer.version, layer.documentSha256.lowercased() == sha.lowercased() else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Text layer is for another revision"))
        }
        return layer
    }

    static func refresh(itemID: String, sha: String, client: APIClient, in directory: URL = directory) async -> Refresh {
        let paths = files(sha, in: directory)
        var request = client.jsonRequest(client.url("/api/v1/items/\(APIClient.encodeSegment(itemID))/text-layer"))
        let hasCache = FileManager.default.fileExists(atPath: paths.json.path)
        if hasCache, let etag = try? String(contentsOf: paths.etag, encoding: .utf8) {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        do {
            let (data, response) = try await client.data(for: request)
            if response.statusCode == 304 { return .unchanged }
            let layer = try decode(data, sha: sha)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: paths.json, options: .atomic)
            if let etag = response.value(forHTTPHeaderField: "ETag") {
                try? etag.write(to: paths.etag, atomically: true, encoding: .utf8)
            }
            return .updated(layer)
        } catch let error as APIError where error.statusCode == 404 {
            try? FileManager.default.removeItem(at: paths.json)
            try? FileManager.default.removeItem(at: paths.etag)
            return hasCache ? .removed : .unchanged
        } catch {
            // Offline or a transient failure keeps whatever is cached.
            return .unchanged
        }
    }
}
