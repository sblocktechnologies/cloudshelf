import CryptoKit
import Foundation
import Testing
@testable import CloudShelf

nonisolated private let edition = SHA256.hex(Data("edition".utf8))

nonisolated private func record(_ position: Int, item: String = "video", readAt: Int64? = nil) -> SyncJSON {
    var locator: SyncJSON = ["position": position, "duration": 100]
    if let readAt { locator["readAt"] = readAt }
    return ["itemId": item, "content": edition, "kind": "video", "slot": "progress", "device": "device", "locator": locator]
}

nonisolated private func object(_ data: Data) -> SyncJSON { (try? JSONSerialization.jsonObject(with: data)) as? SyncJSON ?? [:] }
nonisolated private func int(_ value: Any?) -> Int64 { (value as? NSNumber)?.int64Value ?? -1 }
nonisolated private func position(of record: SyncJSON?) -> Int64 { int((record?["locator"] as? SyncJSON)?["position"]) }

nonisolated private struct LostAcknowledgment: Error {}

/// Every write is its own head, in arrival order. A retry must send the same bytes.
nonisolated private final class Server: SyncTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var operations: [String] = []
    private var bodies: [String: Data] = [:]
    var loseAck = false
    var onPublish: (() -> Void)?

    var writes: [SyncJSON] { lock.withLock { operations.map { object(bodies[$0]!) } } }

    func publish(_ record: Data) throws -> SyncAck {
        let op = object(record)["operation"] as? String ?? ""
        let revision: Int64 = try lock.withLock {
            if let existing = bodies[op] {
                guard existing == record else { throw SyncHTTPError(status: 409) }
            } else {
                operations.append(op)
                bodies[op] = record
            }
            return Int64(operations.firstIndex(of: op)! + 1)
        }
        onPublish?()
        if loseAck { throw LostAcknowledgment() }
        return SyncAck(revision: revision, heads: [revision], created: "server-time", needsAttention: false)
    }

    func putBlob(hash: String, bytes: Data) throws { #expect(hash == SHA256.hex(bytes)) }

    func records(after: Int64) throws -> [SyncJSON] {
        lock.withLock {
            operations.enumerated().compactMap { index, op in
                let revision = Int64(index + 1)
                guard revision > after else { return nil }
                let manifest = String(decoding: bodies[op]!, as: UTF8.self)
                return ["revision": revision, "heads": [revision], "needsAttention": false, "created": "server-time",
                        "manifest": manifest, "manifestSha256": SHA256.hex(Data(manifest.utf8))]
            }
        }
    }

    func getBlob(hash: String) throws -> Data { Data() }
}

/// Tracks heads the way the real server does: a record replaces its base and whatever it resolves.
nonisolated private final class ForkingServer: SyncTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let pageSize: Int
    private(set) var rows: [Data] = []
    private(set) var heads = Set<Int64>()
    var beforePublish: (() -> Void)?

    init(pageSize: Int = 100) { self.pageSize = pageSize }

    var sortedHeads: [Int64] { lock.withLock { heads.sorted() } }
    var sent: [SyncJSON] { lock.withLock { rows.map(object) } }

    func publish(_ record: Data) throws -> SyncAck {
        beforePublish?()
        return try lock.withLock {
            let value = object(record)
            if let known = rows.firstIndex(where: { object($0)["operation"] as? String == value["operation"] as? String }) {
                guard rows[known] == record else { throw SyncHTTPError(status: 409) }
                return SyncAck(revision: Int64(known + 1), heads: heads.sorted(), created: "server-time", needsAttention: heads.count > 1)
            }
            rows.append(record)
            let revision = Int64(rows.count)
            heads.remove(int(value["baseRevision"]))
            for resolved in value["resolves"] as? [Any] ?? [] { heads.remove(int(resolved)) }
            heads.insert(revision)
            return SyncAck(revision: revision, heads: heads.sorted(), created: "server-time", needsAttention: heads.count > 1)
        }
    }

    func putBlob(hash: String, bytes: Data) throws { #expect(hash == SHA256.hex(bytes)) }

    func records(after: Int64) throws -> [SyncJSON] {
        lock.withLock {
            rows.enumerated().filter { Int64($0.offset + 1) > after }.prefix(pageSize).map { index, body in
                let manifest = String(decoding: body, as: UTF8.self)
                return ["revision": Int64(index + 1), "heads": heads.sorted(), "needsAttention": heads.count > 1, "created": "server-time",
                        "manifest": manifest, "manifestSha256": SHA256.hex(Data(manifest.utf8))]
            }
        }
    }

    func getBlob(hash: String) throws -> Data { Data() }
}

