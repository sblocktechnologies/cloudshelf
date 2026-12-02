import Foundation
import Testing
@testable import CloudShelf

/// The cases of Android's `MusicQueueTest`.
struct PlayDecisionTests {
    private func decide(_ queued: [String], _ current: String?, _ requested: [String], _ start: String?) -> PlayAction {
        MusicRules.decidePlayAction(queuedIDs: queued, currentID: current, requestedIDs: requested, startID: start)
    }

    @Test func tappingTheCurrentTrackToggles() {
        #expect(decide(["a", "b", "c"], "b", ["a", "b", "c"], "b") == .toggle)
    }

    @Test func tappingAnotherQueuedTrackJumpsToItsQueueIndex() {
        #expect(decide(["a", "b", "c"], "a", ["a", "b", "c"], "c") == .seekTo(2))
        // A reordered queue of the same set is the same collection, and the index is the queue's.
        #expect(decide(["c", "a", "b"], "a", ["a", "b", "c"], "c") == .seekTo(0))
    }

    @Test func aDifferentCollectionReplaces() {
        #expect(decide(["a", "b"], "a", ["x", "y", "z"], "y") == .replace(1))
        #expect(decide([], nil, ["x", "y"], "x") == .replace(0))
        // One extra track, or one missing, is not the same collection.
        #expect(decide(["a", "b", "c", "d"], "a", ["a", "b", "c"], "b") == .replace(1))
        #expect(decide(["a", "b"], "a", ["a", "b", "c"], "b") == .replace(1))
    }

    @Test func collectionPlayResumesOnlyTheQueuedCollection() {
        #expect(decide(["a", "b"], "a", ["a", "b"], nil) == .toggle)
        #expect(decide(["a", "b"], nil, ["a", "b"], nil) == .replace(0))
        #expect(decide(["a", "b"], "a", ["x"], nil) == .replace(0))
    }

    @Test func emptyRequestAndUnknownStart() {
        #expect(decide(["a"], "a", [], "a") == .replace(0))
        #expect(decide(["a"], "a", ["x", "y"], "nope") == .replace(0))
    }
}

struct QueueSnapshotTests {
    @Test func roundTripsAndroidJSON() throws {
        let snapshot = QueueSnapshot(trackIDs: ["id-1", "id-2"], index: 1, positionMs: 42000, shuffle: true, repeatMode: 2, playedAtMs: 1_700_000_000_000)
        let text = snapshot.encoded()
        let object = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(Set(object.keys) == ["tracks", "index", "positionMs", "shuffle", "repeatMode", "playedAtMs"])
        #expect(QueueSnapshot.decode(text) == snapshot)
        let android = #"{"tracks":["id-1","id-2"],"index":1,"positionMs":42000,"shuffle":true,"repeatMode":2,"playedAtMs":1700000000000}"#
        #expect(QueueSnapshot.decode(android) == snapshot)
    }

