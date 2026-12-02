import SwiftUI

/// A row of spines at one physical scale, with the selected edition turned out to show its cover.
/// Android's `LazyRow` of `InteractiveSpineCard`s: the row does not scroll under the finger. A
/// horizontal drag moves the selection instead, and the selected cover is kept in the centre.
///
/// The row reports touches and never decides what a tap means. The screen applies the tap rule.
struct SpineShelfRow: View {
    let items: [ShelfItem]
    /// One size per item, at the row's scale.
    let sizes: [SpineLayout.ObjectSize]
    let selectedID: String
    var selectedScale = SpineLayout.selectedScale
    var margin: Double
    /// True inside a page that scrolls up and down: a mostly vertical drag is left to the page.
    var insideScroll = false
    /// Every touch down, in the row's own space, with the touch's own time (system uptime), before it
    /// is known to be a tap or a drag.
    var onDown: (CGPoint, TimeInterval) -> Void = { _, _ in }
    var onTap: (ShelfItem) -> Void
    /// A tap that landed on no object.
    var onBackgroundTap: () -> Void = {}
    /// The drag moved the cursor to this edition.
    var onDragSelect: (ShelfItem) -> Void

    @Environment(\.appColors) private var colors
    @State private var gesture = GestureState()
    @State private var window = WindowMemory()
    /// The row's two shifts. Each selection adds the same distance to both, the first under the
    /// 90 ms glide and the second under the width spring. Their difference is drawn. See `glide`.
    @State private var glided = 0.0
    @State private var sprung = 0.0

    /// Movement under this is a tap: Android's touch slop of 8 dp.
    private static let touchSlop = 8.0
    private static let bottomPadding = 6.0

    private struct GestureState {
        var active = false
        var dragging = false
        var yielded = false
        var startX = 0.0
        var startY = 0.0
        var lastX = 0.0
        var cursor = SpineCursorDrag(selected: -1)
    }

    /// The slots drawn on the last pass, to tell a glide from a jump.
    private final class WindowMemory {
        var range = 0..<0
        var count = 0
        /// The selection of the last pass, and whether that pass jumped to it.
        var selectedID = ""
        var changed = false
        var jumped = false
    }

    var body: some View {
        GeometryReader { proxy in
            let viewport = proxy.size.width
            let selected = items.firstIndex { $0.id == selectedID }
            let row = SpineLayout.row(sizes, selected: selected, viewport: viewport, margin: margin, selectedScale: selectedScale)
            let visible = row.visible(viewport: viewport, overscan: viewport)
            // A selection that was off screen is jumped to. One on screen glides to the centre.
            let jump = selected.map { !window.range.contains($0) } ?? true || window.count != items.count
            let _ = remember(visible, jumped: jump)
            ZStack(alignment: .bottomLeading) {
                ShelfPlank()
                    .frame(width: viewport)
                    .offset(y: -2)
                ForEach(visible, id: \.self) { index in
                    let item = items[index]
                    SpineCard(item: item, size: sizes[index], revealed: index == selected, selectedScale: selectedScale)
                        .padding(.bottom, Self.bottomPadding)
                        .offset(x: row.origins[index] - row.scroll)
                        .zIndex(index == selected ? 2 : 0)
                        .id(item.id)
                }
                .animation(jump ? nil : .spring(response: SpineMotion.widthResponse, dampingFraction: SpineMotion.widthDamping),
                           value: row)
                .offset(x: -sprung)
                .animation(.spring(response: SpineMotion.widthResponse, dampingFraction: SpineMotion.widthDamping), value: sprung)
                .offset(x: glided)
                .animation(SpineMotion.glide, value: glided)
            }
            .onChange(of: row) { old, new in glide(from: old, to: new, selected: selected) }
            .frame(width: viewport, height: proxy.size.height, alignment: .bottomLeading)
            .contentShape(Rectangle())
            .gesture(touches(row: row, height: proxy.size.height, origin: proxy.frame(in: .global).origin))
        }
        .accessibilityElement(children: .contain)
        .accessibilityScrollAction { edge in
            // VoiceOver's three-finger swipe steps through the editions.
            guard let index = items.firstIndex(where: { $0.id == selectedID }) else { return }
            let next = edge == .trailing ? index + 1 : edge == .leading ? index - 1 : index
            if items.indices.contains(next), next != index { onDragSelect(items[next]) }
        }
    }