/// The cases of Android's `SyncOutboxTest`, against the Swift port of the journal.
@Suite(.serialized)
struct SyncOutboxTests {
    private let scope = (try? serverScope(URL(string: "https://example.test")!)) ?? ""

    private func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sync-outbox-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func outbox(_ root: URL? = nil, maxRecords: Int = 10_000) -> SyncOutbox {
        SyncOutbox(root: root ?? folder(), scope: scope, maxRecords: maxRecords)
    }

    private func place(_ outbox: SyncOutbox) throws -> Int64 {
        position(of: try outbox.resolvedProgress(itemID: "video", kind: "video", content: edition))
    }

    private func journal(_ root: URL, _ prefix: String) -> Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(scope).path)) ?? []).count { $0.hasPrefix(prefix) }
    }

    @Test func serverScopeIsTheOriginWithItsDefaultPort() throws {
        let https = SHA256.hex(Data("https://example.test:443".utf8))
        #expect(try serverScope(URL(string: "https://Example.TEST")!) == https)
        #expect(try serverScope(URL(string: "https://example.test:443/")!) == https)
        #expect(try serverScope(URL(string: "http://example.test")!) == SHA256.hex(Data("http://example.test:80".utf8)))
        #expect(throws: SyncOutboxError("Use a server origin, not a path.")) { try serverScope(URL(string: "https://example.test/shelf")!) }
        #expect(throws: SyncOutboxError.self) { try serverScope(URL(string: "https://user@example.test")!) }
        #expect(throws: SyncOutboxError.self) { try serverScope(URL(string: "ftp://example.test")!) }
    }

    @Test func offlineRestartLostAckAndBackwardSeek() throws {
        let root = folder(), server = Server()
        var box = outbox(root)
        try box.queue(record(90))
        server.loseAck = true
        #expect(throws: LostAcknowledgment.self) { try box.synchronize(server) }
        #expect(box.status(record(90)) == .queued)
        box = outbox(root)
        try box.queue(record(10))
        server.loseAck = false
        try box.synchronize(server)
        let values = server.writes
        #expect(values.count == 2)
        #expect(int(values[0]["baseRevision"]) == 0)
        #expect(int(values[1]["baseRevision"]) == 1)
        #expect(position(of: values[1]) == 10)
        #expect(box.status(record(10)) == .synced)
        let other = try serverScope(URL(string: "https://other.test")!)
        #expect(SyncOutbox(root: root, scope: other).status(record(10)) == .local)
    }

    @Test func lateAckDoesNotClearNewGenerationOrBlockLocalSave() throws {
        let box = outbox(), server = Server()
        try box.queue(record(90))
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        server.onPublish = { entered.signal(); _ = release.wait(timeout: .now() + 5) }
        let finished = DispatchSemaphore(value: 0)
        Thread.detachNewThread { try? box.synchronize(server); finished.signal() }
        #expect(entered.wait(timeout: .now() + 5) == .success)
        try box.queue(record(10))
        release.signal()
        #expect(finished.wait(timeout: .now() + 5) == .success)
        #expect(box.status(record(10)) == .queued)
        server.onPublish = nil
        try box.synchronize(server)
        #expect(box.status(record(10)) == .synced)
    }

    @Test func quotaDoesNotDiscardPriorOperations() throws {
        let root = folder()
        let box = outbox(root, maxRecords: 1)
        try box.queue(record(90))
        #expect(throws: SyncOutboxError.full) { try box.queue(record(10)) }
        let server = Server()
        try outbox(root).synchronize(server)
        #expect(server.writes.count == 1)
        #expect(position(of: server.writes[0]) == 90)
    }

    @Test func newDeviceAdoptsLatestCloudProgressButKeepsUnsentLocalProgress() throws {
        let server = Server()
        let first = outbox()
        try first.queue(record(63))
        try first.synchronize(server)

        let second = outbox()
        try second.synchronize(server)
        #expect(try place(second) == 63)
        let local = try second.localRecords(itemID: "video", kind: "video", content: edition)
        #expect(local.count == 1 && position(of: local.first) == 63)

        try second.queue(record(12))
        #expect(try place(second) == 12)
    }

    @Test func aForkedPlaceHealsToTheNewestOneOnEveryDevice() throws {
        let server = ForkingServer()
        let first = outbox()
        try first.queue(record(63)); try first.synchronize(server)
        // A second device saves before it has downloaded anything, so its record has no base and the stream forks.
        let second = outbox()
        try second.queue(record(5)); try second.synchronize(server)
        #expect(server.heads.count == 2)
        try first.synchronize(server)
        // The older head gives way, though it is still a head; the newer one stays put.
        #expect(try place(first) == 5)
        #expect(try place(second) == 5)
        try first.synchronize(server); try second.synchronize(server)
        #expect(server.heads.count == 1)
        #expect(try place(first) == 5)
        #expect(try place(second) == 5)
        try second.synchronize(server)
        #expect(server.heads.count == 1)
        #expect(second.status(record(5)) == .synced)
        // A device that keeps saving on its own chain forks the stream again; the newest place still wins.
        try first.queue(record(70)); try first.synchronize(server); try second.synchronize(server)
        #expect(server.heads.count == 2)
        #expect(try place(second) == 70)
        #expect(try place(first) == 70)
        try second.synchronize(server)
        #expect(server.heads.count == 1)
    }

    @Test func anOpenReaderCanAskForANewerPlaceWithoutMoving() throws {
        let server = ForkingServer()
        let first = outbox(), second = outbox()
        func newer(_ box: SyncOutbox) throws -> SyncJSON? { try box.newerProgress(itemID: "video", kind: "video", content: edition) }
        try first.queue(record(10)); try first.synchronize(server); try second.synchronize(server)
        #expect(try place(second) == 10)
        try second.synchronize(server); try first.synchronize(server)
        #expect(try newer(second) == nil)
        // The second device's adoption is a newer record for the first, at the same place: the reader compares places.
        #expect(position(of: try newer(first)) == 10)
        try first.queue(record(40)); try first.synchronize(server); try second.synchronize(server)
        #expect(position(of: try newer(second)) == 40)
        // Asking queued nothing and moved nothing.
        #expect(position(of: try second.localRecords(itemID: "video", kind: "video", content: edition).first) == 10)
        #expect(try newer(first) == nil)
        // A save not uploaded yet keeps this device where it is.
        try second.queue(record(12))
        #expect(try newer(second) == nil)
    }

    @Test func aFirstDownloadKeepsOnlyReadablePlacesAndMarksItselfCaughtUp() throws {
        let server = ForkingServer(pageSize: 20)
        let first = outbox()
        for position in 1...65 { try first.queue(record(position)); try first.synchronize(server) }
        let root = folder()
        let second = outbox(root)
        #expect(!second.caughtUp())
        try second.synchronize(server)
        #expect(second.caughtUp())
        // Four pages of superseded places, one stream: only its head is on disk.
        #expect(journal(root, "remote-") == 1)
        #expect(try place(second) == 65)
        #expect(outbox(root).caughtUp())
    }

    @Test func anOfflineRunOfPlacesUploadsAsItsLastOne() throws {
        let root = folder(), server = ForkingServer()
        let tablet = outbox(root)
        try tablet.queue(record(1)); try tablet.synchronize(server)
        for position in 2...60 { try tablet.queue(record(position)) }
        try tablet.synchronize(server)
        // One request for 59 page turns, built on the place the first of them followed.
        #expect(server.rows.count == 2)
        let sent = try #require(server.sent.last)
        #expect(position(of: sent) == 60)
        #expect(int(sent["baseRevision"]) == 1)
        #expect(server.sortedHeads == [2])
        #expect(tablet.status(record(60)) == .synced)
        #expect(journal(root, "op-") == 1)
        // A place adopted from another device names its base and is sent whole, then the run after it.
        let phone = outbox()
        try phone.synchronize(server); try phone.queue(record(70)); try phone.synchronize(server)
        try tablet.synchronize(server)
        #expect(try place(tablet) == 70)
        for position in 71...75 { try tablet.queue(record(position)) }
        try tablet.synchronize(server)
        #expect(server.sent.suffix(2).map { position(of: $0) } == [70, 75])
        #expect(server.heads.count == 1)
        // A save whose acknowledgment was lost may be on the server, so it is sent again as it was.
        try tablet.queue(record(80))
        let lossy = Server()
        lossy.loseAck = true
        #expect(throws: LostAcknowledgment.self) { try tablet.synchronize(lossy) }
        try tablet.queue(record(81)); try tablet.queue(record(82)); try tablet.synchronize(server)
        #expect(server.sent.suffix(2).map { position(of: $0) } == [80, 82])
        #expect(server.heads.count == 1)
        #expect(try place(tablet) == 82)
    }

    @Test func aQueueWaitingToUploadDoesNotHideAnotherDevicesPlace() throws {
        let server = ForkingServer()
        let phone = outbox()
        try phone.queue(record(40)); try phone.synchronize(server)
        // The tablet has its own unsent place in another book when it first hears of this one.
        let tablet = outbox()
        try tablet.queue(record(5, item: "other"))
        nonisolated(unsafe) var seen: Int64?
        server.beforePublish = { seen = position(of: try? tablet.newerProgress(itemID: "video", kind: "video", content: edition)) }
        try tablet.synchronize(server)
        #expect(seen == 40)
        #expect(try place(tablet) == 40)
    }

    @Test func thePlaceReadLastWinsNotThePlaceThatArrivedLast() throws {
        let server = ForkingServer()
        let phone = outbox(), tablet = outbox()
        try phone.queue(record(10, readAt: 1_000)); try phone.synchronize(server); try tablet.synchronize(server)
        #expect(try place(tablet) == 10)
        try tablet.synchronize(server); try phone.synchronize(server)
        // The tablet reads offline on Monday, the phone reads further on Tuesday, and the tablet's
        // place reaches the server on Wednesday.
        try tablet.queue(record(20, readAt: 2_000)); try phone.queue(record(30, readAt: 3_000)); try phone.synchronize(server)
        try tablet.synchronize(server)
        #expect(server.heads.count == 2)
        #expect(try place(phone) == 30)
        #expect(try place(tablet) == 30)
        try tablet.synchronize(server); try phone.synchronize(server); try tablet.synchronize(server)
        #expect(server.heads.count == 1)
        #expect(try place(phone) == 30)
        #expect(try place(tablet) == 30)
        // The adopted place kept Tuesday's time, so a place read after it still wins.
        #expect(int((server.sent.last?["locator"] as? SyncJSON)?["readAt"]) == 3_000)
        // An unsent place read before the phone's gives way as soon as the phone's is known.
        try phone.queue(record(50, readAt: 5_000)); try phone.synchronize(server)
        try tablet.queue(record(40, readAt: 4_000))
        #expect(try place(tablet) == 40)
        try tablet.synchronize(server)
        #expect(try place(tablet) == 50)
        // The same place saved again is one checkpoint, whatever the clock says.
        let before = try tablet.recentRecords().count
        let op = try tablet.queue(record(60, readAt: 6_000))
        #expect(try tablet.queue(record(60, readAt: 7_000)) == op)
        #expect(try tablet.recentRecords().count == before)
    }

    @Test func progressKeepsOnlyWhatCanStillBeReadAndKeepsEveryQueuedSave() throws {
        let root = folder(), server = Server()
        let box = outbox(root)
        for position in 1...5 { try box.queue(record(position)); try box.synchronize(server) }
        // Five acknowledged saves of one stream: only the newest operation, its wire body and its ack stay.
        #expect(journal(root, "op-") == 1)
        #expect(journal(root, "wire-") == 1)
        #expect(journal(root, "ack-") == 1)
        // Downloaded copies that are no longer the stream's head are gone; the head stays.
        #expect(journal(root, "remote-") == 1)
        #expect(box.status(record(5)) == .synced)
        #expect(try place(box) == 5)
        // A save that can't be sent survives compaction and later builds on the kept acknowledgment.
        try box.queue(record(6))
        server.loseAck = true
        #expect(throws: LostAcknowledgment.self) { try box.synchronize(server) }
        #expect(journal(root, "op-") == 2)
        #expect(box.status(record(6)) == .queued)
        server.loseAck = false
        try box.synchronize(server)
        let sent = try #require(server.writes.last)
        #expect(position(of: sent) == 6)
        #expect(int(sent["baseRevision"]) == 5)
        #expect(box.status(record(6)) == .synced)
        #expect(journal(root, "op-") == 1)
        // A fresh outbox over the compacted journal reads the same state.
        #expect(outbox(root).status(record(6)) == .synced)
    }

    @Test func gameStreamsKeepEveryVersion() throws {
        let root = folder(), server = Server()
        let box = outbox(root)
        for n in 1...3 {
            try box.queue(["itemId": "game", "content": SHA256.hex(Data("rom".utf8)), "kind": "game", "slot": "number-1", "device": "device", "n": n])
            try box.synchronize(server)
        }
        #expect(journal(root, "op-") == 3)
        #expect(journal(root, "ack-") == 3)
        #expect(journal(root, "remote-") == 3)
    }

    @Test func anInterruptedPassLeavesOnlyOrphansTheNextPassRemoves() throws {
        let root = folder(), server = Server()
        let box = outbox(root)
        try box.queue(record(1)); try box.synchronize(server)
        let directory = root.appendingPathComponent(scope)
        // As if a pass died after removing an operation but before its wire body and ack.
        let ack = try #require(try FileManager.default.contentsOfDirectory(atPath: directory.path).first { $0.hasPrefix("ack-") })
        try FileManager.default.copyItem(at: directory.appendingPathComponent(ack),
                                         to: directory.appendingPathComponent("ack-00000000-0000-0000-0000-000000000000.json"))
        try Data("{}".utf8).write(to: directory.appendingPathComponent("wire-00000000-0000-0000-0000-000000000000.json"))
        try box.queue(record(2)); try box.synchronize(server)
        #expect(journal(root, "op-") == 1)
        #expect(journal(root, "ack-") == 1)
        #expect(journal(root, "wire-") == 1)
        #expect(box.status(record(2)) == .synced)
    }

    @Test func aTornAppendIsRebuiltFromTheLog() throws {
        let root = folder()
        let box = outbox(root)
        try box.queue(record(1)); try box.queue(record(2))
        let directory = root.appendingPathComponent(scope)
        // As if the process died after the append but before the pointer and the commit mark.
        let key = SyncOutbox.streamKey(record(2))
        try FileManager.default.removeItem(at: directory.appendingPathComponent("local-\(key).json"))
        try Data(#"{"generation":1,"format":1}"#.utf8).write(to: directory.appendingPathComponent("committed.json"))
        let reopened = outbox(root)
        #expect(position(of: try reopened.localProgress(itemID: "video", kind: "video", content: edition)) == 2)
        let server = Server()
        try reopened.synchronize(server)
        #expect(server.writes.count == 1 && position(of: server.writes.first) == 2)
    }

    @Test func aDamagedJournalBlocksAndRemovesNothing() throws {
        let root = folder()
        try outbox(root).queue(record(1))
        try Data("not json".utf8).write(to: root.appendingPathComponent(scope).appendingPathComponent("sequence.json"))
        let damaged = outbox(root)
        #expect(throws: SyncOutboxError.needsRecovery) { try damaged.queue(record(2)) }
        #expect(damaged.status(record(1)) == .attention)
        #expect(journal(root, "op-") == 1)
    }
}

