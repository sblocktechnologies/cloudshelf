import QuartzCore
import UIKit
import UIKit.UIGestureRecognizerSubclass

extension PackageHomography {
    /// The mapping as a layer transform, for a layer whose anchor point is its top left corner.
    nonisolated var transform3D: CATransform3D {
        var m = CATransform3DIdentity
        m.m11 = a; m.m12 = d; m.m14 = g
        m.m21 = b; m.m22 = e; m.m24 = h
        m.m41 = c; m.m42 = f; m.m44 = 1
        return m
    }
}

/// The turning package object: shows PackageSolidRenderer's display list with Core Animation
/// and moves it with PackageMotion.
///
/// Each entry of the list gets a shape layer for its path and, above it, a layer for its face.
/// The face layer carries the picture, and its transform is the perspective mapping onto the
/// four projected corners. Its light, glint and band of gloss are sublayers, so they sit in the
/// same plane. Layers are kept between frames in the order they are drawn.
final class PackageSolidView: UIView, UIGestureRecognizerDelegate {
    var content: PackageFaceContent {
        didSet { if content != oldValue { setNeedsLayout() } }
    }
    /// A soft pool of light under the object, as ARGB. 0 for none.
    var floorColor: UInt32 = 0 {
        didSet { if floorColor != oldValue { setNeedsLayout() } }
    }
    /// Inside a vertical scroller: a drag that starts up or down scrolls the page, and only a
    /// sideways start takes hold of the object.
    var yieldVerticalDrags = false
    /// The item's title, for the screen reader.
    var title = ""

    private(set) var motion: PackageMotion
    let renderer = PackageSolidRenderer()

    private let stage = CALayer()
    private var slots: [Slot] = []
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval?
    private var lastTranslation = CGPoint.zero
    private var pan: TouchDownPanGestureRecognizer!

    /// Touches this close to the screen's leading edge are left to the system's back swipe.
    private static let backSwipeEdge = 16.0

    init(content: PackageFaceContent, reducedMotion: Bool = UIAccessibility.isReduceMotionEnabled, idleTurn: Bool = true) {
        self.content = content
        motion = PackageMotion(reducedMotion: reducedMotion, idleTurn: idleTurn)
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        stage.anchorPoint = .zero
        layer.addSublayer(stage)

        pan = TouchDownPanGestureRecognizer(target: self, action: #selector(panned))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        pan.onTouchDown = { [weak self] in self?.touchedDown() }
        addGestureRecognizer(pan)

        isAccessibilityElement = true
        accessibilityIdentifier = "package-object"
        accessibilityHint = "Reset package view"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// A new item: back to the start, with the opening motion again.
    func restart(idleTurn: Bool = true) {
        motion = PackageMotion(reducedMotion: motion.reducedMotion, idleTurn: idleTurn)
        setNeedsLayout()
        updateLink()
    }

    /// Puts the object in a pose and stops it there. For tests and still pictures.
    func hold(pitch: Double, yaw: Double) {
        motion = PackageMotion(reducedMotion: true, idleTurn: false)
        motion.settle(pitch: pitch, yaw: yaw)
        setNeedsLayout()
        updateLink()
    }

    // MARK: Drawing

    override func layoutSubviews() {
        super.layoutSubviews()
        render()
    }

    private func render() {
        let scale = traitCollection.displayScale
        let pixel = scale > 0 ? scale : 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The renderer works in pixels, as on Android. The stage brings them back to points.
        stage.transform = CATransform3DMakeScale(1 / pixel, 1 / pixel, 1)
        let items = renderer.draw(width: bounds.width * pixel, height: bounds.height * pixel, content: content,
                                  pitchDegrees: motion.pitch, yawDegrees: motion.yaw, floorColor: floorColor)
        while slots.count < items.count {
            let slot = Slot()
            stage.addSublayer(slot.shape)
            stage.addSublayer(slot.face)
            slots.append(slot)
        }
        for (index, slot) in slots.enumerated() {
            if index < items.count { slot.show(items[index]) } else { slot.hide() }
        }
        CATransaction.commit()
    }

    // MARK: Motion

    override func didMoveToWindow() {
        super.didMoveToWindow()
        lastFrame = nil
        updateLink()
    }

    /// Runs the display link while something moves and the view is on screen. Stops it otherwise.
    private func updateLink() {
        guard window != nil, motion.isMoving else {
            link?.invalidate()
            link = nil
            lastFrame = nil
            return
        }
        if link == nil {
            let link = CADisplayLink(target: LinkTarget(self), selector: #selector(LinkTarget.tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let seconds = lastFrame.map { link.targetTimestamp - $0 } ?? link.duration
        lastFrame = link.targetTimestamp
        motion.step(min(max(seconds, 0), 0.1))
        render()
        updateLink()
    }

    private func touchedDown() {
        motion.touchDown()
        updateLink()
    }

    /// Half the smaller side is about the object's radius: the surface follows the finger.
    private var reach: Double { max(min(bounds.width, bounds.height) * 0.5, 1) }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began, .changed:
            if pan.state == .began { lastTranslation = .zero }
            let translation = pan.translation(in: self)
            motion.drag(dx: translation.x - lastTranslation.x, dy: translation.y - lastTranslation.y, reach: reach)
            lastTranslation = translation
            setNeedsLayout()
        case .ended:
            motion.release(velocityX: pan.velocity(in: self).x, reach: reach)
            setNeedsLayout()
            updateLink()
        case .cancelled, .failed:
            motion.release(velocityX: 0, reach: reach)
            setNeedsLayout()
            updateLink()
        default:
            break
        }
    }

    // MARK: Gestures

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard recognizer === pan else { return super.gestureRecognizerShouldBegin(recognizer) }
        guard yieldVerticalDrags else { return true }
        var travelled = pan.translation(in: self)
        if travelled == .zero { travelled = pan.velocity(in: self) }
        return !Self.yields(dx: travelled.x, dy: travelled.y)
    }

    /// A drag that starts more up or down than sideways belongs to the page.
    nonisolated static func yields(dx: Double, dy: Double) -> Bool { abs(dy) > abs(dx) }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // The strip along the leading edge belongs to the navigation stack's back swipe.
        guard let window else { return true }
        let x = touch.location(in: window).x
        let leftToRight = effectiveUserInterfaceLayoutDirection == .leftToRight
        return leftToRight ? x >= Self.backSwipeEdge : x <= window.bounds.width - Self.backSwipeEdge
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        // The page's scroller, and a swipe back from the middle of the screen, wait until this
        // drag has turned out not to be for the object. A sideways drag on it is then never theirs.
        other is UIPanGestureRecognizer && !(other is UIScreenEdgePanGestureRecognizer)
    }

