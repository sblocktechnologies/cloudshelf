<p align="center"><img src="docs/media/shelf-3d.gif" alt="Swiping along the Android shelf: each book turns out of the row of spines to show its cover" width="640"></p>

<h1 align="center">CloudShelf</h1>
<p align="center"><b>Your books, comics, music, video and games on one shelf you host yourself.</b><br>
One small Go server keeps the library. A native Android app (phones, tablets and Google TV), an iPhone and iPad app, a Mac app and browser players read, play and download from it.</p>

<p align="center">Made to be changed: ask a coding agent to add a media type, a theme or a shelf. See <a href="#make-it-yours-with-a-coding-agent">Make it yours with a coding agent</a>.</p>

<p align="center"><img alt="Licence: AGPL-3.0" src="https://img.shields.io/badge/licence-AGPL--3.0-blue"> <img alt="Server: Go" src="https://img.shields.io/badge/server-Go%201.24-00ADD8"> <img alt="App: Android" src="https://img.shields.io/badge/app-Android-3DDC84"> <img alt="App: iOS" src="https://img.shields.io/badge/app-iOS-0A84FF"> <img alt="App: macOS" src="https://img.shields.io/badge/app-macOS-555"></p>

<p align="center"><a href="SETUP.md">Setup guide</a> · <a href="#quick-start">Quick start</a> · <a href="#make-it-yours-with-a-coding-agent">Make it yours</a> · <a href="#features">Features</a> · <a href="#how-it-works">How it works</a> · <a href="#roadmap">Roadmap</a> · <a href="#contributing">Contributing</a></p>

<p align="center"><img src="docs/media/demo.gif" alt="Browsing the shelf of spines, opening Great Expectations, turning pages and opening the Display settings on Android" width="300"></p>

