import CoreGraphics
import Foundation
import QuartzCore
import Testing
import UIKit
@testable import CloudShelf

/// The turning package object: the numbers come from Android's PackageSolid.kt and RotatableCaseArtwork.kt.
@Suite struct PackageSolidTests {
    // MARK: Sample items

    static func item(_ title: String, _ kind: ShelfKind, _ details: ShelfDetails) -> ShelfItem {
        ShelfItem(id: title.lowercased(), libraryId: "test", kind: kind, title: title, sortTitle: title, details: details)
    }

    static func game(_ platform: String) -> ShelfItem {
        item("Game \(platform)", .game, .game(.init(platformId: platform, platformName: platform)))
    }

    static let book = item("Book", .book, .book(.init()))
    static let comic = item("Comic", .comic, .comic(.init()))
    static let album = item("Album", .music, .music(.init(artist: "Artist", album: "Album", albumId: "album")))
    static let spiral = item("Spiral", .notebook, .notebook(.init(bindingStyle: "spiral", pageWidthMm: 148, pageHeightMm: 210, pageCount: 120)))
    static let casebound = item("Casebound", .notebook, .notebook(.init(bindingStyle: "casebound", pageWidthMm: 148, pageHeightMm: 210, pageCount: 200)))
    static let softNotebook = item("Soft", .notebook, .notebook(.init(bindingStyle: "stitched", pageWidthMm: 148, pageHeightMm: 210, pageCount: 200)))

    static func spec(_ item: ShelfItem) -> PhysicalPackageSpec { PackageSpecs.spec(for: item) }

    func close(_ a: Double, _ b: Double, _ tolerance: Double = 1e-9) -> Bool { abs(a - b) <= tolerance }

    // MARK: Angles

    @Test func tiltIsFreeInsideTheSoftLimitAndResistedPastIt() {
        func resisted(_ current: Double, _ delta: Double) -> Double {
            PackageMotion.resistedRotation(current, delta, softLimit: 16, hardLimit: 22)
        }
        // Free inside 16, both ways.
        #expect(close(resisted(10, 4), 14))
        #expect(close(resisted(-10, -6), -16))
        // The step that crosses the limit moves by 0.46 of the delta, from where it was.
        #expect(close(resisted(14, 5), 14 + 5 * 0.46))
        #expect(close(resisted(-14, -5), -14 - 5 * 0.46))
        // Once past it, 0.24.
        #expect(close(resisted(17, 2), 17 + 2 * 0.24))
        #expect(close(resisted(16, 1), 16.24))
        // Never past 22.
        #expect(resisted(21.9, 10) == 22)
        #expect(resisted(-21.9, -40) == -22)
        #expect(resisted(10, 100) == 22)
        // Back toward the centre is free when the step ends inside the limit.
        #expect(close(resisted(20, -5), 15))
        #expect(close(resisted(-18, 30), 12))
        // A step back that still ends past the limit is resisted like any other, as on Android.
        #expect(close(resisted(20, -3), 20 - 3 * 0.24))
    }

    @Test func turnIsNormalizedIntoHalfTurns() {
        #expect(PackageSolid.normalizedPackageRotation(0) == 0)
        #expect(PackageSolid.normalizedPackageRotation(18) == 18)
        #expect(PackageSolid.normalizedPackageRotation(190) == -170)
        #expect(PackageSolid.normalizedPackageRotation(-190) == 170)
        #expect(PackageSolid.normalizedPackageRotation(180) == -180)
        #expect(PackageSolid.normalizedPackageRotation(-180) == -180)
        #expect(PackageSolid.normalizedPackageRotation(378) == 18)
        #expect(PackageSolid.normalizedPackageRotation(-740) == -20)
    }

    // MARK: Shapes

