import CryptoKit
import Foundation

/// One saved page with its pen notes, as Android's `BookNoteActivity` reads it from `note.json`.
/// The picture never changes after capture, so ink is kept as fractions of it.
nonisolated struct PageNote: Sendable, Equatable {
    let id: String
    /// The whole `note.json` object without its strokes. A save writes every field back, known or not.
    fileprivate(set) var header: Data
    let bookID: String
    /// Nil when the file has no title. The strip then shows nothing; the export name says "Book".
    let title: String?
    let chapter: Int
    let page: Int
    let zoom: Int
    /// Fixed pages (PDF and comic) carry their own label. Reflowed book pages have none.
    let label: String?
    /// The stored theme name the page was captured in.
    let theme: String
    /// What lay below the page in the reader, in device pixels. Nil in older and fixed-page notes.
    let footPx: Int?
    /// Strokes in draw order. Each point is a fraction (0 to 1) of the picture's width and height.
    var strokes: [[CGPoint]]
    let imageURL: URL

    /// The place shown in the foot band and the strip (`noteLabel`).
    var placeLabel: String { Self.placeLabel(label: label, chapter: chapter, page: page) }
    /// The row title in the Saved pages list (`loadSavedPages`).
    var listLabel: String { label ?? "Chapter \(chapter + 1) · Page \(page + 1) · \(zoom)% text" }
    /// "1 stroke", "2 strokes".
    var strokeCountLabel: String { Self.strokeCountLabel(strokes.count) }
    /// The suggested name for the exported PDF (`exportPdf`).
    var exportFileName: String { Self.exportFileName(title: title, hasLabel: label != nil, chapter: chapter, page: page) }
    /// The line under the exported page.
    var exportCaption: String { "Chapter \(chapter + 1) · Page \(page + 1) · CloudShelf notes" }

    static func placeLabel(label: String?, chapter: Int, page: Int) -> String {
        if let label, !label.isEmpty { return label }
        return "Chapter \(chapter + 1), page \(page + 1)"
    }

    static func strokeCountLabel(_ count: Int) -> String { "\(count) \(count == 1 ? "stroke" : "strokes")" }

    /// The title keeps only letters, digits, space, dot, underscore and hyphen, cut to 80 characters.
    static func exportFileName(title: String?, hasLabel: Bool, chapter: Int, page: Int) -> String {
        var kept = String.UnicodeScalarView()
        for scalar in (title ?? "Book").unicodeScalars where keepsInFileName(scalar) { kept.append(scalar) }
        let name = String(String(kept).prefix(80))
        let place = hasLabel ? "p\(page + 1)" : "ch\(chapter + 1)-p\(page + 1)"
        return "\(name) - \(place)-notes.pdf"
    }

    private static func keepsInFileName(_ scalar: Unicode.Scalar) -> Bool {
        if " ._-".unicodeScalars.contains(scalar) { return true }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }

    /// The foot band's height in points: what the reader had below the page, at least 24 pt so it can
    /// be tapped. Notes that do not record it get the reader's old fixed footer, 37 pt.
    static func footBand(footPx: Int?, scale: CGFloat) -> CGFloat {
        guard let footPx, footPx >= 0, scale > 0 else { return 37 }
        return max(CGFloat(footPx) / scale, 24)
    }
}

nonisolated struct PageNoteError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

