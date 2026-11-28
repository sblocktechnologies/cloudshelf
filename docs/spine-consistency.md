# Spine consistency candidate

Current status: the user accepted the installed `f8eb02d` spine visuals with “looks great.” Its geometry, density, interaction, and PS1 setup remain unchanged in the [later artwork and notebook work](review/artwork-notebook/README.md). The later notebook renderer is a local preview, not installed on the phone.

## Historical preview record

The record below describes the app-only preview installed on a foldable test phone on 2026-09-06. Acceptance was pending at that time. No server or artwork deployment was done in that earlier pass.

This work follows task `c7ad675e-0429-428d-bad9-1982ef8cebb3`, output `939060bc-1d91-442e-94ac-000f58104b6e`. The starting build is `a38fc6e`.

## Review first

Open [the review guide](review/spine-consistency/README.md) for the installed APK hash, selected treatment, phone evidence, and remaining work. The user authorized the assistant to choose the visual defaults and install a preview. Test results do not grant user acceptance.

## Package contract

`PackageRecord` version 1 contains a stable catalog edition identity, format, dimensions in millimeters, material, region, source, provenance, presentation class, panel bounds, and an optional artwork revision. It is separate from launch files and launch contracts.

Resolution order is verified edition, verified format, then estimate. An explicit record must match the current edition identity. Music uses library plus album ID. Anime uses library plus series ID. Other media use library plus item ID. Grouping and artwork-role selection have deterministic tie breakers.

The local catalog migration uses item identity and payload hashes, not titles or content language. It preserves the HeartGold outer carton and the North American Crystal carton. A renamed title does not change geometry. A different payload does not inherit those exceptions. This does not infer reprint or region identity from a language code.

Most physical dimensions are still estimates. They are labeled as such. The Tetris DS and five Kanzenban thickness estimates use complete spine-panel ratios and nominal heights. They are not physical measurements. Other comic editions retain the page-count estimate. Configured notebook page size and binding remain in use. CD dimensions are 142 × 125 × 10.4 mm.

The record is a client presentation contract. This change does not add server package fields or a Room migration. The shipped catalog can use the local evidence registry without a server update. External record transport, persistent edition IDs across path changes, and per-asset revision publication remain future work. Do not treat the optional artwork revision field as proof that the current server publishes artwork hashes.

## Geometry and materials

Home and library Spines use the same selected preview scale: **1.0dp/mm**, with a **2dp gap** and a shared resting baseline. Unfolding increases visible capacity, not object scale. The earlier review set compares this with **0.8dp/mm**. The larger scale was selected for clearer small labels.

Hash variation, cover-ratio height bands, artwork-dependent heights, and hidden depth multipliers are removed. The projected detail model preserves the declared face ratio even when the stage has another ratio. Collapsed spines and revealed fronts call the same face renderer as details. Shelf faces have no hidden 90% stage inset. Detail rotation retains separate connected faces and perspective headroom.

Material controls construction cues. Scans and generated faces use the same frame and finish. Missing fronts show the edition title. Generated labels use a fixed type size in package coordinates, with a narrow-spine limit. Thin-case lettering is still small at physical scale. The selected title wraps at the system text size, and the semantic button has the complete title and status.

Generated labels use opaque white on `#172629`. The contrast test exceeds 4.5:1. Original scan typography is not recolored to meet a generated-label rule.

Matched CDs retain jewel cases. The three known custom games and six identified custom/digital albums use a neutral collection sleeve labeled **Custom / digital**. Unverified music editions use **Collection edition**, not an assumed CD. Missing retail fronts say **Retail art unavailable**. These treatments are selected for the authorized preview. User acceptance is pending.

## Artwork placement and delivery

The full source image is fitted with one uniform scale. Panel bounds describe placement, not a source crop. Ratio conflicts are review signals, not permission to stretch an image, crop printed content, or change an edition. Coil handles source orientation. No production artwork bytes, source scans, or live sidecars were changed.

The test fixture uses non-destructive, full-image, 512px derivatives. Its manifest records source and fixture hashes. At the earlier capture time, the live catalog matched the saved 114-item snapshot and resolved to 33 display objects. The preview phone check now shows 14 games rather than the fixture's 13. The fixture remains historical evidence, not a current live inventory. All 34 non-comic-front panel requests were fetched and checked. The five comic fronts use the archived audit scans, clearly separate from a successful current delivery check.

All five current comic cover range probes timed out after 20 seconds. Control requests returned the catalog in 46ms and a 1,826,138-byte comic spine in 102ms. `servePage` calls `verifiedComicPages`, which hashes the complete CBZ before returning headers. It then validates the whole page before serving a range. This is a likely latency cause, not a verified server timing result. The handler does not check request cancellation during that hash. No server code, cache, or artwork was changed for this investigation. Delivery remains a general-release blocker. It does not block the authorized app-only preview with generated fallbacks.

