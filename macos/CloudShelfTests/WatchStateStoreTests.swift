import Foundation
import Testing
@testable import CloudShelf

struct WatchStateRuleTests {
    private let now = Date(timeIntervalSince1970: 1_767_225_600)

    private func row(_ id: String, position: Double = 4, revision: Int = 0, updatedAt: String = "2026-01-01T00:00:00Z",
                     dirty: Bool = false, sha: String = "abc") -> WatchStateRow {
        WatchStateRow(itemId: id, fileSha256: sha, positionSeconds: position, durationSeconds: 20, completed: false,
                      revision: revision, updatedAt: updatedAt, dirty: dirty)
    }

    private func local(existing: WatchStateRow? = nil, sha: String = "abc", position: Double, duration: Double, completed: Bool = false) -> WatchStateRow? {
        WatchStateStore.makeLocal(existing: existing, itemID: "item", sha256: sha, position: position, duration: duration, completed: completed, now: now)
    }

    @Test func unusableValuesAreRejected() {
        #expect(local(position: .nan, duration: 20) == nil)
        #expect(local(position: 4, duration: .infinity) == nil)
        #expect(local(position: -1, duration: 20) == nil)
        #expect(local(position: 4, duration: 0) == nil)
        #expect(local(position: 0, duration: 20) != nil)
    }

    @Test func positionIsCappedAndCompletedStoresTheDuration() {
        #expect(local(position: 30, duration: 20)?.positionSeconds == 20)
        #expect(local(position: 30, duration: 20)?.completed == false)
        let done = local(position: 3, duration: 20, completed: true)
        #expect(done?.positionSeconds == 20 && done?.completed == true)
        #expect(done?.dirty == true && done?.updatedAt == "2026-01-01T00:00:00.000Z")
    }

    @Test func completionIsNotSticky() {
        let done = local(position: 20, duration: 20, completed: true)
        let back = local(existing: done, position: 4, duration: 20)
        #expect(back?.completed == false && back?.positionSeconds == 4)
    }

    @Test func revisionIsKeptOnlyForTheSameFile() {
        let existing = row("item", revision: 7, sha: "ABC")
        #expect(local(existing: existing, sha: "abc", position: 1, duration: 20)?.revision == 7)
        #expect(local(existing: existing, sha: "other", position: 1, duration: 20)?.revision == 0)
        #expect(local(position: 1, duration: 20)?.revision == 0)
    }

    @Test func putBodySendsRevisionOnlyWhenPositive() throws {
        func body(_ revision: Int) throws -> [String: Any] {
            let data = try JSONEncoder().encode(WatchProgressBody(row("item", revision: revision)))
            return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let first = try body(0)
        #expect(Set(first.keys) == ["fileSha256", "positionSeconds", "durationSeconds", "completed"])
        #expect(first["positionSeconds"] as? Double == 4 && first["completed"] as? Bool == false)
        #expect(try body(3)["revision"] as? Int == 3)
        #expect(try body(-1)["revision"] == nil)
    }

    @Test func reconcileKeepsDirtyRowsAndReplacesCleanOnes() {
        let local = ["a": row("a", position: 9, revision: 1, dirty: true), "b": row("b", position: 2), "gone": row("gone")]
        let remote = [row("a", position: 1, revision: 5), row("b", position: 7, revision: 2), row("c", position: 3), row("removed", position: 3)]
        let next = WatchStateStore.reconcile(local: local, remote: remote) { $0 != "removed" }
        #expect(Set(next.keys) == ["a", "b", "c"])
        #expect(next["a"]?.positionSeconds == 9 && next["a"]?.dirty == true && next["a"]?.revision == 1)
        #expect(next["b"]?.positionSeconds == 7 && next["b"]?.revision == 2 && next["b"]?.dirty == false)
    }

    @Test func pendingRowsGoOldestFirst() {
        let rows = ["b": row("b", updatedAt: "2026-01-02T00:00:00Z", dirty: true), "z": row("z", updatedAt: "2026-01-01T00:00:00Z", dirty: true),
                    "a": row("a", updatedAt: "2026-01-02T00:00:00Z", dirty: true), "clean": row("clean")]
        #expect(WatchStateStore.pending(rows).map(\.itemId) == ["z", "a", "b"])
    }

    @Test func serverRowsDecodeAsClean() throws {
        let json = #"{"itemId":"i","fileSha256":"s","positionSeconds":1.5,"durationSeconds":9,"completed":true,"revision":4,"updatedAt":"2026-01-01T00:00:00Z"}"#
        let row = try JSONDecoder().decode(WatchStateRow.self, from: Data(json.utf8))
        #expect(!row.dirty && row.revision == 4 && row.progress.positionSeconds == 1.5 && row.progress.completed)
    }
}

struct WatchStateStoreTests {
    private final class Clock {
        var date = Date(timeIntervalSince1970: 1_767_225_600)
        func next() -> Date {
            date = date.addingTimeInterval(1)
            return date
        }
    }

