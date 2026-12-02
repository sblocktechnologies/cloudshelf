import Foundation
import Testing
@testable import CloudShelf

/// Builds an EPUB from named entries, for the archive rules.
private enum RuleEpub {
    static let container = """
    <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OPS/package.opf"/></rootfiles></container>
    """

    static func file(_ entries: [(String, String)]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var tops: [String] = []
        for (name, content) in entries {
            let url = dir.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
            let top = String(name.split(separator: "/")[0])
            if !tops.contains(top) { tops.append(top) }
        }
        let zip = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".epub")
        try TestZip.make(zip, in: dir, paths: tops, flags: ["-X"])
        try? FileManager.default.removeItem(at: dir)
        return zip
    }

    /// Android's `EpubArchiveTest.epub`.
    static func simple(_ extra: String = "") throws -> URL {
        var entries = [
            ("META-INF/container.xml", container),
            ("OPS/package.opf", (extra == "DOCTYPE" ? "<!DOCTYPE package [<!ENTITY x SYSTEM 'file:///etc/passwd'>]>" : "") + """
            <package xmlns="http://www.idpf.org/2007/opf"><manifest><item id="c" href="chapter.xhtml" media-type="application/xhtml+xml"/><item id="n" href="nav.xhtml" properties="nav" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c"/></spine></package>
            """),
            ("OPS/nav.xhtml", (extra == "PLAIN_DOCTYPE" ? "<!DOCTYPE html>\n" : "") + """
            <html xmlns="http://www.w3.org/1999/xhtml"><body><nav><a href="chapter.xhtml">First chapter</a></nav></body></html>
            """),
            ("OPS/chapter.xhtml", "<html><body><p>Readable text</p></body></html>"),
        ]
        if extra == "META-INF/encryption.xml" { entries.append((extra, "<encryption/>")) }
        return try file(entries)
    }
}

/// Android's `EpubArchiveTest`, and the chapter list every device must agree on.
struct EpubArchiveRuleTests {
    @Test func internalPathsCannotEscapeArchive() {
        #expect(EpubBook.resolvePath(base: "OPS/text/chapter.xhtml", href: "../images/cover.jpg") == "OPS/images/cover.jpg")
        #expect(EpubBook.resolvePath(base: "OPS/package.opf", href: "chapter%20one.xhtml#start") == "OPS/chapter one.xhtml")
        for path in ["../../secret", "%2e%2e/secret", "https://example.com/x", "//evil/x", "/etc/passwd", "a%5cb", "a%00b"] {
            #expect(EpubBook.resolvePath(base: "", href: path) == nil, "\(path)")
        }
        // Java's URI parser refuses a raw space, so Android skips such an item. So do the Apple apps.
        #expect(EpubBook.resolvePath(base: "OPS/package.opf", href: "chapter one.xhtml") == nil)
        #expect(EpubBook.resolvePath(base: "OPS/nav.xhtml", href: "#top") == "OPS/nav.xhtml")
    }

    @Test func readsSpineAndNavigationWithoutExtractingFiles() throws {
        let book = try EpubBook(url: RuleEpub.simple())
        #expect(book.chapters == [EpubChapter(path: "OPS/chapter.xhtml", title: "First chapter", named: true)])
        #expect(book.spine == ["OPS/chapter.xhtml"])
        #expect(book.mediaType(book.chapters[0].path) == "application/xhtml+xml")
        #expect(try !book.read(book.chapters[0].path).isEmpty)
        #expect(throws: EpubError("Invalid EPUB resource path")) { try book.read("../secret") }
        #expect(throws: EpubError("EPUB resource is too large")) { try book.read("OPS/chapter.xhtml", limit: 2) }
        #expect(throws: EpubError("Missing EPUB resource")) { try book.read("OPS/none.xhtml") }
        #expect(book.mediaType("OPS/art/picture.JPG") == "image/jpeg")
        #expect(book.mediaType("OPS/unknown.bin") == "application/octet-stream")
    }

    @Test func readsNavigationWithPlainDoctypeAndLabelsUnnamedSpineItemsByPosition() throws {
        let book = try EpubBook(url: RuleEpub.simple("PLAIN_DOCTYPE"))
        #expect(book.chapters[0].label(0) == "First chapter")
        #expect(book.chapters[0].named)
        #expect(EpubChapter(path: "OPS/front.xhtml", title: "front").label(6) == "Chapter 7")
        #expect(book.chapterLabel(0) == "First chapter")
        #expect(book.chapterLabel(4) == "Chapter 5")
    }

