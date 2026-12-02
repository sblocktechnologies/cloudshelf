import Foundation
import Testing
import WebKit
@testable import CloudShelf

struct NarrationMathTests {
    private func chapter(_ index: Int, _ href: String, _ starts: [Int64], _ ends: [Int64]) -> NarrationChapter {
        NarrationChapter(index: index, href: href, title: nil, wordStartsMs: starts, wordEndsMs: ends)
    }

    @Test func findsTheSpokenWordAndChapter() {
        let starts: [Int64] = [100, 400, 900]
        #expect(NarrationMath.word(at: 0, starts: starts) == 0)
        #expect(NarrationMath.word(at: 450, starts: starts) == 1)
        #expect(NarrationMath.word(at: 5000, starts: starts) == 2)
        let chapters = [chapter(0, "cover.xhtml", [], []), chapter(1, "a.html", [100, 200], [150, 250]), chapter(2, "b.html", [1000], [1200])]
        #expect(NarrationMath.chapter(at: 50, chapters: chapters)?.href == "a.html")
        #expect(NarrationMath.chapter(at: 999, chapters: chapters)?.href == "a.html")
        #expect(NarrationMath.chapter(at: 1000, chapters: chapters)?.href == "b.html")
    }

    @Test func playResumesOnlyWhenThePositionIsVisible() {
        let starts: [Int64] = [0, 100, 200, 300], ends: [Int64] = [90, 190, 290, 390]
        #expect(NarrationMath.playTarget(starts: starts, ends: ends, first: 1, last: 2, resumable: 150) == 150)
        #expect(NarrationMath.playTarget(starts: starts, ends: ends, first: 1, last: 2, resumable: 350) == 100)
        #expect(NarrationMath.playTarget(starts: starts, ends: ends, first: 1, last: 2, resumable: nil) == 100)
        #expect(NarrationMath.playTarget(starts: starts, ends: ends, first: 5, last: 6, resumable: nil) == nil)
    }

    @Test func picksTheReachedIllustration() {
        let url = URL(string: "https://x.test/i")!
        let images = [BookIllustration(id: "b", sha256: "", timeMs: 500, chapterIndex: nil, alt: nil, url: url),
                      BookIllustration(id: "a", sha256: "", timeMs: 100, chapterIndex: nil, alt: nil, url: url)]
        #expect(NarrationMath.illustration(at: 50, images: images).current?.id == "a")
        #expect(NarrationMath.illustration(at: 200, images: images).current?.id == "a")
        #expect(NarrationMath.illustration(at: 200, images: images).next?.id == "b")
        #expect(NarrationMath.illustration(at: 600, images: images).next == nil)
    }
}

struct RsvpMathTests {
    private func token(_ weight: Int) -> RsvpToken {
        RsvpToken(index: 0, text: "word", sentenceStart: 0, sentenceEnd: 0, pauseWeight: weight, page: 0, visualBreak: nil)
    }

    @Test func pacingMatchesAndroid() {
        #expect(RsvpMath.normalized(260) == 250)
        #expect(RsvpMath.normalized(20) == 100)
        #expect(RsvpMath.normalized(9999) == 600)
        #expect(RsvpMath.displayMillis(token(0), wpm: 250) == 240)
        #expect(RsvpMath.displayMillis(token(3), wpm: 250) == 480)
        #expect(RsvpMath.displayMillis(token(4), wpm: 600) == 250)
    }

    @Test func focusFallsAboutAThirdIntoTheLetters() {
        let parts = RsvpMath.focusParts("“reading,")
        #expect(parts.before == "“re")
        #expect(parts.focus == "a")
        #expect(parts.after == "ding,")
        #expect(RsvpMath.focusParts("…").focus == "…")
        #expect(RsvpMath.focusParts("").focus.isEmpty)
    }

    @Test func wideWordsShrinkWithoutMovingTheAnchor() {
        #expect(RsvpMath.wordScale(before: 10, focus: 10, after: 10, total: 1000) == 1)
        #expect(RsvpMath.wordScale(before: 900, focus: 20, after: 10, total: 1000) < 1)
    }
}

/// Loads HTML into an offscreen WebKit view with the shared reader engine installed.
final class EngineHarness: NSObject, WKNavigationDelegate {
    let view: WKWebView
    let window: PlatformWindow
    private var finished: CheckedContinuation<Void, Never>?

