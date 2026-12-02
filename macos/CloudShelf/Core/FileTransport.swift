import Foundation

/// One file to fetch into a partial file that is kept between tries.
nonisolated struct TransferRequest: Sendable {
    /// Names the transfer across relaunches: `<itemId>/<fileId>/<sha256>`.
    let key: String
    let url: URL
    /// The bearer header and, for a narration member, `If-Match`.
    var headers: [String: String] = [:]
    /// The exact size the finished file must have.
    let size: Int64
    /// Bytes already here are kept, and the request asks only for the rest.
    let partial: URL

    /// Bytes of the partial file on disk now.
    var partialSize: Int64 {
        Int64((try? partial.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    /// The request for everything from `offset` on. No Range header when starting from zero.
    func urlRequest(from offset: Int64) -> URLRequest {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        return request
    }

    /// Android's check of a resume answer: `bytes <offset>-<size-1>/<size>` exactly.
    func acceptsContentRange(_ value: String?, offset: Int64) -> Bool {
        value?.trimmingCharacters(in: .whitespaces) == "bytes \(offset)-\(size - 1)/\(size)"
    }

    /// Why a resume answer was refused: `invalidRange` when the header is missing or not a byte
    /// range at all, `unexpectedRange` when it names other bytes. Nil when it is right.
    func contentRangeError(_ value: String?, offset: Int64) -> TransferError? {
        if acceptsContentRange(value, offset: offset) { return nil }
        let text = value?.trimmingCharacters(in: .whitespaces) ?? ""
        return text.range(of: #"\Abytes \d+-\d+/\d+\z"#, options: .regularExpression) == nil ? .invalidRange : .unexpectedRange
    }
}

nonisolated enum TransferError: LocalizedError, Equatable, Sendable {
    case status(Int), invalidRange, unexpectedRange, tooLong, interrupted

    /// The music worker's words. `DownloadFailure.transfer` has every medium's.
    var errorDescription: String? {
        switch self {
        case .status(let code): "CloudShelf returned HTTP \(code)"
        case .invalidRange, .unexpectedRange: "Server returned an invalid resume range"
        case .tooLong: "Download exceeded catalog size"
        case .interrupted: "Download interrupted; the completed bytes will resume automatically"
        }
    }
}

/// Moves the bytes of a download. The store decides what to fetch and checks the result.
///
/// `fetch` resumes at the partial file's length with one Range request. A 200 answer to a resume
/// starts over from zero. It returns once the partial file has `size` bytes, and throws
/// `CancellationError` when its task is cancelled, keeping the bytes for the next try.
nonisolated protocol FileTransport: Sendable {
    func fetch(_ request: TransferRequest, progress: @escaping @Sendable (Int64) -> Void) async throws
}

/// The transport for an app that stays in the foreground: one streaming request per file,
/// written straight to the partial file. The Mac uses it, and so do the tests.
nonisolated final class RangeTransport: NSObject, FileTransport, URLSessionDataDelegate, @unchecked Sendable {
    private final class Job {
        let request: TransferRequest
        var offset: Int64
        var written: Int64 = 0
        var handle: FileHandle?
        var failure: (any Error)?
        var continuation: CheckedContinuation<Void, any Error>?
        let progress: @Sendable (Int64) -> Void

        init(request: TransferRequest, offset: Int64, progress: @escaping @Sendable (Int64) -> Void) {
            self.request = request
            self.offset = offset
            self.progress = progress
        }
    }

    private let lock = NSLock()
    private var jobs: [Int: Job] = [:]
    private var session: URLSession!

    /// Waits for a network instead of failing, as Android's "connected" constraint does.
    static var defaultConfiguration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = 60
        configuration.urlCache = nil
        return configuration
    }

    init(configuration: URLSessionConfiguration = RangeTransport.defaultConfiguration) {
        super.init()
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    func fetch(_ request: TransferRequest, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: request.partial.deletingLastPathComponent(), withIntermediateDirectories: true)
        var offset = request.partialSize
        if offset > request.size {
            try? fm.removeItem(at: request.partial)
            offset = 0
        }
        if !fm.fileExists(atPath: request.partial.path) { fm.createFile(atPath: request.partial.path, contents: nil) }
        if offset == request.size { progress(offset); return }
        let task = session.dataTask(with: request.urlRequest(from: offset))
        let job = Job(request: request, offset: offset, progress: progress)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                lock.withLock {
                    job.continuation = continuation
                    jobs[task.taskIdentifier] = job
                }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func job(_ task: URLSessionTask) -> Job? { lock.withLock { jobs[task.taskIdentifier] } }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let job = job(dataTask), let http = response as? HTTPURLResponse else { completionHandler(.cancel); return }
        do {
            let handle = try FileHandle(forWritingTo: job.request.partial)
            if http.statusCode == 200 {
                // The server ignored the Range, so this is the whole file again.
                try handle.truncate(atOffset: 0)
                job.offset = 0
            } else if http.statusCode == 206, job.offset > 0 {
                if let refused = job.request.contentRangeError(http.value(forHTTPHeaderField: "Content-Range"), offset: job.offset) { throw refused }
                try handle.seekToEnd()
            } else {
                throw TransferError.status(http.statusCode)
            }
            job.handle = handle
            completionHandler(.allow)
        } catch {
            job.failure = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let job = job(dataTask), job.failure == nil else { return }
        guard job.offset + job.written + Int64(data.count) <= job.request.size else {
            job.failure = TransferError.tooLong
            dataTask.cancel()
            return
        }
        do {
            try job.handle?.write(contentsOf: data)
            job.written += Int64(data.count)
            job.progress(job.offset + job.written)
        } catch {
            job.failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let job = lock.withLock({ jobs.removeValue(forKey: task.taskIdentifier) }) else { return }
        try? job.handle?.close()
        if let failure = job.failure {
            job.continuation?.resume(throwing: failure)
        } else if let error {
            job.continuation?.resume(throwing: (error as? URLError)?.code == .cancelled ? CancellationError() : error)
        } else if job.offset + job.written < job.request.size {
            job.continuation?.resume(throwing: TransferError.interrupted)
        } else {
            job.continuation?.resume()
        }
    }

    /// A redirect could carry the bearer token to another address, so none is followed.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
