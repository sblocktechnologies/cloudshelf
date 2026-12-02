import CryptoKit
import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// The iOS side of Android's `GamePlay.kt` and `GameActions.kt`. Android starts an emulator with
// the game's file, a core and a config path. iOS cannot name another app's screen or pass it a
// file by path, so Play is a hand-off: a known emulator's own link when the game is where that
// emulator can read it, else the system's "Open in…" sheet for the game file.

/// One operation per game at a time (`GameOperationState` in `GameDetailScreen.kt`).
nonisolated enum GameOperation: Sendable { case launch, remove }

nonisolated struct GameOperationState: Equatable, Sendable {
    private(set) var active: GameOperation?
    var isActive: Bool { active != nil }

    mutating func tryStart(_ operation: GameOperation) -> Bool {
        if isActive { return false }
        active = operation
        return true
    }

    /// A late finish of another operation releases nothing.
    mutating func finish(_ operation: GameOperation) {
        if active == operation { active = nil }
    }
}

/// The checks before any hand-off, with Android's texts (`prepareLaunch`, `requireReadableGameFiles`).
nonisolated enum GameLaunchRules {
    nonisolated struct LocalFile: Equatable, Sendable {
        let id: String
        let name: String
        let url: URL
    }

    /// Every file of the game must be on the device and readable, in catalog order.
    static func requireReadableGameFiles(_ files: [MediaFile], local: (MediaFile) -> URL?, isReadable: (URL) -> Bool) throws -> [LocalFile] {
        try saveCheck(!files.isEmpty, "No downloaded game files are available")
        return try files.map { file in
            guard let url = local(file) else {
                throw SaveSafetyError("The game download is incomplete (\(file.name) is missing). Remove and download it again.")
            }
            try saveCheck(isReadable(url), "The downloaded file \(file.name) is unavailable. Check the storage folder, or remove and download the game again.")
            return LocalFile(id: file.id, name: file.name, url: url)
        }
    }

    /// The launcher's name on the details page. PS2 and GameCube have nothing to run them here.
    static func launcherDisplayName(_ type: String) -> String {
        switch type {
        case "retroarch": return "RetroArch"
        case "play": return "Play!"
        case "dolphin": return "Dolphin"
        default:
            let spaced = type.replacingOccurrences(of: "-", with: " ")
            return spaced.prefix(1).uppercased() + spaced.dropFirst()
        }
    }

    /// The types this device can hand to something. `play` and `dolphin` are known and not offered.
    static func requireSupported(_ type: String) throws {
        switch type {
        case "retroarch": return
        case "play", "dolphin": throw SaveSafetyError("Not playable on this device")
        default: throw SaveSafetyError("Unsupported launcher: \(type)")
        }
    }

    /// RetroArch for iOS opens `retroarch://game/<path>`, where a leading `~` is its own home
    /// folder. `folder` is the RetroArch folder the player chose, which is inside that app's
    /// Documents. Nil when the folder is somewhere else. Read from RetroArch 1.22 source; not
    /// tried on a device.
    static func retroArchGameURL(folder: String, fileName: String) -> URL? {
        let parts = folder.split(separator: "/").map(String.init)
        guard let documents = parts.lastIndex(of: "Documents") else { return nil }
        let inside = (["~", "Documents"] + parts[(documents + 1)...] + ["downloads", fileName]).joined(separator: "/")
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "?#%")
        guard let encoded = inside.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "retroarch://game/\(encoded)")
    }

    /// Delta opens a game it already holds by the SHA-1 of its file. Read from Delta's source; not tried.
    static func deltaGameURL(sha1: String) -> URL? { URL(string: "delta://game/\(sha1)") }

    /// Provenance opens a game it already holds by the MD5 of its file. Read from its source; not tried.
    static func provenanceGameURL(md5: String) -> URL? { URL(string: "provenance://open?md5=\(md5)") }

    /// Platforms Delta plays, by the server's platform id.
    static let deltaPlatforms: Set<String> = ["gb", "gbc", "gba", "nds", "nes", "snes", "sfc", "genesis", "megadrive", "n64"]

    /// Whether the open session is captured now that the app is in front. A hand-off made by
    /// this run of the app counts only once the app has really left the screen, so the capture
    /// never seals a session before the game was played. A session handed off by an earlier run
    /// is always captured: the system ended the app while the emulator ran.
    static func capturesOnReturn(handedOffHere: Bool, wentToBackground: Bool) -> Bool {
        !handedOffHere || wentToBackground
    }
}

