import CoreGraphics
import Foundation

// The documents the page reader draws (`ComicDocument.kt` and its three kinds): a CBZ on the device,
// a CBZ streamed page by page, and a PDF on the device, whose pages are rasterised. The reader sees
// only this interface, so one screen, one gesture model and one cache serve all three.

nonisolated struct PageRevision: Equatable, Sendable {
    let itemID: String
    let sha256: String
    let manifestVersion: Int
}

nonisolated protocol PageDocument: AnyObject, Sendable {
    var revision: PageRevision { get }
    var pageCount: Int { get }
    /// Draws a page for a target size in pixels.
    func render(page: Int, targetWidth: Int, targetHeight: Int, look: PageLook) async throws -> PageBitmap
    /// Width over height of a page, when the document knows it without decoding the page.
    func pageAspect(_ index: Int) async -> CGFloat?
}

nonisolated enum PageFormat: Equatable, Sendable {
    case cbz, pdf

    /// Android's `ComicStorage.format`, from the primary file.
    static func of(_ file: MediaFile) -> PageFormat? {
        switch file.mediaType.lowercased() {
        case "application/vnd.comicbook+zip": return .cbz
        case "application/pdf": return .pdf
        case "application/octet-stream":
            let name = file.name.lowercased()
            return name.hasSuffix(".cbz") ? .cbz : name.hasSuffix(".pdf") ? .pdf : nil
        default: return nil
        }
    }


    static func isValidItemID(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 95 || $0 == 45 }
    }
}

// MARK: A CBZ on the device

/// What a CBZ on the device may hold before the reader refuses it (Android's `CbzLimits`).
nonisolated struct CbzLimits: Sendable {
    var maxEntries = 100_000
    var maxEntryNameBytes = 4_096
    var maxTotalEntryNameBytes = 16 << 20
    var maxPageBytes = 256 << 20
    var maxCompressionRatio = 1_000

    /// The archive's pages in the server's order, or the reason it is refused, in Android's words.
    func pages(of archive: ZipArchive) throws -> [String] {
        let directory = archive.directory
        if directory.count > maxEntries { throw PageDocumentError.corrupt("The CBZ contains too many entries.") }
        if let name = directory.duplicate { throw PageDocumentError.corrupt("The CBZ contains duplicate entry \(name).") }
        if directory.longestNameBytes > maxEntryNameBytes { throw PageDocumentError.corrupt("A CBZ entry name is too long.") }
        if directory.nameBytes > maxTotalEntryNameBytes { throw PageDocumentError.corrupt("The CBZ directory metadata is too large.") }
        let names = LocalComicArchives.pageNames(Array(archive.entries.keys))
        for name in names {
            guard let entry = archive.entries[name] else { continue }
            if entry.size < 0 || entry.size > maxPageBytes { throw PageDocumentError.corrupt("CBZ page \(name) is too large.") }
            if entry.compressedSize > 0, entry.size / entry.compressedSize > maxCompressionRatio {
                throw PageDocumentError.corrupt("CBZ page \(name) has an unsafe compression ratio.")
            }
        }
        guard !names.isEmpty else { throw PageDocumentError.corrupt("The CBZ contains no supported image pages.") }
        return names
    }
}

/// Reads pages straight from the downloaded archive, in the server's page order. Each page is
/// checked against the size and CRC-32 the archive records for it, as Android checks a page it unpacks.
nonisolated final class LocalCbzDocument: PageDocument {
    let revision: PageRevision
    private let archive: ZipArchive
    private let names: [String]
    private let renderer: PageRenderer

    init(revision: PageRevision, url: URL, renderer: PageRenderer, limits: CbzLimits = CbzLimits()) throws {
        self.revision = revision
        self.renderer = renderer
        do {
            archive = try ZipArchive(url: url)
        } catch {
            throw PageDocumentError.corrupt("The CBZ archive could not be opened.")
        }
        names = try limits.pages(of: archive)
    }

    /// One page's bytes, checked.
    func pageData(_ page: Int) throws -> Data {
        guard names.indices.contains(page) else { throw PageDocumentError.corrupt("Page \(page)") }
        do {
            return try archive.read(names[page], verify: true)
        } catch ZipArchive.ZipError.malformed {
            throw PageDocumentError.corrupt("CBZ page \(names[page]) failed CRC validation.")
        } catch {
            throw PageDocumentError.corrupt("CBZ page \(names[page]) could not be read.")
        }
    }

    var pageCount: Int { names.count }

    func render(page: Int, targetWidth: Int, targetHeight: Int, look: PageLook) async throws -> PageBitmap {
        let data = try pageData(page)
        return try await renderer.render(key: "\(revision.sha256):\(page)-\(data.count)", data: data, targetWidth: targetWidth, targetHeight: targetHeight, look: look)
    }

    func pageAspect(_ index: Int) async -> CGFloat? {
        guard names.indices.contains(index), let data = try? archive.read(names[index]) else { return nil }
        return PageRenderer.aspect(of: data)
    }
}

