import SwiftUI

/// One thing a details page can do: the main button, a quiet icon button, or a row in the More menu.
struct DetailPageAction: Identifiable {
    var label: String
    /// An SF Symbol name.
    var symbol: String
    var enabled = true
    /// Removes something. Shown in the error colour in the More menu.
    var destructive = false
    var action: () -> Void

    var id: String { label }
}

/// Sizes of the details page, in points where Android has dp. `MediaDetailLayout.kt`.
nonisolated enum DetailPageLayout {
    static let bodyMaxWidth = 640.0
    static let heroPaneWeight = 0.44
    static let actionsMaxWidth = 420.0

    /// The object on the left and the column on the right: a wide window, or a low one.
    static func isTwoPane(width: Double, height: Double) -> Bool {
        width >= 840 || (width > height && width >= 560)
    }

    static func isCompact(width: Double) -> Bool { width < 600 }
    static func margin(width: Double) -> Double { isCompact(width: width) ? 20 : 32 }

    /// The stage of the stacked page: 48 percent of the window's height, from 232 to 520.
    static func heroHeight(windowHeight: Double) -> Double { min(max(windowHeight * 0.48, 232), 520) }

    /// How strong the fade under the status bar is after scrolling this far.
    static func scrimAlpha(scroll: Double) -> Double { min(max(scroll / 96, 0), 1) }
}

/// The one details page every kind of item uses. From the top: the turning object, the title, one
/// line about it, one main action with a few quiet icon buttons and a More menu, a short summary,
/// a plain list of facts, then the kind's own sections, related items and files. A kind supplies
/// data and its sections, never its own layout. Android's `MediaDetailLayout`.
struct DetailPage<Sections: View>: View {
    let item: ShelfItem
    var byline: String?
    /// The main action. Nil when nothing can be started here: `unavailable` says why.
    var primary: DetailPageAction?
    var unavailable: String?
    var status: DetailPageStatus?
    /// At most three, each a quiet icon button with its label as the spoken description.
    var secondary: [DetailPageAction] = []
    /// Rare actions, behind the More button.
    var more: [DetailPageAction] = []
    var facts: [DetailFact] = []
    var summary: String?
    var related: [ShelfItem] = []
    var showFiles = true
    var onBack: () -> Void
    var onRelatedDetails: (ShelfItem) -> Void = { _ in }
    @ViewBuilder var sections: () -> Sections

    @Environment(\.appColors) private var colors
    @State private var relatedSelection = ShelfSelectionState()
    @State private var scroll = 0.0