    @Test func bookShapeNumbers() throws {
        // A hardback, 210 mm tall and 19.95 mm thick.
        let hardback = try #require(PackageSolid.bookShape(Self.spec(Self.book)))
        #expect(Self.spec(Self.book).record.depthMm == 19.95)
        #expect(close(hardback.board, 19.95 * 0.12))
        #expect(hardback.overhang == 3)
        #expect(close(hardback.bulge, 19.95 * 0.15))

        // A comic is a paperback: 210 mm tall, about 15 mm thick.
        let depth = Self.spec(Self.comic).record.depthMm
        let paperback = try #require(PackageSolid.bookShape(Self.spec(Self.comic)))
        #expect(paperback == BookShape(board: 0.4, overhang: 0, bulge: min(0.9, depth * 0.05)))

        // A bound notebook is a hardback only when it is casebound.
        let notebookDepth = Self.spec(Self.casebound).record.depthMm
        let casebound = try #require(PackageSolid.bookShape(Self.spec(Self.casebound)))
        #expect(close(casebound.board, min(2.4, notebookDepth * 0.12)))
        #expect(casebound.overhang == 3)
        #expect(close(casebound.bulge, min(max(notebookDepth * 0.15, 0.8), 3.6)))
        #expect(PackageSolid.bookShape(Self.spec(Self.softNotebook))?.overhang == 0)

        // The limits: thick boards stop at 2.4 mm, the round between 0.8 and 3.6 mm.
        var thick = Self.spec(Self.book)
        thick.record.depthMm = 60
        thick.record.heightMm = 100
        #expect(PackageSolid.bookShape(thick) == BookShape(board: 2.4, overhang: 1.6, bulge: 3.6))
        thick.record.depthMm = 4
        #expect(PackageSolid.bookShape(thick)?.bulge == 0.8)

        // Everything else is a box.
        #expect(PackageSolid.bookShape(Self.spec(Self.spiral)) == nil)
        #expect(PackageSolid.bookShape(Self.spec(Self.game("ps2"))) == nil)
        #expect(PackageSolid.bookShape(Self.spec(Self.album)) == nil)
    }

    @Test func glossPerKind() {
        #expect(PackageSolid.coverGloss(Self.spec(Self.game("ps2"))) == 0.30)
        #expect(PackageSolid.coverGloss(Self.spec(Self.game("psx"))) == 0.30)
        #expect(PackageSolid.coverGloss(Self.spec(Self.album)) == 0.30)
        #expect(PackageSolid.coverGloss(Self.spec(Self.spiral)) == 0.05)
        #expect(PackageSolid.coverGloss(Self.spec(Self.casebound)) == 0.05)
        #expect(PackageSolid.coverGloss(Self.spec(Self.game("gba"))) == 0.12)
        #expect(PackageSolid.coverGloss(Self.spec(Self.book)) == 0.16)
        #expect(PackageSolid.coverGloss(Self.spec(Self.comic)) == 0.16)
    }

    @Test func keepCaseOutline() {
        // A PS2 case: 190 mm tall, 135.09 mm wide, 14.06 mm deep.
        let record = Self.spec(Self.game("ps2")).record
        let w = record.widthMm, h = record.heightMm, d = record.depthMm
        let round = min(2.2, d * 0.16)
        let spineCorner = round * 1.05
        let foreCorner = max(round * 1.05, min(w, h) * 0.034)
        #expect(round == 2.2)
        #expect(close(foreCorner, w * 0.034))
        let outline = CaseOutline()
        outline.build(w, h, d, round: round, spineCorner: spineCorner, foreCorner: foreCorner)

        #expect(outline.count == 16)
        // Clockwise from the hinge's top: 3 points on each hinge corner, 5 on each opening corner.
        #expect(close(outline.x[0], -w / 2) && close(outline.y[0], -h / 2 + spineCorner))
        #expect(close(outline.x[2], -w / 2 + spineCorner) && close(outline.y[2], -h / 2))
        #expect(close(outline.x[7], w / 2) && close(outline.y[7], -h / 2 + foreCorner))
        #expect(close(outline.x[15], -w / 2) && close(outline.y[15], h / 2 - spineCorner))
        // Every point sits on its corner's arc.
        let centers: [(ClosedRange<Int>, Double, Double, Double)] = [
            (0...2, -w / 2 + spineCorner, -h / 2 + spineCorner, spineCorner),
            (3...7, w / 2 - foreCorner, -h / 2 + foreCorner, foreCorner),
            (8...12, w / 2 - foreCorner, h / 2 - foreCorner, foreCorner),
            (13...15, -w / 2 + spineCorner, h / 2 - spineCorner, spineCorner),
        ]
        for (range, cx, cy, radius) in centers {
            for i in range {
                #expect(close(hypot(outline.x[i] - cx, outline.y[i] - cy), radius, 1e-9))
                #expect(close(hypot(outline.nx[i], outline.ny[i]), 1, 1e-9))
            }
        }
        // One straight side each way, and corners between them.
        let sides = Array(outline.side[0..<16])
        #expect(sides[2] == CaseOutline.top && sides[7] == CaseOutline.fore && sides[12] == CaseOutline.bottom && sides[15] == CaseOutline.spine)
        #expect(sides.filter { $0 == CaseOutline.corner }.count == 12)

        // Six rings from the front round to the back, and the five bands between them.
        let turn = round * (1 - cos(Double.pi / 4))
        let expectedInset = [round, turn, 0, 0, turn, round]
        let rise = round * sin(Double.pi / 4)
        let expectedZ = [d / 2, d / 2 - round + rise, d / 2 - round, -d / 2 + round, -d / 2 + round - rise, -d / 2]
        for ring in 0...5 {
            #expect(close(outline.ringInset[ring], expectedInset[ring], 1e-9))
            #expect(close(outline.ringZ[ring], expectedZ[ring], 1e-9))
        }
        #expect(close(outline.bandLength[CaseOutline.wall], d - 2 * round))
        #expect(close(outline.wrapLength, outline.bandLength.reduce(0, +)))
        #expect(close(outline.bandSin[0], sin(67.5 / 180 * Double.pi)) && close(outline.bandSin[4], -sin(67.5 / 180 * Double.pi)))
        #expect(close(outline.bandCos[CaseOutline.wall], 1) && close(outline.bandSin[CaseOutline.wall], 0))
    }