/// The app-facing store over the journal: the switch, the wire format and the retry classes.
@MainActor
struct ProgressSyncTests {
    private func store(_ address: String, token: String = "token", transport: (any SyncTransport)? = nil) -> ProgressSync {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("progress-sync-\(UUID().uuidString)", isDirectory: true)
        let defaults = UserDefaults(suiteName: "progress-sync-\(UUID().uuidString)")!
        let sync = ProgressSync(root: root, defaults: defaults)
        let config = ServerConfig(baseURL: URL(string: address)!, token: token)
        sync.server = { config }
        if let transport { sync.makeTransport = { _ in transport } }
        return sync
    }

    @Test func syncIsOffOverPlainHTTPAndOnByDefaultWithAToken() throws {
        let plain = store("http://example.test")
        #expect(!plain.available && !plain.enabled)
        #expect(throws: SyncOutboxError(ProgressSync.unavailableMessage)) { try plain.setEnabled(true) }
        #expect(store("https://example.test").enabled)
        #expect(!store("https://example.test", token: " ").enabled)
        let paused = store("https://example.test")
        try paused.setEnabled(false)
        #expect(paused.available && !paused.enabled)
        try paused.setEnabled(true)
        #expect(paused.enabled)
        #expect(ProgressSync.preferenceKey("abc") == "save_progress_sync_enabled_abc")
    }