    var body: some View {
        ShelfSelectionHost(selection: relatedSelection, shelves: [(key: Self.relatedShelf, items: related)], onDetails: onRelatedDetails) { relatedPrimary, dockHeight in
            GeometryReader { proxy in
                let statusBar = proxy.safeAreaInsets.top
                let width = proxy.size.width
                let height = proxy.size.height + statusBar
                let compact = DetailPageLayout.isCompact(width: width)
                let twoPane = DetailPageLayout.isTwoPane(width: width, height: height)
                let margin = DetailPageLayout.margin(width: width)
                ZStack(alignment: .topLeading) {
                    if twoPane {
                        HStack(spacing: 0) {
                            hero(yieldVerticalDrags: false)
                                .padding(.top, statusBar)
                                .frame(width: width * DetailPageLayout.heroPaneWeight, height: height)
                            ScrollView {
                                column(centered: false, relatedPrimary: relatedPrimary, dockHeight: dockHeight)
                                    .frame(maxWidth: DetailPageLayout.bodyMaxWidth, alignment: .leading)
                                    .padding(.leading, 8)
                                    .padding(.trailing, margin)
                                    .padding(.top, 20 + statusBar)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .onScrollGeometryChange(for: Double.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, now in scroll = now }
                            .frame(width: width * (1 - DetailPageLayout.heroPaneWeight), height: height)
                            .accessibilityIdentifier("detail-scroll")
                        }
                    } else {
                        ScrollView {
                            VStack(spacing: 0) {
                                hero(yieldVerticalDrags: true)
                                    .padding(.top, statusBar)
                                    .frame(height: DetailPageLayout.heroHeight(windowHeight: height))
                                column(centered: true, relatedPrimary: relatedPrimary, dockHeight: dockHeight)
                                    .padding(.horizontal, margin)
                                    .frame(maxWidth: DetailPageLayout.bodyMaxWidth)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .onScrollGeometryChange(for: Double.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, now in scroll = now }
                        .frame(width: width, height: height)
                        .accessibilityIdentifier("detail-scroll")
                    }
                    // Once the page scrolls, fade what passes under the status bar and the Back button.
                    LinearGradient(colors: [colors.background, colors.background.opacity(0.86), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(width: width * (twoPane ? 1 - DetailPageLayout.heroPaneWeight : 1), height: statusBar + 72)
                        .opacity(DetailPageLayout.scrimAlpha(scroll: scroll))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .allowsHitTesting(false)
                    Button(action: onBack) {
                        Image(systemName: "arrow.left")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(colors.onSurface)
                            .frame(width: 48, height: 48)
                            .background(colors.surface.opacity(0.55), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back")
                    .accessibilityIdentifier("nav-back")
                    .padding(.leading, compact ? 8 : 16)
                    .padding(.top, statusBar + 8)
                }
                .ignoresSafeArea(edges: .top)
            }
        }
        .background(LinearGradient(colors: [colors.background, colors.surfaceContainerLowest], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    private static var relatedShelf: String { "related" }

    /// The stage for the turning object. The whole area takes the drag, so the object has room to turn.
    private func hero(yieldVerticalDrags: Bool) -> some View {
        ZStack {
            GeometryReader { proxy in
                RadialGradient(colors: [colors.primaryContainer.opacity(0.30), .clear], center: .center, startRadius: 0,
                               endRadius: max(proxy.size.width, proxy.size.height) / 2)
            }
            RotatablePackageView(item: item, yieldVerticalDrags: yieldVerticalDrags,
                                 floorColor: 0x1C00_0000 | colors.hex(.onSurface))
                .padding(.top, 12)
        }
    }

    @ViewBuilder
    private func column(centered: Bool, relatedPrimary: @escaping (ShelfItem) -> Void, dockHeight: CGFloat) -> some View {
        let shownFacts = facts.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        VStack(alignment: .leading, spacing: 0) {
            DetailHeaderBlock(item: item, byline: byline, primary: primary, unavailable: unavailable, status: status,
                              secondary: secondary, more: more, centered: centered)
            if let summary, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                DetailSummaryBlock(text: summary)
            }
            if !shownFacts.isEmpty {
                DetailPageSection("Details") { DetailFactList(facts: shownFacts) }
            }
            sections()
            if !related.isEmpty {
                DetailPageSection("More from this collection") {
                    DetailRelatedShelf(related: related, selection: relatedSelection, shelfKey: Self.relatedShelf, onPrimary: relatedPrimary)
                }
            }
            if showFiles, !item.files.isEmpty { DetailFileList(item: item) }
            Color.clear.frame(height: 32 + dockHeight)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The title, the byline, the action row and the download status.
private struct DetailHeaderBlock: View {
    let item: ShelfItem
    let byline: String?
    let primary: DetailPageAction?
    let unavailable: String?
    let status: DetailPageStatus?
    let secondary: [DetailPageAction]
    let more: [DetailPageAction]
    let centered: Bool
    @Environment(\.appColors) private var colors

    var body: some View {
        VStack(alignment: centered ? .center : .leading, spacing: 0) {
            Text(ShelfRules.shelfTitle(item))
                .shelfText(.headlineMedium)
                .foregroundStyle(colors.onSurface)
                .multilineTextAlignment(centered ? .center : .leading)
                .lineLimit(3)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("detail-title")
            if let byline, !byline.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(byline)
                    .shelfText(.bodyLarge)
                    .foregroundStyle(colors.onSurfaceVariant)
                    .multilineTextAlignment(centered ? .center : .leading)
                    .lineLimit(2)
                    .padding(.top, 4)
                    .accessibilityIdentifier("detail-byline")
            }
            HStack(spacing: 10) {
                if let primary {
                    Button(action: primary.action) {
                        HStack(spacing: 8) {
                            Image(systemName: primary.symbol).font(.system(size: 18, weight: .medium)).frame(width: 22, height: 22)
                            Text(primary.label).shelfText(.titleMedium).lineLimit(1)
                        }
                        .foregroundStyle(primary.enabled ? colors.onPrimary : colors.onSurface.opacity(0.38))
                        .padding(.horizontal, 20)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(primary.enabled ? colors.primary : colors.onSurface.opacity(0.12), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!primary.enabled)
                    .inputFocus(enabled: primary.enabled, cornerRadius: 26, action: primary.action)
                    .accessibilityIdentifier("detail-primary")
                } else {
                    Text(unavailable ?? "Nothing to open on this device.")
                        .shelfText(.bodyMedium)
                        .foregroundStyle(colors.onSurfaceVariant)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("detail-unavailable")
                }
                ForEach(secondary.prefix(3)) { action in
                    Button(action: action.action) { QuietIconLabel(symbol: action.symbol, enabled: action.enabled) }
                        .buttonStyle(.plain)
                        .disabled(!action.enabled)
                        .inputFocus(enabled: action.enabled, cornerRadius: 24, action: action.action)
                        .accessibilityLabel(action.label)
                }
                if !more.isEmpty {
                    Menu {
                        ForEach(more) { action in
                            Button(role: action.destructive ? .destructive : nil, action: action.action) {
                                Label(action.label, systemImage: action.symbol)
                            }
                            .disabled(!action.enabled)
                        }
                    } label: {
                        QuietIconLabel(symbol: "ellipsis", enabled: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("More options")
                    .accessibilityIdentifier("detail-more")
                }
            }
            .frame(maxWidth: DetailPageLayout.actionsMaxWidth)
            .padding(.top, 20)
            if let status {
                VStack(alignment: .leading, spacing: 6) {
                    Text(status.text)
                        .shelfText(.labelLarge)
                        .foregroundStyle(status.isError ? colors.error : colors.onSurfaceVariant)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let progress = status.progress {
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                colors.secondaryContainer
                                colors.primary.frame(width: proxy.size.width * min(max(progress, 0), 1))
                            }
                        }
                        .frame(height: 3)
                        .clipShape(Capsule())
                        .accessibilityValue("\(Int(min(max(progress, 0), 1) * 100)) percent")
                    }
                }
                .frame(maxWidth: DetailPageLayout.actionsMaxWidth)
                .padding(.top, 12)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("detail-status")
            }
        }
        .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
        .padding(.top, 4)
    }
}

/// A round tonal icon button, 48 points across.
private struct QuietIconLabel: View {
    let symbol: String
    let enabled: Bool
    @Environment(\.appColors) private var colors

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(colors.onSurface.opacity(enabled ? 1 : 0.38))
            .frame(width: 48, height: 48)
            .background(colors.surfaceContainerHigh.opacity(enabled ? 1 : 0.5), in: Circle())
            .contentShape(Circle())
    }
}

/// Four lines of the description. Read more shows the rest. Show less folds it again.
private struct DetailSummaryBlock: View {
    let text: String
    @Environment(\.appColors) private var colors
    @State private var expanded = false
    @State private var shownHeight = 0.0
    @State private var fullHeight = 0.0

    private var overflows: Bool { fullHeight > shownHeight + 1 }

    var body: some View {
        let canToggle = overflows || expanded
        VStack(alignment: .leading, spacing: 0) {
            Text(text)
                .shelfText(.bodyLarge)
                .foregroundStyle(colors.onSurfaceVariant)
                .lineLimit(expanded ? nil : 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: Double.self) { $0.size.height } action: { if !expanded { shownHeight = $0 } }
                .background(alignment: .topLeading) {
                    // The same text at its full height, to know whether four lines cut it.
                    Text(text)
                        .shelfText(.bodyLarge)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .hidden()
                        .onGeometryChange(for: Double.self) { $0.size.height } action: { fullHeight = $0 }
                        .accessibilityHidden(true)
                }
            if canToggle {
                Text(expanded ? "Show less" : "Read more")
                    .shelfText(.labelLarge)
                    .foregroundStyle(colors.primary)
                    .padding(.top, 6)
                    .accessibilityIdentifier("detail-summary-toggle")
            }
        }
        .padding(.top, 24)
        .contentShape(Rectangle())
        .onTapGesture { if canToggle { expanded.toggle() } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(canToggle ? .isButton : [])
        .accessibilityHint(canToggle ? (expanded ? "Show less" : "Show more") : "")
        .accessibilityIdentifier("detail-summary")
    }
}

/// A titled block below the header. Every list on a details page sits in one of these.
struct DetailPageSection<Trailing: View, Content: View>: View {
    let title: String
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content
    @Environment(\.appColors) private var colors

    init(_ title: String, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.trailing = trailing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title)
                    .shelfText(.titleMedium)
                    .foregroundStyle(colors.onSurface)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                trailing()
            }
            .frame(minHeight: 32)
            .padding(.top, 28)
            .padding(.bottom, 6)
            content()
        }
    }
}

/// Facts as label and value, one per line: the label over 36 percent of the width.
private struct DetailFactList: View {
    let facts: [DetailFact]
    @Environment(\.appColors) private var colors
    @State private var width = 0.0

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(facts.enumerated()), id: \.offset) { _, fact in
                HStack(alignment: .top, spacing: 0) {
                    Text(fact.label)
                        .shelfText(.bodyMedium)
                        .foregroundStyle(colors.onSurfaceVariant)
                        .padding(.trailing, 12)
                        .frame(width: max(width * 0.36, 0), alignment: .leading)
                    Text(DetailRules.plainText(fact.value))
                        .shelfText(.bodyMedium)
                        .foregroundStyle(colors.onSurface)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("detail-fact-\(fact.label)")
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
    }
}

/// One row of a list on a details page: a track, an episode or a file. A short lead (a number),
/// a title, an optional second line, and whatever the caller puts at the end.
struct DetailPageRow<Trailing: View>: View {
    let title: String
    var leading: String?
    var supporting: String?
    var highlighted = false
    var enabled = true
    var action: (() -> Void)?
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.appColors) private var colors

    var body: some View {
        let accent = highlighted ? colors.primary : colors.onSurface
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 0) {
                    if let leading {
                        Text(leading)
                            .shelfText(.bodyMedium)
                            .foregroundStyle(highlighted ? accent : colors.onSurfaceVariant)
                            .padding(.trailing, 8)
                            .frame(minWidth: 32, alignment: .leading)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title).shelfText(.bodyLarge).foregroundStyle(accent.opacity(enabled ? 1 : 0.5)).lineLimit(2)
                            .multilineTextAlignment(.leading)
                        if let supporting, !supporting.trimmingCharacters(in: .whitespaces).isEmpty {
                            Text(supporting).shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
                .onTapGesture { if enabled { action?() } }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(action != nil ? .isButton : [])
                trailing()
            }
            .padding(.vertical, 8)
            .frame(minHeight: 56)
            Rectangle().fill(colors.outlineVariant.opacity(0.5)).frame(height: 1)
        }
    }
}

extension DetailPageRow where Trailing == EmptyView {
    init(title: String, leading: String? = nil, supporting: String? = nil, highlighted: Bool = false, enabled: Bool = true,
         action: (() -> Void)? = nil) {
        self.init(title: title, leading: leading, supporting: supporting, highlighted: highlighted, enabled: enabled, action: action) {
            EmptyView()
        }
    }
}

/// A quiet label inside a section, such as a season above its episodes.
struct DetailPageSubheading: View {
    let text: String
    @Environment(\.appColors) private var colors

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .shelfText(.labelLarge)
            .foregroundStyle(colors.onSurfaceVariant)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 14)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Up to twelve related items on a small shelf. Taps follow the tap rule, and the action row
/// shows in the page's foot dock.
private struct DetailRelatedShelf: View {
    let related: [ShelfItem]
    let selection: ShelfSelectionState
    let shelfKey: String
    let onPrimary: (ShelfItem) -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            ShelfPlank()
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 6) {
                    ForEach(related) { item in
                        ShelfCoverCard(item: item, ratio: PackageSpecs.spec(for: item).faceRatio, stageHeight: 104, compact: true,
                                       showsTitle: false, selected: selection.isSelected(shelfKey, item)) {
                            if let start = selection.tap(shelfKey, item) { onPrimary(start) }
                        }
                        .frame(width: 70)
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .accessibilityIdentifier("related-shelf")
        }
        .frame(height: 126)
    }
}

/// The item's files, folded until asked for.
private struct DetailFileList: View {
    let item: ShelfItem
    @Environment(\.appColors) private var colors
    @State private var expanded = false

    var body: some View {
        VStack(spacing: 0) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 0) {
                    Text("Files").shelfText(.titleMedium).foregroundStyle(colors.onSurface)
                    Text("\(item.files.count) · \(DetailRules.formatBytes(item.totalBytes))")
                        .shelfText(.bodyMedium)
                        .foregroundStyle(colors.onSurfaceVariant)
                        .padding(.leading, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .frame(width: 24, height: 24)
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(expanded ? "Hide files" : "Show files")
            .accessibilityIdentifier("detail-files")
            .padding(.top, 20)
            if expanded {
                ForEach(item.files) { file in
                    DetailPageRow(title: file.name, supporting: DetailRules.fileRole(file.role)) {
                        Text(DetailRules.formatBytes(file.size))
                            .shelfText(.bodyMedium)
                            .foregroundStyle(colors.onSurfaceVariant)
                            .padding(.leading, 12)
                    }
                }
            }
        }
    }
}
