import CryptoKit
import Foundation
import Observation

/// One game save version as the server stores it.
nonisolated struct GameSaveVersion: Codable, Hashable, Identifiable, Sendable {
    let revision: Int64
    let created: String?
    let record: SyncRecord
    var id: Int64 { revision }

    var files: [SyncFileRef] { record.files ?? [] }
    var size: Int64 { files.reduce(0) { $0 + $1.size } }
    var createdDate: Date? { created.flatMap { ISO8601DateFormatter.fractional.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) } }
}

/// A slot where the server's newest version differs from this Mac's files. Nothing is changed
/// until the player picks a side.
nonisolated struct SaveChoice: Identifiable, Hashable, Sendable {
    let stream: String
    let slot: String
    let label: String
    let remote: GameSaveVersion
    let localSize: Int64?
    let localModified: Date?
    /// Every mapped local file of the game when the choice was shown; a restore refuses if they change.
    let expectedLocal: [String: String]
    var id: String { stream }
}

nonisolated enum GameSaveError: LocalizedError {
    case notRetroArch, emulatorRunning, otherPackage, otherBasename, changedSinceReview, blobMismatch(String), nothingToRestore, rejected(String)

    var errorDescription: String? {
        switch self {
        case .notRetroArch: "Save sync covers RetroArch games."
        case .emulatorRunning: "Quit RetroArch first, so it cannot overwrite the save."
        case .otherPackage: "This version belongs to a different copy of the game, so it was not restored."
        case .otherBasename: "This version uses a different save file name, so it was not restored."
        case .changedSinceReview: "This \(Platform.device)'s saves changed since you chose. Review again; nothing was replaced."
        case .blobMismatch(let path): "\(path) failed verification. Nothing was replaced."
        case .nothingToRestore: "This version has no save this \(Platform.device) can use. States need the same emulator build."
        case .rejected(let message): "The server refused this version: \(message)"
        }
    }
}

/// Game saves on this Mac, synced through the same immutable records as Android.
/// Uploads queue on disk with their bytes first, so a lost connection never loses a save.
/// Restores always copy the current files to a retained backup before writing.
///
/// The queue, the versions read from the server, the heads, the base revisions and the download
/// cursor belong to one server, as Android's outbox folder does: they live in `root/<scope>/`,
/// where the scope is `serverScope` of the server's address. Another server gets its own.
@Observable
final class GameSaveStore {
    var client: () -> APIClient? = { nil }
    var isEmulatorRunning: () -> Bool = {
        #if os(macOS)
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.libretro.dist.RetroArch").isEmpty
            || !NSRunningApplication.runningApplications(withBundleIdentifier: "com.libretro.RetroArch").isEmpty
        #else
        false
        #endif
    }
    var environment = RetroArchSaveFolders.Environment.standard
    var contentDirectory: (MediaItem) -> URL = { OfflineStore.defaultRoot.appendingPathComponent($0.id, isDirectory: true) }

    let root: URL
    let device: String
    private(set) var lastError: String?
    private(set) var busy = false

    nonisolated struct Basis: Codable, Hashable, Sendable {
        var revision: Int64
        var hashes: [String: String]
    }

    nonisolated struct Pending: Codable, Hashable, Identifiable, Sendable {
        let operation: String
        let stream: String
        var record: SyncRecord
        /// A queued predecessor in the same stream; its acknowledged revision becomes the base.
        let previous: String?
        let queuedAt: Date
        /// Frozen wire bytes, so a retry after a lost acknowledgment sends the same body.
        var wire: Data?
        var error: String?
        var id: String { operation }
    }

    nonisolated struct Session: Codable, Hashable, Sendable {
        let content: String
        let hashes: [String: String]
        let compatibility: SaveCompatibility
    }

