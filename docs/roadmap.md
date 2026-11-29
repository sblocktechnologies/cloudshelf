# CloudShelf implementation roadmap

## One reader milestone

- [x] Open EPUB, PDF and CBZ through one launcher, with shared reading controls, on Android and the Mac.
- [x] Read PDF books on Android: pages with outline, search, paragraph selection, page tint, slider and pen notes.
- [x] Serve a PDF's summary, text layer and reflowable text edition from poppler output, cached per file revision.
- [x] Read a PDF's text edition in the text reader with its typography, themes and rapid reader, keeping one synced place per PDF page.
- [x] Replace the Mac's bare PDF view with a PDFKit reader and the same Pages and Text views.
- [ ] Try the readers on a foldable phone, folded and unfolded, and look at the Mac reader on screen. The 12 November 2026 pass was an Android emulator and Mac unit tests only.
- [ ] Install a poppler-backed server release on the production server (poppler is already installed there).
- [ ] OCR for scanned PDF books, search in the text reader, and PDF reading in the web client.

See [reading](reading.md).

## Activity tracking milestone

- [x] Add revision-checked server activity sessions with retained item snapshots and deletion tombstones.
- [x] Add Room schema 10, offline mutations, synchronization, and local period aggregation.
- [x] Add Activity overview, day/week/month/year graphs, activity mix, top items, and full session history.
- [x] Add per-item totals, trends, streaks, heat maps, and detail-screen summaries.
- [x] Add manual create, edit, delete, date, duration, time, notes, and live timer actions.
- [x] Track bounded active EPUB, comic, and notebook use plus exact Media3 music and video playback.
- [x] Add a private external-game timer with permission-gated notification controls and restart restoration without Android Usage Access.
- [ ] Complete folded, unfolded, light, dark, accessibility, process-restart, offline, and cross-device physical review before release.

## Anime and video milestone

- [x] Add first-class anime libraries with stable series, season, episode, movie/special, file, and stream metadata.
- [x] Keep authenticated direct Range delivery and add bounded, SHA-256 keyed, atomic FFmpeg HLS compatibility output.
- [x] Add revision-safe server watch progress, completion, bounded history, and optional series favorites.
- [x] Add an installable `/video/` series-first player with search, resume, controls, subtitles, history, and next-episode behavior.
- [x] Add Android Room schema 8, series box-set presentation, a service-owned Media3 player, direct-to-HLS fallback, local watch cache, MediaSession, track controls, and Picture-in-Picture.
- [x] Keep playback streaming-first and retain offline catalog and watch-state browsing without adding full video downloads.
- [ ] Validate representative HEVC Main 10, multiple audio tracks, ASS/PGS subtitles, direct Range seeking, HLS seeking, rotation, TV focus, and Picture-in-Picture on physical devices. Device access and playback were prohibited during implementation.
- [x] Perform the manifest-first Plex Anime cutover. On 2026-10-18 all 26 Plex Anime files matched the CloudShelf anime library by path and size, and Plex Media Server was uninstalled from the Mac along with its data and rollback backup.

## First-class music milestone

- [x] Accept music libraries and scan MP3, FLAC, M4A/AAC, Ogg/Opus, WAV, and AIFF without cataloging AppleDouble `._` files.
- [x] Extract embedded music tags with a pure Go cross-platform library and publish a dedicated `media.music` model with deterministic artist and album IDs.
- [x] Publish album-folder, artist-folder, and embedded tag artwork through canonical authenticated asset routes without modifying source files.
- [x] Add the embedded installable `/music/` player with artist, album, track, search, queue, seek, shuffle, repeat, persistence, keyboard, and Media Session behavior.
- [x] Add Android `MediaKind.MUSIC`, Room schema 6 music details, catalog mapping, collection presentation, and a dedicated detail screen.
- [x] Add a Media3 background player and media session with authenticated streaming, album queues, seek, previous/next, shuffle/repeat, and system controls.
- [x] Validate real MP3 streaming, seeking, album queues, background playback, and system media controls on the target Android device against the Windows music library.
- [ ] Complete physical Bluetooth headset control and non-MP3 format validation.

### Music phase two

