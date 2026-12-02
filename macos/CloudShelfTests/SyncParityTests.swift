import CryptoKit
import Foundation
import Testing
@testable import CloudShelf

/// Rules the Apple apps share with Android for what they write to the server.
struct DeviceIDTests {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "device-id-\(UUID().uuidString)")! }

    @Test func aNewIDHasTheDevicePrefixAndIsStored() {
        let defaults = defaults()
        let id = Platform.deviceID(defaultsKey: "sync.device", defaults: defaults)
        #expect(id.hasPrefix(Platform.deviceIDPrefix) && id.count == Platform.deviceIDPrefix.count + 36)
        #expect(id == id.lowercased() && Platform.isDeviceID(id))
        #expect(defaults.string(forKey: "sync.device") == id)
        #expect(Platform.deviceID(defaultsKey: "sync.device", defaults: defaults) == id)
    }

    /// Android never replaces a stored ID. Neither ID does here, whatever its prefix.
    @Test func aStoredIDIsKeptWhateverItsPrefix() {
        let defaults = defaults()
        for stored in ["0b7e0c3e-4a56-4d0f-9d5c-2f1f3a4b5c6d", "ios-abc", "iphone-abc", "ipad-abc", "mac-abc"] {
            defaults.set(stored, forKey: "sync.device")
            defaults.set(stored, forKey: "activity.device")
            #expect(Platform.deviceID(defaultsKey: "sync.device", defaults: defaults) == stored)
            #expect(Platform.deviceID(defaultsKey: "activity.device", defaults: defaults) == stored)
        }
    }

    @Test func theTwoIDsAreSeparateAndAnIDTheServerWouldRefuseIsReplaced() {
        let defaults = defaults()
        let sync = Platform.deviceID(defaultsKey: "sync.device", defaults: defaults)
        #expect(Platform.deviceID(defaultsKey: "activity.device", defaults: defaults) != sync)
        for bad in ["", "has space", "é", String(repeating: "a", count: 129)] {
            defaults.set(bad, forKey: "sync.device")
            let id = Platform.deviceID(defaultsKey: "sync.device", defaults: defaults)
            #expect(id != bad && Platform.isDeviceID(id))
        }
        #expect(Platform.isDeviceID(String(repeating: "a", count: 128)) && Platform.isDeviceID("A_b-9"))
    }
}

struct ActivityKindTests {
    /// `toActivityKind` in Android's `ActivityRepository.kt`.
    @Test func kindsFollowTheMediaKind() {
        #expect(ActivityKind(.movie) == .watch && ActivityKind(.anime) == .watch)
        #expect(ActivityKind(.game) == .play && ActivityKind(.music) == .listen && ActivityKind(.notebook) == .create)
        #expect(ActivityKind(.book) == .read && ActivityKind(.comic) == .read)
    }
}

@MainActor
struct GameSaveQueueScopeTests {
    private final class Server { var client: APIClient? }

    private let content = SHA256.hex(Data("content".utf8))

    private func file(_ text: String) -> (SyncFileRef, [String: Data]) {
        let bytes = Data(text.utf8)
        let hash = SHA256.hex(bytes)
        return (SyncFileRef(role: "battery", mapping: "saves/Game.srm", sha256: hash, size: Int64(bytes.count), stateSha256: nil), [hash: bytes])
    }

    private func queue(_ store: GameSaveStore, _ text: String) throws -> Bool {
        let (ref, blobs) = file(text)
        return try store.queueGame(itemID: "game1", content: content, slot: "slot", compatibility: .unverified(platform: "gba"), files: [ref], blobs: blobs)
    }

    private func manifest(_ record: SyncRecord, revision: Int64, heads: [Int64]) throws -> [String: Any] {
        let text = String(decoding: try JSONEncoder.saves.encode(record), as: UTF8.self)
        return ["revision": revision, "heads": heads, "manifest": text, "manifestSha256": SHA256.hex(Data(text.utf8))]
    }

