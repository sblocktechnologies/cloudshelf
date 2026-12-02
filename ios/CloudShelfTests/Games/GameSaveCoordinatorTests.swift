import CryptoKit
import Foundation
import Testing
@testable import CloudShelf

// The rules around the engine (Android's GameSaveVersionTest, GameSaveUiTest, VerifiedGamePackageTest,
// GameOperationStateTest and GameLaunchValidationTest), the folder adapter, and the coordinator
// over real folders with the real upload queue.

@Suite struct GameSaveVersionTests {
    private let state = saveSha("state")

    private func record(_ files: [SyncFileRef], device: String = "phone") -> SyncRecord {
        SyncRecord(operation: "op", itemId: "game", content: saveSha("package"), kind: "game", slot: "source-auto", device: device, baseRevision: 0,
                   compatibility: SaveCompatibility(platform: "gba", disc: "disc", package: "package", packageVersion: "unknown", core: "core",
                                                    coreVersion: "unknown", coreBuild: "unknown", architecture: "unknown"), files: files)
    }
    private func ref(_ path: String, _ role: String, hash: String? = nil, stateHash: String? = nil) -> SyncFileRef {
        SyncFileRef(role: role, mapping: path, sha256: hash ?? state, size: 5, stateSha256: stateHash)
    }

    @Test func stateAndItsPreviewCanBeMappedOnlyToAnExplicitLocalSlot() throws {
        let source = try ValidatedSaveVersion(record([ref("states/source.state99", "state"),
                                                      ref("states/source.state99.png", "thumbnail", hash: saveSha("image"), stateHash: state)]))
        let target = try SaveRestoreRules.standardRestoreTarget(basename: "approved local", role: .state, slot: "auto")
        let selected = try source.select(sourcePath: "states/source.state99", target: target, includePreview: true)
        #expect(selected.first?.mapping.path == "states/approved local.state.auto")
        #expect(selected.last?.mapping.statePath == target.path)
        #expect(selected.last?.stateSha256 == state)
        #expect(!source.identity.compatibility.verified(for: source.identity.compatibility))
    }

    @Test func escapesAmbiguousMappingsAndOrphanPreviewsAreRejected() {
        expectRefused { _ = try ValidatedSaveVersion(record([ref("../save", "state")])) }
        expectRefused { _ = try ValidatedSaveVersion(record([ref("states/save", "state"), ref("states/SAVE", "state")])) }
        expectRefused { _ = try ValidatedSaveVersion(record([ref("states/save", "thumbnail", stateHash: state)])) }
    }

    @Test func batteryAndCardFormatsCannotBeRenamedToAnotherSuffix() throws {
        let source = try ValidatedSaveVersion(record([ref("saves/source.sav", "battery")]))
        expectRefused { _ = try source.select(sourcePath: "saves/source.sav", target: try SaveRestoreRules.standardRestoreTarget(basename: "local", role: .battery, slot: "srm"), includePreview: false) }
        let same = try source.select(sourcePath: "saves/source.sav", target: try SaveRestoreRules.standardRestoreTarget(basename: "local", role: .battery, slot: "sav"), includePreview: false)
        #expect(same.map(\.mapping.path) == ["saves/local.sav"])
    }

    @Test func explicitNumberedTargetsRemainDistinctAndDoNotUseNumericMaximums() throws {
        #expect(try SaveRestoreRules.standardRestoreTarget(basename: "local", role: .state, slot: "1") != SaveRestoreRules.standardRestoreTarget(basename: "local", role: .state, slot: "01"))
        #expect(try SaveRestoreRules.standardRestoreTarget(basename: "local", role: .state, slot: "999999999999").path == "states/local.state999999999999")
        expectRefused { _ = try SaveRestoreRules.standardRestoreTarget(basename: "../local", role: .state, slot: "auto") }
    }

    @Test func explicitCardBanksHaveDistinctSlotsAndCannotTargetSettings() throws {
        let first = try SaveRestoreRules.standardRestoreTarget(basename: "shared", role: .memoryCard, slot: "0.mcr")
        let second = try SaveRestoreRules.standardRestoreTarget(basename: "shared", role: .memoryCard, slot: "1.mcr")
        #expect(first.path == "saves/shared.0.mcr")
        #expect(first.slot != second.slot)
        expectRefused { _ = try SaveRestoreRules.standardRestoreTarget(basename: "retroarch", role: .memoryCard, slot: "cfg") }
        expectRefused { _ = try SaveRestoreRules.standardRestoreTarget(basename: "shared", role: .memoryCard, slot: "../0.mcr") }
    }
}

@Suite struct GameSaveUiTests {
    private func row(local: Bool = false, acknowledged: Bool = false, needsAttention: Bool = false, revision: Int64? = nil, created: String? = nil,
                     queuedAt: Date? = nil, sync: Bool = true) -> SaveVersionRow {
        let record = SyncRecord(operation: "op", itemId: "game", content: saveSha("p"), kind: "game", slot: "0123456789abcdef-auto", device: "d", baseRevision: 0,
                                compatibility: .unverified(platform: "gba"), files: [SyncFileRef(role: "state", mapping: "states/Game.state.auto", sha256: saveSha("s"), size: 1)])
        return SaveVersionRow(GameVersionRow(record: record, local: local, queuedAt: queuedAt, revision: revision, acknowledged: acknowledged, created: created,
                                             needsAttention: needsAttention), syncEnabled: sync)
    }

