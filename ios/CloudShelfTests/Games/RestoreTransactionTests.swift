import CryptoKit
import Foundation
import Testing
@testable import CloudShelf

// Ports of Android's GameRestoreTransactionTest, RestoreAfterPartialUndoTest and
// IndependentRestoreReviewTest. They run with the build check on, as Android has it, so the
// ported rules are the ones tested. The last suite covers the iOS setting.

/// A fixed set of mapped files in memory. A write can be interrupted or refused.
nonisolated final class FixedTree: SaveTree {
    let mappings: [SaveMapping]
    var data: [String: Data]
    var writes = 0
    var interrupt = false
    var rejectBeforeWrite = false
    /// True lists only the files that exist, with every mapping still allowed.
    var listsExistingOnly = false

    init(_ files: [(SaveMapping, String)]) {
        mappings = files.map(\.0)
        data = Dictionary(uniqueKeysWithValues: files.map { ($0.0.path, Data($0.1.utf8)) })
    }

    func list() throws -> [SaveMapping] { listsExistingOnly ? mappings.filter { data[$0.path] != nil } : mappings }
    func allowedMappings() throws -> [SaveMapping] { mappings }
    func read(_ path: String) throws -> Data? { data[path] }
    func replace(_ path: String, _ bytes: Data) throws {
        try saveCheck(!rejectBeforeWrite, "Provider refused before creating or replacing a file")
        writes += 1
        data[path] = interrupt ? Data("partial".utf8) : bytes
        try saveCheck(!interrupt, "Injected provider interruption")
    }
    func remove(_ path: String) throws { data[path] = nil }
    func text(_ path: String) -> String? { data[path].map { String(decoding: $0, as: UTF8.self) } }
}

private let stateMapping = SaveMapping(path: "states/game.state.auto", slot: "auto", role: .state)

final class RestoreFixture {
    let root = saveTempDirectory("restore")
    let global: SaveJournalFiles
    let store: SaveJournalFiles
    let key = saveSha("binding")
    let tree: FixedTree
    let engine: SaveSafety
    let identity: RestoreIdentity
    let verifiesBuild: Bool

