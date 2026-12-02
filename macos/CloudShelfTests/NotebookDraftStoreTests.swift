import Foundation
import Testing
@testable import CloudShelf

/// One notebook page on a server kept in memory, behind `StateStubServer`. Every accepted PUT moves
/// the revision and the ETag on, and a stale `If-Match` answers 412.
nonisolated final class FakeNotebookServer: @unchecked Sendable {
    private let lock = NSLock()
    private var revision: Int
    private var ink: Any
    private var pageCount = 1

    init(revision: Int = 1, strokes: [String] = []) {
        self.revision = revision
        ink = ["strokes": strokes.map(Self.stroke)]
    }

    static func stroke(_ id: String) -> [String: Any] {
        ["id": id, "tool": "pen", "color": "#18332A", "width": 1.5, "points": [["x": 1.0, "y": 1.0]]]
    }

    var currentRevision: Int { lock.withLock { revision } }
    var strokeIDs: [String] {
        lock.withLock { ((ink as? [String: Any])?["strokes"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String } }
    }

    /// Another device saved the page.
    func changeElsewhere(strokes: [String]) {
        lock.withLock {
            revision += 1
            ink = ["strokes": strokes.map(Self.stroke)]
        }
    }

    func handle(_ request: StateStubServer.Request) -> StateStubServer.Response {
        lock.withLock {
            switch request.method {
            case "POST":
                pageCount += 1
                return .data(#"{"pageIndex":\#(pageCount - 1),"revision":1}"#)
            case "PUT":
                guard let match = request.header("If-Match") else { return .status(428, error: "If-Match is required") }
                guard match == etag else { return .status(412, error: "page revision changed") }
                revision += 1
                ink = (try? JSONSerialization.jsonObject(with: request.body)) ?? ink
                return page
            default:
                return page
            }
        }
    }

    private var etag: String { "\"rev-\(revision)\"" }
    private var page: StateStubServer.Response {
        let data: [String: Any] = ["notebookId": "note", "pageIndex": 0, "revision": revision, "updatedAt": "2026-01-01T00:00:00Z", "ink": ink]
        return .init(headers: ["ETag": etag], body: try! JSONSerialization.data(withJSONObject: ["data": data]))
    }
}

nonisolated private func document(_ ids: String...) -> InkDocument {
    InkDocument(strokes: ids.map { InkStroke(id: $0, tool: "pen", color: "#18332A", width: 1.5, points: [InkPoint(x: 1, y: 1, pressure: nil)]) })
}

struct NotebookDraftRuleTests {
    private func draft(_ id: String = "local", revision: Int = 1, etag: String = "e1", dirty: Bool = true, updatedAt: Int64 = 10) -> NotebookPageDraft {
        NotebookPageDraft(notebookId: "note", pageIndex: 0, pageJson: NotebookInkJSON.encode(document(id)), serverRevision: revision,
                          serverEtag: etag, dirty: dirty, updatedAt: updatedAt)
    }

    @Test func localSaveKeepsTheServerBaseAndAlwaysMovesForward() {
        let first = NotebookDraftRules.localSave(current: nil, notebookID: "note", pageIndex: 2, pageJson: "{}", now: 10)
        #expect(first.serverRevision == 0 && first.serverEtag.isEmpty && first.dirty && first.updatedAt == 10 && first.pageIndex == 2)
        let clean = draft(revision: 4, etag: "e4", dirty: false, updatedAt: 50)
        let second = NotebookDraftRules.localSave(current: clean, notebookID: "note", pageIndex: 0, pageJson: "{}", now: 10)
        #expect(second.serverRevision == 4 && second.serverEtag == "e4" && second.dirty)
        // The clock went back: the stamp still moves on by one.
        #expect(second.updatedAt == 51)
        #expect(NotebookDraftRules.localSave(current: clean, notebookID: "note", pageIndex: 0, pageJson: "{}", now: 90).updatedAt == 90)
    }

    @Test func aFetchNeverReplacesADirtyDraft() {
        let dirty = draft(revision: 3)
        #expect(NotebookDraftRules.openDecision(current: nil, beforeRequest: nil, serverRevision: 3, reloadDirty: false) == .takeServer)
        #expect(NotebookDraftRules.openDecision(current: draft(dirty: false), beforeRequest: draft(dirty: false), serverRevision: 9, reloadDirty: false) == .takeServer)
        #expect(NotebookDraftRules.openDecision(current: dirty, beforeRequest: dirty, serverRevision: 3, reloadDirty: false) == .uploadLocal)
        #expect(NotebookDraftRules.openDecision(current: dirty, beforeRequest: dirty, serverRevision: 4, reloadDirty: false) == .conflict)
        #expect(NotebookDraftRules.openDecision(current: draft(revision: 0, etag: ""), beforeRequest: nil, serverRevision: 1, reloadDirty: false) == .unknownBaseConflict)
    }

    @Test func reloadServerWinsUnlessTheDraftChangedDuringTheRequest() {
        let dirty = draft(revision: 3)
        #expect(NotebookDraftRules.openDecision(current: dirty, beforeRequest: dirty, serverRevision: 4, reloadDirty: true) == .takeServer)
        let newer = draft("newer", revision: 3, updatedAt: 11)
        #expect(NotebookDraftRules.openDecision(current: newer, beforeRequest: dirty, serverRevision: 4, reloadDirty: true) == .conflict)
        #expect(NotebookDraftRules.openDecision(current: newer, beforeRequest: dirty, serverRevision: 3, reloadDirty: true) == .uploadLocal)
        #expect(NotebookDraftRules.openDecision(current: dirty, beforeRequest: nil, serverRevision: 3, reloadDirty: true) == .uploadLocal)
    }

    @Test func uploadNeedsADirtyDraftWithAKnownBase() {
        #expect(NotebookDraftRules.uploadDecision(draft(dirty: false)) == .alreadySaved)
        #expect(NotebookDraftRules.uploadDecision(draft(revision: 0)) == .unknownBaseConflict)
        #expect(NotebookDraftRules.uploadDecision(draft(etag: " ")) == .unknownBaseConflict)
        #expect(NotebookDraftRules.uploadDecision(draft()) == .upload)
    }

    @Test func failuresSortIntoAndroidResultTypes() {
        func sort(_ error: any Error) -> NotebookAPIResult<Int> { NotebookDraftRules.failure(error) }
        if case .conflict(let message) = sort(APIError.status(412, #"{"data":{"error":"page revision changed"}}"#)) {
            #expect(message == "page revision changed")
        } else { Issue.record("412 is a conflict") }
        if case .httpError(let status, let message) = sort(APIError.status(428, #"{"data":{"error":"If-Match is required"}}"#)) {
            #expect(status == 428 && message == "If-Match is required")
        } else { Issue.record("428 is an HTTP error") }
        if case .httpError(_, let message) = sort(APIError.status(503, "<html>")) {
            #expect(message == "CloudShelf returned HTTP 503")
        } else { Issue.record("503 is an HTTP error") }
        if case .httpError(_, let message) = sort(APIError.status(409, #"{"data":{"error":" "}}"#)) {
            #expect(message == "CloudShelf returned HTTP 409")
        } else { Issue.record("409 is an HTTP error") }
        if case .networkError(let message) = sort(URLError(.notConnectedToInternet)) {
            #expect(!message.isEmpty)
        } else { Issue.record("no answer is a network error") }
    }

    @Test func inkJSONIsStableAndAnUnreadableDraftIsAnEmptyPage() {
        #expect(NotebookInkJSON.encode(document("a")) == NotebookInkJSON.encode(NotebookInkJSON.decode(NotebookInkJSON.encode(document("a")))))
        #expect(NotebookInkJSON.decode("not json").strokes.isEmpty)
        // An unknown pressure is left out, as the server expects.
        #expect(!NotebookInkJSON.encode(document("a")).contains("pressure"))
        #expect(NotebookDraftStore.folderName("../a b") == "%2E%2E%2Fa%20b")
    }
}

struct NotebookDraftStoreTests {
    private final class Clock {
        var value: Int64 = 1000
        func next() -> Int64 {
            value += 1
            return value
        }
    }

    private func makeStore(_ folder: URL, _ server: StateStubServer) -> NotebookDraftStore {
        let client = server.client
        let clock = Clock()
        return NotebookDraftStore(directory: folder, client: { client }, clock: { clock.next() })
    }

    private func seed(_ store: NotebookDraftStore, _ id: String, revision: Int, etag: String) async {
        // Writes a dirty draft with a chosen base, the way a save on a loaded page leaves one.
        let draft = NotebookPageDraft(notebookId: "note", pageIndex: 0, pageJson: NotebookInkJSON.encode(document(id)),
                                      serverRevision: revision, serverEtag: etag, dirty: true, updatedAt: 1)
        let url = store.directory.appendingPathComponent("note/0.json")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(draft).write(to: url)
    }

    @Test func unknownBaselineRetryDoesNotContactOrOverwriteServer() async throws {
        let server = StateStubServer()
        let store = makeStore(stateStoreTempFolder(), server)
        await seed(store, "local", revision: 0, etag: "")
        let state = await store.retrySave(notebookID: "note", pageIndex: 0)
        #expect(state.syncState == .conflict && state.message == NotebookDraftRules.unknownBaseMessage)
        #expect(state.document.strokes.map(\.id) == ["local"])
        #expect(store.draft(notebookID: "note", pageIndex: 0)?.serverRevision == 0)
        #expect(server.requests.isEmpty)
    }

    @Test func openingACleanPageStoresTheServerPageAsADraft() async throws {
        let fake = FakeNotebookServer(revision: 3, strokes: ["server"])
        let server = StateStubServer { fake.handle($0) }
        let store = makeStore(stateStoreTempFolder(), server)
        let state = await store.openPage(notebookID: "note", pageIndex: 0)
        #expect(state.syncState == .saved && state.message == nil && state.document.strokes.map(\.id) == ["server"])
        let draft = try #require(store.draft(notebookID: "note", pageIndex: 0))
        #expect(draft.serverRevision == 3 && draft.serverEtag == "\"rev-3\"" && !draft.dirty)
        #expect(draft.document.strokes.map(\.id) == ["server"])
        #expect(server.lines == ["GET /api/v1/notebooks/note/pages/0"])
        #expect(server.requests[0].header("Authorization") == "Bearer test-token")
        #expect(store.dirtyPages.isEmpty)
    }

    @Test func everySaveIsWrittenThenSentWithIfMatch() async throws {
        let fake = FakeNotebookServer()
        let server = StateStubServer { fake.handle($0) }
        let store = makeStore(stateStoreTempFolder(), server)
        _ = await store.openPage(notebookID: "note", pageIndex: 0)
        let first = await store.saveCompletedDocument(notebookID: "note", pageIndex: 0, document: document("a"))
        let second = await store.saveCompletedDocument(notebookID: "note", pageIndex: 0, document: document("a", "b"))
        #expect(first.syncState == .saved && second.syncState == .saved)
        #expect(second.document.strokes.map(\.id) == ["a", "b"])
        let puts = server.requests.filter { $0.method == "PUT" }
        #expect(puts.map { $0.header("If-Match") } == ["\"rev-1\"", "\"rev-2\""])
        #expect(puts.allSatisfy { $0.header("Content-Type") == "application/json" && $0.path == "/api/v1/notebooks/note/pages/0" })
        // The page GET and PUT are JSON calls like the rest: `Accept` and the 30 second timeout.
        #expect(server.requests.count >= 3 && server.requests.allSatisfy { $0.header("Accept") == "application/json" })
        #expect(((puts[1].json["strokes"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String } == ["a", "b"])
        let draft = try #require(store.draft(notebookID: "note", pageIndex: 0))
        #expect(!draft.dirty && draft.serverRevision == 3 && draft.serverEtag == "\"rev-3\"")
        #expect(fake.strokeIDs == ["a", "b"] && store.dirtyPages.isEmpty)
    }

    @Test func offlineInkStaysDirtySurvivesRelaunchAndIsSentOnReconnect() async throws {
        let folder = stateStoreTempFolder()
        let fake = FakeNotebookServer()
        let server = StateStubServer { fake.handle($0) }
        let store = makeStore(folder, server)
        _ = await store.openPage(notebookID: "note", pageIndex: 0)
        server.goOffline()
        let offline = await store.saveCompletedDocument(notebookID: "note", pageIndex: 0, document: document("offline"))
        #expect(offline.syncState == .offline && offline.message?.hasPrefix("Saved locally. ") == true)
        #expect(offline.document.strokes.map(\.id) == ["offline"])
        #expect(store.isDirty(notebookID: "note", pageIndex: 0))

        // Opening while still offline shows the local ink.
        let reopened = await store.openPage(notebookID: "note", pageIndex: 0)
        #expect(reopened.syncState == .offline && reopened.document.strokes.map(\.id) == ["offline"])

        let relaunched = makeStore(folder, server)
        #expect(relaunched.dirtyPages == [NotebookPageKey(notebookId: "note", pageIndex: 0)])
        #expect(relaunched.draft(notebookID: "note", pageIndex: 0)?.dirty == true)
        server.respond { fake.handle($0) }
        let states = await relaunched.retryDirtyDrafts()
        #expect(states[NotebookPageKey(notebookId: "note", pageIndex: 0)]?.syncState == .saved)
        #expect(fake.strokeIDs == ["offline"] && relaunched.dirtyPages.isEmpty)
        #expect(makeStore(folder, server).dirtyPages.isEmpty)
    }

    @Test func aPageThatNeverLoadedBecomesTheUnknownBaseConflict() async throws {
        let fake = FakeNotebookServer(strokes: ["server"])
        let server = StateStubServer()
        let store = makeStore(stateStoreTempFolder(), server)
        let empty = await store.openPage(notebookID: "note", pageIndex: 0)
        #expect(empty.syncState == .offline && empty.document.strokes.isEmpty && empty.message != nil)
        let drawn = await store.saveCompletedDocument(notebookID: "note", pageIndex: 0, document: document("blind"))
        #expect(drawn.syncState == .conflict && drawn.message == NotebookDraftRules.unknownBaseMessage)

        server.respond { fake.handle($0) }
        let before = server.requests.count
        let opened = await store.openPage(notebookID: "note", pageIndex: 0)
        #expect(opened.syncState == .conflict && opened.message == NotebookDraftRules.unknownBaseMessage)
        #expect(opened.document.strokes.map(\.id) == ["blind"])
        #expect(server.lines.dropFirst(before) == ["GET /api/v1/notebooks/note/pages/0"])
        #expect(fake.strokeIDs == ["server"])

        // "Retry local" replaces the server page with the local ink.
        let kept = await store.retryConflict(notebookID: "note", pageIndex: 0)
        #expect(kept.syncState == .saved && fake.strokeIDs == ["blind"])
        #expect(store.draft(notebookID: "note", pageIndex: 0)?.dirty == false)
    }

    @Test func openingADirtyDraftOnTheServerRevisionSendsIt() async throws {
        let fake = FakeNotebookServer(revision: 2, strokes: ["server"])
        let server = StateStubServer { fake.handle($0) }
        let store = makeStore(stateStoreTempFolder(), server)
        await seed(store, "mine", revision: 2, etag: "\"rev-2\"")
        let state = await store.openPage(notebookID: "note", pageIndex: 0)
        #expect(state.syncState == .saved && state.document.strokes.map(\.id) == ["mine"])
        #expect(server.lines == ["GET /api/v1/notebooks/note/pages/0", "PUT /api/v1/notebooks/note/pages/0"])
        #expect(fake.strokeIDs == ["mine"] && fake.currentRevision == 3)
    }

    @Test func openingADirtyDraftOnAnOlderRevisionIsAConflictAndReloadTakesTheServer() async throws {
        let fake = FakeNotebookServer(revision: 5, strokes: ["server"])
        let server = StateStubServer { fake.handle($0) }
        let store = makeStore(stateStoreTempFolder(), server)
        await seed(store, "mine", revision: 4, etag: "\"rev-4\"")
        let state = await store.openPage(notebookID: "note", pageIndex: 0)
        #expect(state.syncState == .conflict && state.message == NotebookDraftRules.conflictMessage)
        #expect(state.document.strokes.map(\.id) == ["mine"])
        #expect(server.lines == ["GET /api/v1/notebooks/note/pages/0"])
        #expect(store.draft(notebookID: "note", pageIndex: 0)?.dirty == true)

        let reloaded = await store.openPage(notebookID: "note", pageIndex: 0, reloadDirty: true)
        #expect(reloaded.syncState == .saved && reloaded.document.strokes.map(\.id) == ["server"])
        let draft = try #require(store.draft(notebookID: "note", pageIndex: 0))
        #expect(!draft.dirty && draft.serverRevision == 5 && draft.document.strokes.map(\.id) == ["server"])
        #expect(fake.strokeIDs == ["server"] && store.dirtyPages.isEmpty)
    }

    @Test func aStaleSaveIsAConflictUntilRetryLocalOverwrites() async throws {
        let fake = FakeNotebookServer()
        let server = StateStubServer { fake.handle($0) }
        let store = makeStore(stateStoreTempFolder(), server)
        _ = await store.openPage(notebookID: "note", pageIndex: 0)
        fake.changeElsewhere(strokes: ["theirs"])
        let conflict = await store.saveCompletedDocument(notebookID: "note", pageIndex: 0, document: document("mine"))
        #expect(conflict.syncState == .conflict && conflict.message == NotebookDraftRules.conflictMessage)
        #expect(conflict.document.strokes.map(\.id) == ["mine"])
        var draft = try #require(store.draft(notebookID: "note", pageIndex: 0))
        #expect(draft.dirty && draft.serverRevision == 1 && draft.serverEtag == "\"rev-1\"")

        // "Retry saving" sends the same ETag again: it never rebases.
        let again = await store.retrySave(notebookID: "note", pageIndex: 0)
        #expect(again.syncState == .conflict && fake.strokeIDs == ["theirs"])
        #expect(server.requests.last?.header("If-Match") == "\"rev-1\"")

        let before = server.requests.count
        let kept = await store.retryConflict(notebookID: "note", pageIndex: 0)
        #expect(kept.syncState == .saved && kept.document.strokes.map(\.id) == ["mine"])
        #expect(server.lines.dropFirst(before) == ["GET /api/v1/notebooks/note/pages/0", "PUT /api/v1/notebooks/note/pages/0"])
        #expect(server.requests.last?.header("If-Match") == "\"rev-2\"")
        draft = try #require(store.draft(notebookID: "note", pageIndex: 0))
        #expect(!draft.dirty && draft.serverRevision == 3 && fake.strokeIDs == ["mine"])
    }

    @Test func retryLocalWhileOfflineKeepsTheDraft() async throws {
        let server = StateStubServer()
        let store = makeStore(stateStoreTempFolder(), server)
        await seed(store, "mine", revision: 4, etag: "\"rev-4\"")
        let offline = await store.retryConflict(notebookID: "note", pageIndex: 0)
        #expect(offline.syncState == .offline && offline.document.strokes.map(\.id) == ["mine"])
        server.respond { _ in .status(500, error: "disk full") }
        let failed = await store.retryConflict(notebookID: "note", pageIndex: 0)
        #expect(failed.syncState == .error && failed.message == "disk full")
        let draft = try #require(store.draft(notebookID: "note", pageIndex: 0))
        #expect(draft.dirty && draft.serverRevision == 4)
        let missing = await store.retryConflict(notebookID: "note", pageIndex: 7)
        #expect(missing.syncState == .error && missing.message == "Local draft is unavailable")
    }

    @Test func pausedSyncCannotOverwriteNewerCompletedDocument() async throws {
        let fake = FakeNotebookServer()
        let gate = StubGate()
        let firstPut = LockedFlag()
        let server = StateStubServer { request in
            if request.method == "PUT", firstPut.setOnce() {
                let response = fake.handle(request)
                await gate.hold()
                return response
            }
            return fake.handle(request)
        }
        let store = makeStore(stateStoreTempFolder(), server)
        _ = await store.openPage(notebookID: "note", pageIndex: 0)
        async let first = store.saveCompletedDocument(notebookID: "note", pageIndex: 0, document: document("first"))
        await gate.waitUntilHeld()
        async let second = store.saveCompletedDocument(notebookID: "note", pageIndex: 0, document: document("first", "second"))
        // The second save is on disk before the first request returns.
        while store.draft(notebookID: "note", pageIndex: 0)?.document.strokes.count != 2 { await Task.yield() }
        gate.open()
        let (firstState, secondState) = await (first, second)
        #expect(firstState.syncState == .saving && firstState.document.strokes.map(\.id) == ["first", "second"])
        #expect(secondState.syncState == .saved)
        let puts = server.requests.filter { $0.method == "PUT" }
        #expect(puts.map { $0.header("If-Match") } == ["\"rev-1\"", "\"rev-2\""])
        #expect(fake.strokeIDs == ["first", "second"])
        #expect(store.draft(notebookID: "note", pageIndex: 0)?.dirty == false)
    }

    @Test func aServerErrorKeepsLocalInkAndSaysWhy() async throws {
        let fake = FakeNotebookServer()
        let server = StateStubServer { fake.handle($0) }
        let store = makeStore(stateStoreTempFolder(), server)
        _ = await store.openPage(notebookID: "note", pageIndex: 0)
        server.respond { _ in .status(503) }
        let failed = await store.saveCompletedDocument(notebookID: "note", pageIndex: 0, document: document("local-ink"))
        #expect(failed.syncState == .error && failed.message == "CloudShelf returned HTTP 503")
        #expect(failed.document.strokes.map(\.id) == ["local-ink"])
        let opened = await store.openPage(notebookID: "note", pageIndex: 0)
        #expect(opened.syncState == .error && opened.document.strokes.map(\.id) == ["local-ink"])
        #expect(store.draft(notebookID: "note", pageIndex: 0)?.dirty == true)
        // A 412 on the GET itself reads as offline, as on Android.
        server.respond { _ in .status(412) }
        #expect(await store.openPage(notebookID: "note", pageIndex: 0).syncState == .offline)
    }

    @Test func addPageStoresACleanEmptyDraftAndNeedsAConnection() async throws {
        let fake = FakeNotebookServer()
        let server = StateStubServer { fake.handle($0) }
        let store = makeStore(stateStoreTempFolder(), server)
        let added = await store.addPage(notebookID: "note")
        #expect(try added.get() == 1)
        #expect(server.lines == ["POST /api/v1/notebooks/note/pages"] && server.requests[0].body.isEmpty)
        let draft = try #require(store.draft(notebookID: "note", pageIndex: 1))
        #expect(!draft.dirty && draft.serverRevision == 1 && draft.serverEtag.isEmpty && draft.document.strokes.isEmpty)

        server.goOffline()
        guard case .failure(let offline) = await store.addPage(notebookID: "note") else { Issue.record("offline add must fail"); return }
        #expect(offline.offline && offline.message.hasPrefix("A connection is required to add a page. "))
        server.respond { _ in .status(409, error: "notebook is full") }
        guard case .failure(let full) = await store.addPage(notebookID: "note") else { Issue.record("a refused add must fail"); return }
        #expect(!full.offline && full.message == "notebook is full")
        #expect(store.draft(notebookID: "note", pageIndex: 2) == nil)
    }

    @Test func saveLocalWritesWithoutTheNetwork() async throws {
        let server = StateStubServer()
        let folder = stateStoreTempFolder()
        let store = makeStore(folder, server)
        let first = store.saveLocal(notebookID: "note/1", pageIndex: 3, document: document("a"))
        let second = store.saveLocal(notebookID: "note/1", pageIndex: 3, document: document("a", "b"))
        #expect(first.dirty && second.updatedAt > first.updatedAt && server.requests.isEmpty)
        #expect(makeStore(folder, server).draft(notebookID: "note/1", pageIndex: 3)?.document.strokes.count == 2)
        #expect(makeStore(folder, server).dirtyPages == [NotebookPageKey(notebookId: "note/1", pageIndex: 3)])
    }
}
