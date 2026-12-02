import CoreGraphics
import Foundation
import SwiftUI
import Testing
import WidgetKit
@testable import CloudShelf

/// Ports of Android's `RecentlyOpenedStoreTest`.
@Suite struct RecentlyOpenedRuleTests {
    @Test func newestItemMovesToFrontWithoutDuplicates() {
        let existing = [RecentlyOpenedItem(id: "a", title: "A", coverUrl: nil, openedAt: 10),
                        RecentlyOpenedItem(id: "b", title: "B", coverUrl: nil, openedAt: 9)]
        let result = RecentlyOpened.update(existing, opened: RecentlyOpenedItem(id: "b", title: "B again", coverUrl: "cover", openedAt: 11))
        #expect(result.map(\.id) == ["b", "a"])
        #expect(result.first?.title == "B again" && result.first?.coverUrl == "cover")
    }

    @Test func transientMissingArtworkDoesNotDiscardKnownCover() {
        let existing = [RecentlyOpenedItem(id: "a", title: "A", coverUrl: "cover", openedAt: 10)]
        let result = RecentlyOpened.update(existing, opened: RecentlyOpenedItem(id: "a", title: "A again", coverUrl: nil, openedAt: 11))
        #expect(result.count == 1 && result[0].coverUrl == "cover")
    }

    @Test func listKeepsOnlyFiftyNewestItems() {
        let result = (1...53).reduce([RecentlyOpenedItem]()) { current, number in
            RecentlyOpened.update(current, opened: RecentlyOpenedItem(id: "\(number)", title: "Item \(number)", coverUrl: nil, openedAt: Int64(number)))
        }
        #expect(result.count == 50)
        #expect(result.map(\.id) == (4...53).reversed().map(String.init))
        #expect(WidgetSnapshot.limit == 5 && WidgetSnapshot.tallLimit == 11)
    }

    @Test func serializedEntriesRoundTripAndMalformedDataIsSafe() {
        let items = [RecentlyOpenedItem(id: "one", title: "One", coverUrl: "https://example.test/one.jpg", openedAt: 2),
                     RecentlyOpenedItem(id: "two", title: "Two", coverUrl: nil, openedAt: 1)]
        #expect(RecentlyOpened.decode(RecentlyOpened.encode(items)) == items)
        #expect(RecentlyOpened.decode("not-json").isEmpty)
        #expect(RecentlyOpened.decode(RecentlyOpened.encode(items))[1].coverUrl == nil)
    }

    @Test func decodingSkipsBlankIDsNamesBlankTitlesAndDropsDuplicates() {
        let json = #"[{"id":" ","title":"x","openedAt":9},{"id":"a","title":"  ","openedAt":1},{"id":"b","title":"B","coverUrl":"","openedAt":5},{"id":"a","title":"again","openedAt":7}]"#
        let items = RecentlyOpened.decode(json)
        #expect(items == [RecentlyOpenedItem(id: "b", title: "B", coverUrl: nil, openedAt: 5),
                          RecentlyOpenedItem(id: "a", title: "CloudShelf item", coverUrl: nil, openedAt: 1)])
        #expect(RecentlyOpened.decode(nil).isEmpty)
    }

    @Test func theStoreKeepsTitlesAndCoversAndReadsTheOldFormat() throws {
        let name = "recent-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(["old": 100.0, "older": 50.0], forKey: "recentlyOpenedAt")
        let store = RecentStore(defaults: defaults)
        #expect(store.entries.map(\.id) == ["old", "older"] && store.entries[0].title == "CloudShelf item")
        #expect(store.opens.map(\.id) == ["old", "older"] && store.opens[0].at == Date(timeIntervalSince1970: 100))

        var redraws = 0
        store.onRecord = { redraws += 1 }
        store.describe = { $0 == "track" ? ("A Track", "http://server/cover.jpg") : nil }
        store.record("track", at: Date(timeIntervalSince1970: 200))
        store.record("gone", at: Date(timeIntervalSince1970: 300))
        #expect(redraws == 2)
        #expect(store.entries.map(\.id) == ["gone", "track", "old", "older"])
        #expect(store.entries[1] == RecentlyOpenedItem(id: "track", title: "A Track", coverUrl: "http://server/cover.jpg", openedAt: 200_000))
        // A second store reads what the first saved, in Android's JSON.
        #expect(RecentStore(defaults: defaults).entries == store.entries)
        #expect(defaults.string(forKey: RecentStore.key)?.contains(#""openedAt":200000"#) == true)
    }
}

