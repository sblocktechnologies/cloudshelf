import CryptoKit
import Foundation

/// A JSON object as the sync journal stores it. Records keep every field the server sent.
typealias SyncJSON = [String: Any]

/// Where one progress stream stands, with Android's labels.
nonisolated enum ContinueStatus: String, Sendable {
    case local = "Local", queued = "Queued", synced = "Synced", available = "Available", attention = "Needs attention"
    var label: String { rawValue }
}

/// A journal, quota or wrong-server failure. A sync pass that ends with one is not retried by
/// itself, as Android does not retry `IllegalStateException` and `IllegalArgumentException`.
nonisolated struct SyncOutboxError: LocalizedError, Equatable, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }

    static let needsRecovery = SyncOutboxError("The local sync journal needs recovery. No records were removed.")
    static let full = SyncOutboxError("Sync storage is full. All saves are retained. Review storage before retrying.")
}

/// The server side of a sync pass. Calls block; the outbox runs them off the main thread.
nonisolated protocol SyncTransport: Sendable {
    func putBlob(hash: String, bytes: Data) throws
    /// Posts the exact wire bytes of one record. A retry sends the same bytes again.
    func publish(_ record: Data) throws -> SyncAck
    /// At most 100 rows after the cursor, in revision order.
    func records(after: Int64) throws -> [SyncJSON]
    func getBlob(hash: String) throws -> Data
}

/// Lower-case hex SHA-256 of `<scheme>://<host>:<port>`, the key of a server's own queue.
/// The same rule as Android's `serverScope`, so both name a server alike.
nonisolated func serverScope(_ url: URL) throws -> String {
    guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty,
          url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
        throw SyncOutboxError("Use an http or https server address.")
    }
    guard url.path.isEmpty || url.path == "/" else { throw SyncOutboxError("Use a server origin, not a path.") }
    let port = url.port ?? (scheme == "https" ? 443 : 80)
    return SHA256.hex(Data("\(scheme)://\(host.lowercased()):\(port)".utf8))
}

/// Files that are on disk before a write returns: temp file, fsync, atomic rename, fsync of the folder.
nonisolated struct DurableFiles: Sendable {
    let directory: URL

    init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func file(_ name: String) throws -> URL {
        guard name.range(of: "^[A-Za-z0-9_.-]+$", options: .regularExpression) != nil, name != ".", name != ".." else {
            throw SyncOutboxError("Invalid journal file name.")
        }
        return directory.appendingPathComponent(name)
    }

    func write(_ name: String, _ bytes: Data) throws {
        let target = try file(name)
        let temp = directory.appendingPathComponent("pending-\(UUID().uuidString).tmp")
        let descriptor = open(temp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        var failed = false
        bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if written <= 0 { failed = true; return }
                offset += written
            }
        }
        failed = failed || fsync(descriptor) != 0
        close(descriptor)
        guard !failed, rename(temp.path, target.path) == 0 else {
            unlink(temp.path)
            throw CocoaError(.fileWriteUnknown)
        }
        // A rename that is not on disk is not a durable write.
        let folder = open(directory.path, O_RDONLY)
        guard folder >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let synced = fsync(folder) == 0
        close(folder)
        guard synced else { throw CocoaError(.fileWriteUnknown) }
    }

    func write(_ name: String, json: SyncJSON) throws {
        try write(name, JSONSerialization.data(withJSONObject: json))
    }

    func exists(_ name: String) -> Bool {
        guard let url = try? file(name) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// The object in a file, nil when the file is missing. A file that is not JSON throws.
    func json(_ name: String) throws -> SyncJSON? {
        let url = try file(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? SyncJSON else {
            throw SyncOutboxError.needsRecovery
        }
        return object
    }

    func remove(_ name: String) {
        if let url = try? file(name) { try? FileManager.default.removeItem(at: url) }
    }

    func names() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    }
}

nonisolated private func long(_ value: Any?) -> Int64? { (value as? NSNumber)?.int64Value }
nonisolated private func longs(_ value: Any?) -> [Int64] { (value as? [Any])?.compactMap { long($0) } ?? [] }