    nonisolated private struct State: Codable {
        var cursor: Int64 = 0
        var versions: [GameSaveVersion] = []
        var heads: [String: [Int64]] = [:]
        var basis: [String: Basis] = [:]
        var acks: [String: Int64] = [:]
        var pending: [Pending] = []
        var sessions: [String: Session] = [:]
        /// The last payload queued per stream, so an unchanged slot makes no new version (iOS).
        var lastQueued: [String: String]?
        /// When this device queued each of its versions, by operation, sent or not.
        var queuedAt: [String: Date]?
    }

    /// The state of the server in `loadedScope`. Read it through `state`, which follows the server.
    private var stored = State()
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var loadedScope: String?

    /// Android's outbox limits: queued records and bytes kept for one server.
    static let maxQueued = 10_000
    static let maxBytes: Int64 = 1 << 30
    static let fullMessage = "Sync storage is full. All saves are retained. Review storage before retrying."

    init(root: URL = ServerConfig.directory.appendingPathComponent("game-saves", isDirectory: true), device: String) {
        self.root = root
        self.device = device
    }

    /// The name of a server's folder. An address `serverScope` refuses (one with a path) still
    /// gets a folder of its own.
    nonisolated static func scope(of server: URL) -> String {
        (try? serverScope(server)) ?? SHA256.hex(Data(server.absoluteString.lowercased().utf8))
    }

    /// The current server's scope, or nil with no server. Then the store uses `root` itself.
    var scope: String? { (client()?.config.baseURL).map(Self.scope(of:)) }

    private var state: State {
        get { follow(); return stored }
        set { follow(); stored = newValue }
    }

    /// Loads the current server's state when the server is not the one loaded.
    private func follow() {
        let scope = self.scope
        guard !loaded || scope != loadedScope else { return }
        loaded = true
        loadedScope = scope
        if scope != nil { adoptUnscoped() }
        stored = (try? Data(contentsOf: stateURL)).flatMap { try? JSONDecoder.saves.decode(State.self, from: $0) } ?? State()
    }

