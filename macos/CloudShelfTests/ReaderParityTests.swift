import AppKit
import Foundation
import PDFKit
import SwiftUI
import Testing
import WebKit
@testable import CloudShelf

private func units(_ s: String) -> [UInt16] { Array(s.utf16) }

struct SearchTextTests {
    @Test func foldsTheQueryLikeAndroid() {
        #expect(SearchText.foldQuery("  Hello\u{200B}  WORLD \n") == units("hello world"))
        #expect(SearchText.foldQuery("ca\u{00AD}t") == units("cat"))
        #expect(SearchText.searchable(SearchText.foldQuery("a")) == false)
        #expect(SearchText.searchable(SearchText.foldQuery("ab")))
        #expect(SearchText.searchable(SearchText.foldQuery("猫")))
        // JavaScript keeps a character whose lower case is longer than one unit.
        #expect(SearchText.fold(UInt16(0x130)) == 0x130)
        #expect(SearchText.fold(UInt16(0xC9)) == 0xE9)
    }

    @Test func matchesIgnoreCaseRunsOfSpaceAndInvisibleMarks() {
        let text = "The  CAT\nsat; the c\u{200B}at and ca\u{00AD}t."
        let ranges = SearchText.matchRanges(text, "the cat")
        #expect(ranges.count == 2)
        let ns = text as NSString
        #expect(ns.substring(with: NSRange(location: ranges[0].lowerBound, length: ranges[0].count)) == "The  CAT")
        #expect(SearchText.matchRanges(text, "cat").count == 3)
        #expect(SearchText.matchRanges(text, "").isEmpty)
    }

    @Test func chapterTextSkipsRubyScriptsAndHead() {
        let html = """
        <html><head><title>Title</title><style>p{}</style></head><body class="x">
        <p>Hello &amp; <ruby>漢<rt>かん</rt></ruby>字</p><script>var cat = 1;</script><p>Two&#x21;</p><!-- cat --></body></html>
        """
        let text = ChapterText.parse(html)
        let display = String(decoding: text.display, as: UTF16.self)
        #expect(display == " Hello & 漢字Two!")
        #expect(SearchText.occurrences(text.folded, SearchText.foldQuery("かん")).isEmpty)
        #expect(SearchText.occurrences(text.folded, SearchText.foldQuery("cat")).isEmpty)
        let at = SearchText.occurrences(text.folded, SearchText.foldQuery("two"))
        #expect(at.count == 1)
        // A new paragraph reads as a space in a snippet.
        #expect(text.snippet(at: at[0], length: 3) == "Hello & 漢字 Two!")
    }

    @Test func snippetsAreCutWithEllipses() {
        let long = String(repeating: "word ", count: 60) + "needle " + String(repeating: "tail ", count: 60)
        let text = ChapterText.parse("<body><p>\(long)</p></body>")
        let at = try! #require(SearchText.occurrences(text.folded, SearchText.foldQuery("needle")).first)
        let snippet = text.snippet(at: at, length: 6)
        #expect(snippet.hasPrefix("…") && snippet.hasSuffix("…") && snippet.contains("needle"))
    }

    @Test func resultSnippetsMarkTheMatch() {
        let marked = ReaderSearchResults.marked("…the Cat sat…", query: "cat")
        let bold = marked.runs.filter { $0.backgroundColor != nil }.map { String(marked[$0.range].characters) }
        #expect(bold == ["Cat"])
    }
}

/// The page script's search, run in WebKit, must count the same matches the Mac's chapter text does.
struct EngineSearchTests {
    private let html = """
    <html><body><p>The cat sat.</p><p>A CAT\u{200B} and a ca\u{00AD}t.</p>
    <p><ruby>猫<rt>ねこ</rt></ruby>は猫です。</p><script>cat</script></body></html>
    """

