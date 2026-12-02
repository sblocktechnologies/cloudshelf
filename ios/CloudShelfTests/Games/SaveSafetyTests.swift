import CryptoKit
import Foundation
import Testing
@testable import CloudShelf

// Ports of Android's SaveSafetyTest and CreationOwnershipTest. All bytes are fixtures.

nonisolated func saveSha(_ text: String) -> String { SHA256.hex(Data(text.utf8)) }

nonisolated func saveTempDirectory(_ name: String) -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Expects a safety refusal.
nonisolated func expectRefused(_ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation, _ body: () throws -> Void) {
    #expect(throws: SaveSafetyError.self, comment, sourceLocation: sourceLocation) { try body() }
}

/// A save folder in memory, as the Kotlin tests' `Tree`.
nonisolated final class DiscoveringTree: SaveTree {
    var data: [String: Data] = [
        "mGBA/Game.state.auto": Data("auto".utf8), "mGBA/Game.state": Data("manual".utf8), "mGBA/Game.state1": Data("one".utf8),
        "mGBA/Game.state99": Data("ninety-nine".utf8), "mGBA/Game.srm": Data("battery".utf8), "mGBA/Game.rtc": Data("clock".utf8),
        "mGBA/Game.state.auto.png": Data("thumbnail".utf8),
    ]
    var failReplace = false
    var extraTargets: [SaveMapping] = []
    var reads = 0
    var onRead: (() -> Void)?

    func list() throws -> [SaveMapping] { SaveMappings.discover(paths: Array(data.keys), folder: "mGBA", basename: "Game") }
    func allowedMappings() throws -> [SaveMapping] {
        var all = try list()
        for target in extraTargets where !all.contains(target) { all.append(target) }
        return all
    }
    func read(_ path: String) throws -> Data? { reads += 1; onRead?(); return data[path] }
    func replace(_ path: String, _ bytes: Data) throws {
        data[path] = failReplace ? Data("partial".utf8) : bytes
        if failReplace { throw SaveSafetyError("Provider interrupted") }
    }
    func replaceWithCreationEvidence(_ path: String, _ bytes: Data, expected: String?, created: (CreationEvidence) throws -> Void) throws {
        try saveCheck(data[path].map(SHA256.hex) == expected)
        if expected == nil {
            data[path] = Data()
            try created(CreationEvidence(path: path, name: String(path.split(separator: "/", maxSplits: 1).last!), fixture: true))
        }
        try replace(path, bytes)
    }
    func removeCreated(_ path: String, evidence: CreationEvidence, expected: String) throws {
        try saveCheck(evidence.fixture == true && data[path].map(SHA256.hex) == expected)
        data[path] = nil
    }
    func remove(_ path: String) throws { throw SaveSafetyError("Creation evidence required") }
}

@Suite struct SaveSafetyTests {
    private func closed(_ engine: SaveSafety, _ tree: any SaveTree) throws {
        try engine.confirmClosed(try engine.recordLaunchBaseline(tree), normalContentCloseConfirmed: true)
    }

    @Test func allSlotsAndRolesRemainDistinct() throws {
        let tree = DiscoveringTree()
        let engine = SaveSafety(try SaveJournalFiles(saveTempDirectory("save")))
        try closed(engine, tree)
        let capture = try engine.capture(tree)
        #expect(capture.files.count == 7)
        #expect(Set(capture.files.map(\.mapping.slot)) == ["auto", "manual", "number-1", "number-99", "battery-srm", "rtc"])
        #expect(capture.files.first { $0.mapping.slot == "auto" && $0.mapping.role == .state }?.sha256 == capture.files.first { $0.mapping.role == .thumbnail }?.stateSha256)
        tree.data["mGBA/Game.state.auto.png"] = nil
        #expect(try !engine.capture(tree).files.contains { $0.mapping.role == .thumbnail })
    }

