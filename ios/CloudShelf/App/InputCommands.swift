import GameController
import Observation
import SwiftUI

/// What a controller or a hardware keyboard asks for. iOS cannot post key events as the Mac's
/// `GamepadBridge` does, so the bridge names the command and the screen in front acts on it.
nonisolated enum InputCommand: Hashable, Sendable {
    case left, right, up, down, confirm, back, menu
    /// A controller's shoulders. They are their own inputs, as on Android: a reader turns by reading
    /// direction or moves by a sentence with them. A screen with no use for one gets `left` or `right`.
    case l1, r1
}

/// Android's mapping: the D-pad and the left stick move, L1 and R1 are their own commands, A
/// confirms, B goes back, X and Menu are the menu key. A held direction or shoulder repeats after
/// 0.4 s, every 0.12 s, as a held key does on Android. A repeat is sent marked as one.
nonisolated enum GamepadMapping {
    static let repeatDelay: TimeInterval = 0.4
    static let repeatInterval: TimeInterval = 0.12
    static let stickThreshold: Float = 0.5

    enum Control: Hashable, Sendable { case dpadLeft, dpadRight, dpadUp, dpadDown, leftShoulder, rightShoulder, a, b, x, menu }

    static func command(for control: Control) -> InputCommand {
        switch control {
        case .dpadLeft: .left
        case .dpadRight: .right
        case .leftShoulder: .l1
        case .rightShoulder: .r1
        case .dpadUp: .up
        case .dpadDown: .down
        case .a: .confirm
        case .b: .back
        case .x, .menu: .menu
        }
    }

    /// Only directions and shoulders repeat while held.
    static func repeats(_ command: InputCommand) -> Bool {
        switch command {
        case .left, .right, .up, .down, .l1, .r1: true
        default: false
        }
    }

    /// What a shoulder means to a screen that does not take it: the shelf's "D-pad left or L1".
    static func fallback(for command: InputCommand) -> InputCommand? {
        switch command {
        case .l1: .left
        case .r1: .right
        default: nil
        }
    }
}

/// Hands each command to the screen in front. Screens register a handler while they show; the newest
/// one is asked first, and a handler returns false to pass the command down.
@Observable
final class InputCommands {
    static let shared = InputCommands()

    @ObservationIgnored private var handlers: [(id: UUID, handle: (InputCommand) -> Bool)] = []
    @ObservationIgnored private var repeats: [GamepadMapping.Control: Task<Void, Never>] = [:]
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    /// True once a controller or key has been used, until the next touch.
    private(set) var inUse = false
    /// True while a screen's own focus marks show (a bar place, a selected card): a controller or
    /// key is in use and no control inside a panel or a screen holds the focus. See `InputFocus`.
    var isActive: Bool { inUse && InputFocus.shared.focused == nil }
    /// True while the command being handled comes from a held button or key. Android's readers
    /// take only the first press (`repeatCount > 0` is swallowed), so they ignore these.
    @ObservationIgnored private(set) var isRepeat = false
    @ObservationIgnored private var heldKeys: Set<GCKeyCode> = []

    private init() {}

    func register(_ id: UUID, _ handle: @escaping (InputCommand) -> Bool) {
        handlers.removeAll { $0.id == id }
        handlers.append((id, handle))
    }

    func unregister(_ id: UUID) { handlers.removeAll { $0.id == id } }

    @discardableResult
    func send(_ command: InputCommand, repeated: Bool = false) -> Bool {
        if !inUse { inUse = true }
        ActiveUseTracker.interaction()
        isRepeat = repeated
        defer { isRepeat = false }
        if deliver(command) { return true }
        if let other = GamepadMapping.fallback(for: command) { return deliver(other) }
        return false
    }

    /// An open panel's controls come first, then the screens, newest first.
    private func deliver(_ command: InputCommand) -> Bool {
        if InputFocus.shared.handleInPanel(command) { return true }
        for handler in handlers.reversed() where handler.handle(command) { return true }
        return false
    }

    /// A touch puts the focus marks away again.
    func touchUsed() {
        if inUse { inUse = false }
        InputFocus.shared.clear()
    }

    // MARK: Keyboard

    /// A key command from a hardware keyboard. The system sends the command again while the key is
    /// held, with nothing to tell the two apart, so the keyboard's own state does: a key that was
    /// never let go since its last command is a repeat.
    func keyPressed(_ command: InputCommand, key: GCKeyCode) {
        watchKeyboard()
        let down = GCKeyboard.coalesced?.keyboardInput?.button(forKeyCode: key)?.isPressed ?? false
        let repeated = down && heldKeys.contains(key)
        heldKeys.insert(key)
        send(command, repeated: repeated)
    }

