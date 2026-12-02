import Foundation

/// A page of a streamed CBZ as the manifest names it: what its file must be to count as that page.
nonisolated struct StreamedPage: Equatable, Sendable {
    let index: Int
    let size: Int64
    let crc32: UInt32
}

/// A cached page file, pinned until `close()`: a pinned file is never pruned.
nonisolated final class MaterializedFile: @unchecked Sendable {
    let url: URL
    private let release: @Sendable () -> Void
    private let lock = NSLock()
    private var closed = false

    init(url: URL, release: @escaping @Sendable () -> Void) {
        self.url = url
        self.release = release
    }

    func close() {
        let first = lock.withLock { () -> Bool in
            defer { closed = true }
            return !closed
        }
        if first { release() }
    }
}

nonisolated struct TemporaryPage: Sendable {
    let url: URL
}

/// The streamed-page cache on disk (`MaterializedPageStore.kt`): `reader-pages/<sha256>/` in the
/// caches folder, original pages as `%06d-%08x.page` (index, CRC-32) and screen-sized ones as
/// `%06d-e<edge>.jpg`. Every document shares one budget of 512 MiB, least recently used out first.
/// The system may empty the caches folder; pages then stream again.
nonisolated final class MaterializedPageStore: Sendable {
    static let defaultBudget: Int64 = 512 << 20
    static var defaultRoot: URL { Downloads.cacheRoot.appendingPathComponent("reader-pages", isDirectory: true) }

    private let coordinator: Coordinator
    private let directory: URL

    init(root: URL = MaterializedPageStore.defaultRoot, revisionSha256: String, maxBytes: Int64 = MaterializedPageStore.defaultBudget) throws {
        let sha = revisionSha256.lowercased()
        guard sha.utf8.count == 64, sha.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }), maxBytes > 0 else {
            throw PageDocumentError.corrupt("Invalid document revision")
        }
        let cacheRoot = root.standardizedFileURL
        directory = cacheRoot.appendingPathComponent(sha, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        coordinator = Coordinator.shared(root: cacheRoot, maxBytes: maxBytes)
        coordinator.prune()
    }

    /// The cached original, when its size and CRC-32 still match. A file that does not is deleted.
    func acquire(_ page: StreamedPage) -> MaterializedFile? {
        let target = target(page)
        guard coordinator.pinIf(target, { $0 == page.size }) else { return nil }
        guard Self.crc(of: target) == page.crc32 else {
            coordinator.release(target)
            coordinator.delete(target)
            return nil
        }
        Self.touch(target)
        return lease(target)
    }

    /// A file to download into. Its expected size counts toward the budget from now on.
    func temporary(_ page: StreamedPage) -> TemporaryPage {
        TemporaryPage(url: coordinator.createTemporary(in: directory, prefix: "page-\(page.index)-", reserved: page.size))
    }

    func publish(_ page: StreamedPage, _ temporary: TemporaryPage) throws -> MaterializedFile {
        guard Self.size(temporary.url) == page.size, Self.crc(of: temporary.url) == page.crc32 else {
            discard(temporary)
            throw PageDocumentError.remote("Remote page failed size or CRC validation")
        }
        return try finish(temporary, at: target(page))
    }

    /// A cached screen-sized JPEG. It shares the budget and the pins.
    func acquireDerived(index: Int, edge: Int) -> MaterializedFile? {
        let target = derivedTarget(index, edge)
        guard coordinator.pinIf(target, { $0 > 0 }) else { return nil }
        guard Self.isJPEG(target) else {
            coordinator.release(target)
            coordinator.delete(target)
            return nil
        }
        Self.touch(target)
        return lease(target)
    }

    func temporaryDerived(index: Int, reserved: Int64) -> TemporaryPage {
        TemporaryPage(url: coordinator.createTemporary(in: directory, prefix: "derived-\(index)-", reserved: reserved))
    }

    func publishDerived(index: Int, edge: Int, _ temporary: TemporaryPage) throws -> MaterializedFile {
        guard Self.size(temporary.url) > 0, Self.isJPEG(temporary.url) else {
            discard(temporary)
            throw PageDocumentError.remote("Screen-sized page is not a JPEG")
        }
        return try finish(temporary, at: derivedTarget(index, edge))
    }

    func discard(_ temporary: TemporaryPage) {
        try? FileManager.default.removeItem(at: temporary.url)
        coordinator.release(temporary.url)
    }

    func prune() { coordinator.prune() }

    func target(_ page: StreamedPage) -> URL { directory.appendingPathComponent(String(format: "%06d-%08x.page", page.index, page.crc32)) }
    private func derivedTarget(_ index: Int, _ edge: Int) -> URL { directory.appendingPathComponent(String(format: "%06d-e%d.jpg", index, edge)) }

    private func finish(_ temporary: TemporaryPage, at target: URL) throws -> MaterializedFile {
        try coordinator.replaceOrKeepPinned(source: temporary.url, target: target)
        coordinator.release(temporary.url)
        coordinator.pin(target)
        Self.touch(target)
        coordinator.prune()
        return lease(target)
    }

    private func lease(_ target: URL) -> MaterializedFile {
        let coordinator = coordinator
        return MaterializedFile(url: target) { coordinator.release(target) }
    }

    private static func touch(_ url: URL) { try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path) }
    fileprivate static func size(_ url: URL) -> Int64 { (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? -1 }
    private static func crc(of url: URL) -> UInt32? { (try? Data(contentsOf: url, options: .mappedIfSafe)).map(PagePixels.crc32) }

    private static func isJPEG(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 2)) == Data([0xFF, 0xD8])
    }

    /// One per cache root, so every open document prunes against the same budget and pins.
    private final class Coordinator: @unchecked Sendable {
        private static let registryLock = NSLock()
        nonisolated(unsafe) private static var registry: [String: Coordinator] = [:]

        static func shared(root: URL, maxBytes: Int64) -> Coordinator {
            registryLock.withLock {
                if let existing = registry[root.path] { return existing }
                let made = Coordinator(root: root, maxBytes: maxBytes)
                registry[root.path] = made
                return made
            }
        }

        private let root: URL
        private let maxBytes: Int64
        private let lock = NSLock()
        private var pins: [String: Int] = [:]
        private var reservations: [String: Int64] = [:]

        init(root: URL, maxBytes: Int64) {
            self.root = root
            self.maxBytes = maxBytes
        }

        func pinIf(_ file: URL, _ accepts: (Int64) -> Bool) -> Bool {
            lock.withLock {
                let size = MaterializedPageStore.size(file)
                guard size >= 0, accepts(size) else { return false }
                pins[file.path, default: 0] += 1
                return true
            }
        }

        func pin(_ file: URL) { lock.withLock { pins[file.path, default: 0] += 1 } }

        func release(_ file: URL) {
            lock.withLock {
                guard let count = pins[file.path] else { return }
                if count <= 1 {
                    pins[file.path] = nil
                    reservations[file.path] = nil
                } else {
                    pins[file.path] = count - 1
                }
            }
        }

        func createTemporary(in directory: URL, prefix: String, reserved: Int64) -> URL {
            lock.withLock {
                pruneLocked(max(maxBytes - reserved, 0))
                let file = directory.appendingPathComponent("\(prefix)\(UUID().uuidString).part")
                FileManager.default.createFile(atPath: file.path, contents: nil)
                pins[file.path, default: 0] += 1
                reservations[file.path] = reserved
                return file
            }
        }

        func prune() { lock.withLock { pruneLocked(maxBytes) } }

        func delete(_ file: URL) {
            lock.withLock { if pins[file.path] == nil { try? FileManager.default.removeItem(at: file) } }
        }

        /// A page already published and in use keeps its file; the duplicate is dropped.
        func replaceOrKeepPinned(source: URL, target: URL) throws {
            try lock.withLock {
                let manager = FileManager.default
                if manager.fileExists(atPath: target.path), pins[target.path] != nil {
                    try manager.removeItem(at: source)
                    return
                }
                if manager.fileExists(atPath: target.path) {
                    _ = try manager.replaceItemAt(target, withItemAt: source)
                } else {
                    try manager.moveItem(at: source, to: target)
                }
            }
        }

        private func pruneLocked(_ targetBytes: Int64) {
            let manager = FileManager.default
            let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
            var files: [(url: URL, modified: Date, size: Int64)] = []
            for folder in (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
                for file in (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? [] {
                    guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                    let path = file.standardizedFileURL
                    files.append((path, values.contentModificationDate ?? .distantPast, max(Int64(values.fileSize ?? 0), reservations[path.path] ?? 0)))
                }
            }
            files.sort { $0.modified < $1.modified }
            var total = files.reduce(Int64(0)) { $0 + $1.size }
            for file in files {
                if total <= targetBytes { break }
                if pins[file.url.path] != nil { continue }
                if (try? manager.removeItem(at: file.url)) != nil { total -= file.size }
            }
        }
    }
}
