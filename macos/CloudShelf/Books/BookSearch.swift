import Foundation

/// How the readers compare words when searching, the same rule as Android's `SearchText.kt` and the
/// page script (`CloudShelfReader.search`): case does not matter, a run of spaces or line breaks is one
/// space, and invisible marks (zero-width spaces and joiners, word joiners, soft hyphens) are ignored.
/// It works on UTF-16 code units, as Kotlin and JavaScript strings do, so a match counted here is the
/// same match the page script counts.
nonisolated enum SearchText {
    /// The characters JavaScript's `\s` matches.
    static func isSpace(_ c: UInt16) -> Bool {
        c == 0x20 || (0x09...0x0D).contains(c) || c == 0xA0 || c == 0x1680 || (0x2000...0x200A).contains(c) ||
            c == 0x2028 || c == 0x2029 || c == 0x202F || c == 0x205F || c == 0x3000 || c == 0xFEFF
    }

    /// Marks that change nothing a reader sees or types.
    static func isIgnorable(_ c: UInt16) -> Bool {
        c == 0x200B || c == 0x200C || c == 0x200D || c == 0x2060 || c == 0x00AD
    }

    /// Lower case for one code unit, kept as it is when its lower case is not one unit (JavaScript's rule).
    static func fold(_ c: UInt16) -> UInt16 {
        if c < 0x80 { return (0x41...0x5A).contains(c) ? c + 32 : c }
        guard !(0xD800...0xDFFF).contains(c), let scalar = Unicode.Scalar(c) else { return c }
        let lower = Array(String(Character(scalar)).lowercased().utf16)
        return lower.count == 1 ? lower[0] : c
    }

    static func foldAll(_ text: [UInt16]) -> [UInt16] { text.map(fold) }

    /// The query as it is matched: folded, spaces collapsed, trimmed.
    static func foldQuery(_ query: String) -> [UInt16] {
        var out: [UInt16] = []
        for c in query.utf16 {
            if isIgnorable(c) { continue }
            if isSpace(c) {
                if let last = out.last, last != 0x20 { out.append(0x20) }
            } else {
                out.append(fold(c))
            }
        }
        while out.last == 0x20 { out.removeLast() }
        return out
    }

    /// Worth searching for: two characters, or one ideograph or kana.
    static func searchable(_ folded: [UInt16]) -> Bool { folded.count >= 2 || folded.count == 1 && folded[0] >= 0x2E80 }

    /// Collapses text for searching: each run of spaces becomes one space and ignorable marks go.
    /// Returns the collapsed text and, for each of its units, where it came from in the source.
    static func collapse(_ source: [UInt16]) -> (text: [UInt16], origin: [Int]) {
        var out: [UInt16] = []
        var origin: [Int] = []
        out.reserveCapacity(source.count)
        origin.reserveCapacity(source.count)
        var lastSpace = false
        for (i, c) in source.enumerated() {
            if isIgnorable(c) { continue }
            if isSpace(c) {
                if !lastSpace { origin.append(i); out.append(0x20); lastSpace = true }
            } else {
                origin.append(i); out.append(c); lastSpace = false
            }
        }
        return (out, origin)
    }

    /// Where `needle` starts in `folded`, left to right without overlaps.
    static func occurrences(_ folded: [UInt16], _ needle: [UInt16], limit: Int = .max) -> [Int] {
        guard !needle.isEmpty, needle.count <= folded.count else { return [] }
        var found: [Int] = []
        let first = needle[0], n = needle.count
        var i = 0
        folded.withUnsafeBufferPointer { hay in
            needle.withUnsafeBufferPointer { pin in
                while i <= hay.count - n && found.count < limit {
                    if hay[i] == first {
                        var j = 1
                        while j < n && hay[i + j] == pin[j] { j += 1 }
                        if j == n { found.append(i); i += n; continue }
                    }
                    i += 1
                }
            }
        }
        return found
    }

    /// The places `query` appears in `text`, as UTF-16 offset ranges into `text`.
    static func matchRanges(_ text: String, _ query: String) -> [Range<Int>] {
        let needle = foldQuery(query)
        guard !needle.isEmpty else { return [] }
        let (collapsed, origin) = collapse(Array(text.utf16))
        return occurrences(foldAll(collapsed), needle).map { at in origin[at]..<(origin[at + needle.count - 1] + 1) }
    }
}

