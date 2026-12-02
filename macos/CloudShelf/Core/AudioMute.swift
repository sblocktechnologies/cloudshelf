import AVFoundation

/// The one switch that keeps the app silent while tests run. On with the launch argument
/// `-muteAudio`, with `CLOUDSHELF_MUTE_AUDIO=1` in the environment, and while the app hosts unit
/// tests. Every player of the app comes from `player()`, so none can sound when it is on.
nonisolated enum AudioMute {
    static let argument = "-muteAudio"
    static let environmentKey = "CLOUDSHELF_MUTE_AUDIO"

    static let isOn = decide(arguments: ProcessInfo.processInfo.arguments,
                             environment: ProcessInfo.processInfo.environment,
                             hostsTests: NSClassFromString("XCTestCase") != nil)

    static func decide(arguments: [String], environment: [String: String], hostsTests: Bool) -> Bool {
        hostsTests || arguments.contains(argument) || environment[environmentKey] == "1"
            || environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil
    }

    /// A new player, muted for good when the switch is on. Code that sets `isMuted` itself must
    /// keep it true while `isOn`. The one exception is music with its sound tap attached: there
    /// `SoundProcessor` puts out silence after its meter has read the signal, because a muted
    /// player may hand the tap nothing to measure.
    @MainActor
    static func player() -> AVPlayer {
        let player = AVPlayer()
        if isOn { player.isMuted = true }
        return player
    }
}
