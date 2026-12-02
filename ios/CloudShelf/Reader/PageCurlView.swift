import UIKit

/// Draws a page snapshot with Android's curl (`PageCurlPainter.draw`): the outgoing page's image, clipped
/// along a curved crease, with the blank back of the sheet folding over. The area the sheet has left stays
/// transparent, so the incoming page under the view shows through.
enum PageCurlPainter {
    /// `context` has its origin at the top left, as in `UIView.draw(_:)`. `progress` runs from 0 (flat) to
    /// 1 (gone). `forward` lifts the page from its right edge. `touchY` is where the finger holds the
    /// sheet and `fromTop` says which corner leads. `backColor` is the sheet's back. Lengths are points.
    static func draw(in context: CGContext, image: CGImage, size: CGSize, progress: CGFloat, forward: Bool,
                     fromTop: Bool, touchY: CGFloat, backColor: UIColor) {
        let width = size.width, pageHeight = size.height
        guard width > 0, pageHeight > 0 else { return }
        if progress <= 0.001 {
            drawPage(image, in: context, size: size)
            return
        }
        let edge = CGFloat(PageTurnRules.curlEdgeX(width: width, progress: progress, forward: forward))
        let curlWidth = min(max(width * 0.20, 36), width * 0.30)
        let curve = curlWidth * 0.18
        let anchorY = min(max(touchY, 1), pageHeight - 1)
        let lowerHeight = pageHeight - anchorY
        let side: CGFloat = forward ? 1 : -1
        let topDistance = anchorY / pageHeight
        let bottomDistance = lowerHeight / pageHeight
        let linearTravel = width * progress
        let cornerTravel = min(width, linearTravel * 1.05)
        let laggedTravel = width * progress * progress
        func x(forTravel travel: CGFloat) -> CGFloat { forward ? width - travel : travel }
        let topX = x(forTravel: fromTop ? cornerTravel : laggedTravel)
        let touchX = edge - side * curve * 0.30
        let bottomX = x(forTravel: fromTop ? laggedTravel : cornerTravel)

        func addCrease(to path: CGMutablePath) {
            path.addLine(to: CGPoint(x: topX, y: 0))
            path.addCurve(to: CGPoint(x: touchX, y: anchorY),
                          control1: CGPoint(x: topX, y: anchorY * 0.42),
                          control2: CGPoint(x: touchX, y: anchorY * 0.62))
            path.addCurve(to: CGPoint(x: bottomX, y: pageHeight),
                          control1: CGPoint(x: touchX, y: anchorY + lowerHeight * 0.38),
                          control2: CGPoint(x: bottomX, y: anchorY + lowerHeight * 0.58))
        }

        let crease = CGMutablePath()
        crease.move(to: CGPoint(x: topX, y: 0))
        addCrease(to: crease)

        // The page still lying flat: everything on the far side of the crease.
        let clip = CGMutablePath()
        clip.move(to: CGPoint(x: forward ? 0 : width, y: 0))
        addCrease(to: clip)
        clip.addLine(to: CGPoint(x: forward ? 0 : width, y: pageHeight))
        clip.closeSubpath()
        context.saveGState()
        context.addPath(clip)
        context.clip()
        drawPage(image, in: context, size: size)
        context.restoreGState()

        let exposed = forward ? width - edge : edge
        let foldExtent = max(min(curlWidth * 0.78, exposed * 0.56), 1)
        let innerTopX = topX - side * foldExtent * (0.30 + 0.70 * (1 - topDistance))
        let innerTouchX = touchX - side * foldExtent
        let innerBottomX = bottomX - side * foldExtent * (0.30 + 0.70 * (1 - bottomDistance))
        let fold = CGMutablePath()
        fold.move(to: CGPoint(x: innerTopX, y: 0))
        addCrease(to: fold)
        fold.addLine(to: CGPoint(x: innerBottomX, y: pageHeight))
        fold.addCurve(to: CGPoint(x: innerTouchX, y: anchorY),
                      control1: CGPoint(x: innerBottomX, y: anchorY + lowerHeight * 0.58),
                      control2: CGPoint(x: innerTouchX, y: anchorY + lowerHeight * 0.38))
        fold.addCurve(to: CGPoint(x: innerTopX, y: 0),
                      control1: CGPoint(x: innerTouchX, y: anchorY * 0.62),
                      control2: CGPoint(x: innerTopX, y: anchorY * 0.42))
        fold.closeSubpath()
        // A sheet is opaque. Keep its back blank instead of mirroring publication text.
        context.setFillColor(backColor.cgColor)
        context.addPath(fold)
        context.fillPath()
        // Android's 0x10000000 over a light back, 0x14FFFFFF over a dark one.
        let wash = isLight(backColor) ? UIColor(white: 0, alpha: 16.0 / 255) : UIColor(white: 1, alpha: 20.0 / 255)
        context.setFillColor(wash.cgColor)
        context.addPath(fold)
        context.fillPath()

        // Shadow along the crease (0x30000000), then a thin highlight beside it (0x38FFFFFF).
        context.setLineCap(.round)
        context.setLineWidth(min(width * 0.035, 12))
        context.setStrokeColor(UIColor(white: 0, alpha: 48.0 / 255).cgColor)
        context.addPath(crease)
        context.strokePath()
        context.saveGState()
        context.translateBy(x: -side * 2.5, y: 0)
        context.setLineWidth(2.2)
        context.setStrokeColor(UIColor(white: 1, alpha: 56.0 / 255).cgColor)
        context.addPath(crease)
        context.strokePath()
        context.restoreGState()
    }

    /// Core Graphics draws images bottom up, so the image is flipped back for a top-left context.
    private static func drawPage(_ image: CGImage, in context: CGContext, size: CGSize) {
        context.saveGState()
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: size))
        context.restoreGState()
    }

    /// Android's rule: red + green + blue of the 8-bit colour is at least 384.
    private static func isLight(_ color: UIColor) -> Bool {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return true }
        return Int((red * 255).rounded()) + Int((green * 255).rounded()) + Int((blue * 255).rounded()) >= 384
    }
}

/// A view that shows one snapshot, flat or curling. The owner sets the values and the view redraws.
final class PageCurlView: UIView {
    /// The outgoing page. Nil draws nothing, so the view is transparent.
    var snapshot: UIImage? { didSet { setNeedsDisplay() } }
    /// 0 (flat) to 1 (gone).
    var progress: CGFloat = 0 { didSet { if progress != oldValue { setNeedsDisplay() } } }
    /// Lift from the right edge.
    var forward = true { didSet { if forward != oldValue { setNeedsDisplay() } } }
    var fromTop = false { didSet { if fromTop != oldValue { setNeedsDisplay() } } }
    var touchY: CGFloat = 0 { didSet { if touchY != oldValue { setNeedsDisplay() } } }
    /// The theme's page colour. The back of the sheet is blank.
    var backColor: UIColor = .white { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    override func draw(_ rect: CGRect) {
        guard let image = snapshot?.cgImage, let context = UIGraphicsGetCurrentContext() else { return }
        PageCurlPainter.draw(in: context, image: image, size: bounds.size, progress: min(max(progress, 0), 1),
                             forward: forward, fromTop: fromTop, touchY: touchY, backColor: backColor)
    }
}