/// Ports of Android's `WidgetCoverRendererTest`, and the numbers of `WidgetCoverRenderer.render`.
@Suite struct WidgetCoverRendererTests {
    private static func solid(_ width: Int, _ height: Int, red: CGFloat, green: CGFloat, blue: CGFloat) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    /// Red, green, blue and alpha of one pixel, counted from the top left.
    private static func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return bytes
    }

    @Test func titleCardIsMediaSpecificAndNeverTransparent() throws {
        let first = try #require(WidgetCoverRenderer.titleCard("Harry Potter and the Methods of Rationality"))
        let second = try #require(WidgetCoverRenderer.titleCard("The Lord of the Rings"))
        #expect(first.width == 160 && first.height == 220)
        #expect(Self.pixel(first, 0, 0)[3] == 255)
        #expect(WidgetCoverRenderer.png(first) != WidgetCoverRenderer.png(second))
        // Twice the pixels for a dense screen, the same drawing.
        #expect(WidgetCoverRenderer.titleCard("A", scale: 2)?.width == 320)
    }

    @Test func renderPreservesTransparentCanvasAndCreatesTiltedPackage() throws {
        let source = Self.solid(100, 150, red: 214 / 255, green: 52 / 255, blue: 64 / 255)
        let leftTilt = try #require(WidgetCoverRenderer.render(source, position: 0))
        let rightTilt = try #require(WidgetCoverRenderer.render(source, position: 1))
        #expect(leftTilt.width == WidgetCoverRenderer.width && leftTilt.height == WidgetCoverRenderer.height)
        #expect(Self.pixel(leftTilt, 0, 0)[3] == 0)
        let centre = Self.pixel(leftTilt, leftTilt.width / 2, leftTilt.height / 2)
        #expect(centre[3] == 255)
        // The cover itself is in the middle, a little lighter or darker under the sweep of light.
        #expect(centre[0] > 180 && centre[1] < 90 && centre[2] < 100)
        #expect(WidgetCoverRenderer.png(leftTilt) != WidgetCoverRenderer.png(rightTilt))
    }

    @Test func theTitleHueIsTheJavaStringHash() {
        // Values of `String.hashCode()` on the JVM.
        #expect(WidgetCoverRenderer.javaHashCode("") == 0)
        #expect(WidgetCoverRenderer.javaHashCode("a") == 97)
        #expect(WidgetCoverRenderer.javaHashCode("CloudShelf") == 1_666_843_925)
        #expect(WidgetCoverRenderer.javaHashCode("The Lord of the Rings") == 1_891_660_231)
        #expect(WidgetCoverRenderer.javaHashCode("Kind of Blue") == -787682121)
        #expect(WidgetCoverRenderer.titleHue("Kind of Blue") == 167)
        // UTF-16 units, as Java counts: a character outside the BMP is two.
        #expect(WidgetCoverRenderer.javaHashCode("😀") == Int32(truncatingIfNeeded: 0xD83D * 31 + 0xDE00))
    }

    @Test func geometryFollowsAndroid() {
        // A 2:3 cover: height first, 228 tall and 152 wide.
        let a = WidgetCoverRenderer.geometry(sourceWidth: 100, sourceHeight: 150, position: 0)
        #expect(a.direction == 1 && a.roll == -2.6)
        #expect(a.frontHeight == 228 && a.frontWidth == 152)
        #expect(abs(a.depth - 152 * 0.065) < 0.001 && abs(a.perspective - 152 * 0.052) < 0.001)
        #expect(abs(a.left - (196 - (152 + a.depth)) / 2) < 0.001 && a.top == 24)
        #expect(a.front[0] == CGPoint(x: a.left + a.depth, y: a.top + a.perspective))
        #expect(a.front[2] == CGPoint(x: a.left + a.depth + 152, y: a.top + 228))
        #expect(a.side[0] == CGPoint(x: a.left, y: a.top + a.perspective + 3))
        // A square cover: width first. The edge shows on the other side in the second slot.
        let b = WidgetCoverRenderer.geometry(sourceWidth: 300, sourceHeight: 300, position: 1)
        #expect(b.direction == -1 && b.roll == 1.7 && b.frontWidth == 156 && b.frontHeight == 156)
        #expect(b.depth == min(max(156 * 0.065, 7), 12) && b.perspective == min(max(156 * 0.052, 5), 10))
        #expect(b.front[0] == CGPoint(x: b.left, y: b.top) && b.front[1] == CGPoint(x: b.left + 156, y: b.top + b.perspective))
        #expect(b.side[1].x == b.left + 156 + b.depth)
        // A sliver is never narrower than 56, and slots repeat every five.
        #expect(WidgetCoverRenderer.geometry(sourceWidth: 10, sourceHeight: 300, position: 7).frontWidth == 56)
        #expect(WidgetCoverRenderer.geometry(sourceWidth: 10, sourceHeight: 300, position: 7).roll == -1.4)
        #expect(WidgetCoverRenderer.geometry(sourceWidth: 10, sourceHeight: 300, position: 10).roll == -2.6)
    }
}

