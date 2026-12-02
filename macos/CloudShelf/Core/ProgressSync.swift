import CryptoKit
import Foundation
import Observation

nonisolated struct SyncLocator: Codable, Hashable, Sendable {
    var page: Int
    var fraction: Double
    var mode: String?
    var direction: String?
    var position: Double = 0
    var duration: Double = 0
    var completed: Bool = false
    var audioPositionMs: Int64?
    /// A book's place as text: the characters of the chapter before the first one on the page,
    /// whitespace not counted. Pages differ between screens; this does not.
    var offset: Int?
    /// When the place was read, in milliseconds since 1970 by this device's clock. Between
    /// competing places the one read last wins, not the one that reached the server last.
    var readAt: Int64?
}

/// One immutable sync record. Progress records carry a locator; game save records carry
/// compatibility and files. Unset fields are omitted, because the server rejects unknown ones.
nonisolated struct SyncRecord: Codable, Hashable, Sendable {
    var version = 1
    var operation: String
    var itemId: String
    var content: String
    var kind: String
    var slot: String
    var device: String
    var baseRevision: Int64
    var resolves: [Int64]?
    var locator: SyncLocator?
    var compatibility: SaveCompatibility?
    var files: [SyncFileRef]?
}

nonisolated struct SyncFileRef: Codable, Hashable, Sendable {
    var role: String
    var mapping: String
    var sha256: String
    var size: Int64
    var stateSha256: String?
}

nonisolated struct SyncAck: Codable, Sendable {
    let revision: Int64
    let heads: [Int64]
    var created: String?
    var needsAttention: Bool?
}

/// A stored record whose manifest matched its SHA-256, parsed from that verified manifest only.
nonisolated struct VerifiedSyncRecord: Sendable {
    let revision: Int64
    let heads: [Int64]
    let created: String?
    let record: SyncRecord
}

nonisolated enum SyncFeed {
    nonisolated private struct Row: Decodable {
        let revision: Int64
        let heads: [Int64]
        let created: String?
        let manifest: String
        let manifestSha256: String
    }

    /// Reads every record after the cursor, 100 at a time. Rows whose manifest fails its
    /// hash are dropped, and the cursor only moves past rows the caller has seen.
    static func records(after cursor: Int64, client: APIClient) async throws -> [VerifiedSyncRecord] {
        var cursor = cursor
        var result: [VerifiedSyncRecord] = []
        while true {
            let data = try await client.data(client.url("/api/v1/sync/records?after=\(cursor)"))
            let rows = try JSONDecoder().decode([Row].self, from: data)
            for row in rows {
                let bytes = Data(row.manifest.utf8)
                guard SHA256.hex(bytes) == row.manifestSha256,
                      let record = try? JSONDecoder().decode(SyncRecord.self, from: bytes) else { continue }
                result.append(VerifiedSyncRecord(revision: row.revision, heads: row.heads, created: row.created, record: record))
            }
            if let last = rows.last { cursor = last.revision }
            if rows.count < 100 { return result }
        }
    }
}