/// Android's limits on the work before a game opens (`prepareGameLaunch` in `GameActions.kt`):
/// 8 seconds for the file checks and 90 for the save-guarded part, with one message.
nonisolated enum GameLaunchDeadline {
    static let files: Duration = .seconds(8)
    static let saves: Duration = .seconds(90)
    static let message = "Checking the downloaded game timed out. Confirm the storage folder is available and try again."

    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var reached = false
        private var fired = false

        func reach() { lock.withLock { reached = true } }
        /// True when the limit passed before the work reached its end point.
        func expire() -> Bool { lock.withLock { if !reached { fired = true }; return fired } }
        var expired: Bool { lock.withLock { fired } }
    }

    /// Runs `work` and cancels it when `limit` passes first. `work` calls `reached` when the
    /// timed part is over: the hand-off waits on the player and has no limit. As on Android, a
    /// file read in progress is not cut off; the work stops at its next check.
    static func run<T: Sendable>(_ limit: Duration, _ work: @escaping @Sendable (_ reached: @escaping @Sendable () -> Void) async throws -> T) async throws -> T {
        let state = State()
        let task = Task { try await work { state.reach() } }
        let timer = Task {
            try? await Task.sleep(for: limit)
            if !Task.isCancelled, state.expire() { task.cancel() }
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            do { return try await task.value } catch {
                if state.expired { throw SaveSafetyError(message) }
                throw error
            }
        } onCancel: { task.cancel() }
    }
}

