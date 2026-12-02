import Foundation
import Observation

nonisolated enum ActivityKind: String, Codable, CaseIterable, Sendable {
    case read, play, watch, listen, create

    init(from decoder: Decoder) throws {
        self = ActivityKind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .read
    }

    init(_ type: MediaType) {
        switch type {
        case .game: self = .play
        case .anime, .movie: self = .watch
        case .music: self = .listen
        case .notebook: self = .create
        default: self = .read
        }
    }

    var label: String {
        switch self {
        case .read: "Reading"
        case .play: "Playing"
        case .watch: "Watching"
        case .listen: "Listening"
        case .create: "Creating"
        }
    }
}

/// One activity session, in the same wire format Android uses.
nonisolated struct ActivitySession: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let itemId: String
    var itemTitle: String
    var itemCoverUrl: String?
    var kind: ActivityKind
    var startedAt: Date
    var endedAt: Date
    var timezoneOffsetMinutes: Int
    var activeSeconds: Int
    var source: String
    var deviceId: String
    var note: String?
    var revision: Int
    var deletedAt: Date?

    var isDeleted: Bool { deletedAt != nil }
}

/// Where a session came from, with Android's wire strings. An unknown value reads as `manual`.
nonisolated enum ActivitySource: String, Sendable {
    case automatic, manual, timer

    static func fromWire(_ value: String) -> ActivitySource { ActivitySource(rawValue: value) ?? .manual }
}

/// What a session must satisfy before it is stored (`ActivityRepository.add` and `update` on Android).
nonisolated enum ActivityLimits {
    static let minimumSeconds = 60
    static let maximumSeconds = 86_400
    static let maximumSpanMillis: Int64 = 7 * 24 * 60 * 60 * 1000
    static let maximumNote = 1000

    /// `checkSpan` is the seven-day limit, which Android applies to a new session and not to an edit.
    static func allows(start: Date, end: Date, activeSeconds: Int, note: String, checkSpan: Bool = true) -> Bool {
        let span = ActivityRules.millis(end) - ActivityRules.millis(start)
        guard span > 0, !checkSpan || span <= maximumSpanMillis else { return false }
        guard (minimumSeconds...maximumSeconds).contains(activeSeconds), Int64(activeSeconds) <= span / 1000 + 60 else { return false }
        return note.utf16.count <= maximumNote
    }
}

/// Server-synced activity history. Every add, edit and delete is written to disk first and queued, so
/// nothing is lost offline, and the queue is replayed through the revision-checked PUT route.
@Observable
final class ActivityStore {
    weak var app: AppModel?
    private(set) var sessions: [ActivitySession] = []
    /// IDs with a change the server has not accepted, oldest change first.
    private(set) var pending: [String] = []
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var syncAgain = false
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let clientOverride: (() -> APIClient?)?
    /// How long after a failed pass the queue is tried again while the app stays open.
    @ObservationIgnored var retryDelay: Duration = .seconds(15 * 60)

    /// Sent as `deviceId` in every session. Kept apart from the sync device ID, as on Android.
    let deviceId = Platform.deviceID(defaultsKey: "activity.device")