    private func search(_ query: String, occurrence: Int, expected: Int, in view: WKWebView) async throws -> (count: Int, current: Int, page: Int) {
        let q = String(decoding: try JSONSerialization.data(withJSONObject: [query]), as: UTF8.self).dropFirst().dropLast()
        let json = try #require(await ReaderEngine.callString(
            "CloudShelfReader.search(\(q), \(occurrence), \(expected), 0, \(ReaderTheme.night.searchColorsJSON))", in: view))
        let value = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Int])
        return (value["count"] ?? -1, value["current"] ?? -9, value["page"] ?? -9)
    }

    @Test func countsMatchTheChapterText() async throws {
        let harness = EngineHarness()
        await harness.load(html: html)
        let text = ChapterText.parse(html)
        for query in ["cat", "猫", "ねこ", "the cat", "a ca"] {
            let swift = SearchText.occurrences(text.folded, SearchText.foldQuery(query)).count
            let page = try await search(query, occurrence: -1, expected: -1, in: harness.view)
            #expect(page.count == swift, "\(query): page \(page.count), Mac \(swift)")
        }
        #expect(try await search("ねこ", occurrence: -1, expected: -1, in: harness.view).count == 0)
    }

    @Test func marksEveryMatchAndTheCurrentOneMoreStrongly() async throws {
        let harness = EngineHarness()
        await harness.load(html: html)
        let result = try await search("cat", occurrence: 1, expected: 3, in: harness.view)
        #expect(result.count == 3 && result.current == 1 && result.page == 0)
        #expect(await ReaderEngine.callString("CloudShelfReader.searchMarks()", in: harness.view) == "3:1")
        _ = await ReaderEngine.call("CloudShelfReader.clearSearch()", in: harness.view)
        #expect(await ReaderEngine.callString("CloudShelfReader.searchMarks()", in: harness.view) == "0:0")
    }

    /// Vertical pages rewrite ruby into spans; the readings must still not be searched.
    @Test func verticalRubyReadingsAreNotSearched() async throws {
        let harness = EngineHarness()
        let body = String(repeating: "<p><ruby>吾輩<rt>わがはい</rt></ruby>は猫である。名前はまだ無い。</p>", count: 30)
        await harness.load(html: """
        <html style="writing-mode: vertical-rl; overflow-x: auto; overflow-y: hidden; width: 100%; height: 100%; margin: 0">
        <body style="margin: 0; height: 100vh; box-sizing: border-box; padding: 30px 12px 30px 20px; font-size: 20px; line-height: 36px">
        \(body)</body></html>
        """)
        _ = await ReaderEngine.callString("CloudShelfReader.verticalPage(0)", in: harness.view)
        #expect(await ReaderEngine.call("document.querySelectorAll('.cs-rt').length", in: harness.view) as? Int == 30)
        #expect(try await search("わがはい", occurrence: -1, expected: -1, in: harness.view).count == 0)
        let last = try await search("吾輩", occurrence: 29, expected: 30, in: harness.view)
        #expect(last.count == 30 && last.current == 29)
        let element = await ReaderEngine.callInt("CloudShelfReader.pageOf(document.querySelectorAll('.cs-ruby')[29])", in: harness.view)
        #expect(last.page == element && last.page >= 1)
    }
}

/// Jumping to a hit goes to the page the Mac layout puts it on, in one page or two.
struct SearchJumpTests {
    private func harness(columns: Int, messages: LayoutMessages) -> EngineHarness {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.userContentController.addUserScript(ReaderEngine.userScript)
        let style = ##"{"accent":"#C9A66B","background":"#2B2926","columns":\##(columns),"fontScale":1,"text":"#E7DDC9","vertical":false}"##
        config.userContentController.addUserScript(EpubScripts.layout(styleJSON: style))
        config.userContentController.add(messages, contentWorld: .defaultClient, name: "reader")
        return EngineHarness(configuration: config, size: CGSize(width: 1400, height: 800))
    }