    @Test func rejectsEncryptionAndXmlEntities() throws {
        #expect(throws: EpubError("Encrypted EPUBs are not supported")) { try EpubBook(url: RuleEpub.simple("META-INF/encryption.xml")) }
        #expect(throws: EpubError("EPUB XML declarations are not supported")) { try EpubBook(url: RuleEpub.simple("DOCTYPE")) }
    }

    @Test func readsVerticalJapaneseLayoutHintsFromPackageAndStyles() throws {
        let book = try EpubBook(url: RuleEpub.file([
            ("META-INF/container.xml", RuleEpub.container),
            ("OPS/package.opf", """
            <package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/"><metadata><dc:language>ja-JP</dc:language></metadata><manifest><item id="c" href="chapter.xhtml" media-type="application/xhtml+xml"/><item id="s" href="book.css" media-type="text/css"/></manifest><spine page-progression-direction="rtl"><itemref idref="c"/></spine></package>
            """),
            ("OPS/chapter.xhtml", "<html><head><link rel='stylesheet' href='book.css'/></head><body><p>縦書き</p></body></html>"),
            ("OPS/book.css", "html { -webkit-writing-mode: vertical-rl; }"),
        ]))
        #expect(book.layoutHints == EpubLayoutHints(language: "ja-JP", writingMode: .verticalRL, pageProgression: .rtl))
        // Without a navigation document a chapter is named by its file.
        #expect(book.chapters == [EpubChapter(path: "OPS/chapter.xhtml", title: "chapter")])
    }

    @Test func writingModeDetectionIgnoresCommentsAndRejectsAmbiguousStyles() {
        #expect(ResolvedReaderLayout.declaredWritingMode("/* writing-mode: horizontal-tb */ body{-epub-writing-mode:vertical-rl}") == .verticalRL)
        #expect(ResolvedReaderLayout.declaredWritingMode("html{writing-mode:vertical-rl}.preview{writing-mode:horizontal-tb}") == nil)
        #expect(ResolvedReaderLayout.declaredWritingMode("body{color:black}") == nil)
    }

    /// The chapter index is the synced `page`. Android keeps every spine item that is XHTML or HTML,
    /// `linear="no"` included, and drops the rest.
    @Test func theChapterListKeepsNonLinearItemsAndDropsWhatIsNotAPage() throws {
        let book = try EpubBook(url: RuleEpub.file([
            ("META-INF/container.xml", RuleEpub.container),
            ("OPS/package.opf", """
            <package xmlns="http://www.idpf.org/2007/opf"><manifest>
            <item id="cover" href="cover.xhtml" media-type="application/xhtml+xml"/>
            <item id="art" href="plate.svg" media-type="image/svg+xml"/>
            <item id="one" href="text/one_first-part.xhtml" media-type="application/xhtml+xml"/>
            <item id="notes" href="notes.html" media-type="text/html"/>
            <item id="two" href="text/two.xhtml" media-type="application/xhtml+xml"/>
            <item id="untyped" href="text/three.xhtml"/>
            <item id="bad" href="/absolute.xhtml" media-type="application/xhtml+xml"/>
            </manifest><spine>
            <itemref idref="cover"/><itemref idref="art"/><itemref idref="one"/><itemref idref="notes" linear="no"/>
            <itemref idref="missing"/><itemref idref="two"/><itemref idref="untyped"/><itemref idref="bad"/>
            </spine></package>
            """),
            ("OPS/cover.xhtml", "<html><body><p>Cover</p></body></html>"),
            ("OPS/plate.svg", "<svg xmlns='http://www.w3.org/2000/svg'/>"),
            ("OPS/text/one_first-part.xhtml", "<html><body><p>One</p></body></html>"),
            ("OPS/notes.html", "<html><body><p>Notes</p></body></html>"),
            ("OPS/text/two.xhtml", "<html><body><p>Two</p></body></html>"),
            ("OPS/text/three.xhtml", "<html><body><p>Three</p></body></html>"),
        ]))
        #expect(book.spine == ["OPS/cover.xhtml", "OPS/text/one_first-part.xhtml", "OPS/notes.html", "OPS/text/two.xhtml"])
        #expect(book.chapters[1].title == "one first part")
        #expect(book.chapterLabel(1) == "Chapter 2")
        #expect(book.chapterIndex(for: "OPS/notes.html") == 2)
    }