    @Test func theQueueTheCursorAndTheVersionsBelongToOneServer() async throws {
        let root = temporaryDirectory().appendingPathComponent("game-saves")
        let a = StateStubServer(), b = StateStubServer()
        let server = Server()
        server.client = a.client
        let store = GameSaveStore(root: root, device: "iphone-test")
        store.client = { server.client }
        #expect(try queue(store, "save-1"))
        #expect(try !queue(store, "save-1"))
        let scopeA = try #require(store.scope)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("\(scopeA)/state.json").path))

        // Another server: nothing queued for the first is sent to it, and the same bytes are new to it.
        server.client = b.client
        #expect(store.scope != scopeA && store.pending.isEmpty)
        #expect(try queue(store, "save-1"))
        b.respond { _ in .status(503) }
        await store.flush()
        #expect(b.lines.allSatisfy { $0.hasPrefix("PUT /api/v1/sync/blobs/") } && store.pending.count == 1)

        // Back on the first server its queue is as it was. It is acknowledged there, and a later
        // version of another device arrives.
        server.client = a.client
        let own = try #require(store.pending.first)
        #expect(store.pending.count == 1 && own.record.baseRevision == 0)
        var other = own.record
        other.operation = "other-operation"
        other.device = "0b7e0c3e-4a56-4d0f-9d5c-2f1f3a4b5c6d"
        other.baseRevision = 1
        let feed = try JSONSerialization.data(withJSONObject: [try manifest(own.record, revision: 1, heads: [1]), try manifest(other, revision: 2, heads: [2])])
        a.respond { request in
            if request.method == "POST" { return .init(body: Data(#"{"revision":1,"heads":[1],"created":"2026-11-30T10:00:00Z"}"#.utf8)) }
            if request.method == "GET" { return .init(body: feed) }
            return .init()
        }
        await store.flush()
        await store.pull()
        #expect(store.pending.isEmpty && store.lastAcknowledged(own.operation) == 1)
        // Android's order: this device's versions first, then the server's others by revision.
        let rows = store.gameVersions(itemID: "game1")
        #expect(rows.map(\.revision) == [1, 2] && rows.map(\.local) == [true, false])
        #expect(rows[0].queuedAt != nil && rows[0].acknowledged)

        // The second server knows none of that: no versions, no base revision, its own queue.
        server.client = b.client
        #expect(store.gameVersions(itemID: "game1").map(\.revision) == [nil])
        #expect(store.basis(GameSaveStore.stream(itemID: "game1", content: content, slot: "slot")) == nil)
        #expect(store.pending.first?.record.baseRevision == 0)

        // A new launch of the app finds each server's state again.
        let reopened = GameSaveStore(root: root, device: "iphone-test")
        reopened.client = { server.client }
        #expect(reopened.pending.count == 1)
        server.client = a.client
        #expect(reopened.pending.isEmpty && reopened.gameVersions(itemID: "game1").count == 2)
    }

    @Test func aQueueFromBeforeScopesGoesToTheFirstServerUsed() throws {
        let root = temporaryDirectory().appendingPathComponent("game-saves")
        let old = GameSaveStore(root: root, device: "mac-test")
        #expect(try queue(old, "save-1"))
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("state.json").path))

        let a = StateStubServer(), b = StateStubServer()
        let server = Server()
        server.client = a.client
        let store = GameSaveStore(root: root, device: "mac-test")
        store.client = { server.client }
        #expect(store.pending.count == 1)
        let (ref, _) = file("save-1")
        #expect(store.savedBlob(ref.sha256, size: ref.size) != nil)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("state.json").path))
        server.client = b.client
        #expect(store.pending.isEmpty && store.savedBlob(ref.sha256, size: ref.size) == nil)
    }

    @Test func aVersionThatCannotBeWrittenIsNotQueued() throws {
        // The store's folder cannot be made: a file stands where it should be.
        let root = temporaryDirectory().appendingPathComponent("game-saves")
        try Data("in the way".utf8).write(to: root)
        let store = GameSaveStore(root: root, device: "iphone-test")
        #expect(throws: (any Error).self) { try queue(store, "save-1") }
        #expect(store.pending.isEmpty)
        // Once the folder can be written the same bytes are queued: nothing remembered them as sent.
        try FileManager.default.removeItem(at: root)
        #expect(try queue(store, "save-1"))
        #expect(GameSaveStore(root: root, device: "iphone-test").pending.count == 1)
    }

    @Test func theQueueHasAndroidsRecordLimit() {
        #expect(GameSaveStore.maxQueued == 10_000 && GameSaveStore.maxBytes == 1 << 30)
        #expect(GameSaveStore.fullMessage == "Sync storage is full. All saves are retained. Review storage before retrying.")
    }
}