    // MARK: Camera

    /// The corners of a package's declared box, and for a book the farthest line of its spine's round.
    func extremes(_ spec: PhysicalPackageSpec) -> [(Double, Double, Double)] {
        let w = spec.record.widthMm / 2, h = spec.record.heightMm / 2, d = spec.record.depthMm / 2
        var points: [(Double, Double, Double)] = []
        for x in [-w, w] { for y in [-h, h] { for z in [-d, d] { points.append((x, y, z)) } } }
        if let shape = PackageSolid.bookShape(spec) {
            points.append((-w - shape.bulge, -h, 0))
            points.append((-w - shape.bulge, h, 0))
        }
        return points
    }

    @Test func objectFitsTheStageAtAnyTurn() {
        let renderer = PackageSolidRenderer()
        let stages = [(900.0, 1200.0), (1400.0, 600.0), (800.0, 800.0)]
        for item in [Self.game("gba"), Self.game("ps2"), Self.book, Self.album, Self.game("snes")] {
            let spec = Self.spec(item)
            let record = spec.record
            for (width, height) in stages {
                for yaw in [0.0, 45, 90, 135, 180, -60] {
                    #expect(renderer.pose(width: width, height: height, spec: spec, pitchDegrees: 0, yawDegrees: yaw))
                    // The scale is the fit rule itself.
                    let camera = max(record.widthMm, record.heightMm) * 3.4
                    let reach = max(record.widthMm / 2 + (PackageSolid.bookShape(spec)?.bulge ?? 0), hypot(record.widthMm / 2, record.depthMm / 2))
                    let nearest = camera / (camera - reach)
                    #expect(close(renderer.camera, camera))
                    #expect(close(renderer.pixels, min(width * 0.86 / (2 * reach * nearest), height * 0.86 / (record.heightMm * nearest)), 1e-9))
                    #expect(renderer.centerX == width / 2 && close(renderer.centerY, height * 0.47))
                    // And every corner lands inside 86 percent of the stage about that centre.
                    for (x, y, z) in extremes(spec) {
                        let point = renderer.project(x, y, z)
                        #expect(abs(point.x - width / 2) <= width * 0.43 + 1e-6, "\(item.title) yaw \(yaw) x \(point.x) in \(width)")
                        #expect(abs(point.y - height * 0.47) <= height * 0.43 + 1e-6, "\(item.title) yaw \(yaw) y \(point.y) in \(height)")
                    }
                }
            }
        }
        // No room, no picture.
        #expect(!renderer.pose(width: 0, height: 100, spec: Self.spec(Self.book), pitchDegrees: 0, yawDegrees: 0))
    }

    @Test func projectionOfKnownPoints() {
        let renderer = PackageSolidRenderer()
        let spec = Self.spec(Self.game("gba"))
        renderer.pose(width: 1000, height: 800, spec: spec, pitchDegrees: 0, yawDegrees: 0)
        let px = renderer.pixels, camera = renderer.camera
        #expect(close(camera, 159 * 3.4))
        // The centre of the object is the centre of the stage, at 47 percent of its height.
        let middle = renderer.project(0, 0, 0)
        #expect(close(middle.x, 500, 1e-9) && close(middle.y, 376, 1e-9))
        // In the centre plane a millimetre is `pixels` wide. Nearer the eye it is larger.
        let side = renderer.project(10, -20, 0)
        #expect(close(side.x, 500 + 10 * px, 1e-9) && close(side.y, 376 - 20 * px, 1e-9))
        let near = renderer.project(10, 20, 30)
        let size = camera / (camera - 30) * px
        #expect(close(near.x, 500 + 10 * size, 1e-9) && close(near.y, 376 + 20 * size, 1e-9))

        // A quarter turn brings the spine side (x < 0) to face the eye and the front (z > 0) to the right.
        renderer.pose(width: 1000, height: 800, spec: spec, pitchDegrees: 0, yawDegrees: 90)
        let front = renderer.project(0, 0, 10)
        #expect(close(front.x, 500 + 10 * px, 1e-9) && close(front.y, 376, 1e-9))
        let spine = renderer.project(-10, 0, 0)
        #expect(close(spine.x, 500, 1e-9))

        // Seen from above, the top's near edge drops below its far edge.
        renderer.pose(width: 1000, height: 800, spec: spec, pitchDegrees: -30, yawDegrees: 0)
        #expect(renderer.project(0, -50, 10).y > renderer.project(0, -50, -10).y)
    }