    @Test func slotsReadAsPlayerWords() {
        #expect(SaveLabels.slot("0123456789abcdef-auto") == "Auto save state")
        #expect(SaveLabels.slot("0123456789abcdef-manual") == "Save state")
        #expect(SaveLabels.slot("0123456789abcdef-number-3") == "Save state 3")
        #expect(SaveLabels.slot("0123456789abcdef-battery-srm") == "In-game save")
        #expect(SaveLabels.slot("rtc") == "Clock data")
        #expect(SaveLabels.slot("0123456789abcdef-battery-srm", roles: ["memory-card"]) == "Memory card")
    }

    @Test func statusKeepsThePanelsPrecedence() {
        #expect(row(needsAttention: true).status == .needsChoice)
        #expect(row(revision: 4, created: "2026-10-20T10:00:00.5Z").status == .onServer)
        #expect(row(local: true, acknowledged: true, revision: 7, created: "2026-10-20T10:00:00Z").status == .backedUp)
        #expect(row(local: true, sync: false).status == .onDevice)
        #expect(row(local: true).status == .waiting)
    }

    @Test func timesComeFromTheServerThenTheQueue() {
        let queued = Date(timeIntervalSince1970: 5)
        #expect(row(local: true, acknowledged: true, revision: 7, created: "2026-10-20T10:00:00Z", queuedAt: queued).time == Date(timeIntervalSince1970: 1_792_490_400))
        #expect(row(local: true, queuedAt: queued).time == queued)
        #expect(row(local: true).time == nil)
        #expect(row(local: true, acknowledged: true, revision: 7).revision == 7)
        #expect(SaveLabels.time(nil) == "Time unknown")
    }

    @Test func sizesAreShort() {
        #expect(SaveLabels.size(13) == "13 B")
        #expect(SaveLabels.size(131_072) == "128 KB")
        #expect(SaveLabels.size(8 << 20) == "8.0 MB")
    }

    @Test func devicesAreNamedFromTheirIDs() {
        #expect(SaveLabels.device("abc", own: "abc", thisDevice: "iPhone") == "this iPhone")
        #expect(SaveLabels.device("mac-1", own: "abc") == "a Mac")
        #expect(SaveLabels.device("ipad-1", own: "abc") == "an iPad")
        #expect(SaveLabels.device("0b0e6a53", own: "abc") == "another device")
    }
}

@Suite struct GamePackageTests {
    private let bytes: [(String, Data)] = [
        ("psx/disc/game.cue", Data("FILE \"Track 01.bin\" BINARY\nFILE \"Track 02.bin\" BINARY\n".utf8)),
        ("psx/disc/Track 01.bin", Data([1, 2])), ("psx/disc/Track 02.bin", Data([3, 4])),
    ]

    private func files(_ values: [(String, Data)]) -> [MediaFile] {
        testGameItem(platform: "psx", files: values.enumerated().map { index, value in
            (index == 0 ? "primary" : "disc-data", value.0, value.1.count, SHA256.hex(value.1))
        }).files
    }

    @Test func readsAndHashesEveryCuePayload() throws {
        let files = files(bytes)
        var read: [String] = []
        let lookup = Dictionary(uniqueKeysWithValues: bytes)
        let identity = try GamePackage.verified(files) { file in read.append(file.relativePath); return lookup[file.relativePath] }
        #expect(read == files.map(\.relativePath))
        #expect(identity == ContentIdentity.v1(files.map { .init(role: $0.role, ordinal: $0.order, path: $0.relativePath, size: $0.size, sha256: $0.sha256) }))
        #expect(try GamePackage.declared(files) == identity)
    }

    @Test func rejectsAMissingCueSiblingEvenWhenEverySuppliedFileHasAValidHash() {
        let lookup = Dictionary(uniqueKeysWithValues: bytes)
        expectRefused { _ = try GamePackage.verified(Array(files(bytes).dropLast())) { lookup[$0.relativePath] } }
    }

    @Test func rejectsChangedBytesAndEscapingCueReferences() {
        let lookup = Dictionary(uniqueKeysWithValues: bytes)
        expectRefused { _ = try GamePackage.verified(files(bytes)) { $0.relativePath.hasSuffix("02.bin") ? Data([7, 8]) : lookup[$0.relativePath] } }
        let unsafe = [("game.cue", Data("FILE \"../outside.bin\" BINARY\n".utf8))]
        expectRefused { _ = try GamePackage.verified(files(unsafe)) { _ in unsafe[0].1 } }
    }
}

@Suite struct GameLaunchRuleTests {
    @Test func launchAndRemoveAreSerializedUntilActiveOperationFinishes() {
        var state = GameOperationState()
        let started = state.tryStart(.launch)
        #expect(started && state.isActive)
        let second = state.tryStart(.remove)
        #expect(!second)
        #expect(state.active == .launch)
        state.finish(.launch)
        #expect(!state.isActive && state.active == nil)
        let remove = state.tryStart(.remove)
        let launch = state.tryStart(.launch)
        #expect(remove && !launch)
    }

    @Test func staleCompletionCannotReleaseADifferentOperation() {
        var state = GameOperationState()
        _ = state.tryStart(.remove)
        state.finish(.launch)
        #expect(state.active == .remove)
    }

    private var cueAndBin: [MediaFile] {
        testGameItem(platform: "psx", files: [("primary", "game.cue", 1, saveSha("c")), ("data", "game.bin", 1, saveSha("b"))]).files
    }
    private func url(_ file: MediaFile) -> URL { URL(fileURLWithPath: "/games/\(file.name)") }

