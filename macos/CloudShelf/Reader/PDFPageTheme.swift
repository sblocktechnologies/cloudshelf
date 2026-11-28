import AppKit
import PDFKit

/// How a theme recolours a book's PDF pages, the rule Android's page reader uses (`pageTint` and
/// `pictureAreas` in `NativeComicReaderScreen.kt`): a dark theme maps white paper to its page colour
/// and black ink to its ink colour; a light theme tints white paper to its page colour and leaves the
/// ink; E-ink leaves the page alone. A page that is already dark (a cover, a book designed on black) is
/// left as designed. In a dark theme, photos and figures are found on the page and drawn again
/// untinted and dimmed to 82 percent, so they do not turn into negatives. Comics are never tinted.
nonisolated struct PDFPageLook: Equatable, Sendable {
    let theme: ReaderTheme

    /// Nil when pages are drawn as they are.
    static func forBook(_ theme: ReaderTheme) -> PDFPageLook? { theme == .eink ? nil : PDFPageLook(theme: theme) }

    var keepsPictures: Bool { theme.isDark }

    /// The colour of a channel value 0...255 after the tint, per channel.
    func tables() -> (r: [UInt8], g: [UInt8], b: [UInt8]) {
        let page = theme.pageRGB, ink = theme.inkRGB
        func table(_ p: Double, _ i: Double) -> [UInt8] {
            (0..<256).map { value in
                let v = Double(value) / 255
                let out = theme.isDark ? i + (p - i) * v : p * v
                return UInt8(min(max((out * 255).rounded(), 0), 255))
            }
        }
        return (table(page.r, ink.r), table(page.g, ink.g), table(page.b, ink.b))
    }
}

