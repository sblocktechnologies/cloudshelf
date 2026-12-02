import Foundation
import SwiftUI

/// What the server knows about a PDF besides its pages, from `/api/v1/items/{id}/document`.
/// The Mac reads pages, the outline and text with PDFKit; it needs this only to know whether a
/// text edition can be had.
nonisolated struct PDFDocumentSummary: Decodable, Sendable {
    nonisolated struct OutlineItem: Decodable, Hashable, Sendable {
        let title: String
        /// Zero-based page.
        let page: Int
        let level: Int
    }

    nonisolated struct Text: Decodable, Sendable {
        let available: Bool
        /// A reflowable text edition can be built.
        let edition: Bool
    }

    let version: Int
    let documentSha256: String
    let pageCount: Int
    let outline: [OutlineItem]
    let text: Text
}

/// Ties a PDF's text edition to its pages. The server stores it inside the edition as
/// `OEBPS/cloudshelf-pages.json`: for each chapter, the PDF pages it holds and how far into the
/// chapter's text each page starts. With it the text reader can say which PDF page it is on, and
/// open at one, without parsing a chapter. The maths matches Android's `PdfPageMap`.
nonisolated struct PDFPageMap: Equatable, Sendable {
    static let path = "OEBPS/cloudshelf-pages.json"

    /// `starts` has one entry per page from `firstPage` to `lastPage`: the fraction of the chapter before it.
    nonisolated struct Chapter: Equatable, Sendable {
        let firstPage: Int
        let lastPage: Int
        let starts: [Double]
    }

    nonisolated struct Position: Equatable, Sendable {
        let chapter: Int
        let fraction: Double
    }

    let pageCount: Int
    let chapters: [Chapter]

    nonisolated private struct Wire: Decodable {
        nonisolated struct Chapter: Decodable {
            let firstPage: Int
            let lastPage: Int
            let starts: [Double]
        }
        let version: Int
        let pageCount: Int
        let chapters: [Chapter]
    }

    /// Parses the map, or returns nil when it does not describe `expectedChapters` chapters in page order.
    init?(data: Data, expectedChapters: Int) {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data),
              wire.version == 1, wire.pageCount > 0, wire.chapters.count == expectedChapters else { return nil }
        var next = 0
        var chapters: [Chapter] = []
        for chapter in wire.chapters {
            guard chapter.firstPage == next, chapter.lastPage >= chapter.firstPage, chapter.lastPage < wire.pageCount,
                  chapter.starts.count == chapter.lastPage - chapter.firstPage + 1 else { return nil }
            next = chapter.lastPage + 1
            chapters.append(Chapter(firstPage: chapter.firstPage, lastPage: chapter.lastPage,
                                    starts: chapter.starts.map { min(max($0, 0), 1) }))
        }
        guard next == wire.pageCount else { return nil }
        pageCount = wire.pageCount
        self.chapters = chapters
    }

    /// The zero-based PDF page shown at `fraction` of chapter `chapter`.
    func page(chapter: Int, fraction: Double) -> Int {
        guard !chapters.isEmpty else { return 0 }
        let entry = chapters[min(max(chapter, 0), chapters.count - 1)]
        let position = fraction.isFinite ? min(max(fraction, 0), 1) : 0
        // The last page whose text starts at or before the position. A tiny allowance keeps a
        // bookmark that sits exactly on a page start from rounding down to the page before.
        let within = max(entry.starts.lastIndex { $0 <= position + 0.0005 } ?? 0, 0)
        return min(max(entry.firstPage + within, entry.firstPage), entry.lastPage)
    }

    /// Where PDF page `page` starts in the text edition.
    func position(of page: Int) -> Position {
        guard !chapters.isEmpty else { return Position(chapter: 0, fraction: 0) }
        let target = min(max(page, 0), max(pageCount - 1, 0))
        let index = chapters.firstIndex { ($0.firstPage...$0.lastPage).contains(target) }
            ?? max(chapters.lastIndex { $0.firstPage <= target } ?? 0, 0)
        let entry = chapters[index]
        let offset = target - entry.firstPage
        let start = entry.starts.indices.contains(offset) ? entry.starts[offset] : 0
        return Position(chapter: index, fraction: min(max(start, 0), 1))
    }
}

/// How a PDF is shown: its pages as printed, or its text reflowed like an EPUB.
/// It is the reader's Reading layout setting, as on Android: Original pages or Reflowed text.
enum PDFViewChoice: String, CaseIterable, Identifiable {
    case pages = "Pages", text = "Text"
    var id: String { rawValue }

