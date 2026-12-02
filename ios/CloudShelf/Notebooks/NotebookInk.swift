import CoreGraphics
import UIKit

/// The ink rules of Android's `NotebookInk.kt` and the draw block of `NotebookEditorScreen.kt`, as
/// pure functions. Coordinates and widths are page millimetres, kept as 32-bit floats so a page
/// written here holds the same numbers an Android device would write.
nonisolated enum NotebookInk {
    /// The pen colours a notebook offers, as stored on the server.
    static let penColors: [(hex: String, name: String)] = [("#18332A", "Forest green"), ("#1D4ED8", "Blue"), ("#B91C1C", "Red"), ("#111111", "Black")]
    static let penWidths: [(mm: Double, label: String)] = [(1, "Fine"), (1.5, "Medium"), (3, "Bold")]
    static let defaultColor = "#18332A"
    static let defaultWidth = 1.5
    /// Paper is never themed.
    static let paper = UIColor(red: 1, green: 0xFE / 255.0, blue: 0xF8 / 255.0, alpha: 1)
    static let paperBorder = UIColor(red: 0xB8 / 255.0, green: 0xB4 / 255.0, blue: 0xA8 / 255.0, alpha: 1)
    static let ruling = UIColor(red: 0x8A / 255.0, green: 0xA7 / 255.0, blue: 0xBE / 255.0, alpha: 0.34)
    /// What a finger stores as pressure. Only a pencil reports a real one.
    static let fingerPressure: Float = 1

    /// A touch in view points as a point in page millimetres, inside the page. Pressure is kept
    /// only when finite, between 0 and 1.
    static func normalize(x: Float, y: Float, canvasWidth: Float, canvasHeight: Float, pageWidthMm: Float, pageHeightMm: Float, pressure: Float?) -> InkPoint {
        let px = min(max(x / max(canvasWidth, 1) * pageWidthMm, 0), pageWidthMm)
        let py = min(max(y / max(canvasHeight, 1) * pageHeightMm, 0), pageHeightMm)
        let force = pressure.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
        return InkPoint(x: Double(px), y: Double(py), pressure: force.map(Double.init))
    }

    /// Whether a touch that has just landed starts a stroke: only when no stroke is in progress
    /// and it is the one pointer on the page. Anything else cancels, for a finger and a pencil alike.
    static func startsStroke(tracking: Bool, touchesDown: Int) -> Bool { !tracking && touchesDown == 1 }

    /// The page takes touches directly. While a page loads or is being added it reads as disabled.
    static func pageTraits(busy: Bool) -> UIAccessibilityTraits { busy ? [.allowsDirectInteraction, .notEnabled] : .allowsDirectInteraction }

    /// Width over height, or A4's when the sizes are unusable.
    static func aspectRatio(widthMm: Float, heightMm: Float) -> Float {
        let ratio = widthMm / heightMm
        return ratio.isFinite && ratio > 0 ? ratio : 210 / 297
    }

    /// Where the ruling falls: one spacing, two, and so on while less than the length.
    static func paperLines(lengthMm: Float, spacingMm: Float) -> [Float] {
        guard lengthMm.isFinite, spacingMm.isFinite, lengthMm > 0, spacingMm > 0 else { return [] }
        var lines: [Float] = []
        var next = spacingMm
        while next < lengthMm {
            lines.append(next)
            next += spacingMm
        }
        return lines
    }

    /// A pen width inside the limits the editor allows.
    static func clampedWidth(_ mm: Double) -> Double { Double(min(max(Float(mm), 0.5), 8)) }

    /// The drawn width at a point, in pixels. A missing pressure counts as full.
    static func width(strokeMm: Double, pxPerMm: CGFloat, pressure: Double?) -> CGFloat {
        max(CGFloat(strokeMm) * pxPerMm * (0.45 + CGFloat(pressure ?? 1) * 0.55), 1)
    }

    /// `#RRGGBB` or `#AARRGGBB`, as Android's `Color.parseColor` reads them. Anything else is black.
    static func color(_ hex: String) -> UIColor {
        guard hex.hasPrefix("#"), let value = UInt64(hex.dropFirst(), radix: 16), hex.count == 7 || hex.count == 9 else { return .black }
        let alpha = hex.count == 9 ? CGFloat((value >> 24) & 0xFF) / 255 : 1
        return UIColor(red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: alpha)
    }

    /// Draws strokes in order into a context that holds only ink. Each segment is a round-capped
    /// line as wide as the mean of its ends. A stroke of one point is a dot. An eraser stroke clears
    /// what is under it, so it wipes ink and leaves the paper alone. A highlighter draws as a pen.
    /// `scale` is pixels per view point, so widths never fall under one pixel.
    static func draw(_ strokes: [InkStroke], in context: CGContext, size: CGSize, pageWidthMm: Double, pageHeightMm: Double, scale: CGFloat) {
        guard pageWidthMm > 0, pageHeightMm > 0, size.width > 0 else { return }
        let pxPerMm = size.width * scale / CGFloat(pageWidthMm)
        func place(_ point: InkPoint) -> CGPoint {
            CGPoint(x: CGFloat(point.x / pageWidthMm) * size.width, y: CGFloat(point.y / pageHeightMm) * size.height)
        }
        context.saveGState()
        context.setLineCap(.round)
        for stroke in strokes where !stroke.points.isEmpty {
            let erases = stroke.tool == "eraser"
            context.setBlendMode(erases ? .clear : .normal)
            let ink = erases ? UIColor.black.cgColor : color(stroke.color).cgColor
            context.setStrokeColor(ink)
            context.setFillColor(ink)
            func width(_ point: InkPoint) -> CGFloat { NotebookInk.width(strokeMm: stroke.width, pxPerMm: pxPerMm, pressure: point.pressure) / scale }
            if stroke.points.count == 1 {
                let point = stroke.points[0], radius = width(point) / 2, centre = place(point)
                context.fillEllipse(in: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
                continue
            }
            for (start, end) in zip(stroke.points, stroke.points.dropFirst()) {
                context.setLineWidth((width(start) + width(end)) / 2)
                context.move(to: place(start))
                context.addLine(to: place(end))
                context.strokePath()
            }
        }
        context.restoreGState()
    }

    /// The paper, its border and its ruling.
    static func drawPaper(in context: CGContext, size: CGSize, paperStyle: String?, pageWidthMm: Double, pageHeightMm: Double, lineSpacingMm: Double?, scale: CGFloat) {
        context.setFillColor(paper.cgColor)
        context.fill(CGRect(origin: .zero, size: size))
        let spacing = Float(lineSpacingMm ?? 0), pixel = 1 / max(scale, 1)
        context.setFillColor(ruling.cgColor)
        if paperStyle == "ruled" || paperStyle == "grid" {
            for mm in paperLines(lengthMm: Float(pageHeightMm), spacingMm: spacing) {
                let y = CGFloat(mm) / CGFloat(pageHeightMm) * size.height
                context.fill(CGRect(x: 0, y: y - pixel / 2, width: size.width, height: pixel))
            }
        }
        if paperStyle == "grid" {
            for mm in paperLines(lengthMm: Float(pageWidthMm), spacingMm: spacing) {
                let x = CGFloat(mm) / CGFloat(pageWidthMm) * size.width
                context.fill(CGRect(x: x - pixel / 2, y: 0, width: pixel, height: size.height))
            }
        }
        context.setStrokeColor(paperBorder.cgColor)
        context.setLineWidth(1)
        context.stroke(CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5))
    }
}