    @Test func descriptorLaunchChecksPrimaryAndEverySiblingInCatalogOrder() throws {
        var checked: [String] = []
        let local = try GameLaunchRules.requireReadableGameFiles(cueAndBin, local: url) { checked.append($0.lastPathComponent); return true }
        #expect(checked == ["game.cue", "game.bin"])
        #expect(local.map(\.name) == ["game.cue", "game.bin"])
    }

    @Test func unreadableDescriptorSiblingNamesTheMissingFile() {
        #expect(throws: SaveSafetyError("The downloaded file game.bin is unavailable. Check the storage folder, or remove and download the game again.")) {
            _ = try GameLaunchRules.requireReadableGameFiles(cueAndBin, local: url) { $0.pathExtension == "cue" }
        }
    }

    @Test func aFileThatIsNotOnTheDeviceIsAnIncompleteDownload() {
        #expect(throws: SaveSafetyError("The game download is incomplete (game.bin is missing). Remove and download it again.")) {
            _ = try GameLaunchRules.requireReadableGameFiles(cueAndBin, local: { $0.name == "game.bin" ? nil : url($0) }) { _ in true }
        }
        #expect(throws: SaveSafetyError("No downloaded game files are available")) {
            _ = try GameLaunchRules.requireReadableGameFiles([], local: url) { _ in true }
        }
    }

    @Test func launchersAreNamedAndOnlyRetroArchIsOffered() throws {
        #expect(GameLaunchRules.launcherDisplayName("retroarch") == "RetroArch")
        #expect(GameLaunchRules.launcherDisplayName("play") == "Play!")
        #expect(GameLaunchRules.launcherDisplayName("dolphin") == "Dolphin")
        #expect(GameLaunchRules.launcherDisplayName("some-thing") == "Some thing")
        try GameLaunchRules.requireSupported("retroarch")
        #expect(throws: SaveSafetyError("Not playable on this device")) { try GameLaunchRules.requireSupported("play") }
        #expect(throws: SaveSafetyError("Not playable on this device")) { try GameLaunchRules.requireSupported("dolphin") }
        #expect(throws: SaveSafetyError("Unsupported launcher: xemu")) { try GameLaunchRules.requireSupported("xemu") }
    }

    @Test func emulatorLinksAreBuiltFromTheGame() {
        let folder = "/private/var/mobile/Containers/Data/Application/ABC/Documents/RetroArch"
        #expect(GameLaunchRules.retroArchGameURL(folder: folder, fileName: "Pokemon Emerald (USA).gba")?.absoluteString
                == "retroarch://game/~/Documents/RetroArch/downloads/Pokemon%20Emerald%20(USA).gba")
        #expect(GameLaunchRules.retroArchGameURL(folder: "/somewhere/else", fileName: "a.gba") == nil)
        #expect(GameLaunchRules.deltaGameURL(sha1: "abc")?.absoluteString == "delta://game/abc")
        #expect(GameLaunchRules.provenanceGameURL(md5: "abc")?.absoluteString == "provenance://open?md5=abc")
    }

    @Test func downloadedGamesAreCopiedForOtherAppsUnderTheirCatalogNames() throws {
        let source = saveTempDirectory("offline")
        let root = saveTempDirectory("documents")
        let item = testGameItem(platform: "psx", files: [("primary", "psx/Disc/game.cue", 3, saveSha("cue")), ("disc-data", "psx/Disc/Track 01.bin", 3, saveSha("bin"))])
        for file in item.files { try Data(file.name.hasSuffix("cue") ? "cue".utf8 : "bin".utf8).write(to: source.appendingPathComponent(file.name)) }
        let copies = try GameFiles.expose(item, source: { source.appendingPathComponent($0.name) }, root: root)
        #expect(copies.map(\.lastPathComponent) == ["game.cue", "Track 01.bin"])
        #expect(copies[0].deletingLastPathComponent() == GameFiles.folder(for: item, root: root))
        #expect(copies[0].path.hasSuffix("Game Boy Advance/Pokemon Emerald/game.cue"))
        #expect(try Data(contentsOf: copies[1]) == Data("bin".utf8))
        // A second pass keeps the copies. Removing the game removes them and the empty platform folder.
        _ = try GameFiles.expose(item, source: { source.appendingPathComponent($0.name) }, root: root)
        GameFiles.remove(item, root: root)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        #expect(GameFiles.safeName("a/b:c?.") == "a_b_c_")
    }
}

@Suite struct GameParityRuleTests {
    @Test func aReturnCapturesOnlyAfterTheAppReallyLeftOrInANewRun() {
        // Handed off by this run and still in front: a stray activation must not end the session.
        #expect(!GameLaunchRules.capturesOnReturn(handedOffHere: true, wentToBackground: false))
        #expect(GameLaunchRules.capturesOnReturn(handedOffHere: true, wentToBackground: true))
        // A new run after the system ended the app under the emulator.
        #expect(GameLaunchRules.capturesOnReturn(handedOffHere: false, wentToBackground: false))
    }

