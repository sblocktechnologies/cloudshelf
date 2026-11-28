import Foundation
import Observation

nonisolated enum AnnotationColor: String, Codable, CaseIterable, Identifiable, Sendable {
    case yellow, green, blue, pink, underline
    var id: String { rawValue }

    var label: String { rawValue.capitalized }
}

/// A highlight or note on a book, in the server's wire format. The anchor is an inclusive range of
/// word ordinals from the shared reader engine's tokenizer within one spine document (`chapterHref`,
/// the EPUB archive path) of one exact edition (`contentSha256`), so every device paints the same words.
nonisolated struct BookAnnotation: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let itemId: String
    let contentSha256: String
    let chapterHref: String
    let startToken: Int
    let endToken: Int
    let quote: String
    var color: AnnotationColor
    var note: String?
    var deviceId: String
    var createdAt: String?
    var updatedAt: String?
    var deletedAt: String?
    var revision: Int

    var isDeleted: Bool { deletedAt != nil }

    /// What a reader paints for one chapter.
    var paint: [String: Any] { ["id": id, "startToken": startToken, "endToken": endToken, "color": color.rawValue] }
}

/// Book annotations, offline first: every change lands in a local queue, is shown at once, and is
/// replayed through the revision-checked server route, like activity sessions.
@Observable
final class AnnotationStore {
    weak var app: AppModel?
    private(set) var annotations: [String: BookAnnotation] = [:]
    private var pending: Set<String> = []
    private var syncing = false
    var lastError: String?

    nonisolated private struct Saved: Codable {
        var annotations: [BookAnnotation]
        var pending: [String]
    }

    let fileURL: URL

    init(fileURL: URL = ServerConfig.directory.appendingPathComponent("annotations.json")) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            annotations = Dictionary(saved.annotations.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            pending = Set(saved.pending)
        }
    }

    /// Live annotations for a book, in reading order.
    func annotations(for itemID: String) -> [BookAnnotation] {
        annotations.values
            .filter { $0.itemId == itemID && !$0.isDeleted }
            .sorted { ($0.chapterHref, $0.startToken, $0.id) < ($1.chapterHref, $1.startToken, $1.id) }
    }

    @discardableResult
    func add(itemID: String, contentSha256: String, chapterHref: String, startToken: Int, endToken: Int,
             quote: String, color: AnnotationColor, note: String? = nil) -> BookAnnotation {
        let annotation = BookAnnotation(
            id: UUID().uuidString.lowercased(), itemId: itemID, contentSha256: contentSha256.lowercased(),
            chapterHref: chapterHref, startToken: startToken, endToken: endToken,
            quote: String(quote.prefix(4000)), color: color, note: note.flatMap { $0.isEmpty ? nil : String($0.prefix(10000)) },
            deviceId: ProgressSync.deviceID, revision: 0)
        commit(annotation)
        return annotation
    }

    func update(_ id: String, color: AnnotationColor? = nil, note: String? = nil) {
        guard var annotation = annotations[id], !annotation.isDeleted else { return }
        if let color { annotation.color = color }
        if let note { annotation.note = note.isEmpty ? nil : String(note.prefix(10000)) }
        annotation.deviceId = ProgressSync.deviceID
        commit(annotation)
    }

    func delete(_ id: String) {
        guard var annotation = annotations[id], !annotation.isDeleted else { return }
        annotation.deletedAt = ISO8601DateFormatter.fractional.string(from: Date())
        commit(annotation)
    }

    private func commit(_ annotation: BookAnnotation) {
        annotations[annotation.id] = annotation
        pending.insert(annotation.id)
        persist()
        Task { await sync(itemID: annotation.itemId) }
    }

    /// Pushes this book's queued changes, then takes the server's list for it (tombstones included).
    /// A 409 means another device changed the annotation: the server copy wins.
    func sync(itemID: String) async {
        guard let client = app?.client, !syncing else { return }
        syncing = true
        defer { syncing = false }
        for id in pending {
            guard let annotation = annotations[id], annotation.itemId == itemID else { continue }
            do {
                var request = client.request(client.url("/api/v1/books/\(itemID)/annotations/\(id)"), method: "PUT")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try Self.wireEncoder.encode(annotation)
                let (data, _) = try await client.data(for: request)
                annotations[id] = try JSONDecoder().decode(Envelope<BookAnnotation>.self, from: data).data
                pending.remove(id)
            } catch let error as APIError where error.statusCode == 409 || error.statusCode == 400 {
                pending.remove(id)
                lastError = error.localizedDescription
            } catch {
                lastError = error.localizedDescription
                break
            }
        }
        do {
            let remote: [BookAnnotation] = try await client.get("/api/v1/books/\(itemID)/annotations")
            for annotation in remote where !pending.contains(annotation.id) {
                annotations[annotation.id] = annotation
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        persist()
    }

    /// The server overwrites createdAt and updatedAt, so sending them back is harmless.
    static let wireEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private func persist() {
        let saved = Saved(annotations: Array(annotations.values), pending: Array(pending))
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
