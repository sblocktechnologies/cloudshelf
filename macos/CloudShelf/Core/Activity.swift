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
        case .anime: self = .watch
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

/// Server-synced activity history. New sessions land in a local queue first, so nothing is lost offline,
/// and the queue is replayed through the revision-checked PUT route.
@Observable
final class ActivityStore {
    weak var app: AppModel?
    private(set) var sessions: [ActivitySession] = []
    private var pending: Set<String> = []
    private var syncing = false

    let deviceId: String = {
        if let id = UserDefaults.standard.string(forKey: "activity.device") { return id }
        let id = "mac-" + UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: "activity.device")
        return id
    }()

    nonisolated private struct Saved: Codable {
        var sessions: [ActivitySession]
        var pending: [String]
    }

    private static var fileURL: URL { ServerConfig.directory.appendingPathComponent("activity.json") }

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

    init() {
        if let data = try? Data(contentsOf: Self.fileURL), let saved = try? Self.decoder.decode(Saved.self, from: data) {
            sessions = saved.sessions
            pending = Set(saved.pending)
        }
    }

    var visible: [ActivitySession] { sessions.filter { !$0.isDeleted } }

    /// Records a finished session. Sessions shorter than a minute are dropped, as on Android.
    func record(itemID: String, kind: ActivityKind, start: Date, end: Date, activeSeconds: Int) {
        guard activeSeconds >= 60, end > start, let item = app?.item(itemID) else { return }
        let span = Int(end.timeIntervalSince(start))
        let session = ActivitySession(
            id: UUID().uuidString.lowercased(), itemId: itemID, itemTitle: item.title,
            itemCoverUrl: item.cover?.absoluteString, kind: kind, startedAt: start, endedAt: end,
            timezoneOffsetMinutes: TimeZone.current.secondsFromGMT(for: start) / 60,
            activeSeconds: min(activeSeconds, 86_400, span + 60), source: "automatic",
            deviceId: deviceId, note: "", revision: 0, deletedAt: nil)
        upsert(session)
        pending.insert(session.id)
        persist()
        Task { await sync() }
    }

    func delete(_ session: ActivitySession) {
        var copy = session
        copy.deletedAt = Date()
        upsert(copy)
        pending.insert(copy.id)
        persist()
        Task { await sync() }
    }

    /// Pushes queued changes, then takes the server's full history (tombstones included).
    func sync() async {
        guard let client = app?.client, !syncing else { return }
        syncing = true
        defer { syncing = false }
        for id in pending {
            guard let session = sessions.first(where: { $0.id == id }) else { pending.remove(id); continue }
            do {
                var request = client.request(client.url("/api/v1/activity/sessions/\(id)"), method: "PUT")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try Self.encoder.encode(session)
                let (data, _) = try await client.data(for: request)
                upsert(try Self.decoder.decode(Envelope<ActivitySession>.self, from: data).data)
                pending.remove(id)
            } catch let error as APIError where error.statusCode == 409 || error.statusCode == 400 {
                // Another device changed it, or the server refused it. The server copy wins.
                pending.remove(id)
            } catch {
                break
            }
        }
        do {
            let data = try await client.data(client.url("/api/v1/activity/sessions"))
            let remote = try Self.decoder.decode(Envelope<[ActivitySession]>.self, from: data).data
            let local = sessions.filter { pending.contains($0.id) }
            var merged = Dictionary(remote.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for session in local { merged[session.id] = session }
            sessions = merged.values.sorted { $0.startedAt < $1.startedAt }
        } catch {}
        persist()
    }

    private func upsert(_ session: ActivitySession) {
        if let i = sessions.firstIndex(where: { $0.id == session.id }) { sessions[i] = session } else { sessions.append(session) }
    }

    private func persist() {
        guard let data = try? Self.encoder.encode(Saved(sessions: sessions, pending: Array(pending))) else { return }
        try? FileManager.default.createDirectory(at: ServerConfig.directory, withIntermediateDirectories: true)
        try? data.write(to: Self.fileURL, options: .atomic)
    }
}

extension ISO8601DateFormatter {
    nonisolated(unsafe) static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

/// Counts visible use in ten-minute interaction windows, so an open but abandoned reader adds nothing.
final class ActiveUseTracker {
    private let app: AppModel
    private let itemID: String
    private let kind: ActivityKind
    private let window: TimeInterval
    private var started: Date?
    private var segmentStart = Date()
    private var deadline = Date()
    private var accumulated: TimeInterval = 0

    init(app: AppModel, itemID: String, kind: ActivityKind, window: TimeInterval = 600) {
        self.app = app
        self.itemID = itemID
        self.kind = kind
        self.window = window
    }

    func start() {
        guard started == nil else { return }
        let now = Date()
        started = now
        segmentStart = now
        deadline = now.addingTimeInterval(window)
        accumulated = 0
    }

    func touch() {
        guard started != nil else { return }
        let now = Date()
        if now <= deadline {
            deadline = now.addingTimeInterval(window)
        } else {
            accumulated += max(deadline.timeIntervalSince(segmentStart), 0)
            segmentStart = now
            deadline = now.addingTimeInterval(window)
        }
    }

    func stop() {
        guard let started else { return }
        let now = Date()
        accumulated += max(min(now, deadline).timeIntervalSince(segmentStart), 0)
        self.started = nil
        app.activity.record(itemID: itemID, kind: kind, start: started, end: now, activeSeconds: Int(accumulated))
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
