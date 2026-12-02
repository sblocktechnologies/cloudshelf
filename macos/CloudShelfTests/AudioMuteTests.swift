import AVFoundation
import Foundation
import Testing
@testable import CloudShelf

struct AudioMuteTests {
    @Test func theSwitchIsOffForAPlainLaunch() {
        #expect(!AudioMute.decide(arguments: ["CloudShelf", "-serverURL", "http://127.0.0.1:8791"], environment: ["HOME": "/"], hostsTests: false))
        #expect(!AudioMute.decide(arguments: [], environment: ["CLOUDSHELF_MUTE_AUDIO": "0"], hostsTests: false))
    }

    @Test func theArgumentTheEnvironmentAndATestHostTurnItOn() {
        #expect(AudioMute.decide(arguments: ["CloudShelf", "-muteAudio", "YES"], environment: [:], hostsTests: false))
        #expect(AudioMute.decide(arguments: [], environment: ["CLOUDSHELF_MUTE_AUDIO": "1"], hostsTests: false))
        #expect(AudioMute.decide(arguments: [], environment: ["XCTestConfigurationFilePath": "/x"], hostsTests: false))
        #expect(AudioMute.decide(arguments: [], environment: ["XCTestBundlePath": "/x"], hostsTests: false))
        #expect(AudioMute.decide(arguments: [], environment: [:], hostsTests: true))
    }

    /// The app is hosting these tests, so the switch is on and every player it hands out is muted.
    @Test @MainActor func aPlayerMadeWhileTestsRunIsMuted() {
        #expect(AudioMute.isOn)
        #expect(AudioMute.player().isMuted)
    }
}