    private func remember(_ range: Range<Int>, jumped: Bool) {
        window.range = range
        window.count = items.count
        window.changed = window.selectedID != selectedID
        window.selectedID = selectedID
        window.jumped = jumped
    }

    /// Android moves the row in two ways at once. The slots take their new widths under a spring,
    /// and the row glides so the selected object is in the middle after 90 ms and stays there
    /// while the widths settle. Here every slot moves under the one spring, which would carry the
    /// selected object to the middle only as the spring ends. So the whole row is shifted by the
    /// distance still to go: the glide's share less the spring's.
    private func glide(from old: SpineLayout.Row, to new: SpineLayout.Row, selected: Int?) {
        guard window.changed, !window.jumped, !Platform.reduceMotion, let selected else { return }
        let distance = SpineLayout.glideDistance(from: old, to: new, selected: selected)
        guard distance != 0 else { return }
        glided += distance
        sprung += distance
    }

    private func touches(row: SpineLayout.Row, height: Double, origin: CGPoint) -> RowTouches {
        RowTouches(origin: origin, began: { point, time in
            gesture = GestureState(active: true, startX: point.x, startY: point.y, lastX: point.x,
                                   cursor: SpineCursorDrag(selected: items.firstIndex { $0.id == selectedID } ?? -1))
            onDown(point, time)
        }, moved: { point in
            guard gesture.active else { return }
            let dx = point.x - gesture.startX, dy = point.y - gesture.startY
            if !gesture.dragging && !gesture.yielded {
                if insideScroll, abs(dy) >= Self.touchSlop, abs(dy) > abs(dx) {
                    gesture.yielded = true
                } else if abs(dx) >= Self.touchSlop, abs(dx) > abs(dy) {
                    gesture.dragging = true
                    // The drag starts where the finger crossed the slop, as on Android.
                    gesture.lastX = gesture.startX + (dx > 0 ? Self.touchSlop : -Self.touchSlop)
                }
            }
            guard gesture.dragging else { return }
            let steps = gesture.cursor.drag(by: point.x - gesture.lastX, count: items.count)
            gesture.lastX = point.x
            for index in steps { onDragSelect(items[index]) }
        }, ended: { point, cancelled in
            let state = gesture
            gesture = GestureState()
            guard state.active, !cancelled, !state.dragging, !state.yielded,
                  hypot(point.x - state.startX, point.y - state.startY) < Self.touchSlop else { return }
            let start = CGPoint(x: state.startX, y: state.startY)
            if let index = hit(start, row: row, height: height) {
                onTap(items[index])
            } else {
                onBackgroundTap()
            }
        })
    }

    /// The object under a point of the row, by the settled layout.
    private func hit(_ point: CGPoint, row: SpineLayout.Row, height: Double) -> Int? {
        let x = point.x + row.scroll
        guard let index = row.origins.indices.first(where: { x >= row.origins[$0] && x <= row.origins[$0] + row.widths[$0] })
        else { return nil }
        let selected = items[index].id == selectedID
        let reach = (sizes[index].height * (selected ? selectedScale : 1)) + SpineLayout.foot + (selected ? SpineLayout.lift : 0)
        return point.y >= height - Self.bottomPadding - reach ? index : nil
    }
}

/// Every touch on the row, as it happens. It watches and never claims a touch, so a tap is not
/// held back, a double tap is two taps, and a page under the row still scrolls.
private struct RowTouches: UIGestureRecognizerRepresentable {
    /// The row's origin in the window, to give points in the row's own space.
    var origin: CGPoint
    /// A finger went down: where, and when on the system's uptime clock.
    var began: (CGPoint, TimeInterval) -> Void
    var moved: (CGPoint) -> Void
    /// The finger lifted, or the system took the touch away.
    var ended: (CGPoint, Bool) -> Void

    func makeUIGestureRecognizer(context: Context) -> Recognizer {
        let recognizer = Recognizer()
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.handlers = self
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: Recognizer, context: Context) {
        recognizer.handlers = self
    }

    final class Recognizer: UIGestureRecognizer {
        var handlers: RowTouches?
        private var tracked: UITouch?

        private func point(_ touch: UITouch) -> CGPoint {
            let inWindow = touch.location(in: nil)
            let origin = handlers?.origin ?? .zero
            return CGPoint(x: inWindow.x - origin.x, y: inWindow.y - origin.y)
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            guard tracked == nil, let touch = touches.first else { return }
            tracked = touch
            handlers?.began(point(touch), touch.timestamp)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let tracked, touches.contains(tracked) else { return }
            handlers?.moved(point(tracked))
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            finish(touches, cancelled: false)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            finish(touches, cancelled: true)
        }