    @Test func returnDoesNotProveCloseAndStalePreviewIsNotUsed() throws {
        let tree = DiscoveringTree()
        let dir = saveTempDirectory("save")
        let engine = SaveSafety(try SaveJournalFiles(dir))
        let token = try engine.recordLaunchBaseline(tree)
        expectRefused { _ = try SaveSafety(try SaveJournalFiles(dir)).capture(tree) }
        tree.data["mGBA/Game.state.auto"] = Data("new state".utf8)
        try engine.confirmClosed(token, normalContentCloseConfirmed: true)
        #expect(try !engine.capture(tree).files.contains { $0.mapping.role == .thumbnail })
    }

    @Test func backgroundCaptureRetainsStableFilesWithoutClaimingNormalClosure() throws {
        let tree = DiscoveringTree()
        let dir = saveTempDirectory("save")
        let files = try SaveJournalFiles(dir)
        let engine = SaveSafety(files)
        let token = try engine.recordLaunchBaseline(tree)
        expectRefused { _ = try engine.capture(tree) }
        let capture = try engine.captureBackgrounded(tree)
        try engine.sealBackgroundCapture(token, baseline: capture.hashes)
        #expect(try !engine.needsCloseConfirmation())
        let session: SaveSession? = try files.verified("session.json")
        #expect(session?.closure == "stable-background-capture")
        #expect(try engine.stableCapture()?.hashes == capture.hashes)
        #expect(capture.files.count == 7)
        let auto = capture.files.first { $0.mapping.slot == "auto" && $0.mapping.role == .state }!
        #expect(try Data(contentsOf: dir.appendingPathComponent(auto.sha256)) == Data("auto".utf8))
    }

    @Test func changingFilesDoNotPublishCapture() throws {
        let tree = DiscoveringTree()
        let dir = saveTempDirectory("save")
        let engine = SaveSafety(try SaveJournalFiles(dir))
        try closed(engine, tree)
        tree.onRead = { if tree.reads % 3 == 0 { tree.data["mGBA/Game.state.auto"] = Data("\(tree.reads)".utf8) } }
        expectRefused { _ = try engine.capture(tree) }
        #expect(try !FileManager.default.contentsOfDirectory(atPath: dir.path).contains { $0.hasPrefix("capture-") })
    }

    @Test func stagedRestoreRoundTripProtectsBatteryAndRecoversPartialWriteAfterRestart() throws {
        let tree = DiscoveringTree()
        let dir = saveTempDirectory("save")
        let engine = SaveSafety(try SaveJournalFiles(dir))
        try closed(engine, tree)
        let original = try engine.capture(tree).files.filter { $0.mapping.role == .state }
        tree.data["mGBA/Game.state.auto"] = Data("newer local".utf8)
        tree.data["mGBA/Game.srm"] = Data("newer battery".utf8)
        let expected = try engine.hashes(tree)
        tree.failReplace = true
        expectRefused { try engine.restore(tree, selected: original, expectedLocal: expected, compatibilityVerified: true) }
        #expect(engine.launchBlocked())
        let restarted = SaveSafety(try SaveJournalFiles(dir))
        expectRefused { _ = try restarted.recordLaunchBaseline(tree) }
        tree.failReplace = false
        try restarted.recover(tree, userReviewedCurrent: try restarted.hashes(tree))
        #expect(!restarted.launchBlocked())
        #expect(try restarted.hashes(tree) == expected)
        try restarted.restore(tree, selected: original, expectedLocal: expected, compatibilityVerified: true)
        #expect(tree.data["mGBA/Game.state.auto"] == Data("auto".utf8))
        #expect(tree.data["mGBA/Game.srm"] == Data("newer battery".utf8))
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(names.contains { $0.hasPrefix("backup-") && (try? Data(contentsOf: dir.appendingPathComponent($0))) == Data("newer battery".utf8) })
    }