/// One place a search found its words. `occurrence` counts the matches before it in its chapter (or PDF
/// page), which is how the page finds the same one; `chapterMatches` and `offsetFraction` let the page
/// pick the nearest match if the counts ever disagree.
nonisolated struct ReaderSearchHit: Identifiable, Hashable, Sendable {
    /// A chapter of a book, or a page of a PDF.
    let section: Int
    let occurrence: Int
    let chapterMatches: Int
    let offsetFraction: Double
    let snippet: String
    var id: String { "\(section):\(occurrence)" }
}

/// The searchable text of a chapter: what the reader shows inside `<body>`, collapsed as `SearchText`
/// does, with the places a new block (paragraph, heading, line break) starts so a snippet does not run
/// two paragraphs together. A port of Android's `ChapterText`.
nonisolated struct ChapterText: Sendable {
    let display: [UInt16]
    let folded: [UInt16]
    let blocks: [Int]

    init(display: [UInt16], blocks: [Int] = []) {
        self.display = display
        folded = SearchText.foldAll(display)
        self.blocks = blocks
    }

    /// The words around a match, about a line and a half, with "…" where it was cut.
    func snippet(at: Int, length: Int) -> String {
        let ideographic = display.indices.contains(at) && display[at] >= 0x2E80
        let before = ideographic ? 16 : 40, after = ideographic ? 40 : 70
        let start = max(at - before, 0), end = min(at + length + after, display.count)
        var out: [UInt16] = []
        var block = blocks.firstIndex { $0 >= start } ?? blocks.count
        for i in start..<end {
            var startsBlock = false
            while block < blocks.count && blocks[block] <= i {
                if blocks[block] == i { startsBlock = true }
                block += 1
            }
            if startsBlock && !ideographic, let last = out.last, last != 0x20, display[i] != 0x20 { out.append(0x20) }
            out.append(display[i])
        }
        let text = String(decoding: out, as: UTF16.self).trimmingCharacters(in: .whitespaces)
        return (start > 0 ? "…" : "") + text + (end < display.count ? "…" : "")
    }

    private static let skipped: Set<String> = ["script", "style", "noscript", "rt", "rp", "title", "template", "head"]
    private static let blockNames: Set<String> = [
        "p", "div", "br", "h1", "h2", "h3", "h4", "h5", "h6", "li", "dt", "dd", "tr", "td", "th", "blockquote",
        "section", "article", "aside", "header", "footer", "figure", "figcaption", "hr", "pre", "table", "ul", "ol", "dl",
    ]
    private static let entities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{a0}",
        "ensp": "\u{2002}", "emsp": "\u{2003}", "thinsp": "\u{2009}", "zwnj": "\u{200c}", "zwj": "\u{200d}",
        "shy": "\u{ad}", "mdash": "—", "ndash": "–", "hellip": "…", "lsquo": "‘", "rsquo": "’",
        "ldquo": "“", "rdquo": "”", "laquo": "«", "raquo": "»", "middot": "·", "bull": "•",
        "copy": "©", "reg": "®", "trade": "™", "deg": "°", "times": "×", "eacute": "é",
        "egrave": "è", "agrave": "à", "ccedil": "ç", "uuml": "ü", "ouml": "ö", "auml": "ä", "szlig": "ß",
    ]

    /// Reads a chapter's text the way the reader's web view builds it: only `<body>`, without scripts,
    /// styles or ruby readings (`<rt>`), with entities decoded and comments and CDATA dropped.
    static func parse(_ html: String) -> ChapterText {
        let h = Array(html.utf16)
        let n = h.count
        func lower(_ c: UInt16) -> UInt16 { (0x41...0x5A).contains(c) ? c + 32 : c }
        func startsWith(_ s: String, at i: Int, ignoringCase: Bool = false) -> Bool {
            let u = Array(s.utf16)
            guard i + u.count <= n else { return false }
            for k in 0..<u.count where (ignoringCase ? lower(h[i + k]) : h[i + k]) != u[k] { return false }
            return true
        }
        func isNameChar(_ c: UInt16) -> Bool {
            (0x30...0x39).contains(c) || (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c) || c > 0x7F ||
                c == 0x3A || c == 0x2D || c == 0x5F || c == 0x2E
        }
        func isWordChar(_ c: UInt16) -> Bool {
            (0x30...0x39).contains(c) || (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c) || c == 0x5F
        }
        // <body ...>
        var bodyStart = 0
        var i = 0
        while i < n {
            if h[i] == 0x3C, startsWith("<body", at: i, ignoringCase: true),
               i + 5 >= n || !isWordChar(h[i + 5]) {
                if let close = (i..<n).first(where: { h[$0] == 0x3E }) { bodyStart = close + 1 }
                break
            }
            i += 1
        }
        var bodyEnd = n
        var k = n - 6
        while k >= bodyStart {
            if h[k] == 0x3C, startsWith("</body", at: k, ignoringCase: true) { bodyEnd = k; break }
            k -= 1
        }
        var raw: [UInt16] = []
        raw.reserveCapacity(bodyEnd - bodyStart)
        var rawBlocks: [Int] = []
        i = bodyStart
        while i < bodyEnd {
            let c = h[i]
            if c == 0x26 { // &
                if let semi = (i + 1..<min(i + 13, n)).first(where: { h[$0] == 0x3B }), semi >= i + 2,
                   let decoded = decodeEntity(String(decoding: h[(i + 1)..<semi], as: UTF16.self)) {
                    raw.append(contentsOf: decoded.utf16)
                    i = semi + 1
                } else {
                    raw.append(c); i += 1
                }
                continue
            }
            if c != 0x3C { raw.append(c); i += 1; continue }
            if startsWith("<!--", at: i) {
                i = indexOf("-->", in: h, from: i + 4).map { $0 + 3 } ?? bodyEnd
                continue
            }
            if startsWith("<!", at: i) || startsWith("<?", at: i) {
                i = (i..<n).first(where: { h[$0] == 0x3E }).map { $0 + 1 } ?? bodyEnd
                continue
            }
            let closing = i + 1 < n && h[i + 1] == 0x2F
            var nameEnd = i + (closing ? 2 : 1)
            while nameEnd < bodyEnd && isNameChar(h[nameEnd]) { nameEnd += 1 }
            var name = String(decoding: h[(i + (closing ? 2 : 1))..<min(nameEnd, n)], as: UTF16.self)
            if let colon = name.firstIndex(of: ":") { name = String(name[name.index(after: colon)...]) }
            name = name.lowercased()
            if name.isEmpty { raw.append(c); i += 1; continue }
            let end = tagEnd(h, from: nameEnd, limit: bodyEnd)
            let selfClosing = end > 0 && h[end - 1] == 0x2F
            i = end + 1
            if blockNames.contains(name) { rawBlocks.append(raw.count) }
            if !closing && !selfClosing && skipped.contains(name) {
                i = closingTag(name, in: h, from: i) ?? bodyEnd
            }
        }
        let (display, origin) = SearchText.collapse(raw)
        var blocks: [Int] = []
        var cursor = 0
        for rawAt in rawBlocks {
            while cursor < origin.count && origin[cursor] < rawAt { cursor += 1 }
            blocks.append(cursor)
        }
        return ChapterText(display: display, blocks: blocks)
    }

    private static func indexOf(_ s: String, in h: [UInt16], from: Int) -> Int? {
        let u = Array(s.utf16)
        guard u.count <= h.count else { return nil }
        var i = max(from, 0)
        while i + u.count <= h.count {
            if h[i] == u[0] && Array(h[i..<(i + u.count)]) == u { return i }
            i += 1
        }
        return nil
    }

    /// The index just past `</name>` (or `</prefix:name>`, any case, spaces before `>`).
    private static func closingTag(_ name: String, in h: [UInt16], from: Int) -> Int? {
        let target = Array(name.utf16)
        var i = from
        while i + 2 < h.count {
            if h[i] == 0x3C && h[i + 1] == 0x2F {
                var j = i + 2
                var word: [UInt16] = []
                while j < h.count, (0x30...0x39).contains(h[j]) || (0x41...0x5A).contains(h[j]) || (0x61...0x7A).contains(h[j]) || h[j] == 0x5F || h[j] == 0x3A {
                    word.append((0x41...0x5A).contains(h[j]) ? h[j] + 32 : h[j]); j += 1
                }
                if let colon = word.lastIndex(of: 0x3A) { word = Array(word[(colon + 1)...]) }
                if word == target {
                    while j < h.count && SearchText.isSpace(h[j]) { j += 1 }
                    if j < h.count && h[j] == 0x3E { return j + 1 }
                }
            }
            i += 1
        }
        return nil
    }

    private static func tagEnd(_ h: [UInt16], from: Int, limit: Int) -> Int {
        var quote: UInt16 = 0
        var i = from
        while i < limit {
            let c = h[i]
            if quote != 0 { if c == quote { quote = 0 } }
            else if c == 0x22 || c == 0x27 { quote = c }
            else if c == 0x3E { return i }
            i += 1
        }
        return limit - 1
    }

    private static func decodeEntity(_ name: String) -> String? {
        if name.hasPrefix("#") {
            let code = name.hasPrefix("#x") || name.hasPrefix("#X") ? Int(name.dropFirst(2), radix: 16) : Int(name.dropFirst())
            guard let code, (1...0x10FFFF).contains(code), let scalar = Unicode.Scalar(code) else { return nil }
            return String(Character(scalar))
        }
        return entities[name] ?? entities[name.lowercased()]
    }
}

