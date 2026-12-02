import Observation
import SwiftUI
import UIKit

// Controller and keyboard focus over single controls. Android's focus system walks every chip,
// switch and row by where it is on screen. iOS has no such thing for a controller, so a control
// marks itself with `.inputFocus` and this file moves a focus mark between the marked controls by
// their place on screen. Confirm presses the marked one.
//
// A panel (`.inputFocusScope`) keeps the focus inside itself while it is open, and its controls are
// asked before any screen. Controls outside a panel are a screen's own: the shell asks for them
// after the screen's handlers and before the bar (`InputFocus.handleOnScreen`).

/// The rule for a move: which control is next in a direction.
nonisolated enum InputFocusRules {
    enum Direction: Sendable { case left, right, up, down }

    static func direction(_ command: InputCommand) -> Direction? {
        switch command {
        case .left: .left
        case .right: .right
        case .up: .up
        case .down: .down
        default: nil
        }
    }

    /// The index of the frame to move to from `current`, or nil when nothing lies that way. A
    /// candidate's centre must be past the current centre. Left and right stay in the row: only a
    /// control whose sides overlap the current one counts, and the nearest wins. Up and down go to
    /// the nearest row, whatever is in it, and there to the control nearest sideways, so no row is
    /// passed over because its controls sit to one side.
    static func next(from current: CGRect, in frames: [CGRect], direction: Direction) -> Int? {
        let horizontal = direction == .left || direction == .right
        var found: [(index: Int, along: CGFloat, across: CGFloat)] = []
        for (index, frame) in frames.enumerated() {
            let dx = frame.midX - current.midX, dy = frame.midY - current.midY
            let along: CGFloat, gap: CGFloat, centres: CGFloat
            switch direction {
            case .left, .right:
                along = direction == .left ? -dx : dx
                gap = max(frame.minY - current.maxY, current.minY - frame.maxY)
                centres = abs(dy)
            case .up, .down:
                along = direction == .up ? -dy : dy
                gap = max(frame.minX - current.maxX, current.minX - frame.maxX)
                centres = abs(dx)
            }
            guard along > 1 else { continue }
            // In line means the sides overlap by more than a point: rows that only touch do not.
            let inLine = gap < -1
            if horizontal, !inLine { continue }
            // In line, the distance between centres only breaks a tie.
            found.append((index, along, inLine ? centres * 0.05 : max(gap, 0) + 1000))
        }
        guard let nearest = found.map(\.along).min() else { return nil }
        if horizontal { return found.first { $0.along == nearest }?.index }
        return found.filter { $0.along <= nearest + rowTolerance }.min { $0.across < $1.across }?.index
    }

    /// Controls whose centres are within this of each other, up or down, are one row.
    static let rowTolerance: CGFloat = 12

    /// Where the focus lands when nothing holds it: the control nearest the edge the move comes
    /// from. Up enters at the foot (the bar is below), anything else at the top left.
    static func entry(in frames: [CGRect], direction: Direction) -> Int? {
        guard !frames.isEmpty else { return nil }
        switch direction {
        case .up: return frames.indices.max { (frames[$0].maxY, -frames[$0].minX) < (frames[$1].maxY, -frames[$1].minX) }
        default: return frames.indices.min { (frames[$0].minY, frames[$0].minX) < (frames[$1].minY, frames[$1].minX) }
        }
    }
}

@Observable
final class InputFocus {
    static let shared = InputFocus()

    /// The control that holds the focus, if any.
    private(set) var focused: UUID?

    @ObservationIgnored private var targets: [UUID: Target] = [:]
    /// Open panels, with the order they opened in. The newest one that has controls is in front.
    @ObservationIgnored private var scopes: [UUID: Int] = [:]
    @ObservationIgnored private var sequence = 0
    @ObservationIgnored private var lastOnScreen: UUID?

    struct Target {
        weak var probe: InputFocusProbe?
        var scope: UUID?
        var enabled: Bool
        var action: () -> Void
    }

    private init() {}

    // MARK: Registration

    func set(_ id: UUID, _ target: Target) { targets[id] = target }

    func remove(_ id: UUID) {
        targets[id] = nil
        if focused == id { focused = nil }
    }

