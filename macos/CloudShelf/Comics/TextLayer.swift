import CoreGraphics
import Foundation

/// OCR text boxes of a comic with tokens, furigana and glosses (docs/design/manga-text-layer.md).
/// Coordinates are original page pixels; the reader scales them to the drawn page.
nonisolated struct TextLayer: Decodable, Sendable {
    static let version = 1
    let version: Int
    let documentSha256: String
    let pages: [TextLayerPage]

    func page(_ index: Int) -> TextLayerPage? {
        if pages.indices.contains(index), pages[index].index == index { return pages[index] }
        return pages.first { $0.index == index }
    }
}

nonisolated struct TextLayerPage: Decodable, Sendable {
    let index: Int
    let width: Int
    let height: Int
    let boxes: [TextBox]

    /// The box under a point given as page fractions. Overlaps go to the smallest box, and a small
    /// margin forgives imprecise clicks, matching Android's hit test.
    func hitTest(_ fraction: CGPoint, marginFraction: Double = 0.012) -> Int? {
        guard width > 0, height > 0 else { return nil }
        let x = fraction.x * Double(width), y = fraction.y * Double(height)
        let margin = marginFraction * Double(max(width, height))
        return boxes.indices.filter { i in
            let b = boxes[i]
            return x >= Double(b.left) - margin && x <= Double(b.right) + margin
                && y >= Double(b.top) - margin && y <= Double(b.bottom) + margin
        }.min { boxes[$0].area < boxes[$1].area }
    }

    /// Box indices in manga reading order: columns right to left, top to bottom within a column.
    /// Boxes whose horizontal extents mostly overlap share a column (Android's TextLayerPage.readingOrder).
    var readingOrder: [Int] {
        var columns: [[Int]] = []
        let sorted = boxes.indices.sorted { (boxes[$0].right, -boxes[$0].top) > (boxes[$1].right, -boxes[$1].top) }
        for index in sorted {
            let box = boxes[index]
            if let c = columns.firstIndex(where: { members in
                let left = members.map { boxes[$0].left }.min()!, right = members.map { boxes[$0].right }.max()!
                let overlap = min(right, box.right) - max(left, box.left)
                return overlap > 0 && Double(overlap) >= 0.5 * Double(min(right - left, box.right - box.left))
            }) {
                columns[c].append(index)
            } else {
                columns.append([index])
            }
        }
        return columns
            .sorted { $0.map { boxes[$0].right }.max()! > $1.map { boxes[$0].right }.max()! }
            .flatMap { $0.sorted { boxes[$0].top < boxes[$1].top } }
    }

    func step(from boxIndex: Int, by delta: Int) -> Int? {
        let order = readingOrder
        guard let position = order.firstIndex(of: boxIndex), order.indices.contains(position + delta) else { return nil }
        return order[position + delta]
    }
}

nonisolated struct TextBox: Decodable, Sendable {
    let id: String
    let left: Int, top: Int, right: Int, bottom: Int
    let vertical: Bool
    let text: String
    let tokens: [TextToken]

    var area: Int { (right - left) * (bottom - top) }

    enum CodingKeys: String, CodingKey { case id, bbox, vertical, text, tokens }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        let bbox = try c.decode([Int].self, forKey: .bbox)
        guard bbox.count == 4 else { throw DecodingError.dataCorruptedError(forKey: .bbox, in: c, debugDescription: "bbox needs four values") }
        (left, top, right, bottom) = (bbox[0], bbox[1], bbox[2], bbox[3])
        vertical = try c.decodeIfPresent(Bool.self, forKey: .vertical) ?? false
        text = try c.decode(String.self, forKey: .text)
        tokens = try c.decode([TextToken].self, forKey: .tokens)
    }
}

nonisolated struct TextToken: Decodable, Sendable {
    let surface: String
    let reading: String?
    let base: String
    let pos: String
    let unknown: Bool
    let ruby: [RubySegment]
    let gloss: TextGloss?

    /// Particles, auxiliaries and punctuation stay in the line but get no dictionary row.
    var isContent: Bool { !["助詞", "助動詞", "補助記号", "記号", "空白"].contains(pos) && !surface.trimmingCharacters(in: .whitespaces).isEmpty }

    enum CodingKeys: String, CodingKey { case surface, reading, base, pos, unknown, ruby, gloss }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        surface = try c.decode(String.self, forKey: .surface)
        reading = (try c.decodeIfPresent(String.self, forKey: .reading)).flatMap { $0.isEmpty ? nil : $0 }
        base = try c.decodeIfPresent(String.self, forKey: .base) ?? surface
        pos = try c.decodeIfPresent(String.self, forKey: .pos) ?? ""
        unknown = try c.decodeIfPresent(Bool.self, forKey: .unknown) ?? false
        ruby = try c.decodeIfPresent([RubySegment].self, forKey: .ruby) ?? [RubySegment(text: surface, rt: nil)]
        gloss = try c.decodeIfPresent(TextGloss.self, forKey: .gloss)
    }
}

nonisolated struct RubySegment: Decodable, Sendable {
    let text: String
    let rt: String?
}

nonisolated struct TextGloss: Decodable, Sendable {
    let headword: String?
    let reading: String?
    let glosses: [String]
    let lexicon: Bool

    enum CodingKeys: String, CodingKey { case headword, reading, glosses, lexicon }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        headword = try c.decodeIfPresent(String.self, forKey: .headword)
        reading = try c.decodeIfPresent(String.self, forKey: .reading)
        glosses = try c.decodeIfPresent([String].self, forKey: .glosses) ?? []
        lexicon = try c.decodeIfPresent(Bool.self, forKey: .lexicon) ?? false
    }
}

/// Maps between a page drawn aspect-fit inside a frame and the page's own pixels.
nonisolated enum PageGeometry {
    /// Where a page of `size` is drawn when fitted, centered, into `frame`.
    static func fitted(_ size: CGSize, in frame: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0, frame.width > 0, frame.height > 0 else { return .zero }
        let scale = min(frame.width / size.width, frame.height / size.height)
        let drawn = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: frame.midX - drawn.width / 2, y: frame.midY - drawn.height / 2, width: drawn.width, height: drawn.height)
    }

    /// Page fractions under a point, or nil outside the drawn page.
    static func fractions(of point: CGPoint, in drawn: CGRect) -> CGPoint? {
        guard drawn.width > 0, drawn.height > 0 else { return nil }
        let f = CGPoint(x: (point.x - drawn.minX) / drawn.width, y: (point.y - drawn.minY) / drawn.height)
        return (0...1).contains(f.x) && (0...1).contains(f.y) ? f : nil
    }

    /// A box's rectangle in the same space as `drawn`.
    static func rect(of box: TextBox, on page: TextLayerPage, drawn: CGRect) -> CGRect {
        guard page.width > 0, page.height > 0 else { return .zero }
        let sx = drawn.width / Double(page.width), sy = drawn.height / Double(page.height)
        return CGRect(x: drawn.minX + Double(box.left) * sx, y: drawn.minY + Double(box.top) * sy,
                      width: Double(box.right - box.left) * sx, height: Double(box.bottom - box.top) * sy)
    }
}
