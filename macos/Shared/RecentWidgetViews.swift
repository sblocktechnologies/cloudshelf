import SwiftUI
import WidgetKit

struct RecentTimelineEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

struct RecentProvider: TimelineProvider {
    func placeholder(in context: Context) -> RecentTimelineEntry {
        RecentTimelineEntry(date: Date(), snapshot: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (RecentTimelineEntry) -> Void) {
        completion(Self.entry())
    }

    /// The app reloads timelines on every recorded open, so there is no timed refresh, as on Android.
    func getTimeline(in context: Context, completion: @escaping (Timeline<RecentTimelineEntry>) -> Void) {
        completion(Self.timeline())
    }

    static func entry(container: URL? = WidgetSnapshot.container) -> RecentTimelineEntry {
        RecentTimelineEntry(date: Date(), snapshot: WidgetSnapshot.load(from: container))
    }

    static func timeline(container: URL? = WidgetSnapshot.container) -> Timeline<RecentTimelineEntry> {
        Timeline(entries: [entry(container: container)], policy: .never)
    }
}

/// Android's three Recently opened layouts.
nonisolated enum RecentWidgetVariant: String, CaseIterable, Sendable {
    /// 3×1: five flat covers in a row and OPEN.
    case compact
    /// 3×3: a header, five tilted covers and the Open Library tile.
    case large
    /// Tall: a header, eleven tilted covers and the Open Library tile.
    case tall

    var kind: String {
        switch self {
        case .compact: "RecentlyOpened"
        case .large: "RecentlyOpenedLarge"
        case .tall: "RecentlyOpenedTall"
        }
    }

    var name: String {
        switch self {
        case .compact: "Recently opened 3×1"
        case .large: "Recently opened 3×3"
        case .tall: "Recently opened tall"
        }
    }

    var summary: String {
        self == .tall ? "Eleven recently opened CloudShelf items" : "Five recently opened CloudShelf items"
    }

    var limit: Int { self == .tall ? WidgetSnapshot.tallLimit : WidgetSnapshot.limit }

    var family: WidgetFamily {
        switch self {
        case .compact: .systemMedium
        case .large: .systemLarge
        // The widest family. iPad and the Mac have it; an iPhone does not offer this widget.
        case .tall: .systemExtraLarge
        }
    }

    /// Columns of the grid. The tall widget is three wide on Android; the extra large family is
    /// wider than tall, so its twelve cells are four across.
    var columns: Int { self == .tall ? 4 : 3 }

    /// The entries this layout shows, newest first.
    func entries(_ snapshot: WidgetSnapshot?) -> [WidgetSnapshot.Entry] {
        Array((snapshot?.entries ?? []).prefix(limit))
    }

    /// Where each cover leads, in slot order.
    func links(_ snapshot: WidgetSnapshot?) -> [URL] { entries(snapshot).map { WidgetSnapshot.openURL(for: $0.itemID) } }
}

nonisolated enum RecentWidgetStyle {
    static let emptyText = "Open something in CloudShelf to add it here"
    static let title = Color(red: 0xF5 / 255, green: 0xF9 / 255, blue: 1)
    static let muted = Color(red: 0xBF / 255, green: 0xD7 / 255, blue: 0xF4 / 255)
    /// `widget_recent_background.xml`: `#E0121C29` to `#D9080D14`, top to bottom.
    static let background = LinearGradient(colors: [
        Color(red: 0x12 / 255, green: 0x1C / 255, blue: 0x29 / 255).opacity(0xE0 / 255.0),
        Color(red: 0x08 / 255, green: 0x0D / 255, blue: 0x14 / 255).opacity(0xD9 / 255.0),
    ], startPoint: .top, endPoint: .bottom)
}

/// One of the three layouts, drawn from the snapshot the app wrote.
struct RecentWidgetView: View {
    let variant: RecentWidgetVariant
    let snapshot: WidgetSnapshot?
    var container: URL? = WidgetSnapshot.container

    private var entries: [WidgetSnapshot.Entry] { variant.entries(snapshot) }