    @Test(arguments: [1, 2]) func theHitsPageIsThePageItIsOn(columns: Int) async throws {
        let messages = LayoutMessages()
        let harness = harness(columns: columns, messages: messages)
        let text = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 500)
        await harness.load(html: "<html><body><p>\(text)</p><p id=\"z\">A zebra at the end.</p></body></html>")
        let ready = try #require(await messages.wait(for: "ready"))
        let pages = try #require(ready["pages"] as? Int)
        #expect(pages > 2)
        let json = try #require(await ReaderEngine.callString("CloudShelfReader.search('zebra', 0, 1, 0.99, {})", in: harness.view))
        let page = (try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Int])?["page"]
        #expect(page == pages - 1)
        let element = await ReaderEngine.callInt("CloudShelfReader.pageOf(document.getElementById('z'))", in: harness.view)
        #expect(page == element)
        if columns == 2 {
            // Two pages share one screen, so a chapter takes about half as many screens.
            let gap = await ReaderEngine.call("parseFloat(getComputedStyle(document.body).columnGap)", in: harness.view) as? Double
            #expect((gap ?? 0) > 0)
        }
    }
}

struct BookSearchIndexTests {
    @Test func searchesEveryChapterInOrder() throws {
        let book = try TestEpub.make(chapters: [
            "<html><body><p>Nothing here.</p></body></html>",
            "<html><body><p>The Cat sat. Another cat.</p></body></html>",
            "<html><body><p>Last cat, <ruby>猫<rt>cat</rt></ruby>.</p></body></html>",
        ])
        let index = BookSearchIndex(book: book)
        let needle = SearchText.foldQuery("cat")
        let hits = (0..<book.spine.count).flatMap { index.hits(chapter: $0, needle: needle, limit: 500) }
        #expect(hits.map(\.section) == [1, 1, 2])
        #expect(hits.map(\.occurrence) == [0, 1, 0])
        #expect(hits[0].chapterMatches == 2 && hits[2].chapterMatches == 1)
        #expect(hits[1].offsetFraction > hits[0].offsetFraction)
        #expect(hits[0].snippet.contains("Cat sat"))
        #expect(index.hits(chapter: 1, needle: needle, limit: 1).count == 1)
    }
}

/// A small EPUB built with /usr/bin/zip.
enum TestEpub {
    static func make(chapters: [String]) throws -> EpubBook {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("META-INF"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("OEBPS"), withIntermediateDirectories: true)
        try Data("application/epub+zip".utf8).write(to: dir.appendingPathComponent("mimetype"))
        try Data("""
        <?xml version="1.0"?><container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
        <rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>
        """.utf8).write(to: dir.appendingPathComponent("META-INF/container.xml"))
        let items = chapters.indices.map { "<item id=\"c\($0)\" href=\"ch\($0).html\" media-type=\"application/xhtml+xml\"/>" }.joined()
        let refs = chapters.indices.map { "<itemref idref=\"c\($0)\"/>" }.joined()
        try Data("""
        <?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
        <metadata><dc:language>en</dc:language></metadata><manifest>\(items)</manifest><spine>\(refs)</spine></package>
        """.utf8).write(to: dir.appendingPathComponent("OEBPS/content.opf"))
        for (i, html) in chapters.enumerated() {
            try Data(html.utf8).write(to: dir.appendingPathComponent("OEBPS/ch\(i).html"))
        }
        let zip = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".epub")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = dir
        process.arguments = ["-q", "-X", "-r", zip.path, "mimetype", "META-INF", "OEBPS"]
        try process.run()
        process.waitUntilExit()
        try? FileManager.default.removeItem(at: dir)
        return try EpubBook(url: zip)
    }
}

struct ReaderThemeTests {
    private func defaults() -> UserDefaults {
        let name = "cloudshelf.tests.\(UUID().uuidString)"
        return UserDefaults(suiteName: name)!
    }

