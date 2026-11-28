# Collection experience

CloudShelf is a private digital collection of physical media, not a file browser. Artwork is the primary navigation surface; metadata and actions support it without competing with it.

## Visual principles

1. **Cover first.** Never distort cover or box art. Flat cards use `ContentScale.Fit`. Physical package faces use a centered, uniform-scale crop when source and face ratios differ, rather than stretching the image.
2. **Objects, not thumbnails.** Explicit cover, spine, page-block, case-edge, and top planes make artwork feel like a solid object resting on a shallow wooden shelf.
3. **Quiet chrome.** The collection stays dark and neutral so print and box art provide most of the color. Gold marks selection and primary actions; blue communicates connectivity.
4. **A satisfying focus model.** Focus raises and outlines a complete card. Returning from details must preserve position. Touch, D-pad, keyboard, and controller activation use the same semantic target.
5. **Media identity behind a shared shell.** Shelves, cover cards, hero framing, search, badges, and details are shared. Readers, launchers, metadata tables, and format behavior remain feature-owned.
6. **Useful spines.** Dedicated spine artwork is preferred. If it is absent, the app uses a generated label with the edition title. The shared package record sets geometry, material, and panel bounds. Missing fronts also show the title. Custom/digital and unverified editions use an explicit collection treatment, not an assumed retail package. The selected phone preview uses 1.0dp/mm and is subject to [user review and remaining release checks](spine-consistency.md). Every edition stays in the shelf. Dragging through spines reveals one cover at a time, with the existing flip and lift animation. Every shelf follows [one tap rule](navigation.md#spines-and-covers-one-tap-rule): the first tap reveals the cover and shows the action row, and a tap on the revealed cover starts it.

## Spine artwork

For games, place dedicated spine images beside existing media folders as `media/boxSpine/<ROM stem>.png`, `.jpg`, `.jpeg`, or `.webp`. The scanner also accepts `media/spines/` and `media/spine/`.

For books and comics, place a sibling file beside the primary item using `<filename>.spine.png`, `.jpg`, or `.webp`. The API exposes these files with the `spine` artwork role. Android stores artwork roles without a schema change and uses `spine` automatically when available.

For music, place `spine`, `album spine`, `back`, `back cover`, `rear`, `booklet`, `liner notes`, `disc`, `cd`, or `medium` images in the album folder. Use JPEG, PNG, or WebP. The scanner maps each recognized name to its matching artwork role.

## Shared components

- `CollectionHero` introduces one real object from the collection with artwork-derived atmosphere.
- `ImmersiveShelfScreen` is the default route. It combines every collection into one large spine shelf. Under the shelf sit the selected item's title, one line about it, one filled button with the item's verb (Read, Play or Open) and a text button for Details (see [The shelf's action row](#the-shelfs-action-row)). The bar at the foot of every screen (see [navigation](navigation.md)) replaces the old Home control and bottom tabs. Its top controls respect the system status-bar inset. The collection heading is a dropdown that filters the shelf to All collections or one populated collection; the filter and selected edition persist across activity and process restarts. Its drag cursor, cover flip, lift, and spring constants come from the original `CollectionShelf` spine mode. The shelf requests gamepad or keyboard focus when the screen opens. D-pad left/right and L1/R1 advance that same selection cursor instead of moving focus among individual spines. Controller A runs the selected item's primary action. A remote game's primary action is Download; after its verified files become local, the action changes to Open. The selected cover stays centered and receives a 1.10 emphasis scale from its bottom center. The selected layout slot reserves that full emphasized width, so the cover moves neighboring spines aside instead of overlapping them. Each nearby cursor step uses one 90 ms cancelable row glide instead of a full queued row animation. The row then follows live layout geometry for 500 ms so adjacent packages with different dimensions cannot move the selected cover while their widths settle. Fast input cancels obsolete work, and restored off-screen selections position directly.
- `CollectionShelf` presents a named shelf in Covers or Spines mode. A screen's shelves share one selection (`ShelfSelectionState`), and `ShelfSelectionHost` shows the action row for it at the foot of the screen. Covers use native touch scrolling; a selected cover glides to the middle. A horizontal drag in Spines mode moves the reveal selection through all editions. Interior selections follow the row center while their covers unfold; the first and last editions stop naturally at the shelf edges. Accessibility scroll actions also reach off-screen editions. On-device editions have an offline-green dot in the shelf fascia.
- `MediaCard` presents correctly fitted artwork, physical edge treatment, offline state, transfer progress, and media identity.
- `MediaDetailLayout` is the one details screen every kind uses. See [The details screen](#the-details-screen).
- `ProjectedPackageArtwork` draws an item's package: one face straight on for the shelf, or the whole object as a lit solid on the details screen. See [The package model](#the-package-model).
- The launcher offers fixed 3×1 and 3×3 Recently opened widgets backed by the same five-item private history. The compact widget is a cover strip. The large widget uses a borderless 3-by-2 composition with five complete covers and one Open Library target. Large covers preserve their source proportions and use alternating perspective tilt, a narrow package edge, subtle lighting, and soft shadow. Each item launches or resumes its content directly. Only Open Library enters the shelf.

## The shelf's action row

`SelectedShelfActions` in `ShelfSelection.kt`. The main shelf shows it under the shelf. Every other screen with spines or covers shows the same row at the foot of the screen once something is selected (`ShelfSelectionHost`). From the top:

1. The title, up to two lines.
2. One quiet line: the item's subtitle (author, series, platform), or its kind when it has none. While a game downloads, this line shows the speed and the time left.
3. One filled button and one text button. The filled button is the item's verb from `openVerb`, with the icon from `openVerbIcon`. For a game that is not on the device it is Download; while the download runs it is disabled, shows the percentage, and a thin bar fills along its foot. The text button is Details. An item that cannot be opened here (a movie, a book in a format with no reader) gets Details as its one filled button.

The block has one height whatever the title length, so the shelf never shifts as the selection changes. A window lower than 480dp (a phone on its side) puts the text on the left and the buttons on the right, in one row; so does the foot row on a window 600dp or wider. A tap on the selected cover, a double tap on any cover, and controller A all run the filled button's action.

## The details screen

Every kind of item has the same page. `MediaDetailLayout` (`ui/detail/MediaDetailLayout.kt`) owns the layout. A kind's screen (`BookDetailScreen`, `ComicDetailScreen`, `GameDetailScreen`, `MusicDetailScreen`, `AnimeDetailScreen`, `MovieDetailScreen`, `NotebookDetailScreen`) passes it data and never lays anything out itself.

From the top:

1. **The object.** The item's package, turning on a stage that takes about half the screen height. Back is the round button at the top left.
2. **Title**, then **one line** of who, when and what (`byline`): "Mary Shelley · 2015", "Eminem · 2000 · 18 tracks", "Nintendo DS".
3. **Actions**, in one row:
   - One filled button (`primary`): the item's verb. For a game that is not on the device it is Download. A book with narration says "Read or listen". An album that is playing says Pause.
   - Up to three quiet round icon buttons (`secondary`), each with a spoken label: Download, Cancel download, Add to playlist.
   - One More button (`more`) for everything rare: Remove download, RetroArch app and core, Download folder, Play next, Add to queue, Artist, Music library, Activity.
   - When nothing can be started, a short sentence stands where the filled button would be (`unavailable`).
4. **Download status** (`status`): one line and a thin bar, only while something is downloading or has failed.
5. **Summary**: up to four lines. "Read more" shows the rest.
6. **Details**: a plain list of label and value (`facts`). A fact with no value is left out. Size, "Stored: On this device" and time spent are facts too.
7. **The kind's own sections** (`sections`): Tracks for an album, Episodes for a series, Saves for a RetroArch game. Build them from `DetailSection`, `DetailListRow` and `DetailSubheading` so every list looks the same.
8. **More from this collection**: related items on a small shelf.
9. **Files**: folded until tapped.

A window at least 840dp wide, or one wider than it is tall, shows the object on the left and the same column on the right (an unfolded foldable on its side, any phone on its side). The page reads the same way in both.

Rules for a new kind or a new action:

- One filled button. Never two.
- An action used often gets a quiet icon button. Anything else goes in More. A list row's own extras go in that row's menu (a track's Play next, Add to queue, Add to playlist and Download are behind the track's More button; its heart is the one visible extra).
- No pills, cards or captions for facts. Add a row to `facts`.
- Take every colour from `MaterialTheme.colorScheme`.

## The package model

The shelf and the details screen draw the same object. `physicalPackageSpec(item)` gives its size in millimetres and its kind. `ProjectedPackageArtwork` draws it.

- **On the shelf** it draws one face straight on (`flatFace`): the spine, or the front once revealed.
- **On the details screen** `RotatableCaseArtwork` hands it a turn and a tilt, and `PackageSolidRenderer` (`ui/detail/PackageSolid.kt`) draws the whole object in perspective. Its covers and spine are the same face drawings the shelf uses, so the two always match.

What the solid is made of:

- **A keep case** (`GAME_KEEP_CASE`, `PS2_KEEP_CASE`, `NDS_KEEP_CASE`, `MOVIE_KEEP_CASE`) is moulded plastic. Seen from the front its corners are rounded, more at the opening than at the hinge. Every edge is rounded too: the outline is swept back through the depth in five bands, two for the round onto each face and one flat wall (`CaseOutline`). The insert wraps the spine, so the spine drawing runs over the rounds as five strips, each lit on its own; the platform's spine conventions (the PS2 black band, the DS white band, the logos) come from the same spine drawing the shelf shows. The top, bottom and opening walls carry their own drawings; the rounds and corners are the case's plastic colour. A clear sleeve stands 0.35mm proud of the front and back and carries the gloss and a thin rim of light, so the light slides over the art.
- **A jewel case** (`CD_JEWEL_CASE`, `PS1_JEWEL_CASE`) is clear plastic with thin, hard edges. Inside it, drawn first, are the booklet under the lid (the front drawing), the back insert behind the tray (the back drawing), and the insert's spine strip at both ends. Over them goes the clear shell: faintly tinted, a line of light along each edge, and the lid's own details (the hinge bar, the rib where the booklet starts, the tabs that hold it, and the seam where the lid meets the base). The lid sits 1.6mm in front of the booklet, so the rib and tabs move against the art as it turns. Two hinge knuckles stand at the top and bottom of the hinge edge.
- **A carton or sleeve** is a closed box with six faces. The spiral notebook is a box too, with its own drawing for every face.
- **A book** (bound book, comic, bound notebook) is four pieces: a front board, a back board, a block of pages between them, and a spine. A hardback (`BOUND_BOOK`, a casebound notebook) has thick boards that stand about 3mm proud of the pages and a rounded spine. A paperback (`COMIC_BOOK`, other bound notebooks) has a thin cover flush with the pages and a nearly flat spine. See `bookShape`.
- The round of a spine is eight narrow strips along an arc. It sits outside the declared width, so the covers keep their exact size.

How it is lit:

- One light, above and to the right of the viewer. A face is brightest when it looks at the light and dims as it turns away. Each strip of a rounded spine takes its own light.
- Covers and case spines get a soft band of light that crosses the face as it turns. Plastic cases shine most, books less, cloth notebooks hardly at all.
- Page edges are drawn as fine uneven lines, darker next to the boards and near the binding.
- On the floor under the object there is a faint pool of light, a tight dark patch where the object touches it and a wide soft shadow leaning away from the light. They turn with the object.

How it moves (`RotatableCaseArtwork`):

- A sideways drag turns it, with the surface following the finger. Letting go keeps it turning; friction slows it to a stop.
- Up and down tilts it up to 16 degrees. Past that it resists, and it eases back when let go.
- When the screen opens it turns into view and sways once. The first touch stops that.
- Inside the scrolling page, a drag that starts up or down scrolls the page instead.
- With system animations off (Developer options, or "Remove animations") none of the automatic motion runs. The object only follows the finger.
- A screen reader hears "interactive physical package" and gets Rotate left, Rotate right, Tilt up, Tilt down and Reset package view.

Why it stays fast: each flat face is recorded once as an `android.graphics.Picture` and replayed through a perspective matrix. The rounds and corners of a case are single lit paths of one colour. A frame does no text layout and allocates nothing. The pictures are recorded again only when the artwork or the size changes. It uses Canvas only: no 3D engine. On the emulator, recording one frame of a case takes about 0.05 to 0.9ms (`PackageCaseReviewTest`, the higher figures with the rest of the suite running), against 8.3ms for a frame at 120 Hz; it has not been measured on a phone.

Limits: there is no record sleeve or disc kind, so music is a jewel case or a collection sleeve. Whether a book is a hardback or a paperback comes from its kind, not from the edition. Japanese books bound on the right still show their spine on the left. A jewel case shows the same spine drawing at both ends, has no disc inside, and takes its tray colour from its kind (dark for PlayStation, light grey for a CD). A keep case's plastic colour comes from its kind too, not from the edition.

## Media boundaries

- `feature/comics` owns issue/volume presentation, manga direction, page semantics, and comic-reader entry.
- `feature/books` owns author/edition metadata and the text reader: EPUB typography, chapters, and bookmarks.
- `feature/reader` owns what both readers share: how an item is opened, PDF document data, page notes, and the reading controls.
- `feature/games` owns platforms, grouped files, downloads, launcher dispatch, and RetroArch-only core selection. PS2 packages use the proportions and dark blue plastic of a standard DVD case.
- `feature/notebooks` owns page ink, paper ruling, synchronization, and editing. Notebook objects use configured dimensions, cover color or art, surface style, page-count thickness, and spiral or bound construction in the same shelf and detail renderer as other media.
- Common code must not switch on file extensions to perform feature behavior. Format interpretation belongs to the corresponding feature or server metadata extractor.

## Native comic reader boundary

Comics and PDFs open in the native page reader. CBZ supports verified local editions and authenticated remote-page streaming. PDF is download-first: the complete app-private file must pass catalog size and SHA-256 verification before Android `PdfRenderer` rasterizes it, and opening a PDF starts that download. The PDF reader has the same page, scroll, spread, manga, direction, zoom, progress, and restoration controls as CBZ. A PDF with a text layer also gets its outline, search, paragraph selection and a reflowed text view from the server (see [reading](reading.md)). It does not claim links, forms, OCR, signatures, DRM, or password support.

Comic details show one coherent state from Room: download or retry, queued transfer, progress, verification, the stored copy, its removal, and Read. Existing verified `filesDir/books/<id>.cbz` editions are imported in place without a multi-gigabyte copy. Changed revisions cannot be published by stale workers, and obsolete complete revisions are cleaned while resumable partials are retained.

CBZ and PDF details, in a comics or a books library, expose only the native reader and its single Room-backed offline state through one shared set of actions (`pageDocumentActions`). The removed Android WebView activity and copied server assets are not part of the application package. The server-hosted web comic client remains available as a separate server feature. PDF is never routed to WebView.

## Review checklist

Every visual review includes the Home Covers and Spines modes, each library grid, comic, game, and notebook details, reader and editor chrome, offline state, active transfer, missing artwork, portrait/landscape, folded/unfolded layouts, and real controller focus. Covers must remain sharp and must never receive nonuniform scaling. Review package-face center crops for important edge content.