@Suite struct CloudShelfLinkTests {
    @Test func linksParseAndRoundTrip() throws {
        #expect(CloudShelfLink(try #require(URL(string: "cloudshelf://open/abc123"))) == .open("abc123"))
        #expect(CloudShelfLink(try #require(URL(string: "cloudshelf://library"))) == .library)
        #expect(CloudShelfLink(try #require(URL(string: "cloudshelf://app"))) == .app)
        #expect(CloudShelfLink(try #require(URL(string: "CLOUDSHELF://Open/abc"))) == .open("abc"))
        // The shape of the data URI on Android's widget intents.
        #expect(CloudShelfLink(try #require(URL(string: "cloudshelf://recent/abc"))) == .open("abc"))
        for id in ["plain", "with space", "a/b", "ü-日本", "100%", "q?x=1#f", "a+b&c"] {
            let url = CloudShelfLink.open(id).url
            #expect(CloudShelfLink(url) == .open(id))
            #expect(WidgetSnapshot.itemID(from: url) == id)
            #expect(!url.absoluteString.dropFirst("cloudshelf://open/".count).contains("/"))
        }
        #expect(CloudShelfLink.open("a b/c").url.absoluteString == "cloudshelf://open/a%20b%2Fc")
    }

    @Test func otherLinksAreRefused() throws {
        for text in ["cloudshelf://open", "cloudshelf://open/", "cloudshelf://open/%20", "cloudshelf://settings", "https://open/abc", "cloudshelf:///open/abc"] {
            #expect(CloudShelfLink(try #require(URL(string: text))) == nil)
        }
        #expect(WidgetSnapshot.itemID(from: try #require(URL(string: "cloudshelf://library"))) == nil)
    }
}

/// What the app writes for the widgets and what their timelines hold.
@Suite struct WidgetPublishingTests {
    private static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("widgets-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func names(_ container: URL, _ folder: String) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: container.appendingPathComponent(folder).path)) ?? [])
    }

    @Test func theHistoryIsPublishedAsStoredWithEveryPictureDrawn() async throws {
        let container = try Self.folder()
        let name = "recent-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let app = AppModel(loadSaved: false)
        let recents = RecentStore(defaults: defaults)
        for number in 1...13 { recents.record("item-\(number)", at: Date(timeIntervalSince1970: Double(number))) }
        let publisher = WidgetPublisher()
        publisher.container = container
        var reloads: [String?] = []
        publisher.reload = { reloads.append($0) }
        await publisher.publish(app: app, recents: recents)

        let snapshot = try #require(WidgetSnapshot.load(from: container))
        // Eleven entries, newest first: single items as opened, not albums or series.
        #expect(snapshot.entries.map(\.itemID) == (3...13).reversed().map { "item-\($0)" })
        #expect(Self.names(container, WidgetSnapshot.compactFolder) == Set(snapshot.entries.map(\.flatFile)))
        #expect(Self.names(container, WidgetSnapshot.gridFolder) == Set(snapshot.entries.enumerated().map { $1.tiltedFile(position: $0) }))
        #expect(reloads == [nil])
        // With no cover the pictures are the title card, flat and tilted.
        let flat = try #require(PlatformImage(contentsOfFile: container.appendingPathComponent(WidgetSnapshot.compactFolder).appendingPathComponent(snapshot.entries[0].flatFile).path)?.platformCGImage)
        #expect(flat.width == 320 && flat.height == 440)
        let tilted = try #require(PlatformImage(contentsOfFile: container.appendingPathComponent(WidgetSnapshot.gridFolder).appendingPathComponent(snapshot.entries[0].tiltedFile(position: 0)).path)?.platformCGImage)
        #expect(tilted.width == 392 && tilted.height == 552)

        // An open moves every slot: pictures no longer shown are removed.
        recents.record("item-1", at: Date(timeIntervalSince1970: 100))
        await publisher.publish(app: app, recents: recents)
        let next = try #require(WidgetSnapshot.load(from: container))
        #expect(next.entries.first?.itemID == "item-1" && next.entries.count == 11)
        #expect(Self.names(container, WidgetSnapshot.compactFolder) == Set(next.entries.map(\.flatFile)))
        #expect(Self.names(container, WidgetSnapshot.gridFolder).count == 11)
    }

