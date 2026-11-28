import Synchronization
import SwiftUI
import AppKit
import Foundation
import Testing
@testable import CloudShelf

struct CatalogDecodingTests {
    @Test func decodesItemsWithMediaDetails() throws {
        let json = """
        {"apiVersion":"cloudshelf/v1","data":{"library":{"id":"comics","name":"Comics","type":"comic"},"revision":"r1","items":[
          {"id":"a","libraryId":"comics","type":"comic","title":"Vol 1","assets":{"cover":["https://x.test/c?artworkRevision=1"]},
           "files":[{"id":"a","role":"primary","order":0,"relativePath":"v1.cbz","name":"v1.cbz","mediaType":"application/vnd.comicbook+zip",
                     "size":10,"mtime":1,"sha256":"ab","etag":"\\"x\\"","contentUrl":"https://x.test/a"}],
           "media":{"comic":{"series":"S","number":1,"pageCount":3,"readingDirection":"right-to-left","genres":["a"]}},
           "package":{"format":"TANKOBON","widthMm":128,"heightMm":182,"depthMm":15,"material":"PAPER"}},
          {"id":"n","libraryId":"comics","type":"notebook","title":"N","assets":{},"files":[],
           "media":{"notebook":{"pageWidthMm":148,"pageHeightMm":210,"pageCount":40}}},
          {"id":"z","libraryId":"comics","type":"future-kind","title":"Z","files":[]}
        ]}}
        """
        let catalog = try JSONDecoder().decode(Envelope<LibraryCatalog>.self, from: Data(json.utf8)).data
        #expect(catalog.items.count == 3)
        let comic = catalog.items[0]
        #expect(comic.media?.comic?.isRightToLeft == true)
        #expect(comic.primaryFile?.name == "v1.cbz")
        #expect(abs(comic.aspectRatio - 128.0 / 182.0) < 0.0001)
        #expect(catalog.items[1].aspectRatio == 148.0 / 210.0)
        #expect(catalog.items[2].type == .unknown)
    }

    @Test func addedDatePrefersAddedAtAndFallsBackToModificationTime() throws {
        func item(_ extra: String) throws -> MediaItem {
            try JSONDecoder().decode(MediaItem.self, from: Data(#"{"id":"a","libraryId":"l","type":"book","title":"A","files":[]\#(extra)}"#.utf8))
        }
        #expect(try item(#","addedAt":"2026-10-23T05:00:00Z","mtime":5"#).addedDate == Date(timeIntervalSince1970: 1_792_731_600))
        #expect(try item(#","mtime":1700000000"#).addedDate == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(try item("").addedDate == nil)
    }

    @Test func recentlyAddedKeepsTheNewestOfEveryKind() {
        let ranked = (1...80).map { ("book", $0) } + [("music", 81), ("music", 82), ("anime", 83)]
        let kept = keepingNewestOfEachKind(ranked, kind: \.0, limit: 50, perKind: 5)
        #expect(kept.count == 50)
        #expect(kept.prefix(47).map(\.1) == Array(1...47))
        #expect(kept.suffix(3).map(\.1) == [81, 82, 83])
    }

    @Test func decodesVideoPlayback() throws {
        let json = """
        {"apiVersion":"cloudshelf/v1","data":{"itemId":"e","fileId":"e","fileSha256":"aa","directUrl":"https://x.test/d",
         "directMediaType":"video/x-matroska","directPlaySupported":false,"hlsAvailable":true,
         "hlsMasterUrl":"https://x.test/master.m3u8","hlsAppleMasterUrl":"https://x.test/apple/master.m3u8","audioStreams":[]}}
        """
        let playback = try JSONDecoder().decode(Envelope<VideoPlayback>.self, from: Data(json.utf8)).data
        #expect(playback.hlsMasterUrl?.lastPathComponent == "master.m3u8")
        #expect(playback.directPlaySupported == false)
        #expect(playback.hlsAppleMasterUrl?.path == "/apple/master.m3u8")
    }
}

struct ComicTests {
    @Test func screenSizedPagesAddOneMaxEdge() {
        let page = ComicPage(number: 3, name: "003.png", mediaType: "image/png", size: 10,
                             url: URL(string: "https://x.test/api/v1/items/a/pages/3?documentSha256=abc")!)
        let sized = page.screenSized(maxEdge: 2800).screenSized(maxEdge: 2800)
        #expect(sized.url.absoluteString == "https://x.test/api/v1/items/a/pages/3?documentSha256=abc&maxEdge=2800")
        #expect(sized.number == 3)
    }

    /// Facing pages pair from the first page, as on Android: 1 and 2, then 3 and 4.
    @Test func pagesPairFromTheFirst() {
        #expect(comicSpreads(pageCount: 0) == [])
        #expect(comicSpreads(pageCount: 1) == [[0]])
        #expect(comicSpreads(pageCount: 4) == [[0, 1], [2, 3]])
        #expect(comicSpreads(pageCount: 5) == [[0, 1], [2, 3], [4]])
        #expect(pageLabel([2, 3]) == "3–4")
        #expect(pageLabel([4]) == "5")
    }
}

struct EpubTests {
    @Test func resolvesRelativePaths() {
        #expect(EpubBook.resolve("../Text/ch%201.xhtml", against: "OEBPS/nav") == "OEBPS/Text/ch 1.xhtml")
        #expect(EpubBook.resolve("ch1.xhtml", against: "") == "ch1.xhtml")
        #expect(EpubBook.split("a/b.xhtml#frag") == ("a/b.xhtml", "frag"))
    }

    @Test func readsStoredAndDeflatedEntries() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let text = String(repeating: "CloudShelf ", count: 400)
        try Data("application/epub+zip".utf8).write(to: dir.appendingPathComponent("mimetype"))
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("META-INF"), withIntermediateDirectories: true)
        try Data("""
        <?xml version="1.0"?><container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
        <rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>
        """.utf8).write(to: dir.appendingPathComponent("META-INF/container.xml"))
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("OEBPS"), withIntermediateDirectories: true)
        try Data("""
        <?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
        <metadata><dc:language>ja</dc:language></metadata>
        <manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
        <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/></manifest>
        <spine page-progression-direction="rtl"><itemref idref="c1"/></spine></package>
        """.utf8).write(to: dir.appendingPathComponent("OEBPS/content.opf"))
        try Data("""
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body>
        <nav epub:type="toc"><ol><li><a href="ch1.xhtml#start">Chapter One</a></li></ol></nav></body></html>
        """.utf8).write(to: dir.appendingPathComponent("OEBPS/nav.xhtml"))
        try Data("<html><body><p>\(text)</p></body></html>".utf8).write(to: dir.appendingPathComponent("OEBPS/ch1.xhtml"))

