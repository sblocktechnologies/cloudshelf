import Foundation

/// What a test run or a screenshot script passes on the command line, read the way the Mac
/// app reads `-openItem`: `simctl launch <device> com.sblock.cloudshelf -serverURL http://127.0.0.1:8791 -serverToken <token>`.
enum LaunchArguments {
    private static var arguments: [String: Any] {
        UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
    }

    /// A server for this run only. It is not saved, so the next plain launch shows what was set up
    /// in the app. Caches and downloads still go to the app's data folder; set `CLOUDSHELF_DATA_DIR`
    /// (as `SIMCTL_CHILD_CLOUDSHELF_DATA_DIR` in the simulator) to keep them apart too.
    static var serverConfig: ServerConfig? {
        guard let address = arguments["serverURL"] as? String, let url = ServerSetup.normalizedURL(address) else { return nil }
        return ServerConfig(baseURL: url, token: (arguments["serverToken"] as? String) ?? "")
    }

    /// `-saveServer YES` with `-serverURL` keeps that server, as if it had been typed into setup:
    /// a way to set up a device from a Mac without typing a token on it.
    static var savesServer: Bool { arguments["saveServer"] as? String == "YES" }

    /// `-openItem ITEM_ID` opens one item once the catalog has loaded.
    static var openItemID: String? { arguments["openItem"] as? String }

    /// `-showDetails ITEM_ID` pushes one item's details page once the catalog has loaded.
    static var detailsItemID: String? { arguments["showDetails"] as? String }

    /// `-tab NAME` starts on a place of the bar: collections, activity, search or more.
    static var tab: String? { arguments["tab"] as? String }

    /// `-route NAME` pushes one browse route at launch, for tests: `library:<id>` or `item:<id>`,
    /// whether or not the id is in the catalog.
    static var route: Route? {
        guard let value = arguments["route"] as? String, let colon = value.firstIndex(of: ":") else { return nil }
        let id = String(value[value.index(after: colon)...])
        switch value[..<colon] {
        case "library": return .library(id)
        case "item": return .item(id)
        default: return nil
        }
    }

    /// `-uiTestReset YES` clears the saved settings before the app reads them, so a UI test starts
    /// like a new install. The test passes its own data folder in `CLOUDSHELF_DATA_DIR`.
    static var resetsSettings: Bool { arguments["uiTestReset"] as? String == "YES" }

    /// `-uiTest YES` marks a run driven by a UI test.
    static var isUITest: Bool { arguments["uiTest"] as? String == "YES" }
}
