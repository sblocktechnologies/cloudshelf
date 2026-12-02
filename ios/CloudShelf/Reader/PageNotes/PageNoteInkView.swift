import SwiftUI
import UIKit

/// The ink rules of Android's `InkPage`, as pure functions.
nonisolated enum PageNoteGeometry {
    /// A stroke is erased when one of its points is nearer than this to the eraser, in screen points.
    static let eraserRadius: CGFloat = 16

    /// The picture, aspect-fit and centred in `bounds`.
    static func imageRect(imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// A touch as a fraction of the picture. Nil outside it: those points are dropped.
    static func fraction(of point: CGPoint, in rect: CGRect) -> CGPoint? {
        guard rect.width > 0, rect.height > 0,
              point.x >= rect.minX, point.x < rect.maxX, point.y >= rect.minY, point.y < rect.maxY else { return nil }
        return CGPoint(x: (point.x - rect.minX) / rect.width, y: (point.y - rect.minY) / rect.height)
    }

    /// The pen's width in image pixels. It scales with the picture.
    static func strokeWidth(imageWidth: CGFloat) -> CGFloat { max(imageWidth / 500, 1.5) }

    /// The strokes left after the eraser touches `fraction`. `size` is the picture's size on screen.
    /// Whole strokes go; nothing is split.
    static func erasing(_ strokes: [[CGPoint]], at fraction: CGPoint, size: CGSize, radius: CGFloat = eraserRadius) -> [[CGPoint]] {
        strokes.filter { stroke in
            !stroke.contains { hypot(($0.x - fraction.x) * size.width, ($0.y - fraction.y) * size.height) < radius }
        }
    }

    /// Undo drops the last stroke in the list. It never brings back an erased one.
    static func undoing(_ strokes: [[CGPoint]]) -> [[CGPoint]] { Array(strokes.dropLast()) }

    /// The strokes as one polyline path, scaled to `size`. A small nudge makes a single dot show.
    static func path(_ strokes: [[CGPoint]], size: CGSize, nudge: CGFloat) -> CGPath {
        let path = CGMutablePath()
        for stroke in strokes {
            for (index, point) in stroke.enumerated() {
                let scaled = CGPoint(x: point.x * size.width, y: point.y * size.height)
                if index == 0 {
                    path.move(to: scaled)
                    path.addLine(to: CGPoint(x: scaled.x + nudge, y: scaled.y))
                } else {
                    path.addLine(to: scaled)
                }
            }
        }
        return path
    }
}

/// The saved picture with pen strokes over it. A finger or the pencil draws, one touch at a time.
/// Ink is one colour at one width, so the stored format stays a bare list of points.
final class PageNoteInkView: UIView, UIPencilInteractionDelegate {
    let image: UIImage
    private(set) var strokes: [[CGPoint]]
    /// The Eraser chip. The tool is fixed when a touch starts.
    var erasing = false
    /// A touch has started on the page: the screen puts its bar away.
    var onPenDown: () -> Void = {}
    /// A stroke was added, erased or undone.
    var onChange: () -> Void = {}
    /// The pencil was double-tapped or squeezed: switch between Pen and Eraser.
    var onToolSwitch: () -> Void = {}

    private let inkColor: UIColor
    private let imageSize: CGSize
    private let pictureLayer = CALayer()
    private let committedLayer = CAShapeLayer()
    private let activeLayer = CAShapeLayer()
    private var tracked: UITouch?
    private var active: [CGPoint]?
    private var strokeErases = false
    private var dirty = false

    init(image: UIImage, strokes: [[CGPoint]], inkColor: UIColor, pageColor: UIColor) {
        self.image = image
        self.strokes = strokes
        self.inkColor = inkColor
        imageSize = Self.pixelSize(image)
        super.init(frame: .zero)
        backgroundColor = pageColor
        isMultipleTouchEnabled = false
        pictureLayer.contents = image.cgImage
        pictureLayer.masksToBounds = true
        layer.addSublayer(pictureLayer)
        for shape in [committedLayer, activeLayer] {
            shape.fillColor = nil
            shape.strokeColor = inkColor.cgColor
            shape.lineCap = .round
            shape.lineJoin = .round
            pictureLayer.addSublayer(shape)
        }
        addInteraction(UIPencilInteraction(delegate: self))
        isAccessibilityElement = true
        accessibilityIdentifier = "note-ink"
        accessibilityLabel = "Page"
        accessibilityTraits = .allowsDirectInteraction
        updateAccessibility()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private static func pixelSize(_ image: UIImage) -> CGSize {
        CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
    }

    private var imageRect: CGRect { PageNoteGeometry.imageRect(imageSize: imageSize, in: bounds) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let rect = imageRect
        withoutAnimation {
            pictureLayer.frame = rect
            let width = PageNoteGeometry.strokeWidth(imageWidth: imageSize.width) * (imageSize.width > 0 ? rect.width / imageSize.width : 1)
            for shape in [committedLayer, activeLayer] {
                shape.frame = pictureLayer.bounds
                shape.lineWidth = width
            }
        }
        redrawCommitted()
        redrawActive(tail: [])
    }

    private func withoutAnimation(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    private func path(_ strokes: [[CGPoint]]) -> CGPath {
        let size = imageRect.size
        return PageNoteGeometry.path(strokes, size: size, nudge: imageSize.width > 0 ? 0.001 * size.width / imageSize.width : 0.001)
    }

    private func redrawCommitted() {
        withoutAnimation { committedLayer.path = path(strokes) }
        updateAccessibility()
    }

    /// The open stroke, with a predicted tail that is drawn but never stored.
    private func redrawActive(tail: [CGPoint]) {
        withoutAnimation { activeLayer.path = active.map { path([$0 + tail]) } }
    }

    private func updateAccessibility() { accessibilityValue = "\(strokes.count) strokes" }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // One touch at a time. A second finger or a resting palm is ignored.
        guard tracked == nil, let touch = touches.first(where: { $0.type == .direct || $0.type == .pencil }) else { return }
        tracked = touch
        strokeErases = erasing
        onPenDown()
        if !strokeErases { active = [] }
        take(touch, event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let tracked, touches.contains(tracked) else { return }
        take(tracked, event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let tracked, touches.contains(tracked) else { return }
        take(tracked, event, predict: false)
        finishStroke()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let tracked, touches.contains(tracked) else { return }
        finishStroke()
    }

    /// Every sample since the last event goes into the stroke, or under the eraser.
    private func take(_ touch: UITouch, _ event: UIEvent?, predict: Bool = true) {
        let rect = imageRect
        for sample in event?.coalescedTouches(for: touch) ?? [touch] {
            guard let fraction = PageNoteGeometry.fraction(of: sample.preciseLocation(in: self), in: rect) else { continue }
            if strokeErases {
                let kept = PageNoteGeometry.erasing(strokes, at: fraction, size: rect.size)
                if kept.count != strokes.count {
                    strokes = kept
                    dirty = true
                    redrawCommitted()
                }
            } else {
                active?.append(fraction)
            }
        }
        guard active != nil else { return }
        let tail = predict ? (event?.predictedTouches(for: touch) ?? []).compactMap {
            PageNoteGeometry.fraction(of: $0.preciseLocation(in: self), in: rect)
        } : []
        redrawActive(tail: tail)
    }

    /// Ends the open stroke, if there is one, and reports a change.
    func finishStroke() {
        if let active, !active.isEmpty {
            strokes.append(active)
            dirty = true
        }
        active = nil
        tracked = nil
        if dirty {
            dirty = false
            redrawCommitted()
            onChange()
        }
        redrawActive(tail: [])
    }

    /// Removes the last stroke in the list. There is no redo.
    func undo() {
        finishStroke()
        guard !strokes.isEmpty else { return }
        strokes = PageNoteGeometry.undoing(strokes)
        redrawCommitted()
        onChange()
    }

    // MARK: Pencil

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        onToolSwitch()
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        if squeeze.phase == .ended { onToolSwitch() }
    }

    // MARK: Export

    /// The page colour over the whole context, then the picture aspect-fit in `bounds` with its ink
    /// (`drawDocument`). The context has its origin at the top left, as UIKit's renderers give it.
    static func drawDocument(image: UIImage, strokes: [[CGPoint]], inkColor: UIColor, pageColor: UIColor,
                             in context: CGContext, page: CGRect, bounds: CGRect) {
        let imageSize = pixelSize(image)
        let rect = PageNoteGeometry.imageRect(imageSize: imageSize, in: bounds)
        context.setFillColor(pageColor.cgColor)
        context.fill(page)
        image.draw(in: rect)
        guard imageSize.width > 0 else { return }
        let scale = rect.width / imageSize.width
        context.saveGState()
        context.clip(to: rect)
        context.translateBy(x: rect.minX, y: rect.minY)
        context.addPath(PageNoteGeometry.path(strokes, size: rect.size, nudge: 0.001 * scale))
        context.setStrokeColor(inkColor.cgColor)
        context.setLineWidth(PageNoteGeometry.strokeWidth(imageWidth: imageSize.width) * scale)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
        context.restoreGState()
    }
}

/// Shows an ink view the screen made. The screen keeps the view, so it can undo and read the strokes.
struct PageNoteInkCanvas: UIViewRepresentable {
    let view: PageNoteInkView
    let erasing: Bool

    func makeUIView(context: Context) -> PageNoteInkView { view }

    func updateUIView(_ view: PageNoteInkView, context: Context) { view.erasing = erasing }
}
