import SwiftUI

/// Holds a screen's one selection and shows the selected item's action row in a dock at the foot of
/// the screen, above the bar (`ShelfSelectionHost` in `ShelfSelection.kt`). The content gets the
/// primary action and the dock's height, to pad its list by.
struct ShelfSelectionHost<Content: View>: View {
    let selection: ShelfSelectionState
    /// The screen's shelves in order, each with its key and objects. The selection is one of them.
    let shelves: [(key: String, items: [ShelfItem])]
    let onDetails: (ShelfItem) -> Void
    @ViewBuilder var content: (_ primary: @escaping (ShelfItem) -> Void, _ dockHeight: CGFloat) -> Content

    @Environment(\.shelfActions) private var actions
    @Environment(\.shellRouter) private var router
    @Environment(\.appColors) private var colors
    @State private var dockHeight: CGFloat = 0
    /// The last item stays through the dock's exit, so it does not empty out while it folds away.
    @State private var shown: ShelfItem?
    @State private var id = UUID()

    var body: some View {
        let selected = selection.isEmpty ? nil : shelves.first { $0.key == selection.shelfKey }?.items.first { $0.id == selection.itemID }
        let primary: (ShelfItem) -> Void = { actions.runPrimary($0, details: onDetails) }
        ZStack(alignment: .bottom) {
            content(primary, selected != nil ? dockHeight : 0)
            if selected != nil, let item = selected ?? shown {
                GeometryReader { proxy in
                    VStack(spacing: 0) {
                        Rectangle().fill(colors.outlineVariant.opacity(0.6)).frame(height: 1)
                        // The shelf's own row, as on Android: wide, the text at the left and the buttons at the right.
                        let compact = proxy.size.width < 600
                        SelectedShelfActions(item: item, compact: compact, short: !compact, titleLines: 1,
                                             primaryID: "shelf-actions-primary", detailsID: "shelf-actions-details",
                                             soleDetailsID: "shelf-actions-details", onPrimary: primary, onDetails: onDetails)
                            .frame(maxWidth: .infinity)
                    }
                    .background(colors.background)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { dockHeight = $0 }
                    // The row rises under the finger as the first tap selects. If the second tap of a
                    // double tap lands on it, it starts the item and presses nothing by surprise.
                    .overlay {
                        if selection.taps.pendingSecondHalf {
                            Color.clear.contentShape(Rectangle()).onTapGesture { startSelected(primary) }
                        }
                    }
                    .frame(maxHeight: .infinity, alignment: .bottom)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shelf-actions-dock")
            }
        }
        .animation(.easeOut(duration: 0.2), value: selected?.id)
        // Every touch down, wherever it lands, for the double-tap half of the tap rule.
        .gesture(TouchDownWatcher { point, time in selection.taps.down(x: point.x, y: point.y, time: Int64(time * 1000)) })
        .onChange(of: selected, initial: true) { if let selected { shown = selected } }
        .onAppear { router?.registerSelection(id) { clearSelection() } }
        .onDisappear { router?.unregisterSelection(id) }
        .onInputCommand { command in
            // A controller's confirm does what a tap on the selected object does.
            if command == .confirm {
                guard let selected else { return false }
                primary(selected)
                return true
            }
            return moveSelection(command)
        }
    }

    /// A controller or keyboard moves the selection: left and right along a shelf, up and down
    /// between shelves. The object it lands on is selected at once, so the action row always shows
    /// what confirm will do. Past the last shelf the command passes on, to the bar.
    private func moveSelection(_ command: InputCommand) -> Bool {
        let filled = shelves.filter { !$0.items.isEmpty }
        guard !filled.isEmpty, [.left, .right, .up, .down].contains(command) else { return false }
        guard let row = filled.firstIndex(where: { $0.key == selection.shelfKey }),
              let column = filled[row].items.firstIndex(where: { $0.id == selection.itemID }) else {
            guard command == .right || command == .down else { return false }
            selection.select(filled[0].key, filled[0].items[0].id)
            return true
        }
        switch command {
        case .left: selection.select(filled[row].key, filled[row].items[max(column - 1, 0)].id)
        case .right: selection.select(filled[row].key, filled[row].items[min(column + 1, filled[row].items.count - 1)].id)
        case .up, .down:
            let next = row + (command == .down ? 1 : -1)
            guard filled.indices.contains(next) else { return false }
            selection.select(filled[next].key, filled[next].items[min(column, filled[next].items.count - 1)].id)
        default: return false
        }
        return true
    }

    private func clearSelection() -> Bool {
        guard !selection.isEmpty else { return false }
        selection.clear()
        return true
    }

    private func startSelected(_ primary: (ShelfItem) -> Void) {
        if case .start(let item) = selection.taps.startSelected(now: ShelfTaps.now) { primary(item) }
    }
}

extension ShelfSelectionState {
    /// A tap on an object of `shelf`: the first selects, a tap on the selected one runs `primary`.
    func tap(_ shelf: String, _ item: ShelfItem, primary: (ShelfItem) -> Void) {
        if let start = tap(shelf, item) { primary(start) }
    }
}


/// Reports every touch down in window coordinates with its time, and takes no part in any other
/// gesture: it neither prevents one nor is prevented. A SwiftUI drag used for this misses the
/// second touch of a fast double tap.
struct TouchDownWatcher: UIGestureRecognizerRepresentable {
    var onDown: (CGPoint, TimeInterval) -> Void

    func makeUIGestureRecognizer(context: Context) -> Recognizer {
        let recognizer = Recognizer()
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.onDown = onDown
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: Recognizer, context: Context) { recognizer.onDown = onDown }

    final class Recognizer: UIGestureRecognizer {
        var onDown: (CGPoint, TimeInterval) -> Void = { _, _ in }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            if let touch = touches.first { onDown(touch.location(in: nil), touch.timestamp) }
            state = .failed
        }

        override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    }
}