/// Downloaded games as other apps see them: `Documents/Games/<platform>/<title>/<file>`, in the
/// app's part of the Files app. The verified download stays in the offline store. These are
/// clones: they share the download's bytes on disk, so a game takes its space once, and another
/// app that changes its copy cannot change the verified one.
nonisolated enum GameFiles {
    static var root: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Games", isDirectory: true)
    }

    /// A folder or file name with nothing a file system or another app could trip on.
    static func safeName(_ text: String) -> String {
        let cleaned = String(text.map { "\\/:*?\"<>|".contains($0) || $0.isNewline ? "_" : $0 }).trimmingCharacters(in: .whitespaces)
        let trimmed = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return trimmed.isEmpty ? "Game" : String(trimmed.prefix(120))
    }

    static func folder(for item: MediaItem, root: URL = GameFiles.root) -> URL {
        let platform = item.media?.game?.platformName ?? item.media?.game?.platformId ?? "Games"
        return root.appendingPathComponent(safeName(platform), isDirectory: true).appendingPathComponent(safeName(item.title), isDirectory: true)
    }

    /// Copies every file of a downloaded game under its catalog name, so a CUE sheet finds its
    /// tracks. A copy of the right size is kept. Returns the copies in catalog order.
    @discardableResult
    static func expose(_ item: MediaItem, source: (MediaFile) -> URL?, root: URL = GameFiles.root) throws -> [URL] {
        let folder = folder(for: item, root: root)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try item.files.sorted { $0.order < $1.order }.map { file in
            guard let from = source(file) else { throw SaveSafetyError("The game download is incomplete (\(file.name) is missing). Remove and download it again.") }
            let target = folder.appendingPathComponent(safeName(file.name))
            let size = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int64) ?? nil
            if size != file.size {
                try? FileManager.default.removeItem(at: target)
                do { try place(from, at: target) } catch { throw SaveSafetyError("Could not write \(file.name)") }
            }
            return target
        }
    }

    /// A clone of `from` at `target`: a second name for the same bytes, which the file system
    /// copies only when one side is changed. A plain copy where it cannot clone.
    static func place(_ from: URL, at target: URL) throws {
        if clonefile(from.path, target.path, 0) == 0 { return }
        try FileManager.default.copyItem(at: from, to: target)
    }

    /// Puts the game where RetroArch's own link can find it: `downloads` in its folder.
    static func putInRetroArch(_ files: [GameLaunchRules.LocalFile], root: SaveFolderRef) throws {
        try root.access { url in
            let downloads = url.appendingPathComponent("downloads", isDirectory: true)
            try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
            for file in files {
                let target = downloads.appendingPathComponent(safeName(file.name))
                let have = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int64) ?? nil
                let want = (try? FileManager.default.attributesOfItem(atPath: file.url.path)[.size] as? Int64) ?? nil
                if have == nil || have != want {
                    try? FileManager.default.removeItem(at: target)
                    try place(file.url, at: target)
                }
            }
        }
    }

    /// Removes the game's files from RetroArch's `downloads` when its download is removed. A
    /// file of that name with another size is not this game's and stays.
    static func removeFromRetroArch(_ item: MediaItem, root: SaveFolderRef) {
        try? root.access { url in
            let downloads = url.appendingPathComponent("downloads", isDirectory: true)
            for file in item.files {
                let target = downloads.appendingPathComponent(safeName(file.name))
                let size = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int64) ?? nil
                if size == file.size { try? FileManager.default.removeItem(at: target) }
            }
        }
    }

    static func remove(_ item: MediaItem, root: URL = GameFiles.root) {
        let folder = folder(for: item, root: root)
        try? FileManager.default.removeItem(at: folder)
        // An empty platform folder goes too.
        let parent = folder.deletingLastPathComponent()
        if (try? FileManager.default.contentsOfDirectory(atPath: parent.path))?.isEmpty == true { try? FileManager.default.removeItem(at: parent) }
    }
}

/// True while the app is in front and active. The restore's writes stop when it is not, as
/// Android's stop when the Saves page loses its window's focus.
nonisolated final class SceneFocus: @unchecked Sendable {
    static let shared = SceneFocus()
    private let lock = NSLock()
    private var active = true

    var isActive: Bool { lock.withLock { active } }
    func set(_ value: Bool) { lock.withLock { active = value } }
}

/// The server's address, readable off the main actor.
nonisolated final class ServerOrigin: @unchecked Sendable {
    private let lock = NSLock()
    private var value: URL?
    var url: URL? { lock.withLock { value } }
    func set(_ url: URL?) { lock.withLock { value = url } }
}

@Observable
final class GameLauncher {
    weak var app: AppModel? { didSet { if oldValue == nil, app != nil { attach() } } }
    var lastError: String?

    /// A launch waiting on the player's save choices. The Mac's sheet; never set on iOS, where a
    /// difference between devices is settled on the Saves page as on Android.
    struct PendingLaunch: Identifiable {
        let item: MediaItem
        var choices: [SaveChoice]
        let compatibility: SaveCompatibility?
        var id: String { item.id }
    }

    var pendingLaunch: PendingLaunch?

    /// The question before the first Play of a RetroArch game: where the emulator keeps its saves.
    struct FolderQuestion: Identifiable {
        let item: MediaItem
        var id: String { item.id }
    }

    var folderQuestion: FolderQuestion?

    /// "RetroArch core" in a game's More options: Android's core setting for one platform.
    struct CoreQuestion: Identifiable {
        let platformID: String
        let platformName: String
        let core: String
        var id: String { platformID }
    }

    var coreQuestion: CoreQuestion?

    func askCore(for item: MediaItem) {
        guard let game = item.media?.game, let platform = game.platformId, !platform.isEmpty else { return }
        coreQuestion = CoreQuestion(platformID: platform, platformName: game.platformName ?? platform, core: RetroArchFolder.core(for: item) ?? "")
    }

