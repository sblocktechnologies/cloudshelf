import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import CloudShelf

/// The rules Android's SpineFitTest, SpiralNotebookRenderingTest, MediaTypeSpineReviewTest,
/// GameSpineBrandReviewTest and PackageContractTest pin, for the CoreGraphics face drawings.
@Suite struct PackageFacesTests {
    // MARK: Bitmaps

    struct Pixel {
        var red: Int, green: Int, blue: Int, alpha: Int
    }

    /// A picture whose (0, 0) is the top left pixel, as on an Android bitmap.
    struct Bitmap {
        let width: Int
        let height: Int
        let bytes: [UInt8]
        let image: CGImage

        /// `draw` gets a context with its origin at the top left and y down.
        init(width: Int, height: Int, draw: (CGContext) -> Void) {
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            draw(context)
            self.width = width
            self.height = height
            bytes = Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: width * height * 4))
            image = context.makeImage()!
        }

        func pixel(_ x: Int, _ y: Int) -> Pixel {
            let offset = (y * width + x) * 4
            return Pixel(red: Int(bytes[offset]), green: Int(bytes[offset + 1]), blue: Int(bytes[offset + 2]), alpha: Int(bytes[offset + 3]))
        }
    }

    private func face(_ role: PackageFaceRole, _ content: PackageFaceContent, width: Int, height: Int) -> Bitmap {
        Bitmap(width: width, height: height) {
            PackageFaceDrawing.drawFace($0, role: role, rect: CGRect(x: 0, y: 0, width: width, height: height), content: content)
        }
    }

    private func fill(_ context: CGContext, _ rect: CGRect, _ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) {
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.fill(rect)
    }

    /// Green art with a marker colour along two opposite edges.
    private func art(width: Int, height: Int, red: Bool, alongTopAndBottom: Bool) -> CGImage {
        Bitmap(width: width, height: height) { context in
            fill(context, CGRect(x: 0, y: 0, width: width, height: height), 20 / 255, 140 / 255, 40 / 255)
            let marker: (CGFloat, CGFloat, CGFloat) = red ? (1, 0, 0) : (0, 0, 1)
            if alongTopAndBottom {
                let band = max(2, height / 25)
                fill(context, CGRect(x: 0, y: 0, width: width, height: band), marker.0, marker.1, marker.2)
                fill(context, CGRect(x: 0, y: height - band, width: width, height: band), marker.0, marker.1, marker.2)
            } else {
                let band = max(2, width / 10)
                fill(context, CGRect(x: 0, y: 0, width: band, height: height), marker.0, marker.1, marker.2)
                fill(context, CGRect(x: width - band, y: 0, width: band, height: height), marker.0, marker.1, marker.2)
            }
        }.image
    }

    private func isRed(_ p: Pixel) -> Bool { p.red > 150 && p.green < 100 }
    private func isBlue(_ p: Pixel) -> Bool { p.blue > 150 && p.green < 100 }
    private func isGreen(_ p: Pixel) -> Bool { p.green > 100 && p.red < 80 && p.blue < 100 }

    // MARK: Items

    private func item(_ kind: ShelfKind, _ details: ShelfDetails, title: String = "Title", id: String = "item",
                      artwork: [String: [URL]] = [:]) -> ShelfItem {
        ShelfItem(id: id, libraryId: "library", kind: kind, title: title, sortTitle: title, artwork: artwork, details: details)
    }

    private func game(_ platform: String, title: String = "Title") -> ShelfItem {
        item(.game, .game(.init(platformId: platform, platformName: platform)), title: title)
    }

    private var book: ShelfItem { item(.book, .book(.init(author: "An Author")), title: "A Bound Book") }

    private func notebook(binding: String = "spiral", color: String = "#202021", style: String = "plain") -> ShelfItem {
        item(.notebook, .notebook(.init(coverColor: color, coverStyle: style, bindingStyle: binding, pageWidthMm: 148,
                                        pageHeightMm: 210, pageCount: 120)), title: "My Notebook")
    }

    // MARK: Spine art is fitted whole

    /// The spine face drawn flat at the package's own shape, 1000 pixels tall.
    private func bookSpine(_ spine: CGImage) -> Bitmap {
        let content = PackageArtwork.content(book, spine: spine)
        return face(.spine, content, width: max(20, Int(1000 * content.spec.depthRatio)), height: 1000)
    }

    @Test func narrowSpineArtKeepsItsEnds() {
        // Far narrower than the book's spine, with red along its top and bottom: the title's place.
        let face = bookSpine(art(width: 40, height: 1600, red: true, alongTopAndBottom: true))
        let middle = face.width / 2
        #expect((0..<face.height / 10).contains { isRed(face.pixel(middle, $0)) }, "The top of the art is on the face")
        #expect((face.height * 9 / 10..<face.height).contains { isRed(face.pixel(middle, $0)) }, "The bottom of the art is on the face")
        // One scale: the 64 of 1600 rows of red stay 4 percent of the height, and no more.
        #expect(isRed(face.pixel(middle, 30)))
        #expect(isGreen(face.pixel(middle, 50)))
        #expect(isGreen(face.pixel(middle, face.height / 2)))
        // The space beside the art repeats its outermost columns: red at the ends, green between.
        for x in [3, face.width - 4] {
            #expect(isRed(face.pixel(x, 20)))
            #expect(isGreen(face.pixel(x, face.height / 2)))
            #expect(isRed(face.pixel(x, face.height - 20)))
        }
    }

    @Test func wideSpineArtKeepsItsSides() {
        // Far wider than the book's spine, with blue down its left and right sides.
        let spec = PackageSpecs.spec(for: book)
        let wantedWidth = Int(1600 * spec.depthRatio)
        let face = bookSpine(art(width: wantedWidth * 3, height: 1600, red: false, alongTopAndBottom: false))
        let middle = face.height / 2
        #expect((0..<face.width / 4).contains { isBlue(face.pixel($0, middle)) }, "The left side of the art is on the face")
        #expect((face.width * 3 / 4..<face.width).contains { isBlue(face.pixel($0, middle)) }, "The right side of the art is on the face")
        // One scale: each blue side stays a tenth of the width.
        #expect(isBlue(face.pixel(face.width / 20, middle)))
        #expect(isGreen(face.pixel(face.width * 3 / 20, middle)))
        #expect(isGreen(face.pixel(face.width / 2, middle)))
        // The space above and below repeats the art's edge rows, so the face has no gap in it.
        for y in [3, face.height - 4] {
            #expect(isGreen(face.pixel(face.width / 2, y)))
            #expect(isBlue(face.pixel(face.width / 20, y)))
            #expect(isBlue(face.pixel(face.width - 1 - face.width / 20, y)))
        }
    }

    @Test func spineArtOfTheRightShapeFillsTheFace() {
        let spec = PackageSpecs.spec(for: book)
        let face = bookSpine(art(width: Int(1600 * spec.depthRatio), height: 1600, red: true, alongTopAndBottom: true))
        #expect(isRed(face.pixel(face.width / 2, 5)))
        #expect(isGreen(face.pixel(4, face.height / 2)))
        #expect(isGreen(face.pixel(face.width - 5, face.height / 2)))
    }

    // MARK: Covers are cropped about the centre

    @Test func wideCoverIsCroppedAboutItsCentreWithOneScale() {
        // A PS2 case is 0.711 wide for its height. Art twice as wide as tall loses its sides.
        let cover = Bitmap(width: 600, height: 300) { context in
            fill(context, CGRect(x: 0, y: 0, width: 200, height: 300), 1, 0, 0)
            fill(context, CGRect(x: 200, y: 0, width: 200, height: 300), 20 / 255, 140 / 255, 40 / 255)
            fill(context, CGRect(x: 400, y: 0, width: 200, height: 300), 0, 0, 1)
            fill(context, CGRect(x: 0, y: 0, width: 600, height: 30), 1, 1, 0)
        }.image
        let face = face(.front, PackageArtwork.content(game("ps2"), cover: cover), width: 711, height: 1000)
        // The middle 35.55 percent of the art shows: all of the green and a sliver of each side.
        #expect(isGreen(face.pixel(355, 500)))
        #expect(isGreen(face.pixel(60, 500)))
        #expect(isGreen(face.pixel(650, 500)))
        #expect(isRed(face.pixel(8, 500)))
        #expect(isBlue(face.pixel(702, 500)))
        // The full height shows, unstretched: the yellow tenth at the top stays a tenth.
        let yellow = face.pixel(355, 50)
        #expect(yellow.red > 200 && yellow.green > 200 && yellow.blue < 80)
        #expect(isGreen(face.pixel(355, 130)))
        #expect(isGreen(face.pixel(355, 990)))
    }

    @Test func tallCoverIsCroppedAboutItsCentre() {
        // Square jewel case art panel, art three times as tall as wide: top and bottom thirds go.
        let cover = Bitmap(width: 100, height: 300) { context in
            fill(context, CGRect(x: 0, y: 0, width: 100, height: 100), 1, 0, 0)
            fill(context, CGRect(x: 0, y: 100, width: 100, height: 100), 20 / 255, 140 / 255, 40 / 255)
            fill(context, CGRect(x: 0, y: 200, width: 100, height: 100), 0, 0, 1)
        }.image
        let face = face(.back, PackageArtwork.content(game("ps2"), back: cover), width: 711, height: 1000)
        // 0.711 of the art's width is 2.13 of its own width in height: the green third and part of each end.
        #expect(isRed(face.pixel(355, 20)))
        #expect(isGreen(face.pixel(355, 500)))
        #expect(isBlue(face.pixel(355, 980)))
        #expect(isGreen(face.pixel(20, 500)))
        #expect(isGreen(face.pixel(690, 500)))
    }

    @Test func jewelCaseShowsItsHingeStripBesideTheCover() {
        let cover = Bitmap(width: 64, height: 64) { fill($0, CGRect(x: 0, y: 0, width: 64, height: 64), 1, 0, 0) }.image
        let content = PackageArtwork.content(game("psx"), cover: cover)
        #expect(content.spec.kind == .ps1JewelCase)
        #expect(content.spec.frontArtworkInset == 0.145)
        let face = face(.front, content, width: 1130, height: 1000)
        // Left of 14.5 percent is the case's plastic, a grey from the material gradient, not the art.
        for x in [20, 80, 150] {
            let strip = face.pixel(x, 500)
            #expect(!isRed(strip))
            #expect(abs(strip.red - strip.blue) < 40 && strip.alpha == 255)
        }
        #expect(isRed(face.pixel(Int(1130 * 0.145) + 4, 500)))
        #expect(isRed(face.pixel(565, 500)))
        #expect(isRed(face.pixel(1110, 500)))
        // The art panel also stops 2 percent short of the top and the bottom.
        #expect(!isRed(face.pixel(565, 8)))
        #expect(!isRed(face.pixel(565, 992)))
    }

    // MARK: Generated faces

    @Test func generatedLabelContrastExceedsFourPointFiveToOne() {
        let foreground = PackageColors.relativeLuminance(PackageArtPlacement.generatedLabelForeground)
        let background = PackageColors.relativeLuminance(PackageArtPlacement.generatedLabelBackground)
        #expect((foreground + 0.05) / (background + 0.05) >= 4.5)
    }

    @Test func generatedFrontIsTheLabelColourWithAWhiteTitle() {
        let face = face(.front, PackageArtwork.content(game("ps2", title: "Adventure Collection")), width: 711, height: 1000)
        let corner = face.pixel(120, 120)
        // #172629, lightened a little by the sleeve's sheen.
        #expect(abs(corner.red - 0x17) < 12 && abs(corner.green - 0x26) < 12 && abs(corner.blue - 0x29) < 12)
        var white = 0
        for y in stride(from: 300, to: 700, by: 2) {
            for x in stride(from: 40, to: 670, by: 2) where face.pixel(x, y).red > 235 && face.pixel(x, y).blue > 235 { white += 1 }
        }
        #expect(white > 1500, "The title is drawn in white")
    }

    @Test func generatedSpineDoesNotReadTheCover() {
        let red = Bitmap(width: 8, height: 8) { fill($0, CGRect(x: 0, y: 0, width: 8, height: 8), 1, 0, 0) }.image
        let blue = Bitmap(width: 8, height: 8) { fill($0, CGRect(x: 0, y: 0, width: 8, height: 8), 0, 0, 1) }.image
        func render(_ cover: CGImage) -> [UInt8] {
            face(.spine, PackageArtwork.content(game("gba", title: "Game title"), cover: cover, materialColor: 0xFF31_5C50),
                 width: 120, height: 900).bytes
        }
        #expect(render(red) == render(blue))
    }

    @Test func generatedSpineHasItsMaterialGradientBrandBandAndTitle() {
        let content = PackageArtwork.content(game("ps2", title: "Adventure Collection"))
        let width = 148, height = 2000
        let face = face(.spine, content, width: width, height: height)
        // The PS2 band is black over the top 14.5 percent, with the blue mark in it.
        let band = face.pixel(4, 8)
        #expect(band.red < 30 && band.green < 30 && band.blue < 30)
        var mark = 0
        for y in 20..<270 { for x in 10..<138 where face.pixel(x, y).blue > 90 { mark += 1 } }
        #expect(mark > 200, "The platform mark is in the band")
        // The bottom strip is #F5F3EC, under the dark end of the surface finish.
        let strip = face.pixel(74, height - 30)
        #expect(strip.red > 150 && strip.green > 150 && strip.blue > 140)
        // Between them the PS2 blue, darkest at the left edge and brightest about two thirds across.
        let left = face.pixel(1, 400), bright = face.pixel(Int(Double(width) * 0.66), 400)
        #expect(bright.blue > left.blue && bright.blue > bright.red)
        // White title type on the dark material.
        var titleWhite = 0
        for y in 400..<1800 { for x in 30..<118 where face.pixel(x, y).red > 235 && face.pixel(x, y).green > 235 { titleWhite += 1 } }
        #expect(titleWhite > 500)
    }

    @Test func allBundledMarksDecode() {
        for system in [GameSpineSystem.gamecube, .gameBoy, .gameBoyColor, .gameBoyAdvance, .nintendoDS, .playStation,
                       .playStation2, .superNintendo] {
            let logo = GameSpineLogos.image(system)
            #expect(logo != nil, "Missing mark: \(system)")
            #expect((logo?.width ?? 0) > 0 && (logo?.height ?? 0) > 0)
        }
        #expect(GameSpineLogos.image(.superFamicom) == nil)
    }

    // MARK: Colours

    @Test func materialColoursPerKind() {
        let expected: [PhysicalPackageKind: UInt32] = [
            .ps2KeepCase: 0xFF10_2B56, .ps1JewelCase: 0xFF66_7174, .cdJewelCase: 0xFFBA_C5CA, .movieKeepCase: 0xFF24_4E68,
            .gameKeepCase: 0xFF30_3738, .ndsKeepCase: 0xFF20_2627, .ndsPokewalkerCarton: 0xFF20_2627, .gbaCarton: 0xFF31_5C50,
            .gbCarton: 0xFF34_3839, .gbcCarton: 0xFF4B_4058, .snesCarton: 0xFF5A_4635, .sfcCarton: 0xFF67_5D50,
            .blurayBoxSet: 0xFF3D_1027, .boundBook: 0xFF6D_3528, .comicBook: 0xFF6D_3528, .notebookBound: 0xFF6D_3528,
            .notebookSpiral: 0xFF6D_3528, .collectionSleeve: 0xFF41_4747, .generic: 0xFF41_4747,
        ]
        for kind in PhysicalPackageKind.allCases {
            #expect(PackageColors.construction(kind) == expected[kind])
            #expect(PackageColors.generatedSpineMaterialColor(kind, artworkColor: nil) == expected[kind])
            // The cover's colour wins over the kind's.
            #expect(PackageColors.fallbackSpine(kind, coverMaterial: 0xFF12_3456) == 0xFF12_3456)
        }
    }

    @Test func configuredColourPrefersTheNotebooksOwn() {
        let plain = PackageSpecs.spec(for: game("ps2"))
        #expect(PackageColors.configured(plain, artworkColor: nil) == 0xFF10_2B56)
        #expect(PackageColors.configured(plain, artworkColor: 0xFF80_4020) == 0xFF80_4020)
        let bound = PackageSpecs.spec(for: notebook(binding: "casebound", color: "#2A4B6C"))
        #expect(PackageColors.configured(bound, artworkColor: 0xFF80_4020) == 0xFF2A_4B6C)
        let unset = PackageSpecs.spec(for: notebook(binding: "casebound", color: ""))
        #expect(PackageColors.configured(unset, artworkColor: nil) == 0xFF6D_3528)
        #expect(PackageColors.parse("#80FF0000") == 0x80FF_0000)
        #expect(PackageColors.parse("red") == 0xFFFF_0000)
        #expect(PackageColors.parse("#12") == nil)
        #expect(PackageColors.parse("nonsense") == nil)
    }

    @Test func shadeScalesEachChannelAndClamps() {
        #expect(PackageColors.shade(0xFF6D_3528, 0.5) == 0xFF36_1A14)
        #expect(PackageColors.shade(0xFF80_8080, 3) == 0xFFFF_FFFF)
        #expect(PackageColors.shade(0xFF10_2B56, 1) == 0xFF10_2B56)
        #expect(PackageColors.shade(0xFFBA_C5CA, 0) == 0xFF00_0000)
        // As on Android, the result is opaque.
        #expect(PackageColors.shade(0x4064_6464, 0.55) == 0xFF37_3737)
    }

    @Test func lightMaterialsGetDarkType() {
        #expect(PackageColors.spineMaterialIsLight(0xFFFF_FFFF))
        #expect(PackageColors.spineMaterialIsLight(0xFFBA_C5CA))
        #expect(PackageColors.spineMaterialIsLight(0xFFB7_B3A6) == false)
        #expect(!PackageColors.spineMaterialIsLight(0xFF00_0000))
        #expect(!PackageColors.spineMaterialIsLight(0xFF10_2B56))
        #expect(!PackageColors.spineMaterialIsLight(0xFF6D_3528))
        // The line is a relative luminance of 0.48: grey 184 is under it, grey 186 over.
        #expect(!PackageColors.spineMaterialIsLight(0xFFB8_B8B8))
        #expect(PackageColors.spineMaterialIsLight(0xFFBA_BABA))
    }

    // MARK: Spiral notebook

    @Test func spiralRingCountAndSpread() {
        let rings = SpiralNotebook.ringCenters(heightMm: 210)
        #expect(rings.count == 23)
        #expect(rings.first == 7)
        #expect(abs((rings.last ?? 0) - 203) < 0.0001)
        #expect(SpiralNotebook.ringCenters(heightMm: 20).count == 2)
        for height in [50.0, 148, 210, 297, 500] {
            let centers = SpiralNotebook.ringCenters(heightMm: height)
            #expect(centers.count == max(2, Int((height - 12) / 8.5)))
            #expect(zip(centers, centers.dropFirst()).allSatisfy { $0 < $1 })
            #expect(centers.allSatisfy { $0 > 3 && $0 < height - 3 })
        }
    }

    private func isGold(_ p: Pixel) -> Bool {
        p.alpha > 150 && p.red > 130 && Double(p.red) > Double(p.blue) * 1.25 && Double(p.green) > Double(p.blue) * 1.1
    }

    /// A notebook face at 8 pixels per mm.
    private func notebookFace(_ role: PackageFaceRole, _ spec: PhysicalPackageSpec) -> Bitmap {
        let width = role == .spine ? spec.record.depthMm : spec.record.widthMm
        var content = PackageArtwork.content(notebook())
        content.spec = spec
        return face(role, content, width: Int(width * 8), height: Int(spec.record.heightMm * 8))
    }

    @Test func spiralBindingHasGoldWireAndOpenGapsRatherThanAPrintedSpine() {
        let spec = PackageSpecs.spec(for: notebook())
        #expect(spec.kind == .notebookSpiral)
        let image = notebookFace(.spine, spec)
        let cy = SpiralNotebook.ringCenters(heightMm: spec.record.heightMm)[0]
        let row = Int((cy + 1.95) * 8)
        #expect((0..<image.width).contains { isGold(image.pixel($0, row)) })
        // The edge outside each loop remains transparent, not a rectangular bound-book slab.
        #expect(image.pixel(0, Int((cy + 4) * 8)).alpha == 0)
    }

    @Test func spiralFrontAndBackKeepTheBindingOnOppositeEdges() {
        let spec = PackageSpecs.spec(for: notebook())
        let front = notebookFace(.front, spec)
        let back = notebookFace(.back, spec)
        func goldCount(_ image: Bitmap, _ columns: Range<Int>) -> Int {
            var count = 0
            for y in 0..<image.height { for x in columns where isGold(image.pixel(x, y)) { count += 1 } }
            return count
        }
        #expect(goldCount(front, 0..<96) > 500)
        #expect(goldCount(front, front.width - 96..<front.width) == 0)
        #expect(goldCount(back, back.width - 96..<back.width) > 500)
        #expect(goldCount(back, 0..<96) == 0)
        // The board is the cover colour, #202021.
        #expect(front.pixel(80 * 8, 120 * 8).red < 60)
        // The gold title is on the front only, a third of the way down.
        func titleGold(_ image: Bitmap) -> Int {
            var count = 0
            for y in Int(0.30 * 210 * 8)..<Int(0.36 * 210 * 8) { for x in 200..<image.width - 200 where isGold(image.pixel(x, y)) { count += 1 } }
            return count
        }
        #expect(titleGold(front) > 300)
        #expect(titleGold(back) == 0)
    }

    @Test func coverFinishDoesNotChangeTheNotebooksGeometry() {
        let before = PackageSpecs.spec(for: notebook(color: "#7A1E1E", style: "linen"))
        let after = PackageSpecs.spec(for: notebook(color: "#202021", style: "plain"))
        #expect(before.record == after.record)
    }

    // MARK: Cache

    @Test func flatFacePicturesAreCachedPerContentRoleAndSize() {
        let content = PackageArtwork.content(game("snes", title: "Cache check \(UUID().uuidString)"))
        let cache = PackageFaceCache.shared
        let key = PackageFaceCache.Key(content: content, role: .spine, width: 32, height: 125)
        #expect(cache.cached(key) == nil)
        let first = cache.image(key)
        #expect(first != nil && first?.width == 32 && first?.height == 125)
        #expect(cache.image(PackageFaceCache.Key(content: content, role: .spine, width: 32, height: 125)) === first)
        #expect(cache.cached(PackageFaceCache.Key(content: content, role: .spine, width: 33, height: 125)) == nil)
        #expect(cache.cached(PackageFaceCache.Key(content: content, role: .front, width: 32, height: 125)) == nil)
        // A cover that arrives later does not make the spine's picture stale.
        let cover = Bitmap(width: 4, height: 4) { _ in }.image
        var withCover = content
        withCover.cover = cover
        #expect(cache.cached(PackageFaceCache.Key(content: withCover, role: .spine, width: 32, height: 125)) === first)
        #expect(cache.cached(PackageFaceCache.Key(content: withCover, role: .front, width: 32, height: 125)) == nil)
    }

    // MARK: Review pictures

    /// Writes every kind's faces as PNG files for a person to compare with Android. Runs only when
    /// `FACES_REVIEW_DIR` names a folder (pass it to xcodebuild as `TEST_RUNNER_FACES_REVIEW_DIR`).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FACES_REVIEW_DIR"] != nil))
    func writeReviewPictures() throws {
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FACES_REVIEW_DIR"] ?? NSTemporaryDirectory())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let cover = sampleArt(width: 480, height: 700, label: true)
        let spineArt = sampleArt(width: 60, height: 700, label: false)
        let samples: [(String, PackageFaceContent)] = [
            ("book-generated", PackageArtwork.content(item(.book, .book(.init(author: "Eliezer Yudkowsky")),
                                                           title: "Harry Potter and the Methods of Rationality"))),
            ("book-with-art", PackageArtwork.content(book, cover: cover, spine: spineArt, back: cover, materialColor: 0xFF83_2425)),
            ("book-cover-only", PackageArtwork.content(book, cover: cover, materialColor: 0xFF25_496B)),
            ("comic", PackageArtwork.content(item(.comic, .comic(.init(volume: 3, publisher: "Shueisha")), title: "One Piece"))),
            ("cd-album", PackageArtwork.content(item(.music, .music(.init(artist: "Maggie Rogers", album: "Heard It in a Past Life",
                                                                           albumId: "album")), title: "Heard It in a Past Life"))),
            ("cd-album-with-cover", PackageArtwork.content(item(.music, .music(.init(artist: "Eminem", album: "LP", albumId: "a2")),
                                                                title: "The Marshall Mathers LP"), cover: cover, materialColor: 0xFFB7_B3A6)),
            ("ps1", PackageArtwork.content(game("psx", title: "Final Fantasy VII"))),
            ("ps2", PackageArtwork.content(game("ps2", title: "Shadow of the Colossus"))),
            ("nds", PackageArtwork.content(game("nds", title: "Pokemon HeartGold Version"))),
            ("gba", PackageArtwork.content(game("gba", title: "Metroid Fusion"))),
            ("gb", PackageArtwork.content(game("gb", title: "Link's Awakening"))),
            ("gbc", PackageArtwork.content(game("gbc", title: "Pokemon Crystal"))),
            ("gc", PackageArtwork.content(game("gc", title: "The Wind Waker"))),
            ("snes", PackageArtwork.content(game("snes", title: "Chrono Trigger"))),
            ("sfc", PackageArtwork.content(game("sfc", title: "ゼルダの伝説 神々のトライフォース"))),
            ("movie", PackageArtwork.content(item(.movie, .movie(.init(year: 1995)), title: "Ghost in the Shell"))),
            ("anime", PackageArtwork.content(item(.anime, .anime(.init(series: "Evangelion", seriesId: "eva", year: 1995)),
                                                  title: "Neon Genesis Evangelion"))),
            ("notebook-spiral", PackageArtwork.content(notebook())),
            ("notebook-spiral-linen-art", PackageArtwork.content(notebook(color: "#7A1E1E", style: "linen"), cover: cover, back: cover)),
            ("notebook-bound", PackageArtwork.content(notebook(binding: "casebound", color: "#2A4B6C", style: "leather"))),
            ("unknown", PackageArtwork.content(item(.unknown, .unknown, title: "Unknown Thing"))),
        ]
        for (name, content) in samples {
            let record = content.spec.record
            let scale = 4.0
            let w = Int(record.widthMm * scale), h = Int(record.heightMm * scale), d = max(4, Int(record.depthMm * scale))
            let gap = 24
            let sheet = Bitmap(width: gap * 5 + d * 2 + w * 2, height: gap * 3 + h + d) { context in
                fill(context, CGRect(x: 0, y: 0, width: gap * 5 + d * 2 + w * 2, height: gap * 3 + h + d), 0.03, 0.08, 0.14)
                var x = gap
                for (role, width) in [(PackageFaceRole.spine, d), (.front, w), (.foreEdge, d), (.back, w)] {
                    PackageFaceDrawing.drawFace(context, role: role, rect: CGRect(x: x, y: gap, width: width, height: h), content: content)
                    x += width + gap
                }
                PackageFaceDrawing.drawFace(context, role: .top, rect: CGRect(x: gap * 2 + d, y: gap * 2 + h, width: w, height: d),
                                            content: content)
                PackageFaceDrawing.drawFace(context, role: .bottom, rect: CGRect(x: gap * 4 + d * 2 + w, y: gap * 2 + h, width: w, height: d),
                                            content: content)
            }
            try write(sheet.image, to: folder.appendingPathComponent("\(name).png"))
        }

        // Android's GameSpineBrandReviewTest sheet: one generated spine per platform.
        let systems: [GameSpineSystem] = [.gamecube, .gameBoy, .gameBoyColor, .gameBoyAdvance, .nintendoDS, .playStation,
                                          .playStation2, .superNintendo, .superFamicom]
        let brands = Bitmap(width: systems.count * 170, height: 1600) { context in
            fill(context, CGRect(x: 0, y: 0, width: systems.count * 170, height: 1600), 0.27, 0.27, 0.27)
            for (index, system) in systems.enumerated() {
                GeneratedSpineArtwork(kind: .gameKeepCase, materialColor: 0xFF78_5B31,
                                      title: system == .superFamicom ? "ゼルダの伝説 神々のトライフォース" : "Adventure Collection",
                                      brand: GameSpineBrand(system: system, region: nil))
                    .draw(context, in: CGRect(x: CGFloat(index) * 170 + 25, y: 80, width: 120, height: 1480))
            }
        }
        try write(brands.image, to: folder.appendingPathComponent("generated-system-spines.png"))

        // Android's MediaTypeSpineReviewTest sheet.
        let entries: [(String, String?, ShelfKind, PhysicalPackageKind, UInt32, CGFloat)] = [
            ("The Marshall Mathers LP", "Eminem", .music, .cdJewelCase, 0xFFB7_B3A6, 92),
            ("Heard It in a Past Life", "Maggie Rogers", .music, .cdJewelCase, 0xFF17_6A83, 92),
            ("Neon Genesis Evangelion", "1995 · Season 1", .anime, .movieKeepCase, 0xFF4A_1830, 112),
            ("If Anyone Builds It, Everyone Dies", "Eliezer Yudkowsky", .book, .boundBook, 0xFF83_2425, 128),
            ("Harry Potter and the Methods of Rationality", "Eliezer Yudkowsky", .book, .boundBook, 0xFF25_496B, 118),
            ("My Notebook", nil, .notebook, .notebookBound, 0xFF20_2021, 95),
        ]
        let media = Bitmap(width: 900, height: 1500) { context in
            fill(context, CGRect(x: 0, y: 0, width: 900, height: 1500), 7 / 255, 21 / 255, 37 / 255)
            var left: CGFloat = 50
            for entry in entries {
                GeneratedSpineArtwork(kind: entry.3, materialColor: entry.4, title: entry.0, secondaryText: entry.1, mediaKind: entry.2)
                    .draw(context, in: CGRect(x: left, y: 65, width: entry.5, height: 1365))
                left += entry.5 + 30
            }
        }
        try write(media.image, to: folder.appendingPathComponent("media-type-spines.png"))
    }

    /// Art with a border, corner marks and an arrow pointing up, so a flip or a crop shows.
    private func sampleArt(width: Int, height: Int, label: Bool) -> CGImage {
        Bitmap(width: width, height: height) { context in
            let w = CGFloat(width), h = CGFloat(height)
            fill(context, CGRect(x: 0, y: 0, width: w, height: h), 0.85, 0.55, 0.15)
            fill(context, CGRect(x: w * 0.06, y: h * 0.04, width: w * 0.88, height: h * 0.92), 0.12, 0.3, 0.5)
            fill(context, CGRect(x: 0, y: 0, width: w * 0.2, height: h * 0.05), 1, 0, 0)
            fill(context, CGRect(x: w * 0.8, y: h * 0.95, width: w * 0.2, height: h * 0.05), 0, 1, 0)
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.move(to: CGPoint(x: w * 0.5, y: h * 0.15))
            context.addLine(to: CGPoint(x: w * 0.8, y: h * 0.4))
            context.addLine(to: CGPoint(x: w * 0.2, y: h * 0.4))
            context.closePath()
            context.fillPath()
            if label { fill(context, CGRect(x: w * 0.42, y: h * 0.4, width: w * 0.16, height: h * 0.35), 1, 1, 1) }
        }.image
    }

    private func write(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        if !CGImageDestinationFinalize(destination) { throw CocoaError(.fileWriteUnknown) }
    }
}
