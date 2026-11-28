package com.sblock.cloudshelf.feature.books

import com.sblock.cloudshelf.ui.theme.AppTheme
import org.junit.Assert.*
import org.junit.Test

class ReaderHtmlTest {
    @Test fun readerStylesFollowPublisherStylesAndPreservePublication() {
        val input = "<html><head><link href='book.css' rel='stylesheet'/></head><body><p id='place'>Text</p><img src='cover.jpg'/></body></html>"
        val output = readableEpubHtml(input)
        assertTrue(output.indexOf("book.css") < output.indexOf("cloudshelf-reader"))
        assertTrue(output.indexOf("cloudshelf-reader") < output.indexOf("</head>"))
        assertTrue(output.endsWith(input.substring(input.indexOf("</head>"))))
        assertFalse(output.contains("<script"))
    }

    @Test fun selfClosedXhtmlElementsGetExplicitEndTagsForTheHtmlParser() {
        // Crown's Zero to One: every index anchor is `<a class="hlink" id="ind142a"/>`, which the HTML parser
        // keeps open until the next anchor, so the text between them rendered as underlined links.
        val input = "<html><head></head><body>" +
            "<h1 id=\"c01\"><a id=\"page4\"/><a id=\"page5\"/>1</h1>" +
            "<p>Brilliant thinking is rare, but <a class=\"hlink\" id=\"ind142a\"/>courage is in even shorter supply than " +
            "<a class=\"hlink\" id=\"ind285a\" />genius.</p>" +
            "<p><span class=\"anchor\" id=\"s1\"/>Text<br/><img src=\"a.jpg\" alt=\"\"/><hr /></p>" +
            "<p><a href=\"notes.htm#n1\">1</a><svg viewBox=\"0 0 1 1\"><path d=\"M0 0\"/></svg></p>" +
            "</body></html>"
        val output = readableEpubHtml(input)
        assertTrue(output.contains("<h1 id=\"c01\"><a id=\"page4\"></a><a id=\"page5\"></a>1</h1>"))
        assertTrue(output.contains("but <a class=\"hlink\" id=\"ind142a\"></a>courage"))
        assertTrue(output.contains("than <a class=\"hlink\" id=\"ind285a\"></a>genius."))
        assertTrue(output.contains("<span class=\"anchor\" id=\"s1\"></span>Text<br/><img src=\"a.jpg\" alt=\"\"/><hr /></p>"))
        assertTrue(output.contains("<a href=\"notes.htm#n1\">1</a>"))
        assertTrue(output.contains("<path d=\"M0 0\"></path>"))
        assertFalse(output.contains("/>" + "courage"))
        // Only real links are coloured and underlined; bare anchors keep the body text style.
        assertTrue(output.contains("a[href] { color: var(--cloudshelf-accent) !important; text-decoration: underline; }"))
        assertFalse(output.contains("\na { color"))
    }

    @Test fun closeSelfClosingElementsLeavesVoidElementsAndClosedMarkupAlone() {
        val untouched = "<p>One<br/>two<br />three<img src=\"x\"/><a id=\"n\"></a><a href=\"#n\">n</a></p><meta charset=\"utf-8\"/><link rel=\"stylesheet\" href=\"a.css\"/>"
        assertEquals(untouched, closeSelfClosingElements(untouched))
        assertEquals("<A ID=\"X\"></A><BR/>", closeSelfClosingElements("<A ID=\"X\"/><BR/>"))
        assertEquals("<a id=\"slash\" href=\"a/b/\"></a>", closeSelfClosingElements("<a id=\"slash\" href=\"a/b/\"/>"))
    }

    @Test fun handlesUppercaseHeadAndMissingHead() {
        assertTrue(readableEpubHtml("<HEAD></HEAD><BODY>Text</BODY>").contains("</style></HEAD>"))
        assertTrue(readableEpubHtml("<p>Text</p>").endsWith("<p>Text</p>"))
    }

    @Test fun rootAllowsScrollingThroughEveryColumn() {
        val output = readableEpubHtml("<html><head></head><body>Long chapter</body></html>")
        val root = output.substringAfter("html {").substringBefore("}")
        assertTrue(root.contains("overflow-x: auto !important"))
        assertTrue(root.contains("overflow-y: hidden !important"))
        assertTrue(root.contains("touch-action: none !important"))
        assertTrue(root.contains("overscroll-behavior: none !important"))
        assertFalse(root.contains("overflow: hidden"))
        assertFalse(output.contains("<script"))
    }

    @Test fun viewportGeometryAndDefaultTypographyAreExplicit() {
        val output = readableEpubHtml("<html><head></head><body/></html>")
        assertTrue(output.contains("width=device-width"))
        assertTrue(output.contains("box-sizing: border-box !important"))
        assertTrue(output.contains("max-height: calc(100vh - 44px) !important"))
        assertTrue(output.contains("object-fit: contain !important"))
        assertTrue(output.contains("column-fill: auto !important"))
        assertTrue(output.contains("writing-mode: horizontal-tb !important"))
        assertTrue(output.contains("padding: 12px 32px 24px !important"))
        assertTrue(output.contains("column-gap: 64px !important"))
        assertTrue(output.contains("body::after { width: calc(100% + 32px); }"))
        assertTrue(output.contains("font-family: serif !important"))
        assertTrue(output.contains("line-height: 1.45 !important"))
        assertFalse(output.contains("#fff"))
        assertFalse(output.contains("#000"))
    }