    @Test func lightFormula() {
        let renderer = PackageSolidRenderer()
        renderer.pose(width: 1000, height: 800, spec: Self.spec(Self.game("gba")), pitchDegrees: 0, yawDegrees: 0)
        func expected(_ dot: Double) -> Double { 0.55 + 0.50 * max(0, (dot + 0.25) / 1.25) }
        // Toward the eye, up, right, left and down. Up and right are brighter than down and left.
        #expect(close(renderer.light(0, 0, 1), expected(0.757), 1e-12))
        #expect(close(renderer.light(0, 0, 1), 0.9528, 1e-4))
        #expect(close(renderer.light(0, -1, 0), expected(0.551), 1e-12))
        #expect(close(renderer.light(1, 0, 0), expected(0.351), 1e-12))
        #expect(renderer.light(-1, 0, 0) == 0.55)
        #expect(renderer.light(0, 1, 0) == 0.55)
        #expect(renderer.light(0, -1, 0) > renderer.light(1, 0, 0))
        // A face straight at the light is the brightest there is: 0.55 + 0.5.
        #expect(close(renderer.light(0.351, -0.551, 0.757), 1.05, 1e-3))
        // The light stays with the viewer. Turned a quarter, the spine faces the eye and is lit as the front was.
        renderer.pose(width: 1000, height: 800, spec: Self.spec(Self.game("gba")), pitchDegrees: 0, yawDegrees: 90)
        #expect(close(renderer.light(-1, 0, 0), expected(0.757), 1e-12))
    }

    // MARK: Display list

