import CryptoKit
import Foundation

// A port of Android's `GameSaveCoordinator.kt`. Every hand-off of a RetroArch game passes through
// here. Coming back to the app is never taken as proof that the emulator closed. Captures read
// only the folders the player chose.

/// `binding-<key>.json`: the folders and file names approved for one game on one server.
nonisolated struct SaveBinding: Codable, Equatable, Sendable {
    var key: String
    var scope: String
    var itemId: String
    var title: String
    var autoCapture: Bool
    /// The identity of the complete, re-read game package when the binding was made.
    var content: String
    var states: SaveFolderRef
    var saves: SaveFolderRef
    var basenames: [String]
    var platform: String
    var memoryCards: [String]
    /// The RetroArch folder whose grant covers both folders, when they came from it.
    var root: SaveFolderRef?
}

/// `launch.json` and `active.json`: the hand-off that owns the saves until its session is sealed.
nonisolated struct ActiveLaunch: Codable, Equatable, Sendable {
    var active: Bool
    var handedOff: Bool
    var key: String
    var itemId: String
    var title: String
    var token: String
    var compatibility: SaveCompatibility
    var content: String
}

/// `capture-context-<id>.json`, durable before its capture, so an interrupted queue step can go
/// on without reading the save folder again.
nonisolated struct CaptureContext: Codable, Equatable, Sendable {
    var scope: String
    var sequence: Int64
    var capture: String
    var itemId: String
    var content: String
    var platform: String
    var next: Int
    var queued: Bool
    var knownSlots: [String]?
    var compatibility: SaveCompatibility?
}

nonisolated private struct CaptureSequence: Codable { var sequence: Int64 }

/// One at a time, in order, across suspension points. Android holds a mutex the same way.
actor SaveLock {
    private var held = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !held { held = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { held = false } else { waiters.removeFirst().resume() }
    }
}