    func saveCore(_ name: String, for question: CoreQuestion) {
        RetroArchFolder.setCore(name, platform: question.platformID)
        noteChanged()
    }

    private(set) var operations: [String: GameOperationState] = [:]
    /// Bumps when save state changed, so the Saves card reloads.
    private(set) var changes = 0

    @ObservationIgnored private lazy var builtCoordinator: GameSaveCoordinator? = makeCoordinator()
    @ObservationIgnored private let origin = ServerOrigin()

    /// The save engine for the current server.
    var coordinator: GameSaveCoordinator? {
        origin.set(app?.config?.baseURL)
        return builtCoordinator
    }
    @ObservationIgnored private var wentToBackground = false
    /// A game was handed to another app by this run of the app and its session is not captured yet.
    @ObservationIgnored private var handedOffHere = false
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []

    func operation(_ itemID: String) -> GameOperation? { operations[itemID]?.active }
    func noteChanged() { changes += 1 }

    private func makeCoordinator() -> GameSaveCoordinator? {
        guard let app else { return nil }
        let saves = app.saves
        let offlineRoot = OfflineStore.defaultRoot
        let environment = GameSaveCoordinator.Environment(
            scope: { [origin] in
                guard let url = origin.url else { throw SaveSafetyError("Add the server address first.") }
                return try serverScope(url)
            },
            device: ProgressSync.deviceID,
            queue: { itemID, content, slot, compatibility, files, blobs in
                try await MainActor.run { try saves.queueGame(itemID: itemID, content: content, slot: slot, compatibility: compatibility, files: files, blobs: blobs) }
            },
            versions: { itemID in await MainActor.run { saves.gameVersions(itemID: itemID) } },
            savedBlob: { hash, size in await MainActor.run { saves.savedBlob(hash, size: size) } },
            scheduleSync: { [weak self] in await self?.syncSaves() },
            localFile: { item, file in
                let url = offlineRoot.appendingPathComponent(item.id, isDirectory: true).appendingPathComponent(file.name)
                return FileManager.default.fileExists(atPath: url.path) ? url : nil
            },
            retroArchRoot: { RetroArchFolder.remembered() },
            downloadRoots: { [offlineRoot, GameFiles.root] },
            core: { RetroArchFolder.core(for: $0) })
        return try? GameSaveCoordinator(root: ServerConfig.directory.appendingPathComponent("game-save-sync", isDirectory: true), environment: environment)
    }

