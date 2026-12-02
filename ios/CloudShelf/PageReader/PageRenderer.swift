import CoreGraphics
import Foundation
import ImageIO
import zlib

// How a page becomes pixels (`PreviewRenderer.kt`, `ByteBudgetCache.kt`, and the tint, light-page and
// edge-colour rules of `NativeComicReaderScreen.kt`). Every page, from a CBZ or a PDF, ends as one
// RGB bitmap sized for its place on screen, already wearing the theme's tint when it is a book's.

/// How a theme recolours a book's page images. Nil theme draws pages as they are: comics, and E-ink.
nonisolated struct PageLook: Equatable, Sendable {
    var theme: ReaderTheme?

    static let plain = PageLook(theme: nil)

    /// Only a book's pages are tinted. A comic's art, a PDF in a comics library too, never is.
    static func of(theme: ReaderTheme, isBook: Bool) -> PageLook { PageLook(theme: isBook && theme != .eink ? theme : nil) }

    var id: String { theme?.rawValue ?? "plain" }
}

/// One drawn page. `image` is what the screen shows.
nonisolated final class PageBitmap: Sendable {
    let image: CGImage
    let width: Int
    let height: Int
    /// Mostly light, judged from 64 pixels. A dark page is left untinted.
    let isLight: Bool
    /// The colour along the left and right edges of a dark page, as 0xRRGGBB, or nil for a light
    /// page or a busy edge. The surround takes it.
    let darkEdge: UInt32?

    init(image: CGImage, isLight: Bool, darkEdge: UInt32?) {
        self.image = image
        width = image.width
        height = image.height
        self.isLight = isLight
        self.darkEdge = darkEdge
    }

    var bytes: Int { image.bytesPerRow * image.height }
    var size: CGSize { CGSize(width: width, height: height) }
}

nonisolated enum PagePixels {
    /// Android's `darkPageEdgeColor`: the middle value of each channel over 32 edge samples, when
    /// three quarters of them sit near it.
    static func darkEdge(width: Int, height: Int, isLight: Bool, pixel: PageImageAnalysis.Pixel) -> UInt32? {
        guard width >= 16, height >= 16, !isLight else { return nil }
        var samples: [(r: Int, g: Int, b: Int)] = []
        for row in 1...16 {
            let y = height * row / 17
            samples.append(pixel(width / 40, y))
            samples.append(pixel(width - 1 - width / 40, y))
        }
        func middle(_ channel: ((r: Int, g: Int, b: Int)) -> Int) -> Int { samples.map(channel).sorted()[samples.count / 2] }
        let red = middle { $0.r }, green = middle { $0.g }, blue = middle { $0.b }
        let near = samples.filter { abs($0.r - red) + abs($0.g - green) + abs($0.b - blue) <= 60 }.count
        return near * 4 >= samples.count * 3 ? UInt32(red << 16 | green << 8 | blue) : nil
    }

    /// Android's `pageTint` over a whole bitmap, with the picture areas of a dark theme put back the
    /// right way round and dimmed to 82 percent. RGBX, 8 bits a channel, rows from the top.
    static func tint(_ data: UnsafeMutablePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int, theme: ReaderTheme, pictures: [CGRect]) {
        let (tr, tg, tb) = PDFPageLook(theme: theme).tables()
        let dim: [UInt8] = (0..<256).map { UInt8((Double($0) * 0.82).rounded()) }
        let spans = pictures.map { (x0: Int($0.minX * Double(width)), x1: Int($0.maxX * Double(width)), y0: Int($0.minY * Double(height)), y1: Int($0.maxY * Double(height))) }
        for y in 0..<height {
            let row = data + y * bytesPerRow
            let inRow = spans.filter { y >= $0.y0 && y < $0.y1 }
            for x in 0..<width {
                let p = row + x * 4
                if inRow.contains(where: { x >= $0.x0 && x < $0.x1 }) {
                    p[0] = dim[Int(p[0])]; p[1] = dim[Int(p[1])]; p[2] = dim[Int(p[2])]
                } else {
                    p[0] = tr[Int(p[0])]; p[1] = tg[Int(p[1])]; p[2] = tb[Int(p[2])]
                }
            }
        }
    }

    static func crc32(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { buffer -> UInt32 in
            var crc = zlib.crc32(0, nil, 0)
            var offset = 0
            // zlib takes 32-bit lengths.
            while offset < buffer.count {
                let count = min(buffer.count - offset, 1 << 30)
                crc = zlib.crc32(crc, buffer.baseAddress!.advanced(by: offset).assumingMemoryBound(to: UInt8.self), UInt32(count))
                offset += count
            }
            return UInt32(truncatingIfNeeded: crc)
        }
    }
}