/// Finds pictures on a page and decides whether a page is light, from its pixels.
nonisolated enum PageImageAnalysis {
    /// A pixel source: the colour at a pixel, top-left origin.
    typealias Pixel = (Int, Int) -> (r: Int, g: Int, b: Int)

    /// True when a page is mostly light, judged from 64 pixels spread over it.
    static func isLight(width: Int, height: Int, pixel: Pixel) -> Bool {
        guard width >= 8, height >= 8 else { return true }
        var total = 0
        for row in 1...8 {
            for column in 1...8 {
                let p = pixel(width * column / 9, height * row / 9)
                total += (p.r * 3 + p.g * 6 + p.b) / 10
            }
        }
        return total / 64 >= 128
    }

    /// Where the photos, figures and filled charts sit on a page of text, as fractions of the page with a
    /// top-left origin. A page of text is paper and ink: nearly every pixel is near white or near black. The
    /// page is cut into cells; a cell is a picture cell when most of its 25 samples are mid tone or coloured,
    /// touching picture cells join into one rectangle, and clusters under six cells are left to the tint.
    static func pictureAreas(width: Int, height: Int, pixel: Pixel) -> [CGRect] {
        guard width >= 64, height >= 64 else { return [] }
        let columns = 24
        let rows = min(max(columns * height / width, 16), 48)
        var picture = Array(repeating: Array(repeating: false, count: columns), count: rows)
        for row in 0..<rows {
            for column in 0..<columns {
                var busy = 0
                for y in 0..<5 {
                    for x in 0..<5 {
                        let px = min(max(Int((Double(column) + (Double(x) + 0.5) / 5) * Double(width) / Double(columns)), 0), width - 1)
                        let py = min(max(Int((Double(row) + (Double(y) + 0.5) / 5) * Double(height) / Double(rows)), 0), height - 1)
                        let p = pixel(px, py)
                        let luma = (p.r * 3 + p.g * 6 + p.b) / 10
                        let chroma = max(p.r, p.g, p.b) - min(p.r, p.g, p.b)
                        if (40...215).contains(luma) || chroma > 48 { busy += 1 }
                    }
                }
                picture[row][column] = busy >= 15
            }
        }
        var seen = Array(repeating: Array(repeating: false, count: columns), count: rows)
        var areas: [CGRect] = []
        for row in 0..<rows {
            for column in 0..<columns where picture[row][column] && !seen[row][column] {
                var top = row, bottom = row, left = column, right = column, cells = 0
                var queue = [(row, column)]
                seen[row][column] = true
                var head = 0
                while head < queue.count {
                    let (r, c) = queue[head]
                    head += 1
                    cells += 1
                    top = min(top, r); bottom = max(bottom, r); left = min(left, c); right = max(right, c)
                    for (dr, dc) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
                        let nr = r + dr, nc = c + dc
                        if (0..<rows).contains(nr), (0..<columns).contains(nc), picture[nr][nc], !seen[nr][nc] {
                            seen[nr][nc] = true
                            queue.append((nr, nc))
                        }
                    }
                }
                if cells < 6 { continue }
                // Half a cell of margin, so a picture's soft edge is not left half inverted.
                let x0 = max((Double(left) - 0.5) / Double(columns), 0), y0 = max((Double(top) - 0.5) / Double(rows), 0)
                let x1 = min((Double(right) + 1.5) / Double(columns), 1), y1 = min((Double(bottom) + 1.5) / Double(rows), 1)
                areas.append(CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
            }
        }
        return areas
    }

    /// Recolours an RGBA bitmap (8 bits a channel, rows from the top) in place for a look. Returns false
    /// and leaves it alone when the page is already dark.
    @discardableResult
    static func recolor(_ data: UnsafeMutablePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int, look: PDFPageLook) -> Bool {
        let pixel: Pixel = { x, y in
            let p = data + y * bytesPerRow + x * 4
            return (Int(p[0]), Int(p[1]), Int(p[2]))
        }
        guard isLight(width: width, height: height, pixel: pixel) else { return false }
        let pictures = look.keepsPictures ? pictureAreas(width: width, height: height, pixel: pixel) : []
        let (tr, tg, tb) = look.tables()
        let dim: [UInt8] = (0..<256).map { UInt8((Double($0) * 0.82).rounded()) }
        // Pixel spans of each picture, per row, so a row is one pass.
        // Each area has half a cell of margin so a picture's soft edge is not left inverted. Paper in that
        // margin is still tinted, so a picture gets no pale frame; everything else in the area is dimmed.
        let rows = Double(min(max(24 * height / width, 16), 48))
        let spans = pictures.map { rect in
            let inner = rect.insetBy(dx: 0.5 / 24, dy: 0.5 / rows)
            return (x0: Int(rect.minX * Double(width)), x1: Int((rect.maxX * Double(width)).rounded(.up)),
                    y0: Int(rect.minY * Double(height)), y1: Int((rect.maxY * Double(height)).rounded(.up)),
                    ix0: Int(inner.minX * Double(width)), ix1: Int((inner.maxX * Double(width)).rounded(.up)),
                    iy0: Int(inner.minY * Double(height)), iy1: Int((inner.maxY * Double(height)).rounded(.up)))
        }
        for y in 0..<height {
            let row = data + y * bytesPerRow
            let inRow = spans.filter { y >= $0.y0 && y < $0.y1 }
            var x = 0
            while x < width {
                if let span = inRow.first(where: { x >= $0.x0 && x < $0.x1 }) {
                    let end = min(span.x1, width)
                    let innerRow = y >= span.iy0 && y < span.iy1
                    while x < end {
                        let p = row + x * 4
                        let inside = innerRow && x >= span.ix0 && x < span.ix1
                        if !inside && p[0] > 232 && p[1] > 232 && p[2] > 232 {
                            p[0] = tr[Int(p[0])]; p[1] = tg[Int(p[1])]; p[2] = tb[Int(p[2])]
                        } else {
                            p[0] = dim[Int(p[0])]; p[1] = dim[Int(p[1])]; p[2] = dim[Int(p[2])]
                        }
                        x += 1
                    }
                    continue
                }
                let p = row + x * 4
                p[0] = tr[Int(p[0])]; p[1] = tg[Int(p[1])]; p[2] = tb[Int(p[2])]
                x += 1
            }
        }
        return true
    }
}