    /// Builds before the queue was kept per server wrote `root/state.json` and `root/blobs`. They
    /// are moved, once, to the first server the store is used with.
    private func adoptUnscoped() {
        let files = FileManager.default
        let old = root.appendingPathComponent("state.json")
        guard files.fileExists(atPath: old.path), !files.fileExists(atPath: stateURL.path) else { return }
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if files.fileExists(atPath: root.appendingPathComponent("blobs").path), !files.fileExists(atPath: blobDirectory.path) {
                try files.moveItem(at: root.appendingPathComponent("blobs"), to: blobDirectory)
            }
            try files.moveItem(at: old, to: stateURL)
        } catch {
            lastError = error.localizedDescription
        }
    }

    private var directory: URL {
        follow()
        return loadedScope.map { root.appendingPathComponent($0, isDirectory: true) } ?? root
    }
    private var stateURL: URL { directory.appendingPathComponent("state.json") }
    private var blobDirectory: URL { directory.appendingPathComponent("blobs", isDirectory: true) }
    func backupDirectory(for item: MediaItem) -> URL { root.appendingPathComponent("backups/\(item.id)", isDirectory: true) }

    static func stream(itemID: String, content: String, slot: String) -> String { "\(itemID)/\(content)/game/\(slot)" }

    var pending: [Pending] { state.pending }

    // MARK: Game layout

    func folders(for item: MediaItem) -> RetroArchSaveFolders? {
        guard let launch = item.media?.game?.launch, launch.type == "retroarch", let core = launch.suggestedCore, !core.isEmpty else { return nil }
        return RetroArchSaveFolders.resolve(coreStem: RetroArchSaveFolders.coreStem(core), contentDirectory: contentDirectory(item), environment: environment)
    }

    /// RetroArch names saves after the loaded file, which keeps its catalog name on this Mac.
    func basename(for item: MediaItem) -> String? {
        let launch = item.media?.game?.launch
        guard let file = item.files.first(where: { $0.id == launch?.contentFileId }) ?? item.primaryFile else { return nil }
        let stem = (file.name as NSString).deletingPathExtension
        return SaveMappings.isSafe(stem) && !stem.contains("/") ? stem : nil
    }

    func capture(_ item: MediaItem) throws -> SaveCapture {
        guard let folders = folders(for: item), let basename = basename(for: item) else { throw GameSaveError.notRetroArch }
        return try SaveCapture.stable(folders, basename: basename, platform: item.media?.game?.platformId)
    }

    func versions(for item: MediaItem) -> [GameSaveVersion] {
        let content = ContentIdentity.of(item)
        return state.versions.filter { $0.record.itemId == item.id && $0.record.content == content }.sorted { $0.revision > $1.revision }
    }

    func heads(_ stream: String) -> [Int64] { state.heads[stream] ?? [] }
    func basis(_ stream: String) -> Basis? { state.basis[stream] }
    func lastAcknowledged(_ operation: String) -> Int64? { state.acks[operation] }

    static func label(slot: String) -> String {
        let local = slot.split(separator: "-", maxSplits: 1).last.map(String.init) ?? slot
        switch local {
        case "battery-srm", "battery-sav": return "Battery save"
        case "rtc": return "Clock"
        case "auto": return "Auto state"
        case "manual": return "Quick state"
        default:
            if local.hasPrefix("number-") { return "State \(local.dropFirst(7))" }
            if local.hasPrefix("memory-card-") { return "Memory card" }
            return local
        }
    }

    func deviceLabel(_ device: String) -> String {
        if device == self.device { return "This \(Platform.device)" }
        if device.hasPrefix("mac-") { return "Another Mac" }
        if device.hasPrefix("ipad-") { return "iPad" }
        if device.hasPrefix("iphone-") || device.hasPrefix("ios-") { return "iPhone" }
        return "Phone"
    }

    // MARK: Sessions

    /// Records the files as they were at launch, so the capture after quit knows which slots this
    /// emulator build actually produced. Only those slots carry its compatibility.
    func beginSession(_ item: MediaItem, compatibility: SaveCompatibility) {
        let hashes = (try? capture(item).hashes) ?? [:]
        state.sessions[item.id] = Session(content: ContentIdentity.of(item), hashes: hashes, compatibility: compatibility)
        save()
    }

    func endSession(_ item: MediaItem) async {
        let session = state.sessions.removeValue(forKey: item.id)
        save()
        await backUp(item, session: session)
    }

    // MARK: Upload

    /// Captures the game's saves and queues one record per changed slot, then sends the queue.
    @discardableResult
    func backUp(_ item: MediaItem, session: Session? = nil) async -> Int {
        guard !isEmulatorRunning() else { lastError = GameSaveError.emulatorRunning.localizedDescription; return 0 }
        let captured: SaveCapture
        do { captured = try capture(item) } catch { lastError = error.localizedDescription; return 0 }
        let queued = queue(captured, item: item, session: session)
        await flush()
        return queued
    }

    func queue(_ captured: SaveCapture, item: MediaItem, session: Session?) -> Int {
        let content = ContentIdentity.of(item)
        let platform = item.media?.game?.platformId ?? "unknown"
        let before = state
        var queued = 0
        for (slot, files) in Dictionary(grouping: captured.files, by: \.mapping.slot).sorted(by: { $0.key < $1.key }) {
            let stream = Self.stream(itemID: item.id, content: content, slot: slot)
            let hashes = Dictionary(uniqueKeysWithValues: files.map { ($0.mapping.path, $0.sha256) })
            if let basis = state.basis[stream], basis.hashes == hashes { continue }
            if let last = state.pending.last(where: { $0.stream == stream }), Self.hashes(last.record.files) == hashes { continue }
            // Identical bytes already on the server: adopt that version instead of uploading again.
            if let head = headVersions(stream).first(where: { Self.hashes($0.files) == hashes }) {
                state.basis[stream] = Basis(revision: head.revision, hashes: hashes)
                continue
            }
            let produced = session.map { $0.content == content && files.contains { $0.mapping.role != .thumbnail && session?.hashes[$0.mapping.path] != $0.sha256 } } ?? false
            let compatibility = produced ? session!.compatibility : .unverified(platform: platform)
            do {
                try checkQuota(extra: files.reduce(0) { $0 + $1.size })
                for file in files { try storeBlob(captured.bytes[file.mapping.path]!, sha256: file.sha256) }
            } catch {
                // A version whose bytes are not on disk is not queued. The next capture tries again.
                lastError = error.localizedDescription
                continue
            }
            let refs = files.map { SyncFileRef(role: $0.mapping.role.rawValue, mapping: $0.mapping.path, sha256: $0.sha256, size: $0.size, stateSha256: $0.stateSha256) }
            let operation = UUID().uuidString.lowercased()
            let previous = state.pending.last(where: { $0.stream == stream })?.operation
            let record = SyncRecord(operation: operation, itemId: item.id, content: content, kind: "game", slot: slot, device: device,
                                    baseRevision: state.basis[stream]?.revision ?? 0, compatibility: compatibility, files: refs)
            state.pending.append(Pending(operation: operation, stream: stream, record: record, previous: previous, queuedAt: Date()))
            queued += 1
        }
        do { try persist() } catch {
            // Nothing counts as queued unless the queue is on disk.
            state = before
            lastError = error.localizedDescription
            return 0
        }
        return queued
    }

    static func hashes(_ refs: [SyncFileRef]?) -> [String: String] {
        Dictionary((refs ?? []).map { ($0.mapping, $0.sha256) }, uniquingKeysWith: { a, _ in a })
    }

    /// Definite refusals park a version with its reason. Anything else is retried later.
    static func isRefusal(_ status: Int?) -> Bool { [400, 409, 413, 507].contains(status ?? 0) }

    /// Sends queued versions in order. A refused version stays queued with its reason and blocks
    /// only its own slot; a network failure stops the pass and retries the same bytes later.
    func flush() async {
        guard let client = client(), !busy else { return }
        let server = self.scope
        busy = true
        defer { busy = false; if scope == server { save() } }
        var blocked = Set<String>()
        var index = 0
        // A reply that arrives after the server changed belongs to the other server's queue: the pass stops.
        while scope == server, index < state.pending.count {
            var item = state.pending[index]
            if blocked.contains(item.stream) || item.error != nil { blocked.insert(item.stream); index += 1; continue }
            if item.wire == nil {
                var record = item.record
                if let previous = item.previous {
                    guard let base = state.acks[previous] else { blocked.insert(item.stream); index += 1; continue }
                    record.baseRevision = base
                }
                item.record = record
                item.wire = try? JSONEncoder.saves.encode(record)
                state.pending[index] = item
                save()
            }
            do {
                for file in item.record.files ?? [] {
                    let data = try Data(contentsOf: blobDirectory.appendingPathComponent(file.sha256))
                    guard SHA256.hex(data) == file.sha256 else { throw GameSaveError.blobMismatch(file.mapping) }
                    var request = client.request(client.url("/api/v1/sync/blobs/\(file.sha256)"), method: "PUT")
                    request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                    request.httpBody = data
                    _ = try await client.data(for: request)
                    guard scope == server else { return }
                }
                var request = client.request(client.url("/api/v1/sync/records"), method: "POST")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = item.wire
                let (data, _) = try await client.data(for: request)
                guard scope == server else { return }
                let ack = try JSONDecoder().decode(SyncAck.self, from: data)
                state.acks[item.operation] = ack.revision
                state.heads[item.stream] = ack.heads
                state.basis[item.stream] = Basis(revision: ack.revision, hashes: Self.hashes(item.record.files))
                if !state.versions.contains(where: { $0.revision == ack.revision }) {
                    state.versions.append(GameSaveVersion(revision: ack.revision, created: ack.created, record: item.record))
                }
                state.pending.remove(at: index)
                lastError = nil
            } catch let error as APIError where Self.isRefusal(error.statusCode) {
                guard scope == server else { return }
                state.pending[index].error = error.localizedDescription
                lastError = GameSaveError.rejected(error.localizedDescription).localizedDescription
                blocked.insert(item.stream)
                index += 1
            } catch {
                lastError = error.localizedDescription
                return
            }
        }
    }

    // MARK: Download

    func pull() async {
        guard let client = client() else { return }
        let server = self.scope
        do {
            let rows = try await SyncFeed.records(after: state.cursor, client: client)
            guard scope == server else { return }
            for row in rows where row.record.kind == "game" {
                let stream = Self.stream(itemID: row.record.itemId, content: row.record.content, slot: row.record.slot)
                if !state.versions.contains(where: { $0.revision == row.revision }) {
                    state.versions.append(GameSaveVersion(revision: row.revision, created: row.created, record: row.record))
                }
                state.heads[stream] = row.heads
            }
            if let last = rows.last { state.cursor = max(state.cursor, last.revision) }
            try persist()
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func headVersions(_ stream: String) -> [GameSaveVersion] {
        let heads = Set(state.heads[stream] ?? [])
        return state.versions.filter { heads.contains($0.revision) }.sorted { $0.revision > $1.revision }
    }

    /// Files of a version this Mac may write: battery, card and clock data from any device of the
    /// same game package, and states from the same build or the same core and version on any device.
    func restorable(_ version: GameSaveVersion, compatibility: SaveCompatibility?) -> [SyncFileRef] {
        let statesAllowed = compatibility.map { version.record.compatibility?.stateRestorable(into: $0) == true } ?? false
        return version.files.filter { file in
            guard let role = SaveRole(rawValue: file.role) else { return false }
            return role.isPortable || statesAllowed && (role == .state || role == .thumbnail)
        }
    }

    /// True when restoring this version would bring a state made by another build of the same core
    /// and version, which can still fail to load. The player is warned before choosing it.
    func crossDeviceState(_ version: GameSaveVersion, compatibility: SaveCompatibility?) -> Bool {
        guard let local = compatibility, let source = version.record.compatibility,
              version.files.contains(where: { $0.role == SaveRole.state.rawValue }) else { return false }
        return !source.verified(for: local) && source.sameCoreRelease(local)
    }

    // MARK: Before launch

    /// Sends anything queued, reads the server, and returns the slots that need a decision.
    /// Slots whose newest server version matches this Mac's bytes are adopted silently.
    func choices(for item: MediaItem, compatibility: SaveCompatibility?) async -> [SaveChoice] {
        await flush()
        await pull()
        guard let current = try? capture(item) else { return [] }
        let content = ContentIdentity.of(item)
        let prefix = "\(item.id)/\(content)/game/"
        var result: [SaveChoice] = []
        for stream in state.heads.keys.sorted() where stream.hasPrefix(prefix) {
            guard let head = headVersions(stream).first, state.basis[stream]?.revision != head.revision else { continue }
            let files = restorable(head, compatibility: compatibility)
            guard !files.isEmpty else { continue }
            let local = current.files.filter { $0.mapping.slot == head.record.slot }
            let localHashes = Dictionary(uniqueKeysWithValues: local.map { ($0.mapping.path, $0.sha256) })
            if Self.hashes(files) == localHashes {
                state.basis[stream] = Basis(revision: head.revision, hashes: localHashes)
                continue
            }
            let modified = local.compactMap { file -> Date? in
                guard let folders = folders(for: item) else { return nil }
                let url = SaveCapture.url(for: file.mapping.path, in: folders)
                return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            }.max()
            result.append(SaveChoice(stream: stream, slot: head.record.slot, label: Self.label(slot: head.record.slot), remote: head,
                                     localSize: local.isEmpty ? nil : local.reduce(0) { $0 + $1.size }, localModified: modified,
                                     expectedLocal: current.hashes))
        }
        save()
        return result
    }

    /// Keeps this Mac's bytes. The next upload builds on the server version the player saw,
    /// so history stays one line instead of forking.
    func keepLocal(_ choice: SaveChoice) {
        state.basis[choice.stream] = Basis(revision: choice.remote.revision, hashes: [:])
        save()
    }

    // MARK: Restore

    /// Writes a server version into RetroArch's folders after copying every current save file of
    /// the game into a retained backup. Refuses if anything changed since the player reviewed it.
    func restore(_ version: GameSaveVersion, item: MediaItem, expectedLocal: [String: String], compatibility: SaveCompatibility?) async throws {
        guard !isEmulatorRunning() else { throw GameSaveError.emulatorRunning }
        guard version.record.content == ContentIdentity.of(item) else { throw GameSaveError.otherPackage }
        guard let folders = folders(for: item), let basename = basename(for: item) else { throw GameSaveError.notRetroArch }
        let files = restorable(version, compatibility: compatibility)
        guard !files.isEmpty else { throw GameSaveError.nothingToRestore }
        for file in files {
            let folder = file.mapping.hasPrefix("states/") ? "states" : "saves"
            guard file.mapping.hasPrefix("\(folder)/\(basename)."), SaveMappings.isSafe(file.mapping),
                  file.mapping.split(separator: "/").count == 2 else { throw GameSaveError.otherBasename }
        }
        var bytes: [String: Data] = [:]
        for file in files { bytes[file.mapping] = try await blob(file) }

        let current = try SaveCapture.stable(folders, basename: basename, platform: item.media?.game?.platformId)
        guard current.hashes == expectedLocal else { throw GameSaveError.changedSinceReview }
        try backUpLocal(current, item: item, restoring: version)

        for file in files {
            let target = SaveCapture.url(for: file.mapping, in: folders)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let temp = target.deletingLastPathComponent().appendingPathComponent(".cloudshelf-restore-\(UUID().uuidString)")
            try bytes[file.mapping]!.write(to: temp)
            if FileManager.default.fileExists(atPath: target.path) {
                _ = try FileManager.default.replaceItemAt(target, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: target)
            }
            guard (try? Data(contentsOf: target)).map(SHA256.hex) == file.sha256 else { throw GameSaveError.blobMismatch(file.mapping) }
        }
        let stream = Self.stream(itemID: item.id, content: version.record.content, slot: version.record.slot)
        state.basis[stream] = Basis(revision: version.revision, hashes: Self.hashes(files))
        save()
    }

    private func backUpLocal(_ capture: SaveCapture, item: MediaItem, restoring version: GameSaveVersion) throws {
        guard !capture.files.isEmpty else { return }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let dir = backupDirectory(for: item).appendingPathComponent("\(stamp)-before-r\(version.revision)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for file in capture.files {
            let target = dir.appendingPathComponent(file.mapping.path)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try capture.bytes[file.mapping.path]!.write(to: target)
            guard (try? Data(contentsOf: target)).map(SHA256.hex) == file.sha256 else { throw GameSaveError.blobMismatch(file.mapping.path) }
        }
        let manifest = ["restoredRevision": "\(version.revision)", "files": capture.hashes.map { "\($0.key) \($0.value)" }.sorted().joined(separator: "\n")]
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]).write(to: dir.appendingPathComponent("manifest.json"))
    }

    private func blob(_ file: SyncFileRef) async throws -> Data {
        let local = blobDirectory.appendingPathComponent(file.sha256)
        if let data = try? Data(contentsOf: local), SHA256.hex(data) == file.sha256, Int64(data.count) == file.size { return data }
        guard let client = client() else { throw APIError.notConfigured }
        let data = try await client.data(client.url("/api/v1/sync/blobs/\(file.sha256)"))
        guard SHA256.hex(data) == file.sha256, Int64(data.count) == file.size else { throw GameSaveError.blobMismatch(file.mapping) }
        try storeBlob(data, sha256: file.sha256)
        return data
    }

    /// A file that is already there is kept only while it still has its bytes.
    private func storeBlob(_ data: Data, sha256: String) throws {
        let url = blobDirectory.appendingPathComponent(sha256)
        if let existing = try? Data(contentsOf: url), SHA256.hex(existing) == sha256 { return }
        try FileManager.default.createDirectory(at: blobDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: .atomic)
    }

    /// Android's `checkQuota`. Nothing is removed to make room.
    private func checkQuota(extra: Int64) throws {
        let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey])?.compactMap { $0 as? URL } ?? []
        let used = files.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        guard stored.pending.count < Self.maxQueued, used + extra <= Self.maxBytes else { throw SyncOutboxError(Self.fullMessage) }
    }

    private func persist() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder.saves.encode(stored).write(to: stateURL, options: .atomic)
    }

    /// `persist` for a change that is safe to make again: a failed write is shown, and the state
    /// on disk stays as it was.
    private func save() {
        do { try persist() } catch { lastError = error.localizedDescription }
    }
}

