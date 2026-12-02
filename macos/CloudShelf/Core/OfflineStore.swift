import CryptoKit
import Foundation
import Observation

/// Verified offline copies of whole catalog items, for every medium: comics, books, games and
/// music tracks, with Android's download rules.
///
/// Layout: `Offline/<itemId>/<file name>` for each catalog file (a CUE finds its BIN siblings), a
/// narrated book's audio and illustrations in `Offline/<itemId>/narration/` (`NarrationPackages`),
/// partial files as `.<sha256>.part`, and an empty marker `.verified-<hash>` written only after
/// every file passed its size and SHA-256. `Offline/.downloads.json` keeps each item's state.
///
/// A download is queued on disk, resumes with HTTP Range after an interruption or a relaunch,
/// and is published only if the catalog still lists the same files and the item was not removed
/// meanwhile. Music tracks and EPUBs transfer one at a time; games and page documents each run
/// alone. Failures retry as Android's worker for the medium does. A reader that opens a book
/// while its download runs waits for that transfer instead of starting a second one.
///
/// Item ids, hashes and file names come from the server and become paths here, so each is checked
/// first, as Android's stores check theirs. One that fails is refused and never touches the disk.
///
/// Screens read `downloadState`, `progress`, `error` and `statusText`, and call `enqueue`,
/// `cancel` and `remove`. Readers and players read `localPrimary` and `narrationPackage`.
@Observable
final class OfflineStore {
    weak var app: AppModel?
    let root: URL
    /// Progress of every item that is downloading or verifying, 0 to 1.
    private(set) var transfers: [String: Double] = [:]
    /// The last failure of any item. Prefer `error(_:)`, which is per item.
    var lastError: String?
    private var version = 0
    private var records: [String: DownloadRecord] = [:]

    /// Moves the bytes. The Mac streams in the foreground; iOS installs its background session.
    @ObservationIgnored var transport: any FileTransport
    /// Replaced by tests. Default: the app's client, catalog and the volume's free space.
    @ObservationIgnored var client: () -> APIClient? = { nil }
    @ObservationIgnored var catalogItem: (String) -> MediaItem? = { _ in nil }
    @ObservationIgnored var freeBytes: () -> Int64 = { 0 }
    /// Called when a download is asked for by the user, not when one goes on after a relaunch.
    @ObservationIgnored var onUserEnqueue: (DownloadMedium) -> Void = { _ in }
    /// Called when an item is published, or has failed and will not be tried again by itself. The text is the failure.
    @ObservationIgnored var onFinished: (MediaItem, DownloadMedium, String?) -> Void = { _, _, _ in }
    @ObservationIgnored private var resuming = false
    /// Waits before a retry. Tests shorten it.
    @ObservationIgnored var retryDelay: (Int) -> Duration = DownloadRules.backoff
    /// The time, for the retry that waits across a relaunch. Tests move it.
    @ObservationIgnored var now: () -> Date = { Date() }
    /// Asks the system for time to finish a step after the app left the screen. Returns the call that gives it back.
    @ObservationIgnored var holdBackgroundTime: (String) -> () -> Void = { _ in {} }

    @ObservationIgnored private var jobs: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var tokens: [String: Int] = [:]
    /// Items whose retry is waiting in this run. One left by an earlier run has no timer: `resume` starts it.
    @ObservationIgnored private var retryTimers: Set<String> = []
    @ObservationIgnored private var lanes: [DownloadMedium: [String]] = [:]
    @ObservationIgnored private var running: [DownloadMedium: String] = [:]
    @ObservationIgnored private var estimates: [String: DownloadEstimate] = [:]
    /// Downloaded books whose narration package is being brought up to date. They stay "downloaded" on screen.
    @ObservationIgnored private var refreshes: Set<String> = []
    /// File transfers in progress, by key, with whoever waits for each to end.
    @ObservationIgnored private var gates: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// Jobs that are checking, hashing or publishing, not waiting for bytes, with their background time.
    @ObservationIgnored private var working: [String: () -> Void] = [:]

    /// The transport every store uses unless one is passed in. iOS sets it at launch.
    #if os(iOS)
    nonisolated(unsafe) static var defaultTransport: any FileTransport = BackgroundTransport.shared
    #else
    nonisolated(unsafe) static var defaultTransport: any FileTransport = RangeTransport()
    #endif

    static var defaultRoot: URL {
        ServerConfig.directory.appendingPathComponent("Offline", isDirectory: true)
    }

