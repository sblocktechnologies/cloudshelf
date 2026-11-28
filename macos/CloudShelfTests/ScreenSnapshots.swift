import AppKit
import Foundation
import PDFKit
import SwiftUI
import Testing
import WebKit
@testable import CloudShelf

/// Pictures of the new screens for review by eye, written when CLOUDSHELF_SNAPSHOT_DIR is set
/// (TEST_RUNNER_CLOUDSHELF_SNAPSHOT_DIR=/private/tmp/cloudshelf-mac on the xcodebuild line). Nothing is
/// shown on screen: SwiftUI is hosted in a window that is never ordered in, and WebKit pages are taken
/// with WKWebView's own snapshot.
@Suite(.serialized) struct ScreenSnapshots {
    static var directory: URL? {
        ProcessInfo.processInfo.environment["CLOUDSHELF_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    // MARK: Fixtures

    static func art(_ title: String, hue: Double, size: CGSize, subtitle: String = "") -> NSImage {
        NSImage(size: size, flipped: true) { rect in
            let top = NSColor(hue: hue, saturation: 0.55, brightness: 0.75, alpha: 1)
            let bottom = NSColor(hue: hue + 0.08, saturation: 0.7, brightness: 0.28, alpha: 1)
            NSGradient(starting: top, ending: bottom)?.draw(in: rect, angle: 90)
            NSColor(white: 1, alpha: 0.12).setFill()
            NSBezierPath(ovalIn: CGRect(x: rect.width * 0.18, y: rect.height * 0.28, width: rect.width * 0.64, height: rect.width * 0.64)).fill()
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            NSAttributedString(string: title, attributes: [
                .font: NSFont(name: "Georgia-Bold", size: rect.width * 0.1) ?? .boldSystemFont(ofSize: 40),
                .foregroundColor: NSColor.white, .paragraphStyle: style,
            ]).draw(in: CGRect(x: rect.width * 0.08, y: rect.height * 0.08, width: rect.width * 0.84, height: rect.height * 0.3))
            NSAttributedString(string: subtitle, attributes: [
                .font: NSFont.systemFont(ofSize: rect.width * 0.045, weight: .medium),
                .foregroundColor: NSColor(white: 1, alpha: 0.8), .paragraphStyle: style,
            ]).draw(in: CGRect(x: 0, y: rect.height * 0.86, width: rect.width, height: rect.height * 0.1))
            return true
        }
    }

    static func spineArt(_ title: String, hue: Double, size: CGSize) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            NSColor(hue: hue + 0.04, saturation: 0.6, brightness: 0.35, alpha: 1).setFill()
            rect.fill()
            guard let context = NSGraphicsContext.current?.cgContext else { return true }
            context.translateBy(x: rect.midX, y: rect.midY)
            context.rotate(by: -.pi / 2)
            let text = NSAttributedString(string: title, attributes: [
                .font: NSFont(name: "Georgia-Bold", size: rect.width * 0.42) ?? .boldSystemFont(ofSize: 20), .foregroundColor: NSColor.white])
            let bounds = text.size()
            text.draw(at: CGPoint(x: -bounds.width / 2, y: -bounds.height / 2))
            return true
        }
    }

    static func item(_ json: String) throws -> MediaItem {
        try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
    }

    static func file(_ id: String, _ name: String, size: Int64) -> String {
        """
        {"id":"\(id)","role":"primary","order":0,"relativePath":"\(name)","name":"\(name)","mediaType":"application/octet-stream",
         "size":\(size),"sha256":"\(String(repeating: "a", count: 64))","contentUrl":"https://fixture.test/files/\(id)"}
        """
    }

    static func url(_ name: String) -> URL { URL(string: "https://fixture.test/art/\(name).png")! }

    /// An app model holding only the fixture collections.
    static func model(_ items: [MediaItem], libraries: [Library]) -> AppModel {
        let app = AppModel(loadSaved: false)
        var catalogs: [String: LibraryCatalog] = [:]
        for library in libraries {
            catalogs[library.id] = LibraryCatalog(library: library, revision: "1", items: items.filter { $0.libraryId == library.id })
        }
        app.install(CatalogCache.Snapshot(libraries: libraries, catalogs: catalogs))
        return app
    }

