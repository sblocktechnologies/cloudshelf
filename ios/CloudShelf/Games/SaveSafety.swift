import CryptoKit
import Foundation

// A port of Android's `SaveSafety.kt`: the per-game capture, restore and recovery engine.
// Its caller serialises every call. Nothing here changes an emulator's options.

/// Proof that this app made a file: where it is and which file system object it was.
nonisolated struct CreationEvidence: Codable, Equatable, Sendable {
    var path: String
    var name: String
    var device: UInt64 = 0
    var inode: UInt64 = 0
    /// Set by test trees only.
    var fixture: Bool?
}

/// The folders of one game's saves, as the engine sees them. `list` returns only the mapped
/// files of this game, never the whole folder. An adapter refuses ambiguous names.
nonisolated protocol SaveTree: AnyObject {
    func list() throws -> [SaveMapping]
    func allowedMappings() throws -> [SaveMapping]
    func read(_ path: String) throws -> Data?
    func replace(_ path: String, _ bytes: Data) throws
    func replaceReviewed(_ path: String, _ bytes: Data, expected: String?) throws
    /// Only the adapter can say which file it created. A missing receipt is not ownership.
    func replaceWithCreationEvidence(_ path: String, _ bytes: Data, expected: String?, created: (CreationEvidence) throws -> Void) throws
    func removeCreated(_ path: String, evidence: CreationEvidence, expected: String) throws
    func remove(_ path: String) throws
}

nonisolated extension SaveTree {
    func allowedMappings() throws -> [SaveMapping] { try list() }

    func replaceReviewed(_ path: String, _ bytes: Data, expected: String?) throws {
        try saveCheck(try read(path).map(SHA256.hex) == expected, "The target changed at the write boundary.")
        try replace(path, bytes)
    }

    func replaceWithCreationEvidence(_ path: String, _ bytes: Data, expected: String?, created: (CreationEvidence) throws -> Void) throws {
        try replaceReviewed(path, bytes, expected: expected)
    }

    func removeCreated(_ path: String, evidence: CreationEvidence, expected: String) throws {
        throw SaveSafetyError("This provider cannot verify creation ownership. The source was preserved; recovery remains unresolved.")
    }
}

nonisolated struct SaveCaptureResult: Sendable {
    let id: String
    let files: [CapturedSave]
    var hashes: [String: String] { Dictionary(files.map { ($0.mapping.path, $0.sha256) }, uniquingKeysWith: { a, _ in a }) }
}

nonisolated struct StableSaveCapture: Equatable, Sendable {
    let sealedAt: Int64
    let hashes: [String: String]
}

/// `session.json`: the launch that owns the game's saves and how it ended.
nonisolated struct SaveSession: Codable, Equatable, Sendable {
    var token: String
    var closed: Bool
    var closure: String?
    var baseline: [String: String]
    var sealedAt: Int64?
}

/// `capture-<id>.json`, written only after the second read agreed with the first.
nonisolated struct CaptureManifest: Codable, Equatable, Sendable {
    nonisolated struct File: Codable, Equatable, Sendable {
        var path: String
        var slot: String
        var role: String
        var hash: String
        var size: Int64
        var stateHash: String?
    }
    var files: [File]
}

/// `restore.json` and its copies: what a restore meant to write and how far it got.
nonisolated struct RestoreJournal: Codable, Equatable, Sendable {
    nonisolated struct Entry: Codable, Equatable, Sendable {
        var path: String
        var hash: String
        /// The file's hash before the restore, or nil when the restore made the file.
        var before: String?
        var creation: CreationEvidence?
    }
    var id: String
    var phase: String
    var index: Int?
    var entries: [Entry]
    var baseline: [String: String]
}

nonisolated struct RecoveryRecord: Codable, Sendable {
    var restore: String
    var files: [String: String]
}

