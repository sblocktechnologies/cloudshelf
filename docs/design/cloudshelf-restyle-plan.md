# CloudShelf structural redesign

## Implemented scope

1. **Archive shell:** Home, Collections, and Offline are real top-level destinations backed by the existing catalog flows. All supported widths use a persistent bottom bar. Drill-down library and item routes keep focused back navigation and hide top-level chrome.
2. **Home shelves:** Home opens with one compact object from the real archive, filters by media kinds actually present, and continues directly into dense shelves. It does not claim activity, progress, or recommendation.
3. **Collection index:** Collections is a searchable, kind-filterable index of real libraries. Cards show real item/offline counts and collages made only from existing cover URLs.
4. **Offline projection:** Offline includes only `MediaItem.isCached` items, reports aggregate catalog file bytes, supports real kind filters, and groups editions by their source library.
5. **Browse modes:** library drill-down retains local search and offline filtering and now offers dense Covers, readable Spines, and a compact Details list. Spine rows prefer dedicated `spine` artwork and otherwise use text-free physical-case fallbacks, never fabricated cover crops.
6. **Edition staging:** detail pages use a coherent cover stage, compact metadata tiles, existing action hierarchy, and an honest “More from this collection” rail derived from same-series/library items.
7. **Identity and objects:** the solid CS tile was replaced by a line-drawn circular shelf/book mark in Compose. The launcher icon uses the same graphite and brass identity. Home cases are smaller, bottom-aligned to a restrained ledge, and keep canonical art uncropped.
8. **Behavior:** comic reading and game download/play/remove/storage/core actions are unchanged. Book/movie unavailability, transfer state, missing destinations, focus, and merged accessibility descriptions remain truthful.

## Data boundaries

No reading/activity progress, recommendation signal, favorites, profile, cast, ratings, cartridges, or invented collection copy was added. Optional dedicated spine artwork uses the existing artwork-role map; when it is absent, the app renders a text-free physical-case fallback. “More from this collection” uses only same-series and same-library membership. Offline inclusion continues to require local URIs for every grouped file.

## Validation expectations

Build, unit test, and lint the debug Android variant. Device review should cover compact and unfolded Home, all three top-level destinations, cover/spine/details library modes, at least one metadata-rich comic/book detail, game action states, empty/offline/error states, keyboard/D-pad focus, and large text.
