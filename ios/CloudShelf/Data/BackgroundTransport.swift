import Foundation
import UIKit

/// Downloads through a background `URLSession`, so a transfer goes on while the app is suspended
/// or after the system ends it, and is picked up again at the next launch.
///
/// Each file is one download task that asks for the bytes after the partial file's length. When
/// the task ends, its bytes are appended to the partial file, which the store then verifies. A
/// task is found again after a relaunch by its description. A task the user ended by force-quitting
/// the app leaves resume data, which the next try continues from.
///
/// Two callers that ask for the same file share one task, and both hear when it ends.
///
/// When the system wakes the app because transfers ended, its completion call is held until the
/// store has checked those files and started the next ones (`onEvents`). Otherwise the app would be
/// suspended again with the rest of an item not asked for.
///
/// One instance serves the whole process: a background session identifier may exist only once.
nonisolated final class BackgroundTransport: NSObject, FileTransport, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = BackgroundTransport()
    static let identifier = "com.sblock.cloudshelf.downloads"

    /// What a task needs to finish with no app state: carried in its `taskDescription`.
    private struct Info: Codable {
        let key: String
        /// The partial file, relative to the app's home folder, which can move between launches.
        let partial: String
        let offset: Int64
        let size: Int64
    }

    private struct Saved: Codable {
        let info: Info
        let resumeData: Data
    }

    private final class Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, any Error>
        let progress: @Sendable (Int64) -> Void
        init(_ id: UUID, _ continuation: CheckedContinuation<Void, any Error>, _ progress: @escaping @Sendable (Int64) -> Void) {
            self.id = id
            self.continuation = continuation
            self.progress = progress
        }
    }

    private let lock = NSLock()
    /// Everyone waiting for a transfer, by its key.
    private var waiters: [String: [Waiter]] = [:]
    /// Calls of `fetch` that have not created or joined their task yet.
    private var starting = 0
    /// True once the session said that every waiting event was delivered.
    private var eventsDelivered = false
    /// Runs before the system's completion call: the store finishes what the events allow.
    private var onEvents: (@Sendable () async -> Void)?
    /// Results that arrived before the store asked, as after a relaunch.
    private var finished: [String: Result<Void, any Error>] = [:]
    private var outcomes: [Int: any Error] = [:]
    private var backgroundCompletion: (@Sendable () -> Void)?
    private var created: URLSession?

    private var session: URLSession {
        lock.withLock {
            if let created { return created }
            let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
            // The user asked for these, on any network, as on Android.
            configuration.isDiscretionary = false
            configuration.sessionSendsLaunchEvents = true
            configuration.allowsCellularAccess = true
            configuration.waitsForConnectivity = true
            configuration.urlCache = nil
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            created = session
            return session
        }
    }

    /// Reconnects to the session at launch, so finished and failed tasks report in.
    func activate() { _ = session }

    /// Keeps the system's completion call until every waiting event has been delivered and the
    /// store has acted on them. The session may have delivered them before this call.
    func handleEvents(completion: @escaping @Sendable () -> Void) {
        let delivered = lock.withLock { () -> Bool in
            backgroundCompletion = completion
            return eventsDelivered
        }
        activate()
        if delivered { finishEvents() }
    }

    /// What to await before the system is told that background events are handled.
    func setEventsHandler(_ handler: (@Sendable () async -> Void)?) {
        lock.withLock { onEvents = handler }
    }

    /// True while a `fetch` is between its call and its task running.
    var isStarting: Bool { lock.withLock { starting > 0 } }

    private func finishEvents() {
        let (completion, handler) = lock.withLock { () -> ((@Sendable () -> Void)?, (@Sendable () async -> Void)?) in
            defer { backgroundCompletion = nil }
            if backgroundCompletion != nil { eventsDelivered = false }
            return (backgroundCompletion, onEvents)
        }
        guard let completion else { return }
        Task { @MainActor in
            await handler?()
            completion()
        }
    }

    private static let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)

    private static func relative(_ url: URL) -> String {
        let path = url.standardizedFileURL.path, base = home.standardizedFileURL.path
        return path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : path
    }

    private static func absolute(_ path: String) -> URL {
        path.hasPrefix("/") ? URL(fileURLWithPath: path) : home.appendingPathComponent(path)
    }

    private static func savedURL(_ partial: URL) -> URL { partial.appendingPathExtension("resume") }

    private static func info(_ task: URLSessionTask) -> Info? {
        task.taskDescription.flatMap { try? JSONDecoder().decode(Info.self, from: Data($0.utf8)) }
    }

    func fetch(_ request: TransferRequest, progress: @escaping @Sendable (Int64) -> Void) async throws {
        lock.withLock { starting += 1 }
        let started = Started()
        let ready = { @Sendable [self] in
            if started.pass() { lock.withLock { starting -= 1 } }
        }
        defer { ready() }
        let fm = FileManager.default
        try fm.createDirectory(at: request.partial.deletingLastPathComponent(), withIntermediateDirectories: true)
        let session = session
        let existing = await session.allTasks.first { Self.info($0)?.key == request.key && $0.state != .completed }
        if existing == nil, let early = lock.withLock({ finished.removeValue(forKey: request.key) }) {
            if case .failure(let error) = early, !(error is CancellationError) { throw error }
        }
        var offset = request.partialSize
        if existing == nil {
            if offset > request.size {
                try? fm.removeItem(at: request.partial)
                offset = 0
            }
            if offset == request.size, fm.fileExists(atPath: request.partial.path) { progress(offset); return }
            if !fm.fileExists(atPath: request.partial.path) { fm.createFile(atPath: request.partial.path, contents: nil) }
        }
        let task: URLSessionTask
        if let existing {
            task = existing
        } else {
            let savedURL = Self.savedURL(request.partial)
            let saved = (try? Data(contentsOf: savedURL)).flatMap { try? PropertyListDecoder().decode(Saved.self, from: $0) }
            try? fm.removeItem(at: savedURL)
            let info: Info
            if let saved, saved.info.key == request.key, saved.info.offset == offset {
                task = session.downloadTask(withResumeData: saved.resumeData)
                info = saved.info
            } else {
                task = session.downloadTask(with: request.urlRequest(from: offset))
                info = Info(key: request.key, partial: Self.relative(request.partial), offset: offset, size: request.size)
            }
            task.taskDescription = String(decoding: (try? JSONEncoder().encode(info)) ?? Data(), as: UTF8.self)
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let early: Result<Void, any Error>? = lock.withLock {
                    if let early = finished.removeValue(forKey: request.key) { return early }
                    waiters[request.key, default: []].append(Waiter(id, continuation, progress))
                    return nil
                }
                if let early { continuation.resume(with: early) } else { task.resume() }
                ready()
            }
        } onCancel: {
            // The task goes on while someone else still waits for it.
            let mine = lock.withLock { () -> Waiter? in
                guard let list = waiters[request.key], list.count > 1, let index = list.firstIndex(where: { $0.id == id }) else { return nil }
                return waiters[request.key]?.remove(at: index)
            }
            if let mine { mine.continuation.resume(throwing: CancellationError()) } else { task.cancel() }
        }
    }

    /// Passes once.
    private final class Started: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func pass() -> Bool {
            lock.withLock {
                defer { done = true }
                return !done
            }
        }
    }

    private func deliver(_ key: String, _ result: Result<Void, any Error>) {
        let waiting = lock.withLock { () -> [Waiter] in
            if let list = waiters.removeValue(forKey: key), !list.isEmpty { return list }
            finished[key] = result
            return []
        }
        for waiter in waiting { waiter.continuation.resume(with: result) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let info = Self.info(downloadTask) else { return }
        for waiter in lock.withLock({ waiters[info.key] ?? [] }) { waiter.progress(info.offset + totalBytesWritten) }
    }

    /// Joins the task's bytes to the partial file before the system deletes its temporary file.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let info = Self.info(downloadTask) else { return }
        let partial = Self.absolute(info.partial)
        let fm = FileManager.default
        do {
            guard let http = downloadTask.response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            let received = Int64((try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            try fm.createDirectory(at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
            if http.statusCode == 200 {
                // The whole file, either from zero or because the server ignored the Range.
                guard received <= info.size else { throw TransferError.tooLong }
                try? fm.removeItem(at: partial)
                try fm.moveItem(at: location, to: partial)
            } else if http.statusCode == 206, info.offset > 0 {
                let request = TransferRequest(key: info.key, url: location, size: info.size, partial: partial)
                if let refused = request.contentRangeError(http.value(forHTTPHeaderField: "Content-Range"), offset: info.offset) { throw refused }
                guard request.partialSize == info.offset else { throw TransferError.unexpectedRange }
                guard info.offset + received <= info.size else { throw TransferError.tooLong }
                let input = try FileHandle(forReadingFrom: location), output = try FileHandle(forWritingTo: partial)
                defer { try? input.close(); try? output.close() }
                try output.seekToEnd()
                while let chunk = try input.read(upToCount: 4 << 20), !chunk.isEmpty { try output.write(contentsOf: chunk) }
            } else {
                throw TransferError.status(http.statusCode)
            }
            if Int64((try? partial.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) < info.size { throw TransferError.interrupted }
        } catch {
            lock.withLock { outcomes[downloadTask.taskIdentifier] = error }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let info = Self.info(task) else { return }
        let outcome = lock.withLock { outcomes.removeValue(forKey: task.taskIdentifier) }
        if let failure = outcome {
            deliver(info.key, .failure(failure))
        } else if let error {
            let nsError = error as NSError
            if let resumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data,
               let data = try? PropertyListEncoder().encode(Saved(info: info, resumeData: resumeData)) {
                try? data.write(to: Self.savedURL(Self.absolute(info.partial)), options: .atomic)
            }
            deliver(info.key, .failure((error as? URLError)?.code == .cancelled ? CancellationError() : error))
        } else {
            deliver(info.key, .success(()))
        }
    }

    /// A redirect could carry the bearer token to another address, so none is followed.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        lock.withLock { eventsDelivered = true }
        finishEvents()
    }
}

/// Time from iOS to finish a step after the app left the screen: about half a minute.
@MainActor
final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in self?.end() }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// The system relaunches the app here when background downloads finish while it is not running.
extension ShellAppDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping @Sendable () -> Void) {
        guard identifier == BackgroundTransport.identifier else { completionHandler(); return }
        BackgroundTransport.shared.handleEvents(completion: completionHandler)
    }
}
