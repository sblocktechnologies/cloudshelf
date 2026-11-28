import Foundation
import Testing
@testable import CloudShelf

struct TextLayerTests {
    static let json = """
    {"version":1,"documentSha256":"ABC","source":"x","generatedAt":"t","generator":{},"pageCount":1,
     "pages":[{"index":0,"width":500,"height":700,"boxes":[
       {"id":"a","bbox":[400,100,460,300],"vertical":true,"text":"来た","tokens":[
         {"surface":"来","reading":"き","base":"来る","pos":"動詞","unknown":false,"ruby":[{"text":"来","rt":"き"}],
          "gloss":{"headword":"来る","reading":"くる","glosses":["to come"]}},
         {"surface":"た","reading":"た","pos":"助動詞","gloss":null,"ruby":[{"text":"た"}]}]},
       {"id":"b","bbox":[410,320,450,420],"text":"ピカ","tokens":[{"surface":"ピカ","unknown":true}]},
       {"id":"c","bbox":[100,100,200,250],"text":"x","tokens":[{"surface":"x","gloss":{"glosses":["y"],"lexicon":true}}]},
       {"id":"d","bbox":[405,120,455,200],"text":"inner","tokens":[{"surface":"inner"}]}]}]}
    """

    private func page() throws -> TextLayerPage {
        try #require(try TextLayerStore.decode(Data(Self.json.utf8), sha: "abc").page(0))
    }

    @Test func decodesWithOptionalFields() throws {
        let page = try page()
        #expect(page.boxes.count == 4)
        let first = page.boxes[0]
        #expect(first.vertical && first.left == 400 && first.bottom == 300)
        #expect(first.tokens[0].gloss?.glosses == ["to come"] && first.tokens[0].isContent)
        #expect(first.tokens[1].gloss == nil && !first.tokens[1].isContent && first.tokens[1].base == "た")
        let pika = page.boxes[1].tokens[0]
        #expect(pika.unknown && pika.ruby.first?.text == "ピカ" && pika.reading == nil && pika.pos == "")
        #expect(page.boxes[2].tokens[0].gloss?.lexicon == true && page.boxes[2].tokens[0].gloss?.headword == nil)
        #expect(throws: (any Error).self) { try TextLayerStore.decode(Data(Self.json.utf8), sha: "other") }
        // The live route wraps the layer in the API envelope.
        let wrapped = "{\"apiVersion\":\"cloudshelf/v1\",\"data\":\(Self.json)}"
        #expect(try TextLayerStore.decode(Data(wrapped.utf8), sha: "abc").pages.count == 1)
    }

    @Test func hitTestPrefersSmallestBoxAndReadingOrderIsMangaOrder() throws {
        let page = try page()
        // (430, 150) lies inside both "a" and the smaller "d".
        #expect(page.hitTest(CGPoint(x: 430.0 / 500, y: 150.0 / 700)) == 3)
        #expect(page.hitTest(CGPoint(x: 430.0 / 500, y: 250.0 / 700)) == 0)
        #expect(page.hitTest(CGPoint(x: 0.02, y: 0.95)) == nil)
        // The right column top to bottom (a, d, b), then the left column (c).
        #expect(page.readingOrder == [0, 3, 1, 2])
        #expect(page.step(from: 1, by: 1) == 2)
        #expect(page.step(from: 0, by: -1) == nil)
    }

    @Test func mapsClicksThroughTheFittedAndZoomedPage() {
        // A 500x700 page fitted into a 1000x700 frame is drawn 500 wide, centred.
        let drawn = PageGeometry.fitted(CGSize(width: 500, height: 700), in: CGRect(x: 0, y: 0, width: 1000, height: 700))
        #expect(drawn == CGRect(x: 250, y: 0, width: 500, height: 700))
        #expect(PageGeometry.fractions(of: CGPoint(x: 100, y: 10), in: drawn) == nil)
        #expect(PageGeometry.fractions(of: CGPoint(x: 500, y: 350), in: drawn) == CGPoint(x: 0.5, y: 0.5))
        // At 2x zoom the reported frame doubles, and the same point still maps to the page centre.
        let zoomed = CGRect(x: -250, y: -350, width: 1000, height: 1400)
        #expect(PageGeometry.fractions(of: CGPoint(x: 250, y: 350), in: zoomed) == CGPoint(x: 0.5, y: 0.5))
    }