    @Test func aBookWithoutASpineOrChaptersIsRefused() throws {
        #expect(throws: EpubError("EPUB package spine is missing")) {
            try EpubBook(url: RuleEpub.file([
                ("META-INF/container.xml", RuleEpub.container),
                ("OPS/package.opf", "<package xmlns=\"http://www.idpf.org/2007/opf\"><manifest/></package>"),
            ]))
        }
        #expect(throws: EpubError("This EPUB has no readable chapters")) {
            try EpubBook(url: RuleEpub.file([
                ("META-INF/container.xml", RuleEpub.container),
                ("OPS/package.opf", """
                <package xmlns="http://www.idpf.org/2007/opf"><manifest><item id="a" href="a.svg" media-type="image/svg+xml"/></manifest><spine><itemref idref="a"/></spine></package>
                """),
                ("OPS/a.svg", "<svg/>"),
            ]))
        }
        #expect(throws: EpubError("EPUB package is missing")) {
            try EpubBook(url: RuleEpub.file([("META-INF/container.xml", "<container/>")]))
        }
    }
}

/// Android's `ReaderLayoutTest`, the layout part. The gesture cases are in `PageTurnRuleTests`.
struct ReaderLayoutRuleTests {
    @Test func explicitSelectionsOverridePublicationHints() {
        let verticalBook = EpubLayoutHints(language: "ja", writingMode: .verticalRL, pageProgression: .rtl)
        #expect(ResolvedReaderLayout.resolve(.horizontal, hints: verticalBook) == ResolvedReaderLayout(writingMode: .horizontalTB, pageProgression: .rtl))
        #expect(ResolvedReaderLayout.resolve(.verticalJapanese, hints: EpubLayoutHints(language: "en", pageProgression: .ltr)) == .verticalJapanese)
    }

