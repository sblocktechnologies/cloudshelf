import SwiftUI
import Testing
import UIKit
@testable import CloudShelf

/// The focus over real controls: a panel drawn in a window, driven by the commands a controller
/// or a keyboard sends. A UI test cannot do this: the simulator takes no hardware keys from one.
@MainActor
@Suite(.serialized) struct InputFocusHostTests {
    private final class Log { var pressed: [String] = [] }

    @Test func focusEntersAPanelWalksItsControlsAndConfirmPressesOne() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let log = Log()
        let panel = VStack(spacing: 0) {
            Spacer()
            BarPanel(title: "Test") {
                BarPanelRow(icon: "paintpalette", label: "One") { log.pressed.append("one") }
                HStack(spacing: 8) {
                    ReaderChip(label: "A", selected: false) { log.pressed.append("a") }
                    ReaderChip(label: "B", selected: true) { log.pressed.append("b") }
                    Spacer()
                }
                .padding(.horizontal, 20)
                ReaderStepper(label: "Zoom", value: "100%", decreaseEnabled: false, increaseEnabled: true,
                              onDecrease: { log.pressed.append("minus") }, onIncrease: { log.pressed.append("plus") })
                BarPanelRow(icon: "arrow.clockwise", label: "Two") { log.pressed.append("two") }
            }
        }
        .environment(\.appColors, AppColors(.daylight))
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: panel)
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            InputCommands.shared.touchUsed()
        }
        try await Task.sleep(for: .milliseconds(500))
        let commands = InputCommands.shared
        let focus = InputFocus.shared

        // Left, right and confirm are the bar's until the focus is inside the panel.
        #expect(!commands.send(.left) && !commands.send(.confirm))
        #expect(focus.focused == nil && commands.isActive)
        // Up from the bar enters at the foot, and the bar's own mark steps aside.
        #expect(commands.send(.up))
        #expect(focus.focused != nil && !commands.isActive)
        #expect(commands.send(.confirm))
        #expect(log.pressed == ["two"])
        // The stepper: the disabled minus is passed over, so Up lands on plus.
        #expect(commands.send(.up) && commands.send(.confirm))
        #expect(log.pressed == ["two", "plus"])
        #expect(commands.send(.left) && commands.send(.confirm))
        #expect(log.pressed == ["two", "plus", "plus"])
        // The chips: left and right walk the row and stop at its ends.
        #expect(commands.send(.up))
        #expect(commands.send(.left) && commands.send(.left) && commands.send(.confirm))
        #expect(commands.send(.right) && commands.send(.right) && commands.send(.confirm))
        #expect(log.pressed == ["two", "plus", "plus", "a", "b"], "\(log.pressed)")
        #expect(commands.send(.up) && commands.send(.confirm))
        #expect(log.pressed.last == "one")
        // Down walks back to the foot. One more gives the focus back, for the bar.
        #expect(commands.send(.down) && commands.send(.down) && commands.send(.down))
        #expect(commands.send(.confirm) && log.pressed.last == "two")
        #expect(!commands.send(.down))
        #expect(focus.focused == nil && commands.isActive)
        // A touch puts every mark away.
        #expect(commands.send(.up))
        commands.touchUsed()
        #expect(focus.focused == nil && !commands.inUse)
    }
}
