import CoreGraphics

/// Spine art never loses its ends. A spine image whose shape does not match the book's spine (its depth by
/// its height) is fitted whole, and its outermost row or column repeats across the space it leaves. Android
/// draws spines the same way (a clamped bitmap shader). `tools/spine-art.py fix` corrects the file itself.
enum SpineArt {
    /// `aspect` is the spine's width over its height. Returns the art unchanged when it already fits.
    static func extended(_ art: CGImage, aspect: Double) -> CGImage? {
        let w = Double(art.width), h = Double(art.height)
        guard w > 0, h > 0, aspect > 0 else { return nil }
        if abs((w / h) / aspect - 1) < 0.01 { return art }
        // Too wide: the same width on a taller canvas. Too narrow: the same height on a wider one.
        let outW = w / h > aspect ? art.width : Int((h * aspect).rounded())
        let outH = w / h > aspect ? Int((w / aspect).rounded()) : art.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        let x = CGFloat((outW - art.width) / 2), y = CGFloat((outH - art.height) / 2)
        let size = CGSize(width: art.width, height: art.height)
        context.draw(art, in: CGRect(origin: CGPoint(x: x, y: y), size: size))
        // Repeat the art's outermost column or row across each band. Only the edge is used, so a title
        // near an end is never copied; a flat ground, a texture's grain or a frame line runs on.
        func band(_ strip: CGRect, into target: CGRect) {
            guard target.width > 0, target.height > 0, let edge = art.cropping(to: strip) else { return }
            context.draw(edge, in: target)
        }
        let artW = CGFloat(art.width), artH = CGFloat(art.height)
        if outW > art.width {
            band(CGRect(x: 0, y: 0, width: 1, height: artH), into: CGRect(x: 0, y: y, width: x, height: artH))
            band(CGRect(x: artW - 1, y: 0, width: 1, height: artH), into: CGRect(x: x + artW, y: y, width: CGFloat(outW) - x - artW, height: artH))
        } else {
            // Image rows count from the top; the context's y counts from the bottom.
            band(CGRect(x: 0, y: 0, width: artW, height: 1), into: CGRect(x: x, y: y + artH, width: artW, height: CGFloat(outH) - y - artH))
            band(CGRect(x: 0, y: artH - 1, width: artW, height: 1), into: CGRect(x: x, y: 0, width: artW, height: y))
        }
        return context.makeImage()
    }
}