        private func finish(_ touches: Set<UITouch>, cancelled: Bool) {
            guard let touch = tracked, touches.contains(touch) else { return }
            tracked = nil
            handlers?.ended(point(touch), cancelled)
            // It never recognizes: failing lets the next touch start a new sequence.
            state = .failed
        }

        override func reset() {
            tracked = nil
        }

        override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    }
}

/// A spine that springs open into the real cover. Android's `InteractiveSpineCard`.
struct SpineCard: View {
    let item: ShelfItem
    let size: SpineLayout.ObjectSize
    let revealed: Bool
    var selectedScale = 1.0

    @Environment(AppModel.self) private var app
    @Environment(\.appColors) private var colors
    @State private var loader: PackageArtworkLoader?
    /// The cover is built the first time the object is selected, and kept for the turn back.
    @State private var hasRevealed = false

    private var widthSpring: Animation { .spring(response: SpineMotion.widthResponse, dampingFraction: SpineMotion.widthDamping) }
    private var revealSpring: Animation { .spring(response: SpineMotion.revealResponse, dampingFraction: SpineMotion.revealDamping) }
    private var liftSpring: Animation { .spring(response: SpineMotion.liftResponse, dampingFraction: SpineMotion.liftDamping) }

    var body: some View {
        let content = loader?.content ?? PackageArtwork.content(item)
        let objectWidth = revealed ? size.cover : size.spine
        let emphasis = revealed ? selectedScale : 1
        let eye = max(size.cover, size.height) / SpineMotion.cameraDistance
        ZStack(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                // The contact shadow under every object.
                Capsule()
                    .fill(.black.opacity(0.78))
                    .frame(width: objectWidth * 0.88, height: 2)
                    .shadow(color: .black.opacity(0.6), radius: 3)
                    .offset(y: 1)
                    .animation(widthSpring, value: revealed)
                PackageFlatFaceView(content: content, role: .spine)
                    .frame(width: size.spine, height: size.height)
                    .shadow(color: .black.opacity(revealed ? 0 : 0.35), radius: 3.5, y: 2)
                    .modifier(SpineFlip(reveal: revealed ? 1 : 0, cover: false, perspective: eye))
                    .animation(revealSpring, value: revealed)
                if revealed || hasRevealed {
                    PackageFlatFaceView(content: content, role: .front)
                        .frame(width: size.cover, height: size.height)
                        .shadow(color: .black.opacity(0.45), radius: 7.5, y: 5)
                        .modifier(SpineFlip(reveal: revealed ? 1 : 0, cover: true, perspective: eye))
                        .animation(revealSpring, value: revealed)
                        // The front stays inside the leading edge while the slot widens.
                        .frame(width: objectWidth, alignment: .leading)
                        .animation(widthSpring, value: revealed)
                }
            }
            .frame(width: objectWidth, height: size.height, alignment: .bottom)
            .scaleEffect(emphasis, anchor: .bottom)
            .animation(revealSpring, value: revealed)
            .offset(y: revealed ? -SpineLayout.lift : 0)
            .animation(liftSpring, value: revealed)
            .padding(.bottom, SpineLayout.foot)
            if let status = statusColor {
                Circle()
                    .fill(status)
                    .overlay(Circle().stroke(colors.background, lineWidth: 1))
                    .frame(width: 5, height: 5)
                    .padding(.bottom, 2)
            }
        }
        // The slot is as wide as the grown object, so its growth moves the neighbours aside.
        .frame(width: objectWidth * emphasis, height: size.height + SpineLayout.foot, alignment: .bottom)
        .animation(widthSpring, value: revealed)
        .task(id: item) {
            let loader = loader ?? PackageArtworkLoader(item: item)
            self.loader = loader
            await loader.load(item, images: app.images, maxPixel: 768)
        }
        .onChange(of: revealed, initial: true) { _, now in if now { hasRevealed = true } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ShelfRules.cardDescription(item)
            + (revealed ? ", cover revealed, \(ShelfRules.selectedActionDescription(item))" : ", activate to reveal cover"))
        .accessibilityAddTraits(revealed ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("spine-\(item.id)")
    }

    /// Error colour after a failed download, secondary while one is waiting or running. There is
    /// no mark for "on this device", as on Android.
    private var statusColor: Color? {
        switch item.downloadState {
        case .error: colors.error
        case .queued, .downloading, .verifying: colors.secondary
        default: nil
        }
    }
}

