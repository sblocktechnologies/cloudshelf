import CryptoKit
import Foundation
import Testing
@testable import CloudShelf

/// A RetroArch game item as the catalog publishes it.
func testGameItem(id: String = "game1", platform: String = "gba", files: [(String, String, Int, String)] = [
    ("primary", "gba/Pokemon Emerald (USA).gba", 3, SHA256.hex(Data("rom".utf8))),
]) -> MediaItem {
    let fileJSON = files.enumerated().map { index, file in
        let name = (file.1 as NSString).lastPathComponent
        return """
        {"id":"\(id)-\(index)","role":"\(file.0)","order":\(index),"relativePath":"\(file.1)","name":"\(name)",
         "mediaType":"application/octet-stream","size":\(file.2),"sha256":"\(file.3)","contentUrl":"https://x.test/\(index)"}
        """
    }.joined(separator: ",")
    let json = """
    {"id":"\(id)","libraryId":"games","type":"game","title":"Pokemon Emerald","files":[\(fileJSON)],
     "media":{"game":{"platformId":"\(platform)","platformName":"Game Boy Advance",
       "launch":{"type":"retroarch","contentFileId":"\(id)-0","suggestedCore":"mgba_libretro_android.so"}}}}
    """
    return try! JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
}

func temporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("cloudshelf-saves-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

struct ContentIdentityTests {
    @Test func matchesTheSharedGoldenVectors() {
        let cue = ContentIdentity.Part(role: "primary", ordinal: 0, path: "game.cue", size: 3, sha256: SHA256.hex(Data("cue".utf8)))
        let bin = ContentIdentity.Part(role: "disc-data", ordinal: 1, path: "game.bin", size: 3, sha256: SHA256.hex(Data("bin".utf8)))
        #expect(ContentIdentity.v1([cue, bin]) == "1f16b0c524b2f0a82fee19b995da6679405499adaf711fd68bb2ee7f51716fe7")
        #expect(ContentIdentity.v1([bin, cue]) == ContentIdentity.v1([cue, bin]))
        // Go and Android order paths by UTF-8 bytes, not by Swift's Unicode string order.
        let emoji = ContentIdentity.Part(role: "disc-data", ordinal: 0, path: "😀.bin", size: 3, sha256: SHA256.hex(Data("cue".utf8)))
        let privateUse = ContentIdentity.Part(role: "disc-data", ordinal: 0, path: "\u{E000}.bin", size: 3, sha256: SHA256.hex(Data("bin".utf8)))
        #expect(ContentIdentity.v1([emoji, privateUse]) == "73b37954e0fa5b62e20af4e23f5bb5f12d27b06ebfb6846447e0b44a410e3189")
        let changed = ContentIdentity.Part(role: "disc-data", ordinal: 1, path: "game.bin", size: 3, sha256: SHA256.hex(Data("new".utf8)))
        #expect(ContentIdentity.v1([cue, changed]) != ContentIdentity.v1([cue, bin]))
    }
}

struct SaveMappingTests {
    @Test func rejectsUnsafeNamesLikeAndroid() {
        for bad in ["../save", "/save", "CON.srm", "a\\b", "a:b", "a//b", "x. ", "a?b", "COM1.sav", ""] {
            #expect(!SaveMappings.isSafe(bad), "\(bad)")
        }
        #expect(SaveMappings.isSafe("saves/Pokemon Emerald (USA).srm"))
    }

    @Test func discoversTheSameSlotsAndroidDoes() {
        let base = "Pokemon Emerald (USA)"
        let ns = "cbe7aa1754c44bbe"
        let mappings = SaveMappings.gameMappings(
            stateFiles: ["\(base).state", "\(base).state.auto", "\(base).state3", "\(base).state3.png", "\(base).state1x", "Other.state"],
            saveFiles: ["\(base).srm", "\(base).rtc", "Other.srm", "\(base).txt"],
            basename: base, platform: "gba")
        let byPath = Dictionary(uniqueKeysWithValues: mappings.map { ($0.path, $0) })
        #expect(mappings.count == 6)
        #expect(byPath["saves/\(base).srm"] == SaveMapping(path: "saves/\(base).srm", slot: "\(ns)-battery-srm", role: .battery))
        #expect(byPath["saves/\(base).rtc"]?.slot == "\(ns)-rtc")
        #expect(byPath["states/\(base).state"]?.slot == "\(ns)-manual")
        #expect(byPath["states/\(base).state.auto"]?.slot == "\(ns)-auto")
        #expect(byPath["states/\(base).state3"]?.slot == "\(ns)-number-3")
        let thumbnail = byPath["states/\(base).state3.png"]
        #expect(thumbnail?.role == .thumbnail && thumbnail?.slot == "\(ns)-number-3" && thumbnail?.statePath == "states/\(base).state3")
    }

    @Test func playStationBatteryIsAMemoryCard() {
        let mappings = SaveMappings.gameMappings(stateFiles: [], saveFiles: ["Game.srm"], basename: "Game", platform: "psx")
        #expect(mappings.first?.role == .memoryCard)
        #expect(mappings.first?.slot == "\(SaveMappings.namespace("Game"))-battery-srm")
    }
}

struct RetroArchFolderTests {
    private func environment(_ config: String?) -> (RetroArchSaveFolders.Environment, URL) {
        environment { _ in config }
    }

    private func environment(_ config: (URL) -> String?) -> (RetroArchSaveFolders.Environment, URL) {
        let root = temporaryDirectory()
        let support = root.appendingPathComponent("RetroArch")
        try! FileManager.default.createDirectory(at: support.appendingPathComponent("config"), withIntermediateDirectories: true)
        let cfg = support.appendingPathComponent("config/retroarch.cfg")
        if let text = config(root) { try! text.write(to: cfg, atomically: true, encoding: .utf8) }
        return (RetroArchSaveFolders.Environment(supportDirectory: support, configFile: cfg), root)
    }

    @Test func usesTheDefaultsWithoutAConfig() {
        let (env, root) = environment(nil)
        let folders = RetroArchSaveFolders.resolve(coreStem: "mgba", contentDirectory: root.appendingPathComponent("game"), environment: env)
        #expect(folders.saves == env.supportDirectory.appendingPathComponent("saves", isDirectory: true))
        #expect(folders.states == env.supportDirectory.appendingPathComponent("states", isDirectory: true))
    }

    @Test func followsCoreSortingAndExplicitFolders() throws {
        let (env, root) = environment { root in """
            # comment
            savefile_directory = "\(root.path)/custom-saves"
            sort_savefiles_enable = "true"
            savestate_directory = "default"
            sort_savestates_enable = "false"
            """
        }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("custom-saves/mGBA"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: env.supportDirectory.appendingPathComponent("states/mGBA"), withIntermediateDirectories: true)
        let folders = RetroArchSaveFolders.resolve(coreStem: "mgba", contentDirectory: root, environment: env)
        #expect(folders.saves.resolvingSymlinksInPath().path == root.appendingPathComponent("custom-saves/mGBA").resolvingSymlinksInPath().path)
        // Sorting is off for states, so an old core folder must not redirect them.
        #expect(folders.states.path == env.supportDirectory.appendingPathComponent("states").path)
    }

    @Test func namesANewCoreFolderFromTheInfoFile() throws {
        let (env, root) = environment("sort_savefiles_enable = \"true\"\n")
        try FileManager.default.createDirectory(at: env.supportDirectory.appendingPathComponent("info"), withIntermediateDirectories: true)
        try "corename = \"PCSX-ReARMed\"\n".write(to: env.supportDirectory.appendingPathComponent("info/pcsx_rearmed_libretro.info"), atomically: true, encoding: .utf8)
        let folders = RetroArchSaveFolders.resolve(coreStem: "pcsx_rearmed", contentDirectory: root, environment: env)
        #expect(folders.saves.lastPathComponent == "PCSX-ReARMed")
        #expect(RetroArchSaveFolders.coreStem("pcsx_rearmed_libretro_android.so") == "pcsx_rearmed")
        #expect(RetroArchSaveFolders.coreStem("mgba_libretro.dylib") == "mgba")
    }

    @Test func savesInTheContentFolderWhenAsked() {
        let (env, root) = environment("savefiles_in_content_dir = \"true\"\n")
        let content = root.appendingPathComponent("Games/game1", isDirectory: true)
        #expect(RetroArchSaveFolders.resolve(coreStem: "mgba", contentDirectory: content, environment: env).saves == content)
    }
}

struct SaveCaptureTests {
    @Test func acceptsOnlyStableBytes() throws {
        let root = temporaryDirectory()
        let folders = RetroArchSaveFolders(states: root.appendingPathComponent("states"), saves: root.appendingPathComponent("saves"))
        try FileManager.default.createDirectory(at: folders.states, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folders.saves, withIntermediateDirectories: true)
        try Data("battery".utf8).write(to: folders.saves.appendingPathComponent("Game.srm"))
        try Data("state".utf8).write(to: folders.states.appendingPathComponent("Game.state1"))
        try Data("png".utf8).write(to: folders.states.appendingPathComponent("Game.state1.png"))

        let capture = try SaveCapture.stable(folders, basename: "Game", platform: "gba")
        #expect(capture.files.count == 3)
        #expect(capture.hashes["saves/Game.srm"] == SHA256.hex(Data("battery".utf8)))
        #expect(capture.files.first { $0.mapping.role == .thumbnail }?.stateSha256 == SHA256.hex(Data("state".utf8)))

        #expect(throws: SaveCaptureError.self) {
            try SaveCapture.stable(folders, basename: "Game", platform: "gba") {
                try? Data("written mid-capture".utf8).write(to: folders.saves.appendingPathComponent("Game.srm"))
            }
        }
    }
}

