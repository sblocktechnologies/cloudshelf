import Foundation

/// Serves pages of verified offline CBZs through the normal image loader as
/// `cloudshelf-cbz://{documentSha256}/{page}`, so the reader draws local and streamed pages the same way.
nonisolated final class LocalComicArchives: @unchecked Sendable {
    static let shared = LocalComicArchives()
    static let scheme = "cloudshelf-cbz"

    private let lock = NSLock()
    private var open: [String: (archive: ZipArchive, names: [String])] = [:]

    /// Opens a local CBZ and returns its pages in the server's manifest order.
    func register(sha: String, url: URL) throws -> [ComicPage] {
        let archive = try ZipArchive(url: url)
        let names = Self.pageNames(Array(archive.entries.keys))
        guard !names.isEmpty else { throw ZipArchive.ZipError.missing("image pages") }
        lock.withLock { open[sha.lowercased()] = (archive, names) }
        return names.enumerated().map { index, name in
            ComicPage(number: index, name: name, mediaType: Self.mediaType(name) ?? "application/octet-stream",
                      size: Int64(archive.entries[name]?.size ?? 0), url: Self.url(sha: sha, page: index))
        }
    }

    func close(sha: String) {
        lock.withLock { _ = open.removeValue(forKey: sha.lowercased()) }
    }

    static func url(sha: String, page: Int) -> URL {
        URL(string: "\(scheme)://\(sha.lowercased())/\(page)")!
    }

    func data(for url: URL) throws -> Data {
        guard let sha = url.host, let page = Int(url.lastPathComponent),
              let entry = lock.withLock({ open[sha] }), entry.names.indices.contains(page) else {
            throw URLError(.fileDoesNotExist)
        }
        return try entry.archive.read(entry.names[page])
    }

    /// Image entries sorted exactly as the server's `validatedComicEntries`: by lower-cased name in
    /// UTF-8 byte order, ties broken by the original name. Directories and other files are skipped.
    static func pageNames(_ names: [String]) -> [String] {
        names.filter { !$0.hasSuffix("/") && mediaType($0) != nil }.sorted { a, b in
            let la = Array(a.lowercased().utf8), lb = Array(b.lowercased().utf8)
            if la != lb { return la.lexicographicallyPrecedes(lb) }
            return Array(a.utf8).lexicographicallyPrecedes(Array(b.utf8))
        }
    }

    /// The server's comicPageMIME, keyed on the extension after the last dot of the last path element.
    static func mediaType(_ name: String) -> String? {
        let base = name.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? name
        guard let dot = base.lastIndex(of: ".") else { return nil }
        switch base[dot...].lowercased() {
        case ".jpg", ".jpeg": return "image/jpeg"
        case ".png": return "image/png"
        case ".webp": return "image/webp"
        case ".gif": return "image/gif"
        default: return nil
        }
    }
}
