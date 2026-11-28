# CloudShelf design system

## Character

CloudShelf is a calm private media cabinet. Canonical artwork supplies most screen color; cloud-white surfaces, precise azure accents, and deep ink-blue dark surfaces provide a clean frame. Depth is restrained in the interface and more descriptive on the physical media objects.

## Identity

The supplied CloudShelf mark is a rendered dimensional composition: a blue bound book with a white S, backed by a soft cloud and grounded on a white shelf. The original composition is preserved as a bitmap instead of being redrawn as a flat vector. It appears as a compact rounded-square mark in the archive top bar and supplies the legacy and adaptive launcher icons. Adaptive launchers place the image over a matching azure field so masks do not expose dark corners; supported launchers also receive a simplified monochrome cloud, book, and shelf silhouette for themed icons.

## Color and themes

CloudShelf follows the device light or dark appearance.

- Light canvas `#F7F9FD`, with white and cool-gray raised surfaces.
- Dark canvas `#07111F`, with layered ink-blue surfaces rather than neutral black.
- Accessible azure is the primary action, focus, and selection color. Its exact tone changes by theme: `#0B57D0` in light mode and `#8AB4FF` in dark mode.
- Supporting blues come from the logo's sky and cloud shading, but saturated blue is not used as a general-purpose fill.
- Offline state remains green and errors remain red; neither is repurposed as decoration. Offline green has separate light and dark values so small status text maintains at least 4.5:1 contrast on themed surfaces.
- App chrome uses semantic Material colors. Physical book cloth, paper, clear plastic, cardboard, and case colors are fixed material colors and do not invert with the UI theme.

The Android launch window, status bar, navigation bar, main shell, collection screens, details, mini-player, and notebook chrome all follow the current theme without a dark startup flash. Immersive comic and video surfaces may remain dark because they frame full-screen content.

## Type and geometry

System serif display styles range from 19sp section headings to 36sp display text. Sans-serif body, metadata, and controls remain optimized for legibility. Tracked labels identify media and metadata categories. A 4dp spacing grid drives 16/24/32dp width-class margins; content is bounded to 1200dp. Corners stay compact so interface cards do not compete with rounded artwork or the app icon.

## Cases and shelves

Canonical artwork uses a full-source contain transform. It is not stretched or cropped. Package geometry and panel bounds come from the versioned package record. See [the consistency contract and approval gate](../spine-consistency.md).

- Books, comics, and bound notebooks have separate cover boards, a binding groove, recessed ivory page planes, and page-line detail. Comic depth uses edition evidence first. Page-count estimates apply only when that evidence is absent.
- Spiral notebooks expose a ring-bound spine and inset page block.
- A matched CD edition uses a 142 × 125 × 10.4 mm jewel case. Custom, digital, and unverified music editions use a labeled collection sleeve. This treatment is installed in the authorized phone preview. User acceptance is pending.
- PlayStation cases use a related but distinct jewel-case construction.
- Movies, anime, Nintendo DS, PlayStation 2, and generic disc games use platform-appropriate keep-case proportions, sleeve grooves, hinges, and edge seams.
- Game Boy Advance, Game Boy, Game Boy Color, SNES, and Super Famicom retail packages use platform-specific folded paperboard ratios, flap seams, and depth.

Shelf and detail views resolve from the same `PhysicalPackageSpec`, so a package keeps its ratio, depth, and material cues when it moves between browsing and the rotatable detail stage. Covers remain uncropped. A dedicated `spine` scan is used when supplied and retains the source scan ratio. Without one, the app renders a title-bearing physical-material spine in a color derived from the cover. Album aggregation preserves artwork roles found on any track in the album.

Home and library Spines use 1.0dp/mm with a 2dp gap. Home defaults to spine shelves and provides Covers or Spines switching for every populated media kind, including music. Music libraries also open in Spines mode. Music shelves show one package per album, and every edition remains in the row. Shelf objects share a baseline on a shallow, theme-aware painted display ledge that echoes the logo's white shelf in light mode and becomes ink-blue in dark mode. Dragging selects and reveals one cover with the retained flip and 7dp lift. A first tap reveals the cover. A second tap opens details. Accessibility scrolling and reverse navigation remain available. An offline-green dot marks each on-device edition.

## Responsive shell

Home, Collections, and Offline use bottom navigation at all supported widths. Library and detail drill-downs hide this chrome. The mini-player adds the navigation inset only when the top-level navigation bar is absent, and the full Now Playing screen owns all safe drawing insets. Home starts with a compact real archive object, then shows present-kind controls and dense shelves without summary-card clutter. Details use a 244dp compact object stage or a 350–376dp split stage, followed by metadata, actions, related items, description, and files. Dragging the staged package turns separate front, spine, page-block or case-edge, top, bottom, and available back planes.

Offline projections include grouped music albums and anime series only when every grouped file is available locally; partial groups remain visible in ordinary browsing but never inflate Offline counts or bytes.

## Accessibility

Cards and rows remain single semantic buttons with title, subtitle, medium, offline, and transfer information. Canonical images are decorative within that merged target. Focus adds a restrained theme-primary edge, scale, and shadow. Navigation labels remain visible, controls retain Material minimum targets, and generated spines show a compact title while accessibility descriptions provide the complete edition name.