    @Test func homographyMapsTheCornersOntoTheTarget() throws {
        let rect = CGRect(x: 12, y: 30, width: 200, height: 320)
        let target = [CGPoint(x: 40, y: 22), CGPoint(x: 310, y: 60), CGPoint(x: 290, y: 400), CGPoint(x: 15, y: 350)]
        let map = try #require(PackageHomography(from: rect, to: target[0], target[1], target[2], target[3]))
        let corners = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                       CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
        for (corner, expected) in zip(corners, target) {
            let mapped = map.apply(corner)
            #expect(close(mapped.x, expected.x, 1e-8) && close(mapped.y, expected.y, 1e-8))
            // The layer transform says the same: a row vector (x, y, 0, 1) times the matrix, divided by w.
            let m = map.transform3D
            let w = corner.x * m.m14 + corner.y * m.m24 + m.m44
            #expect(close((corner.x * m.m11 + corner.y * m.m21 + m.m41) / w, expected.x, 1e-8))
            #expect(close((corner.x * m.m12 + corner.y * m.m22 + m.m42) / w, expected.y, 1e-8))
        }
        // The unit square onto a parallelogram needs no perspective.
        let flat = try #require(PackageHomography(from: CGRect(x: 0, y: 0, width: 1, height: 1), to: CGPoint(x: 10, y: 10),
                                                  CGPoint(x: 30, y: 14), CGPoint(x: 34, y: 44), CGPoint(x: 14, y: 40)))
        #expect(close(flat.g, 0, 1e-12) && close(flat.h, 0, 1e-12))
        let center = flat.apply(CGPoint(x: 0.5, y: 0.5))
        #expect(close(center.x, 22, 1e-9) && close(center.y, 27, 1e-9))
        // Four points on a line have no face to map onto.
        #expect(PackageHomography(from: CGRect(x: 0, y: 0, width: 1, height: 1), to: .zero, CGPoint(x: 1, y: 1),
                                  CGPoint(x: 2, y: 2), CGPoint(x: 3, y: 3)) == nil)
    }

    @Test func boxDrawsOnlyTheFacesThatLookAtTheEye() {
        let renderer = PackageSolidRenderer()
        var drawn: [PackageFaceRole] = []
        renderer.drawFace = { _, role, _, _ in drawn.append(role) }
        let content = PackageArtwork.content(Self.game("gba"))

        // At rest: the pool of light, two shadows, then the spine and the front. The spine is on the left.
        var items = renderer.draw(width: 1200, height: 1200, content: content, pitchDegrees: -4, yawDegrees: 18, floorColor: 0x1CFF_FFFF)
        #expect(items.count == 5)
        #expect(drawn == [.spine, .front])
        func middle(_ item: PackageSolidItem) -> Double { item.corners.map(\.x).reduce(0, +) / 4 }
        #expect(middle(items[3]) < middle(items[4]))
        // The front's corners run clockwise from the top left, so the art is not mirrored.
        let front = items[4].corners
        #expect(front[0].x < front[1].x && front[0].y < front[3].y && front[3].x < front[2].x)
        // The front faces up and right of the light less than fully: it is darkened a little, and glossy.
        #expect(items[4].light >> 24 > 0 && items[4].light & 0xFF_FFFF == 0)
        #expect(items[4].pathStrokeWidth == 1.3)

        // Without a floor colour the pool of light is left out.
        items = renderer.draw(width: 1200, height: 1200, content: content, pitchDegrees: -4, yawDegrees: 18)
        #expect(items.count == 4)

        // Turned to the back the same way, the spine is on the right.
        drawn = []
        items = renderer.draw(width: 1200, height: 1200, content: content, pitchDegrees: -4, yawDegrees: 162)
        // The spine's picture is still good, so only the back is drawn.
        #expect(drawn == [.back])
        #expect(items.count == 4)
        #expect(middle(items[2]) > middle(items[3]))
        let back = items[3].corners
        #expect(back[0].x < back[1].x && back[0].y < back[3].y)

        // The pictures are kept until the content or the size changes.
        drawn = []
        renderer.draw(width: 1200, height: 1200, content: content, pitchDegrees: -4, yawDegrees: 162)
        renderer.draw(width: 1203, height: 1203, content: content, pitchDegrees: -4, yawDegrees: 162)
        #expect(drawn.isEmpty)
        renderer.draw(width: 1300, height: 1300, content: content, pitchDegrees: -4, yawDegrees: 162)
        #expect(drawn == [.spine, .back])
        var other = content
        other.title = "Another"
        renderer.draw(width: 1300, height: 1300, content: other, pitchDegrees: -4, yawDegrees: 162)
        #expect(drawn == [.spine, .back, .spine, .back])
    }

    @Test func everyKindBuildsAFrameAtEveryTurn() {
        let renderer = PackageSolidRenderer()
        renderer.drawFace = { _, _, _, _ in }
        for item in [Self.book, Self.comic, Self.album, Self.game("psx"), Self.game("ps2"), Self.game("gba"), Self.spiral, Self.casebound] {
            let content = PackageArtwork.content(item)
            for yaw in stride(from: -180.0, through: 180, by: 15) {
                for pitch in [-22.0, -4, 0, 22] {
                    let items = renderer.draw(width: 900, height: 1100, content: content, pitchDegrees: pitch, yawDegrees: yaw, floorColor: 0x1C00_0000)
                    #expect(items.count >= 2, "\(item.title) at \(yaw), \(pitch)")
                    for entry in items {
                        #expect(entry.path.allSatisfy { $0.x.isFinite && $0.y.isFinite })
                        #expect(entry.corners.isEmpty || entry.corners.count == 4)
                        #expect(entry.homography != nil || !entry.path.isEmpty)
                        if let picture = entry.picture {
                            // A face never reads outside its picture by more than the rounding of its size.
                            #expect(entry.source.minX >= -0.01 && entry.source.maxX <= Double(picture.width) + 0.01)
                            #expect(entry.source.minY >= -0.01 && entry.source.maxY <= Double(picture.height) + 0.01)
                        }
                    }
                }
            }
        }
        // A keep case's front is cut to its rounded outline: 16 points, under a clear sleeve cut the same way.
        let items = renderer.draw(width: 900, height: 1100, content: PackageArtwork.content(Self.game("ps2")), pitchDegrees: -4, yawDegrees: 18)
        let cut = items.filter { $0.clip.count == 16 }
        #expect(cut.count == 2)
        #expect(cut.first?.picture != nil && cut.last?.picture == nil && cut.last?.pathStroke == 0x54FF_FFFF)
        // Seen side-on, its spine wraps the rounds as five strips that are lit on their own and have no hairline.
        let side = renderer.draw(width: 900, height: 1100, content: PackageArtwork.content(Self.game("ps2")), pitchDegrees: -4, yawDegrees: 90)
        #expect(side.filter { $0.homography != nil && $0.path.isEmpty && $0.alpha == 1 }.count == 5)
        #expect(side.filter { $0.clip.count == 16 }.isEmpty)
    }

    // MARK: Motion

    @Test func dragTurnsAndTilts() {
        var motion = PackageMotion(reducedMotion: true)
        #expect(motion.yaw == 18 && motion.pitch == -4)
        // A drag as long as the reach turns the object 100 degrees. There is no limit to the turn.
        motion.drag(dx: 150, dy: 0, reach: 150)
        #expect(close(motion.yaw, 118) && motion.pitch == -4)
        motion.drag(dx: -75, dy: 0, reach: 150)
        #expect(close(motion.yaw, 68))
        for _ in 0..<10 { motion.drag(dx: 150, dy: 0, reach: 150) }
        #expect(close(motion.yaw, 1068, 1e-9))
        // Up tilts by 30 degrees per reach, the other way round from the finger, with resistance past 16.
        motion.drag(dx: 0, dy: -50, reach: 150)
        #expect(close(motion.pitch, 6))
        motion.drag(dx: 0, dy: -75, reach: 150)
        #expect(close(motion.pitch, 6 + 15 * 0.46))
        motion.drag(dx: 0, dy: -1500, reach: 150)
        #expect(motion.pitch == 22)
        motion.drag(dx: 0, dy: 3000, reach: 150)
        #expect(motion.pitch == -22)
    }

    @Test func releaseCoastsAndSlowsAsComposeDoes() {
        var motion = PackageMotion(reducedMotion: false, idleTurn: false)
        motion.touchDown()
        motion.drag(dx: 30, dy: 0, reach: 150)
        let start = motion.yaw
        // 300 points a second over a reach of 150 is 200 degrees a second.
        motion.release(velocityX: 300, reach: 150)
        #expect(motion.isMoving && close(motion.yawVelocity, 200))
        for _ in 0..<60 { motion.step(1.0 / 60) }
        #expect(close(motion.yawVelocity, 200 * exp(-5.25), 1e-6))
        #expect(close(motion.yaw, start + 200 / 5.25 * (1 - exp(-5.25)), 1e-6))
        // It stops when the speed is under 0.1 degrees a second, which is ln(2000) / 5.25 seconds in.
        for _ in 0..<60 { motion.step(1.0 / 60) }
        #expect(!motion.isMoving && motion.yawVelocity == 0)
        #expect(close(motion.yaw, start + (200 - 0.1) / 5.25, 1e-6))

        // The speed is capped at 900 degrees a second, either way.
        motion.release(velocityX: 5000, reach: 150)
        #expect(motion.yawVelocity == 900)
        motion.release(velocityX: -5000, reach: 150)
        #expect(motion.yawVelocity == -900)
        // A touch stops it at once.
        motion.step(0.1)
        let held = motion.yaw
        motion.touchDown()
        #expect(!motion.isMoving)
        motion.step(0.5)
        #expect(motion.yaw == held)
    }

    @Test func tiltPastTheSoftLimitSpringsBack() {
        var motion = PackageMotion(reducedMotion: false, idleTurn: false)
        motion.touchDown()
        motion.drag(dx: 0, dy: -3000, reach: 150)
        #expect(motion.pitch == 22)
        motion.release(velocityX: 0, reach: 150)
        #expect(motion.isMoving)
        motion.step(1.0 / 60)
        #expect(motion.pitch < 22 && motion.pitch > 16)
        // Damping .72 lets it pass the limit a little before it settles there.
        var lowest = motion.pitch
        for _ in 0..<240 {
            motion.step(1.0 / 60)
            lowest = min(lowest, motion.pitch)
        }
        #expect(lowest < 16 && lowest > 15)
        #expect(motion.pitch == 16 && !motion.isMoving)

        // A tilt inside the limit stays where it was left. It does not go back to rest.
        motion.touchDown()
        motion.drag(dx: 0, dy: 30, reach: 150)
        motion.release(velocityX: 0, reach: 150)
        #expect(close(motion.pitch, 10) && !motion.isMoving)
    }

    @Test func openingMotionEndsAtRest() {
        var motion = PackageMotion(reducedMotion: false)
        // It starts 26 degrees short of rest.
        #expect(motion.yaw == -8 && motion.pitch == -4 && motion.isMoving)
        #expect(PackageMotion.introYaw(at: 0) == -8)
        #expect(close(PackageMotion.introYaw(at: 1.5), 25))
        #expect(close(PackageMotion.introYaw(at: 4.9), 11))
        #expect(close(PackageMotion.introYaw(at: 7.3), 18, 1e-6) && PackageMotion.introYaw(at: 8) == 18)
        // Ease in and out: slow at both ends, half way at about 0.42 of the time for Compose's curve.
        #expect(PackageMotion.fastOutSlowIn(0) == 0 && PackageMotion.fastOutSlowIn(1) == 1)
        #expect(PackageMotion.fastOutSlowIn(0.1) < 0.05 && PackageMotion.fastOutSlowIn(0.9) > 0.97)
        #expect(close(PackageMotion.fastOutSlowIn(0.5), 0.7758, 2e-3))

        var highest = motion.yaw, lowestAfter = 100.0
        var time = 0.0
        while motion.isMoving && time < 20 {
            motion.step(1.0 / 60)
            time += 1.0 / 60
            highest = max(highest, motion.yaw)
            if time > 1.5 { lowestAfter = min(lowestAfter, motion.yaw) }
        }
        #expect(close(time, 7.3, 0.02))
        #expect(close(highest, 25, 0.01) && close(lowestAfter, 11, 0.01))
        #expect(motion.yaw == 18 && motion.pitch == -4 && !motion.isMoving)

        // The first touch stops it for good.
        var touched = PackageMotion(reducedMotion: false)
        touched.step(0.5)
        let stopped = touched.yaw
        #expect(stopped > -8 && stopped < 18)
        touched.touchDown()
        #expect(!touched.isMoving)
        touched.step(3)
        #expect(touched.yaw == stopped)
        // A touch that never became a drag leaves it there.
        #expect(!touched.isMoving)
    }

    @Test func reducedMotionOnlyFollowsTheFinger() {
        var motion = PackageMotion(reducedMotion: true)
        // No opening turn.
        #expect(motion.yaw == 18 && !motion.isMoving)
        motion.touchDown()
        motion.drag(dx: 60, dy: -3000, reach: 150)
        #expect(close(motion.yaw, 58) && motion.pitch == 22)
        // No inertia, and a tilt past the limit snaps back.
        motion.release(velocityX: 2000, reach: 150)
        #expect(!motion.isMoving && motion.yawVelocity == 0)
        #expect(close(motion.yaw, 58) && motion.pitch == 16)
        // The screen reader's actions land at once.
        motion.rotateRight()
        #expect(close(motion.yaw, 103) && !motion.isMoving)
        motion.reset()
        #expect(motion.yaw == 18 && motion.pitch == -4 && !motion.isMoving)
    }

    @Test func screenReaderActions() {
        var motion = PackageMotion(reducedMotion: true)
        motion.rotateLeft()
        #expect(motion.yaw == -27)
        motion.rotateRight()
        motion.rotateRight()
        #expect(motion.yaw == 63)
        // Up is a lower tilt angle, as on Android. Both ways stop at the soft limit.
        motion.tiltUp()
        #expect(motion.pitch == -10)
        motion.tiltUp()
        motion.tiltUp()
        #expect(motion.pitch == -16)
        for _ in 0..<7 { motion.tiltDown() }
        #expect(motion.pitch == 16)

        // With motion on, an action springs there: damping .78, stiffness 260.
        var moving = PackageMotion(reducedMotion: false, idleTurn: false)
        moving.rotateRight()
        #expect(moving.isMoving && moving.yaw == 18)
        moving.step(0.1)
        #expect(moving.yaw > 18 && moving.yaw < 63)
        for _ in 0..<180 { moving.step(1.0 / 60) }
        #expect(moving.yaw == 63 && !moving.isMoving)
        moving.reset()
        for _ in 0..<180 { moving.step(1.0 / 60) }
        #expect(moving.yaw == 18 && moving.pitch == -4 && !moving.isMoving)
    }

    @Test func viewSpeaksAsAndroidDoes() {
        let view = PackageSolidView(content: PackageArtwork.content(Self.game("gba")), reducedMotion: true)
        view.title = "Golden Sun"
        #expect(view.isAccessibilityElement)
        #expect(view.accessibilityIdentifier == "package-object")
        #expect(view.accessibilityLabel == "Golden Sun, interactive physical package. Drag horizontally to inspect the front, spine, and back.")
        #expect(view.accessibilityValue == "yaw 18, pitch -4")
        #expect(view.accessibilityCustomActions?.map(\.name) == ["Rotate left", "Rotate right", "Tilt up", "Tilt down"])
        let actions = view.accessibilityCustomActions ?? []
        #expect(actions[0].actionHandler?(actions[0]) == true)
        #expect(view.accessibilityValue == "yaw -27, pitch -4")
        #expect(actions[3].actionHandler?(actions[3]) == true)
        #expect(view.accessibilityValue == "yaw -27, pitch 2")
        #expect(view.accessibilityActivate())
        #expect(view.accessibilityValue == "yaw 18, pitch -4")
        #expect(PackageSolidView.poseText(yaw: 377.6, pitch: -3.5) == "yaw 378, pitch -4")

        // Inside a scroller a drag that starts more up or down than sideways is the page's.
        #expect(PackageSolidView.yields(dx: 3, dy: -9))
        #expect(!PackageSolidView.yields(dx: 9, dy: 3))
        #expect(!PackageSolidView.yields(dx: 5, dy: 5))
    }

    // MARK: Pictures for review

    /// Draws each sample package at four turns and saves one sheet per package. It runs only when
    /// asked: `TEST_RUNNER_PACKAGE_SOLID_SHOTS=<folder> xcodebuild test-without-building ...`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PACKAGE_SOLID_SHOTS"] != nil))
    func reviewSheets() throws {
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PACKAGE_SOLID_SHOTS"] ?? NSTemporaryDirectory())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let samples: [(String, ShelfItem)] = [
            ("book", Self.book), ("comic", Self.comic), ("cd", Self.album), ("ps1", Self.game("psx")),
            ("ps2", Self.game("ps2")), ("gba", Self.game("gba")), ("spiral", Self.spiral),
        ]
        let poses: [(Double, Double)] = [(18, -4), (100, -4), (180, -4), (-60, -4), (40, 16), (-150, -16)]
        let cell = CGSize(width: 300, height: 340)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: cell.width * 3, height: cell.height * 2)
        window.windowLevel = .alert + 1
        let root = UIViewController()
        root.view.backgroundColor = UIColor(red: 0.07, green: 0.08, blue: 0.09, alpha: 1)
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }

        for (name, item) in samples {
            root.view.subviews.forEach { $0.removeFromSuperview() }
            let spec = Self.spec(item)
            let content = PackageArtwork.content(item, cover: Self.art("FRONT", ratio: spec.faceRatio, hue: 0.58),
                                                 spine: Self.art("SPINE", ratio: spec.depthRatio, hue: 0.08),
                                                 back: Self.art("BACK", ratio: spec.faceRatio, hue: 0.33), materialColor: 0xFF2F_5D8A)
            for (index, pose) in poses.enumerated() {
                let view = PackageSolidView(content: content, reducedMotion: true)
                // The faces mark themselves, so a mirrored or misplaced one shows.
                view.renderer.drawFace = { context, role, rect, content in Self.markedFace(context, role, rect, content) }
                view.floorColor = 0x1CFF_FFFF
                view.frame = CGRect(x: Double(index % 3) * cell.width, y: Double(index / 3) * cell.height, width: cell.width, height: cell.height)
                root.view.addSubview(view)
                view.hold(pitch: pose.1, yaw: pose.0)
                view.layoutIfNeeded()
            }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            let bounds = CGRect(origin: .zero, size: window.frame.size)
            let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
                root.view.drawHierarchy(in: bounds, afterScreenUpdates: true)
            }
            try #require(image.pngData()).write(to: folder.appendingPathComponent("\(name).png"))
        }
    }

    /// A stand-in for artwork: a tinted card with its name, a red mark in the top left corner and
    /// a white bar along the bottom.
    static func art(_ name: String, ratio: Double, hue: Double) -> CGImage? {
        let height = 900.0, width = max(height * ratio, 24)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            UIColor(hue: hue, saturation: 0.55, brightness: 0.75, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width * 0.3, height: width * 0.3))
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: height * 0.94, width: width, height: height * 0.06))
            let narrow = ratio < 0.3
            let size = narrow ? width * 0.7 : width * 0.22
            let text = NSAttributedString(string: name, attributes: [.font: UIFont.boldSystemFont(ofSize: size), .foregroundColor: UIColor.white])
            let box = text.size()
            let canvas = context.cgContext
            canvas.translateBy(x: width / 2, y: height / 2)
            // A spine's lettering reads from the top down.
            if narrow { canvas.rotate(by: .pi / 2) }
            text.draw(at: CGPoint(x: -box.width / 2, y: -box.height / 2))
        }.cgImage
    }

    /// Draws a face as its art, or as a plain card with the face's name.
    static func markedFace(_ context: CGContext, _ role: PackageFaceRole, _ rect: CGRect, _ content: PackageFaceContent) {
        let image: CGImage? = switch role {
        case .front: content.cover
        case .spine: content.spine
        case .back: content.back
        default: nil
        }
        if let image {
            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: rect.size))
            context.restoreGState()
            return
        }
        let names: [PackageFaceRole: String] = [.top: "TOP", .bottom: "BOTTOM", .foreEdge: "FORE"]
        context.setFillColor(UIColor(white: 0.82, alpha: 1).cgColor)
        context.fill(rect)
        context.setFillColor(UIColor.red.cgColor)
        context.fill(CGRect(x: rect.minX, y: rect.minY, width: min(rect.width, rect.height) * 0.4, height: min(rect.width, rect.height) * 0.4))
        UIGraphicsPushContext(context)
        let size = min(rect.width, rect.height) * 0.6
        NSAttributedString(string: names[role] ?? "", attributes: [.font: UIFont.boldSystemFont(ofSize: size), .foregroundColor: UIColor.black])
            .draw(at: CGPoint(x: rect.midX - size, y: rect.midY - size * 0.6))
        UIGraphicsPopContext()
    }
}
