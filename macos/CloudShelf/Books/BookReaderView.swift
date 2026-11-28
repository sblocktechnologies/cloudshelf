import SwiftUI

enum BookLayoutChoice: String, CaseIterable, Identifiable {
    case automatic = "Book Default", horizontal = "Horizontal", vertical = "Vertical Japanese"
    var id: String { rawValue }
}

struct BookReaderView: View {
    let item: MediaItem
    @Environment(AppModel.self) private var app
    @State private var localURL: URL?
    @State private var progress: Double = 0
    @State private var message: String?

    var body: some View {
        Group {
            if let localURL, let file = item.primaryFile {
                EpubReaderView(item: item, url: localURL, sha: file.sha256)
            } else if let message {
                ContentUnavailableView("Could not open this book", systemImage: "exclamationmark.triangle", description: Text(message))
            } else {
                LoadingView(title: "Opening \(item.title)", detail: "Downloading the book", progress: progress)
            }
        }
        .frame(minWidth: 600, minHeight: 500)
        .task { await download() }
    }

    private func download() async {
        app.recents.record(item.id)
        // A verified offline copy opens without the network.
        if let offline = app.offline.localPrimary(item) { localURL = offline; return }
        guard let client = app.client, let file = item.primaryFile else { message = "This book has no file."; return }
        do {
            localURL = try await Downloads.verifiedCopy(of: file, in: "books", client: client) { value in
                Task { @MainActor in progress = value }
            }
        } catch {
            message = error.localizedDescription
        }
    }
}

extension Color {
    init(hex: String) {
        let value = UInt64(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
        let hasAlpha = hex.count > 7
        let r = Double((value >> (hasAlpha ? 24 : 16)) & 0xff) / 255
        let g = Double((value >> (hasAlpha ? 16 : 8)) & 0xff) / 255
        let b = Double((value >> (hasAlpha ? 8 : 0)) & 0xff) / 255
        let a = hasAlpha ? Double(value & 0xff) / 255 : 1
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }
}