struct SaveRecordTests {
    @Test func encodesOnlyFieldsTheServerAccepts() throws {
        let record = SyncRecord(operation: "op", itemId: "game1", content: String(repeating: "a", count: 64), kind: "game",
                                slot: "ns-battery-srm", device: "mac-x", baseRevision: 0,
                                compatibility: .unverified(platform: "gba"),
                                files: [SyncFileRef(role: "battery", mapping: "saves/G.srm", sha256: String(repeating: "b", count: 64), size: 7)])
        let object = try JSONSerialization.jsonObject(with: JSONEncoder.saves.encode(record)) as! [String: Any]
        #expect(Set(object.keys) == ["version", "operation", "itemId", "content", "kind", "slot", "device", "baseRevision", "compatibility", "files"])
        let file = (object["files"] as! [[String: Any]])[0]
        #expect(Set(file.keys) == ["role", "mapping", "sha256", "size"])
        let compatibility = object["compatibility"] as! [String: String]
        #expect(compatibility["disc"] == "unverified-import" && compatibility["core"] == "unknown")
    }

    @Test func readsAnAndroidManifest() throws {
        let manifest = """
        {"version":1,"operation":"9d3c","itemId":"game1","content":"\(String(repeating: "c", count: 64))","kind":"game",
         "slot":"cbe7aa1754c44bbe-number-1","device":"c2dafdd7-d600","baseRevision":4,
         "compatibility":{"platform":"gba","disc":"gba/x.gba","package":"com.retroarch.aarch64","packageVersion":"apk-set-sha256:1",
           "core":"mgba_libretro_android.so","coreVersion":"binary-sha256:2","coreBuild":"2","architecture":"arm64-v8a"},
         "files":[{"role":"state","mapping":"states/x.state1","sha256":"\(String(repeating: "d", count: 64))","size":9},
                  {"role":"thumbnail","mapping":"states/x.state1.png","sha256":"\(String(repeating: "e", count: 64))","size":3,
                   "stateSha256":"\(String(repeating: "d", count: 64))"}]}
        """
        let record = try JSONDecoder().decode(SyncRecord.self, from: Data(manifest.utf8))
        #expect(record.files?.count == 2 && record.locator == nil && record.baseRevision == 4)
        let mac = SaveCompatibility(platform: "gba", disc: "gba/x.gba", package: "com.libretro.dist.RetroArch", packageVersion: "executable-sha256:1",
                                    core: "mgba_libretro.dylib", coreVersion: "binary-sha256:3", coreBuild: "3", architecture: "arm64-macos")
        let version = GameSaveVersion(revision: 5, created: nil, record: record)
        let store = GameSaveStore(root: temporaryDirectory(), device: "mac-x")
        // An older Android record has no version label, so its state restores only into the identical build.
        #expect(store.restorable(version, compatibility: mac).isEmpty)
        #expect(store.restorable(version, compatibility: record.compatibility).count == 2)
        #expect(!SaveCompatibility.unverified(platform: "gba").verified(for: .unverified(platform: "gba")))

        // With the same core and version label on both sides, the state may cross devices, with a warning.
        var labeled = record
        labeled.compatibility?.coreBuild = "libretro-versions:0.11-212-7a12d6d"
        let crossVersion = GameSaveVersion(revision: 6, created: nil, record: labeled)
        var macLabeled = mac
        macLabeled.coreBuild = "libretro-versions:0.11-212-7a12d6d"
        #expect(store.restorable(crossVersion, compatibility: macLabeled).count == 2)
        #expect(store.crossDeviceState(crossVersion, compatibility: macLabeled))
        macLabeled.coreBuild = "libretro-versions:0.10.3"
        #expect(store.restorable(crossVersion, compatibility: macLabeled).isEmpty)
    }
}

