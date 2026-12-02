import Foundation
import Testing
@testable import CloudShelf

/// A music state server kept in memory, behind `StateStubServer`.
nonisolated final class FakeMusicServer: @unchecked Sendable {
    private let lock = NSLock()
    private var favorites: [String] = []
    private var playlists: [[String: Any]] = []
    private var history: [[String: Any]] = []
    private var nextPlaylist = 1
    private var nextHistory = 1
    /// Request lines (prefix match) that answer 500.
    private var failing: [String] = []

    func fail(_ prefixes: [String]) { lock.withLock { failing = prefixes } }
    func seedFavorite(_ id: String) { lock.withLock { favorites.append(id) } }
    func seedPlaylist(id: String, name: String, tracks: [String] = []) {
        lock.withLock {
            playlists.append(["id": id, "name": name, "trackIds": tracks, "createdAt": "2026-01-0\(playlists.count + 1)T00:00:00Z", "updatedAt": "2026-01-01T00:00:00Z"])
        }
    }
    func seedHistory(_ trackID: String) {
        lock.withLock {
            history.insert(["id": nextHistory, "trackId": trackID, "playedAt": "2026-01-01T00:00:0\(nextHistory)Z"], at: 0)
            nextHistory += 1
        }
    }
    var playlistNames: [String] { lock.withLock { playlists.compactMap { $0["name"] as? String } } }
    func tracks(of id: String) -> [String] { lock.withLock { playlists.first { $0["id"] as? String == id }?["trackIds"] as? [String] ?? [] } }

    func handle(_ request: StateStubServer.Request) -> StateStubServer.Response {
        lock.withLock {
            if failing.contains(where: { request.line.hasPrefix($0) }) { return .status(500, error: "boom") }
            let parts = request.path.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
            let tail = Array(parts.dropFirst(3))   // after api, v1, music
            switch (request.method, tail.first, tail.count) {
            case ("GET", "state", 1):
                let state: [String: Any] = ["favorites": favorites.sorted(), "playlists": playlists, "history": history]
                return .init(body: try! JSONSerialization.data(withJSONObject: ["data": state]))
            case ("PUT", "favorites", 2):
                if !favorites.contains(tail[1]) { favorites.append(tail[1]) }
                return .data("{}")
            case ("DELETE", "favorites", 2):
                favorites.removeAll { $0 == tail[1] }
                return .data("{}")
            case ("POST", "playlists", 1):
                let playlist: [String: Any] = ["id": "srv-\(nextPlaylist)", "name": request.json["name"] as? String ?? "", "trackIds": [String](),
                                               "createdAt": "2026-02-0\(nextPlaylist)T00:00:00Z", "updatedAt": "2026-02-0\(nextPlaylist)T00:00:00Z"]
                nextPlaylist += 1
                playlists.append(playlist)
                return .init(body: try! JSONSerialization.data(withJSONObject: ["data": playlist]))
            case ("PUT", "playlists", 2):
                guard let i = playlists.firstIndex(where: { $0["id"] as? String == tail[1] }) else { return .status(404, error: "playlist not found") }
                playlists[i]["name"] = request.json["name"]
                return .data("{}")
            case ("DELETE", "playlists", 2):
                playlists.removeAll { $0["id"] as? String == tail[1] }
                return .data("{}")
            case ("PUT", "playlists", 3):
                guard let i = playlists.firstIndex(where: { $0["id"] as? String == tail[1] }) else { return .status(404, error: "playlist not found") }
                playlists[i]["trackIds"] = request.json["trackIds"]
                return .data("{}")
            case ("POST", "history", 1):
                history.insert(["id": nextHistory, "trackId": request.json["trackId"] as? String ?? "", "playedAt": "2026-03-01T00:00:0\(nextHistory)Z"], at: 0)
                nextHistory += 1
                return .data("{}")
            default:
                return .status(404)
            }
        }
    }
}

struct MusicLocalStateTests {
    private func mutation(_ id: Int64, _ kind: MusicPlaylistMutation.Kind, _ playlist: String, name: String? = nil, tracks: [String]? = nil) -> MusicPlaylistMutation {
        MusicPlaylistMutation(id: id, kind: kind, playlistId: playlist, name: name, trackIds: tracks, createdAt: id)
    }

