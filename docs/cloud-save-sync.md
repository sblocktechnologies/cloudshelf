# Cloud save sync protocol

The server protocol, direct HTTPS listener, Android transport, and media progress adapters are implemented and tested. The browser progress queue and adapters are also implemented. Android has retained game-slot history and launch guards. RetroArch games are bound to their save folders automatically on Play and capture another immutable generation when RetroArch leaves the foreground. Read-only installed-core verification uses RetroArch's document provider. A real Android picker test verifies access across separate app identities and safe refusal after permission removal. Mapped restore, recovery, undo, verified downloads, and explicit game-head choices are connected. Disposable tests now cover these storage paths through the real system provider and a Go TLS server. The remaining local media/source-revision and Continue checks are complete.

## Current status: approved and deployed, 8 September 2026

The independent [operator PASS](review/restore-chain-r1-20260908/operator-final.md) closes the production review gate for `e4f4f02`. Fresh operator checks passed 189 JVM tests and six affected instrumentation tests. The server has since moved from Windows to a Mac, with sync history preserved. The approved APK runs on a foldable test phone with an HTTPS server profile, and startup and catalog refresh passed.

Older candidate and operator-test requirements below are historical, not current blockers. No further independent review is required for that historical production candidate. Server synchronization remains user-configurable. As of the 29 September incident fix, however, Android does not launch an unbound RetroArch game. As of 30 September, Play creates that binding itself. The first Play on the phone opens Android's folder picker on the RetroArch folder for a one-time grant. After that, Play on any unbound game resolves the launch core's state and save subfolders, uses the suggested basenames, takes a stable capture, and launches, with no dialog or confirmation. This default binding is sealed by the stable capture and does not claim a normal content close. If it cannot be completed, for example because the core's folder name does not match or a save file is unmapped, the game does not launch and the error points to **Saves** on the game page. Manual per-folder and basename controls remain there under **Advanced**. Play from the shelf uses the same path as Play on the game page, including the one-time folder grant and the Usage Access check. A stable local capture is retained before a new launch and after RetroArch leaves the foreground; existing immutable versions are never pruned automatically. Binding fully re-reads the downloaded game package, while later launches compare its already-verified catalog identity so a large ROM is not rehashed on the launch path. A completed stable end-of-session capture is also the protected pre-launch generation for the next tracked launch, so CloudShelf can reuse its verified hashes instead of rereading every SAF file. If Usage Access shows that RetroArch was launched directly afterward, or no trusted end-of-session capture exists, CloudShelf performs a fresh pre-launch capture. Immediate close-and-reopen captures query each granted SAF folder directly, reuse one provider snapshot per verification pass, and read each source only for the initial copy and final stability check. Replay into the durable cloud outbox runs in background work after handoff. A successful stable background capture seals that play session, including when Android or the user kills the RetroArch process, so another launch does not require manual close confirmation. If the capture itself fails, CloudShelf keeps the safety gate in place. Unknown historical producer identities remain unknown.

Physical-device checks must not use Gradle's `connectedDebugAndroidTest` task against the installed debug package: the task uninstalls the target package and its private data after execution. Build the test APK, preserve private data when required, install only the test APK manually, and invoke the selected instrumentation class directly. Disposable production-sync smoke tests require an explicit argument because their immutable records remain on the server.

See the [candidate, usage, and acceptance checklist](review/cloud-save-sync-stage8/README.md), the [stage 7 disposable restore milestone](review/cloud-save-sync-stage7/README.md), the [core-access and emulator blocker fixes](review/cloud-save-sync-blockers-20260908/README.md), the [stage 5 HTTPS listener](review/cloud-save-sync-stage5/README.md), [stage 4 capture checkpoint](review/cloud-save-sync-stage4/README.md), [stage 3 browser and phone evidence](review/cloud-save-sync-stage3/README.md), the [stage 2 implementation and evidence](review/cloud-save-sync-stage2/README.md), the [stage 1 foundation](review/cloud-save-sync-stage1/README.md), and the [phone probe](review/cloud-save-sync-probe/README.md).

## Enablement and private storage

`saveSync` is optional. Without it, existing server behavior is unchanged and sync routes return 503.

Configuration fields:

| Field | Rule |
| --- | --- |
| `directory` | Absolute private path outside all catalog and transcode roots, separate from the catalog database |
| `maxBytes` | Logical blob bytes plus manifest body bytes, default 4 GiB |
| `maxBlobBytes` | Default 64 MiB, maximum 128 MiB |
| `maxRecords` | Default 100,000 immutable records |
| `verifiedTailnet` | Default false. Operator assertion that the service is bound directly to a verified Tailscale IP |
| `windowsAclVerified` | Required on Windows after the operator applies and audits an owner/service-account/admin-only ACL |

A nonempty server bearer token is required. Keep it in the existing permission-restricted external configuration. Do not copy it into review files, command output, or URLs.

The implementation stores both blobs and manifests in `directory/sync.db`, with SQLite WAL and `synchronous=FULL`. Back up this database with SQLite's backup mechanism, or stop the service and make a consistent database/WAL backup. Do not copy a live main database file alone. The initial stage did not change deployment configuration. The current Windows deployment uses stopped-service private backups as recorded in the deployment report; no recurring backup job was added.

The logical quota is not a filesystem reservation. SQLite indexes, WAL, and filesystem overhead need extra disk space. Disk-full errors return failure and retain the previous committed save. There is no automatic cleanup API. Uploaded blobs that were not published still consume quota. Storage pressure needs a user decision, not silent deletion of slots or versions.

## Authentication and transport

All sync routes require `Authorization: Bearer TOKEN`, including blob and thumbnail reads. Query tokens and forwarded scheme headers are not accepted. Responses use `Cache-Control: no-store` and `X-Content-Type-Options: nosniff`.

Requests must have a real TLS connection, or use the explicitly verified direct Tailnet listener with a Tailnet source address. An HTTPS reverse proxy that forwards plaintext is not automatically trusted. The optional top-level `tls` block configures an in-process TLS 1.2/1.3 listener (TLS 1.2 permits only ECDHE AEAD suites for Android API 26 compatibility) with existing certificate and private-key files. Invalid TLS material stops startup without HTTP fallback. See the stage 5 guide for permission rules. Without this block, `Run` retains HTTP behavior. Do not set the Tailnet assertion for a public or wildcard listener. Android and browser sync clients currently require HTTPS.

At most two sync requests run concurrently. Request read/write deadlines are two minutes. Busy requests return 503 and must be retried with the same operation ID.

## Blob routes

- `PUT /api/v1/sync/blobs/{lowercase-sha256}`: fixed `Content-Length`, bounded opaque bytes. The server checks size and hash before committing. Repeating the same upload is safe.
- `GET /api/v1/sync/blobs/{lowercase-sha256}`: verified opaque bytes, with Range support. Thumbnails use this same authenticated route. No public image URL is created.

No archive extraction or client filesystem path is used. A blob cannot publish a manifest by itself.

## Immutable records

`POST /api/v1/sync/records` accepts strict JSON up to 256 KiB:

- `version`: 1.
- `operation`: durable client-generated unique ID.
- `itemId`, `content`, `kind`, `slot`, `device`.
- `baseRevision`: 0 for a new branch, or a known revision in this exact item/content/kind/slot stream.
- `resolves`: optional revisions selected during explicit conflict resolution.
- Game: `compatibility` and `files`.
- Book, comic, notebook, audio, or video: `locator`; `slot` must be `progress`. Book locators may include a bounded nonnegative `audioPositionMs` for detached narration resume, and a bounded nonnegative `offset`: the book's place as text (see Reading places below). Any progress locator may include a bounded nonnegative `readAt`: when the place was read (see Media Continue below).

Content identifiers are SHA-256 values. A game manifest records platform, disc identity, package/version, core/version/build, and architecture. The value `unknown` can be preserved as metadata, but is not verified restore compatibility.

Each file has a logical `mapping`, `role`, `sha256`, and `size`. Roles are `state`, `battery`, `memory-card`, `rtc`, and `thumbnail`. A thumbnail also has `stateSha256`, which must reference a state in the same record. The server checks every referenced blob before publication. Logical mappings reject traversal, absolute paths, backslashes, URI/drive prefixes, control characters, Windows device names, and case-insensitive duplicates. The Android adapter must also resolve them only through an opted-in SAF binding.

The client must submit a separate record for each distinct save slot. It must not bundle multiple distinct slots under `auto`. The capture result retains slot identities for this purpose. A background capture repeatedly hashes each source and publishes nothing if RetroArch changes a file during the read. No server setting removes previous versions.