- [x] Present one physical CD jewel case per library-scoped album on Android Home and music shelves.
- [x] Open album details with ordered disc and track rows plus per-track playback.
- [x] Add app-private WorkManager track and album downloads with Range resume, cancellation, exact size and SHA-256 verification, revision-safe publication, removal, and local playback.
- [x] Add authenticated server favorites, stable named playlists with ordered tracks, and bounded recent history using dedicated SQLite tables.
- [x] Cache music state in Room schema 7 and expose favorite, playlist, and recent-history operations.
- [x] Reconnect a persistent MediaController mini-player to the service-owned player and expose a now-playing queue.
- [x] Update the plain JavaScript music application for album-first browsing and server-backed music state.
- [x] Validate an authenticated track download, SHA-256 publication, offline-shelf visibility, removal, favorites, and playlist synchronization on the target Android device with media volume at zero and no playback.
- [x] Retire the Plex Music section while preserving the separate Plex Anime section, then remove the old Mac music copy after a final 97-file SHA-256 comparison.
- [ ] Perform physical playback, notification, headset, additional-format, and process-recreation validation when audible testing is allowed.

CloudShelf music source files on Windows stay read-only. Transcoding is not part of this milestone. Migration manifests are stored in `D:\CloudShelf\data`.

### Music validation log

- 2026-09-04: Copied 97 meaningful library files to `D:\\CloudShelf\\media\\music` and verified every file against the Mac source with SHA-256. The source remained unchanged during the initial migration.
- 2026-09-04: The Windows server indexed 69 tracks from 10 artists and 13 albums. All tracks published duration metadata and cover artwork. Live Range requests and artwork delivery passed.
- 2026-09-04: Signed version 0.5.0-alpha.1 upgraded in place on a foldable test phone, retained app data, synchronized all 69 tracks, and played a real 15-track album queue from the Windows server. Android reported an active Media3 session, audio focus, decoded audio output, background pause/resume, and next-track handling.
- 2026-09-04: AndroidX Test and Espresso were updated for current InputManager behavior, and the prefix-hash cancellation test was made deterministic. The complete 75-test connected suite passed on the API 26 emulator, API 36 emulator, and the test phone. Signed version 0.5.0-alpha.2 was installed on the test phone with media volume held at zero; no playback session was started.
- 2026-09-05: Server schema 5 and the album-first web client were deployed to Windows. Live authenticated state CRUD passed with 69 tracks and 13 albums. The web client rendered 13 jewel-case album cards and favorites without starting playback.
- 2026-09-05: The 80-test connected suite passed on API 26, API 36, and the test phone, with one controller-only test skipped on each target. Signed version 0.6.0-alpha.1 upgraded in place. One real track completed authenticated download, exact verification, offline-shelf presentation, and removal. Favorite and playlist synchronization also passed. Media volume stayed at zero and no playback session started.
- 2026-09-05: A final manifest comparison matched all 97 Windows files and 616,013,553 bytes. The Plex Music section and old Mac music directory were removed. Plex Anime remained configured. A Plex database backup and both pre-retirement and post-retirement music manifests were retained.

### Music refresh

- [x] Rebuild the listening layer in seven phases: rock-solid transport, Now Playing and queue, browsing, sound, lyrics, Android Auto and widget, formats and web. See the [music player refresh plan](design/music-player-refresh.md) and the [review record](review/music-refresh-20261017.md).
- [ ] Audible validation on a phone, the Desktop Head Unit run for Android Auto, a browser pass over the rewritten web player, a lyrics source for the existing tracks, and a server transcode fallback for AIFF, which Media3 cannot parse (no AIFF in the library yet).

## Authored notebook milestone

- [x] Add pathless notebook libraries and keep authored notebook records separate from scanner-owned items.
- [x] Publish notebook items through the canonical catalog with optional managed cover artwork.
- [x] Store full vector ink pages with bounded validation, ETags, and optimistic revision conflicts.
- [x] Persist library configuration atomically and coordinate mutation with scanner snapshots.
- [x] Add password-backed browser administration for library, scan, notebook, and cover management.
- [x] Add Android notebook catalog metadata, collection/detail navigation, physical notebook rendering, immersive vector editing, Room page drafts, and optimistic ETag synchronization.
- [ ] Complete physical stylus, fold-state, offline recovery, and conflict-flow device validation.

## Books, comics, and collection experience milestone