/// A PDF page that draws itself in the reader's theme. PDFKit renders pages on background threads, a
/// tile at a time, so each page keeps its recoloured image per scale and reuses it for every tile.
nonisolated final class ThemedPDFPage: PDFPage, @unchecked Sendable {
    /// PDFKit makes pages through an Objective-C initializer that skips Swift's property initial values,
    /// so the page keeps its state in one object made on first use; an unset reference reads as nil.
    nonisolated private final class Store: @unchecked Sendable {
        let lock = NSLock()
        /// Tiles of one page wait for each other, so the page is drawn once and the rest reuse it.
        let renderLock = NSLock()
        var look: PDFPageLook?
        let id = UUID().uuidString
    }

    nonisolated private final class Drawn: @unchecked Sendable {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    /// Recoloured pages kept for reuse, about 400 MB at most across every open PDF.
    nonisolated(unsafe) private static let drawn: NSCache<NSString, Drawn> = {
        let cache = NSCache<NSString, Drawn>()
        cache.totalCostLimit = 400 << 20
        return cache
    }()

    private static let creation = NSLock()
    private var storeReference: Store?

    private var store: Store {
        Self.creation.lock()
        defer { Self.creation.unlock() }
        if let store = storeReference { return store }
        let store = Store()
        storeReference = store
        return store
    }

    var look: PDFPageLook? {
        get { let s = store; s.lock.lock(); defer { s.lock.unlock() }; return s.look }
        set { let s = store; s.lock.lock(); s.look = newValue; s.lock.unlock() }
    }

    override func draw(with box: PDFDisplayBox, to context: CGContext) {
        guard let look else { return super.draw(with: box, to: context) }
        let ctm = context.userSpaceToDeviceSpaceTransform
        let deviceScale = max(hypot(ctm.a, ctm.b), hypot(ctm.c, ctm.d), 0.25)
        // Half-octave steps, so zooming reuses an image and stays sharp.
        let scale = pow(2, (log2(deviceScale) * 2).rounded(.up) / 2)
        let size = rotatedSize(box)
        guard size.width > 0, size.height > 0 else { return super.draw(with: box, to: context) }
        let s = store
        let key = "\(s.id)|\(look.theme.rawValue)|\(box.rawValue)|\(scale)|\(rotation)" as NSString
        s.renderLock.lock()
        let cached = Self.drawn.object(forKey: key)?.image
        let image = cached ?? render(box: box, size: size, scale: scale, look: look)
        if cached == nil, let image { Self.drawn.setObject(Drawn(image), forKey: key, cost: image.bytesPerRow * image.height) }
        s.renderLock.unlock()
        guard let image else { return super.draw(with: box, to: context) }
        context.saveGState()
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: size))
        context.restoreGState()
    }

    private func rotatedSize(_ box: PDFDisplayBox) -> CGSize {
        let bounds = bounds(for: box)
        return rotation % 180 == 0 ? bounds.size : CGSize(width: bounds.height, height: bounds.width)
    }

    /// The page drawn on white at `scale`, recoloured, at most 3,200 pixels on its long side.
    private func render(box: PDFDisplayBox, size: CGSize, scale: Double, look: PDFPageLook) -> CGImage? {
        let limit = 3200 / max(size.width, size.height)
        let factor = min(scale, limit)
        let width = max(Int((size.width * factor).rounded()), 1), height = max(Int((size.height * factor).rounded()), 1)
        guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        bitmap.setFillColor(.white)
        bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
        bitmap.scaleBy(x: Double(width) / size.width, y: Double(height) / size.height)
        super.draw(with: box, to: bitmap)
        guard let data = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        PageImageAnalysis.recolor(data, width: width, height: height, bytesPerRow: bitmap.bytesPerRow, look: look)
        return bitmap.makeImage()
    }
}

/// Makes a document's pages `ThemedPDFPage`s. Set it as the delegate before any page is read.
final class ThemedPDFDelegate: NSObject, PDFDocumentDelegate {
    nonisolated func classForPage() -> AnyClass { ThemedPDFPage.self }
}