    private func watchKeyboard() {
        guard let input = GCKeyboard.coalesced?.keyboardInput, input.keyChangedHandler == nil else { return }
        input.keyChangedHandler = { [weak self] _, _, key, pressed in
            MainActor.assumeIsolated { if !pressed { self?.heldKeys.remove(key) } }
        }
    }

    // MARK: Controllers

    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] _ in
            // Binding again is harmless, so every connected controller is bound.
            MainActor.assumeIsolated { GCController.controllers().forEach { self?.attach($0) } }
        })
        observers.append(center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseAll() }
        })
        GCController.controllers().forEach(attach)
    }

    private func attach(_ controller: GCController) {
        guard let pad = controller.extendedGamepad else { return }
        bind(pad.dpad.left, .dpadLeft)
        bind(pad.dpad.right, .dpadRight)
        bind(pad.dpad.up, .dpadUp)
        bind(pad.dpad.down, .dpadDown)
        bind(pad.leftShoulder, .leftShoulder)
        bind(pad.rightShoulder, .rightShoulder)
        bind(pad.buttonA, .a)
        bind(pad.buttonB, .b)
        bind(pad.buttonX, .x)
        bind(pad.buttonMenu, .menu)
        pad.leftThumbstick.valueChangedHandler = { [weak self] _, x, y in
            MainActor.assumeIsolated {
                let limit = GamepadMapping.stickThreshold
                self?.set(.dpadLeft, pressed: x < -limit, source: 1)
                self?.set(.dpadRight, pressed: x > limit, source: 1)
                self?.set(.dpadUp, pressed: y > limit, source: 1)
                self?.set(.dpadDown, pressed: y < -limit, source: 1)
            }
        }
    }

    private func bind(_ button: GCControllerButtonInput, _ control: GamepadMapping.Control) {
        button.pressedChangedHandler = { [weak self] _, _, pressed in
            MainActor.assumeIsolated { self?.set(control, pressed: pressed, source: 0) }
        }
    }

    @ObservationIgnored private var held: [GamepadMapping.Control: Set<Int>] = [:]

    /// The D-pad and the stick can hold one direction at once. It counts as one press.
    private func set(_ control: GamepadMapping.Control, pressed: Bool, source: Int) {
        var sources = held[control] ?? []
        let wasHeld = !sources.isEmpty
        if pressed { sources.insert(source) } else { sources.remove(source) }
        held[control] = sources
        if !wasHeld, !sources.isEmpty { press(control) }
        if wasHeld, sources.isEmpty { release(control) }
    }

    private func press(_ control: GamepadMapping.Control) {
        let command = GamepadMapping.command(for: control)
        send(command)
        guard GamepadMapping.repeats(command) else { return }
        repeats[control]?.cancel()
        repeats[control] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(GamepadMapping.repeatDelay))
            while !Task.isCancelled {
                self?.send(command, repeated: true)
                try? await Task.sleep(for: .seconds(GamepadMapping.repeatInterval))
            }
        }
    }

    private func release(_ control: GamepadMapping.Control) {
        repeats.removeValue(forKey: control)?.cancel()
    }

    private func releaseAll() {
        repeats.values.forEach { $0.cancel() }
        repeats = [:]
        held = [:]
    }
}

extension View {
    /// Receives controller and keyboard commands while this view shows. Return false to pass one on.
    func onInputCommand(_ handle: @escaping (InputCommand) -> Bool) -> some View {
        modifier(InputCommandHandler(handle: handle))
    }
}

private struct InputCommandHandler: ViewModifier {
    let handle: (InputCommand) -> Bool
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { InputCommands.shared.register(id, handle) }
            .onDisappear { InputCommands.shared.unregister(id) }
            .task(id: id) { InputCommands.shared.register(id, handle) }
    }
}

/// Hardware keyboard keys as commands: the arrows, Return and Space confirm, Escape goes back.
/// They are key commands without modifiers, so a text field that has the keyboard keeps its keys.
struct KeyboardCommands: View {
    var body: some View {
        Group {
            key(.leftArrow, .left, .leftArrow)
            key(.rightArrow, .right, .rightArrow)
            key(.upArrow, .up, .upArrow)
            key(.downArrow, .down, .downArrow)
            key(.return, .confirm, .returnOrEnter)
            key(.space, .confirm, .spacebar)
            key(.escape, .back, .escape)
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func key(_ key: KeyEquivalent, _ command: InputCommand, _ code: GCKeyCode) -> some View {
        Button("") { InputCommands.shared.keyPressed(command, key: code) }.keyboardShortcut(key, modifiers: [])
    }
}