    @Test func preparationHasAndroidsLimitsAndMessage() async throws {
        #expect(GameLaunchDeadline.files == .seconds(8) && GameLaunchDeadline.saves == .seconds(90))
        let message = "Checking the downloaded game timed out. Confirm the storage folder is available and try again."
        await #expect(throws: SaveSafetyError(message)) {
            try await GameLaunchDeadline.run(.milliseconds(50)) { _ in try await Task.sleep(for: .seconds(30)) }
        }
        // Past the timed part the work has no limit: the hand-off waits on the player.
        let value = try await GameLaunchDeadline.run(.milliseconds(50)) { reached in
            reached()
            try await Task.sleep(for: .milliseconds(200))
            return 7
        }
        #expect(value == 7)
        // Work that ends in time passes its own error on.
        await #expect(throws: SaveSafetyError("own")) { try await GameLaunchDeadline.run(.seconds(5)) { _ in throw SaveSafetyError("own") } }
    }

    @Test func removingADownloadAlsoRemovesItsCopiesInRetroArch() throws {
        let source = saveTempDirectory("offline")
        let retroArch = saveTempDirectory("retroarch")
        let item = testGameItem(platform: "psx", files: [("primary", "psx/Disc/game.cue", 3, saveSha("cue")), ("disc-data", "psx/Disc/Track 01.bin", 3, saveSha("bin"))])
        let files = try item.files.map { file -> GameLaunchRules.LocalFile in
            let url = source.appendingPathComponent(file.name)
            try Data(file.name.hasSuffix("cue") ? "cue".utf8 : "bin".utf8).write(to: url)
            return .init(id: file.id, name: file.name, url: url)
        }
        let root = SaveFolderRef(plain: retroArch)
        try GameFiles.putInRetroArch(files, root: root)
        let downloads = retroArch.appendingPathComponent("downloads")
        #expect(try Data(contentsOf: downloads.appendingPathComponent("Track 01.bin")) == Data("bin".utf8))
        // Changing RetroArch's copy leaves the download as it was.
        try Data("patched".utf8).write(to: downloads.appendingPathComponent("game.cue"))
        #expect(try Data(contentsOf: files[0].url) == Data("cue".utf8))
        // Another game's file and a file of another size stay.
        try Data("other".utf8).write(to: downloads.appendingPathComponent("other.gba"))
        GameFiles.removeFromRetroArch(item, root: root)
        #expect(try FileManager.default.contentsOfDirectory(atPath: downloads.path).sorted() == ["game.cue", "other.gba"])
    }

    @Test func thePlayersCoreForAPlatformPicksTheSaveFolders() throws {
        let defaults = UserDefaults(suiteName: "core-\(UUID().uuidString)")!
        let item = testGameItem()
        #expect(RetroArchFolder.coreKey("gba") == "core_gba")
        #expect(RetroArchFolder.core(for: item, defaults: defaults) == "mgba_libretro_android.so")
        RetroArchFolder.setCore("  gpSP ", platform: "gba", defaults: defaults)
        #expect(defaults.string(forKey: "core_gba") == "gpSP" && RetroArchFolder.core(for: item, defaults: defaults) == "gpSP")
        #expect(RetroArchFolder.core(for: testGameItem(platform: "snes"), defaults: defaults) == "mgba_libretro_android.so")
        // The folders follow the name.
        let root = saveTempDirectory("retroarch")
        for path in ["states/mGBA", "saves/mGBA", "states/gpSP", "saves/gpSP"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        let found = try RetroArchFolder.coreFolders(root: SaveFolderRef(plain: root), suggestedCore: RetroArchFolder.core(for: item, defaults: defaults))
        #expect(found.saves.path.hasSuffix("/saves/gpSP"))
        // An empty name goes back to the server's core.
        RetroArchFolder.setCore(" ", platform: "gba", defaults: defaults)
        #expect(defaults.object(forKey: "core_gba") == nil && RetroArchFolder.core(for: item, defaults: defaults) == "mgba_libretro_android.so")
    }

    @MainActor @Test func everyTouchInAWindowReachesTheActivityTrackers() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let watch = InteractionWatch()
        window.addGestureRecognizer(watch)
        #expect(!watch.cancelsTouchesInView && !watch.delaysTouchesBegan && !watch.delaysTouchesEnded)
        #expect(!watch.canPrevent(UITapGestureRecognizer()) && !watch.canBePrevented(by: UITapGestureRecognizer()))
        var touches = 0
        let before = InteractionWatch.action
        defer { InteractionWatch.action = before }
        InteractionWatch.action = { touches += 1 }
        watch.touchesBegan([], with: UIEvent())
        #expect(touches == 1)
    }
}

@Suite struct FolderSaveTreeTests {
    private func folders() throws -> (states: URL, saves: URL) {
        let root = saveTempDirectory("retroarch")
        let states = root.appendingPathComponent("states/mGBA"), saves = root.appendingPathComponent("saves/mGBA")
        for url in [states, saves] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        return (states, saves)
    }

    private func tree(_ f: (states: URL, saves: URL), explicit: [SaveMapping] = [], allow: Bool = true) -> FolderSaveTree {
        FolderSaveTree(states: SaveFolderRef(plain: f.states), saves: SaveFolderRef(plain: f.saves), basename: "Game", explicitMappings: explicit) {
            if !allow { throw SaveSafetyError("Restore lost focus. Review recovery before launch.") }
        }
    }

    @Test func listsOnlyThisGamesKnownFilesAndRefusesUnmappedOnes() throws {
        let f = try folders()
        try Data("s".utf8).write(to: f.states.appendingPathComponent("Game.state.auto"))
        try Data("p".utf8).write(to: f.states.appendingPathComponent("Game.state.auto.png"))
        try Data("b".utf8).write(to: f.saves.appendingPathComponent("Game.srm"))
        try Data("o".utf8).write(to: f.saves.appendingPathComponent("Other.srm"))
        #expect(Set(try tree(f).list().map(\.path)) == ["states/Game.state.auto", "states/Game.state.auto.png", "saves/Game.srm"])
        #expect(try tree(f).read("saves/Game.srm") == Data("b".utf8))
        expectRefused { _ = try tree(f).read("saves/Other.srm") }
        try Data("c".utf8).write(to: f.saves.appendingPathComponent("Game.mcr"))
        #expect(throws: SaveSafetyError("This core has an unmapped save file. Add a verified core mapping before capture. No files were changed.")) { _ = try tree(f).list() }
        let card = SaveMapping(path: "saves/Game.mcr", slot: "memory-card-x", role: .memoryCard)
        #expect(try tree(f, explicit: [card]).list().contains(card))
    }