    @Test func themesUseAndroidsNamesAndColours() {
        #expect(ReaderTheme.allCases.map(\.label) == ["Daylight", "Midnight", "Paper", "E-ink", "Night"])
        #expect(ReaderThemeSetting.allCases.map(\.label) == ["Follow System", "Daylight", "Midnight", "Paper", "E-ink", "Night"])
        let pages = ReaderTheme.allCases.map(\.pageHex), inks = ReaderTheme.allCases.map(\.inkHex)
        #expect(pages == ["#F7F9FD", "#07111F", "#F6F0E4", "#F2F2EF", "#2B2926"])
        #expect(inks == ["#101828", "#EAF1FA", "#332F29", "#20201E", "#E7DDC9"])
        #expect(ReaderTheme.allCases.filter(\.isDark) == [.midnight, .night])
    }

    @Test func followSystemIsDaylightOrMidnight() {
        #expect(ReaderThemeSetting.followSystem.resolve(systemDark: false) == .daylight)
        #expect(ReaderThemeSetting.followSystem.resolve(systemDark: true) == .midnight)
        #expect(ReaderThemeSetting.paper.resolve(systemDark: true) == .paper)
    }

    @Test func theOldChoiceCarriesOver() {
        #expect(ReaderThemeSetting.carriedOver(legacy: "Dark") == .night)
        #expect(ReaderThemeSetting.carriedOver(legacy: "Sepia") == .paper)
        #expect(ReaderThemeSetting.carriedOver(legacy: "Light") == .daylight)
        #expect(ReaderThemeSetting.initial(stored: nil, legacy: nil) == .followSystem)
        #expect(ReaderThemeSetting.initial(stored: "eink", legacy: "Dark") == .eink)

        let carried = defaults()
        carried.set("Sepia", forKey: ReaderThemeSetting.legacyKey)
        ReaderThemeSetting.migrate(carried)
        #expect(carried.string(forKey: ReaderThemeSetting.key) == "paper")
        // A later pick is never overwritten, and the old key stays.
        carried.set("midnight", forKey: ReaderThemeSetting.key)
        ReaderThemeSetting.migrate(carried)
        #expect(carried.string(forKey: ReaderThemeSetting.key) == "midnight")
        #expect(carried.string(forKey: ReaderThemeSetting.legacyKey) == "Sepia")

        let fresh = defaults()
        ReaderThemeSetting.migrate(fresh)
        #expect(fresh.string(forKey: ReaderThemeSetting.key) == nil)
    }
}

struct PagesRuleTests {
    @Test func autoShowsTwoTextPagesWhenBothFitAtNearlyFullHeight() {
        // 0.6 wide pages: a wide window fits two at full height, a square one does not.
        #expect(ReaderPagesRule.textColumns(width: 1600, height: 1000, pages: .auto) == 2)
        #expect(ReaderPagesRule.textColumns(width: 1000, height: 1000, pages: .auto) == 1)
        #expect(ReaderPagesRule.textColumns(width: 1100, height: 1000, pages: .auto) == 1)
        #expect(ReaderPagesRule.textColumns(width: 1200, height: 1000, pages: .auto) == 2)
        #expect(ReaderPagesRule.textColumns(width: 1600, height: 1000, pages: .one) == 1)
        #expect(ReaderPagesRule.textColumns(width: 900, height: 1000, pages: .two) == 2)
    }

    @Test func twoNeedsTwoPanesOf240() {
        let narrow = ReaderPagesRule.calculate(width: 470, height: 900, pageAspect: 0.7, pages: .two)
        #expect(!narrow.showsTwo && !narrow.canShowTwo)
        let wide = ReaderPagesRule.calculate(width: 480, height: 900, pageAspect: 0.7, pages: .two)
        #expect(wide.showsTwo && wide.canShowTwo)
    }

