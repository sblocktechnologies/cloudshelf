import SwiftUI

@main
struct CloudShelfApp: App {
    @State private var app = AppModel()

    /// True when the app hosts the unit tests: it then opens no window, so a test run shows nothing.
    static let isHostingTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil
        || NSClassFromString("XCTestCase") != nil

    init() {
        // Older reader settings carry over once: the Dark, Sepia or Light theme and the layouts.
        ReaderThemeSetting.migrate()
        ReaderLayoutMigration.migrate()
        if Self.isHostingTests { return }
        GamepadBridge.shared.start()
    }

    var body: some Scene {
        WindowGroup("CloudShelf", id: "main") {
            RootView()
                .environment(app)
                .frame(minWidth: 900, minHeight: 600)
                .preferredColorScheme(.dark)
        }
        .defaultLaunchBehavior(Self.isHostingTests ? .suppressed : .automatic)
        .commands { AppCommands(app: app) }

        WindowGroup("Reader", id: "reader", for: String.self) { $itemID in
            ReaderWindow(itemID: itemID)
                .environment(app)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1100, height: 800)
        // A reader reopened by macOS has no item to show, so readers start fresh.
        .restorationBehavior(.disabled)

        Window("Now Playing", id: "now-playing") {
            NowPlayingView()
                .environment(app)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 420, height: 640)
        .restorationBehavior(.disabled)

        Settings {
            SettingsView()
                .environment(app)
        }
    }
}

struct AppCommands: Commands {
    let app: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Button("Refresh Library") { Task { await app.refresh() } }
                .keyboardShortcut("r")
        }
        CommandMenu("Playback") {
            Button(app.music.isPlaying ? "Pause" : "Play") { app.music.togglePlay() }
                .keyboardShortcut("p")
            Button("Next Track") { app.music.next() }
                .keyboardShortcut(.rightArrow, modifiers: [.command])
            Button("Previous Track") { app.music.previous() }
                .keyboardShortcut(.leftArrow, modifiers: [.command])
            Divider()
            Button("Show Now Playing") { openWindow(id: "now-playing") }
                .keyboardShortcut("p", modifiers: [.command, .shift])
        }
    }
}

/// Picks the reader or player for an item opened in its own window.
struct ReaderWindow: View {
    let itemID: String?
    @Environment(AppModel.self) private var app

    var body: some View {
        if let itemID, let item = app.item(itemID) {
            Group {
                switch item.type {
                // A PDF from either library opens in the PDF reader.
                // (Each pattern needs its own `where`: with one, every comic, CBZ too, went to the PDF reader.)
                case .comic where item.primaryFile?.isPDF == true, .book where item.primaryFile?.isPDF == true: PDFReaderView(item: item)
                case .comic: ComicReaderView(item: item)
                case .book: BookReaderView(item: item)
                case .anime: VideoPlayerView(item: item)
                case .notebook: NotebookView(item: item)
                default: ContentUnavailableView("Nothing to open", systemImage: item.type.symbol)
                }
            }
            .navigationTitle(item.title)
        } else if app.isLoading || app.libraries.isEmpty {
            LoadingView(title: "Loading your library")
                .frame(minWidth: 400, minHeight: 300)
                .task { if app.libraries.isEmpty { await app.refresh() } }
        } else {
            ContentUnavailableView("This item is no longer in the library", systemImage: "questionmark.folder")
        }
    }
}