The acknowledgment contains `revision`, `heads`, `needsAttention`, and server `created` time. The revision is assigned only after transaction commit. Concurrent writes with the same parent both survive. A new record removes only its explicitly referenced parents from the head set, not from stored history. Clocks do not choose a winner. A stale or unknown parent from another content revision or slot is rejected.

An exact operation retry returns its existing revision. Reusing an operation ID with different data returns 409. A conflict branch is a committed candidate, not a failed upload. Its status remains Needs attention until the user resolves the competing heads.

`GET /api/v1/sync/records?after=N` returns at most 100 records in revision order. Each includes its immutable canonical `manifest` JSON string, `manifestSha256`, a parsed `record`, and the current heads. Clients must verify the exact UTF-8 manifest string, then parse that verified string. They must not trust the duplicate parsed object instead. Advance the local cursor only after durable storage of each record.

## Full content identity

`GET /api/v1/sync/content/{itemId}` returns the catalog file set and its version-1 fingerprint. It includes every catalog file for the item, including CUE/BIN siblings. This endpoint reports catalog identity; the client must separately hash each local launch file and verify it against the catalog before using that identity for a save.

The hash input is binary, in order:

1. UTF-8 field `cloudshelf-content-v1`.
2. For each file sorted by ordinal, then relative path: role field, signed 32-bit ordinal, relative-path field, signed 64-bit size, lowercase SHA-256 field.

Each string field starts with a 32-bit big-endian UTF-8 byte length. Integer fields are big-endian. `ContentIdentity.kt` and the Go tests share a golden CUE/BIN vector.

A source rename, revision change, ROM hack, or changed sibling must not automatically share saves. Android capture re-reads the complete downloaded package and checks CUE references. Notebook geometry and media identities are handled by their progress adapters. A basename approval does not prove a historical game save's producer or core build.

## Media Continue and offline use

Enable sync for the selected server in Android, or use **Progress sync** in the browser. Browser tokens stay in the current tab. Android keeps each server profile fixed until app restart. Pausing sync retains checkpoints and queued writes.

Use **Saved progress** to review competing media positions. An explicit choice resolves only the reviewed heads. Backward page turns and seeks are retained. Audio Continue resumes a checkpoint; ordinary Play starts at zero. A rejected or changed remote audio source cannot publish a false zero position.

Ordinary progress (reading places, playback positions, notebook pages) follows one rule on Android and the Mac: **the place read last wins.** Every saved place carries `readAt` in its locator, the device's clock at the page turn in milliseconds since 1970. Between competing heads a device picks the latest `readAt`, and the higher revision between equal times. A place without a time (older builds, the browser) loses to any place with one. On Android a device on another head adopts the winner with a record that resolves the rest, so a forked stream heals without a review; the device already on the winner publishes nothing, and an adopted place keeps the time it was first read. A save still waiting to upload stays on its own device unless another device's place was read after it. Game saves keep their explicit review.

Before 2026-11-25 the rule was "the place that reached the server last wins", so a tablet that read offline and synced days later beat a newer place from the phone. The rule trusts device clocks: a device whose clock runs ahead wins until the others pass it.

A new Android device downloads the whole record history once. Each page of 100 writes only what a read can use: every game version, and the records that are still heads once the page ends. The journal then holds a `caught-up.json` marker. The book reader waits up to 4 seconds for a refresh before it resumes, and up to 20 seconds while that marker is missing, because a book opened before the first download ends would start over and fork its stream (2026-11-22, on a tablet).

A sync pass downloads, uploads, then downloads again, so a reader waiting on the pass hears of another device's place before this device's own queue goes up. A run of unsent places in one stream uploads as its last one, built on what the first would have built on; the skipped saves are then removed from the journal. Game versions, a save that already has a wire body (it may have reached the server) and a record that names its own base are always sent. Before this each page turn was its own request: a tablet came back with 162 queued, the upload took 28 seconds, and a book opened meanwhile started at page one and became the newest place (2026-11-25).

Coming back to the main screen runs a sync pass directly, as well as scheduling the worker. The worker alone is not enough: after a run of failures WorkManager delays it by up to five hours. Each save also replaces the one-time sync work (`REPLACE`), so a save is tried at once instead of waiting out that delay; under `KEEP` nothing uploaded while reading on a device that had been off the tailnet. One tablet had been off the tailnet for three days, so all its sync jobs were five hours out when it came back.

