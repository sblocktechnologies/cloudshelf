# CloudShelf restyle audit

## References reviewed

- `reference/a_super_realistic_cinematic_product_shot_of_a_sma_1.png`
- `reference/a_photorealistic_close_up_scene_a_smartphone_dar_4_batch_3.png`
- `reference/a_close_up_studio_styled_product_ux_mockup_scene_2_batch_1.png`
- `reference/a_close_up_cinematic_product_app_ui_scene_a_smar_3_batch_2.png`

The references establish an archive identity, persistent spatial navigation, compact editorial hierarchy, dense grounded objects, covers/spines/details browsing, and package-led details. Product-shot scenery and unsupported destinations or actions are not literal requirements.

## Failed first pass

The first implementation changed palette, typography, corners, and shadows but retained the old `TopAppBar → arbitrary first-item banner → oversized poster rows → generic detail panel` structure. Its compact hero consumed roughly a third of the viewport, only about two shelf cards were visible, unfolded Home was merely stretched, spine mode left a large empty plane, the mark remained a solid “CS” tile, and detail pages were banner-form database records. This failed visual acceptance.

## Structural correction

- Home now opens with a compact real archive object, custom media filters, and 64dp dimensional shelf objects showing five or more cases across.
- The opening object is labeled only as an item from the archive. It does not imply recommendation, activity, or progress.
- Home, Collections, and Offline form a persistent adaptive shell; nested library/item routes hide that chrome.
- Collections is a searchable/filterable real library index. Offline is a strict `isCached` projection grouped by library.
- Library drill-down has Covers, readable grounded Spines, and Details modes.
- Detail pages stage one real edition, expose actual metadata in compact tiles, preserve existing actions, and show a same-series/library rail.
- A line-based archive mark and matching graphite/brass launcher replace the generic solid CS/blue identity.

## Constraints

The catalog has no activity history, reading progress, favorites, recommendation score, cast, profile, or package-side art. Canonical covers remain uncropped. The scanner and existing artwork-role map now support optional dedicated `spine` art; text-free physical-case spines are generated when it is absent. Follow-on rails derive only from same-series and same-library membership. No Room schema, reader, playback, or download semantics changed.