    init(_ files: [(SaveMapping, String)], platform: String = "gba", verifiesBuild: Bool = true, identity: RestoreIdentity? = nil) throws {
        global = try SaveJournalFiles(root.appendingPathComponent("global"))
        store = try SaveJournalFiles(root.appendingPathComponent("game"))
        tree = FixedTree(files)
        engine = SaveSafety(store)
        self.verifiesBuild = verifiesBuild
        self.identity = identity ?? RestoreIdentity(content: saveSha("complete-package"), compatibility: SaveCompatibility(
            platform: platform, disc: "disc", package: "package", packageVersion: "apk-hash", core: "core", coreVersion: "binary-hash",
            coreBuild: saveSha("core-binary"), architecture: "arm64-v8a"))
        try engine.confirmClosed(try engine.recordLaunchBaseline(tree), normalContentCloseConfirmed: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// A new transaction each time, as after a restart.
    func tx() throws -> GameRestoreTransaction { try GameRestoreTransaction(global: global, store: store, key: key, verifiesBuild: verifiesBuild) }

    func prepare(_ target: SaveMapping, _ value: String, identity: RestoreIdentity? = nil) throws -> String {
        let bytes = Data(value.utf8)
        try store.write(SHA256.hex(bytes), bytes)
        let who = identity ?? self.identity
        return try tx().prepare(tree, selected: [CapturedSave(mapping: target, sha256: SHA256.hex(bytes), size: Int64(bytes.count))], source: who, current: who)
    }

    func apply(_ id: String) throws { try tx().apply(id, tree, current: identity) }
    func undo() throws { try tx().recover(tree, reviewedCurrent: try engine.hashes(tree), undoCompleted: true) }
    func journal(_ id: String) throws -> RestoreJournal { try #require(try store.verified("restore-journal-\(id).json", as: RestoreJournal.self)) }
    func plan(_ id: String) throws -> RestoreReview { try #require(try store.verified("review-\(id).json", as: RestoreReview.self)) }
    func current() throws -> RestoreJournal { try #require(try store.verified("restore.json", as: RestoreJournal.self)) }
    func gate(_ id: String) throws { try global.writeVerified("restore-gate.json", RestoreGateFile(key: key, review: id, phase: "prepared")) }
    func pending() throws -> RestoreGateFile? { try GameRestoreTransaction.pending(global) }
    func otherCore() -> RestoreIdentity {
        var changed = identity
        changed.compatibility.coreVersion = "binary-sha256:" + saveSha("other-core")
        return changed
    }
}

@Suite struct GameRestoreTransactionTests {
    private func fixture() throws -> RestoreFixture {
        try RestoreFixture([(stateMapping, "before"), (SaveMapping(path: "saves/game.srm", slot: "battery-srm", role: .battery), "battery")])
    }

    @Test func unknownCoreAndChangedLocalBytesCannotAuthorizeAWrite() throws {
        let f = try fixture()
        var unknown = f.identity
        unknown.compatibility.coreVersion = "unknown"
        let bytes = Data("after".utf8)
        try f.store.write(SHA256.hex(bytes), bytes)
        let selected = [CapturedSave(mapping: stateMapping, sha256: SHA256.hex(bytes), size: Int64(bytes.count))]
        expectRefused { _ = try f.tx().prepare(f.tree, selected: selected, source: unknown, current: f.identity) }
        let review = try f.prepare(stateMapping, "after")
        f.tree.data[stateMapping.path] = Data("newer".utf8)
        expectRefused { try f.apply(review) }
        #expect(f.tree.writes == 0)
        #expect(try f.pending() == nil)
    }

    @Test func completedRestoreIsIdempotentAndUndoKeepsNewerBatteryBytes() throws {
        let f = try fixture()
        let review = try f.prepare(stateMapping, "after")
        try f.apply(review)
        try f.apply(review)
        #expect(f.tree.writes == 1)
        #expect(f.tree.text(stateMapping.path) == "after")
        f.tree.data["saves/game.srm"] = Data("newer-battery".utf8)
        try f.undo()
        #expect(f.tree.text(stateMapping.path) == "before")
        #expect(f.tree.text("saves/game.srm") == "newer-battery")
        #expect(f.store.exists(saveSha("newer-battery")) && f.store.exists(saveSha("after")))
        #expect(try f.tx().protectedIdentity() == nil)
        #expect(try f.pending() == nil)
    }

    @Test func interruptedWriteKeepsGlobalGateAndRestartRecoveryIsRepeatable() throws {
        let f = try fixture()
        let review = try f.prepare(stateMapping, "after")
        f.tree.interrupt = true
        expectRefused { try f.apply(review) }
        #expect(try f.pending() != nil)
        expectRefused { try GameRestoreTransaction.requireClear(f.global) }
        f.tree.interrupt = false
        // The inner recovery committed and the outer acknowledgment did not.
        try SaveSafety(f.store).recover(f.tree, userReviewedCurrent: try f.engine.hashes(f.tree))
        try f.undo()
        #expect(f.tree.text(stateMapping.path) == "before")
        #expect(f.store.exists(saveSha("partial")))
        #expect(try f.pending() == nil)
    }

    @Test func completedInnerWriteWithLostOuterAcknowledgmentCanBeRecovered() throws {
        let f = try fixture()
        let review = try f.prepare(stateMapping, "after")
        try f.apply(review)
        try f.gate(review)
        try f.undo()
        #expect(f.tree.text(stateMapping.path) == "before")
        #expect(try f.pending() == nil)
    }

    @Test func completedUndoThatIsInterruptedBlocksLaunchAndRetainsPartialBytes() throws {
        let f = try fixture()
        let review = try f.prepare(stateMapping, "after")
        try f.apply(review)
        f.tree.interrupt = true
        expectRefused { try f.undo() }
        #expect(try f.pending() != nil)
        #expect(f.engine.launchBlocked())
        f.tree.interrupt = false
        try f.undo()
        #expect(f.tree.text(stateMapping.path) == "before")
        #expect(f.store.exists(saveSha("partial")))
    }

    @Test func successiveRestoresCanBeUndoneInOrderWithoutDroppingEarlierProtection() throws {
        let f = try fixture()
        try f.apply(try f.prepare(stateMapping, "after"))
        try f.apply(try f.prepare(stateMapping, "later"))
        try f.undo()
        #expect(f.tree.text(stateMapping.path) == "after")
        #expect(try f.tx().protectedIdentity() != nil)
        try f.undo()
        #expect(f.tree.text(stateMapping.path) == "before")
        #expect(try f.tx().protectedIdentity() == nil)
    }

    @Test func directoryOrCorruptJournalIsNotTreatedAsMissing() throws {
        let f = try fixture()
        try FileManager.default.createDirectory(at: try f.store.file("restore.json"), withIntermediateDirectories: false)
        #expect(f.engine.launchBlocked())
        try f.global.write("restore-gate.json", Data("invalid".utf8))
        expectRefused { try GameRestoreTransaction.requireClear(f.global) }
    }
}

private let card = SaveMapping(path: "saves/game.srm", slot: "battery-srm", role: .memoryCard)

@Suite struct RestoreAfterPartialUndoTests {
    private func fixture() throws -> RestoreFixture {
        try RestoreFixture([(card, "original-card"), (stateMapping, "original-state")], platform: "psx")
    }

    private func assertProtected(_ f: RestoreFixture, _ targets: [SaveMapping], sourceLocation: SourceLocation = #_sourceLocation) throws {
        #expect(Set(try f.tx().protectedTargets()) == Set(targets), sourceLocation: sourceLocation)
        if targets.isEmpty {
            #expect(try f.tx().protectedIdentity() == nil, sourceLocation: sourceLocation)
        } else {
            let identity = try #require(try f.tx().protectedIdentity())
            #expect(identity == f.identity, sourceLocation: sourceLocation)
            expectRefused(sourceLocation: sourceLocation) { try identity.requireSameVerified(f.otherCore(), verifiesBuild: true) }
        }
    }

    private func assertOriginals(_ f: RestoreFixture, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(f.tree.text(card.path) == "original-card" && f.tree.text(stateMapping.path) == "original-state", sourceLocation: sourceLocation)
    }

    /// Restore A (card), restore B (state), undo B.
    private func afterUndoB(_ f: RestoreFixture) throws -> (a: String, b: String) {
        let a = try f.prepare(card, "restored-card-A")
        try f.apply(a)
        try assertProtected(f, [card])
        let b = try f.prepare(stateMapping, "restored-state-B")
        try f.apply(b)
        try assertProtected(f, [card, stateMapping])
        try f.undo()
        try assertProtected(f, [card])
        #expect(try f.journal(b).id == f.current().id)
        #expect(try f.current().phase == "recovered")
        #expect(f.tree.text(stateMapping.path) == "original-state")
        #expect(f.tree.text(card.path) == "restored-card-A")
        return (a, b)
    }

    @Test func restoreAThenBThenUndoBThenCThenRestartUndoCAndUndoARetainsProtectionAndOriginals() throws {
        let f = try fixture()
        let (a, b) = try afterUndoB(f)
        let c = try f.prepare(stateMapping, "restored-state-C")
        #expect(try f.plan(c).previousJournal == f.journal(b).id)
        #expect(try f.plan(c).previousProtectionJournal == f.journal(a).id)
        try f.apply(c)
        #expect(f.tree.text(stateMapping.path) == "restored-state-C")
        try assertProtected(f, [card, stateMapping])
        let writes = f.tree.writes
        try f.apply(c) // The exact retry is an acknowledgment, not another write.
        #expect(f.tree.writes == writes)
        try f.undo()
        try assertProtected(f, [card])
        #expect(f.tree.text(stateMapping.path) == "original-state")
        #expect(f.tree.text(card.path) == "restored-card-A")
        expectRefused { try f.apply(c) }
        try f.undo()
        try assertProtected(f, [])
        assertOriginals(f)
        #expect(try f.pending() == nil)
        for value in ["restored-card-A", "restored-state-B", "restored-state-C"] {
            #expect(try f.store.read(saveSha(value)) == Data(value.utf8))
        }
    }

    @Test(arguments: ["wrong-protection-id", "missing-recovered", "unrecovered", "wrong-recovered-id", "legacy-mismatch"])
    func prospectiveMalformedPredecessorsAreRejectedBeforeGateOrSourceWrites(mode: String) throws {
        let f = try fixture()
        let (_, b) = try afterUndoB(f)
        let c = try f.prepare(stateMapping, "restored-state-C")
        var plan = try f.plan(c)
        let engineId = try f.journal(b).id
        var recovered = try #require(try f.store.verified("restore-\(engineId).json", as: RestoreJournal.self))
        switch mode {
        case "wrong-protection-id":
            plan.previousProtectionJournal = SaveHash.newID()
            try f.store.writeVerified("review-\(c).json", plan)
        case "missing-recovered":
            try FileManager.default.removeItem(at: try f.store.file("restore-\(engineId).json"))
        case "unrecovered":
            recovered.phase = "complete"
            try f.store.writeVerified("restore-\(engineId).json", recovered)
        case "wrong-recovered-id":
            recovered.id = SaveHash.newID()
            try f.store.writeVerified("restore-\(engineId).json", recovered)
        default:
            plan.previousProtectionJournal = nil
            try f.store.writeVerified("review-\(c).json", plan)
        }
        let before = try f.engine.hashes(f.tree)
        let writes = f.tree.writes
        let gate = try Data(contentsOf: try f.global.file("restore-gate.json"))
        expectRefused("\(mode)") { try f.apply(c) }
        #expect(try f.engine.hashes(f.tree) == before)
        #expect(f.tree.writes == writes)
        #expect(try Data(contentsOf: try f.global.file("restore-gate.json")) == gate)
    }

    @Test func prepareRejectsAnUnverifiableRecoveredSnapshot() throws {
        let f = try fixture()
        let (_, b) = try afterUndoB(f)
        try FileManager.default.removeItem(at: try f.store.file("restore-\(try f.journal(b).id).json"))
        let writes = f.tree.writes
        expectRefused { _ = try f.prepare(stateMapping, "restored-state-C") }
        #expect(f.tree.writes == writes)
        try assertProtected(f, [card])
    }

    @Test(arguments: ["missing", "cycle", "wrong-id"])
    func malformedPublishedChainStillBlocksProtectionAndUndoWithoutWrites(mode: String) throws {
        let f = try fixture()
        let (a, _) = try afterUndoB(f)
        let c = try f.prepare(stateMapping, "restored-state-C")
        try f.apply(c)
        switch mode {
        case "missing": try FileManager.default.removeItem(at: try f.store.file("restore-journal-\(a).json"))
        case "cycle":
            var plan = try f.plan(a)
            plan.previousProtection = c
            try f.store.writeVerified("review-\(a).json", plan)
        default:
            var plan = try f.plan(c)
            plan.previousProtectionJournal = SaveHash.newID()
            try f.store.writeVerified("review-\(c).json", plan)
        }
        let before = try f.engine.hashes(f.tree)
        let writes = f.tree.writes
        expectRefused { _ = try f.tx().protectedTargets() }
        expectRefused { try f.undo() }
        #expect(try f.engine.hashes(f.tree) == before)
        #expect(f.tree.writes == writes)
    }

    @Test(arguments: ["before-engine", "before-archive", "before-protection", "before-ack"])
    func crashAtEachOuterRestoreBoundaryAfterPartialUndoKeepsEarlierProtection(mode: String) throws {
        let f = try fixture()
        let (a, _) = try afterUndoB(f)
        let c = try f.prepare(stateMapping, "restored-state-C")
        if mode != "before-engine" { try f.apply(c) }
        // The durable publication boundaries, rebuilt around real completed engine bytes.
        if mode == "before-archive" { try FileManager.default.removeItem(at: try f.store.file("restore-journal-\(c).json")) }
        if mode == "before-archive" || mode == "before-protection" {
            try f.store.writeVerified("restore-protection.json", RestoreProtection(review: a))
        }
        try f.gate(c)
        expectRefused { try f.apply(c) }
        #expect(try f.pending() != nil)
        try f.undo()
        try assertProtected(f, [card])
        #expect(f.tree.text(stateMapping.path) == "original-state")
        try f.undo()
        assertOriginals(f)
        try assertProtected(f, [])
        #expect(try f.pending() == nil)
    }

    @Test(arguments: [false, true])
    func interruptedCWriteAndUndoRetryRetainPartialBytesAndCardProtection(duringUndo: Bool) throws {
        let f = try fixture()
        _ = try afterUndoB(f)
        let c = try f.prepare(stateMapping, "restored-state-C")
        if duringUndo { try f.apply(c) }
        f.tree.interrupt = true
        expectRefused { if duringUndo { try f.undo() } else { try f.apply(c) } }
        #expect(try f.pending() != nil)
        #expect(f.engine.launchBlocked())
        f.tree.interrupt = false
        try f.undo()
        #expect(f.store.exists(saveSha("partial")))
        try assertProtected(f, [card])
        try f.undo()
        assertOriginals(f)
        try assertProtected(f, [])
    }

    @Test(arguments: [false, true])
    func lostUndoAcknowledgmentBeforeOrAfterPointerRewindDoesNotUndoATwice(rewound: Bool) throws {
        let f = try fixture()
        let (a, _) = try afterUndoB(f)
        let c = try f.prepare(stateMapping, "restored-state-C")
        try f.apply(c)
        try f.gate(c)
        try f.engine.recover(f.tree, userReviewedCurrent: try f.engine.hashes(f.tree), undoCompleted: true)
        if rewound { try f.store.writeVerified("restore-protection.json", RestoreProtection(review: a)) }
        let writes = f.tree.writes
        try f.undo()
        #expect(f.tree.writes == writes)
        try assertProtected(f, [card])
        #expect(f.tree.text(card.path) == "restored-card-A")
        try f.undo()
        assertOriginals(f)
    }

    @Test func validLegacyReviewsAndStaleReviewChecksRemainSupported() throws {
        let f = try fixture()
        func legacy(_ target: SaveMapping, _ bytes: String) throws {
            let id = try f.prepare(target, bytes)
            var plan = try f.plan(id)
            plan.previousProtectionJournal = nil
            try f.store.writeVerified("review-\(id).json", plan)
            try f.apply(id)
        }
        try legacy(card, "restored-card-A")
        try legacy(stateMapping, "restored-state-B")
        let stale = try f.prepare(stateMapping, "restored-state-C")
        try f.undo()
        expectRefused { try f.apply(stale) }
        try f.apply(try f.prepare(stateMapping, "restored-state-C"))
        try assertProtected(f, [card, stateMapping])
        try f.undo()
        try f.undo()
        assertOriginals(f)
        try assertProtected(f, [])
    }
}

@Suite struct IndependentRestoreReviewTests {
    private func fixture() throws -> RestoreFixture {
        let f = try RestoreFixture([(stateMapping, "original-state"), (card, "original-card")], platform: "psx")
        f.tree.listsExistingOnly = true
        return f
    }

    @Test func earlierSharedCardMustRemainInCrossGameProtectionAfterStateRestore() throws {
        let f = try fixture()
        try f.apply(try f.prepare(card, "restored-card"))
        try f.apply(try f.prepare(stateMapping, "restored-state"))
        #expect(f.tree.text(card.path) == "restored-card")
        let restarted = try f.tx()
        #expect(try restarted.protectedTargets().contains { $0.role == .memoryCard })
        try restarted.recover(f.tree, reviewedCurrent: try f.engine.hashes(f.tree), undoCompleted: true)
        #expect(try restarted.protectedTargets() == [card])
        #expect(f.tree.text(stateMapping.path) == "original-state")
        try restarted.recover(f.tree, reviewedCurrent: try f.engine.hashes(f.tree), undoCompleted: true)
        #expect(try restarted.protectedTargets().isEmpty)
        #expect(f.tree.text(card.path) == "original-card")
    }

    @Test func changedCoreCannotHideBehindADifferentLaterTarget() throws {
        let f = try fixture()
        try f.apply(try f.prepare(stateMapping, "core-a-auto"))
        expectRefused { _ = try f.prepare(card, "core-b-card", identity: f.otherCore()) }
        #expect(f.tree.writes == 1)
        expectRefused { try f.tx().protectedIdentity()?.requireSameVerified(f.otherCore(), verifiesBuild: true) }
    }

    @Test func missingOrCyclicEarlierProtectionFailsClosed() throws {
        let f = try fixture()
        let first = try f.prepare(card, "card")
        try f.apply(first)
        let second = try f.prepare(stateMapping, "state")
        try f.apply(second)
        var plan = try f.plan(first)
        plan.previousProtection = second
        try f.store.writeVerified("review-\(first).json", plan)
        expectRefused { _ = try f.tx().protectedTargets() }
        try FileManager.default.removeItem(at: try f.store.file("review-\(first).json"))
        expectRefused { _ = try f.tx().protectedIdentity() }
        expectRefused { try f.undo() }
        #expect(f.tree.text(card.path) == "card")
    }

    @Test func stalePreparedReviewCannotForkTheUndoChainEvenIfBytesAreUnchanged() throws {
        let f = try fixture()
        let stale = try f.prepare(stateMapping, "original-state")
        let first = try f.prepare(stateMapping, "original-state")
        try f.apply(first)
        expectRefused { try f.apply(stale) }
        #expect(try f.tx().protectionReview() == first)
    }

    @Test func recoveryMustNotDeleteATargetThatThisRestoreNeverCreated() throws {
        let f = try fixture()
        f.tree.data[stateMapping.path] = nil
        // The fixture's baseline was taken with the file present. Take it again without it.
        let review = try f.prepare(stateMapping, "candidate-state")
        f.tree.rejectBeforeWrite = true
        expectRefused { try f.apply(review) }
        #expect(f.tree.writes == 0)
        #expect(try f.pending() != nil)
        // Something else makes a new save after the refused restore.
        f.tree.data[stateMapping.path] = Data("user-created-after-refused-restore".utf8)
        f.tree.rejectBeforeWrite = false
        expectRefused { try f.undo() }
        // Keeping a private copy is useful, and it does not prove that the app made the file.
        #expect(f.store.exists(saveSha("user-created-after-refused-restore")))
        #expect(try f.pending() != nil)
        #expect(f.tree.text(stateMapping.path) == "user-created-after-refused-restore")
    }
}

/// What iOS changes: the emulator build cannot be known, and only that check is skipped.
@Suite struct UnverifiedBuildRestoreTests {
    private func identity(_ content: String = saveSha("complete-package"), disc: String = "Game.gba") -> RestoreIdentity {
        RestoreIdentity(content: content, compatibility: SaveCompatibility(platform: "gba", disc: disc, package: "unknown", packageVersion: "unknown",
                                                                           core: "unknown", coreVersion: "unknown", coreBuild: "unknown", architecture: "unknown"))
    }

    @Test func anUnknownBuildRestoresAndUndoesWhenThePackageMatches() throws {
        let f = try RestoreFixture([(stateMapping, "before")], verifiesBuild: false, identity: identity())
        let review = try f.prepare(stateMapping, "after")
        try f.apply(review)
        #expect(f.tree.text(stateMapping.path) == "after")
        #expect(try f.tx().protectedIdentity() == f.identity)
        try f.undo()
        #expect(f.tree.text(stateMapping.path) == "before")
    }

    @Test func anotherPackageOrDiscIsStillRefused() throws {
        let f = try RestoreFixture([(stateMapping, "before")], verifiesBuild: false, identity: identity())
        let review = try f.prepare(stateMapping, "after")
        expectRefused { try f.tx().apply(review, f.tree, current: identity(saveSha("other-package"))) }
        expectRefused { try f.tx().apply(review, f.tree, current: identity(disc: "Other.gba")) }
        expectRefused { try f.tx().apply(review, f.tree, current: identity("not-a-hash")) }
        #expect(f.tree.writes == 0)
    }

    @Test func everyOtherRuleStillHolds() throws {
        let f = try RestoreFixture([(stateMapping, "before")], verifiesBuild: false, identity: identity())
        let review = try f.prepare(stateMapping, "after")
        f.tree.data[stateMapping.path] = Data("changed".utf8)
        expectRefused { try f.apply(review) }
        #expect(f.tree.writes == 0)
    }
}