    @Test func newExplicitTargetCanRecoverWithoutDeletingOtherSlotsAndJournalCorruptionBlocksLaunch() throws {
        let tree = DiscoveringTree()
        let dir = saveTempDirectory("save")
        let files = try SaveJournalFiles(dir)
        let engine = SaveSafety(files)
        try closed(engine, tree)
        let original = try engine.capture(tree).files.first { $0.mapping.role == .state }!
        let target = SaveMapping(path: "mGBA/Game.state5", slot: "number-5", role: .state)
        tree.extraTargets = [target]
        let selected = CapturedSave(mapping: target, sha256: original.sha256, size: original.size)
        let before = try engine.hashes(tree)
        tree.failReplace = true
        expectRefused { try engine.restore(tree, selected: [selected], expectedLocal: before, compatibilityVerified: true) }
        tree.failReplace = false
        try engine.recover(tree, userReviewedCurrent: try engine.hashes(tree))
        #expect(try engine.hashes(tree) == before)
        #expect(try Data(contentsOf: dir.appendingPathComponent(saveSha("partial"))) == Data("partial".utf8))
        try engine.restore(tree, selected: [selected], expectedLocal: before, compatibilityVerified: true)
        let journal = dir.appendingPathComponent("restore.json")
        try String(decoding: Data(contentsOf: journal), as: UTF8.self).replacingOccurrences(of: "complete", with: "writing").write(to: journal, atomically: true, encoding: .utf8)
        #expect(engine.launchBlocked())
        expectRefused { _ = try engine.recordLaunchBaseline(tree) }
        #expect(tree.data.count == before.count + 1)
    }

    @Test func lastMomentChangeAndCorruptionBlockRestore() throws {
        let tree = DiscoveringTree()
        let files = try SaveJournalFiles(saveTempDirectory("save"))
        let engine = SaveSafety(files)
        try closed(engine, tree)
        let captured = try engine.capture(tree).files.filter { $0.mapping.role == .state }
        let before = try engine.hashes(tree)
        tree.data["mGBA/Game.state1"] = Data("external change".utf8)
        expectRefused { try engine.restore(tree, selected: captured, expectedLocal: before, compatibilityVerified: true) }
        try files.write(captured[0].sha256, Data("corrupt".utf8))
        expectRefused { try engine.restore(tree, selected: captured, expectedLocal: try engine.hashes(tree), compatibilityVerified: true) }
        #expect(tree.data["mGBA/Game.state1"] == Data("external change".utf8))
    }

    @Test func quotaFailureDoesNotPruneSourceOrPublish() throws {
        let dir = saveTempDirectory("save")
        let tree = DiscoveringTree()
        let engine = SaveSafety(try SaveJournalFiles(dir, maxBytes: 8192), maxCaptureBytes: 1)
        try closed(engine, tree)
        let before = try engine.hashes(tree)
        expectRefused { _ = try engine.capture(tree) }
        #expect(try engine.hashes(tree) == before)
        #expect(try !FileManager.default.contentsOfDirectory(atPath: dir.path).contains { $0.hasPrefix("capture-") })
    }

