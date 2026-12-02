import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import CloudShelf

private let shaA = String(repeating: "a", count: 64)
private let shaB = String(repeating: "b", count: 64)

private func temporaryFolder(_ name: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Android's `PdfDocumentLayerTest`.
@Suite struct PageDocumentTextTests {
    // One page, 1000 by 2000 units, two blocks. Words are 100 wide with 20 between them.
    private let layer = try! PageTextLayer.parse(Data("""
    {"apiVersion":"cloudshelf/v1","data":{"version":1,"documentSha256":"\(shaB.uppercased())","pageCount":2,"unitsPerPoint":10,"pages":[
      {"index":0,"width":1000,"height":2000,"lines":[
        {"box":[100,100,460,140],"text":"The quick brown","words":[100,200,220,320,340,460],"block":0},
        {"box":[100,150,340,190],"text":"fox jum-","words":[100,200,220,340],"block":0},
        {"box":[100,200,200,240],"text":"ped.","words":[100,200],"block":0},
        {"box":[100,400,320,440],"text":"Second block","words":[100,200,220,320],"block":1}
      ]},
      {"index":1,"width":1000,"height":2000,"lines":[
        {"box":[100,100,320,140],"text":"Quick again","words":[100,200,220,320],"block":0}
      ]}
    ]}}
    """.utf8))

    @Test func parsesPagesLinesAndWords() throws {
        #expect(layer.documentSha256 == shaB)
        let page = try #require(layer.page(0))
        #expect(page.lines.count == 4)
        #expect(page.lines[0].wordCount == 3)
        #expect(layer.page(5) == nil)
    }

    @Test func blockAtFindsTheParagraphUnderAPoint() throws {
        let page = try #require(layer.page(0))
        #expect(page.block(at: CGPoint(x: 0.2, y: 0.06)) == 0)
        #expect(page.block(at: CGPoint(x: 0.2, y: 0.21)) == 1)
        #expect(page.block(at: CGPoint(x: 0.9, y: 0.9)) == nil)
    }

    @Test func blockTextJoinsLinesAndClosesHyphenatedWords() throws {
        let page = try #require(layer.page(0))
        #expect(page.blockText(0) == "The quick brown fox jumped.")
        #expect(page.blockRects(0).count == 3)
        #expect(PageTextPage.joinLines(["well-", "known fact"]) == "wellknown fact")
        #expect(PageTextPage.joinLines(["a -", "b"]) == "a - b")
        #expect(PageTextPage.joinLines(["Mary-", "Ann"]) == "Mary- Ann")
    }

    @Test func findReturnsWordAlignedRectanglesAndIgnoresCase() throws {
        let page = try #require(layer.page(0))
        let matches = page.find("QUICK")
        #expect(matches.count == 1)
        let rect = try #require(matches.first?.first)
        #expect(abs(rect.minX - 0.22) < 1e-4 && abs(rect.maxX - 0.32) < 1e-4)
        #expect(abs(rect.minY - 0.05) < 1e-4 && abs(rect.maxY - 0.07) < 1e-4)
        #expect(page.find("zebra").isEmpty)
        #expect(page.find("  ").isEmpty)
    }

    @Test func findFollowsAPhraseAcrossALineBreak() throws {
        let match = try #require(layer.page(0)?.find("brown fox").first)
        #expect(match.count == 2)
        #expect(abs(match[0].minX - 0.34) < 1e-4 && abs(match[0].maxX - 0.46) < 1e-4)
        #expect(abs(match[1].minX - 0.1) < 1e-4 && abs(match[1].maxX - 0.2) < 1e-4)
    }

    @Test func searchListsHitsInPageOrderWithSnippets() {
        let hits = layer.search("quick")
        #expect(hits.map(\.page) == [0, 1])
        #expect(hits[0].snippet.contains("quick brown"))
        // The snippet closes the word the page breaks at a line end.
        #expect(layer.search("fox").first?.snippet.contains("fox jumped.") == true)
        #expect(layer.search("q").isEmpty)
        #expect(layer.search("quick", limit: 1).count == 1)
    }

    @Test func summaryKeepsOnlyOutlineEntriesInsideTheDocument() throws {
        let summary = try PageDocumentSummary.parse(Data("""
        {"data":{"version":1,"documentSha256":"\(shaB)","pageCount":10,"unitsPerPoint":10,"pageSizes":[],
         "outline":[{"title":"One","page":0,"level":0},{"title":"  ","page":1,"level":0},{"title":"Deep","page":4,"level":12},{"title":"Lost","page":10,"level":0}],
         "text":{"available":true,"words":900,"pages":9,"edition":true}}}
        """.utf8))
        #expect(summary.outline.map(\.title) == ["One", "Deep"])
        #expect(summary.outline[1].level == 8)
        #expect(summary.hasText && summary.hasTextEdition)
        #expect(summary.section(at: 3) == "One")
        #expect(summary.section(at: 9) == "Deep")
        let scan = try PageDocumentSummary.parse(Data(#"{"version":1,"documentSha256":"\#(shaB)","pageCount":3,"outline":[],"text":{"available":false,"edition":false}}"#.utf8))
        #expect(!scan.hasText && !scan.hasTextEdition)
        #expect(scan.section(at: 0) == nil)
        #expect(throws: (any Error).self) { try PageDocumentSummary.parse(Data(#"{"version":2,"documentSha256":"x","pageCount":3}"#.utf8)) }
    }

    @Test func theSummaryCacheServesOnlyItsOwnDocument() throws {
        let store = PageDocumentStore(root: try temporaryFolder("documents"))
        #expect(store.cachedSummary(sha: shaB) == nil)
        let folder = store.root.appendingPathComponent(shaB, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"version":1,"documentSha256":"\#(shaB)","pageCount":3,"outline":[{"title":"A","page":1,"level":0}],"text":{"available":true,"edition":false}}"#.utf8)
            .write(to: folder.appendingPathComponent("summary.json"))
        #expect(store.cachedSummary(sha: shaB.uppercased())?.outline.count == 1)
        #expect(store.cachedSummary(sha: "not-a-hash") == nil)
        // A file that does not parse is dropped.
        try Data("{".utf8).write(to: folder.appendingPathComponent("summary.json"))
        #expect(store.cachedSummary(sha: shaB) == nil)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("summary.json").path))
    }
}

/// Android's `MaterializedPageStoreTest` and the derived half of `ScreenSizedPageTest`.
@Suite struct MaterializedPageStoreTests {
    private func page(_ bytes: Data, index: Int = 0) -> StreamedPage { StreamedPage(index: index, size: Int64(bytes.count), crc32: PagePixels.crc32(bytes)) }

    private func publish(_ store: MaterializedPageStore, _ bytes: Data, index: Int = 0) throws -> MaterializedFile {
        let temporary = store.temporary(page(bytes, index: index))
        try bytes.write(to: temporary.url)
        return try store.publish(page(bytes, index: index), temporary)
    }

    private func age(_ url: URL) throws { try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: url.path) }

    @Test func crcMatchesZlib() {
        #expect(PagePixels.crc32(Data("123456789".utf8)) == 0xCBF43926)
        #expect(PagePixels.crc32(Data()) == 0)
    }

    @Test func diskBudgetIsSharedAcrossDocumentRevisions() throws {
        let root = try temporaryFolder("page-store")
        let first = try publish(try MaterializedPageStore(root: root, revisionSha256: shaA, maxBytes: 5), Data(count: 4))
        first.close()
        try age(first.url)
        let second = try publish(try MaterializedPageStore(root: root, revisionSha256: shaB, maxBytes: 5), Data(repeating: 1, count: 4))
        #expect(!FileManager.default.fileExists(atPath: first.url.path))
        #expect(FileManager.default.fileExists(atPath: second.url.path))
        second.close()
    }

    @Test func initializationCountsAbandonedPartialsAgainstTheBudget() throws {
        let root = try temporaryFolder("page-partials")
        let revision = root.appendingPathComponent(shaA, isDirectory: true)
        try FileManager.default.createDirectory(at: revision, withIntermediateDirectories: true)
        for index in 0..<3 { try Data(count: 4).write(to: revision.appendingPathComponent("abandoned-\(index).part")) }
        _ = try MaterializedPageStore(root: root, revisionSha256: shaA, maxBytes: 5)
        let left = try FileManager.default.contentsOfDirectory(atPath: revision.path)
        #expect(left.count * 4 <= 5)
    }

    @Test func sameLengthCorruptionIsRejectedBeforeReuse() throws {
        let store = try MaterializedPageStore(root: try temporaryFolder("page-corruption"), revisionSha256: shaA, maxBytes: 100)
        let bytes = Data("good".utf8)
        let published = try publish(store, bytes)
        published.close()
        #expect(published.url.lastPathComponent == String(format: "000000-%08x.page", PagePixels.crc32(bytes)))
        let again = try #require(store.acquire(page(bytes)))
        again.close()
        try Data("evil".utf8).write(to: published.url)
        #expect(store.acquire(page(bytes)) == nil)
        #expect(!FileManager.default.fileExists(atPath: published.url.path))
    }

    @Test func aWrongDownloadIsNeverPublished() throws {
        let store = try MaterializedPageStore(root: try temporaryFolder("page-wrong"), revisionSha256: shaA, maxBytes: 100)
        let expected = page(Data("good".utf8))
        let temporary = store.temporary(expected)
        try Data("evil".utf8).write(to: temporary.url)
        #expect(throws: PageDocumentError.self) { try store.publish(expected, temporary) }
        #expect(!FileManager.default.fileExists(atPath: temporary.url.path))
        #expect(store.acquire(expected) == nil)
    }

    @Test func samePagePublicationKeepsThePinnedTarget() throws {
        let root = try temporaryFolder("page-publication")
        let bytes = Data("page".utf8)
        let first = try publish(try MaterializedPageStore(root: root, revisionSha256: shaA, maxBytes: 100), bytes)
        let secondStore = try MaterializedPageStore(root: root, revisionSha256: shaA, maxBytes: 100)
        let duplicate = secondStore.temporary(page(bytes))
        try bytes.write(to: duplicate.url)
        let second = try secondStore.publish(page(bytes), duplicate)
        #expect(try Data(contentsOf: first.url) == bytes)
        #expect(first.url.path == second.url.path)
        #expect(!FileManager.default.fileExists(atPath: duplicate.url.path))
        first.close()
        second.close()
    }

    @Test func aPinnedFileSurvivesPruningUntilItsConsumerCloses() throws {
        let root = try temporaryFolder("page-pins")
        let first = try publish(try MaterializedPageStore(root: root, revisionSha256: shaA, maxBytes: 5), Data(count: 4))
        try age(first.url)
        let secondStore = try MaterializedPageStore(root: root, revisionSha256: shaB, maxBytes: 5)
        let second = try publish(secondStore, Data(repeating: 1, count: 4))
        #expect(FileManager.default.fileExists(atPath: first.url.path))
        first.close()
        second.close()
        secondStore.prune()
        #expect(!FileManager.default.fileExists(atPath: first.url.path))
    }

    @Test func derivedPagesAreCachedByPageAndEdgeAndMustBeJPEG() throws {
        let store = try MaterializedPageStore(root: try temporaryFolder("derived-store"), revisionSha256: shaA, maxBytes: 1 << 20)
        #expect(store.acquireDerived(index: 3, edge: 2560) == nil)
        let jpeg = Data([0xFF, 0xD8, 1, 2, 3])
        let temporary = store.temporaryDerived(index: 3, reserved: 1024)
        try jpeg.write(to: temporary.url)
        let published = try store.publishDerived(index: 3, edge: 2560, temporary)
        #expect(published.url.lastPathComponent == "000003-e2560.jpg")
        published.close()
        let cached = try #require(store.acquireDerived(index: 3, edge: 2560))
        #expect(try Data(contentsOf: cached.url) == jpeg)
        cached.close()
        #expect(store.acquireDerived(index: 3, edge: 2048) == nil)
        let notJPEG = store.temporaryDerived(index: 4, reserved: 1024)
        try Data([0x89, 0x50]).write(to: notJPEG.url)
        #expect(throws: PageDocumentError.self) { try store.publishDerived(index: 4, edge: 2560, notJPEG) }
    }

    @Test func aBadRevisionNameIsRefused() throws {
        let root = try temporaryFolder("page-bad")
        #expect(throws: PageDocumentError.self) { try MaterializedPageStore(root: root, revisionSha256: "../escape") }
    }
}

/// The manifest checks of `RemoteCbzDocumentTest`.
@Suite struct RemoteManifestTests {
    private let base = URL(string: "http://server.test:8765")!

    private func manifest(sha: String = shaA, count: Int? = nil, pages: [[String: Any]]? = nil) -> Data {
        let list = pages ?? [page(0), page(1)]
        return try! JSONSerialization.data(withJSONObject: ["data": ["documentSha256": sha, "manifestVersion": 3, "pageCount": count ?? list.count, "pages": list]])
    }

    private func page(_ number: Int, name: String = "p.jpg", size: Int64 = 10, type: String = "image/jpeg", url: String? = nil) -> [String: Any] {
        ["number": number, "name": name, "size": size, "crc32": 4_000_000_000 as UInt32, "mediaType": type, "url": url ?? "/api/v1/items/x/pages/\(number)"]
    }

    @Test func aGoodManifestGivesPagesInOrder() throws {
        let parsed = try RemoteCbzDocument.parseManifest(manifest(sha: shaA.uppercased()), expectedSha256: shaA, base: base)
        #expect(parsed.version == 3)
        #expect(parsed.pages.map(\.info.index) == [0, 1])
        #expect(parsed.pages[0].info.crc32 == 4_000_000_000)
        #expect(parsed.pages[1].url.absoluteString == "http://server.test:8765/api/v1/items/x/pages/1")
    }

    @Test func aManifestForAnotherFileMeansTheRevisionChanged() {
        #expect(throws: PageDocumentError.revisionChanged) { try RemoteCbzDocument.parseManifest(manifest(sha: shaB), expectedSha256: shaA, base: base) }
    }

    @Test func badManifestsAreRefused() {
        let bad: [Data] = [
            manifest(count: 3),
            manifest(pages: []),
            manifest(pages: [page(1)]),
            manifest(pages: [page(0, name: String(repeating: "n", count: 4097))]),
            manifest(pages: [page(0, size: 0)]),
            manifest(pages: [page(0, size: (256 << 20) + 1)]),
            manifest(pages: [page(0, type: "image/tiff")]),
            manifest(pages: [page(0, url: "http://elsewhere.test/p/0")]),
            manifest(pages: [page(0, url: "https://server.test:8765/p/0")]),
            Data("[]".utf8),
        ]
        for data in bad {
            #expect(throws: PageDocumentError.self) { try RemoteCbzDocument.parseManifest(data, expectedSha256: shaA, base: base) }
        }
    }

    @Test func formatsFollowTheMediaTypeThenTheSuffix() {
        func file(_ name: String, _ type: String) -> MediaFile {
            MediaFile(id: "f", role: "primary", order: 0, relativePath: name, name: name, mediaType: type, size: 1, sha256: shaA, contentUrl: base)
        }
        #expect(PageFormat.of(file("a.cbz", "application/vnd.comicbook+zip")) == .cbz)
        #expect(PageFormat.of(file("a.bin", "application/PDF")) == .pdf)
        #expect(PageFormat.of(file("A.CBZ", "application/octet-stream")) == .cbz)
        #expect(PageFormat.of(file("a.Pdf", "application/octet-stream")) == .pdf)
        #expect(PageFormat.of(file("a.cbr", "application/octet-stream")) == nil)
        #expect(PageFormat.of(file("a.epub", "application/epub+zip")) == nil)
        #expect(file("a.PDF", "application/octet-stream").isPDF)
        // The media type compares without case, as Android's `ReaderLauncher.isPdf` does.
        #expect(file("a.bin", "Application/PDF").isPDF)
        #expect(PageFormat.isValidItemID("abc_DEF-123") && !PageFormat.isValidItemID("") && !PageFormat.isValidItemID("a/b") && !PageFormat.isValidItemID(String(repeating: "a", count: 129)))
    }
}

/// Drawing: decode sizes, the theme's tint, light and dark pages, and PDF pages.
@Suite struct PageRendererTests {
    private func png(width: Int, height: Int, draw: (CGContext) -> Void) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).pngData { draw($0.cgContext) }
    }

    private func pixel(_ bitmap: PageBitmap, _ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
        let context = CGContext(data: nil, width: bitmap.width, height: bitmap.height, bitsPerComponent: 8, bytesPerRow: bitmap.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(bitmap.image, in: CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height))
        let p = context.data!.assumingMemoryBound(to: UInt8.self) + y * bitmap.width * 4 + x * 4
        return (Int(p[0]), Int(p[1]), Int(p[2]))
    }

    private var whitePage: Data {
        png(width: 400, height: 600) { context in
            context.setFillColor(UIColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 600))
            context.setFillColor(UIColor.black.cgColor)
            context.fill(CGRect(x: 40, y: 40, width: 20, height: 20))
        }
    }

    @Test func aLargeImageIsDecodedNearItsTargetAndNeverEnlarged() async throws {
        let renderer = PageRenderer(maxBytes: 64 << 20)
        let small = try await renderer.render(key: "k", data: whitePage, targetWidth: 100, targetHeight: 150, look: .plain)
        #expect(small.width == 100 && small.height == 150)
        let large = try await renderer.render(key: "k", data: whitePage, targetWidth: 4000, targetHeight: 6000, look: .plain)
        #expect(large.width == 400 && large.height == 600)
        // The same request again is the cached picture.
        #expect(try await renderer.render(key: "k", data: whitePage, targetWidth: 100, targetHeight: 150, look: .plain) === small)
        await renderer.clear()
        #expect(await renderer.residentBytes == 0)
    }

    @Test func aBooksLightPageWearsTheTheme() async throws {
        let renderer = PageRenderer(maxBytes: 64 << 20)
        let plain = try await renderer.render(key: "k", data: whitePage, targetWidth: 400, targetHeight: 600, look: .plain)
        #expect(plain.isLight && plain.darkEdge == nil)
        #expect(pixel(plain, 200, 300) == (255, 255, 255))
        // A dark theme: white paper becomes the page colour and black ink the ink colour.
        let night = try await renderer.render(key: "k", data: whitePage, targetWidth: 400, targetHeight: 600, look: PageLook.of(theme: .night, isBook: true))
        #expect(pixel(night, 200, 300) == (0x2B, 0x29, 0x26))
        #expect(pixel(night, 50, 50) == (0xE7, 0xDD, 0xC9))
        // A light theme tints the paper and keeps the ink.
        let paper = try await renderer.render(key: "k", data: whitePage, targetWidth: 400, targetHeight: 600, look: PageLook.of(theme: .paper, isBook: true))
        #expect(pixel(paper, 200, 300) == (0xF6, 0xF0, 0xE4))
        #expect(pixel(paper, 50, 50) == (0, 0, 0))
        // A comic and E-ink are never tinted.
        #expect(PageLook.of(theme: .night, isBook: false) == .plain)
        #expect(PageLook.of(theme: .eink, isBook: true) == .plain)
    }

    @Test func aDarkPageIsLeftAsDesignedAndLendsItsEdgeColour() async throws {
        let dark = png(width: 400, height: 600) { context in
            context.setFillColor(UIColor(red: 16 / 255, green: 24 / 255, blue: 32 / 255, alpha: 1).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 600))
            context.setFillColor(UIColor.white.cgColor)
            context.fill(CGRect(x: 150, y: 250, width: 100, height: 100))
        }
        let bitmap = try await PageRenderer(maxBytes: 64 << 20).render(key: "d", data: dark, targetWidth: 400, targetHeight: 600, look: PageLook.of(theme: .night, isBook: true))
        #expect(!bitmap.isLight)
        #expect(bitmap.darkEdge == 0x101820)
        #expect(pixel(bitmap, 10, 10) == (16, 24, 32))
    }

    @Test func aBusyDarkEdgeLeavesTheSurroundAlone() {
        // Half the edge samples are far from the rest: artwork, not a ground.
        let edge = PagePixels.darkEdge(width: 100, height: 100, isLight: false) { x, y in (y / 6) % 2 == 0 ? (200, 0, 0) : (0, 0, 200) }
        #expect(edge == nil)
        #expect(PagePixels.darkEdge(width: 100, height: 100, isLight: true) { _, _ in (0, 0, 0) } == nil)
        #expect(PagePixels.darkEdge(width: 8, height: 8, isLight: false) { _, _ in (0, 0, 0) } == nil)
        #expect(PagePixels.darkEdge(width: 100, height: 100, isLight: false) { _, _ in (10, 20, 30) } == 0x0A141E)
    }

    @Test func picturesOnADarkThemedPageAreKeptAndDimmed() async throws {
        let page = png(width: 480, height: 640) { context in
            context.setFillColor(UIColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 480, height: 640))
            context.setFillColor(UIColor(red: 200 / 255, green: 100 / 255, blue: 50 / 255, alpha: 1).cgColor)
            context.fill(CGRect(x: 100, y: 200, width: 240, height: 200))
        }
        let bitmap = try await PageRenderer(maxBytes: 64 << 20).render(key: "p", data: page, targetWidth: 480, targetHeight: 640, look: PageLook.of(theme: .midnight, isBook: true))
        // The picture is the right way round, at 82 percent.
        #expect(pixel(bitmap, 220, 300) == (164, 82, 41))
        // The paper far from it is the theme's page colour.
        #expect(pixel(bitmap, 20, 20) == (0x07, 0x11, 0x1F))
    }

    @Test func aPDFPageIsDrawnOnWhiteAtItsFittedSize() async throws {
        let folder = try temporaryFolder("pdf")
        let url = folder.appendingPathComponent("two.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 400)).writePDF(to: url) { context in
            for _ in 0..<2 {
                context.beginPage()
                UIColor.red.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 300, height: 100))
            }
        }
        let document = try PdfPageDocument(revision: PageRevision(itemID: "pdf", sha256: shaA, manifestVersion: 1), url: url, renderer: PageRenderer(maxBytes: 64 << 20))
        #expect(document.pageCount == 2)
        #expect(await document.pageAspect(1) == 0.75)
        let bitmap = try await document.render(page: 0, targetWidth: 600, targetHeight: 1000, look: .plain)
        #expect(bitmap.width == 600 && bitmap.height == 800)
        // The red band is at the top: the page is the right way up.
        #expect(pixel(bitmap, 300, 50).r > 200 && pixel(bitmap, 300, 50).g < 60)
        #expect(pixel(bitmap, 300, 600) == (255, 255, 255))
        await #expect(throws: PageDocumentError.self) { try await document.render(page: 2, targetWidth: 10, targetHeight: 10, look: .plain) }
    }

    @Test func brokenPDFsSayWhatIsWrong() throws {
        let folder = try temporaryFolder("pdf-bad")
        let revision = PageRevision(itemID: "pdf", sha256: shaA, manifestVersion: 1)
        let noHeader = folder.appendingPathComponent("a.pdf")
        try Data("not a pdf at all".utf8).write(to: noHeader)
        #expect(throws: PageDocumentError.corrupt("PDF header is missing or corrupt.")) { try PdfPageDocument(revision: revision, url: noHeader, renderer: PageRenderer()) }
        let broken = folder.appendingPathComponent("b.pdf")
        try Data("%PDF-1.4\ngarbage".utf8).write(to: broken)
        #expect(throws: PageDocumentError.corrupt("PDF is corrupt or unsupported.")) { try PdfPageDocument(revision: revision, url: broken, renderer: PageRenderer()) }
        let protected = folder.appendingPathComponent("c.pdf")
        try Data("%PDF-1.4\ngarbage\ntrailer\n<< /Size 4 /Encrypt 9 0 R >>\nstartxref\n0\n%%EOF".utf8).write(to: protected)
        #expect(throws: PageDocumentError.unsupported("Password-protected PDF is not supported.")) { try PdfPageDocument(revision: revision, url: protected, renderer: PageRenderer()) }
    }
}
