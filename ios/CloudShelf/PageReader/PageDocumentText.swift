import CoreGraphics
import Foundation

// What the server knows about a PDF besides its pages, as Android reads it (`PdfDocumentLayer.kt`,
// `PdfDocumentStore.kt`): the outline, whether there is text, and the text layer that search and the
// long-press paragraph use. The Mac reads these from PDFKit; the page reader draws images, so it
// follows Android and both phones find the same hits.

/// One entry of a PDF's contents. `page` is zero-based; `level` is zero at the top.
nonisolated struct PageOutlineItem: Equatable, Sendable {
    let title: String
    let page: Int
    let level: Int
}

nonisolated struct PageDocumentSummary: Equatable, Sendable {
    let documentSha256: String
    let pageCount: Int
    let outline: [PageOutlineItem]
    let hasText: Bool
    let hasTextEdition: Bool

    /// The title of the outline entry a page falls under, or nil before the first entry.
    func section(at page: Int) -> String? { outline.last { $0.page <= page }?.title }

    /// Parses the route's answer, with or without its envelope. Entries without a title, or that
    /// point outside the document, are dropped.
    static func parse(_ data: Data) throws -> PageDocumentSummary {
        let root = try PageJSON.object(data)
        guard PageJSON.int(root["version"]) == 1, let pageCount = PageJSON.int(root["pageCount"]),
              let sha = root["documentSha256"] as? String else { throw PageDocumentError.corrupt("Unsupported PDF document version") }
        let outline = (root["outline"] as? [[String: Any]] ?? []).compactMap { item -> PageOutlineItem? in
            let title = (item["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let page = PageJSON.int(item["page"]) ?? -1
            guard !title.isEmpty, page >= 0, page < pageCount else { return nil }
            return PageOutlineItem(title: title, page: page, level: min(max(PageJSON.int(item["level"]) ?? 0, 0), 8))
        }
        let text = root["text"] as? [String: Any]
        return PageDocumentSummary(documentSha256: sha.lowercased(), pageCount: pageCount, outline: outline,
                                   hasText: text?["available"] as? Bool ?? false, hasTextEdition: text?["edition"] as? Bool ?? false)
    }
}

nonisolated enum PageJSON {
    static func object(_ data: Data) throws -> [String: Any] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw PageDocumentError.corrupt("Unexpected JSON") }
        return root["data"] as? [String: Any] ?? root
    }

    static func int(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.intValue
    }
}

/// A line of text on a PDF page, in the page's own units.
nonisolated struct PageTextLine: Equatable, Sendable {
    let left: Int, top: Int, right: Int, bottom: Int
    let text: String
    /// Left and right edge of each word, in order.
    let wordEdges: [Int]
    /// The block (roughly a paragraph) the line belongs to on its page.
    let block: Int

    var wordCount: Int { wordEdges.count / 2 }
}