    func openScope(_ id: UUID) {
        sequence += 1
        scopes[id] = sequence
    }

    func closeScope(_ id: UUID) {
        scopes[id] = nil
        if let focused, targets[focused]?.scope == id { self.focused = nil }
    }

    func clear() { if focused != nil { focused = nil } }

    // MARK: Commands

    /// Controls inside the open panel. Asked before every screen. Up from the bar enters the panel.
    /// A move past the panel's last control gives the focus back, so the command reaches the bar.
    func handleInPanel(_ command: InputCommand) -> Bool {
        guard let scope = frontScope() else {
            // A panel that closed takes its focus with it.
            if let focused, targets[focused]?.scope != nil { self.focused = nil }
            return false
        }
        return handle(command, scope: scope, entersOn: [.up])
    }

    /// Controls of the screen itself. The shell asks after the screen's own handlers.
    func handleOnScreen(_ command: InputCommand) -> Bool {
        guard frontScope() == nil else { return false }
        // Down with nothing focused is the bar's, so a screen that moves a selection of its own
        // (a shelf, a grid) still reaches the bar past its last row. Up from the bar comes in here.
        if handle(command, scope: nil, entersOn: [.left, .right, .up]) { return true }
        // A player or reader covers the shell: its bar is not there to take what is left over.
        return Self.isCovered && (InputFocusRules.direction(command) != nil || command == .confirm)
    }

    private func handle(_ command: InputCommand, scope: UUID?, entersOn: Set<InputFocusRules.Direction>) -> Bool {
        let live = candidates(in: scope)
        if let focused, !live.contains(where: { $0.id == focused }) { self.focused = nil }
        if command == .confirm {
            guard let focused, let target = targets[focused] else { return false }
            if target.enabled { target.action() }
            return true
        }
        guard let direction = InputFocusRules.direction(command), !live.isEmpty else { return false }
        let usable = live.filter(\.enabled)
        guard let focused, let current = live.first(where: { $0.id == focused }) else {
            guard entersOn.contains(direction) else { return false }
            // A screen takes its last control back, so a trip to the bar and back loses no place.
            if scope == nil, let lastOnScreen, usable.contains(where: { $0.id == lastOnScreen }) {
                focus(lastOnScreen)
                return true
            }
            let visible = usable.filter(\.onScreen)
            let pool = visible.isEmpty ? usable : visible
            guard let index = InputFocusRules.entry(in: pool.map(\.frame), direction: direction) else { return false }
            focus(pool[index].id)
            return true
        }
        let others = usable.filter { $0.id != focused }
        guard let index = InputFocusRules.next(from: current.frame, in: others.map(\.frame), direction: direction) else {
            // Nothing further down: the bar is next. Any other way, the focus stays where it is.
            guard direction == .down else { return true }
            if scope == nil { lastOnScreen = focused }
            self.focused = nil
            return false
        }
        focus(others[index].id)
        return true
    }

    private func focus(_ id: UUID) {
        focused = id
        targets[id]?.probe?.reveal()
    }

    // MARK: What is on screen

    private struct Candidate {
        let id: UUID
        let frame: CGRect
        let enabled: Bool
        let onScreen: Bool
    }

    /// The newest open panel with a control in the screen in front.
    private func frontScope() -> UUID? {
        let top = Self.frontView()
        let open = Set(targets.values.compactMap { target -> UUID? in
            guard let scope = target.scope, scopes[scope] != nil, let probe = target.probe, probe.isShown(in: top) else { return nil }
            return scope
        })
        return open.max { scopes[$0, default: 0] < scopes[$1, default: 0] }
    }

    private func candidates(in scope: UUID?) -> [Candidate] {
        let top = Self.frontView()
        return targets.compactMap { id, target in
            guard target.scope == scope, let probe = target.probe, probe.isShown(in: top), let window = probe.window else { return nil }
            let frame = probe.convert(probe.bounds, to: window)
            guard frame.width > 0, frame.height > 0 else { return nil }
            return Candidate(id: id, frame: frame, enabled: target.enabled, onScreen: window.bounds.intersects(frame))
        }
    }

