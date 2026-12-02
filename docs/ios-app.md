# iOS app

The iPhone and iPad client. It is the Mac app's code compiled for iOS, plus a small iOS shell. It builds, runs in the simulator, connects to a server and shows the real shelf, details pages, readers and players. It does not yet match Android feature for feature. [What is not done](#what-is-not-done) lists the gaps.

Read [macos-app.md](macos-app.md) first. Almost everything it says about behavior applies here, because the code is the same.

## Requirements

- Xcode 27 or later with an iOS 27 simulator. The app's deployment target is iOS 26.0.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) 2.46 or later (`brew install xcodegen`).
- Go, to build the local test server (`brew install go`).

No Apple developer account is needed for a simulator build.

## Build

The iOS targets live in the same generated project as the Mac app, `macos/project.yml`. The folder keeps its name.

```sh
cd macos
xcodegen generate
xcodebuild -project CloudShelf.xcodeproj -scheme CloudShelfiOS \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -derivedDataPath build build
```

The app is `build/Build/Products/Debug-iphonesimulator/CloudShelf.app`.

| Target | What it is |
| --- | --- |
| `CloudShelfiOS` | The app. Product name CloudShelf, bundle ID `com.sblock.cloudshelf`, iPhone and iPad, URL scheme `cloudshelf`, background audio. |
| `CloudShelfiOSWidget` | The Recently opened and Now playing widgets, from the Mac widget's source. |
| `CloudShelfiOSTests` | The Mac unit tests that are platform-neutral, plus `ios/CloudShelfTests`. |
| `CloudShelfiOSUITests` | UI tests that tap through the app against the local test server, from `ios/CloudShelfUITests`. |

Signing comes from `macos/Signing.xcconfig`, as on the Mac, so a simulator build needs no team.

### Build for a device

A device build needs an Apple developer team. Copy `macos/Local.xcconfig.example` to `macos/Local.xcconfig` (git ignores it) and set `DEVELOPMENT_TEAM`. The team must have:

- The bundle IDs `com.sblock.cloudshelf` and `com.sblock.cloudshelf.widget`, or your own.
- An App Group whose name starts with `group.`, enabled on both IDs. The default is `group.com.sblock.cloudshelf`. A group name belongs to one team, so another team sets `CLOUDSHELF_IOS_APP_GROUP` to its own name in `Local.xcconfig`.
- Provisioning profiles for both targets that carry the group. The example file sets automatic signing for device builds, so `xcodebuild -allowProvisioningUpdates` registers the IDs and the group and makes the profiles, given an account signed in to Xcode.

Live Activities need no capability: `NSSupportsLiveActivities` is in the app's Info.plist. To check the group on a device, open something in the app, then add a Recently opened widget: it shows the cover when the group works and "Open something in CloudShelf to add it here" when it does not.

## Test

```sh
cd macos
xcodebuild -project CloudShelf.xcodeproj -scheme CloudShelfiOS \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -derivedDataPath build test
```

Look for `Test run with N tests in M suites passed`. The tests run inside the app, which shows nothing and stays off the network while it hosts them. They need no server.

