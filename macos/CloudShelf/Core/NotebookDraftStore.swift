import Foundation
import Observation

/// The local copy of one notebook page. One draft exists per page ever opened or drawn on.
nonisolated struct NotebookPageDraft: Codable, Hashable, Sendable {
    var notebookId: String
    var pageIndex: Int
    /// The full ink JSON, as it is sent to the server.
    var pageJson: String
    /// The server revision the draft is based on. 0 when the page never loaded from the server.
    var serverRevision: Int
    /// The ETag to send in `If-Match`. Empty when unknown.
    var serverEtag: String
    /// True while the draft holds ink the server has not accepted.
    var dirty: Bool
    /// Milliseconds since 1970. It always moves forward on a local save.
    var updatedAt: Int64

    var key: NotebookPageKey { NotebookPageKey(notebookId: notebookId, pageIndex: pageIndex) }
    var document: InkDocument { NotebookInkJSON.decode(pageJson) }
}

nonisolated struct NotebookPageKey: Codable, Hashable, Sendable {
    var notebookId: String
    var pageIndex: Int
}

/// What the editor shows beside the page. `offline` reads "Saved locally · Offline".
nonisolated enum NotebookSyncState: String, Sendable {
    case offline, saving, saved, conflict, error
}

/// The page to show after a store call, with its sync state and a message for the user, if any.
nonisolated struct NotebookPageState: Sendable {
    var document: InkDocument
    var syncState: NotebookSyncState
    var message: String?
}

/// Why a page could not be added. `message` is ready to show.
nonisolated struct NotebookAddPageError: LocalizedError, Equatable, Sendable {
    let message: String
    /// True when the request never reached the server.
    let offline: Bool
    var errorDescription: String? { message }
}

/// How a notebook request ended: 2xx, 412, another status, or no answer at all.
nonisolated enum NotebookAPIResult<Value: Sendable>: Sendable {
    case success(Value)
    case conflict(String)
    case httpError(Int, String)
    case networkError(String)
}

/// Ink JSON exactly as Android's `InkJson.encode` writes it, so a page saved by an Apple app is the
/// same text an Android device would send: keys in Android's order (`id`, `tool`, `color`, `width`,
/// `points`, then `x`, `y`, `pressure`), every number a 32-bit float widened to a double, and numbers
/// printed as `org.json` prints them. Two encodings of the same page compare equal as text.
nonisolated enum NotebookInkJSON {
    static func encode(_ document: InkDocument) -> String {
        var out = #"{"strokes":["#
        for (index, stroke) in document.strokes.enumerated() {
            if index > 0 { out += "," }
            out += #"{"id":"# + quoted(stroke.id) + #","tool":"# + quoted(stroke.tool) + #","color":"# + quoted(stroke.color)
            out += #","width":"# + number(stroke.width) + #","points":["#
            for (place, point) in stroke.points.enumerated() {
                if place > 0 { out += "," }
                out += #"{"x":"# + number(point.x) + #","y":"# + number(point.y)
                if let pressure = point.pressure { out += #","pressure":"# + number(pressure) }
                out += "}"
            }
            out += "]}"
        }
        return out + "]}"
    }

    /// An unreadable draft decodes as an empty page.
    static func decode(_ json: String) -> InkDocument {
        (try? JSONDecoder().decode(InkDocument.self, from: Data(json.utf8))) ?? InkDocument(strokes: [])
    }

    /// A number as Android writes it: through a `Float`, then as `JSONObject.numberToString` prints a
    /// double. A whole value has no fraction (`2`), others are Java's `Double.toString` (`1.5`,
    /// `12.399999618530273`, `1.0E-4`). A value that is not finite, which the server refuses, is 0.
    static func number(_ value: Double) -> String {
        let double = Double(Float(value))
        guard double.isFinite else { return "0" }
        if double == 0 { return double.sign == .minus ? "-0" : "0" }
        if double == double.rounded(), abs(double) < 9.0e18 { return String(Int64(double)) }
        let magnitude = abs(double), sign = double < 0 ? "-" : ""
        let text = "\(magnitude)"
        if magnitude >= 1e-3, magnitude < 1e7, !text.contains("e") { return sign + text }
        // Java's computerized scientific notation: one digit, a point, the rest, then E and the exponent.
        var digits = text, exponent = 0
        if let e = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            exponent = Int(text[text.index(after: e)...]) ?? 0
            digits = String(text[..<e])
        }
        let point = digits.firstIndex(of: ".").map { digits.distance(from: digits.startIndex, to: $0) } ?? digits.count
        var all = digits.replacingOccurrences(of: ".", with: "")
        let leading = all.prefix { $0 == "0" }.count
        all = String(all.dropFirst(leading))
        while all.count > 1, all.hasSuffix("0") { all.removeLast() }
        exponent += point - leading - 1
        return sign + "\(all.prefix(1)).\(all.count > 1 ? String(all.dropFirst()) : "0")E\(exponent)"
    }

    /// A string as `org.json` quotes it: `"`, `\` and `/` escaped, control characters as `\u00XX`.
    static func quoted(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "/": out += "\\/"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\u{0C}": out += "\\f"
            default:
                if scalar.value <= 0x1F { out += String(format: "\\u%04x", scalar.value) } else { out.unicodeScalars.append(scalar) }
            }
        }
        return out + "\""
    }
}