    // MARK: Accessibility

    override var accessibilityLabel: String? {
        get { "\(title), interactive physical package. Drag horizontally to inspect the front, spine, and back." }
        set {}
    }

    /// The pose, so a test can tell that a drag turned the object.
    override var accessibilityValue: String? {
        get { Self.poseText(yaw: motion.yaw, pitch: motion.pitch) }
        set {}
    }

    nonisolated static func poseText(yaw: Double, pitch: Double) -> String {
        func whole(_ value: Double) -> Int { value.isFinite ? Int(value.rounded()) : 0 }
        return "yaw \(whole(yaw)), pitch \(whole(pitch))"
    }

    override func accessibilityActivate() -> Bool {
        act { $0.reset() }
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            [
                UIAccessibilityCustomAction(name: "Rotate left") { [weak self] _ in self?.act { $0.rotateLeft() } ?? false },
                UIAccessibilityCustomAction(name: "Rotate right") { [weak self] _ in self?.act { $0.rotateRight() } ?? false },
                UIAccessibilityCustomAction(name: "Tilt up") { [weak self] _ in self?.act { $0.tiltUp() } ?? false },
                UIAccessibilityCustomAction(name: "Tilt down") { [weak self] _ in self?.act { $0.tiltDown() } ?? false },
            ]
        }
        set {}
    }

    private func act(_ change: (inout PackageMotion) -> Void) -> Bool {
        change(&motion)
        setNeedsLayout()
        updateLink()
        return true
    }
}

/// A pan that also reports the first touch at once, before the finger has moved at all.
private final class TouchDownPanGestureRecognizer: UIPanGestureRecognizer {
    var onTouchDown: (() -> Void)?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        onTouchDown?()
        super.touchesBegan(touches, with: event)
    }
}

/// The display link keeps its target alive, so it gets this instead of the view.
private final class LinkTarget {
    weak var view: PackageSolidView?

    init(_ view: PackageSolidView) { self.view = view }

    @objc func tick(_ link: CADisplayLink) {
        if let view { view.tick(link) } else { link.invalidate() }
    }
}