    init(configuration: WKWebViewConfiguration? = nil, size: CGSize = CGSize(width: 900, height: 600)) {
        let config = configuration ?? {
            let config = WKWebViewConfiguration()
            config.defaultWebpagePreferences.allowsContentJavaScript = false
            ReaderEngine.install(in: config.userContentController)
            return config
        }()
        view = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: config)
        #if os(macOS)
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        #else
        window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.addSubview(view)
        #endif
        super.init()
        view.navigationDelegate = self
    }

    func load(html: String) async {
        await withCheckedContinuation { finished = $0; view.loadHTMLString(html, baseURL: nil) }
    }

    func load(url: URL) async {
        await withCheckedContinuation { finished = $0; view.load(URLRequest(url: url)) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finished?.resume()
        finished = nil
    }
}

struct SharedReaderEngineTests {
    @Test func libraryIsBundled() {
        #expect(ReaderEngine.library.contains("window.CloudShelfReader"))
        // Narration timings index these word ordinals; the tokenizer must not drift.
        #expect(ReaderEngine.library.contains("const pattern = /[\\p{L}\\p{N}_]+(?:[’'-][\\p{L}\\p{N}_]+)*/gu"))
    }

    @Test func wordOrdinalsAndRsvpTokensComeFromTheSharedEngine() async throws {
        let harness = EngineHarness()
        await harness.load(html: "<html><body><p>Hello world, it’s 2026. Café-au-lait <b>bold</b>words</p><p>日本語の文章です。</p></body></html>")
        let count = await ReaderEngine.callInt("CloudShelfReader.installNarration(false)", in: harness.view)
        #expect(count == 8)
        let json = try #require(await ReaderEngine.callString("CloudShelfReader.installRsvp()", in: harness.view))
        let install = try JSONDecoder().decode(RsvpInstall.self, from: Data(json.utf8))
        #expect(install.count == 8 && install.visible == 0)
        let windowJSON = try #require(await ReaderEngine.callString("CloudShelfReader.rsvpWindow(0)", in: harness.view))
        let window = try JSONDecoder().decode(RsvpWindow.self, from: Data(windowJSON.utf8))
        #expect(window.tokens.map(\.text).prefix(4) == ["Hello", "world,", "it’s", "2026."])
        #expect(window.token(1)?.pauseWeight == 2)
        #expect(window.token(3)?.pauseWeight == 3)
        #expect(window.token(6)?.pauseWeight == 4)
        #expect(await ReaderEngine.callInt("CloudShelfReader.highlight(1)", in: harness.view) == 0)
        #expect(await ReaderEngine.callString("CloudShelfReader.visibleWords()", in: harness.view) == "0:7")
    }

    @Test func verticalPagesSnapToTheLineGrid() async throws {
        let harness = EngineHarness()
        let text = String(repeating: "吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。", count: 60)
        await harness.load(html: """
        <html style="writing-mode: vertical-rl; overflow-x: auto; overflow-y: hidden; width: 100%; height: 100%; margin: 0">
        <body style="margin: 0; height: 100vh; box-sizing: border-box; padding: 30px 12px 30px 20px; font-size: 20px; line-height: 36px">
        <p>\(text)</p></body></html>
        """)
        let result = try #require(await ReaderEngine.callString("CloudShelfReader.verticalPage(1)", in: harness.view))
        let parts = result.split(separator: ",").compactMap { Int($0) }
        #expect(parts.count == 2)
        #expect(parts.first == 1 && (parts.last ?? 0) >= 1, "verticalPage returned \(result)")
        let stride = await ReaderEngine.call("window.__csVerticalGrid.stride", in: harness.view) as? Double
        #expect(stride.map { $0.truncatingRemainder(dividingBy: 36) < 0.01 } == true)
    }

    /// Checks the engine's word ordinals against a real narration package. Run with
    /// TEST_RUNNER_CLOUDSHELF_NARRATION_FIXTURE=/path/book.epub:/path/narration.json
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CLOUDSHELF_NARRATION_FIXTURE"] != nil))
    func ordinalsMatchServerNarrationTimings() async throws {
        let paths = try #require(ProcessInfo.processInfo.environment["CLOUDSHELF_NARRATION_FIXTURE"]).split(separator: ":").map(String.init)
        let book = try EpubBook(url: URL(fileURLWithPath: paths[0]))
        let manifest = try JSONDecoder().decode(Envelope<NarrationManifest>.self, from: Data(contentsOf: URL(fileURLWithPath: paths[1]))).data
        var checked = 0
        for chapter in manifest.chapters where !chapter.wordStartsMs.isEmpty {
            let spine = try #require(book.chapterIndex(forNarrationHref: chapter.href))
            let harness = EngineHarness(configuration: EpubWebView.configuration(book: book))
            await harness.load(url: EpubSchemeHandler.url(for: book.spine[spine]))
            let count = await ReaderEngine.callInt("CloudShelfReader.installNarration(false)", in: harness.view)
            #expect(count == chapter.wordStartsMs.count, "\(chapter.href)")
            checked += 1
        }
        #expect(checked > 0)
    }
}