    @Test func boxRectsAndCardPlacement() throws {
        let page = try page()
        let rect = PageGeometry.rect(of: page.boxes[0], on: page, drawn: CGRect(x: 250, y: 0, width: 500, height: 700))
        #expect(rect == CGRect(x: 650, y: 100, width: 60, height: 200))
        let size = CGSize(width: 1200, height: 800)
        let right = TextLookupCard.origin(for: CGRect(x: 100, y: 100, width: 50, height: 80), in: size)
        #expect(right.x == 162)
        let left = TextLookupCard.origin(for: CGRect(x: 1000, y: 700, width: 50, height: 80), in: size)
        #expect(left.x + TextLookupCard.width <= 1000)
        #expect(left.y + TextLookupCard.maxHeight <= size.height)
    }
}

struct OfflineComicTests {
    @Test func pageOrderMatchesTheServer() {
        let names = ["b/10.PNG", "ComicInfo.xml", "a/", "a/2.jpg", "A/1.jpg", "a/1.jpg", "cover.webp", "notes.txt", "Z.gif"]
        // Lower-cased byte order; "A/1.jpg" and "a/1.jpg" tie and the raw names break it ("A" < "a").
        #expect(LocalComicArchives.pageNames(names) == ["A/1.jpg", "a/1.jpg", "a/2.jpg", "b/10.PNG", "cover.webp", "Z.gif"])
        #expect(LocalComicArchives.mediaType("x.y/page") == nil)
        #expect(LocalComicArchives.mediaType("p.JPEG") == "image/jpeg")
    }

    @Test func readsPagesFromALocalCBZ() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("pages"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for (name, body) in [("pages/002.png", "two"), ("pages/001.png", "one"), ("ComicInfo.xml", "<x/>")] {
            try Data(body.utf8).write(to: dir.appendingPathComponent(name))
        }
        let cbz = dir.appendingPathComponent("book.cbz")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = dir
        zip.arguments = ["-q", "-r", cbz.path, "pages", "ComicInfo.xml"]
        try zip.run()
        zip.waitUntilExit()
        let sha = String(repeating: "c", count: 64)
        let pages = try LocalComicArchives.shared.register(sha: sha, url: cbz)
        defer { LocalComicArchives.shared.close(sha: sha) }
        #expect(pages.map(\.name) == ["pages/001.png", "pages/002.png"])
        #expect(pages[1].url == LocalComicArchives.url(sha: sha, page: 1))
        #expect(String(decoding: try LocalComicArchives.shared.data(for: pages[1].url), as: UTF8.self) == "two")
    }
}

struct CatalogCacheTests {
    @Test func roundTripsLibrariesAndCatalogs() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let json = """
        {"library":{"id":"comics/x","name":"Comics","type":"comic"},"revision":"r1","items":[
          {"id":"a","libraryId":"comics/x","type":"comic","title":"Vol 1","assets":{"cover":["https://x.test/c"]},
           "files":[{"id":"a","role":"primary","order":0,"relativePath":"v1.cbz","name":"v1.cbz",
                     "mediaType":"application/vnd.comicbook+zip","size":10,"sha256":"ab","contentUrl":"https://x.test/a"}],
           "media":{"comic":{"pageCount":3,"readingDirection":"right-to-left"}}}]}
        """
        let catalog = try JSONDecoder().decode(LibraryCatalog.self, from: Data(json.utf8))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stale = dir.appendingPathComponent("library-old.json")
        try Data("{}".utf8).write(to: stale)
        try CatalogCache.save(.init(libraries: [catalog.library], catalogs: [catalog.library.id: catalog]), in: dir)
        let loaded = try #require(CatalogCache.load(from: dir))
        #expect(loaded.libraries.map(\.id) == ["comics/x"])
        let item = try #require(loaded.catalogs["comics/x"]?.items.first)
        #expect(item.title == "Vol 1")
        #expect(item.media?.comic?.isRightToLeft == true)
        #expect(item.cover?.absoluteString == "https://x.test/c")
        #expect(!FileManager.default.fileExists(atPath: stale.path))
    }

    @Test func offlinePackageHashFollowsTheFileSet() throws {
        func item(_ shas: [String]) throws -> MediaItem {
            let files = shas.enumerated().map { i, sha in
                "{\"id\":\"f\(i)\",\"role\":\"primary\",\"order\":\(i),\"relativePath\":\"p\",\"name\":\"n\(i)\",\"mediaType\":\"x\",\"size\":1,\"sha256\":\"\(sha)\",\"contentUrl\":\"https://x.test/\(i)\"}"
            }.joined(separator: ",")
            let json = "{\"id\":\"g\",\"libraryId\":\"games\",\"type\":\"game\",\"title\":\"G\",\"files\":[\(files)]}"
            return try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
        }
        #expect(OfflineStore.packageHash(try item(["a", "b"])) == OfflineStore.packageHash(try item(["a", "b"])))
        #expect(OfflineStore.packageHash(try item(["a", "b"])) != OfflineStore.packageHash(try item(["a", "c"])))
    }
}
