import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Draws a cover as a small floating package for the grid widgets, and the title card that stands
/// in for a cover. A port of Android's `WidgetCoverRenderer`: the same canvas, geometry and colours.
/// Plain Core Graphics, so the app can draw in the background and tests can read the pixels.
nonisolated enum WidgetCoverRenderer {
    static let width = 196
    static let height = 276
    static let cardWidth = 160
    static let cardHeight = 220

    private static let directions = [1, -1, 1, -1, 1]
    private static let rolls: [CGFloat] = [-2.6, 1.7, -1.4, 2.4, -1.8]

    /// The numbers of one tilted cover, in Android's pixels with the origin at the top left.
    struct Geometry: Equatable {
        var direction: Int
        var roll: CGFloat
        var frontWidth: CGFloat
        var frontHeight: CGFloat
        var depth: CGFloat
        var perspective: CGFloat
        var left: CGFloat
        var top: CGFloat
        /// Top left, top right, bottom right, bottom left.
        var front: [CGPoint]
        var side: [CGPoint]
    }

    static func geometry(sourceWidth: CGFloat, sourceHeight: CGFloat, position: Int) -> Geometry {
        let slot = ((position % 5) + 5) % 5
        let direction = directions[slot]
        let ratio = sourceWidth / sourceHeight
        let (maxWidth, maxHeight): (CGFloat, CGFloat) = (156, 228)
        let frontWidth: CGFloat, frontHeight: CGFloat
        if ratio * maxHeight <= maxWidth {
            frontHeight = maxHeight
            frontWidth = max(56, frontHeight * ratio)
        } else {
            frontWidth = maxWidth
            frontHeight = frontWidth / ratio
        }
        let depth = min(max(frontWidth * 0.065, 7), 12)
        let perspective = min(max(frontWidth * 0.052, 5), 10)
        let left = (CGFloat(width) - (frontWidth + depth)) / 2
        let top = (CGFloat(height) - frontHeight) / 2
        let front: [CGPoint], side: [CGPoint]
        if direction > 0 {
            front = [CGPoint(x: left + depth, y: top + perspective), CGPoint(x: left + depth + frontWidth, y: top),
                     CGPoint(x: left + depth + frontWidth, y: top + frontHeight), CGPoint(x: left + depth, y: top + frontHeight - perspective)]
            side = [CGPoint(x: left, y: top + perspective + 3), front[0], front[3], CGPoint(x: left, y: top + frontHeight - perspective + 3)]
        } else {
            front = [CGPoint(x: left, y: top), CGPoint(x: left + frontWidth, y: top + perspective),
                     CGPoint(x: left + frontWidth, y: top + frontHeight - perspective), CGPoint(x: left, y: top + frontHeight)]
            side = [front[1], CGPoint(x: left + frontWidth + depth, y: top + perspective + 3),
                    CGPoint(x: left + frontWidth + depth, y: top + frontHeight - perspective + 3), front[2]]
        }
        return Geometry(direction: direction, roll: rolls[slot], frontWidth: frontWidth, frontHeight: frontHeight,
                        depth: depth, perspective: perspective, left: left, top: top, front: front, side: side)
    }

    /// The whole cover on a transparent canvas of 196 by 276 times `scale` pixels. `position` is the widget slot.
    static func render(_ source: CGImage, position: Int, scale: CGFloat = 1) -> CGImage? {
        guard source.width > 0, source.height > 0, let context = canvas(width, height, scale: scale) else { return nil }
        let g = geometry(sourceWidth: CGFloat(source.width), sourceHeight: CGFloat(source.height), position: position)
        let (w, h) = (CGFloat(width), CGFloat(height))
        context.saveGState()
        // Android turns the canvas about its centre. With the origin at the top left a positive angle is clockwise.
        context.translateBy(x: w / 2, y: h / 2)
        context.rotate(by: g.roll * .pi / 180)
        context.translateBy(x: -w / 2, y: -h / 2)

        let front = path(g.front)
        context.saveGState()
        context.setShadow(offset: CGSize(width: CGFloat(g.direction) * 4 * scale, height: -9 * scale), blur: 13 * scale,
                          color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.5))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.addPath(front)
        context.fillPath()
        context.restoreGState()

        context.saveGState()
        context.addPath(path(g.side))
        context.clip()
        gradient(context, [(0x26384B, 1, 0), (0x09111B, 1, 1)], fromX: g.left, toX: g.left + g.frontWidth + g.depth)
        context.restoreGState()

        context.saveGState()
        context.addPath(front)
        context.clip()
        if let warped = warp(source, onto: g.front, scale: scale) {
            // The warped picture is the whole canvas, drawn the right way up.
            context.saveGState()
            context.translateBy(x: 0, y: h)
            context.scaleBy(x: 1, y: -1)
            context.draw(warped, in: CGRect(x: 0, y: 0, width: w, height: h))
            context.restoreGState()
        }
        gradient(context, [(0xFFFFFF, 0x22 / 255.0, 0), (0xFFFFFF, 0, 0.42), (0x000000, 0x16 / 255.0, 1)],
                 fromX: g.front[0].x, toX: g.front[1].x)
        context.restoreGState()
        context.restoreGState()
        return context.makeImage()
    }

    /// A card in a colour made from the title, never the app icon. Opaque, 160 by 220 times `scale` pixels.
    static func titleCard(_ title: String, scale: CGFloat = 1) -> CGImage? {
        guard let context = canvas(cardWidth, cardHeight, scale: scale) else { return nil }
        let (w, h) = (CGFloat(cardWidth), CGFloat(cardHeight))
        let hue = titleHue(title)
        let colors = [hsv(hue, 0.48, 0.48), hsv((hue + 24).truncatingRemainder(dividingBy: 360), 0.7, 0.2)] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: w, y: h),
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.6))
        context.fill(CGRect(x: 10, y: 12, width: 4, height: h - 24))

        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, 18, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, 18, nil)
        let lines = wrap(text.isEmpty ? "Untitled" : text, font: font, maxWidth: w - 42).prefix(5)
        let lineHeight: CGFloat = 23
        var baseline = h / 2 - CGFloat(lines.count - 1) * lineHeight / 2
        context.setShadow(offset: CGSize(width: 0, height: -1 * scale), blur: 2 * scale, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.6))
        // Text is drawn upright in a context whose y axis points down.
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for line in lines {
            context.textPosition = CGPoint(x: 25, y: baseline)
            CTLineDraw(self.line(line, font: font), context)
            baseline += lineHeight
        }
        return context.makeImage()
    }

    /// Android's hue: the Java hash of the title, made positive, modulo 360.
    static func titleHue(_ title: String) -> CGFloat {
        CGFloat((Int64(javaHashCode(title)) & 0x7fff_ffff) % 360)
    }

    /// `String.hashCode()` of the JVM: 31 times the hash plus each UTF-16 unit, in 32 bits.
    static func javaHashCode(_ text: String) -> Int32 {
        text.utf16.reduce(Int32(0)) { $0 &* 31 &+ Int32(truncatingIfNeeded: Int($1)) }
    }

    /// Whole words per line, as Android wraps the card's title.
    static func wrap(_ title: String, font: CTFont, maxWidth: CGFloat) -> [String] {
        var lines: [String] = []
        var current = ""
        for word in title.split(whereSeparator: \.isWhitespace).map(String.init) {
            let candidate = current.isEmpty ? word : "\(current) \(word)"
            if !current.isEmpty, CTLineGetTypographicBounds(line(candidate, font: font), nil, nil, nil) > maxWidth {
                lines.append(current)
                current = word
            } else {
                current = candidate
            }
        }
        if !current.isEmpty { lines.append(current) }
        return lines.isEmpty ? ["Untitled"] : lines
    }

    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    // MARK: Drawing

    /// A bitmap with the origin at the top left and Android's pixel units, whatever the scale.
    private static func canvas(_ width: Int, _ height: Int, scale: CGFloat) -> CGContext? {
        let (w, h) = (Int((CGFloat(width) * scale).rounded()), Int((CGFloat(height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(h))
        context.scaleBy(x: scale, y: -scale)
        context.interpolationQuality = .high
        return context
    }

    private static func path(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: points)
        path.closeSubpath()
        return path
    }

    /// A left to right gradient over the current clip. Each stop is an RGB value, an alpha and a place.
    private static func gradient(_ context: CGContext, _ stops: [(rgb: Int, alpha: CGFloat, at: CGFloat)], fromX: CGFloat, toX: CGFloat) {
        let colors = stops.map {
            CGColor(srgbRed: CGFloat(($0.rgb >> 16) & 0xFF) / 255, green: CGFloat(($0.rgb >> 8) & 0xFF) / 255, blue: CGFloat($0.rgb & 0xFF) / 255, alpha: $0.alpha)
        } as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: stops.map(\.at)) else { return }
        context.drawLinearGradient(gradient, start: CGPoint(x: fromX, y: 0), end: CGPoint(x: toX, y: 0),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    /// The software renderer: the app also draws while it is in the background, where the GPU is not allowed.
    private static let coreImage = CIContext(options: [.useSoftwareRenderer: true])

    /// The whole source mapped onto the front's four corners (Android's `setPolyToPoly`), as a canvas-sized picture.
    private static func warp(_ source: CGImage, onto front: [CGPoint], scale: CGFloat) -> CGImage? {
        let (w, h) = (CGFloat(width) * scale, CGFloat(height) * scale)
        // Core Image counts y from the bottom.
        func vector(_ point: CGPoint) -> CIVector { CIVector(x: point.x * scale, y: h - point.y * scale) }
        let image = CIImage(cgImage: source).applyingFilter("CIPerspectiveTransform", parameters: [
            "inputTopLeft": vector(front[0]), "inputTopRight": vector(front[1]),
            "inputBottomRight": vector(front[2]), "inputBottomLeft": vector(front[3]),
        ])
        return coreImage.createCGImage(image, from: CGRect(x: 0, y: 0, width: w, height: h))
    }

    private static func line(_ text: String, font: CTFont) -> CTLine {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }

    /// `Color.HSVToColor` of Android.
    private static func hsv(_ hue: CGFloat, _ saturation: CGFloat, _ value: CGFloat) -> CGColor {
        let c = value * saturation
        let x = c * (1 - abs((hue / 60).truncatingRemainder(dividingBy: 2) - 1))
        let m = value - c
        let (r, g, b): (CGFloat, CGFloat, CGFloat) = switch Int(hue / 60) % 6 {
        case 0: (c, x, 0)
        case 1: (x, c, 0)
        case 2: (0, c, x)
        case 3: (0, x, c)
        case 4: (x, 0, c)
        default: (c, 0, x)
        }
        return CGColor(srgbRed: r + m, green: g + m, blue: b + m, alpha: 1)
    }
}