    @Test func decodeClampsAndDropsJunk() {
        let decoded = QueueSnapshot.decode(#"{"tracks":["a"," ","b"],"index":9,"positionMs":-5,"repeatMode":7}"#)
        #expect(decoded == QueueSnapshot(trackIDs: ["a", "b"], index: 1, positionMs: 0, shuffle: false, repeatMode: 2, playedAtMs: 0))
        #expect(QueueSnapshot.decode(#"{"tracks":[]}"#) == nil)
        #expect(QueueSnapshot.decode("junk") == nil)
        #expect(QueueSnapshot.decode(nil) == nil)
        #expect(QueueSnapshot.decode("null") == nil)
    }

    @Test func freshForTwoHours() {
        let snapshot = QueueSnapshot(trackIDs: ["a"], index: 0, positionMs: 0, shuffle: false, repeatMode: 0, playedAtMs: 1_000_000)
        let limit: Int64 = 1_000_000 + MusicRules.idleQueueTimeoutMs
        #expect(MusicRules.idleQueueTimeoutMs == 7_200_000)
        #expect(snapshot.isFresh(nowMs: limit - 1))
        #expect(!snapshot.isFresh(nowMs: limit))
        // Without a played time the snapshot is stale.
        #expect(!QueueSnapshot(trackIDs: ["a"], index: 0, positionMs: 0, shuffle: false, repeatMode: 0).isFresh(nowMs: 1_700_000_000_000))
    }

    @Test func repeatModesUseMedia3Integers() {
        #expect(MusicPlayer.RepeatMode.off.media3 == 0)
        #expect(MusicPlayer.RepeatMode.one.media3 == 1)
        #expect(MusicPlayer.RepeatMode.all.media3 == 2)
        for mode in [MusicPlayer.RepeatMode.off, .one, .all] { #expect(MusicPlayer.RepeatMode(media3: mode.media3) == mode) }
    }
}

struct PlayOrderTests {
    /// A generator that is the same on every run.
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    @Test func withoutShuffleWalksTheQueue() {
        let order = PlayOrder()
        #expect(order.next(after: 0, count: 3, shuffle: false, repeatAll: false) == 1)
        #expect(order.next(after: 2, count: 3, shuffle: false, repeatAll: false) == nil)
        #expect(order.next(after: 2, count: 3, shuffle: false, repeatAll: true) == 0)
        #expect(order.previous(before: 0, count: 3, shuffle: false, repeatAll: false) == nil)
        #expect(order.previous(before: 0, count: 3, shuffle: false, repeatAll: true) == 2)
        #expect(order.next(after: 0, count: 0, shuffle: false, repeatAll: true) == nil)
    }

    /// Media3's shuffle: the start track is not moved to the front of the order.
    @Test func shuffleWalksAPermutationFromWhereverTheStartTrackSits() {
        var generator = Seeded(state: 7)
        let order = PlayOrder(count: 8, using: &generator)
        #expect(order.shuffled.sorted() == Array(0..<8))
        // Over many queues the start track lands in every place of the order, not only the first.
        var places = Set<Int>()
        for _ in 0..<200 { places.insert(PlayOrder(count: 4, using: &generator).shuffled.firstIndex(of: 2)!) }
        #expect(places == [0, 1, 2, 3])
        // Next from a track in the middle reaches only the tracks after it. Repeat all wraps to the rest.
        let start = order.shuffled[3]
        var visited = [start]
        while let next = order.next(after: visited.last!, count: 8, shuffle: true, repeatAll: false) { visited.append(next) }
        #expect(visited == Array(order.shuffled[3...]))
        #expect(order.next(after: visited.last!, count: 8, shuffle: true, repeatAll: true) == order.shuffled[0])
        #expect(order.previous(before: start, count: 8, shuffle: true, repeatAll: false) == order.shuffled[2])
    }

    @Test func aCheckpointStaysCompletedOnceTheQueueHasEnded() {
        // The track played to its end: saved at its length, completed.
        #expect(MusicRules.checkpoint(position: 12, duration: 200, completed: true, ended: false) == (200, true))
        // The checkpoint that follows the end of the queue must not clear the flag.
        #expect(MusicRules.checkpoint(position: 200, duration: 200, completed: false, ended: true) == (200, true))
        #expect(MusicRules.checkpoint(position: 250, duration: 200, completed: false, ended: false) == (200, false))
        #expect(MusicRules.checkpoint(position: -1, duration: 200, completed: false, ended: false) == (0, false))
    }

    @Test func staysAPermutationThroughEdits() {
        var generator = Seeded(state: 3)
        var order = PlayOrder(count: 5, using: &generator)
        order.insert(count: 2, at: 1, using: &generator)
        #expect(order.shuffled.sorted() == Array(0..<7))
        order.remove(at: 3)
        #expect(order.shuffled.sorted() == Array(0..<6))
        let before = order.shuffled
        order.move(from: 4, to: 1)
        #expect(order.shuffled.sorted() == Array(0..<6))
        // The track that moved keeps its place in the play order.
        #expect(order.shuffled.firstIndex(of: 1) == before.firstIndex(of: 4))
        order.move(from: 0, to: 5)
        #expect(order.shuffled.sorted() == Array(0..<6))
    }
}

struct MusicRuleTests {
    @Test func formatsPlaybackTime() {
        #expect(MusicRules.formatPlaybackTime(ms: 0) == "0:00")
        #expect(MusicRules.formatPlaybackTime(ms: 61_999) == "1:01")
        #expect(MusicRules.formatPlaybackTime(ms: 3_600_000) == "1:00:00")
        #expect(MusicRules.formatPlaybackTime(ms: 3_725_000) == "1:02:05")
        #expect(MusicRules.formatPlaybackTime(ms: -5) == "0:00")
        #expect(MusicRules.formatPlaybackTime(seconds: 125.9) == "2:05")
    }

    /// The cases of Android's `AudioSourceRevisionTest`.
    @Test func ifMatchOnlyForStreamsOfAKnownEdition() {
        let hash = String(repeating: "AB", count: 32)
        #expect(MusicRules.audioSourceRevisionHeader(scheme: "https", hash: hash) == "\"sha256-\(hash.lowercased())\"")
        #expect(MusicRules.audioSourceRevisionHeader(scheme: "HTTP", hash: hash) != nil)
        #expect(MusicRules.audioSourceRevisionHeader(scheme: "file", hash: hash) == nil)
        #expect(MusicRules.audioSourceRevisionHeader(scheme: "https", hash: "abc") == nil)
        #expect(MusicRules.audioSourceRevisionHeader(scheme: "https", hash: String(repeating: "g", count: 64)) == nil)
        #expect(MusicRules.audioSourceRevisionHeader(scheme: nil, hash: hash) == nil)
        #expect(MusicRules.audioSourceRevisionHeader(scheme: "https", hash: nil) == nil)
    }

    @Test func sleepFadesThroughTheLastTenSeconds() {
        #expect(MusicRules.sleepFade(remaining: 600) == 1)
        #expect(MusicRules.sleepFade(remaining: 10) == 1)
        #expect(MusicRules.sleepFade(remaining: 5) == 0.5)
        #expect(MusicRules.sleepFade(remaining: 0) == 0)
        #expect(MusicRules.sleepFade(remaining: -3) == 0)
    }

    @Test func endOfTrackSleepIsWhatIsLeft() {
        #expect(MusicRules.endOfTrackSleep(duration: 200, position: 50) == 150)
        #expect(MusicRules.endOfTrackSleep(duration: 200, position: 199.7) == 1)
        #expect(MusicRules.endOfTrackSleep(duration: 0, position: 0) == nil)
    }

    /// The cases of Android's `LyricsTest`.
    @Test func activeLyricIsTheLastTimedLineReached() {
        let times: [Int?] = [1000, 5000, nil, 9000]
        #expect(MusicRules.activeLyricIndex(timesMs: times, positionMs: 0) == -1)
        #expect(MusicRules.activeLyricIndex(timesMs: times, positionMs: 1000) == 0)
        #expect(MusicRules.activeLyricIndex(timesMs: times, positionMs: 8999) == 1)
        #expect(MusicRules.activeLyricIndex(timesMs: times, positionMs: 60_000) == 3)
        #expect(MusicRules.activeLyricIndex(timesMs: [nil, nil], positionMs: 5000) == -1)
    }

    @Test func oggAndOpusAreNotDecodable() {
        #expect(MusicRules.undecodable(codec: "opus", mediaType: "audio/ogg", name: "a.opus"))
        #expect(MusicRules.undecodable(codec: "Vorbis", mediaType: nil, name: nil))
        #expect(MusicRules.undecodable(codec: nil, mediaType: nil, name: "song.OGG"))
        #expect(!MusicRules.undecodable(codec: "mp3", mediaType: "audio/mpeg", name: "a.mp3"))
        #expect(!MusicRules.undecodable(codec: "flac", mediaType: "audio/flac", name: "a.flac"))
    }

    @Test func errorsReadAsOnAndroid() {
        func url(_ code: Int) -> NSError { NSError(domain: NSURLErrorDomain, code: code) }
        #expect(PlaybackErrorKind.of(url(NSURLErrorCannotConnectToHost)).text == "Could not reach CloudShelf")
        #expect(PlaybackErrorKind.of(url(NSURLErrorTimedOut)) == .connection)
        #expect(PlaybackErrorKind.of(url(NSURLErrorBadServerResponse)).text == "CloudShelf refused the stream")
        #expect(PlaybackErrorKind.of(nil, status: 412) == .badStatus)
        #expect(PlaybackErrorKind.of(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError)).text == "The track file is missing")
        #expect(PlaybackErrorKind.of(NSError(domain: "AVFoundationErrorDomain", code: -11828)).text == "This format cannot be decoded on this device")
        #expect(PlaybackErrorKind.output.text == "Audio output is unavailable")
        // The cause may sit under a general AVFoundation error.
        let wrapped = NSError(domain: "AVFoundationErrorDomain", code: -11800, userInfo: [NSUnderlyingErrorKey: url(NSURLErrorNotConnectedToInternet)])
        #expect(PlaybackErrorKind.of(wrapped) == .connection)
        #expect(PlaybackErrorKind.of(NSError(domain: "x", code: 1)).text == "Playback stopped: io unspecified")
        for kind in [PlaybackErrorKind.connection, .badStatus, .other("io unspecified")] { #expect(kind.isNetwork) }
        for kind in [PlaybackErrorKind.format, .fileMissing, .output] { #expect(!kind.isNetwork) }
    }

    @Test func soundSettingsDecodeWithAndroidClamps() throws {
        let android = #"{"loudnessNormalization":true,"equalizerEnabled":false,"bandLevelsMb":[300,-150,0,600,900],"presetName":null,"bassBoostStrength":5000,"playbackSpeed":9.0}"#
        let settings = try JSONDecoder().decode(SoundSettings.self, from: Data(android.utf8))
        #expect(settings.bassBoostStrength == 1000 && settings.playbackSpeed == 2 && settings.presetName == nil)
        #expect(settings.bandLevelsMb == [300, -150, 0, 600, 900])
        let empty = try JSONDecoder().decode(SoundSettings.self, from: Data("{}".utf8))
        #expect(empty == SoundSettings())
        let slow = try JSONDecoder().decode(SoundSettings.self, from: Data(#"{"playbackSpeed":0.1,"bassBoostStrength":-4}"#.utf8))
        #expect(slow.playbackSpeed == 0.5 && slow.bassBoostStrength == 0)
    }
}

/// The player's queue rules, with no server: nothing loads, so nothing plays.
@MainActor
@Suite(.serialized)
struct MusicPlayerQueueTests {
    static func track(_ id: String, album: String = "album") -> MediaItem {
        let file = MediaFile(id: "f-\(id)", role: "primary", order: 0, relativePath: "a/\(id).mp3", name: "\(id).mp3", mediaType: "audio/mpeg",
                             size: 10, sha256: String(repeating: "a", count: 64), contentUrl: URL(string: "https://x.test/\(id)")!)
        let music = MusicDetails(artist: "Artist", artistSort: nil, artistId: "artist", album: "Album", albumSort: nil, albumId: album,
                                 albumArtist: nil, trackNumber: 1, trackTotal: nil, discNumber: 1, discTotal: nil, year: 2024, date: nil,
                                 genres: nil, durationSeconds: 100, codec: "mp3", loudness: nil, lyrics: nil)
        return MediaItem(id: id, libraryId: "music", type: .music, title: "Track \(id)", sortTitle: nil, summary: nil, description: nil, series: nil,
                         assets: nil, files: [file], media: MediaDetails(game: nil, comic: nil, book: nil, music: music, anime: nil, notebook: nil),
                         package: nil)
    }

    private func app(_ tracks: [MediaItem]) -> AppModel {
        UserDefaults.standard.removeObject(forKey: QueueSnapshot.key)
        let app = AppModel(loadSaved: false)
        let library = Library(id: "music", name: "Music", type: .music)
        app.install(CatalogCache.Snapshot(libraries: [library], catalogs: ["music": LibraryCatalog(library: library, revision: "1", items: tracks)]))
        return app
    }

    private var saved: QueueSnapshot? { QueueSnapshot.decode(UserDefaults.standard.string(forKey: QueueSnapshot.key)) }

    @Test func addingToAnEmptyQueueDoesNotPlay() {
        let tracks = ["a", "b", "c"].map { Self.track($0) }
        let app = app(tracks)
        let music = app.music
        music.addToQueue([tracks[0], tracks[1]])
        #expect(music.queue.map(\.id) == ["a", "b"] && music.current?.id == "a")
        #expect(!music.isPlaying && !music.playWhenReady)
        music.playNext([tracks[2]])
        #expect(music.queue.map(\.id) == ["a", "c", "b"])
        music.addToQueue([tracks[2]])
        #expect(music.queue.map(\.id) == ["a", "c", "b", "c"])
        #expect(saved?.trackIDs == ["a", "c", "b", "c"])
        music.stop()
    }

    @Test func movingAndRemovingKeepTheCurrentTrack() {
        let tracks = ["a", "b", "c", "d"].map { Self.track($0) }
        let music = app(tracks).music
        music.addToQueue(tracks)
        music.next()
        #expect(music.current?.id == "b" && !music.isPlaying)
        music.move(from: 0, to: 3)
        #expect(music.queue.map(\.id) == ["b", "c", "d", "a"] && music.index == 0)
        music.move(from: 2, to: 0)
        #expect(music.queue.map(\.id) == ["d", "b", "c", "a"] && music.current?.id == "b")
        music.move(from: 9, to: 0)
        #expect(music.queue.count == 4)
        music.remove(at: 0)
        #expect(music.queue.map(\.id) == ["b", "c", "a"] && music.current?.id == "b")
        // Removing the current track moves on to the one that takes its place.
        music.remove(at: 0)
        #expect(music.current?.id == "c")
        music.remove(at: 7)
        #expect(music.queue.count == 2)
        music.stop()
    }

    @Test func nextAndPreviousFollowRepeatAndTheThreeSecondRule() {
        let tracks = ["a", "b", "c"].map { Self.track($0) }
        let music = app(tracks).music
        music.addToQueue(tracks)
        #expect(music.hasNext && !music.hasPrevious)
        music.next(); music.next()
        #expect(music.current?.id == "c" && !music.hasNext && music.hasPrevious)
        music.next()
        #expect(music.current?.id == "c")
        music.cycleRepeat()
        #expect(music.repeatMode == .all && music.hasNext)
        music.next()
        #expect(music.current?.id == "a")
        music.previous()
        #expect(music.current?.id == "c")
        music.cycleRepeat()
        #expect(music.repeatMode == .one)
        // Repeat one moves on like repeat off for Next.
        #expect(!music.hasNext)
        music.cycleRepeat()
        #expect(music.repeatMode == .off)
        // Past three seconds, Previous goes to the start of the track.
        music.seek(to: 10)
        #expect(music.hasPrevious)
        music.previous()
        #expect(music.current?.id == "c" && music.position == 0)
        music.stop()
    }

    @Test func shuffleKeepsTheQueueOrder() {
        let tracks = (0..<12).map { Self.track("t\($0)") }
        let music = app(tracks).music
        music.addToQueue(tracks)
        music.shuffle = true
        #expect(music.queue.map(\.id) == tracks.map(\.id))
        // The start track sits somewhere in the shuffled order, as in Media3: without repeat only
        // the tracks after it play, each once.
        var visited = [music.current!.id]
        while music.hasNext {
            music.next()
            visited.append(music.current!.id)
        }
        #expect(Set(visited).count == visited.count && visited.count <= 12)
        // Repeat all wraps to the rest of the order: twelve steps play every track once.
        music.cycleRepeat()
        var round: [String] = []
        for _ in 0..<12 {
            music.next()
            round.append(music.current!.id)
        }
        #expect(Set(round).count == 12)
        music.cycleRepeat()
        music.cycleRepeat()
        #expect(saved?.shuffle == true)
        music.shuffle = false
        music.stop()
    }

    @Test func closeKeepsTheSavedQueueAndClearRemovesIt() {
        let tracks = ["a", "b"].map { Self.track($0) }
        let music = app(tracks).music
        music.addToQueue(tracks)
        music.next()
        music.seek(to: 42)
        music.close()
        #expect(music.queue.isEmpty && music.current == nil)
        #expect(saved?.trackIDs == ["a", "b"] && saved?.index == 1 && saved?.positionMs == 42000)
        // A new queue is saved again, and Clear removes it.
        music.addToQueue([tracks[0]])
        #expect(saved?.trackIDs == ["a"])
        music.stop()
        #expect(saved == nil)
    }

    @Test func aFreshQueueComesBackPausedAndAStaleOneDoesNot() {
        let tracks = ["a", "b", "c"].map { Self.track($0) }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        _ = app(tracks)
        let fresh = QueueSnapshot(trackIDs: ["a", "gone", "c"], index: 2, positionMs: 30_000, shuffle: false, repeatMode: 2, playedAtMs: now - 60_000)
        UserDefaults.standard.set(fresh.encoded(), forKey: QueueSnapshot.key)
        let restored = AppModel(loadSaved: false)
        let library = Library(id: "music", name: "Music", type: .music)
        let snapshot = CatalogCache.Snapshot(libraries: [library], catalogs: ["music": LibraryCatalog(library: library, revision: "1", items: tracks)])
        restored.install(snapshot)
        restored.music.app = restored
        #expect(restored.music.queue.map(\.id) == ["a", "c"])
        #expect(restored.music.current?.id == "c" && restored.music.position == 30 && restored.music.repeatMode == .all)
        #expect(!restored.music.isPlaying)
        // Two hours after it last played, the queue closes and the saved one stays.
        #expect(!restored.music.closeIfIdle(nowMs: now))
        #expect(restored.music.closeIfIdle(nowMs: now + MusicRules.idleQueueTimeoutMs))
        #expect(restored.music.queue.isEmpty && saved != nil)

        let stale = QueueSnapshot(trackIDs: ["a"], index: 0, positionMs: 0, shuffle: false, repeatMode: 0, playedAtMs: now - MusicRules.idleQueueTimeoutMs - 1)
        UserDefaults.standard.set(stale.encoded(), forKey: QueueSnapshot.key)
        let other = AppModel(loadSaved: false)
        other.install(snapshot)
        other.music.app = other
        #expect(other.music.queue.isEmpty)
        UserDefaults.standard.removeObject(forKey: QueueSnapshot.key)
    }

    @Test func aTrackThatCannotLoadShowsAndroidsError() {
        let ogg = MediaItem(id: "ogg", libraryId: "music", type: .music, title: "Ogg", sortTitle: nil, summary: nil, description: nil, series: nil,
                            assets: nil,
                            files: [MediaFile(id: "f", role: "primary", order: 0, relativePath: "a.ogg", name: "a.ogg", mediaType: "audio/ogg", size: 1,
                                              sha256: String(repeating: "b", count: 64), contentUrl: URL(string: "https://x.test/a.ogg")!)],
                            media: nil, package: nil)
        let app = app([ogg])
        app.apply(ServerConfig(baseURL: URL(string: "https://x.test")!, token: "t"))
        app.music.play([ogg])
        #expect(app.music.playbackError == "This format cannot be decoded on this device")
        #expect(!app.music.isPlaying && app.music.current?.id == "ogg")
        app.music.stop()
    }
}