nonisolated final class GameSaveCoordinator: Sendable {
    /// What the coordinator needs from the rest of the app. Tests supply their own.
    nonisolated struct Environment: Sendable {
        /// The server's scope: a hash of its origin. Bindings of another server are not used.
        var scope: @Sendable () throws -> String
        /// This device's sync device ID.
        var device: String
        /// Queues one slot's record with its bytes. False when the payload equals the last one queued.
        var queue: @Sendable (_ itemID: String, _ content: String, _ slot: String, _ compatibility: SaveCompatibility, _ files: [SyncFileRef], _ blobs: [String: Data]) async throws -> Bool
        var versions: @Sendable (_ itemID: String) async -> [GameVersionRow]
        var savedBlob: @Sendable (_ sha256: String, _ size: Int64) async -> Data?
        var scheduleSync: @Sendable () async -> Void
        /// The downloaded copy of one file of a game, or nil when it is not on the device.
        var localFile: @Sendable (_ item: MediaItem, _ file: MediaFile) -> URL?
        var retroArchRoot: @Sendable () -> SaveFolderRef?
        /// Folders that hold downloaded games. A save folder must not be one of them or inside one.
        var downloadRoots: @Sendable () -> [URL]
        /// The core whose folders hold a game's saves. The app adds the player's own choice for the platform.
        var core: @Sendable (_ item: MediaItem) -> String? = { $0.media?.game?.launch?.suggestedCore }
    }

    enum RestoreGate: Sendable { case clear, undoAvailable, interrupted }

    nonisolated struct RecoveryReview: Equatable, Sendable {
        nonisolated struct Target: Equatable, Sendable {
            let path: String
            let before: String?
        }
        let key: String
        let review: String
        let title: String
        let hashes: [String: String]
        let targets: [Target]
    }

    let root: URL
    private let files: SaveJournalFiles
    private let environment: Environment
    private let lock = SaveLock()

    init(root: URL, environment: Environment) throws {
        self.root = root
        self.environment = environment
        files = try SaveJournalFiles(root)
    }

    private func locked<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        await lock.acquire()
        do {
            let value = try await body()
            await lock.release()
            return value
        } catch {
            await lock.release()
            throw error
        }
    }

    // MARK: Names and identity

    private func scope() throws -> String { try environment.scope() }
    private func key(_ itemID: String) throws -> String { SHA256.hex(Data("\(try scope())\n\(itemID)".utf8)) }
    private func bindingFile(_ key: String) -> String { "binding-\(key).json" }
    private func bindingKey(_ binding: SaveBinding) throws -> String {
        try saveCheck(SaveHash.isHex64(binding.key))
        return binding.key
    }
    private func store(_ binding: SaveBinding) throws -> SaveJournalFiles {
        try SaveJournalFiles(root.appendingPathComponent(try bindingKey(binding), isDirectory: true))
    }
    private func engine(_ binding: SaveBinding) throws -> SaveSafety { SaveSafety(try store(binding)) }
    private func transaction(_ binding: SaveBinding) throws -> GameRestoreTransaction {
        // iOS cannot identify the emulator build, so only that part of the identity check is off.
        try GameRestoreTransaction(global: files, store: try store(binding), key: try bindingKey(binding), verifiesBuild: false)
    }
    private func active() throws -> ActiveLaunch? {
        guard let value: ActiveLaunch = try files.verified("active.json"), value.active else { return nil }
        return value
    }

    func binding(_ itemID: String) throws -> SaveBinding? { try files.verified(bindingFile(try key(itemID))) }

    /// The title of the game whose session is still open, or nil.
    func pendingContent() throws -> String? { try active()?.title }

    /// The item whose session is still open, or nil.
    func pendingItem() throws -> String? { try active()?.itemId }

    /// The item whose open session reached another app, or nil. This is on disk, so it is still
    /// known after the system ended the app while the emulator ran.
    func handedOffItem() throws -> String? {
        guard let active = try active(), active.handedOff else { return nil }
        return active.itemId
    }

    /// Read-only, for display: an interrupted restore blocks every launch, a completed one can be undone.
    func restoreGate(_ itemID: String) -> RestoreGate {
        do {
            if try GameRestoreTransaction.pending(files) != nil { return .interrupted }
            guard let binding = try binding(itemID) else { return .clear }
            if try engine(binding).launchBlocked() { return .interrupted }
            return try transaction(binding).protectionReview() != nil ? .undoAvailable : .clear
        } catch { return .interrupted }
    }

    static func isRetroArch(_ item: MediaItem) -> Bool { item.type == .game && (item.media?.game?.launch?.type ?? "retroarch") == "retroarch" }

    static func launchFile(_ item: MediaItem) -> MediaFile? {
        let id = item.media?.game?.launch?.contentFileId
        return item.files.first { $0.id == id } ?? item.primaryFile
    }

    /// What this device can say about the emulator: the platform and the disc, nothing about the
    /// build. Another app's program and cores cannot be read on iOS. This identity stays on the
    /// device, in the launch record and the restore review. It is never uploaded: a record's
    /// `compatibility` is Android's `unverified-import` placeholder unless the build is fully known.
    static func localCompatibility(_ item: MediaItem) -> SaveCompatibility {
        SaveCompatibility(platform: item.media?.game?.platformId ?? "unknown", disc: launchFile(item)?.relativePath ?? "unknown",
                          package: "unknown", packageVersion: "unknown", core: "unknown", coreVersion: "unknown",
                          coreBuild: "unknown", architecture: "unknown")
    }

    /// Re-reads every downloaded file of the game and returns the package identity.
    func fingerprint(_ item: MediaItem) throws -> String {
        try GamePackage.verified(item.files) { file in
            guard let url = environment.localFile(item, file) else { throw SaveSafetyError("Download every game file before enabling save capture.") }
            return try? Data(contentsOf: url, options: .mappedIfSafe)
        }
    }

    func suggestedBasenames(_ item: MediaItem) -> [String] {
        guard let primary = Self.launchFile(item) else { return [] }
        var names = [(primary.name as NSString).deletingPathExtension]
        if let local = environment.localFile(item, primary) { names.append(local.deletingPathExtension().lastPathComponent) }
        var seen = Set<String>()
        return names.filter { SaveMappings.isSafe($0) && !$0.contains("/") && seen.insert($0).inserted }
    }

    func needsRetroArchFolder(_ itemID: String) -> Bool {
        ((try? binding(itemID)) ?? nil) == nil && environment.retroArchRoot() == nil
    }

    private func restoreIdentity(_ item: MediaItem) throws -> RestoreIdentity {
        RestoreIdentity(content: try fingerprint(item), compatibility: Self.localCompatibility(item))
    }

    // MARK: Binding

    /// Play turns backups on for a game with no binding: the remembered RetroArch folder, the
    /// launch core's folders and the suggested file names. A stable capture seals the binding.
    @concurrent
    func bindDefault(_ item: MediaItem) async throws {
        guard Self.isRetroArch(item) else { return }
        if try binding(item.id) != nil { return }
        do {
            guard let root = environment.retroArchRoot() else {
                throw SaveSafetyError("Press Play on the game's page and choose the RetroArch folder once.")
            }
            let folders = try RetroArchFolder.coreFolders(root: root, suggestedCore: environment.core(item))
            try await locked {
                try await bindLocked(item, states: folders.states, saves: folders.saves, root: root, names: suggestedBasenames(item), memoryCards: [], normalClose: false)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let reason = (error as? SaveSafetyError)?.message ?? error.localizedDescription
            throw SaveSafetyError("Save backups could not start, so the game was not opened. \(reason) Open Saves on the game's page to fix it.")
        }
    }

    @concurrent
    func bind(_ item: MediaItem, states: SaveFolderRef, saves: SaveFolderRef, root: SaveFolderRef?, names: [String], confirmedClosed: Bool, memoryCards: [String] = []) async throws {
        try await locked {
            try saveCheck(confirmedClosed, "Confirm that all RetroArch content is closed first.")
            try await bindLocked(item, states: states, saves: saves, root: root, names: names, memoryCards: memoryCards, normalClose: true)
        }
    }

    private func bindLocked(_ item: MediaItem, states: SaveFolderRef, saves: SaveFolderRef, root: SaveFolderRef?, names: [String], memoryCards: [String], normalClose: Bool) async throws {
        try GameRestoreTransaction.requireClear(files)
        if !normalClose { try await sealPreviousSession() }
        if let existing = try binding(item.id) {
            try saveCheck(try transaction(existing).protectedIdentity() == nil, "Undo the restored version before changing its save binding.")
        }
        try saveCheck(try active() == nil, "Confirm closure of the previous tracked content before changing bindings.")
        try saveCheck(Self.isRetroArch(item))
        try saveCheck(states.location != saves.location && !names.isEmpty && names.count <= 16 && Set(names).count == names.count)
        try saveCheck(names.allSatisfy { SaveMappings.isSafe($0) && !$0.contains("/") })
        try saveCheck(memoryCards.count <= 32 && Set(memoryCards).count == memoryCards.count)
        for card in memoryCards {
            let owners = names.filter { card.hasPrefix("\($0).") }
            try saveCheck(owners.count == 1, "Use an explicitly approved card filename and format.")
            _ = try SaveRestoreRules.standardRestoreTarget(basename: owners[0], role: .memoryCard, slot: String(card.dropFirst(owners[0].count + 1)))
        }
        for download in environment.downloadRoots().map({ $0.resolvingSymlinksInPath().path.lowercased() }) {
            try saveCheck(!SaveFolderRef.overlaps(states.location, download) && !SaveFolderRef.overlaps(saves.location, download),
                          "Save folders must be separate from the download tree.")
        }
        let value = SaveBinding(key: try key(item.id), scope: try scope(), itemId: item.id, title: item.title, autoCapture: true,
                                content: try fingerprint(item), states: states, saves: saves, basenames: names,
                                platform: item.media?.game?.platformId ?? "unknown", memoryCards: memoryCards, root: root)
        try saveCheck(try !engine(value).launchBlocked(), "Recover this game's interrupted restore before changing its binding.")
        _ = try tree(value).list() // The real folders and the complete mappings are checked before binding.
        func publish() throws {
            try files.writeVerified("binding-history-\(SaveHash.newID()).json", value)
            try files.writeVerified(bindingFile(value.key), value)
        }
        let safety = try engine(value)
        if normalClose {
            try publish()
            if let token = try safety.sessionToken(), try safety.needsCloseConfirmation() { try safety.confirmClosed(token, normalContentCloseConfirmed: true) }
            let token = try safety.recordLaunchBaseline(try tree(value))
            try safety.confirmClosed(token, normalContentCloseConfirmed: true)
            try safety.sealStableCapture(token, baseline: try await captureBound(value).hashes)
        } else {
            // Capture before publishing. A first capture that fails leaves the game unbound, so
            // the next Play tries again instead of opening the game unprotected.
            let hashes = try await captureBound(value, backgrounded: true, deferReplay: true).hashes
            try publish()
            try safety.sealStableCapture(try safety.recordLaunchBaseline(hashes), baseline: hashes)
        }
    }

    private func sealPreviousSession() async throws {
        guard let previous = try active() else { return }
        guard let binding: SaveBinding = try files.verified(bindingFile(previous.key)) else {
            throw SaveSafetyError("The active game binding is unavailable; use the recovery controls before launching again.")
        }
        try await completeBackgroundSession(binding, previous)
    }

    // MARK: The tree of one binding

    private func tree(_ binding: SaveBinding, targets: [SaveMapping] = [], writable: Bool = false,
                      beforeWrite: @escaping () throws -> Void = { throw SaveSafetyError("A focused restore action is required.") }) throws -> BoundSaveTree {
        let names = binding.basenames
        func fileName(_ path: String) -> String { path.split(separator: "/", maxSplits: 1).last.map(String.init) ?? path }
        try saveCheck(targets.allSatisfy { target in names.filter { fileName(target.path).hasPrefix("\($0).") }.count == 1 },
                      "Every restore target must use one approved basename.")
        var delegates: [(name: String, tree: FolderSaveTree)] = []
        for name in names {
            let prefix = "\(SaveMappings.namespace(name))-"
            func local(_ mapping: SaveMapping) -> SaveMapping {
                SaveMapping(path: mapping.path, slot: String(mapping.slot.dropFirst(prefix.count)), role: mapping.role, statePath: mapping.statePath)
            }
            let cards = try binding.memoryCards.filter { $0.hasPrefix("\(name).") }.map { card in
                local(try SaveRestoreRules.standardRestoreTarget(basename: name, role: .memoryCard, slot: String(card.dropFirst(name.count + 1))))
            }
            let extra = try targets.filter { fileName($0.path).hasPrefix("\(name).") }.map { target -> SaveMapping in
                try saveCheck(target.slot.hasPrefix(prefix))
                return local(target)
            }
            try saveCheck(extra.allSatisfy { target in !cards.contains { $0.path == target.path && $0 != target } }, "The target does not match the approved card mapping.")
            let explicit = cards.filter { card in !extra.contains { $0.path == card.path } } + extra
            delegates.append((name, FolderSaveTree(states: binding.states, saves: binding.saves, basename: name, explicitMappings: explicit,
                                                   root: binding.root, beforeWrite: beforeWrite)))
        }
        return BoundSaveTree(delegates: delegates, platform: binding.platform, writable: writable, beforeWrite: beforeWrite)
    }

    private func bindings() throws -> [SaveBinding] {
        try files.names().filter { $0.hasPrefix("binding-") && $0.hasSuffix(".json") && SaveHash.isHex64(String($0.dropFirst(8).dropLast(5))) }.map { name in
            guard let binding: SaveBinding = try files.verified(name) else { throw SaveSafetyError("A save binding disappeared.") }
            return binding
        }
    }

    /// Another game's completed restore protects its files. This game may not use the same save
    /// path or a card folder shared with them.
    private func requireSeparateRestoredBindings(_ current: SaveBinding?) throws {
        for owner in try bindings() {
            if let current, owner.key == current.key { continue }
            let targets = try transaction(owner).protectedTargets()
            if targets.isEmpty { continue }
            guard let current else {
                throw SaveSafetyError("Another game has protected restored saves. Approve separate save mappings for this game, or undo that restore first.")
            }
            let names = current.basenames.map { $0.lowercased() }
            for target in targets {
                let ownerFolder = (target.path.hasPrefix("states/") ? owner.states : owner.saves).location
                let sameFolder = current.states.location == ownerFolder || current.saves.location == ownerFolder
                let filename = (target.path.split(separator: "/", maxSplits: 1).last.map(String.init) ?? target.path).lowercased()
                try saveCheck(!sameFolder || target.role != .memoryCard && !names.contains { filename.hasPrefix("\($0).") },
                              "Another restored version protects this save path or shared card folder. Undo that restore before using this game.")
            }
        }
    }

    // MARK: Launch

    /// The guarded hand-off. `start` gives the game to the other app and throws if that did not
    /// happen. The lock is held through it.
    @concurrent
    func launch(_ item: MediaItem, start: @Sendable () async throws -> Void) async throws {
        try await locked {
            var recorded: (SaveBinding, ActiveLaunch)?
            // The gate is global, not per server, so switching servers cannot pass an interrupted restore.
            try GameRestoreTransaction.requireClear(files)
            let retroArch = Self.isRetroArch(item)
            let binding = retroArch ? try binding(item.id) : nil
            try await sealPreviousSession()
            try requireSeparateRestoredBindings(binding)
            if retroArch, let binding {
                let protection = try transaction(binding).protectedIdentity()
                if binding.autoCapture || protection != nil {
                    // Binding re-read every byte of the package. Launch rebuilds the identity from
                    // the download-verified catalog, so a large game is not hashed on every Play.
                    let content = try GamePackage.declared(item.files)
                    let identity = RestoreIdentity(content: content, compatibility: Self.localCompatibility(item))
                    try protection?.requireSameVerified(identity, verifiesBuild: false)
                    try saveCheck(content == binding.content, "The game package changed. Review its save binding before launch.")
                    let engine = try engine(binding)
                    try saveCheck(!engine.launchBlocked())
                    var baseline: [String: String]?
                    if try engine.sessionToken() != nil {
                        try saveCheck(try !engine.needsCloseConfirmation(), "Confirm the previous content closed normally first.")
                        // iOS cannot tell whether the emulator was opened by hand since the last
                        // sealed capture, so the current bytes are always sealed before hand-off.
                        baseline = try await captureBound(binding, observed: identity, deferReplay: true).hashes
                    }
                    let token = try baseline.map(engine.recordLaunchBaseline) ?? engine.recordLaunchBaseline(try tree(binding))
                    let launch = ActiveLaunch(active: true, handedOff: false, key: binding.key, itemId: item.id, title: item.title, token: token,
                                              compatibility: identity.compatibility, content: binding.content)
                    try store(binding).writeVerified("launch.json", launch)
                    try files.writeVerified("active.json", launch)
                    recorded = (binding, launch)
                }
            }
            try Task.checkCancellation()
            try await start()
            if let (binding, launch) = recorded {
                var handed = launch
                handed.handedOff = true
                try store(binding).writeVerified("launch.json", handed)
                try files.writeVerified("active.json", handed)
                await environment.scheduleSync()
            }
        }
    }

    @concurrent
    func confirmClosed(_ confirmed: Bool) async throws {
        try await locked {
            try saveCheck(confirmed, "Returning to CloudShelf does not prove normal content closure.")
            guard var active = try active() else { return }
            guard let binding: SaveBinding = try files.verified(bindingFile(active.key)) else { throw SaveSafetyError("The active save binding is unavailable.") }
            try engine(binding).confirmClosed(active.token, normalContentCloseConfirmed: true)
            active.active = false
            try files.writeVerified("active.json", active)
        }
    }

    /// Runs `action`, which removes a game's download, unless a tracked session is still open.
    @concurrent
    func remove(_ itemID: String, action: @Sendable () async throws -> Void) async throws {
        try await locked {
            try saveCheck(!itemID.trimmingCharacters(in: .whitespaces).isEmpty)
            try saveCheck(try active() == nil, "Close tracked content normally before removing a game download, including after a server switch.")
            try await action()
        }
    }

    @concurrent
    func disable(_ itemID: String) async throws {
        try await locked {
            try saveCheck(try active() == nil, "Confirm tracked content closure before disabling capture.")
            try GameRestoreTransaction.requireClear(files)
            guard var binding = try binding(itemID) else { return }
            try saveCheck(try transaction(binding).protectedIdentity() == nil, "Undo the restored version before disabling its protection.")
            binding.autoCapture = false
            try files.writeVerified("binding-history-\(SaveHash.newID()).json", binding)
            try files.writeVerified(bindingFile(try key(itemID)), binding)
        }
    }

    /// The capture after the player came back from the emulator. A stable capture seals the
    /// session without claiming a normal close. False when no session of this game is open.
    @concurrent
    @discardableResult
    func captureBackgrounded(_ itemID: String) async throws -> Bool {
        try await locked {
            guard let binding = try binding(itemID), binding.autoCapture, let active = try active(), active.key == binding.key else { return false }
            try await completeBackgroundSession(binding, active)
            return true
        }
    }

    private func completeBackgroundSession(_ binding: SaveBinding, _ active: ActiveLaunch) async throws {
        let captured = try await captureBound(binding, backgrounded: true)
        try engine(binding).sealBackgroundCapture(active.token, baseline: captured.hashes)
        var ended = active
        ended.active = false
        try files.writeVerified("active.json", ended)
    }

    // MARK: Capture

    /// "Back up now".
    @concurrent
    func capture(_ item: MediaItem, confirmedClosed: Bool) async throws {
        try await locked {
            try saveCheck(confirmedClosed)
            try GameRestoreTransaction.requireClear(files)
            try saveCheck(try active() == nil, "Confirm closure of the tracked content first.")
            guard let binding = try binding(item.id) else { throw SaveSafetyError("Select the existing save folders first.") }
            try saveCheck(try fingerprint(item) == binding.content, "The game package changed. Review the binding; no source saves were changed.")
            let engine = try engine(binding)
            let token = try engine.sessionToken() ?? engine.recordLaunchBaseline(try tree(binding))
            if try engine.needsCloseConfirmation() { try engine.confirmClosed(token, normalContentCloseConfirmed: true) }
            _ = try await captureBound(binding, observed: RestoreIdentity(content: binding.content, compatibility: Self.localCompatibility(item)))
        }
    }

    private func captureBound(_ binding: SaveBinding, observed: RestoreIdentity? = nil, backgrounded: Bool = false, deferReplay: Bool = false) async throws -> SaveCaptureResult {
        try saveCheck(binding.scope == (try scope()))
        if !deferReplay { try await replayCapturedUnlocked() }
        // Room for one whole capture and its metadata is kept free. Old versions are never pruned to make it.
        try saveCheck(SaveJournalFiles.retainedBytes(under: root) <= (2 << 30) - (257 << 20), "Private captured-save storage is full. Existing versions were not pruned.")
        let id = SaveHash.newID()
        let last: CaptureSequence? = try files.verified("capture-sequence.json")
        let sequence = (last?.sequence ?? 0) + 1
        try files.writeVerified("capture-sequence.json", CaptureSequence(sequence: sequence))
        var context = CaptureContext(scope: try scope(), sequence: sequence, capture: id, itemId: binding.itemId, content: binding.content,
                                     platform: binding.platform, next: 0, queued: false, knownSlots: nil, compatibility: nil)
        let store = try store(binding)
        try store.writeVerified("capture-context-\(id).json", context)
        let engine = try engine(binding)
        let captured = backgrounded ? try engine.captureBackgrounded(try tree(binding), id: id) : try engine.capture(try tree(binding), id: id)
        let launch: ActiveLaunch? = try store.verified("launch.json")
        let session: SaveSession? = try store.verified(SaveSafety.sessionFile)
        let identity = observed ?? (backgrounded ? launch.map { RestoreIdentity(content: $0.content, compatibility: $0.compatibility) } : nil)
        // Android's rule, whole: a slot carries the launch's emulator identity only when the
        // hand-off happened, its bytes changed since the launch baseline, and the build is fully
        // known and the same. iOS never knows the build, so today every slot is uploaded with the
        // `unverified-import` placeholder, the one shape Android sends for an unknown producer.
        if let identity, let launch, let session, launch.handedOff, launch.token == session.token, launch.content == identity.content,
           launch.compatibility.verified(for: identity.compatibility) {
            var changed: [String] = []
            for file in captured.files where file.mapping.role != .thumbnail && session.baseline[file.mapping.path] != file.sha256 {
                if !changed.contains(file.mapping.slot) { changed.append(file.mapping.slot) }
            }
            context.knownSlots = changed
            context.compatibility = identity.compatibility
            try store.writeVerified("capture-context-\(id).json", context)
        }
        if !deferReplay { try await replayCapturedUnlocked() }
        return captured
    }

    /// Queues every capture that is sealed and not yet in the upload queue, oldest first.
    @concurrent
    func replayCaptured() async throws {
        try await locked { try await replayCapturedUnlocked() }
    }

    private func replayCapturedUnlocked() async throws {
        let scope = try scope()
        var work: [(store: SaveJournalFiles, name: String, context: CaptureContext)] = []
        for folder in files.names() where SaveHash.isHex64(folder) {
            let store = try SaveJournalFiles(root.appendingPathComponent(folder, isDirectory: true))
            for name in store.names() where name.hasPrefix("capture-context-") {
                guard let context: CaptureContext = try store.verified(name) else { continue }
                if context.scope == scope, !context.queued { work.append((store, name, context)) }
            }
        }
        for (store, name, saved) in work.sorted(by: { $0.context.sequence < $1.context.sequence }) {
            var context = saved
            // A capture that failed or was unstable has no sealed manifest. Its partial reads are never queued.
            guard let capture: CaptureManifest = try store.verified("capture-\(context.capture).json") else { continue }
            var order: [String] = []
            var groups: [String: [CaptureManifest.File]] = [:]
            for file in capture.files {
                if groups[file.slot] == nil { order.append(file.slot) }
                groups[file.slot, default: []].append(file)
            }
            try saveCheck((0...order.count).contains(context.next))
            for index in context.next..<order.count {
                let slot = order[index]
                var refs: [SyncFileRef] = []
                var blobs: [String: Data] = [:]
                for file in groups[slot] ?? [] {
                    guard let bytes = try store.read(file.hash), SHA256.hex(bytes) == file.hash, Int64(bytes.count) == file.size else {
                        throw SaveSafetyError("Staged save is corrupt.")
                    }
                    blobs[file.hash] = bytes
                    refs.append(SyncFileRef(role: file.role, mapping: file.path, sha256: file.hash, size: file.size, stateSha256: file.stateHash))
                }
                // The chosen game is no proof of who made an old slot. Only slots seen changing
                // during a launch carry that launch's record.
                let known = context.knownSlots?.contains(slot) == true
                let compatibility = known ? (context.compatibility ?? .unverified(platform: context.platform)) : .unverified(platform: context.platform)
                _ = try await environment.queue(context.itemId, context.content, slot, compatibility, refs, blobs)
                context.next = index + 1
                try store.writeVerified(name, context)
            }
            context.queued = true
            try store.writeVerified(name, context)
        }
    }

    // MARK: Restore

    func versions(_ itemID: String) async -> [GameVersionRow] { await environment.versions(itemID) }

    /// Whether this device may write a state of this version. Android compares emulator builds.
    /// iOS has no build to compare, so a state goes back only to the device that made it.
    ///
    /// The device ID alone does not say who made it: "Keep this version on the server" queues a
    /// copy of any device's version under this device's ID. So the record must also name no
    /// emulator build, as every capture made here does, and no other device may have published
    /// the same state bytes for this game first. `rows` are the game's versions.
    func stateRestorableHere(_ record: SyncRecord, among rows: [GameVersionRow]) -> Bool {
        guard record.device == environment.device else { return false }
        if let made = record.compatibility, [made.package, made.packageVersion, made.core, made.coreVersion, made.coreBuild, made.architecture]
            .contains(where: SaveCompatibility.known) { return false }
        let states = Set((record.files ?? []).filter { $0.role == SaveRole.state.rawValue }.map(\.sha256))
        let first = rows.filter { row in row.revision != nil && (row.record.files ?? []).contains { $0.role == SaveRole.state.rawValue && states.contains($0.sha256) } }
            .min { ($0.revision ?? 0) < ($1.revision ?? 0) }
        return first.map { $0.record.device == environment.device } ?? true
    }

    static func stateRefusal(_ source: SaveCompatibility) -> String {
        "This save state was made on another device by \(source.coreDescription). CloudShelf can't check the core on this \(Platform.device), so it can't be restored here. Its in-game save can be."
    }

    /// Step 2 of the guided restore. Returns the review's id. From here every launch is blocked
    /// until the restore is applied or cancelled.
    @concurrent
    func prepareRestore(_ item: MediaItem, operation: String, sourcePath: String, basename: String, slot: String, preview: Bool, confirmedClosed: Bool) async throws -> String {
        try await locked {
            try saveCheck(confirmedClosed)
            try saveCheck(try active() == nil)
            try GameRestoreTransaction.requireClear(files)
            guard let binding = try binding(item.id) else { throw SaveSafetyError("Approve the existing game save folders first.") }
            try requireSeparateRestoredBindings(binding)
            try saveCheck(binding.basenames.contains(basename))
            let listed = await environment.versions(item.id)
            let rows = listed.filter { $0.record.operation == operation }
            try saveCheck(rows.count == 1)
            let version = try ValidatedSaveVersion(rows[0].record)
            let current = try restoreIdentity(item)
            try saveCheck(version.identity.content == current.content, "This version belongs to a different game package.")
            try saveCheck(current.content == binding.content)
            let sources = version.files.filter { $0.mapping.path == sourcePath }
            try saveCheck(sources.count == 1)
            let source = sources[0]
            let target = try SaveRestoreRules.standardRestoreTarget(basename: basename, role: source.mapping.role, slot: slot)
            if source.mapping.role == .memoryCard, slot != "srm", slot != "sav" {
                let name = target.path.split(separator: "/", maxSplits: 1).last.map(String.init) ?? ""
                try saveCheck(binding.memoryCards.contains(name), "Approve this exact card filename in the save binding first.")
            }
            let selected = try version.select(sourcePath: sourcePath, target: target, includePreview: preview)
            if selected.contains(where: { $0.mapping.role == .state || $0.mapping.role == .thumbnail }) {
                try saveCheck(stateRestorableHere(version.record, among: listed), Self.stateRefusal(version.identity.compatibility))
            }
            let store = try store(binding)
            for file in selected {
                guard let bytes = await environment.savedBlob(file.sha256, file.size) else { throw SaveSafetyError("Download and verify this version before restore review.") }
                if !store.exists(file.sha256) {
                    try saveCheck(SaveJournalFiles.retainedBytes(under: root) + Int64(bytes.count) <= 2 << 30, "Private save storage is full. No versions were pruned.")
                    try store.write(file.sha256, bytes)
                }
            }
            // The slots as they are now go into the upload queue before anything is replaced.
            _ = try await captureBound(binding)
            // The review records this device's identity: the restored files are protected for it.
            return try transaction(binding).prepare(try tree(binding, targets: selected.map(\.mapping), writable: true), selected: selected, source: current, current: current)
        }
    }

    /// Step 4. `sourceAccessAllowed` is asked before every write; false stops the restore.
    @concurrent
    func applyRestore(_ item: MediaItem, review: String, confirmedClosed: Bool, sourceAccessAllowed: @escaping @Sendable () -> Bool) async throws {
        try await locked {
            try saveCheck(confirmedClosed)
            try saveCheck(try active() == nil)
            guard let binding = try binding(item.id) else { throw SaveSafetyError("The restore binding is missing.") }
            try requireSeparateRestoredBindings(binding)
            let transaction = try transaction(binding)
            let tree = try tree(binding, targets: try transaction.targets(review), writable: true) {
                try saveCheck(sourceAccessAllowed(), "Restore lost focus. Review recovery before launch.")
            }
            try transaction.apply(review, tree, current: try restoreIdentity(item))
            await environment.scheduleSync()
        }
    }

    @concurrent
    func reviewRecovery(_ itemID: String) async throws -> RecoveryReview {
        try await locked {
            try saveCheck(try active() == nil, "Confirm normal closure of tracked content first.")
            let pending = try GameRestoreTransaction.pending(files)
            var binding: SaveBinding?
            if let pending {
                binding = try files.verified(bindingFile(pending.key))
            } else if let own = try self.binding(itemID), try self.transaction(own).protectionReview() != nil {
                binding = own
            } else {
                binding = try bindings().first { try self.transaction($0).protectionReview() != nil }
            }
            guard let binding else { throw SaveSafetyError("The saved recovery binding is unavailable.") }
            let transaction = try transaction(binding)
            guard let review = try pending?.review ?? transaction.protectionReview() else { throw SaveSafetyError("No restore needs recovery or undo.") }
            let tree = try tree(binding, targets: try transaction.targets(review), writable: true)
            return RecoveryReview(key: binding.key, review: review, title: binding.title, hashes: try engine(binding).hashes(tree),
                                  targets: try transaction.recoveryTargets(review).map { .init(path: $0.path, before: $0.before) })
        }
    }

    @concurrent
    func recover(_ review: RecoveryReview, confirmedClosed: Bool, sourceAccessAllowed: @escaping @Sendable () -> Bool) async throws {
        try await locked {
            try saveCheck(confirmedClosed)
            try saveCheck(try active() == nil)
            try saveCheck(SaveHash.isHex64(review.key))
            guard let binding: SaveBinding = try files.verified(bindingFile(review.key)) else { throw SaveSafetyError("Recovery binding is unavailable.") }
            let transaction = try transaction(binding)
            let pending = try GameRestoreTransaction.pending(files)
            try saveCheck(try (pending?.review ?? transaction.protectionReview()) == review.review, "Recovery changed. Review it again.")
            let safety = try engine(binding)
            if let token = try safety.sessionToken(), try safety.needsCloseConfirmation() { try safety.confirmClosed(token, normalContentCloseConfirmed: true) }
            let tree = try tree(binding, targets: try transaction.targets(review.review), writable: true) {
                try saveCheck(sourceAccessAllowed(), "Recovery lost focus. Review it again before launch.")
            }
            try transaction.recover(tree, reviewedCurrent: review.hashes, undoCompleted: true)
            await environment.scheduleSync()
        }
    }
}

