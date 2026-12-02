import SwiftUI

/// Every collection as a shelf, with Recent and Recently Added first (`CollectionsScreen` in
/// `CollectionScreens.kt`). A sticky toolbar filters by kind, switches every shelf between Spines and
/// Covers, and has the Offline pill. Offline is a filter here, not a screen of its own.
struct CollectionsScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.shelfStore) private var store
    @Environment(CollectionsModel.self) private var model
    @Environment(\.shellRouter) private var router
    @Environment(\.appColors) private var colors
    /// The catalog as shelf objects, by collection. Rebuilt when the catalog or the Offline filter changes.
    @State private var grouped: [String: [ShelfItem]] = [:]
    @State private var shown: [ShelfItem] = []
    @State private var opened: [ShelfItem] = []

    var body: some View {
        let kind = model.selectedKind
        let matches: (ShelfItem) -> Bool = { kind == nil || $0.kind == kind }
        let groups = store.libraries.compactMap { library -> (library: Library, items: [ShelfItem])? in
            let items = (grouped[library.id] ?? []).filter(matches)
            return items.isEmpty ? nil : (library, items)
        }
        let recent = opened.filter(matches)
        let added = ShelfRules.recentlyAdded(shown.filter(matches))
        VStack(spacing: 0) {
            topBar
            if store.libraries.isEmpty && store.allItems.isEmpty {
                EmptyCollection(error: app.lastError, refreshing: app.isLoading) { refresh() }
            } else {
                let shelves = [("recent", recent), ("recently-added", added)] + groups.map { ("library-\($0.library.id)", $0.items) }
                ShelfSelectionHost(selection: model.selection, shelves: shelves,
                                   onDetails: { router?.push(.item($0.id)) }) { primary, dockHeight in
                    GeometryReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                                if let error = app.lastError { ConnectionBanner(message: error) }
                                // A cloud sync problem would otherwise never be seen.
                                if let message = app.progress.message {
                                    ConnectionBanner(message: message, title: "Cloud sync needs attention")
                                }
                                Section {
                                    if model.offlineOnly { offlineSummary }
                                    if !recent.isEmpty {
                                        CollectionShelf(title: "Recent", subtitle: CollectionRules.recentSubtitle(recent), collection: recent,
                                                        layout: model.layout, selection: model.selection, shelfKey: "recent",
                                                        onPrimary: primary, width: proxy.size.width)
                                    }
                                    if !added.isEmpty {
                                        CollectionShelf(title: "Recently Added", subtitle: CollectionRules.recentlyAddedSubtitle(added),
                                                        collection: added, layout: model.layout, selection: model.selection,
                                                        shelfKey: "recently-added", onPrimary: primary, width: proxy.size.width)
                                    }
                                    ForEach(groups, id: \.library.id) { group in
                                        CollectionShelf(title: group.library.name,
                                                        subtitle: CollectionRules.shelfSubtitle(kind: CollectionRules.kind(of: group.library.type), group.items),
                                                        collection: group.items, layout: model.layout,
                                                        onAll: { router?.push(.library(group.library.id)) },
                                                        selection: model.selection, shelfKey: "library-\(group.library.id)",
                                                        onPrimary: primary, width: proxy.size.width)
                                    }
                                    if groups.isEmpty && recent.isEmpty && added.isEmpty && !model.offlineOnly {
                                        NoResults(hasFilters: true) { model.selectedKind = nil }
                                    }
                                } header: {
                                    toolbar(kinds: CollectionRules.availableKinds(shown))
                                }
                            }
                            .padding(.bottom, 12 + dockHeight)
                        }
                        .modifier(KeptScroll(route: .collections))
                    }
                }
            }
        }
        .foregroundStyle(colors.onSurface)
        .background(background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: store.version, initial: true) { rebuild() }
        .onChange(of: model.offlineOnly) { rebuild() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("collections-screen")
    }

    private func rebuild() {
        shown = model.offlineOnly ? store.allItems.filter(\.isCached) : store.allItems
        grouped = Dictionary(grouping: ShelfRules.albumFirstItems(shown), by: \.libraryId)
        // Under Offline, Recent is worked out from the downloaded items alone, as every other shelf
        // is: an album shows for the tracks that are here, and the limit counts what is left.
        opened = model.offlineOnly ? ShelfRules.recentlyOpened(lastOpened: store.lastOpened, items: shown) : store.recent
    }

    private func refresh() { Task { await app.refresh() } }

    /// The page colour falling to the lowest surface, with two soft glows.
    private var background: some View {
        ZStack {
            LinearGradient(colors: [colors.background, colors.surfaceContainerLowest], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [colors.primaryContainer.opacity(0.24), .clear], center: UnitPoint(x: 0.2, y: 0.1), startRadius: 0, endRadius: 300)
            RadialGradient(colors: [colors.secondaryContainer.opacity(0.16), .clear], center: UnitPoint(x: 0.9, y: 0.8), startRadius: 0, endRadius: 340)
        }
    }

    /// The logo and the name, and one round button that refreshes.
    private var topBar: some View {
        HStack(spacing: 9) {
            CloudShelfLogo().frame(width: 31, height: 31)
            Text("CloudShelf").shelfText(.headlineSmall).fontWeight(.regular)
            Spacer(minLength: 0)
            Button { refresh() } label: {
                ZStack {
                    Circle().strokeBorder(colors.outlineVariant)
                    if app.isLoading {
                        ProgressView().controlSize(.small).tint(colors.secondary)
                    } else {
                        Image(systemName: "arrow.clockwise").font(.system(size: 16, weight: .medium)).foregroundStyle(colors.onSurfaceVariant)
                    }
                }
                .frame(width: 42, height: 42)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(app.isLoading)
            .accessibilityLabel("Refresh collection")
            .accessibilityIdentifier("collections-refresh")
        }
        .padding(.horizontal, 16)
        .frame(height: 64)
    }

    private func toolbar(kinds: [ShelfKind]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                BrowsePill(label: "All", icon: CollectionRules.kindSymbol(nil), selected: model.selectedKind == nil) { model.selectedKind = nil }
                ForEach(kinds, id: \.self) { kind in
                    BrowsePill(label: CollectionRules.kindName(kind), icon: CollectionRules.kindSymbol(kind), selected: model.selectedKind == kind) {
                        model.selectedKind = kind
                    }
                }
                divider
                BrowsePill(label: "Covers", icon: "square.grid.2x2", selected: model.layout == .covers) { model.layout = .covers }
                BrowsePill(label: "Spines", icon: "rectangle.split.3x1", selected: model.layout == .spines) { model.layout = .spines }
                divider
                BrowsePill(label: "Offline", icon: "icloud.and.arrow.down", selected: model.offlineOnly) { model.offlineOnly.toggle() }
            }
            .padding(.horizontal, 16).padding(.vertical, 7)
        }
        .background(colors.background.opacity(0.97))
        .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
        .accessibilityIdentifier("collections-toolbar")
    }

    private var divider: some View {
        Rectangle().fill(colors.outlineVariant).frame(width: 1, height: 24).padding(.horizontal, 3)
    }

    private var offlineSummary: some View {
        let editions = grouped.values.reduce(0) { $0 + $1.count }
        let bytes = shown.reduce(Int64(0)) { $0 + $1.totalBytes }
        return Text(CollectionRules.offlineSummary(editions: editions, bytes: bytes))
            .shelfText(.bodyMedium).foregroundStyle(colors.onSurfaceVariant)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .accessibilityIdentifier("offline-summary")
    }
}

/// The logo: a rounded square with 22 percent corners and a thin light edge (`CloudShelfLogo.kt`).
struct CloudShelfLogo: View {
    var body: some View {
        GeometryReader { proxy in
            let radius = min(proxy.size.width, proxy.size.height) * 0.22
            Image("CloudShelfLogo").resizable().scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: radius))
                .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(.white.opacity(0.34), lineWidth: 0.5) }
        }
        .accessibilityHidden(true)
    }
}