    @Test func replacesOnlyWhenTheOpenFileStillHasTheReviewedBytes() throws {
        let f = try folders()
        let file = f.saves.appendingPathComponent("Game.srm")
        try Data("old".utf8).write(to: file)
        let t = tree(f)
        #expect(throws: SaveSafetyError("The open target changed at the write boundary. No bytes were replaced.")) {
            try t.replaceReviewed("saves/Game.srm", Data("new".utf8), expected: saveSha("other"))
        }
        #expect(try Data(contentsOf: file) == Data("old".utf8))
        try t.replaceReviewed("saves/Game.srm", Data("new".utf8), expected: saveSha("old"))
        #expect(try Data(contentsOf: file) == Data("new".utf8))
        // A write is refused once the app is no longer in front.
        #expect(throws: SaveSafetyError("Restore lost focus. Review recovery before launch.")) {
            try tree(f, allow: false).replaceReviewed("saves/Game.srm", Data("x".utf8), expected: saveSha("new"))
        }
        #expect(try Data(contentsOf: file) == Data("new".utf8))
    }

    @Test func aCreatedFileIsRemovedOnlyWithItsOwnReceipt() throws {
        let f = try folders()
        let target = SaveMapping(path: "states/Game.state5", slot: "number-5", role: .state)
        #expect(throws: SaveSafetyError("This file is not in the opted-in game mapping.")) {
            try tree(f).replaceWithCreationEvidence("states/Game.state5.png", Data("x".utf8), expected: nil) { _ in }
        }
        let t = tree(f, explicit: [target])
        var receipt: CreationEvidence?
        try t.replaceWithCreationEvidence(target.path, Data("made".utf8), expected: nil) { receipt = $0 }
        let evidence = try #require(receipt)
        #expect(evidence.path == target.path && evidence.name == "Game.state5" && evidence.inode != 0)
        // Another file put in its place is not the one this app made.
        let file = f.states.appendingPathComponent("Game.state5")
        try FileManager.default.removeItem(at: file)
        try Data("made".utf8).write(to: file)
        #expect(throws: SaveSafetyError("This is not the created file. The source was preserved; recovery remains unresolved.")) {
            try tree(f, explicit: [target]).removeCreated(target.path, evidence: evidence, expected: saveSha("made"))
        }
        #expect(FileManager.default.fileExists(atPath: file.path))
        // The real one goes.
        let second = SaveMapping(path: "states/Game.state6", slot: "number-6", role: .state)
        let t2 = tree(f, explicit: [second])
        try t2.replaceWithCreationEvidence(second.path, Data("made".utf8), expected: nil) { receipt = $0 }
        try t2.removeCreated(second.path, evidence: try #require(receipt), expected: saveSha("made"))
        #expect(!FileManager.default.fileExists(atPath: f.states.appendingPathComponent("Game.state6").path))
    }

    @Test func findsTheCoreFoldersInsideTheRetroArchFolder() throws {
        let root = saveTempDirectory("retroarch")
        let defaults = UserDefaults(suiteName: "retroarch-\(UUID().uuidString)")!
        #expect(throws: SaveSafetyError("Choose the RetroArch folder, not a state or game folder.")) { try RetroArchFolder.persist(root, defaults: defaults, bookmarked: false) }
        for path in ["states/mGBA", "saves/mGBA", "saves/Genesis Plus GX"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        let ref = try RetroArchFolder.persist(root, defaults: defaults, bookmarked: false)
        #expect(RetroArchFolder.remembered(defaults) == ref)
        let found = try RetroArchFolder.coreFolders(root: ref, suggestedCore: "mgba_libretro_android.so")
        #expect(found.states.path.hasSuffix("/states/mGBA") && found.saves.path.hasSuffix("/saves/mGBA"))
        #expect(RetroArchFolder.requestedCore("genesis_plus_gx_libretro_android.so") == RetroArchFolder.requestedCore("Genesis Plus GX"))
        #expect(throws: SaveSafetyError("RetroArch has no snes9x save folder yet.")) { _ = try RetroArchFolder.coreFolders(root: ref, suggestedCore: "snes9x_libretro_android.so") }
        #expect(throws: SaveSafetyError("This game's RetroArch core is not configured.")) { _ = try RetroArchFolder.coreFolders(root: ref, suggestedCore: nil) }
    }
}

nonisolated final class Flag: @unchecked Sendable { var value = false }

/// One device: a RetroArch folder, a downloaded game, the coordinator and the real upload queue.
@MainActor
final class SaveDevice {
    let root = saveTempDirectory("device")
    let item: MediaItem
    let store: GameSaveStore
    let coordinator: GameSaveCoordinator
    let retroArch: URL
    let deviceID: String

    var states: URL { retroArch.appendingPathComponent("states/mGBA") }
    var saves: URL { retroArch.appendingPathComponent("saves/mGBA") }
    let basename = "Pokemon Emerald (USA)"