/// The page: paper, ruling and ink, and every touch on it. Finished strokes are kept in a bitmap
/// that holds only ink, and the stroke being drawn is laid over it, so an eraser wipes ink and
/// never the paper.
///
/// One touch draws. A finger and an Apple Pencil both draw, until a pencil has touched the page:
/// from then on only the pencil draws, so a resting palm leaves no mark. A second finger cancels
/// the stroke in progress, as a second pointer does on Android. Every coalesced sample is stored
/// and the final position is stored too. Predicted samples are drawn and never stored.
final class NotebookInkView: UIView, UIPencilInteractionDelegate {
    struct Paper: Equatable {
        var pageWidthMm: Double
        var pageHeightMm: Double
        var paperStyle: String?
        var lineSpacingMm: Double?
    }

    var paper: Paper { didSet { if paper != oldValue { committed = nil; setNeedsDisplay() } } }
    /// The page's finished strokes, in drawing order.
    var strokes: [InkStroke] = [] { didSet { if strokes != oldValue { strokesChanged(from: oldValue) } } }
    /// The Pen panel's choices. The tool is fixed when a touch starts.
    var erasing = false
    var colorHex = NotebookInk.defaultColor
    var widthMm = NotebookInk.defaultWidth
    /// False while a page loads or a page is being added: touches are ignored.
    var drawingEnabled = true { didSet { if !drawingEnabled { abandon() } } }

    /// A touch went down on the page. The same touch still draws.
    var onBegin: (InkPoint, _ erases: Bool) -> Void = { _, _ in }
    var onAppend: ([InkPoint]) -> Void = { _ in }
    var onFinish: () -> Void = {}
    var onCancel: () -> Void = {}
    /// Any touch at all, for the activity timer.
    var onInteraction: () -> Void = {}
    /// The pencil was double-tapped or squeezed: switch between Pen and Eraser.
    var onToolSwitch: () -> Void = {}

    private var committed: CGImage?
    private var committedSize = CGSize.zero
    private var tracked: UITouch?
    private var active: [InkPoint] = []
    private var predicted: [InkPoint] = []
    private var activeErases = false

