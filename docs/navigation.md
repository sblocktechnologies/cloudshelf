# Navigation: one bar on every screen

Every CloudShelf screen on Android has the same bar at its foot, with the same five places in the same order. This model ("Model C") was chosen on 2026-11-13 after an audit found that Home meant three things, Back never left a reader, and nothing on screen led to the shelf.

## The bar

| Place | What it is | Shelf and browse screens | Text reader (EPUB) | Page reader (PDF, comics) | Now playing | Video |
|---|---|---|---|---|---|---|
| 1 | **Shelf**: always returns to the shelf | lit on the shelf | yes | yes | yes | yes |
| 2 | The screen's own list | Collections | Contents | Contents, if the document has an outline | Queue | empty |
| 3 | **Search** | the whole library | this book, every chapter | this document, if it has text | the whole library | empty |
| 4 | **Display**: how this screen looks | **Activity** instead: these screens have almost nothing to set | theme, layout, pages (one or two), typography, page number | theme, layout, pages (one or two), zoom, page number | screen rotation | Tracks (audio and subtitles) |
| 5 | **More**: everything else | Theme, Cloud sync, Screen rotation, Refresh | Rapid reader, Listen, Timed illustrations, Annotate | Annotate | the same as browse | source and status, retry, another player |

Rules:

- A screen that has nothing for a place leaves it empty. The other places never move.
- Browse screens keep the bar on screen. Readers and the video player show it on a tap and hide it on the next. While a book is loading, and in the rapid reader and timed illustrations, it stays.
- Display and More open as a panel directly above the bar. The same place again, a tap outside, or Back closes it.
- Nothing lives at the top of a reader or player. In a reader, a strip above the bar shows the time, the place and a slider through the whole book or document, the same in both readers. While the bar is away, a small page number sits in the page's bottom margin (Page number in Display turns it off).
- **Back closes whatever is open, one thing at a time, then leaves**: a panel, a selection or search, zoom (a zoomed page or picture), the bar, and last the book. The Back gesture, a controller's B button and Escape do the same. No reader traps Back.

## Drawing screens: page notes and notebooks