/// The notebook sync rules as pure functions, so tests can check them without a network.
nonisolated enum NotebookDraftRules {
    static let conflictMessage = "The server page changed. Retry local ink or reload the server page."
    static let unknownBaseMessage = "This draft was created before the server page could be loaded. Reload the server page, or explicitly retry local ink to replace it."

    /// The draft a local save writes: the new page, dirty, on the same server base, with a later `updatedAt`.
    static func localSave(current: NotebookPageDraft?, notebookID: String, pageIndex: Int, pageJson: String, now: Int64) -> NotebookPageDraft {
        NotebookPageDraft(notebookId: notebookID, pageIndex: pageIndex, pageJson: pageJson,
                          serverRevision: current?.serverRevision ?? 0, serverEtag: current?.serverEtag ?? "",
                          dirty: true, updatedAt: max(now, (current?.updatedAt ?? 0) + 1))
    }

    /// True when a draft changed while a request was in flight.
    static func changed(_ current: NotebookPageDraft?, since before: NotebookPageDraft?) -> Bool {
        current?.updatedAt != before?.updatedAt || current?.pageJson != before?.pageJson
    }

    enum OpenDecision: Equatable, Sendable {
        /// Replace the draft with the server page.
        case takeServer
        /// Keep the dirty draft: it has no known base.
        case unknownBaseConflict
        /// Keep the dirty draft: the server page moved on.
        case conflict
        /// Keep the dirty draft and send it now.
        case uploadLocal
    }

    /// The dirty rule on open: a fetch never replaces a dirty local page. `reloadDirty` (the user chose
    /// "Reload server") lets the server page win, unless the draft changed during the request.
    static func openDecision(current: NotebookPageDraft?, beforeRequest: NotebookPageDraft?, serverRevision: Int,
                             reloadDirty: Bool) -> OpenDecision {
        guard let current, current.dirty, !reloadDirty || changed(current, since: beforeRequest) else { return .takeServer }
        if current.serverRevision == 0 { return .unknownBaseConflict }
        return current.serverRevision == serverRevision ? .uploadLocal : .conflict
    }

    enum UploadDecision: Equatable, Sendable {
        case alreadySaved
        /// No request is sent for a draft without a known ETag and revision.
        case unknownBaseConflict
        case upload
    }

    static func uploadDecision(_ draft: NotebookPageDraft) -> UploadDecision {
        if !draft.dirty { return .alreadySaved }
        if draft.serverEtag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.serverRevision == 0 { return .unknownBaseConflict }
        return .upload
    }

    private struct ErrorBody: Decodable {
        struct Detail: Decodable { let error: String? }
        let data: Detail?
    }

    /// Sorts a request failure into Android's result types. A 412 is a conflict. Another status is an
    /// HTTP error with the server's `data.error` text. Anything else is a network error.
    static func failure<Value>(_ error: any Error) -> NotebookAPIResult<Value> {
        guard case APIError.status(let status, let body) = error else {
            let text = error.localizedDescription
            return .networkError(text.isEmpty ? "Could not reach CloudShelf" : text)
        }
        let detail = (try? JSONDecoder().decode(ErrorBody.self, from: Data(body.utf8)))?.data?.error ?? ""
        let message = detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "CloudShelf returned HTTP \(status)" : detail
        return status == 412 ? .conflict(message) : .httpError(status, message)
    }
}

