import Foundation
import PDFKit
import Testing
@testable import CloudShelf

struct PDFPageMapTests {
    private func parse(_ json: String, chapters: Int) -> PDFPageMap? {
        PDFPageMap(data: Data(json.utf8), expectedChapters: chapters)
    }

    private let sample = """
    {"version":1,"documentSha256":"aa","pageCount":6,"chapters":[
      {"href":"text/c0001.xhtml","firstPage":0,"lastPage":1,"starts":[0,0.5]},
      {"href":"text/c0002.xhtml","firstPage":2,"lastPage":5,"starts":[0,0.25,0.5,0.9]}]}
    """

    @Test func turnsAChapterPositionIntoAPDFPage() throws {
        let map = try #require(parse(sample, chapters: 2))
        #expect(map.page(chapter: 0, fraction: 0) == 0)
        #expect(map.page(chapter: 0, fraction: 0.49) == 0)
        // A bookmark exactly on a page start belongs to that page.
        #expect(map.page(chapter: 0, fraction: 0.5) == 1)
        #expect(map.page(chapter: 1, fraction: 0.3) == 3)
        #expect(map.page(chapter: 1, fraction: 1) == 5)
        // Out-of-range input is clamped, never trapped.
        #expect(map.page(chapter: 9, fraction: .nan) == 2)
        #expect(map.page(chapter: -1, fraction: 2) == 1)
    }

    @Test func findsWhereAPDFPageStarts() throws {
        let map = try #require(parse(sample, chapters: 2))
        #expect(map.position(of: 0) == PDFPageMap.Position(chapter: 0, fraction: 0))
        #expect(map.position(of: 1) == PDFPageMap.Position(chapter: 0, fraction: 0.5))
        #expect(map.position(of: 4) == PDFPageMap.Position(chapter: 1, fraction: 0.5))
        #expect(map.position(of: 99) == PDFPageMap.Position(chapter: 1, fraction: 0.9))
        #expect(map.position(of: -3) == PDFPageMap.Position(chapter: 0, fraction: 0))
        // Each page start maps back to its own page.
        for page in 0..<6 {
            let position = map.position(of: page)
            #expect(map.page(chapter: position.chapter, fraction: position.fraction) == page)
        }
    }

    @Test func rejectsMapsThatDoNotCoverTheBookInOrder() {
        #expect(parse(sample, chapters: 3) == nil)
        #expect(parse(sample.replacingOccurrences(of: "\"version\":1", with: "\"version\":2"), chapters: 2) == nil)
        // A gap between chapters, a short starts list, and pages beyond the count.
        #expect(parse(sample.replacingOccurrences(of: "\"firstPage\":2", with: "\"firstPage\":3"), chapters: 2) == nil)
        #expect(parse(sample.replacingOccurrences(of: "[0,0.5]", with: "[0]"), chapters: 2) == nil)
        #expect(parse(sample.replacingOccurrences(of: "\"pageCount\":6", with: "\"pageCount\":5"), chapters: 2) == nil)
        #expect(parse("not json", chapters: 2) == nil)
    }
}

struct PDFDocumentSummaryTests {
    @Test func decodesTheServerSummary() throws {
        let json = """
        {"schema":"cloudshelf/v1","data":{"version":1,"documentSha256":"abc","pageCount":3,"unitsPerPoint":10,
        "pageSizes":[[6120,7920],[6120,7920],[6120,7920]],
        "outline":[{"title":"Part 1","page":0,"level":0},{"title":"Section","page":2,"level":1}],
        "text":{"available":true,"words":512,"pages":3,"edition":true}}}
        """
        let summary = try JSONDecoder().decode(Envelope<PDFDocumentSummary>.self, from: Data(json.utf8)).data
        #expect(summary.pageCount == 3)
        #expect(summary.outline == [.init(title: "Part 1", page: 0, level: 0), .init(title: "Section", page: 2, level: 1)])
        #expect(summary.text.available && summary.text.edition)
    }

