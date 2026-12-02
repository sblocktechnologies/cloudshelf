import AVFoundation
import Foundation
import Network
import Testing
@testable import CloudShelf

private let shaA = String(repeating: "a", count: 64)
private let shaB = String(repeating: "b", count: 64)

private func suite() -> UserDefaults {
    let name = "ReaderParityFixTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

private func scratch() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("reader-fixes-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

/// The page reader's fixes that a rule can pin.
@Suite struct PageReaderFixTests {
    /// The kept page and zoom are for the one return after the system ended the app.
    @Test func theKeptPageCountsOnlyForARestoredReaderAndOnlyOnce() {
        let store = PageTransientStore(suite())
        let saved = PageTransientStore.Saved(page: 7, fraction: 0.25, scale: 2, panX: 0.1, panY: -0.2)
        store.write(saved, itemID: "comic", sha256: shaA)
        // A reader opened by hand, days later: the old page is not used, and it is gone.
        #expect(store.take(itemID: "comic", sha256: shaA, restoring: false) == nil)
        #expect(store.defaults.object(forKey: PageTransientStore.page) == nil)
        #expect(store.take(itemID: "comic", sha256: shaA, restoring: true) == nil)

        store.write(saved, itemID: "comic", sha256: shaA)
        #expect(store.take(itemID: "comic", sha256: shaA.uppercased(), restoring: true) == saved)
        // Consumed: a second open in the same run starts from the synced place.
        #expect(store.take(itemID: "comic", sha256: shaA, restoring: true) == nil)
    }

    @Test func theKeptPageIsForItsOwnFile() {
        let store = PageTransientStore(suite())
        store.write(.init(page: 3, fraction: 0), itemID: "comic", sha256: shaA)
        #expect(store.take(itemID: "other", sha256: shaA, restoring: true) == nil)
        store.write(.init(page: 3, fraction: 0), itemID: "comic", sha256: shaA)
        #expect(store.take(itemID: "comic", sha256: shaB, restoring: true) == nil)
        #expect(store.defaults.string(forKey: PageTransientStore.itemID) == nil)
    }


    @Test func aStillTouchInTheEdgeStripIsATap() {
        #expect(PageInteraction.edgeTouchIsTap(travelled: 0, slop: 10, pinched: false))
        #expect(PageInteraction.edgeTouchIsTap(travelled: 10, slop: 10, pinched: false))
        #expect(!PageInteraction.edgeTouchIsTap(travelled: 41, slop: 10, pinched: false))
        #expect(!PageInteraction.edgeTouchIsTap(travelled: 0, slop: 10, pinched: true))
        // The left zone starts at the edge of the screen.
        #expect(PageInteraction.screenSide(x: 2, width: 400) == -1)
    }

    @Test func thePageNumberNamesEveryPageOnScreen() {
        #expect(PageInteraction.pageNumberText(shown: [6], current: 6) == "7")
        #expect(PageInteraction.pageNumberText(shown: [6, 7], current: 6) == "7–8")
        // Scroll holds the page being read and its neighbours, in the order they were drawn.
        #expect(PageInteraction.pageNumberText(shown: [4, 3, 5], current: 4) == "4–6")
        #expect(PageInteraction.pageNumberText(shown: [], current: 2) == "3")
    }

    @Test func aLocalCopyOfTheWrongLengthIsNotRead() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.cbz")
        try Data(repeating: 1, count: 12).write(to: file)
        #expect(PageReaderModel.hasLength(file, 12))
        #expect(!PageReaderModel.hasLength(file, 13))
        #expect(!PageReaderModel.hasLength(folder.appendingPathComponent("missing"), 12))
    }

    @Test func textEditionOpensByTheServersWord() {
        func summary(edition: Bool) -> PageDocumentSummary {
            PageDocumentSummary(documentSha256: shaA, pageCount: 3, outline: [], hasText: true, hasTextEdition: edition)
        }
        #expect(PDFEditionRules.returnsToPages(summary(edition: false)))
        #expect(!PDFEditionRules.returnsToPages(summary(edition: true)))
        // With no summary at all a cached edition still opens offline.
        #expect(!PDFEditionRules.returnsToPages(nil))
        #expect(PDFEditionRules.summaryWait == .seconds(3))
        #expect(PDFEditionRules.loadingLines(cached: false) == .init(message: "Preparing the text view", detail: "Rebuilding this PDF's text for reading…"))
        #expect(PDFEditionRules.loadingLines(cached: true) == .init(message: "Returning to your book", detail: "Preparing your saved copy…"))
    }

    @Test func backOnANoteClosesAPanelThenTheBarThenTheNote() {
        #expect(PageNoteBack.step(panelOpen: true, barShown: true) == .closePanel)
        #expect(PageNoteBack.step(panelOpen: false, barShown: true) == .hideBar)
        #expect(PageNoteBack.step(panelOpen: false, barShown: false) == .leave)
    }
}

/// Android's `CbzLimits`, and the per-page check.
@Suite struct CbzLimitTests {
    private func archive(_ files: [ZipBytes.File]) throws -> ZipArchive { try ZipArchive(data: ZipBytes.make(files)) }
    private func page(_ name: String, _ bytes: Int = 4) -> ZipBytes.File { .init(name: name, data: Data(repeating: 9, count: bytes)) }

    private func refused(_ limits: CbzLimits, _ files: [ZipBytes.File]) throws -> String? {
        do {
            _ = try limits.pages(of: archive(files))
            return nil
        } catch let error as PageDocumentError {
            return error.errorDescription
        }
    }

    @Test func pagesComeInTheServersOrder() throws {
        let names = try CbzLimits().pages(of: archive([page("b.png"), page("A.jpg"), page("notes.txt"), page("a/c.webp")]))
        #expect(names == ["A.jpg", "a/c.webp", "b.png"])
    }

    @Test func theLimitsRefuseInAndroidsWords() throws {
        #expect(CbzLimits().maxEntries == 100_000 && CbzLimits().maxEntryNameBytes == 4_096 && CbzLimits().maxTotalEntryNameBytes == 16 * 1024 * 1024)
        #expect(CbzLimits().maxPageBytes == 256 * 1024 * 1024 && CbzLimits().maxCompressionRatio == 1_000)
        #expect(try refused(CbzLimits(maxEntries: 1), [page("a.png"), page("b.png")]) == "The CBZ contains too many entries.")
        #expect(try refused(CbzLimits(), [page("a.png"), page("a.png")]) == "The CBZ contains duplicate entry a.png.")
        #expect(try refused(CbzLimits(maxEntryNameBytes: 4), [page("a.png")]) == "A CBZ entry name is too long.")
        #expect(try refused(CbzLimits(maxTotalEntryNameBytes: 9), [page("a.png"), page("b.png")]) == "The CBZ directory metadata is too large.")
        #expect(try refused(CbzLimits(maxPageBytes: 3), [page("a.png")]) == "CBZ page a.png is too large.")
        #expect(try refused(CbzLimits(), [page("readme.txt")]) == "The CBZ contains no supported image pages.")
        // A file that is not a page may be as large as it likes.
        #expect(try refused(CbzLimits(maxPageBytes: 3), [page("a.png", 2), page("big.txt", 50)]) == nil)
    }

    @Test func aPageIsCheckedAgainstItsCRC() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let good = folder.appendingPathComponent("good.cbz"), bad = folder.appendingPathComponent("bad.cbz")
        try ZipBytes.make([page("1.png")]).write(to: good)
        try ZipBytes.make([.init(name: "1.png", data: Data(repeating: 9, count: 4), crc: 1)]).write(to: bad)
        let revision = PageRevision(itemID: "comic", sha256: shaA, manifestVersion: 1)
        #expect(try LocalCbzDocument(revision: revision, url: good, renderer: PageRenderer()).pageData(0) == Data(repeating: 9, count: 4))
        let document = try LocalCbzDocument(revision: revision, url: bad, renderer: PageRenderer())
        #expect(throws: PageDocumentError.corrupt("CBZ page 1.png failed CRC validation.")) { try document.pageData(0) }
    }
}

