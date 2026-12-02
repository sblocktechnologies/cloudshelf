import SwiftUI

// The one bar at the foot of every CloudShelf screen, as Android's `ui/chrome/ShelfBar.kt`. It always
// has the same five places, in the same order:
//
//   Shelf · the screen's own list (Collections, Contents, Queue) · Search · Display (Activity while browsing) · More
//
// A screen that has nothing for a place leaves it empty, so the others never move. The open place is
// marked by a solid pill behind its icon, not by hue alone, so it also shows in the grey E-ink theme.

/// One place in the bar. `selected` marks the place whose screen or panel is open.
struct BarAction {
    var label: String
    /// An SF Symbol name.
    var icon: String
    var selected = false
    /// What VoiceOver says, when the short label alone is not enough.
    var description: String?
    /// Sets the accessibility identifier: `bar-<id>`. The lower-cased label when nil.
    var id: String?
    var action: () -> Void
}

struct ShelfBar: View {
    static let height: CGFloat = 60

    var onShelf: () -> Void
    /// True on the shelf itself, where the first place is lit.
    var onShelfScreen = false
    /// The screen's own list: Collections while browsing, Contents in a book, Queue in the player.
    var place: BarAction?
    var onSearch: (() -> Void)?
    var searchSelected = false
    var onDisplay: (() -> Void)?
    var displaySelected = false
    var displayLabel = "Display"
    /// Stands in the fourth place instead of Display: Activity while browsing.
    var fourth: BarAction?
    var onMore: (() -> Void)?
    var moreSelected = false
    /// The place a controller or keyboard has moved to, 0 to 4, or nil.
    var focusedPlace: Int?
    /// False when something below the bar already keeps clear of the home indicator.
    var appliesBottomInset = true

    @Environment(\.appColors) private var colors

    var body: some View {
        HStack(spacing: 0) {
            slot(BarAction(label: "Shelf", icon: "", selected: onShelfScreen, id: "shelf", action: onShelf), index: 0)
            slot(place, index: 1)
            slot(onSearch.map { BarAction(label: "Search", icon: "magnifyingglass", selected: searchSelected, action: $0) }, index: 2)
            slot(fourth ?? onDisplay.map { BarAction(label: displayLabel, icon: "slider.horizontal.3", selected: displaySelected, id: "display", action: $0) }, index: 3)
            slot(onMore.map { BarAction(label: "More", icon: "ellipsis", selected: moreSelected, action: $0) }, index: 4)
        }
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .background(colors.surfaceContainerLow.ignoresSafeArea(edges: appliesBottomInset ? [.bottom, .horizontal] : []))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shelf-bar")
    }

    @ViewBuilder private func slot(_ action: BarAction?, index: Int) -> some View {
        if let action {
            Button(action: action.action) {
                VStack(spacing: 2) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14).fill(action.selected ? colors.primary : .clear)
                        Group {
                            if action.icon.isEmpty {
                                ShelfIcon().stroke(style: StrokeStyle(lineWidth: 2 * 22 / 24, lineCap: .round, lineJoin: .round))
                            } else {
                                Image(systemName: action.icon).resizable().scaledToFit().fontWeight(.medium)
                            }
                        }
                        .frame(width: 22, height: 22)
                        .foregroundStyle(action.selected ? colors.onPrimary : colors.onSurface)
                    }
                    .frame(width: 52, height: 28)
                    Text(action.label)
                        .font(.system(size: 10, weight: action.selected ? .bold : .medium))
                        .tracking(1.5)
                        .lineLimit(1)
                        .foregroundStyle(colors.onSurface)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    if focusedPlace == index {
                        RoundedRectangle(cornerRadius: ShelfShape.medium).strokeBorder(colors.primary, lineWidth: 2).padding(3)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(action.description ?? action.label)
            .accessibilityAddTraits(action.selected ? [.isButton, .isSelected] : [.isButton])
            .accessibilityIdentifier("bar-\(action.id ?? action.label.lowercased())")
        } else {
            Color.clear.frame(maxWidth: .infinity)
        }
    }
}

/// Three books standing on a shelf, on Android's 24 by 24 grid.
struct ShelfIcon: Shape {
    nonisolated func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        for (from, to) in [(point(3, 20), point(21, 20)), (point(6, 4), point(6, 20)), (point(11, 4), point(11, 20)), (point(15, 7), point(19, 20))] {
            path.move(to: from)
            path.addLine(to: to)
        }
        return path
    }
}

/// A panel that opens directly above the bar: Display settings, the More list. It has a title and
/// its rows, and nothing else. A tap outside, or the same bar place again, closes it.
struct BarPanel<Content: View>: View {
    var title: String
    /// For content with no scroll view of its own. Where it is taller than the room above the bar,
    /// as on a phone on its side, it scrolls, so the title and the bar stay on screen.
    var scrollsWhenTall = false
    @ViewBuilder var content: () -> Content

    @Environment(\.appColors) private var colors

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).shelfText(.titleMedium)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
                .accessibilityLabel("\(title) panel")
                .accessibilityAddTraits(.isHeader)
            if scrollsWhenTall {
                ViewThatFits(in: .vertical) {
                    VStack(alignment: .leading, spacing: 0) { content() }
                    ScrollView { VStack(alignment: .leading, spacing: 0) { content() } }
                }
            } else {
                content()
            }
        }
        .padding(.top, 14)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(colors.onSurface)
        .background(colors.surfaceContainerLow, in: UnevenRoundedRectangle(topLeadingRadius: 18, topTrailingRadius: 18))
        .inputFocusScope()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("panel-\(title.lowercased())")
    }
}

/// One row of a `BarPanel` list: an icon, what it does, and optionally its current state.
struct BarPanelRow: View {
    /// An SF Symbol name.
    var icon: String
    var label: String
    var value: String?
    var selected = false
    var action: () -> Void

    @Environment(\.appColors) private var colors

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                Image(systemName: icon).resizable().scaledToFit().frame(width: 22, height: 22)
                    .foregroundStyle(selected ? colors.primary : colors.onSurface)
                Text(label).shelfText(.bodyLarge)
                    .foregroundStyle(selected ? colors.primary : colors.onSurface)
                    .padding(.leading, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let value {
                    Text(value).shelfText(.bodyMedium).foregroundStyle(colors.onSurface.opacity(0.72))
                }
            }
            .padding(.horizontal, 20)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .inputFocus(action: action)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value ?? "")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("row-\(label.lowercased().replacingOccurrences(of: " ", with: "-"))")
    }
}

/// The dim layer behind an open `BarPanel`. A tap on it closes the panel and does nothing else.
struct BarScrim: View {
    var onDismiss: () -> Void

    var body: some View {
        Color.black.opacity(0.32)
            .contentShape(Rectangle())
            .onTapGesture(perform: onDismiss)
            .accessibilityElement()
            .accessibilityLabel("Close")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.escape, onDismiss)
            .accessibilityIdentifier("panel-scrim")
    }
}
