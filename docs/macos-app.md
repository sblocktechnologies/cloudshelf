# macOS app

A native SwiftUI client for a CloudShelf server. It talks to the same v1 API as Android and keeps the same cover-first collection style. It is not built for the Mac App Store.

## Requirements

- macOS 26 and Xcode 26.6 or later.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) 2.46 or later (`brew install xcodegen`).
- A CloudShelf server to connect to. See the README to run one locally.

No Apple developer account is needed to build and run the app.

## Build

The Xcode project is generated from `macos/project.yml` and is not committed.

```sh
cd macos
xcodegen generate
xcodebuild -project CloudShelf.xcodeproj -scheme CloudShelf -configuration Release \
  -derivedDataPath build build
open build/Build/Products/Release/CloudShelf.app
```

By default the app is signed ad-hoc ("Sign to Run Locally", set in `macos/Signing.xcconfig`), so it runs on the Mac that built it. Add `CODE_SIGNING_ALLOWED=NO` to skip signing completely, for example on CI.

### Sign with your own team

An ad-hoc build works, but the Recently Opened widget cannot read the app's data, because the app and widget share an App Group that needs a team signature. To sign with your team:

```sh
cd macos
cp Local.xcconfig.example Local.xcconfig
# Set DEVELOPMENT_TEAM to your team ID, then build as above.
```

`Local.xcconfig` is ignored by git. It needs an Apple Development certificate for that team in your keychain; no provisioning profile is needed. The App Group becomes `<team ID>.com.sblock.cloudshelf`. The maintainer's own builds use this file with the project's team ID.

The app runs without the hardened runtime or App Sandbox; the widget extension is sandboxed, as WidgetKit requires. A copy you send to another Mac through a browser download is quarantined and would need notarization first.

## Test

```sh
cd macos
xcodebuild -project CloudShelf.xcodeproj -scheme CloudShelf -derivedDataPath build test
```

The tests use Swift Testing. Look for the line `Test run with N tests in M suites passed`. The XCTest line `Executed 0 tests` above it is expected, because there are no XCTest cases. The tests run inside the app as host, which opens no window.

## Point it at a server

Open Settings (Command-comma) and enter the server address (for example `http://127.0.0.1:8765` for a server on the same Mac) and the server's bearer token (`token` in its `config.json`). The app saves both in `~/Library/Application Support/CloudShelf/server.json`, in a mode 700 folder with mode 600 on the file. It does not use the Keychain.

You can also write that file yourself:

```json
{"baseURL": "http://127.0.0.1:8765", "token": "your-server-token"}
```

To try another server without touching your normal settings, caches and downloads, start the app with `CLOUDSHELF_DATA_DIR` set to an empty folder and put a `server.json` there:

```sh
CLOUDSHELF_DATA_DIR=/tmp/cloudshelf-trial build/Build/Products/Release/CloudShelf.app/Contents/MacOS/CloudShelf
```

For testing, `-openItem ITEM_ID` opens one item at launch.

## Layout

