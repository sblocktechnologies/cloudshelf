import CryptoKit
import Foundation
import Observation

nonisolated struct SyncLocator: Codable, Hashable, Sendable {
    var page: Int
    var fraction: Double
    var mode: String?
    var direction: String?
    var position: Double = 0
    var duration: Double = 0
    var completed: Bool = false
    var audioPositionMs: Int64?
    /// A book's place as text: the characters of the chapter before the first one on the page,
    /// whitespace not counted. Pages differ between screens; this does not.
    var offset: Int?
    /// When the place was read, in milliseconds since 1970 by this device's clock. Between
    /// competing places the one read last wins, not the one that reached the server last.
    var readAt: Int64?
}

/// One immutable sync record. Progress records carry a locator; game save records carry
/// compatibility and files. Unset fields are omitted, because the server rejects unknown ones.
nonisolated struct SyncRecord: Codable, Hashable, Sendable {
    var version = 1
    var operation: String
    var itemId: String
    var content: String
    var kind: String
    var slot: String
    var device: String
    var baseRevision: Int64
    var resolves: [Int64]?
    var locator: SyncLocator?
    var compatibility: SaveCompatibility?
    var files: [SyncFileRef]?
}

nonisolated struct SyncFileRef: Codable, Hashable, Sendable {
    var role: String
    var mapping: String
    var sha256: String
    var size: Int64
    var stateSha256: String?
}

nonisolated struct SyncAck: Codable, Sendable {
    let revision: Int64
    let heads: [Int64]
    var created: String?
}

/// A stored record whose manifest matched its SHA-256, parsed from that verified manifest only.
nonisolated struct VerifiedSyncRecord: Sendable {
    let revision: Int64
    let heads: [Int64]
    let created: String?
    let record: SyncRecord
}

nonisolated enum SyncFeed {
    nonisolated private struct Row: Decodable {
        let revision: Int64
        let heads: [Int64]
        let created: String?
        let manifest: String
        let manifestSha256: String
    }

    /// Reads every record after the cursor, 100 at a time. Rows whose manifest fails its
    /// hash are dropped, and the cursor only moves past rows the caller has seen.
    static func records(after cursor: Int64, client: APIClient) async throws -> [VerifiedSyncRecord] {
        var cursor = cursor
        var result: [VerifiedSyncRecord] = []
        while true {
            let data = try await client.data(client.url("/api/v1/sync/records?after=\(cursor)"))
            let rows = try JSONDecoder().decode([Row].self, from: data)
            for row in rows {
                let bytes = Data(row.manifest.utf8)
                guard SHA256.hex(bytes) == row.manifestSha256,
                      let record = try? JSONDecoder().decode(SyncRecord.self, from: bytes) else { continue }
                result.append(VerifiedSyncRecord(revision: row.revision, heads: row.heads, created: row.created, record: record))
            }
            if let last = rows.last { cursor = last.revision }
            if rows.count < 100 { return result }
        }
    }
}

extension SHA256 {
    nonisolated static func hex(_ data: Data) -> String {
        hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Cross-device reading progress, using the same immutable sync records as Android.
/// Each stream is (item, kind, content SHA-256, "progress"). The place read last wins on open.
@Observable
final class ProgressSync {
    weak var app: AppModel?

    nonisolated struct Head: Codable, Sendable {
        var revision: Int64
        var heads: [Int64]
        var locator: SyncLocator
    }

    nonisolated private struct Saved: Codable {
        var cursor: Int64
        var streams: [String: Head]
    }

    private var cursor: Int64 = 0
    private var streams: [String: Head] = [:]
    private var pulling = false

    /// This Mac's sync device ID, shared by progress and game save records.
    static let deviceID: String = {
        if let id = UserDefaults.standard.string(forKey: "sync.device") { return id }
        let id = "mac-" + UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: "sync.device")
        return id
    }()

    let device = ProgressSync.deviceID

    private static var fileURL: URL { ServerConfig.directory.appendingPathComponent("progress.json") }

    init() {
        if let data = try? Data(contentsOf: Self.fileURL), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            cursor = saved.cursor
            streams = saved.streams
        }
    }

    static func key(itemID: String, kind: String, content: String) -> String {
        "\(itemID)|\(kind)|\(content.lowercased())"
    }

    func locator(itemID: String, kind: String, content: String) -> SyncLocator? {
        streams[Self.key(itemID: itemID, kind: kind, content: content)]?.locator
    }

    /// Reads new records since the cursor. Each manifest is checked against its SHA-256 before use.
    func pull() async {
        guard let client = app?.client, !pulling else { return }
        pulling = true
        defer { pulling = false }
        do {
            let rows = try await SyncFeed.records(after: cursor, client: client)
            for row in rows { apply(row) }
            if let last = rows.last { cursor = last.revision }
            persist()
        } catch {
            // Progress stays local until the next pull.
        }
    }

    func apply(_ row: VerifiedSyncRecord) {
        let record = row.record
        guard record.slot == "progress", let locator = record.locator else { return }
        let key = Self.key(itemID: record.itemId, kind: record.kind, content: record.content)
        // Between two current heads the place read last stays, as on Android. A device that read
        // offline and synced days later would otherwise beat a newer place by arriving last.
        if let current = streams[key], current.revision != row.revision, row.heads.contains(row.revision),
           row.heads.contains(current.revision), (current.locator.readAt ?? 0) > (locator.readAt ?? 0) {
            streams[key]?.heads = row.heads
            return
        }
        // Rows arrive in revision order, so a head that is still current replaces older ones.
        if row.heads.contains(row.revision) || (streams[key]?.revision ?? 0) < row.revision {
            streams[key] = Head(revision: row.revision, heads: row.heads, locator: locator)
        }
    }

    func save(itemID: String, kind: String, content: String, locator: SyncLocator) async {
        var locator = locator
        locator.readAt = Int64(Date().timeIntervalSince1970 * 1000)
        let key = Self.key(itemID: itemID, kind: kind, content: content)
        let previous = streams[key]
        streams[key] = Head(revision: previous?.revision ?? 0, heads: previous?.heads ?? [], locator: locator)
        persist()
        await post(key: key, itemID: itemID, kind: kind, content: content, locator: locator, retry: true)
    }

    private func post(key: String, itemID: String, kind: String, content: String, locator: SyncLocator, retry: Bool) async {
        guard let client = app?.client else { return }
        let base = streams[key]?.heads.max() ?? streams[key]?.revision ?? 0
        let record = SyncRecord(operation: UUID().uuidString.lowercased(), itemId: itemID, content: content.lowercased(),
                                kind: kind, slot: "progress", device: device, baseRevision: base, locator: locator)
        do {
            let data = try await client.send("POST", "/api/v1/sync/records", json: record)
            let ack = try JSONDecoder().decode(SyncAck.self, from: data)
            streams[key] = Head(revision: ack.revision, heads: ack.heads, locator: locator)
            persist()
        } catch let error as APIError where error.statusCode == 409 && retry {
            await pull()
            await post(key: key, itemID: itemID, kind: kind, content: content, locator: locator, retry: false)
        } catch {}
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(Saved(cursor: cursor, streams: streams)) else { return }
        try? FileManager.default.createDirectory(at: ServerConfig.directory, withIntermediateDirectories: true)
        try? data.write(to: Self.fileURL, options: .atomic)
    }
}
