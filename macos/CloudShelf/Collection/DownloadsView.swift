import SwiftUI

/// Everything kept on this Mac, grouped like the sidebar, with sizes and Remove.
struct DownloadsView: View {
    @Environment(AppModel.self) private var app
    @State private var confirmRemoveAll = false

    private struct Row: Identifiable {
        let id: String
        let item: MediaItem?
        let bytes: Int64
    }

    var body: some View {
        let offline = app.offline
        let rows = offline.downloadedIDs()
            .map { Row(id: $0, item: app.item($0), bytes: offline.bytesOnDisk(itemID: $0)) }
            .sorted { ($0.item?.sortKey ?? "~") < ($1.item?.sortKey ?? "~") }
        let total = rows.reduce(0) { $0 + $1.bytes }
        let active = offline.transfers.keys.compactMap(app.item)
        let groups = Dictionary(grouping: rows) { $0.item?.type ?? .unknown }
        List {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(rows.count) items on this Mac").font(.title3.weight(.semibold))
                        Text(ByteCountFormatter.string(fromByteCount: total, countStyle: .file)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.open(offline.root) }
                    Button("Remove All", role: .destructive) { confirmRemoveAll = true }.disabled(rows.isEmpty)
                }
                .padding(.vertical, 4)
            }
            if !active.isEmpty {
                Section("Downloading") {
                    ForEach(active) { item in
                        HStack {
                            DownloadThumb(item: item)
                            Text(item.title).lineLimit(1)
                            Spacer()
                            OfflineBadge(items: [item])
                            Button("Cancel") { offline.cancel([item]) }.buttonStyle(.borderless)
                        }
                    }
                }
            }
            ForEach(MediaType.allCases, id: \.self) { type in
                if let list = groups[type], !list.isEmpty {
                    Section(type == .unknown ? "No longer in the library" : type.displayName) {
                        ForEach(list) { row in
                            HStack(spacing: 12) {
                                if let item = row.item { DownloadThumb(item: item) }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.item?.title ?? row.id).lineLimit(1)
                                    if let subtitle = row.item?.subtitle {
                                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: row.bytes, countStyle: .file))
                                    .monospacedDigit().foregroundStyle(.secondary)
                                Button("Remove", role: .destructive) { offline.remove(itemID: row.id) }
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
            if rows.isEmpty && active.isEmpty {
                Text("Nothing is downloaded yet. Right-click a comic, book, game, album or track and choose Download.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Downloads")
        .confirmationDialog("Remove every download from this Mac?", isPresented: $confirmRemoveAll) {
            Button("Remove All", role: .destructive) { rows.forEach { offline.remove(itemID: $0.id) } }
        } message: {
            Text("Reading progress and saves are kept. Items stay in the library and can be downloaded again.")
        }
    }
}

private struct DownloadThumb: View {
    let item: MediaItem

    var body: some View {
        RemoteImage(url: item.cover, maxPixel: 120) { GeneratedCover(title: item.title) }
            .aspectRatio(item.aspectRatio, contentMode: .fit)
            .frame(width: 34, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}
