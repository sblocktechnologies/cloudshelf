import SwiftUI

/// Where the shelf keeps its filter and selection. Android's `immersive_shelf` preferences.
nonisolated enum ShelfPreferences {
    static let selectedItem = "immersive_shelf_selected_item_id"
    /// A library id, `@recent` or `@recently-added`. Empty for All collections.
    static let selectedLibrary = "immersive_shelf_selected_library_id"
    static let recentID = "@recent"
    static let recentlyAddedID = "@recently-added"
}

/// One choice in the shelf's collection menu: a library, or the Recent or Recently Added shelf.
nonisolated struct ShelfCollection: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var items: [ShelfItem]

    /// Recent and Recently Added first, when they hold something, then each library that has objects.
    static func list(libraries: [Library], shelfItems: [ShelfItem], recent: [ShelfItem], recentlyAdded: [ShelfItem]) -> [ShelfCollection] {
        let byLibrary = Dictionary(grouping: shelfItems, by: \.libraryId)
        var list: [ShelfCollection] = []
        if !recent.isEmpty { list.append(ShelfCollection(id: ShelfPreferences.recentID, name: "Recent", items: recent)) }
        if !recentlyAdded.isEmpty {
            list.append(ShelfCollection(id: ShelfPreferences.recentlyAddedID, name: "Recently Added", items: recentlyAdded))
        }
        for library in libraries {
            if let items = byLibrary[library.id] { list.append(ShelfCollection(id: library.id, name: library.name, items: items)) }
        }
        return list
    }
}