struct CoreReleaseTests {
    @Test func versionLabelMatchesAndroidsRule() {
        let binary = Data("\u{0}GBA\u{0}mGBA\u{0}0.11-212-7a12d6d\u{0}%d.%d\u{0}1.63\u{0}44.1\u{0}00.00\u{0}".utf8)
        #expect(SaveCompatibility.libretroVersionLabel(binary) == "libretro-versions:0.11-212-7a12d6d,1.63,44.1")
        #expect(SaveCompatibility.libretroVersionLabel(Data("no versions here".utf8)) == "unknown")
        let long = Data((1...40).map { "1.\($0)-build" }.joined(separator: "\u{0}").utf8)
        #expect(SaveCompatibility.libretroVersionLabel(long).hasPrefix("libretro-versions:sha256-"))
    }

    @Test func coreNamesDropThePlatformSuffix() {
        #expect(SaveCompatibility.normalizedCoreName("mgba_libretro_android.so") == "mgba")
        #expect(SaveCompatibility.normalizedCoreName("mgba_libretro.dylib") == "mgba")
        #expect(SaveCompatibility.normalizedCoreName("unknown") == nil)
    }

    @Test func coreBuildIsNotPartOfTheExactBuild() {
        let older = SaveCompatibility(platform: "gba", disc: "gba/x.gba", package: "com.libretro.dist.RetroArch", packageVersion: "executable-sha256:1",
                                      core: "mgba_libretro.dylib", coreVersion: "binary-sha256:3", coreBuild: "3", architecture: "arm64-macos")
        var current = older
        current.coreBuild = "libretro-versions:0.11-212-7a12d6d"
        #expect(older.verified(for: current) && older.stateRestorable(into: current))
        current.coreVersion = "binary-sha256:4"
        #expect(!older.stateRestorable(into: current))
    }

