import CryptoKit
import Foundation

// A port of Android's `GameRestoreTransaction.kt` and `GameSaveVersion.kt`.

/// The game package and the emulator build a restore was reviewed for.
nonisolated struct RestoreIdentity: Codable, Equatable, Sendable {
    var content: String
    var compatibility: SaveCompatibility

    /// Android's rule: the same complete package and the same fully known emulator build.
    /// iOS cannot read another app's files, so it cannot identify the emulator build. With
    /// `verifiesBuild` off only that part is skipped: the package must still match exactly, and
    /// the two records must still name the same platform and disc.
    func requireSameVerified(_ other: RestoreIdentity, verifiesBuild: Bool) throws {
        let build = verifiesBuild
            ? compatibility.verified(for: other.compatibility)
            : compatibility.platform == other.compatibility.platform && compatibility.disc == other.compatibility.disc
        try saveCheck(SaveHash.isHex64(content) && content == other.content && build,
                      verifiesBuild
                        ? "The complete game package and installed core build must match this version. Unknown metadata cannot authorize restore."
                        : "The complete game package must match this version.")
    }
}

/// `review-<id>.json`: what the player agreed to. It cannot authorise another target, another
/// identity or a later set of local files.
nonisolated struct RestoreReview: Codable, Equatable, Sendable {
    nonisolated struct File: Codable, Equatable, Sendable {
        var path: String
        var slot: String
        var role: String
        var statePath: String?
        var hash: String
        var size: Int64
        var stateHash: String?

        var mapping: SaveMapping? {
            SaveRole(rawValue: role).map { SaveMapping(path: path, slot: slot, role: $0, statePath: statePath) }
        }
    }
    var identity: RestoreIdentity
    var files: [File]
    var expected: [String: String]
    var previousJournal: String?
    var previousProtection: String?
    var previousProtectionJournal: String?
}

nonisolated struct RestoreGateFile: Codable, Equatable, Sendable {
    var key: String
    var review: String
    var phase: String
}

nonisolated struct RestoreProtection: Codable, Equatable, Sendable {
    var review: String
}