    init(root: URL = OfflineStore.defaultRoot, transport: (any FileTransport)? = nil) {
        self.root = root
        self.transport = transport ?? Self.defaultTransport
        #if os(iOS)
        // Reconnect to the background session now, so transfers that ended while the app was
        // not running have reported in before `resume` asks about them.
        if transport == nil {
            BackgroundTransport.shared.activate()
            BackgroundTransport.shared.setEventsHandler { [weak self] in
                await self?.settleBackgroundWork { BackgroundTransport.shared.isStarting }
            }
        }
        holdBackgroundTime = { name in
            let time = BackgroundTime(name)
            return { time.end() }
        }
        #endif
        if let data = try? Data(contentsOf: ledgerURL), let saved = try? JSONDecoder().decode([String: DownloadRecord].self, from: data) {
            records = saved
        }
        client = { [weak self] in self?.app?.client }
        catalogItem = { [weak self] in self?.app?.item($0) }
        freeBytes = { [root] in
            let values = try? root.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            return values?.volumeAvailableCapacityForImportantUsage ?? .max
        }
    }

    enum State { case none, some, all }

    /// "Stored" on a details page: nothing, "Partly on this device" or "On this device".
    enum Stored { case none, partly, complete }

    // MARK: Paths

    private var ledgerURL: URL { root.appendingPathComponent(".downloads.json") }

    /// An id that is not a plain name maps to one fixed folder, so no path built here can leave `Offline/`.
    private func folder(id: String) -> URL {
        root.appendingPathComponent(NarrationPackages.validID(id) ? id : ".invalid", isDirectory: true)
    }

    func folder(for item: MediaItem) -> URL { folder(id: item.id) }

    func localURL(for file: MediaFile, of item: MediaItem) -> URL {
        folder(for: item).appendingPathComponent(Self.safeName(file.name) ? file.name : ".invalid")
    }

    /// Named for the content hash, so bytes of one revision are never resumed into another.
    private func partialURL(for file: MediaFile, of item: MediaItem) -> URL {
        folder(for: item).appendingPathComponent(NarrationPackages.validHash(file.sha256) ? ".\(file.sha256.lowercased()).part" : ".invalid.part")
    }

    /// A file name that is one step of a path and nothing else.
    nonisolated static func safeName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    /// Why an item cannot be stored, in Android's words, or nil. Android requires the id to match
    /// `[A-Za-z0-9_-]{1,128}` and the hash to be 64 hex digits, and never uses a file name as a path.
    nonisolated static func refusal(_ item: MediaItem, medium: DownloadMedium?) -> DownloadFailure? {
        guard NarrationPackages.validID(item.id) else {
            return DownloadFailure(message: medium == .pages ? "Invalid comic ID" : medium == .book ? "Invalid book identity" : "Invalid catalog identity")
        }
        for file in item.files {
            guard NarrationPackages.validHash(file.sha256) else {
                return DownloadFailure(message: medium == .pages ? "Invalid comic revision" : medium == .book ? "Book checksum is unavailable" : "Invalid catalog identity")
            }
            guard safeName(file.name) else { return DownloadFailure(message: "Invalid catalog identity") }
        }
        return nil
    }

    private func transferKey(_ file: MediaFile, of item: MediaItem) -> String { "\(item.id)/\(file.id)/\(file.sha256.lowercased())" }

    /// The verified primary file, when the item is offline.
    func localPrimary(_ item: MediaItem) -> URL? {
        guard let file = item.primaryFile, isLocal(file, of: item) else { return nil }
        return localURL(for: file, of: item)
    }

    private func marker(for item: MediaItem) -> URL {
        folder(for: item).appendingPathComponent(".verified-\(DownloadRules.identityHash(item.files))")
    }