    @Test func bookDefaultHonorsDeclaredWritingModeAndProgressionIndependently() {
        #expect(ResolvedReaderLayout.resolve(.bookDefault, hints: EpubLayoutHints(language: "ja", writingMode: .verticalRL, pageProgression: .ltr))
            == ResolvedReaderLayout(writingMode: .verticalRL, pageProgression: .ltr))
        #expect(ResolvedReaderLayout.resolve(.bookDefault, hints: EpubLayoutHints(language: "ar", writingMode: .horizontalTB, pageProgression: .rtl))
            == ResolvedReaderLayout(writingMode: .horizontalTB, pageProgression: .rtl))
    }

    @Test func japaneseRtlMetadataIsAConservativeVerticalFallback() {
        let resolved = ResolvedReaderLayout.resolve(.bookDefault, hints: EpubLayoutHints(language: "ja-JP", pageProgression: .rtl))
        #expect(resolved.vertical)
        #expect(resolved.pageProgression == .rtl)
        let unknown = ResolvedReaderLayout.resolve(.bookDefault, hints: EpubLayoutHints(language: "ja"))
        #expect(!unknown.vertical)
        #expect(unknown.pageProgression == .ltr)
        // A declared horizontal mode stops the Japanese fallback.
        #expect(!ResolvedReaderLayout.resolve(.bookDefault, hints: EpubLayoutHints(language: "ja", writingMode: .horizontalTB, pageProgression: .rtl)).vertical)
    }

    @Test func signaturesAndStoredValuesAreAndroids() {
        #expect(ResolvedReaderLayout.horizontal.signature == "horizontal_tb|ltr")
        #expect(ResolvedReaderLayout.verticalJapanese.signature == "vertical_rl|rtl")
        for selection in ReaderLayoutSelection.allCases { #expect(ReaderLayoutSelection.fromStored(selection.rawValue) == selection) }
        #expect(ReaderLayoutSelection.allCases.map(\.rawValue) == ["book", "horizontal", "vertical-ja"])
        #expect(ReaderLayoutSelection.allCases.map(\.label) == ["Book default", "Horizontal", "Vertical Japanese"])
        #expect(ReaderLayoutSelection.fromStored("future-value") == .bookDefault)
        #expect(ReaderLayoutSelection.fromStored(nil) == .bookDefault)
        #expect(ReaderLayoutSelection.key(itemID: "abc") == "readerLayout.abc")
    }

    @Test func verticalLinePitchIsWholeUnzoomedPixels() {
        #expect(ReaderSettings(textZoom: 100, lineHeightPercent: 145).verticalLinePitchPx == 29)
        #expect(ReaderSettings(textZoom: 110, lineHeightPercent: 145).verticalLinePitchPx == 29)
        #expect(ReaderSettings(textZoom: 150, lineHeightPercent: 185).verticalLinePitchPx == 37)
    }

    /// Android's cases, in dp: its pixel sizes divided by the density 2.625.
    @Test func textPagesFollowThePageReadersRule() {
        func layout(_ widthPx: Double, _ heightPx: Double, _ pages: PageSpread) -> TextPagesLayout {
            TextPagesLayout.onScreen(width: widthPx / 2.625, height: heightPx / 2.625, pages: pages)
        }
        // A phone held upright: no room for two, so the choice is not offered and Two still shows one.
        #expect(layout(1080, 2200, .auto) == TextPagesLayout(columns: 1, canShowTwo: false))
        #expect(layout(1080, 2200, .two) == TextPagesLayout(columns: 1, canShowTwo: false))
        // An unfolded foldable: two comfortable pages fit side by side.
        #expect(layout(2176, 1700, .auto) == TextPagesLayout(columns: 2, canShowTwo: true))
        #expect(layout(2176, 1700, .one) == TextPagesLayout(columns: 1, canShowTwo: true))
        // Held the other way: room for two, but Auto keeps one tall page.
        #expect(layout(1812, 2060, .auto) == TextPagesLayout(columns: 1, canShowTwo: true))
        #expect(layout(1812, 2060, .two) == TextPagesLayout(columns: 2, canShowTwo: true))
        // A phone on its side.
        #expect(layout(2400, 1000, .auto) == TextPagesLayout(columns: 2, canShowTwo: true))
        #expect(layout(0, 0, .auto) == TextPagesLayout(columns: 1, canShowTwo: false))
        // The simulators this app is checked on: an iPhone upright and on its side, an iPad mini both ways.
        #expect(layout(440 * 2.625, 900 * 2.625, .auto).columns == 1)
        #expect(layout(900 * 2.625, 400 * 2.625, .auto).columns == 2)
        #expect(layout(744 * 2.625, 1100 * 2.625, .auto) == TextPagesLayout(columns: 1, canShowTwo: true))
        #expect(layout(1133 * 2.625, 700 * 2.625, .auto).columns == 2)
    }

    @Test func pageLabelsNameAPairOfFacingPages() {
        #expect(textPageLabel(12, columns: 1) == "12")
        #expect(textPageLabel(2, columns: 2) == "3–4")
        #expect(textPageLabel(1, columns: 2) == "1–2")
    }
}

/// Android's `ReaderSettingsTest`.
struct ReaderSettingsRuleTests {
    @Test func everyReaderPreferenceRoundTripsAcrossProcessState() {
        let expected = ReaderSettings(textZoom: 150, lineHeightPercent: 165, pageMarginPx: 40, font: .sansSerif, animationEnabled: false, rsvpWordsPerMinute: 425)
        #expect(ReaderSettings.from(preferenceValues: expected.preferenceValues) == expected)
        #expect(Set(expected.preferenceValues.keys) == ReaderSettings.settingKeys)
        #expect(!ReaderSettings.settingKeys.contains("readerTheme"))
        var night = expected
        night.theme = .night
        #expect(ReaderSettings.from(preferenceValues: expected.preferenceValues, theme: .night) == night)
        // The values survive a real defaults store.
        let name = "cloudshelf.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        for (key, value) in expected.preferenceValues { defaults.set(value, forKey: key) }
        #expect(ReaderSettings.from(preferenceValues: defaults.dictionaryRepresentation()) == expected)
    }

