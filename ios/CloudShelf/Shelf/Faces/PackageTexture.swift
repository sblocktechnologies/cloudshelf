import CoreGraphics
import CoreText
import Foundation
import UIKit

// The CoreGraphics pieces the face drawings share: fills, lines and gradients in ARGB colours,
// upright images, art placement and text. Every context has its origin at the top left with y
// down, so images and text are flipped locally. All of it is safe off the main thread.

nonisolated enum FacePaint {
    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    static func fill(_ context: CGContext, _ rect: CGRect, _ color: UInt32) {
        context.setFillColor(PackageColors.cgColor(color))
        context.fill(rect)
    }

    static func line(_ context: CGContext, from: CGPoint, to: CGPoint, color: UInt32, width: CGFloat) {
        context.setStrokeColor(PackageColors.cgColor(color))
        context.setLineWidth(width)
        context.move(to: from)
        context.addLine(to: to)
        context.strokePath()
    }

    static func stroke(_ context: CGContext, _ rect: CGRect, color: UInt32, width: CGFloat) {
        context.setStrokeColor(PackageColors.cgColor(color))
        context.setLineWidth(width)
        context.stroke(rect)
    }

    /// A linear gradient over the current clip. Without `stops` the colours are spread evenly.
    /// The end colours continue past both ends, as Android's clamp mode does.
    static func gradient(_ context: CGContext, colors: [UInt32], stops: [CGFloat]? = nil, from: CGPoint, to: CGPoint) {
        let cgColors = colors.map(PackageColors.cgColor) as CFArray
        guard let gradient = CGGradient(colorsSpace: colorSpace, colors: cgColors, locations: stops) else { return }
        context.drawLinearGradient(gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    /// The same gradient, filling `rect` only.
    static func gradient(_ context: CGContext, in rect: CGRect, colors: [UInt32], stops: [CGFloat]? = nil,
                         from: CGPoint, to: CGPoint) {
        context.saveGState()
        context.clip(to: rect)
        gradient(context, colors: colors, stops: stops, from: from, to: to)
        context.restoreGState()
    }

    /// A rounded rectangle whose radius never exceeds half a side, which CoreGraphics requires.
    static func roundedRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
        let r = max(0, min(radius, rect.width / 2, rect.height / 2))
        return CGPath(roundedRect: rect.standardized, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    /// The part of `rect` left after taking fractions of its size off each side. Android's `insetQuad`.
    static func inset(_ rect: CGRect, left: CGFloat, right: CGFloat, top: CGFloat, bottom: CGFloat) -> CGRect {
        CGRect(x: rect.minX + rect.width * left, y: rect.minY + rect.height * top,
               width: rect.width * (1 - left - right), height: rect.height * (1 - top - bottom))
    }

    static func inset(_ rect: CGRect, panel: PackagePanel) -> CGRect {
        inset(rect, left: panel.left, right: 1 - panel.right, top: panel.top, bottom: 1 - panel.bottom)
    }

    /// A line across the face, `amount` of the way down.
    static func across(_ context: CGContext, _ rect: CGRect, _ amount: CGFloat, color: UInt32, width: CGFloat) {
        let y = rect.minY + rect.height * amount
        line(context, from: CGPoint(x: rect.minX, y: y), to: CGPoint(x: rect.maxX, y: y), color: color, width: width)
    }

    /// A line down the face, `amount` of the way along.
    static func down(_ context: CGContext, _ rect: CGRect, _ amount: CGFloat, color: UInt32, width: CGFloat) {
        let x = rect.minX + rect.width * amount
        line(context, from: CGPoint(x: x, y: rect.minY), to: CGPoint(x: x, y: rect.maxY), color: color, width: width)
    }
}

nonisolated enum PackageTexture {
    /// Draws the image upright in a context whose y grows downward.
    static func drawImage(_ context: CGContext, _ image: CGImage, in rect: CGRect) {
        context.saveGState()
        context.translateBy(x: 0, y: rect.minY + rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: rect)
        context.restoreGState()
    }

    /// Android's `drawPackageTexture`. With `fit` the whole image is placed inside `rect` with one
    /// scale, and with `extendEdges` its outermost row or column repeats into the space left.
    /// Without `fit` the image is cropped about its centre to fill `rect`, again with one scale.
    static func draw(_ context: CGContext, _ image: CGImage, in rect: CGRect, targetRatio: CGFloat, fit: Bool = true,
                     extendEdges: Bool = false) {
        guard image.width > 0, image.height > 0, rect.width > 0, rect.height > 0, targetRatio.isFinite, targetRatio > 0
        else { return }
        let imageRatio = CGFloat(image.width) / CGFloat(image.height)
        context.saveGState()
        context.clip(to: rect)
        context.interpolationQuality = .high
        if fit {
            let fitted = FacePaint.inset(rect, panel: PackageArtPlacement.fittedPanel(sourceRatio: imageRatio, targetRatio: targetRatio))
            if extendEdges { repeatEdges(context, image, fitted: fitted, into: rect) }
            drawImage(context, image, in: fitted)
        } else {
            let crop = PackageArtPlacement.croppedSource(sourceRatio: imageRatio, targetRatio: targetRatio)
            let whole = CGSize(width: rect.width / crop.width, height: rect.height / crop.height)
            drawImage(context, image, in: CGRect(x: rect.minX - whole.width * crop.left, y: rect.minY - whole.height * crop.top,
                                                 width: whole.width, height: whole.height))
        }
        context.restoreGState()
    }

    /// Stretches the image's first and last column, or row, over the gaps beside the fitted image.
    /// Each strip reaches a little under the image so no seam shows.
    private static func repeatEdges(_ context: CGContext, _ image: CGImage, fitted: CGRect, into rect: CGRect) {
        let width = image.width, height = image.height
        let overlap = min(1, fitted.width / 2, fitted.height / 2)
        context.saveGState()
        context.interpolationQuality = .none
        if fitted.minX - rect.minX > 0.001, let column = image.cropping(to: CGRect(x: 0, y: 0, width: 1, height: height)) {
            drawImage(context, column, in: CGRect(x: rect.minX, y: fitted.minY, width: fitted.minX - rect.minX + overlap, height: fitted.height))
        }
        if rect.maxX - fitted.maxX > 0.001, let column = image.cropping(to: CGRect(x: width - 1, y: 0, width: 1, height: height)) {
            drawImage(context, column, in: CGRect(x: fitted.maxX - overlap, y: fitted.minY, width: rect.maxX - fitted.maxX + overlap, height: fitted.height))
        }
        if fitted.minY - rect.minY > 0.001, let row = image.cropping(to: CGRect(x: 0, y: 0, width: width, height: 1)) {
            drawImage(context, row, in: CGRect(x: fitted.minX, y: rect.minY, width: fitted.width, height: fitted.minY - rect.minY + overlap))
        }
        if rect.maxY - fitted.maxY > 0.001, let row = image.cropping(to: CGRect(x: 0, y: height - 1, width: width, height: 1)) {
            drawImage(context, row, in: CGRect(x: fitted.minX, y: fitted.maxY - overlap, width: fitted.width, height: rect.maxY - fitted.maxY + overlap))
        }
        context.restoreGState()
    }
}

/// Core Text drawing for the generated labels.
nonisolated enum FaceText {
    /// Android's bold sans.
    static func boldSans(_ size: CGFloat) -> CTFont {
        CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
    }

    static func boldItalicSans(_ size: CGFloat) -> CTFont {
        let bold = boldSans(size)
        let traits: CTFontSymbolicTraits = [.traitBold, .traitItalic]
        return CTFontCreateCopyWithSymbolicTraits(bold, size, nil, traits, traits) ?? bold
    }

    /// Android's regular serif: New York, or Georgia where the system has no serif design.
    static func serif(_ size: CGFloat) -> CTFont {
        if let descriptor = UIFont.systemFont(ofSize: size, weight: .regular).fontDescriptor.withDesign(.serif) {
            return CTFontCreateWithFontDescriptor(descriptor as CTFontDescriptor, size, nil)
        }
        return CTFontCreateWithName("Georgia" as CFString, size, nil)
    }

    /// One line of text. With `strokeWidth` only the outline of the glyphs is drawn, that wide.
    static func line(_ text: String, font: CTFont, color: UInt32, strokeWidth: CGFloat? = nil) -> CTLine {
        CTLineCreateWithAttributedString(attributed(text, font: font, color: color, strokeWidth: strokeWidth))
    }

    /// The line cut to `width` with an ellipsis at the end, if it is longer.
    static func ellipsized(_ text: String, font: CTFont, color: UInt32, strokeWidth: CGFloat? = nil, width: CGFloat) -> CTLine {
        let whole = line(text, font: font, color: color, strokeWidth: strokeWidth)
        guard self.width(whole) > width else { return whole }
        let token = line("\u{2026}", font: font, color: color, strokeWidth: strokeWidth)
        return CTLineCreateTruncatedLine(whole, Double(width), .end, token) ?? whole
    }

    static func width(_ line: CTLine) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    /// Draws the line with its baseline starting at (`x`, `baseline`).
    static func draw(_ context: CGContext, _ line: CTLine, x: CGFloat, baseline: CGFloat) {
        context.saveGState()
        context.translateBy(x: x, y: baseline)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(line, context)
        context.restoreGState()
    }

    /// The baseline that centres the font's ascent and descent on `centerY`.
    static func centeredBaseline(_ font: CTFont, centerY: CGFloat) -> CGFloat {
        centerY + (CTFontGetAscent(font) - CTFontGetDescent(font)) / 2
    }

    /// Centred lines broken to `width`: at most `maxLines`, the last ending in an ellipsis when
    /// text is left over. Android's `StaticLayout` with `ALIGN_CENTER` and `TruncateAt.END`.
    struct Paragraph {
        var lines: [CTLine]
        var width: CGFloat
        var ascent: CGFloat
        var lineHeight: CGFloat

        var height: CGFloat { CGFloat(lines.count) * lineHeight }

        /// Where each line starts, for a paragraph whose top left is the origin.
        func origin(_ index: Int) -> CGPoint {
            let visible = FaceText.width(lines[index]) - CGFloat(CTLineGetTrailingWhitespaceWidth(lines[index]))
            return CGPoint(x: (width - visible) / 2, y: CGFloat(index) * lineHeight + ascent)
        }

        func draw(_ context: CGContext, at point: CGPoint) {
            for index in lines.indices {
                let origin = origin(index)
                FaceText.draw(context, lines[index], x: point.x + origin.x, baseline: point.y + origin.y)
            }
        }

        /// The outlines of every glyph, y down, for a paragraph placed at `point`.
        func glyphPath(at point: CGPoint) -> CGPath {
            let path = CGMutablePath()
            for index in lines.indices {
                let origin = origin(index)
                let place = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: point.x + origin.x, ty: point.y + origin.y)
                for run in CTLineGetGlyphRuns(lines[index]) as? [CTRun] ?? [] {
                    let count = CTRunGetGlyphCount(run)
                    guard count > 0, let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] else { continue }
                    let font = runFont as! CTFont
                    var glyphs = [CGGlyph](repeating: 0, count: count)
                    var positions = [CGPoint](repeating: .zero, count: count)
                    CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
                    CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
                    for glyph in 0..<count {
                        guard let outline = CTFontCreatePathForGlyph(font, glyphs[glyph], nil) else { continue }
                        path.addPath(outline, transform: CGAffineTransform(translationX: positions[glyph].x, y: positions[glyph].y).concatenating(place))
                    }
                }
            }
            return path
        }
    }

    static func paragraph(_ text: String, font: CTFont, color: UInt32, width: CGFloat, maxLines: Int) -> Paragraph {
        let string = attributed(text, font: font, color: color, strokeWidth: nil)
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        let length = CFAttributedStringGetLength(string)
        var lines: [CTLine] = []
        var start = 0
        while start < length, lines.count < maxLines {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(width)))
            if lines.count == maxLines - 1, start + count < length {
                let rest = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: length - start))
                let token = line("\u{2026}", font: font, color: color)
                lines.append(CTLineCreateTruncatedLine(rest, Double(width), .end, token)
                    ?? CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count)))
            } else {
                lines.append(CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count)))
            }
            start += count
        }
        let ascent = CTFontGetAscent(font)
        return Paragraph(lines: lines, width: width, ascent: ascent, lineHeight: ascent + CTFontGetDescent(font) + CTFontGetLeading(font))
    }

    private static func attributed(_ text: String, font: CTFont, color: UInt32, strokeWidth: CGFloat?) -> CFAttributedString {
        var attributes: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: PackageColors.cgColor(color)]
        if let strokeWidth {
            // Core Text takes the outline width as a percentage of the font size.
            attributes[kCTStrokeWidthAttributeName] = strokeWidth / max(CTFontGetSize(font), 0.001) * 100
            attributes[kCTStrokeColorAttributeName] = PackageColors.cgColor(color)
        }
        return CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary)
    }
}

/// The bundled platform marks, decoded once each.
nonisolated enum GameSpineLogos {
    private final class Store: @unchecked Sendable {
        let lock = NSLock()
        var images: [String: CGImage] = [:]
        var missing: Set<String> = []
    }

    private static let store = Store()

    /// Nil for Super Famicom, whose mark is drawn, and for a mark that is not in the bundle.
    static func image(_ system: GameSpineSystem) -> CGImage? {
        guard let name = system.logoAssetName else { return nil }
        store.lock.lock()
        defer { store.lock.unlock() }
        if let hit = store.images[name] { return hit }
        if store.missing.contains(name) { return nil }
        guard let image = UIImage(named: name, in: .main, compatibleWith: nil)?.cgImage else {
            store.missing.insert(name)
            return nil
        }
        store.images[name] = image
        return image
    }
}
