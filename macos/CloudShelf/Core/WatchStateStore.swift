import Foundation
import Observation

/// One item's watch state as kept on disk: the server's row plus a dirty flag for a local checkpoint
/// the server has not accepted yet.
nonisolated struct WatchStateRow: Codable, Hashable, Sendable {
    var itemId: String
    var fileSha256: String
    var positionSeconds: Double
    var durationSeconds: Double
    var completed: Bool
    /// The server revision this row is based on. 0 when unknown.
    var revision: Int
    /// ISO-8601 text. Local rows use the time of the checkpoint.
    var updatedAt: String
    var dirty: Bool

    init(itemId: String, fileSha256: String, positionSeconds: Double, durationSeconds: Double, completed: Bool,
         revision: Int, updatedAt: String, dirty: Bool) {
        self.itemId = itemId
        self.fileSha256 = fileSha256
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
        self.completed = completed
        self.revision = revision
        self.updatedAt = updatedAt
        self.dirty = dirty
    }

    /// Server rows have no `dirty` field: they decode as clean.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        itemId = try c.decode(String.self, forKey: .itemId)
        fileSha256 = try c.decode(String.self, forKey: .fileSha256)
        positionSeconds = try c.decode(Double.self, forKey: .positionSeconds)
        durationSeconds = try c.decode(Double.self, forKey: .durationSeconds)
        completed = try c.decode(Bool.self, forKey: .completed)
        revision = try c.decode(Int.self, forKey: .revision)
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
        dirty = try c.decodeIfPresent(Bool.self, forKey: .dirty) ?? false
    }

    /// The same row in the shape the video views read.
    var progress: VideoProgress {
        VideoProgress(itemId: itemId, fileSha256: fileSha256, positionSeconds: positionSeconds,
                      durationSeconds: durationSeconds, completed: completed, revision: revision)
    }
}

/// The JSON body of `PUT /api/v1/video/progress/{itemID}`. `revision` is sent only when it is positive.
nonisolated struct WatchProgressBody: Encodable, Equatable, Sendable {
    let fileSha256: String
    let positionSeconds: Double
    let durationSeconds: Double
    let completed: Bool
    let revision: Int?

    init(_ row: WatchStateRow) {
        fileSha256 = row.fileSha256
        positionSeconds = row.positionSeconds
        durationSeconds = row.durationSeconds
        completed = row.completed
        revision = row.revision > 0 ? row.revision : nil
    }
}

/// Video watch state, offline first, as on Android. A checkpoint is written to a JSON file with
/// `dirty` set, then sent. A network or HTTP failure (409 included) leaves the local row dirty and
/// unchanged: the server's competing row never replaces it. Dirty rows are sent again on `refresh()`.
///
/// This store does not write the `video` progress-sync stream. `onLocal` is called for every local
/// checkpoint, which is where that stream hooks in.
@Observable
final class WatchStateStore {
    /// The API client, or nil when no server is set.
    var client: () -> APIClient?
    /// Whether an item is still in the catalog. A row is written only for an item that exists.
    var itemExists: (String) -> Bool
    /// Called with every local checkpoint, before it is sent.
    var onLocal: ((WatchStateRow) -> Void)?
    let fileURL: URL
    private(set) var rows: [String: WatchStateRow] = [:] {
        didSet { progress = rows.mapValues(\.progress) }
    }
    /// Rows by item ID in the shape `WatchStore.progress` has, so the video views can read either.
    private(set) var progress: [String: VideoProgress] = [:]
    private let now: () -> Date

    init(fileURL: URL = ServerConfig.directory.appendingPathComponent("watch-state.json"),
         client: @escaping () -> APIClient? = { nil },
         itemExists: @escaping (String) -> Bool = { _ in true },
         now: @escaping () -> Date = Date.init) {
        self.fileURL = fileURL
        self.client = client
        self.itemExists = itemExists
        self.now = now
        if let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode([WatchStateRow].self, from: data) {
            rows = Dictionary(saved.map { ($0.itemId, $0) }, uniquingKeysWith: { a, _ in a })
            progress = rows.mapValues(\.progress)
        }
    }

    // MARK: What the UI reads

    func state(_ itemID: String) -> WatchStateRow? { rows[itemID] }

    /// Most recently updated first, then by item ID.
    var ordered: [WatchStateRow] {
        rows.values.sorted { $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.itemId < $1.itemId }
    }