    @Test func aScanHasNoTextEdition() throws {
        let json = """
        {"version":1,"documentSha256":"abc","pageCount":2,"unitsPerPoint":10,"pageSizes":[],"outline":[],
        "text":{"available":false,"words":0,"pages":0,"edition":false}}
        """
        let summary = try JSONDecoder().decode(PDFDocumentSummary.self, from: Data(json.utf8))
        #expect(!summary.text.edition && summary.outline.isEmpty)
    }
}

struct PDFRoutingTests {
    private func file(name: String, mediaType: String) throws -> MediaFile {
        let json = """
        {"id":"f","role":"primary","order":0,"relativePath":"\(name)","name":"\(name)","mediaType":"\(mediaType)",
        "size":1,"mtime":0,"sha256":"00","etag":"e","contentUrl":"https://example.invalid/f"}
        """
        return try JSONDecoder().decode(MediaFile.self, from: Data(json.utf8))
    }

    @Test func recognisesPDFsByTypeOrName() throws {
        #expect(try file(name: "Book.pdf", mediaType: "application/pdf").isPDF)
        #expect(try file(name: "Book.PDF", mediaType: "application/octet-stream").isPDF)
        #expect(try !file(name: "Book.epub", mediaType: "application/epub+zip").isPDF)
        #expect(try !file(name: "Comic.cbz", mediaType: "application/vnd.comicbook+zip").isPDF)
    }

    @Test func theTextEditionIsCachedByThePDFHash() {
        let url = PDFTextEdition.cacheURL(sha: "ABCDEF")
        #expect(url.lastPathComponent == "abcdef.epub")
        #expect(url.deletingLastPathComponent().lastPathComponent == "pdf-text")
    }
}

/// Optional checks against a real PDF and its server-built text edition:
/// `TEST_RUNNER_CLOUDSHELF_PDF_FIXTURE=/path/book.pdf:/path/edition.epub xcodebuild ... test`
@MainActor
struct PDFFixtureTests {
    nonisolated private static var fixture: (pdf: URL, edition: URL)? {
        guard let value = ProcessInfo.processInfo.environment["CLOUDSHELF_PDF_FIXTURE"] else { return nil }
        let parts = value.split(separator: ":").map(String.init)
        guard parts.count == 2 else { return nil }
        return (URL(fileURLWithPath: parts[0]), URL(fileURLWithPath: parts[1]))
    }

    @Test(.enabled(if: fixture != nil)) func readsOutlineAndSearchesARealPDF() throws {
        let fixture = try #require(Self.fixture)
        let document = try #require(PDFDocument(url: fixture.pdf))
        let model = PDFPagesModel()
        model.load(document)
        #expect(model.pageCount == document.pageCount && model.pageCount > 0)
        #expect(model.outline.allSatisfy { (0..<model.pageCount).contains($0.page) })
        // Search reads each page's text with the text reader's rule, and PDFKit finds the same words.
        let index = PDFTextIndex(url: fixture.pdf)
        let needle = SearchText.foldQuery("the")
        let hits = (0..<min(model.pageCount, 30)).flatMap { index.hits(page: $0, needle: needle, limit: 500) }
        #expect(!hits.isEmpty)
        model.addSelections(for: hits, query: "the")
        #expect(model.matchSelections.count == hits.count)
        model.clearMatches()
        #expect(model.matchSelections.isEmpty)
        model.go(to: model.pageCount + 5)
        #expect(model.pageIndex == model.pageCount - 1)
    }

    @Test(.enabled(if: fixture != nil)) func theTextEditionMapCoversEveryPage() throws {
        let fixture = try #require(Self.fixture)
        let pages = try #require(PDFDocument(url: fixture.pdf)).pageCount
        let book = try EpubBook(url: fixture.edition)
        let map = try #require(PDFPageMap(data: try book.archive.read(PDFPageMap.path), expectedChapters: book.spine.count))
        #expect(map.pageCount == pages)
        for page in 0..<pages {
            let position = map.position(of: page)
            #expect(book.spine.indices.contains(position.chapter))
            // Pages with no text of their own share a start with the next page, so the round trip
            // may land on a later page with the same start, never an earlier one.
            #expect(map.page(chapter: position.chapter, fraction: position.fraction) >= page)
        }
    }
}