    var body: some View {
        Group {
            if variant == .compact { compact } else { grid }
        }
        .containerBackground(for: .widget) { RecentWidgetStyle.background }
    }

    // MARK: 3×1

    private var compact: some View {
        HStack(spacing: 0) {
            if entries.isEmpty {
                empty(lines: 2).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                    cover(entry, position: index, tilted: false).padding(.trailing, 2)
                }
            }
            Link(destination: CloudShelfLink.app.widgetURL) {
                Text("OPEN").font(.system(size: 11, weight: .bold)).foregroundStyle(RecentWidgetStyle.title)
                    .frame(width: 42).frame(maxHeight: .infinity)
            }
            .padding(.leading, 5)
            .accessibilityLabel("Open CloudShelf")
        }
        .padding(6)
    }

    // MARK: 3×3 and tall

    private var grid: some View {
        VStack(spacing: 0) {
            Text("Recently opened").font(.system(size: 14, weight: .bold)).foregroundStyle(RecentWidgetStyle.title)
                .padding(.horizontal, 3)
                .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28, alignment: .leading)
            ZStack {
                if entries.isEmpty { empty(lines: 3).padding(12) }
                VStack(spacing: 0) {
                    let cells = variant.limit + 1
                    ForEach(0..<(cells / variant.columns), id: \.self) { row in
                        HStack(spacing: 0) {
                            ForEach(0..<variant.columns, id: \.self) { column in
                                cell(row * variant.columns + column)
                            }
                        }
                    }
                }
            }
        }
        .padding(8)
    }

    /// A cover, an empty place kept for one, or the Open Library tile in the last cell.
    @ViewBuilder private func cell(_ index: Int) -> some View {
        if index == variant.limit {
            Link(destination: CloudShelfLink.app.widgetURL) {
                VStack(spacing: 0) {
                    Image("CloudShelfLogo").resizable().widgetAccentedRenderingMode(.fullColor).scaledToFit().frame(width: 36, height: 36)
                    Text("Open Library").font(.system(size: 11, weight: .bold)).foregroundStyle(RecentWidgetStyle.title)
                        .lineLimit(2).multilineTextAlignment(.center).frame(maxWidth: .infinity)
                }
                .padding(4)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(1)
            .accessibilityLabel("Open CloudShelf")
        } else if entries.indices.contains(index) {
            cover(entries[index], position: index, tilted: true)
        } else {
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Parts

    private func cover(_ entry: WidgetSnapshot.Entry, position: Int, tilted: Bool) -> some View {
        Link(destination: WidgetSnapshot.widgetURL(for: entry.itemID)) {
            picture(entry, position: position, tilted: tilted)
                .resizable().widgetAccentedRenderingMode(.fullColor).scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityLabel("Open \(entry.title)")
    }

    /// The picture the app drew. Without it, the title card, never the app icon.
    private func picture(_ entry: WidgetSnapshot.Entry, position: Int, tilted: Bool) -> Image {
        let file = tilted ? "\(WidgetSnapshot.gridFolder)/\(entry.tiltedFile(position: position))" : "\(WidgetSnapshot.compactFolder)/\(entry.flatFile)"
        if let url = container?.appendingPathComponent(file), let image = WidgetPictures.image(url) { return image }
        let card = WidgetCoverRenderer.titleCard(entry.title, scale: 2)
        let drawn = tilted ? card.flatMap { WidgetCoverRenderer.render($0, position: position, scale: 2) } : card
        return drawn.map { Image(decorative: $0, scale: 2) } ?? Image(systemName: "book.closed")
    }

    private func empty(lines: Int) -> some View {
        Text(RecentWidgetStyle.emptyText).font(.system(size: 12)).foregroundStyle(RecentWidgetStyle.muted)
            .multilineTextAlignment(.center).lineLimit(lines)
    }
}

nonisolated enum WidgetPictures {
    static func image(_ url: URL) -> Image? {
        #if os(macOS)
        NSImage(contentsOf: url).map(Image.init(nsImage:))
        #else
        UIImage(contentsOfFile: url.path).map(Image.init(uiImage:))
        #endif
    }
}