/// Searches a whole book on this Mac, chapter by chapter, keeping each chapter's text once read. Run
/// `hits` off the main thread; it reads the archive.
nonisolated final class BookSearchIndex: @unchecked Sendable {
    static let maxHits = 500
    let book: EpubBook
    private var texts: [Int: ChapterText] = [:]
    private let lock = NSLock()

    init(book: EpubBook) { self.book = book }

    func chapter(_ index: Int) -> ChapterText? {
        lock.lock()
        if let text = texts[index] { lock.unlock(); return text }
        lock.unlock()
        guard book.spine.indices.contains(index), let data = try? book.archive.read(book.spine[index]) else { return nil }
        let text = ChapterText.parse(String(decoding: data, as: UTF8.self))
        lock.lock(); texts[index] = text; lock.unlock()
        return text
    }

    /// One chapter's hits, at most `limit`.
    func hits(chapter index: Int, needle: [UInt16], limit: Int) -> [ReaderSearchHit] {
        guard limit > 0, let text = chapter(index) else { return [] }
        let found = SearchText.occurrences(text.folded, needle)
        return found.prefix(limit).enumerated().map { occurrence, at in
            ReaderSearchHit(section: index, occurrence: occurrence, chapterMatches: found.count,
                            offsetFraction: Double(at) / Double(max(text.folded.count, 1)),
                            snippet: text.snippet(at: at, length: needle.count))
        }
    }
}