    @Test func aRealCoverReplacesTheTitleCardAndIsKeptOffline() throws {
        let container = try Self.folder()
        let entry = WidgetSnapshot.Entry(itemID: "book", title: "A Book")
        WidgetPublisher.write(nil, for: entry, position: 2, in: container, replacing: false)
        let flat = container.appendingPathComponent(WidgetSnapshot.compactFolder).appendingPathComponent(entry.flatFile)
        let card = try Data(contentsOf: flat)
        let context = try #require(CGContext(data: nil, width: 60, height: 90, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0, green: 0.6, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 60, height: 90))
        WidgetPublisher.write(context.makeImage(), for: entry, position: 2, in: container, replacing: true)
        let cover = try Data(contentsOf: flat)
        #expect(cover != card)
        // A later pass with no connection keeps the cover it has.
        WidgetPublisher.write(nil, for: entry, position: 2, in: container, replacing: false)
        #expect(try Data(contentsOf: flat) == cover)
        // In a new slot the tilted picture is made from the kept cover.
        WidgetPublisher.write(nil, for: entry, position: 3, in: container, replacing: false)
        #expect(FileManager.default.fileExists(atPath: container.appendingPathComponent(WidgetSnapshot.gridFolder).appendingPathComponent(entry.tiltedFile(position: 3)).path))
    }

    @Test func eachLayoutShowsItsCountInItsFamilyWithALinkPerCover() throws {
        let container = try Self.folder()
        let entries = (1...11).map { WidgetSnapshot.Entry(itemID: "id \($0)", title: "Title \($0)") }
        WidgetPublisher.save(WidgetSnapshot(entries: entries, updated: Date()), in: container)
        let timeline = RecentProvider.timeline(container: container)
        #expect(timeline.entries.count == 1)
        // No timed refresh: the app reloads the timeline on every open.
        #expect(timeline.policy == .never)
        let snapshot = try #require(timeline.entries.first?.snapshot)
        #expect(snapshot.entries == entries)

        #expect(RecentWidgetVariant.allCases.map(\.family) == [.systemMedium, .systemLarge, .systemExtraLarge])
        #expect(RecentWidgetVariant.allCases.map(\.name) == ["Recently opened 3×1", "Recently opened 3×3", "Recently opened tall"])
        #expect(RecentWidgetVariant.allCases.map(\.summary) == ["Five recently opened CloudShelf items", "Five recently opened CloudShelf items", "Eleven recently opened CloudShelf items"])
        #expect(RecentWidgetVariant.allCases.map { $0.entries(snapshot).count } == [5, 5, 11])
        #expect(RecentWidgetVariant.compact.links(snapshot).map(\.absoluteString) == (1...5).map { "cloudshelf://open/id%20\($0)" })
        #expect(RecentWidgetVariant.tall.links(snapshot).count == 11)
        // Six cells for the 3×3 widget and twelve for the tall one: the covers and Open Library.
        #expect((RecentWidgetVariant.large.limit + 1) % RecentWidgetVariant.large.columns == 0)
        #expect((RecentWidgetVariant.tall.limit + 1) % RecentWidgetVariant.tall.columns == 0)
        #expect(RecentWidgetStyle.emptyText == "Open something in CloudShelf to add it here")
        #expect(MusicWidgetView.emptyText == "Play music in CloudShelf to control it here")

        // With nothing written the widgets show the empty text.
        #expect(RecentProvider.timeline(container: try Self.folder()).entries.first?.snapshot == nil)
        #expect(RecentWidgetVariant.large.entries(nil).isEmpty)
    }

    @Test func theMusicSnapshotRoundTrips() throws {
        let container = try Self.folder()
        #expect(MusicWidgetSnapshot.load(from: container) == nil)
        let snapshot = MusicWidgetSnapshot(title: "Song", artist: "Band", playing: true, coverFile: "c.png")
        try JSONEncoder().encode(snapshot).write(to: container.appendingPathComponent(MusicWidgetSnapshot.fileName))
        #expect(MusicWidgetSnapshot.load(from: container) == snapshot)
    }

