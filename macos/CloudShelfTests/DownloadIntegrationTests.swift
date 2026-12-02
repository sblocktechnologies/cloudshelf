import Foundation
import Testing
@testable import CloudShelf

/// Runs only under `macos/tools/download-integration.sh`, which starts a throwaway local server
/// with one large game file, and later changes that file. It never talks to a real library.
nonisolated private let serverURL = ProcessInfo.processInfo.environment["CLOUDSHELF_DL_TEST_URL"].flatMap(URL.init(string:))
nonisolated private let serverToken = ProcessInfo.processInfo.environment["CLOUDSHELF_DL_TEST_TOKEN"]
nonisolated private let clientRoot = ProcessInfo.processInfo.environment["CLOUDSHELF_DL_TEST_ROOT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
nonisolated private let phase = ProcessInfo.processInfo.environment["CLOUDSHELF_DL_TEST_PHASE"]

/// Notes where each transfer started, so a test can tell a resume from a fresh start.
nonisolated private final class RecordingTransport: FileTransport, @unchecked Sendable {
    private let inner = RangeTransport()
    private let lock = NSLock()
    private var offsets: [Int64] = []
    var starts: [Int64] { lock.withLock { offsets } }

    func fetch(_ request: TransferRequest, progress: @escaping @Sendable (Int64) -> Void) async throws {
        lock.withLock { offsets.append(request.partialSize) }
        try await inner.fetch(request, progress: progress)
    }
}

@MainActor @Suite(.serialized)
struct DownloadIntegrationTests {
    private func game(_ client: APIClient) async throws -> MediaItem {
        // The server scans its library as it starts, so the item can take a moment to appear.
        for _ in 0..<100 {
            if let item = try? await client.catalog("games").items.first(where: { $0.files.first?.size ?? 0 > 0 }) { return item }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw URLError(.resourceUnavailable)
    }

    private func store(_ root: URL, _ client: APIClient, _ item: MediaItem, _ transport: any FileTransport) -> OfflineStore {
        let store = OfflineStore(root: root, transport: transport)
        store.client = { client }
        store.catalogItem = { $0 == item.id ? item : nil }
        return store
    }

    @Test(.enabled(if: serverURL != nil && phase == "1"))
    func aDownloadKilledPartWayResumesWithRangeAndVerifies() async throws {
        let client = APIClient(config: ServerConfig(baseURL: try #require(serverURL), token: try #require(serverToken)))
        let root = try #require(clientRoot), item = try await game(client), file = try #require(item.primaryFile)
        let ledger = root.appendingPathComponent(".downloads.json")
        let partial = root.appendingPathComponent("\(item.id)/.\(file.sha256.lowercased()).part")

        let first = store(root, client, item, RangeTransport())
        first.enqueue([item])
        var saved: Data?
        for _ in 0..<5_000 {
            let size = (try? partial.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size > 1 << 20 { saved = try Data(contentsOf: ledger); break }
            try await Task.sleep(for: .milliseconds(1))
        }
        // As if the process died here: the transfer stops, and the state on disk still says downloading.
        first.cancel([item])
        try await Task.sleep(for: .milliseconds(200))
        try #require(saved).write(to: ledger)
        let kept = Int64((try partial.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        #expect(kept > 1 << 20 && kept < file.size, "the transfer finished before it could be stopped: \(kept) of \(file.size)")

        let transport = RecordingTransport()
        let relaunched = store(root, client, item, transport)
        #expect(relaunched.downloadState(item) == .downloading)
        relaunched.resume()
        await relaunched.download(item)
        #expect(relaunched.downloadState(item) == .cached, "\(relaunched.error(item) ?? "")")
        #expect(transport.starts == [kept])
        let local = try #require(relaunched.localPrimary(item))
        let (size, digest) = try Downloads.sha256(of: local)
        #expect(size == file.size && digest == file.sha256.lowercased())
    }

    @Test(.enabled(if: serverURL != nil && phase == "2"))
    func aChangedRevisionOnTheServerIsStaleThenDownloadsAgain() async throws {
        let client = APIClient(config: ServerConfig(baseURL: try #require(serverURL), token: try #require(serverToken)))
        let root = try #require(clientRoot), item = try await game(client), file = try #require(item.primaryFile)
        let transport = RecordingTransport()
        let store = store(root, client, item, transport)
        // Phase 1 left the old revision here. The fresh catalog lists other bytes under the same item.
        #expect(store.downloadedIDs() == [item.id])
        store.catalogChanged()
        #expect(store.downloadState(item) == .stale && !store.isDownloaded(item) && store.localPrimary(item) == nil)
        await store.download(item)
        #expect(store.downloadState(item) == .cached, "\(store.error(item) ?? "")")
        #expect(transport.starts == [0])
        let (size, digest) = try Downloads.sha256(of: try #require(store.localPrimary(item)))
        #expect(size == file.size && digest == file.sha256.lowercased())
    }
}