    /// The marker name before file ids and sizes were part of it. Still honoured, then upgraded.
    nonisolated static func packageHash(_ item: MediaItem) -> String {
        let joined = item.files.sorted { $0.order < $1.order }.map(\.sha256).joined(separator: ",")
        return SHA256.hash(data: Data(joined.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private func identities(_ item: MediaItem) -> [FileIdentity] { item.files.map(FileIdentity.init) }

    // MARK: State

    /// True when every file the item needs offline is verified on this device.
    func isDownloaded(_ item: MediaItem) -> Bool {
        _ = version
        let fm = FileManager.default
        if fm.fileExists(atPath: marker(for: item).path) { return true }
        let legacy = folder(for: item).appendingPathComponent(".verified-\(Self.packageHash(item))")
        guard fm.fileExists(atPath: legacy.path) else { return false }
        fm.createFile(atPath: marker(for: item).path, contents: Data())
        return true
    }

    /// The item's download state. A copy of an older revision reads as `stale`.
    func downloadState(_ item: MediaItem) -> DownloadState {
        if isDownloaded(item) { return .cached }
        if let record = records[item.id] {
            if DownloadRules.sameFiles(record.files, identities(item)) { return record.state == .cached ? .remote : record.state }
            return record.state == .cached || !record.local.isEmpty ? .stale : .remote
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder(for: item).path)) ?? []
        return names.contains { $0.hasPrefix(".verified-") } ? .stale : .remote
    }

    /// 0 to 1 while the item is downloading or verifying, else 0.
    func progress(_ item: MediaItem) -> Double { transfers[item.id] ?? 0 }

    /// The item's own failure text, while it is in the error state or waiting to retry.
    func error(_ item: MediaItem) -> String? {
        guard let record = records[item.id], record.state == .error || record.state == .queued else { return nil }
        return record.error
    }

    /// The status line for a details page: "Waiting to download…", "Downloading 40%",
    /// "Verifying download…", the error, or nil.
    func statusText(_ item: MediaItem) -> String? {
        let state = downloadState(item)
        return DownloadRules.statusText(state, progress: progress(item), error: error(item), medium: DownloadMedium(item))
    }

    /// "1.7 MB/s · 9 min left" while the item downloads and a speed is known.
    func estimateText(_ item: MediaItem) -> String? {
        _ = transfers[item.id]
        return estimates[item.id]?.text
    }

    /// True when this one file has a verified copy here, even if the item is not complete: a
    /// narrated book whose EPUB is local but whose narration is not.
    func isLocal(_ file: MediaFile, of item: MediaItem) -> Bool {
        if isDownloaded(item) { return true }
        guard let record = records[item.id], record.local.contains(file.id), DownloadRules.sameFiles(record.files, identities(item)) else { return false }
        return FileManager.default.fileExists(atPath: localURL(for: file, of: item).path)
    }

    func stored(_ item: MediaItem) -> Stored {
        if isDownloaded(item) { return .complete }
        return item.files.contains { isLocal($0, of: item) } ? .partly : .none
    }

    /// The narration package of a downloaded narrated book, checked, or nil. The reader loads
    /// this before it asks the server for narration or illustrations.
    func narrationPackage(for item: MediaItem) -> LocalNarrationPackage? {
        _ = version
        guard let epub = item.primaryFile, let audio = item.files.first(where: { $0.role == "narration" }) else { return nil }
        return NarrationPackages.load(itemFolder: folder(for: item), itemID: item.id, sourceSha256: epub.sha256, audioSha256: audio.sha256)
    }

    private func save() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var folder = root
        var values = URLResourceValues()
        // Downloads can be fetched again, so they stay out of device backups.
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        if let data = try? JSONEncoder().encode(records) { try? data.write(to: ledgerURL, options: .atomic) }
    }

    /// Writes a state for a running job. Refused, as Android's DAO refuses it, when the job was
    /// cancelled or removed, or the catalog no longer lists the files the job started with.
    private func write(_ item: MediaItem, token: Int, _ state: DownloadState, progress: Double, error: String? = nil) -> Bool {
        guard tokens[item.id] == token, var record = records[item.id], record.state.isActive || record.state == .error,
              let current = catalogItem(item.id), DownloadRules.sameFiles(identities(item), identities(current)) else { return false }
        record.state = state
        record.progress = progress
        record.error = error
        records[item.id] = record
        transfers[item.id] = (state == .downloading || state == .verifying) && !refreshes.contains(item.id) ? progress : nil
        if state != .downloading { estimates[item.id] = nil }
        save()
        return true
    }

    // MARK: Starting and stopping

    /// Queues items. An item that is already downloaded, queued or running is skipped, so a second
    /// tap does nothing. Also the retry after an error.
    func enqueue(_ items: [MediaItem]) { enqueue(items, refresh: false) }

    /// Brings a downloaded book's narration package up to date with the server: Android's
    /// `BookDownloadWorker.enqueue(refreshDetachedMedia = true)`. The book's job runs again. Its
    /// EPUB and audio are already here, so only the pictures that changed are fetched, and the
    /// package is replaced in one step. The book reads as downloaded throughout, and a failure
    /// leaves the old package in place. Does nothing for a book with no package on this device.
    func refreshNarrationPackage(_ item: MediaItem) {
        guard DownloadMedium(item) == .book, narrationPackage(for: item) != nil else { return }
        enqueue([item], refresh: true)
    }

    /// Deletes a book's narration package and leaves the book itself. For a book whose narration
    /// was taken off the server. An id that is not a plain name was never stored and is left alone.
    nonisolated static func removeNarrationPackage(itemID: String, root: URL) {
        guard NarrationPackages.validID(itemID) else { return }
        let folder = NarrationPackages.root(in: root.appendingPathComponent(itemID, isDirectory: true))
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    private func enqueue(_ items: [MediaItem], refresh: Bool) {
        for item in items {
            guard let medium = DownloadMedium(item), !item.files.isEmpty, refresh || !isDownloaded(item) else { continue }
            if refresh, records[item.id]?.state.isActive == true || jobs[item.id] != nil { continue }
            if refresh { refreshes.insert(item.id) }
            if records[item.id]?.state.isActive == true, jobs[item.id] != nil || lanes[medium]?.contains(item.id) == true { continue }
            let old = records[item.id]
            let same = old.map { DownloadRules.sameFiles($0.files, identities(item)) } ?? false
            records[item.id] = DownloadRecord(state: .queued, medium: medium, files: identities(item), local: same ? old?.local ?? [] : [],
                                              attempts: same && old?.state.isActive == true ? old?.attempts ?? 0 : 0, title: item.title)
            save()
            if !resuming, !refresh { onUserEnqueue(medium) }
            if medium.isSerial, running[medium] != nil {
                lanes[medium, default: []].append(item.id)
            } else {
                start(item, medium: medium)
            }
        }
    }

    /// Downloads one item and returns when it is done or has failed.
    func download(_ item: MediaItem) async {
        enqueue([item])
        while records[item.id]?.state.isActive == true {
            if let job = jobs[item.id] { await job.value } else { try? await Task.sleep(for: .milliseconds(100)) }
            if Task.isCancelled { return }
        }
    }

    /// Stops queued and running downloads. Bytes already here are kept for the next try.
    func cancel(_ items: [MediaItem]) {
        for item in items { stop(item.id, keepRecord: isDownloaded(item)) }
        save()
    }

    private func stop(_ id: String, keepRecord: Bool) {
        tokens[id, default: 0] += 1
        jobs.removeValue(forKey: id)?.cancel()
        for medium in lanes.keys { lanes[medium]?.removeAll { $0 == id } }
        transfers[id] = nil
        estimates[id] = nil
        refreshes.remove(id)
        if var record = records[id], record.state != .cached, record.state != .stale {
            record.state = .remote
            record.progress = 0
            record.error = nil
            records[id] = keepRecord || !record.local.isEmpty ? record : nil
        }
    }

    /// Removes the item's copy, its partial files and its narration package. A download still
    /// running cannot publish afterwards.
    func remove(_ item: MediaItem) { remove(itemID: item.id) }

    func remove(itemID: String) {
        stop(itemID, keepRecord: false)
        records[itemID] = nil
        // An id that is not a plain name was never stored under its own name.
        if NarrationPackages.validID(itemID) { try? FileManager.default.removeItem(at: folder(id: itemID)) }
        version += 1
        save()
    }

    func remove(_ items: [MediaItem]) { items.forEach(remove) }

    /// Starts again whatever was queued or running when the app last stopped. Call once the
    /// catalog and the server are known.
    func resume() {
        resuming = true
        defer { resuming = false }
        for (id, record) in records where jobs[id] == nil && !retryTimers.contains(id) {
            // A failure that was waiting to retry when the app stopped is tried again, attempts kept.
            let waiting = record.retryPending == true && (record.state == .error || record.state == .queued)
            guard record.state.isActive || waiting else { continue }
            guard let item = catalogItem(id), DownloadRules.sameFiles(record.files, identities(item)) else { continue }
            if isDownloaded(item) {
                // A package refresh that the last run did not finish.
                records[id]?.state = .cached
                records[id]?.retryPending = nil
                refreshNarrationPackage(item)
                continue
            }
            if waiting, let medium = record.medium ?? DownloadMedium(item) {
                // The rest of the backoff still counts, as WorkManager keeps it across a restart.
                let left = (record.retryAt ?? .distantPast).timeIntervalSince(now())
                if left > 0 {
                    scheduleRetry(item, medium: medium, token: tokens[id] ?? 0, after: .seconds(left))
                    continue
                }
                records[id]?.state = .queued
            }
            enqueue([item])
        }
    }

    /// Called when the system woke the app because background transfers ended. Returns once every
    /// job has checked what arrived and asked for its next file, or after `limit`. `starting` is
    /// true while the transport is still creating a task.
    func settleBackgroundWork(limit: Duration = .seconds(20), starting: @Sendable () -> Bool = { false }) async {
        let clock = ContinuousClock()
        let end = clock.now + limit
        // Results that were just delivered reach their jobs first.
        try? await Task.sleep(for: .milliseconds(300))
        while clock.now < end, !working.isEmpty || starting() { try? await Task.sleep(for: .milliseconds(100)) }
    }

    private func beginWork(_ id: String) {
        guard working[id] == nil else { return }
        working[id] = holdBackgroundTime("Download \(id)")
    }

    private func endWork(_ id: String) { working.removeValue(forKey: id)?() }

    /// One transfer per file at a time: Android's book mutex. The second caller waits, then finds the file.
    private func lock(_ key: String) async {
        if gates[key] == nil {
            gates[key] = []
            return
        }
        await withCheckedContinuation { gates[key]?.append($0) }
    }

    private func unlock(_ key: String) {
        guard let next = gates[key]?.first else {
            gates[key] = nil
            return
        }
        gates[key]?.removeFirst()
        next.resume()
    }

    /// Applies a fresh catalog. A downloaded item whose files changed becomes stale and its
    /// running download can no longer publish. Old comic, PDF and music bytes are deleted at once,
    /// as are those of comics and tracks that left the catalog. Games and books keep their old
    /// files until the next download or Remove. Call only after every library refreshed.
    func catalogChanged() {
        for (id, record) in records {
            guard let item = catalogItem(id) else {
                if record.medium == .pages || record.medium == .music { remove(itemID: id) }
                continue
            }
            let fresh = identities(item)
            guard !DownloadRules.sameFiles(record.files, fresh) else { continue }
            stop(id, keepRecord: true)
            records[id] = DownloadRules.reconcile(record, fresh: fresh)
            if record.medium == .pages || record.medium == .music {
                try? FileManager.default.removeItem(at: folder(for: item))
                records[id] = nil
            }
        }
        // Android's start-up sweep of files no catalog entry names. Here: a folder with no record,
        // no catalog item and no verified copy, such as the partial file of a track that is gone.
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where records[name] == nil && catalogItem(name) == nil {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  let inside = try? fm.contentsOfDirectory(atPath: folder.path), !inside.contains(where: { $0.hasPrefix(".verified-") }) else { continue }
            try? fm.removeItem(at: folder)
        }
        version += 1
        save()
    }

    private func start(_ item: MediaItem, medium: DownloadMedium) {
        tokens[item.id, default: 0] += 1
        let token = tokens[item.id] ?? 0
        if medium.isSerial { running[medium] = item.id }
        beginWork(item.id)
        jobs[item.id] = Task { [weak self] in
            await self?.run(item, medium: medium, token: token)
            self?.finished(item.id, medium: medium, token: token)
        }
    }

    private func finished(_ id: String, medium: DownloadMedium, token: Int) {
        if tokens[id] == token {
            jobs[id] = nil
            refreshes.remove(id)
            endWork(id)
        }
        version += 1
        guard medium.isSerial, running[medium] == id else { return }
        running[medium] = nil
        while let next = lanes[medium]?.first {
            lanes[medium]?.removeFirst()
            if let item = catalogItem(next), records[next]?.state == .queued { start(item, medium: medium); break }
        }
    }

    // MARK: The job

    private func run(_ item: MediaItem, medium: DownloadMedium, token: Int) async {
        guard write(item, token: token, .downloading, progress: 0, error: records[item.id]?.error) else { return }
        do {
            if let refusal = Self.refusal(item, medium: medium) { throw refusal }
            // Android's comic worker refuses a file its reader cannot open.
            if medium == .pages, item.primaryFile.flatMap(DownloadRules.pageFormat) == nil { throw DownloadFailure.unsupportedComic }
            let local: Set<String>
            if medium == .book {
                local = try await fetchBook(item, token: token)
            } else {
                let files = item.files.sorted { $0.order < $1.order }
                let total = max(files.reduce(0) { $0 + $1.size }, 1)
                try await fetch(files, of: item, medium: medium, token: token, base: 0, total: total)
                local = Set(files.map(\.id))
            }
            // Published only if the item is still in the verifying state and the catalog unchanged.
            guard write(item, token: token, .verifying, progress: 1), write(item, token: token, .cached, progress: 1) else {
                throw DownloadFailure.catalogChanged
            }
            let fm = FileManager.default
            for name in (try? fm.contentsOfDirectory(atPath: folder(for: item).path)) ?? [] where name.hasPrefix(".verified-") || name.hasSuffix(".part") {
                try? fm.removeItem(at: folder(for: item).appendingPathComponent(name))
            }
            fm.createFile(atPath: marker(for: item).path, contents: Data())
            records[item.id]?.local = local
            records[item.id]?.attempts = 0
            lastError = nil
            save()
            if !refreshes.contains(item.id) { onFinished(item, medium, nil) }
        } catch is CancellationError {
            // Cancel and Remove already wrote the state they wanted.
        } catch {
            fail(item, medium: medium, token: token, error)
        }
    }

    private func fail(_ item: MediaItem, medium: DownloadMedium, token: Int, _ error: any Error) {
        guard tokens[item.id] == token, records[item.id] != nil else { return }
        let failure = Self.failure(error, medium: medium)
        let attempts = (records[item.id]?.attempts ?? 0) + 1
        records[item.id]?.attempts = attempts
        let retry = failure.retries && attempts <= medium.maxRetries
        if refreshes.contains(item.id) {
            // A package refresh fails quietly: the book is still downloaded, with the package it had.
            guard write(item, token: token, retry ? .queued : .cached, progress: retry ? 0 : 1) else { return }
            if !retry {
                records[item.id]?.attempts = 0
                save()
                return
            }
        } else {
            // A comic that will retry goes back to queued with the message kept. The rest show the error first.
            guard write(item, token: token, retry && medium == .pages ? .queued : .error, progress: 0, error: String(failure.message.prefix(300))) else { return }
            lastError = failure.message
            guard retry else { return onFinished(item, medium, failure.message) }
        }
        let delay = retryDelay(attempts)
        records[item.id]?.retryPending = true
        records[item.id]?.retryAt = now().addingTimeInterval(Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18)
        save()
        scheduleRetry(item, medium: medium, token: token, after: delay)
    }

    private func scheduleRetry(_ item: MediaItem, medium: DownloadMedium, token: Int, after delay: Duration) {
        let refresh = refreshes.contains(item.id)
        retryTimers.insert(item.id)
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            self?.retryTimers.remove(item.id)
            guard let self, tokens[item.id] ?? 0 == token, let record = records[item.id], record.state == .error || record.state == .queued,
                  let current = catalogItem(item.id), DownloadRules.sameFiles(record.files, identities(current)) else { return }
            if refresh { refreshes.insert(item.id) }
            if medium.isSerial, running[medium] != nil {
                records[item.id]?.state = .queued
                lanes[medium, default: []].append(item.id)
            } else {
                start(current, medium: medium)
            }
        }
    }

    nonisolated static func failure(_ error: any Error, medium: DownloadMedium) -> DownloadFailure {
        if let failure = error as? DownloadFailure { return failure }
        if let transfer = error as? TransferError { return .transfer(transfer, medium: medium, name: "", expected: 0, received: 0) }
        if let api = error as? APIError {
            return DownloadFailure(message: api.localizedDescription, retries: api.statusCode.map { DownloadFailure.status($0).retries } ?? true)
        }
        if error is URLError || (error as NSError).domain == NSCocoaErrorDomain || (error as NSError).domain == NSPOSIXErrorDomain {
            return DownloadFailure(message: error.localizedDescription, retries: true)
        }
        return DownloadFailure(message: error.localizedDescription.isEmpty ? medium.defaultError : error.localizedDescription)
    }

    /// The bearer header, only for a URL on the configured server.
    nonisolated static func authorization(for url: URL, config: ServerConfig) -> [String: String]? {
        func origin(_ url: URL) -> String? {
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = url.host?.lowercased() else { return nil }
            return "\(scheme)://\(host):\(url.port ?? (scheme == "https" ? 443 : 80))"
        }
        guard let mine = origin(config.baseURL), origin(url) == mine else { return nil }
        return config.token.isEmpty ? [:] : ["Authorization": "Bearer \(config.token)"]
    }

    nonisolated private final class Throttle: @unchecked Sendable {
        private let lock = NSLock()
        private var last = Date.distantPast
        /// True at most every 300 ms, as Android writes progress.
        func pass() -> Bool {
            lock.withLock {
                guard Date().timeIntervalSince(last) >= 0.3 else { return false }
                last = Date()
                return true
            }
        }
    }

    private func reporter(_ item: MediaItem, token: Int, base: Int64, total: Int64) -> @Sendable (Int64) -> Void {
        let throttle = Throttle()
        return { [weak self] bytes in
            guard throttle.pass() else { return }
            Task { @MainActor in
                guard let self, self.tokens[item.id] == token, self.records[item.id]?.state == .downloading, !self.refreshes.contains(item.id) else { return }
                self.transfers[item.id] = min(Double(base + bytes) / Double(max(total, 1)), 1)
                self.estimates[item.id, default: DownloadEstimate()].update(bytes: base + bytes, total: total)
            }
        }
    }

    /// The transport as a job uses it: while it waits for bytes the job holds no background time,
    /// and it holds some again as soon as the bytes are here.
    nonisolated private struct JobTransport: FileTransport {
        let base: any FileTransport
        let waiting: @Sendable (Bool) async -> Void

        func fetch(_ request: TransferRequest, progress: @escaping @Sendable (Int64) -> Void) async throws {
            await waiting(true)
            do {
                try await base.fetch(request, progress: progress)
            } catch {
                await waiting(false)
                throw error
            }
            await waiting(false)
        }
    }

    private func jobTransport(_ item: MediaItem, token: Int) -> JobTransport {
        JobTransport(base: transport) { [weak self] waiting in
            await MainActor.run {
                guard let self, self.tokens[item.id] == token else { return }
                if waiting { self.endWork(item.id) } else { self.beginWork(item.id) }
            }
        }
    }

    /// Fetches one file into its partial file, with the failure in the words of the medium's Android worker.
    private func transfer(_ file: MediaFile, of item: MediaItem, medium: DownloadMedium, headers: [String: String],
                          through transport: any FileTransport, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let partial = partialURL(for: file, of: item)
        if medium == .game, let size = Self.size(partial), size > file.size {
            try? FileManager.default.removeItem(at: partial)
            throw DownloadFailure(message: "Partial download is larger than \(file.name); retry to start over", retries: true)
        }
        let request = TransferRequest(key: transferKey(file, of: item), url: file.contentUrl, headers: headers, size: file.size, partial: partial)
        do {
            try await transport.fetch(request, progress: progress)
        } catch let error as TransferError {
            throw DownloadFailure.transfer(error, medium: medium, name: file.name, expected: file.size, received: Self.size(partial) ?? 0)
        }
    }

    /// Checks a fetched file's size and SHA-256, and that an EPUB opens as one, as Android does
    /// before it publishes. A file that fails is deleted.
    private func verify(_ file: MediaFile, of item: MediaItem, medium: DownloadMedium) async throws {
        let partial = partialURL(for: file, of: item)
        do {
            let received = Self.size(partial) ?? 0
            guard received == file.size else { throw DownloadFailure.size(file.name, medium: medium, expected: file.size, received: received) }
            guard try await Self.digest(partial) == file.sha256.lowercased() else { throw DownloadFailure.hash(file.name, medium: medium) }
            if medium == .book, file.id == item.primaryFile?.id {
                do {
                    try await Self.checkEpub(partial)
                } catch let error as EpubError {
                    throw DownloadFailure(message: error.message)
                } catch {
                    throw DownloadFailure(message: "This file is not a readable EPUB")
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
    }

    @concurrent
    nonisolated private static func checkEpub(_ url: URL) async throws { _ = try EpubBook(url: url) }

    /// Fetches and verifies each file in order, then moves all of them into place. A file that is
    /// already here with the right bytes is not fetched again.
    private func fetch(_ files: [MediaFile], of item: MediaItem, medium: DownloadMedium, token: Int, base: Int64, total: Int64) async throws {
        guard let config = client()?.config else { throw APIError.notConfigured }
        let fm = FileManager.default
        try fm.createDirectory(at: folder(for: item), withIntermediateDirectories: true)
        var done = base
        var verified: [(MediaFile, URL)] = []
        var held: [String] = []
        defer { held.forEach(unlock) }
        let transport = jobTransport(item, token: token)
        for file in files {
            try Task.checkCancellation()
            // A reader that is fetching this file now finishes first.
            let key = transferKey(file, of: item)
            await lock(key)
            held.append(key)
            try Task.checkCancellation()
            let target = localURL(for: file, of: item), partial = partialURL(for: file, of: item)
            defer { done += file.size }
            if Self.size(target) == file.size, try await Self.digest(target) == file.sha256.lowercased() { continue }
            guard let headers = Self.authorization(for: file.contentUrl, config: config) else {
                throw DownloadFailure(message: medium == .book ? "Book URL does not match the configured authenticated server"
                                      : "Download URL does not match the configured server")
            }
            if medium == .pages, freeBytes() < file.size - min(Self.size(partial) ?? 0, file.size) { throw DownloadFailure.lowComicStorage }
            try await transfer(file, of: item, medium: medium, headers: headers, through: transport,
                               progress: reporter(item, token: token, base: done, total: total))
            guard write(item, token: token, .verifying, progress: min(Double(done + file.size) / Double(total), 1)) else { throw CancellationError() }
            try await verify(file, of: item, medium: medium)
            verified.append((file, partial))
            if file.id != files.last?.id, !write(item, token: token, .downloading, progress: min(Double(done + file.size) / Double(total), 1)) {
                throw CancellationError()
            }
        }
        guard tokens[item.id] == token else { throw CancellationError() }
        for (file, partial) in verified {
            let target = localURL(for: file, of: item)
            try? fm.removeItem(at: target)
            try fm.moveItem(at: partial, to: target)
        }
    }

    /// A book: the EPUB with Android's checks, then the narration package when the item has one.
    private func fetchBook(_ item: MediaItem, token: Int) async throws -> Set<String> {
        guard let epub = item.primaryFile, epub.name.lowercased().hasSuffix(".epub") else {
            throw DownloadFailure(message: "This book has no supported EPUB file")
        }
        guard NarrationPackages.validHash(epub.sha256) else { throw DownloadFailure(message: "Book checksum is unavailable") }
        guard (1...(256 << 20)).contains(epub.size) else { throw DownloadFailure(message: "EPUB exceeds the 256 MB reader limit") }
        guard let client = client() else { throw APIError.notConfigured }
        let narrationFile = item.files.first { $0.role == "narration" }
        var prepared: PreparedNarrationPackage?
        if let narrationFile {
            let package = try await NarrationPackages.prepare(itemID: item.id, sourceSha256: epub.sha256, client: client)
            guard package.narration.audio.sha256.lowercased() == narrationFile.sha256.lowercased(), package.narration.audio.size == narrationFile.size else {
                throw DownloadFailure(message: "Listening metadata does not match the catalog revision")
            }
            prepared = package
        }
        let total = epub.size + (prepared?.downloadBytes ?? 0)
        try await fetch([epub], of: item, medium: .book, token: token, base: 0, total: total)
        var local: Set<String> = [epub.id]
        if let prepared, let narrationFile {
            guard write(item, token: token, .downloading, progress: Double(epub.size) / Double(max(total, 1))) else { throw CancellationError() }
            records[item.id]?.local.insert(epub.id)
            save()
            let config = client.config
            _ = try await NarrationPackages.download(prepared, itemFolder: folder(for: item), transport: jobTransport(item, token: token),
                                                     authorization: { Self.authorization(for: $0, config: config) }, freeBytes: freeBytes(),
                                                     progress: reporter(item, token: token, base: epub.size, total: total))
            local.insert(narrationFile.id)
            guard write(item, token: token, .verifying, progress: 1) else { throw CancellationError() }
        } else {
            try? FileManager.default.removeItem(at: NarrationPackages.root(in: folder(for: item)))
        }
        return local
    }

    /// The primary file for a reader that is opening the item, downloaded now if it is not here.
    /// The copy is kept: an EPUB opened once reads offline afterwards, as on Android. The item
    /// counts as downloaded only once every file it needs is local.
    func open(_ item: MediaItem, progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        guard let file = item.primaryFile else { throw DownloadFailure(message: "This item has no file to open") }
        let target = localURL(for: file, of: item)
        if isLocal(file, of: item) { return target }
        let medium = DownloadMedium(item) ?? .book
        if let refusal = Self.refusal(item, medium: medium) { throw refusal }
        guard let config = client()?.config else { throw APIError.notConfigured }
        guard let headers = Self.authorization(for: file.contentUrl, config: config) else {
            throw DownloadFailure(message: medium == .book ? "Book URL does not match the configured authenticated server"
                                  : "Download URL does not match the configured server")
        }
        try FileManager.default.createDirectory(at: folder(for: item), withIntermediateDirectories: true)
        // The item's download job may be fetching this file. Then this call waits and uses its copy.
        let key = transferKey(file, of: item)
        await lock(key)
        defer { unlock(key) }
        var here = Self.size(target) == file.size
        if here { here = try await Self.digest(target) == file.sha256.lowercased() }
        if !here {
            let partial = partialURL(for: file, of: item)
            try await transfer(file, of: item, medium: medium, headers: headers, through: transport) { bytes in
                progress?(Double(bytes) / Double(max(file.size, 1)))
            }
            let finish = holdBackgroundTime("Open \(item.id)")
            defer { finish() }
            try await verify(file, of: item, medium: medium)
            guard let current = catalogItem(item.id), DownloadRules.sameFiles(identities(item), identities(current)) else {
                try? FileManager.default.removeItem(at: partial)
                throw DownloadFailure(message: "This book changed while downloading. Refresh the collection and reopen it.")
            }
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: partial, to: target)
        }
        var record = records[item.id].flatMap { DownloadRules.sameFiles($0.files, identities(item)) ? $0 : nil }
            ?? DownloadRecord(state: .remote, medium: DownloadMedium(item), files: identities(item), title: item.title)
        record.local.insert(file.id)
        records[item.id] = record
        if record.local.isSuperset(of: item.files.map(\.id)) { FileManager.default.createFile(atPath: marker(for: item).path, contents: Data()) }
        version += 1
        save()
        return target
    }

    nonisolated private static func size(_ url: URL) -> Int64? {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
    }

    @concurrent
    nonisolated private static func digest(_ url: URL) async throws -> String { try Downloads.sha256(of: url).1 }

    // MARK: What is on disk

    /// Item IDs with a verified copy on this device, including items no longer in the catalog.
    func downloadedIDs() -> [String] {
        _ = version
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.filter { folder in
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            return names.contains { $0.hasPrefix(".verified-") }
        }
        .map(\.lastPathComponent)
    }

    /// Items that are queued, running, failed or partly here, for the Downloads screen.
    func pendingIDs() -> [String] {
        _ = version
        return records.filter { $0.value.state.isActive || $0.value.state == .error }.map(\.key).sorted()
    }

    /// The title an item had when its download was asked for, for items that left the catalog.
    func title(itemID: String) -> String? { records[itemID]?.title }

    /// Bytes used by an item's folder, partial files included.
    func bytesOnDisk(itemID: String) -> Int64 {
        Self.bytes(in: folder(id: itemID))
    }

    /// Bytes used by every download.
    func totalBytes() -> Int64 {
        _ = version
        return Self.bytes(in: root)
    }

    nonisolated static func bytes(in folder: URL) -> Int64 {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        var total: Int64 = 0
        while let url = files?.nextObject() as? URL {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    // MARK: Batches

    func state(of items: [MediaItem]) -> State {
        let count = items.filter(isDownloaded).count
        return count == 0 ? .none : count == items.count ? .all : .some
    }

    /// An album's or a series' state from its items, as Android derives a shelf object's state.
    func downloadState(of items: [MediaItem]) -> DownloadState {
        DownloadRules.albumState(items.map(downloadState))
    }

    /// Byte-weighted progress of a set of items, 0 to 1.
    func progress(of items: [MediaItem]) -> Double {
        let total = items.reduce(Int64(0)) { $0 + $1.files.reduce(0) { $0 + $1.size } }
        guard total > 0 else { return 0 }
        let done = items.reduce(0.0) { sum, item in
            sum + Double(item.files.reduce(0) { $0 + $1.size }) * (isDownloaded(item) ? 1 : progress(item))
        }
        return done / Double(total)
    }

    func isTransferring(_ items: [MediaItem]) -> Bool {
        items.contains { records[$0.id]?.state.isActive == true && !isDownloaded($0) }
    }
}