    @Test func autoUsesThePageShapeForPDFsAndComics() {
        #expect(ReaderPagesRule.calculate(width: 1400, height: 900, pageAspect: 0.7, pages: .auto).showsTwo)
        #expect(!ReaderPagesRule.calculate(width: 1100, height: 900, pageAspect: 0.7, pages: .auto).showsTwo)
        // A landscape page never pairs by itself, and an unknown shape stays one.
        #expect(!ReaderPagesRule.calculate(width: 1400, height: 900, pageAspect: 1.4, pages: .auto).showsTwo)
        #expect(!ReaderPagesRule.calculate(width: 1400, height: 900, pageAspect: nil, pages: .auto).showsTwo)
    }

    @Test func textPagesAreLabelledInPairs() {
        #expect(EpubReaderView.textPageLabel(3, columns: 2) == "5–6")
        #expect(EpubReaderView.textPageLabel(3, columns: 1) == "3")
    }
}

struct LayoutSyncTests {
    @Test @MainActor func thePlaceReadLastWinsNotThePlaceThatArrivedLast() {
        let sync = ProgressSync()
        let item = "read-last-" + UUID().uuidString
        func row(_ revision: Int64, heads: [Int64], page: Int, readAt: Int64?) -> VerifiedSyncRecord {
            var locator = SyncLocator(page: page, fraction: 0)
            locator.readAt = readAt
            return VerifiedSyncRecord(revision: revision, heads: heads, created: nil, record: SyncRecord(
                operation: UUID().uuidString, itemId: item, content: "aa", kind: "book", slot: "progress",
                device: "d", baseRevision: 0, locator: locator))
        }
        // The phone's Tuesday place arrives first; the tablet's Monday place arrives after it.
        sync.apply(row(1, heads: [1], page: 30, readAt: 3_000))
        sync.apply(row(2, heads: [1, 2], page: 20, readAt: 2_000))
        #expect(sync.locator(itemID: item, kind: "book", content: "aa")?.page == 30)
        // A place read later wins, and so does one that replaces the stream's only head.
        sync.apply(row(3, heads: [1, 3], page: 40, readAt: 4_000))
        #expect(sync.locator(itemID: item, kind: "book", content: "aa")?.page == 40)
        sync.apply(row(4, heads: [4], page: 5, readAt: nil))
        #expect(sync.locator(itemID: item, kind: "book", content: "aa")?.page == 5)
    }

    @Test func aTextPlaceIsSentOnlyWhenKnown() throws {
        let plain = String(decoding: try JSONEncoder().encode(SyncLocator(page: 3, fraction: 0.5)), as: UTF8.self)
        #expect(!plain.contains("offset"))
        var placed = SyncLocator(page: 3, fraction: 0.5)
        placed.offset = 1200
        let data = try JSONEncoder().encode(placed)
        #expect(String(decoding: data, as: UTF8.self).contains("\"offset\":1200"))
        #expect(try JSONDecoder().decode(SyncLocator.self, from: data).offset == 1200)
    }

    @Test func writesValuesAndroidReads() {
        #expect(ReaderSyncMode.write(.page) == "PAGE")
        #expect(ReaderSyncMode.write(.scroll) == "SCROLL")
    }

    @Test func readsOldAndNewValues() {
        #expect(ReaderSyncMode.read("PAGE") == .page)
        #expect(ReaderSyncMode.read("SPREAD") == .page)
        #expect(ReaderSyncMode.read("MANGA") == .page)
        #expect(ReaderSyncMode.read("SCROLL") == .scroll)
        #expect(ReaderSyncMode.read("TEXT") == nil)
        #expect(ReaderSyncMode.read(nil) == nil)
        #expect(ReaderSyncMode.forcesRightToLeft("MANGA"))
        #expect(!ReaderSyncMode.forcesRightToLeft("PAGE"))
    }

