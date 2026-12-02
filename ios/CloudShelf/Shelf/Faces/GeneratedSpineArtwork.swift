import CoreGraphics
import CoreText
import Foundation

/// The single generated-spine design used by both shelf objects and the turning package.
/// Android's GeneratedSpineArtwork.kt.
nonisolated struct GeneratedSpineArtwork: Hashable, Sendable {
    var kind: PhysicalPackageKind
    var materialColor: UInt32
    var title = ""
    var brand: GameSpineBrand?
    var secondaryText: String?
    var mediaKind = ShelfKind.unknown

    /// Draws a generated spine in a tall, upright rectangle. It never reads the cover's pixels.
    func draw(_ context: CGContext, in bounds: CGRect) {
        let width = bounds.width, height = bounds.height
        let material = materialColor
        FacePaint.gradient(context, in: bounds,
                           colors: [PackageColors.shade(material, 0.42), PackageColors.shade(material, 0.88), material,
                                    PackageColors.shade(material, 0.50)],
                           stops: [0, 0.22, 0.68, 1],
                           from: CGPoint(x: bounds.minX, y: bounds.minY), to: CGPoint(x: bounds.maxX, y: bounds.minY))

        FacePaint.down(context, bounds, 0.055, color: PackageColors.argb(105, 255, 255, 255), width: width * 0.018)
        FacePaint.down(context, bounds, 1 - 0.055, color: PackageColors.argb(150, 0, 0, 0), width: width * 0.018)

        if kind.isPrint {
            drawBookDetails(context, bounds)
        } else if kind.isJewelCase {
            drawJewelCaseDetails(context, bounds, compactDisc: kind == .cdJewelCase)
        } else if kind.isKeepCase {
            drawKeepCaseDetails(context, bounds)
        } else if kind.isCarton {
            drawCartonDetails(context, bounds)
        }

        var titleBounds = bounds
        if let brand {
            drawBrand(context, bounds, brand)
            titleBounds = CGRect(x: bounds.minX, y: bounds.minY + height * 0.17, width: width, height: height * (1 - 0.17 - 0.07))
        }
        drawTitle(context, titleBounds)
    }

    /// The platform band over the top of a game's spine, its mark turned to read down the spine,
    /// and a strip over the bottom.
    private func drawBrand(_ context: CGContext, _ bounds: CGRect, _ brand: GameSpineBrand) {
        let height = bounds.height
        let panel = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: height * 0.145)
        let band: UInt32 = switch brand.system {
        case .playStation2: 0xFF00_0000
        case .nintendoDS: brand.region == "JP" ? 0xFFF4_F4F1 : 0xFFF7_F7F5
        case .superFamicom: 0xFF0D_3F31
        default: 0xFFF5_F3EC
        }
        FacePaint.fill(context, panel, band)

        context.saveGState()
        context.translateBy(x: panel.midX, y: panel.midY)
        context.rotate(by: .pi / 2)
        context.translateBy(x: -panel.midX, y: -panel.midY)
        let target = CGRect(x: panel.midX - panel.height * 0.44, y: panel.midY - panel.width * 0.36,
                            width: panel.height * 0.88, height: panel.width * 0.72)
        if let logo = GameSpineLogos.image(brand.system), logo.width > 0, logo.height > 0 {
            let scale = min(target.width / CGFloat(logo.width), target.height / CGFloat(logo.height))
            let size = CGSize(width: CGFloat(logo.width) * scale, height: CGFloat(logo.height) * scale)
            context.interpolationQuality = .high
            PackageTexture.drawImage(context, logo, in: CGRect(x: target.midX - size.width / 2, y: target.midY - size.height / 2,
                                                               width: size.width, height: size.height))
        } else {
            // Super Famicom has no bundled mark: four dots and its name.
            let diameter = min(target.height, target.width * 0.22)
            let dots: [UInt32] = [0xFF17_62AA, 0xFFCF_2534, 0xFFF3_BD24, 0xFF22_934D]
            for (index, color) in dots.enumerated() {
                let x = target.minX + CGFloat(index % 2) * diameter * 0.48
                let y = target.midY - diameter / 2 + CGFloat(index / 2) * diameter * 0.48
                context.setFillColor(PackageColors.cgColor(color))
                context.fillEllipse(in: CGRect(x: x, y: y, width: diameter * 0.42, height: diameter * 0.42))
            }
            let font = FaceText.boldItalicSans(diameter * 0.32)
            FaceText.draw(context, FaceText.line("SUPER FAMICOM", font: font, color: 0xFFFF_FFFF),
                          x: target.minX + diameter * 1.05, baseline: FaceText.centeredBaseline(font, centerY: target.midY))
        }
        context.restoreGState()

        FacePaint.fill(context, CGRect(x: bounds.minX, y: bounds.maxY - height * 0.055, width: bounds.width, height: height * 0.055),
                       brand.system == .superFamicom ? 0xFF0D_3F31 : 0xFFF5_F3EC)
    }

    private func drawBookDetails(_ context: CGContext, _ bounds: CGRect) {
        let width = bounds.width, height = bounds.height
        for position in [0.10, 0.90] {
            let y = bounds.minY + height * position
            FacePaint.line(context, from: CGPoint(x: bounds.minX, y: y), to: CGPoint(x: bounds.maxX, y: y),
                           color: PackageColors.argb(125, 35, 18, 9), width: height * 0.007)
            FacePaint.line(context, from: CGPoint(x: bounds.minX + width * 0.08, y: y - height * 0.006),
                           to: CGPoint(x: bounds.maxX - width * 0.08, y: y - height * 0.006),
                           color: PackageColors.argb(95, 255, 230, 184), width: height * 0.002)
        }
        FacePaint.down(context, bounds, 0.52, color: PackageColors.argb(52, 255, 238, 202), width: width * 0.012)
    }

    private func drawJewelCaseDetails(_ context: CGContext, _ bounds: CGRect, compactDisc: Bool) {
        let width = bounds.width, height = bounds.height
        FacePaint.fill(context, CGRect(x: bounds.minX, y: bounds.minY, width: width, height: height * 0.15),
                       compactDisc ? PackageColors.argb(82, 245, 252, 255) : PackageColors.argb(210, 13, 18, 19))
        FacePaint.down(context, bounds, 0.18, color: PackageColors.argb(compactDisc ? 205 : 150, 238, 248, 248), width: width * 0.025)
        for position in [0.22, 0.78] {
            let y = bounds.minY + height * position
            FacePaint.line(context, from: CGPoint(x: bounds.minX, y: y), to: CGPoint(x: bounds.minX + width * 0.30, y: y),
                           color: PackageColors.argb(compactDisc ? 115 : 165, 12, 17, 18), width: width * 0.025)
        }
        if compactDisc {
            FacePaint.down(context, bounds, 1 - 0.16, color: PackageColors.argb(120, 255, 255, 255), width: width * 0.05)
        }
    }

    private func drawKeepCaseDetails(_ context: CGContext, _ bounds: CGRect) {
        let width = bounds.width, height = bounds.height
        for position in [0.065, 0.935] {
            let y = bounds.minY + height * position
            FacePaint.line(context, from: CGPoint(x: bounds.minX, y: y), to: CGPoint(x: bounds.maxX, y: y),
                           color: PackageColors.argb(145, 0, 0, 0), width: height * 0.006)
            FacePaint.line(context, from: CGPoint(x: bounds.minX + width * 0.08, y: y - height * 0.005),
                           to: CGPoint(x: bounds.maxX - width * 0.08, y: y - height * 0.005),
                           color: PackageColors.argb(82, 255, 255, 255), width: height * 0.0015)
        }
    }

    private func drawCartonDetails(_ context: CGContext, _ bounds: CGRect) {
        let width = bounds.width, height = bounds.height
        for position in [0.055, 0.945] {
            let y = bounds.minY + height * position
            FacePaint.line(context, from: CGPoint(x: bounds.minX + width * 0.05, y: y), to: CGPoint(x: bounds.maxX - width * 0.05, y: y),
                           color: PackageColors.argb(110, 22, 12, 7), width: height * 0.0035)
        }
        FacePaint.line(context, from: CGPoint(x: bounds.midX, y: bounds.minY + height * 0.06),
                       to: CGPoint(x: bounds.midX, y: bounds.maxY - height * 0.06),
                       color: PackageColors.argb(45, 255, 245, 220), width: width * 0.012)
    }

    /// The title, then " · " and the second text, on one line turned 90 degrees clockwise.
    private func drawTitle(_ context: CGContext, _ bounds: CGRect) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { return }
        let secondary = secondaryText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let displayTitle = secondary.isEmpty ? title : "\(title) · \(secondary)"
        // Canonical package coordinates are 8 pixels per mm. Thickness never enlarges type.
        let branded = brand != nil
        let textSize = min(branded ? 48 : 64, bounds.width * (branded ? 0.48 : 0.78))
        guard textSize > 0 else { return }
        let font = FaceText.boldSans(textSize)
        let available = bounds.height * (branded ? 0.72 : 0.80)
        let light = PackageColors.spineMaterialIsLight(materialColor)
        let outline = FaceText.ellipsized(displayTitle, font: font,
                                          color: light ? PackageColors.argb(210, 255, 255, 255) : PackageColors.argb(220, 0, 0, 0),
                                          strokeWidth: max(2, textSize * 0.09), width: available)
        let fill = FaceText.ellipsized(displayTitle, font: font, color: light ? 0xFF17_1A1B : 0xFFFF_FFFF, width: available)
        let textWidth = FaceText.width(fill)
        let baseline = FaceText.centeredBaseline(font, centerY: bounds.midY)
        context.saveGState()
        context.translateBy(x: bounds.midX, y: bounds.midY)
        context.rotate(by: .pi / 2)
        context.translateBy(x: -bounds.midX, y: -bounds.midY)
        // Android's stroke joins: mitred, with a limit of 4.
        context.setLineJoin(.miter)
        context.setMiterLimit(4)
        FaceText.draw(context, outline, x: bounds.midX - textWidth / 2, baseline: baseline)
        FaceText.draw(context, fill, x: bounds.midX - textWidth / 2, baseline: baseline)
        context.restoreGState()
    }
}
