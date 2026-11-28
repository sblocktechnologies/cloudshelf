import CoreGraphics
import Testing
@testable import CloudShelf

/// Spine art of the wrong shape is fitted whole and its outermost row or column repeated outward, never cut.
struct SpineArtTests {
    /// A solid image with a one-pixel red line along its top row and a blue line down its left column.
    private func art(width: Int, height: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.5, blue: 0.1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); context.fill(CGRect(x: 0, y: height - 1, width: width, height: 1))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 1, height: height))
        return context.makeImage()!
    }

    /// RGB at (x, y), with y counted from the top as in the image's rows.
    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (Int, Int, Int) {
        let data = CFDataGetBytePtr(image.dataProvider!.data)!
        let offset = y * image.bytesPerRow + x * image.bitsPerPixel / 8
        return (Int(data[offset]), Int(data[offset + 1]), Int(data[offset + 2]))
    }

    @Test func artThatFitsIsUnchanged() {
        let source = art(width: 100, height: 1000)
        #expect(SpineArt.extended(source, aspect: 0.1) === source)
    }

    @Test func narrowArtKeepsItsHeightAndMirrorsItsSides() {
        // Regime Change: 190 x 1600 art on a 38 x 235 mm spine.
        let out = SpineArt.extended(art(width: 190, height: 1600), aspect: 38.0 / 235.0)!
        #expect(out.height == 1600)
        #expect(out.width == 259)
        // The art sits whole in the middle: its blue left column is there, one band in from the edge.
        let band = (259 - 190) / 2
        #expect(pixel(out, band, 800).2 > 200)
        // The band beside it repeats that edge column, out to the side.
        #expect(pixel(out, 0, 800).2 > 200)
        // The art's red top row is whole: nothing above it was cut.
        #expect(pixel(out, band + 100, 0).0 > 200)
    }

    @Test func wideArtKeepsItsWidthAndMirrorsItsEnds() {
        // HPMOR Book 5: 266 x 1600 art on a 22 x 229 mm spine.
        let out = SpineArt.extended(art(width: 266, height: 1600), aspect: 22.0 / 229.0)!
        #expect(out.width == 266)
        #expect(out.height == Int((266.0 / (22.0 / 229.0)).rounded()))
        let band = (out.height - 1600) / 2
        // The art's red top row is whole, one band down; the band above repeats it up to the edge.
        #expect(pixel(out, 133, band).0 > 200)
        #expect(pixel(out, 133, 0).0 > 200)
        // Shape matches the spine within a pixel.
        #expect(abs(Double(out.width) / Double(out.height) - 22.0 / 229.0) < 0.001)
    }
}
