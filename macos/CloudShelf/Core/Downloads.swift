import CryptoKit
import Foundation

nonisolated enum DownloadError: LocalizedError {
    case verification(String)

    var errorDescription: String? {
        switch self {
        case .verification(let name): "\(name) did not match the catalog size and SHA-256."
        }
    }
}

/// Downloads catalog files and publishes them only after size and SHA-256 match.
nonisolated enum Downloads {
    static var cacheRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CloudShelf", isDirectory: true)
    }

    /// Returns a verified local copy, downloading it if needed. Local copies are named by SHA-256.
    static func verifiedCopy(of file: MediaFile, in folder: String, client: APIClient,
                             progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        let dir = cacheRoot.appendingPathComponent(folder, isDirectory: true)
        let ext = (file.name as NSString).pathExtension
        let target = dir.appendingPathComponent(file.sha256).appendingPathExtension(ext)
        if let size = try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int64, size == file.size {
            return target
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try await download(file, to: target, client: client, progress: progress)
        return target
    }

    /// Downloads to a file through URLSession (reporting progress as bytes arrive), then checks size
    /// and SHA-256 in 4 MB chunks. Everything runs off the main actor, so the UI stays responsive
    /// even for multi-gigabyte comics and games.
    @concurrent
    static func download(_ file: MediaFile, to target: URL, client: APIClient,
                         progress: (@Sendable (Double) -> Void)? = nil) async throws {
        let partial = target.appendingPathExtension("partial")
        try? FileManager.default.removeItem(at: partial)
        // A session of its own, because only a session-level delegate hears about bytes as they arrive.
        let runner = DownloadRunner(expected: file.size, destination: partial, report: progress)
        let session = URLSession(configuration: client.session.configuration, delegate: runner, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let response = try await runner.run(session.downloadTask(with: client.request(file.contentUrl)))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            try? FileManager.default.removeItem(at: partial)
            throw APIError.status((response as? HTTPURLResponse)?.statusCode ?? 0, "")
        }
        let (size, digest) = try sha256(of: partial)
        guard size == file.size, digest == file.sha256.lowercased() else {
            try? FileManager.default.removeItem(at: partial)
            throw DownloadError.verification(file.name)
        }
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: partial, to: target)
        progress?(1)
    }

    static func sha256(of url: URL) throws -> (Int64, String) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
            size += Int64(chunk.count)
        }
        return (size, hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }

    /// Runs one download task: reports progress at most every 1% and moves the finished file to
    /// its destination inside the delegate callback, before the system deletes it.
    private final class DownloadRunner: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let expected: Int64
        let destination: URL
        let report: (@Sendable (Double) -> Void)?
        private let lock = NSLock()
        private var last = -1.0
        private var moveError: (any Error)?
        private var continuation: CheckedContinuation<URLResponse?, any Error>?

        init(expected: Int64, destination: URL, report: (@Sendable (Double) -> Void)?) {
            self.expected = max(expected, 1)
            self.destination = destination
            self.report = report
        }

        func run(_ task: URLSessionDownloadTask) async throws -> URLResponse? {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    lock.withLock { self.continuation = continuation }
                    task.resume()
                }
            } onCancel: {
                task.cancel()
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            let fraction = min(Double(totalBytesWritten) / Double(expected), 0.999)
            let shouldReport = lock.withLock {
                guard fraction - last >= 0.01 else { return false }
                last = fraction
                return true
            }
            if shouldReport { report?(fraction) }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            do { try FileManager.default.moveItem(at: location, to: destination) } catch { lock.withLock { moveError = error } }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            let (continuation, moveError) = lock.withLock { () -> (CheckedContinuation<URLResponse?, any Error>?, (any Error)?) in
                defer { self.continuation = nil }
                return (self.continuation, self.moveError)
            }
            if let error = error ?? moveError { continuation?.resume(throwing: error) } else { continuation?.resume(returning: task.response) }
        }
    }
}