### Reading places

An EPUB place is the chapter (`page`), a `fraction` of that screen's page count, and `offset`: how many characters of the chapter come before the first one on the page, whitespace not counted (`pageStart` and `pageOfOffset` in `clients/reader/cloudshelf-reader.js`). Pages differ with the screen, font and fold, so the fraction alone lands another device up to a page or more away; the offset lands it on the page that holds the same words. A reader that opens at an offset keeps sending that offset until a page is turned, so opening a book on a second device never moves the first. Records without an offset (older builds, a page that starts with a picture, RSVP and narration saves) fall back to the fraction. PDFs keep their page number. Android and the Mac app both read and write the offset; on the Mac a relayout (window size, theme, text size) also keeps the words rather than the fraction.

A book reader that returns to the screen asks the server again. If another device has a newer place, it reopens there; otherwise its next page turn would save the old place over the newer one. A place this device has not uploaded yet stays.

Browser comic downloads are bound to the exact edition. Removing an offline comic does not remove progress history. Browser video offers explicit Continue or Start over. Direct video requests pin the catalog hash, and Android audio uses `If-Match`. Protected browser media requests retain same-origin authorization and reject redirects. Browser static fallback uses only the active worker's cache.

Storage errors are visible. Existing versions are not pruned to free space. Browser video files are not an offline download feature. Book and movie placeholders do not claim playback or progress support.

### Journal size (Android, 14 November 2026)

Reading and notebook positions are saved on one background thread (`ProgressSession.saveInBackground`), never on the main thread (music saves on its own checkpoint thread, and video inside `VideoStateRepository` on the IO dispatcher), and a newer position for the same item replaces one still waiting. After each sync, `SyncOutbox.compact()` removes progress operations once a newer one in the same stream is acknowledged, and downloaded progress records that are no longer a head. Game streams keep every version. Before this, the journal kept everything: on a test phone it reached 14,861 files and froze each page turn for 0.6 to 1.1 s; the first sync after the update brought it to 965.

## Mac client

