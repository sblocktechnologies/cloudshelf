import SwiftUI

extension AppModel {
    /// Opens the item a widget cover or a `cloudshelf://open/<id>` link names, as Android's
    /// `openFromShelf` does for the item of a widget tap. The item is the one opened before: a
    /// single track plays its album from that track, and an episode plays within its series.
    /// What cannot open here shows "Open More details for available actions" and stays put.
    func openFromLink(_ item: MediaItem, store: ShelfStore, openWindow: OpenWindowAction) {
        Task {
            // The shelf's copy of the catalog follows the app's a moment later.
            for _ in 0..<30 where store.item(item.id) == nil { try? await Task.sleep(for: .milliseconds(100)) }
            guard let object = store.item(item.id) else { return open(item, openWindow: openWindow) }
            switch LinkOpening.action(for: object) {
            case .message(let text): ShelfMessages.shared.show(text)
            case .episode:
                recents.record(item.id)
                showReader(item.id, openWindow: openWindow)
            case .shelf: openFromShelf(object, store: store, openWindow: openWindow)
            }
        }
    }
}

/// What a link to one item does. Pure, for tests.
nonisolated enum LinkOpening {
    enum Action: Equatable {
        /// The shelf's own open for the kind: reader, game, album from this track, notebook.
        case shelf
        /// This episode in the player, which queues its series.
        case episode
        case message(String)
    }

    static let unavailable = "Open More details for available actions"

    static func action(for item: ShelfItem) -> Action {
        guard ShelfRules.canOpen(item) else { return .message(unavailable) }
        return item.kind == .anime ? .episode : .shelf
    }
}
