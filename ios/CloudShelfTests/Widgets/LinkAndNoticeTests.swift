import Foundation
import Testing
@testable import CloudShelf

/// What a widget cover or a `cloudshelf://open/<id>` link does, per kind (`openFromShelf` on Android).
@Suite struct LinkOpeningTests {
    private typealias F = ShelfFixtures

    @Test func eachKindOpensAsAndroidDoesFromAWidget() {
        #expect(LinkOpening.action(for: F.book("b")) == .shelf)
        #expect(LinkOpening.action(for: F.comic("c")) == .shelf)
        #expect(LinkOpening.action(for: F.notebook()) == .shelf)
        // A track plays its album from that track, through the shelf's play decision.
        #expect(LinkOpening.action(for: F.track("t", album: "x", number: 3)) == .shelf)
        // An episode opens the player on that episode, not on the series' first.
        #expect(LinkOpening.action(for: F.episode("e", episode: 4)) == .episode)
        #expect(LinkOpening.action(for: F.game("gba", local: true)) == .shelf)
    }

    @Test func whatCannotOpenHereSaysSo() {
        let message = LinkOpening.Action.message("Open More details for available actions")
        #expect(LinkOpening.action(for: F.game("gba", local: false)) == message)
        #expect(LinkOpening.action(for: F.game("ps2", local: true)) == message)
        #expect(LinkOpening.action(for: F.movie()) == message)
        #expect(LinkOpening.action(for: F.book("m", filename: "m.mobi")) == message)
    }
}

@Suite struct DownloadNoticeTests {
    @Test func gamesAndCompleteBooksNotifyAndTheRestDoNot() {
        #expect(DownloadNotifications.notice(medium: .game, itemTitle: "Pocket Quest", error: nil)
            == .init(title: "Game downloaded", body: "Pocket Quest", thread: "game-downloads"))
        #expect(DownloadNotifications.notice(medium: .game, itemTitle: "Pocket Quest", error: "SHA-256 verification failed for a.gba")
            == .init(title: "Game download failed", body: "Pocket Quest: SHA-256 verification failed for a.gba", thread: "game-downloads"))
        #expect(DownloadNotifications.notice(medium: .book, itemTitle: "Dune", error: nil)
            == .init(title: "Complete book downloaded", body: "Dune", thread: "cloudshelf-offline-books"))
        #expect(DownloadNotifications.notice(medium: .book, itemTitle: "Dune", error: "x")?.title == "Book download failed")
        // Comic and music downloads post nothing on Android.
        #expect(DownloadNotifications.notice(medium: .pages, itemTitle: "Comic", error: nil) == nil)
        #expect(DownloadNotifications.notice(medium: .music, itemTitle: "Track", error: "x") == nil)
    }
}

@Suite struct SceneRestorationTests {
    @Test func onlyScreensAndroidRecreatesComeBack() {
        #expect(SceneRestoration.restores(.book) && SceneRestoration.restores(.comic) && SceneRestoration.restores(.notebook) && SceneRestoration.restores(.anime))
        // Music is the player's saved queue. A game is another app.
        #expect(!SceneRestoration.restores(.music) && !SceneRestoration.restores(.game) && !SceneRestoration.restores(.movie))
    }
}
