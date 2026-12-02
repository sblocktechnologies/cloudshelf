import CoreGraphics
import CoreText
import Foundation

/// The six faces of a spiral notebook. Android's SpiralNotebookArtwork.kt.
nonisolated enum SpiralNotebook {
    /// Same pitch and end margins on the front, back and binding faces. Not a product specification.
    static func ringCenters(heightMm: Double) -> [Double] {
        let count = max(Int((heightMm - 12) / 8.5), 2)
        return (0..<count).map { 7 + Double($0) * (heightMm - 14) / Double(count - 1) }
    }

    /// Draws one face. Panel coordinates are millimetres from the face's top left, so the caller
    /// scales the context first. The package envelope and shelf spacing do not change.
    static func drawPanel(_ context: CGContext, spec: PhysicalPackageSpec, role: PackageFaceRole, cover: CGImage?, title: String) {
        let w: CGFloat = role == .spine || role == .foreEdge ? spec.record.depthMm : spec.record.widthMm
        let h: CGFloat = role == .top || role == .bottom ? spec.record.depthMm : spec.record.heightMm
        let base = PackageColors.parse(spec.coverColor) ?? 0xFF20_2021

        if role == .front || role == .back {
            let back = role == .back
            // The wire occupies the reserved binding margin, not extra shelf width.
            context.saveGState()
            if back { mirror(context, width: w) }
            context.setFillColor(PackageColors.cgColor(0xFFE6_DFCE))
            context.addPath(FacePaint.roundedRect(CGRect(x: 5.2, y: 0.8, width: w - 0.6 - 5.2, height: h - 0.5 - 0.8), radius: 3))
            context.fillPath()
            let board = FacePaint.roundedRect(CGRect(x: 6, y: 0.1, width: w - 0.2 - 6, height: h - 1 - 0.1), radius: 3.5)
            context.saveGState()
            context.addPath(board)
            context.clip()
            FacePaint.gradient(context, colors: [PackageColors.shade(base, 1.16), base, PackageColors.shade(base, 0.78)],
                               from: CGPoint(x: 6, y: 0), to: CGPoint(x: w, y: h))
            // Fine deterministic grain, fixed in package space rather than screen space.
            if let grain {
                let scale: CGFloat = spec.coverStyle == "linen" ? 0.10 : 0.175
                context.interpolationQuality = .none
                context.draw(grain, in: CGRect(x: 0, y: 0, width: 8 * scale, height: 8 * scale), byTiling: true)
            }
            context.restoreGState()
            context.setStrokeColor(PackageColors.cgColor(0x406F_6F6F))
            context.setLineWidth(0.18)
            context.addPath(board)
            context.strokePath()
            context.restoreGState()

            if let cover, cover.width > 0, cover.height > 0 {
                let panel = back ? spec.record.back : spec.record.front
                let fit = PackageArtPlacement.fittedPanel(sourceRatio: Double(cover.width) / Double(cover.height),
                                                          targetRatio: (w * panel.width) / (h * panel.height))
                context.saveGState()
                context.interpolationQuality = .high
                PackageTexture.drawImage(context, cover, in: CGRect(
                    x: w * (panel.left + fit.left * panel.width), y: h * (panel.top + fit.top * panel.height),
                    width: w * fit.width * panel.width, height: h * fit.height * panel.height))
                context.restoreGState()
            } else if !back {
                drawTitle(context, title, width: w, height: h)
            }

            context.saveGState()
            if back { mirror(context, width: w) }
            for center in ringCenters(heightMm: h) {
                let cy = CGFloat(center)
                let hole = FacePaint.roundedRect(CGRect(x: 8.3, y: cy - 1.9, width: 3.3, height: 3.8), radius: 0.35)
                context.setFillColor(PackageColors.cgColor(0xFF0C_0C0D))
                context.addPath(hole)
                context.fillPath()
                context.setStrokeColor(PackageColors.cgColor(0xFF8B_7953))
                context.setLineWidth(0.22)
                context.addPath(hole)
                context.strokePath()
                drawTwinWire(context, CGRect(x: 0.7, y: cy - 1.35, width: 9.7, height: 2.7))
            }
            context.restoreGState()
        } else {
            // Exposed cream page block, recessed between the two separate cover boards.
            let vertical = role == .spine || role == .foreEdge
            if vertical {
                FacePaint.fill(context, CGRect(x: 0.3, y: 0.6, width: 0.7, height: h - 1.2), base)
                FacePaint.fill(context, CGRect(x: w - 1, y: 0.6, width: 0.7, height: h - 1.2), base)
            } else {
                FacePaint.fill(context, CGRect(x: 6, y: 0.3, width: w - 6.5, height: 0.7), base)
                FacePaint.fill(context, CGRect(x: 6, y: h - 1, width: w - 6.5, height: 0.7), base)
            }
            let inset = min(1.2, (vertical ? w : h) * 0.2)
            let pages = vertical ? CGRect(x: inset, y: 2, width: w - inset * 2, height: h - 4)
                : CGRect(x: 7, y: inset, width: w - 1.6 - 7, height: h - inset * 2)
            guard pages.width > 0, pages.height > 0 else { return }
            FacePaint.gradient(context, in: pages, colors: [0xFFBD_B4A2, 0xFFFA_F4E6, 0xFFDE_D5C4],
                               from: CGPoint(x: pages.minX, y: pages.minY),
                               to: vertical ? CGPoint(x: pages.maxX, y: pages.minY) : CGPoint(x: pages.minX, y: pages.maxY))
            for index in 0..<32 {
                let t = CGFloat(index + 1) / 33
                if vertical {
                    FacePaint.down(context, pages, t, color: 0x557C_725F, width: 0.12)
                } else {
                    FacePaint.across(context, pages, t, color: 0x557C_725F, width: 0.12)
                }
            }
            if role == .spine {
                for center in ringCenters(heightMm: h) {
                    drawTwinWire(context, CGRect(x: 0.65, y: CGFloat(center) - 1.45, width: w - 1.3, height: 2.9))
                }
            }
        }
    }

    /// The back cover is the front one seen from behind: the binding is on its right.
    private static func mirror(_ context: CGContext, width: CGFloat) {
        context.translateBy(x: width, y: 0)
        context.scaleBy(x: -1, y: 1)
    }

    /// The title in gold foil, on a cover with no art.
    private static func drawTitle(_ context: CGContext, _ title: String, width w: CGFloat, height h: CGFloat) {
        let labelWidth = CGFloat(max(Int(w - 32), 1))
        let label = FaceText.paragraph(title, font: FaceText.serif(6.3), color: 0xFFE9_CC83, width: labelWidth, maxLines: 4)
        guard !label.lines.isEmpty else { return }
        // The gradient is placed from the label's own origin, as on Android.
        let origin = CGPoint(x: 19, y: h * 0.30)
        context.saveGState()
        context.addPath(label.glyphPath(at: origin))
        context.clip()
        FacePaint.gradient(context, colors: [0xFFB1_8C45, 0xFFFF_E8A5, 0xFFCF_AA62],
                           from: CGPoint(x: origin.x, y: origin.y + h * 0.29), to: CGPoint(x: origin.x, y: origin.y + h * 0.38))
        context.restoreGState()
    }

    /// Two wire loops side by side, each with a shadow, a gold body and a highlight along its top.
    private static func drawTwinWire(_ context: CGContext, _ bounds: CGRect) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        for offset in [-0.60, 0.60] {
            let loop = bounds.offsetBy(dx: 0, dy: offset)
            context.setStrokeColor(PackageColors.cgColor(0x8800_0000))
            context.setLineWidth(0.9)
            context.strokeEllipse(in: loop.offsetBy(dx: 0.25, dy: 0.35))

            context.saveGState()
            context.setLineWidth(0.62)
            context.addEllipse(in: loop)
            context.replacePathWithStrokedPath()
            context.clip()
            FacePaint.gradient(context, colors: [0xFF8A_6429, 0xFFE3_BD64, 0xFFFF_EFB6, 0xFFAF_853C], stops: [0, 0.28, 0.48, 1],
                               from: CGPoint(x: loop.minX, y: loop.minY), to: CGPoint(x: loop.maxX, y: loop.maxY))
            context.restoreGState()

            // From 195 degrees through 115 more, clockwise on screen: the top of the loop.
            let arc = CGMutablePath()
            let onLoop = CGAffineTransform(translationX: loop.midX, y: loop.midY).scaledBy(x: loop.width / 2, y: loop.height / 2)
            arc.addArc(center: .zero, radius: 1, startAngle: 195 * .pi / 180, endAngle: 310 * .pi / 180, clockwise: false,
                       transform: onLoop)
            context.setStrokeColor(PackageColors.cgColor(0xFFFF_E9A6))
            context.setLineWidth(0.16)
            context.addPath(arc)
            context.strokePath()
        }
    }

    /// An 8 by 8 tile with three faint specks. Its rows are stored bottom first, because a tiled
    /// image comes out upside down in a context whose y grows downward.
    private static let grain: CGImage? = {
        var bytes = [UInt8](repeating: 0, count: 8 * 8 * 4)
        func set(_ x: Int, _ y: Int, _ premultiplied: [UInt8]) {
            let offset = ((7 - y) * 8 + x) * 4
            for channel in 0..<4 { bytes[offset + channel] = premultiplied[channel] }
        }
        set(1, 1, [0x12, 0x12, 0x12, 0x12])
        set(5, 3, [0x0A, 0x0A, 0x0A, 0x0A])
        set(3, 6, [0, 0, 0, 0x10])
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: 8, height: 8, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 32, space: FacePaint.colorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }()
}