/// Notebook page drafts on disk, as on Android. Every finished stroke, undo and clear is written to a
/// draft file at once, then sent with `If-Match`. Drawing works offline. A dirty draft is never
/// replaced by a fetch, and a 412 becomes a conflict the user settles by keeping one side whole.
///
/// The editor calls `openPage` when a page comes up, `saveCompletedDocument` after every change,
/// `retrySave` when the network returns, and `retryConflict` ("Retry local") or
/// `openPage(reloadDirty: true)` ("Reload server") on a conflict. Every call returns the page to show.
/// Network work for all pages runs one request at a time.
@Observable
final class NotebookDraftStore {
    /// The API client, or nil when no server is set.
    var client: () -> APIClient?
    /// One folder per notebook, one JSON file per page, and `dirty.json`.
    let directory: URL
    /// Pages whose draft holds ink the server has not accepted.
    private(set) var dirtyPages: Set<NotebookPageKey> = []
    private let clock: () -> Int64
    private let queue = StoreSerialQueue()

    nonisolated private struct RemotePage: Sendable {
        let revision: Int
        let etag: String
        let ink: InkDocument
    }

    nonisolated private struct AddedPage: Decodable, Sendable {
        let pageIndex: Int
        let revision: Int
    }

    init(directory: URL = ServerConfig.directory.appendingPathComponent("notebook-drafts", isDirectory: true),
         client: @escaping () -> APIClient? = { nil },
         clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.directory = directory
        self.client = client
        self.clock = clock
        if let data = try? Data(contentsOf: directory.appendingPathComponent("dirty.json")),
           let saved = try? JSONDecoder().decode([NotebookPageKey].self, from: data) {
            dirtyPages = Set(saved)
        }
    }

    // MARK: Drafts

    /// The draft on disk for a page, or nil when the page was never opened or drawn on.
    func draft(notebookID: String, pageIndex: Int) -> NotebookPageDraft? {
        guard let data = try? Data(contentsOf: fileURL(notebookID, pageIndex)) else { return nil }
        return try? JSONDecoder().decode(NotebookPageDraft.self, from: data)
    }

    func isDirty(notebookID: String, pageIndex: Int) -> Bool {
        dirtyPages.contains(NotebookPageKey(notebookId: notebookID, pageIndex: pageIndex))
    }

    /// Writes the page to its draft, dirty, keeping the draft's server revision and ETag. It does not
    /// touch the network and cannot be cancelled. `saveCompletedDocument` calls it first.
    @discardableResult
    func saveLocal(notebookID: String, pageIndex: Int, document: InkDocument) -> NotebookPageDraft {
        let draft = NotebookDraftRules.localSave(current: draft(notebookID: notebookID, pageIndex: pageIndex), notebookID: notebookID,
                                                 pageIndex: pageIndex, pageJson: NotebookInkJSON.encode(document), now: clock())
        put(draft)
        return draft
    }

    // MARK: Sync

    /// Fetches the page and applies the dirty rule. A clean or missing draft is replaced by the server
    /// page ("saved"). A dirty draft on the server's revision is sent now. A dirty draft on another
    /// revision, or with no known base, is a conflict and stays as it is. If the fetch fails, the draft
    /// (or an empty page) comes back as "offline", or "error" for an HTTP error other than 412.
    /// Pass `reloadDirty: true` for "Reload server".
    func openPage(notebookID: String, pageIndex: Int, reloadDirty: Bool = false) async -> NotebookPageState {
        await queue.run { await self.open(notebookID, pageIndex, reloadDirty: reloadDirty) }
    }

    /// Call after every finished stroke, undo and clear. The draft is on disk before the first
    /// suspension, and saves are sent in call order. A newer save made during the request stays dirty
    /// and comes back as "saving".
    func saveCompletedDocument(notebookID: String, pageIndex: Int, document: InkDocument) async -> NotebookPageState {
        saveLocal(notebookID: notebookID, pageIndex: pageIndex, document: document)
        return await queue.run { await self.syncDirty(notebookID, pageIndex) }
    }

    /// "Retry saving": sends the draft again with its stored ETag. It never rebases or overwrites.
    func retrySave(notebookID: String, pageIndex: Int) async -> NotebookPageState {
        await queue.run { await self.syncDirty(notebookID, pageIndex) }
    }

    /// "Retry local": fetches the latest revision and ETag, stores them on the draft, then writes the
    /// local ink over the server page. The server's strokes are lost: nothing is merged.
    func retryConflict(notebookID: String, pageIndex: Int) async -> NotebookPageState {
        await queue.run { await self.overwriteServer(notebookID, pageIndex) }
    }

