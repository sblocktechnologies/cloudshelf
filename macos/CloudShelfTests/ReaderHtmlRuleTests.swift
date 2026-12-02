import Foundation
import Testing
@testable import CloudShelf

/// Android's `ReaderHtmlTest`: the style block the text reader writes into every chapter.
struct ReaderHtmlRuleTests {
    private func between(_ text: String, _ start: String, _ end: String) -> String {
        guard let from = text.range(of: start), let to = text.range(of: end, range: from.upperBound..<text.endIndex) else { return "" }
        return String(text[from.upperBound..<to.lowerBound])
    }

    @Test func readerStylesFollowPublisherStylesAndPreservePublication() throws {
        let input = "<html><head><link href='book.css' rel='stylesheet'/></head><body><p id='place'>Text</p><img src='cover.jpg'/></body></html>"
        let output = ReaderHtml.readable(input)
        let css = try #require(output.range(of: "book.css")), reader = try #require(output.range(of: "cloudshelf-reader"))
        let head = try #require(output.range(of: "</head>"))
        #expect(css.lowerBound < reader.lowerBound)
        #expect(reader.lowerBound < head.lowerBound)
        #expect(output.hasSuffix(String(input[try #require(input.range(of: "</head>")).lowerBound...])))
        #expect(!output.contains("<script"))
    }

    @Test func selfClosedXhtmlElementsGetExplicitEndTagsForTheHtmlParser() {
        let input = "<html><head></head><body>" +
            "<h1 id=\"c01\"><a id=\"page4\"/><a id=\"page5\"/>1</h1>" +
            "<p>Brilliant thinking is rare, but <a class=\"hlink\" id=\"ind142a\"/>courage is in even shorter supply than " +
            "<a class=\"hlink\" id=\"ind285a\" />genius.</p>" +
            "<p><span class=\"anchor\" id=\"s1\"/>Text<br/><img src=\"a.jpg\" alt=\"\"/><hr /></p>" +
            "<p><a href=\"notes.htm#n1\">1</a><svg viewBox=\"0 0 1 1\"><path d=\"M0 0\"/></svg></p>" +
            "</body></html>"
        let output = ReaderHtml.readable(input)
        #expect(output.contains("<h1 id=\"c01\"><a id=\"page4\"></a><a id=\"page5\"></a>1</h1>"))
        #expect(output.contains("but <a class=\"hlink\" id=\"ind142a\"></a>courage"))
        #expect(output.contains("than <a class=\"hlink\" id=\"ind285a\"></a>genius."))
        #expect(output.contains("<span class=\"anchor\" id=\"s1\"></span>Text<br/><img src=\"a.jpg\" alt=\"\"/><hr /></p>"))
        #expect(output.contains("<a href=\"notes.htm#n1\">1</a>"))
        #expect(output.contains("<path d=\"M0 0\"></path>"))
        #expect(!output.contains("/>courage"))
        // Only real links are coloured and underlined; bare anchors keep the body text style.
        #expect(output.contains("a[href] { color: var(--cloudshelf-accent) !important; text-decoration: underline; }"))
        #expect(!output.contains("\na { color"))
    }

    @Test func closeSelfClosingElementsLeavesVoidElementsAndClosedMarkupAlone() {
        let untouched = "<p>One<br/>two<br />three<img src=\"x\"/><a id=\"n\"></a><a href=\"#n\">n</a></p><meta charset=\"utf-8\"/><link rel=\"stylesheet\" href=\"a.css\"/>"
        #expect(ReaderHtml.closeSelfClosingElements(untouched) == untouched)
        #expect(ReaderHtml.closeSelfClosingElements("<A ID=\"X\"/><BR/>") == "<A ID=\"X\"></A><BR/>")
        #expect(ReaderHtml.closeSelfClosingElements("<a id=\"slash\" href=\"a/b/\"/>") == "<a id=\"slash\" href=\"a/b/\"></a>")
    }

    @Test func handlesUppercaseHeadAndMissingHead() {
        #expect(ReaderHtml.readable("<HEAD></HEAD><BODY>Text</BODY>").contains("</style></HEAD>"))
        #expect(ReaderHtml.readable("<p>Text</p>").hasSuffix("<p>Text</p>"))
    }

    @Test func rootAllowsScrollingThroughEveryColumn() {
        let output = ReaderHtml.readable("<html><head></head><body>Long chapter</body></html>")
        let root = between(output, "html {", "}")
        #expect(root.contains("overflow-x: auto !important"))
        #expect(root.contains("overflow-y: hidden !important"))
        #expect(root.contains("touch-action: none !important"))
        #expect(root.contains("overscroll-behavior: none !important"))
        #expect(!root.contains("overflow: hidden"))
        #expect(root.contains("user-select: none !important"))
        #expect(root.contains("-webkit-touch-callout: none !important"))
        #expect(!output.contains("<script"))
    }