    private func attach() {
        UITestEmulator.seed()
        // An earlier build kept "Open without backups" for good. It is one launch's answer now.
        UserDefaults.standard.removeObject(forKey: "games_open_without_backups")
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.wentToBackground = true }
        })
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in SceneFocus.shared.set(false) })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            SceneFocus.shared.set(true)
            MainActor.assumeIsolated { self?.returned() }
        })
        // A start after the system ended the app under the emulator: the session is still open on disk.
        Task { [weak self] in self?.returned() }
    }

    // MARK: Play

    /// The one Play path for the details page, the shelf and a widget link.
    func launch(_ item: MediaItem) async {
        lastError = nil
        let retroArch = GameSaveCoordinator.isRetroArch(item)
        if retroArch, coordinator?.needsRetroArchFolder(item.id) == true {
            // Asked on every Play until a folder is chosen. After that every game is backed up with no setup.
            folderQuestion = FolderQuestion(item: item)
            return
        }
        await beginLaunch(item)
    }

    /// The Mac's entry after its save sheet. Here it is the same as `launch`.
    func start(_ item: MediaItem) {
        pendingLaunch = nil
        Task { await launch(item) }
    }

    /// The player's answer to the folder question.
    func chooseRetroArchFolder(for item: MediaItem) async {
        folderQuestion = nil
        guard let url = await FolderPicker.pick() else { return }
        do {
            try RetroArchFolder.persist(url, bookmarked: !FolderPicker.isStub)
            noteChanged()
            await beginLaunch(item)
        } catch {
            fail(error, fallback: "RetroArch folder access was not saved.")
        }
    }

    /// This launch only. Android never opens a game without backups, so the answer is not kept.
    func openWithoutBackups(_ item: MediaItem) async {
        folderQuestion = nil
        await beginLaunch(item)
    }

    private func fail(_ error: any Error, fallback: String) {
        let text = (error as? SaveSafetyError)?.message ?? error.localizedDescription
        lastError = text.isEmpty ? fallback : text
        if let lastError { ShelfMessages.shared.show(lastError) }
    }

    private func beginLaunch(_ item: MediaItem, forceSheet: Bool = false) async {
        guard operations[item.id, default: GameOperationState()].tryStart(.launch) else { return }
        defer { operations[item.id]?.finish(.launch); noteChanged() }
        do {
            let files = try await prepareLaunch(item)
            guard let coordinator else { throw SaveSafetyError("Could not launch game") }
            let binds = GameSaveCoordinator.isRetroArch(item) && RetroArchFolder.remembered() != nil
            try await GameLaunchDeadline.run(GameLaunchDeadline.saves) { reached in
                if binds { try await coordinator.bindDefault(item) }
                try await coordinator.launch(item) { [weak self] in
                    // The limit covers the checks and captures. The hand-off waits on the player.
                    reached()
                    guard let self else { throw CancellationError() }
                    try await self.handOff(item, files: files, forceSheet: forceSheet)
                    await self.handedOff()
                }
            }
            app?.recents.record(item.id)
            app?.widgets.schedule()
            // Play time runs from the hand-off until the app is in front again. The strip above
            // the bar shows it with Pause and Stop.
            ActivityTimer.shared.start(itemID: item.id, title: item.title, kind: .play, endsOnReturn: true)
            // Captures taken on the way to the hand-off go to the upload queue now, as Android's worker does after one.
            try? await coordinator.replayCaptured()
            await syncSaves()
        } catch is CancellationError {
            // The sheet was closed with nothing chosen. Nothing ran, so the session is sealed again at once.
            _ = try? await coordinator?.captureBackgrounded(item.id)
        } catch {
            fail(error, fallback: "Could not launch game")
        }
    }

    /// The game reached another app. From here a return to the app ends its session.
    private func handedOff() {
        handedOffHere = true
        wentToBackground = false
    }

    /// "Open in…" from the More menu: always the system sheet.
    func openInSheet(_ item: MediaItem) async { await beginLaunch(item, forceSheet: true) }

    private func prepareLaunch(_ item: MediaItem) async throws -> [GameLaunchRules.LocalFile] {
        guard let app, let game = item.media?.game else { throw SaveSafetyError("Game launch metadata is unavailable") }
        try GameLaunchRules.requireSupported(game.launch?.type ?? "retroarch")
        guard let primary = GameSaveCoordinator.launchFile(item) else { throw SaveSafetyError("Primary game file is unavailable") }
        let files = item.files.sorted { $0.order < $1.order }
        let urls = Dictionary(files.filter { app.offline.isLocal($0, of: item) }.map { ($0.id, app.offline.localURL(for: $0, of: item)) },
                              uniquingKeysWith: { first, _ in first })
        // The files are looked at off the main actor, under Android's limit for this step.
        let local = try await GameLaunchDeadline.run(GameLaunchDeadline.files) { _ in
            try GameLaunchRules.requireReadableGameFiles(files, local: { urls[$0.id] }, isReadable: { FileManager.default.isReadableFile(atPath: $0.path) })
        }
        guard local.contains(where: { $0.id == primary.id }) else { throw SaveSafetyError("Download this game before launching it") }
        return local
    }

    /// Gives the game to another app, or throws. `CancellationError` means the player closed the sheet.
    private func handOff(_ item: MediaItem, files: [GameLaunchRules.LocalFile], forceSheet: Bool) async throws {
        guard let app, let primary = GameSaveCoordinator.launchFile(item) else { throw SaveSafetyError("Primary game file is unavailable") }
        let copies = try GameFiles.expose(item) { file in app.offline.localURL(for: file, of: item) }
        if LaunchArguments.gameHandOffStub { UITestEmulator.play(primary); return }
        if !forceSheet, GameSaveCoordinator.isRetroArch(item), let root = RetroArchFolder.remembered(),
           let link = GameLaunchRules.retroArchGameURL(folder: root.path, fileName: GameFiles.safeName(primary.name)),
           UIApplication.shared.canOpenURL(URL(string: "retroarch://start")!),
           (try? GameFiles.putInRetroArch(files, root: root)) != nil,
           await UIApplication.shared.open(link) {
            return
        }
        let primaryCopy = copies[item.files.sorted { $0.order < $1.order }.firstIndex { $0.id == primary.id } ?? 0]
        guard await OpenInSheet.present(primaryCopy) else { throw CancellationError() }
    }

    /// Links for emulators that open a game they already hold. Each works only after the game was
    /// given to that app once with "Open in…". Read from each app's source; not tried on a device.
    func knownEmulatorLinks(_ item: MediaItem) -> [(name: String, url: URL)] {
        guard let app, let primary = GameSaveCoordinator.launchFile(item), app.offline.isLocal(primary, of: item),
              let data = try? Data(contentsOf: app.offline.localURL(for: primary, of: item), options: .mappedIfSafe) else { return [] }
        var links: [(String, URL)] = []
        let platform = item.media?.game?.platformId?.lowercased() ?? ""
        if GameLaunchRules.deltaPlatforms.contains(platform), UIApplication.shared.canOpenURL(URL(string: "delta://")!),
           let url = GameLaunchRules.deltaGameURL(sha1: Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()) {
            links.append(("Delta", url))
        }
        if UIApplication.shared.canOpenURL(URL(string: "provenance://")!),
           let url = GameLaunchRules.provenanceGameURL(md5: Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()) {
            links.append(("Provenance", url))
        }
        return links
    }

    /// Opens a game an emulator already holds, timed like any other hand-off. No save sync: these apps keep saves to themselves.
    func open(_ item: MediaItem, link: URL) async {
        guard await UIApplication.shared.open(link) else { fail(SaveSafetyError("Could not launch game"), fallback: "Could not launch game"); return }
        app?.recents.record(item.id)
        ActivityTimer.shared.start(itemID: item.id, title: item.title, kind: .play, endsOnReturn: true)
    }

    // MARK: After the emulator

    /// The app is in front again, or has just started. A session that reached another app is
    /// captured and sealed, also when the system ended the app meanwhile: the hand-off is on disk.
    /// A capture that fails leaves the session open and the Saves page says so.
    private func returned() {
        guard GameLaunchRules.capturesOnReturn(handedOffHere: handedOffHere, wentToBackground: wentToBackground) else { return }
        wentToBackground = false
        Task {
            guard let coordinator, let itemID = try? coordinator.handedOffItem() else { return }
            handedOffHere = false
            _ = try? await coordinator.captureBackgrounded(itemID)
            noteChanged()
            await syncSaves()
        }
    }

    /// Sends queued versions and reads the server's, when cloud sync is on.
    func syncSaves() async {
        guard let app, app.progress.enabled else { return }
        await app.saves.flush()
        await app.saves.pull()
        noteChanged()
    }

    // MARK: Remove

    /// Removes a game's download unless a tracked session is still open.
    func remove(_ item: MediaItem) async {
        guard operations[item.id, default: GameOperationState()].tryStart(.remove) else { return }
        defer { operations[item.id]?.finish(.remove); noteChanged() }
        do {
            guard let coordinator, let app else { throw SaveSafetyError("Could not remove game") }
            try await coordinator.remove(item.id) {
                await MainActor.run {
                    app.offline.remove(item)
                    GameFiles.remove(item)
                }
                // The copies Play put in RetroArch's own folder go too.
                if let root = RetroArchFolder.remembered() { GameFiles.removeFromRetroArch(item, root: root) }
            }
        } catch {
            fail(error, fallback: "Could not remove game")
        }
    }

    /// Makes every downloaded game visible in Files and drops the copies of games no longer on the device.
    func refreshExposedFiles() {
        guard let app else { return }
        for item in app.items(of: .game) {
            if app.offline.isDownloaded(item) {
                _ = try? GameFiles.expose(item) { app.offline.localURL(for: $0, of: item) }
            } else if FileManager.default.fileExists(atPath: GameFiles.folder(for: item).path) {
                GameFiles.remove(item)
            }
        }
    }

    // MARK: The Mac launcher's names, for shared code

    /// iOS has no emulator build to pin a save to.
    static func compatibility(for item: MediaItem) -> SaveCompatibility? { nil }

    struct Emulator {
        let name: String
        var url: URL? { nil }
    }

    static func emulator(for launch: GameLaunch) -> Emulator { Emulator(name: GameLaunchRules.launcherDisplayName(launch.type)) }
    static func emulatorName(for launch: GameLaunch, platform: String?) -> String { emulator(for: launch).name }
}