    @Test func missingAndInvalidPreferencesUseSafeDefaults() {
        #expect(ReaderSettings.from(preferenceValues: [:]) == ReaderSettings())
        let restored = ReaderSettings.from(preferenceValues: [
            ReaderSettings.textZoomKey: 900, ReaderSettings.lineHeightKey: -10, ReaderSettings.pageMarginKey: 500,
            ReaderSettings.fontKey: "missing", ReaderSettings.pageAnimationKey: "not-a-boolean", ReaderSettings.rsvpKey: 2_000,
        ])
        #expect(restored.textZoom == ReaderSettings.maxTextZoom)
        #expect(restored.lineHeightPercent == ReaderSettings.minLineHeight)
        #expect(restored.pageMarginPx == ReaderSettings.maxPageMargin)
        #expect(restored.font == .serif)
        #expect(restored.animationEnabled)
        #expect(restored.rsvpWordsPerMinute == RsvpMath.maxWpm)
        #expect(restored.pageNumber)
    }

    @Test func defaultsAreAndroids() {
        let settings = ReaderSettings()
        #expect(settings.textZoom == 110 && settings.lineHeightPercent == 145 && settings.pageMarginPx == 32)
        #expect(settings.font == .serif && settings.animationEnabled && settings.pageNumber && settings.rsvpWordsPerMinute == 250)
        #expect(ReaderSettings.lineHeightChoices == [125, 145, 165, 185])
        #expect(ReaderSettings.pageMarginChoices == [20, 26, 32, 40, 48])
        #expect(ReaderSettings.adjacentChoice(ReaderSettings.lineHeightChoices, current: 145, direction: 1) == 165)
        #expect(ReaderSettings.adjacentChoice(ReaderSettings.lineHeightChoices, current: 150, direction: -1) == 145)
        #expect(ReaderSettings.adjacentChoice(ReaderSettings.lineHeightChoices, current: 185, direction: 1) == 185)
        #expect(ReaderSettings.adjacentChoice(ReaderSettings.pageMarginChoices, current: 20, direction: -1) == 20)
        #expect(ReaderFont.fromStored("sans") == .sansSerif && ReaderFont.sansSerif.cssFamily == "sans-serif")
    }

    @Test func einkAlwaysUsesStaticTurnsWithoutDiscardingAnimationPreference() {
        var eInk = ReaderSettings(theme: .eink, animationEnabled: true)
        #expect(!eInk.effectiveAnimationEnabled)
        #expect(eInk.animationEnabled)
        for theme in ReaderTheme.allCases where theme != .eink {
            eInk.theme = theme
            #expect(eInk.effectiveAnimationEnabled)
        }
        #expect(!ReaderSettings(theme: .paper, animationEnabled: false).effectiveAnimationEnabled)
    }

    @Test func annotationSnapshotIdentityChangesWithEveryVisualSetting() {
        let base = ReaderSettings()
        let variants = [
            ReaderSettings(theme: .night), ReaderSettings(textZoom: 120), ReaderSettings(lineHeightPercent: 165),
            ReaderSettings(pageMarginPx: 40), ReaderSettings(font: .sansSerif),
        ]
        #expect(Set(variants.map(\.noteSignature)).count == variants.count)
        #expect(!variants.contains { $0.noteSignature == base.noteSignature })
        #expect(ReaderSettings(animationEnabled: false).noteSignature == base.noteSignature)
        #expect(ReaderSettings(rsvpWordsPerMinute: 500).noteSignature == base.noteSignature)
        #expect(base.noteSignature == "paper|110|145|32|serif")
    }

    @Test func typographyReflowKeepsTheSameLogicalBookmark() {
        let fraction = Double(Float(0.537))
        for settings in [ReaderSettings(), ReaderSettings(textZoom: 180, lineHeightPercent: 185, pageMarginPx: 48), ReaderSettings(theme: .night, font: .sansSerif)] {
            let lastPage = 10 + settings.textZoom / 10 + settings.pageMarginPx / 4 + settings.lineHeightPercent / 20
            let restored = Double(BookPages.pageIndex(forFraction: fraction, lastPage: lastPage)) / Double(lastPage)
            #expect(abs(restored - fraction) <= 0.5 / Double(lastPage) + 0.001)
        }
    }

