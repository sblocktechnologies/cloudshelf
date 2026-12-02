import SwiftUI

/// One collection's own screen (`LibraryScreen` in `CollectionScreens.kt`): a search field, the
/// Offline only pill, and its objects as Covers, Spines or Details.
struct LibraryScreen: View {
    let library: Library

    @Environment(\.shelfStore) private var store
    @Environment(CollectionsModel.self) private var model
    @Environment(\.shellRouter) private var router
    @Environment(\.appColors) private var colors
    @FocusState private var searching: Bool
    @State private var all: [ShelfItem] = []
    @State private var visible: [ShelfItem] = []

    private static let shelf = "library"

    var body: some View {
        let kind = CollectionRules.kind(of: library.type)
        let search = model.search(for: library.id)
        let offlineOnly = model.offlineOnly(for: library.id)
        let layout = model.layout(for: library)
        let selection = model.selection(for: library.id)
        VStack(spacing: 0) {
            ShellTopBar(onBack: { router?.pop() }) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(library.name).shelfText(.titleLarge).lineLimit(1)
                    Text(CollectionRules.kindName(kind).uppercased()).shelfText(.labelSmall).foregroundStyle(colors.primary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("library-title")
            }
            ShelfSelectionHost(selection: selection, shelves: layout == .details ? [] : [(Self.shelf, visible)], onDetails: { router?.push(.item($0.id)) }) { primary, dockHeight in
                GeometryReader { proxy in
                    let width = proxy.size.width
                    let margin = ShelfTokens.margin(width: width)
                    let head = header(kind: kind, search: search, offlineOnly: offlineOnly, layout: layout, margin: margin)
                    let empty = NoResults(hasFilters: !search.trimmingCharacters(in: .whitespaces).isEmpty || offlineOnly) {
                        model.setSearch("", for: library.id)
                        model.setOfflineOnly(false, for: library.id)
                    }
                    if layout == .spines {
                        // Only Spines scrolls the whole column, as on Android.
                        ScrollView {
                            VStack(alignment: .leading, spacing: 0) {
                                head
                                if visible.isEmpty {
                                    empty
                                } else {
                                    spines(selection, primary, margin: margin).padding(.bottom, dockHeight)
                                }
                            }
                        }
                        .scrollDismissesKeyboard(.immediately)
                        .modifier(KeptScroll(route: .library(library.id)))
                    } else {
                        // Covers and Details keep the count, the field and the pills in place over their list.
                        VStack(alignment: .leading, spacing: 0) {
                            head
                            if visible.isEmpty {
                                empty.frame(maxHeight: .infinity)
                            } else {
                                ScrollView {
                                    Group {
                                        if layout == .covers {
                                            covers(selection, primary, width: width, margin: margin)
                                        } else {
                                            details(margin: margin)
                                        }
                                    }
                                    .padding(.bottom, 32 + dockHeight)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .scrollDismissesKeyboard(.immediately)
                                .modifier(KeptScroll(route: .library(library.id)))
                                .accessibilityIdentifier("library-list")
                            }
                        }
                    }
                }
            }
        }
        .foregroundStyle(colors.onSurface)
        .background(colors.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: store.allItems, initial: true) { rebuild() }
        .onChange(of: search) { rebuild() }
        .onChange(of: offlineOnly) { rebuild() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library-screen")
    }

    /// Search and Offline only filter the list as typed, with the same matching as Search.
    private func rebuild() {
        let items = store.allItems.filter { $0.libraryId == library.id }
        all = ShelfRules.albumFirstItems(items)
        visible = ShelfRules.albumFirstItems(items, query: model.search(for: library.id), offlineOnly: model.offlineOnly(for: library.id))
    }

    /// The count line, the search field and the pills.
    private func header(kind: ShelfKind, search: String, offlineOnly: Bool, layout: LibraryLayout, margin: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(CollectionRules.countLine(visible: visible.count, all: all.count, kind: kind))
                .shelfText(.labelMedium).foregroundStyle(colors.onSurfaceVariant)
                .padding(.horizontal, margin).padding(.top, 10)
                .accessibilityIdentifier("library-count")
            ShelfSearchField(text: Binding(get: { search }, set: { model.setSearch($0, for: library.id) }), focused: $searching)
                .padding(.horizontal, margin).padding(.vertical, 8)
            chips(layout: layout, offlineOnly: offlineOnly)
                .padding(.horizontal, margin).padding(.bottom, 8)
        }
    }

    private func chips(layout: LibraryLayout, offlineOnly: Bool) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                BrowsePill(label: "Offline only", icon: "icloud.slash", selected: offlineOnly, iconOnly: true) {
                    model.setOfflineOnly(!offlineOnly, for: library.id)
                }
                BrowsePill(label: "Covers", icon: "square.grid.2x2", selected: layout == .covers) { model.setLayout(.covers, for: library) }
                if !all.isEmpty {
                    BrowsePill(label: "Spines", icon: "rectangle.split.3x1", selected: layout == .spines) { model.setLayout(.spines, for: library) }
                }
                BrowsePill(label: "Details", icon: "list.bullet", selected: layout == .details) { model.setLayout(.details, for: library) }
            }
        }
    }

    private func covers(_ selection: ShelfSelectionState, _ primary: @escaping (ShelfItem) -> Void, width: CGFloat, margin: CGFloat) -> some View {
        let spacing = CollectionRules.gridSpacing(width: width)
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: CollectionRules.gridCell(width: width)), spacing: spacing, alignment: .top)],
                         alignment: .leading, spacing: 18) {
            ForEach(visible) { item in
                MediaGridCard(item: item, selected: selection.isSelected(Self.shelf, item)) {
                    selection.tap(Self.shelf, item, primary: primary)
                }
            }
        }
        .padding(.horizontal, margin).padding(.top, 6)
        .frame(maxWidth: ShelfTokens.maxContentWidth)
        .accessibilityIdentifier("library-covers")
    }

    private func spines(_ selection: ShelfSelectionState, _ primary: @escaping (ShelfItem) -> Void, margin: CGFloat) -> some View {
        let specs = visible.map { PackageSpecs.spec(for: $0) }
        let sizes = specs.map { SpineLayout.ObjectSize($0, scale: SpineLayout.pointsPerMm) }
        let stage = SpineLayout.stageHeight(tallestMm: specs.map(\.record.heightMm).max() ?? 0)
        // The row draws its own plank.
        return SpineShelfRow(items: visible, sizes: sizes, selectedID: selection.selected(in: Self.shelf), selectedScale: 1,
                          margin: margin, insideScroll: true,
                          onTap: { selection.tap(Self.shelf, $0, primary: primary) },
                          onDragSelect: { selection.select(Self.shelf, $0.id) })
            .frame(height: stage + 14)
        .frame(maxWidth: 820)
        .accessibilityIdentifier("spine-shelf")
    }

    private func details(margin: CGFloat) -> some View {
        LazyVStack(spacing: 7) {
            ForEach(visible) { item in
                MediaDetailRow(item: item) { router?.push(.item(item.id)) }
            }
        }
        .padding(.horizontal, margin).padding(.top, 4)
        .frame(maxWidth: ShelfTokens.maxContentWidth)
        .accessibilityIdentifier("library-details")
    }
}