- [x] Establish a cover-first collection design system with tactile cards, cinematic details, artwork-led hero treatment, offline badges, transfer progress, and animated focus.
- [x] Expose first-page CBZ artwork as a canonical cover when no sidecar cover exists.
- [x] Extract ComicInfo.xml series, issue, volume, publisher, year, page count, genres, and reading direction.
- [x] Accept separate book libraries and extract EPUB OPF author, title, series, publisher, publication, language, identifier, description, and subjects.
- [x] Keep common Room catalog tables while adding separate comic and book detail tables with a non-destructive migration.
- [x] Open the selected comic directly from its native collection detail rather than returning users to the old shelf root.
- [x] Reflect verified legacy comic archives as offline objects in the native collection shell.
- [x] Release the native CBZ/PDF reader with scroll, page, spread, manga, zoom, progress, offline, process restoration, and signed-upgrade support.
- [ ] Integrate a maintained EPUB engine and validate typography, chapters, bookmarks, search, progress, and offline reading with real book fixtures. (The app's own text reader has since covered all of these but search.)
- [x] Add source-hash-bound detached audiobook packages, authenticated Range streaming, Media3 background narration, and sentence/word read-along highlighting without changing EPUB files.
- [ ] Promote narration support and validate audio synchronization and highlighting on a phone. All six HPMOR books and Frankenstein have packages; books above ten hours need a two-part alignment, and every alignment needs a per-chapter check for collapsed timings.
- [x] Complete portrait, folded, unfolded, and physical-controller visual review before releasing this milestone.

The native reader is the only Android path for CBZ and PDF, with one Room-backed offline store. The dormant Android WebView implementation and copied server web assets were removed after native-reader validation. The server web client remains available as a server feature. See `docs/collection-experience.md` and `docs/native-reader-validation.md` for boundaries and evidence.

## Canonical games API milestone

- [x] Separate logical catalog items from physical files with a versioned database migration.
- [x] Represent CUE/BIN sets as one canonical game with ordered file roles.
- [x] Add per-file Range/ETag endpoints and structured RetroArch launch metadata.
- [x] Add capability reporting and canonical artwork roles.
- [x] Generate the Pegasus compatibility manifest from canonical grouped items.
- [x] Preserve primary-file aliases for existing comics and Pegasus clients.

## Unified native Android games milestone

- [x] Replace the outer Java/WebView shell with a Kotlin and Compose collection browser.
- [x] Share collection rows, artwork cards, search, grids, and detail framing across media types.
- [x] Isolate games, comics, movies, and books behind feature-specific models and packages.
- [x] Persist the complete offline catalog with Room and refresh it from the canonical API.
- [x] Download grouped games with WorkManager, HTTP Range resume, SAF storage, and SHA-256 verification.
- [x] Support cache removal without deleting catalog records.
- [x] Launch standalone and grouped games through RetroArch with per-platform core settings.
- [x] Scan PlayStation 2 ISO files and dispatch verified local content URIs to Play! instead of RetroArch.
- [x] Restrict RetroArch core configuration to RetroArch launch metadata and identify the selected launcher in game details.
- [x] Complete primary-device PS2 validation: full ISO transfer, size and SHA-256 publication, URI grant, Play! resolution, and observable boot.
- [x] Preserve the existing immersive comics reader inside the unified application.
- [x] Pin the Gradle wrapper and preserve release signing and package identity.
- [ ] Complete physical-controller-only validation; injected D-pad navigation is covered, but no controller was connected during this milestone.

### Native client validation log

- 2026-09-03: The current release was installed on the test phone through wireless ADB. CloudShelf completed the 2,989,293,568-byte PS2 download and verification, published it as Offline, granted Play! 0.72 read access to the document URI, and launched the game. Play! rendered the autosave notice and title screen, and human acceptance confirmed the PS2 flow and game work.
- 2026-09-03: PS2 scanner, launch-contract, package-geometry, API 26/API 36 connected suites, lint, and debug/release builds passed. The live server catalog published the 2,989,293,568-byte test ISO as PlayStation 2 with launch type `play` and the expected SHA-256. The stale primary-device endpoint refused the connection before validation resumed through the current endpoint.
- 2026-09-03: Native CBZ/PDF implementation passed 67 JVM tests, complete API 26/API 36 connected suites, lint, debug/release/R8 builds, verified download/removal/revision races, and raster-PDF error fixtures.
- 2026-09-03: Signed version 0.4.0-alpha.1 upgraded in place on an earlier foldable test phone, retained package identity and data, and rendered a real 234-page catalog CBZ through the native reader. Final human acceptance passed Page, Scroll, Spread, Manga, zoom, folded/unfolded presentation, controller navigation, return behavior, and visual integrity.
- 2026-09-02: Native debug client installed on that phone and synchronized five comics and three canonical games into Room.
- 2026-09-02: GBC SAF download, SHA-256 verification, rendered mGBA gameplay, cache removal, catalog retention, re-download, and relaunch passed.
- 2026-09-02: GBA SAF download, verification, RetroArch launch, and rendered gameplay passed.
- 2026-09-02: Grouped PSX CUE/BIN download produced both preserved sibling files; granting the complete SAF tree to RetroArch allowed PCSX-ReARMed to render gameplay.
- 2026-09-02: With CloudShelf Server deliberately stopped, the Room catalog still showed five comics and three games and a cached PSX game launched in RetroArch. The server was restored afterward.

## Original foundation milestone

This is the execution checklist for the original eight-objective milestone. An objective is checked only after implementation, automated checks, and applicable device validation.

- [x] **1. Reader usability**: refine touch navigation and immersive full-screen behavior; validate all four layouts on the test phone.
- [x] **2. Native verified comic downloads**: replace browser-cache-only downloads with durable app-managed CBZ storage, integrity verification, and removal.
- [x] **3. Robust offline operation**: open the shelf and downloaded books without the server; clearly report local/remote state.
- [x] **4. GBC end-to-end launch**: install/configure an appropriate RetroArch core and validate download, verification, launch, and gameplay.
- [x] **5. Grouped PSX BIN/CUE support**: catalog, download, verify, preserve references, and launch complete disc sets.
- [x] **6. Security and test coverage**: complete authentication and expand API, archive-ordering, range, integrity, and offline tests.
- [x] **7. Signed Android release**: establish release signing and produce a non-debug APK with documented checksums.
- [x] **8. Pegasus CloudShelf release**: rebuild Pegasus against the canonical adapter endpoint, install, validate, and publish a deliberate release.

## Validation log

- 2026-09-02: Wireless ADB confirmed; CloudShelf service healthy; DNS and VPN reachability verified.

- 2026-09-02: Objective 1 passed: all four layouts, page resume, one-page navigation, native immersive mode, wake lock, and distraction-free rendering validated on the test phone.
- 2026-09-02: Objective 2 passed: app-private archive storage, resumable HTTP Range transfer, cancellation, size/SHA-256 verification, stale-checksum detection, and removal validated on-device with a complete transfer and forced partial-file resume.
- 2026-09-02: Objective 3 passed with the server deliberately offline: APK-bundled shelf loaded five cached catalog records and streamed page 1 (3450 px wide) from the verified local 2.4 GB CBZ; server was restored and health-checked afterward.
- 2026-09-02: Objective 4 passed: cached GBC SHA-256 matched the catalog, CloudShelf selected the installed mGBA core, RetroArch loaded the SAF URI, and title/cutscene rendering was validated on-device.
- 2026-09-02: Objective 6 passed: bearer-token allow/deny behavior, unauthenticated health, byte ranges, ETag 304 responses, CBZ ordering, safe CUE parsing, scanner hashing, forced-resume integrity, stale-checksum rejection, and true server-offline reading are covered by automated or recorded device integration tests.
- 2026-09-02: Objective 7 passed: dedicated RSA-4096 key created outside the repository, release signing documented, R8 release APK verified with apksigner, and package com.sblock.cloudshelf installed/launched successfully. Certificate SHA-256 begins 40006100; APK SHA-256 was 457e5d5a.
- 2026-09-02: Grouped PSX manifest and Pegasus implementation compiled successfully for armv7 and arm64 in deliberate run 33676251327. Device install/launch validation is pending because wireless ADB disconnected immediately after the build. The workflow was disabled again.
- 2026-09-02: Objective 5 passed: the 132-byte CUE and 548,839,200-byte BIN were downloaded into one preserved relative directory, both SHA-256 hashes matched, the CUE launched through PCSX-ReARMed, and rendered gameplay was observed on-device.
- 2026-09-02: Objective 8 passed: Pegasus commit 1b083fc4 was rebuilt against the canonical CloudShelf adapter, installed on the test phone, validated across the existing GBA/GBC catalog and grouped PSX launch, and published as v0.1.0-alpha.5. APK SHA-256: aa129d2bac2fe8fdc098d0cffb140df36225c9e84ed80c0e97460bb7d44b24a0. Android modernization is tracked in Pegasus issue #1.
