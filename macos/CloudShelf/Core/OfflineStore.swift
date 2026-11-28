import CryptoKit
import Foundation
import Observation

/// Verified offline copies of whole catalog items, for every medium: comics, books, games and
/// music tracks. Each item gets its own folder; files keep their catalog names so CUE sheets find
/// their BIN siblings, and a marker named for the file-set hash is written only after every file
/// verifies. Batches (an album, a playlist) queue and transfer one item at a time.
@Observable
final class OfflineStore {
    weak var app: AppModel?
    let root: URL
    private(set) var transfers: [String: Double] = [:]
    var lastError: String?
    private var version = 0
    private var queued: [MediaItem] = []
    private var draining = false

    static var defaultRoot: URL {
        ServerConfig.directory.appendingPathComponent("Offline", isDirectory: true)
    }

    init(root: URL = OfflineStore.defaultRoot) {
        self.root = root
    }

    enum State { case none, some, all }

    func folder(for item: MediaItem) -> URL {
        root.appendingPathComponent(item.id, isDirectory: true)
    }

    func localURL(for file: MediaFile, of item: MediaItem) -> URL {
        folder(for: item).appendingPathComponent(file.name)
    }

    /// The verified primary file, when the item is offline.
    func localPrimary(_ item: MediaItem) -> URL? {
        guard isDownloaded(item), let file = item.primaryFile else { return nil }
        return localURL(for: file, of: item)
    }

    private func marker(for item: MediaItem) -> URL {
        folder(for: item).appendingPathComponent(".verified-\(Self.packageHash(item))")
    }

    /// Stable identity of the whole file set, so a changed revision needs a fresh download.
    nonisolated static func packageHash(_ item: MediaItem) -> String {
        let joined = item.files.sorted { $0.order < $1.order }.map(\.sha256).joined(separator: ",")
        return SHA256.hash(data: Data(joined.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    func isDownloaded(_ item: MediaItem) -> Bool {
        _ = version
        return FileManager.default.fileExists(atPath: marker(for: item).path)
    }

    /// Streams every file to disk, verifying size and SHA-256 before the item counts as offline.
    func download(_ item: MediaItem) async {
        guard let client = app?.client, transfers[item.id] == nil, !item.files.isEmpty else { return }
        let total = Double(max(item.files.reduce(0) { $0 + $1.size }, 1))
        transfers[item.id] = 0
        defer { transfers[item.id] = nil; version += 1 }
        do {
            let dir = folder(for: item)
            // A previous revision's files and marker are stale once the file set changes.
            try? FileManager.default.removeItem(at: dir)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var done: Int64 = 0
            for file in item.files.sorted(by: { $0.order < $1.order }) {
                let base = Double(done)
                try await Downloads.download(file, to: localURL(for: file, of: item), client: client) { fraction in
                    Task { @MainActor in self.transfers[item.id] = (base + fraction * Double(file.size)) / total }
                }
                done += file.size
            }
            FileManager.default.createFile(atPath: marker(for: item).path, contents: Data())
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func remove(_ item: MediaItem) {
        try? FileManager.default.removeItem(at: folder(for: item))
        version += 1
    }

    // MARK: What is on disk

    /// Item IDs with a verified copy on this Mac, including items no longer in the catalog.
    func downloadedIDs() -> [String] {
        _ = version
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.filter { folder in
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            return names.contains { $0.hasPrefix(".verified-") }
        }
        .map(\.lastPathComponent)
    }

    /// Bytes used by an item's folder.
    func bytesOnDisk(itemID: String) -> Int64 {
        let folder = root.appendingPathComponent(itemID, isDirectory: true)
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        var total: Int64 = 0
        while let url = files?.nextObject() as? URL {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    func remove(itemID: String) {
        try? FileManager.default.removeItem(at: root.appendingPathComponent(itemID, isDirectory: true))
        version += 1
    }

    // MARK: Batches

    func state(of items: [MediaItem]) -> State {
        let count = items.filter(isDownloaded).count
        return count == 0 ? .none : count == items.count ? .all : .some
    }

    func isTransferring(_ items: [MediaItem]) -> Bool {
        items.contains { transfers[$0.id] != nil || queued.contains($0) }
    }

    /// Queues items and downloads them one at a time, as Android's music worker does.
    func enqueue(_ items: [MediaItem]) {
        for item in items where !isDownloaded(item) && transfers[item.id] == nil && !queued.contains(item) {
            queued.append(item)
        }
        guard !draining else { return }
        draining = true
        Task {
            defer { draining = false }
            while !queued.isEmpty { await download(queued.removeFirst()) }
        }
    }

    func cancel(_ items: [MediaItem]) {
        queued.removeAll { items.contains($0) }
    }

    func remove(_ items: [MediaItem]) {
        cancel(items)
        items.forEach(remove)
    }
}