/// Draws pages one at a time and keeps the results in a byte-budget cache, least recently used out
/// first. An evicted image lives on while a view still shows it.
actor PageRenderer {
    /// Half of what Android may take on a large-memory phone, and never more than a 32nd of the device.
    static var defaultBudget: Int { Int(min(192 << 20, ProcessInfo.processInfo.physicalMemory / 32)) }

    private let maxBytes: Int
    private var values: [String: PageBitmap] = [:]
    private var order: [String] = []
    private(set) var residentBytes = 0

    init(maxBytes: Int = PageRenderer.defaultBudget) { self.maxBytes = max(maxBytes, 32) }

    func clear() {
        values = [:]
        order = []
        residentBytes = 0
    }

    private func cached(_ key: String) -> PageBitmap? {
        guard let value = values[key] else { return nil }
        if let index = order.firstIndex(of: key) { order.remove(at: index) }
        order.append(key)
        return value
    }

    private func put(_ key: String, _ value: PageBitmap) {
        if let old = values.removeValue(forKey: key) {
            residentBytes -= old.bytes
            order.removeAll { $0 == key }
        }
        while residentBytes + value.bytes > maxBytes, let oldest = order.first {
            order.removeFirst()
            if let dropped = values.removeValue(forKey: oldest) { residentBytes -= dropped.bytes }
        }
        values[key] = value
        order.append(key)
        residentBytes += value.bytes
    }

    /// Decodes an image file's bytes for a target size in pixels. EXIF orientation is applied and
    /// the image is never made larger than it is.
    func render(key: String, data: Data, targetWidth: Int, targetHeight: Int, look: PageLook) throws -> PageBitmap {
        guard targetWidth > 0, targetHeight > 0 else { throw PageDocumentError.corrupt("Viewport dimensions must be positive") }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let size = Self.orientedSize(source) else { throw PageDocumentError.corrupt("Page image is corrupt or unsupported") }
        let sample = PageRaster.sampleSize(sourceWidth: size.width, sourceHeight: size.height, targetWidth: targetWidth, targetHeight: targetHeight,
                                           maxBytes: Int64(maxBytes / 8))
        let cacheKey = "\(key):\(targetWidth):\(targetHeight):\(sample):\(look.id)"
        if let hit = cached(cacheKey) { return hit }
        try Task.checkCancellation()
        let longest = max((size.width + sample - 1) / sample, (size.height + sample - 1) / sample)
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: longest, kCGImageSourceShouldCacheImmediately: true]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw PageDocumentError.corrupt("Page image could not be decoded")
        }
        let bitmap = try finish(width: decoded.width, height: decoded.height, look: look) { context in
            context.draw(decoded, in: CGRect(x: 0, y: 0, width: decoded.width, height: decoded.height))
        }
        put(cacheKey, bitmap)
        return bitmap
    }

    /// A page drawn by its document (a PDF page) at an exact size.
    func renderGenerated(key: String, width: Int, height: Int, look: PageLook, draw: (CGContext) -> Void) throws -> PageBitmap {
        guard width > 0, height > 0, width * height * 4 <= maxBytes else { throw PageDocumentError.corrupt("Rendered page exceeds the preview memory budget") }
        let cacheKey = "\(key):generated:\(width):\(height):\(look.id)"
        if let hit = cached(cacheKey) { return hit }
        try Task.checkCancellation()
        let bitmap = try finish(width: width, height: height, look: look, draw: draw)
        put(cacheKey, bitmap)
        return bitmap
    }

    /// Draws on white, reads what the page is like, and tints it for the look.
    private func finish(width: Int, height: Int, look: PageLook, draw: (CGContext) -> Void) throws -> PageBitmap {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = context.data?.assumingMemoryBound(to: UInt8.self) else { throw PageDocumentError.corrupt("Page image could not be decoded") }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        draw(context)
        let bytesPerRow = context.bytesPerRow
        let pixel: PageImageAnalysis.Pixel = { x, y in
            let p = data + y * bytesPerRow + x * 4
            return (Int(p[0]), Int(p[1]), Int(p[2]))
        }
        let isLight = PageImageAnalysis.isLight(width: width, height: height, pixel: pixel)
        let edge = PagePixels.darkEdge(width: width, height: height, isLight: isLight, pixel: pixel)
        if let theme = look.theme, isLight {
            let pictures = theme.isDark ? PageImageAnalysis.pictureAreas(width: width, height: height, pixel: pixel) : []
            PagePixels.tint(data, width: width, height: height, bytesPerRow: bytesPerRow, theme: theme, pictures: pictures)
        }
        guard let image = context.makeImage() else { throw PageDocumentError.corrupt("Page image could not be decoded") }
        return PageBitmap(image: image, isLight: isLight, darkEdge: edge)
    }

    /// The image's size as it is shown: swapped when EXIF turns it on its side.
    static func orientedSize(_ source: CGImageSource) -> (width: Int, height: Int)? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, width > 0, height > 0 else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return (5...8).contains(orientation) ? (height, width) : (width, height)
    }

    /// Width over height from the image's header alone.
    nonisolated static func aspect(of data: Data) -> CGFloat? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let size = orientedSize(source) else { return nil }
        return CGFloat(size.width) / CGFloat(size.height)
    }
}