Page notes (Annotate in a reader's More) and the notebook editor have the same bar. They joined the model on 2026-11-14.

| Place | Page notes | Notebook |
|---|---|---|
| 1 | Shelf (the note is saved first) | Shelf |
| 2 | **Pages**: this book's saved pages, with their stroke counts. A tap opens one. | **Pages**: Add page, then every page. A tap opens one. |
| 3 | empty | empty |
| 4 | **Pen**: Pen or Eraser | **Pen**: Pen or Eraser, colour, width |
| 5 | **More**: Export as PDF, Return to the book | **More**: Retry saving, or Retry local and Reload server on a conflict (only when there is a sync problem), and Clear this page (only when it has ink). With neither, the place is empty. |

The strip above the bar shows the time and the place (the book and page, or the notebook and how it is saved, with any sync message), then the quick actions: **Undo** on both, and on a notebook the previous and next page arrows with "2 of 5" between them.

**How the bar comes and goes.** On a page a tap draws, so the page never opens the bar, the way a tap does in a reader. Instead:

- The bar shows when the screen opens, as the reader's did a moment before.
- The first stroke, with a pen or a finger, draws and puts the bar away, as a page turn does in a reader. The stroke is never eaten.
- A band at the foot of the screen, under the page, shows the place ("Chapter 1, page 3", or "Page 2 of 5 · Saved"). A tap on it brings the bar back, as a tap on the page number does in a reader. It is outside the page, so it never draws. Its height matches what lay below the page in the reader when the note was made (at least 24 dp, so it is easy to tap).
- While a panel is open, the rest of the screen closes the panel and does nothing else, so a stray touch never draws.
- Back closes the panel, then the bar, then leaves the note or notebook.

The pen keeps a direct path in page notes: the bar is drawn by Compose over the page, and a touch where nothing of it shows goes straight to the ink view. A stylus button or a pen's eraser end erases on both screens, whatever the Pen panel says.

Page notes keep the same space below the page as the reader had (`footPx` in the note), so the page does not move or scale between the reader and its note. Notes made before 14 November 2026 keep the old 37 dp band.

## Spines and covers: one tap rule

Every spine, cover, case or box in the app works the same way: the main shelf, Collections (Spines and Covers), a collection's own screen (Spines and Covers), the music library and an artist's albums, and "More from this collection" on a details page. This came in on 2026-11-14.

- **The first tap selects** the item and shows its **action row**: the title, one quiet line, the filled button with the item's verb (Read, Play, Open, or Download for a game that is not on the device) and a **Details** text button. Details is always one tap away there.
- **A tap on the selected item does what the filled button does.** A double tap is two taps, so a double tap on an item selects it and starts it. A third tap inside the same moment does not start it again. The shelf moves an item into place as it is selected, so the second tap of a double tap counts even when it lands beside the item, or on the action row rising over it.
- **Controller and keyboard.** Moving focus to an item selects it, so the row always shows what will happen. The confirm button (A, Enter, D-pad centre) on a focused item does what a tap on a selected item does. On the main shelf the D-pad and L1/R1 move the selection as before, and A starts it.
- **Back** clears a selection before it leaves the screen. The main shelf always has a selection, so Back there leaves.
- Dragging along a spine shelf moves the selection, as it always did. Scrolling a row of covers does not.
- An item with nothing to start here (a movie, a format with no reader) has Details as its filled button, so a second tap opens Details.

Where the row sits: on the main shelf it sits under the shelf, as before. A screen with several shelves or a grid has no room under each shelf, so there the same row sits at the **foot of the screen, just above the bar**, and appears with the first tap. On a narrow screen it is centred, title over buttons; on a wide one the text is on the left and the buttons on the right. A details page uses the same foot row for its related items. List rows (search results and a collection's Details layout) are rows, not covers: a tap opens Details.

Code: `ui/collection/ShelfSelection.kt` holds the rule (`ShelfSelectionState`, `ShelfTaps`), the row (`SelectedShelfActions`) and the foot row (`ShelfSelectionHost`). `MainActivity` provides the open and download actions to every screen through `LocalShelfItemActions`. Tests: `ShelfTapRuleTest`, `InteractiveSpineShelfTest`, `ImmersiveShelfScreenTest`.

## One theme

The whole app wears one theme: the shelf, Collections, search, activity, details, now playing, both readers, the rapid reader, the bar, its panels and dialogs. This came in on 2026-11-13, after the same bar was blue-grey on the shelf, beige in a book and near-black in a comic.

| Theme | Look |
|---|---|
| Follow Android | Daylight when Android is light, Midnight when it is dark. The default on a new install. |
| Daylight | The light blue shelf look. |
| Midnight | The dark navy shelf look. |
| Paper | Warm paper and brown ink. |
| E-ink | Greys only. Selected things are solid dark shapes. Pages always turn without animation. |
| Night | Dark warm page, cream ink. |

- **Where it is set.** The Theme chips in a reader's Display panel, and the Theme row in More on the shelf and browse screens. It is the same control with the same names. A pick anywhere recolours every screen at once, including screens open underneath, and is kept.
- **What a theme is.** One full Material colour scheme (`AppTheme.scheme`). The reading page is the scheme's `background` and the ink is its `onBackground`, so the page in a book and the canvas of the shelf are the same colour. A theme also names the link colour used on the reading page.
- **Comics.** The art is never tinted. The space around it, the bar and the panels wear the theme. A dark designed page still lends its edge colour to the space around it.
- **The open bar place** is a solid pill behind its icon and a bold label, so it shows without relying on hue.
- **Contrast.** `AppThemeTest` checks every theme: text is at least 4.5:1 on every surface, ink on the page at least 7:1, and the pill at least 3:1 against the bar.
- **Where it is kept.** `app_theme` in the `cloudshelf_settings` preferences, through `AppThemeStore`. The first run after the update copies the reader's old `readerTheme` (paper, eink or night) so nobody loses their choice; with none saved, the app follows Android. The old key is left in place and no longer read.
- **System bars and the window** follow the theme in every activity: `ThemedEdgeToEdge` on the browse screens and the notebook, `applyReaderColors` in the text reader, `applyThemeWindowColors` in the page reader.

Adding a theme: add a scheme and an `AppTheme` entry in `ui/theme/AppTheme.kt`, add the matching `AppThemeSetting`, and run `AppThemeTest`.

Not themed, on purpose: cover art, spines and the wooden shelf materials; the video picture and its surround (always black); a notebook page and a saved page note's paper (a note keeps the theme it was captured in); the home screen widgets. A cold start shows the saved theme from its first frame: each theme has a window style (`res/values*/window_themes.xml`) that every activity sets before its window draws (`applySavedWindowTheme`), and on Android 13 and later the system's launch screen is pointed at the same style (`SplashScreen.setSplashScreenTheme`), which it remembers for the next launch. On Android 12 and older the launch screen itself still follows the system's light or dark mode.

## Words

- **Shelf** is the start screen. The word Home is not used. **Collections** is one screen: every collection as a shelf, under what was opened and added most recently. It replaced two near-identical screens, Home and Collections. **Offline** is a filter on it (the Offline pill in its toolbar), not a screen of its own; a cloud sync problem shows as a banner there.
- The top-left arrow on a pushed screen is always **Back**.
- Starting an item uses one verb per kind, on the shelf and on its details screen: **Read** (books, comics), **Play** (music, video, games), **Open** (notebooks). See `openVerb`, and `openVerbIcon` for its icon. It is the one filled button in both places. **Details** is the quiet text button beside it in the action row (see [Spines and covers](#spines-and-covers-one-tap-rule)).
- On a details screen the round button with three dots is **More options**: the item's rare actions. It is not the bar's More, which is about the app.
- **Contents** is the list of a book's chapters or a PDF's outline, in the bar and in the dialog title.
- **Display** is the settings panel for the current screen. There is no separate "Reading controls", "Text & display" or "Page & display".

## Code

- `ui/chrome/ShelfBar.kt`: `ShelfBar`, `BarPanel`, `BarPanelRow`, `BarScrim`, and `Context.openShelf()`, which returns to the shelf from another activity. The bar and panels take their colours from the theme; screens no longer pass any.
- `ui/theme/AppTheme.kt`: `AppTheme`, `AppThemeSetting`, `AppThemeStore`, `AppThemePicker` and the window helpers. `CloudShelfTheme` reads the store and provides `LocalAppTheme`.
- `MainActivity`: the bar for every browse route, the app Display and More panels, and the `search` route (`SearchScreen`).
- `NativeComicReaderScreen` and `BookReaderActivity.ReaderBar`: the readers' bars, strips and panels.
- `feature/reader/ReaderSearchPanel.kt`: the search bar both readers show while searching, in place of the bar: the field, the count with previous and next, and the results (where, then the words around the match with the match marked).
- `feature/reader/ReaderParts.kt`: the other pieces both readers draw the same way: the Pages choice, the page number and its switch, the place slider, the selection card and the zoomed picture.
- `ui/chrome/DrawingChrome.kt`: the foot band and the place strip of the two drawing screens. `BookNoteActivity` (page notes) and `feature/notebooks/NotebookEditorScreen.kt` (the notebook) build their bars from them. Device tests: `BookNoteBarDeviceTest` and `NotebookEditorBarTest`, which make their own data.
- `VideoPlayerActivity`: the bar appears with the player's own controls. The picture keeps clear of the bar's space, so showing it never resizes the video.