    private static var rootController: UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return (scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first)?.rootViewController
    }

    /// The view of whatever covers the screen: a reader or player over the shell, else the shell.
    private static func frontView() -> UIView? {
        guard var controller = rootController else { return nil }
        while let presented = controller.presentedViewController, !presented.isBeingDismissed { controller = presented }
        return controller.view
    }

    private static var isCovered: Bool {
        guard let presented = rootController?.presentedViewController else { return false }
        return !presented.isBeingDismissed
    }
}

/// A clear view behind a control. It tells the focus where the control is and scrolls it into view.
final class InputFocusProbe: UIView {
    var id: UUID?
    var onWindow: ((Bool) -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindow?(window != nil)
    }

    func isShown(in front: UIView?) -> Bool {
        guard window != nil, let front else { return false }
        return isDescendant(of: front)
    }

    /// Brings the control into view in every scroll view around it.
    func reveal() {
        var view: UIView? = superview
        while let current = view {
            if let scroll = current as? UIScrollView {
                scroll.scrollRectToVisible(convert(bounds, to: scroll).insetBy(dx: -16, dy: -16), animated: true)
            }
            view = current.superview
        }
    }
}

private struct InputFocusProbeView: UIViewRepresentable {
    let id: UUID
    let scope: UUID?
    let enabled: Bool
    let action: () -> Void

    func makeUIView(context: Context) -> InputFocusProbe {
        let view = InputFocusProbe()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        view.id = id
        return view
    }

    func updateUIView(_ view: InputFocusProbe, context: Context) {
        let target = InputFocus.Target(probe: view, scope: scope, enabled: enabled, action: action)
        view.onWindow = { shown in
            if shown { InputFocus.shared.set(id, target) } else { InputFocus.shared.remove(id) }
        }
        if view.window != nil { InputFocus.shared.set(id, target) }
    }

    static func dismantleUIView(_ view: InputFocusProbe, coordinator: ()) {
        if let id = view.id { InputFocus.shared.remove(id) }
    }
}

extension EnvironmentValues {
    /// The panel a control is in, if any. `.inputFocusScope` sets it.
    @Entry var inputFocusScope: UUID?
}

private struct InputFocusModifier: ViewModifier {
    let enabled: Bool
    let cornerRadius: CGFloat
    let action: () -> Void
    @State private var id = UUID()
    @Environment(\.inputFocusScope) private var scope
    @Environment(\.appColors) private var colors

    func body(content: Content) -> some View {
        let focused = InputFocus.shared.focused == id && InputCommands.shared.inUse
        content
            // Both are hidden from accessibility, so the control stays one element with its own label.
            .background { InputFocusProbeView(id: id, scope: scope, enabled: enabled, action: action).accessibilityHidden(true) }
            .overlay {
                if focused {
                    RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(colors.primary, lineWidth: 2)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }
}

private struct InputFocusScopeModifier: ViewModifier {
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .environment(\.inputFocusScope, id)
            .onAppear { InputFocus.shared.openScope(id) }
            .onDisappear { InputFocus.shared.closeScope(id) }
    }
}

extension View {
    /// Lets a controller or keyboard move to this control and press it. The mark is a line in the
    /// theme's primary colour around it. `action` is what a tap does.
    func inputFocus(enabled: Bool = true, cornerRadius: CGFloat = ShelfShape.small, action: @escaping () -> Void) -> some View {
        modifier(InputFocusModifier(enabled: enabled, cornerRadius: cornerRadius, action: action))
    }

    /// Marks a panel: while it shows, the focus moves among its controls only.
    func inputFocusScope() -> some View { modifier(InputFocusScopeModifier()) }
}

/// Android's focused card (`FocusTarget` in `MediaCards.kt`): 1.025 times its size over 160 ms, with
/// a 12 point shadow. The card's own code draws the primary border.
nonisolated enum FocusedCard {
    static let scale: CGFloat = 1.025
    static let shadowRadius: CGFloat = 12
    static let duration = 0.16
}

extension View {
    func focusedCard(_ focused: Bool) -> some View {
        scaleEffect(focused ? FocusedCard.scale : 1)
            .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: focused ? FocusedCard.shadowRadius : 0, y: focused ? 4 : 0)
            .animation(.easeInOut(duration: FocusedCard.duration), value: focused)
    }
}