    /// A pass that waited for another once spun on the main actor after it ended, and froze the app.
    @Test(.timeLimit(.minutes(1))) func passesAskedForAtOnceAllEnd() async throws {
        let sync = store("https://example.test", transport: ForkingServer())
        async let first: Void = sync.refresh()
        async let second: Void = sync.refresh()
        async let third: Void = sync.refresh()
        _ = await (first, second, third)
        #expect(sync.message == nil)
    }

    @Test func aPlaceSavedWithNoNetworkSurvivesARelaunchAndUploadsOnce() async throws {
        let server = ForkingServer()
        let sync = store("https://example.test", transport: server)
        try sync.setEnabled(false)
        var locator = SyncLocator(page: 3, fraction: 0.42)
        locator.offset = 18_233
        await sync.save(itemID: "book", kind: "book", content: edition.uppercased(), locator: SyncLocator(page: 1, fraction: 0.1))
        await sync.save(itemID: "book", kind: "book", content: edition, locator: locator)
        #expect(sync.status(itemID: "book", kind: "book", content: edition) == .local)
        #expect(sync.local(itemID: "book", kind: "book", content: edition)?.offset == 18_233)
        #expect(server.rows.isEmpty)

        try sync.setEnabled(true)
        await sync.refresh()
        #expect(sync.message == nil)
        // Two page turns went up as one record, with the fields Android sends.
        #expect(server.rows.count == 1)
        let sent = try #require(server.sent.first)
        #expect(sent["kind"] as? String == "book" && sent["slot"] as? String == "progress" && sent["content"] as? String == edition)
        #expect(sent["device"] as? String == sync.device && int(sent["version"]) == 1 && int(sent["baseRevision"]) == 0)
        let wire = try #require(sent["locator"] as? SyncJSON)
        #expect(int(wire["page"]) == 3 && int(wire["offset"]) == 18_233 && int(wire["readAt"]) > 1_700_000_000_000)
        #expect(wire["mode"] == nil && wire["audioPositionMs"] == nil)
        #expect(sync.status(itemID: "book", kind: "book", content: edition) == .synced)
    }

