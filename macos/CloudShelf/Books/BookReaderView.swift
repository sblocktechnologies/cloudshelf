import SwiftUI

enum BookLayoutChoice: String, CaseIterable, Identifiable {
    case automatic = "Book Default", horizontal = "Horizontal", vertical = "Vertical Japanese"
    var id: String { rawValue }

    /// The same choice under Android's names, for the shared layout rule.
    var selection: ReaderLayoutSelection {
        switch self {
        case .automatic: .bookDefault
        case .horizontal: .horizontal
        case .vertical: .verticalJapanese
        }
    }
}

struct BookReaderView: View {
    let item: MediaItem
    @Environment(AppModel.self) private var app
    @State private var localURL: URL?
    @State private var progress: Double = 0
    @State private var message: String?

    var body: some View {
        #if os(macOS)
        macBody
        #else
        // The iOS text reader opens the file itself, with Android's loading screen and checks.
        BookReaderScreen(item: item)
        #endif
    }

    private var macBody: some View {
        Group {
            if let localURL, let file = item.primaryFile {
                EpubReaderView(item: item, url: localURL, sha: file.sha256)
            } else if let message {
                ContentUnavailableView("Could not open this book", systemImage: "exclamationmark.triangle", description: Text(message))
            } else {
                LoadingView(title: "Opening \(item.title)", detail: "Downloading the book", progress: progress)
            }
        }
        .windowMinSize(width: 600, height: 500)
        .task { await download() }
    }

    private func download() async {
        app.recents.record(item.id)
        // A verified offline copy opens without the network.
        if let offline = app.offline.localPrimary(item) { localURL = offline; return }
        guard item.primaryFile != nil else { message = "This book has no file."; return }
        do {
            // The offline store keeps the copy, so the book opens without the network next time.
            localURL = try await app.offline.open(item) { value in
                Task { @MainActor in progress = value }
            }
        } catch {
            message = error.localizedDescription
        }
    }
}

/// A PDF's text edition in the text reader: the Mac's window reader, or the iOS reader screen.
struct BookTextEditionView: View {
    let item: MediaItem
    let url: URL
    /// The PDF's SHA-256, which the place is synced under.
    let sha: String
    let pdf: PDFTextBinding

    var body: some View {
        #if os(macOS)
        EpubReaderView(item: item, url: url, sha: sha, pdf: pdf)
        #else
        BookReaderScreen(item: item, pdf: BookReaderModel.PDFTextSource(url: url, sha: sha, binding: pdf))
        #endif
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