nonisolated struct SaveSafety: Sendable {
    let files: SaveJournalFiles
    var maxBlobBytes = 64 << 20
    var maxCaptureBytes = 256 << 20

    static let sessionFile = "session.json"
    static let restoreFile = "restore.json"

    init(_ files: SaveJournalFiles, maxBlobBytes: Int = 64 << 20, maxCaptureBytes: Int = 256 << 20) {
        self.files = files
        self.maxBlobBytes = maxBlobBytes
        self.maxCaptureBytes = maxCaptureBytes
    }

    private func session() throws -> SaveSession? { try files.verified(Self.sessionFile) }
    func journal() throws -> RestoreJournal? { try files.verified(Self.restoreFile) }

    /// True while a restore is neither complete nor recovered. A journal that cannot be read blocks too.
    func launchBlocked() -> Bool {
        do {
            guard let journal = try journal() else { return false }
            return journal.phase != "complete" && journal.phase != "recovered"
        } catch { return true }
    }

    func sessionToken() throws -> String? { try session()?.token }
    func needsCloseConfirmation() throws -> Bool { try session()?.closed != true }

    @discardableResult
    func recordLaunchBaseline(_ tree: any SaveTree) throws -> String { try recordLaunchBaseline(try hashes(tree)) }

    @discardableResult
    func recordLaunchBaseline(_ baseline: [String: String]) throws -> String {
        try saveCheck(!launchBlocked(), "Recover the interrupted save restore before launch.")
        try saveCheck(try !needsCloseConfirmation() || sessionToken() == nil, "Confirm that the previous content closed normally first.")
        try saveCheck(Self.validBaseline(baseline))
        let token = SaveHash.newID()
        try files.writeVerified(Self.sessionFile, SaveSession(token: token, closed: false, closure: nil, baseline: baseline, sealedAt: nil))
        return token
    }

    private static func validBaseline(_ baseline: [String: String]) -> Bool {
        baseline.count <= 256 && baseline.allSatisfy { SaveMappings.isSafe($0.key) && SaveHash.isHex64($0.value) }
    }

    func confirmClosed(_ token: String, normalContentCloseConfirmed: Bool) throws {
        try saveCheck(normalContentCloseConfirmed, "Close content normally in RetroArch first.")
        try closeSession(token, reason: "normal-close", baseline: nil)
    }

    /// A stable, fully hashed capture after the emulator left the screen seals the session, even
    /// when the system ended the emulator instead of the player quitting it.
    func sealBackgroundCapture(_ token: String, baseline: [String: String]) throws {
        try closeSession(token, reason: "stable-background-capture", baseline: baseline)
    }

    func sealStableCapture(_ token: String, baseline: [String: String]) throws {
        try closeSession(token, reason: "stable-capture", baseline: baseline)
    }

    func stableCapture() throws -> StableSaveCapture? {
        guard let session = try session(), session.closed, session.closure?.hasPrefix("stable-") == true,
              let sealedAt = session.sealedAt, sealedAt > 0 else { return nil }
        return StableSaveCapture(sealedAt: sealedAt, hashes: session.baseline)
    }

    private func closeSession(_ token: String, reason: String, baseline: [String: String]?) throws {
        guard var session = try session() else { throw SaveSafetyError("No launch baseline is recorded.") }
        try saveCheck(session.token == token, "A different launch owns this session.")
        if let baseline {
            try saveCheck(Self.validBaseline(baseline))
            session.baseline = baseline
            session.sealedAt = Int64(Date().timeIntervalSince1970 * 1000)
        }
        session.closed = true
        session.closure = reason
        try files.writeVerified(Self.sessionFile, session)
    }

    private func requireClosed() throws {
        try saveCheck(try !needsCloseConfirmation(), "Returning to CloudShelf does not prove that content closed. Confirm normal content close first.")
    }

    private func mappings(_ tree: any SaveTree) throws -> [SaveMapping] {
        let values = try tree.list().sorted { $0.path < $1.path }
        try saveCheck(values.count <= 256 && values.allSatisfy { SaveMappings.isSafe($0.path) })
        try saveCheck(Set(values.map { $0.path.lowercased() }).count == values.count, "Ambiguous save names.")
        return values
    }

    private func bytes(_ tree: any SaveTree, _ path: String) throws -> Data? {
        try saveCheck(SaveMappings.isSafe(path))
        guard let data = try tree.read(path) else { return nil }
        try saveCheck(data.count <= maxBlobBytes, "Save exceeds the configured size limit. No saves were removed.")
        return data
    }

    private func hashes(_ tree: any SaveTree, _ mappings: [SaveMapping]) throws -> [String: String] {
        var result: [String: String] = [:]
        for mapping in mappings {
            guard let data = try bytes(tree, mapping.path) else { throw SaveSafetyError("Save disappeared during capture.") }
            result[mapping.path] = SHA256.hex(data)
        }
        return result
    }

    func hashes(_ tree: any SaveTree) throws -> [String: String] { try hashes(tree, try mappings(tree)) }

    private func blob(_ hash: String) throws -> Data {
        guard let data = try files.read(hash, limit: maxBlobBytes) else { throw SaveSafetyError("A staged save is missing.") }
        return data
    }

    func capture(_ tree: any SaveTree, id: String = SaveHash.newID()) throws -> SaveCaptureResult {
        try captureStable(tree, id: id, requireNormalClose: true)
    }

    /// An emulator that left the screen can be copied without claiming it closed normally.
    /// The second read still refuses a file the emulator was writing.
    func captureBackgrounded(_ tree: any SaveTree, id: String = SaveHash.newID()) throws -> SaveCaptureResult {
        try captureStable(tree, id: id, requireNormalClose: false)
    }

    private func captureStable(_ tree: any SaveTree, id: String, requireNormalClose: Bool) throws -> SaveCaptureResult {
        try saveCheck(SaveHash.isCanonicalUUID(id))
        try saveCheck(!files.exists("capture-\(id).json"), "A capture ID cannot be reused.")
        if requireNormalClose { try requireClosed() }
        try saveCheck(!launchBlocked())
        let beforeMappings = try mappings(tree)
        var snapshot: [String: Data] = [:]
        var total = 0
        for mapping in beforeMappings {
            guard let data = try bytes(tree, mapping.path) else { throw SaveSafetyError("Save disappeared during capture.") }
            total += data.count
            try saveCheck(total <= maxCaptureBytes, "Capture storage limit reached. All source saves remain unchanged.")
            snapshot[mapping.path] = data
        }
        let before = snapshot.mapValues(SHA256.hex)
        var captured: [CapturedSave] = []
        let baseline = try session()?.baseline
        for mapping in beforeMappings {
            // An old picture beside a state that changed since launch is left out.
            if mapping.role == .thumbnail, let state = mapping.statePath,
               baseline?[state] != before[state], baseline?[mapping.path] == before[mapping.path] { continue }
            let data = snapshot[mapping.path]!
            let hash = before[mapping.path]!
            if files.exists(hash) {
                try saveCheck(SHA256.hex(try blob(hash)) == hash, "Staged save is corrupt.")
            } else {
                try files.write(hash, data)
            }
            var stateHash: String?
            if let state = mapping.statePath {
                guard let found = before[state] else { throw SaveSafetyError("Thumbnail has no matching state.") }
                stateHash = found
            }
            captured.append(CapturedSave(mapping: mapping, sha256: hash, size: Int64(data.count), stateSha256: stateHash))
        }
        let afterMappings = try mappings(tree)
        try saveCheck(try beforeMappings == afterMappings && before == hashes(tree, afterMappings), "Save files changed during capture. Nothing was queued.")
        let manifest = CaptureManifest(files: captured.map {
            .init(path: $0.mapping.path, slot: $0.mapping.slot, role: $0.mapping.role.rawValue, hash: $0.sha256, size: $0.size, stateHash: $0.stateSha256)
        })
        try files.writeVerified("capture-\(id).json", manifest)
        return SaveCaptureResult(id: id, files: captured)
    }

    static func backupName(_ id: String, _ path: String) -> String { "backup-\(id)-\(SHA256.hex(Data(path.utf8)))" }

    /// Writes only the selected files, never a state's old battery companion, after backing up
    /// every mapped file. The backups are kept after launch and normal close.
    func restore(_ tree: any SaveTree, selected: [CapturedSave], expectedLocal: [String: String], compatibilityVerified: Bool) throws {
        try requireClosed()
        try saveCheck(!launchBlocked())
        try saveCheck(compatibilityVerified, "Core/package/content compatibility is not verified.")
        try saveCheck(!selected.isEmpty && selected.count <= 256)
        try saveCheck(selected.allSatisfy { $0.size >= 0 && $0.size <= Int64(maxBlobBytes) } && selected.reduce(0) { $0 + $1.size } <= Int64(maxCaptureBytes))
        try saveCheck(Set(selected.map { $0.mapping.path.lowercased() }).count == selected.count)
        let allowed = try tree.allowedMappings()
        try saveCheck(allowed.allSatisfy { SaveMappings.isSafe($0.path) } && Set(allowed.map { $0.path.lowercased() }).count == allowed.count)
        let known = Dictionary(allowed.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        try saveCheck(selected.allSatisfy { SaveMappings.isSafe($0.mapping.path) && known[$0.mapping.path] == $0.mapping },
                      "Restore targets must be explicitly mapped local files.")
        try saveCheck(try hashes(tree) == expectedLocal, "Local saves changed. Keep both versions and review again.")
        let backupId = SaveHash.newID()
        var total = 0
        for (path, hash) in expectedLocal.sorted(by: { $0.key < $1.key }) {
            guard let data = try bytes(tree, path) else { throw SaveSafetyError("Local save disappeared.") }
            try saveCheck(SHA256.hex(data) == hash)
            total += data.count
            try saveCheck(total <= maxCaptureBytes)
            try files.write(Self.backupName(backupId, path), data)
        }
        var entries: [RestoreJournal.Entry] = []
        for file in selected {
            let data = try blob(file.sha256)
            try saveCheck(Int64(data.count) == file.size && SHA256.hex(data) == file.sha256, "Downloaded state failed verification.")
            entries.append(.init(path: file.mapping.path, hash: file.sha256, before: expectedLocal[file.mapping.path], creation: nil))
        }
        var journal = RestoreJournal(id: backupId, phase: "prepared", index: nil, entries: entries, baseline: expectedLocal)
        try files.writeVerified(Self.restoreFile, journal)
        try saveCheck(try hashes(tree) == expectedLocal, "Local saves changed before replacement. Recovery review is required.")
        var expected = expectedLocal
        for index in entries.indices {
            try requireClosed()
            try saveCheck(try hashes(tree) == expected, "A local file changed. Recovery review is required.")
            let path = entries[index].path
            let hash = entries[index].hash
            journal.phase = "writing"
            journal.index = index
            try files.writeVerified(Self.restoreFile, journal)
            let data = try blob(hash)
            try saveCheck(SHA256.hex(data) == hash)
            // A replacement that fails part way leaves this journal in place, and launch stays blocked.
            let before = expected[path]
            try tree.replaceWithCreationEvidence(path, data, expected: before) { evidence in
                try saveCheck(before == nil)
                journal.entries[index].creation = evidence
                try files.writeVerified(Self.restoreFile, journal)
            }
            try saveCheck(try bytes(tree, path).map(SHA256.hex) == hash, "Partial restore. Recover before launch.")
            expected[path] = hash
        }
        try saveCheck(try hashes(tree) == expected)
        journal.phase = "complete"
        try files.writeVerified("restore-\(backupId).json", journal)
        try files.writeVerified(Self.restoreFile, journal)
    }

    /// Recovery is explicit: the player has seen the current hashes and agreed. A partial file
    /// nobody expected is kept first and never overwritten silently.
    func recover(_ tree: any SaveTree, userReviewedCurrent: [String: String], undoCompleted: Bool = false) throws {
        try requireClosed()
        guard var journal = try journal() else { throw SaveSafetyError("Recovery journal is missing.") }
        try saveCheck(launchBlocked() || undoCompleted && journal.phase == "complete")
        let id = journal.id
        try saveCheck(try hashes(tree) == userReviewedCurrent, "Local saves changed since recovery review.")
        // Agreeing to recover is not agreeing to throw another version away.
        for (path, hash) in userReviewedCurrent.sorted(by: { $0.key < $1.key }) {
            guard let data = try bytes(tree, path) else { throw SaveSafetyError("Recovery source disappeared.") }
            try saveCheck(SHA256.hex(data) == hash, "Local saves changed during recovery backup.")
            if !files.exists(hash) { try files.write(hash, data) }
            try saveCheck(SHA256.hex(try blob(hash)) == hash)
        }
        try files.writeVerified("recovery-\(SaveHash.newID()).json", RecoveryRecord(restore: id, files: userReviewedCurrent))
        journal.phase = "recovering"
        try files.writeVerified(Self.restoreFile, journal)
        var expected = userReviewedCurrent
        for entry in journal.entries {
            let path = entry.path
            try saveCheck(try hashes(tree) == expected)
            guard let original = entry.before, !original.isEmpty else {
                // That the file was absent before does not prove this app made it.
                guard let creation = entry.creation else {
                    throw SaveSafetyError("Creation ownership is unverified. Source files were preserved; recovery remains unresolved.")
                }
                let name = path.split(separator: "/", maxSplits: 1).last.map(String.init) ?? path
                try saveCheck(creation.path == path && creation.name == name,
                              "The provider renamed the created file. Source files were preserved; recovery remains unresolved.")
                if let current = expected[path] { try tree.removeCreated(path, evidence: creation, expected: current) }
                expected[path] = nil
                try saveCheck(try hashes(tree) == expected)
                continue
            }
            guard let backup = try files.read(Self.backupName(id, path), limit: maxBlobBytes) else {
                throw SaveSafetyError("Recovery backup is corrupt. No replacement was made.")
            }
            try saveCheck(SHA256.hex(backup) == original, "Recovery backup is corrupt. No replacement was made.")
            if expected[path] != original { try tree.replaceReviewed(path, backup, expected: expected[path]) }
            try saveCheck(try bytes(tree, path).map(SHA256.hex) == original)
            expected[path] = original
        }
        try saveCheck(try hashes(tree) == expected)
        journal.phase = "recovered"
        try files.writeVerified("restore-\(id).json", journal)
        try files.writeVerified(Self.restoreFile, journal)
    }
}