// MARK: The queue as Android's outbox offers it

/// One row of a game's version list: a version this device queued, or one read from the server.
nonisolated struct GameVersionRow: Identifiable, Hashable, Sendable {
    let record: SyncRecord
    /// Queued by this device, sent or not.
    let local: Bool
    let queuedAt: Date?
    /// The server's revision once it acknowledged a local version, or the revision of a server row.
    let revision: Int64?
    let acknowledged: Bool
    let created: String?
    /// The slot has more than one head on the server.
    let needsAttention: Bool
    var id: String { record.operation }
}

extension GameSaveStore {
    /// Queues one slot's version with its bytes, as Android's `SyncOutbox.queue` does for a game.
    /// Files equal to the last ones queued for the stream make no new version.
    @discardableResult
    func queueGame(itemID: String, content: String, slot: String, compatibility: SaveCompatibility, files: [SyncFileRef], blobs: [String: Data]) throws -> Bool {
        let stream = Self.stream(itemID: itemID, content: content, slot: slot)
        let draft = SyncRecord(operation: "", itemId: itemID, content: content, kind: "game", slot: slot, device: device,
                               baseRevision: 0, compatibility: compatibility, files: files)
        // The same bytes are the same version, whatever is known about who made them. iOS captures
        // before every hand-off, and a slot must not gain a version each time for unchanged bytes.
        let payload = SHA256.hex(try JSONEncoder.saves.encode(files))
        if state.lastQueued?[stream] == payload { return false }
        try checkQuota(extra: Int64(payload.utf8.count) * 4 + blobs.values.reduce(0) { $0 + Int64($1.count) })
        for (hash, bytes) in blobs {
            guard SHA256.hex(bytes) == hash else { throw GameSaveError.blobMismatch(hash) }
            try storeBlob(bytes, sha256: hash)
        }
        var record = draft
        record.operation = UUID().uuidString.lowercased()
        record.baseRevision = state.basis[stream]?.revision ?? 0
        let previous = state.pending.last(where: { $0.stream == stream })?.operation
        let before = state
        let now = Date()
        state.pending.append(Pending(operation: record.operation, stream: stream, record: record, previous: previous, queuedAt: now))
        state.lastQueued = (state.lastQueued ?? [:]).merging([stream: payload]) { _, new in new }
        state.queuedAt = (state.queuedAt ?? [:]).merging([record.operation: now]) { _, new in new }
        // The caller marks its capture as queued only when this returns. A version that is not
        // on disk is not queued: Android's outbox throws when its write fails.
        do { try persist() } catch {
            state = before
            throw error
        }
        return true
    }