    nonisolated private struct Saved: Codable {
        var sessions: [ActivitySession]
        var pending: [String]
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(ISO8601DateFormatter.fractional.string(from: date))
        }
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = ISO8601DateFormatter.fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date \(text)"))
        }
        return d
    }()

    /// `fileURL` and `client` are for tests. The app uses `activity.json` in its data folder and its own client.
    init(fileURL: URL? = nil, client: (() -> APIClient?)? = nil) {
        self.fileURL = fileURL ?? ServerConfig.directory.appendingPathComponent("activity.json")
        clientOverride = client
        if let data = try? Data(contentsOf: self.fileURL), let saved = try? Self.decoder.decode(Saved.self, from: data) {
            sessions = saved.sessions
            var seen = Set<String>()
            pending = saved.pending.filter { seen.insert($0).inserted }
        }
    }

    var visible: [ActivitySession] { sessions.filter { !$0.isDeleted } }

    /// Records a finished session of a catalog item. Sessions shorter than a minute are dropped, as on
    /// Android, and so is an item the catalog does not hold: the title and cover are copied from it.
    @discardableResult
    func record(itemID: String, kind: ActivityKind, start: Date, end: Date, activeSeconds: Int,
                source: ActivitySource = .automatic) -> ActivitySession? {
        guard activeSeconds >= ActivityLimits.minimumSeconds, end > start, let item = app?.item(itemID) else { return nil }
        let span = Int((ActivityRules.millis(end) - ActivityRules.millis(start)) / 1000)
        return store(itemID: itemID, title: item.title, cover: item.cover?.absoluteString, kind: kind, start: start, end: end,
                     activeSeconds: min(activeSeconds, ActivityLimits.maximumSeconds, span + 60), source: source, note: "")
    }

    /// A session the player typed in ("Add time"). Returns nil when the limits refuse it.
    @discardableResult
    func add(item: MediaItem, start: Date, end: Date, activeSeconds: Int, source: ActivitySource = .manual, note: String = "") -> ActivitySession? {
        store(itemID: item.id, title: item.title, cover: item.cover?.absoluteString, kind: ActivityKind(item.type),
              start: start, end: end, activeSeconds: activeSeconds, source: source, note: note)
    }

    private func store(itemID: String, title: String, cover: String?, kind: ActivityKind, start: Date, end: Date,
                       activeSeconds: Int, source: ActivitySource, note: String) -> ActivitySession? {
        guard !itemID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              ActivityLimits.allows(start: start, end: end, activeSeconds: activeSeconds, note: note) else { return nil }
        let session = ActivitySession(
            id: UUID().uuidString.lowercased(), itemId: itemID, itemTitle: title, itemCoverUrl: cover, kind: kind,
            startedAt: start, endedAt: end, timezoneOffsetMinutes: TimeZone.current.secondsFromGMT(for: start) / 60,
            activeSeconds: activeSeconds, source: source.rawValue, deviceId: deviceId,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines), revision: 0, deletedAt: nil)
        change(session)
        return session
    }

    /// An edit keeps the session's ID, item, kind, source, device and revision, and works the zone offset out again.
    @discardableResult
    func update(_ session: ActivitySession, start: Date, end: Date, activeSeconds: Int, note: String) -> Bool {
        guard ActivityLimits.allows(start: start, end: end, activeSeconds: activeSeconds, note: note, checkSpan: false) else { return false }
        // The stored row carries the revision the server gave last, which the screen's copy may not.
        var copy = sessions.first { $0.id == session.id } ?? session
        copy.startedAt = start
        copy.endedAt = end
        copy.timezoneOffsetMinutes = TimeZone.current.secondsFromGMT(for: start) / 60
        copy.activeSeconds = activeSeconds
        copy.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        change(copy)
        return true
    }

    /// Writes a tombstone, which syncs like an edit and stays in the file.
    func delete(_ session: ActivitySession) {
        var copy = sessions.first { $0.id == session.id } ?? session
        copy.deletedAt = Date()
        change(copy)
    }

    private func change(_ session: ActivitySession) {
        upsert(session)
        pending.removeAll { $0 == session.id }
        pending.append(session.id)
        persist()
        Task { await sync() }
    }

    /// Pushes queued changes, oldest first, then takes the server's full history (tombstones included).
    ///
    /// Android's rule (`ActivityRepository.refresh`): any failure stops the pass where it is, and the
    /// row stays queued. That includes a 409 or a 400: the change is tried again on every pass, and the
    /// server's copy never replaces it. Passes never overlap; one asked for meanwhile runs right after.
    func sync() async {
        // `-activityLocal YES` keeps a run's sessions on the device, for UI tests that share a server.
        guard !Self.staysLocal, let client = clientOverride?() ?? app?.client else { return }
        if let running {
            syncAgain = true
            await running.value
            return
        }
        let task = Task {
            // A reader records its session as the app leaves the screen. The pass that uploads it
            // asks the system for time, where Android hands it to a background job.
            let finish = Platform.beginBackgroundWork("activity-sync")
            repeat {
                syncAgain = false
                let complete = await pass(client)
                persist()
                if complete { retry?.cancel(); retry = nil } else { scheduleRetry() }
            } while syncAgain
            running = nil
            finish()
        }
        running = task
        await task.value
    }

    private static let staysLocal = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["activityLocal"] as? String == "YES"

    private func pass(_ client: APIClient) async -> Bool {
        do {
            for id in pending {
                guard let session = sessions.first(where: { $0.id == id }) else { pending.removeAll { $0 == id }; continue }
                var request = client.jsonRequest(client.url("/api/v1/activity/sessions/\(APIClient.encodeSegment(id))"), method: "PUT")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try Self.encoder.encode(session)
                let (data, _) = try await client.data(for: request)
                let saved = try Self.decoder.decode(Envelope<ActivitySession>.self, from: data).data
                if let now = sessions.first(where: { $0.id == id }), now != session {
                    // Edited again while the request ran: the newer edit stays queued, on the new revision.
                    var newer = now
                    newer.revision = saved.revision
                    upsert(newer)
                } else {
                    upsert(saved)
                    pending.removeAll { $0 == id }
                }
            }
            let data = try await client.data(for: client.jsonRequest(client.url("/api/v1/activity/sessions"))).0
            let remote = try Self.decoder.decode(Envelope<[ActivitySession]>.self, from: data).data
            // The server's list is the truth for everything except changes it has not accepted.
            let local = sessions.filter { pending.contains($0.id) }
            var merged = Dictionary(remote.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for session in local { merged[session.id] = session }
            sessions = merged.values.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
            return true
        } catch {
            return false
        }
    }

    /// Android's sync job retries by itself. Here one later try is kept while the app stays open; every
    /// return to the app and every change also runs a pass.
    private func scheduleRetry() {
        guard retry == nil, !pending.isEmpty else { return }
        let delay = retryDelay
        retry = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.retry = nil
            await self.sync()
        }
    }

    private func upsert(_ session: ActivitySession) {
        if let i = sessions.firstIndex(where: { $0.id == session.id }) { sessions[i] = session } else { sessions.append(session) }
    }

    private func persist() {
        guard let data = try? Self.encoder.encode(Saved(sessions: sessions, pending: pending)) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}

