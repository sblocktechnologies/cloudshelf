# CloudShelf API v1

All JSON responses use `apiVersion: "cloudshelf/v1"`. IDs are stable SHA-256-derived identifiers and must be treated as opaque.

## Discovery

### `GET /api/v1/capabilities`

Reports the server and catalog schema versions, supported feature identifiers, and file roles. Clients should check capabilities instead of inferring support from a server version. Capabilities that depend on optional tools appear only when the server has them: `video-hls-transcode` (FFmpeg) and `pdf-documents` (poppler).

### `GET /api/v1/libraries`

Returns configured library IDs, names, and media types. Server filesystem paths are not exposed.

### `GET /api/v1/libraries/{libraryID}/items`

Returns the complete current catalog, revision, common metadata, media metadata, artwork links, and physical files. Supports `If-None-Match`.

Each item has a `files` array. A file includes a stable ID, role, order, relative path, media type, size, modification time, SHA-256, ETag, and content URL. Current roles are:

- `primary`: the file opened by a reader, player, or emulator
- `disc-data`: data referenced by a primary game descriptor such as a CUE
- `subtitle`: timed text associated with video
- `supplemental`: optional sidecars or supporting content
- `narration`: detached audiobook audio for a book revision

Media-specific fields remain separated beneath `media`:

- `media.game` contains `platformId`, `platformName`, content language, and structured launch metadata. Existing supported systems, including Nintendo DS and Super Famicom, use launch type `retroarch` with an optional `suggestedCore`. PlayStation 2 ISO items use platform ID `ps2`, platform name `PlayStation 2`, and launch type `play` without a RetroArch core. `contentFileId` identifies the file passed to either launcher. A grouped CUE/BIN game is one item whose primary file is the CUE and whose ordered supporting files use the `disc-data` role.
- `media.comic` contains series/issue/volume identity, publisher, year, page count, reading direction, content language, and genres. CBZ values are read from `ComicInfo.xml`; an adjacent JSON sidecar can override them.
- `media.book` contains author, series position, publisher, publication date, language, ISBN/identifier, and genres. EPUB values are read from its OPF package; an adjacent JSON sidecar can override them.
- `media.music` contains `artist`, `artistSort`, stable `artistId`, `album`, `albumSort`, stable `albumId`, `albumArtist`, track and disc numbers and totals, year/date, genres, duration in seconds when the container can provide it, and codec. Music tags are read with a pure Go parser. Adjacent JSON sidecars may override title, artist, album artist, album, sort names, numbering, year/date, and genres. Group IDs are deterministic from the effective album artist and album values. Two optional objects describe playback helpers: `loudness` (capability `music-loudness`) and `lyrics` (capability `music-lyrics`), both documented under [Music loudness and lyrics](#music-loudness-and-lyrics).
- `media.anime` contains `kind` (`episode`, `special`, or `movie`), deterministic `seriesId` and `seasonId`, series, season and episode ordering, year/provider identity, duration, container, and separate `videoStreams`, `audioStreams`, and `subtitleStreams`. Stream entries include codec, dimensions, language, title, and default/forced dispositions as applicable. The primary video uses the `primary` file role. Conservatively matched external subtitles use `subtitle`.
- `media.notebook` contains cover, binding, physical page size, paper ruling, line spacing, current page count, notebook revision, and update time. Notebook items are authored in SQLite and intentionally have an empty `files` array. An optional managed cover is published through the normal `assets.cover` role.

Book libraries accept EPUB and PDF files. Music libraries accept MP3, FLAC, M4A, AAC, Ogg Vorbis, Opus, WAV, AIF, and AIFF files. Files whose names start with `._` are ignored so AppleDouble resource forks copied to Windows storage never become tracks. Comic, book, and music DTOs intentionally remain distinct even where their collection presentation is shared.

Artwork and physical presentation are catalog data, not client policy. `assets` can publish `cover`, `spine`, `back`, `wrap`, `top`, `bottom`, `disc`, `booklet`, and other named roles. A scraper or user can supply adjacent `<media-file>.<role>.png|jpg|webp` sidecars. Music also accepts conventional album-directory names such as `spine.jpg`, `back.jpg`, and `wrap.jpg`; anime accepts series-directory artwork names.

An optional top-level `package` object specifies the physical object used to present those assets. It contains `format`, `widthMm`, `heightMm`, `depthMm`, `material`, optional region and provenance, and optional normalized `front`, `spine`, and `back` panel bounds. Per-item metadata is read from `<media-file>.package.json`. Music can use album-directory `package.json`, and anime can use series-directory `package.json`. CloudShelf projects supplied artwork onto the declared object without adding edition, custom-build, digital, or retail labels. Missing metadata uses a format estimate and does not change the media payload or launch behavior.

An optional top-level `addedAt` (capability `item-added-at`) is an RFC 3339 UTC time for when the item first entered the catalog. A rescan, a metadata edit, or a replaced file with the same relative path keeps the original value; a renamed or moved file is a new item. Items found by a library's first scan use their primary file's modification time, so an imported collection keeps its order instead of sharing one import moment. Items cataloged before database schema 9 were backfilled the same way. Notebooks use their creation time. Clients sort Recently Added shelves by this field, falling back to the primary file `mtime` on servers without the capability.

The legacy top-level `fileUrl`, `size`, `sha256`, and related fields remain aliases for the primary file during the v1 transition. New clients should use `files`.

### `GET /api/v1/items/{itemID}`

Returns one canonical item.

## Content

### `GET|HEAD /api/v1/items/{itemID}/files/{fileID}/content`

Streams one physical file with byte-range and conditional request support. Music and video clients use this canonical URL directly, including for seek requests. MKV is served as `video/x-matroska`; MP4/M4V as `video/mp4`; and WebM as `video/webm`.

### `GET|HEAD /api/v1/items/{itemID}/file`

Compatibility alias that streams the item's primary file.

### `GET /api/v1/items/{itemID}/pages`

For CBZ comics, returns ordered page descriptors.

### `GET|HEAD /api/v1/items/{itemID}/pages/{pageNumber}`

Streams one CBZ page without requiring the client to download or unpack the complete archive. With `maxEdge=N` (512 to 4096, rounded up to a multiple of 256) and FFmpeg configured, it returns a cached JPEG no larger than N pixels on its longer side instead, typically 15 to 20 times smaller than a scanned PNG, with its own ETag; the original remains the default and the fallback if conversion fails. Derivatives are stored beside the transcode cache in `comic-pages/{documentSha256}/`.

### `GET|HEAD /api/v1/items/{itemID}/assets/{role}/{index}`

Returns a catalog artwork asset. Use the complete URL from `assets`, including its `artworkRevision` query parameter. The token changes when the image source changes. It is not a game or book download checksum. The catalog revision includes these URLs.

Versioned artwork responses use `Cache-Control: private, max-age=31536000, immutable`. A stale version returns `409`; the client must refresh the catalog. URLs without an artwork version remain available but require revalidation. The same contract applies to generated comic covers at `pages/0` and managed notebook covers. Authentication is unchanged. See [Android artwork caching](artwork-cache.md).

## Book narration

### `GET /api/v1/items/{itemID}/narration`

Returns a detached narration manifest for the current EPUB revision. `sourceSha256` must match the book's primary file. The response contains narrator and provenance metadata, one authenticated audio URL, and chapter timing data. Each chapter identifies its EPUB spine document with `href`. `wordStartsMs` and `wordEndsMs` map text-token ordinals to absolute audio time. `sentenceEnds` contains inclusive token ordinals for sentence-boundary metadata. The response supports `If-None-Match`.

The server stores narration packages under `data/narrations/{itemID}` and never modifies the source EPUB. Invalid packages, path traversal, revision mismatches, malformed timing arrays, and audio size mismatches are not published. Imported narration remains private and uses the normal bearer authentication policy.

### `GET|HEAD /api/v1/items/{itemID}/narration/audio`

Streams narration audio with byte-range and conditional request support. Its ETag is the narration audio SHA-256. Clients should send `If-Match` on seek requests so a changed recording cannot be combined with old timing data.

## Timed book illustrations

### `GET /api/v1/items/{itemID}/illustrations`

Returns an optional detached illustration manifest. The package is published only when `sourceSha256`, `audioSha256`, and `audioDurationMs` match the current book and narration package. Each image has a stable ID, SHA-256, media type, size, chapter index, absolute `timeMs`, alt text, and authenticated URL. Times must increase and remain within the recording. The response supports `If-None-Match`.

The server stores packages under `data/illustrations/{itemID}`. JPEG, PNG, and WebP assets remain separate from the EPUB and narration. Invalid identities, unsafe paths, unsupported media types, duplicate IDs or files, missing files, and size or timing violations cause the complete package to remain unpublished. Media maintainers can build and verify packages with `tools/book-illustrations.py`.

### `GET|HEAD /api/v1/items/{itemID}/illustrations/{imageID}`

Returns one authenticated illustration. The response supports conditional requests, and its ETag is the image SHA-256. Clients can use normal private image caching and prefetch the next timed image.

## Manga text layers

### `GET|HEAD /api/v1/items/{itemID}/text-layer`

Returns the comic's OCR text layer: per page, the text boxes in original page pixels with tokens, furigana segments, and glosses, as generated by `tools/manga-text-layer.py` into `data/text-layers/{documentSha256}.json`. The response carries an `ETag` and honours `If-None-Match`. Only `comic` items have layers; a missing, mismatched, or malformed layer answers 404. See [manga text layers](design/manga-text-layer.md).

## PDF documents

A PDF in a `book` or `comic` library has three derived resources, made on first request by poppler and cached per file SHA-256. The capability `pdf-documents` is advertised when the server found `pdftotext`. Without it these routes answer 503 with an error message. Other items answer 404. All three carry an `ETag` and honour `If-None-Match`. See [reading](reading.md) for how they are built and used.

### `GET|HEAD /api/v1/items/{itemID}/document`

The summary:

```json
{"version": 1, "documentSha256": "…", "pageCount": 307, "unitsPerPoint": 10,
 "pageSizes": [[4320, 6480]],
 "outline": [{"title": "Chapter 1", "page": 22, "level": 1}],
 "text": {"available": true, "words": 89386, "pages": 298, "edition": true}}
```

`pageSizes` has one `[width, height]` per page in tenths of a PDF point. `outline` entries have a zero-based `page` and a `level` that is 0 at the top. `text.available` is false for a scan; then the next two routes answer 404. `text.edition` says whether the text reads well reflowed: it is false for a scan and for a designed book (several pictures on a quarter or more of its text pages), and then the text edition route answers 404 while the text layer is still served.

### `GET|HEAD /api/v1/items/{itemID}/document/text`

The text layer, gzipped when the client accepts it. Per page: `index`, `width`, `height` and `lines[]`. Per line: `box` as `[left, top, right, bottom]`, `text` with single spaces between words, `words` as the left and right edge of each word in order, and `block`, the number of the paragraph the line belongs to on its page. Coordinates use the page's own units with the origin at the top left of the crop box.

### `GET|HEAD /api/v1/items/{itemID}/document/text-edition`

The text edition: a reflowable EPUB (`application/epub+zip`) rebuilt from the text layer, with byte range support. It holds `OEBPS/cloudshelf-pages.json`:

```json
{"version": 1, "documentSha256": "…", "pageCount": 307,
 "chapters": [{"href": "text/c0001.xhtml", "firstPage": 0, "lastPage": 1, "starts": [0, 0.41]}]}
```

`chapters` follow the spine. `starts` has one value per page from `firstPage` to `lastPage`: the share of the chapter's text before that page. Every page has its own start, and each page is also marked in the text by an empty `<span class="cs-pdf-page" id="page-N" data-page="N">` with a one-based `N`. The first request builds the file, which can take several seconds.

### Reading progress for PDFs

A PDF's progress record uses the item's kind (`book` or `comic`) and the PDF's SHA-256 as `content`. Its locator holds the zero-based PDF `page`, a `fraction` within the page from the page reader or 0 from the text reader, and `mode`: `PAGE`, `SCROLL`, `SPREAD` or `MANGA` from the page reader, `TEXT` from the text reader. A reader that sees `TEXT` keeps its own layout.

## Music loudness and lyrics

### `media.music.loudness`

Published at scan time when `ffmpegPath` is configured (capability `music-loudness`). The server runs `ffmpeg -af ebur128=peak=true -f null -` over each track to measure EBU R128 integrated loudness and true peak, and publishes gains against a **-18 LUFS** target:

```json
{"trackGainDb": 3.8, "trackPeakDbtp": -18.1, "albumGainDb": -5.03, "albumPeakDbtp": -1.0}
```

- `trackGainDb` is `-18 - integratedLUFS` for the track and `trackPeakDbtp` is its true peak in dBTP. Players add the gain to their playback volume and clamp so that `peak + gain` stays below 0 dBTP.
- `albumGainDb` and `albumPeakDbtp` cover every measured track with the same library and `albumId`. The album's integrated loudness is the power mean of the tracks' integrated loudness weighted by duration, `10 * log10(sum(d_i * 10^(L_i / 10)) / sum(d_i))`, with equal weights when any duration is unknown. This matches a whole-album measurement except that gating is applied per track. The album peak is the highest track peak. Both are omitted when no track in the album could be measured.
- Measurements are cached by file SHA-256 in memory and recovered from the previous catalog row after a restart, so a rescan measures only new or changed files. At most two ffmpeg processes run at once. A track ffmpeg cannot measure (ffmpeg not configured, silence, decode error) is published without `loudness` and logged once; the scan still succeeds. Values are rounded to 0.01 dB.

### `media.music.lyrics`

`{"kind":"synced"|"plain","source":"sidecar"|"embedded"}`, present when the track has lyrics (capability `music-lyrics`). A `<track basename>.lrc` file beside the track is preferred; otherwise the unsynchronized lyrics tag embedded in the file (ID3v2 `USLT`, Vorbis `LYRICS`, MP4 `©lyr`) is used. The summary is refreshed on every scan, so an edited or removed sidecar is picked up by the next rescan without re-reading the audio.

### `GET|HEAD /api/v1/items/{itemID}/lyrics`

Returns the lyric lines with the normal bearer authentication:

```json
{"apiVersion":"cloudshelf/v1","data":{"kind":"synced","source":"sidecar","lines":[{"timeMs":1234,"text":"..."}]}}
```

Both sources are parsed as LRC. Lines with `[mm:ss.xx]` tags (one to three fraction digits, `.` or `:` before the fraction, several tags on one line) make the result `synced`: one entry per tag, sorted by `timeMs`, with `[offset:±ms]` subtracted from the tag times as players do, and untagged text dropped. Without any time tag the result is `plain` and each non-empty line is returned without `timeMs`. Metadata tags such as `[ar:]`, `[ti:]`, and `[length:]` are ignored, and enhanced `<mm:ss.xx>` word timings are stripped. The file is read on each request, so an edited sidecar is served at once; the response carries an `ETag` and honours `If-None-Match`. Non-music items and tracks without lyrics answer 404. The sidecar must be a regular file inside the library of at most 1 MiB; at most 5,000 lines are returned.

## Video playback and single-user watch state

### `GET /api/v1/items/{itemID}/playback`

Returns the authenticated direct URL, source SHA-256 and media type, stream metadata, safe text subtitle tracks, and an HLS master URL when FFmpeg is configured. When the first video stream is H.264, or HEVC in 8-bit or 10-bit 4:2:0, up to 4K, it also returns `hlsAppleMasterUrl`. That profile copies the video (HEVC tagged `hvc1`) and copies AAC, AC-3 and E-AC-3 audio instead of re-encoding, for AVFoundation clients such as the Mac app. Other audio is converted to AAC. The Apple profile also publishes up to 16 embedded text subtitle tracks as WebVTT subtitle renditions. SRT and WebVTT are converted directly. ASS and SSA keep only dialogue, italics, line breaks and top placement; positioned, moving, karaoke and drawn typesetting events are dropped and duplicate layers merged, and the rendition name says "plain text". Bitmap subtitles are omitted. Browser text tracks keep the original-only policy for ASS. Direct Range playback remains canonical. HLS output is generated on demand into an atomic SHA-256 keyed cache with bounded concurrency, time, bytes, and age. The master playlist publishes up to 16 selectable audio renditions; compatible H.264 and AAC streams are remuxed while incompatible streams use the H.264/AAC profile. A missing FFmpeg configuration is reported clearly and does not disable direct playback.

### `GET|HEAD /api/v1/video/hls/{itemID}/{fileSha256}/{name}` and `.../{fileSha256}/apple/{name}`

The `apple` path serves the copy profile described above under its own cache key. Both profiles share the same names, limits, authentication and revision checks.

Publishes authenticated `master.m3u8`, media playlists, initialization, and media segments. Output is served while it is generated: the master playlist immediately, media playlists as growing EVENT playlists (`Cache-Control: no-store`, a fixed EXT-X-TARGETDURATION, EXT-X-ENDLIST when complete), and a segment only once its playlist lists it. A request for a segment not yet listed waits up to 60 seconds. Clients should seek to their start or resume position once the stream is ready, because players begin growing playlists near the newest segment. The SHA-256 must match the current primary file. Stale revisions return `409`. FFmpeg receives a fixed argument vector without shell interpolation. Sources are never modified.

### `GET /api/v1/video/subtitles/{itemID}/{fileID}.vtt`

Returns external WebVTT unchanged or converts a bounded, matched SRT subtitle to WebVTT. It also exposes supported embedded text streams as explicit plain-text WebVTT compatibility tracks through bounded FFmpeg conversion. Bitmap subtitles are omitted.

### `GET /api/v1/video/state`

Returns current progress rows, recent history, and favorite series IDs. History is newest first and bounded to 500 items.

### `PUT|DELETE /api/v1/video/progress/{itemID}`

PUT accepts `fileSha256`, finite nonnegative `positionSeconds`, bounded positive `durationSeconds`, `completed`, and optional prior `revision`. The item must be current `anime` video and SHA-256 must match. The server owns `updatedAt` and increments `revision`; stale revision writes return `409`. An identical retry is idempotent. DELETE clears progress only.

### `PUT|DELETE /api/v1/video/favorites/{seriesID}`

Adds or removes an optional series favorite. Addition validates that the deterministic series ID exists in the current catalog. Deletion is idempotent.

## Single-user music state

Music state routes use the same optional bearer authentication as catalog routes. The private server has one shared state and no account identifier. Referenced IDs must be current items whose type is `music`.

### `GET /api/v1/music/state`

Returns `favorites` as track IDs, `playlists` in creation order, and `history` newest first. Each playlist has a stable opaque `id`, `name`, ordered `trackIds`, `createdAt`, and `updatedAt`. History is bounded to the latest 500 playback starts.

### `PUT|DELETE /api/v1/music/favorites/{trackID}`

Adds or removes a favorite. Adding a missing or non-music item is rejected. Removal is idempotent.

### `POST /api/v1/music/playlists`

Creates a playlist from `{"name":"Name"}` and returns it. Names contain 1 to 100 characters after trimming. A server stores at most 100 playlists.

### `PUT|DELETE /api/v1/music/playlists/{playlistID}`

Renames from `{"name":"Name"}` or deletes the playlist. Deletion cascades only to playlist membership and never deletes a catalog item or source file.

### `PUT /api/v1/music/playlists/{playlistID}/tracks`

Atomically replaces playlist membership and order from `{"trackIds":["id-1","id-2"]}`. IDs must be unique current music tracks. A playlist contains at most 1,000 tracks.

### `POST|DELETE /api/v1/music/history`

POST records a playback start from `{"trackId":"id"}`. Clients should call this only after playback actually starts. DELETE clears history. When a catalog track disappears, foreign-key cascades safely remove its favorite, playlist membership, and history references without deleting the playlist.

## Activity sessions

Activity routes use the same optional bearer authentication as the catalog API. The server stores one private activity history for all synced devices. Sessions remain independent from bookmarks, watch progress, music history, and game saves.

### `GET /api/v1/activity/sessions`

Returns every current session and deletion tombstone, ordered by start time. Clients keep tombstones so an offline device cannot restore a deleted session. A session contains:

- stable `id` and catalog `itemId`
- retained `itemTitle` and optional `itemCoverUrl` snapshots
- `kind`: `read`, `play`, `watch`, `listen`, or `create`
- RFC 3339 `startedAt` and `endedAt`
- the start-time `timezoneOffsetMinutes`
- authoritative `activeSeconds`
- `source`: `automatic`, `manual`, or `timer`
- private `deviceId` and optional `note`
- server-owned `createdAt`, `updatedAt`, and `revision`
- optional `deletedAt`

Historical sessions do not have a foreign key to the current catalog. Removing an edition therefore does not remove its activity history.

### `PUT /api/v1/activity/sessions/{sessionID}`

Creates or replaces one session. A new session sends revision `0`. An update sends the last server revision. The server increments the revision and returns the canonical row. A stale update returns `409`. An identical retry is idempotent. Deletion is an update with `deletedAt`, not a destructive row removal.

IDs, text, timestamps, offsets, sources, kinds, and durations are bounded. Active duration must be at least one minute, cannot exceed 24 hours, and cannot exceed the session's wall-clock span by more than clock rounding.

## Book annotations

Capability `book-annotations`. Highlights and notes are anchored to word ordinals from the shared reader engine (`clients/reader/cloudshelf-reader.js`, `installWordMarkup`), the same numbering narration timings use, so every client paints the same words. Annotations have no foreign key to the catalog; removing an edition keeps them.

### `GET /api/v1/books/{itemID}/annotations`

Returns every annotation for the book, including deletion tombstones, ordered by chapter and first word. Clients keep tombstones so an offline device cannot restore a deleted annotation.

### `PUT /api/v1/books/{itemID}/annotations/{annotationID}`

Creates or replaces one annotation; deletion is a PUT with `deletedAt`. Fields:

- `id` (16 to 64 of `A-Z a-z 0-9 _ -`, matching the route) and `itemId` (matching the route)
- `contentSha256`: lowercase SHA-256 of the EPUB file the anchor belongs to; ordinals are only valid for that exact edition
- `chapterHref`: the spine document's path inside the EPUB archive, for example `OEBPS/Text/ch01.xhtml` (relative, no `..`)
- `startToken`, `endToken`: inclusive word ordinals within that document, at most 20,000 words apart
- `quote`: the selected words as text, at most 4,000 characters, shown when the anchor cannot be placed
- `color`: `yellow`, `green`, `blue`, `pink`, or `underline`
- optional `note` (at most 10,000 characters), `deviceId`, optional RFC 3339 `deletedAt`
- `revision`: 0 for a new annotation, otherwise the last server revision

The server owns `createdAt`, `updatedAt`, and `revision`. A stale revision returns `409`; an identical retry returns the stored row. Unknown fields are rejected.

## Notebook ink

Notebook ink routes use the same optional bearer authentication as the catalog API.

### `GET /api/v1/notebooks/{notebookID}/pages/{pageIndex}`

Returns `notebookId`, zero-based `pageIndex`, `revision`, `updatedAt`, and the full `ink` document. The response ETag identifies that page revision and supports `If-None-Match`.

### `POST /api/v1/notebooks/{notebookID}/pages`

Appends one blank page and returns its index and initial revision. Notebooks are limited to 2,000 pages.

### `PUT /api/v1/notebooks/{notebookID}/pages/{pageIndex}`

Replaces the full ink document. Send the ETag from the latest GET or PUT in `If-Match`. A stale ETag returns `412 Precondition Failed`; a missing header returns `428 Precondition Required`. The JSON body is limited to 4 MiB and has this shape:

```json
{
  "strokes": [
    {
      "id": "stroke-opaque-id",
      "tool": "pen",
      "color": "#18332A",
      "width": 1.5,
      "points": [{"x": 12.4, "y": 31.8, "pressure": 0.65}]
    }
  ]
}
```

`tool` is `pen`, `highlighter`, or `eraser`. Colors are six or eight digit hex values. Point coordinates use page-space millimetres and must fall within the notebook dimensions. Width, pressure, stroke count, point count, page index, and payload size are bounded. Unknown JSON fields and non-finite numbers are rejected.

### `GET /api/v1/notebooks/{notebookID}/cover`

Returns the optional managed JPEG or PNG cover image. Notebook items link this route through `assets.cover`.

## Artwork roles

Music scans publish album-folder images named `cover`, `folder`, or `front` through `assets.cover`. They also publish `spine` or `album spine`, `back`, `back cover`, or `rear`, `booklet` or `liner notes`, and `disc`, `cd`, or `medium` through matching artwork roles. Artist-folder images named `poster`, `artist`, or `artist poster` use `assets.background`. Supported image suffixes are JPEG, PNG, and WebP. Embedded tag artwork is exposed through the same authenticated item asset route and is decoded on request without altering or writing beside the source file.

Canonical artwork keys include `cover`, `spine`, `back`, `booklet`, `disc`, `background`, `logo`, `screenshot`, and `video`. Every role contains an ordered array of URLs. When a CBZ has no explicit cover sidecar, its first ordered page is exposed as the canonical cover so collection clients never need to invent a separate comic-cover API.

## Compatibility

### `GET /pegasus/v1/manifest.json`

Pegasus collection manifest generated from canonical game items and their `files`. This is an adapter, not a separate source of truth.

## Authentication

When `token` is configured, send `Authorization: Bearer <token>`. Authentication may be omitted when binding exclusively to a trusted Tailnet address. The `/music/` and `/video/` applications keep a manually supplied token in tab-scoped session storage and its service worker adds the header to same-origin catalog, artwork, and range-stream requests. The `/music/` worker also keeps the last catalog and music-state responses, and, when the player's "Offline favorites" toggle is on, the favorite tracks' audio, covers, and lyrics (at most 200 tracks) in Cache Storage; these are served only when the network request fails, with byte ranges sliced from the cached file. The player applies `media.music.loudness` through a Web Audio gain node (album gain when the queue is one album, limited to -1 dBTP) and shows `media.music.lyrics` through the lyrics route.

## Browser administration

`/admin/` is an embedded plain HTML, CSS, and JavaScript application. It manages scanned library configuration, manual scans, authored notebooks, and notebook covers through `/admin/api/`. This browser API is intentionally not an Android API contract.

Admin login is configured with `adminPasswordFile`, which points to an external owner-only password file. Successful login sets an expiring `HttpOnly`, `SameSite=Strict` cookie. The cookie is also `Secure` over TLS. Mutations require an exact same-origin `Origin` and the session CSRF token in `X-CSRF-Token`. Login is throttled. Credentials are not stored in browser storage and the bearer token is never sent to the admin application.

Deleting a scanned library removes its CloudShelf catalog and configuration records only. Source directories and media files are never deleted. Deleting notebooks or notebook libraries also removes their SQLite ink records and managed uploaded covers.