/// The text reader's fixes that a rule can pin.
@Suite struct BookReaderFixTests {

    @Test func aSideTapFollowsALinkUnderIt() {
        #expect(BookReaderModel.linkTarget(hitJSON: #"{"href":"cloudshelf-book://book/OEBPS/notes.xhtml#n1","annotation":""}"#) == "cloudshelf-book://book/OEBPS/notes.xhtml#n1")
        #expect(BookReaderModel.linkTarget(hitJSON: #"{"href":"","annotation":"abc"}"#) == nil)
        #expect(BookReaderModel.linkTarget(hitJSON: "") == nil)
        #expect(BookReaderModel.linkTarget(hitJSON: nil) == nil)
    }

    @Test func theRapidReaderComesBackAtItsSavedWord() {
        // Opened by hand: only when it was left on this very page.
        #expect(RsvpRestore.pendingIndex(savedChapter: 2, savedPage: 5, savedWord: 80, chapter: 2, page: 5, restoring: false) == 80)
        #expect(RsvpRestore.pendingIndex(savedChapter: 2, savedPage: 5, savedWord: 80, chapter: 2, page: 6, restoring: false) == nil)
        // Brought back by the system: the saved word of its chapter, whatever page reopened.
        #expect(RsvpRestore.pendingIndex(savedChapter: 2, savedPage: 5, savedWord: 80, chapter: 2, page: 6, restoring: true) == 80)
        #expect(RsvpRestore.pendingIndex(savedChapter: 2, savedPage: 5, savedWord: 80, chapter: 3, page: 5, restoring: true) == nil)
        #expect(RsvpRestore.pendingIndex(savedChapter: -1, savedPage: -1, savedWord: -1, chapter: 0, page: 0, restoring: true) == nil)
    }
}