    /// Sends every dirty draft again, for a reconnect or an app refresh. Pass a notebook ID to limit it
    /// to one notebook. Drafts in conflict stay in conflict.
    @discardableResult
    func retryDirtyDrafts(notebookID: String? = nil) async -> [NotebookPageKey: NotebookPageState] {
        var states: [NotebookPageKey: NotebookPageState] = [:]
        let keys = dirtyPages.filter { notebookID == nil || $0.notebookId == notebookID }
            .sorted { ($0.notebookId, $0.pageIndex) < ($1.notebookId, $1.pageIndex) }
        for key in keys {
            states[key] = await retrySave(notebookID: key.notebookId, pageIndex: key.pageIndex)
        }
        return states
    }

    /// Appends a blank page on the server and stores a clean, empty draft for it. Needs a connection.
    /// Returns the new page's index: open it next, which fills in its ETag.
    func addPage(notebookID: String) async -> Result<Int, NotebookAddPageError> {
        let result: NotebookAPIResult<AddedPage> = await request { client in
            let data = try await client.send("POST", "/api/v1/notebooks/\(StateRoute.segment(notebookID))/pages")
            return try JSONDecoder().decode(Envelope<AddedPage>.self, from: data).data
        }
        switch result {
        case .success(let added):
            put(NotebookPageDraft(notebookId: notebookID, pageIndex: added.pageIndex, pageJson: NotebookInkJSON.encode(InkDocument(strokes: [])),
                                  serverRevision: added.revision, serverEtag: "", dirty: false, updatedAt: clock()))
            return .success(added.pageIndex)
        case .conflict(let message), .httpError(_, let message):
            return .failure(NotebookAddPageError(message: message, offline: false))
        case .networkError(let message):
            return .failure(NotebookAddPageError(message: "A connection is required to add a page. \(message)", offline: true))
        }
    }

    // MARK: Steps (each runs inside the queue)

    private func open(_ notebookID: String, _ pageIndex: Int, reloadDirty: Bool) async -> NotebookPageState {
        let beforeRequest = draft(notebookID: notebookID, pageIndex: pageIndex)
        switch await fetchPage(notebookID, pageIndex) {
        case .success(let page):
            let current = draft(notebookID: notebookID, pageIndex: pageIndex)
            switch NotebookDraftRules.openDecision(current: current, beforeRequest: beforeRequest, serverRevision: page.revision, reloadDirty: reloadDirty) {
            case .takeServer:
                put(NotebookPageDraft(notebookId: notebookID, pageIndex: pageIndex, pageJson: NotebookInkJSON.encode(page.ink),
                                      serverRevision: page.revision, serverEtag: page.etag, dirty: false, updatedAt: clock()))
                return NotebookPageState(document: page.ink, syncState: .saved)
            case .unknownBaseConflict:
                return state(current, .conflict, NotebookDraftRules.unknownBaseMessage)
            case .conflict:
                return state(current, .conflict, NotebookDraftRules.conflictMessage)
            case .uploadLocal:
                return await syncDirty(notebookID, pageIndex)
            }
        case .conflict(let message), .networkError(let message):
            return state(draft(notebookID: notebookID, pageIndex: pageIndex), .offline, message)
        case .httpError(_, let message):
            return state(draft(notebookID: notebookID, pageIndex: pageIndex), .error, message)
        }
    }

    private func syncDirty(_ notebookID: String, _ pageIndex: Int) async -> NotebookPageState {
        guard let local = draft(notebookID: notebookID, pageIndex: pageIndex) else {
            return NotebookPageState(document: InkDocument(strokes: []), syncState: .error, message: "Draft is unavailable")
        }
        switch NotebookDraftRules.uploadDecision(local) {
        case .alreadySaved: return state(local, .saved, nil)
        case .unknownBaseConflict: return state(local, .conflict, NotebookDraftRules.unknownBaseMessage)
        case .upload: break
        }
        // The draft is read again after the request, so a stroke finished meanwhile is never replaced.
        let result = await savePage(notebookID, pageIndex, etag: local.serverEtag, pageJson: local.pageJson)
        let current = draft(notebookID: notebookID, pageIndex: pageIndex)
        switch result {
        case .success(let page):
            if var current, NotebookDraftRules.changed(current, since: local) {
                current.serverRevision = page.revision
                current.serverEtag = page.etag
                current.dirty = true
                put(current)
                return state(current, .saving, nil)
            }
            var saved = local
            saved.pageJson = NotebookInkJSON.encode(page.ink)
            saved.serverRevision = page.revision
            saved.serverEtag = page.etag
            saved.dirty = false
            saved.updatedAt = clock()
            put(saved)
            return NotebookPageState(document: page.ink, syncState: .saved)
        case .conflict:
            return state(current ?? local, .conflict, NotebookDraftRules.conflictMessage)
        case .httpError(_, let message):
            return state(current ?? local, .error, message)
        case .networkError(let message):
            return state(current ?? local, .offline, "Saved locally. \(message)")
        }
    }