/// The per-server sync journal, a port of Android's `SyncOutbox` with the same files and rules.
///
/// A save is on disk, with its own operation ID, before any network call. Every operation gets
/// its exact wire bytes before it is first sent, so a lost acknowledgment retries the same bytes
/// after a relaunch. An older response never clears a newer save. A quota error removes nothing.
///
/// Ordinary progress follows "the place read last wins" (`resolvedProgress`). Game streams keep
/// every version and are never resolved or compacted here.
nonisolated final class SyncOutbox: @unchecked Sendable {
    let scope: String
    let directory: URL
    private let files: DurableFiles?
    private let maxRecords: Int
    private let maxBytes: Int64
    private let lock: NSRecursiveLock
    private let syncLock: NSLock
    private var integrityError: (any Error)?

    private static let locksGuard = NSLock()
    nonisolated(unsafe) private static var journalLocks: [String: NSRecursiveLock] = [:]
    nonisolated(unsafe) private static var networkLocks: [String: NSLock] = [:]
    private static let caughtUpFile = "caught-up.json"

    /// Opens the journal in `root/<scope>`. Two instances on one folder share their locks.
    init(root: URL, scope: String, maxRecords: Int = 10_000, maxBytes: Int64 = 1 << 30) {
        self.scope = scope
        self.maxRecords = maxRecords
        self.maxBytes = maxBytes
        directory = root.appendingPathComponent(scope, isDirectory: true)
        let path = directory.standardizedFileURL.path
        let shared = Self.locksGuard.withLock {
            let journal = Self.journalLocks[path] ?? NSRecursiveLock()
            let network = Self.networkLocks[path] ?? NSLock()
            Self.journalLocks[path] = journal
            Self.networkLocks[path] = network
            return (journal, network)
        }
        lock = shared.0
        syncLock = shared.1
        files = try? DurableFiles(directory: directory)
        if files == nil { integrityError = SyncOutboxError.needsRecovery }
        lock.withLock {
            do {
                guard let files else { return }
                let sequence = try files.json("sequence.json")
                let committed = try files.json("committed.json")
                if long(sequence?["generation"]) != long(committed?["generation"]) || sequence != nil && long(committed?["format"]) != 1 {
                    try recoverPointers()
                    if var sequence {
                        sequence["format"] = 1
                        try files.write("committed.json", json: sequence)
                    }
                }
            } catch {
                integrityError = error
            }
        }
    }

    // MARK: Streams

    static func stream(_ record: SyncJSON) -> String {
        ["itemId", "content", "kind", "slot"].map { record[$0] as? String ?? "" }.joined(separator: "/")
    }

    static func streamKey(_ record: SyncJSON) -> String { SHA256.hex(Data(stream(record).utf8)) }

    static func progressStream(itemID: String, kind: String, content: String) -> SyncJSON {
        ["itemId": itemID, "content": content, "kind": kind, "slot": "progress"]
    }

    private func requireIntegrity() throws -> DurableFiles {
        guard integrityError == nil, let files else { throw SyncOutboxError.needsRecovery }
        return files
    }

    private func pendingNames() -> [String] {
        (files?.names() ?? []).filter { $0.hasPrefix("op-") && $0.hasSuffix(".json") }.sorted()
    }

    private func folderBytes() -> Int64 {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return urls.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    private func checkQuota(_ extra: Int64) throws {
        guard pendingNames().count < maxRecords, folderBytes() + extra <= maxBytes else { throw SyncOutboxError.full }
    }

    private static func canonical(_ object: SyncJSON) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
    }

    // MARK: Append

    /// Appends one record and returns its operation ID.
    ///
    /// A record that names no base and equals the stream's last one, read time aside, is the same
    /// checkpoint: nothing is written and that record's operation comes back. A backward seek is a
    /// different place and is kept.
    @discardableResult
    func queue(_ record: SyncJSON, blobs: [String: Data] = [:]) throws -> String {
        try lock.withLock {
            let files = try requireIntegrity()
            var copy = record
            let key = Self.streamKey(copy)
            let last = try files.json("local-\(key).json")
            var identity = copy
            identity["operation"] = nil
            identity["baseRevision"] = nil
            identity["resolves"] = nil
            if var locator = identity["locator"] as? SyncJSON {
                locator["readAt"] = nil
                identity["locator"] = locator
            }
            let payload = Self.canonical(identity)
            if copy["baseRevision"] == nil, copy["resolves"] == nil, let last, last["payload"] as? String == payload,
               let operation = last["operation"] as? String {
                return operation
            }
            try checkQuota(Int64(payload.utf8.count) * 4 + blobs.values.reduce(0) { $0 + Int64($1.count) })
            for (hash, bytes) in blobs {
                guard hash == SHA256.hex(bytes) else { throw SyncOutboxError("Queued save failed verification. Source saves were not changed.") }
                if files.exists(hash) {
                    guard try SHA256.hex(Data(contentsOf: files.file(hash))) == hash else { throw SyncOutboxError.needsRecovery }
                } else {
                    try files.write(hash, bytes)
                }
            }
            let operation = UUID().uuidString.lowercased()
            let generation = (long(try files.json("sequence.json")?["generation"]) ?? 0) + 1
            try files.write("sequence.json", json: ["generation": generation])
            copy["operation"] = operation
            copy["version"] = 1
            var envelope: SyncJSON = ["record": copy, "generation": generation, "payload": payload]
            if copy["baseRevision"] == nil, let previous = last?["operation"] as? String { envelope["previous"] = previous }
            try files.write("op-\(Self.padded(generation))-\(operation).json", json: envelope)
            // If interrupted here, the local pointers are rebuilt from the append log.
            try files.write("local-\(key).json", json: ["operation": operation, "generation": generation, "payload": payload, "record": copy])
            try files.write("committed.json", json: ["generation": generation, "format": 1])
            return operation
        }
    }

    private static func padded(_ generation: Int64) -> String {
        let text = String(generation)
        return String(repeating: "0", count: max(0, 20 - text.count)) + text
    }

    private func recoverPointers() throws {
        guard let files else { return }
        var latest: [(String, SyncJSON)] = []
        for name in pendingNames() {
            guard let envelope = try files.json(name), let record = envelope["record"] as? SyncJSON else { throw SyncOutboxError.needsRecovery }
            let key = Self.streamKey(record)
            latest.removeAll { $0.0 == key }
            latest.append((key, envelope))
        }
        for (key, envelope) in latest {
            guard let record = envelope["record"] as? SyncJSON, let generation = long(envelope["generation"]) else { continue }
            if long(try files.json("local-\(key).json")?["generation"]) != generation {
                try files.write("local-\(key).json", json: ["operation": record["operation"] ?? "", "generation": generation,
                                                            "payload": envelope["payload"] ?? "", "record": record])
            }
        }
    }

    // MARK: Reads

    /// Where the record's stream stands. See `ContinueStatus`.
    func status(_ record: SyncJSON) -> ContinueStatus {
        lock.withLock {
            guard integrityError == nil, let files else { return .attention }
            let heads = remoteHeads(record)
            guard let local = try? files.json("local-\(Self.streamKey(record)).json") else {
                return heads.isEmpty ? .local : heads.count == 1 ? .available : .attention
            }
            if heads.count > 1 { return .attention }
            guard let operation = local["operation"] as? String, let ack = try? files.json("ack-\(operation).json") else { return .queued }
            if !heads.isEmpty, !heads.contains(long(ack["revision"]) ?? 0) { return .available }
            if heads.isEmpty, ack["needsAttention"] as? Bool == true { return .attention }
            return .synced
        }
    }

    /// The last record this device saved in each slot of an item, sorted by slot.
    func localRecords(itemID: String, kind: String, content: String) throws -> [SyncJSON] {
        try lock.withLock {
            let files = try requireIntegrity()
            return try files.names().filter { $0.hasPrefix("local-") }.compactMap { try files.json($0)?["record"] as? SyncJSON }
                .filter { $0["itemId"] as? String == itemID && $0["kind"] as? String == kind && $0["content"] as? String == content }
                .sorted { ($0["slot"] as? String ?? "") < ($1["slot"] as? String ?? "") }
        }
    }

    /// The last progress record this device saved for a stream, sent or not.
    func localProgress(itemID: String, kind: String, content: String) throws -> SyncJSON? {
        try lock.withLock {
            let files = try requireIntegrity()
            let key = Self.streamKey(Self.progressStream(itemID: itemID, kind: kind, content: content))
            return try files.json("local-\(key).json")?["record"] as? SyncJSON
        }
    }

    /// The place to open at. The place read last wins.
    ///
    /// Among the server's current heads the one with the latest `readAt` is taken, and the higher
    /// revision between equal times. With no local record it is adopted. A local place still
    /// waiting to upload stays, unless the head was read after it. An acknowledged local place
    /// gives way unless it is that very head. Adopting queues a record built on the head that
    /// resolves every other head, so a forked stream heals without a prompt. An adopted place keeps
    /// the time it was first read.
    func resolvedProgress(itemID: String, kind: String, content: String) throws -> SyncJSON? {
        try lock.withLock {
            let local = try localProgress(itemID: itemID, kind: kind, content: content)
            guard let selected = try newerHead(local, itemID: itemID, kind: kind, content: content) else { return local }
            try chooseRemote(selected)
            return selected["record"] as? SyncJSON
        }
    }

    /// The place `resolvedProgress` would move this device to, or nil while this device is
    /// current. Changes nothing, so a reader that is already open can ask before it jumps.
    func newerProgress(itemID: String, kind: String, content: String) throws -> SyncJSON? {
        try lock.withLock {
            let local = try localProgress(itemID: itemID, kind: kind, content: content)
            return try newerHead(local, itemID: itemID, kind: kind, content: content)?["record"] as? SyncJSON
        }
    }

    private func newerHead(_ local: SyncJSON?, itemID: String, kind: String, content: String) throws -> SyncJSON? {
        let files = try requireIntegrity()
        let heads = remoteHeads(local ?? Self.progressStream(itemID: itemID, kind: kind, content: content))
        let rows = try heads.compactMap { try files.json("remote-\($0).json") }
        guard let last = rows.max(by: { a, b in
            let (ta, tb) = (Self.readAt(a["record"] as? SyncJSON), Self.readAt(b["record"] as? SyncJSON))
            return ta != tb ? ta < tb : (long(a["revision"]) ?? 0) < (long(b["revision"]) ?? 0)
        }) else { return nil }
        guard let local else { return last }
        guard let operation = local["operation"] as? String, let ack = try files.json("ack-\(operation).json") else {
            // A place still waiting to upload stays unless another device's was read after it.
            let mine = Self.readAt(local)
            return mine > 0 && Self.readAt(last["record"] as? SyncJSON) > mine ? last : nil
        }
        // The device already on that place leaves the fork alone: were it to resolve as well,
        // both resolutions would land as two new heads.
        return long(last["revision"]) != long(ack["revision"]) ? last : nil
    }

    private static func readAt(_ record: SyncJSON?) -> Int64 { long((record?["locator"] as? SyncJSON)?["readAt"]) ?? 0 }

    /// Downloaded rows of an item that are still on disk, newest first.
    func remoteRecords(itemID: String, kind: String, content: String) throws -> [SyncJSON] {
        try lock.withLock {
            let files = try requireIntegrity()
            return try files.names().filter { $0.hasPrefix("remote-") }.compactMap { try files.json($0) }
                .filter { row in
                    let record = row["record"] as? SyncJSON
                    return record?["itemId"] as? String == itemID && record?["kind"] as? String == kind && record?["content"] as? String == content
                }
                .sorted { (long($0["revision"]) ?? 0) > (long($1["revision"]) ?? 0) }
        }
    }

    /// The last record of every stream this device saved, newest first.
    func recentRecords() throws -> [SyncJSON] {
        try lock.withLock {
            let files = try requireIntegrity()
            return try files.names().filter { $0.hasPrefix("local-") }.compactMap { try files.json($0) }
                .sorted { (long($0["generation"]) ?? 0) > (long($1["generation"]) ?? 0) }
                .compactMap { $0["record"] as? SyncJSON }
        }
    }

    /// Queues a copy of a server head as this device's place. The copy is built on that head and
    /// resolves every other head. Games are refused: a game restore has its own reviewed path.
    @discardableResult
    func chooseRemote(_ selected: SyncJSON) throws -> String {
        try lock.withLock {
            guard var record = selected["record"] as? SyncJSON, record["kind"] as? String != "game", let revision = long(selected["revision"]) else {
                throw SyncOutboxError("Game restore requires verified blob staging and explicit local backup.")
            }
            let heads = remoteHeads(record)
            guard heads.contains(revision) else { throw SyncOutboxError("This choice is not a current server head. Refresh and review again.") }
            record["operation"] = nil
            record["baseRevision"] = revision
            record["resolves"] = heads.filter { $0 != revision }
            return try queue(record)
        }
    }

    /// The server's current heads of a record's stream, as of the last download.
    func heads(_ record: SyncJSON) -> [Int64] { lock.withLock { remoteHeads(record) } }

    private func remoteHeads(_ record: SyncJSON) -> [Int64] {
        longs((try? files?.json("heads-\(Self.streamKey(record)).json"))?["heads"])
    }

    /// True once this journal has downloaded everything the server had, at least once. Until then
    /// a stream with no local record may still have a place saved by another device.
    func caughtUp() -> Bool { files?.exists(Self.caughtUpFile) ?? false }

    /// Operations still on disk, sent or not.
    func pendingCount() -> Int { lock.withLock { pendingNames().count } }

    // MARK: Sync pass

    /// One pass: download, upload, download, then compaction. One pass runs at a time per folder.
    /// Blocks on the network, so call it off the main thread.
    func synchronize(_ transport: any SyncTransport) throws {
        syncLock.lock()
        defer { syncLock.unlock() }
        defer { try? compact() }
        _ = try requireIntegrity()
        // Download before uploading as well as after: a reader that is opening a book waits on
        // this pass for another device's place, and must not wait behind this device's own queue.
        try download(transport)
        try upload(transport)
        try download(transport)
    }

    private func upload(_ transport: any SyncTransport) throws {
        let files = try requireIntegrity()
        let pending: [(String, SyncJSON)] = try pendingNames().compactMap { name in try files.json(name).map { (name, $0) } }
        // A run of unsent places in one stream goes up as its last one, built on what the first
        // would have built on. Game versions, a save that may already have reached the server (it
        // has a wire body) and a record that names its own base are always sent.
        var superseded: [String: String] = [:]
        var supersededFiles: [String] = []
        var later: [String: SyncJSON] = [:]
        for (name, envelope) in pending.reversed() {
            guard let record = envelope["record"] as? SyncJSON, let op = record["operation"] as? String else { continue }
            guard let next = later.updateValue(record, forKey: Self.streamKey(record)) else { continue }
            if record["kind"] as? String == "game" || record["baseRevision"] != nil || next["baseRevision"] != nil { continue }
            if files.exists("ack-\(op).json") || files.exists("wire-\(op).json") { continue }
            superseded[op] = envelope["previous"] as? String ?? ""
            supersededFiles.append(name)
        }
        for (_, envelope) in pending {
            guard let record = envelope["record"] as? SyncJSON, let op = record["operation"] as? String else { continue }
            if superseded[op] != nil || files.exists("ack-\(op).json") { continue }
            if !files.exists("wire-\(op).json") {
                var wire = record
                var previous = envelope["previous"] as? String ?? ""
                while let earlier = superseded[previous] { previous = earlier }
                if !previous.isEmpty {
                    guard let prior = try files.json("ack-\(previous).json"), let revision = long(prior["revision"]) else {
                        throw SyncOutboxError("A preceding operation is still queued.")
                    }
                    wire["baseRevision"] = revision
                } else if wire["baseRevision"] == nil {
                    wire["baseRevision"] = 0
                }
                try files.write("wire-\(op).json", json: wire)
            }
            let body = try Data(contentsOf: files.file("wire-\(op).json"))
            let wire = try JSONSerialization.jsonObject(with: body) as? SyncJSON ?? [:]
            for reference in wire["files"] as? [SyncJSON] ?? [] {
                guard let hash = reference["sha256"] as? String, let bytes = try? Data(contentsOf: files.file(hash)),
                      SHA256.hex(bytes) == hash, Int64(bytes.count) == long(reference["size"]) else {
                    throw SyncOutboxError("Queued save failed verification. Source saves were not changed.")
                }
                try transport.putBlob(hash: hash, bytes: bytes)
            }
            let ack = try transport.publish(body)
            guard ack.revision > 0, ack.heads.allSatisfy({ $0 > 0 }) else { throw SyncOutboxError("Invalid server acknowledgment.") }
            try lock.withLock {
                try files.write("ack-\(op).json", json: ["revision": ack.revision, "heads": ack.heads,
                                                         "needsAttention": ack.needsAttention ?? false, "created": ack.created ?? ""])
            }
        }
        // Every survivor now has its wire body, which carries its base, so the skipped saves go.
        lock.withLock { supersededFiles.forEach(files.remove) }
    }

    private func download(_ transport: any SyncTransport) throws {
        let files = try requireIntegrity()
        var cursor = long(try files.json("cursor.json")?["revision"]) ?? 0
        // A bounded pass. The next one continues from the durable cursor.
        for _ in 0..<100 {
            let page = try transport.records(after: cursor)
            if page.isEmpty {
                if !files.exists(Self.caughtUpFile) {
                    try lock.withLock { try files.write(Self.caughtUpFile, json: ["revision": cursor]) }
                }
                return
            }
            var previous = cursor
            var values: [SyncJSON] = []
            for var value in page {
                guard let revision = long(value["revision"]), let manifest = value["manifest"] as? String,
                      SHA256.hex(Data(manifest.utf8)) == value["manifestSha256"] as? String,
                      let record = try? JSONSerialization.jsonObject(with: Data(manifest.utf8)) as? SyncJSON else {
                    throw SyncOutboxError("Downloaded manifest failed verification.")
                }
                guard revision > previous else { throw SyncOutboxError("Downloaded records are out of order.") }
                previous = revision
                value["record"] = record
                values.append(value)
            }
            // A page writes only what a read can use: every game version, and for other streams
            // the records that are still heads once the page ends. A new device downloads the
            // whole history, and one synced write per record made that take minutes.
            var newest: [String: SyncJSON] = [:]
            for value in values { newest[Self.streamKey(value["record"] as? SyncJSON ?? [:])] = value }
            try lock.withLock {
                try checkQuota(values.reduce(0) { $0 + Int64(Self.canonical($1).utf8.count) * 4 })
                for value in values {
                    guard let record = value["record"] as? SyncJSON, let revision = long(value["revision"]) else { continue }
                    let heads = longs(newest[Self.streamKey(record)]?["heads"])
                    if record["kind"] as? String == "game" || heads.contains(revision) {
                        try files.write("remote-\(revision).json", json: value)
                    }
                }
                for (key, value) in newest { try files.write("heads-\(key).json", json: value) }
                cursor = previous
                try files.write("cursor.json", json: ["revision": cursor])
            }
        }
    }

    /// Drops what ordinary progress can never read again, so the journal stays small and each
    /// save stays fast. Runs under the network lock, after an exchange.
    ///
    /// An acknowledged progress operation goes once a newer one in its stream is acknowledged. The
    /// newest acknowledged one stays, as does every unsent one. A downloaded progress record goes
    /// once it is no longer a head. Files go in the order op, wire, ack, so an interrupted pass
    /// leaves at most an orphan the next pass removes. Game streams are never touched.
    private func compact() throws {
        guard integrityError == nil, let files else { return }
        let listed = files.names()
        var live = Set<String>()
        var newestAcknowledged: [String: String] = [:]
        var dropOperations: [String] = []
        var opFile: [String: String] = [:]
        for name in listed.filter({ $0.hasPrefix("op-") && $0.hasSuffix(".json") }).sorted() {
            guard let record = try files.json(name)?["record"] as? SyncJSON, let operation = record["operation"] as? String else { continue }
            opFile[operation] = name
            if record["kind"] as? String == "game" || !files.exists("ack-\(operation).json") { live.insert(operation); continue }
            if let older = newestAcknowledged.updateValue(operation, forKey: Self.streamKey(record)) { dropOperations.append(older) }
        }
        live.formUnion(newestAcknowledged.values)
        let dropRemote = try listed.filter { $0.hasPrefix("remote-") && $0.hasSuffix(".json") }.filter { name in
            guard let value = try files.json(name), let record = value["record"] as? SyncJSON else { return false }
            return record["kind"] as? String != "game" && !remoteHeads(record).contains(long(value["revision"]) ?? 0)
        }
        let orphans = listed.filter { name in
            guard (name.hasPrefix("ack-") || name.hasPrefix("wire-")), name.hasSuffix(".json") else { return false }
            let operation = String(name[name.index(after: name.firstIndex(of: "-")!)...].dropLast(5))
            return !live.contains(operation) && opFile[operation] == nil
        }
        let deletions = dropOperations.flatMap { [opFile[$0]!, "wire-\($0).json", "ack-\($0).json"] } + dropRemote + orphans
        // Small batches, so a large first pass never holds the journal lock for long.
        var index = 0
        while index < deletions.count {
            let batch = deletions[index..<min(index + 200, deletions.count)]
            lock.withLock { batch.forEach(files.remove) }
            index += 200
        }
    }
}

// MARK: Typed progress calls

nonisolated extension SyncOutbox {
    /// Queues one progress place. `readAt` is the device clock at the save, in milliseconds.
    @discardableResult
    func queueProgress(itemID: String, content: String, kind: String, device: String, locator: SyncLocator,
                       readAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) throws -> String {
        guard content.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
            throw SyncOutboxError("The content key must be a lower-case SHA-256.")
        }
        var locator = locator
        locator.readAt = readAt
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(locator)) as? SyncJSON ?? [:]
        return try queue(["itemId": itemID, "content": content, "kind": kind, "slot": "progress", "device": device, "locator": json])
    }

    /// The locator of a record, or nil when it has none or it does not decode.
    static func locator(of record: SyncJSON?) -> SyncLocator? {
        guard let locator = record?["locator"] as? SyncJSON, let data = try? JSONSerialization.data(withJSONObject: locator) else { return nil }
        return try? JSONDecoder().decode(SyncLocator.self, from: data)
    }
}
