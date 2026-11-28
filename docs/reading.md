# Reading

CloudShelf reads three formats: EPUB, PDF and CBZ. They all open through one launcher and share one look, with two engines underneath. This page says which format gets what, how PDFs work, and what is not done.

## One reader

Whatever you open, the reader looks and works the same:

- The screen shows the page, edge to edge. A small page number sits in the page's bottom margin, clear of the gesture bar, and takes no band of its own. With two pages up, both readers name the pair, such as "3–4", and the text reader counts its total in pages. **Page number** in Display turns it off in both readers (one setting for every book; on by default, since it costs the page nothing and is the one sign of the place left on screen). A tap on it, or in the middle of the page, brings the bar.
- A tap in the middle brings the bar that every screen has (see [navigation](navigation.md)): Shelf, Contents, Search, Display, More. A strip above it shows the time, the place and the progress, with a slider through the whole book or document. Dragging the slider shows where it would land; the reader goes there when the finger lifts.
- **Display** opens a panel above the bar with the theme, layout, Pages, page-turn animation and page number (and typography for text). **More** holds the rapid reader, listening, timed illustrations and page notes, where the book has them. A page note has the same bar, with Pages, Pen and More (see [drawing screens](navigation.md#drawing-screens-page-notes-and-notebooks)).
- Pages turn with the same curl, and in both readers it follows the finger: a drag lifts the page, the next page shows beneath it, and on release the turn lands if the page went more than a third of the way or was flung, and falls back otherwise. Taps on the left and right thirds turn. Back closes what is open (a panel, then the bar) and then leaves the book.
- A tap on the left or right third of the screen turns the page the moment the finger lifts, including beside the pages. A double tap in the middle third zooms: the page in the page reader, a picture in the text reader (it opens over the page; pinch and drag, double tap for 250%, and a tap or Back closes it). A double tap on text does nothing.
- A long press picks the paragraph under the finger, marks it, and shows it in a card at the foot as selectable text, with **Copy all** (drag the handles to copy part of it). In the page reader the card also has **Reflow from here** where a PDF has reflowed text. Back or the close button puts it away.
- **Pages** in Display sets how many pages share the screen, in both readers: **Auto** shows two pages side by side when both fit at nearly full height, **One** always one, **Two** always two when the screen has room for two panes of 240 dp. It shows only on a screen wide enough for two pages. In the page reader, facing pages meet at the spine, pair as 1 and 2, then 3 and 4 (the first page is not shown alone), and in Manga the first page sits on the right; it shows only in Page and Manga layout, and replaced the Spread layout. In the text reader a page has no fixed shape, so Auto uses the page reader's rule with a comfortable text page, 0.6 as wide as it is tall: an unfolded foldable held wide, a phone on its side and a tablet in landscape get two pages, a phone upright gets one. Two text pages are two columns, and a turn, the page number, the slider, the saved place, search and narration all count whole pairs. Vertical Japanese text pairs right to left, half the lines on each page, with a faint rule at the spine.
- The theme is the app's theme, not the reader's: the same one the shelf wears (see [One theme](navigation.md#one-theme)). The Theme chips in Display change the whole app. The page-turn animation is one setting shared by every book.

A document shows only what it supports. A comic has no search. A scanned PDF has no search.

**Search** looks the same in both readers (`ReaderSearchPanel`): a field across the top, the count with previous and next, and a list of results. Each result says where it is (a PDF page, a book's chapter) and shows the words around the match with the match marked. Choosing one jumps to it; the match is marked on the page, the current one more strongly. Case and runs of space do not matter. Narration appears only on books that have a package.

Underneath there are two engines, which the reader chooses for you:

| Engine | Draws | Formats |
| --- | --- | --- |
| Text reader | Reflowed text in the reader's own typography | EPUB, and a PDF read as reflowed text |
| Page reader | Fixed pages as images | CBZ, and PDF pages |

A PDF opens as its pages, as printed. When its text reads well reflowed, the display page has a **Reading layout** choice: Original pages or Reflowed text. Switching keeps your place. The server decides whether to offer it (see below); a designed book such as a chat-log novel or a picture book keeps its pages only.

## What each format gets

| | EPUB | PDF, original pages | PDF, reflowed text | CBZ |
| --- | --- | --- | --- | --- |
| Contents | Chapters | Outline | Chapters from the outline | No |
| Search | Yes, the whole book, with highlights | Yes, with highlights | Yes, as for an EPUB | No |
| Copy text | Long press a paragraph (Mac: select) | Long press a paragraph (Mac: select) | Long press a paragraph (Mac: select) | No |
| Theme | Page and ink in the app theme | Same, as a tint on light pages | Page and ink in the app theme | Art as drawn; the surround wears the theme |
| Text size, font, spacing | Yes | Zoom | Yes | Zoom |
| Double-tap zoom | Pictures (Mac: double-click) | The page (Mac: pinch or Command +) | Pictures (Mac: double-click) | The page (Mac: pinch or Command +) |
| Page number and slider | Yes | Yes | Yes | Yes |
| Page curl | Yes | Yes | Yes | Yes |
| Rapid reader | Yes | No | Yes | No |
| Narration and timed illustrations | With a package | No | No | No |
| Pen notes | Yes | Yes | Yes | Yes |
| Layouts | Horizontal, Vertical Japanese; Pages Auto, One, Two | Page, Scroll, Manga; Pages Auto, One, Two | Horizontal; Pages Auto, One, Two | Page, Scroll, Manga; Pages Auto, One, Two |
| Manga text lookup | No | No | No | With a text layer |
| Synced place | Chapter and position | PDF page | PDF page | Page |

A PDF in a comics library reads as pages only. It still gets its outline and search.

## How PDFs work

The server keeps the PDF as it is and derives three things from it, each keyed by the file's SHA-256 so a rename keeps them and a changed file loses them:

1. **Summary**: page sizes, the outline, whether the PDF has a text layer, and whether that text reads well reflowed.
2. **Text layer**: every line with its words and their boxes. The page reader uses it for search and for picking a paragraph.
3. **Text edition**: a reflowable EPUB rebuilt from the text layer, for PDFs whose text reads well reflowed. The text reader opens it like any EPUB.

They are made on the first request by poppler's command line tools (`pdftotext`, `pdftohtml`, `pdfimages`, `pdftoppm`) and cached in `pdf-documents/<sha256>/` beside the catalog database. A 300 page book takes one to five seconds; a book with many figures up to fifteen. See [API v1](api-v1.md#pdf-documents) for the routes.

### Which PDFs are offered as reflowed text

Reflow suits books of running prose. It ruins a book whose meaning sits in its layout. The server counts the embedded pictures on each page (`pdfimages -list`): when a quarter or more of the text pages carry three or more pictures, the PDF is a designed book and `text.edition` in its summary is false. Readers then do not show the Reading layout choice, and the text edition route answers 404. Search and paragraph selection still work. In the library on 12 November 2026 this rules out The Beast's Carnival (185 of its 259 pages have three or more pictures) and keeps the other eight text PDFs.

### The text edition

`internal/server/pdf_edition.go` rebuilds the text so it reads like a book, not like a page dump:

- keeps poppler's reading order and splits blocks into paragraphs at indents, short last lines and extra spacing
- drops running headers, footers and page numbers (the same margin text on three or more pages)
- closes words hyphenated at a line end, and joins a paragraph that runs over a page turn
- makes headings from the outline's titles and from larger type
- turns raised small numbers into superscripts and puts footnotes after the paragraph they belong to
- joins a drop cap to its paragraph
- embeds charts, tables and pictures as images, cropped from the page, so they are not lost (up to 160 per book)
- splits the book into chapters at the outline's top entries, or every 20 pages without an outline, and never more than 40 pages a chapter

Inside the EPUB, `OEBPS/cloudshelf-pages.json` maps every PDF page to a chapter and how far into it the page starts. That is how the text view knows which PDF page it is on, opens at a given page, and switches to the pages view in the right place. The synced place of a PDF is always a PDF page, so both views and every device agree.

The EPUB is deterministic: the same PDF and `pdfEditionVersion` give the same bytes. Bump `pdfEditionVersion` whenever the rebuilt text changes, because highlights and narration timings count words in it.

### Without poppler

The server looks for the tools in `popplerDir` from the config, or else on `PATH` and in `/opt/homebrew/bin`, `/usr/local/bin` and `/usr/bin`. If they are missing, the routes answer 503, the `pdf-documents` capability is not advertised, and PDFs still read as pages on Android and the Mac. On macOS install them with `brew install poppler`.

## On Android

- `feature/reader` holds what both engines share: `ReaderLauncher`, the PDF document model and its cache (`PdfDocumentStore`, under `files/documents/<sha256>/`), the page map, page notes, the page curl (`PageCurlPainter`), the detail screen actions and the controls sheet pieces (`ReaderControls.kt`).
- `ComicReaderActivity` is the page reader (`feature/comics/reader`). Its screen mirrors the text reader's: the page alone, edge to edge, with the bar and its place strip drawn over the foot of the page only while they are shown. Around a dark designed page the surround takes the page's edge colour. It renders PDFs with Android's `PdfRenderer` from the downloaded file, so opening a PDF downloads it first, with progress, and verifies it. CBZ still streams page by page.
- A drag in the page reader is a held turn (`PageTurn.hold` in `NativeComicReaderScreen`). It watches touches before the pages do, so it works on a page and beside it, and once it holds the page the page's own taps, long press and zoom do not see the touch. The view model moves to the next page at once (`beginDragTurn`), so it renders under the curl, and saves the place only when the turn lands (`endDragTurn`); a fall back returns to the page it came from, which is still in the cache. Zoomed in, a drag pans. Scroll layout scrolls. With the animation off, and always in E-ink, a swipe turns on lift without a curl. Release uses the text reader's rule (`pageCurlReleaseCompletes`) with the fling speed from a `VelocityTracker`.
- The page reader's Scroll layout (pages running top to bottom) was called Vertical until 14 November 2026. It was renamed because in the text reader Vertical means Japanese vertical text. Only the label changed: it is still stored as `SCROLL`.
- The Pages setting is `reader_pages` (comics) and `reader_pages_book` (books) in `cloudshelf_settings`, beside the default layout, through `ReaderLayoutSettings`. The text reader uses `reader_pages_book` too, so books have one Pages choice in both engines and a PDF keeps it when it switches between its pages and its reflowed text. Comics keep their own, as before. The text reader works out Auto with `textPagesOnScreen` (`feature/books/ReaderLayout.kt`), which calls the page reader's `ReaderLayoutPolicy` with a page shape of 0.6. Two pages are two CSS columns of `50vw - 2 × margin` with a gap of twice the margin, so a pair is exactly one viewport and one scroll stride; nothing else in the paging changed. In vertical text the page script (`verticalPage`, told by `--cs-pages: 2`) keeps an even number of lines and places the spine rule. When the page view changes size so that the number of pages changes (a fold, a rotation), the chapter is laid out again at the saved place. On the first read after the update, a saved Spread or Manga layout becomes Two, so nobody's screen changes; a layout saved as "SPREAD" (also what the Mac app syncs) reads as Page. Comics learn their page shape from the image headers of a local CBZ, or from the first page drawn when streamed, so Auto works for them as for PDFs.
- Page turns do not wait for rendering: once a page is shown and its turn has finished playing, the view model renders two turns ahead and one back into the page cache (`prefetchTurns`). The curl draws the outgoing pages straight from their images, with no snapshot.
- In the text reader, a tap or fling turn copies the page off the screen with `PixelCopy` (`BookPageView.captureForTurn`) before it curls, as a drag already did. Redrawing the WebView into an image on the UI thread held each turn up by 40 to 126 ms on the emulator.
- Debug builds time every page turn in both readers (`TurnFrames`): `adb logcat -s TurnFrames` prints one line per turn with the frame count, late frames, and the UI-thread and GPU time per frame. A held turn in the page reader is labelled `pages drag` and says whether it landed or fell back.
- Fast flipping: in the text reader a tap on a side third turns as the finger lifts, as in the page reader. A tap or swipe made while a page is still turning (or being copied to turn) is queued, in order, never dropped or doubled: the turn under way lands quickly (110 ms for a whole curl instead of 260) and the next starts as it lands (`BookReaderActivity.queuedTurns`, `BookPageView.hurry`). Going to a chapter, a search result or a new layout drops what is queued; so does a turn that falls back, or reaching the end of the book.
- Search in the text reader reads the book from the archive on the device, so it works offline. `BookSearchIndex` (`feature/books/BookSearch.kt`) reads each chapter's body text on a background thread (no ruby readings, scripts or styles), keeps it for the next search, and lists results chapter by chapter as they are found, up to 500. A result names its match by its order in the chapter. On the page, `CloudShelfReader.search` in `clients/reader/cloudshelf-reader.js` folds the text the same way (`SearchText.kt`), finds that match, paints every match with the CSS Custom Highlight API (the DOM is not changed) and returns its page by the same rule narration uses, so it works in horizontal and vertical Japanese books and in a PDF's text edition. Marks are painted again after every reflow, and go when search closes.
- `BookReaderActivity` is the text reader. For a PDF it fetches the text edition once and caches it, so reflowed text then opens offline. If the server stops offering a PDF as reflowed text, it goes back to the pages.
- The theme comes from `AppThemeStore` (`ui/theme/AppTheme.kt`), which the whole app shares. The text reader draws its page in `AppTheme.page`, `ink` and `accent`, and reloads the chapter when the theme changes. The page reader tints a book's light page images to the theme's page colour (`pageTint`), and to page and ink in a dark theme; a page that is already dark is left as designed, and E-ink leaves pages untouched. A comic's pages are never tinted. E-ink turns pages without animation in both readers.
- The page-turn animation and the typography live in the `epub_reader` preferences (`ReaderPreferences`), and both readers read and write them.
- A long press on a PDF page picks the paragraph under the finger and shows it as selectable text, with Copy all and Reflow from here. In the text reader `CloudShelfReader.paragraphAt` picks the paragraph, returns its text (without ruby readings) and paints it with the Custom Highlight API; both readers show the same card (`ReaderSelectionCard` in `feature/reader/ReaderParts.kt`). WebView's own selection is off (`user-select: none` and no long click), so a long press never starts it.
- The page number (`ReaderPageNumber`), its switch, the Pages choice, the place slider and the picture zoom (`ZoomedImage`) are in `feature/reader/ReaderParts.kt`, shared by both readers. The page number setting is `pageNumber` in the `epub_reader` preferences (`ReaderPreferences`), beside the page-turn animation. With it on, the text's bottom margin is 24 px so the number fits under the last line; off, it is 12 px, like the top.
- A double tap on a picture in the text reader asks `CloudShelfReader.imageAt` for its address, reads the picture from the book on the device, and opens it zoomable over the page.
- Books and comics remember their own default page layout, so a manga layout never carries over to a PDF book.

## On the Mac

- `macos/CloudShelf/Reader` holds the PDF reader. Pages use PDFKit, so the outline, search and text selection come from the PDF itself and work offline.
- The text view opens the text edition in the EPUB reader, with its highlights and rapid reader. Reading layout (Original Pages or Reflowed Text) is in both views' Display menu.
- Search in both readers uses Android's matching rule (`Books/BookSearch.swift`) and the shared script's `search`; results are listed in the inspector beside the page.
- The theme, Pages (Auto, One, Two) and the place slider are the same in the EPUB, PDF and comic readers. Book PDF pages are recoloured with Android's rule, pictures kept (`Reader/PDFPageTheme.swift`). The Mac syncs `PAGE` or `SCROLL` and reads the old `SPREAD` and Android's `MANGA`.
- See "Behavior by medium" in [the Mac app](macos-app.md#behavior-by-medium).

## Not done

- **Scanned PDFs have no text.** There is no OCR for books, so a scan reads as pages only. Two of the eleven PDFs in the library on 12 November 2026 are scans.
- **No narration or timed illustrations for PDFs.** Packages are built against EPUB files.
- **No links, forms or password entry in PDFs.** A PDF that needs a password to open is refused. One with only a publisher's copy restriction opens.
- **Charts drawn as vector art without labels** are not seen as figures, and stay out of the reflowed text.
- **Dark themes keep pictures, not every drawing.** Photos and filled figures on a light PDF page are found and drawn untinted (both apps); line art without fills is recoloured with the text.
- **The Mac app** has the same themes, Pages, Reading layout, search and slider (see [the Mac app](macos-app.md#readers)), but no Page number on/off setting (the number is always in its bar) and no long-press paragraph card (text is selected with the pointer). Its new reader controls have been checked in tests and off-screen pictures, not yet by a person on screen.
- **Vertical text in two pages has no gap at the spine.** One WebView lays vertical text out as one line flow, so the two pages of a pair sit a line's spacing apart with a faint rule between them, not a margin.
- **Text highlights in the text view** (Mac) are tied to the text edition's words. They can move if the edition is rebuilt by a newer version.
- **The web client** reads CBZ only.
- **Old derived files are not cleaned up.** `pdf-documents/` keeps the data of PDFs that were replaced or removed. It is safe to delete; it is rebuilt on demand.

## Checks

- Server: `go test ./internal/server -run PDF`. The route tests need poppler and skip without it.
- To read a real PDF's text edition by eye: `CLOUDSHELF_PDF_SAMPLE=book.pdf CLOUDSHELF_PDF_SAMPLE_OUT=/tmp/out go test ./internal/server -run PDFSampleEdition -v` writes the EPUB and a plain dump of every paragraph.
- Android: `./android/gradlew -p android :app:testDebugUnitTest`, then the device classes `PdfReaderChromeTest`, `NativeComicReaderSemanticsTest`, `PdfDocumentRenderTest`, `ComicSourceResolverTest`, `ComicReaderActivityTest`, `PageReaderCurlTest` and `BookReaderLifecycleDeviceTest`.
- Mac: the `CloudShelfTests` scheme. Set `TEST_RUNNER_CLOUDSHELF_PDF_FIXTURE=/path/book.pdf:/path/text-edition.epub` to run the two tests that load real files.
