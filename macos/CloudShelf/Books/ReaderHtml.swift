import Foundation

/// The reader's own style block, a port of Android's `feature/books/ReaderHtml.kt`. A chapter is served
/// with this block written into its head, so pages are CSS columns (horizontal text) or a measured line
/// grid (vertical Japanese) with the reader's typography, whatever the publisher's CSS says.
///
/// Android's WebView scales text with its `textZoom` setting. WKWebView has none, so `zoomInCSS` writes
/// the Text size into the font size and the vertical line pitch instead. With it off the output is
/// Android's, character for character, which the tests pin.
nonisolated enum ReaderHtml {
    static func themeCss(_ theme: ReaderTheme) -> String {
        let base = """
        :root { color-scheme: \(theme.isDark ? "dark" : "light");
          --cloudshelf-page: \(theme.pageHex); --cloudshelf-text: \(theme.inkHex);
          --cloudshelf-accent: \(theme.accentHex); }
        html, body { background: var(--cloudshelf-page) !important; color: var(--cloudshelf-text) !important; }
        p, li, blockquote, h1, h2, h3, h4, h5, h6 { color: var(--cloudshelf-text) !important; }
        a[href] { color: var(--cloudshelf-accent) !important; text-decoration: underline; }
        ::selection { background: var(--cloudshelf-accent); color: var(--cloudshelf-page); }
        """
        guard theme == .eink else { return base }
        return base + "\n" + """
        body *, body *::before, body *::after { animation: none !important; transition: none !important;
          background-color: transparent !important; background-image: none !important; opacity: 1 !important;
          box-shadow: none !important; text-shadow: none !important; filter: none !important; }
        """
    }

    static let narrationCss = """
    .cs-narration-word { background: color-mix(in srgb, var(--cloudshelf-accent) 58%, var(--cloudshelf-page)) !important;
      color: var(--cloudshelf-text) !important; border-radius: .18em; box-decoration-break: clone;
      -webkit-box-decoration-break: clone; }
    """

    /// The page's bottom margin in CSS px: room for the small page number when it is on, else the top's 12.
    static func bottomMarginPx(_ settings: ReaderSettings, _ layout: ResolvedReaderLayout) -> Int {
        if layout.vertical { return settings.pageNumber ? max(settings.pageMarginPx, ReaderSettings.pageNumberMarginPx) : settings.pageMarginPx }
        return settings.pageNumber ? ReaderSettings.pageNumberMarginPx : 12
    }

    /// A length scaled by the Text size, printed without trailing zeros.
    private static func scaled(_ px: Int, _ settings: ReaderSettings, _ zoomInCSS: Bool) -> String {
        guard zoomInCSS, settings.textZoom != 100 else { return "\(px)" }
        return trimmed(Double(px) * Double(settings.textZoom) / 100, places: 3)
    }

    private static func trimmed(_ value: Double, places: Int) -> String {
        var text = String(format: "%.\(places)f", locale: Locale(identifier: "en_US_POSIX"), value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// `columns` is how many pages share the screen: 1, or 2 for facing pages. One screen is still one
    /// scroll stride, so a turn, a page number and every page rule in the reader script count whole pairs.
    static func typographyCss(_ settings: ReaderSettings, _ layout: ResolvedReaderLayout = .horizontal, columns: Int = 1,
                              zoomInCSS: Bool = false) -> String {
        let lineHeight = trimmed(settings.lineHeight, places: 2)
        let margin = settings.pageMarginPx
        let bottom = bottomMarginPx(settings, layout)
        let pages = min(max(columns, 1), 2)
        // Two columns of (100vw - 4m) / 2 with a 2m gap: each pair is exactly one viewport wide.
        let columnWidth = pages == 2 ? "calc(50vw - \(margin * 2)px)" : "calc(100vw - \(margin * 2)px)"
        // Vertical lines sit on a grid so page strides are exact multiples of the line pitch.
        let verticalLineHeight = "\(scaled(settings.verticalLinePitchPx, settings, zoomInCSS))px"
        let fontSize = scaled(ReaderSettings.bodyFontPx, settings, zoomInCSS)
        let family = settings.font.cssFamily
        let geometry = layout.vertical ? """
        body { padding: \(margin)px 12px \(bottom)px 20px !important;
          column-width: auto !important; column-count: auto !important; column-gap: normal !important;
          font-family: \(family) !important; font-size: \(fontSize)px !important; line-height: \(verticalLineHeight) !important; }
        body::after { display: none !important; }
        """ : """
        body { padding: 12px \(margin)px \(bottom)px !important;
          column-width: \(columnWidth) !important; column-gap: \(margin * 2)px !important;
          font-family: \(family) !important; font-size: \(fontSize)px !important; line-height: \(lineHeight) !important; }
        body::after { width: calc(100% + \(margin)px); }
        """
        let textLineHeight = layout.vertical ? verticalLineHeight : lineHeight
        // Vertical text cannot leave a gap between the pages of a pair (it is one line flow), so a faint
        // rule in the leading between the two middle lines marks the spine; the page script places it.
        let spine: String
        if pages == 2 && layout.vertical {
            spine = """
            html { --cs-pages: 2; }
            body::before { content: ""; position: fixed; top: \(margin)px; bottom: \(bottom)px; width: 1px;
              left: var(--cs-spine-left, 50vw); pointer-events: none; z-index: 2147483646;
              background: color-mix(in srgb, var(--cloudshelf-text) 22%, transparent); }
            """ + "\n"
        } else {
            spine = pages == 2 ? "html { --cs-pages: 2; }\n" : ""
        }
        return geometry + "\n" + spine + """
        p, li, blockquote { font-family: \(family) !important;
          font-size: 1em !important; line-height: \(textLineHeight) !important; }
        h1, h2, h3, h4, h5, h6 { font-family: \(family) !important; }
        """
    }

    /// HTML void elements, the only tags the HTML parser closes on its own.
    private static let voidElements: Set<String> = [
        "area", "base", "basefont", "bgsound", "br", "col", "embed", "frame", "hr", "img", "input", "keygen", "link",
        "meta", "param", "source", "track", "wbr",
    ]

    /// Publication documents are XHTML, where `<a id="note3"/>` is an empty anchor. The reader serves them
    /// as text/html so its own markup can be written in, and the HTML parser reads that as an unclosed start
    /// tag. Writing an explicit end tag means the same thing in both parsers; void elements are left alone.
    static func closeSelfClosingElements(_ html: String) -> String {
        html.replacing(/<([A-Za-z][A-Za-z0-9:_.-]*)((?:\s+[^<>]*?)?)\s*\/>/) { match in
            let name = String(match.output.1)
            if voidElements.contains(name.lowercased()) { return String(match.output.0) }
            return "<\(name)\(match.output.2)></\(name)>"
        }
    }

    /// Reader-owned styles override publisher page geometry without enabling publication scripts or
    /// remote resources (`readableEpubHtml`).
    static func readable(_ html: String, settings: ReaderSettings = ReaderSettings(), layout: ResolvedReaderLayout = .horizontal,
                         columns: Int = 1, zoomInCSS: Bool = false) -> String {
        let rootWriting = layout.vertical
            ? "writing-mode: vertical-rl !important; -webkit-writing-mode: vertical-rl !important; text-orientation: mixed !important;"
            : "writing-mode: horizontal-tb !important; -webkit-writing-mode: horizontal-tb !important;"
        let bodyGeometry = layout.vertical ? """
        width: auto !important; min-width: 100vw !important; max-width: none !important; height: 100vh !important;
        writing-mode: vertical-rl !important; -webkit-writing-mode: vertical-rl !important;
        text-orientation: mixed !important; column-fill: auto !important;
        """ : """
        width: 100vw !important; min-width: 0 !important; max-width: none !important; height: 100vh !important;
        writing-mode: horizontal-tb !important; -webkit-writing-mode: horizontal-tb !important;
        column-fill: auto !important;
        """
        let pitch = scaled(settings.verticalLinePitchPx, settings, zoomInCSS)
        let doublePitch = scaled(settings.verticalLinePitchPx * 2, settings, zoomInCSS)
        // Every vertical block sits on the line grid: no block margins, headings two lines tall with a
        // one-line spacer line box before and after, and fixed gutters that hide the neighbouring
        // page's lines inside the margins.
        let blockMargins = layout.vertical ? """
        p, h1, h2, h3, h4, h5, h6, div, section, article, aside, header, footer, blockquote, ul, ol, dl, li, dd, dt,
        figure, figcaption, table, pre, hr { margin-block: 0 !important; padding-block: 0 !important; border-block-width: 0 !important; }
        p { text-align: start !important; }
        p.cs-indent { text-indent: 1em !important; }
        h1, h2, h3, h4, h5, h6 { line-height: \(doublePitch)px !important; }
        h1::before, h2::before, h3::before, h4::before, h5::before, h6::before, hr::before,
        h1::after, h2::after, h3::after, h4::after, h5::after, h6::after { content: "\\200B"; display: block;
          line-height: \(pitch)px !important; margin: 0 !important; padding: 0 !important; }
        hr { block-size: auto !important; border: 0 !important; }
        html::before, html::after { content: ""; position: fixed; top: 0; bottom: 0; z-index: 2147483647;
          pointer-events: none; background: var(--cloudshelf-page); }
        html::before { left: 0; width: var(--cs-gutter-left, 0px); }
        html::after { right: 0; width: var(--cs-gutter-right, 0px); }
        """ : """
        body > :last-child { margin-bottom: 0 !important; padding-bottom: 0 !important; }
        body > :last-child p:last-child { margin-bottom: 0 !important; }
        p { margin-top: 0 !important; margin-bottom: .65em !important; text-align: start !important; }
        h1, h2, h3 { margin-top: .6em !important; margin-bottom: .65em !important; line-height: 1.2 !important; }
        """
        let imageGeometry = layout.vertical
            ? "display: block !important; max-width: var(--cs-text-extent, calc(100vw - 40px)) !important; max-height: 100% !important;"
            : "max-width: 100% !important; max-height: calc(100vh - \(12 + bottomMarginPx(settings, layout) + 8)px) !important;"
        let viewport = layout.vertical ? "width=device-width, initial-scale=1, minimum-scale=1, maximum-scale=1"
            : "width=device-width, initial-scale=1"
        // iOS enlarges text it judges too small for the screen, which would change the page count.
        let sizeAdjust = zoomInCSS ? "\nhtml { -webkit-text-size-adjust: 100% !important; text-size-adjust: 100% !important; }" : ""
        let style = """
        <meta name="viewport" content="\(viewport)"><style id="cloudshelf-reader">
        html { margin: 0 !important; padding: 0 !important; width: 100% !important; height: 100% !important;
          \(rootWriting)
          overflow-x: auto !important; overflow-y: hidden !important;
          /* The reader owns page drags. The page never pans by itself. */
          touch-action: none !important; overscroll-behavior: none !important;
          /* A long press picks a paragraph for the reader's own selection card instead. */
          -webkit-user-select: none !important; user-select: none !important; -webkit-touch-callout: none !important; }
        body { box-sizing: border-box !important; \(bodyGeometry)
          margin: 0 !important; overflow: visible !important;
          orphans: 2; widows: 2; overflow-wrap: anywhere; }
        /* Include trailing padding in the final page range. */
        body::after { content: ""; display: block; }
        \(blockMargins)
        img, svg { box-sizing: border-box !important; \(imageGeometry)
          width: auto !important; height: auto !important; object-fit: contain !important; }
        .cover { margin: 0 !important; padding: 0 !important; text-align: center !important; text-indent: 0 !important; }
        table { max-width: 100% !important; } pre { white-space: pre-wrap !important; }
        \(typographyCss(settings, layout, columns: columns, zoomInCSS: zoomInCSS))
        \(themeCss(settings.theme))
        \(narrationCss)\(sizeAdjust)
        </style>
        """
        let document = closeSelfClosingElements(html)
        // Insert literally, just before the head closes, or first when there is no head.
        if let head = document.firstRange(of: /(?i)<\/head\s*>/) {
            return String(document[..<head.lowerBound]) + style + String(document[head.lowerBound...])
        }
        return style + document
    }
}
