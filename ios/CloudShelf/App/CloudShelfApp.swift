import SwiftUI

@main
struct CloudShelfApp: App {
    @UIApplicationDelegateAdaptor(ShellAppDelegate.self) private var delegate
    @State private var app: AppModel
    /// Counts server changes. The shell is rebuilt for each, as Android restarts its process.
    @State private var generation = 0

    /// True when the app hosts the unit tests: it then shows nothing and stays off the network.
    static let isHostingTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil
        || NSClassFromString("XCTestCase") != nil

    init() {
        if LaunchArguments.resetsSettings, let domain = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: domain)
        }
        // Older reader settings carry over once, as on the Mac. A fresh install has none.
        ReaderThemeSetting.migrate()
        ReaderLayoutMigration.migrate()
        // `-saveServer YES` saves the server from the command line first, so the model loads it as its own.
        if !Self.isHostingTests, LaunchArguments.savesServer, let config = LaunchArguments.serverConfig { try? config.save() }
        let app = AppModel(loadSaved: !Self.isHostingTests)
        // `-serverURL` and `-serverToken` connect this run without the setup screen. See LaunchArguments.
        if !Self.isHostingTests, let config = LaunchArguments.serverConfig { app.apply(config) }
        if !Self.isHostingTests { ActivityTimerLive.shared.start(app) }
        _app = State(initialValue: app)
    }

    var body: some Scene {
        WindowGroup {
            if Self.isHostingTests {
                Color.clear
            } else {
                RootView()
                    .id(generation)
                    .environment(app)
                    .environment(\.saveServer, SaveServerAction(save: replaceServer))
            }
        }
        .commands {
            // For a hardware keyboard. The same action as the More panel's row.
            CommandGroup(after: .toolbar) {
                Button("Refresh the library") { Task { await app.refresh() } }.keyboardShortcut("r")
            }
        }
        // TODO(ios): more than one window on iPad, with a reader in its own scene as on the Mac.
    }

    /// Saves the profile and starts over with a new model, so every store reads the new server.
    /// Android exits its process here; an iOS app must not.
    private func replaceServer(_ config: ServerConfig) throws {
        try config.save()
        app.music.stop()
        app = AppModel()
        generation += 1
    }
}
