import Foundation

/// An unencrypted EPUB read through ZipArchive. Paths are archive paths, never filesystem paths.
nonisolated final class EpubBook: @unchecked Sendable {
    nonisolated struct ManifestItem: Sendable {
        let id: String
        let href: String
        let mediaType: String
        let properties: String
    }

    nonisolated struct TocEntry: Hashable, Sendable {
        let title: String
        let path: String
        let fragment: String?
        let depth: Int
    }

    let archive: ZipArchive
    /// Android's chapter list (`EpubArchive.chapters`): every spine `itemref`, in order and including
    /// `linear="no"`, whose manifest item is XHTML or HTML. A chapter's index is the synced `page` of a
    /// book's place, so this list must be the same on every device.
    let chapters: [EpubChapter]
    /// The archive paths of `chapters`.
    let spine: [String]
    let toc: [TocEntry]
    let language: String?
    let rightToLeft: Bool
    let declaresVertical: Bool
    /// What the publication says about its layout: language, writing mode, page direction.
    let layoutHints: EpubLayoutHints
    /// The folder holding the package document; spine paths are archive paths below it.
    let packageDirectory: String
    private let mediaTypes: [String: String]

    init(url: URL) throws {
        let archive = try ZipArchive(url: url)
        self.archive = archive
        guard archive.entries.count <= 20_000 else { throw EpubError("This EPUB contains too many files") }
        if archive.contains("META-INF/encryption.xml") { throw EpubError("Encrypted EPUBs are not supported") }
        let container = try XMLTree.parseSafely(Self.read(archive, "META-INF/container.xml", limit: 1_048_576))
        guard let root = container.first("rootfile") else { throw EpubError("EPUB package is missing") }
        guard let opfPath = Self.resolvePath(base: "", href: root.attributes["full-path"] ?? "") else {
            throw EpubError("Invalid EPUB package path")
        }
        let opf = try XMLTree.parseSafely(Self.read(archive, opfPath, limit: 2_097_152))
        let base = (opfPath as NSString).deletingLastPathComponent
        packageDirectory = base

        var manifest: [String: ManifestItem] = [:]
        var mediaTypes: [String: String] = [:]
        var stylesheets: [String] = []
        var navPath: String?
        for node in opf.all("item") {
            guard let path = Self.resolvePath(base: opfPath, href: node.attributes["href"] ?? "") else { continue }
            let id = node.attributes["id"] ?? ""
            let mediaType = node.attributes["media-type"] ?? ""
            let properties = node.attributes["properties"] ?? ""
            manifest[id] = ManifestItem(id: id, href: path, mediaType: mediaType, properties: properties)
            if mediaTypes[path] == nil, mediaType == "text/css" { stylesheets.append(path) }
            mediaTypes[path] = mediaType
            if properties.split(separator: " ", omittingEmptySubsequences: false).contains("nav") { navPath = path }
        }
        self.mediaTypes = mediaTypes

        // Chapter names come from the EPUB 3 navigation document only, the first title for a file.
        var labels: [String: String] = [:]
        let navTree = navPath.flatMap { path in try? XMLTree.parseSafely(Self.read(archive, path, limit: 2_097_152)) }
        if let navPath, let navTree {
            for link in navTree.all("a") {
                guard let path = Self.resolvePath(base: navPath, href: link.attributes["href"] ?? "") else { continue }
                let title = link.allText.trimmingCharacters(in: .whitespacesAndNewlines).replacing(/\s+/, with: " ")
                if !title.isEmpty, labels[path] == nil { labels[path] = String(title.prefix(200)) }
            }
        }

        guard let spineNode = opf.first("spine") else { throw EpubError("EPUB package spine is missing") }
        chapters = spineNode.all("itemref").compactMap { ref in
            guard let path = manifest[ref.attributes["idref"] ?? ""]?.href,
                  ["application/xhtml+xml", "text/html"].contains(mediaTypes[path] ?? "") else { return nil }
            if let title = labels[path] { return EpubChapter(path: path, title: title, named: true) }
            let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            return EpubChapter(path: path, title: name.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " "))
        }
        guard !chapters.isEmpty else { throw EpubError("This EPUB has no readable chapters") }
        spine = chapters.map(\.path)

        let trimmedLanguage = opf.first("language")?.allText.trimmingCharacters(in: .whitespacesAndNewlines)
        language = trimmedLanguage.flatMap { $0.isEmpty ? nil : String($0.prefix(100)) }
        let progression: PageProgression? = switch (spineNode.attributes["page-progression-direction"] ?? "").lowercased() {
        case "ltr": .ltr
        case "rtl": .rtl
        default: nil
        }
        rightToLeft = progression == .rtl
        declaresVertical = opf.all("meta").contains {
            ($0.attributes["property"] == "rendition:layout-writing-mode" || $0.attributes["name"] == "primary-writing-mode")
                && (($0.attributes["content"] ?? $0.text).contains("vertical"))
        }
        // The writing mode is what the stylesheets and the first chapters declare, when they agree.
        var sources: [String] = []
        for path in stylesheets.prefix(64) {
            if let data = try? Self.read(archive, path, limit: 1_048_576) { sources.append(String(decoding: data, as: UTF8.self)) }
        }
        for chapter in chapters.prefix(64) {
            if let data = try? Self.read(archive, chapter.path, limit: 2_097_152) { sources.append(String(decoding: data, as: UTF8.self)) }
        }
        let declared = Set(sources.compactMap(ResolvedReaderLayout.declaredWritingMode))
        layoutHints = EpubLayoutHints(language: language, writingMode: declared.count == 1 ? declared.first : nil, pageProgression: progression)

        // The Mac's nested contents list, with fragments. Chapter names above do not use it.
        var toc: [TocEntry] = []
        if let navPath, let tree = navTree {
            let navBase = (navPath as NSString).deletingLastPathComponent
            let tocNav = tree.all("nav").first { ($0.attributes["epub:type"] ?? $0.attributes["type"] ?? "").contains("toc") }
                ?? tree.first("nav")
            tocNav?.walk { node, depth in
                guard node.name == "a", let href = node.attributes["href"] else { return }
                let (path, fragment) = Self.split(Self.resolve(href, against: navBase))
                let title = node.allText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty { toc.append(TocEntry(title: title, path: path, fragment: fragment, depth: depth / 2)) }
            }
        }
        if toc.isEmpty, let ncxID = spineNode.attributes["toc"], let ncx = manifest[ncxID],
           let tree = try? XMLTree.parse(archive.read(ncx.href)) {
            let ncxBase = (ncx.href as NSString).deletingLastPathComponent
            tree.walk { node, depth in
                guard node.name == "navPoint", let src = node.first("content")?.attributes["src"] else { return }
                let (path, fragment) = Self.split(Self.resolve(src, against: ncxBase))
                let title = node.first("text")?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !title.isEmpty { toc.append(TocEntry(title: title, path: path, fragment: fragment, depth: depth / 2)) }
            }
        }
        self.toc = toc
    }

    /// One resource of the book, by archive path, with Android's path and size checks.
    func read(_ path: String, limit: Int = 16 * 1024 * 1024) throws -> Data {
        try Self.read(archive, path, limit: limit)
    }

    private static func read(_ archive: ZipArchive, _ path: String, limit: Int) throws -> Data {
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.hasPrefix("/"), !path.contains("\\"), !path.unicodeScalars.contains(where: isControl),
              !segments.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { throw EpubError("Invalid EPUB resource path") }
        guard let entry = archive.entries[path] else { throw EpubError("Missing EPUB resource") }
        guard !path.hasSuffix("/"), entry.size <= limit else { throw EpubError("EPUB resource is too large") }
        return try archive.read(path)
    }

    /// The media type a resource is served with: the manifest's, else by extension (`EpubArchive.mediaType`).
    func mediaType(_ path: String) -> String {
        if let listed = mediaTypes[path] { return listed }
        switch (path as NSString).pathExtension.lowercased() {
        case "css": return "text/css"
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "svg": return "image/svg+xml"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        default: return "application/octet-stream"
        }
    }

    /// The label shown for a chapter in the strip, search results and the selection card.
    func chapterLabel(_ index: Int) -> String {
        chapters.indices.contains(index) ? chapters[index].label(index) : "Chapter \(index + 1)"
    }

    private static func isControl(_ scalar: Unicode.Scalar) -> Bool { scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value) }

    /// Resolves a reference inside the book against the file that holds it (`resolveEpubPath`). Absolute
    /// and network references, backslashes, control characters and paths that climb above the archive
    /// root are refused. The fragment and query are dropped.
    static func resolvePath(base: String, href: String) -> String? {
        // What Java's URI parser, which Android uses, refuses outright.
        let illegal: Set<Character> = [" ", "\"", "<", ">", "\\", "^", "`", "{", "|", "}"]
        guard !href.contains(where: { illegal.contains($0) }), !href.unicodeScalars.contains(where: { isControl($0) || $0.properties.isWhitespace }) else { return nil }
        var rest = Substring(href)
        if let hash = rest.firstIndex(of: "#") { rest = rest[..<hash] }
        // A scheme makes the reference absolute.
        if let colon = rest.firstIndex(of: ":"), let first = rest.first, first.isLetter, first.isASCII,
           rest[..<colon].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+.-".contains($0)) }),
           !rest[..<colon].contains("/") {
            return nil
        }
        if rest.hasPrefix("/") { return nil }
        if let query = rest.firstIndex(of: "?") { rest = rest[..<query] }
        // A percent sign must start a two-digit escape.
        var index = rest.startIndex
        while let percent = rest[index...].firstIndex(of: "%") {
            let digits = rest[rest.index(after: percent)...].prefix(2)
            guard digits.count == 2, digits.allSatisfy(\.isHexDigit) else { return nil }
            index = rest.index(after: percent)
        }
        guard let decoded = String(rest).removingPercentEncoding else { return nil }
        guard !decoded.contains("\\"), !decoded.unicodeScalars.contains(where: isControl) else { return nil }
        let folder = base.lastIndex(of: "/").map { String(base[..<$0]) } ?? ""
        let joined = decoded.isEmpty ? base : (folder.isEmpty ? decoded : folder + "/" + decoded)
        var parts: [Substring] = []
        for part in joined.split(separator: "/", omittingEmptySubsequences: false) {
            switch part {
            case "", ".": continue
            case "..":
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            default: parts.append(part)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    /// Japanese with right-to-left progression and no other declaration reads as vertical text,
    /// matching the Android reader's Book default rule.
    var prefersVertical: Bool {
        declaresVertical || (rightToLeft && (language?.hasPrefix("ja") ?? false))
    }

    func chapterIndex(for path: String) -> Int? { spine.firstIndex(of: path) }

    /// Spine index for a narration chapter href, which may be an archive path or relative to the package.
    func chapterIndex(forNarrationHref href: String) -> Int? {
        chapterIndex(for: href) ?? chapterIndex(for: Self.resolve(href, against: packageDirectory))
    }

    static func resolve(_ href: String, against base: String) -> String {
        let decoded = href.removingPercentEncoding ?? href
        let joined = base.isEmpty ? decoded : base + "/" + decoded
        var parts: [Substring] = []
        for part in joined.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return parts.joined(separator: "/")
    }

    static func split(_ path: String) -> (String, String?) {
        guard let hash = path.firstIndex(of: "#") else { return (path, nil) }
        return (String(path[..<hash]), String(path[path.index(after: hash)...]))
    }
}

/// One chapter of the book (`EpubChapter`). `named` is true when `title` comes from the publication's
/// table of contents.
nonisolated struct EpubChapter: Hashable, Sendable {
    let path: String
    let title: String
    var named = false

    /// Spine position is not a chapter number: covers and front matter are spine items too.
    func label(_ index: Int) -> String { named ? title : "Chapter \(index + 1)" }
}

/// A book that cannot be read, with Android's wording.
nonisolated struct EpubError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// A small DOM built with XMLParser. External entities are never resolved.
nonisolated final class XMLTree: @unchecked Sendable {
    let name: String
    let attributes: [String: String]
    var children: [XMLTree] = []
    var text = ""

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    static func parse(_ data: Data) throws -> XMLTree {
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.delegate = builder
        guard parser.parse() else { throw parser.parserError ?? ZipArchive.ZipError.malformed }
        return builder.root
    }

    /// Parses publication XML the way Android does: UTF-8, a byte order mark dropped, one plain document
    /// type with no internal subset removed, and any other DTD or entity declaration refused.
    static func parseSafely(_ data: Data) throws -> XMLTree {
        var text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let plainDoctype = /(?i)<!DOCTYPE\s+[A-Za-z][\w.-]*(\s+(PUBLIC\s+("[^"]*"|'[^']*')|SYSTEM)(\s+("[^"]*"|'[^']*'))?)?\s*>/
        if let range = text.firstRange(of: plainDoctype) { text.removeSubrange(range) }
        guard text.firstRange(of: /(?i)<!\s*(DOCTYPE|ENTITY)/) == nil else { throw EpubError("EPUB XML declarations are not supported") }
        return try parse(Data(text.utf8))
    }

    /// Local name without a namespace prefix, so `dc:language` matches `language`.
    var localName: String { name.split(separator: ":").last.map(String.init) ?? name }

    var allText: String { text + children.map(\.allText).joined() }

    func first(_ local: String) -> XMLTree? {
        for child in children {
            if child.localName == local { return child }
            if let found = child.first(local) { return found }
        }
        return nil
    }

    func all(_ local: String) -> [XMLTree] {
        var result: [XMLTree] = []
        walk { node, _ in if node.localName == local { result.append(node) } }
        return result
    }

    func walk(depth: Int = 0, _ visit: (XMLTree, Int) -> Void) {
        for child in children {
            visit(child, depth)
            child.walk(depth: depth + 1, visit)
        }
    }

    nonisolated private final class Builder: NSObject, XMLParserDelegate {
        let root = XMLTree(name: "#document", attributes: [:])
        private var stack: [XMLTree] = []

        override init() {
            super.init()
            stack = [root]
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let node = XMLTree(name: elementName, attributes: attributeDict)
            stack.last?.children.append(node)
            stack.append(node)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if stack.count > 1 { stack.removeLast() }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            stack.last?.text += string
        }
    }
}