    @Test fun verticalJapaneseUsesNormalUnicodeWithNativeHorizontalOverflow() {
        val output = readableEpubHtml(
            "<html><head></head><body><p>「森」ー日本語</p></body></html>",
            ReaderSettings(lineHeightPercent = 155, pageMarginPx = 40),
            ResolvedReaderLayout.VERTICAL_JAPANESE,
        )
        assertTrue(output.contains("writing-mode: vertical-rl !important"))
        assertTrue(output.contains("text-orientation: mixed !important"))
        assertTrue(output.contains("content=\"width=device-width, initial-scale=1, minimum-scale=1, maximum-scale=1\""))
        assertTrue(output.contains("padding: 40px 12px 40px 20px !important"))
        assertTrue(output.contains("column-width: auto !important"))
        // 20px body text with a 1.55 line height is a 31px grid; WebView text zoom scales it at runtime.
        assertTrue(output.contains("line-height: 31px !important"))
        assertTrue(output.contains("h1, h2, h3, h4, h5, h6 { line-height: 62px !important; }"))
        assertTrue(output.contains("h1::before, h2::before, h3::before, h4::before, h5::before, h6::before, hr::before,"))
        assertTrue(output.contains("content: \"\\200B\"; display: block;"))
        assertTrue(output.contains("line-height: 31px !important; margin: 0 !important; padding: 0 !important; }"))
        assertFalse(output.contains("margin-block: 31px"))
        assertTrue(output.contains("margin-block: 0 !important; padding-block: 0 !important"))
        assertTrue(output.contains("p.cs-indent { text-indent: 1em !important; }"))
        assertTrue(output.contains("html::before { left: 0; width: var(--cs-gutter-left, 0px); }"))
        assertTrue(output.contains("html::after { right: 0; width: var(--cs-gutter-right, 0px); }"))
        assertTrue(output.contains("max-width: var(--cs-text-extent, calc(100vw - 40px)) !important"))
        assertFalse(output.contains("margin-block-end: .65em"))
        assertFalse(output.contains("line-height: 1.55 !important"))
        assertTrue(output.endsWith("<body><p>「森」ー日本語</p></body></html>"))
        assertFalse(output.contains("︒"))
        assertFalse(output.contains("﹁"))
    }

    @Test fun exactVerticalTypographyCssUsesTopAndBottomMargins() {
        assertEquals(
            "body { padding: 40px 12px 40px 20px !important;\n" +
                "  column-width: auto !important; column-count: auto !important; column-gap: normal !important;\n" +
                "  font-family: sans-serif !important; font-size: 20px !important; line-height: 33px !important; }\n" +
                "body::after { display: none !important; }\n" +
                "p, li, blockquote { font-family: sans-serif !important;\n" +
                "  font-size: 1em !important; line-height: 33px !important; }\n" +
                "h1, h2, h3, h4, h5, h6 { font-family: sans-serif !important; }",
            readerTypographyCss(
                ReaderSettings(textZoom = 100, lineHeightPercent = 165, pageMarginPx = 40, font = ReaderFont.SANS_SERIF),
                ResolvedReaderLayout.VERTICAL_JAPANESE,
            ),
        )
    }

    @Test fun exactPaperThemeCss() {
        assertEquals(
            ":root { color-scheme: light;\n" +
                "  --cloudshelf-page: #F6F0E4; --cloudshelf-text: #332F29;\n" +
                "  --cloudshelf-accent: #765A36; }\n" +
                "html, body { background: var(--cloudshelf-page) !important; color: var(--cloudshelf-text) !important; }\n" +
                "p, li, blockquote, h1, h2, h3, h4, h5, h6 { color: var(--cloudshelf-text) !important; }\n" +
                "a[href] { color: var(--cloudshelf-accent) !important; text-decoration: underline; }\n" +
                "::selection { background: var(--cloudshelf-accent); color: var(--cloudshelf-page); }",
            readerThemeCss(AppTheme.PAPER),
        )
    }

    @Test fun exactEInkThemeCssHasNoDecorativeEffects() {
        assertEquals(
            ":root { color-scheme: light;\n" +
                "  --cloudshelf-page: #F2F2EF; --cloudshelf-text: #20201E;\n" +
                "  --cloudshelf-accent: #3A3A36; }\n" +
                "html, body { background: var(--cloudshelf-page) !important; color: var(--cloudshelf-text) !important; }\n" +
                "p, li, blockquote, h1, h2, h3, h4, h5, h6 { color: var(--cloudshelf-text) !important; }\n" +
                "a[href] { color: var(--cloudshelf-accent) !important; text-decoration: underline; }\n" +
                "::selection { background: var(--cloudshelf-accent); color: var(--cloudshelf-page); }\n" +
                "body *, body *::before, body *::after { animation: none !important; transition: none !important;\n" +
                "  background-color: transparent !important; background-image: none !important; opacity: 1 !important;\n" +
                "  box-shadow: none !important; text-shadow: none !important; filter: none !important; }",
            readerThemeCss(AppTheme.E_INK),
        )
    }