/// Collects the layout adapter's page reports.
final class LayoutMessages: NSObject, WKScriptMessageHandler {
    var reports: [[String: Any]] = []

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if let body = message.body as? [String: Any] { reports.append(body) }
    }

    func wait(for event: String, after count: Int = 0) async -> [String: Any]? {
        for _ in 0..<100 {
            if let report = reports.dropFirst(count).first(where: { $0["event"] as? String == event }) { return report }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }
}

struct MacLayoutAdapterTests {
    private func harness(vertical: Bool, messages: LayoutMessages, size: CGSize = CGSize(width: 900, height: 600)) -> EngineHarness {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        ReaderEngine.install(in: config.userContentController)
        let style = ##"{"background":"#18181a","fontScale":1,"text":"#dcdad5","twoColumns":false,"vertical":\##(vertical)}"##
        config.userContentController.addUserScript(EpubScripts.layout(styleJSON: style))
        config.userContentController.add(messages, contentWorld: .defaultClient, name: "reader")
        return EngineHarness(configuration: config, size: size)
    }

    /// A place saved on one screen opens on the page with the same words on another, and is sent back unchanged.
    @Test func aPlaceIsItsFirstWordsOnAnyScreen() async throws {
        let body = (0..<600).map { "<span id=\"w\($0)\">word\($0)</span> and some more text to fill the line." }.joined(separator: " ")
        let html = "<html><body><p>\(body)</p></body></html>"
        let wideMessages = LayoutMessages(), narrowMessages = LayoutMessages()
        let wide = harness(vertical: false, messages: wideMessages)
        let narrow = harness(vertical: false, messages: narrowMessages, size: CGSize(width: 420, height: 700))
        await wide.load(html: html)
        await narrow.load(html: html)
        let wideReady = try #require(await wideMessages.wait(for: "ready"))
        let narrowReady = try #require(await narrowMessages.wait(for: "ready"))
        let widePages = try #require(wideReady["pages"] as? Int), narrowPages = try #require(narrowReady["pages"] as? Int)
        #expect(widePages > 3 && narrowPages > widePages)

        _ = await ReaderEngine.call("CS.goTo(\(widePages - 2))", in: wide.view)
        let offset = try #require(await ReaderEngine.callInt("CS.placeStart()", in: wide.view))
        #expect(offset > 0)

        let seen = narrowMessages.reports.count
        _ = await ReaderEngine.call("CS.goToOffset(\(offset), 0)", in: narrow.view)
        let moved = try #require(await narrowMessages.wait(for: "page", after: seen))
        let page = try #require(moved["page"] as? Int)
        // The narrow page starts at or before those words and the next one starts after them.
        let here = try #require(await ReaderEngine.callInt("CloudShelfReader.pageStart(\(page))", in: narrow.view))
        let next = try #require(await ReaderEngine.callInt("CloudShelfReader.pageStart(\(page + 1))", in: narrow.view))
        #expect(here <= offset && offset < next)
        // Until a page turn, this screen sends the place it was given, not its own page start.
        #expect(await ReaderEngine.callInt("CS.placeStart()", in: narrow.view) == offset)
        _ = await ReaderEngine.call("CS.goTo(\(page + 1))", in: narrow.view)
        #expect(await ReaderEngine.callInt("CS.placeStart()", in: narrow.view) == next)
    }