/// The system's folder picker, awaited.
enum FolderPicker {
    private static var delegate: Delegate?

    /// `-saveFolderPick PATH` answers the picker in a UI test with a folder under the app's Documents.
    static var isStub: Bool { LaunchArguments.saveFolderPick != nil }

    static func pick() async -> URL? {
        if let stub = LaunchArguments.saveFolderPick {
            return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(stub, isDirectory: true)
        }
        guard let presenter = OpenInSheet.topController() else { return nil }
        return await withCheckedContinuation { continuation in
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
            let delegate = Delegate { url in
                Self.delegate = nil
                continuation.resume(returning: url)
            }
            Self.delegate = delegate
            picker.delegate = delegate
            picker.allowsMultipleSelection = false
            presenter.present(picker, animated: true)
        }
    }

    private final class Delegate: NSObject, UIDocumentPickerDelegate {
        let done: (URL?) -> Void
        init(done: @escaping (URL?) -> Void) { self.done = done }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { done(urls.first) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { done(nil) }
    }
}

/// The system "Open in…" sheet for one file.
enum OpenInSheet {
    static func topController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        var top = scene?.keyWindow?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }

    /// True when the player picked something, false when they closed the sheet.
    static func present(_ file: URL) async -> Bool {
        guard let presenter = topController() else { return false }
        return await withCheckedContinuation { continuation in
            let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            sheet.completionWithItemsHandler = { _, completed, _, _ in continuation.resume(returning: completed) }
            if let popover = sheet.popoverPresentationController {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.maxY - 120, width: 1, height: 1)
            }
            presenter.present(sheet, animated: true)
        }
    }
}

/// Stands in for an emulator in UI tests: `-saveFolderSeed YES` makes the folder that
/// `-saveFolderPick` names, laid out as RetroArch's with a mGBA folder, and `-gameHandOff stub`
/// writes a new in-game save there in place of a real hand-off.
enum UITestEmulator {
    private static var folder: URL? {
        LaunchArguments.saveFolderPick.map { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent($0, isDirectory: true) }
    }

    static func seed() {
        guard LaunchArguments.saveFolderSeed, let folder else { return }
        for path in ["saves/mGBA", "states/mGBA", "downloads"] {
            try? FileManager.default.createDirectory(at: folder.appendingPathComponent(path), withIntermediateDirectories: true)
        }
    }

    static func play(_ file: MediaFile) {
        guard let folder else { return }
        let name = (file.name as NSString).deletingPathExtension
        let save = folder.appendingPathComponent("saves/mGBA/\(name).srm")
        try? Data("in-game save \(Date().timeIntervalSince1970)".utf8).write(to: save)
    }
}