extension ISO8601DateFormatter {
    nonisolated(unsafe) static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

/// Android's ten-minute interaction window (`ActiveUseTracker` in `ActivityTrackers.kt`), without
/// a clock of its own: time counts from the start and for ten minutes after each touch. A touch
/// after the window closed opens a new one, and the idle gap between them is not counted.
nonisolated struct ActiveUseWindow: Sendable {
    let window: TimeInterval
    private(set) var started: Date?
    private var segmentStart = Date.distantPast
    private var deadline = Date.distantPast
    private var accumulated: TimeInterval = 0

    init(window: TimeInterval = 600) { self.window = window }

    var isRunning: Bool { started != nil }

    mutating func start(at now: Date) {
        guard started == nil else { return }
        started = now
        segmentStart = now
        deadline = now.addingTimeInterval(window)
        accumulated = 0
    }

    mutating func touch(at now: Date) {
        guard started != nil else { return }
        if now <= deadline {
            deadline = now.addingTimeInterval(window)
        } else {
            accumulated += max(deadline.timeIntervalSince(segmentStart), 0)
            segmentStart = now
            deadline = now.addingTimeInterval(window)
        }
    }

    /// Ends the visible span. Returns when it began and its whole active seconds.
    mutating func stop(at now: Date) -> (start: Date, activeSeconds: Int)? {
        guard let started else { return nil }
        accumulated += max(min(now, deadline).timeIntervalSince(segmentStart), 0)
        self.started = nil
        return (started, Int(accumulated))
    }
}

/// Counts visible use in ten-minute interaction windows, so an open but abandoned reader adds nothing.
final class ActiveUseTracker {
    private let app: AppModel
    private let itemID: String
    private let kind: ActivityKind
    private var use: ActiveUseWindow

    init(app: AppModel, itemID: String, kind: ActivityKind, window: TimeInterval = 600) {
        self.app = app
        self.itemID = itemID
        self.kind = kind
        use = ActiveUseWindow(window: window)
    }

    /// The trackers that are counting. Android's `onUserInteraction` reaches its tracker on every
    /// touch, key and controller button; `interaction()` is that call for whichever reader is open.
    private static let live = NSHashTable<ActiveUseTracker>.weakObjects()

    /// Any touch on the screen, key or controller command. Extends the window of every running tracker.
    static func interaction() {
        for tracker in live.allObjects { tracker.touch() }
    }

    func start() {
        guard !itemID.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        use.start(at: Date())
        Self.live.add(self)
        Platform.watchInteractions { ActiveUseTracker.interaction() }
    }

    func touch() { use.touch(at: Date()) }

    func stop() {
        let now = Date()
        Self.live.remove(self)
        guard let ended = use.stop(at: now) else { return }
        app.activity.record(itemID: itemID, kind: kind, start: ended.start, end: now, activeSeconds: ended.activeSeconds)
    }
}

/// Turns exact playing intervals into sessions, one per item.
final class PlaybackTracker {
    private let kind: ActivityKind
    weak var app: AppModel?
    private var itemID: String?
    private var started = Date()

    init(kind: ActivityKind) { self.kind = kind }

    func playing(_ id: String?) {
        guard let id else { return stopped() }
        if itemID == id { return }
        stopped()
        itemID = id
        started = Date()
    }

    func stopped() {
        guard let id = itemID else { return }
        itemID = nil
        let now = Date()
        app?.activity.record(itemID: id, kind: kind, start: started, end: now, activeSeconds: Int(now.timeIntervalSince(started)))
    }
}