    /// Rows the server has not accepted, oldest first.
    var pending: [WatchStateRow] { Self.pending(rows) }

    // MARK: Pure rules

    /// The local row for a checkpoint, or nil when the values are not usable (non-finite, negative
    /// position, duration not above 0). Position is capped at the duration and a completed save stores
    /// the duration. The revision is kept while the file SHA is unchanged (case ignored), else it is 0.
    nonisolated static func makeLocal(existing: WatchStateRow?, itemID: String, sha256: String, position: Double,
                                      duration: Double, completed: Bool, now: Date) -> WatchStateRow? {
        guard position.isFinite, duration.isFinite, position >= 0, duration > 0 else { return nil }
        let sameFile = existing.map { $0.fileSha256.caseInsensitiveCompare(sha256) == .orderedSame } ?? false
        return WatchStateRow(itemId: itemID, fileSha256: sha256, positionSeconds: completed ? duration : min(position, duration),
                             durationSeconds: duration, completed: completed, revision: sameFile ? existing?.revision ?? 0 : 0,
                             updatedAt: ISO8601DateFormatter.fractional.string(from: now), dirty: true)
    }

    /// Dirty rows, oldest first, then by item ID: the order they are sent in.
    nonisolated static func pending(_ rows: [String: WatchStateRow]) -> [WatchStateRow] {
        rows.values.filter(\.dirty).sorted { ($0.updatedAt, $0.itemId) < ($1.updatedAt, $1.itemId) }
    }

    /// The reconcile rule: drop every clean row, take the server rows for items that still exist, then
    /// put the dirty local rows back over them. Dirty rows always win locally until the server accepts them.
    nonisolated static func reconcile(local: [String: WatchStateRow], remote: [WatchStateRow],
                                      itemExists: (String) -> Bool) -> [String: WatchStateRow] {
        var next = local.filter { $0.value.dirty }
        for row in remote where next[row.itemId] == nil && itemExists(row.itemId) {
            var clean = row
            clean.dirty = false
            next[row.itemId] = clean
        }
        return next
    }

    // MARK: Changes

    /// Writes a local checkpoint and returns without touching the network. Use it where a save must not
    /// wait, such as when the app goes to the background. Returns nil when nothing was written.
    @discardableResult
    func saveLocal(itemID: String, sha256: String, position: Double, duration: Double, completed: Bool) -> WatchStateRow? {
        guard let local = Self.makeLocal(existing: rows[itemID], itemID: itemID, sha256: sha256, position: position,
                                         duration: duration, completed: completed, now: now()),
              itemExists(itemID) else { return nil }
        onLocal?(local)
        rows[itemID] = local
        persist()
        return local
    }

    /// Writes a local checkpoint, then sends it. The local write happens before the first suspension.
    func update(itemID: String, sha256: String, position: Double, duration: Double, completed: Bool) async {
        guard let local = saveLocal(itemID: itemID, sha256: sha256, position: position, duration: duration, completed: completed) else { return }
        await syncProgress(local)
    }

    /// Sends each dirty row, oldest first, then takes `GET /api/v1/video/state` through the reconcile
    /// rule. Throws when the GET fails. Rows that could not be sent stay dirty.
    func refresh() async throws {
        guard let client = client() else { throw APIError.notConfigured }
        for row in pending { await syncProgress(row) }
        let remote: RemoteState = try await client.get("/api/v1/video/state")
        rows = Self.reconcile(local: rows, remote: remote.items, itemExists: itemExists)
        persist()
    }

    // MARK: Helpers

    nonisolated private struct RemoteState: Decodable { let items: [WatchStateRow] }

    private func syncProgress(_ local: WatchStateRow) async {
        guard let client = client() else { return }
        // Any failure keeps the competing local checkpoint. A refresh must not replace a backward seek
        // or an offline change with the server's candidate.
        guard let data = try? await client.send("PUT", "/api/v1/video/progress/\(StateRoute.segment(local.itemId))",
                                                json: WatchProgressBody(local), headers: ["Accept": "application/json"]),
              var saved = try? JSONDecoder().decode(Envelope<WatchStateRow>.self, from: data).data else { return }
        saved.dirty = false
        // Only when the local row has not changed since the request was made.
        guard rows[local.itemId] == local, itemExists(saved.itemId) else { return }
        rows[saved.itemId] = saved
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(Array(rows.values)) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