| Folder | Owns |
| --- | --- |
| `App` | App entry, windows, sidebar, settings, `AppModel` (catalog, search, recents) |
| `Core` | API models and client, image loading with ImageIO downsampling, verified downloads, the shared offline store, the catalog cache, progress sync |
| `Collection` | Shelves, cover cards, grids, the one details page (`MediaDetailLayout`) and its turning object (`PackageObject`), the open action for each medium |
| `Music` | `MusicPlayer` (AVPlayer, queue, Now Playing, media keys, loudness) and music screens |
| `Comics` | CBZ reader on the streamed pages API or a local CBZ, manga text-layer lookups |
| `Books` | EPUB reader (ZIP read in place, WKWebView with a custom scheme) |
| `Reader` | PDF reader for both libraries (PDFKit pages, themed page drawing, and the text view that opens a PDF's text edition in the EPUB reader), and what every reader shares: themes, the Pages rule and sync names, the place bar, search results, the zoomed picture |
| `Video` | Series browsing, AVKit playback, server watch state |
| `Notebooks` | Ink page editor with If-Match saves |
| `Games` | Emulator handoff for packages kept by the offline store |

The iOS app compiles these same folders. Shared files use the names in `Core/Platform.swift` instead of AppKit ones, so keep AppKit out of them. See [ios-app.md](ios-app.md).

## Home shelf

Home has a Spines and Covers toggle, and Spines is the default. Spines shows every edition on one wooden shelf, filtered to All collections or one collection. Music appears as albums and anime as series. Each object uses its `package` size, or the same format estimate Android uses, at one shared scale that fits the window height. Spine art is center-cropped with a uniform scale (honoring package spine panel bounds) and never stretched. Editions without spine art get a generated label with the title. The selected edition turns out to show its cover at 1.10 scale from the bottom center, and its slot reserves the full width so neighbours move aside. Arrow keys, clicks, horizontal trackpad or wheel scrolling, and dragging move the selection, which stays centered. Return or a double-click opens the selection, and Details opens its page. The filter and selected edition persist. Covers keeps the earlier shelf rows.

## Recent and activity

The Recent shelf matches Android's: an item's last open is the newer of this Mac's own open history and the start of any activity session from any device, so opens sync both ways through activity sessions. A track stands for its album and an episode for its series. Recent is a choice in the spine shelf's collection menu and the default.

Recently added is the same shape as Android's Recently Added shelf: the fifty newest shelf objects by catalog `addedAt` (primary file `mtime` on older servers), an album or series dated by its newest track or episode. It is a choice in the spine shelf's collection menu and a row under Recently opened in the cover layout.

The Mac records activity sessions in the Android wire format, queued in `~/Library/Application Support/CloudShelf/activity.json` until the server accepts them. Readers (comics, books, notebooks) count active use in ten-minute interaction windows, music and video count exact playing time, and a game counts from launch until its emulator quits. Sessions under a minute are dropped, as on Android, so a very short open does not reach the other device. The Activity screen shows day, week, month and year totals, a stacked chart by kind, top items, and the session list, where a session can be deleted.

## Offline

Comics, books, games and music share one offline store under `~/Library/Application Support/CloudShelf/Offline/<itemId>/` (`Core/OfflineStore.swift`). It follows Android's download rules:

- **State.** Each item has a state that survives quitting: remote, queued, downloading, verifying, cached, stale or error, with its own error text. It is kept in `Offline/.downloads.json`. An empty marker `.verified-<hash>` in the item's folder is written only after every file passed its size and SHA-256; the hash covers each file's id, size and SHA-256. Markers from older builds are still honoured.
- **Resume.** A file downloads into `.<sha256>.part` and continues with an HTTP Range request after a lost connection, a cancel or a relaunch. A server that answers 200 to a resume starts the file over. Downloads that were queued or running when the app quit start again after the next catalog load.
- **Order.** Music tracks download one at a time, and so do EPUBs. Games, comics and PDFs each run by themselves.
- **Retries.** As on Android: after the first run a game is tried again up to 10 times, a book 4, a comic or PDF 3, a music track never. The wait starts at 30 seconds and doubles, and what is left of it still counts after a relaunch. A game or a comic is tried again after any failed transfer, whatever the HTTP status. A book's EPUB is not tried again after an HTTP failure, a wrong size or a wrong checksum. Low storage and a refused item are not retried. Each failure reads as Android's worker for that kind of item words it.
- **Checks before anything is stored.** An item ID must be 1 to 128 letters, digits, `_` or `-`, each file's SHA-256 must be 64 hex digits, and a file name must be a plain name. Anything else is refused ("Invalid comic ID", "Invalid catalog identity", "Invalid book identity") and never becomes a path. A comic the reader cannot open is refused with "Unsupported comic format". An EPUB must open as an EPUB before its copy is kept.
- **Redirects.** No call to the server follows an HTTP redirect, so the access token cannot be carried to another address. A call answered with a redirect fails with its 3xx status.
- **Guards.** A download is published only if the catalog still lists the same files and the item was not removed meanwhile. Remove deletes the folder at once; Cancel keeps the bytes for the next try.
- **Changed revisions.** After a refresh, a downloaded item whose files changed is stale: it reads as not downloaded. Old comic, PDF and music bytes are deleted then, as are those of comics and tracks that left the catalog. Games and books keep their old files until the next download or Remove.
- **Narrated books.** A book with narration downloads as one package: the EPUB, then the narration audio and timed illustrations into `Offline/<itemId>/narration/<epub sha256>/<audio sha256>/` with Android's `package.json`, `narration.audio` and `NNNNN-<24 hex>.<ext>` names and limits (`Core/NarrationPackage.swift`). A package with new illustrations is upgraded in place without fetching the audio again. `OfflineStore.narrationPackage(for:)` returns the manifests with local file URLs.
- **Checks.** An EPUB must be at most 256 MiB and open as an EPUB archive. A comic needs free space for the bytes still missing, a narration package that plus 128 MiB.

The Downloads screen lists what is here with sizes and Remove, and what is waiting, running or failed with its status line ("Waiting to download…", "Downloading 40% · 1.7 MB/s · 9 min left", "Verifying download…", or the error) and Retry. The folder is excluded from backups.

A refresh fetches the library list and each library's whole catalog. A library that answered is installed and saved to `~/Library/Application Support/CloudShelf/catalog/` even when another failed; libraries the server no longer lists are removed only after every one answered. The saved catalog loads at launch before the network refresh, so the shelf, details and downloaded items work with no connection.

### Progress sync

Reading places, notebook pages and playback positions go through a journal on disk, a port of Android's outbox (`Core/SyncOutbox.swift`, `Core/ProgressSync.swift`), in `~/Library/Application Support/CloudShelf/sync-outbox/<server scope>/` with Android's file names. See [cloud save sync](cloud-save-sync.md) for the rules. In short:

- A save is written to the journal first and uploaded later, so a place saved with no network, or just before quitting, is not lost. A retry sends the same bytes with the same operation ID.
- One pass downloads, uploads, downloads again and then compacts the journal. A run of unsent places in one stream uploads as its last one.
- The place read last wins. A device on another head adopts the winner with a record that resolves the rest. A place still waiting to upload stays unless another device's was read after it.
- Passes run after each save, when a reader opens (it waits at most 4 seconds, 20 on a device that has never downloaded the history), on refresh and every 15 minutes. A network failure retries after 30 seconds, doubling up to five hours; a new save tries at once. A refused token, a rejected record and a full store are not retried by themselves.
- Sync runs over HTTPS only and can be switched off per server (`ProgressSync.setEnabled`). With a plain HTTP server, places stay in the local queue. Earlier builds posted each place directly, also over plain HTTP, and dropped it when the post failed.

Game saves keep their own queue (see [Game saves](#game-saves)).

Tests: `CloudShelfTests/SyncOutboxTests.swift` ports Android's `SyncOutboxTest`. `CloudShelfTests/DownloadTests.swift` covers the download rules against an in-process file server. `macos/tools/download-integration.sh` starts a throwaway loopback server and checks resume after a stopped transfer and a file changed on the server.

## Icon

The icon (a wooden shelf of media spines under a cloud) is a 1024 px master in `docs/design/app-icon/`, made from the S-Block logo as described in the README there. `python3 tools/generate-app-icons.py` renders the Mac icon set and the Android launcher, adaptive and logo images from it.

## Widget and controllers

The widgets are Android's four: Recently opened 3×1 (medium), 3×3 (large) and tall (extra large), and Now playing (medium). The recent ones show the opened history of this Mac as stored, a single track or episode and not its album or series. The app writes `widget-recent.json`, `widget-music.json` and every picture into the App Group container whenever something opens or the player changes (`App/WidgetPublisher.swift`), so the widgets need no network or token. Each cover links to `cloudshelf://open/<itemId>`, which goes through the same open action as the shelf. OPEN and Open Library link to `cloudshelf://app` and only bring the app forward; `cloudshelf://library` shows the home screen. The snapshot model, the views and the cover drawing are shared by both targets in `macos/Shared/`. See [the iOS notes](ios-app.md#widgets-links-and-notifications) for the layouts.

Game controllers work through `App/GamepadBridge.swift`, which turns the D-pad and L1/R1 into arrow keys, A into Return, B into Escape, and X or Menu into Space, so every screen that handles the keyboard also handles a controller.

## Behavior by medium

- **Music.** Plays a verified offline copy when one exists, otherwise streams the canonical file URL with the bearer header. Queue, position, shuffle and repeat persist across launches without autoplay. Favorites, playlists and history use the server music state. System Now Playing and media keys work. Synced lyrics follow playback, and clicking a line seeks to it.
  - **Sound.** Each track runs through an `MTAudioProcessingTap` (`Music/SoundProcessing.swift`) that applies the server loudness gain, so it can boost as well as cut: album gain when the queue is one album, otherwise track gain, limited so true peak stays at or below -1 dBTP and clamped to -30..+12 dB, the same rule as Android. The tap also runs a ten-band equalizer (Android-style presets) and a 100 Hz bass shelf as one vDSP biquad cascade, then clips to full scale. If a tap cannot be attached, player volume applies the cut only. Settings are saved in `UserDefaults` under `music_sound` with Android field names (band levels in millibels, bass 0 to 1000).
  - **Speed and sleep.** Speed steps match Android (0.75, 1, 1.25, 1.5, 2) and keep pitch. The sleep timer offers 15, 30, 45, 60 and 90 minutes or end of track, and fades over its last ten seconds. Everything is in the Sound popover in Now Playing and the mini player.
  - **Offline.** Tracks, albums, artists and playlists queue in the shared `OfflineStore` and download one track at a time into the same `Offline/<itemId>/` folders as comics, books and games, verified by size and SHA-256. A changed revision downloads again. Tracks show a green offline mark and album headers show Offline when complete.
- **Comics.** Pages stream from `/pages/{n}` and are downsampled before display, so 2 GB CBZ files open without a download. A downloaded comic reads from its local CBZ instead, in the server's page order (image entries sorted by lower-cased name, ties by the raw name), through the same image loader. The Display menu has the theme (the art is never tinted; the space around it takes the theme's page colour), Page or Scroll layout, Pages (Auto, One, Two; see [Readers](#readers)) and Right to Left, which defaults to the comic's reading direction. Zoom is pinch, Command +, Command -, Command 0, drag to pan. Arrow keys follow the reading direction. The bar at the foot shows the page (a pair as "3–4") and the slider. Progress uses the shared `comic` sync stream, so it continues from the phone and back.
- **Manga text layers.** When the server has a layer for the comic's SHA-256, the reader shows the cached copy from `~/Library/Application Support/CloudShelf/text-layers/` at once and refreshes it with `If-None-Match` after the pages are up; a 404 removes the cache. A click on an OCR box, at any zoom and in every layout, outlines it and opens a lookup card beside it with furigana over kanji, unknown tokens underlined, series terms tinted, the gloss of the selected word, and All words. Chevrons step through boxes in manga reading order. With a card open a miss only closes it; otherwise clicks turn pages as before. Outline Text Boxes in the toolbar outlines every box.
- **Books.** The EPUB is downloaded and verified by size and SHA-256, then read in place. Book scripts are disabled, and a CSP blocks network, scripts and frames. Only the app's own scripts run, in an isolated content world: the shared reader engine (see below) and a small Mac layout adapter in `EpubReaderView.swift`. Horizontal text paginates in CSS columns and ends on a whole page through the engine; two pages are two columns of one screen, as on Android. Vertical Japanese pages on the engine's whole-line grid, with the same CSS hooks as Android; two pages keep an even number of lines with a faint rule at the spine (`--cs-pages: 2`). The Book Default rule matches Android. The Display menu holds the theme, layout (Book Default, Horizontal, Vertical Japanese), Pages and text size; Contents, search, annotations and the rapid reader are beside it in the toolbar. Progress uses the shared `book` stream (chapter index, fraction and the text `offset` of the page's first words, plus `audioPositionMs` for narration; see Reading places in `docs/cloud-save-sync.md`). The chapter index and the fraction follow Android's rules exactly, in shared code (`Books/EpubBook.swift`, `BookPages`): a chapter is every spine item that is XHTML or HTML, `linear="no"` included, and the fraction is the page over the chapter's last page, so the last page is 1 and a place opens at `round(fraction × last page)`. Before 29 November 2026 the Mac dropped `linear="no"` items, kept spine items of any type, and wrote the page over the page count. A place saved by the older rule opens on the same words when it carries an `offset`; without one it can open one page early, and in a book with non-linear or non-XHTML spine items it can open in a neighbouring chapter until the book is read again. The Book Default layout now also reads the writing mode the book's stylesheets and chapters declare, as Android does.
  - **Search.** Command F (or the toolbar field) searches the whole book on this Mac, so it works offline. `Books/BookSearch.swift` reads each chapter's body text as Android's `BookSearch.kt` does (no ruby readings, scripts or styles) and matches by Android's rule (`SearchText`: case and runs of space ignored, zero-width marks and soft hyphens dropped, on UTF-16 units like Kotlin and JavaScript). Results list as they are found, up to 500, in the inspector beside the page: grouped by chapter (for a PDF's text, also the PDF page the chapter starts on), each with the words around the match and the match marked. The toolbar shows "4 of 120" with previous and next (Command G, Shift-Command G). Choosing a result opens its chapter, and the shared engine's `CloudShelfReader.search` marks every match on the page and the current one more strongly (CSS Custom Highlight API, so the DOM, word ordinals and annotations are untouched) and returns its page, in horizontal and vertical books alike. Marks are painted again after every chapter load and relayout, and go when the field is cleared.
  - **Place bar.** The bar at the foot shows the chapter, the page number through the whole book ("12 / 340", or "23–24 / 680" with two pages up) and a slider through the whole book. Chapters laid out at the current window size, text size and Pages count their real pages; the others are estimated from their share of the book's text, as Android does (`BookPages`, a port of `BookProgress.kt`), and counts are kept per book and layout. Dragging shows where the slider would land; the book goes there on release. It runs right to left for vertical and right-to-left books.
  - **Pictures.** A double-click on a picture opens it over the page (double-click on text still selects a word). Pinch or scroll zooms around the pointer, a drag pans, and Escape or a click closes it.
- **PDFs.** A PDF from the Books or Comics library opens in one PDF reader (`Reader/PDFReaderView.swift`). The file is downloaded and verified first, or read from the offline copy.
  - **Pages.** PDFKit draws the pages. The Display menu matches the comic reader's: theme, Reading layout (below), Page or Scroll layout, Pages and Right to Left; zoom is in the toolbar (Command +, Command -, Command 0). Contents comes from the PDF's own outline. Search works as in the text reader: Command F, the same matching rule over each page's own text (`PDFTextIndex`), results by page in the inspector, the count with previous and next, every match marked on the pages and the current one more strongly. Text can be selected and copied. Arrow keys follow the reading direction, Space goes forward, Home and End jump to the ends. The bar at the foot shows the page (a pair as "3–4") and a slider.
  - **Theme on the pages.** A book PDF's pages wear the reader theme, by Android's rule: a dark theme maps white paper to its page colour and black ink to its ink colour, a light theme tints the paper only, E-ink leaves the page alone, and a page that is already dark is left as designed. In a dark theme, pictures are found on each page (cells mostly mid tone or colour, joined into rectangles, clusters under six cells ignored) and drawn again untinted and dimmed to 82 percent, so photos never turn into negatives. Paper inside a picture's half-cell margin is still tinted, so pictures get no pale frame. `Reader/PDFPageTheme.swift` does this in `ThemedPDFPage`, a `PDFPage` subclass the document's delegate hands PDFKit; each page is recoloured once per zoom step and kept in a 400 MB cache. A comic PDF is never tinted.
  - **Reading layout.** A book PDF with text has Reading layout in the Display menu: Original Pages or Reflowed Text, as on Android. Reflowed Text downloads the server's text edition (`/api/v1/items/{id}/document/text-edition`) once, keeps it in `~/Library/Caches/CloudShelf/pdf-text/<pdf sha256>.epub`, and opens it in the EPUB reader, whose Display menu has the same choice to go back. Switching keeps the place. Theme, text size, Pages, contents, search, highlights and the rapid reader all work there. A cached edition opens offline. Where the server offers no text edition the choice is not shown.
  - **What syncs.** The place is a PDF page. Both views save it to the item's own stream (`book` or `comic`, keyed by the PDF's SHA-256), so it carries to the phone and back and between the two views. The page layout and direction sync as they do for comics. A record saved from the text view has the mode `TEXT`, and the pages view then keeps its own layout.
  - **What stays on this Mac.** The Reading layout used last per item, the default page layout, and the exact spot inside a page in the text view.
  - **Limits.** Reflowed Text needs a server with poppler and a PDF with a text layer; scans and comics PDFs have pages only. Clicking the page edges does not turn pages, because clicks select text. Highlights made in the text view are anchored to word positions in the text edition and stored under the PDF's SHA-256, so if a later server version rebuilds the edition differently they can land on the wrong words. Password-protected PDFs do not open. Narration is not offered for PDFs.
- **Annotations.** Select text to highlight it in one of four colors or underline it, add a note, or copy it. Click a highlight to change its color, edit its note, or delete it. The Annotations toolbar panel lists every highlight by chapter with its note and jumps to it. Annotations are anchored to the shared engine's word ordinals in one spine document of one exact edition, painted with the CSS Custom Highlight API (no DOM changes, so ordinals and RSVP are unaffected), stored offline first in `annotations.json`, and synced through `/api/v1/books/{id}/annotations`. Annotations made on another edition of the file are listed under "From an older edition" with their quote but not painted.
- **Narration.** When a book has a narration package for its exact revision, the toolbar shows Play and a 0.5× to 3.0× speed menu (remembered). Audio streams with the bearer token and `If-Match` on the recording's SHA-256. The spoken word is highlighted through the shared engine, pages turn to follow it, and chapters change with it. Play starts at the first visible word unless the current position is on the page; a manual page turn pauses. Music pauses when narration starts. Listening is recorded as a `listen` activity, as on Android. The narration does not take over the system Now Playing controls, which stay with music.
- **Timed illustrations.** With an illustration package, an Illustrations toggle shows the image for the current narration time, aspect-fit over a blurred fill, with a bar counting to the next image and a scrolling transcript in the engine's transcript mode. The next image is prefetched.
- **Rapid reader (RSVP).** The eye button shows one word at a time from the engine's RSVP tokens: focus letter fixed at 30 percent of the width, 100 to 600 words per minute (default 250, remembered), longer pauses at punctuation and sentence and paragraph ends, a pause before images and tables, word and sentence steps (arrow keys too), and a sentence strip where clicking a word jumps to it. It never starts playing by itself, continues into the next chapter, and Back to Page returns to the page holding the current word.
- **Video.** Uses direct playback when the server says it is supported, then the server's Apple HLS stream (`hlsAppleMasterUrl`), then the H.264 transcode. The Apple stream copies HEVC or H.264 video and AAC, AC-3 or E-AC-3 audio into fragmented MP4 without re-encoding, so a first play waits only for the remux (about a minute for a 23-minute episode on a busy server), and later plays are cached. Subtitles come from the same stream as native AVKit tracks, and the chosen track (or Off) is remembered for the next episode. Watch progress resumes from the server and is saved every 15 seconds, on pause, and on close through the revision-checked video progress API. Watch state goes through the offline-first store both Apple apps share (`Core/WatchStateStore.swift`), by Android's rules: a checkpoint is written to `watch-state.json` first and then sent, a refused or failed save stays local and is sent again on the next refresh, and each checkpoint also goes to the `video` progress stream. An episode is marked watched only when it plays to its end. The earlier 92 percent rule is gone, because every client writes the same server row.
- **Notebooks.** Draws page-space millimetre ink like Android, with the eraser as a clear-blend stroke. Option-drag also erases. Tablet pressure is used when present. Saves are full-page PUTs with `If-Match`, and a stale page shows Reload instead of overwriting.
- **Games.** Downloads every file of the item through the offline store and verifies each one. RetroArch launches with `-L <core>` (the Android core name mapped to `_libretro.dylib`), Dolphin with `-e`, and PS2 with PCSX2. Each emulator must be installed separately. RetroArch saves sync with the phone; see Game saves below.

## Readers

What the EPUB, PDF and comic readers share, so the same thing works the same way in each:

- **Themes.** One setting for every reader (`reader.theme`), with Android's names and page, ink and accent colours (`Reader/ReaderTheme.swift`): Follow System, Daylight, Midnight, Paper, E-ink, Night. Follow System is Daylight when macOS is light and Midnight when it is dark. Only the reading page takes the theme: the EPUB page, a book PDF's pages and the space around them, and the space around comic pages. The window chrome and the shelf keep their own appearance. The Mac readers' old Dark, Sepia and Light carried over once: Sepia became Paper, Light became Daylight, and Dark became Night, its nearest match (a near-neutral dark page with warm off-white ink; Midnight is navy with blue-white ink). With no old choice saved, the readers follow macOS. The old `book.theme` key is left in place and no longer read.
- **Pages.** Auto, One or Two, in the Display menu of all three readers, shown in Page layout where the window has room for two panes of 240 points. Android's rule (`ReaderPagesRule`, from `ReaderLayoutPolicy.kt`): Two shows two pages whenever there is room; Auto shows two when each of two facing pages keeps at least 95 percent of the size one page would have. A PDF or comic uses its own page shape (the first PDF page, or the comic page being read); text is treated as a page 0.6 as wide as it is tall. Facing pages pair from the first page, 1 and 2, then 3 and 4, as on Android. Books (EPUB and book PDFs, in both views) share one choice (`reader.pages.book`) and comics keep their own (`reader.pages.comic`), as on Android. Scroll stays a separate layout in the PDF and comic readers.
- **Sync names.** The Mac now writes `PAGE` or `SCROLL` and keeps the direction in its own field, which Android reads as it is. It still reads the old `SPREAD` (as Page) and Android's `MANGA` (Page, right to left). Before this the Mac wrote `SPREAD` for two pages; Android reads that as Page.
- **Carried over.** On the first launch after the update: Single, Two Pages and Scroll became Page or Scroll plus Pages One or Two (`comic.pageLayout`, `pdf.pageLayout`); the EPUB reader's "Two Columns in Wide Windows" switched off became Pages One. A layout never chosen starts at Auto.
- **Place bar.** `ReaderPlaceBar` is the same in every reader: the page number (pairs as "3–4"), and a slider through the whole book or document that previews while dragged and lands on release.

## Details page

Every kind has the same page (`Collection/MediaDetailLayout.swift`), the Mac form of Android's `MediaDetailLayout`. From the top: the object, the title, one line about it (author and year, artist and year and tracks, platform, year and length), one main button with the item's verb and up to three round icon buttons and a More menu, the download status, the summary with Read more, a plain two-column list of facts (including Size, Stored and Time spent from activity on every device), the kind's own sections (Tracks for an album, Episodes for a series, Saves for a RetroArch game), More from this collection, and Files, folded. A wide window puts the object on the left and the column on the right; a tall narrow one stacks them. `ItemDetailView` (books, comics, games, notebooks, tracks, video files), `AlbumView` and `SeriesView` (series, and films, which are a series of one) pass it data. Artist and playlist pages are lists and keep their own layout.

The object (`Collection/PackageObject.swift`) is built with SceneKit from the same sizes the shelf uses: a book is two boards, a page block with fine page edges and a spine strip curved round (rounded for a hardback, nearly flat for a paperback); a keep case is a rounded box in its kind's plastic colour inside a clear sleeve 0.35 mm proud; a jewel case is a tray holding the back insert, the booklet 1.6 mm under a clear lid with its rib and hinge knuckles, and the insert's spine strip; cartons and sleeves are boxes. One light above and to the right, a faint pool of light on the floor, a tight contact shadow and a wide soft one, all turning with the object. It turns into view and sways once on open, follows a drag (sideways turns, up and down tilts and eases back, past 16 degrees it resists), keeps turning on release until friction stops it, and a horizontal trackpad swipe turns it too. With Reduce Motion on it does not turn in by itself. Art comes from the item's cover, spine and back images, cropped to their panels without stretching; missing art gets a generated face with the title.

## Game saves

RetroArch games use the same immutable save records as Android (`Core/SaveSync.swift`, `Core/GameSaveStore.swift`, `Games/GameSavesView.swift`), so a version made on either device is the same record in the same stream:

- **Where saves are.** The app reads RetroArch for macOS's own `retroarch.cfg` (`savefile_directory`, `savestate_directory`, the in-content-folder options and the sort-by-content and sort-by-core options) and defaults to `~/Library/Application Support/RetroArch/saves` and `states`. An existing core folder is matched the way Android matches it; a new one is named from the core's info file.
- **What is synced.** The game's battery save (`.srm`/`.sav`), clock (`.rtc`), states and their thumbnails, found with Android's exact suffix rules and slot names (`<first 16 hex of SHA-256(basename)>-<slot>`, PlayStation `.srm` as a memory card). The record's `content` is the catalog package's content identity v1, tested against the shared golden vectors.
- **After RetroArch quits.** A stable capture (every file read twice, nothing queued if anything changed) queues one record per changed slot, with its bytes, in `~/Library/Application Support/CloudShelf/game-saves/<scope>/`, one folder per server, named by the hash of its address as on Android. A queue from an older build moves to the first server used. The queue survives restarts and offline use, and a retry sends the same bytes. Slots that changed during the tracked launch carry the Mac's emulator identity (RetroArch executable SHA-256, core binary SHA-256, architecture). Others carry the `unverified-import` placeholder, as on Android.
- **Before launch.** The app sends its queue and reads the server. If the newest server version of a slot differs from this Mac's bytes, a sheet asks, per slot, whether to keep this Mac's save or use the other device's (with device, time and size). Nothing is written until the player picks. Keeping this Mac's builds the next upload on the version the player saw, so history stays one line.
- **Restore.** Only with RetroArch closed, only for the same game package and save basename, and only if this Mac's files still match what the player reviewed. Every current save file of the game is first copied to `game-saves/backups/<itemId>/<time>-before-r<revision>/`, which is never pruned. Battery, card and clock data restore from any device. States restore from the identical build or from the same core and version on any device (the version label is read from the core binary the same way Android does), with a warning that a state from another device can still fail to load. See Cross-device restore in `docs/cloud-save-sync.md`.
- **Game page.** A Saves section lists versions per slot with device, time and size, offers Restore, Back Up Now and Show Backups, and shows uploads that are waiting or refused.

Tests: `CloudShelfTests/SaveSyncTests.swift` covers identity, mappings, folder resolution, capture stability, record encoding and the queue. `macos/tools/save-sync-integration.sh` starts a throwaway loopback server with its own certificate, token and save store, runs `SaveSyncIntegrationTests` (Mac and a second device trading a battery save, refusal of a changed file, backups, keep-local, offline queue), then deletes it.

## Known limits and next steps

- The new reader controls, details page and object have been checked in unit tests and in pictures drawn off screen (`ScreenSnapshots`), not yet by a person in the running app: the toolbar search field, Command F, the inspector, the slider's feel, the object's drag and inertia, and the themed PDF pages in a live PDFView need a look.
- The Mac readers have no Page number on/off setting; the number is always in the bar. Android's dark-page edge colour (a dark designed page lending its edge colour to the surround) is not on the Mac.
- The Apple HLS stream is still generated whole before the first playlist is served, so the first play of an episode waits for the remux. Quitting while video plays can lose up to 15 seconds of position.
- Not yet on the Mac: narration-driven RSVP (read-along timing in the rapid reader). Android does not yet show or create the synced book annotations (its page-snapshot notes stay on the phone). The text layer has no correction flow (also not on Android). ZipArchive reads classic ZIP only; no CBZ in the library needs ZIP64 today (the largest is 2.4 GB). Game saves: Dolphin and PCSX2 saves are not synced.

## Shared reader engine

`clients/reader/cloudshelf-reader.js` holds the EPUB reader logic both apps run inside their web views: the word tokenizer whose ordinals index the server's narration timings, narration highlighting and the illustration transcript, RSVP tokens, vertical line-grid paging, and horizontal page fill. Android loads it as a Java resource and the Mac bundles it. Change it once and run both apps' tests. The Mac tests include headless WebKit checks of the engine and an optional real-book check that the tokenizer still matches a narration package:

```sh
TEST_RUNNER_CLOUDSHELF_NARRATION_FIXTURE=/path/book.epub:/path/narration.json xcodebuild ... test
```

`PDFReaderTests` has the same kind of optional check for the PDF reader: outline, search and the text edition's page map against a real PDF and its edition.

```sh
TEST_RUNNER_CLOUDSHELF_PDF_FIXTURE=/path/book.pdf:/path/text-edition.epub xcodebuild ... test
```

`ScreenSnapshots` draws the new screens off screen (details pages, the EPUB reader with search, two pages, the slider, a zoomed picture, a themed PDF page with a photo) when `TEST_RUNNER_CLOUDSHELF_SNAPSHOT_DIR` names a folder. The test host opens no window, so a test run shows nothing on screen.

Each platform keeps its own page CSS and native controls. The Mac CSS uses the same hooks as Android's (`--cs-gutter-left`, `--cs-gutter-right`, `--cs-text-extent`, `p.cs-indent`, `.cs-narration-word`).
