import Foundation
import Observation

/// A playlist as the offline music state keeps it: the server's fields, timestamps included.
nonisolated struct MusicPlaylistRecord: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var trackIds: [String]
    var createdAt: String
    var updatedAt: String

    /// Created on this device while offline and not yet known to the server.
    var isLocal: Bool { id.hasPrefix(MusicLocalState.localPlaylistPrefix) }

    init(id: String, name: String, trackIds: [String] = [], createdAt: String, updatedAt: String) {
        self.id = id
        self.name = name
        self.trackIds = trackIds
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        trackIds = try c.decodeIfPresent([String].self, forKey: .trackIds) ?? []
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
    }
}

/// One playback start. Rows recorded on this device carry a negative ID until the server lists them.
nonisolated struct MusicHistoryRecord: Codable, Hashable, Identifiable, Sendable {
    var id: Int64
    var trackId: String
    var playedAt: String
}

/// `GET /api/v1/music/state`.
nonisolated struct MusicRemoteState: Decodable, Sendable {
    var favorites: [String]
    var playlists: [MusicPlaylistRecord]
    var history: [MusicHistoryRecord]
}

/// The latest wanted favorite value for one track, waiting for the server.
nonisolated struct MusicFavoriteMutation: Codable, Hashable, Sendable {
    var trackId: String
    var favorite: Bool
    var createdAt: Int64
}

/// A playback start the server has not been told about.
nonisolated struct MusicHistoryMutation: Codable, Hashable, Sendable {
    var id: Int64
    var trackId: String
    var playedAt: String
}

/// A playlist edit waiting for the server. A playlist created offline carries a `local-` ID until the
/// server assigns one, and later mutations on it are rewritten to the server ID at replay.
nonisolated struct MusicPlaylistMutation: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case create, rename, delete, tracks }

    var id: Int64
    var kind: Kind
    var playlistId: String
    var name: String?
    var trackIds: [String]?
    var createdAt: Int64
}

/// What the playlist replay does next. See `MusicLocalState.nextPlaylistStep`.
nonisolated enum MusicPlaylistReplayStep: Equatable, Sendable {
    /// Remove these mutations and send nothing.
    case drop([Int64])
    case create(mutationID: Int64, localID: String, name: String)
    case rename(mutationID: Int64, playlistID: String, name: String)
    case delete(mutationID: Int64, playlistID: String)
    case tracks(mutationID: Int64, playlistID: String, trackIDs: [String])
}