/// The start screen: every edition of every collection on one shelf as spines, at one physical
/// scale, with the selected edition turned out to show its cover. Android's `ImmersiveShelfScreen`.
struct ImmersiveShelfScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.appColors) private var colors
    @Environment(\.shelfActions) private var actions
    @Environment(\.shelfStore) private var store
    @Environment(\.shellRouter) private var router
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(ShelfPreferences.selectedLibrary) private var savedLibrary = ""
    @AppStorage(ShelfPreferences.selectedItem) private var selectedID = ""
    @State private var taps = ShelfTaps()
    @State private var cache = SizeCache()
    @State private var menuOpen = false
    @State private var inputID = UUID()

    /// Object sizes for the shelf on show, worked out once per catalog, filter and scale.
    private final class SizeCache {
        var key = ""
        var sizes: [SpineLayout.ObjectSize] = []
        var tallestKey = ""
        var tallest = 210.0
    }

    var body: some View {
        let collections = ShelfCollection.list(libraries: store.libraries, shelfItems: store.shelfItems, recent: store.recent,
                                               recentlyAdded: store.recentlyAdded)
        let chosen = collections.first { $0.id == savedLibrary }
        let items = chosen?.items ?? store.shelfItems
        let selected = items.first { $0.id == selectedID }
        GeometryReader { proxy in
            let width = proxy.size.width
            // Android measures the whole window above the bar, status bar included.
            let height = proxy.size.height + proxy.safeAreaInsets.top
            let compact = SpineLayout.isCompact(width: width)
            let short = SpineLayout.isShort(height: height)
            let margin = SpineLayout.margin(width: width)
            let tallest = tallestMm(items, key: "\(store.version)|\(chosen?.id ?? "")")
            let scale = SpineLayout.mainShelfScale(width: width, height: height, tallestMm: tallest)
            let sizes = objectSizes(items, scale: scale, key: "\(store.version)|\(chosen?.id ?? "")|\(scale)")
            VStack(spacing: 0) {
                ShelfTopBar(itemCount: items.count, selectedName: chosen?.name, margin: margin, menuOpen: $menuOpen)
                ZStack {
                    if items.isEmpty {
                        ShelfEmpty(refreshing: store.isLoading)
                    } else {
                        VStack(spacing: 0) {
                            SpineShelfRow(items: items, sizes: sizes, selectedID: selectedID, margin: margin,
                                          onDown: { taps.down(x: $0.x, y: $0.y, time: Int64($1 * 1000)) },
                                          onTap: { tap($0) },
                                          onBackgroundTap: {
                                              if taps.pendingSecondHalf, case .start(let item) = taps.startSelected(now: ShelfTaps.now) {
                                                  runPrimary(item)
                                              }
                                          },
                                          onDragSelect: { settle($0.id) })
                                .frame(height: SpineLayout.stageHeight(tallestMm: tallest, scale: scale) + 18)
                                .accessibilityIdentifier("immersive-spine-shelf")
                            SelectedShelfActions(item: selected, compact: compact, short: short,
                                                 onPrimary: { runPrimary($0) },
                                                 onDetails: { showDetails($0) })
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay(alignment: .topTrailing) {
                if menuOpen {
                    ShelfCollectionMenu(collections: collections, allCount: store.shelfItems.count, onSelect: { id in
                        savedLibrary = id ?? ""
                        menuOpen = false
                    }, onDismiss: { menuOpen = false })
                        .padding(.trailing, margin)
                        .padding(.top, 10 + 44)
                }
            }
        }
        .background {
            ZStack {
                LinearGradient(colors: [colors.background, colors.surfaceContainerLowest, colors.background], startPoint: .top, endPoint: .bottom)
                GeometryReader { proxy in
                    RadialGradient(colors: [colors.primary.opacity(0.12), .clear], center: .center, startRadius: 0,
                                   endRadius: max(proxy.size.width, proxy.size.height) / 2)
                }
            }
            .ignoresSafeArea()
        }
        .onChange(of: collections.map(\.id), initial: true) { _, ids in
            // A saved collection that no longer exists, or a Recent that became empty, resets the filter.
            // Not while there are no collections yet, or every cold start would forget the filter.
            if !savedLibrary.isEmpty, !ids.isEmpty, !ids.contains(savedLibrary) { savedLibrary = "" }
        }
        .onChange(of: SettleKey(first: items.first?.id, count: items.count, selected: selectedID), initial: true) { _, _ in
            if let first = items.first, selected == nil { settle(first.id) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { store.refreshRecent() }
        }
        .onAppear {
            InputCommands.shared.register(inputID) { command in input(command, items: items) }
        }
        .onDisappear { InputCommands.shared.unregister(inputID) }
        .onChange(of: InputKey(ids: items.count, selected: selectedID, version: store.version)) { _, _ in
            InputCommands.shared.register(inputID) { command in input(command, items: items) }
        }
    }

    private struct SettleKey: Equatable {
        var first: String?
        var count: Int
        var selected: String
    }

    private struct InputKey: Equatable {
        var ids: Int
        var selected: String
        var version: Int
    }

    /// Saved on every selection change, each step of a drag included.
    private func settle(_ id: String) {
        if selectedID != id { selectedID = id }
    }

    /// The tap rule: the first tap selects, a tap on the selected cover starts it.
    private func tap(_ item: ShelfItem) {
        switch taps.tap(item, selected: item.id == selectedID, now: ShelfTaps.now) {
        case .select(let item): settle(item.id)
        case .start(let item): runPrimary(item)
        case .ignored: break
        }
    }

    /// The filled button's action. The freshest copy of the item decides what it is.
    private func runPrimary(_ item: ShelfItem) {
        actions.runPrimary(store.shelfObject(item.id) ?? item, details: showDetails)
    }

    private func showDetails(_ item: ShelfItem) {
        router?.push(.item(item.id))
    }

    /// A controller's D-pad, L1 and R1, or the arrow keys, move the selection by one. Confirm
    /// does what the filled button does.
    private func input(_ command: InputCommand, items: [ShelfItem]) -> Bool {
        guard !items.isEmpty else { return false }
        let current = max(items.firstIndex { $0.id == selectedID } ?? 0, 0)
        switch command {
        case .left, .right:
            let target = min(max(current + (command == .left ? -1 : 1), 0), items.count - 1)
            if target != current { settle(items[target].id) }
            return true
        case .confirm:
            runPrimary(items[current])
            return true
        default:
            return false
        }
    }

    private func tallestMm(_ items: [ShelfItem], key: String) -> Double {
        if cache.tallestKey != key {
            cache.tallestKey = key
            cache.tallest = items.map { PackageSpecs.spec(for: $0).record.heightMm }.max() ?? 210
        }
        return cache.tallest
    }

    private func objectSizes(_ items: [ShelfItem], scale: Double, key: String) -> [SpineLayout.ObjectSize] {
        if cache.key != key || cache.sizes.count != items.count {
            cache.key = key
            cache.sizes = items.map { SpineLayout.ObjectSize(PackageSpecs.spec(for: $0), scale: scale) }
        }
        return cache.sizes
    }
}

/// The collection filter at the top right: the chosen name in capitals over the edition count.
private struct ShelfTopBar: View {
    let itemCount: Int
    let selectedName: String?
    let margin: Double
    @Binding var menuOpen: Bool
    @Environment(\.appColors) private var colors

    var body: some View {
        HStack {
            Spacer()
            Button { menuOpen.toggle() } label: {
                HStack(spacing: 7) {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text((selectedName ?? "All collections").uppercased())
                            .shelfText(.labelSmall)
                            .fontWeight(.semibold)
                            .foregroundStyle(colors.primary)
                            .lineLimit(1)
                        Text("\(itemCount) \(itemCount == 1 ? "edition" : "editions")")
                            .shelfText(.labelSmall)
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(1)
                    }
                    Image(systemName: "arrowtriangle.down.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(colors.onSurface)
                        .frame(width: 18, height: 18)
                }
                .padding(.leading, 12)
                .padding(.trailing, 7)
                .frame(height: 44)
                .background(colors.surfaceContainerLow.opacity(0.78), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(colors.outlineVariant, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("collection-filter")
        }
        .padding(.horizontal, margin)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }
}

/// The filter's menu: All collections, then each choice, with its count at the end of the row.
private struct ShelfCollectionMenu: View {
    let collections: [ShelfCollection]
    let allCount: Int
    let onSelect: (String?) -> Void
    let onDismiss: () -> Void
    @Environment(\.appColors) private var colors

    var body: some View {
        let rows = CGFloat(collections.count + 1)
        ScrollView {
            VStack(spacing: 0) {
                row("All collections", allCount, id: "all") { onSelect(nil) }
                ForEach(collections) { collection in
                    row(collection.name, collection.items.count, id: collection.id) { onSelect(collection.id) }
                }
            }
            .padding(.vertical, 8)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 220, height: min(rows * 48 + 16, 420))
        .background(colors.surfaceContainer, in: RoundedRectangle(cornerRadius: 4))
        .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
        .background {
            // A tap anywhere else closes the menu.
            Color.black.opacity(0.001)
                .frame(width: 4000, height: 4000)
                .onTapGesture(perform: onDismiss)
                .accessibilityHidden(true)
        }
        .accessibilityIdentifier("collection-menu")
        .accessibilityAddTraits(.isModal)
    }

    private func row(_ name: String, _ count: Int, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(name).shelfText(.labelLarge).foregroundStyle(colors.onSurface).lineLimit(1)
                Spacer(minLength: 12)
                Text("\(count)").shelfText(.labelLarge).foregroundStyle(colors.onSurfaceVariant)
            }
            .padding(.horizontal, 12)
            .frame(height: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("collection-option-\(id)")
    }
}

private struct ShelfEmpty: View {
    let refreshing: Bool
    @Environment(\.appColors) private var colors

    var body: some View {
        VStack(spacing: 12) {
            if refreshing { ProgressView().controlSize(.regular).frame(width: 28, height: 28) }
            Text(refreshing ? "Opening your shelf…" : "Your shelf is empty")
                .shelfText(.titleLarge)
                .foregroundStyle(colors.onSurface)
            if !refreshing {
                Text("Use More to refresh, or Collections to browse.")
                    .shelfText(.bodyLarge)
                    .foregroundStyle(colors.onSurfaceVariant)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 24)
        .accessibilityIdentifier("shelf-empty")
    }
}

/// The selected item's action row: its title, one quiet line about it, one filled button for its
/// main action and a text button for Details. The block keeps one height whatever the title
/// length, so nothing around it moves as the selection changes. `short` lays it out in one row.
struct SelectedShelfActions: View {
    let item: ShelfItem?
    let compact: Bool
    let short: Bool
    var titleLines: Int?
    /// The buttons' identifiers. The foot dock of the other screens has its own.
    var primaryID = "shelf-primary"
    var detailsID = "shelf-details"
    /// The identifier of Details when it is the one filled button. Nil uses `primaryID`.
    var soleDetailsID: String?
    var onPrimary: (ShelfItem) -> Void
    var onDetails: (ShelfItem) -> Void

    @Environment(\.appColors) private var colors
    @State private var estimator = ShelfDownloadEstimator()

    var body: some View {
        let lines = titleLines ?? (short ? 1 : 2)
        let titleStyle: ShelfTextStyle = compact || short ? .titleLarge : .headlineSmall
        let textHeight = titleStyle.lineHeight * CGFloat(lines) + ShelfTextStyle.bodyMedium.lineHeight + 2
        let horizontal: CGFloat = compact ? 20 : 32
        if let item {
            let about = ShelfRules.downloadActive(item) && estimator.estimate != nil ? estimator.estimate!.text : ShelfRules.aboutLine(item)
            Group {
                if short {
                    // A wide, low strip: text on the left, actions on the right.
                    HStack(spacing: 8) {
                        text(item, about, titleStyle, lines, .leading)
                            .frame(maxWidth: .infinity, minHeight: textHeight, alignment: .leading)
                        buttons(item)
                    }
                    .padding(.horizontal, horizontal)
                    .padding(.vertical, 6)
                    .frame(maxWidth: 760)
                } else {
                    VStack(spacing: 0) {
                        text(item, about, titleStyle, lines, .center)
                            .frame(maxWidth: .infinity)
                            .frame(height: textHeight)
                        HStack(spacing: 4) { buttons(item) }
                            .padding(.top, 14)
                    }
                    .padding(.horizontal, horizontal)
                    .padding(.top, 8)
                    .padding(.bottom, 10)
                    .frame(maxWidth: 560)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("shelf-actions")
            .onChange(of: EstimateKey(id: item.id, state: item.downloadState, progress: item.downloadProgress), initial: true) { old, new in
                if old.id != new.id { estimator = ShelfDownloadEstimator() }
                estimator.sample(state: item.downloadState, progress: item.downloadProgress, totalBytes: item.totalBytes, now: ShelfTaps.now)
            }
        } else {
            Color.clear.frame(height: short ? max(textHeight, 48) + 12 : textHeight + 80)
        }
    }

    private struct EstimateKey: Equatable {
        var id: String
        var state: ShelfDownloadState
        var progress: Double
    }

    private func text(_ item: ShelfItem, _ about: String, _ style: ShelfTextStyle, _ lines: Int, _ alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(ShelfRules.shelfTitle(item))
                .shelfText(style)
                .fontWeight(.semibold)
                .foregroundStyle(colors.onSurface)
                .multilineTextAlignment(alignment == .leading ? .leading : .center)
                .lineLimit(lines)
                .accessibilityIdentifier("shelf-actions-title")
            Text(about)
                .shelfText(.bodyMedium)
                .foregroundStyle(colors.onSurfaceVariant)
                .lineLimit(1)
                .accessibilityIdentifier("shelf-actions-about")
        }
    }

    @ViewBuilder private func buttons(_ item: ShelfItem) -> some View {
        let active = ShelfRules.downloadActive(item)
        // Nothing to start here (a movie, or a format with no reader): Details is the one action.
        if ShelfRules.primary(item) == .details {
            ShelfPrimaryButton(label: "Details", symbol: "info.circle", enabled: true, progress: nil, identifier: soleDetailsID ?? primaryID) {
                onDetails(item)
            }
        } else {
            ShelfPrimaryButton(label: ShelfRules.primaryLabel(item), symbol: ShelfRules.primarySymbol(item), enabled: !active,
                               progress: active ? min(max(item.downloadProgress, 0), 1) : nil, identifier: primaryID) { onPrimary(item) }
            Button { onDetails(item) } label: {
                Text("Details")
                    .shelfText(.labelLarge)
                    .lineLimit(1)
                    .foregroundStyle(colors.onSurfaceVariant)
                    .padding(.horizontal, 16)
                    .frame(height: 48)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(detailsID)
        }
    }
}

/// The shelf's one filled button. While a download runs it is disabled and a thin bar along its foot fills.
struct ShelfPrimaryButton: View {
    let label: String
    let symbol: String
    let enabled: Bool
    let progress: Double?
    var identifier = "shelf-primary"
    let action: () -> Void
    @Environment(\.appColors) private var colors

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium)).frame(width: 20, height: 20)
                Text(label).shelfText(.titleSmall).lineLimit(1)
            }
            .foregroundStyle(enabled ? colors.onPrimary : colors.onSurface.opacity(0.38))
            .padding(.leading, 20)
            .padding(.trailing, 26)
            .frame(minWidth: 148)
            .frame(height: 48)
            .background(enabled ? colors.primary : colors.onSurface.opacity(0.12))
            .overlay(alignment: .bottomLeading) {
                if let progress {
                    GeometryReader { proxy in
                        colors.primary.frame(width: proxy.size.width * progress, height: 3)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                }
            }
            .clipShape(Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityIdentifier(identifier)
    }
}