/// The trees of every approved file name of one game as one tree. Slots get their per-name
/// prefix, and a PlayStation `.srm` is a memory card.
nonisolated final class BoundSaveTree: SaveTree {
    private let delegates: [(name: String, tree: FolderSaveTree)]
    private let platform: String
    private let writable: Bool
    private let beforeWrite: () throws -> Void

    init(delegates: [(name: String, tree: FolderSaveTree)], platform: String, writable: Bool, beforeWrite: @escaping () throws -> Void) {
        self.delegates = delegates
        self.platform = platform
        self.writable = writable
        self.beforeWrite = beforeWrite
    }

    private func mappings(allowed: Bool) throws -> [SaveMapping] {
        var result: [SaveMapping] = []
        for (name, tree) in delegates {
            for mapping in try allowed ? tree.allowedMappings() : tree.list() {
                let role: SaveRole = platform == "psx" && mapping.role == .battery && mapping.path.hasSuffix(".srm") ? .memoryCard : mapping.role
                result.append(SaveMapping(path: mapping.path, slot: "\(SaveMappings.namespace(name))-\(mapping.slot)", role: role, statePath: mapping.statePath))
            }
        }
        try saveCheck(Set(result.map { $0.path.lowercased() }).count == result.count, "Save aliases overlap.")
        return result
    }

    func list() throws -> [SaveMapping] { try mappings(allowed: false) }
    func allowedMappings() throws -> [SaveMapping] { try mappings(allowed: true) }

    private func delegate(_ path: String) throws -> FolderSaveTree {
        let owners = try delegates.filter { try $0.tree.allowedMappings().contains { $0.path == path } }
        try saveCheck(owners.count == 1)
        return owners[0].tree
    }

    func read(_ path: String) throws -> Data? { try delegate(path).read(path) }
    func replace(_ path: String, _ bytes: Data) throws { throw SaveSafetyError("A reviewed replacement is required.") }

    func replaceReviewed(_ path: String, _ bytes: Data, expected: String?) throws {
        try saveCheck(writable)
        try beforeWrite()
        try delegate(path).replaceReviewed(path, bytes, expected: expected)
    }

    func replaceWithCreationEvidence(_ path: String, _ bytes: Data, expected: String?, created: (CreationEvidence) throws -> Void) throws {
        try saveCheck(writable)
        try beforeWrite()
        try delegate(path).replaceWithCreationEvidence(path, bytes, expected: expected, created: created)
    }

    func removeCreated(_ path: String, evidence: CreationEvidence, expected: String) throws {
        try saveCheck(writable)
        try beforeWrite()
        try delegate(path).removeCreated(path, evidence: evidence, expected: expected)
    }

    func remove(_ path: String) throws {
        try saveCheck(writable)
        try delegate(path).remove(path)
    }
}
