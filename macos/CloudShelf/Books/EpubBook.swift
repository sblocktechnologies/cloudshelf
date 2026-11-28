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
    let spine: [String]
    let toc: [TocEntry]
    let language: String?
    let rightToLeft: Bool
    let declaresVertical: Bool
    /// The folder holding the package document; spine paths are archive paths below it.
    let packageDirectory: String

    init(url: URL) throws {
        archive = try ZipArchive(url: url)
        if archive.contains("META-INF/encryption.xml") {
            throw ZipArchive.ZipError.missing("an unencrypted package (this book is encrypted)")
        }
        let container = try XMLTree.parse(archive.read("META-INF/container.xml"))
        guard let opfPath = container.first("rootfile")?.attributes["full-path"] else {
            throw ZipArchive.ZipError.missing("its package document")
        }
        let opf = try XMLTree.parse(archive.read(opfPath))
        let base = (opfPath as NSString).deletingLastPathComponent
        packageDirectory = base

        var manifest: [String: ManifestItem] = [:]
        for node in opf.all("item") {
            guard let id = node.attributes["id"], let href = node.attributes["href"] else { continue }
            manifest[id] = ManifestItem(id: id, href: Self.resolve(href, against: base),
                                        mediaType: node.attributes["media-type"] ?? "",
                                        properties: node.attributes["properties"] ?? "")
        }
        let spineNode = opf.first("spine")
        spine = opf.all("itemref")
            .filter { $0.attributes["linear"] != "no" }
            .compactMap { $0.attributes["idref"].flatMap { manifest[$0]?.href } }
        language = opf.first("language")?.text.trimmingCharacters(in: .whitespacesAndNewlines)
        rightToLeft = spineNode?.attributes["page-progression-direction"] == "rtl"
        declaresVertical = opf.all("meta").contains {
            ($0.attributes["property"] == "rendition:layout-writing-mode" || $0.attributes["name"] == "primary-writing-mode")
                && (($0.attributes["content"] ?? $0.text).contains("vertical"))
        }

        var toc: [TocEntry] = []
        if let nav = manifest.values.first(where: { $0.properties.split(separator: " ").contains("nav") }),
           let tree = try? XMLTree.parse(archive.read(nav.href)) {
            let navBase = (nav.href as NSString).deletingLastPathComponent
            let tocNav = tree.all("nav").first { ($0.attributes["epub:type"] ?? $0.attributes["type"] ?? "").contains("toc") }
                ?? tree.first("nav")
            tocNav?.walk { node, depth in
                guard node.name == "a", let href = node.attributes["href"] else { return }
                let (path, fragment) = Self.split(Self.resolve(href, against: navBase))
                let title = node.allText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty { toc.append(TocEntry(title: title, path: path, fragment: fragment, depth: depth / 2)) }
            }
        }
        if toc.isEmpty, let ncxID = spineNode?.attributes["toc"], let ncx = manifest[ncxID],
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