    private func overwriteServer(_ notebookID: String, _ pageIndex: Int) async -> NotebookPageState {
        guard let local = draft(notebookID: notebookID, pageIndex: pageIndex) else {
            return NotebookPageState(document: InkDocument(strokes: []), syncState: .error, message: "Local draft is unavailable")
        }
        switch await fetchPage(notebookID, pageIndex) {
        case .success(let latest):
            var current = draft(notebookID: notebookID, pageIndex: pageIndex) ?? local
            current.serverRevision = latest.revision
            current.serverEtag = latest.etag
            put(current)
            return await syncDirty(notebookID, pageIndex)
        case .conflict(let message):
            return state(draft(notebookID: notebookID, pageIndex: pageIndex) ?? local, .conflict, message)
        case .httpError(_, let message):
            return state(draft(notebookID: notebookID, pageIndex: pageIndex) ?? local, .error, message)
        case .networkError(let message):
            return state(draft(notebookID: notebookID, pageIndex: pageIndex) ?? local, .offline, message)
        }
    }

    // MARK: Requests

    private func request<Value: Sendable>(_ work: (APIClient) async throws -> Value) async -> NotebookAPIResult<Value> {
        guard let client = client() else { return NotebookDraftRules.failure(APIError.notConfigured) }
        do { return .success(try await work(client)) } catch { return NotebookDraftRules.failure(error) }
    }

    private func pageURL(_ client: APIClient, _ notebookID: String, _ pageIndex: Int) -> URL {
        client.url("/api/v1/notebooks/\(StateRoute.segment(notebookID))/pages/\(pageIndex)")
    }

    private func fetchPage(_ notebookID: String, _ pageIndex: Int) async -> NotebookAPIResult<RemotePage> {
        await request { client in
            var request = client.jsonRequest(pageURL(client, notebookID, pageIndex))
            // A cached page must never stand in for the server's current revision.
            request.cachePolicy = .reloadIgnoringLocalCacheData
            return try Self.remotePage(await client.data(for: request))
        }
    }

    private func savePage(_ notebookID: String, _ pageIndex: Int, etag: String, pageJson: String) async -> NotebookAPIResult<RemotePage> {
        await request { client in
            var request = client.jsonRequest(pageURL(client, notebookID, pageIndex), method: "PUT")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(etag, forHTTPHeaderField: "If-Match")
            request.httpBody = Data(pageJson.utf8)
            return try Self.remotePage(await client.data(for: request))
        }
    }

    nonisolated private static func remotePage(_ response: (Data, HTTPURLResponse)) throws -> RemotePage {
        let page = try JSONDecoder().decode(Envelope<NotebookPage>.self, from: response.0).data
        return RemotePage(revision: page.revision, etag: response.1.value(forHTTPHeaderField: "ETag") ?? "", ink: page.ink)
    }

    // MARK: Helpers

    private func state(_ draft: NotebookPageDraft?, _ syncState: NotebookSyncState, _ message: String?) -> NotebookPageState {
        NotebookPageState(document: draft?.document ?? InkDocument(strokes: []), syncState: syncState, message: message)
    }

    private func fileURL(_ notebookID: String, _ pageIndex: Int) -> URL {
        directory.appendingPathComponent(Self.folderName(notebookID), isDirectory: true).appendingPathComponent("\(pageIndex).json")
    }

    /// A notebook ID as a safe folder name.
    nonisolated static func folderName(_ notebookID: String) -> String {
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        return notebookID.addingPercentEncoding(withAllowedCharacters: safe) ?? notebookID
    }

    private func put(_ draft: NotebookPageDraft) {
        let url = fileURL(draft.notebookId, draft.pageIndex)
        guard let data = try? JSONEncoder().encode(draft) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        let before = dirtyPages
        if draft.dirty { dirtyPages.insert(draft.key) } else { dirtyPages.remove(draft.key) }
        guard dirtyPages != before, let index = try? JSONEncoder().encode(Array(dirtyPages)) else { return }
        try? index.write(to: directory.appendingPathComponent("dirty.json"), options: .atomic)
    }
}