The Mac app (`macos/`, see [macOS app](macos-app.md#game-saves)) publishes and reads the same game records for RetroArch games. It matches Android on the wire: content identity v1 of the catalog package, Android's suffix discovery and namespaced slot names, `saves/` and `states/` mappings relative to the core folder, one record per slot, blobs before the record, and the `unverified-import` placeholder for slots not produced during a tracked launch. Its own captures record `package` as the RetroArch bundle identifier, `packageVersion` as `executable-sha256:<hash>`, `core` as the core file name, `coreVersion` as `binary-sha256:<hash>`, `coreBuild` as the core hash, and `architecture` as `arm64-macos` or `x86_64-macos`.

Its base revision is the version its local bytes came from: its own last acknowledged upload in the slot, a version it restored, or the server version the player chose to keep their save over. A first upload with no such version uses 0 and starts a branch, as on Android.

It uses the same cross-device restore policy as Android (see Cross-device restore below). Before any write, the Mac re-reads every mapped file of the game, refuses if anything differs from what the player reviewed, and copies all of them to a retained backup. RetroArch must be closed.

## Restore boundary

The launcher uses a global hand-off guard and explicit tracked-session closure. The connected write/recovery workflow must:

- Require explicit normal-close confirmation for the current launch generation.
- Verify complete local content and installed package/core compatibility.
- Stage and hash-check all selected files.
- Protect mapped battery, RTC, and card data without silently selecting historical battery data for a state restore.
- Compare the entire local mapped file set immediately before each replacement. Check the target hash again through the same open regular-file descriptor before truncation.
- Stop source writes when the restore dialog loses focus. Check this before each 64 KiB write.
- Block every launch path while a restore journal needs recovery.
- Obtain new user review of current local hashes before recovery. Never use a timestamp to approve overwrite.

For installed-core verification, open **Saves > Advanced > Choose cores folder** on the game page. In Android's file picker, select the `cores` folder inside the RetroArch app used for this game. If the picker starts at Recent, open its location menu and select that RetroArch app. Do not select an exported core copy or a parent folder. CloudShelf retains only read permission. It hashes the exact launch core through RetroArch's own document provider and checks the installed APK set. It does not change a core, install a helper in RetroArch, use root, or use ADB at runtime. Missing or removed permission leaves compatibility unknown.

This access does not prove which core produced an imported historical save. Historical metadata must not be upgraded from unknown merely because the current core can be read. New app-tracked captures can record the observed identity.

Only the Android system external-storage provider supports restore. An explicit mapping can create a missing target. Recovery retains current and partial bytes before undo, and removes only journal-created targets. Recovery and completed-restore undo both use durable launch blocks. Each restore keeps its own journal, so successive restores can be undone in order.

Use the optional exact card-filename field for supported core-specific card files. A shared card can contain other games. Different card formats are not converted. A completed restore also protects against another game using the same mapped save path or shared card folder. Other games need separate approved mappings; shared-card reuse can require undo first. Recovery review can find protected bindings from a previous server profile.

Choose **Review or download this version** to verify retained blobs, review an exact local target, or queue an explicit server-head choice. A server-head choice copies that version's data and metadata; it is not a new producer observation and does not replace local saves. Its base revision identifies the source version. New competing writes remain visible. Local Continue uses existing RetroArch settings, not a guessed highest slot or a server restore.

## Cross-device restore

Approved 23 October 2026: in-game saves move both ways between the phone and the Mac, and save states move only between the same core and version. Both clients apply the same rule on an explicit choice, after the existing backup, journal and compare-before-replace steps.

- **Battery, memory card and clock files** restore from any device's version of the same game content identity and approved save basename, whatever produced it.
- **Save states and their screenshots** restore if the version came from the exact same build (every compatibility field equal and known except `coreBuild`), or from the same core release: same `platform`, same core name, and the same version label. The core name is `core` without its platform suffix, so `mgba_libretro_android.so` and `mgba_libretro.dylib` are both `mgba`. The version label is `coreBuild` when it starts with `libretro-versions:`.
- The restore screen names the device and core version a state came from and warns that a state from another device can still fail to load. A state without a label, or from another core or version, is refused with that reason; its in-game save can still be restored.
- The restore review and its protection record the restoring device's own identity, so later launches keep checking the local emulator.

`coreBuild` now carries the version label. Both clients compute it from the core binary the same way: every version-like printable string (runs of 4 to 64 bytes in 0x21 to 0x7E matching `v?(0|[1-9][0-9]*)\.[0-9]+([.+-][0-9A-Za-z]+)*`), sorted by byte value and joined with commas, for example `libretro-versions:0.11-212-7a12d6d` for mGBA and `libretro-versions:1.63,44.1` for Snes9x. A label over 200 characters becomes `libretro-versions:sha256-<hex>`, and a binary with no version strings records `unknown`. The same source builds give the same label on Android and macOS (checked on the libretro buildbot's mGBA and Snes9x builds for both). Records from before this change keep the core hash in `coreBuild`, which `coreVersion` (`binary-sha256:<hash>`) already pins, so exact matching ignores `coreBuild` and those older states still restore into the identical build. The server protocol is unchanged.

Unknown core builds and historical producer metadata remain unavailable for state restore. This is not evidence of real-save portability. The working RetroArch auto-save, auto-load, 10-second interval, thumbnails, core-sorted paths, SRAM setting, and PS1 behavior are unchanged.

## Android saves screen

The game page shows one **Saves** card with the current state. Tapping it opens a full-screen page in a single window, so restore and recovery focus guards watch the window where the player confirmed.

- A status card names the one next step: choose the RetroArch folder, turn on backups, confirm RetroArch closed, finish an interrupted restore, resume paused backups, or back up now.
- Every action the engine guards with `confirmedClosed` first asks "Is RetroArch closed?". Prepare and apply each ask again. After the prompt closes, the page waits for its window to regain focus before a focus-guarded write starts.
- Versions are grouped by slot with a time and status (Needs a choice, On server, Backed up, On this phone, Waiting to upload). Times come from the server acknowledgment, else from when the phone queued the version.
- A version page offers download, the server choice when devices disagree, and a guided restore: choose, review, then Restore now. Restore downloads and verifies the version if needed. Cancelling a prepared restore goes through recovery, because preparation blocks launches.
- Undo and interrupted-restore recovery appear only when the engine reports them (`GameSaveCoordinator.restoreGate`).
- Manual folders, file names, memory cards, the cores folder, and Pause backups live under Advanced.
- The Offline tab's Cloud sync card shows `ProgressSync.message`, including sync failures and the per-server re-enable request.

