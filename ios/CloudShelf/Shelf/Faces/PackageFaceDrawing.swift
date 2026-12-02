import CoreGraphics
import CoreText
import Foundation

// Android's face drawings (ProjectedPackageArtwork.kt from `drawFace` down), in CoreGraphics.
// Android draws into any four corners. Every caller here passes an upright rectangle: the shelf
// shows flat faces, and the turning solid records flat pictures and projects them itself.

/// Colours are ARGB integers, as in the Android code.
nonisolated enum PackageColors {
    /// Android's `shade`: each colour channel times `factor`, cut to 0 to 255. The result is opaque.
    static func shade(_ color: UInt32, _ factor: Double) -> UInt32 {
        // Single precision, so a product on a whole number lands where Android's does.
        func channel(_ shift: UInt32) -> UInt32 {
            UInt32(min(max(Float(color >> shift & 0xff) * Float(factor), 0), 255)) << shift
        }
        return 0xFF00_0000 | channel(16) | channel(8) | channel(0)
    }

    /// Android's `configuredPackageColor`: a notebook's own cover colour, else the cover art's
    /// colour, else the colour of the kind's material.
    static func configured(_ spec: PhysicalPackageSpec, artworkColor: UInt32?) -> UInt32 {
        parse(spec.coverColor) ?? generatedSpineMaterialColor(spec.kind, artworkColor: artworkColor)
    }

    static func cgColor(_ argb: UInt32) -> CGColor {
        CGColor(srgbRed: Double(argb >> 16 & 0xff) / 255, green: Double(argb >> 8 & 0xff) / 255, blue: Double(argb & 0xff) / 255,
                alpha: Double(argb >> 24 & 0xff) / 255)
    }

    static func argb(_ alpha: UInt32, _ red: UInt32, _ green: UInt32, _ blue: UInt32) -> UInt32 {
        alpha << 24 | red << 16 | green << 8 | blue
    }

    /// Android's `packageConstructionColor`: the kind's own material, whatever the art.
    static func construction(_ kind: PhysicalPackageKind) -> UInt32 {
        generatedSpineMaterialColor(kind, artworkColor: nil)
    }

    /// Android's `packageFallbackSpineColor`.
    static func fallbackSpine(_ kind: PhysicalPackageKind, coverMaterial: UInt32?) -> UInt32 {
        generatedSpineMaterialColor(kind, artworkColor: coverMaterial)
    }

    /// The common material used when no dedicated spine scan exists.
    static func generatedSpineMaterialColor(_ kind: PhysicalPackageKind, artworkColor: UInt32?) -> UInt32 {
        if let artworkColor { return artworkColor }
        switch kind {
        case .ps2KeepCase: return 0xFF10_2B56
        case .ps1JewelCase: return 0xFF66_7174
        case .cdJewelCase: return 0xFFBA_C5CA
        case .movieKeepCase: return 0xFF24_4E68
        case .gameKeepCase: return 0xFF30_3738
        case .ndsKeepCase, .ndsPokewalkerCarton: return 0xFF20_2627
        case .gbaCarton: return 0xFF31_5C50
        case .gbCarton: return 0xFF34_3839
        case .gbcCarton: return 0xFF4B_4058
        case .snesCarton: return 0xFF5A_4635
        case .sfcCarton: return 0xFF67_5D50
        case .blurayBoxSet: return 0xFF3D_1027
        case .boundBook, .comicBook, .notebookBound, .notebookSpiral: return 0xFF6D_3528
        case .collectionSleeve, .generic: return 0xFF41_4747
        }
    }

    /// True when dark type reads better on the colour: relative luminance above 0.48.
    static func spineMaterialIsLight(_ color: UInt32) -> Bool {
        relativeLuminance(color) > 0.48
    }

    static func relativeLuminance(_ color: UInt32) -> Double {
        func channel(_ shift: UInt32) -> Double {
            let normalized = Double(color >> shift & 0xff) / 255
            return normalized <= 0.04045 ? normalized / 12.92 : pow((normalized + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }

    /// Android's `Color.parseColor`: `#RRGGBB`, `#AARRGGBB` or one of its colour names. Nil for anything else.
    static func parse(_ text: String?) -> UInt32? {
        guard let text, !text.isEmpty else { return nil }
        if text.hasPrefix("#") {
            let digits = text.dropFirst()
            guard let value = UInt32(digits, radix: 16), !digits.hasPrefix("+"), !digits.hasPrefix("-") else { return nil }
            if digits.count == 6 { return 0xFF00_0000 | value }
            return digits.count == 8 ? value : nil
        }
        return named[text.lowercased()]
    }

    private static let named: [String: UInt32] = [
        "black": 0xFF00_0000, "darkgray": 0xFF44_4444, "gray": 0xFF88_8888, "lightgray": 0xFFCC_CCCC, "white": 0xFFFF_FFFF,
        "red": 0xFFFF_0000, "green": 0xFF00_FF00, "blue": 0xFF00_00FF, "yellow": 0xFFFF_FF00, "cyan": 0xFF00_FFFF,
        "magenta": 0xFFFF_00FF, "aqua": 0xFF00_FFFF, "fuchsia": 0xFFFF_00FF, "darkgrey": 0xFF44_4444, "grey": 0xFF88_8888,
        "lightgrey": 0xFFCC_CCCC, "lime": 0xFF00_FF00, "maroon": 0xFF80_0000, "navy": 0xFF00_0080, "olive": 0xFF80_8000,
        "purple": 0xFF80_0080, "silver": 0xFFC0_C0C0, "teal": 0xFF00_8080,
    ]
}

nonisolated enum PackageFaceDrawing {
    /// Draws one face of the package into `rect`. The context's origin is the top left and y
    /// grows downward, as in UIKit and on an Android canvas. Line widths are in context units.
    static func drawFace(_ context: CGContext, role: PackageFaceRole, rect: CGRect, content: PackageFaceContent) {
        guard rect.width > 0, rect.height > 0 else { return }
        let spec = content.spec
        context.saveGState()
        defer { context.restoreGState() }

        if spec.kind == .notebookSpiral {
            // The notebook draws itself in millimetres.
            let width = role == .spine || role == .foreEdge ? spec.record.depthMm : spec.record.widthMm
            let height = role == .top || role == .bottom ? spec.record.depthMm : spec.record.heightMm
            context.clip(to: rect)
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: rect.width / width, y: rect.height / height)
            SpiralNotebook.drawPanel(context, spec: spec, role: role, cover: role == .back ? content.back : content.cover,
                                     title: content.title)
            return
        }

        switch role {
        case .front:
            drawFrontFace(context, rect, spec, cover: content.cover, title: content.title)
        case .back:
            drawBackFace(context, rect, spec, back: content.back, materialColor: content.materialColor)
        case .spine:
            drawMaterialPlane(context, rect, spec)
            let panel = spec.record.spine
            let inset = FacePaint.inset(rect, panel: panel)
            // The whole spine always shows: a spine whose shape does not match the book is fitted, and its
            // outermost row or column repeats into the space left, instead of its ends being cut off.
            // Repeating only the edge never copies a title near the end. tools/spine-art.py fixes the file.
            if let spine = content.spine {
                PackageTexture.draw(context, spine, in: inset, targetRatio: spec.depthRatio * panel.width / panel.height,
                                    fit: true, extendEdges: true)
            } else {
                drawGeneratedSpineFace(context, inset, spec, GeneratedSpineArtwork(
                    kind: spec.kind, materialColor: PackageColors.configured(spec, artworkColor: content.materialColor),
                    title: content.title, brand: content.spineBrand, secondaryText: content.spineSecondaryText,
                    mediaKind: content.mediaKind))
            }
        case .foreEdge, .top, .bottom:
            drawMaterialPlane(context, rect, spec)
            drawSideDetails(context, rect, spec, role)
        }

        let hasSuppliedArtwork = switch role {
        case .front: content.cover != nil
        case .spine: content.spine != nil
        case .back: content.back != nil
        default: false
        }
        if !hasSuppliedArtwork { drawSurfaceFinish(context, rect, spec, role) }
    }

    /// One face on its own, `width` by `height` pixels. Nil when the size is empty.
    static func image(role: PackageFaceRole, content: PackageFaceContent, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: FacePaint.colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        drawFace(context, role: role, rect: CGRect(x: 0, y: 0, width: width, height: height), content: content)
        return context.makeImage()
    }

    // MARK: Covers

    private static func drawFrontFace(_ context: CGContext, _ rect: CGRect, _ spec: PhysicalPackageSpec, cover: CGImage?,
                                      title: String) {
        drawMaterialPlane(context, rect, spec)
        let panel = spec.record.front
        let artwork = FacePaint.inset(rect, panel: panel)
        if let cover {
            PackageTexture.draw(context, cover, in: artwork, targetRatio: spec.faceRatio * panel.width / panel.height, fit: false)
        } else {
            drawGeneratedFrontLabel(context, artwork, spec, title: title)
            drawFrontDetails(context, rect, spec)
        }
    }

    private static func drawBackFace(_ context: CGContext, _ rect: CGRect, _ spec: PhysicalPackageSpec, back: CGImage?,
                                     materialColor: UInt32?) {
        drawMaterialPlane(context, rect, spec)
        if let back {
            let panel = spec.record.back
            PackageTexture.draw(context, back, in: FacePaint.inset(rect, panel: panel),
                                targetRatio: spec.faceRatio * panel.width / panel.height, fit: false)
        } else if isBook(spec) {
            // A printed cover wraps the whole board, so a book's back is the cover's colour edge to edge.
            drawFallbackSpinePanel(context, rect, PackageColors.configured(spec, artworkColor: materialColor))
        } else {
            let panel = FacePaint.inset(rect, left: 0.07, right: 0.07, top: 0.06, bottom: 0.06)
            drawFallbackSpinePanel(context, panel, PackageColors.configured(spec, artworkColor: materialColor))
            let color = PackageColors.argb(58, 255, 255, 255)
            FacePaint.stroke(context, panel, color: color, width: 1.2)
            for amount in [0.18, 0.24, 0.30] { FacePaint.across(context, rect, amount, color: color, width: 1.2) }
        }
        if back == nil { drawFrontDetails(context, rect, spec, backFace: true) }
    }

    /// The kinds Android's `bookShape` gives a book's build: bound books, bound notebooks and comics.
    private static func isBook(_ spec: PhysicalPackageSpec) -> Bool {
        [.boundBook, .notebookBound, .comicBook].contains(spec.kind)
    }

    /// The package's own material, under everything else. Art that does not cover the face shows it.
    private static func drawMaterialPlane(_ context: CGContext, _ rect: CGRect, _ spec: PhysicalPackageSpec) {
        let base = PackageColors.configured(spec, artworkColor: nil)
        let factors: [Double] =
            spec.kind.isJewelCase ? [0.55, 1.04, 0.62]
            : spec.kind.isCarton ? [0.48, 0.92, 0.55]
            : spec.kind.isPrint ? [0.42, 0.82, 0.38]
            : [0.35, 0.82, 0.30]
        FacePaint.gradient(context, in: rect, colors: factors.map { PackageColors.shade(base, $0) },
                           from: CGPoint(x: rect.minX, y: rect.minY), to: CGPoint(x: rect.maxX, y: rect.maxY))
        FacePaint.stroke(context, rect, color: PackageColors.argb(105, 225, 235, 235), width: spec.kind.isCarton ? 1.5 : 1.2)
    }

    private static func drawFallbackSpinePanel(_ context: CGContext, _ rect: CGRect, _ color: UInt32) {
        FacePaint.gradient(context, in: rect,
                           colors: [PackageColors.shade(color, 0.48), PackageColors.shade(color, 0.92), PackageColors.shade(color, 0.56)],
                           from: CGPoint(x: rect.minX, y: rect.minY), to: CGPoint(x: rect.maxX, y: rect.maxY))
        FacePaint.stroke(context, rect, color: PackageColors.argb(75, 255, 255, 255), width: 1)
    }

    // MARK: Generated faces

    /// The generated spine is drawn in package space, 8 pixels per mm, then fitted to the panel.
    private static func drawGeneratedSpineFace(_ context: CGContext, _ rect: CGRect, _ spec: PhysicalPackageSpec,
                                               _ artwork: GeneratedSpineArtwork) {
        let source = CGRect(x: 0, y: 0, width: spec.record.depthMm * 8, height: spec.record.heightMm * 8)
        guard rect.width > 0, rect.height > 0 else { return }
        context.saveGState()
        context.clip(to: rect)
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / source.width, y: rect.height / source.height)
        artwork.draw(context, in: source)
        context.restoreGState()
    }

    private static func drawGeneratedFrontLabel(_ context: CGContext, _ rect: CGRect, _ spec: PhysicalPackageSpec, title: String) {
        let width: CGFloat = spec.record.widthMm * 8 * spec.record.front.width
        let height: CGFloat = spec.record.heightMm * 8 * spec.record.front.height
        guard rect.width > 0, rect.height > 0 else { return }
        context.saveGState()
        context.clip(to: rect)
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / width, y: rect.height / height)
        // A bound notebook has a cover colour of its own: show that, with the title in foil.
        let ownCover = spec.kind == .notebookBound ? PackageColors.parse(spec.coverColor) : nil
        FacePaint.fill(context, CGRect(x: 0, y: 0, width: width, height: height), ownCover ?? PackageArtPlacement.generatedLabelBackground)
        let label = FaceText.paragraph(title, font: FaceText.boldSans(108),
                                       color: ownCover != nil ? 0xFFE9_CC83 : PackageArtPlacement.generatedLabelForeground,
                                       width: CGFloat(max(Int(width * 0.88), 1)), maxLines: 4)
        label.draw(context, at: CGPoint(x: width * 0.06, y: max((height - label.height) / 2, 0)))
        context.restoreGState()
    }

    /// What marks a cover with no art as its kind of package: a jewel case's hinge and clips, a
    /// keep case's groove, a carton's folds, a book's groove.
    private static func drawFrontDetails(_ context: CGContext, _ rect: CGRect, _ spec: PhysicalPackageSpec, backFace: Bool = false) {
        let kind = spec.kind
        let outline: UInt32 = switch kind {
        case .ps2KeepCase: PackageColors.argb(255, 15, 42, 84)
        case .ps1JewelCase: PackageColors.argb(205, 66, 76, 78)
        case .cdJewelCase: PackageColors.argb(170, 158, 177, 184)
        case .movieKeepCase: PackageColors.argb(255, 25, 47, 61)
        case .boundBook, .comicBook, .notebookBound, .notebookSpiral: PackageColors.configured(spec, artworkColor: nil)
        default: PackageColors.argb(205, 35, 41, 42)
        }
        FacePaint.stroke(context, rect, color: outline, width: kind.isJewelCase ? 4.2 : kind.isKeepCase ? 3.4 : 2.2)

        if kind.isJewelCase {
            let compactDisc = kind == .cdJewelCase
            let hinge = spec.frontArtworkInset
            FacePaint.down(context, rect, hinge,
                           color: compactDisc ? PackageColors.argb(155, 104, 121, 128) : PackageColors.argb(190, 20, 27, 29),
                           width: compactDisc ? 2.0 : 2.4)
            for amount in compactDisc ? [0.16, 0.84] : [0.14, 0.50, 0.86] {
                let y = rect.minY + rect.height * amount
                FacePaint.line(context, from: CGPoint(x: rect.minX, y: y), to: CGPoint(x: rect.minX + rect.width * hinge, y: y),
                               color: PackageColors.argb(compactDisc ? 188 : 150, 235, 245, 245), width: 1.1)
            }
            if compactDisc {
                FacePaint.down(context, rect, 0.965, color: PackageColors.argb(105, 38, 52, 58), width: 1.15)
            }
            FacePaint.stroke(context, FacePaint.inset(rect, left: 0.014, right: 0.014, top: 0.014, bottom: 0.014),
                             color: PackageColors.argb(110, 255, 255, 255), width: 0.9)
        } else if kind.isKeepCase {
            FacePaint.down(context, rect, backFace ? 0.965 : 0.035, color: PackageColors.argb(135, 0, 0, 0), width: 1.5)
            FacePaint.stroke(context, FacePaint.inset(rect, left: 0.014, right: 0.014, top: 0.012, bottom: 0.012),
                             color: PackageColors.argb(72, 255, 255, 255), width: 0.85)
            drawEdgeHighlight(context, rect, PackageColors.argb(86, 255, 255, 255))
        } else if kind.isCarton {
            for amount in [0.035, 0.965] {
                FacePaint.across(context, rect, amount, color: PackageColors.argb(88, 15, 10, 7), width: 1)
            }
        } else if kind.isPrint {
            FacePaint.down(context, rect, backFace ? 0.965 : 0.035, color: PackageColors.argb(105, 18, 12, 8), width: 2.6)
            FacePaint.across(context, rect, 0, color: PackageColors.argb(98, 255, 244, 217), width: 1.15)
            FacePaint.across(context, rect, 1, color: PackageColors.argb(120, 30, 18, 10), width: 1.15)
        }
    }

    /// The marks on the faces that never carry art. Android keeps a spine case here too, although
    /// its spine is always the supplied or the generated one.
    private static func drawSideDetails(_ context: CGContext, _ rect: CGRect, _ spec: PhysicalPackageSpec, _ role: PackageFaceRole) {
        let kind = spec.kind
        let light = PackageColors.argb(90, 255, 255, 255)
        if kind.isPrint {
            guard role == .spine else { return }
            // Raised bands and a soft center highlight give a bound spine its curved profile.
            for amount in [0.12, 0.88] {
                FacePaint.across(context, rect, amount, color: PackageColors.argb(115, 28, 15, 8), width: 1.6)
            }
            for (index, amount) in [0.28, 0.50, 0.72].enumerated() {
                FacePaint.down(context, rect, amount, color: PackageColors.argb(index == 1 ? 88 : 42, 255, 236, 202),
                               width: index == 1 ? 1.25 : 0.65)
            }
        } else if kind.isCarton {
            for amount in [0.08, 0.92] { FacePaint.across(context, rect, amount, color: light, width: 1) }
            if role == .top || role == .bottom {
                FacePaint.down(context, rect, 0.5, color: PackageColors.argb(105, 18, 12, 8), width: 1)
            }
        } else if kind.isJewelCase {
            let compactDisc = kind == .cdJewelCase
            for amount in compactDisc ? [0.16, 0.84] : [0.18, 0.78] {
                FacePaint.across(context, rect, amount, color: PackageColors.argb(compactDisc ? 105 : 150, 12, 17, 18), width: 1.5)
            }
            FacePaint.down(context, rect, 0.5, color: PackageColors.argb(125, 245, 252, 252), width: 0.8)
        } else if kind.isKeepCase {
            switch role {
            case .spine:
                for amount in [0.07, 0.93] { FacePaint.across(context, rect, amount, color: PackageColors.argb(105, 0, 0, 0), width: 1.3) }
            case .foreEdge:
                for amount in [0.27, 0.73] {
                    let y = rect.minY + rect.height * amount
                    FacePaint.across(context, rect, amount, color: PackageColors.argb(145, 0, 0, 0), width: 2.2)
                    FacePaint.line(context, from: CGPoint(x: rect.minX, y: y - 0.7), to: CGPoint(x: rect.maxX, y: y - 0.7),
                                   color: PackageColors.argb(105, 255, 255, 255), width: 0.65)
                }
            case .top, .bottom:
                FacePaint.down(context, rect, 0.5, color: PackageColors.argb(120, 0, 0, 0), width: 1)
            default:
                break
            }
        }
    }

    private static func drawEdgeHighlight(_ context: CGContext, _ rect: CGRect, _ color: UInt32) {
        FacePaint.across(context, rect, 0.012, color: color, width: 1.1)
    }

    /// The light a face without art catches: a sheen on plastic, a warm wash on card, a gutter
    /// shade on print, cloth or leather bands on a notebook. Then a light top and a dark bottom edge.
    private static func drawSurfaceFinish(_ context: CGContext, _ rect: CGRect, _ spec: PhysicalPackageSpec, _ role: PackageFaceRole) {
        let kind = spec.kind
        let cover = role == .front || role == .back
        let topLeft = CGPoint(x: rect.minX, y: rect.minY), bottomRight = CGPoint(x: rect.maxX, y: rect.maxY)
        context.saveGState()
        context.clip(to: rect)
        if (kind == .notebookBound || kind == .notebookSpiral) && cover {
            let alpha: UInt32 = switch spec.coverStyle {
            case "linen": 34
            case "leather": 24
            case "marbled": 42
            default: 12
            }
            FacePaint.gradient(context, colors: [PackageColors.argb(alpha, 255, 255, 255), 0, PackageColors.argb(alpha, 0, 0, 0)],
                               from: topLeft, to: bottomRight)
            let bands = spec.coverStyle == "plain" ? 2 : 9
            for index in 0..<bands {
                let y = rect.minY + rect.height * CGFloat(index + 1) / CGFloat(bands + 1)
                let slope = spec.coverStyle == "marbled" && index % 2 == 0 ? rect.height * 0.035 : 0
                FacePaint.line(context, from: CGPoint(x: rect.minX, y: y), to: CGPoint(x: rect.maxX, y: y + slope),
                               color: PackageColors.argb(alpha, 255, 255, 255), width: spec.coverStyle == "leather" ? 1.4 : 0.65)
            }
        } else if (kind.isKeepCase || kind.isJewelCase) && cover {
            // A clear sleeve catches a broad light source instead of looking like a flat JPEG.
            FacePaint.gradient(context,
                               colors: [0, PackageColors.argb(12, 255, 255, 255), PackageColors.argb(43, 255, 255, 255),
                                        PackageColors.argb(8, 255, 255, 255), 0],
                               stops: [0, 0.28, 0.42, 0.54, 1],
                               from: CGPoint(x: rect.minX, y: rect.maxY), to: CGPoint(x: rect.maxX, y: rect.minY))
        } else if kind.isCarton && cover {
            FacePaint.gradient(context, colors: [PackageColors.argb(20, 255, 248, 226), 0, PackageColors.argb(24, 20, 12, 7)],
                               from: topLeft, to: bottomRight)
        } else if kind.isPrint && cover {
            FacePaint.gradient(context,
                               colors: [PackageColors.argb(35, 0, 0, 0), 0, PackageColors.argb(14, 255, 248, 230), PackageColors.argb(22, 0, 0, 0)],
                               stops: [0, 0.07, 0.72, 1],
                               from: topLeft, to: CGPoint(x: rect.maxX, y: rect.minY))
        } else if !cover {
            FacePaint.gradient(context,
                               colors: [PackageColors.argb(46, 0, 0, 0), 0, PackageColors.argb(28, 255, 255, 255), PackageColors.argb(64, 0, 0, 0)],
                               from: topLeft, to: bottomRight)
        }
        context.restoreGState()

        let width: CGFloat = cover ? 1.15 : 0.8
        FacePaint.across(context, rect, 0, color: PackageColors.argb(92, 255, 255, 255), width: width)
        FacePaint.across(context, rect, 1, color: PackageColors.argb(118, 0, 0, 0), width: width)
    }
}
