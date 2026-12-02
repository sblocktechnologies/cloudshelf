import Foundation

extension LaunchArguments {
    private static var values: [String: Any] { UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain) }

    /// `-gameHandOff stub` makes Play succeed without leaving the app, for UI tests.
    static var gameHandOffStub: Bool { values["gameHandOff"] as? String == "stub" }

    /// `-saveFolderPick PATH` answers the save folder picker with a folder under the app's Documents, for UI tests.
    static var saveFolderPick: String? { values["saveFolderPick"] as? String }

    /// `-saveFolderSeed YES` creates that folder with RetroArch's layout, for UI tests.
    static var saveFolderSeed: Bool { values["saveFolderSeed"] as? String == "YES" }
}