extension SHA256 {
    nonisolated static func hex(_ data: Data) -> String {
        hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// What the server answered instead of 200 on a sync route, with Android's texts.
nonisolated struct SyncHTTPError: LocalizedError, Equatable, Sendable {
    let status: Int

    var errorDescription: String? {
        switch status {
        case 401: "Save sync needs a valid server access token."
        case 403: "Save sync requires secure transport."
        case 409: "The server rejected a changed operation or revision. All local versions are retained."
        case 413, 507: "Save storage limit reached. All local versions are retained."
        default: "Save sync could not complete (HTTP \(status))."
        }
    }
}

/// The sync routes over HTTPS. Redirects are never followed and only HTTP 200 is success.
nonisolated final class SyncHTTPTransport: SyncTransport {
    private let origin: String
    private let token: String
    private let session: URLSession

    nonisolated private final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    /// `session` is for tests against a throwaway server with its own certificate.
    init(origin: URL, token: String, session: URLSession? = nil) throws {
        _ = try serverScope(origin)
        guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SyncOutboxError("Configure a personal-server access token before enabling sync.")
        }
        guard origin.scheme?.lowercased() == "https" else {
            throw SyncOutboxError("Use HTTPS or a verified encrypted Tailnet connection for save sync.")
        }
        var text = origin.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        self.origin = text
        self.token = token
        self.session = session ?? Self.defaultSession
    }

    nonisolated private final class Box: @unchecked Sendable {
        var result: Result<(Data, URLResponse), any Error> = .failure(URLError(.unknown))
    }

    private func request(_ method: String, _ path: String, body: Data? = nil, json: Bool) throws -> Data {
        guard let url = URL(string: origin + "/api/v1/sync/" + path) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let type = json ? "application/json" : "application/octet-stream"
        request.setValue(type, forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue(type, forHTTPHeaderField: "Content-Type")
        }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        session.dataTask(with: request) { data, response, error in
            if let data, let response { box.result = .success((data, response)) } else { box.result = .failure(error ?? URLError(.unknown)) }
            done.signal()
        }.resume()
        done.wait()
        let (data, response) = try box.result.get()
        guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 else {
            throw SyncHTTPError(status: (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        guard data.count <= 64 << 20 else { throw SyncOutboxError("The server sent more than sync accepts.") }
        return data
    }

    func putBlob(hash: String, bytes: Data) throws {
        guard hash.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil, SHA256.hex(bytes) == hash else {
            throw SyncOutboxError("Queued save failed verification. Source saves were not changed.")
        }
        let ack = try JSONSerialization.jsonObject(with: request("PUT", "blobs/\(hash)", body: bytes, json: false)) as? SyncJSON
        guard ack?["sha256"] as? String == hash else { throw SyncOutboxError("Invalid blob acknowledgment.") }
    }

    func publish(_ record: Data) throws -> SyncAck {
        try JSONDecoder().decode(SyncAck.self, from: request("POST", "records", body: record, json: true))
    }

    func records(after: Int64) throws -> [SyncJSON] {
        guard after >= 0 else { throw SyncOutboxError("Invalid sync cursor.") }
        return try JSONSerialization.jsonObject(with: request("GET", "records?after=\(after)", json: true)) as? [SyncJSON] ?? []
    }

    func getBlob(hash: String) throws -> Data {
        let data = try request("GET", "blobs/\(hash)", json: false)
        guard SHA256.hex(data) == hash else { throw SyncOutboxError("Downloaded save failed verification.") }
        return data
    }
}

/// Cross-device progress for books, comics, notebooks, music and video, through the same
/// immutable sync records and the same journal rules as Android.
///
/// Every save goes to the per-server outbox on disk first (`SyncOutbox`) and uploads later, so a
/// place saved with no network or just before the app quits is not lost. The place read last wins.
///
/// Readers call `pull()` then `locator(...)` on open, `save(...)` on every place change and
/// `newer(...)` when they return to the screen. Sync runs over HTTPS only and can be switched off
/// per server; saves still queue while it is off.
@Observable
final class ProgressSync {
    weak var app: AppModel?

    /// Empty after a good pass. Otherwise why the last pass failed, for the "Cloud sync needs
    /// attention" banner and the Cloud sync row.
    private(set) var message: String?
    /// Bumps on every save, adoption, pass and failure, so screens that show synced places reload.
    private(set) var changes = 0

    /// The server profile to sync with. Defaults to the app's. Tests replace it.
    @ObservationIgnored var server: () -> ServerConfig? = { nil }
    /// Builds the transport for a pass. Tests replace it with a fake server.
    @ObservationIgnored var makeTransport: @Sendable (ServerConfig) throws -> any SyncTransport = {
        try SyncHTTPTransport(origin: $0.baseURL, token: $0.token)
    }

    @ObservationIgnored private let root: URL
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var outboxes: [String: SyncOutbox] = [:]
    @ObservationIgnored private let journalQueue = DispatchQueue(label: "cloudshelf.progress-save")
    @ObservationIgnored private let networkQueue = DispatchQueue(label: "cloudshelf.progress-sync")

    nonisolated private struct PendingSave: Sendable {
        let outbox: SyncOutbox
        let itemID: String, content: String, kind: String
        let locator: SyncLocator
    }

    @ObservationIgnored private var pendingSaves: [String: PendingSave] = [:]
    @ObservationIgnored private var drain: Task<Void, Never>?
    @ObservationIgnored private var pass: Task<Void, Never>?
    @ObservationIgnored private var scheduled: Task<Void, Never>?
    @ObservationIgnored private var periodic: Task<Void, Never>?
    @ObservationIgnored private var failures = 0

    static let unavailableMessage = "Cloud sync needs an HTTPS server address."
    static let fallbackMessage = "Progress is local. Sync needs attention."

    /// This device's sync device ID, shared by progress and game save records.
    static let deviceID = Platform.deviceID(defaultsKey: "sync.device")

    let device = ProgressSync.deviceID

    static var defaultRoot: URL { ServerConfig.directory.appendingPathComponent("sync-outbox", isDirectory: true) }

    init(root: URL = ProgressSync.defaultRoot, defaults: UserDefaults = .standard) {
        self.root = root
        self.defaults = defaults
        server = { [weak self] in self?.app?.config }
        #if os(iOS)
        // Leaving the screen: write what waits and upload it while the system still gives time.
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.enabled else { return }
                let id = UIApplication.shared.beginBackgroundTask(withName: "progress-sync")
                Task {
                    await self.flush()
                    UIApplication.shared.endBackgroundTask(id)
                }
            }
        }
        #endif
    }

    // MARK: Switch

    /// Sync runs over HTTPS only. A plain HTTP server offers this device no sync: saves stay in
    /// the local queue and nothing reports a failure.
    var available: Bool { server()?.baseURL.scheme?.lowercased() == "https" }

    /// On when available and switched on for this server. The switch starts on when a token is set.
    var enabled: Bool {
        _ = changes
        guard available, let config = server(), let scope = try? serverScope(config.baseURL) else { return false }
        let key = Self.preferenceKey(scope)
        guard defaults.object(forKey: key) != nil else { return !config.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return defaults.bool(forKey: key)
    }

    /// Switches sync for the current server. Pausing keeps every checkpoint and queued write.
    func setEnabled(_ value: Bool) throws {
        guard !value || available, let config = server(), let scope = try? serverScope(config.baseURL) else {
            throw SyncOutboxError(Self.unavailableMessage)
        }
        defaults.set(value, forKey: Self.preferenceKey(scope))
        changes += 1
        if value { schedule() }
    }

    /// The same key Android keeps this switch under.
    nonisolated static func preferenceKey(_ scope: String) -> String { "save_progress_sync_enabled_\(scope)" }

    /// The content key of a notebook's progress stream: SHA-256 of
    /// `notebook-v1:<id>:<pageWidthMm>:<pageHeightMm>` with sizes as Kotlin prints a Float (`210.0`).
    nonisolated static func notebookIdentity(id: String, pageWidthMm: Double, pageHeightMm: Double) -> String {
        SHA256.hex(Data("notebook-v1:\(id):\(Float(pageWidthMm)):\(Float(pageHeightMm))".utf8))
    }

    // MARK: Journal

    /// The current server's journal, or nil with no server or an address that is not an origin.
    func outbox() -> SyncOutbox? {
        guard let url = server()?.baseURL, let scope = try? serverScope(url) else { return nil }
        if let existing = outboxes[scope] { return existing }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var folder = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        let outbox = SyncOutbox(root: root, scope: scope)
        outboxes[scope] = outbox
        return outbox
    }

    private func failed(_ error: any Error) {
        message = error.localizedDescription.isEmpty ? Self.fallbackMessage : error.localizedDescription
        changes += 1
    }

    private func read<T>(_ work: (SyncOutbox) throws -> T?) -> T? {
        guard let outbox = outbox() else { return nil }
        do { return try work(outbox) } catch { failed(error); return nil }
    }

    // MARK: Reading a place

    /// The place to open at: this device's last place, or another device's when that was read
    /// later. Adopting another device's place queues a record that says so. Call after `pull()`.
    func resolved(itemID: String, kind: String, content: String) -> SyncLocator? {
        let content = content.lowercased()
        let before = outbox()?.pendingCount()
        let record = read { try $0.resolvedProgress(itemID: itemID, kind: kind, content: content) }
        if record != nil, outbox()?.pendingCount() != before {
            changes += 1
            schedule()
        }
        return SyncOutbox.locator(of: record)
    }

    /// The same as `resolved`. Kept under the name the readers already call.
    func locator(itemID: String, kind: String, content: String) -> SyncLocator? {
        resolved(itemID: itemID, kind: kind, content: content)
    }

    /// Another device's newer place, or nil while this device is current. Changes nothing. A
    /// reader that is already open asks this when it returns to the screen.
    func newer(itemID: String, kind: String, content: String) -> SyncLocator? {
        SyncOutbox.locator(of: read { try $0.newerProgress(itemID: itemID, kind: kind, content: content.lowercased()) })
    }

    /// This device's last saved place, sent or not.
    func local(itemID: String, kind: String, content: String) -> SyncLocator? {
        SyncOutbox.locator(of: read { try $0.localProgress(itemID: itemID, kind: kind, content: content.lowercased()) })
    }

    /// Where a stream stands. "Queued" reads as "Local" while sync is off.
    func status(itemID: String, kind: String, content: String) -> ContinueStatus {
        let status = outbox()?.status(SyncOutbox.progressStream(itemID: itemID, kind: kind, content: content.lowercased())) ?? .local
        return status == .queued && !enabled ? .local : status
    }

    /// How long a reader waits for a refresh before it opens: 4 seconds as a rule, 20 while this
    /// device has never downloaded the server's history and so knows nobody's place.
    var resumeWait: Duration { outbox()?.caughtUp() ?? true ? Self.readerWait : .seconds(20) }

    /// Android's `PROGRESS_REFRESH_WAIT_MILLIS`: the wait that does not depend on the first download.
    nonisolated static let readerWait: Duration = .seconds(4)

    // MARK: Saving a place

    /// Saves a place. It is written to the journal on a background queue, in order, and uploaded
    /// by the next pass. While a place for the same stream waits to be written, a newer one
    /// replaces it, so a fast run of page turns writes once.
    func saveInBackground(itemID: String, kind: String, content: String, locator: SyncLocator) {
        guard let outbox = outbox() else { return }
        let content = content.lowercased()
        pendingSaves["\(outbox.scope)/\(itemID)/\(content)/\(kind)"] = PendingSave(outbox: outbox, itemID: itemID, content: content, kind: kind, locator: locator)
        guard drain == nil else { return }
        drain = Task {
            while let (key, next) = pendingSaves.first {
                pendingSaves[key] = nil
                let device = device
                do {
                    try await Self.run(on: journalQueue) {
                        _ = try next.outbox.queueProgress(itemID: next.itemID, content: next.content, kind: next.kind, device: device, locator: next.locator)
                    }
                    changes += 1
                    schedule()
                } catch {
                    failed(error)
                }
            }
            drain = nil
        }
    }

    /// `saveInBackground`, returning once the place is in the journal.
    func save(itemID: String, kind: String, content: String, locator: SyncLocator) async {
        saveInBackground(itemID: itemID, kind: kind, content: content, locator: locator)
        await drain?.value
    }

    /// Writes every waiting place to the journal and runs one pass. Call when the app leaves the screen.
    func flush() async {
        await drain?.value
        await refresh()
    }

    // MARK: Passes

    /// Runs one sync pass now and waits for it. Does nothing while sync is off.
    func refresh() async {
        guard enabled else { return }
        await runPass()
    }

    /// Starts a pass and waits for it at most `wait`, or `resumeWait` when none is given. The pass
    /// keeps running after the wait. A reader calls this before `locator(...)` on open. On Android
    /// only the book reader's open uses the longer first-sync wait: the page reader, and a book
    /// reader back on screen, pass `readerWait`.
    func pull(wait: Duration? = nil) async {
        guard enabled else { return }
        let wait = wait ?? resumeWait
        let gate = Gate()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            gate.continuation = continuation
            Task { await self.refresh(); gate.open() }
            Task { try? await Task.sleep(for: wait); gate.open() }
        }
    }

    private final class Gate {
        var continuation: CheckedContinuation<Void, Never>?
        func open() { continuation?.resume(); continuation = nil }
    }

    /// Asks for a pass soon. A new save is a reason to try now, even after failures. Also keeps a
    /// pass every 15 minutes while the app runs.
    func schedule(after delay: Duration = .milliseconds(500)) {
        guard enabled else { return }
        scheduled?.cancel()
        scheduled = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await runPass()
        }
        if periodic == nil {
            periodic = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(15 * 60))
                    guard let self, !Task.isCancelled else { return }
                    await self.refresh()
                }
            }
        }
    }

    /// Whether a failed pass is tried again by itself. A refused token, a rejected record, a full
    /// store and a journal or wrong-server error are not; a network error and a busy server are.
    nonisolated static func retries(_ error: any Error) -> Bool {
        if let http = error as? SyncHTTPError { return ![401, 403, 409, 413, 507].contains(http.status) }
        return !(error is SyncOutboxError)
    }

    /// The wait before retry number `failures`: 30 seconds doubling, at most five hours.
    nonisolated static func backoff(failures: Int) -> Duration {
        .seconds(min(30 * pow(2, Double(max(failures, 1) - 1)), 5 * 60 * 60))
    }

    private func runPass() async {
        // A finished pass is cleared here too: waiting on it returns without giving up the main actor,
        // so a waiter that left it to the pass's own caller would spin and freeze the app.
        while let running = pass {
            await running.value
            if pass == running { pass = nil }
        }
        guard enabled, let config = server(), let outbox = outbox() else { return }
        let makeTransport = makeTransport
        let task = Task {
            do {
                try await Self.run(on: networkQueue) { try outbox.synchronize(makeTransport(config)) }
                message = nil
                failures = 0
                changes += 1
            } catch {
                failed(error)
                if Self.retries(error) {
                    failures += 1
                    let delay = Self.backoff(failures: failures)
                    scheduled?.cancel()
                    scheduled = Task {
                        try? await Task.sleep(for: delay)
                        guard !Task.isCancelled else { return }
                        await runPass()
                    }
                }
            }
        }
        pass = task
        await task.value
        if pass == task { pass = nil }
    }

    nonisolated private static func run<T: Sendable>(on queue: DispatchQueue, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }
}