Run the Mac suite too after any change to shared code (see [macos-app.md](macos-app.md#test)). Both suites compile the same test files.

The scheme's test action also runs the UI tests, which need the local test server. Pick one kind with `-only-testing`:

```sh
# Unit tests only. No server needed.
xcodebuild ... test -only-testing:CloudShelfiOSTests
# UI tests, or one class of them. Start the test server first.
xcodebuild ... test -only-testing:CloudShelfiOSUITests
xcodebuild ... test -only-testing:CloudShelfiOSUITests/ShellBarTests
```

The scheme `CloudShelfiOSUITests` builds and runs the UI tests alone, without the unit test target. UI tests run on one simulator, not on clones, because they share the test server: pass `-parallel-testing-enabled NO` if a run starts clones.

### UI tests

Every UI test class extends `CloudShelfUITestCase` (`ios/CloudShelfUITests/Support`). Its `launchApp()` starts the app connected to the test server, with a new data folder (`CLOUDSHELF_DATA_DIR`) and cleared settings, so no test sees another's state. `launchApp(connected: false)` starts at server setup. The helper also has `element(_:)` to find a control by its accessibility identifier, `waitFor`, `waitForGone`, `waitForShelf`, `attachScreenshot`, and `serverJSON` and `serverItems` for looking up an item ID.

The helper cleans up in the plain `tearDown()`. A test class with its own clean-up should override that or use `addTeardownBlock` with a plain closure: when an `async` test fails, an `async` tear down that needs the main actor never returns.

The helper reads the server from the test runner's environment, first match wins: `CLOUDSHELF_UITEST_SERVER` (default `http://127.0.0.1:8791`), `CLOUDSHELF_UITEST_TOKEN`, `CLOUDSHELF_UITEST_TOKEN_FILE`, then `.local/ios-dev/token` in the checkout. `xcodebuild` passes a variable to the runner when its name starts with `TEST_RUNNER_`.

Each area keeps its tests in its own folder under `ios/CloudShelfUITests/`. Flows that cross areas are in `Integration/` (see [Cross-area tests](#cross-area-tests)). The shell's identifiers are listed in `ShellID`: `bar-shelf`, `bar-collections`, `bar-search`, `bar-activity`, `bar-more`, `panel-more`, `panel-scrim`, `nav-back`, `search-field` and the setup screen's fields.

### Cross-area tests

`ios/CloudShelfUITests/Integration` holds the flows that pass through several areas in one run of the app. They find every item through Search and open it from its details page, as a person does, and use no launch argument to open an item.

| Class | What it checks |
| --- | --- |
| `FirstRunUITests` | The server typed in by hand, then the shelf and Collections drawn on screen. It looks at the picture, not only at the accessibility tree: a screen can be in the tree and not drawn. |
| `AudioHandOffUITests` | Music plays on under browsing, a book and a comic. Narration pauses music and reads on after the book closes. Music started by hand pauses the narration. A video, played directly and over HLS, pauses music, and music waits until it is started again. |
| `OfflineUseUITests` | An EPUB, a comic, a PDF, an album and a game are downloaded from their details pages. The app then starts with the same data and a server address nothing answers on, and each one opens. A comic that was not downloaded says so. |
| `JourneyUITests` | One session with a single launch: setup, the shelf, every reader, music under all of it, narration, video, the notebook, downloads, the server stopped and started again, Activity, a game's Saves page, every theme, a turn of the device on every screen, the app left and brought back, and the app ended and started again. A stage that fails is recorded with a picture and the session goes on. |

`JourneyUITests` needs a server it may stop, so a plain run skips it. `ios/tools/integration-tests.sh <device-udid> [derived-data-path] [screenshot-folder] [test-class]` starts a second local server from a copy of the demo server's data, on its own port with its own token, runs the tests against it and deletes it afterwards. The demo server is not touched. `TEST_RUNNER_INTEGRATION_SHOTS=/folder` makes these tests write pictures, and a `failures.txt` for the session. `TEST_RUNNER_JOURNEY_FROM="game saves"` starts the session at one stage, after setup, to work on a part of it. A whole session takes about twenty minutes, and the script ends a test after thirty.

## Local test server

Never develop against a server that holds a real library. `tools/ios-dev-server.sh` runs a demo server on this machine:

```sh
tools/ios-dev-server.sh start    # builds the server and the demo library on first use
tools/ios-dev-server.sh status
tools/ios-dev-server.sh stop
```

- Address: `http://127.0.0.1:8791`, plain HTTP, this machine only.
- Token: a fixed development value, written to `.local/ios-dev/token`.
- Everything it builds and stores is under `.local/ios-dev/`, which git ignores. Delete the folder to start again.

The demo library is synthetic and made by the script: an EPUB and a PDF in Books, two CBZ comics, two music albums, a film and a five-episode series in two seasons (one Matroska episode with two audio tracks, embedded subtitles and a sidecar), a game entry and a notebook with ink. The game file is empty and does not run. PDF text search and the reflowed text view need poppler on the machine; without it the server says they are unavailable.

## Run connected to the test server

The simulator shares the Mac's loopback address, so `127.0.0.1` reaches the test server.

```sh
xcrun simctl boot <device-udid>
xcrun simctl install <device-udid> build/Build/Products/Debug-iphonesimulator/CloudShelf.app
xcrun simctl launch <device-udid> com.sblock.cloudshelf \
  -serverURL http://127.0.0.1:8791 -serverToken "$(cat ../.local/ios-dev/token)"
```

Launch arguments, all optional:

| Argument | Effect |
| --- | --- |
| `-serverURL URL -serverToken TOKEN` | Connects this run to a server and skips the setup screen. Nothing is saved, so a plain launch still shows what was set up in the app. |
| `-saveServer YES` | With `-serverURL` and `-serverToken`: saves that server as setup would, so later plain launches use it. Sets up a device from a Mac: `xcrun devicectl device process launch --device <udid> com.sblock.cloudshelf -serverURL URL -serverToken TOKEN -saveServer YES`. |
| `-openItem ITEM_ID` | Opens one item in its reader or player once the catalog has loaded. A music track starts playing. |
| `-showDetails ITEM_ID` | Pushes one item's details page. |
| `-tab NAME` | Starts on a place of the bar: `collections`, `activity` or `search`. |
| `-route library:ID` or `-route item:ID` | Pushes one browse route, whether or not the ID is in the catalog. |
| `-uiTestReset YES` | Clears the saved settings first, so the run starts like a new install. The UI tests pass it. |
| `-activityLocal YES` | Keeps activity sessions on the device for this run: nothing is sent to or read from the server. |
| `-muteAudio YES` | Every player is silent for this run (`AudioMute`). The UI tests always pass it. `CLOUDSHELF_MUTE_AUDIO=1` in the environment does the same, and the app is always silent while it hosts unit tests. |
| `-gameHandOff stub` | Play succeeds without leaving the app, and a stand-in writes a new in-game save. For UI tests. |
| `-saveFolderPick PATH` | Answers the save folder picker with a folder under the app's Documents. `-saveFolderSeed YES` creates it with RetroArch's layout. For UI tests. |

`CLOUDSHELF_DATA_DIR` works as on the Mac. In the simulator pass it as `SIMCTL_CHILD_CLOUDSHELF_DATA_DIR`, with a `server.json` inside if the run should start connected.

Take a screenshot with `xcrun simctl io <device-udid> screenshot out.png`.

Plain HTTP is allowed to any server, as on Android (`NSAllowsArbitraryLoads`), because the server is meant to sit on a private network. Cloud sync still needs HTTPS.

## Where the code is

| Path | What it holds |
| --- | --- |
| `macos/CloudShelf/Core`, `Books`, `Comics`, `Reader`, `Music`, `Video`, `Notebooks`, `Collection`, `Activity`, `Games` | Shared by both apps, from the same files. |
| `macos/CloudShelf/App/AppModel.swift`, `WidgetPublisher.swift` | Shared. |
| `macos/CloudShelf/Core/Platform.swift` | The seam between the two apps. See below. |
| `macos/Shared`, `macos/CloudShelfWidget` | Shared by the apps and their widgets. |
| `macos/CloudShelfTests` | Shared tests. |
| `ios/CloudShelf/App` | The app entry, the shell (routes, the foot of the screen, the More panel), server setup, screen rotation, controller and keyboard commands, launch arguments. |
| `ios/CloudShelf/Chrome` | The five-place bar, its panels and rows, and the transient message. |
| `ios/CloudShelf/Theme` | The app theme: colour schemes, type scale, shapes and spacing. |
| `ios/CloudShelf/Collection` | Collections, a collection's own screen, Search, and the action dock. |
| `ios/CloudShelfUITests` | UI tests, one folder per area, and their shared helper. |
| `ios/CloudShelf/PageReader` | The page reader for comics and PDF pages. |
| `ios/CloudShelf/Video` | The video player: its rules, the one player, the screen. |
| `ios/CloudShelf/Notebooks` | The notebook editor: the ink view, the editor's rules, the screen. |
| `ios/CloudShelf/Activity` | The activity screens, the live timer and its strip. |
| `ios/CloudShelf/Widgets` | Opening an item from a link, the download notifications, and bringing back the open reader. |
| `ios/CloudShelf/Games` | The hand-off of a game to another app, the save engine and the Saves screens. See [Games](#games). |
| `ios/CloudShelf/Assets.xcassets` | The iOS icon, made by `tools/generate-app-icons.py`. |
| `ios/CloudShelfTests` | iOS-only tests. |

Mac-only files, excluded from the iOS target in `project.yml`:

| File | Why | What iOS has instead |
| --- | --- | --- |
| `App/CloudShelfApp.swift` | Windows, menu commands, the Settings scene. | `ios/CloudShelf/App/CloudShelfApp.swift` |
| `App/RootView.swift` | The sidebar window and the Settings form. | `ios/CloudShelf/App/RootView.swift` and `ServerSetupView.swift` |
| `App/GamepadBridge.swift` | Posts AppKit key events for a game controller. | `ios/CloudShelf/App/InputCommands.swift` |
| `Games/GameLauncher.swift` | Starts emulator apps with NSWorkspace. | `ios/CloudShelf/Games/GameLauncher.swift`, which hands the game to another app. |
| `CloudShelfTests/ScreenSnapshots.swift` | Draws Mac screens off screen with AppKit. | Nothing. |

### The platform seam

Shared files do not import AppKit or UIKit. `Core/Platform.swift` imports the right one for the whole module and gives the two kits one set of names:

- `PlatformImage`, `PlatformColor`, `PlatformFont`, `PlatformView`, `PlatformWindow`, and `Image(platformImage:)`.
- `PlatformViewRepresentable`: a view writes `makePlatformView` and `updatePlatformView` once and works under both kits.
- `Drawing`: drawing into an image with the same coordinates on both.
- `Platform`: the pasteboard, opening a URL, Reduce Motion, the audio session, the name of the device in interface text, the device IDs (`Platform.deviceID`), background time for a sync pass, and the watch on every touch that keeps the activity trackers counting.
- `showReader`, `showNowPlaying` and `closeReader` on `AppModel`: the Mac opens windows, and iOS sets `presentedReaderID` or `showsNowPlaying`, which the tab shell presents.
- `windowMinSize`, `panelSize`, `radioPickerStyle` and the `.platformLink` button style, for the few modifiers one platform lacks.

Add to this file before adding `#if os(macOS)` to a view. The `#if` blocks that remain in shared files mark code with no iOS counterpart yet (Show in Finder, mouse and scroll-wheel events, key events in the PDF view) or a different system view (`AVPlayerView` and `AVPlayerViewController`, `NSScrollView` and `UIScrollView` for the zoomed picture).

`ReaderEngine.install(in:)` is how every reader web view gets the shared engine. On iOS it also adds a viewport tag, because iOS otherwise lays a book page out 980 points wide and shrinks it.

### Data on the device

Everything is under the app's `Library/Application Support/CloudShelf`, with the same files and folders as the Mac: `server.json`, `catalog/`, `Offline/<itemId>/`, `progress.json`, `activity.json`, `annotations.json`, `text-layers/`, `game-saves/`. The PDF text editions are in `pdf-text/` there too, because iOS may empty Caches at any time. The HTTP cache is under `Library/Caches/CloudShelf`.

## The shell

The shell is Android's, on iPhone and iPad alike: one stack of screens with the shelf at its root, and at the foot of every browse screen the activity timer strip, the music mini player and the bar. There is no tab bar, sidebar or split view.

- **The bar** (`Chrome/ShelfBar.swift`) has five equal places in a fixed order: Shelf, Collections (Queue on Now Playing), Search, Activity, More. The open place has a solid pill behind its icon and a bold label. A reader can use the same view with its own second and fourth places.
- **Panels** (`BarPanel`, `BarPanelRow`, `BarScrim`) open directly above the bar over a dimmed screen. A panel closes on its own place, on a tap outside, on another place and on any route change. A panel made with `scrollsWhenTall` scrolls its rows where they are taller than the room above the bar, as on a phone on its side.
- **More** is every app-wide setting: Theme (the row steps, the chips pick), Cloud sync, Screen rotation (Follow System or Lock current), Server and Refresh the library.
- **Routes** (`App/ShellRouter.swift`) mirror Android's: `collections`, `activity`, `search`, `library/{id}`, `item/{id}`, the activity and music routes, `now-playing` and `equalizer`. Every screen is one of these routes: no page of the Mac app can be pushed. Collections and Activity each keep their own stack while the other shows. A route whose ID no longer resolves shows one screen for every kind of route, with a filled Back button.
- **What a screen remembers.** As on Android, a screen keeps its state for as long as it is in a stack, the one showing or the one Collections or Activity keeps. That covers its scroll (`KeptScroll`), and for Collections and a collection's own screen the search text, the filters, the layout and the selection (`CollectionsModel.keep`). A collection opened again starts with an empty search field.
- **Back.** There is no system Back button. The Back arrow at the top left of a pushed screen pops it at once. The left-edge swipe also goes back. Escape and a controller's B follow Android's order for its Back: an open panel closes, then a shelf selection clears, then the screen pops.
- **Server setup** is the first screen until the app has both a server address and a token, and opens from More with a Back arrow and no title. The address travels in a device backup and the token does not, so a restored device starts at setup with the address filled in. An address with a path keeps that path in every call. The token field is emptied before the screen goes, so the system does not offer to save the token as a password over the shelf. Saving a new server starts the app's model over, where Android restarts its process. On iOS the token is kept in the Keychain and `server.json` holds the address only. A run with `CLOUDSHELF_DATA_DIR` keeps both in that folder's `server.json`.
- **Theme** (`Theme/`). One setting for the whole app, shared with the readers: Follow System, Daylight, Midnight, Paper, E-ink, Night. `AppColors` holds every Material colour role of Android's five schemes, and views read it from the environment (`\.appColors`). `ShelfTextStyle`, `ShelfShape` and `ShelfTokens` are Android's type scale, corner radii and spacing, and the reader chrome uses the same scale. The theme chips are plain labels with no check mark, as Android's.
- **Collections** lists every collection as a shelf, Recent and Recently Added first, with a sticky row of pills: kinds, Covers or Spines, and Offline, which is a filter and not a screen. Under Offline every shelf, Recent too, is worked out from the downloaded items alone. VIEW ALL opens the collection with a search field and Covers, Spines and Details layouts. In Covers and Details the count, the field and the pills stay in place over the list; in Spines the whole screen scrolls. The first tap on an object selects it and raises the shelf's own action row (`SelectedShelfActions`) in a dock above the bar. A cover shows a thin bar along its foot while its item downloads or is verified.
- **Search** is its own screen over the whole library. An album or a series appears once.
- **Starting items.** Screens start an item through `\.shelfActions` and show a short message through `ShelfMessages`, which the shell draws above the bar. A widget link waits for the catalog, then opens its item. A music item also shows Now Playing.
- **Refresh** runs at launch, on every return to the app, from More, from the round button on Collections and with Command-R.
- **Controllers and keyboards** (`App/InputCommands.swift`, `App/InputFocus.swift`). A controller's D-pad, stick, A, B, X and Menu, and a keyboard's arrows, Return, Space and Escape become commands (`left`, `right`, `up`, `down`, `confirm`, `back`, `menu`). L1 and R1 are their own commands (`l1`, `r1`), as on Android: a reader turns by reading direction or moves a sentence with them, and a screen that does not take them gets `left` or `right`. A held button or key repeats, and the repeat is marked (`InputCommands.isRepeat`), so the readers count the first press only. The screen in front takes commands with `.onInputCommand`. Down from a screen lands on the bar. Single controls take focus too: a control marked `.inputFocus` (the panel rows, chips, steppers and switches, the shared buttons and rows of the music, activity, details, saves and video screens) can be moved to by its place on screen and pressed with confirm, and wears a primary outline while focused. An open panel (`.inputFocusScope`) keeps the focus inside itself: Up from the bar enters it, Down past its last control returns to the bar. On a screen, Up from the bar enters its controls. A touch puts every mark away. A selected card that a controller moved to grows to 1.025 with a deeper shadow, as Android's focused card.

To add a screen: add a case to `Route`, return its view from `ShellView.destination`, and push it with `router.push`. A screen that hides the system navigation bar puts `ShellTopBar` at its top.

## The shelf and the details page

Both are Android's screens, rebuilt for touch in `ios/CloudShelf/Shelf` and `ios/CloudShelf/Detail`. The shared Mac views for them are not used on iOS.

- **Shelf items.** `ShelfItem` is one catalog item as Android's screens see it, with its download state. `ShelfStore` (one per window, in the environment as `\.shelfStore`) keeps the catalog as shelf items and follows downloads, the opened history and activity. An album or a series is one object that stands for its tracks or episodes. The rules are pure functions in `ShelfRules` (objects, order, titles, the filled button, Recent, Recently Added) and `DetailRules` (bylines, facts, sizes, status lines).
- **The main shelf** (`ImmersiveShelfScreen`) puts every edition on one row of spines at one physical scale, with the selected edition turned out to show its cover. The filter at the top right picks All collections, Recent, Recently Added or one collection. The filter and the selection are saved on the device. A new install starts on All collections.
- **Taps and drags.** The first tap selects. A tap on the selected object does what the filled button does. A double tap is two taps, so it selects and starts once, even when the second tap lands on a neighbour. A sideways drag starts after 8 points and moves the selection one edition per 30 points, with no inertia, and never opens anything. `ShelfTaps`, `ShelfSelectionState` and `SpineCursorDrag` hold these rules for every shelf in the app. `SpineShelfRow` draws only the spines near the window, so a long shelf stays cheap.
- **The glide.** A selected object reaches the middle of its row in 90 ms and stays there while the slots around it settle under their spring, as on Android. The row's layout comes from the model, not from measured views, so `SpineShelfRow` adds the glide as a shift of the whole row. A selected cover on a cover shelf glides for the same 90 ms. A selection that was off screen is jumped to.
- **Packages.** Every object has a package record in millimetres (`PackageSpecs`): the server's, a known edition's, or an estimate for its format. Spines, covers and the faces of the details object are one set of CoreGraphics drawings (`Shelf/Faces`): supplied art fitted or cropped to its panel, or a generated face in the package's material colour with a platform band for games.
- **The details page** (`ItemDetailScreen`, `DetailPage`) is one layout for every kind: the object, title, one line, one filled button with up to three round buttons and More options, a status line, summary, facts, the kind's sections, related items and files. It is two-pane at 840 points wide or more, or when wider than tall and at least 560 points wide: any iPhone on its side and any full-screen iPad. A track's id shows its album and an episode's id its series.
- **Books and comics** follow the file, as on Android (`DetailRules.documentActions`). An EPUB is complete with its narration, says "Read or listen" when it has one, and offers "Finish download" while only the book is here. A comic or a PDF says "Read" and needs only its own file. A book that is neither has no button, no download and no status line. An item of unknown kind is treated as a book, in the reader too.
- **A series** starts at the shelf object's own episode, the first with a cover, and its Year, Audio and Subtitles facts are that episode's, with the language tags as stored.
- **The object** (`Detail/Package`) is Android's own renderer, not SceneKit: the same solid geometry, camera, lighting and motion, drawn as Core Animation layers. A sideways drag turns it all the way round, a vertical drag tilts it within limits, and it keeps turning after a flick. In the stacked layout a vertical drag scrolls the page instead. VoiceOver gets Rotate, Tilt and Reset actions.
- **Games.** A game that is not on the device has Download. One that is has Play, which hands it to another app, and a RetroArch game has a Saves card. PS2 and GameCube games say "Not playable on this device" and offer no download. See [Games](#games).
- **Not the same as Android.** Downloads go to the app's own storage, so there is no folder choice and no "Download folder" or "RetroArch app and core" row. The More options menu and the playlist picker are system menus. A PlayStation 2 or GameCube game has no "Plays in" fact, since nothing plays it here. The search field has a button that clears it.

## The text reader

EPUBs, and a PDF read as reflowed text, open in the iOS text reader (`ios/CloudShelf/Books`). It is a port of Android's `BookReaderActivity`, not the Mac's window reader, and it follows [reading.md](reading.md): the page alone, edge to edge, a small page number in its bottom margin, and the bar on a tap in the middle.

| File | What it holds |
| --- | --- |
| `Books/BookReaderModel.swift` | The reader's state and rules: opening, chapters, the settle sequence, turns and the queue, the place, search, Back. |
| `Books/BookReaderModel+Listening.swift` | Narration, timed illustrations, the rapid reader, page notes and highlights. Calls into the offline store are in `BookFiles` and `BookNarrationPackages` here. |
| `Books/BookPageView.swift` | The page: a web view that takes no touches, and the view over it that owns them all (tap zones, swipes, the held curl, queued touches). |
| `Books/BookWebContent.swift` | Serves the book to the web view and writes the reader's style block into each chapter. |
| `Books/BookReaderScreen.swift` | The screen: page, page number, bar, strip, Display and More panels, Contents, loading and error states. |
| `Books/BookIllustrationView.swift`, `RsvpReaderScreen.swift`, `BookNarrationPlayer.swift` | Timed illustrations with the transcript, the rapid reader, and the narration player. |
| `Reader/` | Pieces the page reader shares: `ReaderParts.swift` (search panel, selection card, zoomed picture, Pages and Reading layout choices), `ReaderBar.swift` (chips, steppers, switch rows, the page number, the place slider), `PageCurlView.swift`, `PageNotes/`. |

The rules both Apple apps share with Android are in `macos/CloudShelf/Books` and `Reader`: `EpubBook.swift` (chapter list, layout hints, limits), `ReaderLayout.swift` (layout choice, settings), `ReaderHtml.swift` (the style block), `BookSearch.swift` (`BookPages`: page numbers, fractions), `PageTurnRules.swift`, `Rsvp.swift`, `Narration.swift`.

How it behaves:

- **Links.** A tap on a link follows it wherever it is on the page, in the side thirds too. A link out of the book is refused. Only a chapter that has links is asked before a side tap turns the page.
- **Turning pages.** A tap on the left or right third turns as the finger lifts. A swipe turns too. With the animation on, in horizontal text, a drag lifts the page as a curl that follows the finger and lands past 36 percent or on a fling. A touch made while a page is turning is queued, one page each. Vertical Japanese and right-to-left books mirror all of it.
- **The bar** is the app's (`ShelfBar`): Shelf, Contents, Search, Display, More. Above it a strip shows the time, the chapter, the page, the progress and a slider through the whole book. The time changes on the minute. While a page turns into another chapter the strip keeps the chapter it left until the turn lands. The next page turn hides it.
- **Display** has the theme, Reading layout (a PDF's text only), Page layout (Book default, Horizontal, Vertical Japanese), Pages where two fit, font, text size, line spacing, side margins, page-turn animation, page number and screen rotation, with Android's values and steps. Text size is written into the page's CSS, because WKWebView has no text zoom.
- **Search** is the panel across the top. It runs on the Search key, lists up to 500 results as chapters are read, and marks every match on the page.
- **A long press** picks a paragraph into a card with selectable text and Copy all. The card also has highlight colours and Note: they make a synced highlight of the paragraph, or of the words selected in the card. A tap on a highlight opens its colours, note, Copy and delete. More has "Highlights and notes" with the list. Android has no synced highlights yet; these are the Mac's.
- **A double tap** on a picture opens it over the page: pinch, drag, double tap for 250 percent, tap to close.
- **The rapid reader**, **listening** and **timed illustrations** are in More, with Android's rows, messages and rules. Narration plays in `BookNarrationPlayer`, which outlives the reader screen: it keeps playing in the background, shows on the lock screen with 10 second skips, and hands the Now Playing slot to and from music. Before the first timed illustration the book shows as the object from its details page, which turns under a finger.
- **Narration streams** go through `StreamAsset.make`, as music and video do (`Core/StreamLoader.swift`). The player is given an address with a scheme of the app's own, and every byte range is one request of the app's, with the token decided for it and no redirect followed. The recording is pinned with `If-Match` to its hash.
- **Narration offline.** A downloaded narrated book plays from its package: the audio file is opened by the manifest's media type, and the pictures are read as files. When the server has pictures the package lacks, or other pictures for the same recording, the reader shows them and brings the package up to date behind the page. Only the missing pictures are fetched. A book that no longer has a narration loses its package when it is next opened.
- **Annotate this page** saves a picture of the page and opens its pen note (`Reader/PageNotes`). Notes stay on the device, in `book-notes/` beside the other app data, in Android's file format. A pencil double-tap switches between pen and eraser. On the note screen Escape or a controller's B closes a panel, then the bar, then the note. The screen is not kept awake while a note is open.
- **The place** is saved on the device after every settled page and synced as Android writes it: the chapter index, the page over the chapter's last page as a 32-bit float, and the offset of the page's first words. A place held from another device is found again by its words after a rotation or a new text size.
- **A PDF's text view** asks the server's summary first, for at most 3 seconds, and falls back on the saved one. If the server no longer offers the PDF as text, the cached edition is removed and the pages open. A fetch that fails stays on screen with Retry and the text view stays the remembered one. An edition over 256 MiB is refused.
- **Back.** A swipe in from the left edge closes one thing at a time in Android's order, then leaves the book. Shelf in the bar goes to the shelf.
- **Keys.** With a keyboard or controller, left and right turn the page the way the book reads, Escape or B goes back, Return, A or Menu shows the bar. The rapid reader takes Space, the arrows, Page Up and Down, minus and plus.

Settings use Android's names under an `epub_reader.` prefix in the app's defaults: `textZoom`, `lineHeightPercent`, `pageMarginPx`, `fontFamily`, `pageAnimation`, `pageNumber`, `rsvpWordsPerMinute`, `narrationPlaybackSpeed`, `readerLayout.<itemId>`, and per file hash `.chapter`, `.pageFraction`, `.pageCounts`, `.illustrationMode`, `.rsvpChapter`, `.rsvpPage`, `.rsvpWord`.

Differences from Android, all forced by iOS:

- The page keeps clear of the Dynamic Island and the home indicator on every side, so in landscape it is narrower than the screen.
- Messages that are toasts on Android are a short banner above the bar.
- "Always rotate" is not offered.
- A link is found by asking the page, since the web view takes no touches. In a chapter with links a side tap turns a few milliseconds later.
- The rapid reader's word is saved when it pauses and at each sentence end, not at any moment. A reader the system ended comes back in the rapid reader at that word, paused, in listening mode if it was.
- An edition of a PDF without a usable page map goes back to the pages. Android reads it as a plain EPUB.

UI tests are in `ios/CloudShelfUITests/Books`. They need the three reader fixtures in the demo library (a vertical Japanese book with ruby, a picture book, a narrated book with timed illustrations).

## The page reader

Comics (CBZ) and PDF pages open in one image page reader (`ios/CloudShelf/PageReader`). It is a port of Android's `ComicReaderActivity`, not the Mac's two readers: every page, from a CBZ or a PDF, is drawn as a picture, so one screen, one gesture model and one cache serve both. It follows [reading.md](reading.md).

| File | What it holds |
| --- | --- |
| `PageReader/PageReaderRules.swift` | The rules, with no views: the locator and its reducer, zoom and swipe arbitration, the key map, the dominant page of the scroll list, the one or two pages layout, the fit and zoom mapping for taps and marks, the curl's timings, sizes, and the settings keys. |
| `PageReader/PageDocuments.swift` | The three documents behind one interface: a CBZ on the device, a CBZ streamed page by page, and a PDF on the device, whose pages are rasterised with Core Graphics. |
| `PageReader/PageRenderer.swift` | Decoding to the size on screen, the cache of drawn pages, the theme's tint, light and dark pages, the dark page's edge colour. |
| `PageReader/MaterializedPageStore.swift` | The streamed-page cache on disk. |
| `PageReader/PageDocumentText.swift` | A PDF's summary (outline, text) and text layer from the server, with search and paragraph picking. |
| `PageReader/PageReaderModel.swift` | The reader's state: opening, drawing and drawing ahead, turns, the held turn, zoom, search, lookup, page notes, the place. |
| `PageReader/PageCanvasView.swift` | The page area in UIKit: pages in their regions or the scroll list, the curl sheet, and every touch. |
| `PageReader/PageReaderScreen.swift`, `PageLookupCard.swift` | The screen: loading, download and error panels, the bar, strip, Display and More panels, Contents, search, the lookup card, keys. The host that switches a book PDF between its pages and its reflowed text. |

How it behaves:

- **Opening.** A CBZ reads from its download when there is one, else it streams. A PDF is read from its own file: opening one that is not on the device shows a panel and downloads it through the offline store, then opens by itself. Errors show in a panel over the last good page, with Try again. A copy on the device whose length is not the catalog's is not read: a CBZ streams, and a PDF is fetched again.
- **A CBZ on the device** is refused, in Android's words, with more than 100,000 entries, a name over 4,096 bytes, 16 MiB of names, a name listed twice, a page over 256 MiB or a page that expands more than 1,000 times. Each page is checked against its size and CRC-32 as it is read. ZIP64 archives open.
- **Turning pages.** The tap zones are thirds of the whole screen, from its very edge: under 34 percent and over 66 percent turn, the middle brings the bar. A side tap turns as the finger lifts. With the animation on, a sideways drag lifts the screen as one sheet that follows the finger and lands past 36 percent or on a fling. A tap or key turn plays the same curl in 300 ms. Without the animation, and always in E-ink, a swipe of 64 points turns on lift. A right-to-left comic and the Manga layout mirror the taps.
- **Layouts.** Page, Scroll and Manga, stored and synced under Android's names. Pages (Auto, One, Two) shows where the screen has room for two panes of 240 points. Facing pages meet at the spine and pair as 1 and 2, then 3 and 4. Scroll is one list of every page; the page that fills 55 percent of the screen is the place. The small page number names every page on screen: "7–8" for two facing pages, and in Scroll the page being read with its neighbours, such as "4–6".
- **Zoom.** Pinch from 100 to 800 percent, double tap for 250 percent and back, drag to pan. Zoomed in, pages do not turn, except by a swipe that starts with the page resting on that edge. The page is drawn again at its zoomed size.
- **The bar** is the app's: Shelf, Contents (a PDF with an outline), Search (a PDF with text), Display, More. The strip above it has the time, the section, the page, the progress and a slider. Display has the theme, Reading layout (a book PDF with text), Page layout, Pages, direction, zoom, page-turn animation, page number, screen rotation and, with a text layer, Outline text boxes. More has Annotate this page.
- **Themes.** A book's light pages are tinted to the theme. In a dark theme, pictures on the page are kept the right way round and dimmed. A page that is already dark is left as designed and lends its edge colour to the space around it. A comic's art is never tinted.
- **A PDF with text** has search (on the Search key, up to 200 results, marked on the page), a long press that picks a paragraph into the selection card, and, for a book, Reflowed text, which opens the text reader on the same PDF page. The outline, search and paragraphs come from the server, as on Android, so both find the same results.
- **Manga text.** A tap on a speech bubble opens the lookup card beside it, with readings, the picked word's meanings, and chevrons through the page in reading order.
- **Page notes** are the text reader's (`Reader/PageNotes`): one note per page of a file, in the same files.
- **The place** is saved a second after its page is drawn, and at once when the reader leaves the screen. It syncs as Android writes it: `page`, `fraction`, `mode` and `direction`, under `comic`, or `book` for a book PDF, so the text view shares it.
- **Streamed pages** are asked for at the screen's size in the server's 256 pixel steps and kept in `Library/Caches/CloudShelf/reader-pages/<sha256>/`, 512 MiB across every comic, least recently used out first. The pages one and two turns ahead and one back are drawn while a page is read.
- **Back and keys.** A swipe in from the left edge closes one thing at a time (a panel, the card, a selection, search, zoom, the bar), then leaves. With a keyboard or controller: left and right are the screen's sides, up, down, Page Up and Page Down are previous and next, Return, Space and A show the bar, Escape and B go back. While the bar shows, left and right move along it.

Settings use Android's names in the app's defaults: `reader_default_mode`, `reader_default_mode_book`, `reader_show_text_boxes`, `reader.pdfView.<itemId>`, the text reader's `epub_reader.pageAnimation` and `epub_reader.pageNumber`, and the Pages keys both readers share.

Differences from Android, all forced by iOS or by the shared code:

- No fold rules: no iPhone or iPad has a hinge.
- A drag that starts within 24 points of the left edge is the Back swipe, not a page turn. A tap there turns the page.
- A downloaded CBZ is read in place from its archive, not unpacked to the page cache.
- The copy on the device is checked by its length at each open, not hashed again.
- The cache of drawn pages is sized from the device's memory (at most 192 MiB), since iOS has no memory class.
- A connected keyboard shows the bar, as a controller does. L1 and R1 turn by reading direction, also while the bar shows. A held key turns one page.
- A reader that the system ended is reopened by the shell at its page and zoom. That page is kept for this one return: any other open starts from the synced place, and the kept page is dropped.
- A comic whose metadata says right to left opens right to left, as on the Mac. Android opens it left to right unless Manga or Right to left is chosen.

UI tests are in `ios/CloudShelfUITests/PageReader`. They need two more fixtures in the demo library: a right-to-left comic with a text layer ("Page Reader Manga 01") and a PDF with an outline ("Page Reader Handbook"). `python3 tools/ios-page-fixtures.py .local/ios-dev` makes them (it needs Pillow); rescan Books and Comics afterwards. `TEST_RUNNER_PAGE_SHOTS=/folder` makes `PageReaderScreenshotTests` write pictures.

## Music

Music is Android's, screen for screen. The screens are in `ios/CloudShelf/Music`. The player and its rules are shared with the Mac app in `macos/CloudShelf/Music`.

| File | What it holds |
| --- | --- |
| `Music/MusicPlayer.swift` (shared) | The one `AVPlayer`: queue, play decision, shuffle and repeat, errors and the retry, the saved queue, the sleep timer, the audio session, Now Playing and remote commands. `NowPlayingSlot` is here too. |
| `Music/MusicRules.swift` (shared) | Pure rules: `decidePlayAction`, `QueueSnapshot`, `PlayOrder`, time format, the `If-Match` header, the error texts. |
| `Music/SoundProcessing.swift` (shared) | Sound settings, the loudness gain rule, the ten-band equalizer and the audio tap. |
| `Music/StreamAsset.swift` (shared) | The one place a remote stream becomes an asset, for music, video and narration. It goes through `StreamLoader`, so the token is decided per request and no redirect is followed. |
| `Music/MusicLibraryBrowser.swift` (shared) | Android's browse tree, "what to queue" rule and spoken search, as pure functions. Nothing shows them yet. |
| `MusicHomeScreen.swift`, `ArtistScreen.swift`, `PlaylistScreen.swift`, `PlaylistPicker.swift` | Browsing: the music home, an artist, a playlist or Favorites, the "Add to playlist" sheet. |
| `NowPlayingScreen.swift`, `MusicMiniPlayer.swift`, `LyricsPanel.swift` | Now Playing with the queue sheet, the bar above the navigation, lyrics. |
| `SoundSheet.swift`, `EqualizerScreen.swift` | The Sound sheet and the equalizer. |
| `MusicBrowse.swift`, `MusicParts.swift` | The screens' rules (sorts, artists, recently played, layout numbers) and shared pieces (cover mosaic, chips, buttons). |

An album's page is the shared details page (`Detail/ItemDetailScreen.swift`).

How it behaves:

- **Music home.** A music collection opens it, and "Music library" in an album's More menu opens it over every music collection. Search, the Title, Artist and Year chips, genre chips, then Recently played, Playlists (Favorites first), Artists and Albums. While searching or with a genre chosen only the albums show, under "Results".
- **Play decision.** A tap on the current track pauses or resumes it. A tap on another track of the queued album or playlist jumps to it. Anything else replaces the queue. Play next and Add to queue on an empty queue load the tracks without starting.
- **Shuffle** is a mode of the player. The queue on screen keeps its order and the player walks a shuffled one, made when the queue is set. As on Android, the track that starts the queue sits at a random place in that order: without repeat, the tracks before it do not play.
- **Now Playing** is a route. The art is beside the controls from 640 points wide, in Android's row: the art centred in the narrower column, the controls at most 520 points wide. A sideways swipe on the art skips. The bar's second place reads Queue and opens the queue sheet: tap to jump, hold and drag to reorder, swipe or the X to remove, Save to make a playlist, Clear to empty it.
- **The mini player** shows while a queue exists. Its last button is Next while playing and Close while paused. Close and a sideways swipe close the player and keep the saved queue.
- **The saved queue** is Android's JSON under the defaults key `music_player_queue`. A queue played in the last two hours comes back at launch, paused, at its place. A queue left paused for two hours closes.
- **Errors.** The line under the transport uses Android's words, with Retry. A network error is retried once per track after 1.5 seconds. Ogg Vorbis and Opus tracks show "This format cannot be decoded on this device": AVFoundation has no decoder for them.
- **Sound.** Loudness normalization, the equalizer, bass boost and speed are saved per device under `music_sound`, with Android's field names. The equalizer has ten fixed bands and a fixed preset list, where Android asks the phone. Gain, equalizer and bass run in an `MTAudioProcessingTap` on the player item, for a stream and for a downloaded file alike.
- **Sleep timer.** 15 to 90 minutes or the end of the track. The last ten seconds fade, then the player pauses. It is not kept across launches.
- **Lyrics** show in place of the art when the track has them. Synced lines follow the position and seek on a tap. They are kept in memory per track.
- **Favorites, playlists and history** go through `app.music.state`, which writes to disk first and replays to the server. A favorite or history change for a track that has left the catalog is dropped: when a catalog refresh ends whole, and when the server answers 404 for it. Any other failure keeps the queue and is silent. A change that cannot be written to the device shows "Music state could not be updated".
- **Downloads** go through `app.offline`. A track row says "On this device", "Downloading" or "Download failed". Download is on the album's page and its track rows only, as on Android: an artist has no menu, and a playlist's menu holds Rename and Delete playlist. Favorites has no menu.
- **Listening position.** The player saves the current track's position to the progress sync as stream kind `audio`, every 15 seconds, on play and pause and on a track change, as Android does. A track that plays to its end is saved as completed, under repeat one too, and once the queue has ended every later save keeps `completed`. Nothing reads it back yet.
- **Activity.** Listening time is the exact playing intervals, one session per track, kept when it lasted a minute.

Background audio and the system controls:

- The app uses the `playback` session category and the `audio` background mode. The session is made active when music starts.
- An interruption (a call, another app's audio) pauses music. It resumes when the system says it should. Headphones unplugged or a Bluetooth device lost pauses it.
- The Lock Screen and Control Center show the title, artist, album, artwork, position and speed. Play, pause, next, previous and the position slider work from there and from a headset. There is no like button, as in Android's notification.
- Music and book narration share the Now Playing slot through `NowPlayingSlot`: the one that started last owns the info and the commands.

Not the same as Android:

- The `audio` progress record also carries `page` and `fraction` as zero.
- There is no CarPlay and no "play …" voice command. The rules behind them are ported (`MusicLibraryBrowser`). A car screen needs Apple's CarPlay audio entitlement.
- The Lock Screen has next and previous, not 10 second skips: iOS shows one pair or the other.
- A killed app cannot be started again from the Lock Screen. The queue comes back at the next launch instead.

UI tests are in `ios/CloudShelfUITests/Music`. They need extra albums in the demo library: "Night Signals" with a synced `.lrc` file, "Field Day", the two-disc "Two Rooms" and an Opus track. The launch argument `-musicProbe YES` makes Now Playing publish the player's position and the tap's output for them.

## The video player

A series is one object on the shelf and one details page with its episodes by season (see [The shelf and the details page](#the-shelf-and-the-details-page)). Play, or a tap on an episode, opens the player (`ios/CloudShelf/Video`). It is a port of Android's `VideoPlayerActivity` and `VideoPlayerService`, not the Mac's window player, and it does not use the system player's controls.

| File | What it holds |
| --- | --- |
| `Video/VideoRules.swift` | The rules, with no player: the queue, where to resume, the checkpoint guard, which source the player gets, the revision pin, error texts, the saved queue, WebVTT cues. |
| `Video/VideoTrackRules.swift` | Android's `TrackPolicy` and `TrackJson`: the inventory, language matching, automatic audio and subtitle choice, matching a saved choice on another episode, the track description lines. |
| `Video/VideoTrackStore.swift` | Language preferences and saved choices under Android's key names, and the inventory cache. |
| `Video/VideoPlayerController.swift` | The one player of the app. No view owns it. |
| `Video/VideoPlayerScreen.swift` | The screen: picture, controls, bar, status panel, the Tracks and Languages dialogs. |
| `Video/EdgeBackSwipe.swift` | The left-edge swipe for a screen with no navigation bar. The notebook editor uses it too. |

How it behaves:

- **The queue.** The whole series in the item's library, by season, episode and sort title, starting at the chosen episode. Play on a series starts its first episode. When an episode ends the next starts by itself. Next and Previous walk the series; Previous restarts the episode after its first three seconds.
- **The screen.** The picture sits on black and keeps clear of the bar at all times, so showing the bar never resizes it. A tap on the picture shows or hides the controls: previous, back 10 seconds, play or pause, forward 10 seconds, next, and a time bar. They leave after 5 seconds while a video plays and stay while it does not. The app's bar (Shelf, Tracks, More) is on screen exactly while the controls are. The status bar stays, and the screen stays awake while the player is open.
- **Which source plays.** AVPlayer opens MP4, M4V and MOV by itself and cannot open Matroska or WebM at all. A file plays directly, over authenticated HTTP Range with `If-Match: "sha256-…"` on every request, when its container opens and its streams decode (H.264 or HEVC video; AAC, AC-3, E-AC-3, MP3 or ALAC audio). Every other file plays through the server's HLS copy stream, or its HLS transcode when the video cannot be copied. With no HLS on the server a Matroska file cannot play, and the player says so. Nothing falls back by itself after a failure: Retry is in the status panel.
- **Tracks.** The Tracks dialog lists the file's audio and subtitle tracks from the server's inventory, each with its language, codec and a status line. Auto follows Android's rules: the file's default audio unless an audio order is set, dialogue subtitles only when the audio is not understood, a forced or signs track otherwise, never another language. A manual choice is kept for the item, or for the series with "Remember for this series", and found again on the next episode by what the track means. Languages holds the ordered lists and switches behind Auto.
- **Subtitles.** In the HLS copy stream the embedded text tracks are WebVTT renditions and the system draws them. An ASS or SSA track arrives as plain dialogue: its styles, positions, fonts, animation and karaoke are lost, and its row says so. A sidecar SRT or WebVTT file, and an embedded text track of a file that plays directly or through the transcode, is fetched as the server's WebVTT copy and drawn by the app as plain text; these do not show in Picture in Picture. An ASS sidecar and bitmap tracks (PGS, VobSub) cannot be shown.
- **Tracks before the first play.** The inventory of a file is kept on the device by item and revision. With none stored yet, it is built from the catalog (the item's streams and its subtitle files), so the Tracks dialog and the track rules work before the server's descriptor arrives, and without it.
- **Watch state.** A checkpoint is saved every 15 seconds while playing, on every pause or stall, at the end, when the app leaves the screen and when the player closes, and only for an item that became ready. It goes to `watch-state.json` first and then to the server, and to the `video` progress stream. An episode is watched only when it plays to its end. The start episode resumes at the synced place, else at the saved one, with no threshold; every other episode starts at 0.
- **Off screen.** Leaving the app while a video plays moves it into Picture in Picture. Without Picture in Picture the video pauses: there is no sound-only playback behind another app, as on Android. The lock screen shows the episode and its series with play, pause, 10 second skips, next and previous. Music, narration and video share one Now Playing slot (`NowPlayingSlot`): the one that started last owns it and the others stop.
- **More** shows the source ("Remote direct", "HLS copy" or "HLS transcode"), the state, the selected tracks and any notice or failure, with Retry, Cancel loading and External player. A stream cannot be handed to another app, because the token would have to be in the address. Android offers "Open in another player?" for a local file only. Neither app downloads video, so that branch does not exist here.
- **Errors** use Android's words. A refused request, a missing file included (404 or 410), reads "Server rejected the request…", with the reason for the status in the panel.
- **After the system ends the app.** The queue, the episode, the place and whether it was playing are saved under `cloudshelf_video_playback.queue` in Android's shape. When the shell brings the player's screen back at the next launch, the player takes that queue up again as it was. Closing the player, or closing the app by hand, removes it.
- **Back.** A swipe in from the left edge closes a dialog, then returns to where the video was opened. Shelf goes to the shelf.
- **Activity.** Exact playing time per episode, counted while the picture actually moves.

Settings use Android's names in the app's defaults: `video_track_preferences.languages`, `.item:<itemId>:<audio|text>`, `.series:<seriesId>:<audio|text>`, and `cloudshelf_video_playback.queue`.

Differences from Android, all forced by iOS:

- Android plays every file directly. iOS plays what AVPlayer cannot open through the server's HLS streams, so the server needs FFmpeg for Matroska.
- ASS subtitles are plain text, and bitmap subtitles are not shown.
- Picture in Picture uses the video's own shape, not 16:9, and the system's own buttons.
- The caption language of the system is not readable, so the first subtitle order is the device's languages.

Not checked: Picture in Picture and the lock screen controls, which need a real device. AirPlay.

UI tests are in `ios/CloudShelfUITests/Video`. They need the five-episode "Sample Show" of the demo library and FFmpeg on the server. `TEST_RUNNER_VIDEO_SHOTS=/folder` makes them write pictures. The launch argument `-videoControlsStay YES` keeps the controls on screen, for tests that work them.

## The notebook editor

A notebook opens in the iOS editor (`ios/CloudShelf/Notebooks`), a port of Android's `NotebookActivity`. PencilKit is not used: it cannot keep the stored vector format.

| File | What it holds |
| --- | --- |
| `Notebooks/NotebookInk.swift` | The ink rules (page millimetres, paper lines, the width formula, colours, drawing strokes) and `NotebookInkView`, the page with its touches. |
| `Notebooks/NotebookEditorModel.swift` | The editor's state and rules: strokes, undo, pages, sync fixes, late replies. |
| `Notebooks/NotebookEditorScreen.swift` | The screen: page, foot band, bar, strip, the Pages, Pen and More panels. |

How it behaves:

- **The page** keeps the notebook's shape and fills the space above the band, 10 points in from the sides and top. Paper is never themed. Ruled and grid paper draw their lines at the notebook's spacing.
- **The bar** is the app's: Shelf, Pages, Pen and, when there is ink or a sync problem, More. It shows when the notebook opens. The first touch on the page puts it away and still draws. A tap on the band under the page brings it back. The strip above it has the time, the notebook, how it is saved, the page arrows and Undo.
- **Drawing.** A finger and an Apple Pencil both draw, always. A second touch of either kind cancels the stroke in progress, and nothing draws until every touch has lifted. There is no palm rule, as on Android. Every sample the system delivers is stored, with the pencil's pressure; a finger stores 1. Predicted samples are drawn and never stored. A pencil double-tap or squeeze switches between Pen and Eraser.
- **Pen** has Pen and Eraser, Android's four colours and three widths (1, 1.5 and 3 mm). The eraser adds a stroke that wipes the ink under it and leaves the paper. Undo removes the page's last stroke, whoever drew it, the eraser's too.
- **Saving.** Every finished stroke, undo and clear is written to a draft on disk at once (`app.notebookDrafts`), then sent with `If-Match`. A page request waits 30 seconds at most. With no connection the page reads "Saved locally · Offline" and is sent when the network returns. A page that changed on the server is a conflict: More offers "Retry local" and "Reload server", and nothing is merged.
- **The stored page** is what Android writes: the same keys in the same order, every number a 32-bit float printed as Android prints it. `NotebookInkJSON` in the shared code does this for both Apple apps.
- **Pages.** The Pages panel lists every page and Add page, which needs a connection. The page viewed last is kept in the `notebook` progress stream.
- **Back.** While the bar shows, a swipe in from the left edge closes a panel, then leaves the notebook. With the bar away the edge belongs to the pen. Shelf goes to the shelf.
- **Activity.** The editor counts as use in ten-minute windows from the last touch.

Differences from Android:

- Apple Pencil has no eraser end or button, so the double-tap switches the tool instead.
- Android's Back hides the bar before it leaves. Here the first stroke already does.

As on Android there is no zoom, no pan and no redo. Page notes in the readers keep their own format (whole strokes as fractions of a picture) and their own view.

Not checked: a real Apple Pencil (pressure, double-tap, and whether a resting palm reaches the page as a second touch and cancels a stroke). The simulator has fingers only.

UI tests are in `ios/CloudShelfUITests/Notebooks`. `TEST_RUNNER_NOTEBOOK_SHOTS=/folder` makes them write pictures.

## Activity

Activity is Android's, screen for screen (`ios/CloudShelf/Activity`). The rules are shared with the Mac app in `macos/CloudShelf/Core/Activity.swift` (the store, the trackers) and `Core/ActivityRules.swift` (the analytics).

| File | What it holds |
| --- | --- |
| `Core/ActivityRules.swift` (shared) | Pure rules: period ranges with Monday weeks, range labels, the split of a session across a boundary, the bars, top items, the streak, the 8 week trend, the heat map, duration text. |
| `Core/Activity.swift` (shared) | `ActivityStore` (the saved sessions, the queue, sync), `ActivityLimits`, `ActiveUseWindow` and the two trackers. |
| `ActivityOverviewScreen.swift` | The Activity place of the bar. |
| `ItemActivityScreen.swift` | One item's time. An album covers its tracks and a series its episodes. |
| `ActivityEditorScreen.swift` | Add time and Edit session, the item picker, the date and end time pickers. |
| `ActivityTimer.swift`, `ActivityTimerStrip.swift` | The live timer and its strip above the bar. |
| `ActivityParts.swift` | Cards, rows, the charts, the kind colours. |

How it behaves:

- **Overview.** Day, Week, Month and Year, starting on Week. The arrows step the period, up to a year ahead. The header has the period's total and one line: the change from the previous period, or the number of sessions. "Daily rhythm" has six 4-hour bars for a day, a bar per day for a week or month, and a bar per month for a year, stacked by kind. A tap on a bar filters the session list to that bar's day, and a second tap clears it. Below are the time by kind, the top eight items and the sessions.
- **Totals.** A session's active seconds are spread over its wall-clock span, and each period gets the part that overlaps it, rounded down, never under one second. Weeks start on Monday whatever the region. Durations read "1h 05m", "12m" or "<1m". Times are 12-hour, as on Android.
- **One item** opens from a top item's row and from Activity in a details page's More menu. It shows this month's and all time, the session count, the average and the streak, the last 8 weeks, a heat map of the week once there are three sessions, and every session.
- **Add time and Edit session.** An item from the catalog (the picker lists 30 matches), a duration from the quick buttons or in 5 minute steps from 1 minute to 24 hours, a day and an end time. The start is the end less the duration. A note takes 1000 characters. An edit keeps the item. The bin asks "Delete this session?" and writes a tombstone.
- **Limits** before a session is stored: 60 seconds to 24 hours of active time, no more than the wall span plus a minute, and at most 7 days of wall span.
- **Sync.** Every add, edit and delete is written to `activity.json` first and queued. A pass sends the queue oldest first, then takes the server's whole list. Any failure stops the pass and leaves the row queued, a conflict (409) included: the change is sent again on the next pass and the server's copy does not replace it. A pass runs after each change, on every return to the app, on refresh, and 15 minutes after a failed pass while the app stays open. A pass asks the system for background time, so a session recorded as the app leaves the screen is still sent.
- **The live timer** starts from "Start a live timer instead" and when a game is handed to another app. One timer exists at a time. It counts wall time, so it goes on while the app is suspended or ended, up to 24 hours. Pause banks the time so far. Stop keeps a session of a minute or more, with source `timer`. A game's timer stops by itself the first time the app comes back from the background. The timer is saved in the app's defaults under `activity_timer.` with Android's field names. After a restart of the device it comes back paused.
- **Trackers.** The readers and the notebook count ten minutes past the last interaction: any touch anywhere in the window, a key or a controller button, as Android's `onUserInteraction`. Music, narration and video count exact playing time, and a stall does not count. A session under a minute is dropped. A movie is recorded as watching.
- **Device IDs.** The app keeps two, as Android does: one for activity sessions (`activity.device` in the app's defaults) and one for progress, game saves and annotations (`sync.device`). `Platform.deviceID` makes both. A new ID starts `iphone-`, `ipad-` or `mac-`, where Android writes a bare UUID. A stored ID is never replaced, whatever its prefix, so a device restored from another's backup keeps that device's IDs, as on Android.

Differences from Android, all forced by iOS:

- There is no timer notification, so no permission is asked for. A Live Activity stands in for it (see [Widgets, links and notifications](#widgets-links-and-notifications)).
- iOS cannot see which app is in front. Android stops a game's timer when the emulator leaves the screen (Usage Access). Here the timer stops when the app itself returns.
- The date and time pickers and the item picker are sheets.
- There is no background job. A queued change waits for the app to be open.

Kept from Android on purpose: an edit shows the session's start day and applies it to the end time, so a session that crossed midnight moves when saved again. In the Year view a bar filters to sessions that started on the first of its month.

UI tests are in `ios/CloudShelfUITests/Activity`. They write their sessions into the run's data folder and pass `-activityLocal YES`, which keeps activity off the server. One test syncs a session and deletes it again. `TEST_RUNNER_ACTIVITY_SHOTS=/folder` makes them write pictures.

## Games

Android starts an emulator with the game's file, a core and a config path, reads RetroArch's save folders through a folder grant, and sees the emulator leave the screen. iOS allows none of that as is. The iOS app keeps Android's rules and replaces only the parts iOS forbids. The code is in `ios/CloudShelf/Games`.

| File | What it holds |
| --- | --- |
| `GameLauncher.swift` | The one Play path, the checks before it, the hand-off, the copies in Documents, the capture on return. |
| `GameSaveCoordinator.swift` | A port of Android's `GameSaveCoordinator`: bindings, the launch gate, captures, the queue, restore, undo. |
| `SaveSafety.swift`, `GameRestoreTransaction.swift`, `SaveJournal.swift` | Ports of `SaveSafety.kt`, `GameRestoreTransaction.kt`, `GameSaveVersion.kt` and the private journal. |
| `FolderSaveTree.swift` | The picked folders as the engine sees them, and the check of a game package's files. |
| `GameSavesPanel.swift`, `GameRestoreScreens.swift`, `GameSaveUi.swift` | The Saves card, the Saves page, a version's page with the guided restore, the undo page. |

**Files other apps can see.** A downloaded game stays in the offline store. A copy of every file is also kept at `Documents/Games/<platform>/<title>/<file>` under its catalog name, so a CUE sheet finds its tracks. The copy is a clone: it shares the download's bytes on disk, so a game takes its space once, and another app that changes its copy cannot change the verified download. File sharing and opening in place are on, so the folder shows in the Files app under the app's name. Remove download removes the copies, and the files Play put in RetroArch's `downloads` folder.

**Play is a hand-off.** In order:

1. Every file of the game must be on the device and readable. The messages are Android's.
2. For a RetroArch game with no saves folder yet, the app asks: "Choose RetroArch folder", "Open without backups" or Cancel. Android has no second choice; here a game can also go to an emulator whose saves no other app can reach. "Open without backups" holds for that one launch, and the next Play asks again.
3. With a saves folder, the game gets its save binding on the first Play, and the saves are captured before every hand-off.
4. If the folder is RetroArch's own and RetroArch is installed, the game's files are copied into its `downloads` folder and the app opens `retroarch://game/~/Documents/RetroArch/downloads/<file>`. Otherwise the system "Open in…" sheet shows for the game's file. "Open in another app" in More options always shows the sheet.
5. The play timer starts. It stops when the app is in front again.

The checks have Android's limits: 8 seconds for the game's files and 90 seconds for the save steps before the hand-off, then "Checking the downloaded game timed out. Confirm the storage folder is available and try again." The button on the details page reads Play, as on Android. "Open in another app" in More options always shows the system sheet.

What is known about each emulator, read from its public source and not tried on a device:

| Emulator | How a game gets there | Link the app uses | Saves |
| --- | --- | --- | --- |
| RetroArch | "Open in…" copies the file into its `downloads` folder. It does not start the game. With the folder granted, the app puts the files there itself. | `retroarch://game/<path>`, where `~` is RetroArch's home folder. The core is the one already loaded, else the first that fits. A core cannot be named. | `saves/<core>/` and `states/<core>/` in its Documents folder, visible in Files. Synced. |
| Delta | "Open in…" imports the file. It does not start the game. | `delta://game/<SHA-1 of the file>`, for a game it already holds. Offered in More options when Delta is installed and plays the platform. | Kept inside Delta. Not synced. |
| Provenance | "Open in…" imports the file and appears to start it. | `provenance://open?md5=<MD5 of the file>`, for a game it already holds. Offered in More options when installed. | Kept inside Provenance. Not synced. |
| Any other | "Open in…". | None. | Not synced. |

PlayStation 2 and GameCube games show "Not playable on this device" and cannot be downloaded.

**Save sync** covers RetroArch games, as on Android. The twin of Android's folder grant is a folder picked once in the document picker, for RetroArch "On My iPhone > RetroArch", kept as a security-scoped bookmark. The folder must hold `saves` and `states`. Inside them the game's core folder is found by Android's rule (the name reduced to letters and digits). The name is the server's core for the game, or the player's own for the platform: "RetroArch core" in a game's More options is Android's "RetroArch app and core" without the app choice, kept under Android's key `core_<platformId>`. RetroArch for iOS cannot be told which core to run, so the name only picks the folders, and an empty name goes back to the server's. "Advanced" on the Saves page picks each folder by hand.

- The engine is Android's: only the known suffixes of an approved file name are read, an unmapped file of that name stops the capture, every file is read twice and a capture is kept only when both reads agree, one record per slot, every version kept, nothing pruned.
- Coming back to the app is not proof that the emulator closed. The capture on return seals the session only when it is stable. If it fails, the Saves page shows "Waiting for RetroArch to close" and the next Play is refused until "RetroArch is closed" is confirmed.
- The hand-off is written to disk. When the system ends the app while the emulator runs, the next start of the app captures and seals the session, as a return does.
- The upload queue, the versions read from the server, the base revisions and the download cursor are kept per server, in `game-saves/<scope>/`, where the scope is the hash of the server's address that Android uses. Another server gets its own. A version is queued only once it is on disk, and the queue has Android's limits (10,000 records, 1 GiB).
- A restore is guided: choose, review, Restore now. Every mapped file is backed up first, the files must still be what was reviewed, the target is hashed through the same open file that is then replaced, and a restore can be undone, several in order. A file the restore created is removed on undo only when it is provably the same file.
- A write stops when the app is no longer active, where Android checks its window's focus.
- A queued version whose files equal the last ones queued for its slot is not queued again. Android compares the record with its metadata. The app captures before every hand-off, so this keeps a slot from gaining a version each time.

**What iOS cannot check.** An app cannot read another app's program or its cores, so the emulator build is never known.

- Every record carries Android's `unverified-import` placeholder: the platform, `unverified-import` for the disc and `unknown` for the build. Android sends the same for any slot whose producer it cannot vouch for, so the app uploads no shape Android does not.
- The restore's identity check compares the game package, the platform and the disc. The build comparison is skipped. Every other rule stands.
- In-game saves, memory cards and clock data restore from any device, as on Android.
- A save state restores only onto the device that made it, with a note that its core could not be checked. A state from another device is refused, and so is the copy of one that "Keep this version on the server" queued under this device's ID: the record must name no emulator build, and no other device may have published the same state first. A state made here is refused on Android and the Mac, because its build is unknown.
- Every category Android backs up is reachable in RetroArch's folder: states, their pictures, in-game saves, clock data and approved memory card files. "Check installed core" has no twin.
- The app cannot tell whether the emulator was opened by hand, so it captures before every hand-off where Android can reuse the last sealed capture.

**The play timer** is the Activity timer (see [Activity](#activity)): silent from the hand-off until the app is in front again, with Pause and Stop on the strip above the bar. It also shows as a Live Activity.

Unit tests are in `ios/CloudShelfTests/Games`: ports of Android's save safety, restore transaction, partial undo, independent review, creation ownership, version, package and launch tests, and tests of the coordinator over real folders. `ios/tools/save-sync-integration.sh <simulator-udid>` starts a throwaway local server with save sync on and runs a round trip in the simulator: upload from a folder in the app's Documents, a change, a restore on a second device, a restore and its undo. The demo server has save sync off. UI tests are in `ios/CloudShelfUITests/Games`; `TEST_RUNNER_GAMES_SHOTS=/folder` makes them write pictures.

Not checked: anything with a real emulator, the document picker on a device (the UI tests answer it with a launch argument), a bookmark to another app's folder, iCloud Drive folders.

## Catalog, downloads and sync

The data layer is the Mac's, described in [macos-app.md](macos-app.md#offline): the saved catalog that loads before the network, the download store with Android's states, resume, retries and guards, the narrated-book package, and the progress journal. What differs on iOS:

- **Background downloads.** Files transfer through a background `URLSession` (`ios/CloudShelf/Data/BackgroundTransport.swift`, identifier `com.sblock.cloudshelf.downloads`). A transfer goes on while the app is suspended or after the system ends it. Each task carries its item, file and offset in its description, so the app finds it again at the next launch, appends its bytes to the partial file, verifies and publishes. A task ended by a force-quit leaves resume data that the next try continues from. Downloads use any network, as on Android. Hashing and publishing need the app to run: after a relaunch the item shows "Verifying download…" until that is done.
- **One file per task.** An item with several files (a game with a CUE and BINs, an album, a narrated book) asks for its next file only after the one before it was checked. When the system wakes the app because a file arrived, the app keeps the system waiting, for at most 20 seconds, until it has checked that file and asked for the next one. Checking and publishing also hold a background task, so they finish if the app leaves the screen meanwhile. A file that takes longer than that to hash is finished the next time the app runs. A retry that is waiting out its backoff starts only while the app runs.
- **Media streams.** `StreamLoader.asset(url:client:headers:)` (`macos/CloudShelf/Core/StreamLoader.swift`) gives a player an asset whose requests the app makes itself: the access token is decided for each request and goes to the server's own address only, and no redirect is followed. For HLS this covers the playlists. AVFoundation must fetch the segments itself, with the asset's header fields, so a segment is let through only when its address is the server's, and a redirect of a segment cannot be refused. A failed request ends the item with an error whose HTTP status `StreamLoader.httpStatus(of:)` returns. Such an asset cannot be sent to an AirPlay video receiver. Checked on a Mac against the demo server: a music file, a video file and an HLS stream play through it. The players still pass header fields to `AVURLAsset` and do not use the loader yet.
- **Narration package refresh.** `app.offline.refreshNarrationPackage(_:)` runs a downloaded book's job again, as Android does when the server's pictures differ from the package's. Only the pictures that changed are fetched, the book reads as downloaded throughout, and a failure leaves the old package. The reader does not call it yet.
- **No folder choice for games.** Game files stay in the app's `Offline/<itemId>/` folder. A copy of each downloaded game is also kept in the app's Documents folder, where the Files app and other apps can see it.
- **Backups.** `Offline/` and `sync-outbox/` are excluded from device backups.
- **Sync passes** run in the foreground: after a save, when a reader opens, on refresh and every 15 minutes while the app is open. When the app leaves the screen it writes what waits and runs one more pass in a short background task.
- **Coming back to the app** refreshes without a spinner, and a failure leaves the last error alone, as Android's `onResume`. Progress and activity sync run whether or not the catalog could be fetched.
- **Reader waits.** `app.progress.pull()` waits 4 seconds for a pass, or 20 while the device has never downloaded the server's history. That rule is the text reader's on open. The page reader, and a text reader back on screen, pass `ProgressSync.readerWait` (4 seconds), as on Android.

For screens and readers, the calls are:

| Need | Call |
| --- | --- |
| An item's download state, progress, error, status line, speed | `app.offline.downloadState(_:)`, `progress(_:)`, `error(_:)`, `statusText(_:)`, `estimateText(_:)` |
| An album's or series' state and progress | `app.offline.downloadState(of:)`, `progress(of:)` |
| "Stored" fact, one file local | `app.offline.stored(_:)`, `isLocal(_:of:)` |
| Download, retry, cancel, remove | `app.offline.enqueue(_:)`, `cancel(_:)`, `remove(_:)` |
| Local file to read or play | `app.offline.localPrimary(_:)`, `open(_:progress:)` (downloads and keeps the primary file) |
| Offline narration and illustrations | `app.offline.narrationPackage(for:)`, `refreshNarrationPackage(_:)` |
| A stream for a player | `StreamLoader.asset(url:client:headers:)`, `StreamLoader.httpStatus(of:)` |
| Place to open at, newer place, save | `await app.progress.pull()`, `locator(itemID:kind:content:)`, `newer(...)`, `save(...)` or `saveInBackground(...)` |
| Sync switch and status | `app.progress.available`, `enabled`, `setEnabled(_:)`, `message`, `changes`, `status(...)` |
| Notebook stream key | `ProgressSync.notebookIdentity(id:pageWidthMm:pageHeightMm:)` |
| Sizes and labels | `DownloadRules.formatBytes`, `DownloadRules.statusText`, `DownloadEstimate` |

The launch argument `-downloadItem ITEM_ID` queues one download after the catalog loads.

Checked in an iPhone simulator against a throwaway local server behind a rate limit: a 60 MiB game download kept going after the app was terminated, was requested from the server once, and was verified and published at the next launch. Not checked: a real device, a force-quit by the user, cellular.

## Widgets, links and notifications

**Widgets.** The four Android widgets, in one WidgetKit extension. The views and timelines are in `macos/Shared`, the drawing in `macos/Shared/WidgetCoverRenderer.swift`, and the app's side in `macos/CloudShelf/App/WidgetPublisher.swift`. The Mac app has the same four.

| Widget | Family | What it shows |
| --- | --- | --- |
| Recently opened 3×1 | Medium | Up to five flat covers in a row, then OPEN. |
| Recently opened 3×3 | Large | "Recently opened", five tilted covers and the Open Library tile, three across. |
| Recently opened tall | Extra large (iPad and Mac) | Eleven tilted covers and the Open Library tile. Four across, because this family is wider than tall. An iPhone has no such family and does not list this widget. |
| Now playing | Medium | The cover, title and artist of the current track, with Previous, Play or Pause, and Next. |

- **Content.** The first five or eleven entries of the opened history, as stored: a single track or episode, not its album or series, and only opens made on this device. The history is Android's (`Core/RecentlyOpened.swift`, `RecentStore`): 50 entries, each with the title and cover address of its item, saved as Android's JSON under `recently_opened_widget.items`.
- **Pictures.** A widget never uses the network. After every recorded open, and when the app leaves the screen, the app writes `widget-recent.json` and the pictures into the App Group container: `covers/compact/` for the flat covers and `covers/grid/` for the tilted ones. It publishes at once from the pictures it has, then loads each cover (six seconds at most) and publishes again. An item with no cover gets a title card in a colour made from its title. Tilt, edge, light and shadow follow Android's renderer number for number, drawn at twice its pixels.
- **Look.** Android's gradient, text sizes and padding. The system gives the widget its shape, and in the tinted and clear Home Screen styles it recolours the background.
- **Now playing.** The buttons are App Intents that play audio, so the system starts the app in the background to run them. The app writes `widget-music.json` and the cover on every track and play-state change. With nothing loaded, Play waits for the catalog, brings the saved queue back whatever its age and starts it, as playback resumption does on Android. The file is removed when the process ends, and at launch when the player holds nothing, so the widget does not keep a track that no longer plays.
- **App Group.** The iOS app and its extension share `$(CLOUDSHELF_IOS_APP_GROUP)`, `group.com.sblock.cloudshelf` by default (`macos/Signing.xcconfig`). An iOS group must start with `group.` and takes no team prefix. The Mac keeps its own `$(CLOUDSHELF_APP_GROUP)`. In the simulator the container resolves with the default ad-hoc signature. On a device both targets need a team signature and the group in their provisioning profiles (see [Build for a device](#build-for-a-device)). Without that the app writes nowhere and the widgets show their empty text.

**Links.** Android has no URL links and no app shortcuts: its widgets send an intent with the item's ID. iOS needs links for the same two things, so the app takes exactly these (`CloudShelfLink` in `macos/Shared/WidgetSnapshot.swift`). There are no Home Screen quick actions.

| Link | Effect |
| --- | --- |
| `cloudshelf://open/<item id>` | Opens the item as a tap on its widget cover does on Android. The ID is percent-encoded. A book, comic or notebook opens its reader. A track plays its album from that track and shows Now Playing. An episode opens the player on that episode. A downloaded game starts. Anything else shows "Open More details for available actions". The link waits for the catalog to hold the item. |
| `cloudshelf://library` | Closes a reader and shows the shelf. |
| `cloudshelf://app` | Only brings the app forward: the widgets' OPEN and Open Library. |

Try one with `xcrun simctl openurl <device-udid> cloudshelf://open/<item id>`.

**Notifications.** Android shows a notification while a game or a complete book downloads. Here these transfer in the background without one, so the app posts a local notification when one of them finishes or fails while the app is not on screen: "Game downloaded", "Game download failed", "Complete book downloaded" or "Book download failed", with the item's title. Comic and music downloads post nothing, as on Android. Permission is asked the first time such a download is started, never at launch. Playback shows through the system's Now Playing.

**Live Activity.** The activity timer shows on the Lock Screen and in the Dynamic Island while it exists, where Android shows its ongoing notification: the item's title, "Tracking" with the running time or "Paused" with the time so far, and the buttons Pause or Resume, and Stop. The widget extension draws it (`macos/CloudShelfWidget/ActivityTimerLiveWidget.swift`, views in `macos/Shared/ActivityTimerLiveViews.swift`) and the app starts, updates and ends it by watching the timer (`ios/CloudShelf/Widgets/ActivityTimerLive.swift`). The system counts the seconds, so the app sends an update only on Pause, Resume and Stop. The buttons run in the app's process, so the timer's saved state stays in the app's own defaults. iOS starts a Live Activity only while the app is on screen. A game's timer begins as the game is handed to another app, so its request can be refused. The timer then runs without one. Not checked with an emulator.

**Launch screen.** iOS draws the launch screen before the app runs and cannot read a setting. It can pick a launch screen by the scheme of the link that starts the app, so the app has one scheme per theme (`cloudshelf-paper` and so on, `LaunchTheme` in `macos/Shared/WidgetSnapshot.swift`), each tied to a launch screen in that theme's page colour. The app writes the saved theme to the App Group defaults, and the widgets and the Live Activity link with that scheme. A start from the Home Screen icon carries no link and shows Daylight's or Midnight's page colour with the system's light or dark.

**Coming back.** When the system ends the app while a book, comic, notebook or video is open, the next launch opens it again, as Android recreates the screen that was on top. A book that was in the rapid reader returns to it, paused. Closing the reader starts the next launch on the shelf, and so does closing the app from the app switcher while it still runs. An app that iOS had already suspended gets no word of being closed there, so its reader comes back too. The open item is kept in the app's defaults (`Widgets/SceneRestoration.swift`); the scene's saved state was tried first and the simulator did not keep it.

**Retries.** A download that failed and was waiting to try again goes on after a relaunch, with its count of attempts kept.

The licence texts for the system marks and the JMdict glosses are in the app bundle under `licenses/`, as in Android's package. No screen shows them, as on Android.

UI tests are in `ios/CloudShelfUITests/Widgets`. Two of them need help from outside the simulator and are skipped in a plain run: `tools/ios-link-tests.sh <device-udid>` runs the class, sends each link with `simctl openurl` and ends the app's process for the restoration test. Ending the app from a test would not do: it is not what the system does.

Checked in the simulators: every link sent with `simctl openurl`, the reader coming back after the process was ended, the App Group container, and every widget layout drawn off screen at both devices' sizes (`TEST_RUNNER_WIDGET_SHOTS=/folder` makes `WidgetPublishingTests` write the pictures). The focus rules are tested over a real panel drawn in a window (`InputFocusHostTests`): a UI test cannot send hardware keys to the simulator. Not checked: the Live Activity on a Lock Screen, the themed launch screens by eye, a real controller, a widget placed on a Home Screen, the Now playing buttons (they need the widget on screen), starting playback from a widget while the app is not running, a notification on a device.

## What works

Checked in the iPhone 18 Pro and iPad Pro 11-inch simulators against the test server:

- First run shows server setup. It takes an address with or without a scheme, checks it against `/api/v1/libraries` with the token, and shows the same messages as Android.
- The shell matches Android's: the shelf, then Collections, Search, Activity and More from the five-place bar. See [The shell](#the-shell).
- The shelf and the details page follow Android. See [The shelf and the details page](#the-shelf-and-the-details-page).
- The EPUB, CBZ and PDF readers, the notebook editor and the video player open over the whole screen. Music is described in [Music](#music).

The cross-area tests drive all of this by touch in one session, on both simulators, with the server stopped part of the way (see [Cross-area tests](#cross-area-tests)).

Every test run is silent: the UI tests pass `-muteAudio`, and music is silenced at its sound tap's output, after the tap's meter has read the signal.

### Not verified on a device

The app has been installed and used on one iPhone, connected to a real library, without a planned check of the list below. No iPad has run it. The simulators cannot show these:

- Sound from the speaker or headphones, and how music, narration and video sound when one takes over from another.
- Background audio, the Lock Screen and Control Center controls, a headset's buttons, interruptions by a call, a route change, AirPlay. A stream on the app's private scheme cannot go to an AirPlay video receiver.
- Picture in Picture.
- Background downloads on cellular, after a force-quit by the user, and with the device locked.
- Widgets on a Home Screen, the Now playing widget's buttons, the timer's Live Activity, the themed launch screens, notifications.
- Apple Pencil: pressure, palm rejection, the double-tap.
- A game controller and a hardware keyboard.
- An emulator: the hand-off of a game, RetroArch's folder in the document picker, a security-scoped bookmark to another app's folder.
- Signing, the App Group with a team, the Keychain across a restore.
- Speed and memory with a real library, and heat and battery.

## What is not done

Search the code for `TODO(ios)` to find the marked places.

- **Activity.** The screens and the timer are done (see [Activity](#activity)). The timer's Live Activity is written and not yet seen on a device.
- **Rotation.** "Always rotate" is not offered: iOS does not let an app turn against the system's rotation lock. "Lock current" holds on an iPad too: an iPad ignores the orientation mask an iPhone obeys, so every view controller also reports that it prefers the orientation locked (`DisplayRotation.swift`). After a change back to Follow System the screen turns at the device's next turn. Checked in an iPad simulator. Not checked: an iPad window that shares the screen, where the system may not honour the preference.
- **Launch screen.** A start from a widget shows the saved theme's page colour. A start from the Home Screen icon cannot: it shows Daylight's or Midnight's with the system's light or dark.
- **Readers.** The text reader and the page reader are done (see [The text reader](#the-text-reader) and [The page reader](#the-page-reader)).
- **Notebooks.** The editor is done (see [The notebook editor](#the-notebook-editor)). Not tried with a real Apple Pencil.
- **Games.** The hand-off, save sync and the Saves screens are done (see [Games](#games)). Nothing was tried with a real emulator: the simulator has none. PS2 and GameCube games are not offered.
- **Game controllers.** Commands reach the shelf, Collections, a collection's screen, the bar, open panels and the shared buttons and rows. Controls a screen draws by hand without the shared parts (sliders, the transport of Now Playing, text fields) take no focus yet. Not tried with a real controller.
- **Downloads.** There is no Show in Files. A force-quit by the user was not tried.
- **Audio.** Interruptions, route changes and the Lock Screen controls are written but not tried on a device. The simulator cannot make a call or unplug headphones.
- **Video.** The player is done (see [The video player](#the-video-player)). Picture in Picture, the lock screen controls and AirPlay are untested. An ASS sidecar file cannot be shown. There are no video downloads, as on Android.
- **Widgets.** Done (see [Widgets, links and notifications](#widgets-links-and-notifications)). Not seen on a Home Screen, and not tried on a device.
- **Devices.** Not tried on a device. See [Build for a device](#build-for-a-device) for what one needs.
- **Device names.** A device is named from the prefix of its ID. The Apple apps know `mac-`, `iphone-` and `ipad-`. Android knows `mac-` only, so there an iPhone or iPad reads "another device".
- **iPad.** One window. No reader in its own window, no pointer or keyboard polish.
- **Store.** No launch screen art, privacy manifest, or release configuration.