        let zip = dir.appendingPathComponent("book.epub")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = dir
        process.arguments = ["-q", "-X", "-r", zip.path, "mimetype", "META-INF", "OEBPS"]
        try process.run()
        process.waitUntilExit()

        let book = try EpubBook(url: zip)
        #expect(book.spine == ["OEBPS/ch1.xhtml"])
        #expect(book.toc.first?.title == "Chapter One")
        #expect(book.toc.first?.fragment == "start")
        #expect(book.rightToLeft)
        #expect(book.prefersVertical)
        let chapter = String(decoding: try book.archive.read("OEBPS/ch1.xhtml"), as: UTF8.self)
        #expect(chapter.contains(text))
    }
}

struct GameTests {
    @Test func mapsAndroidCoreNames() {
        #expect(GameLauncher.macCoreName("snes9x_libretro_android.so") == "snes9x_libretro.dylib")
        #expect(GameLauncher.macCoreName("mgba_libretro.so") == "mgba_libretro.dylib")
        #expect(GameLauncher.macCoreName(nil) == nil)
    }
}

struct ProgressTests {
    @Test func locatorOmitsUnsetOptionalFields() throws {
        let data = try JSONEncoder().encode(SyncLocator(page: 2, fraction: 0.5))
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(object?["mode"] == nil)
        #expect(object?["audioPositionMs"] == nil)
        #expect(object?["page"] as? Int == 2)
    }
}

struct ShelfLayoutTests {
    let box = PhysicalSize(widthMm: 135, heightMm: 190, depthMm: 15)
    let cd = PhysicalSize(widthMm: 142, heightMm: 125, depthMm: 10.4)

    @Test func scaleFitsTallestEmphasizedObject() {
        let scale = ShelfLayout.pointsPerMm(availableHeight: 418, tallestMm: 190)
        #expect(abs(scale - 2.0) < 0.0001)
        #expect(ShelfLayout.pointsPerMm(availableHeight: 10, tallestMm: 190) == 0.6)
        #expect(ShelfLayout.pointsPerMm(availableHeight: 0, tallestMm: 190) == 1)
    }