    @Test func viewportGeometryAndDefaultTypographyAreExplicit() {
        let output = ReaderHtml.readable("<html><head></head><body/></html>")
        for expected in [
            "width=device-width", "box-sizing: border-box !important", "max-height: calc(100vh - 44px) !important",
            "object-fit: contain !important", "column-fill: auto !important", "writing-mode: horizontal-tb !important",
            "padding: 12px 32px 24px !important", "column-gap: 64px !important", "body::after { width: calc(100% + 32px); }",
            "font-family: serif !important", "line-height: 1.45 !important",
        ] {
            #expect(output.contains(expected), "\(expected)")
        }
        #expect(!output.contains("#fff"))
        #expect(!output.contains("#000"))
    }

    @Test func verticalJapaneseUsesNormalUnicodeWithNativeHorizontalOverflow() {
        let output = ReaderHtml.readable("<html><head></head><body><p>「森」ー日本語</p></body></html>",
                                         settings: ReaderSettings(lineHeightPercent: 155, pageMarginPx: 40), layout: .verticalJapanese)
        for expected in [
            "writing-mode: vertical-rl !important", "text-orientation: mixed !important",
            "content=\"width=device-width, initial-scale=1, minimum-scale=1, maximum-scale=1\"",
            "padding: 40px 12px 40px 20px !important", "column-width: auto !important",
            // 20px body text with a 1.55 line height is a 31px grid.
            "line-height: 31px !important", "h1, h2, h3, h4, h5, h6 { line-height: 62px !important; }",
            "h1::before, h2::before, h3::before, h4::before, h5::before, h6::before, hr::before,",
            "content: \"\\200B\"; display: block;", "line-height: 31px !important; margin: 0 !important; padding: 0 !important; }",
            "margin-block: 0 !important; padding-block: 0 !important", "p.cs-indent { text-indent: 1em !important; }",
            "html::before { left: 0; width: var(--cs-gutter-left, 0px); }", "html::after { right: 0; width: var(--cs-gutter-right, 0px); }",
            "max-width: var(--cs-text-extent, calc(100vw - 40px)) !important",
        ] {
            #expect(output.contains(expected), "\(expected)")
        }
        #expect(!output.contains("margin-block: 31px"))
        #expect(!output.contains("margin-block-end: .65em"))
        #expect(!output.contains("line-height: 1.55 !important"))
        #expect(output.hasSuffix("<body><p>「森」ー日本語</p></body></html>"))
        #expect(!output.contains("︒"))
        #expect(!output.contains("﹁"))
    }

