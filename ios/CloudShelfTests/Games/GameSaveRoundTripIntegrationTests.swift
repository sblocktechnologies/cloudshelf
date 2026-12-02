import Foundation
import Testing
@testable import CloudShelf

/// Runs only under `ios/tools/save-sync-integration.sh`, which starts a throwaway local server with
/// save sync on and its own certificate. The saves folder is inside the app's Documents folder in
/// the simulator, the part of the device the Files app shows. It never talks to another server.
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

@MainActor
struct GameSaveRoundTripIntegrationTests {
    private let client: APIClient? = {
        guard let serverURL, let serverToken, serverURL.host == "127.0.0.1" else { return nil }
        let session = URLSession(configuration: .ephemeral, delegate: LoopbackTrust(), delegateQueue: nil)
        return APIClient(config: ServerConfig(baseURL: serverURL, token: serverToken), session: session)
    }()

    private func sync(_ device: SaveDevice) async {
        await device.store.flush()
        await device.store.pull()
    }

    @Test(.enabled(if: serverURL != nil && serverToken != nil))
    func uploadFromAPickedFolderChangeRestoreAndUndo() async throws {
        let item = testGameItem(id: "ios-it-\(UUID().uuidString.prefix(8).lowercased())")
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = documents.appendingPathComponent("SaveSyncTest-\(UUID().uuidString.prefix(8))/RetroArch", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let phone = try SaveDevice(item: item, deviceID: "ios-it-\(UUID().uuidString.prefix(8).lowercased())", retroArch: folder, client: client)

        // Play binds the game and uploads the save it finds in the picked folder.
        try phone.write("v1", ".srm")
        try await phone.coordinator.bindDefault(item)
        try await phone.coordinator.replayCaptured()
        await sync(phone)
        #expect(phone.store.pending.isEmpty, "\(phone.store.pending.compactMap(\.error))")
        let first = try #require(phone.rows().first)
        #expect(first.acknowledged && (first.revision ?? 0) > 0)

        // The emulator changes the save during a hand-off. Coming back captures and uploads it.
        try await phone.coordinator.launch(item) {}
        try phone.write("v2", ".srm")
        #expect(try await phone.coordinator.captureBackgrounded(item.id))
        await sync(phone)
        #expect(phone.store.pending.isEmpty, "\(phone.store.pending.compactMap(\.error))")
        let rows = phone.rows()
        #expect(rows.count == 2 && rows.allSatisfy(\.acknowledged))
        // The server accepted Android's placeholder for a build nobody verified.
        #expect(rows.allSatisfy { $0.record.compatibility == .unverified(platform: "gba") })

        // A second device reads both versions from the server and fetches the first one's bytes.
        let second = try SaveDevice(item: item, deviceID: "ios-it2-\(UUID().uuidString.prefix(8).lowercased())", client: client)
        await second.store.pull()
        let remote = second.rows().filter { $0.record.itemId == item.id }
        #expect(remote.count == 2 && remote.allSatisfy { !$0.local })
        let oldest = try #require(remote.last)
        try await second.store.downloadVersion(oldest.record)
        #expect(second.store.savedBlob(oldest.record.files![0].sha256, size: 2) == Data("v1".utf8))
        // The other device restores the first device's in-game save into its own folder.
        try second.write("local", ".srm")
        try await second.coordinator.bindDefault(item)
        try await second.coordinator.replayCaptured()
        let crossReview = try await second.coordinator.prepareRestore(item, operation: oldest.record.operation, sourcePath: "saves/\(second.basename).srm",
                                                                      basename: second.basename, slot: "srm", preview: false, confirmedClosed: true)
        try await second.coordinator.applyRestore(item, review: crossReview, confirmedClosed: true) { true }
        #expect(second.read(".srm") == "v1")

        // Back on the first device: restore the first version, then undo.
        let review = try await phone.coordinator.prepareRestore(item, operation: first.record.operation, sourcePath: "saves/\(phone.basename).srm",
                                                                basename: phone.basename, slot: "srm", preview: false, confirmedClosed: true)
        try await phone.coordinator.applyRestore(item, review: review, confirmedClosed: true) { true }
        #expect(phone.read(".srm") == "v1")
        #expect(phone.coordinator.restoreGate(item.id) == .undoAvailable)
        let undo = try await phone.coordinator.reviewRecovery(item.id)
        try await phone.coordinator.recover(undo, confirmedClosed: true) { true }
        #expect(phone.read(".srm") == "v2")
        #expect(phone.coordinator.restoreGate(item.id) == .clear)

        // The second device's choice of server head reaches the server too.
        await sync(second)
        #expect(second.store.pending.isEmpty, "\(second.store.pending.compactMap(\.error))")
    }
}