    init(item: MediaItem = testGameItem(), deviceID: String = "ios-test", retroArch: URL? = nil, client: APIClient? = nil, hasFolder: Bool = true) throws {
        self.item = item
        self.deviceID = deviceID
        self.retroArch = retroArch ?? root.appendingPathComponent("Documents/RetroArch")
        let offline = root.appendingPathComponent("Offline")
        for file in item.files {
            let url = offline.appendingPathComponent(item.id).appendingPathComponent(file.name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("rom".utf8).write(to: url)
        }
        for url in [self.retroArch.appendingPathComponent("states/mGBA"), self.retroArch.appendingPathComponent("saves/mGBA")] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        let store = GameSaveStore(root: root.appendingPathComponent("game-saves"), device: deviceID)
        store.client = { client }
        self.store = store
        let folder = SaveFolderRef(plain: self.retroArch)
        coordinator = try GameSaveCoordinator(root: root.appendingPathComponent("game-save-sync"), environment: .init(
            scope: { saveSha("https://server.test:443") },
            device: deviceID,
            queue: { itemID, content, slot, compatibility, files, blobs in
                try await MainActor.run { try store.queueGame(itemID: itemID, content: content, slot: slot, compatibility: compatibility, files: files, blobs: blobs) }
            },
            versions: { itemID in await MainActor.run { store.gameVersions(itemID: itemID) } },
            savedBlob: { hash, size in await MainActor.run { store.savedBlob(hash, size: size) } },
            scheduleSync: {},
            localFile: { item, file in
                let url = offline.appendingPathComponent(item.id).appendingPathComponent(file.name)
                return FileManager.default.fileExists(atPath: url.path) ? url : nil
            },
            retroArchRoot: { hasFolder ? folder : nil },
            downloadRoots: { [offline] }))
    }

    func write(_ text: String, _ name: String, states: Bool = false) throws {
        try Data(text.utf8).write(to: (states ? self.states : saves).appendingPathComponent("\(basename)\(name)"))
    }
    func read(_ name: String, states: Bool = false) -> String? {
        (try? Data(contentsOf: (states ? self.states : saves).appendingPathComponent("\(basename)\(name)"))).map { String(decoding: $0, as: UTF8.self) }
    }
    func rows() -> [GameVersionRow] { store.gameVersions(itemID: item.id) }
    func slot(_ local: String) -> String { "\(SaveMappings.namespace(basename))-\(local)" }
}

@MainActor
@Suite struct GameSaveCoordinatorTests {
    @Test func playBindsTheGameCapturesAndSealsWhenThePlayerComesBack() async throws {
        let device = try SaveDevice()
        try device.write("battery-1", ".srm")
        #expect(!device.coordinator.needsRetroArchFolder(device.item.id))
        try await device.coordinator.bindDefault(device.item)
        try await device.coordinator.replayCaptured()
        let binding = try #require(try device.coordinator.binding(device.item.id))
        #expect(binding.basenames == [device.basename] && binding.autoCapture && binding.platform == "gba")
        #expect(binding.content == ContentIdentity.of(device.item))
        // The first capture is an import: nobody saw an emulator make it.
        #expect(device.rows().map(\.record.slot) == [device.slot("battery-srm")])
        #expect(device.rows()[0].record.compatibility == .unverified(platform: "gba"))

        let handedOff = Flag()
        try await device.coordinator.launch(device.item) { handedOff.value = true }
        #expect(handedOff.value)
        #expect(try device.coordinator.pendingContent() == "Pokemon Emerald")
        // The emulator saves, and the player comes back.
        try device.write("battery-2", ".srm")
        try device.write("state-1", ".state.auto", states: true)
        #expect(try await device.coordinator.captureBackgrounded(device.item.id))
        #expect(try device.coordinator.pendingContent() == nil)
        let rows = device.rows()
        #expect(Set(rows.map(\.record.slot)) == [device.slot("battery-srm"), device.slot("auto")])
        // The build is never known here, so a slot that changed during the hand-off is uploaded
        // as Android uploads any slot it cannot vouch for: with the import placeholder, whole.
        #expect(rows.allSatisfy { $0.record.compatibility == .unverified(platform: "gba") })
        let made = try #require(rows.first { $0.record.slot == device.slot("auto") }?.record.compatibility)
        #expect(made.disc == "unverified-import" && !made.verified(for: made))
        #expect(rows.filter { $0.record.slot == device.slot("battery-srm") }.count == 2)
        // The server takes these fields: none is empty, and the record encodes as Android's does.
        let wire = try JSONEncoder.saves.encode(rows[0].record)
        #expect(String(decoding: wire, as: UTF8.self).contains("\"architecture\":\"unknown\""))
        // Nothing changed, so another capture queues nothing.
        try await device.coordinator.capture(device.item, confirmedClosed: true)
        #expect(device.rows().count == 3)
    }

    @Test func aLaunchIsRefusedWhileTheLastSessionCannotBeSealedAndTheSessionStaysOpen() async throws {
        let device = try SaveDevice()
        try device.write("battery-1", ".srm")
        try await device.coordinator.bindDefault(device.item)
        try await device.coordinator.replayCaptured()
        try await device.coordinator.launch(device.item) {}
        // A file of a kind nobody mapped appears: the capture refuses, and so does the next launch.
        try device.write("card", ".mcr")
        await #expect(throws: SaveSafetyError.self) { try await device.coordinator.captureBackgrounded(device.item.id) }
        #expect(try device.coordinator.pendingContent() != nil)
        await #expect(throws: SaveSafetyError.self) { try await device.coordinator.launch(device.item) { Issue.record("must not hand off") } }
        await #expect(throws: SaveSafetyError("Close tracked content normally before removing a game download, including after a server switch.")) {
            try await device.coordinator.remove(device.item.id) {}
        }
        try FileManager.default.removeItem(at: device.saves.appendingPathComponent("\(device.basename).mcr"))
        try await device.coordinator.confirmClosed(true)
        try await device.coordinator.remove(device.item.id) {}
    }