    @Test func selectedSlotReservesEmphasizedCover() {
        let widths = ShelfLayout.slotWidths([box, cd, box], selected: 1, scale: 1)
        #expect(widths[0] == 15)
        #expect(abs(widths[1] - 142 * 1.1) < 0.0001)
        #expect(ShelfLayout.spineWidth(PhysicalSize(widthMm: 10, heightMm: 10, depthMm: 1), scale: 1) == ShelfLayout.minimumSpine)
    }

    @Test func centersSelectedSlotAndWindowsVisibleOnes() {
        let widths = [10.0, 100, 10, 10]
        let origins = ShelfLayout.origins(widths, gap: 2)
        #expect(origins == [0, 12, 114, 126])
        let offset = ShelfLayout.centeringOffset(index: 1, origins: origins, widths: widths, viewWidth: 200)
        #expect(offset == 100 - 62)
        #expect(ShelfLayout.visible(origins: origins, widths: widths, offset: -1000, viewWidth: 200, margin: 0).isEmpty)
        #expect(ShelfLayout.visible(origins: origins, widths: widths, offset: offset, viewWidth: 200, margin: 0) == [0, 1, 2, 3])
    }

    @Test func estimatesFollowAndroidFormats() throws {
        let json = """
        {"id":"g","libraryId":"games","type":"game","title":"G","files":[],"media":{"game":{"platformId":"gba"}}}
        """
        let item = try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
        let size = PhysicalSize.of(item)
        #expect(size.heightMm == 100)
        #expect(abs(size.widthMm - 159) < 0.0001)
        #expect(size.depthMm == 23)
        #expect(stableHue("王者の祭典") == stableHue("王者の祭典"))
    }
}

struct ActivityTests {
    private func session(_ start: Date, _ end: Date, active: Int, kind: ActivityKind = .read) -> ActivitySession {
        ActivitySession(id: UUID().uuidString, itemId: "i", itemTitle: "T", itemCoverUrl: nil, kind: kind,
                        startedAt: start, endedAt: end, timezoneOffsetMinutes: 0, activeSeconds: active,
                        source: "automatic", deviceId: "d", note: nil, revision: 0, deletedAt: nil)
    }

    @Test func splitsSessionsAcrossMidnight() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let midnight = calendar.date(from: DateComponents(year: 2026, month: 10, day: 22))!
        let s = session(midnight.addingTimeInterval(-1800), midnight.addingTimeInterval(1800), active: 3600)
        let before = DateInterval(start: midnight.addingTimeInterval(-86_400), end: midnight)
        let after = DateInterval(start: midnight, end: midnight.addingTimeInterval(86_400))
        #expect(ActivityAnalytics.seconds(of: s, in: before) == 1800)
        #expect(ActivityAnalytics.seconds(of: s, in: after) == 1800)
    }

    @Test func weekBarsCoverSevenDaysByKind() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let day = calendar.date(from: DateComponents(year: 2026, month: 10, day: 21, hour: 12))!
        let sessions = [session(day, day.addingTimeInterval(1200), active: 1200),
                        session(day, day.addingTimeInterval(600), active: 600, kind: .listen)]
        let bars = ActivityAnalytics.bars(sessions, period: .week, containing: day, calendar: calendar)
        #expect(bars.count == 2)
        #expect(bars.first { $0.kind == .read }?.seconds == 1200)
        #expect(bars.allSatisfy { calendar.isDate($0.start, inSameDayAs: day) })
    }

    @Test func sessionDatesRoundTripTheWireFormat() throws {
        let json = """
        {"id":"s","itemId":"i","itemTitle":"T","kind":"watch","startedAt":"2026-10-22T10:00:00.5Z",
         "endedAt":"2026-10-22T10:30:00Z","timezoneOffsetMinutes":-300,"activeSeconds":1800,"source":"automatic",
         "deviceId":"phone","note":"","createdAt":"x","updatedAt":"y","revision":3}
        """
        let s = try ActivityStore.decoder.decode(ActivitySession.self, from: Data(json.utf8))
        #expect(s.kind == .watch && s.revision == 3 && s.deletedAt == nil)
        let object = try JSONSerialization.jsonObject(with: ActivityStore.encoder.encode(s)) as? [String: Any]
        #expect(object?["startedAt"] as? String == "2026-10-22T10:00:00.500Z")
        #expect(object?["deletedAt"] == nil && object?["createdAt"] == nil)
    }
}