    /// Every version of a game, in Android's order (`SyncOutbox.gameVersions`): the versions this
    /// device queued, sent or not, newest first, then the server's other versions by revision.
    func gameVersions(itemID: String) -> [GameVersionRow] {
        let state = state
        let queued = state.pending.reversed().filter { $0.record.itemId == itemID }.map { pending in
            GameVersionRow(record: pending.record, local: true, queuedAt: pending.queuedAt, revision: nil, acknowledged: false, created: nil,
                           needsAttention: heads(pending.stream).count > 1)
        }
        let stored = state.versions.filter { $0.record.itemId == itemID }.sorted { $0.revision > $1.revision }.map { version in
            let stream = Self.stream(itemID: itemID, content: version.record.content, slot: version.record.slot)
            let own = state.acks[version.record.operation] != nil
            return GameVersionRow(record: version.record, local: own, queuedAt: state.queuedAt?[version.record.operation], revision: version.revision,
                                  acknowledged: own, created: version.created, needsAttention: heads(stream).count > 1)
        }
        // The server numbers one device's uploads in the order it queued them.
        return queued + stored.filter(\.local) + stored.filter { !$0.local }
    }

    /// A blob this device holds, checked against its hash and size.
    func savedBlob(_ sha256: String, size: Int64) -> Data? {
        guard let data = try? Data(contentsOf: blobDirectory.appendingPathComponent(sha256)),
              SHA256.hex(data) == sha256, Int64(data.count) == size else { return nil }
        return data
    }