    @Test func exactVerticalTypographyCssUsesTopAndBottomMargins() {
        #expect(ReaderHtml.typographyCss(ReaderSettings(textZoom: 100, lineHeightPercent: 165, pageMarginPx: 40, font: .sansSerif), .verticalJapanese) ==
            "body { padding: 40px 12px 40px 20px !important;\n" +
            "  column-width: auto !important; column-count: auto !important; column-gap: normal !important;\n" +
            "  font-family: sans-serif !important; font-size: 20px !important; line-height: 33px !important; }\n" +
            "body::after { display: none !important; }\n" +
            "p, li, blockquote { font-family: sans-serif !important;\n" +
            "  font-size: 1em !important; line-height: 33px !important; }\n" +
            "h1, h2, h3, h4, h5, h6 { font-family: sans-serif !important; }")
    }

    @Test func exactThemeCss() {
        func base(_ scheme: String, _ page: String, _ ink: String, _ accent: String) -> String {
            ":root { color-scheme: \(scheme);\n" +
                "  --cloudshelf-page: \(page); --cloudshelf-text: \(ink);\n" +
                "  --cloudshelf-accent: \(accent); }\n" +
                "html, body { background: var(--cloudshelf-page) !important; color: var(--cloudshelf-text) !important; }\n" +
                "p, li, blockquote, h1, h2, h3, h4, h5, h6 { color: var(--cloudshelf-text) !important; }\n" +
                "a[href] { color: var(--cloudshelf-accent) !important; text-decoration: underline; }\n" +
                "::selection { background: var(--cloudshelf-accent); color: var(--cloudshelf-page); }"
        }
        #expect(ReaderHtml.themeCss(.paper) == base("light", "#F6F0E4", "#332F29", "#765A36"))
        #expect(ReaderHtml.themeCss(.night) == base("dark", "#2B2926", "#E7DDC9", "#C9A66B"))
        #expect(ReaderHtml.themeCss(.daylight) == base("light", "#F7F9FD", "#101828", "#0B57D0"))
        #expect(ReaderHtml.themeCss(.midnight) == base("dark", "#07111F", "#EAF1FA", "#8AB4FF"))
        // E-ink has no decorative effects.
        #expect(ReaderHtml.themeCss(.eink) == base("light", "#F2F2EF", "#20201E", "#3A3A36") + "\n" +
            "body *, body *::before, body *::after { animation: none !important; transition: none !important;\n" +
            "  background-color: transparent !important; background-image: none !important; opacity: 1 !important;\n" +
            "  box-shadow: none !important; text-shadow: none !important; filter: none !important; }")
    }

    @Test func narrationWordCssUsesReaderColorsAndOverridesEInkTransparency() throws {
        let output = ReaderHtml.readable("<html><head></head><body>Text</body></html>", settings: ReaderSettings(theme: .eink))
        #expect(!output.contains(".cs-narration-sentence"))
        let eink = try #require(output.range(of: "body *, body *::before")), word = try #require(output.range(of: ".cs-narration-word"))
        #expect(eink.lowerBound < word.lowerBound)
        #expect(!ReaderHtml.themeCss(.paper).contains("cs-narration"))
        #expect(ReaderHtml.narrationCss.contains("color-mix(in srgb, var(--cloudshelf-accent) 58%, var(--cloudshelf-page))"))
    }

    @Test func exactTypographyCssUsesSelectedValues() {
        #expect(ReaderHtml.typographyCss(ReaderSettings(lineHeightPercent: 165, pageMarginPx: 40, font: .sansSerif)) ==
            "body { padding: 12px 40px 24px !important;\n" +
            "  column-width: calc(100vw - 80px) !important; column-gap: 80px !important;\n" +
            "  font-family: sans-serif !important; font-size: 20px !important; line-height: 1.65 !important; }\n" +
            "body::after { width: calc(100% + 40px); }\n" +
            "p, li, blockquote { font-family: sans-serif !important;\n" +
            "  font-size: 1em !important; line-height: 1.65 !important; }\n" +
            "h1, h2, h3, h4, h5, h6 { font-family: sans-serif !important; }")
    }

    @Test func twoPagesShareOneViewportWide() {
        let settings = ReaderSettings(pageMarginPx: 32)
        let one = ReaderHtml.typographyCss(settings, .horizontal, columns: 1)
        let two = ReaderHtml.typographyCss(settings, .horizontal, columns: 2)
        #expect(one.contains("column-width: calc(100vw - 64px) !important; column-gap: 64px !important;"))
        // Two columns of 50vw - 2m and a 2m gap: the pair is exactly one viewport, one turn.
        #expect(two.contains("column-width: calc(50vw - 64px) !important; column-gap: 64px !important;"))
        #expect(two.contains("--cs-pages: 2"))
        #expect(!one.contains("--cs-pages"))
        let vertical = ReaderHtml.typographyCss(settings, .verticalJapanese, columns: 2)
        #expect(vertical.contains("--cs-pages: 2"))
        #expect(vertical.contains("left: var(--cs-spine-left, 50vw)"))
        #expect(ReaderHtml.readable("<html><head></head><body>x</body></html>", settings: settings, layout: .horizontal, columns: 2)
            .contains("column-width: calc(50vw - 64px)"))
    }

    @Test func thePageNumberOnlyWidensTheBottomMargin() {
        let on = ReaderSettings(pageMarginPx: 20, pageNumber: true)
        let off = ReaderSettings(pageMarginPx: 20, pageNumber: false)
        #expect(ReaderHtml.typographyCss(on).contains("padding: 12px 20px 24px !important"))
        #expect(ReaderHtml.typographyCss(off).contains("padding: 12px 20px 12px !important"))
        #expect(ReaderHtml.typographyCss(on, .verticalJapanese).contains("padding: 20px 12px 24px 20px !important"))
        #expect(ReaderHtml.typographyCss(off, .verticalJapanese).contains("padding: 20px 12px 20px 20px !important"))
        #expect(ReaderHtml.readable("<html><head></head><body>x</body></html>", settings: off).contains("max-height: calc(100vh - 32px)"))
        #expect(ReaderHtml.readable("<html><head></head><body>x</body></html>", settings: on).contains("user-select: none"))
    }

    /// WKWebView has no text zoom setting, so the Apple apps write the Text size into the lengths
    /// Android's WebView scales by itself: the font size and the vertical line pitch.
    @Test func textSizeIsWrittenIntoTheCssWhereThereIsNoWebViewZoom() {
        let settings = ReaderSettings(textZoom: 110, lineHeightPercent: 145)
        let horizontal = ReaderHtml.typographyCss(settings, zoomInCSS: true)
        #expect(horizontal.contains("font-size: 22px !important; line-height: 1.45 !important;"))
        let vertical = ReaderHtml.readable("<html><head></head><body>x</body></html>", settings: settings, layout: .verticalJapanese, zoomInCSS: true)
        // A 29px pitch at 110% is 31.9px. The page script measures what the browser lays out.
        #expect(vertical.contains("font-size: 22px !important; line-height: 31.9px !important;"))
        #expect(vertical.contains("h1, h2, h3, h4, h5, h6 { line-height: 63.8px !important; }"))
        #expect(vertical.contains("-webkit-text-size-adjust: 100% !important"))
        #expect(ReaderHtml.typographyCss(ReaderSettings(textZoom: 100), zoomInCSS: true).contains("font-size: 20px !important"))
        #expect(ReaderHtml.typographyCss(ReaderSettings(textZoom: 70), zoomInCSS: true).contains("font-size: 14px !important"))
        #expect(ReaderHtml.typographyCss(ReaderSettings(textZoom: 200), zoomInCSS: true).contains("font-size: 40px !important"))
        // Margins, padding and the column gap are never scaled, as on Android.
        #expect(horizontal.contains("padding: 12px 32px 24px !important"))
        #expect(!ReaderHtml.readable("<p>x</p>").contains("text-size-adjust"))
    }
}