/// The coordinator holds its lock through every call here. The global gate is written before
/// any save file is touched.
nonisolated struct GameRestoreTransaction: Sendable {
    let global: SaveJournalFiles
    let store: SaveJournalFiles
    let key: String
    /// False on iOS. See `RestoreIdentity.requireSameVerified`.
    let verifiesBuild: Bool
    private let engine: SaveSafety

    static let gateFile = "restore-gate.json"
    static let protectionFile = "restore-protection.json"

    init(global: SaveJournalFiles, store: SaveJournalFiles, key: String, verifiesBuild: Bool) throws {
        try saveCheck(SaveHash.isHex64(key))
        self.global = global
        self.store = store
        self.key = key
        self.verifiesBuild = verifiesBuild
        engine = SaveSafety(store)
    }

    private func review(_ id: String) throws -> RestoreReview {
        try saveCheck(SaveHash.isCanonicalUUID(id))
        guard let review: RestoreReview = try store.verified("review-\(id).json") else { throw SaveSafetyError("Restore review is missing.") }
        return review
    }

    private func archived(_ id: String) throws -> RestoreJournal? { try store.verified("restore-journal-\(id).json") }

    func protectionReview() throws -> String? {
        guard let value: RestoreProtection = try store.verified(Self.protectionFile), !value.review.isEmpty else { return nil }
        return value.review
    }

    private func protectionChain() throws -> [String] {
        do {
            var chain: [String] = []
            var next = try protectionReview()
            let pendingHere = try Self.pending(global)?.key == key
            try saveCheck(try next != nil || engine.journal()?.phase != "complete" || pendingHere,
                          "Completed restore protection is missing. Launch remains blocked.")
            while let id = next {
                try saveCheck(!chain.contains(id) && chain.count < 10000, "Restore protection chain is invalid. Launch remains blocked.")
                let plan = try review(id)
                guard let journal = try archived(id) else { throw SaveSafetyError("Restore protection journal is missing. Launch remains blocked.") }
                try saveCheck(journal.phase == "complete", "Restore protection cannot be verified.")
                let paths = try targets(id).map(\.path)
                try saveCheck(!paths.isEmpty && Set(paths).count == paths.count && paths == journal.entries.map(\.path),
                              "Restore protection targets cannot be verified.")
                try verifyPredecessors(plan)
                try plan.identity.requireSameVerified(plan.identity, verifiesBuild: verifiesBuild)
                chain.append(id)
                next = plan.previousProtection.flatMap { $0.isEmpty ? nil : $0 }
            }
            return chain
        } catch {
            throw SaveSafetyError("Restore protection chain cannot be verified. Launch and undo remain blocked.")
        }
    }

    private func verifyPredecessors(_ plan: RestoreReview) throws {
        // The engine keeps its last recovered journal for a retry after a crash. After an undo
        // that need not be the journal of the protection still outstanding.
        let engineId = plan.previousJournal ?? ""
        let protectionId = plan.previousProtectionJournal ?? engineId
        let previous = plan.previousProtection.flatMap { $0.isEmpty ? nil : $0 }
        if let previous {
            _ = try review(previous)
            guard let prior = try archived(previous) else { throw SaveSafetyError("Earlier restore journal is missing.") }
            try saveCheck(prior.phase == "complete" && protectionId == prior.id, "Restore undo order cannot be verified.")
        } else {
            try saveCheck(plan.previousProtectionJournal == nil || protectionId.isEmpty, "Earlier restore protection is missing.")
        }
        if !engineId.isEmpty, previous == nil || engineId != protectionId {
            try saveCheck(SaveHash.isCanonicalUUID(engineId))
            let recovered: RestoreJournal? = try store.verified("restore-\(engineId).json")
            try saveCheck(recovered?.id == engineId && recovered?.phase == "recovered", "Earlier restore protection is missing.")
        } else {
            try saveCheck(previous == nil || !engineId.isEmpty, "Restore engine predecessor is missing.")
        }
    }

    private func verifyProspective(_ id: String, _ plan: RestoreReview) throws {
        let chain = try protectionChain()
        try saveCheck(!chain.contains(id) && chain.count < 10000, "Restore protection chain is invalid. No replacement was made.")
        try verifyPredecessors(plan)
    }

    /// The identity every outstanding restore was reviewed for, or nil when none protects the game.
    func protectedIdentity() throws -> RestoreIdentity? {
        let identities = try protectionChain().map { try review($0).identity }
        guard let first = identities.first else { return nil }
        for identity in identities { try first.requireSameVerified(identity, verifiesBuild: verifiesBuild) }
        return first
    }

    func protectedTargets() throws -> [SaveMapping] {
        // A broken or conflicting identity anywhere in the chain blocks every launcher.
        _ = try protectedIdentity()
        var seen = Set<SaveMapping>()
        return try protectionChain().flatMap(targets).filter { seen.insert($0).inserted }
    }

    func prepare(_ tree: any SaveTree, selected: [CapturedSave], source: RestoreIdentity, current: RestoreIdentity) throws -> String {
        try Self.requireClear(global)
        try source.requireSameVerified(current, verifiesBuild: verifiesBuild)
        try protectedIdentity()?.requireSameVerified(current, verifiesBuild: verifiesBuild)
        try saveCheck(try !engine.needsCloseConfirmation() && !engine.launchBlocked(), "Confirm normal content closure and finish recovery first.")
        try saveCheck(!selected.isEmpty && selected.count <= 256)
        let allowed = Dictionary(try tree.allowedMappings().map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        try saveCheck(selected.allSatisfy { allowed[$0.mapping.path] == $0.mapping }, "Every target needs an explicit local mapping.")
        var entries: [RestoreReview.File] = []
        for file in selected {
            guard let bytes = try store.read(file.sha256) else { throw SaveSafetyError("A staged save failed verification.") }
            try saveCheck(Int64(bytes.count) == file.size && SHA256.hex(bytes) == file.sha256, "A staged save failed verification.")
            entries.append(.init(path: file.mapping.path, slot: file.mapping.slot, role: file.mapping.role.rawValue,
                                 statePath: file.mapping.statePath, hash: file.sha256, size: file.size, stateHash: file.stateSha256))
        }
        let id = SaveHash.newID()
        let previous = try protectionReview()
        var previousProtectionJournal = ""
        if let previous {
            guard let journal = try archived(previous) else { throw SaveSafetyError("Earlier restore journal is missing.") }
            previousProtectionJournal = journal.id
        }
        let plan = RestoreReview(identity: source, files: entries, expected: try engine.hashes(tree),
                                 previousJournal: try engine.journal()?.id, previousProtection: previous,
                                 previousProtectionJournal: previousProtectionJournal)
        try verifyProspective(id, plan)
        try store.writeVerified("review-\(id).json", plan)
        return id
    }

    func targets(_ id: String) throws -> [SaveMapping] {
        try review(id).files.map { file in
            guard let mapping = file.mapping else { throw SaveSafetyError("Restore review is missing.") }
            return mapping
        }
    }

    /// Each target of the review with its hash before the restore, nil for a file the restore made.
    func recoveryTargets(_ id: String) throws -> [(path: String, before: String?)] {
        let plan = try review(id)
        var journal = try archived(id)
        if journal == nil, let current = try engine.journal(), current.id != (plan.previousJournal ?? "") { journal = current }
        return (journal?.entries ?? []).map { ($0.path, $0.before.flatMap { $0.isEmpty ? nil : $0 }) }
    }

    func apply(_ id: String, _ tree: any SaveTree, current: RestoreIdentity) throws {
        try Self.requireClear(global)
        if let gate: RestoreGateFile = try global.verified(Self.gateFile), gate.key == key, gate.review == id {
            try saveCheck(gate.phase == "complete", "This review was recovered. Make a fresh restore review.")
            return // This exact attempt is already acknowledged. Not a second write.
        }
        let plan = try review(id)
        try plan.identity.requireSameVerified(current, verifiesBuild: verifiesBuild)
        try protectedIdentity()?.requireSameVerified(current, verifiesBuild: verifiesBuild)
        try saveCheck(try (plan.previousProtection ?? "") == (protectionReview() ?? "") && (plan.previousJournal ?? "") == (engine.journal()?.id ?? ""),
                      "Another restore changed the protection chain. Make a fresh review.")
        try verifyProspective(id, plan)
        try saveCheck(try !engine.needsCloseConfirmation(), "Content closure needs fresh confirmation.")
        try saveCheck(try engine.hashes(tree) == plan.expected, "Local saves changed after review. No replacement was made.")
        let selected = try plan.files.map { file -> CapturedSave in
            guard let mapping = file.mapping else { throw SaveSafetyError("Restore review is missing.") }
            return CapturedSave(mapping: mapping, sha256: file.hash, size: file.size, stateSha256: file.stateHash.flatMap { $0.isEmpty ? nil : $0 })
        }
        try global.writeVerified(Self.gateFile, RestoreGateFile(key: key, review: id, phase: "prepared"))
        // The identity was checked above. It is never a flag from the screen.
        try engine.restore(tree, selected: selected, expectedLocal: plan.expected, compatibilityVerified: true)
        guard let journal = try engine.journal() else { throw SaveSafetyError("Restore journal is missing.") }
        try store.writeVerified("restore-journal-\(id).json", journal)
        try store.writeVerified(Self.protectionFile, RestoreProtection(review: id))
        try global.writeVerified(Self.gateFile, RestoreGateFile(key: key, review: id, phase: "complete"))
    }

    func recover(_ tree: any SaveTree, reviewedCurrent: [String: String], undoCompleted: Bool) throws {
        let gate: RestoreGateFile? = try global.verified(Self.gateFile)
        let id: String
        if let gate, gate.key == key, gate.phase == "prepared" {
            id = gate.review
        } else {
            try Self.requireClear(global)
            try saveCheck(undoCompleted)
            guard let protected = try protectionReview() else { throw SaveSafetyError("No restored version can be undone.") }
            id = protected
        }
        let plan = try review(id)
        _ = try protectionChain() // An undo in order must not drop an earlier protection it cannot verify.
        try saveCheck(try !engine.needsCloseConfirmation() && engine.hashes(tree) == reviewedCurrent, "Confirm closure and review the current files again.")
        let currentJournal = try engine.journal()
        let archivedJournal = try archived(id)
        var journal = archivedJournal
        if journal == nil, let currentJournal, currentJournal.id != (plan.previousJournal ?? "") { journal = currentJournal }
        if let journal {
            // An undo writes save files too. Its gate must be durable even when the restore had completed.
            try global.writeVerified(Self.gateFile, RestoreGateFile(key: key, review: id, phase: "prepared"))
            if archivedJournal == nil { try store.writeVerified("restore-journal-\(id).json", journal) }
            if currentJournal?.id != journal.id {
                try saveCheck(!engine.launchBlocked(), "Another restore journal still needs recovery.")
                try store.writeVerified(SaveSafety.restoreFile, journal)
            }
            // A completed write or recovery can lose its outer acknowledgment.
            if try engine.journal()?.phase != "recovered" {
                try engine.recover(tree, userReviewedCurrent: reviewedCurrent, undoCompleted: true)
            }
            try store.writeVerified(Self.protectionFile, RestoreProtection(review: plan.previousProtection ?? ""))
        }
        // With no new engine journal, the engine wrote no save file.
        try global.writeVerified(Self.gateFile, RestoreGateFile(key: key, review: id, phase: "recovered"))
    }

    /// The gate of a restore that began and has not finished, from any game on any server.
    static func pending(_ global: SaveJournalFiles) throws -> RestoreGateFile? {
        do {
            guard let gate: RestoreGateFile = try global.verified(gateFile) else { return nil }
            try saveCheck(["prepared", "complete", "recovered"].contains(gate.phase))
            try saveCheck(SaveHash.isHex64(gate.key) && SaveHash.isCanonicalUUID(gate.review))
            return gate.phase == "prepared" ? gate : nil
        } catch {
            throw SaveSafetyError("Private restore journal needs recovery. Launch remains blocked.")
        }
    }

    static func requireClear(_ global: SaveJournalFiles) throws {
        let gate = try pending(global)
        try saveCheck(gate == nil, "Recover the interrupted save restore before launch or changing bindings.")
    }
}

/// A game record read for restore, with every limit of Android's `GameSaveVersion` checked.
nonisolated struct ValidatedSaveVersion: Sendable {
    let record: SyncRecord
    let identity: RestoreIdentity
    let files: [CapturedSave]

    init(_ record: SyncRecord) throws {
        try saveCheck(record.kind == "game" && record.version == 1)
        guard let compatibility = record.compatibility else { throw SaveSafetyError() }
        let refs = record.files ?? []
        try saveCheck((1...256).contains(refs.count))
        var files: [CapturedSave] = []
        for ref in refs {
            guard let role = SaveRole(rawValue: ref.role) else { throw SaveSafetyError() }
            try saveCheck(SaveMappings.isSafe(ref.mapping) && SaveHash.isHex64(ref.sha256) && ref.size >= 0 && ref.size <= 64 << 20)
            let stateHash = ref.stateSha256.flatMap { $0.isEmpty ? nil : $0 }
            try saveCheck(role == .thumbnail || stateHash == nil)
            files.append(CapturedSave(mapping: SaveMapping(path: ref.mapping, slot: record.slot, role: role), sha256: ref.sha256, size: ref.size, stateSha256: stateHash))
        }
        try saveCheck(Set(files.map { $0.mapping.path.lowercased() }).count == files.count && files.reduce(0) { $0 + $1.size } <= 256 << 20)
        for preview in files where preview.mapping.role == .thumbnail {
            try saveCheck(preview.size <= 8 << 20 && files.contains { $0.mapping.role == .state && $0.sha256 == preview.stateSha256 })
        }
        self.record = record
        self.identity = RestoreIdentity(content: record.content, compatibility: compatibility)
        self.files = files
    }

    /// The one file the player picked, aimed at a local target, with its picture when asked for.
    func select(sourcePath: String, target: SaveMapping, includePreview: Bool) throws -> [CapturedSave] {
        let sources = files.filter { $0.mapping.path == sourcePath }
        try saveCheck(sources.count == 1)
        let source = sources[0]
        try saveCheck(source.mapping.role != .thumbnail && source.mapping.role == target.role)
        if target.role != .state {
            try saveCheck(Self.pathExtension(source.mapping.path).lowercased() == Self.pathExtension(target.path).lowercased(),
                          "Battery, card, and RTC formats cannot be renamed or converted by restore.")
        }
        var result = [CapturedSave(mapping: target, sha256: source.sha256, size: source.size, stateSha256: source.stateSha256)]
        if includePreview, source.mapping.role == .state {
            let previews = files.filter { $0.mapping.role == .thumbnail && $0.stateSha256 == source.sha256 }
            try saveCheck(previews.count <= 1, "Choose a version with an unambiguous associated preview.")
            if let preview = previews.first {
                result.append(CapturedSave(mapping: SaveMapping(path: target.path + ".png", slot: target.slot, role: .thumbnail, statePath: target.path),
                                           sha256: preview.sha256, size: preview.size, stateSha256: preview.stateSha256))
            }
        }
        return result
    }

    /// Kotlin's `substringAfterLast('.')`: the whole text when it has no dot.
    static func pathExtension(_ path: String) -> String {
        path.lastIndex(of: ".").map { String(path[path.index(after: $0)...]) } ?? path
    }
}

nonisolated extension SaveSafetyError {
    init() { self.init(SaveSafetyError.fallback) }
}

nonisolated enum SaveRestoreRules {
    static let cardExtensions: Set<String> = ["srm", "sav", "mcr", "mcd", "mc", "mpk", "ps2"]

    /// A target comes only from a basename the player approved and a slot they chose. A file
    /// name from another device is never turned into a local path.
    static func standardRestoreTarget(basename: String, role: SaveRole, slot: String) throws -> SaveMapping {
        try saveCheck(SaveMappings.isSafe(basename) && !basename.contains("/"))
        let namespace = SaveMappings.namespace(basename)
        let suffix: String
        let localSlot: String
        switch role {
        case .state:
            switch slot {
            case "auto": (suffix, localSlot) = (".state.auto", "auto")
            case "manual": (suffix, localSlot) = (".state", "manual")
            default:
                try saveCheck((1...100).contains(slot.count) && slot.allSatisfy(\.isASCIIDigit))
                (suffix, localSlot) = (".state\(slot)", "number-\(slot)")
            }
        case .battery:
            try saveCheck(slot == "srm" || slot == "sav")
            (suffix, localSlot) = (".\(slot)", "battery-\(slot)")
        case .memoryCard:
            try saveCheck(SaveMappings.isSafe(slot) && !slot.contains("/") && cardExtensions.contains(ValidatedSaveVersion.pathExtension(slot)),
                          "Use an explicitly approved card filename and format.")
            suffix = ".\(slot)"
            localSlot = slot == "srm" || slot == "sav" ? "battery-\(slot)"
                : "memory-card-\(SHA256.hex(Data("saves/\(basename).\(slot)".utf8)).prefix(16))"
        case .rtc:
            try saveCheck(slot == "rtc")
            (suffix, localSlot) = (".rtc", "rtc")
        case .thumbnail:
            throw SaveSafetyError("Previews must stay paired with their selected state.")
        }
        let mapping = SaveMapping(path: "\(role == .state ? "states" : "saves")/\(basename)\(suffix)", slot: "\(namespace)-\(localSlot)", role: role)
        try saveCheck(SaveMappings.isSafe(mapping.path))
        return mapping
    }

    /// Battery, card and clock files restore from any device's version of the same package. A
    /// state and its picture restore only into the same build or the same core and version.
    static func requireCrossDeviceRestorable(source: SaveCompatibility, local: SaveCompatibility, roles: [SaveRole]) throws {
        guard roles.contains(where: { $0 == .state || $0 == .thumbnail }) else { return }
        try saveCheck(source.stateRestorable(into: local),
                      "This save state was made by \(source.coreDescription). States only load in the same core and version, so it can't be restored here. Its in-game save can be.")
    }
}