    init(paper: Paper) {
        self.paper = paper
        super.init(frame: .zero)
        isOpaque = true
        isMultipleTouchEnabled = true
        contentMode = .redraw
        addInteraction(UIPencilInteraction(delegate: self))
        isAccessibilityElement = true
        accessibilityIdentifier = "notebook-page"
        accessibilityTraits = .allowsDirectInteraction
        accessibilityValue = "0 strokes"
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Drawing

    private var scale: CGFloat { window?.screen.scale ?? traitCollection.displayScale }

    private func strokesChanged(from old: [InkStroke]) {
        accessibilityValue = "\(strokes.count) strokes"
        // One more stroke on the same page is drawn over the bitmap. Anything else redraws it.
        if let committed, committedSize == bounds.size, strokes.count == old.count + 1, Array(strokes.dropLast()) == old, let added = strokes.last {
            self.committed = render([added], over: committed)
        } else {
            committed = nil
        }
        setNeedsDisplay()
    }

    private func render(_ strokes: [InkStroke], over base: CGImage?) -> CGImage? {
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        committedSize = size
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            if let base {
                // A bitmap is stored bottom up: flip it back.
                context.saveGState()
                context.translateBy(x: 0, y: size.height)
                context.scaleBy(x: 1, y: -1)
                context.draw(base, in: CGRect(origin: .zero, size: size))
                context.restoreGState()
            }
            NotebookInk.draw(strokes, in: context, size: size, pageWidthMm: paper.pageWidthMm, pageHeightMm: paper.pageHeightMm, scale: scale)
        }.cgImage
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let size = bounds.size
        NotebookInk.drawPaper(in: context, size: size, paperStyle: paper.paperStyle, pageWidthMm: paper.pageWidthMm,
                              pageHeightMm: paper.pageHeightMm, lineSpacingMm: paper.lineSpacingMm, scale: scale)
        if committed == nil || committedSize != size { committed = render(strokes, over: nil) }
        // The ink sits in its own layer, so clearing touches ink only.
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        if let committed {
            context.saveGState()
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
            context.draw(committed, in: CGRect(origin: .zero, size: size))
            context.restoreGState()
        }
        if !active.isEmpty {
            let stroke = InkStroke(id: "", tool: activeErases ? "eraser" : "pen", color: colorHex, width: widthMm, points: active + predicted)
            NotebookInk.draw([stroke], in: context, size: size, pageWidthMm: paper.pageWidthMm, pageHeightMm: paper.pageHeightMm, scale: scale)
        }
        context.endTransparencyLayer()
    }

    // MARK: Touches

    private func point(_ touch: UITouch) -> InkPoint {
        let place = touch.preciseLocation(in: self)
        let pressure = touch.type == .pencil && touch.maximumPossibleForce > 0
            ? Float(touch.force / touch.maximumPossibleForce) : NotebookInk.fingerPressure
        return NotebookInk.normalize(x: Float(place.x), y: Float(place.y), canvasWidth: Float(bounds.width), canvasHeight: Float(bounds.height),
                                     pageWidthMm: Float(paper.pageWidthMm), pageHeightMm: Float(paper.pageHeightMm), pressure: pressure)
    }

    /// A finger and a pencil both draw, always. There is no palm rule, as on Android.
    private func draws(_ touch: UITouch) -> Bool {
        touch.type == .pencil || touch.type == .direct
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        onInteraction()
        guard drawingEnabled else { return }
        let down = (event?.allTouches ?? touches).filter { $0.view === self && draws($0) && $0.phase != .ended && $0.phase != .cancelled }.count
        guard NotebookInk.startsStroke(tracking: tracked != nil, touchesDown: down) else {
            // A second pointer cancels the stroke, whatever drew it (`ACTION_POINTER_DOWN`).
            cancelStroke()
            return
        }
        guard let touch = touches.first(where: { $0.type == .pencil }) ?? touches.first(where: draws) else { return }
        tracked = touch
        activeErases = erasing
        let first = point(touch)
        active = [first]
        predicted = []
        onBegin(first, activeErases)
        setNeedsDisplay()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        onInteraction()
        guard let tracked, touches.contains(tracked) else { return }
        let samples = (event?.coalescedTouches(for: tracked) ?? [tracked]).map(point)
        active.append(contentsOf: samples)
        predicted = (event?.predictedTouches(for: tracked) ?? []).map(point)
        onAppend(samples)
        setNeedsDisplay()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let tracked, touches.contains(tracked) else { return }
        let last = point(tracked)
        active.append(last)
        onAppend([last])
        self.tracked = nil
        predicted = []
        // The finished stroke arrives in `strokes` before the next frame is drawn.
        onFinish()
        active = []
        setNeedsDisplay()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let tracked, touches.contains(tracked) else { return }
        cancelStroke()
    }

    /// Drops the stroke in progress. Nothing is saved.
    private func cancelStroke() {
        guard tracked != nil else { return }
        abandon()
        onCancel()
    }

    private func abandon() {
        tracked = nil
        active = []
        predicted = []
        setNeedsDisplay()
    }

    /// Sets the page's label and marks it disabled while a page loads or is being added.
    func describe(label: String, busy: Bool) {
        accessibilityLabel = label
        accessibilityTraits = NotebookInk.pageTraits(busy: busy)
        drawingEnabled = !busy
    }

    // MARK: Pencil

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        onToolSwitch()
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        if squeeze.phase == .ended { onToolSwitch() }
    }
}
