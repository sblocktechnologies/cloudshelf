package com.sblock.cloudshelf.feature.books

import com.sblock.cloudshelf.ui.theme.AppTheme
import java.util.Locale

internal fun readerThemeCss(theme: AppTheme): String {
    val base = """
        :root { color-scheme: ${if (theme.dark) "dark" else "light"};
          --cloudshelf-page: ${theme.pageCss}; --cloudshelf-text: ${theme.inkCss};
          --cloudshelf-accent: ${theme.accentCss}; }
        html, body { background: var(--cloudshelf-page) !important; color: var(--cloudshelf-text) !important; }
        p, li, blockquote, h1, h2, h3, h4, h5, h6 { color: var(--cloudshelf-text) !important; }
        a[href] { color: var(--cloudshelf-accent) !important; text-decoration: underline; }
        ::selection { background: var(--cloudshelf-accent); color: var(--cloudshelf-page); }
    """.trimIndent()
    if (theme != AppTheme.E_INK) return base
    return base + "\n" + """
        body *, body *::before, body *::after { animation: none !important; transition: none !important;
          background-color: transparent !important; background-image: none !important; opacity: 1 !important;
          box-shadow: none !important; text-shadow: none !important; filter: none !important; }
    """.trimIndent()
}

internal fun readerNarrationCss(): String = """
    .cs-narration-word { background: color-mix(in srgb, var(--cloudshelf-accent) 58%, var(--cloudshelf-page)) !important;
      color: var(--cloudshelf-text) !important; border-radius: .18em; box-decoration-break: clone;
      -webkit-box-decoration-break: clone; }
""".trimIndent()

/** The page's bottom margin in CSS px: room for the small page number when it is on, else the top's 12. */
internal fun readerBottomMarginPx(settings: ReaderSettings, layout: ResolvedReaderLayout): Int = when {
    layout.vertical -> if (settings.pageNumber) maxOf(settings.pageMarginPx, PAGE_NUMBER_MARGIN_PX) else settings.pageMarginPx
    settings.pageNumber -> PAGE_NUMBER_MARGIN_PX
    else -> 12
}

/** A bottom margin that holds the page number (about 20 dp high) with a little room above it. */
internal const val PAGE_NUMBER_MARGIN_PX = 24

/**
 * [columns] is how many pages share the screen: 1, or 2 for facing pages. One screen is still one
 * scroll stride, so a turn, a page number and every page rule in the reader script count whole pairs.
 */
internal fun readerTypographyCss(
    settings: ReaderSettings,
    layout: ResolvedReaderLayout = ResolvedReaderLayout.HORIZONTAL,
    columns: Int = 1,
): String {
    val lineHeight = String.format(Locale.ROOT, "%.2f", settings.lineHeight).trimEnd('0').trimEnd('.')
    val margin = settings.pageMarginPx
    val bottom = readerBottomMarginPx(settings, layout)
    val pages = columns.coerceIn(1, 2)
    // Two columns of (100vw - 4m) / 2 with a 2m gap: each pair is exactly one viewport wide.
    val columnWidth = if (pages == 2) "calc(50vw - ${margin * 2}px)" else "calc(100vw - ${margin * 2}px)"
    // Vertical lines sit on a whole-pixel grid so page strides are exact multiples of the line pitch.
    val pitch = verticalLinePitchPx(settings)
    val verticalLineHeight = "${pitch}px"
    val geometry = if (layout.vertical) """
        body { padding: ${margin}px 12px ${bottom}px 20px !important;
          column-width: auto !important; column-count: auto !important; column-gap: normal !important;
          font-family: ${settings.font.cssFamily} !important; font-size: ${READER_BODY_FONT_PX}px !important; line-height: $verticalLineHeight !important; }
        body::after { display: none !important; }
    """.trimIndent() else """
        body { padding: 12px ${margin}px ${bottom}px !important;
          column-width: $columnWidth !important; column-gap: ${margin * 2}px !important;
          font-family: ${settings.font.cssFamily} !important; font-size: 20px !important; line-height: $lineHeight !important; }
        body::after { width: calc(100% + ${margin}px); }
    """.trimIndent()
    val textLineHeight = if (layout.vertical) verticalLineHeight else lineHeight
    // Vertical text cannot leave a gap between the pages of a pair (it is one line flow), so a faint
    // rule in the leading between the two middle lines marks the spine; the page script places it.
    val spine = if (pages == 2 && layout.vertical) """
        html { --cs-pages: 2; }
        body::before { content: ""; position: fixed; top: ${margin}px; bottom: ${bottom}px; width: 1px;
          left: var(--cs-spine-left, 50vw); pointer-events: none; z-index: 2147483646;
          background: color-mix(in srgb, var(--cloudshelf-text) 22%, transparent); }
    """.trimIndent() + "\n" else if (pages == 2) "html { --cs-pages: 2; }\n" else ""
    return geometry + "\n" + spine + """
        p, li, blockquote { font-family: ${settings.font.cssFamily} !important;
          font-size: 1em !important; line-height: $textLineHeight !important; }
        h1, h2, h3, h4, h5, h6 { font-family: ${settings.font.cssFamily} !important; }
    """.trimIndent()
}