/// The turn of a spine into its cover. Both faces hang on one hinge at the leading edge, half a
/// turn apart: the spine goes from 0 to -180 degrees and shows until the half way point, the
/// cover from 180 to 0 and shows from there.
private struct SpineFlip: ViewModifier, Animatable {
    var reveal: Double
    let cover: Bool
    let perspective: Double

    var animatableData: Double {
        get { reveal }
        set { reveal = newValue }
    }

    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(cover ? 180 * (1 - reveal) : -180 * reveal), axis: (x: 0, y: 1, z: 0),
                              anchor: .leading, perspective: perspective)
            .opacity(cover ? (reveal >= 0.5 ? 1 : 0) : (reveal <= 0.5 ? 1 : 0))
    }
}

extension SpineMotion {
    /// Android's `LinearOutSlowInEasing` over the glide's 90 ms.
    static var glide: Animation { .timingCurve(0, 0, 0.2, 1, duration: glideSeconds) }
}

/// The wooden ledge under a row of objects: a top plane, a face, three screw dots and a shadow.
/// Android's `ShelfPlank`. Its colours follow the theme's surface tones.
struct ShelfPlank: View {
    @Environment(\.appColors) private var colors

    var body: some View {
        let top = colors.surfaceContainerHighest, face = colors.surfaceVariant, lower = colors.surfaceContainerHigh
        let outline = colors.outline, reflection = colors.primary
        Canvas { context, size in
            let topEdge = 5.0, lowerEdge = 1.5, inset = 3.0
            var plane = Path()
            plane.move(to: CGPoint(x: 0, y: topEdge))
            plane.addLine(to: CGPoint(x: size.width, y: topEdge))
            plane.addLine(to: CGPoint(x: size.width - inset, y: 0))
            plane.addLine(to: CGPoint(x: inset, y: 0))
            plane.closeSubpath()
            context.fill(plane, with: .linearGradient(Gradient(colors: [.white.opacity(0.64), top, face]),
                                                      startPoint: .zero, endPoint: CGPoint(x: 0, y: topEdge)))
            context.fill(Path(CGRect(x: 0, y: topEdge, width: size.width, height: size.height - topEdge)),
                         with: .linearGradient(Gradient(colors: [face, lower, lower.opacity(0.86)]),
                                               startPoint: CGPoint(x: 0, y: topEdge), endPoint: CGPoint(x: 0, y: size.height)))
            func line(_ color: Color, _ from: CGPoint, _ to: CGPoint, _ width: Double) {
                var path = Path()
                path.move(to: from)
                path.addLine(to: to)
                context.stroke(path, with: .color(color), lineWidth: width)
            }
            line(outline.opacity(0.52), CGPoint(x: inset, y: 0.3), CGPoint(x: size.width - inset, y: 0.3), 0.8)
            line(.white.opacity(0.55), CGPoint(x: inset, y: 1.1), CGPoint(x: size.width - inset, y: 1.1), 0.5)
            line(reflection.opacity(0.22), CGPoint(x: 0, y: topEdge), CGPoint(x: size.width, y: topEdge), 0.6)
            context.fill(Path(CGRect(x: 0, y: size.height - lowerEdge, width: size.width, height: lowerEdge)),
                         with: .color(outline.opacity(0.42)))
            for position in [0.16, 0.50, 0.84] {
                let centre = CGPoint(x: size.width * position, y: topEdge + (size.height - topEdge - lowerEdge) * 0.55)
                context.fill(Path(ellipseIn: CGRect(x: centre.x - 0.8, y: centre.y - 0.8, width: 1.6, height: 1.6)),
                             with: .color(outline.opacity(0.42)))
                context.fill(Path(ellipseIn: CGRect(x: centre.x - 0.18 - 0.28, y: centre.y - 0.18 - 0.28, width: 0.56, height: 0.56)),
                             with: .color(.white.opacity(0.36)))
            }
            line(outline.opacity(0.38), CGPoint(x: 0.5, y: topEdge), CGPoint(x: 0.5, y: size.height), 0.6)
            line(outline.opacity(0.38), CGPoint(x: size.width - 0.5, y: topEdge), CGPoint(x: size.width - 0.5, y: size.height), 0.6)
        }
        .frame(height: 14)
        .shadow(color: .black.opacity(0.45), radius: 6, y: 6)
        .accessibilityHidden(true)
    }
}