    private func makeStore(_ file: URL, _ server: StateStubServer, clock: Clock = Clock()) -> WatchStateStore {
        let client = server.client
        return WatchStateStore(fileURL: file, client: { client }, now: { clock.next() })
    }

    private func file() -> URL { stateStoreTempFolder().appendingPathComponent("watch-state.json") }

    /// Answers a progress PUT the way the server does: the sent row with the next revision.
    private nonisolated static func accept(_ request: StateStubServer.Request, revision: Int? = nil) -> StateStubServer.Response {
        var saved = request.json
        saved["itemId"] = request.path.split(separator: "/").last.flatMap { String($0).removingPercentEncoding }
        saved["revision"] = revision ?? ((saved["revision"] as? Int ?? 0) + 1)
        saved["updatedAt"] = "2026-05-05T00:00:00Z"
        return .init(body: try! JSONSerialization.data(withJSONObject: ["data": saved]))
    }

    @Test func offlineProgressRemainsPendingAndRemovedItemDoesNotCrash() async throws {
        let server = StateStubServer()
        let path = file()
        let store = makeStore(path, server)
        store.itemExists = { $0 == "item" }
        await store.update(itemID: "item", sha256: "revision", position: 4, duration: 20, completed: false)
        #expect(store.state("item")?.positionSeconds == 4)
        #expect(store.state("item")?.dirty == true)
        await store.update(itemID: "removed-item", sha256: "revision", position: 4, duration: 20, completed: false)
        #expect(store.state("removed-item") == nil)
        #expect(server.lines == ["PUT /api/v1/video/progress/item"])

        // A new launch still has the checkpoint and sends it on refresh.
        let relaunched = makeStore(path, server)
        #expect(relaunched.pending.map(\.itemId) == ["item"])
        #expect(relaunched.progress["item"]?.positionSeconds == 4)
        server.respond { request in
            request.method == "PUT" ? Self.accept(request) : .data(#"{"items":[{"itemId":"item","fileSha256":"revision","positionSeconds":4,"durationSeconds":20,"completed":false,"revision":1,"updatedAt":"2026-05-05T00:00:00Z"}]}"#)
        }
        try await relaunched.refresh()
        #expect(relaunched.pending.isEmpty)
        #expect(relaunched.state("item")?.revision == 1 && relaunched.state("item")?.positionSeconds == 4)
    }

    @Test func slowSyncCannotBlockLocalSaveOrOverwriteNewerProgress() async throws {
        let gate = StubGate()
        let server = StateStubServer { request in
            await gate.hold()
            return Self.accept(request)
        }
        let store = makeStore(file(), server)
        async let sync: Void = store.update(itemID: "item", sha256: "revision", position: 4, duration: 20, completed: false)
        await gate.waitUntilHeld()
        store.saveLocal(itemID: "item", sha256: "revision", position: 8, duration: 20, completed: false)
        gate.open()
        await sync
        #expect(store.state("item")?.positionSeconds == 8)
        #expect(store.state("item")?.dirty == true)
    }

    @Test func conflictDoesNotDiscardBackwardSeekOrMakeCompletionSticky() async throws {
        let server = StateStubServer { _ in .status(409, error: "watch state revision changed") }
        let store = makeStore(file(), server)
        var checkpoints: [Double] = []
        store.onLocal = { checkpoints.append($0.positionSeconds) }
        store.saveLocal(itemID: "item", sha256: "revision", position: 20, duration: 20, completed: true)
        await store.update(itemID: "item", sha256: "revision", position: 4, duration: 20, completed: false)
        let local = try #require(store.state("item"))
        #expect(local.positionSeconds == 4)
        #expect(!local.completed && local.dirty)
        #expect(checkpoints == [20, 4])
        #expect(server.requests.count == 1) // No server-winner replacement GET.
    }

    @Test func acceptedProgressReplacesTheRowAndLaterSavesSendItsRevision() async throws {
        let server = StateStubServer { Self.accept($0) }
        let store = makeStore(file(), server)
        await store.update(itemID: "item 1", sha256: "sha", position: 4, duration: 20, completed: false)
        let saved = try #require(store.state("item 1"))
        #expect(!saved.dirty && saved.revision == 1 && saved.updatedAt == "2026-05-05T00:00:00Z")
        await store.update(itemID: "item 1", sha256: "SHA", position: 6, duration: 20, completed: false)
        #expect(store.state("item 1")?.revision == 2)
        #expect(server.lines == ["PUT /api/v1/video/progress/item%201", "PUT /api/v1/video/progress/item%201"])
        #expect(server.requests[0].json["revision"] == nil)
        #expect(server.requests[1].json["revision"] as? Int == 1)
        #expect(server.requests[0].json["fileSha256"] as? String == "sha" && server.requests[0].json["positionSeconds"] as? Double == 4)
        #expect(server.requests[0].header("Authorization") == "Bearer test-token")
        // A new file starts again without a revision.
        await store.update(itemID: "item 1", sha256: "other", position: 1, duration: 20, completed: false)
        #expect(server.requests[2].json["revision"] == nil)
    }

    @Test func refreshSendsDirtyRowsOldestFirstThenReconciles() async throws {
        let server = StateStubServer()
        let store = makeStore(file(), server)
        store.saveLocal(itemID: "second", sha256: "s", position: 2, duration: 20, completed: false)
        store.saveLocal(itemID: "first", sha256: "s", position: 1, duration: 20, completed: false)
        store.saveLocal(itemID: "second", sha256: "s", position: 3, duration: 20, completed: false)
        store.saveLocal(itemID: "stuck", sha256: "s", position: 5, duration: 20, completed: false)
        server.respond { request in
            if request.method == "GET" {
                return .data(#"""
                    {"items":[
                      {"itemId":"stuck","fileSha256":"s","positionSeconds":19,"durationSeconds":20,"completed":false,"revision":9,"updatedAt":"2026-04-01T00:00:00Z"},
                      {"itemId":"first","fileSha256":"s","positionSeconds":1,"durationSeconds":20,"completed":false,"revision":1,"updatedAt":"2026-05-05T00:00:00Z"},
                      {"itemId":"other","fileSha256":"s","positionSeconds":12,"durationSeconds":20,"completed":true,"revision":3,"updatedAt":"2026-03-01T00:00:00Z"}
                    ]}
                    """#)
            }
            return request.path.hasSuffix("/stuck") ? .status(409, error: "watch state revision changed") : Self.accept(request)
        }
        try await store.refresh()
        #expect(server.lines == ["PUT /api/v1/video/progress/first", "PUT /api/v1/video/progress/second",
                                 "PUT /api/v1/video/progress/stuck", "GET /api/v1/video/state"])
        // The refused row stays as it was. The server's competing row does not replace it.
        #expect(store.state("stuck")?.positionSeconds == 5 && store.state("stuck")?.dirty == true)
        #expect(store.pending.map(\.itemId) == ["stuck"])
        #expect(store.state("first")?.dirty == false && store.state("other")?.completed == true)
        // "second" was accepted but is not in the server list: clean rows come only from the server.
        #expect(store.state("second") == nil)
        #expect(store.ordered.map(\.itemId) == ["first", "other", "stuck"])
        #expect(Set(store.progress.keys) == ["first", "stuck", "other"])
    }

    @Test func failedRefreshKeepsEveryRow() async throws {
        let path = file()
        let server = StateStubServer { request in
            request.method == "PUT" ? Self.accept(request) : .data(#"{"items":[]}"#)
        }
        let store = makeStore(path, server)
        await store.update(itemID: "item", sha256: "s", position: 4, duration: 20, completed: false)
        server.goOffline()
        store.saveLocal(itemID: "later", sha256: "s", position: 2, duration: 20, completed: false)
        await #expect(throws: (any Error).self) { try await store.refresh() }
        #expect(store.state("item")?.dirty == false && store.state("later")?.dirty == true)
        #expect(makeStore(path, server).rows == store.rows)
    }
}