    @Test func withoutAFolderPlayExplainsAndAGameWithNoBindingStillLaunches() async throws {
        let device = try SaveDevice(hasFolder: false)
        #expect(device.coordinator.needsRetroArchFolder(device.item.id))
        await #expect(throws: SaveSafetyError("Save backups could not start, so the game was not opened. Press Play on the game's page and choose the RetroArch folder once. Open Saves on the game's page to fix it.")) {
            try await device.coordinator.bindDefault(device.item)
        try await device.coordinator.replayCaptured()
        }
        let handedOff = Flag()
        try await device.coordinator.launch(device.item) { handedOff.value = true }
        #expect(handedOff.value)
        #expect(try device.coordinator.pendingContent() == nil)
    }

    @Test func aRestoreIsGuidedBackedUpAppliedAndUndone() async throws {
        let device = try SaveDevice()
        try device.write("battery-1", ".srm")
        try await device.coordinator.bindDefault(device.item)
        try await device.coordinator.replayCaptured()
        let first = try #require(device.rows().first)
        try device.write("battery-2", ".srm")
        try await device.coordinator.capture(device.item, confirmedClosed: true)
        #expect(device.rows().count == 2)

        let review = try await device.coordinator.prepareRestore(device.item, operation: first.record.operation, sourcePath: "saves/\(device.basename).srm",
                                                                 basename: device.basename, slot: "srm", preview: false, confirmedClosed: true)
        // Prepared and not applied: nothing changed, and the game still opens.
        #expect(device.read(".srm") == "battery-2")
        // The app is not in front: the write is refused and recovery is needed.
        await #expect(throws: SaveSafetyError("Restore lost focus. Review recovery before launch.")) {
            try await device.coordinator.applyRestore(device.item, review: review, confirmedClosed: true) { false }
        }
        #expect(device.read(".srm") == "battery-2")
        #expect(device.coordinator.restoreGate(device.item.id) == .interrupted)
        await #expect(throws: SaveSafetyError("Recover the interrupted save restore before launch or changing bindings.")) {
            try await device.coordinator.launch(device.item) { Issue.record("must not hand off") }
        }
        let interrupted = try await device.coordinator.reviewRecovery(device.item.id)
        try await device.coordinator.recover(interrupted, confirmedClosed: true) { true }
        #expect(device.coordinator.restoreGate(device.item.id) == .clear)

        // A fresh review, applied.
        let second = try await device.coordinator.prepareRestore(device.item, operation: first.record.operation, sourcePath: "saves/\(device.basename).srm",
                                                                 basename: device.basename, slot: "srm", preview: false, confirmedClosed: true)
        try await device.coordinator.applyRestore(device.item, review: second, confirmedClosed: true) { true }
        #expect(device.read(".srm") == "battery-1")
        #expect(device.coordinator.restoreGate(device.item.id) == .undoAvailable)
        // The protected game still opens, and its binding cannot be paused while protected.
        try await device.coordinator.launch(device.item) {}
        #expect(try await device.coordinator.captureBackgrounded(device.item.id))
        await #expect(throws: SaveSafetyError("Undo the restored version before disabling its protection.")) { try await device.coordinator.disable(device.item.id) }
        // Undo.
        let undo = try await device.coordinator.reviewRecovery(device.item.id)
        #expect(undo.targets == [.init(path: "saves/\(device.basename).srm", before: saveSha("battery-2"))])
        try await device.coordinator.recover(undo, confirmedClosed: true) { true }
        #expect(device.read(".srm") == "battery-2")
        #expect(device.coordinator.restoreGate(device.item.id) == .clear)
        try await device.coordinator.disable(device.item.id)
        #expect(try device.coordinator.binding(device.item.id)?.autoCapture == false)
    }

    @Test func aStateGoesBackOnlyToTheDeviceThatMadeItAndAnInGameSaveFromAnywhere() async throws {
        let device = try SaveDevice()
        try device.write("battery-1", ".srm")
        try device.write("state-1", ".state.auto", states: true)
        try await device.coordinator.bindDefault(device.item)
        try await device.coordinator.replayCaptured()
        let own = try #require(device.rows().first { $0.record.slot == device.slot("auto") })
        #expect(device.coordinator.stateRestorableHere(own.record, among: device.rows()))
        // Its own state, into a numbered slot that does not exist yet.
        let review = try await device.coordinator.prepareRestore(device.item, operation: own.record.operation, sourcePath: "states/\(device.basename).state.auto",
                                                                 basename: device.basename, slot: "7", preview: true, confirmedClosed: true)
        try await device.coordinator.applyRestore(device.item, review: review, confirmedClosed: true) { true }
        #expect(device.read(".state7", states: true) == "state-1")
        let undo = try await device.coordinator.reviewRecovery(device.item.id)
        #expect(undo.targets == [.init(path: "states/\(device.basename).state7", before: nil)])
        try await device.coordinator.recover(undo, confirmedClosed: true) { true }
        #expect(device.read(".state7", states: true) == nil)

        // A state another device made is refused. Its in-game save is not.
        var foreign = own.record
        foreign.operation = SaveHash.newID()
        foreign.device = "mac-other"
        var foreignSave = try #require(device.rows().first { $0.record.slot == device.slot("battery-srm") }).record
        foreignSave.operation = SaveHash.newID()
        foreignSave.device = "mac-other"
        let other = try SaveDevice(deviceID: "ios-second", retroArch: device.retroArch)
        // The second device knows these versions as the server's and holds their bytes.
        for record in [foreign, foreignSave] {
            for file in record.files ?? [] { _ = try other.store.queueGame(itemID: "blob-\(file.sha256)", content: record.content, slot: "x", compatibility: .unverified(platform: "gba"), files: [file], blobs: [file.sha256: try #require(device.store.savedBlob(file.sha256, size: file.size))]) }
        }
        #expect(!other.coordinator.stateRestorableHere(foreign, among: []))
        #expect(GameSaveCoordinator.stateRefusal(.unverified(platform: "gba")).contains("can't be restored here"))
    }

    /// "Keep this version on the server" queues a copy of any version under this device's ID.
    /// The copy of another device's state must not become restorable here.
    @Test func aCopyOfAnotherDevicesStateIsNotThisDevicesState() throws {
        let device = try SaveDevice(deviceID: "iphone-test")
        func record(_ operation: String, device id: String, state: String, compatibility: SaveCompatibility = .unverified(platform: "gba")) -> SyncRecord {
            SyncRecord(operation: operation, itemId: device.item.id, content: saveSha("p"), kind: "game", slot: device.slot("auto"), device: id, baseRevision: 0,
                       compatibility: compatibility, files: [SyncFileRef(role: "state", mapping: "states/Game.state.auto", sha256: saveSha(state), size: 1)])
        }
        func row(_ record: SyncRecord, _ revision: Int64?) -> GameVersionRow {
            GameVersionRow(record: record, local: false, queuedAt: nil, revision: revision, acknowledged: revision != nil, created: nil, needsAttention: false)
        }
        // An Android phone published the state as revision 5. This device chose it as the server's head: revision 6.
        let phone = record("phone", device: "0b7e0c3e-4a56-4d0f-9d5c-2f1f3a4b5c6d", state: "theirs")
        let copy = record("copy", device: "iphone-test", state: "theirs")
        #expect(!device.coordinator.stateRestorableHere(copy, among: [row(copy, 6), row(phone, 5)]))
        // The copy still waiting to upload is refused too.
        #expect(!device.coordinator.stateRestorableHere(copy, among: [row(copy, nil), row(phone, 5)]))
        // A copy of a Mac's state also names the Mac's emulator build, which no capture made here does.
        let mac = SaveCompatibility(platform: "gba", disc: "gba/x.gba", package: "com.libretro.dist.RetroArch", packageVersion: "executable-sha256:1",
                                    core: "mgba_libretro.dylib", coreVersion: "binary-sha256:3", coreBuild: "3", architecture: "arm64-macos")
        #expect(!device.coordinator.stateRestorableHere(record("copy-mac", device: "iphone-test", state: "mac", compatibility: mac), among: []))
        // This device's own state stays restorable: before it is sent, once sent, and as a copy of itself.
        let own = record("own", device: "iphone-test", state: "mine")
        let ownCopy = record("own-copy", device: "iphone-test", state: "mine")
        #expect(device.coordinator.stateRestorableHere(own, among: [row(own, nil)]))
        #expect(device.coordinator.stateRestorableHere(own, among: [row(own, 3), row(phone, 5)]))
        #expect(device.coordinator.stateRestorableHere(ownCopy, among: [row(ownCopy, 7), row(phone, 5), row(own, 3)]))
    }

    /// The hand-off is on disk, so a start after the system ended the app still finds the session to capture.
    @Test func theHandedOffSessionIsKnownFromDisk() async throws {
        let device = try SaveDevice()
        try device.write("battery-1", ".srm")
        try await device.coordinator.bindDefault(device.item)
        #expect(try device.coordinator.handedOffItem() == nil)
        // A hand-off that did not happen leaves a session that is open and not handed off.
        await #expect(throws: SaveSafetyError.self) { try await device.coordinator.launch(device.item) { throw SaveSafetyError("no app took it") } }
        #expect(try device.coordinator.pendingItem() == device.item.id)
        #expect(try device.coordinator.handedOffItem() == nil)
        try await device.coordinator.launch(device.item) {}
        #expect(try device.coordinator.handedOffItem() == device.item.id)
        try device.write("battery-2", ".srm")
        // What a new run of the app does when it comes to the front.
        let itemID = try #require(try device.coordinator.handedOffItem())
        #expect(try await device.coordinator.captureBackgrounded(itemID))
        #expect(try device.coordinator.handedOffItem() == nil)
        #expect(device.rows().contains { $0.record.files?.first?.sha256 == saveSha("battery-2") })
    }

    @Test func aChangedGamePackageIsNotLaunchedOverItsBinding() async throws {
        let device = try SaveDevice()
        try device.write("battery-1", ".srm")
        try await device.coordinator.bindDefault(device.item)
        try await device.coordinator.replayCaptured()
        let changed = testGameItem(files: [("primary", "gba/Pokemon Emerald (USA).gba", 3, saveSha("hack"))])
        await #expect(throws: SaveSafetyError("The game package changed. Review its save binding before launch.")) {
            try await device.coordinator.launch(changed) { Issue.record("must not hand off") }
        }
    }
}
