# CloudShelf for coding agents

CloudShelf is a self-hosted media library: a Go server scans folders of books, comics, music, video and games into SQLite and serves them over one JSON API (`docs/api-v1.md`). A native Android app, a native Mac app and browser pages are its clients. Read `README.md` and `SETUP.md` for what it does and how a person runs it.

## Layout

| Path | What it holds |
|---|---|
| `cmd/cloudshelf/` | `main.go`: reads `-config`, starts the server. |
| `internal/server/` | The whole server, one Go package `server`. |
| `internal/server/web/` | Browser pages, embedded into the binary with `//go:embed web/*` (`server.go`): comics shelf and reader (`index.html`, `app.js`, `app.css`), `music/`, `video/`, `admin/`, shared progress sync scripts. No build step. |
| `clients/reader/cloudshelf-reader.js` | The EPUB reader engine both apps run in their web views (word ordinals, narration highlighting, RSVP, vertical paging). Change it once, test both apps. |
| `android/` | The Android app (Kotlin, Jetpack Compose, Room, WorkManager, OkHttp, Coil). One module, `app`. |
| `macos/` | The Mac app (SwiftUI), its widget, tests and `project.yml` for XcodeGen. |
| `docs/` | API, architecture and design notes per area. `docs/api-v1.md` is the contract between server and clients. |
| `tools/` | Scripts: artwork shape checks (`spine-art.py`), EPUB repacking, narration and illustration packages, manga text layers, emulator test runners, browser tests in `tools/tests/`. |
| `config.example.json` | A starting server config. |
| `Dockerfile`, `docker-compose.example.yml` | The server image (Go build, then Debian slim with FFmpeg and poppler). |

### Key server files (`internal/server/`)

- `config.go`: `Config` and `LibraryConfig`, `LoadConfig`, `normalizeAndValidateConfig` (all config rules and defaults), `saveConfig` (the admin page rewrites the file).
- `server.go`: `App`, `newApp`, `Handler` (every route), `auth` (bearer token), `capabilityNames`.
- `scanner.go`: `extensions` (file types per library type), `scanLibrary`, `groupScannedFiles`, `applyAnimeIdentity` (video folder and `S01E01` rules), `discoverAssetPaths` (covers, spines and sidecar art), `mergeMediaMetadata`.
- `model.go`: wire types (`Item`, `ItemFile`, `MediaMetadata` and its `BookMetadata`, `ComicMetadata`, `MusicMetadata`, `AnimeMetadata`, `GameMetadata`, `NotebookMetadata`), the `sidecar` JSON struct, `envelope` (`{"apiVersion": "cloudshelf/v1", "data": ...}`).
- `metadata.go`: embedded metadata (`extractEmbeddedMetadata`, `extractEPUB`, `extractComicInfo`). `music_metadata.go` reads tags, `video_metadata.go` runs FFprobe.
- `database.go`: SQLite schema and `migrateDatabase`. `admin.go`: admin sign-in, library and notebook APIs. `sync_store.go`: cloud sync store and its TLS rule. `tls.go`: the HTTPS listener. `video.go`: playback, HLS through FFmpeg. `pdf_document.go`, `pdf_edition.go`: poppler-based PDF text.

### Key Android packages (`android/app/src/main/java/com/sblock/cloudshelf/`)

- `core/model/`: `MediaKind`, `MediaDetails`, `MediaItem`, `Library` (`MediaModels.kt`), package geometry (`PackageRecord.kt`).
- `data/`: `api/CloudShelfApi.kt` (HTTP), `CatalogRepository.kt` (parses the catalog into models, caches it in Room), `local/` (Room), `download/` (verified downloads), state repositories.
- `feature/`: one package per medium and reader (`books`, `comics`, `music`, `video`, `movies`, `games`, `notebooks`, `reader`, `sync`, `activity`).
- `ui/`: `collection/` (shelves and grids), `detail/`, `chrome/` (bars and panels), `theme/`, `artwork/`.
- `MainActivity.kt` (navigation and the More panel), `ServerSetupActivity.kt` (first-run server address and token).

### Mac folders (`macos/CloudShelf/`)

`App` (entry, windows, settings, `AppModel`), `Core` (API models and client, downloads, caches, sync), `Collection` (shelves and the details page), `Books`, `Comics`, `Reader`, `Music`, `Video`, `Notebooks`, `Games`, `Activity`. See the table in `docs/macos-app.md`.

## Build, test and run

### Server (Go 1.24 or later)

```sh
go build -o cloudshelf ./cmd/cloudshelf
go vet ./...
go test ./...
./cloudshelf -config ~/CloudShelf/config.json
```

`go test ./...` needs no FFmpeg or poppler (only network for the first module download). Some browser and emulator fixtures skip unless their environment variables are set (for example `CLOUDSHELF_SYNC_BROWSER_FIXTURE_DIR`). For a throwaway server, write a config with a temporary `database` and library folders, and bind `127.0.0.1` on a free port.

### Web UI

The pages in `internal/server/web/` are plain HTML, CSS and JavaScript. Rebuild and restart the server to see a change. Unit tests run with Node:

```sh
node --test internal/server/reader-progress-bridge.test.js
node --test tools/tests/progress-sync.test.cjs tools/tests/video-progress-adapter.test.cjs
```

### Android (JDK 17, Android SDK, from `android/`)