/** HTML void elements, the only tags the HTML parser closes on its own. */
private val VOID_ELEMENTS = setOf(
    "area", "base", "basefont", "bgsound", "br", "col", "embed", "frame", "hr", "img", "input", "keygen", "link",
    "meta", "param", "source", "track", "wbr",
)
private val SELF_CLOSING_TAG = Regex("""<([A-Za-z][A-Za-z0-9:_.-]*)((?:\s+[^<>]*?)?)\s*/>""")

/**
 * Publication documents are XHTML, where `<a id="note3"/>` is an empty anchor. The reader serves them
 * as text/html so its own markup can be injected, and the HTML parser reads that as an unclosed start
 * tag: the anchor swallows the following text, which is then styled as a link, and a self-closed
 * `<span/>`, `<div/>` or `<p/>` swallows the rest of the chapter. Writing an explicit end tag means the
 * same thing in both parsers, and void elements such as `<br/>` and `<img/>` are left alone.
 */
internal fun closeSelfClosingElements(html: String): String = SELF_CLOSING_TAG.replace(html) { match ->
    val name = match.groupValues[1]
    if (name.lowercase(Locale.ROOT) in VOID_ELEMENTS) match.value
    else "<$name${match.groupValues[2]}></$name>"
}

/** Reader-owned styles override publisher page geometry without enabling publication scripts or remote resources. */
internal fun readableEpubHtml(
    html: String,
    settings: ReaderSettings = ReaderSettings(),
    layout: ResolvedReaderLayout = ResolvedReaderLayout.HORIZONTAL,
    columns: Int = 1,
): String {
    val rootWriting = if (layout.vertical) {
        "writing-mode: vertical-rl !important; -webkit-writing-mode: vertical-rl !important; text-orientation: mixed !important;"
    } else {
        "writing-mode: horizontal-tb !important; -webkit-writing-mode: horizontal-tb !important;"
    }
    val bodyGeometry = if (layout.vertical) """
        width: auto !important; min-width: 100vw !important; max-width: none !important; height: 100vh !important;
        writing-mode: vertical-rl !important; -webkit-writing-mode: vertical-rl !important;
        text-orientation: mixed !important; column-fill: auto !important;
    """.trimIndent() else """
        width: 100vw !important; min-width: 0 !important; max-width: none !important; height: 100vh !important;
        writing-mode: horizontal-tb !important; -webkit-writing-mode: horizontal-tb !important;
        column-fill: auto !important;
    """.trimIndent()
    val pitch = verticalLinePitchPx(settings)
    // Every vertical block sits on the line grid: no block margins, headings two lines tall with a
    // one-line spacer line box before and after (margins would not follow WebView text zoom), and
    // fixed gutters that hide the neighbouring page's lines inside the margins.
    val blockMargins = if (layout.vertical) """
        p, h1, h2, h3, h4, h5, h6, div, section, article, aside, header, footer, blockquote, ul, ol, dl, li, dd, dt,
        figure, figcaption, table, pre, hr { margin-block: 0 !important; padding-block: 0 !important; border-block-width: 0 !important; }
        p { text-align: start !important; }
        p.cs-indent { text-indent: 1em !important; }
        h1, h2, h3, h4, h5, h6 { line-height: ${pitch * 2}px !important; }
        h1::before, h2::before, h3::before, h4::before, h5::before, h6::before, hr::before,
        h1::after, h2::after, h3::after, h4::after, h5::after, h6::after { content: "\200B"; display: block;
          line-height: ${pitch}px !important; margin: 0 !important; padding: 0 !important; }
        hr { block-size: auto !important; border: 0 !important; }
        html::before, html::after { content: ""; position: fixed; top: 0; bottom: 0; z-index: 2147483647;
          pointer-events: none; background: var(--cloudshelf-page); }
        html::before { left: 0; width: var(--cs-gutter-left, 0px); }
        html::after { right: 0; width: var(--cs-gutter-right, 0px); }
    """.trimIndent() else """
        body > :last-child { margin-bottom: 0 !important; padding-bottom: 0 !important; }
        body > :last-child p:last-child { margin-bottom: 0 !important; }
        p { margin-top: 0 !important; margin-bottom: .65em !important; text-align: start !important; }
        h1, h2, h3 { margin-top: .6em !important; margin-bottom: .65em !important; line-height: 1.2 !important; }
    """.trimIndent()
    val imageGeometry = if (layout.vertical) {
        "display: block !important; max-width: var(--cs-text-extent, calc(100vw - 40px)) !important; max-height: 100% !important;"
    } else {
        "max-width: 100% !important; max-height: calc(100vh - ${12 + readerBottomMarginPx(settings, layout) + 8}px) !important;"
    }
    // Android WebView lets the page zoom out to 0.25 by default and then inflates the layout viewport
    // to four device widths when content overflows horizontally, which strands the vertical-rl
    // reading start beyond the layout scroll range. Pinning the zoom keeps one viewport.
    val viewport = if (layout.vertical) "width=device-width, initial-scale=1, minimum-scale=1, maximum-scale=1"
        else "width=device-width, initial-scale=1"
    val style = """<meta name="viewport" content="$viewport"><style id="cloudshelf-reader">
        html { margin: 0 !important; padding: 0 !important; width: 100% !important; height: 100% !important;
          $rootWriting
          /* Native WebView scrollTo must scroll the layout viewport, not just pan its
             limited visual viewport (which otherwise stalls after four pages). */
          overflow-x: auto !important; overflow-y: hidden !important;
          /* The native reader owns page drags. Never let Chromium compositor-pan the current page first. */
          touch-action: none !important; overscroll-behavior: none !important;
          /* A long press picks a paragraph for the reader's own selection card instead. */
          -webkit-user-select: none !important; user-select: none !important; -webkit-touch-callout: none !important; }
        body { box-sizing: border-box !important; $bodyGeometry
          margin: 0 !important; overflow: visible !important;
          orphans: 2; widows: 2; overflow-wrap: anywhere; }
        /* Include trailing padding in Chromium's final page range. */
        body::after { content: ""; display: block; }
        $blockMargins
        img, svg { box-sizing: border-box !important; $imageGeometry
          width: auto !important; height: auto !important; object-fit: contain !important; }
        .cover { margin: 0 !important; padding: 0 !important; text-align: center !important; text-indent: 0 !important; }
        table { max-width: 100% !important; } pre { white-space: pre-wrap !important; }
        ${readerTypographyCss(settings, layout, columns)}
        ${readerThemeCss(settings.theme)}
        ${readerNarrationCss()}
        </style>"""
    val closingHead = Regex("</head\\s*>", RegexOption.IGNORE_CASE)
    val document = closeSelfClosingElements(html)
    // Insert literally so CSS characters are never interpreted as regex replacement groups.
    val head = closingHead.find(document)
    return if (head != null) document.substring(0, head.range.first) + style + document.substring(head.range.first)
        else "$style$document"
}
