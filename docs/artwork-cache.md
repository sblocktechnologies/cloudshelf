# Android artwork cache

## Contract

Coil is the only artwork loader and cache. Room stores the catalog URLs, not image files. No extra database, download worker, or cache directory is required.

Catalog artwork URLs include `artworkRevision`, a 32-character version token. The complete URL identifies the server, image, and version. All artwork views use `artworkRequest` and `rememberArtworkBitmap`. Image sizes can differ, but they share the same disk entry. The old hard-coded cover-version table and game-checksum cache keys are removed. Package geometry is unchanged.

For versioned artwork, Coil reads cached bytes without HTTP revalidation. The loader disables disk caching by default. Only the artwork request helper enables it for recognized, versioned artwork routes. Other requests, including save previews, do not acquire this policy. Existing bearer authentication is unchanged.

Older server URLs still load, but use memory caching only. Deploy the server update and refresh the catalog to enable the new disk-cache contract. The first load of each new URL requires a connection. Existing cache files are not deleted; Coil can evict them normally.

The cache is bounded and disposable. Android can clear it, and Coil can evict older entries. This is not permanent offline storage for the full library.

## Versions

- Sidecar and notebook images use a hash of their source path and file metadata. On the Mac host, metadata includes size, nanosecond modification time, inode, and change time. Private source details are not exposed in URLs. Replacing an existing sidecar is detected on the next catalog request without a media rescan.
- Embedded music covers use the containing audio file's metadata. This avoids extracting every cover during catalog reads.
- Generated comic covers use the validated archive checksum and a cover-format version. A changed archive requires the existing catalog rescan. Existing archive validation remains active.
- A request for an old version returns `409`, not replacement bytes under the old identity. Versioned responses have private immutable cache headers. Older URLs remain available with revalidation.

Changing a game file or a notebook page does not invalidate a separate cover image. Source metadata changes can cause a new version even if image bytes are unchanged. On Windows, the metadata fingerprint has weaker change detection than on Mac/Linux. The active production host is the Mac.

## Failed loads

One UI-level observer issues retry events when the app enters the foreground or an Android network becomes available or validated. VPN networks are included. Each image loads once initially and retries only while its bitmap is missing. Successful images stay visible. Retry events do not cancel requests already in progress. There is no timer or polling loop.

A server recovery without a network event requires another foreground event. A missing image remains a placeholder until a load succeeds.

## Checks

Host checks:

```sh
go test -race ./...
go vet ./...
export JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home
export ANDROID_HOME=/opt/homebrew/share/android-commandlinetools
./android/gradlew -p android :app:testDebugUnitTest :app:lintDebug :app:assembleDebug :app:assembleDebugAndroidTest :app:assembleRelease
```

Run these instrumentation classes only in an approved device window:

- `com.sblock.cloudshelf.data.api.ArtworkCacheTest`: disk reuse, loader restart, changed version, separate server origins, and cache-policy scope.
- `com.sblock.cloudshelf.ui.artwork.ArtworkRetryTest`: failed-load recovery, foreground recovery, URL replacement, and no reload of successful images.
- `com.sblock.cloudshelf.data.api.ArtworkProcessRestartTest`: run twice in separate instrumentation processes. Pass the same unique `artworkRun` ID, first with `artworkStage=prime`, then with `artworkStage=verify`. The verifier rejects all network attempts and checks disk reuse for front, spine, back, comic, and notebook artwork. It deletes only its own fixture.

These tests use local HTTP fixtures. They do not change the catalog, credentials, phone network settings, or production data.

## Deployment

Deploy the server update first, then the signed Android APK. Refresh the catalog while connected and allow visible artwork to load once. Confirm that it remains visible after an offline app restart. A phone deployment must also check recovery through the real Tailscale connection. Follow `mac-hosting.md` and the current deployment review before changing production.