    /// `TEST_RUNNER_WIDGET_SHOTS=/folder` draws every widget at this device's sizes into the folder.
    @Test func drawsTheWidgetsForReview() throws {
        guard let folder = ProcessInfo.processInfo.environment["WIDGET_SHOTS"] else { return }
        let out = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let container = try Self.folder()
        let palette: [(CGFloat, CGFloat, CGFloat, Int, Int)] = [
            (0.84, 0.20, 0.25, 200, 300), (0.13, 0.42, 0.72, 300, 300), (0.95, 0.72, 0.25, 210, 297), (0.20, 0.55, 0.40, 180, 300),
            (0.45, 0.30, 0.65, 320, 200), (0.85, 0.45, 0.20, 200, 280), (0.25, 0.25, 0.30, 300, 300), (0.70, 0.75, 0.80, 200, 310),
        ]
        let titles = ["Dune", "Kind of Blue", "Akira 01", "The Hobbit", "Sample Show", "Pocket Quest", "Night Signals", "Field Notes",
                      "Harry Potter and the Methods of Rationality", "A Notebook", "The Lord of the Rings"]
        let entries = titles.enumerated().map { WidgetSnapshot.Entry(itemID: "shot-\($0)", title: $1) }
        for (index, entry) in entries.enumerated() {
            var cover: CGImage?
            // Three entries have no cover and show the title card.
            if index < palette.count {
                let (r, g, b, w, h) = palette[index]
                let context = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: w, height: h))
                context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85))
                context.fill(CGRect(x: w / 8, y: h * 2 / 3, width: w * 3 / 4, height: h / 10))
                context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.35))
                context.fillEllipse(in: CGRect(x: w / 4, y: h / 6, width: w / 2, height: w / 2))
                cover = context.makeImage()
            }
            WidgetPublisher.write(cover, for: entry, position: index, in: container, replacing: true)
        }
        let full = WidgetSnapshot(entries: entries, updated: Date())
        #if os(macOS)
        let (device, medium, large, extraLarge) = ("mac", CGSize(width: 329, height: 155), CGSize(width: 329, height: 345), CGSize(width: 690, height: 345))
        #else
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        let device = pad ? "ipad" : "iphone"
        let medium = pad ? CGSize(width: 342, height: 155) : CGSize(width: 364, height: 170)
        let large = pad ? CGSize(width: 342, height: 342) : CGSize(width: 364, height: 382)
        let extraLarge = CGSize(width: 716, height: 342)
        #endif
        func draw(_ view: some View, _ size: CGSize, _ name: String) throws {
            // A widget's background and shape come from the system: the same gradient is put behind it here.
            let framed = view.frame(width: size.width, height: size.height)
                .background(RecentWidgetStyle.background).clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(12).background(Color(red: 0.35, green: 0.45, blue: 0.55))
            let renderer = ImageRenderer(content: framed)
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            try #require(WidgetCoverRenderer.png(image)).write(to: out.appendingPathComponent("\(device)-\(name).png"))
        }
        for (label, snapshot) in [("", Optional(full)), ("-two", WidgetSnapshot(entries: Array(entries.prefix(2)), updated: Date())), ("-empty", nil)] {
            try draw(RecentWidgetView(variant: .compact, snapshot: snapshot, container: container), medium, "recent-3x1\(label)")
            try draw(RecentWidgetView(variant: .large, snapshot: snapshot, container: container), large, "recent-3x3\(label)")
            #if os(iOS)
            guard UIDevice.current.userInterfaceIdiom == .pad else { continue }
            #endif
            try draw(RecentWidgetView(variant: .tall, snapshot: snapshot, container: container), extraLarge, "recent-tall\(label)")
        }
        let music = container.appendingPathComponent(MusicWidgetSnapshot.coverFolder)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: container.appendingPathComponent(WidgetSnapshot.compactFolder).appendingPathComponent(entries[1].flatFile),
                                         to: music.appendingPathComponent("cover.png"))
        try draw(MusicWidgetView(snapshot: MusicWidgetSnapshot(title: "So What", artist: "Miles Davis", playing: true, coverFile: "cover.png"), container: container), medium, "music-playing")
        try draw(MusicWidgetView(snapshot: MusicWidgetSnapshot(title: "A Very Long Track Title That Does Not Fit", artist: "Band", playing: false, coverFile: nil), container: container), medium, "music-paused")
        try draw(MusicWidgetView(snapshot: nil, container: container), medium, "music-empty")
    }
}
