import AppKit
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
        case .changedSinceReview: "This Mac's saves changed since you chose. Review again; nothing was replaced."
        case .blobMismatch(let path): "\(path) failed verification. Nothing was replaced."
        case .nothingToRestore: "This version has no save this Mac can use. States need the same emulator build."
        case .rejected(let message): "The server refused this version: \(message)"
        }
    }
}

/// Game saves on this Mac, synced through the same immutable records as Android.
/// Uploads queue on disk with their bytes first, so a lost connection never loses a save.
/// Restores always copy the current files to a retained backup before writing.
@Observable
final class GameSaveStore {
    var client: () -> APIClient? = { nil }
    var isEmulatorRunning: () -> Bool = {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.libretro.dist.RetroArch").isEmpty
            || !NSRunningApplication.runningApplications(withBundleIdentifier: "com.libretro.RetroArch").isEmpty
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
    }

    private var state = State()

    init(root: URL = ServerConfig.directory.appendingPathComponent("game-saves", isDirectory: true), device: String) {
        self.root = root
        self.device = device
        if let data = try? Data(contentsOf: stateURL), let saved = try? JSONDecoder.saves.decode(State.self, from: data) {
            state = saved
        }
    }

    private var stateURL: URL { root.appendingPathComponent("state.json") }
    private var blobDirectory: URL { root.appendingPathComponent("blobs", isDirectory: true) }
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
        if device == self.device { return "This Mac" }
        return device.hasPrefix("mac-") ? "Another Mac" : "Phone"
    }

    // MARK: Sessions

    /// Records the files as they were at launch, so the capture after quit knows which slots this
    /// emulator build actually produced. Only those slots carry its compatibility.
    func beginSession(_ item: MediaItem, compatibility: SaveCompatibility) {
        let hashes = (try? capture(item).hashes) ?? [:]
        state.sessions[item.id] = Session(content: ContentIdentity.of(item), hashes: hashes, compatibility: compatibility)
        persist()
    }

    func endSession(_ item: MediaItem) async {
        let session = state.sessions.removeValue(forKey: item.id)
        persist()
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
            for file in files { storeBlob(captured.bytes[file.mapping.path]!, sha256: file.sha256) }
            let refs = files.map { SyncFileRef(role: $0.mapping.role.rawValue, mapping: $0.mapping.path, sha256: $0.sha256, size: $0.size, stateSha256: $0.stateSha256) }
            let operation = UUID().uuidString.lowercased()
            let previous = state.pending.last(where: { $0.stream == stream })?.operation
            let record = SyncRecord(operation: operation, itemId: item.id, content: content, kind: "game", slot: slot, device: device,
                                    baseRevision: state.basis[stream]?.revision ?? 0, compatibility: compatibility, files: refs)
            state.pending.append(Pending(operation: operation, stream: stream, record: record, previous: previous, queuedAt: Date()))
            queued += 1
        }
        persist()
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
        busy = true
        defer { busy = false; persist() }
        var blocked = Set<String>()
        var index = 0
        while index < state.pending.count {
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
                persist()
            }
            do {
                for file in item.record.files ?? [] {
                    let data = try Data(contentsOf: blobDirectory.appendingPathComponent(file.sha256))
                    guard SHA256.hex(data) == file.sha256 else { throw GameSaveError.blobMismatch(file.mapping) }
                    var request = client.request(client.url("/api/v1/sync/blobs/\(file.sha256)"), method: "PUT")
                    request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                    request.httpBody = data
                    _ = try await client.data(for: request)
                }
                var request = client.request(client.url("/api/v1/sync/records"), method: "POST")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = item.wire
                let (data, _) = try await client.data(for: request)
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
        do {
            let rows = try await SyncFeed.records(after: state.cursor, client: client)
            for row in rows where row.record.kind == "game" {
                let stream = Self.stream(itemID: row.record.itemId, content: row.record.content, slot: row.record.slot)
                if !state.versions.contains(where: { $0.revision == row.revision }) {
                    state.versions.append(GameSaveVersion(revision: row.revision, created: row.created, record: row.record))
                }
                state.heads[stream] = row.heads
            }
            if let last = rows.last { state.cursor = max(state.cursor, last.revision) }
            persist()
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
        persist()
        return result
    }

    /// Keeps this Mac's bytes. The next upload builds on the server version the player saw,
    /// so history stays one line instead of forking.
    func keepLocal(_ choice: SaveChoice) {
        state.basis[choice.stream] = Basis(revision: choice.remote.revision, hashes: [:])
        persist()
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
        persist()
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
        storeBlob(data, sha256: file.sha256)
        return data
    }

    private func storeBlob(_ data: Data, sha256: String) {
        let url = blobDirectory.appendingPathComponent(sha256)
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.createDirectory(at: blobDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? data.write(to: url, options: .atomic)
    }

    private func persist() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder.saves.encode(state) else { return }
        try? data.write(to: stateURL, options: .atomic)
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