/// Everything `MusicStateStore` keeps on disk, with Android's local rules as pure functions:
/// the rows the UI reads, the three pending queues and the replay decisions.
nonisolated struct MusicLocalState: Codable, Equatable, Sendable {
    static let localPlaylistPrefix = "local-"
    static let historyLimit = 500
    static let defaultPlaylistName = "Playlist"

    var favorites: Set<String> = []
    /// Ordered by `createdAt`, then ID.
    var playlists: [MusicPlaylistRecord] = []
    /// Newest first (`playedAt`, then ID, both descending), at most `historyLimit` rows.
    var history: [MusicHistoryRecord] = []
    var favoriteMutations: [MusicFavoriteMutation] = []
    var historyMutations: [MusicHistoryMutation] = []
    var playlistMutations: [MusicPlaylistMutation] = []
    var nextMutationID: Int64 = 1
    /// Local playlist IDs that a replay has exchanged for server IDs.
    var createdIDs: [String: String] = [:]

    // MARK: Queues, in replay order

    /// Oldest first, then by track ID. One row per track.
    var pendingFavorites: [MusicFavoriteMutation] {
        favoriteMutations.sorted { ($0.createdAt, $0.trackId) < ($1.createdAt, $1.trackId) }
    }

    /// Oldest first, then by ID.
    var pendingHistory: [MusicHistoryMutation] {
        historyMutations.sorted { ($0.playedAt, $0.id) < ($1.playedAt, $1.id) }
    }

    /// Oldest first, then by mutation ID.
    var pendingPlaylists: [MusicPlaylistMutation] {
        playlistMutations.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    var hasPendingChanges: Bool {
        !favoriteMutations.isEmpty || !historyMutations.isEmpty || !playlistMutations.isEmpty
    }

    /// A local playlist ID may have been exchanged for a server ID since the caller read it.
    func resolvedID(_ id: String) -> String { createdIDs[id] ?? id }

    // MARK: Local writes (each also queues its mutation)

    mutating func setFavorite(_ trackID: String, _ favorite: Bool, now: Int64) {
        if favorite { favorites.insert(trackID) } else { favorites.remove(trackID) }
        favoriteMutations.removeAll { $0.trackId == trackID }
        favoriteMutations.append(MusicFavoriteMutation(trackId: trackID, favorite: favorite, createdAt: now))
    }

    mutating func recordHistory(id: Int64, trackID: String, playedAt: String) {
        putHistory([MusicHistoryRecord(id: id, trackId: trackID, playedAt: playedAt)])
        historyMutations.removeAll { $0.id == id }
        historyMutations.append(MusicHistoryMutation(id: id, trackId: trackID, playedAt: playedAt))
    }

    /// Adds a playlist under `id` (a `local-` ID). A blank name becomes "Playlist".
    @discardableResult
    mutating func createPlaylist(id: String, name: String, now: Int64) -> MusicPlaylistRecord {
        let stamp = Self.instant(now)
        let record = MusicPlaylistRecord(id: id, name: Self.cleanName(name), createdAt: stamp, updatedAt: stamp)
        playlists.removeAll { $0.id == id }
        playlists.append(record)
        sortPlaylists()
        queue(.create, id, name: record.name, now: now)
        return record
    }

    mutating func renamePlaylist(_ id: String, name: String, now: Int64) {
        let name = Self.cleanName(name)
        if let i = rowIndex(id) {
            playlists[i].name = name
            playlists[i].updatedAt = Self.instant(now)
        }
        queue(.rename, id, name: name, now: now)
    }

    mutating func deletePlaylist(_ id: String, now: Int64) {
        if let i = rowIndex(id) { playlists.remove(at: i) }
        queue(.delete, id, now: now)
    }

    /// Replaces the whole ordered list. Duplicates are dropped, keeping the first. Unknown playlists are ignored.
    mutating func replacePlaylistTracks(_ id: String, trackIDs: [String], now: Int64) {
        guard let i = rowIndex(id) else { return }
        let ids = Self.distinct(trackIDs)
        playlists[i].trackIds = ids
        queue(.tracks, id, trackIDs: ids, now: now)
    }

    // MARK: Replay bookkeeping

    /// Removes the pending favorite only if it is still the one that was sent. A newer value stays queued.
    mutating func removeFavoriteMutation(_ sent: MusicFavoriteMutation) {
        favoriteMutations.removeAll { $0 == sent }
    }

    mutating func removeHistoryMutation(id: Int64, trackID: String) {
        historyMutations.removeAll { $0.id == id && $0.trackId == trackID }
    }

    mutating func removePlaylistMutations(_ ids: [Int64]) {
        playlistMutations.removeAll { ids.contains($0.id) }
    }

    /// The server created the playlist: remember the ID exchange, point every queued mutation for the
    /// local ID at the server ID and drop the create.
    mutating func playlistCreated(mutationID: Int64, localID: String, serverID: String) {
        createdIDs[localID] = serverID
        for i in playlistMutations.indices where playlistMutations[i].playlistId == localID {
            playlistMutations[i].playlistId = serverID
        }
        removePlaylistMutations([mutationID])
    }

    /// The next replay step for `pending` (already in replay order), or nil when the queue is empty.
    ///
    /// 1. A mutation on a `local-` ID that is not a create: drop it, its create never reached the server.
    /// 2. A create with a later delete for the same ID: drop both and everything between, send nothing.
    /// 3. Otherwise send the oldest mutation.
    static func nextPlaylistStep(_ pending: [MusicPlaylistMutation]) -> MusicPlaylistReplayStep? {
        guard let mutation = pending.first else { return nil }
        if mutation.playlistId.hasPrefix(localPlaylistPrefix), mutation.kind != .create { return .drop([mutation.id]) }
        switch mutation.kind {
        case .create:
            let later = pending.dropFirst().filter { $0.playlistId == mutation.playlistId }
            if later.contains(where: { $0.kind == .delete }) { return .drop(later.map(\.id) + [mutation.id]) }
            return .create(mutationID: mutation.id, localID: mutation.playlistId, name: cleanName(mutation.name ?? "", trim: false))
        case .rename:
            return .rename(mutationID: mutation.id, playlistID: mutation.playlistId, name: mutation.name ?? "")
        case .delete:
            return .delete(mutationID: mutation.id, playlistID: mutation.playlistId)
        case .tracks:
            let ids = distinct((mutation.trackIds ?? []).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            return .tracks(mutationID: mutation.id, playlistID: mutation.playlistId, trackIDs: ids)
        }
    }

    /// Takes the server state whole, then puts the still-pending favorite and history changes back on top.
    mutating func replace(with remote: MusicRemoteState) {
        favorites = Set(remote.favorites)
        playlists = remote.playlists
        sortPlaylists()
        history = []
        putHistory(remote.history)
        for pending in favoriteMutations {
            if pending.favorite { favorites.insert(pending.trackId) } else { favorites.remove(pending.trackId) }
        }
        putHistory(historyMutations.map { MusicHistoryRecord(id: $0.id, trackId: $0.trackId, playedAt: $0.playedAt) })
    }

    /// Drops pending favorite and history changes for tracks the catalog no longer holds. Android's
    /// pending tables lose these rows with the track (`onDelete = CASCADE`). The server answers 404
    /// for such a track, so a kept row would stop every later replay. True when anything went.
    @discardableResult
    mutating func prune(knownTrackIDs: Set<String>) -> Bool {
        let before = favoriteMutations.count + historyMutations.count
        favoriteMutations.removeAll { !knownTrackIDs.contains($0.trackId) }
        historyMutations.removeAll { !knownTrackIDs.contains($0.trackId) }
        return favoriteMutations.count + historyMutations.count != before
    }

    /// Forgets ID exchanges whose local row is gone. Run at launch: until then a caller may still hold the local ID.
    mutating func pruneCreatedIDs() {
        createdIDs = createdIDs.filter { entry in playlists.contains { $0.id == entry.key } }
    }

    // MARK: Track list edits (the whole list is always sent)

    /// `current` without the track, plus the track at the end.
    static func adding(_ trackID: String, to current: [String]) -> [String] {
        current.filter { $0 != trackID } + [trackID]
    }

    static func removing(_ trackID: String, from current: [String]) -> [String] {
        current.filter { $0 != trackID }
    }

    /// Remove at `from`, insert at `to`. Nil when either index is out of range or they are equal.
    static func moving(from: Int, to: Int, in current: [String]) -> [String]? {
        guard current.indices.contains(from), current.indices.contains(to), from != to else { return nil }
        var values = current
        values.insert(values.remove(at: from), at: to)
        return values
    }

    static func distinct(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    static func cleanName(_ name: String, trim: Bool = true) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? defaultPlaylistName : (trim ? trimmed : name)
    }

    /// Milliseconds since 1970 as an ISO-8601 instant, the format local rows use for their timestamps.
    static func instant(_ milliseconds: Int64) -> String {
        ISO8601DateFormatter.fractional.string(from: Date(timeIntervalSince1970: Double(milliseconds) / 1000))
    }

    // MARK: Helpers

    /// The row for a playlist ID, also when the caller holds the server ID and the row still has the local one.
    private func rowIndex(_ id: String) -> Int? {
        playlists.firstIndex { $0.id == id } ?? playlists.firstIndex { createdIDs[$0.id] == id }
    }

    private mutating func queue(_ kind: MusicPlaylistMutation.Kind, _ id: String, name: String? = nil,
                                trackIDs: [String]? = nil, now: Int64) {
        playlistMutations.append(MusicPlaylistMutation(id: nextMutationID, kind: kind, playlistId: id, name: name,
                                                       trackIds: trackIDs, createdAt: now))
        nextMutationID += 1
    }

    private mutating func sortPlaylists() {
        playlists.sort { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    private mutating func putHistory(_ rows: [MusicHistoryRecord]) {
        var byID = Dictionary(history.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for row in rows { byID[row.id] = row }
        history = Array(byID.values.sorted { ($0.playedAt, $0.id) > ($1.playedAt, $1.id) }.prefix(Self.historyLimit))
    }
}

extension MusicPlaylist {
    /// Created on this device while offline and not yet known to the server ("not synced yet").
    nonisolated var isLocal: Bool { id.hasPrefix(MusicLocalState.localPlaylistPrefix) }
}

/// Favorites, playlists and play history, offline first, as on Android. Every change lands in a JSON
/// file first and is replayed to the server on the next refresh, so edits made offline stay visible
/// and are not lost. A failed sync is silent: the change stays queued.
///
/// Read `favorites`, `playlists` and `history`. Change state through the `async` methods: each one
/// writes the local state before its first suspension, then tries a refresh. Call `refresh()` with the
/// app's main refresh and when the network returns.
@Observable
final class MusicStateStore {
    /// The API client, or nil when no server is set.
    var client: () -> APIClient?
    /// Told when a change could not be written to this device ("Music state could not be updated").
    var onLocalFailure: (String) -> Void = { _ in }
    static let localFailureText = "Music state could not be updated"
    let fileURL: URL
    private(set) var local = MusicLocalState()
    private let now: () -> Date
    private let queue = StoreSerialQueue()
    private var nextLocalHistoryID: Int64 = 0

    init(fileURL: URL = ServerConfig.directory.appendingPathComponent("music-state.json"),
         client: @escaping () -> APIClient? = { nil }, now: @escaping () -> Date = Date.init) {
        self.fileURL = fileURL
        self.client = client
        self.now = now
        if let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode(MusicLocalState.self, from: data) {
            local = saved
            local.pruneCreatedIDs()
        }
        // Local history IDs are negative and count down from minus the current time, below any kept row.
        let lowest = (local.history.map(\.id) + local.historyMutations.map(\.id)).min() ?? 0
        nextLocalHistoryID = min(-Int64(now().timeIntervalSince1970 * 1000), lowest)
    }

    // MARK: What the UI reads

    var favorites: Set<String> { local.favorites }
    /// In creation order.
    var playlists: [MusicPlaylistRecord] { local.playlists }
    /// Newest first, at most 500 rows.
    var history: [MusicHistoryRecord] { local.history }

    func isFavorite(_ trackID: String) -> Bool { local.favorites.contains(trackID) }

    /// The playlist for an ID. Also finds a playlist by the `local-` ID it had before the server created it.
    func playlist(_ id: String) -> MusicPlaylistRecord? {
        let resolved = local.resolvedID(id)
        return local.playlists.first { $0.id == resolved } ?? local.playlists.first { $0.id == id }
    }

    /// The server ID for a `local-` ID once a replay has exchanged it, else the ID itself.
    func resolvedID(_ id: String) -> String { local.resolvedID(id) }

    /// True while any favorite, history or playlist change waits for the server.
    var hasPendingChanges: Bool { local.hasPendingChanges }

    var pendingChangeCount: Int {
        local.favoriteMutations.count + local.historyMutations.count + local.playlistMutations.count
    }

    /// True when the UI should say "not synced yet": the playlist only exists here, or has queued edits.
    func isNotSynced(playlistID: String) -> Bool {
        let resolved = local.resolvedID(playlistID)
        return playlistID.hasPrefix(MusicLocalState.localPlaylistPrefix) && resolved == playlistID
            || local.playlistMutations.contains { $0.playlistId == resolved || $0.playlistId == playlistID }
    }

    // MARK: Sync

    /// Replays queued changes, then takes the server state: favorites oldest first, history oldest
    /// first, playlist edits in order, `GET /api/v1/music/state`, replace local rows, re-apply what is
    /// still pending. Any failure stops the refresh, throws and keeps the rest queued, except a 404 for a
    /// favorite or a history row: the track is gone, so the change is dropped. Refreshes run one at a time.
    func refresh() async throws {
        try await queue.runThrowing { try await self.replayAndFetch() }
    }

    private func replayAndFetch() async throws {
        guard let client = client() else { throw APIError.notConfigured }
        for mutation in local.pendingFavorites {
            try await droppingMissingTrack {
                try await send(client, mutation.favorite ? "PUT" : "DELETE", "/api/v1/music/favorites/\(StateRoute.segment(mutation.trackId))")
            }
            local.removeFavoriteMutation(mutation)
            persist()
        }
        for mutation in local.pendingHistory {
            try await droppingMissingTrack { try await send(client, "POST", "/api/v1/music/history", TrackBody(trackId: mutation.trackId)) }
            local.removeHistoryMutation(id: mutation.id, trackID: mutation.trackId)
            persist()
        }
        try await replayPlaylistMutations(client)
        let remote: MusicRemoteState = try await client.get("/api/v1/music/state")
        local.replace(with: remote)
        persist()
    }

    /// Runs one favorite or history request. The server's 404 means the track left the catalog:
    /// that is not a failure of the replay, and the caller removes the change.
    private func droppingMissingTrack(_ work: () async throws -> Void) async throws {
        do { try await work() } catch let error as APIError where error.statusCode == 404 {}
    }

    /// Called when a catalog refresh has ended whole, with the IDs of every music track in it.
    func prune(knownTrackIDs: Set<String>) {
        if local.prune(knownTrackIDs: knownTrackIDs) { persist() }
    }

    /// Replays queued playlist edits in order. A failure leaves the rest queued for the next refresh.
    private func replayPlaylistMutations(_ client: APIClient) async throws {
        while let step = MusicLocalState.nextPlaylistStep(local.pendingPlaylists) {
            switch step {
            case .drop(let ids):
                local.removePlaylistMutations(ids)
            case .create(let mutationID, let localID, let name):
                let data = try await send(client, "POST", "/api/v1/music/playlists", NameBody(name: name))
                let created = try JSONDecoder().decode(Envelope<MusicPlaylistRecord>.self, from: data).data
                local.playlistCreated(mutationID: mutationID, localID: localID, serverID: created.id)
            case .rename(let mutationID, let playlistID, let name):
                try await send(client, "PUT", "/api/v1/music/playlists/\(StateRoute.segment(playlistID))", NameBody(name: name))
                local.removePlaylistMutations([mutationID])
            case .delete(let mutationID, let playlistID):
                try await send(client, "DELETE", "/api/v1/music/playlists/\(StateRoute.segment(playlistID))")
                local.removePlaylistMutations([mutationID])
            case .tracks(let mutationID, let playlistID, let trackIDs):
                try await send(client, "PUT", "/api/v1/music/playlists/\(StateRoute.segment(playlistID))/tracks", TracksBody(trackIds: trackIDs))
                local.removePlaylistMutations([mutationID])
            }
            persist()
        }
    }

    // MARK: Changes

    /// Favorite changes stay visible from disk if the server is temporarily unavailable.
    func setFavorite(_ trackID: String, _ favorite: Bool) async {
        local.setFavorite(trackID, favorite, now: milliseconds())
        persist()
        await syncQuietly()
    }

    /// Creates a playlist under a `local-` ID. The returned ID is the server's if the sync went through.
    @discardableResult
    func createPlaylist(named name: String) async -> MusicPlaylistRecord {
        var record = local.createPlaylist(id: MusicLocalState.localPlaylistPrefix + UUID().uuidString.lowercased(),
                                          name: name, now: milliseconds())
        persist()
        await syncQuietly()
        record.id = local.resolvedID(record.id)
        return record
    }

    func renamePlaylist(_ id: String, to name: String) async {
        local.renamePlaylist(local.resolvedID(id), name: name, now: milliseconds())
        persist()
        await syncQuietly()
    }

    func deletePlaylist(_ id: String) async {
        local.deletePlaylist(local.resolvedID(id), now: milliseconds())
        persist()
        await syncQuietly()
    }

    /// Replaces a playlist's whole ordered track list. Duplicates are dropped.
    func replacePlaylistTracks(_ id: String, with trackIDs: [String]) async {
        local.replacePlaylistTracks(local.resolvedID(id), trackIDs: trackIDs, now: milliseconds())
        persist()
        await syncQuietly()
    }

    /// Moves the track to the end if it is already in the playlist.
    func addTrack(_ trackID: String, to playlistID: String) async {
        await replacePlaylistTracks(playlistID, with: MusicLocalState.adding(trackID, to: playlist(playlistID)?.trackIds ?? []))
    }

    func removeTrack(_ trackID: String, from playlistID: String) async {
        await replacePlaylistTracks(playlistID, with: MusicLocalState.removing(trackID, from: playlist(playlistID)?.trackIds ?? []))
    }

    /// Does nothing when either index is out of range or they are equal.
    func moveTrack(in playlistID: String, from: Int, to: Int) async {
        guard let moved = MusicLocalState.moving(from: from, to: to, in: playlist(playlistID)?.trackIds ?? []) else { return }
        await replacePlaylistTracks(playlistID, with: moved)
    }

    /// Records a playback start. Call it only after playback really starts.
    func recordHistory(_ trackID: String) async {
        nextLocalHistoryID -= 1
        local.recordHistory(id: nextLocalHistoryID, trackID: trackID, playedAt: ISO8601DateFormatter.fractional.string(from: now()))
        persist()
        await syncQuietly()
    }

    // MARK: Helpers

    nonisolated private struct NameBody: Encodable { let name: String }
    nonisolated private struct TracksBody: Encodable { let trackIds: [String] }
    nonisolated private struct TrackBody: Encodable { let trackId: String }

    @discardableResult
    private func send(_ client: APIClient, _ method: String, _ path: String, _ json: (any Encodable)? = nil) async throws -> Data {
        try await client.send(method, path, json: json, headers: ["Accept": "application/json"])
    }

    /// Edits are already on disk. A failed sync keeps them queued and shows no error.
    private func syncQuietly() async {
        try? await refresh()
    }

    private func milliseconds() -> Int64 { Int64(now().timeIntervalSince1970 * 1000) }

    private func persist() {
        do {
            let data = try JSONEncoder().encode(local)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            onLocalFailure(Self.localFailureText)
        }
    }
}

/// Runs async work one piece at a time, in call order. The state stores use it where Android holds a mutex
/// across network calls.
final class StoreSerialQueue {
    private var tail: Task<Void, Never>?

    func run<T: Sendable>(_ work: @escaping @MainActor () async -> T) async -> T {
        let previous = tail
        let task = Task {
            await previous?.value
            return await work()
        }
        tail = Task { _ = await task.value }
        return await task.value
    }

    func runThrowing<T: Sendable>(_ work: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = tail
        let task = Task {
            await previous?.value
            return try await work()
        }
        tail = Task { _ = await task.result }
        return try await task.value
    }
}

nonisolated enum StateRoute {
    private static let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._*")

    /// One URL-encoded path segment, as Android's `encodeSegment` writes it.
    static func segment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}