    @Test func repeatedReflowsKeepTheBookmarkInsteadOfRoundingItAway() {
        var bookmark = 0.5
        for lastPage in [23, 21, 25, 19, 27, 22] {
            let page = BookPages.pageIndex(forFraction: bookmark, lastPage: lastPage)
            bookmark = BookPages.settledFraction(bookmark: bookmark, pageIndex: page, lastPage: lastPage)
            #expect(bookmark == 0.5)
            #expect(abs(Double(page) / Double(lastPage) - 0.5) <= 0.5 / Double(lastPage) + 0.001)
        }
        #expect(abs(BookPages.settledFraction(bookmark: 0.5, pageIndex: 6, lastPage: 10) - 0.6) < 1e-6)
        #expect(BookPages.settledFraction(bookmark: 0.5, pageIndex: 0, lastPage: 0) == 0)
    }
}

/// What goes into a sync record for a page must be what Android's code writes for that page.
struct BookPlaceWireTests {
    /// Android: `pageIndex.toFloat() / lastPage`, printed by `Float.toString` into the JSON.
    @Test func aPageFractionIsAndroidsFloatInItsShortestForm() {
        #expect(BookPages.wireFraction(BookPages.settledFraction(bookmark: 0, pageIndex: 1, lastPage: 3)) == 0.33333334)
        #expect(BookPages.wireFraction(BookPages.settledFraction(bookmark: 0, pageIndex: 2, lastPage: 3)) == 0.6666667)
        #expect(BookPages.wireFraction(BookPages.settledFraction(bookmark: 0, pageIndex: 7, lastPage: 16)) == 0.4375)
        #expect(BookPages.wireFraction(BookPages.settledFraction(bookmark: 0, pageIndex: 9, lastPage: 9)) == 1)
        #expect(BookPages.wireFraction(BookPages.settledFraction(bookmark: 0, pageIndex: 0, lastPage: 0)) == 0)
        #expect(BookPages.wireFraction(.nan) == 0)
        #expect(BookPages.wireFraction(7) == 1)
    }

    @Test func theLastPageOfTenIsOneOnEveryDevice() {
        // The old Mac rule wrote 0.9 here and Android 1.0.
        #expect(BookPages.fraction(page: 9, of: 10) == 1)
        #expect(BookPages.settledFraction(bookmark: 0, pageIndex: 9, lastPage: 9) == 1)
        #expect(BookPages.pageIndex(forFraction: 1, lastPage: 9) == 9)
        // A place the old Mac rule wrote opens at most one page earlier, never later.
        for pages in 2...40 {
            for page in 0..<pages {
                let restored = BookPages.pageIndex(forFraction: Double(page) / Double(pages), lastPage: pages - 1)
                #expect(restored == page || restored == page - 1)
            }
        }
    }

    @Test func everyPageRoundTripsThroughItsFraction() {
        for lastPage in 1...120 {
            for page in 0...lastPage {
                let fraction = BookPages.wireFraction(BookPages.settledFraction(bookmark: -1, pageIndex: page, lastPage: lastPage))
                #expect(BookPages.pageIndex(forFraction: fraction, lastPage: lastPage) == page)
            }
        }
    }

    @Test func theEpubLocatorCarriesOnlyAndroidsFields() throws {
        var locator = SyncLocator(page: 7, fraction: BookPages.wireFraction(Double(Float(7) / Float(16))))
        locator.offset = 18234
        locator.audioPositionMs = 912_345
        locator.readAt = 1_796_000_000_000
        let object = try JSONSerialization.jsonObject(with: BookPlaceCoding.encode(locator)) as? [String: Any]
        #expect(object?["page"] as? Int == 7)
        #expect(object?["fraction"] as? Double == 0.4375)
        #expect(object?["offset"] as? Int == 18234)
        #expect(object?["audioPositionMs"] as? Int == 912_345)
        #expect(object?["mode"] == nil)
    }

    @Test func chapterWeightsCountUtf16UnitsLikeKotlin() {
        #expect(BookPages.weight(html: "<p>a 😀 b</p>") == 4)
        #expect(BookPages.weight(html: "<p>\u{3000}森\u{00A0}</p>") == 1)
    }
}

/// Encodes a locator the way the sync layer does, for the wire test.
private enum BookPlaceCoding {
    static func encode(_ locator: SyncLocator) throws -> Data { try JSONEncoder().encode(locator) }
}