    @Test func oldLayoutSettingsCarryOver() {
        let defaults = UserDefaults(suiteName: "cloudshelf.tests.\(UUID().uuidString)")!
        defaults.set("Two Pages", forKey: "comic.layout")
        defaults.set("Scroll", forKey: "pdf.layout")
        defaults.set(false, forKey: "book.twoColumns")
        ReaderLayoutMigration.migrate(defaults)
        #expect(defaults.string(forKey: ReaderLayoutMigration.comicLayoutKey) == "Page")
        #expect(defaults.string(forKey: PageSpread.comicKey) == "TWO")
        #expect(defaults.string(forKey: ReaderLayoutMigration.pdfLayoutKey) == "Scroll")
        #expect(defaults.string(forKey: PageSpread.bookKey) == "ONE")
        // Once carried over, later choices stay.
        defaults.set("AUTO", forKey: PageSpread.comicKey)
        ReaderLayoutMigration.migrate(defaults)
        #expect(defaults.string(forKey: PageSpread.comicKey) == "AUTO")

        let single = UserDefaults(suiteName: "cloudshelf.tests.\(UUID().uuidString)")!
        single.set("Single", forKey: "pdf.layout")
        ReaderLayoutMigration.migrate(single)
        #expect(single.string(forKey: PageSpread.bookKey) == "ONE")
        #expect(single.string(forKey: PageSpread.comicKey) == nil)
    }
}

struct SliderMappingTests {
    private let weights = [100, 300, 100]

    @Test func estimatesUnmeasuredChaptersFromTheMeasuredOnes() {
        let measured = [1: 6]
        #expect(BookPages.pagesBefore(weights: weights, measured: measured, chapter: 1) == 2)
        #expect(BookPages.pagesBefore(weights: weights, measured: measured, chapter: 2) == 8)
        #expect(BookPages.pageCount(weights: weights, measured: measured) == 10)
        // Before anything is measured, a chapter counts one page.
        #expect(BookPages.pageCount(weights: weights, measured: [:]) == 3)
    }

    @Test func aOnePageCoverDoesNotSetTheTextPerPage() {
        // A cover (almost no text, one page) opened first: the rest still count a page each, not 300,000.
        let book = [1, 300_000, 200_000]
        #expect(BookPages.pageCount(weights: book, measured: [0: 1]) == 3)
        // Once a full chapter is measured, it sets the estimate and the cover keeps its one page.
        #expect(BookPages.pageCount(weights: book, measured: [0: 1, 1: 300]) == 501)
    }

    @Test func aSliderPlaceIsAChapterAndAPage() {
        let measured = [1: 6]
        func place(_ page: Int) -> [Int] {
            let p = BookPages.position(weights: weights, measured: measured, page: page)
            return [p.chapter, p.page, p.pages]
        }
        #expect(place(0) == [0, 0, 2])
        #expect(place(7) == [1, 5, 6])
        #expect(place(8) == [2, 0, 2])
        #expect(place(99) == [2, 1, 2])
        // The reader's goToFraction lands on the same page: floor(f * pages).
        let f = BookPages.fraction(page: 5, of: 6)
        #expect(Int((f * 6 + 0.0001).rounded(.down)) == 5)
        // Every place maps back to itself.
        for page in 0..<10 {
            let place = BookPages.position(weights: weights, measured: measured, page: page)
            #expect(BookPages.pagesBefore(weights: weights, measured: measured, chapter: place.chapter) + place.page == page)
        }
    }

    @Test func progressAndWeights() {
        #expect(BookPages.progress(weights: weights, chapter: 1, fraction: 0.5) == 0.5)
        #expect(BookPages.progress(weights: weights, chapter: 2, fraction: 1) == 1)
        #expect(BookPages.weight(html: "<head><title>x</title></head><p>ab c</p><script>zzz</script><STYLE>p{}</STYLE>") == 3)
        #expect(BookPages.weight(html: "") == 1)
    }
}