struct WidgetLinkTests {
    @Test func openLinksRoundTrip() {
        let url = WidgetSnapshot.openURL(for: "abc123")
        #expect(url.absoluteString == "cloudshelf://open/abc123")
        #expect(WidgetSnapshot.itemID(from: url) == "abc123")
        #expect(WidgetSnapshot.itemID(from: URL(string: "cloudshelf://library")!) == nil)
        #expect(WidgetSnapshot.itemID(from: URL(string: "https://open/abc")!) == nil)
    }
}

struct LoadingViewSnapshots {
    /// Writes PNGs of the loading states when CLOUDSHELF_SNAPSHOT_DIR is set, for review by eye.
    @Test func renderLoadingStates() throws {
        guard let dir = ProcessInfo.processInfo.environment["CLOUDSHELF_SNAPSHOT_DIR"] else { return }
        let states: [(String, LoadingView)] = [
            ("home", LoadingView(title: "Loading your library")),
            ("book", LoadingView(title: "Opening ノルウェイの森", detail: "Downloading the book", progress: 0.42)),
            ("video", LoadingView(title: "Preparing Episode 02", detail: "The first play of an episode can take a minute.")),
        ]
        for (name, view) in states {
            let renderer = ImageRenderer(content: view.frame(width: 900, height: 560).background(Theme.background).environment(\.colorScheme, .dark))
            renderer.scale = 2
            let image = try #require(renderer.nsImage)
            let tiff = try #require(image.tiffRepresentation)
            let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("loading-\(name).png"))
        }
    }
}

struct LiveDownloadTests {
    /// Downloads a real comic from the configured server when CLOUDSHELF_LIVE_DOWNLOAD_ITEM is set,
    /// checking that progress arrives, the main thread stays responsive, and the file verifies.
    @Test func downloadReportsProgressOffTheMainThread() async throws {
        guard let itemID = ProcessInfo.processInfo.environment["CLOUDSHELF_LIVE_DOWNLOAD_ITEM"],
              let config = ServerConfig.load() else { return }
        let client = APIClient(config: config)
        let item: MediaItem = try await client.get("/api/v1/items/\(itemID)")
        let file = try #require(item.primaryFile)
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: target) }
        let reports = Mutex<[Double]>([])
        var longestGap = 0.0
        var last = Date()
        let heartbeat = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                longestGap = max(longestGap, Date().timeIntervalSince(last))
                last = Date()
            }
        }
        try await Downloads.download(file, to: target, client: client) { value in reports.withLock { $0.append(value) } }
        heartbeat.cancel()
        let values = reports.withLock { $0 }
        #expect(values.count >= 20)
        #expect(values.last == 1)
        #expect(longestGap < 0.5)
        let size = try FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int64
        #expect(size == file.size)
        print("live download: \(values.count) progress reports, longest main-thread gap \(String(format: "%.3f", longestGap))s")
    }
}

struct DetailTextTests {
    @Test func htmlSummaryBecomesParagraphsWithEmphasis() {
        let text = summaryText("<p><i>Dracula</i> is one of the most famous\n   horror novels.</p>\n<p>Count Dracula &amp; his &#8220;brides&#x201D;&mdash;<b>no</b> spoilers.</p>")
        #expect(String(text.characters) == "Dracula is one of the most famous horror novels.\n\nCount Dracula & his “brides”—no spoilers.")
        let italic = text.runs.filter { $0.inlinePresentationIntent?.contains(.emphasized) == true }
        #expect(italic.map { String(text[$0.range].characters) } == ["Dracula"])
        let bold = text.runs.filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
        #expect(bold.map { String(text[$0.range].characters) } == ["no"])
    }

    @Test func plainSummaryIsUnchanged() {
        let plain = "Line one.\nLine two with 3 < 4."
        #expect(String(summaryText(plain).characters) == plain)
    }

    @Test func publishedTimestampShowsAsADate() {
        var style = Date.FormatStyle(date: .long, time: .omitted)
        style.timeZone = TimeZone(identifier: "UTC")!
        let expected = Date(timeIntervalSince1970: 1_400_976_000).formatted(style)  // 2014-05-25 UTC
        #expect(displayPublished("2014-05-25T00:00:00Z") == expected)
        #expect(displayPublished("2014-05-25") == expected)
        #expect(displayPublished("1897") == "1897")
        #expect(displayPublished("  ") == nil)
    }
}