    // MARK: Rendering

    /// Hosts a SwiftUI view in a window that is never shown and draws it, AppKit controls included.
    static func render<V: View>(_ view: V, size: CGSize, name: String) throws {
        guard let directory else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).environment(\.colorScheme, .dark))
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        for _ in 0..<6 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)); host.layoutSubtreeIfNeeded() }
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: directory.appendingPathComponent("\(name).png"))
        window.contentView = nil
    }

    // MARK: Details pages

    private static let books = Library(id: "books", name: "Books", type: .book)
    private static let games = Library(id: "games", name: "Games", type: .game)
    private static let music = Library(id: "music", name: "Music", type: .music)
    private static let video = Library(id: "video", name: "Movies", type: .anime)

    private static var stills: PackageStill {
        var still = PackageStill(size: CGSize(width: 700, height: 700))
        still.images = [
            url("book"): art("The Lighthouse Keeper", hue: 0.55, size: CGSize(width: 670, height: 1000), subtitle: "MARA ELLIS"),
            url("book-spine"): spineArt("The Lighthouse Keeper · Ellis", hue: 0.55, size: CGSize(width: 80, height: 1000)),
            url("game"): art("Skyward Drift", hue: 0.02, size: CGSize(width: 711, height: 1000), subtitle: "PlayStation 2"),
            url("game-spine"): spineArt("SKYWARD DRIFT", hue: 0.02, size: CGSize(width: 74, height: 1000)),
            url("album"): art("Night Garden", hue: 0.78, size: CGSize(width: 1000, height: 1000), subtitle: "The Quiet Hours"),
            url("album-spine"): spineArt("The Quiet Hours · Night Garden", hue: 0.78, size: CGSize(width: 40, height: 1000)),
            url("movie"): art("Harbour Lights", hue: 0.1, size: CGSize(width: 675, height: 1000), subtitle: "A FILM"),
            url("movie-spine"): spineArt("HARBOUR LIGHTS", hue: 0.1, size: CGSize(width: 90, height: 1000)),
        ]
        return still
    }

    private static func detail<V: View>(_ view: V, app: AppModel, name: String) throws {
        try render(NavigationStack { view }.environment(app).environment(\.packageStill, stills), size: CGSize(width: 1280, height: 820), name: name)
    }

    @Test func detailsPages() throws {
        guard Self.directory != nil else { return }
        let book = try Self.item("""
        {"id":"b1","libraryId":"books","type":"book","title":"The Lighthouse Keeper","files":[\(Self.file("b1f", "lighthouse.epub", size: 2_400_000))],
         "summary":"A keeper's last winter on a northern rock, told in the logbook he keeps for his daughter.",
         "description":"For thirty-one years Tom Hale has kept the light on Skerry Rock. In his last winter, with the station due to go automatic in spring, he begins a logbook for the daughter he has not seen since she was nine: the weather, the ships, the birds, and slowly the story of why he stayed. A quiet, generous novel about work, distance and what we owe the people we leave on the shore.",
         "assets":{"cover":["\(Self.url("book"))"],"spine":["\(Self.url("book-spine"))"]},
         "media":{"book":{"author":"Mara Ellis","publisher":"Harbour Press","published":"2021-03-04","language":"en","pageCount":342,"genres":["Fiction","Literary fiction","Fiction -- Sea stories"]}}}
        """)
        let sibling = try Self.item("""
        {"id":"b2","libraryId":"books","type":"book","title":"Salt Roads","files":[],"media":{"book":{"author":"Mara Ellis"}}}
        """)
        let app = Self.model([book, sibling], libraries: [Self.books])
        try Self.detail(ItemDetailView(item: book), app: app, name: "details-book")

        let game = try Self.item("""
        {"id":"g1","libraryId":"games","type":"game","title":"Skyward Drift","files":[\(Self.file("g1f", "skyward.chd", size: 3_100_000_000))],
         "summary":"Glide a paper plane through a drowned city.",
         "assets":{"cover":["\(Self.url("game"))"],"spine":["\(Self.url("game-spine"))"]},
         "media":{"game":{"platformId":"ps2","platformName":"PlayStation 2","language":"en","launch":{"type":"retroarch","suggestedCore":"pcsx2"}}}}
        """)
        try Self.detail(ItemDetailView(item: game), app: Self.model([game], libraries: [Self.games]), name: "details-game")

        let tracks = try (1...9).map { n in
            try Self.item("""
            {"id":"t\(n)","libraryId":"music","type":"music","title":"\(["Lanterns", "Moth Hour", "Fern", "Glasshouse", "Sleepwalk", "Dew Point", "Night Garden", "Owls", "First Light"][n - 1])",
             "files":[\(Self.file("t\(n)f", "\(n).flac", size: 31_000_000))],"assets":{"cover":["\(Self.url("album"))"],"spine":["\(Self.url("album-spine"))"]},
             "media":{"music":{"artist":"The Quiet Hours","albumArtist":"The Quiet Hours","artistId":"qh","album":"Night Garden","albumId":"ng",
               "trackNumber":\(n),"trackTotal":9,"year":2019,"durationSeconds":\(180 + n * 17),"codec":"flac","genres":["Ambient","Folk"]}}}
            """)
        }
        let musicApp = Self.model(tracks, libraries: [Self.music])
        let album = try #require(musicApp.albums(in: "music").first)
        try Self.detail(AlbumView(album: album), app: musicApp, name: "details-cd")

        let movie = try Self.item("""
        {"id":"m1","libraryId":"video","type":"anime","title":"Harbour Lights","files":[\(Self.file("m1f", "harbour-lights.mkv", size: 4_800_000_000))],
         "description":"A ferry pilot and a lighthouse painter cross paths over one summer in a small harbour town.",
         "assets":{"cover":["\(Self.url("movie"))"],"spine":["\(Self.url("movie-spine"))"]},
         "media":{"anime":{"kind":"movie","series":"Harbour Lights","seriesId":"hl","year":2018,"durationSeconds":6420,
           "videoStreams":[{"codec":"hevc","width":1920,"height":1080}],"audioStreams":[{"language":"en"},{"language":"ja"}]}}}
        """)
        let videoApp = Self.model([movie], libraries: [Self.video])
        let series = try #require(videoApp.seriesList(in: "video").first)
        try Self.detail(SeriesView(series: series), app: videoApp, name: "details-movie")

        // The object alone, turned to show its build.
        for (name, model) in [
            ("object-book", PackageModel(kind: .book(hardback: true), size: PhysicalSize.of(book), title: book.title,
                                         front: Self.stills.images[Self.url("book")], spine: Self.stills.images[Self.url("book-spine")])),
            ("object-game", PackageModel(kind: .keepCase(plastic: 0x102B56), size: PhysicalSize.of(game), title: game.title,
                                         front: Self.stills.images[Self.url("game")], spine: Self.stills.images[Self.url("game-spine")])),
            ("object-cd", PackageModel(kind: .jewelCase(tray: 0xBAC5CA), size: album.size, title: album.title,
                                       front: Self.stills.images[Self.url("album")], spine: Self.stills.images[Self.url("album-spine")])),
        ] {
            for (suffix, yaw) in [("front", PackageScene.restYaw), ("spine", 1.25)] {
                let image = try #require(PackageScene.snapshot(model, size: CGSize(width: 600, height: 600), yaw: yaw))
                let rep = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
                try rep.representation(using: .png, properties: [:])?.write(to: Self.directory!.appendingPathComponent("\(name)-\(suffix).png"))
            }
        }
    }

    // MARK: Readers

    private static let chapter: String = {
        let paragraph = "The keeper climbed the hundred and twelve steps each evening and lit the lamp before the sun touched the sea. "
        var html = "<html><body><h1>Chapter Three: The Lighthouse</h1>"
        for i in 0..<18 {
            let extra = i % 5 == 2 ? "From the gallery he could see the old lighthouse on the mainland, dark now for years. " : ""
            html += "<p>\(String(repeating: paragraph, count: 2))\(extra)Gulls wheeled over the rocks below.</p>"
        }
        return html + "</body></html>"
    }()

    /// Lays out a chapter with the Mac reader's own scripts and returns the page as a picture.
    private func readerPage(columns: Int, theme: ReaderTheme, query: String?, current: Int, size: CGSize) async throws -> (NSImage, pages: Int, page: Int) {
        let messages = LayoutMessages()
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.userContentController.addUserScript(ReaderEngine.userScript)
        let style = #"{"accent":"\#(theme.accentHex)","background":"\#(theme.pageHex)","columns":\#(columns),"fontScale":1,"text":"\#(theme.inkHex)","vertical":false}"#
        config.userContentController.addUserScript(EpubScripts.layout(styleJSON: style))
        config.userContentController.add(messages, contentWorld: .defaultClient, name: "reader")
        let harness = EngineHarness(configuration: config, size: size)
        await harness.load(html: Self.chapter)
        let ready = try #require(await messages.wait(for: "ready"))
        var page = 0
        if let query {
            let json = try #require(await ReaderEngine.callString("CloudShelfReader.search('\(query)', \(current), -1, 0.5, \(theme.searchColorsJSON))", in: harness.view))
            page = (try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Int])?["page"] ?? 0
            let seen = messages.reports.count
            _ = await ReaderEngine.call("CS.goTo(\(page))", in: harness.view)
            _ = await messages.wait(for: "page", after: seen)
        }
        try await Task.sleep(for: .milliseconds(150))
        let image = try await harness.view.takeSnapshot(configuration: nil)
        return (image, ready["pages"] as? Int ?? 1, page)
    }

    @Test func readers() async throws {
        guard Self.directory != nil else { return }
        let theme = ReaderTheme.paper
        // Search: a field and count in the toolbar, results beside the page, the current match marked.
        let search = ReaderSearch()
        search.query = "lighthouse"
        let texts = [ChapterText.parse("<body><h1>Chapter Two</h1><p>He wrote to her about the lighthouse at Skerry and the boat that brought the oil.</p></body>"),
                     ChapterText.parse(Self.chapter)]
        search.start(sections: 2) { section, needle, limit in
            let text = texts[section]
            let found = SearchText.occurrences(text.folded, needle)
            return found.prefix(limit).enumerated().map { ReaderSearchHit(section: section, occurrence: $0.offset, chapterMatches: found.count,
                                                                          offsetFraction: Double($0.element) / Double(text.folded.count),
                                                                          snippet: text.snippet(at: $0.element, length: needle.count)) }
        }
        for _ in 0..<50 where search.searching { try await Task.sleep(for: .milliseconds(20)) }
        search.current = 3
        let shot = try await readerPage(columns: 1, theme: theme, query: "lighthouse", current: 2, size: CGSize(width: 880, height: 700))
        try Self.render(ReaderShot(page: shot.0, theme: theme, search: search, label: "\(shot.page + 1) / 24", value: 11, last: 23,
                                   caption: "Chapter Three: The Lighthouse"),
                        size: CGSize(width: 1220, height: 790), name: "epub-search")

        // Pages: two pages share a wide window, numbered as a pair.
        let two = try await readerPage(columns: 2, theme: .night, query: nil, current: 0, size: CGSize(width: 1400, height: 760))
        try Self.render(ReaderShot(page: two.0, theme: .night, search: nil, label: "5–6 / 48", value: 2, last: 23,
                                   caption: "Chapter Three: The Lighthouse", menu: ["Theme: Night", "Layout: Book Default", "Pages: Auto  (Two here)"]),
                        size: CGSize(width: 1400, height: 850), name: "epub-pages-two")

        // The slider while dragged: it shows where it would land.
        try Self.render(VStack(spacing: 18) {
            ReaderPlaceBar(value: 10, last: 299, label: { "\($0 + 1) / 300" }, caption: { _ in "Chapter Three: The Lighthouse" }, onCommit: { _ in })
            ReaderPlaceBar(value: 10, last: 299, rightToLeft: true, offline: true, label: { "\($0 + 1) / 300" }, onCommit: { _ in })
        }.padding(30).background(theme.page), size: CGSize(width: 900, height: 200), name: "slider")

        // A picture opened from the page, then zoomed in around a point.
        let picture = Self.art("Skerry Rock", hue: 0.52, size: CGSize(width: 900, height: 600), subtitle: "Plate 4")
        try Self.render(ZoomedPictureShot(image: picture), size: CGSize(width: 1100, height: 760), name: "epub-picture-open")
        let zoom = ZoomScrollView(frame: CGRect(x: 0, y: 0, width: 1100, height: 760))
        let window = NSWindow(contentRect: zoom.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = zoom
        zoom.setImage(picture)
        zoom.layoutSubtreeIfNeeded()
        zoom.setMagnification(2.4, centeredAt: CGPoint(x: 550, y: 380))
        #expect(zoom.magnification > 2.3)
        let rep = try #require(zoom.bitmapImageRepForCachingDisplay(in: zoom.bounds))
        zoom.cacheDisplay(in: zoom.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: Self.directory!.appendingPathComponent("epub-picture-zoomed.png"))
        window.contentView = nil
    }

    @Test func darkThemePDFPage() throws {
        guard let directory = Self.directory else { return }
        let data = try TestPDF.make()
        let delegate = ThemedPDFDelegate()
        let document = try #require(PDFDocument(data: data))
        document.delegate = delegate
        let page = try #require(document.page(at: 0) as? ThemedPDFPage)
        var images: [NSImage] = []
        for theme in [nil, ReaderTheme.night, .midnight, .paper] {
            page.look = theme.flatMap(PDFPageLook.forBook)
            images.append(try #require(TestPDF.draw(page, scale: 1.5).flatMap(TestPDF.image)))
        }
        try Self.render(HStack(spacing: 16) {
            ForEach(Array(zip(["As printed", "Night", "Midnight", "Paper"], images)), id: \.0) { label, image in
                VStack { Image(nsImage: image).resizable().aspectRatio(contentMode: .fit); Text(label).foregroundStyle(.white) }
            }
        }.padding(20).background(Color.black), size: CGSize(width: 1500, height: 560), name: "pdf-dark-theme-photo")
        _ = directory
    }
}

/// A reader window drawn for review: a toolbar strip, the page with its bar, and the search results.
private struct ReaderShot: View {
    let page: NSImage
    let theme: ReaderTheme
    let search: ReaderSearch?
    let label: String
    let value: Int
    let last: Int
    let caption: String
    var menu: [String] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Circle().fill(.red.opacity(0.8)).frame(width: 12); Circle().fill(.yellow.opacity(0.8)).frame(width: 12); Circle().fill(.green.opacity(0.8)).frame(width: 12)
                Text("The Lighthouse Keeper").font(.headline).padding(.leading, 12)
                Spacer()
                Image(systemName: "list.bullet")
                if let search { ReaderSearchControls(search: search) { _ in } }
                Image(systemName: "highlighter"); Image(systemName: "eye"); Image(systemName: "textformat.size")
                if let search {
                    HStack { Image(systemName: "magnifyingglass"); Text(search.query); Spacer() }
                        .padding(.horizontal, 8).frame(width: 200, height: 24).background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(.horizontal, 14).frame(height: 44).background(.bar)
            HStack(spacing: 0) {
                ZStack(alignment: .bottom) {
                    theme.page
                    Image(nsImage: page).resizable().aspectRatio(contentMode: .fit).frame(maxHeight: .infinity, alignment: .top)
                    ReaderPlaceBar(value: value, last: last, offline: true, label: { _ in label }, caption: { _ in caption }, onCommit: { _ in })
                    if !menu.isEmpty {
                        VStack(alignment: .leading, spacing: 6) { ForEach(menu, id: \.self) { Text($0) } }
                            .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(12)
                    }
                }
                if let search {
                    Divider()
                    ReaderSearchResults(search: search, sectionTitle: { $0 == 0 ? "Chapter Two" : "Chapter Three: The Lighthouse" }, onSelect: { _ in })
                        .frame(width: 320)
                        .background(.background)
                }
            }
        }
    }
}

private struct ZoomedPictureShot: View {
    let image: NSImage

    var body: some View {
        ZStack {
            ReaderTheme.night.page
            VStack(alignment: .leading, spacing: 12) {
                ForEach(0..<14, id: \.self) { _ in Text("The keeper climbed the hundred and twelve steps each evening and lit the lamp.").foregroundStyle(ReaderTheme.night.ink) }
            }
            .padding(60)
            ZoomedPicture(image: image) {}
        }
    }
}