/// A test page: white paper, black text lines, and a coloured photo.
private struct TestPage {
    let width = 240, height = 320
    var photo = CGRect(x: 60, y: 120, width: 120, height: 90)
    var hasPhoto = true

    func pixel(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
        if hasPhoto && photo.contains(CGPoint(x: x, y: y)) { return (40 + x % 160, 120, 200 - y % 120) }
        if y % 12 < 3 && x > 20 && x < 220 && !(hasPhoto && y >= 110 && y <= 220) { return (10, 10, 10) }
        return (255, 255, 255)
    }
}

struct PictureAreaTests {
    @Test func findsThePhotoOnAPageOfText() throws {
        let page = TestPage()
        let areas = PageImageAnalysis.pictureAreas(width: page.width, height: page.height, pixel: page.pixel)
        let area = try #require(areas.first)
        #expect(areas.count == 1)
        let expected = CGRect(x: page.photo.minX / 240, y: page.photo.minY / 320, width: page.photo.width / 240, height: page.photo.height / 320)
        #expect(area.contains(CGPoint(x: expected.midX, y: expected.midY)))
        #expect(area.insetBy(dx: -0.07, dy: -0.07).contains(expected))
        #expect(area.width < 0.75 && area.height < 0.5)
    }

    @Test func textAloneHasNoPictures() {
        var page = TestPage()
        page.hasPhoto = false
        #expect(PageImageAnalysis.pictureAreas(width: page.width, height: page.height, pixel: page.pixel).isEmpty)
        // A small coloured mark is left to the tint.
        page.hasPhoto = true
        page.photo = CGRect(x: 100, y: 100, width: 14, height: 12)
        #expect(PageImageAnalysis.pictureAreas(width: page.width, height: page.height, pixel: page.pixel).isEmpty)
    }

    @Test func darkPagesAreLeftAlone() {
        #expect(PageImageAnalysis.isLight(width: 100, height: 100) { _, _ in (240, 240, 240) })
        #expect(!PageImageAnalysis.isLight(width: 100, height: 100) { _, _ in (20, 20, 30) })
        var data = [UInt8](repeating: 20, count: 100 * 100 * 4)
        let changed = data.withUnsafeMutableBufferPointer {
            PageImageAnalysis.recolor($0.baseAddress!, width: 100, height: 100, bytesPerRow: 400, look: PDFPageLook(theme: .night))
        }
        #expect(!changed && data.allSatisfy { $0 == 20 })
    }

    @Test func darkThemesRecolourPaperAndInkButKeepPhotos() {
        let page = TestPage()
        var data = [UInt8](repeating: 255, count: page.width * page.height * 4)
        for y in 0..<page.height { for x in 0..<page.width {
            let p = page.pixel(x, y), i = (y * page.width + x) * 4
            data[i] = UInt8(p.r); data[i + 1] = UInt8(p.g); data[i + 2] = UInt8(p.b)
        } }
        let original = data
        data.withUnsafeMutableBufferPointer {
            _ = PageImageAnalysis.recolor($0.baseAddress!, width: page.width, height: page.height, bytesPerRow: page.width * 4, look: PDFPageLook(theme: .night))
        }
        func at(_ x: Int, _ y: Int) -> [UInt8] { let i = (y * page.width + x) * 4; return Array(data[i..<(i + 3)]) }
        func before(_ x: Int, _ y: Int) -> [UInt8] { let i = (y * page.width + x) * 4; return Array(original[i..<(i + 3)]) }
        #expect(at(5, 5) == [0x2B, 0x29, 0x26])                        // paper becomes the Night page
        let ink = at(100, 0)
        #expect(abs(Int(ink[0]) - 0xE1) < 12 && abs(Int(ink[2]) - 0xC4) < 12) // ink becomes Night's ink
        let photo = at(120, 165), photoBefore = before(120, 165)
        #expect(zip(photo, photoBefore).allSatisfy { abs(Int($0) - Int((Double($1) * 0.82).rounded())) <= 1 })

        // A light theme tints the paper only.
        var light = original
        light.withUnsafeMutableBufferPointer {
            _ = PageImageAnalysis.recolor($0.baseAddress!, width: page.width, height: page.height, bytesPerRow: page.width * 4, look: PDFPageLook(theme: .paper))
        }
        #expect(Array(light[0..<3]) == [0xF6, 0xF0, 0xE4])
        #expect(PDFPageLook.forBook(.eink) == nil)
    }

