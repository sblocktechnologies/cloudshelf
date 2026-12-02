import SwiftUI

/// Brings back the open reader after the system ended the app, as Android recreates the reader,
/// notebook or player activity that was on top. The open item is kept in the app's defaults.
/// Closing the reader clears it, and so does the app being closed while it runs (the app switcher).
/// The scene's own saved state would fit better, but the simulator did not keep it across an
/// ended process, so it could not be checked.
struct OpenItemRestoration: ViewModifier {
    @Environment(AppModel.self) private var app
    /// What the last run left, read once.
    @State private var pendingID: String?
    @State private var started = false

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard !started else { return }
                started = true
                // A test run or a launch that names its own item starts clean.
                if SceneRestoration.isOff {
                    SceneRestoration.save(openItem: nil)
                } else {
                    pendingID = SceneRestoration.savedItemID
                    SceneRestoration.shared.rapidReaderItemID = SceneRestoration.savedRapidReader ? pendingID : nil
                    restore()
                }
            }
            .onChange(of: app.itemsByID.count) { restore() }
            .onChange(of: app.presentedReaderID) { _, id in
                guard started else { return }
                if id != pendingID { pendingID = nil }
                SceneRestoration.save(openItem: id)
            }
            .onChange(of: SceneRestoration.shared.rapidReaderOpen) { _, open in SceneRestoration.save(rapidReader: open) }
            // The user closing the app is not the system ending it: the next launch starts on the shelf.
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
                SceneRestoration.save(openItem: nil)
            }
    }

    /// Opens the saved item once the catalog holds it. Nothing is recorded as a new open.
    private func restore() {
        guard let id = pendingID, app.presentedReaderID == nil, let item = app.item(id) else { return }
        pendingID = nil
        guard SceneRestoration.restores(item.type) else { return SceneRestoration.save(openItem: nil) }
        SceneRestoration.shared.restoredItemID = id
        app.presentedReaderID = id
    }
}

/// What the readers and the shell share about restoration.
@Observable
final class SceneRestoration {
    static let shared = SceneRestoration()
    nonisolated static let openItemKey = "shell.openItem"
    nonisolated static let rapidReaderKey = "shell.openItem.rapidReader"

    /// True while the open book shows the rapid reader. The book reader sets it.
    var rapidReaderOpen = false
    /// The book that was in the rapid reader when the app ended. The reader takes it once.
    @ObservationIgnored var rapidReaderItemID: String?
    /// The item this run reopened by itself. The page reader takes it once, for its kept page and zoom.
    @ObservationIgnored var restoredItemID: String?

    /// The kinds Android has an activity for: readers, the notebook and the video player.
    nonisolated static func restores(_ type: MediaType) -> Bool {
        switch type {
        case .book, .comic, .notebook, .anime, .unknown: true
        case .music, .game, .movie: false
        }
    }

    static var savedItemID: String? { UserDefaults.standard.string(forKey: openItemKey) }
    static var savedRapidReader: Bool { UserDefaults.standard.bool(forKey: rapidReaderKey) }

    static func save(openItem id: String?) {
        UserDefaults.standard.set(id, forKey: openItemKey)
        if id == nil { UserDefaults.standard.removeObject(forKey: rapidReaderKey) }
    }

    static func save(rapidReader open: Bool) { UserDefaults.standard.set(open, forKey: rapidReaderKey) }

    static var isOff: Bool {
        LaunchArguments.resetsSettings || LaunchArguments.openItemID != nil || CloudShelfApp.isHostingTests
    }
}

/// On the book reader: keeps whether the rapid reader is open, and reopens it, paused, after the
/// system ended the app (`rsvpMode` in Android's saved instance state).
struct RapidReaderRestoration: ViewModifier {
    let model: BookReaderModel

    func body(content: Content) -> some View {
        content
            .onChange(of: model.rsvpMode, initial: true) { _, open in SceneRestoration.shared.rapidReaderOpen = open }
            .onDisappear { SceneRestoration.shared.rapidReaderOpen = false }
            .task {
                guard SceneRestoration.shared.rapidReaderItemID == model.item.id else { return }
                SceneRestoration.shared.rapidReaderItemID = nil
                // The rapid reader needs a settled page. It opens paused at its own saved word.
                for _ in 0..<100 where !(model.documentReady && !model.loadingPage) { try? await Task.sleep(for: .milliseconds(200)) }
                guard !Task.isCancelled, model.documentReady, !model.rsvpMode else { return }
                model.enterRsvpMode(restoring: true)
            }
    }
}