An optional package artwork revision participates in Coil memory and disk keys. Without one, payload hashes and the artwork URL are used. The current server does not publish a separate artwork hash for this contract. Same-URL artwork replacement therefore still needs a proper server revision feed or explicit cache invalidation before a later artwork deployment.

## Spine art of the wrong shape (14 November 2026)

A spine image must have the shape of the package's spine: width over height equals `depthMm / heightMm`. Earlier imports used one fixed width for every book, so seven spines were the wrong shape. The apps cropped them to fill the spine, which cut Regime Change's title and authors off its ends.

- **The apps never crop spine art now.** Android (`drawPackageTexture(..., extendEdges = true)`, a clamped `BitmapShader`) and the Mac (`SpineArt.extended`) fit the whole image and repeat its outermost row or column across the space left. Only the edge is repeated, so a title near an end is never copied. Covers are still cropped to the front, which suits cover art. Tests: `SpineFitTest` (Android), `SpineArtTests` (Mac).
- **The files are fixed.** `tools/spine-art.py check` lists every spine and cover whose shape differs from its package by more than 2 percent, and exits 1 for a spine. `tools/spine-art.py fix <package.json>...` keeps the whole image and fills the short side from a thin strip at each edge (at most 1.5 percent of the long side, mirrored back and forth), keeping the original and a README under `<state>/backups/spine-art-<time>/`. Regime Change, the six HPMOR books and The Beast's Carnival were fixed this way; the library check now passes.
- **No cache step is needed.** The server versions artwork URLs from the file itself (`?artworkRevision=`, read on every catalog request), so a replaced spine gets a new URL and clients fetch it on their next catalog refresh. This replaces the open question above.
- **New imports** make the spine as wide as the package's depth and run the check before publishing.

## Interaction

The existing spring values and 7dp lift are centralized. Dragging reveals one item; first activation reveals and shows the action row, second activation starts the item, and Details is in the row (see [the tap rule](navigation.md#spines-and-covers-one-tap-rule); changed 2026-11-14, before that a second activation opened details). The front's centered overflow is canceled during expansion so the leading shelf item does not flip outside its gutter. A fixed-clock pixel assertion protects this edge.

Both directions and every item remain reachable. Tests cover 64-item drag traversal and 256-item accessibility traversal. A selected item remains visible after width changes. Short library views can scroll vertically. Offline, queued, transfer, and error indicators occupy the same status position. Reveal does not add a duplicate Offline badge.

PS1 launch code is unchanged. `RetroArchCuePathTest` and `GameActionsIntentTest` remain mandatory and passed again. The preview was installed with `adb install -r` on the test phone. The installed APK hash matches the tested build. No reset, BIOS write, RetroArch change, game launch, or media removal was performed.

## Validation and limits

The review set contains same-size before/after pairs, overlays, enlarged strips, and fixed-clock motion frames. It covers all 33 objects, Home and library Spines, revealed fronts, rotated details, light/dark themes, 1.0/1.5 text scales, missing/failed/delayed art, offline/transfer states, and 64/256-item fixtures. Book, movie, and unknown-format fixtures cover formats absent from the live catalog.

`PackageInventoryTest` exports dimensions, provenance, source hashes, contain bounds, and ratio-conflict flags for all 33 objects. Container height and baseline checks allow at most one pixel on the tested emulators. Contain-transform tests check uniform scaling and full-source bounds. These checks do not establish the accuracy of estimated physical dimensions or visual acceptance.

`spine-review-compare.py --verify` fails when more than 0.5% of unmasked pixels differ. The only pixel mask is the declared bottom system navigation bar. Still captures use semantic activation, not a timed touch ripple. Gesture tests still use real touch input. Repeat captures are checked separately from the intentional before/after changes. No new image is installed as an approved golden.

Full physical-device review, all landscape view combinations, long-title motion review, and final visual baseline approval remain open. The preview adds unfolded phone checks for game and music shelves, reveal, and HeartGold details. Six interaction tests also passed at 900 × 412px on API 26. These checks do not replace the full matrix. An independent code review is also open. This session did not delegate work and must not label its own inspection as independent review.

## Release gate

The user authorized visual selection and a data-preserving phone preview. The assistant selected 1.0dp/mm and the explicit collection treatment from the comparison evidence. That preview is installed, not accepted by the user.

Before a general release or backend deployment:

1. Obtain user acceptance of the installed visual treatment and estimated geometry.
2. Resolve comic-front delivery and artwork revision handling. Implement server package transport and stable edition identity support as separate work.
3. Obtain independent review and complete the remaining visual matrix.
4. Obtain separate authorization for server or artwork changes.

Before any later approved Windows artwork or server change, preserve originals and create a timestamped backup outside the scanned tree. Record original paths, hashes, restoration paths, and service state. Do not reuse or overwrite the earlier artwork-pass backups.