    @Test func unsafeNamesAndContentCoreChangesAreRejected() {
        for path in ["../save", "/save", "CON.srm", "a\\b", "a:b", "a//b", "x. ", "a?b"] { #expect(!SaveMappings.isSafe(path), "\(path)") }
        let cue = ContentIdentity.Part(role: "primary", ordinal: 0, path: "game.cue", size: 3, sha256: saveSha("cue"))
        let bin = ContentIdentity.Part(role: "disc-data", ordinal: 1, path: "game.bin", size: 3, sha256: saveSha("bin"))
        #expect(ContentIdentity.v1([cue, bin]) == "1f16b0c524b2f0a82fee19b995da6679405499adaf711fd68bb2ee7f51716fe7")
        #expect(ContentIdentity.v1([cue, bin]) == ContentIdentity.v1([bin, cue]))
        let core = SaveCompatibility(platform: "gba", disc: "disc1", package: "com.retroarch", packageVersion: "1.22.2", core: "mgba", coreVersion: "0.10", coreBuild: "buildhash", architecture: "arm64")
        var other = core
        other.coreVersion = "0.11"
        #expect(core.verified(for: core) && !core.verified(for: other))
        other.coreVersion = "unknown"
        #expect(!other.verified(for: other))
    }
}

/// A tree whose provider can refuse, lose its receipt, rename or stop part way (`CreationOwnershipTest`).
private nonisolated final class CreatingTree: SaveTree {
    let mode: String
    let mapping = SaveMapping(path: "states/game.state99", slot: "number-99", role: .state)
    var data: [String: Data] = [:]
    var identity: UInt64 = 1
    init(_ mode: String) { self.mode = mode }

    func allowedMappings() throws -> [SaveMapping] { [mapping] }
    func list() throws -> [SaveMapping] { data[mapping.path] == nil ? [] : [mapping] }
    func read(_ path: String) throws -> Data? { data[path] }
    func replace(_ path: String, _ bytes: Data) throws { throw SaveSafetyError("Use creation evidence") }
    func replaceWithCreationEvidence(_ path: String, _ bytes: Data, expected: String?, created: (CreationEvidence) throws -> Void) throws {
        try saveCheck(expected == nil)
        try saveCheck(mode != "refused")
        let name = mode == "renamed" ? "game (1).state99" : String(path.split(separator: "/", maxSplits: 1).last!)
        data["states/\(name)"] = Data()
        try saveCheck(mode != "lost-ack", "Interrupted after provider creation, before durable receipt")
        try created(CreationEvidence(path: path, name: name, inode: identity))
        try saveCheck(mode != "partial" && mode != "renamed", "Interrupted after durable creation receipt")
        data[path] = bytes
    }
    func removeCreated(_ path: String, evidence: CreationEvidence, expected: String) throws {
        try saveCheck(evidence.inode == identity, "External replacement is not the created object")
        try saveCheck(data[path].map(SHA256.hex) == expected)
        data[path] = nil
    }
    func remove(_ path: String) throws { throw SaveSafetyError("Unverified deletion forbidden") }
}

@Suite struct CreationOwnershipTests {
    private func scenario(_ mode: String, external: Bool = false, unresolved: Bool) throws {
        let root = saveTempDirectory("creation")
        let store = try SaveJournalFiles(root)
        let tree = CreatingTree(mode)
        let engine = SaveSafety(store)
        try engine.confirmClosed(try engine.recordLaunchBaseline(tree), normalContentCloseConfirmed: true)
        let bytes = Data("restored".utf8)
        try store.write(SHA256.hex(bytes), bytes)
        let selected = [CapturedSave(mapping: tree.mapping, sha256: SHA256.hex(bytes), size: Int64(bytes.count))]
        if mode == "complete" {
            try engine.restore(tree, selected: selected, expectedLocal: [:], compatibilityVerified: true)
        } else {
            expectRefused { try engine.restore(tree, selected: selected, expectedLocal: [:], compatibilityVerified: true) }
        }
        if external {
            tree.identity = 2
            tree.data[tree.mapping.path] = Data("external-save".utf8)
        }
        let before = tree.data
        let restarted = SaveSafety(try SaveJournalFiles(root))
        if unresolved {
            expectRefused { try restarted.recover(tree, userReviewedCurrent: try restarted.hashes(tree), undoCompleted: true) }
            #expect(restarted.launchBlocked())
            #expect(tree.data == before)
            if external { #expect(store.exists(saveSha("external-save"))) }
        } else {
            try restarted.recover(tree, userReviewedCurrent: try restarted.hashes(tree), undoCompleted: true)
            #expect(!restarted.launchBlocked())
            #expect(tree.data.isEmpty)
        }
    }

    @Test func refusalBeforeCreationCannotAuthorizeExternalDeletion() throws { try scenario("refused", external: true, unresolved: true) }
    @Test func lostCreationAcknowledgmentPreservesUncertainTarget() throws { try scenario("lost-ack", unresolved: true) }
    @Test func lostAcknowledgmentThenExternalCreationRemainsUnresolved() throws { try scenario("lost-ack", external: true, unresolved: true) }
    @Test func renamedProviderObjectIsPreservedAndRecoveryStaysVisible() throws { try scenario("renamed", unresolved: true) }
    @Test func acknowledgedPartialCreationCanBeRemovedAfterRestart() throws { try scenario("partial", unresolved: false) }
    @Test func completedCreationCanBeUndone() throws { try scenario("complete", unresolved: false) }
    @Test func externalReplacementEvenAfterAcknowledgedCreationIsPreserved() throws { try scenario("complete", external: true, unresolved: true) }
}
