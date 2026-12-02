import SwiftUI

/// One shelf of the Collections screen: a header with the title, a count and VIEW ALL, then its
/// objects as spines or as covers (`CollectionShelf` in `CollectionScreens.kt`).
struct CollectionShelf: View {
    var title: String
    var subtitle: String
    var collection: [ShelfItem]
    var layout: LibraryLayout
    var onAll: (() -> Void)?
    let selection: ShelfSelectionState
    var shelfKey: String
    var onPrimary: (ShelfItem) -> Void
    /// The width of the screen: the shelf sizes itself by it, as Android does by its constraints.
    var width: CGFloat

    @Environment(\.appColors) private var colors
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let margin = ShelfTokens.margin(width: width)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(title).shelfText(.headlineSmall).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle).shelfText(.labelSmall).foregroundStyle(colors.onSurfaceVariant).padding(.trailing, 6)
                if let onAll {
                    Button(action: onAll) {
                        Text("VIEW ALL").shelfText(.labelSmall).foregroundStyle(colors.primary)
                            .padding(.horizontal, 12).frame(minHeight: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("View all, \(title)")
                    .accessibilityIdentifier("view-all-\(shelfKey)")
                }
            }
            .frame(minHeight: 40)
            .padding(.leading, margin).padding(.trailing, margin - 4).padding(.bottom, 2)
            if collection.isEmpty {
                Text("This collection has no editions.").shelfText(.bodyLarge).foregroundStyle(colors.onSurfaceVariant)
                    .padding(.horizontal, margin).padding(.vertical, 18)
            } else if layout == .spines {
                spines(margin: margin)
            } else {
                covers(margin: margin)
            }
        }
        .padding(.top, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shelf-\(shelfKey)")
    }

    // MARK: Spines: one point per millimetre, the drag moves the selection

    private func spines(margin: CGFloat) -> some View {
        let specs = collection.map { PackageSpecs.spec(for: $0) }
        let sizes = specs.map { SpineLayout.ObjectSize($0, scale: SpineLayout.pointsPerMm) }
        let stage = SpineLayout.stageHeight(tallestMm: specs.map(\.record.heightMm).max() ?? 0)
        // The row draws its own plank.
        return SpineShelfRow(items: collection, sizes: sizes, selectedID: selection.selected(in: shelfKey), selectedScale: 1,
                          margin: margin, insideScroll: true,
                          onTap: { selection.tap(shelfKey, $0, primary: onPrimary) },
                          onDragSelect: { selection.select(shelfKey, $0.id) })
            .frame(height: stage + 14)
        .accessibilityIdentifier("spine-shelf")
    }

    // MARK: Covers: a row that scrolls and snaps

    private func covers(margin: CGFloat) -> some View {
        let compact = width < 600
        let base = CollectionRules.coverBaseWidth(width: width)
        let stage = CollectionRules.coverStageHeight(width: width)
        let specs = collection.map { PackageSpecs.spec(for: $0) }
        let widths = specs.map { CollectionRules.shelfObjectWidth(widthMm: $0.record.widthMm, base: base) }
        let scale = CollectionRules.coverShelfScale(zip(widths, specs).map { ($0, $1.faceRatio) }, stageHeight: stage)
        let showsMusic = collection.contains { $0.kind == .music }
        let fontScale = UIFontMetrics.default.scaledValue(for: 100) / 100
        let metadata = CollectionRules.coverMetadataHeight(showsMusic: showsMusic, compact: compact, fontScale: fontScale)
        let selectedID = selection.selected(in: shelfKey)
        // The first and last covers can rest in the middle of the screen.
        let leading = max((width - (widths.first ?? base) * scale) / 2, margin)
        let trailing = max((width - (widths.last ?? base) * scale) / 2, margin)
        return ZStack(alignment: .top) {
            ShelfPlank().frame(height: 14).offset(y: CollectionRules.coverHeadroom + stage)
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: CollectionRules.coverSpacing(width: width)) {
                        ForEach(Array(collection.enumerated()), id: \.element.id) { index, item in
                            ShelfCoverCard(item: item, ratio: specs[index].faceRatio, stageHeight: stage, compact: compact,
                                           showsTitle: item.kind == .music, selected: selectedID == item.id) {
                                selection.tap(shelfKey, item, primary: onPrimary)
                            }
                            .frame(width: widths[index] * scale)
                            .id(item.id)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.leading, leading).padding(.trailing, trailing).padding(.top, CollectionRules.coverHeadroom)
                }
                .scrollTargetBehavior(.viewAligned)
                // A selected cover glides to the middle.
                .onChange(of: selectedID) { _, id in
                    guard !id.isEmpty else { return }
                    withAnimation(SpineMotion.glide) { reader.scrollTo(id, anchor: .center) }
                }
            }
        }
        .frame(height: CollectionRules.coverHeadroom + stage + metadata, alignment: .top)
        .accessibilityIdentifier("cover-shelf")
    }
}

/// A cover standing on a shelf row (`MediaShelfCard`): the art at the foot of the stage, 94 percent
/// of the card wide. Selected, it grows to 1.065 from its foot. Only music shows its title here.
struct ShelfCoverCard: View {
    var item: ShelfItem
    var ratio: Double
    var stageHeight: Double
    var compact: Bool
    var showsTitle: Bool
    var selected: Bool
    var action: () -> Void

    @Environment(\.appColors) private var colors

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                GeometryReader { proxy in
                    let artWidth = (proxy.size.width - CollectionRules.coverInset) * CollectionRules.coverWidthFraction
                    PackageArtworkView(item: item, flatFace: .front)
                        .frame(width: artWidth, height: min(artWidth / ratio, stageHeight))
                        .shadow(color: .black.opacity(0.35), radius: selected ? 8 : 3, y: selected ? 5 : 2)
                        .scaleEffect(selected ? CollectionRules.selectedCoverScale : 1, anchor: .bottom)
                        .animation(.easeOut(duration: 0.16), value: selected)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
                .frame(height: stageHeight)
                if showsTitle {
                    Text(ShelfRules.shelfTitle(item)).shelfText(compact ? .labelMedium : .bodyMedium).fontWeight(.semibold).lineLimit(1)
                    Text(item.summary ?? "").shelfText(.labelSmall).foregroundStyle(colors.onSurfaceVariant).lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .zIndex(selected ? 1 : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(CollectionRules.spokenLabel(item, selected: selected))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityIdentifier("cover-\(item.id)")
    }
}