nonisolated struct PageTextPage: Equatable, Sendable {
    static let maxMatchesPerPage = 50

    let index: Int
    let width: Int
    let height: Int
    let lines: [PageTextLine]

    var text: String { lines.map(\.text).joined(separator: " ") }

    /// The block under a point given as page fractions. A small margin forgives fingers.
    func block(at fraction: CGPoint, marginFraction: Double = 0.01) -> Int? {
        guard width > 0, height > 0 else { return nil }
        let x = Double(fraction.x) * Double(width), y = Double(fraction.y) * Double(height)
        let margin = marginFraction * Double(max(width, height))
        return lines.first { x >= Double($0.left) - margin && x <= Double($0.right) + margin && y >= Double($0.top) - margin && y <= Double($0.bottom) + margin }?.block
    }

    func blockText(_ block: Int) -> String { Self.joinLines(lines.filter { $0.block == block }.map(\.text)) }
    func blockRects(_ block: Int) -> [CGRect] { lines.filter { $0.block == block }.map(rect) }

    /// Where `query` appears on this page: one rectangle per line a match touches, per match. The
    /// page is searched as one lower-cased string, so a phrase broken across two lines is found.
    func find(_ query: String) -> [[CGRect]] {
        let needle = Array(query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().utf16)
        guard !needle.isEmpty, !lines.isEmpty else { return [] }
        var starts: [Int] = [], lengths: [Int] = [], joined: [UInt16] = []
        for (index, line) in lines.enumerated() {
            if index > 0 { joined.append(0x20) }
            starts.append(joined.count)
            // Offsets are counted in the original text, as on Android, where lower-casing keeps lengths.
            let lowered = Array(line.text.lowercased().utf16)
            lengths.append(line.text.utf16.count)
            joined.append(contentsOf: lowered)
        }
        var matches: [[CGRect]] = []
        var from = Self.index(of: needle, in: joined, from: 0)
        while let at = from, matches.count < Self.maxMatchesPerPage {
            let until = at + needle.count
            let rects = lines.indices.compactMap { index -> CGRect? in
                let lineStart = starts[index], lineEnd = lineStart + lengths[index]
                if until <= lineStart || at >= lineEnd { return nil }
                return spanRect(lines[index], from: max(at - lineStart, 0), until: min(until - lineStart, lengths[index]))
            }
            if !rects.isEmpty { matches.append(rects) }
            from = Self.index(of: needle, in: joined, from: until)
        }
        return matches
    }

    static func index(of needle: [UInt16], in haystack: [UInt16], from: Int) -> Int? {
        guard !needle.isEmpty, haystack.count >= needle.count, from <= haystack.count - needle.count else { return nil }
        var start = from
        let last = haystack.count - needle.count
        while start <= last {
            if haystack[start] == needle[0] && haystack[start..<(start + needle.count)].elementsEqual(needle) { return start }
            start += 1
        }
        return nil
    }

    private func rect(_ line: PageTextLine) -> CGRect {
        fractions(left: line.left, top: line.top, right: line.right, bottom: line.bottom)
    }

    private func fractions(left: Int, top: Int, right: Int, bottom: Int) -> CGRect {
        let w = CGFloat(width), h = CGFloat(height)
        return CGRect(x: CGFloat(left) / w, y: CGFloat(top) / h, width: CGFloat(right - left) / w, height: CGFloat(bottom - top) / h)
    }

    /// The part of a line between two UTF-16 offsets, snapped outward to whole words.
    private func spanRect(_ line: PageTextLine, from: Int, until: Int) -> CGRect {
        var left = line.left, right = line.right
        var offset = 0
        var found = false
        for (index, word) in line.text.components(separatedBy: " ").enumerated() {
            let wordStart = offset, wordEnd = offset + word.utf16.count
            offset = wordEnd + 1
            if index >= line.wordCount || wordEnd <= from || wordStart >= until { continue }
            if !found { left = line.wordEdges[index * 2]; found = true }
            right = line.wordEdges[index * 2 + 1]
        }
        return fractions(left: left, top: line.top, right: right, bottom: line.bottom)
    }

    private static let hyphens: Set<Character> = ["-", "\u{2010}", "\u{00AD}"]

    /// Joins the lines of a block into running text, closing words hyphenated at a line end.
    static func joinLines(_ lines: [String]) -> String {
        var out = ""
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let first = trimmed.first else { continue }
            let characters = Array(out.suffix(2))
            let hyphenated = characters.count == 2 && hyphens.contains(characters[1]) && characters[0].isLetter && first.isLowercase
            if hyphenated { out.removeLast() } else if !out.isEmpty { out.append(" ") }
            out.append(trimmed)
        }
        return out
    }
}

/// One place a search found its words.
nonisolated struct PageSearchHit: Equatable, Sendable {
    let page: Int
    let snippet: String
    let rects: [CGRect]
}