/// The layers of one display list entry.
private final class Slot {
    let shape = CAShapeLayer()
    let face = CALayer()
    private let light = CALayer()
    private let glint = CALayer()
    private let gloss = CAGradientLayer()
    private var cut: CAShapeLayer?

    init() {
        shape.anchorPoint = .zero
        shape.lineJoin = .miter
        face.anchorPoint = .zero
        face.minificationFilter = .trilinear
        face.magnificationFilter = .linear
        face.allowsEdgeAntialiasing = true
        let white = UIColor.white.cgColor, clear = UIColor.white.withAlphaComponent(0).cgColor
        // Android's highlight: clear up to 30 percent, white at the middle, clear from 70 percent.
        gloss.colors = [clear, clear, white, clear, clear]
        gloss.locations = [0, 0.30, 0.5, 0.70, 1]
        for layer in [light, glint, gloss] {
            layer.anchorPoint = .zero
            layer.allowsEdgeAntialiasing = true
            face.addSublayer(layer)
        }
    }

    func hide() {
        if !shape.isHidden { shape.isHidden = true }
        if !face.isHidden {
            face.isHidden = true
            face.contents = nil
        }
    }

    func show(_ item: PackageSolidItem) {
        if item.path.isEmpty || (item.pathFill == 0 && item.pathStroke == 0) {
            shape.isHidden = true
        } else {
            shape.isHidden = false
            shape.path = Self.path(item.path)
            shape.fillColor = item.pathFill == 0 ? nil : PackageSolid.cgColor(item.pathFill)
            shape.strokeColor = item.pathStroke == 0 ? nil : PackageSolid.cgColor(item.pathStroke)
            shape.lineWidth = item.pathStrokeWidth
        }

        guard let homography = item.homography else {
            if !face.isHidden {
                face.isHidden = true
                face.contents = nil
            }
            return
        }
        let size = CGRect(origin: .zero, size: item.source.size)
        face.isHidden = false
        face.bounds = size
        // The renderer's mapping starts at the source rectangle. The layer's own space starts at 0.
        var transform = homography.transform3D
        transform.m41 += transform.m11 * item.source.minX + transform.m21 * item.source.minY
        transform.m42 += transform.m12 * item.source.minX + transform.m22 * item.source.minY
        transform.m44 += transform.m14 * item.source.minX + transform.m24 * item.source.minY
        face.transform = transform
        face.opacity = Float(item.alpha)
        if let picture = item.picture {
            face.contents = picture
            face.contentsRect = CGRect(x: item.source.minX / Double(picture.width), y: item.source.minY / Double(picture.height),
                                       width: item.source.width / Double(picture.width), height: item.source.height / Double(picture.height))
            face.backgroundColor = nil
        } else {
            face.contents = nil
            face.backgroundColor = item.color == 0 ? nil : PackageSolid.cgColor(item.color)
        }

        light.isHidden = item.light == 0
        if item.light != 0 {
            light.frame = size
            light.backgroundColor = PackageSolid.cgColor(item.light)
        }
        glint.isHidden = item.glint == 0
        if item.glint != 0 {
            glint.frame = size
            glint.backgroundColor = PackageSolid.cgColor(item.glint)
        }
        gloss.isHidden = item.glossAlpha <= 0
        if item.glossAlpha > 0 {
            gloss.frame = size
            gloss.opacity = Float(item.glossAlpha)
            // The band runs from (0, 0) to (1, .35) of the face, slid sideways as the face turns.
            gloss.startPoint = CGPoint(x: item.glossShift, y: 0)
            gloss.endPoint = CGPoint(x: 1 + item.glossShift, y: 0.35)
        }

        if item.clip.isEmpty {
            if face.mask != nil { face.mask = nil }
        } else {
            let cut = cut ?? CAShapeLayer()
            self.cut = cut
            cut.anchorPoint = .zero
            cut.frame = size
            cut.path = Self.path(item.clip, offset: item.source.origin)
            if face.mask !== cut { face.mask = cut }
        }
    }

    private static func path(_ points: [CGPoint], offset: CGPoint = .zero) -> CGPath {
        let path = CGMutablePath()
        for (index, point) in points.enumerated() {
            let moved = CGPoint(x: point.x - offset.x, y: point.y - offset.y)
            if index == 0 { path.move(to: moved) } else { path.addLine(to: moved) }
        }
        path.closeSubpath()
        return path
    }
}
