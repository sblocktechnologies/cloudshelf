# Set up CloudShelf

This guide takes you from nothing to a running server with your own books, comics, music and video, and the Android and Mac apps connected to it. It takes about 15 minutes. The server steps were tested in a clean Debian container as a normal user, and with Docker.

- [What you need](#what-you-need)
- [Install the server with Docker](#install-the-server-with-docker)
- [Install from source](#install-from-source)
- [Point it at your folders](#point-it-at-your-folders)
- [The admin page](#the-admin-page)
- [Make an access token](#make-an-access-token)
- [Connect the Mac app](#connect-the-mac-app)
- [Connect the Android app](#connect-the-android-app)
- [Reach it away from home](#reach-it-away-from-home)
- [Updating](#updating)
- [Backup](#backup)
- [Troubleshooting](#troubleshooting)

## What you need

- A computer that stays on: Linux or macOS. Windows works for the server, but this guide does not cover it.
- Either Docker (with Compose), or [Go 1.24 or later](https://go.dev/dl/) and Git.
- `openssl`, to make a token and a password. macOS and most Linux systems have it.
- Optional, for the source install: `ffmpeg` (video in any format, music loudness) and `poppler` (PDF search and text view). The Docker image has both.
  - macOS: `brew install ffmpeg poppler`
  - Debian or Ubuntu: `sudo apt install ffmpeg poppler-utils`
- For the Android app: Android 8.0 or later, plus JDK 17 and the Android SDK to build it.
- For the Mac app: macOS 26, Xcode 26.6 or later and XcodeGen 2.46 or later.

All your CloudShelf files live in one folder, `~/CloudShelf`, in this guide. You can use any folder.

## Install the server with Docker

The repository has a `Dockerfile` and a `docker-compose.example.yml`. The image runs the server as user ID 1000 with FFmpeg and poppler installed. Inside the container, your config is in `/config`, the database in `/data`, and your media in `/media`.

1. Get the code and make the folders:

   ```sh
   git clone https://github.com/sblocktechnologies/cloudshelf
   cd cloudshelf
   mkdir -p ~/CloudShelf/books ~/CloudShelf/comics ~/CloudShelf/music ~/CloudShelf/video ~/CloudShelf/config ~/CloudShelf/data
   ```

2. Write the config with a new token. The paths are the ones inside the container:

   ```sh
   TOKEN=$(openssl rand -hex 32)
   cat > ~/CloudShelf/config/config.json <<EOF
   {
     "bind": "0.0.0.0:8765",
     "database": "/data/catalog.db",
     "token": "$TOKEN",
     "adminPasswordFile": "/config/admin-password.txt",
     "scanIntervalMinutes": 5,
     "ffmpegPath": "/usr/bin/ffmpeg",
     "ffprobePath": "/usr/bin/ffprobe",
     "transcodeCache": "/data/cache/video",
     "libraries": [
       {"id": "books", "name": "Books", "type": "book", "path": "/media/books"},
       {"id": "comics", "name": "Comics", "type": "comic", "path": "/media/comics"},
       {"id": "music", "name": "Music", "type": "music", "path": "/media/music"},
       {"id": "video", "name": "Video", "type": "anime", "path": "/media/video"},
       {"id": "notebooks", "name": "Notebooks", "type": "notebook"}
     ]
   }
   EOF
   echo "Your access token: $TOKEN"
   ```

   Keep the token: the apps and browser players ask for it. You can read it again later in `config.json`.

3. Make the admin password. The file must be readable only by its owner:

   ```sh
   openssl rand -base64 18 > ~/CloudShelf/config/admin-password.txt
   chmod 600 ~/CloudShelf/config/admin-password.txt ~/CloudShelf/config/config.json
   cat ~/CloudShelf/config/admin-password.txt
   ```

4. On Linux, check your user ID with `id -u`. If it is not `1000`, open `docker-compose.example.yml` and set `user:` to your user and group ID (`id -u` and `id -g`, for example `"1001:1001"`), or the server can't read its password file. On a Mac, Docker Desktop and Colima map file owners for you, so you can skip this step.

5. Start it:

   ```sh
   cp docker-compose.example.yml docker-compose.yml
   docker compose up -d --build
   curl http://127.0.0.1:8765/healthz
   ```

   The last command prints `{"apiVersion":"cloudshelf/v1","data":{"status":"ok"}}`. The first build takes a few minutes.

The compose file publishes the port on `127.0.0.1` only, so only this computer can connect. To let your phone in, change `"127.0.0.1:8765:8765"` to `"8765:8765"` in `docker-compose.yml` and run `docker compose up -d` again. Your media folders are mounted read-only; CloudShelf never changes them.

Logs: `docker compose logs -f`. Stop: `docker compose stop`.

## Install from source

1. Check Go. It must be 1.24 or later:

   ```sh
   go version
   ```

2. Get the code and build the server. The build downloads a few Go modules the first time:

   ```sh
   git clone https://github.com/sblocktechnologies/cloudshelf
   cd cloudshelf
   go build -o cloudshelf ./cmd/cloudshelf
   ```

3. Make the folders and the config, with a new token:

   ```sh
   mkdir -p ~/CloudShelf/books ~/CloudShelf/comics ~/CloudShelf/music ~/CloudShelf/video ~/CloudShelf/data
   cp config.example.json ~/CloudShelf/config.json
   TOKEN=$(openssl rand -hex 32)
   sed -i.bak "s/replace-with-a-long-random-token/$TOKEN/" ~/CloudShelf/config.json && rm ~/CloudShelf/config.json.bak
   chmod 600 ~/CloudShelf/config.json
   echo "Your access token: $TOKEN"
   ```

4. Make the admin password:

   ```sh
   openssl rand -base64 18 > ~/CloudShelf/data/admin-password.txt
   chmod 600 ~/CloudShelf/data/admin-password.txt
   cat ~/CloudShelf/data/admin-password.txt
   ```

5. Start the server:

   ```sh
   ./cloudshelf -config ~/CloudShelf/config.json
   ```

   It prints `CloudShelf listening on http://127.0.0.1:8765`, then a line for each library it scans and each request. In a second terminal, `curl http://127.0.0.1:8765/healthz` prints `{"apiVersion":"cloudshelf/v1","data":{"status":"ok"}}`. Stop it with Ctrl-C.

6. Optional: turn on FFmpeg. The server does not look for FFmpeg by itself. Add these lines to `~/CloudShelf/config.json` after the `"scanIntervalMinutes"` line, with the paths that `command -v ffmpeg ffprobe` prints (on a Mac with Homebrew they are in `/opt/homebrew/bin`), then restart:

   ```json
   "ffmpegPath": "/usr/bin/ffmpeg",
   "ffprobePath": "/usr/bin/ffprobe",
   ```

   Both must be absolute paths, and `transcodeCache` must be set too (the example config sets it). Poppler needs no config: the server finds `pdftotext` on your `PATH` or in `/opt/homebrew/bin`, `/usr/local/bin` or `/usr/bin`. Set `popplerDir` only if it is somewhere else.

The server listens on `127.0.0.1` by default, so only this computer can connect. To let your phone in, set `"bind": "0.0.0.0:8765"` (every network) or your computer's LAN or Tailscale address, such as `"100.101.102.103:8765"`.

To keep it running after you log out, start it from your system's service manager (a systemd user unit on Linux, a LaunchAgent on macOS) with the same command.

## Point it at your folders

`config.json` lists your libraries. You can edit the file, or add and change libraries on the [admin page](#the-admin-page). Each library has:

| Field | What it is |
|---|---|
| `id` | A short name, letters, digits, `-` and `_`, up to 64 characters. Item IDs are made from it, so don't change it later. |
| `name` | The name the apps show. |
| `type` | `book`, `comic`, `music`, `anime` (video: films, TV and anime), `game` or `notebook`. |
| `path` | The folder to scan. Every type needs one except `notebook`, which must not have one. `~/` works. |

The other fields in `config.json`:

| Field | Default | What it does |
|---|---|---|
| `bind` | `127.0.0.1:8765` | Address and port to listen on. |
| `database` | `catalog.db` in the folder you start from | The catalog. Other state goes in the same folder. |
| `token` | none | The access token (see [Make an access token](#make-an-access-token)). |
| `adminPasswordFile` | none | Turns on admin sign-in. Mode 600, 12 to 1024 characters. |
| `scanIntervalMinutes` | `5` | Time between scans. |
| `ffmpegPath`, `ffprobePath` | none | Full paths to FFmpeg and FFprobe. Set both or neither. |
| `transcodeCache` | none | Folder for video transcodes. Needed with `ffmpegPath`, outside every library. |
| `transcodeCacheMaxBytes` | 20 GiB | Size limit of that cache (at least 256 MiB). |
| `transcodeCacheMaxAgeHours` | `72` | How long a transcode stays cached. |
| `transcodeMaxConcurrent` | `1` | Transcodes at once, up to 4. |
| `transcodeTimeoutSeconds` | `7200` | Longest a transcode may run, up to one day. |
| `popplerDir` | found on `PATH` | Folder holding `pdftotext`, `pdftohtml`, `pdftoppm` and `pdfimages`. |
| `tls` | off | `certificateFile` and `privateKeyFile` for HTTPS (see [Reach it away from home](#reach-it-away-from-home)). |
| `saveSync` | off | Cloud sync: `directory`, and optional `maxBytes` (4 GiB), `maxBlobBytes` (64 MiB), `maxRecords` (100000) and `verifiedTailnet`. |

The server scans every library when it starts and then every `scanIntervalMinutes` (default 5). It skips hidden folders, folders named `media` (they hold game artwork), `._` files from macOS, and symlinks.

Inside each folder, use any subfolders you like, except for video and games, where the folder names carry meaning.

**Books** (`.epub`, `.pdf`). The title, author, series, publisher, language and ISBN come from the EPUB's own metadata. Without it, the file name is the title. The server does not take covers out of EPUB files, so put the cover beside the book, named after the whole file name:

```
books/
  Charles Dickens/
    Great Expectations.epub
    Great Expectations.epub.cover.jpg     the cover
    Great Expectations.epub.spine.jpg     the spine on the shelf (optional)
    Great Expectations.epub.json          metadata that wins over the EPUB's (optional)
```

`.png` and `.webp` work too. The same sidecars work for every media type: `.cover`, `.spine`, `.back`, `.wrap`, `.top`, `.bottom`, and a `.json` file with fields such as `title`, `sortTitle`, `author`, `series`, `number`, `publisher`, `published`, `language`, `isbn` and `genres`. A spine looks right when it has the shape of the real book's spine (for a 23 mm thick, 216 mm tall book, about 170 by 1600 pixels).

**Comics** (`.cbz`, `.pdf`). Metadata comes from `ComicInfo.xml` inside the CBZ. The first page is the cover when there is no `.cover.jpg` sidecar.

**Music** (`.mp3`, `.flac`, `.m4a`, `.aac`, `.ogg`, `.opus`, `.wav`, `.aif`, `.aiff`). Tags decide artist, album and track order, so the folders are up to you. Artist/Album is the usual layout. The cover is the embedded art, or a `cover`, `folder` or `front` image in the album folder.

```
music/
  Artist/
    Album/
      01 First Song.flac
      cover.jpg
```

**Video** (`.mkv`, `.mp4`, `.m4v`, `.webm`, with `.srt`, `.vtt`, `.ass`, `.ssa`, `.idx`/`.sub` and `.sup` subtitles beside them). The first folder is the series or film. A year in brackets is read, and so is a provider tag such as `{tvdb-81189}`. Season folders are `Season 01`, and episodes need `S01E01` in the file name. A folder whose name contains `special` holds specials. A `poster.jpg` (or `cover`, `folder`) in the series folder is the cover of a series with season folders, and `fanart.jpg` its background. A film takes its cover from a sidecar, such as `Sintel (2010).mp4.cover.jpg`. Subtitles belong to the video whose file name they start with.

```
video/
  Sintel (2010)/
    Sintel (2010).mp4
  Sample Show (2024)/
    poster.jpg
    Season 01/
      Sample Show S01E01.mkv
      Sample Show S01E01.en.srt
```

Browsers play MP4 and WebM directly. MKV and other formats need FFmpeg (see [Troubleshooting](#troubleshooting)).

**Games** (`.gb`, `.gbc`, `.gba`, `.nds`, `.nes`, `.sfc`, `.md`, `.cue`/`.bin`, `.chd`, `.iso`, `.rvz` and more). The first folder is the platform, such as `snes/` or `ps2/`, and artwork goes in `<platform>/media/boxFront/<game>.png`. CloudShelf ships no games or BIOS files.

**Notebooks** have no folder. You make them on the admin page and write in them in the apps.

After you add files, wait for the next scan, restart the server, or press Scan on the library's card on the admin page.

## The admin page

Open `http://127.0.0.1:8765/admin/` in a browser on the server (or the server's address from another device, once it listens there). Sign in with the password from `admin-password.txt`. The browser keeps the session for 12 hours, or until the server restarts.

On the admin page you can:

- see each library, add one, change its name or folder, delete it, and start a scan,
- create notebooks, choose their cover, paper and size, and upload a cover image,
- see whether video probing (FFprobe) and HLS (FFmpeg) are ready.

The admin page writes your changes back to `config.json`. It rewrites the whole file, with `~` turned into full paths, and keeps it at mode 600. A type can't change once a library exists.

The admin page does not show or change the access token. If `adminPasswordFile` is missing from the config, the page loads but sign-in says that admin login is not configured. After five wrong passwords in a minute, wait a minute.

The browser players are on the same server: `/music/`, `/video/` and `/comics/`. They ask for the access token once per browser tab.

## Make an access token

CloudShelf has one access token for the whole server: the `token` field in `config.json`. The apps and browser players send it as `Authorization: Bearer <token>`. There are no user accounts and no way to make more tokens.

The setup steps above make one with `openssl rand -hex 32`. To change it, put a new value in `token`, restart the server, and enter the new token in every app.

Use a long random value with no spaces. If `token` is empty, the API needs no token at all, and anyone who can reach the port can read your library. Cloud sync also refuses to start without a token.

Check that it works:

```sh
curl -H "Authorization: Bearer $TOKEN" http://127.0.0.1:8765/api/v1/libraries
```

A wrong token answers `{"apiVersion":"cloudshelf/v1","data":{"error":"unauthorized"}}`.

## Connect the Mac app

Build it on your Mac. No Apple developer account is needed:

```sh
brew install xcodegen
cd macos
xcodegen generate
xcodebuild -project CloudShelf.xcodeproj -scheme CloudShelf -configuration Release -derivedDataPath build build
open build/Build/Products/Release/CloudShelf.app
```

The build is signed ad hoc by `macos/Signing.xcconfig`, so it runs on the Mac that built it. Open Settings (Command-comma), enter the server address with its scheme, such as `http://127.0.0.1:8765`, and the access token, then press Save. The app stores both in `~/Library/Application Support/CloudShelf/server.json`.

The Recently Opened widget only shows your Recent shelf when the app is signed with your own Apple team, because the app and widget share an App Group. Copy `macos/Local.xcconfig.example` to `macos/Local.xcconfig`, set `DEVELOPMENT_TEAM` to your team ID, and build again. See [`docs/macos-app.md`](docs/macos-app.md) for details and tests.

## Connect the Android app

Build the app from the repository root with JDK 17 and the Android SDK (`ANDROID_HOME` set, or `sdk.dir` in `android/local.properties`), then install it with `adb`:

```sh
./android/gradlew -p android :app:assembleDebug
adb install android/app/build/outputs/apk/debug/app-debug.apk
```

The debug build installs as "CloudShelf" with the package name `com.sblock.cloudshelf.debug`.

On first launch the app shows **Connect to your server**. Enter:

- **Server address**: the server's address with its port, such as `http://192.168.1.20:8765` or `https://cloudshelf.example.ts.net:8765`. If you leave out `http://`, the app adds `https://`, so type `http://` for a plain HTTP server.
- **Access token**: the `token` from `config.json`.

![The first-run setup screen with the server address and access token fields](docs/media/setup-first-run.png)

Press **Save**. The app asks the server for its libraries with the token before it saves anything. It shows an error and keeps the screen open when something is wrong (see [Troubleshooting](#troubleshooting)). On success it restarts and loads your shelf.

To change the server later, open **More** in the bottom bar and tap **Server**.

### Android TV and Google TV

The same app runs on Android TV and Google TV boxes and shows up on their home screens. Install it with `adb` over the network (turn on Wireless debugging in the box's developer options). For games, install RetroArch from the Play Store: its Play version includes the cores. Google TV has no folder picker, so the app keeps downloaded games in its own storage instead of asking for a folder. For the same reason it can't reach RetroArch's save folder, so on a TV box game saves stay on the box and are not backed up to the server.

## Reach it away from home

Keep CloudShelf on a private network. It has a single token and no accounts, so don't put it on the open internet.

### Tailscale

[Tailscale](https://tailscale.com) puts your phone, laptop and server on one private network. Install it on each device and sign in to the same account. Then set the server's `bind` to `0.0.0.0:8765` (or its Tailscale address, `100.x.y.z:8765`) and use `http://100.x.y.z:8765` in the apps. Reading, music, video and downloads work over this plain HTTP address. Cloud sync does not (see below).

For HTTPS, turn on HTTPS certificates in the Tailscale admin console, get a certificate for the server's name, and give it to CloudShelf:

```sh
mkdir -p ~/CloudShelf/tls && chmod 700 ~/CloudShelf/tls
tailscale cert --cert-file ~/CloudShelf/tls/cert.pem --key-file ~/CloudShelf/tls/key.pem server.your-tailnet.ts.net
chmod 600 ~/CloudShelf/tls/key.pem
```

```json
"tls": {"certificateFile": "~/CloudShelf/tls/cert.pem", "privateKeyFile": "~/CloudShelf/tls/key.pem"},
```

Restart the server and use `https://server.your-tailnet.ts.net:8765` in the apps. The key and its folder must be readable only by you, or the server won't start. Tailscale certificates last 90 days: run `tailscale cert` again before then and restart the server, which refuses to start with an expired certificate.

### Cloud sync needs HTTPS

Cloud sync carries reading places, notebooks, playback progress and game saves between devices. It needs two things:

1. A `saveSync` block in `config.json`. Its folder must be outside your libraries, the database and the transcode cache:

   ```json
   "saveSync": {"directory": "~/CloudShelf/sync"},
   ```

2. HTTPS on the server itself. The server accepts sync requests only on a real TLS connection to CloudShelf, through the `tls` block above. It does not trust `X-Forwarded-Proto` from a proxy. The Android app also shows Cloud sync as **Unavailable** unless its server address starts with `https://`.

(`"verifiedTailnet": true` in `saveSync` lets the server accept sync over plain HTTP when it is bound directly to a Tailscale IP. The Android and browser clients still need HTTPS, so it is mainly for testing.)

### A reverse proxy with Caddy

Use [Caddy](https://caddyserver.com) when you want a normal HTTPS name, for example on your home network or a VPN. Caddy gets the public certificate. Because sync and admin sign-in need TLS all the way to CloudShelf, give CloudShelf its own certificate too. A self-signed one is fine for the hop from Caddy:

```sh
mkdir -p ~/CloudShelf/tls && chmod 700 ~/CloudShelf/tls
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=cloudshelf" -keyout ~/CloudShelf/tls/key.pem -out ~/CloudShelf/tls/cert.pem
chmod 600 ~/CloudShelf/tls/key.pem
```

Add the `tls` block from the Tailscale section to `config.json`, keep `"bind": "127.0.0.1:8765"`, and restart. Then the `Caddyfile`:

```
cloudshelf.example.com {
	reverse_proxy https://127.0.0.1:8765 {
		header_up Host {hostport}
		transport http {
			tls_insecure_skip_verify
		}
	}
}
```

`header_up Host {hostport}` passes on the name the browser used: Caddy would otherwise send `127.0.0.1:8765` to an HTTPS upstream, and admin sign-in would fail. `tls_insecure_skip_verify` only skips the check of CloudShelf's self-signed certificate on the loopback hop. The apps then use `https://cloudshelf.example.com`.

If Caddy forwards plain HTTP to CloudShelf instead (`reverse_proxy 127.0.0.1:8765`), reading and playback still work. But cloud sync answers 403, and admin sign-in fails with "same-origin login required", because CloudShelf sees an HTTP request for an HTTPS page. `tailscale serve` behaves the same way.

## Updating

Back up first (next section). The server updates its database by itself when it starts.

From source:

```sh
cd cloudshelf
git pull
go build -o cloudshelf ./cmd/cloudshelf
```

Then stop the server and start it again.

With Docker:

```sh
cd cloudshelf
git pull
docker compose up -d --build
```

Build the apps from the same commit too, so they match the server.

## Backup

Your media folders are yours: CloudShelf only reads them, so back them up as you do now, with their sidecar files. CloudShelf's own state is small:

| What | Where (this guide's layout) | Why it matters |
|---|---|---|
| Config | `~/CloudShelf/config.json` (Docker: `~/CloudShelf/config/`) | Libraries, token, paths |
| Admin password | `adminPasswordFile` | Admin sign-in |
| Catalog database | `catalog.db`, with `catalog.db-wal` and `catalog.db-shm`, in `~/CloudShelf/data/` | Item IDs, notebooks, music favourites and playlists, watch state, notes and highlights, activity |
| Files next to the database | `assets/notebook-covers/`, `narrations/`, `illustrations/`, `text-layers/` in the same folder | Notebook covers and extras you added |
| Sync store | `saveSync.directory`, holding `sync.db` | Reading places and game saves from cloud sync |
| Certificates | the `tls` files | HTTPS |

You can skip the caches: `transcodeCache` (`data/cache/video`), `data/cache/comic-pages` and `data/pdf-documents`. The server makes them again.

The database runs in WAL mode, so copy it while the server is stopped. Stop the server, then:

```sh
tar -czf cloudshelf-state-$(date +%F).tar.gz --exclude=CloudShelf/data/cache -C ~ CloudShelf/config.json CloudShelf/data
```

Add `CloudShelf/sync` and `CloudShelf/tls` if you use them. With Docker, stop with `docker compose stop` and back up `CloudShelf/config` and `CloudShelf/data` instead. To restore, stop the server, unpack the archive in your home folder, and start it.

## Troubleshooting

**The build says `go.mod requires go >= 1.24.0`.** Your Go is older than 1.24. Install a newer one from [go.dev/dl](https://go.dev/dl/), or use the Docker install. The official `golang` Docker images set `GOTOOLCHAIN=local`, so they don't download a newer Go for you: use `golang:1.24` or later.

**The server stops with `admin password file must be a regular file readable only by its owner`.** Run `chmod 600` on the password file. The password must also be 12 to 1024 characters with no spaces. In Docker, the file must also belong to the container's user (see step 4 of the Docker install).

**The server stops with `scanned library "..." requires a path`, `invalid library type`, or `popplerDir must name a directory`.** A field in `config.json` is wrong. Check it against [Point it at your folders](#point-it-at-your-folders). The message names the field.

**The server stops with `ffprobePath is required when ffmpegPath is configured`, `ffmpegPath must be an absolute path` or `transcodeCache must be an absolute path when ffmpegPath is configured`.** Set both `ffmpegPath` and `ffprobePath` to full paths from `command -v ffmpeg ffprobe`, and set `transcodeCache` to a folder outside your libraries.

**A video says "This format requires FFmpeg HLS, but the server does not offer it."** The browser can't play this file directly (MKV, for example), and the server has no FFmpeg. Set `ffmpegPath`, `ffprobePath` and `transcodeCache` and restart. The admin page shows "HLS: ready" when it works. MP4 and WebM play without FFmpeg.

**PDF search or the PDF text view doesn't work.** The server needs poppler's `pdftotext`. Install `poppler` (macOS) or `poppler-utils` (Debian, Ubuntu) and restart. Without it, the PDF document routes answer 503 and `pdf-documents` is missing from `/api/v1/capabilities`. The PDF still downloads and shows its pages in the apps. A PDF also needs real text, about 200 words or more: a scan without OCR has no text layer, and the server says `this PDF has no text layer`.

**The Android app says "The server didn't accept this access token."** The token doesn't match `token` in `config.json`. Copy it again, with no spaces before or after. Older app builds saved a wrong token without checking it. If your shelf stays empty, open **More**, then **Server**, and enter the token again.

**The Android app says "Couldn't reach ...".** The address is wrong or the server can't be reached from the phone. Check that:

- the address has the right scheme: the app adds `https://` when you leave it out, so a plain HTTP server needs `http://`,
- the server listens on more than `127.0.0.1` (`bind` is `0.0.0.0:8765` or a LAN or Tailscale address, and the Docker port isn't `127.0.0.1:8765:8765`),
- the phone is on the same network or Tailscale is on,
- `curl http://<address>:8765/healthz` works from another computer.

**"The server at ... answered with HTTP 404."** The address points at something other than CloudShelf, or has a path after the port. Use only the scheme, host and port.

**Cloud sync shows Unavailable.** The app's server address is plain HTTP. Cloud sync needs an `https://` address, a `tls` block on the server, and a `saveSync` block. See [Cloud sync needs HTTPS](#cloud-sync-needs-https).

**Admin sign-in says "same-origin login required".** The browser's page address and the server's own scheme or host differ. This happens behind a proxy that forwards plain HTTP. Open the admin page at the server's own address, or use the [Caddy setup](#a-reverse-proxy-with-caddy) with TLS to CloudShelf.

**The Mac app doesn't build because of signing, or asks for a team.** It doesn't need one: `macos/Signing.xcconfig` signs ad hoc. If you made `macos/Local.xcconfig`, it must name a team whose Apple Development certificate is in your keychain. Delete the file to go back to ad hoc. Ad hoc builds work fully except the widget's Recent shelf, which needs your team's App Group.

**A book has no cover.** The server doesn't take covers out of EPUB files. Save the cover as `<book file name>.cover.jpg` beside the book (for `book.epub`, that is `book.epub.cover.jpg`), and the spine as `book.epub.spine.jpg`. They show after the next scan.

**New files don't show up.** Wait for the next scan (`scanIntervalMinutes`), or press Scan on the admin page. Check that the extension is in the list for that library's type, and that the file is inside the library folder, not linked from outside it.
