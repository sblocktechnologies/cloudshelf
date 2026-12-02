import Foundation
import Testing
@testable import CloudShelf

/// The Now playing widget against the player: its Play with nothing loaded, and its file when the
/// process ends or starts. Part of the queue suite, which owns the saved queue's key.
extension MusicPlayerQueueTests {
    private static func model(_ tracks: [MediaItem]) -> AppModel {
        let app = AppModel(loadSaved: false)
        let library = Library(id: "music", name: "Music", type: .music)
        app.install(CatalogCache.Snapshot(libraries: [library], catalogs: ["music": LibraryCatalog(library: library, revision: "1", items: tracks)]))
        return app
    }

    private static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("widget-music-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func theWidgetsPlayBringsBackASavedQueueOfAnyAge() {
        let tracks = ["a", "b", "c"].map { Self.track($0) }
        // Last played a day ago: too old to come back at launch.
        let old = QueueSnapshot(trackIDs: ["a", "b", "c"], index: 1, positionMs: 42_000, shuffle: false, repeatMode: 0,
                                playedAtMs: MusicPlayer.nowMs - 86_400_000)
        UserDefaults.standard.set(old.encoded(), forKey: QueueSnapshot.key)
        let app = Self.model(tracks)
        let music = app.music
        #expect(music.current == nil)
        #expect(music.resumeSavedQueue())
        #expect(music.queue.map(\.id) == ["a", "b", "c"] && music.current?.id == "b")
        #expect(music.position == 42)
        // It counts as played now, so the idle rule does not close it at once.
        #expect(!music.closeIfIdle())
        // With a queue loaded it changes nothing.
        #expect(music.resumeSavedQueue() && music.current?.id == "b")
        music.stop()
        // Nothing saved: nothing to bring back.
        #expect(!music.resumeSavedQueue())
    }

    @Test func aTrackLeftInTheWidgetsFileGoesWhenNothingIsLoaded() throws {
        UserDefaults.standard.removeObject(forKey: QueueSnapshot.key)
        let container = try Self.folder()
        defer { try? FileManager.default.removeItem(at: container) }
        let file = container.appendingPathComponent(MusicWidgetSnapshot.fileName)
        // What a process the system ended leaves behind: a track, shown as playing.
        let stale = MusicWidgetSnapshot(title: "Track a", artist: "Artist", playing: true, coverFile: nil)
        try JSONEncoder().encode(stale).write(to: file)

        let app = Self.model([Self.track("a")])
        let publisher = WidgetPublisher()
        publisher.container = container
        var reloads: [String?] = []
        publisher.reload = { reloads.append($0) }
        publisher.app = app
        publisher.musicLaunched()
        #expect(MusicWidgetSnapshot.load(from: container) == nil)
        #expect(reloads == [MusicWidgetSnapshot.kind])
        // Once per launch.
        try JSONEncoder().encode(stale).write(to: file)
        publisher.musicLaunched()
        #expect(MusicWidgetSnapshot.load(from: container) == stale)
    }

    @Test func theWidgetGoesBackToItsEmptyTextWhenTheProcessEnds() throws {
        let container = try Self.folder()
        defer { try? FileManager.default.removeItem(at: container) }
        let file = container.appendingPathComponent(MusicWidgetSnapshot.fileName)
        try JSONEncoder().encode(MusicWidgetSnapshot(title: "Track a", artist: "Artist", playing: true, coverFile: nil)).write(to: file)
        let publisher = WidgetPublisher()
        publisher.container = container
        publisher.reload = { _ in }
        publisher.musicEnded()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}