    @Test fun exactNightThemeCss() {
        assertEquals(
            ":root { color-scheme: dark;\n" +
                "  --cloudshelf-page: #2B2926; --cloudshelf-text: #E7DDC9;\n" +
                "  --cloudshelf-accent: #C9A66B; }\n" +
                "html, body { background: var(--cloudshelf-page) !important; color: var(--cloudshelf-text) !important; }\n" +
                "p, li, blockquote, h1, h2, h3, h4, h5, h6 { color: var(--cloudshelf-text) !important; }\n" +
                "a[href] { color: var(--cloudshelf-accent) !important; text-decoration: underline; }\n" +
                "::selection { background: var(--cloudshelf-accent); color: var(--cloudshelf-page); }",
            readerThemeCss(AppTheme.NIGHT),
        )
    }

    @Test fun narrationWordCssUsesReaderColorsAndOverridesEInkTransparency() {
        val output = readableEpubHtml("<html><head></head><body>Text</body></html>", ReaderSettings(theme = AppTheme.E_INK))
        assertFalse(output.contains(".cs-narration-sentence"))
        assertTrue(output.contains(".cs-narration-word"))
        assertTrue(output.indexOf("body *, body *::before") < output.indexOf(".cs-narration-word"))
        assertFalse(readerThemeCss(AppTheme.PAPER).contains("cs-narration"))
    }

    @Test fun exactTypographyCssUsesSelectedValues() {
        assertEquals(
            "body { padding: 12px 40px 24px !important;\n" +
                "  column-width: calc(100vw - 80px) !important; column-gap: 80px !important;\n" +
                "  font-family: sans-serif !important; font-size: 20px !important; line-height: 1.65 !important; }\n" +
                "body::after { width: calc(100% + 40px); }\n" +
                "p, li, blockquote { font-family: sans-serif !important;\n" +
                "  font-size: 1em !important; line-height: 1.65 !important; }\n" +
                "h1, h2, h3, h4, h5, h6 { font-family: sans-serif !important; }",
            readerTypographyCss(ReaderSettings(lineHeightPercent = 165, pageMarginPx = 40, font = ReaderFont.SANS_SERIF)),
        )
    }

    @Test fun twoPagesShareOneViewportWide() {
        val settings = ReaderSettings(pageMarginPx = 32)
        val one = readerTypographyCss(settings, ResolvedReaderLayout.HORIZONTAL, columns = 1)
        val two = readerTypographyCss(settings, ResolvedReaderLayout.HORIZONTAL, columns = 2)
        assertTrue(one.contains("column-width: calc(100vw - 64px) !important; column-gap: 64px !important;"))
        // Two columns of 50vw - 2m and a 2m gap: the pair is exactly one viewport, one turn.
        assertTrue(two.contains("column-width: calc(50vw - 64px) !important; column-gap: 64px !important;"))
        assertTrue(two.contains("--cs-pages: 2"))
        assertFalse(one.contains("--cs-pages"))
        val vertical = readerTypographyCss(settings, ResolvedReaderLayout.VERTICAL_JAPANESE, columns = 2)
        assertTrue(vertical.contains("--cs-pages: 2"))
        assertTrue(vertical.contains("left: var(--cs-spine-left, 50vw)"))
        assertTrue(readableEpubHtml("<html><head></head><body>x</body></html>", settings, ResolvedReaderLayout.HORIZONTAL, 2)
            .contains("column-width: calc(50vw - 64px)"))
    }

    @Test fun thePageNumberOnlyWidensTheBottomMargin() {
        val on = ReaderSettings(pageMarginPx = 20, pageNumber = true)
        val off = on.copy(pageNumber = false)
        assertTrue(readerTypographyCss(on).contains("padding: 12px 20px 24px !important"))
        assertTrue(readerTypographyCss(off).contains("padding: 12px 20px 12px !important"))
        assertTrue(readerTypographyCss(on, ResolvedReaderLayout.VERTICAL_JAPANESE).contains("padding: 20px 12px 24px 20px !important"))
        assertTrue(readerTypographyCss(off, ResolvedReaderLayout.VERTICAL_JAPANESE).contains("padding: 20px 12px 20px 20px !important"))
        assertTrue(readableEpubHtml("<html><head></head><body>x</body></html>", off).contains("max-height: calc(100vh - 32px)"))
        assertTrue(readableEpubHtml("<html><head></head><body>x</body></html>", on).contains("user-select: none"))
    }
}
