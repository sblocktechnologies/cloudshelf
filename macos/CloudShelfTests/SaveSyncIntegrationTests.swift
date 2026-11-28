import Foundation
import Testing
@testable import CloudShelf

/// Runs only under `macos/tools/save-sync-integration.sh`, which starts a throwaway local server
/// with its own certificate and save store. It never talks to the production server.
nonisolated private let serverURL = ProcessInfo.processInfo.environment["CLOUDSHELF_SYNC_TEST_URL"].flatMap(URL.init(string:))
nonisolated private let serverToken = ProcessInfo.processInfo.environment["CLOUDSHELF_SYNC_TEST_TOKEN"]

/// Trusts the throwaway server's self-signed certificate, on loopback only.
nonisolated private final class LoopbackTrust: NSObject, URLSessionDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.host == "127.0.0.1", let trust = challenge.protectionSpace.serverTrust else {
            return (.performDefaultHandling, nil)
        }
        return (.useCredential, URLCredential(trust: trust))
    }
}

struct SaveSyncIntegrationTests {
    private let client: APIClient? = {
        guard let serverURL, let serverToken, serverURL.host == "127.0.0.1" else { return nil }
        let session = URLSession(configuration: .ephemeral, delegate: LoopbackTrust(), delegateQueue: nil)
        return APIClient(config: ServerConfig(baseURL: serverURL, token: serverToken), session: session)
    }()

    private func device(_ id: String, item: MediaItem) throws -> (GameSaveStore, URL) {
        let root = temporaryDirectory()
        let store = GameSaveStore(root: root.appendingPathComponent("store"), device: id)
        store.environment = RetroArchSaveFolders.Environment(supportDirectory: root.appendingPathComponent("RetroArch"),
                                                             configFile: root.appendingPathComponent("none.cfg"))
        store.contentDirectory = { _ in root.appendingPathComponent("content") }
        store.isEmulatorRunning = { false }
        let client = self.client
        store.client = { client }
        let save = store.folders(for: item)!.saves.appendingPathComponent("\(store.basename(for: item)!).srm")
        return (store, save)
    }

    private func write(_ text: String, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ url: URL) -> String? { (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } }

    @Test(.enabled(if: serverURL != nil && serverToken != nil))
    func phoneAndMacContinueOneBatterySave() async throws {
        let item = testGameItem(id: "it-\(UUID().uuidString.prefix(8).lowercased())")
        let (mac, macSave) = try device("mac-it", item: item)
        let (phone, phoneSave) = try device("android-it", item: item)
        let stream = GameSaveStore.stream(itemID: item.id, content: ContentIdentity.of(item),
                                          slot: "\(SaveMappings.namespace(mac.basename(for: item)!))-battery-srm")

        // The Mac plays first and backs up.
        try write("v1", macSave)
        #expect(await mac.backUp(item) == 1)
        #expect(mac.pending.isEmpty, "\(mac.lastError ?? "")")

        // The other device has no save yet; it is asked, and only then restores.
        let first = await phone.choices(for: item, compatibility: nil)
        #expect(first.count == 1 && first[0].localSize == nil)
        try await phone.restore(first[0].remote, item: item, expectedLocal: first[0].expectedLocal, compatibility: nil)
        #expect(read(phoneSave) == "v1")

        // Playing there builds on the restored version, so history stays one line.
        try write("v2", phoneSave)
        #expect(await phone.backUp(item) == 1)
        #expect(phone.heads(stream).count == 1)

        // Back on the Mac the newer save is offered. A file changed after review is never replaced.
        let offered = await mac.choices(for: item, compatibility: nil)
        #expect(offered.count == 1 && offered[0].remote.record.device == "android-it")
        try write("v1-edited", macSave)
        await #expect(throws: GameSaveError.self) {
            try await mac.restore(offered[0].remote, item: item, expectedLocal: offered[0].expectedLocal, compatibility: nil)
        }
        #expect(read(macSave) == "v1-edited")

        // Reviewed again, the restore keeps a backup of what it replaced.
        let reviewed = await mac.choices(for: item, compatibility: nil)
        try await mac.restore(reviewed[0].remote, item: item, expectedLocal: reviewed[0].expectedLocal, compatibility: nil)
        #expect(read(macSave) == "v2")
        let backups = FileManager.default.enumerator(at: mac.backupDirectory(for: item), includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "srm" } ?? []
        #expect(backups.contains { read($0) == "v1-edited" })
        #expect(await mac.choices(for: item, compatibility: nil).isEmpty)

        // Keeping this Mac's save builds on the version the player saw instead of forking.
        try write("v3", phoneSave)
        #expect(await phone.backUp(item) == 1)
        try write("mac-wins", macSave)
        let conflict = await mac.choices(for: item, compatibility: nil)
        #expect(conflict.count == 1)
        mac.keepLocal(conflict[0])
        #expect(await mac.backUp(item) == 1)
        #expect(mac.heads(stream).count == 1)
        let back = await phone.choices(for: item, compatibility: nil)
        #expect(back.count == 1 && back[0].remote.record.device == "mac-it")

        // Offline, the version waits on disk and goes out with the same bytes later.
        mac.client = { nil }
        try write("offline", macSave)
        #expect(await mac.backUp(item) == 1)
        #expect(mac.pending.count == 1)
        let client = self.client
        mac.client = { client }
        await mac.flush()
        #expect(mac.pending.isEmpty)
        #expect(mac.heads(stream).count == 1)
    }
}
