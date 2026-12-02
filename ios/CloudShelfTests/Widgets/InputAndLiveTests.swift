import Foundation
import Testing
import UIKit
@testable import CloudShelf

@Suite struct AppGroupTests {
    /// iOS takes only a group that starts with `group.`. The Mac's form carries a team prefix.
    @Test func theIOSGroupHasTheIOSForm() {
        #expect(WidgetSnapshot.appGroup.hasPrefix("group."))
        #expect(WidgetSnapshot.fallbackGroup == "group.com.sblock.cloudshelf")
        #expect(Bundle.main.object(forInfoDictionaryKey: "CloudShelfAppGroup") as? String == WidgetSnapshot.appGroup)
    }

    /// The simulator gives the container to the default signature, so this pins the entitlement.
    @Test func theSharedContainerResolves() throws {
        #if targetEnvironment(simulator)
        let container = try #require(WidgetSnapshot.container)
        #expect(FileManager.default.isWritableFile(atPath: container.path))
        #endif
    }
}

@Suite struct InputFocusRulesTests {
    // A panel like Display: a row of three chips, a row of two, then a stepper's two buttons at the right.
    private let frames = [
        CGRect(x: 20, y: 100, width: 80, height: 32), CGRect(x: 108, y: 100, width: 80, height: 32), CGRect(x: 196, y: 100, width: 80, height: 32),
        CGRect(x: 20, y: 150, width: 120, height: 32), CGRect(x: 148, y: 150, width: 120, height: 32),
        CGRect(x: 200, y: 210, width: 48, height: 48), CGRect(x: 312, y: 210, width: 48, height: 48),
    ]

    private func next(_ from: Int, _ direction: InputFocusRules.Direction) -> Int? {
        let others = frames.indices.filter { $0 != from }
        return InputFocusRules.next(from: frames[from], in: others.map { frames[$0] }, direction: direction).map { others[$0] }
    }

    @Test func leftAndRightWalkARow() {
        #expect(next(0, .right) == 1 && next(1, .right) == 2)
        #expect(next(2, .left) == 1 && next(1, .left) == 0)
        // The ends stop: nothing wraps.
        #expect(next(0, .left) == nil)
        #expect(next(6, .right) == nil)
    }

    @Test func upAndDownGoToTheNearestControlInLine() {
        #expect(next(0, .down) == 3)
        #expect(next(2, .down) == 4)
        #expect(next(4, .down) == 5)
        #expect(next(5, .up) == 4)
        #expect(next(3, .up) == 0)
        // Nothing is under the stepper, so Down passes on to the bar.
        #expect(next(5, .down) == nil && next(6, .down) == nil)
        // A control off to the side is still reached when nothing is in line.
        #expect(next(3, .down) == 5)
    }

    @Test func focusEntersAtTheEdgeTheMoveComesFrom() {
        // Up from the bar lands at the foot, on the left-most control of the last row.
        #expect(InputFocusRules.entry(in: frames, direction: .up) == 5)
        #expect(InputFocusRules.entry(in: frames, direction: .down) == 0)
        #expect(InputFocusRules.entry(in: [], direction: .up) == nil)
    }

    @Test func onlyDirectionsMoveTheFocus() {
        #expect(InputFocusRules.direction(.left) == .left && InputFocusRules.direction(.down) == .down)
        #expect(InputFocusRules.direction(.confirm) == nil && InputFocusRules.direction(.l1) == nil && InputFocusRules.direction(.back) == nil)
    }

    @Test func theFocusedCardIsAndroids() {
        #expect(FocusedCard.scale == 1.025 && FocusedCard.shadowRadius == 12 && FocusedCard.duration == 0.16)
    }
}

@Suite struct ActivityTimerLiveTests {
    private func state(elapsed: Int, segment: TimeInterval, paused: Bool = false, title: String = "Chrono Trigger") -> ActivityTimer.State {
        ActivityTimer.State(itemID: "game-1", title: title, kind: .play, startedAt: Date(timeIntervalSince1970: 1000),
                            segmentStartedAt: Date(timeIntervalSince1970: segment), elapsedSeconds: elapsed, paused: paused, endsOnReturn: false)
    }

    @Test func theActivityShowsTheTimersTitleAndCount() {
        let shown = ActivityTimerLive.shown(for: state(elapsed: 90, segment: 2000))
        #expect(shown.itemID == "game-1" && shown.title == "Chrono Trigger")
        #expect(shown.state == .init(paused: false, elapsedSeconds: 90, countedAt: Date(timeIntervalSince1970: 2000)))
        // The system counts from here: 90 seconds before the running segment began.
        #expect(shown.state.zero == Date(timeIntervalSince1970: 1910))
    }