    /// Set TEST_RUNNER_CLOUDSHELF_CORE_PAIR=/path/x_libretro_android.so:/path/x_libretro.dylib to compare real builds.
    @Test func realAndroidAndMacBuildsShareALabel() throws {
        guard let pair = ProcessInfo.processInfo.environment["CLOUDSHELF_CORE_PAIR"] else { return }
        let paths = pair.split(separator: ":").map(String.init)
        try #require(paths.count == 2)
        let labels = try paths.map { SaveCompatibility.libretroVersionLabel(try Data(contentsOf: URL(fileURLWithPath: $0))) }
        print("core labels: \(labels)")
        #expect(labels[0] == labels[1] && labels[0] != "unknown")
    }
}

struct SaveQueueTests {
    private func setUp() throws -> (GameSaveStore, MediaItem, RetroArchSaveFolders) {
        let root = temporaryDirectory()
        let store = GameSaveStore(root: root.appendingPathComponent("store"), device: "mac-test")
        store.environment = RetroArchSaveFolders.Environment(supportDirectory: root.appendingPathComponent("RetroArch"),
                                                             configFile: root.appendingPathComponent("none.cfg"))
        store.contentDirectory = { _ in root.appendingPathComponent("content") }
        store.isEmulatorRunning = { false }
        let item = testGameItem()
        let folders = store.folders(for: item)!
        try FileManager.default.createDirectory(at: folders.saves, withIntermediateDirectories: true)
        return (store, item, folders)
    }

    @Test func queuesOneRecordPerChangedSlotAndSkipsRepeats() throws {
        let (store, item, folders) = try setUp()
        try Data("battery-1".utf8).write(to: folders.saves.appendingPathComponent("Pokemon Emerald (USA).srm"))
        try Data("clock".utf8).write(to: folders.saves.appendingPathComponent("Pokemon Emerald (USA).rtc"))
        #expect(store.queue(try store.capture(item), item: item, session: nil) == 2)
        #expect(store.queue(try store.capture(item), item: item, session: nil) == 0)
        let battery = store.pending.first { $0.record.slot.hasSuffix("battery-srm") }!
        #expect(battery.record.baseRevision == 0 && battery.previous == nil)
        #expect(battery.record.content == ContentIdentity.of(item))
        #expect(battery.record.compatibility == .unverified(platform: "gba"))

        // A slot that changed during a tracked launch carries that launch's emulator build.
        let build = SaveCompatibility(platform: "gba", disc: "gba/Pokemon Emerald (USA).gba", package: "com.libretro.dist.RetroArch",
                                      packageVersion: "executable-sha256:1", core: "mgba_libretro.dylib", coreVersion: "binary-sha256:2",
                                      coreBuild: "2", architecture: "arm64-macos")
        let session = GameSaveStore.Session(content: ContentIdentity.of(item), hashes: try store.capture(item).hashes, compatibility: build)
        try Data("battery-2".utf8).write(to: folders.saves.appendingPathComponent("Pokemon Emerald (USA).srm"))
        #expect(store.queue(try store.capture(item), item: item, session: session) == 1)
        let second = store.pending.last!
        #expect(second.record.compatibility == build)
        #expect(second.previous == battery.operation)

        // The queue survives a restart.
        let reopened = GameSaveStore(root: store.root, device: "mac-test")
        #expect(reopened.pending.count == 3)
    }

    @Test func refusesToBackUpWhileRetroArchRuns() async throws {
        let (store, item, folders) = try setUp()
        try Data("battery".utf8).write(to: folders.saves.appendingPathComponent("Pokemon Emerald (USA).srm"))
        store.isEmulatorRunning = { true }
        #expect(await store.backUp(item) == 0)
        #expect(store.pending.isEmpty)
    }
}
