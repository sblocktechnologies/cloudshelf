import AppKit
import GameController

/// Turns game controller input into the keys the app already handles, so every screen that
/// works with the keyboard also works with a controller: the D-pad and L1/R1 are arrows,
/// A is Return, B is Escape, X and Menu are Space. Held directions repeat like keys.
final class GamepadBridge {
    static let shared = GamepadBridge()

    private struct Key {
        let code: UInt16
        let characters: String
    }

    private static let left = Key(code: 123, characters: String(UnicodeScalar(NSLeftArrowFunctionKey)!))
    private static let right = Key(code: 124, characters: String(UnicodeScalar(NSRightArrowFunctionKey)!))
    private static let down = Key(code: 125, characters: String(UnicodeScalar(NSDownArrowFunctionKey)!))
    private static let up = Key(code: 126, characters: String(UnicodeScalar(NSUpArrowFunctionKey)!))
    private static let enter = Key(code: 36, characters: "\r")
    private static let escape = Key(code: 53, characters: "\u{1b}")
    private static let space = Key(code: 49, characters: " ")

    private var repeatTimer: Timer?
    private var observers: [NSObjectProtocol] = []

    func start() {
        GCController.shouldMonitorBackgroundEvents = false
        observers.append(NotificationCenter.default.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] _ in
            // Attaching only sets handlers, so re-attaching every controller is harmless.
            MainActor.assumeIsolated { GCController.controllers().forEach { self?.attach($0) } }
        })
        GCController.controllers().forEach(attach)
        GCController.startWirelessControllerDiscovery {}
    }

    private func attach(_ controller: GCController) {
        guard let pad = controller.extendedGamepad else { return }
        bind(pad.dpad.left, Self.left, repeats: true)
        bind(pad.dpad.right, Self.right, repeats: true)
        bind(pad.dpad.up, Self.up, repeats: true)
        bind(pad.dpad.down, Self.down, repeats: true)
        bind(pad.leftShoulder, Self.left, repeats: true)
        bind(pad.rightShoulder, Self.right, repeats: true)
        bind(pad.buttonA, Self.enter)
        bind(pad.buttonB, Self.escape)
        bind(pad.buttonX, Self.space)
        bind(pad.buttonMenu, Self.space)
    }

    private func bind(_ button: GCControllerButtonInput, _ key: Key, repeats: Bool = false) {
        button.pressedChangedHandler = { [weak self] _, _, pressed in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.repeatTimer?.invalidate()
                self.repeatTimer = nil
                guard pressed else { return }
                self.send(key)
                guard repeats else { return }
                self.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { _ in
                            MainActor.assumeIsolated { self?.send(key) }
                        }
                    }
                }
            }
        }
    }

    private func send(_ key: Key) {
        guard NSApp.isActive, let window = NSApp.keyWindow else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, characters: key.characters,
                                         charactersIgnoringModifiers: key.characters, isARepeat: false, keyCode: key.code)
            if let event { NSApp.postEvent(event, atStart: false) }
        }
    }
}