    @Test func aTickIsNotSentAndARealChangeIs() {
        let first = ActivityTimerLive.shown(for: state(elapsed: 90, segment: 2000))
        #expect(ActivityTimerLive.differs(first, from: nil))
        // A second later the timer has banked one second and moved its segment: the same clock.
        #expect(!ActivityTimerLive.differs(ActivityTimerLive.shown(for: state(elapsed: 91, segment: 2001)), from: first))
        // Pause, the time while paused, Resume and another item are all sent.
        let paused = ActivityTimerLive.shown(for: state(elapsed: 95, segment: 2005, paused: true))
        #expect(ActivityTimerLive.differs(paused, from: first))
        #expect(!ActivityTimerLive.differs(ActivityTimerLive.shown(for: state(elapsed: 95, segment: 2050, paused: true)), from: paused))
        #expect(ActivityTimerLive.differs(ActivityTimerLive.shown(for: state(elapsed: 95, segment: 2300)), from: paused))
        #expect(ActivityTimerLive.differs(ActivityTimerLive.shown(for: state(elapsed: 91, segment: 2001, title: "Other")), from: first))
    }

    @Test func thePausedTimeReadsAsAndroidsNotification() {
        for seconds in [0, 59, 60, 725, 3600, 3900, 86_400] {
            #expect(ActivityTimerAttributes.duration(seconds) == ActivityRules.timerDuration(seconds))
        }
        #expect(ActivityTimerAttributes.duration(3900) == "1h 05m")
        #expect(ActivityTimerAttributes.maximumSeconds == TimeInterval(ActivityTimer.maximumSeconds))
    }
}

@Suite struct LaunchThemeTests {
    @Test func aThemedLinkIsTheSameLinkUnderTheThemesScheme() throws {
        for name in LaunchTheme.names {
            let url = CloudShelfLink.open("a b").url(launchTheme: name)
            #expect(url.absoluteString == "cloudshelf-\(name)://open/a%20b")
            #expect(CloudShelfLink(url) == .open("a b"))
            #expect(CloudShelfLink(try #require(URL(string: "cloudshelf-\(name)://app"))) == .app)
        }
        // Follow System, and a name that is no theme, keep the plain scheme.
        #expect(CloudShelfLink.app.url(launchTheme: nil) == CloudShelfLink.app.url)
        #expect(CloudShelfLink.app.url(launchTheme: "sepia") == CloudShelfLink.app.url)
        #expect(CloudShelfLink(try #require(URL(string: "cloudshelf-sepia://app"))) == nil)
    }

    /// Each theme has a scheme the app takes, tied to a launch screen in the theme's page colour.
    @Test func everyThemeHasASchemeAndALaunchScreenInItsPageColour() throws {
        #expect(LaunchTheme.names == ReaderTheme.allCases.map(\.rawValue))
        let info = try #require(Bundle.main.infoDictionary)
        let types = try #require(info["CFBundleURLTypes"] as? [[String: Any]])
        let schemes = Set(types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] })
        let screens = try #require(info["UILaunchScreens"] as? [String: Any])
        let definitions = try #require(screens["UILaunchScreenDefinitions"] as? [[String: Any]])
        let colours = Dictionary(uniqueKeysWithValues: definitions.compactMap { definition -> (String, String)? in
            guard let id = definition["UILaunchScreenIdentifier"] as? String, let colour = definition["UIColorName"] as? String else { return nil }
            return (id, colour)
        })
        let links = try #require(screens["UIURLToLaunchScreenAssociations"] as? [String: String])
        #expect(schemes.contains(CloudShelfLink.scheme) && links[CloudShelfLink.scheme] == screens["UIDefaultLaunchScreen"] as? String)
        for theme in ReaderTheme.allCases {
            let scheme = LaunchTheme.scheme(for: theme.rawValue)
            #expect(schemes.contains(scheme), "\(scheme)")
            let screen = try #require(links[scheme])
            let name = try #require(colours[screen])
            let colour = try #require(UIColor(named: name))
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            colour.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            let hex = UInt32((red * 255).rounded()) << 16 | UInt32((green * 255).rounded()) << 8 | UInt32((blue * 255).rounded())
            #expect(hex == AppColors(theme).hex(.background), "\(theme.rawValue)")
        }
    }
}