    @Test func favoriteQueueKeepsOneLatestRowPerTrack() {
        var state = MusicLocalState()
        state.setFavorite("b", true, now: 1)
        state.setFavorite("a", true, now: 2)
        state.setFavorite("b", false, now: 3)
        #expect(state.favorites == ["a"])
        #expect(state.pendingFavorites == [MusicFavoriteMutation(trackId: "a", favorite: true, createdAt: 2),
                                           MusicFavoriteMutation(trackId: "b", favorite: false, createdAt: 3)])
    }

    @Test func sentFavoriteIsRemovedOnlyIfUnchanged() {
        var state = MusicLocalState()
        state.setFavorite("a", true, now: 1)
        let sent = state.pendingFavorites[0]
        state.setFavorite("a", false, now: 2)
        state.removeFavoriteMutation(sent)
        #expect(state.pendingFavorites.map(\.favorite) == [false])
    }

    @Test func queuesReplayOldestFirstWithTieBreaks() {
        var state = MusicLocalState()
        state.setFavorite("z", true, now: 5)
        state.setFavorite("b", true, now: 5)
        state.setFavorite("a", true, now: 9)
        #expect(state.pendingFavorites.map(\.trackId) == ["b", "z", "a"])
        state.recordHistory(id: -10, trackID: "x", playedAt: "2026-01-02T00:00:00.000Z")
        state.recordHistory(id: -11, trackID: "y", playedAt: "2026-01-01T00:00:00.000Z")
        state.recordHistory(id: -12, trackID: "w", playedAt: "2026-01-02T00:00:00.000Z")
        #expect(state.pendingHistory.map(\.trackId) == ["y", "w", "x"])
        state.createPlaylist(id: "local-1", name: "One", now: 7)
        state.renamePlaylist("srv", name: "Earlier", now: 3)
        state.deletePlaylist("srv", now: 7)
        #expect(state.pendingPlaylists.map(\.kind) == [.rename, .create, .delete])
    }

    @Test func historyIsNewestFirstAndLimitedTo500() {
        var state = MusicLocalState()
        for i in 0..<520 {
            state.recordHistory(id: Int64(-1 - i), trackID: "t\(i)", playedAt: MusicLocalState.instant(Int64(1_000_000 + i * 1000)))
        }
        #expect(state.history.count == 500)
        #expect(state.history.first?.trackId == "t519")
        #expect(state.history.last?.trackId == "t20")
        // Every start is still queued for the server.
        #expect(state.historyMutations.count == 520)
    }

    @Test func playlistsAreOrderedByCreationThenID() {
        var state = MusicLocalState()
        state.replace(with: MusicRemoteState(favorites: [], playlists: [
            MusicPlaylistRecord(id: "b", name: "B", createdAt: "2026-01-02T00:00:00Z", updatedAt: ""),
            MusicPlaylistRecord(id: "z", name: "Z", createdAt: "2026-01-01T00:00:00Z", updatedAt: ""),
            MusicPlaylistRecord(id: "a", name: "A", createdAt: "2026-01-02T00:00:00Z", updatedAt: ""),
        ], history: []))
        #expect(state.playlists.map(\.id) == ["z", "a", "b"])
    }

    @Test func newPlaylistIsLocalWithInstantStampsAndBlankNameDefault() {
        var state = MusicLocalState()
        let record = state.createPlaylist(id: "local-abc", name: "   ", now: 1_767_225_600_000)
        #expect(record.isLocal && record.name == "Playlist" && record.trackIds.isEmpty)
        #expect(record.createdAt == "2026-01-01T00:00:00.000Z" && record.updatedAt == record.createdAt)
        #expect(state.pendingPlaylists == [mutation(1, .create, "local-abc", name: "Playlist").with(createdAt: 1_767_225_600_000)])
        #expect(!MusicPlaylistRecord(id: "srv-1", name: "S", createdAt: "", updatedAt: "").isLocal)
        #expect(MusicPlaylist(id: "local-abc", name: "x", trackIds: []).isLocal)
    }

    @Test func replayDropsEditsOfALocalPlaylistWhoseCreateIsGone() {
        let pending = [mutation(1, .rename, "local-1", name: "X"), mutation(2, .tracks, "srv-1", tracks: ["a"])]
        #expect(MusicLocalState.nextPlaylistStep(pending) == .drop([1]))
    }

    @Test func createdAndDeletedOfflineNeverReachesTheServer() {
        let pending = [mutation(1, .create, "local-1", name: "Gone"), mutation(2, .tracks, "local-1", tracks: ["a"]),
                       mutation(3, .rename, "srv-9", name: "Keep"), mutation(4, .delete, "local-1")]
        #expect(MusicLocalState.nextPlaylistStep(pending) == .drop([2, 4, 1]))
        var state = MusicLocalState()
        state.playlistMutations = pending
        state.removePlaylistMutations([2, 4, 1])
        #expect(MusicLocalState.nextPlaylistStep(state.pendingPlaylists) == .rename(mutationID: 3, playlistID: "srv-9", name: "Keep"))
    }

    @Test func replayStepsCarryAndroidPayloads() {
        #expect(MusicLocalState.nextPlaylistStep([]) == nil)
        #expect(MusicLocalState.nextPlaylistStep([mutation(1, .create, "local-1", name: " ")]) == .create(mutationID: 1, localID: "local-1", name: "Playlist"))
        #expect(MusicLocalState.nextPlaylistStep([mutation(1, .create, "local-1", name: nil)]) == .create(mutationID: 1, localID: "local-1", name: "Playlist"))
        #expect(MusicLocalState.nextPlaylistStep([mutation(1, .rename, "srv", name: nil)]) == .rename(mutationID: 1, playlistID: "srv", name: ""))
        #expect(MusicLocalState.nextPlaylistStep([mutation(1, .delete, "srv")]) == .delete(mutationID: 1, playlistID: "srv"))
        #expect(MusicLocalState.nextPlaylistStep([mutation(1, .tracks, "srv", tracks: ["a", " ", "b", "a"])]) == .tracks(mutationID: 1, playlistID: "srv", trackIDs: ["a", "b"]))
        #expect(MusicLocalState.nextPlaylistStep([mutation(1, .tracks, "srv", tracks: nil)]) == .tracks(mutationID: 1, playlistID: "srv", trackIDs: []))
    }

    @Test func serverCreateRewritesQueuedMutationsAndRemembersTheExchange() {
        var state = MusicLocalState()
        state.createPlaylist(id: "local-1", name: "Mix", now: 1)
        state.replacePlaylistTracks("local-1", trackIDs: ["a", "b", "a"], now: 2)
        state.renamePlaylist("local-1", name: "Mix 2", now: 3)
        state.playlistCreated(mutationID: 1, localID: "local-1", serverID: "srv-7")
        #expect(state.pendingPlaylists.map(\.playlistId) == ["srv-7", "srv-7"])
        #expect(state.pendingPlaylists.map(\.kind) == [.tracks, .rename])
        #expect(state.pendingPlaylists[0].trackIds == ["a", "b"])
        #expect(state.resolvedID("local-1") == "srv-7" && state.resolvedID("other") == "other")
        // The row keeps its local ID until the server state replaces it, and edits by server ID still reach it.
        state.renamePlaylist("srv-7", name: "Mix 3", now: 4)
        #expect(state.playlists.map(\.name) == ["Mix 3"])
    }

    @Test func replaceTakesServerStateThenReappliesPendingFavoritesAndHistory() {
        var state = MusicLocalState()
        state.setFavorite("local-fav", true, now: 1)
        state.setFavorite("server-fav-removed", false, now: 2)
        state.recordHistory(id: -5, trackID: "pending-play", playedAt: "2026-06-01T00:00:00.000Z")
        state.createdIDs = ["local-old": "srv-1"]
        state.replace(with: MusicRemoteState(
            favorites: ["server-fav", "server-fav-removed"],
            playlists: [MusicPlaylistRecord(id: "srv-1", name: "Server", trackIds: ["a"], createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-02T00:00:00Z")],
            history: [MusicHistoryRecord(id: 4, trackId: "old-play", playedAt: "2026-01-01T00:00:00Z")]))
        #expect(state.favorites == ["server-fav", "local-fav"])
        #expect(state.playlists.map(\.id) == ["srv-1"] && state.playlists[0].updatedAt == "2026-01-02T00:00:00Z")
        #expect(state.history.map(\.id) == [-5, 4])
        // A caller may still hold the local ID, so the exchange lasts until the next launch.
        #expect(state.resolvedID("local-old") == "srv-1")
        state.pruneCreatedIDs()
        #expect(state.createdIDs.isEmpty)
        #expect(state.hasPendingChanges)
    }

    @Test func trackEditsAlwaysProduceTheWholeList() {
        #expect(MusicLocalState.adding("b", to: ["a", "b", "c"]) == ["a", "c", "b"])
        #expect(MusicLocalState.adding("d", to: ["a"]) == ["a", "d"])
        #expect(MusicLocalState.removing("b", from: ["a", "b", "c"]) == ["a", "c"])
        #expect(MusicLocalState.moving(from: 0, to: 2, in: ["a", "b", "c"]) == ["b", "c", "a"])
        #expect(MusicLocalState.moving(from: 2, to: 0, in: ["a", "b", "c"]) == ["c", "a", "b"])
        #expect(MusicLocalState.moving(from: 1, to: 1, in: ["a", "b"]) == nil)
        #expect(MusicLocalState.moving(from: 0, to: 2, in: ["a", "b"]) == nil)
        #expect(MusicLocalState.moving(from: -1, to: 0, in: ["a", "b"]) == nil)
        #expect(MusicLocalState.distinct(["a", "b", "a", "c", "b"]) == ["a", "b", "c"])
    }

    @Test func pathSegmentsAreEncodedLikeAndroid() {
        #expect(StateRoute.segment("abc-123_x.y") == "abc-123_x.y")
        #expect(StateRoute.segment("a b/c?d") == "a%20b%2Fc%3Fd")
    }
}

private extension MusicPlaylistMutation {
    func with(createdAt: Int64) -> MusicPlaylistMutation {
        var copy = self
        copy.createdAt = createdAt
        return copy
    }
}

struct MusicStateStoreTests {
    /// A clock that moves one second on every read, so queued changes have a strict order.
    private final class Clock {
        var date = Date(timeIntervalSince1970: 1_767_225_600)
        func next() -> Date {
            date = date.addingTimeInterval(1)
            return date
        }
    }

    private func makeStore(_ file: URL, _ server: StateStubServer, clock: Clock = Clock()) -> MusicStateStore {
        let client = server.client
        return MusicStateStore(fileURL: file, client: { client }, now: { clock.next() })
    }

    private func online(_ fake: FakeMusicServer) -> StateStubServer {
        StateStubServer { fake.handle($0) }
    }

    @Test func offlineChangesStayVisibleQueuedAndSurviveRelaunch() async throws {
        let file = stateStoreTempFolder().appendingPathComponent("music-state.json")
        let server = StateStubServer()
        let store = makeStore(file, server)
        await store.setFavorite("track-1", true)
        await store.recordHistory("track-2")
        let playlist = await store.createPlaylist(named: "  Road  ")
        await store.replacePlaylistTracks(playlist.id, with: ["track-1", "track-2", "track-1"])
        await store.renamePlaylist(playlist.id, to: "Road trip")

        #expect(playlist.isLocal && playlist.name == "Road")
        #expect(store.isFavorite("track-1"))
        #expect(store.history.map(\.trackId) == ["track-2"] && store.history[0].id < 0)
        #expect(store.playlists.map(\.name) == ["Road trip"] && store.playlists[0].trackIds == ["track-1", "track-2"])
        #expect(store.hasPendingChanges && store.pendingChangeCount == 5)
        #expect(store.isNotSynced(playlistID: playlist.id))
        await #expect(throws: (any Error).self) { try await store.refresh() }

        // A new launch reads the same file and sees the same rows and the same queue.
        let relaunched = makeStore(file, server)
        #expect(relaunched.local == store.local)
        #expect(relaunched.pendingChangeCount == 5)
        #expect(relaunched.playlists.first?.isLocal == true)
    }

    @Test func refreshReplaysFavoritesThenHistoryThenPlaylistsThenFetches() async throws {
        let file = stateStoreTempFolder().appendingPathComponent("music-state.json")
        let server = StateStubServer()
        let offline = makeStore(file, server)
        let playlist = await offline.createPlaylist(named: "Road")
        await offline.replacePlaylistTracks(playlist.id, with: ["t1", "t2"])
        await offline.recordHistory("t2")
        await offline.setFavorite("t/1", true)
        await offline.renamePlaylist(playlist.id, to: "Road trip")
        await offline.setFavorite("t0", false)
        let before = server.requests.count

        let fake = FakeMusicServer()
        fake.seedFavorite("t0")
        server.respond { fake.handle($0) }
        let store = makeStore(file, server)
        try await store.refresh()

        let replay = Array(server.requests.dropFirst(before))
        #expect(replay.map(\.line) == [
            "PUT /api/v1/music/favorites/t%2F1",
            "DELETE /api/v1/music/favorites/t0",
            "POST /api/v1/music/history",
            "POST /api/v1/music/playlists",
            "PUT /api/v1/music/playlists/srv-1/tracks",
            "PUT /api/v1/music/playlists/srv-1",
            "GET /api/v1/music/state",
        ])
        #expect(replay[0].body.isEmpty && replay[1].body.isEmpty)
        #expect(replay[2].json["trackId"] as? String == "t2")
        #expect(replay[3].json["name"] as? String == "Road")
        #expect(replay[4].json["trackIds"] as? [String] == ["t1", "t2"])
        #expect(replay[5].json["name"] as? String == "Road trip")
        #expect(replay.allSatisfy { $0.header("Authorization") == "Bearer test-token" })
        #expect(replay[3].header("Content-Type") == "application/json")

        #expect(!store.hasPendingChanges)
        #expect(store.favorites == ["t/1"])
        #expect(store.playlists.map(\.id) == ["srv-1"] && store.playlists[0].name == "Road trip" && store.playlists[0].trackIds == ["t1", "t2"])
        #expect(store.playlists[0].createdAt == "2026-02-01T00:00:00Z")
        #expect(store.history.map(\.id) == [1])
        #expect(!store.isNotSynced(playlistID: "srv-1"))
        // A caller still holding the local ID reaches the server playlist.
        #expect(store.resolvedID(playlist.id) == "srv-1")
        #expect(store.playlist(playlist.id)?.id == "srv-1")
    }

    @Test func onlineCreateReturnsTheServerIDAndLaterEditsUseIt() async throws {
        let fake = FakeMusicServer()
        let server = online(fake)
        let store = makeStore(stateStoreTempFolder().appendingPathComponent("music-state.json"), server)
        let playlist = await store.createPlaylist(named: "Mix")
        #expect(playlist.id == "srv-1" && !playlist.isLocal)
        await store.addTrack("a", to: playlist.id)
        await store.addTrack("b", to: playlist.id)
        await store.addTrack("a", to: playlist.id)
        #expect(fake.tracks(of: "srv-1") == ["b", "a"])
        await store.moveTrack(in: playlist.id, from: 1, to: 0)
        await store.moveTrack(in: playlist.id, from: 5, to: 0)
        #expect(fake.tracks(of: "srv-1") == ["a", "b"])
        await store.removeTrack("a", from: playlist.id)
        #expect(store.playlist("srv-1")?.trackIds == ["b"] && fake.tracks(of: "srv-1") == ["b"])
        await store.deletePlaylist(playlist.id)
        #expect(store.playlists.isEmpty && fake.playlistNames.isEmpty)
        #expect(server.lines.last == "GET /api/v1/music/state")
        #expect(server.lines.contains("DELETE /api/v1/music/playlists/srv-1"))
    }

    @Test func playlistCreatedAndDeletedOfflineSendsNothing() async throws {
        let file = stateStoreTempFolder().appendingPathComponent("music-state.json")
        let server = StateStubServer()
        let store = makeStore(file, server)
        let playlist = await store.createPlaylist(named: "Temp")
        await store.replacePlaylistTracks(playlist.id, with: ["a"])
        await store.deletePlaylist(playlist.id)
        #expect(store.playlists.isEmpty)
        let before = server.requests.count
        let fake = FakeMusicServer()
        server.respond { fake.handle($0) }
        try await store.refresh()
        #expect(server.lines.dropFirst(before) == ["GET /api/v1/music/state"])
        #expect(!store.hasPendingChanges && fake.playlistNames.isEmpty)
    }

    @Test func aFailureStopsTheReplayAndKeepsTheRestQueued() async throws {
        let file = stateStoreTempFolder().appendingPathComponent("music-state.json")
        let server = StateStubServer()
        let store = makeStore(file, server)
        await store.setFavorite("t1", true)
        await store.recordHistory("t1")
        let playlist = await store.createPlaylist(named: "Later")
        let before = server.requests.count

        let fake = FakeMusicServer()
        fake.fail(["POST /api/v1/music/history"])
        server.respond { fake.handle($0) }
        await #expect(throws: APIError.self) { try await store.refresh() }
        #expect(server.lines.dropFirst(before) == ["PUT /api/v1/music/favorites/t1", "POST /api/v1/music/history"])
        #expect(store.local.favoriteMutations.isEmpty)
        #expect(store.local.historyMutations.count == 1 && store.local.playlistMutations.count == 1)
        // Local rows are untouched: no server state was taken.
        #expect(store.isFavorite("t1") && store.playlist(playlist.id)?.isLocal == true && store.history.count == 1)

        // The create went through but the next edit failed: the exchange is kept and replay continues later.
        await store.renamePlaylist(playlist.id, to: "Renamed")
        fake.fail(["PUT /api/v1/music/playlists/"])
        await #expect(throws: APIError.self) { try await store.refresh() }
        #expect(store.resolvedID(playlist.id) == "srv-1")
        #expect(store.local.pendingPlaylists.map(\.playlistId) == ["srv-1"])
        #expect(store.playlist(playlist.id)?.name == "Renamed" && store.isNotSynced(playlistID: playlist.id))
        let relaunched = makeStore(file, server)
        #expect(relaunched.resolvedID(playlist.id) == "srv-1")
        fake.fail([])
        try await relaunched.refresh()
        #expect(fake.playlistNames == ["Renamed"] && !relaunched.hasPendingChanges)
        #expect(relaunched.playlists.map(\.id) == ["srv-1"])
    }

    @Test func aFavoriteChangedDuringItsRequestStaysQueuedAndWins() async throws {
        let fake = FakeMusicServer()
        let gate = StubGate()
        let first = LockedFlag()
        let server = StateStubServer { request in
            if request.method == "PUT", first.setOnce() { await gate.hold() }
            return fake.handle(request)
        }
        let store = makeStore(stateStoreTempFolder().appendingPathComponent("music-state.json"), server)
        async let adding: Void = store.setFavorite("t1", true)
        await gate.waitUntilHeld()
        async let removing: Void = store.setFavorite("t1", false)
        // The newer value is on disk and queued before the first request returns.
        while store.isFavorite("t1") { await Task.yield() }
        gate.open()
        _ = await (adding, removing)
        #expect(server.lines == ["PUT /api/v1/music/favorites/t1", "GET /api/v1/music/state",
                                 "DELETE /api/v1/music/favorites/t1", "GET /api/v1/music/state"])
        #expect(!store.isFavorite("t1") && !store.hasPendingChanges)
    }

    @Test func refreshTakesServerStateAndReplacesLocalHistoryIDs() async throws {
        let fake = FakeMusicServer()
        fake.seedFavorite("f1")
        fake.seedPlaylist(id: "p1", name: "One", tracks: ["a", "b"])
        fake.seedPlaylist(id: "p2", name: "Two")
        fake.seedHistory("h1")
        let server = online(fake)
        let file = stateStoreTempFolder().appendingPathComponent("music-state.json")
        let store = makeStore(file, server)
        try await store.refresh()
        #expect(store.favorites == ["f1"])
        #expect(store.playlists.map(\.id) == ["p1", "p2"] && store.playlists[0].trackIds == ["a", "b"])
        #expect(store.history.map(\.trackId) == ["h1"])
        await store.recordHistory("h2")
        #expect(store.history.map(\.trackId) == ["h2", "h1"])
        #expect(store.history.allSatisfy { $0.id > 0 })
        // The server state is on disk for an offline launch.
        server.goOffline()
        let relaunched = makeStore(file, server)
        #expect(relaunched.playlists.map(\.name) == ["One", "Two"] && relaunched.favorites == ["f1"])
        #expect(relaunched.history.count == 2)
    }

    /// A change for a track the server no longer knows is dropped, and the rest of the replay goes on.
    @Test func aChangeForATrackThatLeftTheCatalogDoesNotBlockTheReplay() async throws {
        let fake = FakeMusicServer()
        let server = StateStubServer { request in
            let gone = request.line == "PUT /api/v1/music/favorites/gone"
                || (request.line == "POST /api/v1/music/history" && request.json["trackId"] as? String == "gone")
            return gone ? .status(404, error: "sql: no rows in result set") : fake.handle(request)
        }
        server.goOffline()
        let store = makeStore(stateStoreTempFolder().appendingPathComponent("music-state.json"), server)
        await store.setFavorite("gone", true)
        await store.setFavorite("kept", true)
        await store.recordHistory("gone")
        await store.recordHistory("played")
        #expect(store.pendingChangeCount == 4)

        server.respond { request in
            let gone = request.line == "PUT /api/v1/music/favorites/gone"
                || (request.line == "POST /api/v1/music/history" && request.json["trackId"] as? String == "gone")
            return gone ? .status(404, error: "sql: no rows in result set") : fake.handle(request)
        }
        try await store.refresh()
        #expect(!store.hasPendingChanges)
        #expect(store.favorites == ["kept"])
        #expect(store.history.map(\.trackId) == ["played"])
        #expect(server.lines.last == "GET /api/v1/music/state")
    }

    /// Another failure still stops the replay and keeps everything queued.
    @Test func aServerErrorStillStopsTheReplay() async throws {
        let fake = FakeMusicServer()
        fake.fail(["PUT /api/v1/music/favorites/"])
        let server = StateStubServer { fake.handle($0) }
        let store = makeStore(stateStoreTempFolder().appendingPathComponent("music-state.json"), server)
        await store.setFavorite("t1", true)
        await #expect(throws: APIError.self) { try await store.refresh() }
        #expect(store.pendingChangeCount == 1)
    }

    @Test func pruneDropsPendingFavoriteAndHistoryRowsOfUnknownTracks() async throws {
        let file = stateStoreTempFolder().appendingPathComponent("music-state.json")
        let store = makeStore(file, StateStubServer())
        await store.setFavorite("gone", true)
        await store.setFavorite("kept", false)
        await store.recordHistory("gone")
        await store.recordHistory("kept")
        let playlist = await store.createPlaylist(named: "Road")
        await store.replacePlaylistTracks(playlist.id, with: ["gone"])
        store.prune(knownTrackIDs: ["kept"])
        #expect(store.local.favoriteMutations.map(\.trackId) == ["kept"])
        #expect(store.local.historyMutations.map(\.trackId) == ["kept"])
        // Playlist edits are not tied to a track: they stay.
        #expect(store.local.playlistMutations.count == 2)
        #expect(makeStore(file, StateStubServer()).local == store.local)
        var state = store.local
        let again = state.prune(knownTrackIDs: ["kept"])
        #expect(!again)
    }

    @Test func aChangeThatCannotBeWrittenIsReported() async throws {
        // The folder cannot be made: a file is in its place.
        let blocker = stateStoreTempFolder().appendingPathComponent("blocker")
        try Data().write(to: blocker)
        let store = MusicStateStore(fileURL: blocker.appendingPathComponent("music-state.json"))
        var messages: [String] = []
        store.onLocalFailure = { messages.append($0) }
        await store.setFavorite("t1", true)
        #expect(messages == ["Music state could not be updated"])
    }

    @Test func withoutAServerChangesAreKeptAndRefreshThrows() async throws {
        let store = MusicStateStore(fileURL: stateStoreTempFolder().appendingPathComponent("music-state.json"))
        await store.setFavorite("t1", true)
        #expect(store.isFavorite("t1") && store.pendingChangeCount == 1)
        await #expect(throws: APIError.self) { try await store.refresh() }
    }
}

/// A flag that is true for exactly one caller.
nonisolated final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func setOnce() -> Bool {
        lock.withLock {
            defer { used = true }
            return !used
        }
    }
}