// MARK: A CBZ streamed from the server

/// Fetches one page per request (`RemoteCbzDocument.kt`). It asks first for a screen-sized JPEG and
/// falls back to the original, which must match the manifest's size and CRC-32. Both are kept in the
/// page cache on disk.
nonisolated final class RemoteCbzDocument: PageDocument {
    nonisolated struct Page: Equatable, Sendable {
        let info: StreamedPage
        let name: String
        let mediaType: String
        let url: URL
    }

    static let maxManifestBytes = 2 << 20
    static let maxPages = 100_000
    static let maxPageBytes: Int64 = 256 << 20
    static let requestDeadline: TimeInterval = 45
    static let derivedReserveBytes: Int64 = 4 << 20
    static let mediaTypes: Set<String> = ["image/jpeg", "image/png", "image/webp", "image/gif"]

    let revision: PageRevision
    let pages: [Page]
    private let client: APIClient
    private let store: MaterializedPageStore
    private let renderer: PageRenderer
    /// Longest edge to ask for when streaming, or nil for original pages.
    private let maxEdge: Int?
    private let gate = AsyncGate()

    init(revision: PageRevision, pages: [Page], client: APIClient, store: MaterializedPageStore, renderer: PageRenderer, maxEdge: Int?) {
        self.revision = revision
        self.pages = pages
        self.client = client
        self.store = store
        self.renderer = renderer
        self.maxEdge = maxEdge
    }

    var pageCount: Int { pages.count }

    /// Checks the manifest the way Android does. A manifest for another file means the catalog is stale.
    static func parseManifest(_ data: Data, expectedSha256: String, base: URL) throws -> (version: Int, pages: [Page]) {
        guard data.count <= maxManifestBytes else { throw PageDocumentError.remote("Remote manifest is too large") }
        guard let root = try? PageJSON.object(data), let sha = root["documentSha256"] as? String else {
            throw PageDocumentError.remote("Remote CBZ manifest could not be loaded")
        }
        guard sha.lowercased() == expectedSha256.lowercased() else { throw PageDocumentError.revisionChanged }
        guard let values = root["pages"] as? [[String: Any]], (1...maxPages).contains(values.count), PageJSON.int(root["pageCount"]) == values.count else {
            throw PageDocumentError.corrupt("Remote CBZ manifest has an invalid page count")
        }
        var pages: [Page] = []
        pages.reserveCapacity(values.count)
        for (index, value) in values.enumerated() {
            guard PageJSON.int(value["number"]) == index else { throw PageDocumentError.corrupt("Remote CBZ manifest indices are not contiguous") }
            guard let name = value["name"] as? String, name.utf8.count <= 4096 else { throw PageDocumentError.corrupt("Remote CBZ page name is too long") }
            guard let size = (value["size"] as? NSNumber)?.int64Value, (1...maxPageBytes).contains(size) else { throw PageDocumentError.corrupt("Remote CBZ page is too large") }
            guard let mediaType = value["mediaType"] as? String, mediaTypes.contains(mediaType) else { throw PageDocumentError.corrupt("Remote CBZ page type is unsupported") }
            guard let crc = (value["crc32"] as? NSNumber)?.uint32Value, let path = value["url"] as? String, let url = URL(string: path, relativeTo: base)?.absoluteURL else {
                throw PageDocumentError.remote("Remote CBZ manifest could not be loaded")
            }
            guard APIClient.sameOrigin(url, base) else { throw PageDocumentError.remote("Server returned a page URL from another origin") }
            pages.append(Page(info: StreamedPage(index: index, size: size, crc32: crc), name: name, mediaType: mediaType, url: url))
        }
        return (PageJSON.int(root["manifestVersion"]) ?? 1, pages)
    }

    static func open(itemID: String, expectedSha256: String, client: APIClient, renderer: PageRenderer, maxEdge: Int?,
                     cacheRoot: URL = MaterializedPageStore.defaultRoot) async throws -> RemoteCbzDocument {
        var request = client.jsonRequest(client.url("/api/v1/items/\(itemID)/pages"))
        request.timeoutInterval = requestDeadline
        let data: Data
        do {
            data = try await client.data(for: request).0
        } catch let error as APIError {
            throw PageDocumentError.remote("Manifest request failed with HTTP \(error.statusCode ?? 0)")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PageDocumentError.remote("Remote CBZ manifest could not be loaded")
        }
        let manifest = try parseManifest(data, expectedSha256: expectedSha256, base: client.config.baseURL)
        let store = try MaterializedPageStore(root: cacheRoot, revisionSha256: expectedSha256)
        return RemoteCbzDocument(revision: PageRevision(itemID: itemID, sha256: expectedSha256, manifestVersion: manifest.version),
                                 pages: manifest.pages, client: client, store: store, renderer: renderer, maxEdge: maxEdge)
    }

    func render(page index: Int, targetWidth: Int, targetHeight: Int, look: PageLook) async throws -> PageBitmap {
        guard pages.indices.contains(index) else { throw PageDocumentError.corrupt("Page \(index)") }
        let page = pages[index]
        // One request at a time, as on Android, so a prefetch never races the page being read.
        await gate.enter()
        let file: MaterializedFile
        do {
            if let derived = try await screenSized(page) {
                file = derived
            } else if let cached = store.acquire(page.info) {
                file = cached
            } else {
                file = try await download(page)
            }
        } catch {
            await gate.leave()
            throw error
        }
        await gate.leave()
        defer { file.close() }
        let data = try Data(contentsOf: file.url, options: .mappedIfSafe)
        return try await renderer.render(key: "\(revision.sha256):\(index)-\(page.info.crc32)", data: data, targetWidth: targetWidth, targetHeight: targetHeight, look: look)
    }

    func pageAspect(_ index: Int) async -> CGFloat? { nil }

    /// The page's address pinned to this file revision, so a changed file answers 409.
    func revisionURL(_ url: URL, maxEdge: Int? = nil) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
        var items = (components.queryItems ?? []).filter { $0.name != "documentSha256" } + [URLQueryItem(name: "documentSha256", value: revision.sha256)]
        if let maxEdge { items.append(URLQueryItem(name: "maxEdge", value: String(maxEdge))) }
        components.queryItems = items
        return components.url ?? url
    }

    private func fetch(_ url: URL, accept: String) async throws -> (Data, HTTPURLResponse) {
        var request = client.request(url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.timeoutInterval = Self.requestDeadline
        // The page cache on disk is the cache; the HTTP cache would keep a second copy.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            return try await client.data(for: request)
        } catch let error as APIError {
            if error.statusCode == 409 { throw PageDocumentError.revisionChanged }
            throw PageDocumentError.remote("Page request failed with HTTP \(error.statusCode ?? 0)")
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw PageDocumentError.remote("Remote page could not be loaded")
        }
    }

    private func download(_ page: Page) async throws -> MaterializedFile {
        let (data, response) = try await fetch(revisionURL(page.url), accept: page.mediaType)
        guard Self.contentType(response) == page.mediaType else { throw PageDocumentError.remote("Remote page MIME type did not match its manifest") }
        guard Int64(data.count) == page.info.size, PagePixels.crc32(data) == page.info.crc32 else {
            throw PageDocumentError.remote("Remote page failed size or CRC validation")
        }
        let temporary = store.temporary(page.info)
        do {
            try data.write(to: temporary.url)
        } catch {
            store.discard(temporary)
            throw PageDocumentError.remote("Remote page could not be loaded")
        }
        return try store.publish(page.info, temporary)
    }

    /// A screen-sized JPEG of the page, many times smaller than a scanned PNG. Nil whenever the
    /// server sends anything else, so the caller falls back to the verified original.
    private func screenSized(_ page: Page) async throws -> MaterializedFile? {
        guard let edge = maxEdge else { return nil }
        if let cached = store.acquireDerived(index: page.info.index, edge: edge) { return cached }
        do {
            let (data, response) = try await fetch(revisionURL(page.url, maxEdge: edge), accept: "image/jpeg")
            let etag = response.value(forHTTPHeaderField: "ETag") ?? ""
            guard Self.contentType(response) == "image/jpeg", etag.hasSuffix("-e\(edge)\""), Int64(data.count) <= Self.maxPageBytes else { return nil }
            let temporary = store.temporaryDerived(index: page.info.index, reserved: Self.derivedReserveBytes)
            do {
                try data.write(to: temporary.url)
            } catch {
                store.discard(temporary)
                return nil
            }
            return try? store.publishDerived(index: page.info.index, edge: edge, temporary)
        } catch PageDocumentError.revisionChanged {
            throw PageDocumentError.revisionChanged
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    private static func contentType(_ response: HTTPURLResponse) -> String? {
        response.value(forHTTPHeaderField: "Content-Type")?.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
    }
}

/// Lets one caller through at a time, in order.
actor AsyncGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func leave() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}