/// The text layer of a PDF: every line of every page, from `/api/v1/items/{id}/document/text`.
nonisolated struct PageTextLayer: Sendable {
    let documentSha256: String
    let pages: [PageTextPage]

    func page(_ index: Int) -> PageTextPage? { pages.indices.contains(index) && pages[index].index == index ? pages[index] : nil }

    /// Every place `query` appears, in page order, up to `limit` hits. Plain lower-casing, as on
    /// Android: this is not the text reader's fold.
    func search(_ query: String, limit: Int = 200) -> [PageSearchHit] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard needle.utf16.count >= 2 else { return [] }
        var hits: [PageSearchHit] = []
        for page in pages {
            let matches = page.find(needle)
            if matches.isEmpty { continue }
            let text = page.text
            var from = text.startIndex
            for rects in matches {
                let at = text.range(of: needle, options: .caseInsensitive, range: from..<text.endIndex)
                if let at { from = at.upperBound }
                hits.append(PageSearchHit(page: page.index, snippet: Self.snippet(text, at: at?.lowerBound ?? text.startIndex, length: needle.count), rects: rects))
                if hits.count >= limit { return hits }
            }
        }
        return hits
    }

    private static let splitWord = try! NSRegularExpression(pattern: "(\\p{L})[-\\x{2010}\\x{00AD}] (\\p{Ll})")

    /// Forty characters before the match and sixty after, with words split at a line end closed.
    static func snippet(_ text: String, at: String.Index, length: Int) -> String {
        let start = text.index(at, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
        let matchEnd = text.index(at, offsetBy: length, limitedBy: text.endIndex) ?? text.endIndex
        let end = text.index(matchEnd, offsetBy: 60, limitedBy: text.endIndex) ?? text.endIndex
        let raw = String(text[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        let excerpt = splitWord.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: "$1$2")
        return (start > text.startIndex ? "…" : "") + excerpt + (end < text.endIndex ? "…" : "")
    }

    static func parse(_ data: Data) throws -> PageTextLayer {
        let root = try PageJSON.object(data)
        guard PageJSON.int(root["version"]) == 1, let sha = root["documentSha256"] as? String,
              let pages = root["pages"] as? [[String: Any]] else { throw PageDocumentError.corrupt("Unsupported PDF text version") }
        let parsed = try pages.map { page -> PageTextPage in
            guard let index = PageJSON.int(page["index"]), let width = PageJSON.int(page["width"]), let height = PageJSON.int(page["height"]),
                  let lines = page["lines"] as? [[String: Any]] else { throw PageDocumentError.corrupt("PDF text page is malformed") }
            return PageTextPage(index: index, width: width, height: height, lines: try lines.map { line in
                guard let box = (line["box"] as? [Any])?.compactMap(PageJSON.int), box.count == 4, let text = line["text"] as? String else {
                    throw PageDocumentError.corrupt("PDF text line is malformed")
                }
                return PageTextLine(left: box[0], top: box[1], right: box[2], bottom: box[3], text: text,
                                    wordEdges: (line["words"] as? [Any] ?? []).compactMap(PageJSON.int), block: PageJSON.int(line["block"]) ?? 0)
            })
        }
        return PageTextLayer(documentSha256: sha.lowercased(), pages: parsed)
    }
}

/// A PDF's server-made extras, cached under `documents/<sha256>/` beside the other app data so they
/// work offline once seen. Everything is keyed by the PDF's SHA-256. A server without PDF tools
/// answers 503 and the reader simply has no extras.
nonisolated struct PageDocumentStore: Sendable {
    static let maxSummaryBytes = 4 << 20
    static let maxTextBytes = 64 << 20

    var root: URL = ServerConfig.directory.appendingPathComponent("documents", isDirectory: true)

    private func file(_ sha: String, _ name: String) -> URL? {
        let folder = sha.lowercased()
        guard folder.utf8.count == 64, folder.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return root.appendingPathComponent(folder, isDirectory: true).appendingPathComponent(name)
    }

    func cachedSummary(sha: String) -> PageDocumentSummary? {
        guard let file = file(sha, "summary.json"), let data = try? Data(contentsOf: file) else { return nil }
        guard let summary = try? PageDocumentSummary.parse(data) else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        return summary.documentSha256 == sha.lowercased() ? summary : nil
    }

    /// Fetches the summary, revalidating a cached copy. Nil when unchanged or unavailable.
    func refreshSummary(itemID: String, sha: String, client: APIClient) async throws -> PageDocumentSummary? {
        guard let file = file(sha, "summary.json"), let (data, etag) = try await fetch(itemID: itemID, resource: "", cache: file, limit: Self.maxSummaryBytes, client: client) else { return nil }
        let summary = try PageDocumentSummary.parse(data)
        guard summary.documentSha256 == sha.lowercased() else { throw PageDocumentError.remote("PDF summary is for another document") }
        try store(file, data, etag: etag)
        return summary
    }

    /// The text layer from the cache, or from the server the first time. Nil when the PDF has no
    /// text or the server is out of reach.
    func textLayer(itemID: String, sha: String, client: APIClient?) async -> PageTextLayer? {
        guard let file = file(sha, "text.json") else { return nil }
        if let data = try? Data(contentsOf: file) {
            if let layer = try? PageTextLayer.parse(data), layer.documentSha256 == sha.lowercased() { return layer }
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: Self.etagFile(file))
        }
        guard let client, let (data, etag) = try? await fetch(itemID: itemID, resource: "/text", cache: file, limit: Self.maxTextBytes, client: client),
              let layer = try? PageTextLayer.parse(data), layer.documentSha256 == sha.lowercased() else { return nil }
        try? store(file, data, etag: etag)
        return layer
    }

    private static func etagFile(_ file: URL) -> URL { file.appendingPathExtension("etag") }

    /// 304 and 503 keep what there is. 404 drops the cache.
    private func fetch(itemID: String, resource: String, cache: URL, limit: Int, client: APIClient) async throws -> (Data, String)? {
        var request = client.request(client.url("/api/v1/items/\(itemID)/document\(resource)"))
        request.timeoutInterval = 180
        let etagFile = Self.etagFile(cache)
        if FileManager.default.fileExists(atPath: cache.path), let etag = try? String(contentsOf: etagFile, encoding: .utf8), !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        do {
            let (data, response) = try await client.data(for: request)
            if response.statusCode == 304 { return nil }
            guard data.count <= limit else { throw PageDocumentError.remote("PDF document data exceeds \(limit) bytes") }
            return (data, response.value(forHTTPHeaderField: "ETag") ?? "")
        } catch let error as APIError where error.statusCode == 503 {
            return nil
        } catch let error as APIError where error.statusCode == 404 {
            try? FileManager.default.removeItem(at: cache)
            try? FileManager.default.removeItem(at: etagFile)
            return nil
        }
    }

    private func store(_ file: URL, _ data: Data, etag: String) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        try etag.write(to: Self.etagFile(file), atomically: true, encoding: .utf8)
    }
}

/// Why a document did not open or a page did not draw, with Android's messages.
nonisolated enum PageDocumentError: LocalizedError, Equatable {
    case downloadRequired
    case unsupported(String)
    case corrupt(String)
    case revisionChanged
    case remote(String)

    var errorDescription: String? {
        switch self {
        case .downloadRequired: "Download required before this PDF can be opened."
        case .revisionChanged: "This changed on the server. Retry to reopen the current edition."
        case .unsupported(let message), .corrupt(let message), .remote(let message): message
        }
    }

    /// An unsupported document will not open on a second try either.
    var retryable: Bool {
        if case .unsupported = self { return false }
        return true
    }
}
