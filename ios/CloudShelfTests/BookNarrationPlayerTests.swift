import Foundation
import Testing
@testable import CloudShelf

@Suite struct BookNarrationPlayerTests {
    private static let audio = String(repeating: "a", count: 64)
    private static let source = String(repeating: "B", count: 64)
    private static let server = URL(string: "https://shelf.example:8765")!
    private static let token = ["Authorization": "Bearer secret"]

    private func defaults() -> UserDefaults {
        let name = "BookNarrationPlayerTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func start(_ player: BookNarrationPlayer, itemID: String = "book", audio: String = BookNarrationPlayerTests.audio,
                       source: String = BookNarrationPlayerTests.source) -> Bool {
        player.start(app: AppModel(loadSaved: false), itemID: itemID, url: URL(string: "https://shelf.example:8765/a")!,
                     audioSha256: audio, sourceSha256: source, title: "Book", narrator: "N", artworkURL: nil,
                     positionMs: 0, speed: 1, durationMs: 10_000)
    }

    @Test func startRefusesBlankIdsAndBadHashes() {
        let player = BookNarrationPlayer(defaults: defaults())
        #expect(!start(player, itemID: ""))
        #expect(!start(player, itemID: "   "))
        #expect(!start(player, audio: "abc"))
        #expect(!start(player, audio: String(repeating: "g", count: 64)))
        #expect(!start(player, audio: Self.audio + "a"))
        #expect(!start(player, source: ""))
        #expect(!start(player, source: String(repeating: "z", count: 64)))
        // A refused start loads nothing.
        #expect(player.itemID == nil)
        #expect(player.audioSha256 == nil)
        #expect(!player.playWhenReady)
        #expect(!player.holds(itemID: "book", audioSha256: nil))
        let url = URL(string: "https://shelf.example/a")!
        #expect(BookNarrationPlayer.accepts(itemID: "book", url: url, audioSha256: Self.audio, sourceSha256: Self.source))
        #expect(BookNarrationPlayer.accepts(itemID: "book", url: url, audioSha256: Self.audio.uppercased(), sourceSha256: Self.source))
    }

    /// What one request of a recording carries: the pin from here, the token by the stream loader's rule.
    private static func headers(_ address: String, audio: String = audio) -> [String: String] {
        let url = URL(string: address)!
        let config = ServerConfig(baseURL: server, token: "secret")
        return StreamLoader.requestHeaders(for: url, config: config, extra: BookNarrationPlayer.pinHeaders(for: url, audioSha256: audio))
    }

    @Test func sameServerGetsTheTokenAndTheRecordingPin() {
        #expect(Self.headers("https://shelf.example:8765/api/v1/items/book/narration/audio", audio: Self.audio.uppercased())
            == ["Authorization": "Bearer secret", "If-Match": "\"sha256-\(Self.audio)\""])
        // Host and scheme compare without case, and a default port equals a written one.
        let plain = StreamLoader.requestHeaders(for: URL(string: "HTTPS://Shelf.Example/a")!,
                                                config: ServerConfig(baseURL: URL(string: "https://shelf.example:443")!, token: "secret"), extra: [:])
        #expect(plain["Authorization"] == "Bearer secret")
    }

    @Test func anotherHostGetsOnlyTheRecordingPin() {
        let pin = ["If-Match": "\"sha256-\(Self.audio)\""]
        for other in ["https://cdn.example:8765/a", "https://shelf.example:9000/a", "http://shelf.example:8765/a", "https://shelf.example/a"] {
            #expect(Self.headers(other) == pin, "\(other)")
        }
        // An unknown recording stays unpinned.
        #expect(Self.headers("https://cdn.example/a", audio: "abc").isEmpty)
    }

    @Test func localFileGetsNoPin() {
        #expect(BookNarrationPlayer.pinHeaders(for: URL(fileURLWithPath: "/tmp/narration.m4a"), audioSha256: Self.audio).isEmpty)
    }

    @Test func savedPositionRoundTrips() {
        let defaults = defaults()
        #expect(BookNarrationPlayer.savedPosition(itemID: "book", audioSha256: Self.audio, defaults: defaults) == nil)
        BookNarrationPlayer.storePosition(itemID: "book", audioSha256: Self.audio.uppercased(), positionMs: 123_456, defaults: defaults)
        #expect(defaults.string(forKey: "cloudshelf_book_narration.itemId") == "book")
        #expect(defaults.string(forKey: "cloudshelf_book_narration.sha256") == Self.audio)
        #expect(defaults.integer(forKey: "cloudshelf_book_narration.positionMs") == 123_456)
        #expect(BookNarrationPlayer.savedPosition(itemID: "book", audioSha256: Self.audio, defaults: defaults) == 123_456)
        #expect(BookNarrationPlayer.savedPosition(itemID: "book", audioSha256: Self.audio.uppercased(), defaults: defaults) == 123_456)
        #expect(BookNarrationPlayer.savedPosition(itemID: "other", audioSha256: Self.audio, defaults: defaults) == nil)
        #expect(BookNarrationPlayer.savedPosition(itemID: "book", audioSha256: Self.source, defaults: defaults) == nil)
        // Only the last recording is kept, as on Android.
        BookNarrationPlayer.storePosition(itemID: "next", audioSha256: Self.audio, positionMs: 0, defaults: defaults)
        #expect(BookNarrationPlayer.savedPosition(itemID: "book", audioSha256: Self.audio, defaults: defaults) == nil)
        #expect(BookNarrationPlayer.savedPosition(itemID: "next", audioSha256: Self.audio, defaults: defaults) == 0)
    }
}