/// Whole-book page numbers and the slider, a port of Android's `BookProgress.kt`. The reader lays out
/// one chapter at a time, so chapters laid out at this layout count their real pages and the others are
/// estimated from their text length at the measured chapters' text per page.
nonisolated enum BookPages {
    /// A chapter's weight: the characters of its text that are not space, at least 1.
    static func weight(html: String) -> Int {
        var text = html.replacing(/(?is)<(script|style|head)\b[^>]*>.*?<\/\1\s*>/) { _ in " " }
        text = text.replacing(/<[^>]*>/) { _ in " " }
        // Counted in UTF-16 units, as Kotlin counts characters, so every device weighs a chapter alike.
        return max(text.unicodeScalars.reduce(0) { $0 + ($1.properties.isWhitespace || (0x1C...0x1F).contains($1.value) ? 0 : $1.utf16.count) }, 1)
    }

    /// Approximate whole-book position, 0 to 1.
    static func progress(weights: [Int], chapter: Int, fraction: Double) -> Double {
        guard !weights.isEmpty else { return 0 }
        let index = min(max(chapter, 0), weights.count - 1)
        let safe = weights.map { Double(max($0, 1)) }
        let f = fraction.isFinite ? min(max(fraction, 0), 1) : 0
        return (safe.prefix(index).reduce(0, +) + safe[index] * f) / safe.reduce(0, +)
    }

    static func pagesBefore(weights: [Int], measured: [Int: Int], chapter: Int) -> Int {
        let safe = weights.map { max($0, 1) }
        let known = measured.filter { safe.indices.contains($0.key) && $0.value > 0 }
        // Only chapters that fill more than a page say how much text a page holds: a cover or title page
        // is one page with almost no text, and would make every other chapter thousands of pages long.
        let full = known.filter { $0.value > 1 }
        let pages = full.values.reduce(0, +)
        let textPerPage: Double? = pages == 0 ? nil : Double(full.keys.reduce(0) { $0 + safe[$1] }) / Double(pages)
        return (0..<min(max(chapter, 0), safe.count)).reduce(0) { total, index in
            total + (known[index] ?? textPerPage.map { max(Int((Double(safe[index]) / $0).rounded()), 1) } ?? 1)
        }
    }

    static func pageCount(weights: [Int], measured: [Int: Int]) -> Int {
        max(pagesBefore(weights: weights, measured: measured, chapter: weights.count), 1)
    }

    static func pagesIn(weights: [Int], measured: [Int: Int], chapter: Int) -> Int {
        pagesBefore(weights: weights, measured: measured, chapter: chapter + 1) - pagesBefore(weights: weights, measured: measured, chapter: chapter)
    }

    /// Where whole-book page `page` (from 0) is: its chapter and its page inside the chapter.
    static func position(weights: [Int], measured: [Int: Int], page: Int) -> (chapter: Int, page: Int, pages: Int) {
        guard !weights.isEmpty else { return (0, 0, 1) }
        var before = 0
        for chapter in weights.indices {
            let count = max(pagesIn(weights: weights, measured: measured, chapter: chapter), 1)
            if page < before + count || chapter == weights.count - 1 {
                return (chapter, min(max(page - before, 0), count - 1), count)
            }
            before += count
        }
        return (weights.count - 1, 0, 1)
    }

    /// A chapter fraction made safe: 0 to 1, and 0 for a value that is not finite (`finitePageFraction`).
    static func finiteFraction(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : 0
    }

    /// The page a bookmark fraction points at (`pageIndexForFraction`). Android multiplies in 32-bit
    /// Float and rounds a half up, so this does too: both must pick the same page for a synced fraction.
    static func pageIndex(forFraction fraction: Double, lastPage: Int) -> Int {
        let scaled = Float(finiteFraction(fraction)) * Float(max(lastPage, 0))
        return Int((Double(scaled) + 0.5).rounded(.down))
    }

    /// The bookmark to keep once a page settles (`settledPageFraction`): the old one while it still points
    /// at this page, so repeated reflows (theme, font, margins) don't each round it to a page and walk it
    /// away from where the reader was. A new fraction is divided in 32-bit Float and then widened, so the
    /// value an iOS device syncs equals the one Android writes for the same page.
    static func settledFraction(bookmark: Double, pageIndex: Int, lastPage: Int) -> Double {
        if lastPage > 0 && self.pageIndex(forFraction: bookmark, lastPage: lastPage) == pageIndex {
            return finiteFraction(bookmark)
        }
        if lastPage == 0 { return 0 }
        return finiteFraction(Double(Float(pageIndex) / Float(lastPage)))
    }

    /// Where whole-book page `page` (from 0) is: its chapter and how far into it (`bookPagePosition`), the
    /// inverse of the page numbers. Pages past the end land on the last page. The fraction is divided in
    /// 32-bit Float and then widened, as Android computes it.
    static func pagePosition(weights: [Int], measured: [Int: Int], page: Int) -> (chapter: Int, fraction: Double) {
        guard !weights.isEmpty else { return (0, 0) }
        var before = 0
        for chapter in weights.indices {
            let count = max(pagesIn(weights: weights, measured: measured, chapter: chapter), 1)
            if page < before + count || chapter == weights.count - 1 {
                let within = min(max(page - before, 0), count - 1)
                return (chapter, count <= 1 ? 0 : Double(Float(within) / Float(count - 1)))
            }
            before += count
        }
        return (weights.count - 1, 1)
    }

    /// The chapter fraction a page inside a chapter stands for, as Android writes it: the page over the
    /// chapter's last page, so the last page of ten is 1. The reader restores `round(fraction × lastPage)`.
    static func fraction(page: Int, of pages: Int) -> Double { pages <= 1 ? 0 : Double(page) / Double(pages - 1) }

    /// A fraction as it goes into a sync record. Android holds it as a 32-bit float and writes that float's
    /// shortest decimal form, so the same page gives the same number from every device.
    static func wireFraction(_ fraction: Double) -> Double {
        let value = Float(finiteFraction(fraction))
        return Double(value.description) ?? Double(value)
    }
}
