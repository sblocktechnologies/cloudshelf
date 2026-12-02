import SwiftUI
import UIKit

/// A swipe in from the left edge of the screen, for a full-screen player or editor that has no
/// navigation bar. iOS has no system Back button, so this stands where Android's Back does.
///
/// It listens on the window, not on a view of its own, so it covers the whole edge and takes no
/// touches from what is under it. Put it in a `.background`.
struct EdgeBackSwipe: UIViewRepresentable {
    var enabled = true
    let action: () -> Void

    final class Anchor: UIView {
        var action: () -> Void = {}
        let recognizer = UIScreenEdgePanGestureRecognizer()

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            recognizer.edges = .left
            recognizer.addTarget(self, action: #selector(swiped(_:)))
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            recognizer.view?.removeGestureRecognizer(recognizer)
            window?.addGestureRecognizer(recognizer)
        }

        @objc private func swiped(_ recognizer: UIScreenEdgePanGestureRecognizer) {
            if recognizer.state == .ended, recognizer.translation(in: recognizer.view).x > 40 { action() }
        }
    }

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.action = action
        view.recognizer.isEnabled = enabled
        return view
    }

    func updateUIView(_ view: Anchor, context: Context) {
        view.action = action
        view.recognizer.isEnabled = enabled
    }

    static func dismantleUIView(_ view: Anchor, coordinator: ()) {
        view.recognizer.view?.removeGestureRecognizer(view.recognizer)
    }
}
