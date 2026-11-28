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
        completion(RecentTimelineEntry(date: Date(), snapshot: WidgetSnapshot.load()))
    }

    /// The app reloads timelines whenever Recent changes, so no periodic refresh is needed.
    func getTimeline(in context: Context, completion: @escaping (Timeline<RecentTimelineEntry>) -> Void) {
        completion(Timeline(entries: [RecentTimelineEntry(date: Date(), snapshot: WidgetSnapshot.load())], policy: .never))
    }
}

/// Recently opened covers, matching Android's launcher widgets. Each cover opens its item directly;
/// only Open Library opens the shelf.
struct RecentWidgetView: View {
    let entry: RecentTimelineEntry
    @Environment(\.widgetFamily) private var family

    private var entries: [WidgetSnapshot.Entry] { entry.snapshot?.entries ?? [] }

    var body: some View {
        Group {
            if entries.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "books.vertical").font(.title)
                    Text("Open something in CloudShelf").font(.caption).multilineTextAlignment(.center)
                }
                .foregroundStyle(.secondary)
            } else {
                switch family {
                case .systemSmall: cover(entries[0], showsTitle: true)
                case .systemLarge: large
                default: row(Array(entries.prefix(3)))
                }
            }
        }
        .containerBackground(Color(red: 0.07, green: 0.07, blue: 0.08), for: .widget)
    }

    private func row(_ items: [WidgetSnapshot.Entry]) -> some View {
        HStack(alignment: .bottom, spacing: 12) {
            ForEach(items, id: \.self) { cover($0, showsTitle: true) }
        }
    }

    /// Five covers and an Open Library tile in three columns by two rows.
    private var large: some View {
        let items = Array(entries.prefix(5))
        return Grid(horizontalSpacing: 12, verticalSpacing: 14) {
            GridRow { ForEach(items.prefix(3), id: \.self) { cover($0, showsTitle: true) } }
            GridRow {
                ForEach(items.dropFirst(3), id: \.self) { cover($0, showsTitle: true) }
                Link(destination: URL(string: "cloudshelf://library")!) {
                    VStack(spacing: 6) {
                        Image(systemName: "books.vertical.fill").font(.title2)
                        Text("Open Library").font(.caption.weight(.medium))
                    }
                    .foregroundStyle(Color(red: 0.86, green: 0.69, blue: 0.32))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func cover(_ item: WidgetSnapshot.Entry, showsTitle: Bool) -> some View {
        Link(destination: WidgetSnapshot.openURL(for: item.openItemID)) {
            VStack(spacing: 4) {
                art(item)
                    .aspectRatio(item.aspectRatio, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                    .shadow(color: .black.opacity(0.5), radius: 4, y: 3)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                if showsTitle {
                    Text(item.title).font(.caption2).lineLimit(1).foregroundStyle(.white.opacity(0.85))
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private func art(_ item: WidgetSnapshot.Entry) -> some View {
        if let name = item.coverFile, let url = WidgetSnapshot.container?.appendingPathComponent("covers/\(name)"),
           let image = NSImage(contentsOf: url) {
            Image(nsImage: image).resizable()
        } else {
            // A title card in a colour derived from the title, never the app icon.
            let hue = Double(item.title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 360 }) / 360
            ZStack {
                Color(hue: hue, saturation: 0.45, brightness: 0.35)
                Text(item.title).font(.caption2.weight(.semibold)).multilineTextAlignment(.center).padding(4)
                    .foregroundStyle(.white)
            }
        }
    }
}

@main
struct RecentWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "RecentlyOpened", provider: RecentProvider()) { entry in
            RecentWidgetView(entry: entry)
        }
        .configurationDisplayName("Recently Opened")
        .description("Covers from your CloudShelf Recent shelf. Click one to open it.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
