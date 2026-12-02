import Foundation
import Testing
import UIKit
@testable import CloudShelf

/// The iOS text reader's own rules: what it serves to the page, and which words a highlight covers.
struct BookReaderTests {
    @Test func everyChapterLoadHasItsOwnAddress() {
        let first = BookSchemeHandler.url(path: "OEBPS/ch 1.xhtml", navigation: 1)
        let second = BookSchemeHandler.url(path: "OEBPS/ch 1.xhtml", navigation: 2, fragment: "sec")
        #expect(first != second)
        #expect(first.absoluteString == "cloudshelf-epub://book/OEBPS/ch%201.xhtml?readerNavigation=1")
        #expect(BookSchemeHandler.path(of: second) == "OEBPS/ch 1.xhtml")
        #expect(second.fragment == "sec")
        #expect(BookSchemeHandler.isPublication(first))
        #expect(!BookSchemeHandler.isPublication(URL(string: "https://example.org/x")!))
        #expect(!BookSchemeHandler.isPublication(URL(string: "cloudshelf-epub://other/x")!))
        let transcript = BookSchemeHandler.url(path: "a.xhtml", navigation: 0, transcript: "3-77")
        #expect(transcript.query == "illustrationTranscript=3-77")
    }

    @Test func thePolicyBlocksScriptsNetworkFramesAndForms() {
        let policy = BookSchemeHandler.contentSecurityPolicy
        #expect(policy.hasPrefix("default-src 'none';"))
        for part in ["img-src cloudshelf-epub: data:", "style-src cloudshelf-epub: 'unsafe-inline'", "font-src cloudshelf-epub:",
                     "base-uri 'none'", "form-action 'none'", "frame-src 'none'"] {
            #expect(policy.contains(part), "\(part)")
        }
        #expect(!policy.contains("script-src"))
    }

    @Test func aHighlightCoversTheSelectedWordsOrTheWholeParagraph() {
        let text = "The quick brown fox. The lazy dog."
        let words = [(10, "The"), (11, "quick"), (12, "brown"), (13, "fox"), (14, "The"), (15, "lazy"), (16, "dog")].map { (ordinal: $0.0, text: $0.1) }
        let whole = SelectedWords.range(in: text, words: words, selection: nil)
        #expect(whole?.start == 10 && whole?.end == 16 && whole?.quote == text)
        // "brown fox. The": the second "The" is found after "fox", not at the start.
        let part = SelectedWords.range(in: text, words: words, selection: (text as NSString).range(of: "brown fox. The"))
        #expect(part?.start == 12 && part?.end == 14 && part?.quote == "brown fox. The")
        // Half a word counts as the word.
        let half = SelectedWords.range(in: text, words: words, selection: NSRange(location: 6, length: 2))
        #expect(half?.start == 11 && half?.end == 11 && half?.quote == "quick")
        #expect(SelectedWords.range(in: text, words: [], selection: nil) == nil)
        #expect(SelectedWords.quote("a \n  b\tc") == "a b c")
        #expect(SelectedWords.quote(String(repeating: "x", count: 5000)).count == 4000)
    }

    @Test func settingsAreStoredUnderAndroidsNames() {
        let name = "cloudshelf.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(BookReaderModel.readSettings(defaults, theme: .night) == ReaderSettings(theme: .night))
        defaults.set(150, forKey: "epub_reader.textZoom")
        defaults.set("sans", forKey: "epub_reader.fontFamily")
        defaults.set(false, forKey: "epub_reader.pageNumber")
        defaults.set(900, forKey: "epub_reader.pageMarginPx")
        let settings = BookReaderModel.readSettings(defaults, theme: .paper)
        #expect(settings.textZoom == 150 && settings.font == .sansSerif && !settings.pageNumber && settings.pageMarginPx == 64)
    }

    @Test func aPictureIsDecodedNoLargerThanTheReaderShowsIt() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let big = UIGraphicsImageRenderer(size: CGSize(width: 5000, height: 200), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 5000, height: 200))
        }
        let png = try #require(big.pngData())
        let decoded = try #require(ReaderZoomImage.decode(png))
        #expect(decoded.size.width == 2500 && decoded.size.height == 100)
        #expect(ReaderZoomImage.decode(Data("not a picture".utf8)) == nil)
        #expect(BookFiles.isEpub(MediaFile(id: "f", role: "primary", order: 0, relativePath: "a/B.EPUB", name: "B.EPUB", mediaType: "application/octet-stream",
                                           size: 1, sha256: "", contentUrl: URL(string: "http://127.0.0.1/x")!)))
    }
}