    /// Fetches and checks every file of a version that this device does not hold yet.
    func downloadVersion(_ record: SyncRecord) async throws {
        for file in record.files ?? [] where savedBlob(file.sha256, size: file.size) == nil {
            guard let client = client() else { throw APIError.notConfigured }
            let data = try await client.data(client.url("/api/v1/sync/blobs/\(file.sha256)"))
            guard SHA256.hex(data) == file.sha256 else { throw SyncOutboxError("Downloaded save failed verification.") }
            guard Int64(data.count) == file.size else { throw SyncOutboxError("Downloaded save size does not match its manifest.") }
            try storeBlob(data, sha256: file.sha256)
        }
    }

    /// Makes one version the server's head for its slot, as Android's `chooseGameVersion`. It
    /// queues a copy that resolves the other heads. No local save file is touched.
    func chooseGameVersion(itemID: String, operation: String, reviewedHeads: [Int64]) throws {
        guard let row = gameVersions(itemID: itemID).first(where: { $0.record.operation == operation }) else {
            throw SyncOutboxError("This version is no longer listed.")
        }
        let stream = Self.stream(itemID: itemID, content: row.record.content, slot: row.record.slot)
        let current = heads(stream)
        guard !current.isEmpty, current.sorted() == reviewedHeads.sorted() else {
            throw SyncOutboxError("Server heads changed. Refresh and review the choice again.")
        }
        guard let revision = row.revision, revision > 0 else { throw SyncOutboxError("Sync this version before choosing a server head.") }
        guard !state.pending.contains(where: { $0.stream == stream }) else {
            throw SyncOutboxError("Sync queued versions in this slot before resolving its conflict.")
        }
        guard (row.record.files ?? []).allSatisfy({ savedBlob($0.sha256, size: $0.size) != nil }) else {
            throw SyncOutboxError("Download and verify every file before choosing this version.")
        }
        var record = row.record
        record.operation = UUID().uuidString.lowercased()
        record.device = device
        record.baseRevision = revision
        record.resolves = current.filter { $0 != revision }
        let before = state
        let now = Date()
        state.pending.append(Pending(operation: record.operation, stream: stream, record: record, previous: nil, queuedAt: now))
        state.queuedAt = (state.queuedAt ?? [:]).merging([record.operation: now]) { _, new in new }
        do { try persist() } catch {
            state = before
            throw error
        }
    }
}

extension JSONEncoder {
    nonisolated static var saves: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

extension JSONDecoder {
    nonisolated static var saves: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
