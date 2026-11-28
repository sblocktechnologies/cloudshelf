import AppKit
import Observation
import SwiftUI

/// Hands verified offline game packages to a Mac emulator. Downloads live in the shared OfflineStore.
@Observable
final class GameLauncher {
    weak var app: AppModel?
    var lastError: String?

    /// A launch waiting on the player's save choices.
    struct PendingLaunch: Identifiable {
        let item: MediaItem
        var choices: [SaveChoice]
        let compatibility: SaveCompatibility?
        var id: String { item.id }
    }

    var pendingLaunch: PendingLaunch?

    func launch(_ item: MediaItem) async {
        guard let offline = app?.offline else { return }
        if !offline.isDownloaded(item) { await offline.download(item) }
        guard offline.isDownloaded(item), let launch = item.media?.game?.launch else { return }
        if launch.type == "retroarch", let saves = app?.saves {
            guard !saves.isEmulatorRunning() else { lastError = GameSaveError.emulatorRunning.localizedDescription; return }
            let compatibility = Self.compatibility(for: item)
            let choices = await saves.choices(for: item, compatibility: compatibility)
            if !choices.isEmpty {
                pendingLaunch = PendingLaunch(item: item, choices: choices, compatibility: compatibility)
                return
            }
        }
        start(item)
    }

    /// Hands the game to its emulator. RetroArch launches record the save baseline first and
    /// back up changed slots once it quits.
    func start(_ item: MediaItem) {
        pendingLaunch = nil
        guard let offline = app?.offline, let game = item.media?.game, let launch = game.launch else { return }
        let contentFile = item.files.first { $0.id == launch.contentFileId } ?? item.primaryFile
        guard let contentFile else { lastError = "This game has no launch file."; return }
        let rom = offline.localURL(for: contentFile, of: item)
        do {
            if launch.type == "retroarch", let compatibility = Self.compatibility(for: item) {
                app?.saves.beginSession(item, compatibility: compatibility)
            }
            try Self.start(launch: launch, platform: game.platformId, rom: rom)
            app?.recents.record(item.id)
            trackSession(item, emulator: Self.emulator(for: launch))
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// The RetroArch build and core this Mac will run the game with.
    static func compatibility(for item: MediaItem) -> SaveCompatibility? {
        guard let game = item.media?.game, let launch = game.launch, launch.type == "retroarch" else { return nil }
        let disc = item.files.first { $0.id == launch.contentFileId }?.relativePath ?? item.primaryFile?.relativePath ?? "unknown"
        let core = macCoreName(launch.suggestedCore).flatMap(retroArchCoreURL)
        return MacEmulatorIdentity.compatibility(platform: game.platformId ?? "unknown", disc: disc, appURL: retroArch.url, coreURL: core)
    }

    private var sessionObserver: NSObjectProtocol?

    /// Play time runs from launch until the emulator quits, like Android's game timer.
    /// RetroArch's quit also triggers the save backup.
    private func trackSession(_ item: MediaItem, emulator: Emulator) {
        guard let appURL = emulator.url else { return }
        if let sessionObserver { NSWorkspace.shared.notificationCenter.removeObserver(sessionObserver) }
        let started = Date()
        sessionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let quitURL = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleURL
            MainActor.assumeIsolated {
                guard let self, quitURL?.standardizedFileURL == appURL.standardizedFileURL else { return }
                if let observer = self.sessionObserver { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
                self.sessionObserver = nil
                let end = Date()
                self.app?.activity.record(itemID: item.id, kind: .play, start: started, end: end,
                                          activeSeconds: Int(end.timeIntervalSince(started)))
                if item.media?.game?.launch?.type == "retroarch" {
                    Task { await self.app?.saves.endSession(item) }
                }
            }
        }
    }

    // MARK: Emulators

    nonisolated enum LaunchError: LocalizedError {
        case missingApp(String), missingCore(String)

        var errorDescription: String? {
            switch self {
            case .missingApp(let name): "\(name) is not installed on this Mac."
            case .missingCore(let core): "RetroArch does not have the \(core) core. Install it from RetroArch's Online Updater."
            }
        }
    }

    struct Emulator {
        let name: String
        let bundleIDs: [String]
        let appNames: [String]

        var url: URL? {
            for id in bundleIDs {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return url }
            }
            let dirs = ["/Applications", NSHomeDirectory() + "/Applications"]
            for dir in dirs {
                for name in appNames {
                    let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".app")
                    if FileManager.default.fileExists(atPath: url.path) { return url }
                }
            }
            return nil
        }
    }

    static let retroArch = Emulator(name: "RetroArch", bundleIDs: ["com.libretro.dist.RetroArch", "com.libretro.RetroArch"], appNames: ["RetroArch"])
    static let dolphin = Emulator(name: "Dolphin", bundleIDs: ["org.dolphin-emu.dolphin"], appNames: ["Dolphin"])
    static let pcsx2 = Emulator(name: "PCSX2", bundleIDs: ["net.pcsx2.pcsx2"], appNames: ["PCSX2", "PCSX2-v2"])

    static func emulator(for launch: GameLaunch) -> Emulator {
        switch launch.type {
        case "dolphin": dolphin
        case "play": pcsx2
        default: retroArch
        }
    }

    static func emulatorName(for launch: GameLaunch, platform: String?) -> String {
        let emulator = emulator(for: launch)
        if launch.type == "retroarch", let core = macCoreName(launch.suggestedCore) {
            return "\(emulator.name) (\(core.replacingOccurrences(of: "_libretro.dylib", with: "")))"
        }
        return emulator.name
    }

    /// Android core names like `snes9x_libretro_android.so` map to `snes9x_libretro.dylib` on macOS.
    static func macCoreName(_ android: String?) -> String? {
        guard let android, !android.isEmpty else { return nil }
        let stem = android.replacingOccurrences(of: "_android.so", with: "").replacingOccurrences(of: ".so", with: "")
        return stem + ".dylib"
    }

    static func retroArchCoreURL(_ name: String) -> URL? {
        let candidates = [
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("RetroArch/cores/\(name)"),
            retroArch.url?.appendingPathComponent("Contents/Resources/cores/\(name)"),
        ].compactMap { $0 }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func start(launch: GameLaunch, platform: String?, rom: URL) throws {
        let emulator = emulator(for: launch)
        guard let appURL = emulator.url else { throw LaunchError.missingApp(emulator.name) }
        var arguments: [String]
        switch launch.type {
        case "dolphin":
            arguments = ["-e", rom.path]
        case "play":
            arguments = ["--", rom.path]
        default:
            guard let coreName = macCoreName(launch.suggestedCore) else {
                NSWorkspace.shared.open([rom], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
                return
            }
            guard let core = retroArchCoreURL(coreName) else { throw LaunchError.missingCore(coreName) }
            arguments = ["-L", core.path, rom.path]
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = arguments
        configuration.createsNewApplicationInstance = false
        NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
    }
}