/// Narration: the offline package and the stream.
@Suite struct NarrationFixTests {
    private func images(_ ids: [String]) -> IllustrationManifest {
        IllustrationManifest(sourceSha256: shaA, audioSha256: shaB, images: ids.enumerated().map { index, id in
            BookIllustration(id: id, sha256: shaA, timeMs: Int64(index) * 1000, chapterIndex: 0, alt: "a",
                             url: URL(string: "https://shelf.example/\(id)")!, mediaType: "image/jpeg", size: 10)
        }, version: 1, itemId: "book", audioDurationMs: 60_000, title: "Book")
    }

    @Test func aPackageIsRefreshedWhenTheServersPicturesDiffer() {
        #expect(BookNarrationPackages.needsRefresh(local: nil, remote: images(["a"])))
        #expect(BookNarrationPackages.needsRefresh(local: images(["a"]), remote: images(["a", "b"])))
        #expect(!BookNarrationPackages.needsRefresh(local: images(["a"]), remote: images(["a"])))
        // Nothing valid from the server: the package stays as it is.
        #expect(!BookNarrationPackages.needsRefresh(local: images(["a"]), remote: nil))
        #expect(!BookNarrationPackages.needsRefresh(local: nil, remote: nil))
    }

    @Test func aBookWithoutNarrationKeepsNoPackage() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let item = root.appendingPathComponent("book", isDirectory: true)
        let package = NarrationPackages.root(in: item).appendingPathComponent(shaA).appendingPathComponent(shaB)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: package.appendingPathComponent(NarrationPackages.audioFile))
        try Data([4]).write(to: item.appendingPathComponent("book.epub"))
        OfflineStore.removeNarrationPackage(itemID: "book", root: root)
        #expect(!FileManager.default.fileExists(atPath: NarrationPackages.root(in: item).path))
        // The book itself stays.
        #expect(FileManager.default.fileExists(atPath: item.appendingPathComponent("book.epub").path))
        // An id that is not one is never joined to a path.
        OfflineStore.removeNarrationPackage(itemID: "../book", root: root)
        #expect(FileManager.default.fileExists(atPath: item.path))
    }

    /// A package's audio is named `narration.audio`. The manifest's media type tells the system
    /// what it is. Nothing is played here.
    @Test func aPackagesAudioOpensByItsMediaType() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent(NarrationPackages.audioFile)
        // A tenth of a second of silence: 16-bit mono PCM at 8 kHz in a WAV container.
        let samples = 800, bytes = samples * 2
        var wav = Data("RIFF".utf8)
        func le32(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) } }
        func le16(_ value: Int) -> Data { withUnsafeBytes(of: UInt16(value).littleEndian) { Data($0) } }
        wav += le32(36 + bytes) + Data("WAVEfmt ".utf8) + le32(16) + le16(1) + le16(1) + le32(8000) + le32(16000) + le16(2) + le16(16)
        wav += Data("data".utf8) + le32(bytes) + Data(count: bytes)
        try wav.write(to: file)

        let asset = BookNarrationPlayer.localAsset(file, mediaType: "audio/wav")
        #expect(try await asset.load(.isPlayable))
        let seconds = try await asset.load(.duration).seconds
        #expect(abs(seconds - 0.1) < 0.02)
    }

    /// A streamed recording goes through the one stream loader: the player is given an address of
    /// the app's own, never the HTTP one, so every request is the app's and no redirect is followed.
    /// The loader's own rules are in `StreamLoaderTests`.
    @Test func aStreamedRecordingIsFetchedByTheStreamLoader() {
        let client = APIClient(config: ServerConfig(baseURL: URL(string: "https://shelf.example:8765")!, token: "secret"))
        let url = URL(string: "https://shelf.example:8765/api/v1/items/book/narration/audio")!
        let asset = StreamAsset.make(url, client: client, headers: BookNarrationPlayer.pinHeaders(for: url, audioSha256: shaA), mediaType: "audio/mpeg")
        #expect(asset.url.scheme == StreamLoader.schemePrefix + "https")
        #expect(StreamLoader.unwrap(asset.url) == url)
    }

    @Test func theRecordingsTypeComesFromTheAnswerElseTheCatalog() {
        #expect(StreamSession.contentType(mime: "audio/mpeg", pathExtension: nil, fallback: nil) == "public.mp3")
        #expect(StreamSession.contentType(mime: "application/octet-stream", pathExtension: "audio", fallback: "audio/mp4") != nil)
        #expect(StreamSession.contentType(mime: "text/html", pathExtension: nil, fallback: "audio/mp4") == nil)
    }
}