/// Page note files and identity, the same layout and JSON as Android: `book-notes/{noteId}/page.png`
/// and `note.json`. Notes stay on the device.
nonisolated enum PageNoteStore {
    /// Tests point the store at a temporary folder.
    nonisolated(unsafe) static var rootOverride: URL?

    static var root: URL {
        rootOverride ?? ServerConfig.directory.appendingPathComponent("book-notes", isDirectory: true)
    }

    /// Ordered, process-wide writes. They outlive the note screen and never block pen input.
    static let writer = DispatchQueue(label: "com.sblock.cloudshelf.page-notes")

    /// hex(SHA-256("page-grid-v3|{layoutSignature}|{revision}|{chapter}|{pageIndex}|{noteSignature}|{viewWidth}|{viewHeight}" + "|pages2"? + "|nonumber"?))
    static func textNoteID(layoutSignature: String, revision: String, chapter: Int, pageIndex: Int, noteSignature: String,
                           viewWidth: Int, viewHeight: Int, twoPages: Bool, pageNumber: Bool) -> String {
        // Two-page screens and the page number change the picture, so they are part of what a note is of.
        sha256("page-grid-v3|\(layoutSignature)|\(revision)|\(chapter)|\(pageIndex)|\(noteSignature)|\(viewWidth)|\(viewHeight)"
            + (twoPages ? "|pages2" : "") + (pageNumber ? "" : "|nonumber"))
    }

    /// hex(SHA-256("fixed-page-v1|{documentSha256 lowercase}|{pageIndex}"))
    static func fixedNoteID(documentSha256: String, pageIndex: Int) -> String {
        sha256("fixed-page-v1|\(documentSha256.lowercased())|\(pageIndex)")
    }

    /// A note id is 64 lowercase hex digits. Anything else never reaches the file system.
    static func isValidID(_ id: String) -> Bool {
        id.utf8.count == 64 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    struct TextNote: Sendable {
        var bookID, title, revision: String
        var chapter, page, chapterPages, zoom: Int
        var theme, layout: String
        var lineHeightPercent, pageMarginPx: Int
        var fontFamily: String
        var width, height, footPx: Int
    }

    /// Creates the folder, writes `page.png` (only if missing, atomically, from `png()`), and
    /// `note.json` (only if missing). The picture is never retaken.
    static func prepareTextNote(id: String, note: TextNote, png: () throws -> Data) throws {
        try prepare(id: id, png: png, fields: [
            "schemaVersion": 2, "bookId": note.bookID, "title": note.title, "revision": note.revision,
            "chapter": note.chapter, "page": note.page, "chapterPages": note.chapterPages, "zoom": note.zoom,
            "theme": note.theme, "layout": note.layout, "lineHeightPercent": note.lineHeightPercent,
            "pageMarginPx": note.pageMarginPx, "fontFamily": note.fontFamily,
            "width": note.width, "height": note.height, "footPx": max(note.footPx, 0),
        ])
    }

    struct FixedNote: Sendable {
        var bookID, title, documentSha256: String
        var page, pageCount: Int
        var width, height: Int
    }

    static func prepareFixedNote(id: String, note: FixedNote, png: () throws -> Data) throws {
        // Fixed pages have no chapters; the label is what the note screen and its list show.
        try prepare(id: id, png: png, fields: [
            "schemaVersion": 2, "bookId": note.bookID, "title": note.title, "revision": note.documentSha256.lowercased(),
            "chapter": 0, "page": note.page, "chapterPages": note.pageCount, "label": "Page \(note.page + 1)",
            "theme": "eink", "layout": "fixed-page", "width": note.width, "height": note.height,
        ])
    }

    static func load(id: String) throws -> PageNote {
        guard isValidID(id) else { throw PageNoteError(message: "This is not a saved page.") }
        return try read(folder: root.appendingPathComponent(id, isDirectory: true))
    }

    /// The whole `note.json` rewritten atomically, with `updatedAt` set.
    static func save(_ note: PageNote) throws {
        guard isValidID(note.id) else { throw PageNoteError(message: "This is not a saved page.") }
        guard var object = try JSONSerialization.jsonObject(with: note.header) as? [String: Any] else {
            throw PageNoteError(message: "The saved page's details are damaged.")
        }
        object["strokes"] = note.strokes.map { stroke in stroke.map { [Double($0.x), Double($0.y)] } }
        object["updatedAt"] = timestamp()
        let data = try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
        try data.write(to: root.appendingPathComponent(note.id, isDirectory: true).appendingPathComponent("note.json"), options: .atomic)
    }

    /// This book's saved pages in book order.
    static func notes(forBook bookID: String) -> [PageNote] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { try? read(folder: $0) }
            .filter { $0.bookID == bookID }
            .sorted { ($0.chapter, $0.page, $0.id) < ($1.chapter, $1.page, $1.id) }
    }

    /// Queues a save behind the earlier ones. `onFailure` gets a readable message on the main actor.
    static func enqueueSave(_ note: PageNote, onFailure: @escaping @MainActor @Sendable (String) -> Void) {
        writer.async {
            do { try save(note) } catch {
                let text = message(error)
                Task { @MainActor in onFailure(text) }
            }
        }
    }

    /// Lists a book's saved pages on the writer queue, so the list sees every save queued before it.
    static func enqueueNotes(forBook bookID: String, done: @escaping @MainActor @Sendable ([PageNote]) -> Void) {
        writer.async {
            let found = notes(forBook: bookID)
            Task { @MainActor in done(found) }
        }
    }

    static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private static func prepare(id: String, png: () throws -> Data, fields: [String: Any]) throws {
        guard isValidID(id) else { throw PageNoteError(message: "This is not a saved page.") }
        let fm = FileManager.default
        let folder = root.appendingPathComponent(id, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let image = folder.appendingPathComponent("page.png")
        if !fm.fileExists(atPath: image.path) { try png().write(to: image, options: .atomic) }
        let file = folder.appendingPathComponent("note.json")
        if !fm.fileExists(atPath: file.path) {
            var object = fields
            object["createdAt"] = timestamp()
            object["strokes"] = [[[Double]]]()
            try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]).write(to: file, options: .atomic)
        }
    }

    private static func read(folder: URL) throws -> PageNote {
        let data = try Data(contentsOf: folder.appendingPathComponent("note.json"))
        guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PageNoteError(message: "The saved page's details are damaged.")
        }
        let strokes = (object.removeValue(forKey: "strokes") as? [Any] ?? []).map { stroke in
            (stroke as? [Any] ?? []).compactMap { point -> CGPoint? in
                guard let pair = point as? [NSNumber], pair.count >= 2 else { return nil }
                return CGPoint(x: pair[0].doubleValue, y: pair[1].doubleValue)
            }
        }
        func int(_ key: String) -> Int? { (object[key] as? NSNumber)?.intValue }
        return PageNote(
            id: folder.lastPathComponent,
            header: try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]),
            bookID: object["bookId"] as? String ?? "", title: object["title"] as? String,
            chapter: int("chapter") ?? 0, page: int("page") ?? 0, zoom: int("zoom") ?? 0,
            label: object["label"] as? String, theme: object["theme"] as? String ?? "",
            footPx: int("footPx"), strokes: strokes, imageURL: folder.appendingPathComponent("page.png"))
    }

    private static func timestamp() -> String {
        Date().formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    private static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