    @Test func anotherDevicesLaterPlaceIsAdoptedOnOpen() async throws {
        let server = ForkingServer()
        let phone = store("https://example.test", transport: server)
        let tablet = store("https://example.test", transport: server)
        await phone.save(itemID: "book", kind: "book", content: edition, locator: SyncLocator(page: 7, fraction: 0.5))
        await phone.refresh()
        #expect(tablet.resumeWait == .seconds(20))
        await tablet.pull()
        #expect(tablet.resumeWait == .seconds(4))
        #expect(tablet.newer(itemID: "book", kind: "book", content: edition)?.page == 7)
        #expect(tablet.locator(itemID: "book", kind: "book", content: edition)?.page == 7)
        #expect(tablet.newer(itemID: "book", kind: "book", content: edition) == nil)
    }

    @Test func failuresSetTheMessageAndOnlySomeRetry() async throws {
        #expect(ProgressSync.retries(URLError(.notConnectedToInternet)))
        #expect(ProgressSync.retries(SyncHTTPError(status: 503)))
        for status in [401, 403, 409, 413, 507] { #expect(!ProgressSync.retries(SyncHTTPError(status: status))) }
        #expect(!ProgressSync.retries(SyncOutboxError.full))
        #expect(ProgressSync.backoff(failures: 1) == .seconds(30))
        #expect(ProgressSync.backoff(failures: 3) == .seconds(120))
        #expect(ProgressSync.backoff(failures: 40) == .seconds(18_000))
        #expect(SyncHTTPError(status: 401).localizedDescription == "Save sync needs a valid server access token.")
        #expect(SyncHTTPError(status: 507).localizedDescription == "Save storage limit reached. All local versions are retained.")
        #expect(SyncHTTPError(status: 500).localizedDescription == "Save sync could not complete (HTTP 500).")

        nonisolated final class Refusing: SyncTransport {
            func putBlob(hash: String, bytes: Data) throws {}
            func publish(_ record: Data) throws -> SyncAck { throw SyncHTTPError(status: 401) }
            func records(after: Int64) throws -> [SyncJSON] { throw SyncHTTPError(status: 401) }
            func getBlob(hash: String) throws -> Data { Data() }
        }
        let sync = store("https://example.test", transport: Refusing())
        await sync.save(itemID: "book", kind: "book", content: edition, locator: SyncLocator(page: 1, fraction: 0))
        await sync.refresh()
        #expect(sync.message == "Save sync needs a valid server access token.")
        #expect(sync.status(itemID: "book", kind: "book", content: edition) == .queued)
    }

    @Test func theTransportRefusesPlainHTTPAndABlankToken() {
        #expect(throws: SyncOutboxError("Use HTTPS or a verified encrypted Tailnet connection for save sync.")) {
            try SyncHTTPTransport(origin: URL(string: "http://example.test")!, token: "t")
        }
        #expect(throws: SyncOutboxError("Configure a personal-server access token before enabling sync.")) {
            try SyncHTTPTransport(origin: URL(string: "https://example.test")!, token: " ")
        }
    }

    @Test func notebookIdentityPrintsSizesAsKotlinDoes() {
        #expect(ProgressSync.notebookIdentity(id: "nb", pageWidthMm: 210, pageHeightMm: 297)
            == SHA256.hex(Data("notebook-v1:nb:210.0:297.0".utf8)))
        #expect(ProgressSync.notebookIdentity(id: "nb", pageWidthMm: 148.5, pageHeightMm: 210)
            == SHA256.hex(Data("notebook-v1:nb:148.5:210.0".utf8)))
    }
}