```sh
cd android
./gradlew :app:testDebugUnitTest      # JVM tests
./gradlew :app:lintDebug
./gradlew :app:assembleDebug          # app/build/outputs/apk/debug/app-debug.apk, package com.sblock.cloudshelf.debug
./gradlew :app:connectedDebugAndroidTest   # device tests; set ANDROID_SERIAL
```

`connectedDebugAndroidTest` uninstalls the debug app and its data from the device afterwards: use an emulator or a test device. A default server address can be built in with `-PcloudshelfServerUrl=https://...` or `CLOUDSHELF_SERVER_URL`; without it the app asks on first run. Release signing reads `android/signing.properties` (see `docs/android-signing.md`).

### Mac (macOS 26, Xcode 26.6, XcodeGen 2.46)

```sh
cd macos
xcodegen generate
xcodebuild -project CloudShelf.xcodeproj -scheme CloudShelf -derivedDataPath build build
xcodebuild -project CloudShelf.xcodeproj -scheme CloudShelf -derivedDataPath build test
```

The project file is generated, not committed. Builds sign ad hoc by default (`macos/Signing.xcconfig`); `macos/Local.xcconfig` (ignored by git, see `Local.xcconfig.example`) signs with a team. The tests use Swift Testing: look for `Test run with N tests in M suites passed`. Run the app against a scratch server with `CLOUDSHELF_DATA_DIR=/tmp/cloudshelf-trial`.

## Conventions

- The server is the source of truth. Clients cache the catalog and download files, verified by size and SHA-256.
- Every response uses the `envelope` shape. Optional server features are announced in `/api/v1/capabilities`; clients check a capability instead of a version. Update `docs/api-v1.md` with any API change.
- Keep item IDs stable. They come from the library `id` and the file's relative path (`stableID` in `scanner.go`). Don't change ID rules, library IDs or relative paths without a migration.
- Metadata order: a `<file>.json` sidecar wins over embedded metadata, which wins over the file name.
- Artwork sidecars sit beside the file as `<file name>.cover.jpg`, `.spine.jpg`, `.back.jpg` and so on. The server doesn't extract EPUB covers.
- Package artwork must have its package's shape: a spine is `depthMm / heightMm` wide for its height, a cover `widthMm / heightMm` (from the `<file>.package.json` sidecar). After adding or changing artwork, run `python3 -I tools/spine-art.py check ~/CloudShelf` (needs Pillow; set `CLOUDSHELF_STATE` for its backup folder) and fix spines with `tools/spine-art.py fix`. See `docs/spine-consistency.md`.
- Android and the Mac match each other: the same themes, page rules and sync names. A change to one usually needs the other, and the shared reader engine is in `clients/reader/`.
- Secrets stay out of the repo: the token, admin password, TLS keys and `signing.properties`. The server refuses an admin password file or TLS key that others can read.
- Test content must be public domain or your own (Standard Ebooks and the Blender open movies work well). No games, BIOS files or copyrighted media in the repo or its tests.
- Write tests next to the code (`*_test.go`, `android/app/src/test`, `macos/CloudShelfTests`). Run the checks for each part you changed before you finish.

## Where things are defined

| To change | Server | Android | Mac | Web |
|---|---|---|---|---|
| A media type | Library types in `normalizeAndValidateConfig` (`config.go`), file extensions in `extensions` (`scanner.go`), metadata structs in `MediaMetadata` (`model.go`), merging in `mergeMediaMetadata` (`scanner.go`) | `MediaKind` and `MediaDetails` in `core/model/MediaModels.kt`, parsing in `data/CatalogRepository.kt`, labels in `kindName` and `openVerb` (`ui/collection/MediaPresentation.kt`) | `MediaType` and `MediaItem` in `Core/Models.swift`, open action per medium in `Collection/` | A page per medium in `internal/server/web/` |
| A metadata source | `extractEmbeddedMetadata`, `extractEPUB`, `extractComicInfo` (`metadata.go`), `extractMusicMetadata` (`music_metadata.go`), `extractVideoMetadata` (`video_metadata.go`), `sidecar` and `decodeSidecar` (`model.go`), artwork in `discoverAssetPaths` (`scanner.go`) | Reads what the server sends | Reads what the server sends | Reads what the server sends |
| A theme | None | `AppTheme` enum and its colour schemes (`ui/theme/AppTheme.kt`), window styles in `res/values/window_themes.xml`, `CloudShelfTheme` (`ui/theme/CloudShelfTheme.kt`) | `ReaderTheme` and `ReaderThemeSetting` (`Reader/ReaderTheme.swift`); `CloudShelfTests/ReaderParityTests.swift` checks they match Android | No theme switch: each page's colours are CSS variables in `:root` of `app.css`, `music/music.css`, `video/video.css`, `admin/admin.css` |
| A shelf view or sort | Catalog order in `sortItems` (`scanner.go`) | `LibraryLayout` and the title sort in `albumFirstItems` (`ui/collection/MediaPresentation.kt`), screens in `ui/collection/CollectionScreens.kt` (`CollectionsScreen`, `CollectionShelf`, `LibraryScreen`) and `ImmersiveShelfScreen.kt`, the Recent shelf in `RecentShelf.kt`, music sorts in `MusicSort` (`feature/music/MusicHomeScreen.kt`) | `ShelfEntry`, `shelfEntries(for:)`, `recentEntries` and `recentlyAddedEntries` (`Collection/CollectionViews.swift`), `SpineShelfView` and `ShelfLayout` (`Collection/SpineShelf.swift`), `items(in:)` (`App/AppModel.swift`) | The grids in `app.js`, `music/music.js`, `video/video.js` |