> Demo library: public-domain novels from [Standard Ebooks](https://standardebooks.org) with their CC0 covers; the spines are made from each cover's painting. Music: Chopin from Musopen's [Complete Works](https://archive.org/details/musopen-chopin-complete-works-flac) (CC0), with covers made from public-domain paintings by Van Gogh, Renoir, Hokusai, Friedrich, Monet and Turner ([`tools/demo-music`](tools/demo-music/README.md)). Video: Blender open movies *Sintel*, *Elephants Dream* and *Tears of Steel* ([CC BY](https://studio.blender.org/films/), © Blender Foundation). The video below shows the books, then the music library ([mp4 file](docs/media/demo.mp4)).

https://github.com/user-attachments/assets/b928be25-fbf6-4b61-803c-6f5a7e26147a

## Why CloudShelf

- **A shelf, not a file list.** Covers and spines you scroll through like a real bookcase.
- **A serious reader.** EPUB, PDF and CBZ in one reader: paged or reflowed, vertical Japanese with furigana, search, contents, and your place kept on every device.
- **Everything in one place.** Books, comics, music, anime and TV, and game launching through RetroArch, Dolphin and Play!.
- **Works offline.** The phone keeps the full catalog and downloads what you choose, checked by SHA-256.
- **Private by design.** Made to run on your own network (Tailscale works well). No accounts, no tracking, no cloud.

## Screenshots

**Android**

| Shelf | Shelf, dark | Reader | Reading controls | Midnight theme |
|---|---|---|---|---|
| <img src="docs/media/phone-shelf-light.png" width="160"> | <img src="docs/media/phone-shelf-dark.png" width="160"> | <img src="docs/media/phone-reader.png" width="160"> | <img src="docs/media/phone-reader-controls.png" width="160"> | <img src="docs/media/phone-reader-midnight.png" width="160"> |

| Music | Music, playing |
|---|---|
| <img src="docs/media/phone-music.png" width="200"> | <img src="docs/media/phone-music-playing.png" width="200"> |

| Book: turn it with a finger | Book details |
|---|---|
| <img src="docs/media/phone-detail-3d.gif" width="300" alt="Dracula's detail page on Android: the 3D book turns into view, is turned to show its spine and back to its cover"> | <img src="docs/media/phone-detail.png" width="200"> |

| Unfolded, dark | Unfolded, light | Unfolded reader |
|---|---|---|
| <img src="docs/media/foldable-shelf-dark.png" width="280"> | <img src="docs/media/foldable-shelf-light.png" width="280"> | <img src="docs/media/foldable-reader.png" width="280"> |

**iPhone and iPad**

| Shelf | Shelf, dark | Book details | iPad |
|---|---|---|---|
| <img src="docs/media/ios-shelf-light.png" width="160"> | <img src="docs/media/ios-shelf-dark.png" width="160"> | <img src="docs/media/ios-detail.png" width="160"> | <img src="docs/media/ipad-shelf.png" width="240"> |

**Mac**

| Library |
|---|
| <img src="docs/media/mac-books.png" width="640"> |

| Reader, Daylight | Reader, Midnight |
|---|---|
| <img src="docs/media/mac-reader-light.png" width="420"> | <img src="docs/media/mac-reader-dark.png" width="420"> |

**Browser**

| Music | Album, playing | Music on a phone |
|---|---|---|
| <img src="docs/media/web-music-desktop.png" width="300"> | <img src="docs/media/web-music-album.png" width="300"> | <img src="docs/media/web-music-phone.png" width="140"> |

| Video library | Video player | Video on a phone | Library studio (admin) |
|---|---|---|---|
| <img src="docs/media/web-video-desktop.png" width="260"> | <img src="docs/media/web-video-player.png" width="260"> | <img src="docs/media/web-video-phone.png" width="120"> | <img src="docs/media/web-admin-desktop.png" width="260"> |

## Quick start

About two minutes, with [Go 1.24+](https://go.dev/dl/) installed (macOS or Linux):

```sh
git clone https://github.com/sblocktechnologies/cloudshelf && cd cloudshelf
go build -o cloudshelf ./cmd/cloudshelf
mkdir -p ~/CloudShelf/{books,comics,music,video,data}
cp your-books/*.epub ~/CloudShelf/books/            # and comics, music, video
cp config.example.json config.json                   # libraries live in ~/CloudShelf; set "token" to a long random string
openssl rand -base64 18 > ~/CloudShelf/data/admin-password.txt && chmod 600 ~/CloudShelf/data/admin-password.txt
./cloudshelf -config config.json
```

Open `http://localhost:8765/admin/` and sign in with the password in `admin-password.txt` to manage libraries. `/music/`, `/video/` and `/comics/` are the browser players; they ask for the token once per tab.

To reach it from your phone, set `"bind"` to `0.0.0.0:8765` (or your Tailscale address) and install the Android app: build it with `./android/gradlew -p android :app:assembleDebug`, then open the app: on first launch it asks for your server address and access token.

The Mac app builds with Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen), no Apple team needed: see [`docs/macos-app.md`](docs/macos-app.md).

The iPhone and iPad app is in the same Xcode project. It runs in the simulator with no Apple team; a device needs one: see [`docs/ios-app.md`](docs/ios-app.md).

| What you want | What it needs |
|---|---|
| Books, comics, music in the browser and app | Just the binary |
| Video playback, music loudness, video metadata | `ffmpeg` and `ffprobe`, set as `ffmpegPath`/`ffprobePath` in `config.json` |
| PDF search and text view | `poppler` (`popplerDir`) |
| Cloud sync between devices (reading places, progress, game saves) | HTTPS on the server and a `saveSync` folder |

On macOS: `brew install ffmpeg poppler`. On Debian or Ubuntu: `apt install ffmpeg poppler-utils`.

The [setup guide](SETUP.md) covers Docker, the folder layouts, the admin page, both apps, HTTPS, updates, backups and the common snags.

## Make it yours with a coding agent

CloudShelf is small enough to read in an afternoon and plain enough to change: one Go package for the server, Kotlin and Compose for Android, SwiftUI for the Mac, and static files for the browser. [`AGENTS.md`](AGENTS.md) tells a coding agent (Claude Code, Codex, Cursor and others) where everything lives, how to build and test each part, and the house rules. Open the repo in your agent and paste one of these to start.

Add a media type:

```text
Add an "audiobook" library type for folders of MP3 or M4B files, one folder per book (the folder is the item, its audio files are its parts). Follow how "music" is handled in internal/server/config.go, scanner.go, metadata.go and model.go, add it to the type list on the admin page (internal/server/web/admin/index.html) and to docs/api-v1.md, add it to MediaKind in android/app/src/main/java/com/sblock/cloudshelf/core/model/MediaModels.kt and MediaType in macos/CloudShelf/Core/Models.swift, and fix every `when`/`switch` the compiler then flags. Add scanner tests.
```

Add a sort or a shelf:

```text
Add a "Sort by publication year" option to the Books library on Android (LibraryScreen in android/app/src/main/java/com/sblock/cloudshelf/ui/collection/CollectionScreens.kt). The year is the first four-digit year in BookMetadata.Published (internal/server/model.go), a free-form date: newest first, undated books last. Copy the MusicSort pattern in feature/music/MusicHomeScreen.kt, keep the title sort (albumFirstItems in ui/collection/MediaPresentation.kt) as the default, and add a unit test.
```

Add a reader theme:

```text
Add a "Sepia" theme: an app and reader theme on Android, a reader theme on the Mac. Use page #F4ECD8, ink #4A3828 and accent #85552A, and keep AppThemeTest's contrast checks passing. On Android add it to the AppTheme enum and its colour scheme in android/app/src/main/java/com/sblock/cloudshelf/ui/theme/AppTheme.kt and give it a window style in all three res/values*/window_themes.xml (values, values-v27, values-v31). On the Mac add it to ReaderTheme in macos/CloudShelf/Reader/ReaderTheme.swift with the same colours; the old Mac setting "Sepia" now opens as Paper, so keep that mapping unless I say otherwise. Update the Mac's ReaderParityTests.
```

Teach it an odd folder layout:

```text
My books are stored as Author/Series/NN - Title.epub. Take the author, series, number and title from that path only where the EPUB's own metadata leaves them empty; never replace what the EPUB says. Put the rule next to the title and series merge in internal/server/scanner.go, keep sidecar .json values winning over both, and add cases to internal/server/scanner_test.go.
```

Import from another library:

```text
Let a "book" library point at a Calibre library folder. For each book folder, read Calibre's metadata.opf for title, author, series and series index, and use its cover.jpg as the cover. Apply the OPF in scanLibrary (internal/server/scanner.go) right after extractMetadataForScan, since that function's cache is keyed by file hash, and add cover.jpg to the artwork lookup in discoverAssetPaths. Sidecar .json values still win. Add tests with a small Calibre folder.
```

Make setup easier:

```text
Show a QR code on the admin page that holds the server address and access token, and let the Android first-run screen scan it. The admin page is internal/server/web/admin/ with its API in internal/server/admin.go; the setup screen is android/app/src/main/java/com/sblock/cloudshelf/ServerSetupActivity.kt. Only show the token to a signed-in admin. Draw the QR on the server in Go (a small pure-Go library is fine) and scan with Google's code scanner, so the app needs no camera permission. Add tests for the admin endpoint and for parsing the scanned code.
```

Each prompt was handed to a coding agent on a clean copy of this repo, and its change built and passed the project's tests. Run the checks in `AGENTS.md` before you rely on a change.

### What AGPL-3.0 means if you customize it

You can change CloudShelf in any way for yourself, your family or your own devices, and you don't have to share those changes. If you run a changed copy as a service that other people use over a network, you must offer those people the source code of your changed version, under the same licence.

## Features

**Reading:** EPUB, PDF and CBZ in one reader · paged turns with a curl · vertical and horizontal Japanese, ruby and emphasis dots · PDF outline, search and reflowed text · RSVP speed-reading mode · audiobook narration with word-by-word highlighting · notes and highlights · position sync across devices.

**Comics:** CBZ and PDF with ComicInfo.xml metadata, first-page covers, immersive reader.

**Music:** MP3, FLAC, M4A, Ogg/Opus, WAV, AIFF · embedded tags and artwork · favourites, playlists, queues · installable browser player · Android background playback with system media controls.

**Video:** series, seasons and episodes from file names · direct range streaming or HLS through FFmpeg · resume, history, subtitles.

**Games:** CUE/BIN, PS2 and GameCube images grouped per game · launch in RetroArch, Play! or Dolphin · Pegasus frontend manifest. *CloudShelf ships no games or BIOS files: bring your own legally owned copies.*

**Everywhere:** SQLite catalog with incremental rescans · stable IDs, ETags and byte ranges · offline-first Android app (Kotlin, Compose, Room, WorkManager) · native macOS app · iPhone and iPad app that follows the Android one (new: build it from source with Xcode, see [`docs/ios-app.md`](docs/ios-app.md); tested in simulators and on one iPhone so far) · activity graphs by day, week, month and year.

## How it works

```
 your folders ──► CloudShelf server (Go, SQLite) ──HTTP + bearer token──► Android app (catalog cache, verified downloads)
  books/ comics/       scans, metadata, covers,                        ├► macOS app
                                                                       ├► iPhone and iPad app
  music/ video/        range + HLS, sync state                         └► browser: /music /video /comics /admin
```

The server is the source of truth. Clients show the whole catalog and keep only the files you download. Every file has a stable URL and a SHA-256 hash, so downloads resume and verify. The API is documented in [`docs/api-v1.md`](docs/api-v1.md).

## Roadmap

- A published Docker image and a one-line install
- Scan a QR code from the admin page to set up the app
- OPDS feed for other readers

See [`docs/roadmap.md`](docs/roadmap.md) for detail. Ideas are welcome in Discussions.

## Contributing

Bug reports and pull requests are welcome. Please open an issue before a large change. Run `go test ./...` for the server and `./android/gradlew -p android testDebugUnitTest` for the app. Use public-domain test content only (Standard Ebooks works well).

## Security

CloudShelf is built for a private network. Keep it behind Tailscale, WireGuard or a VPN, set a long random token, and keep the admin password file owner-only (mode 600). Don't expose it to the open internet. Report security issues privately to **support@sblocktechnologies.com**, not in public issues.

## Licence

[AGPL-3.0](LICENSE) © S-Block Technologies. Third-party notices are in [`THIRD_PARTY.md`](THIRD_PARTY.md).