    var label: String {
        switch self {
        case .pages: "Original Pages"
        case .text: "Reflowed Text"
        }
    }
}

/// The Reading layout choice in a PDF reader's display menu. Both views show it; the reader leaves it
/// out where the server offers no text edition.
struct ReadingLayoutPicker: View {
    @Binding var choice: PDFViewChoice

    var body: some View {
        Picker("Reading Layout", selection: $choice) {
            ForEach(PDFViewChoice.allCases) { Text($0.label).tag($0) }
        }
    }
}

/// Why a PDF's text edition could not be fetched, in Android's words (`PdfDocumentStore.textEdition`).
nonisolated enum PDFTextEditionError: LocalizedError, Equatable {
    case noText, serverCannotRead, status(Int), tooLarge

    init(status: Int) {
        switch status {
        case 404: self = .noText
        case 503: self = .serverCannotRead
        default: self = .status(status)
        }
    }

    var errorDescription: String? {
        switch self {
        case .noText: "This PDF has no text to reflow."
        case .serverCannotRead: "The server cannot read PDF text yet."
        case .status(let code): "Text view request failed with HTTP \(code)"
        case .tooLarge: "Text edition is too large"
        }
    }
}

/// A PDF's text edition, cached by the PDF's SHA-256 beside the other downloaded books so the
/// text view opens offline after the first fetch.
nonisolated enum PDFTextEdition {
    /// Android's `MAX_EDITION_BYTES`.
    static let maxBytes: Int64 = 256 << 20

    static func cacheURL(sha: String) -> URL {
        folder.appendingPathComponent(sha.lowercased()).appendingPathExtension("epub")
    }

    /// On iOS the system may empty Caches at any time, so the editions live in the app's data
    /// folder, as Android keeps them in its files folder. They can be fetched again, so they stay
    /// out of device backups.
    static var folder: URL {
        #if os(iOS)
        var folder = ServerConfig.directory.appendingPathComponent("pdf-text", isDirectory: true)
        if !FileManager.default.fileExists(atPath: folder.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
        }
        return folder
        #else
        return Downloads.cacheRoot.appendingPathComponent("pdf-text", isDirectory: true)
        #endif
    }

    static func cached(sha: String) -> URL? {
        let url = cacheURL(sha: sha)
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        return size > 0 ? url : nil
    }

    /// Drops the cached edition: the server no longer offers this PDF as text.
    static func remove(sha: String) { try? FileManager.default.removeItem(at: cacheURL(sha: sha)) }

    /// Returns the cached edition, downloading it the first time. The server builds it on the
    /// first request for a PDF, which can take a while for a long book, hence the long timeout.
    /// `progress` gets the bytes received so far. More than `maxBytes` is refused.
    static func file(itemID: String, sha: String, client: APIClient, progress: (@Sendable (Int64) -> Void)? = nil) async throws -> URL {
        if let cached = cached(sha: sha) { return cached }
        var request = client.request(client.url("/api/v1/items/\(itemID)/document/text-edition"))
        request.timeoutInterval = 600
        let (bytes, response) = try await client.session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else { throw PDFTextEditionError(status: http.statusCode) }
        guard http.expectedContentLength <= maxBytes else { throw PDFTextEditionError.tooLarge }
        var data = Data()
        if http.expectedContentLength > 0 { data.reserveCapacity(Int(http.expectedContentLength)) }
        var reported = 0
        for try await byte in bytes {
            data.append(byte)
            guard data.count <= maxBytes else { throw PDFTextEditionError.tooLarge }
            if data.count - reported >= 64 << 10 {
                reported = data.count
                progress?(Int64(reported))
            }
        }
        progress?(Int64(data.count))
        // Only a real EPUB is kept: it must open as a ZIP that holds the page map.
        guard (try? ZipArchive(data: data).contains(PDFPageMap.path)) == true else { throw URLError(.cannotParseResponse) }
        let target = cacheURL(sha: sha)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: target, options: .atomic)
        return target
    }
}

/// What the text reader needs to treat an EPUB as a PDF's text edition: places are PDF pages.
struct PDFTextBinding {
    let map: PDFPageMap
    /// The PDF page to open at, handed over by the pages view; nil opens at the synced page.
    let startPage: Int?
    /// Called with the PDF page being read whenever it changes.
    let pageChanged: (Int) -> Void
    /// The Reading layout setting, so the text view's display menu can switch back to the pages.
    var readingLayout: Binding<PDFViewChoice>? = nil
}