    /// PDFKit builds the document's pages with the themed class, and they draw in the theme.
    @Test func themedPDFPagesDrawInTheTheme() throws {
        let data = try TestPDF.make()
        let delegate = ThemedPDFDelegate()
        let document = try #require(PDFDocument(data: data))
        document.delegate = delegate
        let page = try #require(document.page(at: 0) as? ThemedPDFPage)
        let plain = try #require(TestPDF.draw(page, scale: 1))
        #expect(TestPDF.color(plain, x: 4, y: 4) == [255, 255, 255])
        page.look = PDFPageLook(theme: .night)
        let bitmap = try #require(TestPDF.draw(page, scale: 1))
        #expect(TestPDF.color(bitmap, x: 4, y: 4) == [0x2B, 0x29, 0x26])
        // The photo stays the right way round, dimmed to 82 percent.
        let photo = TestPDF.color(bitmap, x: 300, y: 380), original = TestPDF.color(plain, x: 300, y: 380)
        #expect(zip(photo, original).allSatisfy { abs(Int($0) - Int((Double($1) * 0.82).rounded())) <= 3 }, "photo \(photo) from \(original)")
        #expect(original[2] > original[0] + 40)
    }
}

/// A one-page PDF: lines of text and a blue photo, drawn with Core Graphics.
enum TestPDF {
    static let size = CGSize(width: 612, height: 792)
    /// The photo, in top-left page coordinates.
    static let photo = CGRect(x: 160, y: 280, width: 300, height: 200)

    static func make() throws -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let font = NSFont(name: "Georgia", size: 13) ?? .systemFont(ofSize: 13)
        let line = "It was a bright cold day in April, and the clocks were striking thirteen."
        for row in 0..<40 where !(14...29).contains(row) {
            NSAttributedString(string: line, attributes: [.font: font, .foregroundColor: NSColor.black])
                .draw(at: CGPoint(x: 60, y: size.height - 60 - Double(row) * 17))
        }
        NSGraphicsContext.restoreGraphicsState()
        // A photo: a blue to green gradient with some texture.
        let rect = CGRect(x: photo.minX, y: size.height - photo.maxY, width: photo.width, height: photo.height)
        context.saveGState()
        context.clip(to: rect)
        let colors = [CGColor(srgbRed: 40 / 255, green: 90 / 255, blue: 220 / 255, alpha: 1), CGColor(srgbRed: 60 / 255, green: 170 / 255, blue: 90 / 255, alpha: 1)]
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: [0, 1])!
        context.drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: rect.minY), end: CGPoint(x: rect.minX, y: rect.maxY), options: [])
        context.restoreGState()
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// Draws a page the way PDFView would, into an RGBA bitmap.
    static func draw(_ page: PDFPage, scale: Double) -> CGContext? {
        let bounds = page.bounds(for: .mediaBox)
        guard let context = CGContext(data: nil, width: Int(bounds.width * scale), height: Int(bounds.height * scale), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: context)
        return context
    }

    /// The colour at a pixel, top-left origin.
    static func color(_ context: CGContext, x: Int, y: Int) -> [UInt8] {
        let p = context.data!.assumingMemoryBound(to: UInt8.self) + y * context.bytesPerRow + x * 4
        return [p[0], p[1], p[2]]
    }

    static func image(_ context: CGContext) -> NSImage? {
        context.makeImage().map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
    }
}