// MARK: A PDF on the device

/// Rasterises pages of the downloaded PDF onto white, one at a time (`PdfDocument.kt`).
nonisolated final class PdfPageDocument: PageDocument, @unchecked Sendable {
    let revision: PageRevision
    let pageCount: Int
    private let document: CGPDFDocument
    private let renderer: PageRenderer
    private let lock = NSLock()

    init(revision: PageRevision, url: URL, renderer: PageRenderer) throws {
        self.revision = revision
        self.renderer = renderer
        guard Self.hasHeader(url) else { throw PageDocumentError.corrupt("PDF header is missing or corrupt.") }
        guard let document = CGPDFDocument(url as CFURL) else {
            throw Self.hasTrailerEncryption(url) ? PageDocumentError.unsupported("Password-protected PDF is not supported.")
                : PageDocumentError.corrupt("PDF is corrupt or unsupported.")
        }
        // A PDF with only a copy restriction opens with the empty password and reads normally.
        if !document.isUnlocked && !document.unlockWithPassword("") {
            throw PageDocumentError.unsupported("Password-protected PDF is not supported.")
        }
        guard document.numberOfPages > 0 else { throw PageDocumentError.corrupt("PDF contains no pages.") }
        self.document = document
        pageCount = document.numberOfPages
    }

    /// The page's size as shown: its crop box, turned by its rotation.
    private func size(of page: CGPDFPage) -> CGSize {
        let box = page.getBoxRect(.cropBox)
        return page.rotationAngle % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
    }

    func render(page index: Int, targetWidth: Int, targetHeight: Int, look: PageLook) async throws -> PageBitmap {
        guard index >= 0, index < pageCount, let page = lock.withLock({ document.page(at: index + 1) }) else { throw PageDocumentError.corrupt("Page \(index)") }
        let size = size(of: page)
        guard size.width > 0, size.height > 0 else { throw PageDocumentError.corrupt("PDF is corrupt or unsupported.") }
        let fitted = PageRaster.fittedDimensions(sourceWidth: size.width, sourceHeight: size.height, targetWidth: targetWidth, targetHeight: targetHeight)
        let lock = lock
        return try await renderer.renderGenerated(key: "\(revision.sha256):pdf:\(index)", width: fitted.width, height: fitted.height, look: look) { context in
            lock.withLock {
                context.scaleBy(x: CGFloat(fitted.width) / size.width, y: CGFloat(fitted.height) / size.height)
                context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
                context.drawPDFPage(page)
            }
        }
    }

    func pageAspect(_ index: Int) async -> CGFloat? {
        guard index >= 0, index < pageCount, let page = lock.withLock({ document.page(at: index + 1) }) else { return nil }
        let size = size(of: page)
        return size.width > 0 && size.height > 0 ? size.width / size.height : nil
    }

    private static func hasHeader(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let prefix = try? handle.read(upToCount: 1024), prefix.count >= 5 else { return false }
        return prefix.range(of: Data("%PDF-".utf8)) != nil
    }

    /// A trailer that names an `/Encrypt` object, on a file that would not open.
    private static func hasTrailerEncryption(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url), let end = try? handle.seekToEnd() else { return false }
        defer { try? handle.close() }
        let sample = min(UInt64(128 * 1024), end)
        guard (try? handle.seek(toOffset: end - sample)) != nil, let data = try? handle.read(upToCount: Int(sample)) else { return false }
        let tail = String(decoding: data, as: Unicode.ASCII.self)
        guard let trailer = tail.range(of: "trailer", options: .backwards) else { return false }
        let rest = tail[trailer.upperBound...]
        let body = rest.range(of: "startxref").map { rest[..<$0.lowerBound] } ?? rest
        return body.range(of: "/Encrypt\\s+\\d+\\s+\\d+\\s+R", options: .regularExpression) != nil
    }
}