    @Test func aRelayoutKeepsTheWordsNotTheFraction() async throws {
        let messages = LayoutMessages()
        let harness = harness(vertical: false, messages: messages)
        let text = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 400)
        await harness.load(html: "<html><body><p>\(text)</p></body></html>")
        _ = try #require(await messages.wait(for: "ready"))
        _ = await ReaderEngine.call("CS.goTo(3)", in: harness.view)
        let offset = try #require(await ReaderEngine.callInt("CS.placeStart()", in: harness.view))
        let seen = messages.reports.count
        let style = ##"{"background":"#18181a","fontScale":1.6,"text":"#dcdad5","twoColumns":false,"vertical":false}"##
        _ = await ReaderEngine.call("CS.restyle(\(style))", in: harness.view)
        let laidOut = try #require(await messages.wait(for: "layout", after: seen))
        let page = try #require(laidOut["page"] as? Int)
        #expect(await ReaderEngine.callInt("CloudShelfReader.pageOfOffset(\(offset))", in: harness.view) == page)
        #expect(await ReaderEngine.callInt("CS.placeStart()", in: harness.view) == offset)
    }

    @Test func horizontalChaptersPageThroughTheSharedFill() async throws {
        let messages = LayoutMessages()
        let harness = harness(vertical: false, messages: messages)
        let text = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 400)
        await harness.load(html: "<html><body><p id=\"start\">Start.</p><p>\(text)</p><p id=\"end\">End.</p></body></html>")
        let ready = try #require(await messages.wait(for: "ready"))
        let pages = try #require(ready["pages"] as? Int)
        #expect(pages > 2)
        let seen = messages.reports.count
        _ = await ReaderEngine.call("CS.goTo(2)", in: harness.view)
        let moved = try #require(await messages.wait(for: "page", after: seen))
        #expect(moved["page"] as? Int == 2)
        let scroll = await ReaderEngine.call("window.scrollX", in: harness.view) as? Double
        #expect(abs((scroll ?? 0) - 2 * 900) < 0.5)
        let endPage = await ReaderEngine.callInt("CloudShelfReader.pageOf(document.getElementById('end'))", in: harness.view)
        #expect(endPage == pages - 1)
    }

    @Test func verticalChaptersPageOnTheSharedLineGrid() async throws {
        let messages = LayoutMessages()
        let harness = harness(vertical: true, messages: messages)
        let text = String(repeating: "吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。", count: 80)
        await harness.load(html: "<html lang=\"ja\"><body><p>\(text)</p><p id=\"end\">終</p></body></html>")
        let ready = try #require(await messages.wait(for: "ready"))
        let pages = try #require(ready["pages"] as? Int)
        #expect(pages > 2)
        let seen = messages.reports.count
        _ = await ReaderEngine.call("CS.goTo(1)", in: harness.view)
        let moved = try #require(await messages.wait(for: "page", after: seen))
        #expect(moved["page"] as? Int == 1)
        let grid = try #require(await ReaderEngine.call("JSON.stringify(window.__csVerticalGrid)", in: harness.view) as? String)
        let values = try #require(try JSONSerialization.jsonObject(with: Data(grid.utf8)) as? [String: Any])
        let pitch = try #require(values["pitch"] as? Double), stride = try #require(values["stride"] as? Double)
        #expect(abs(stride / pitch - (stride / pitch).rounded()) < 0.001)
        #expect(values["lastPage"] as? Int == pages - 1)
        let endPage = await ReaderEngine.callInt("CloudShelfReader.pageOf(document.getElementById('end'))", in: harness.view)
        #expect(endPage == pages - 1)
    }
}

struct EpubMarkupTests {
    @Test func selfClosedXhtmlElementsGetExplicitEndTagsForTheHtmlParser() {
        // Crown's Zero to One: every index anchor is `<a class="hlink" id="ind142a"/>`, which the HTML parser
        // keeps open until the next anchor.
        let input = "<h1 id=\"c01\"><a id=\"page4\"/><a id=\"page5\"/>1</h1>" +
            "<p>Brilliant thinking is rare, but <a class=\"hlink\" id=\"ind142a\"/>courage is in even shorter supply than " +
            "<a class=\"hlink\" id=\"ind285a\" />genius.</p>" +
            "<p><span class=\"anchor\" id=\"s1\"/>Text<br/><img src=\"a.jpg\" alt=\"\"/><hr /></p>" +
            "<p><a href=\"notes.htm#n1\">1</a><svg viewBox=\"0 0 1 1\"><path d=\"M0 0\"/></svg></p>"
        let output = EpubMarkup.closingSelfClosedElements(input)
        #expect(output == "<h1 id=\"c01\"><a id=\"page4\"></a><a id=\"page5\"></a>1</h1>" +
            "<p>Brilliant thinking is rare, but <a class=\"hlink\" id=\"ind142a\"></a>courage is in even shorter supply than " +
            "<a class=\"hlink\" id=\"ind285a\"></a>genius.</p>" +
            "<p><span class=\"anchor\" id=\"s1\"></span>Text<br/><img src=\"a.jpg\" alt=\"\"/><hr /></p>" +
            "<p><a href=\"notes.htm#n1\">1</a><svg viewBox=\"0 0 1 1\"><path d=\"M0 0\"></path></svg></p>")
    }

    @Test func voidElementsAndClosedMarkupAreUntouched() {
        let untouched = "<p>One<br/>two<br />three<img src=\"x\"/><a id=\"n\"></a><a href=\"#n\">n</a></p><meta charset=\"utf-8\"/><link rel=\"stylesheet\" href=\"a.css\"/>"
        #expect(EpubMarkup.closingSelfClosedElements(untouched) == untouched)
        #expect(EpubMarkup.closingSelfClosedElements("<A ID=\"X\"/><BR/>") == "<A ID=\"X\"></A><BR/>")
        #expect(EpubMarkup.closingSelfClosedElements("<a id=\"slash\" href=\"a/b/\"/>") == "<a id=\"slash\" href=\"a/b/\"></a>")
    }
}
