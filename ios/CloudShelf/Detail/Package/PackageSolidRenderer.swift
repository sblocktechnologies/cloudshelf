import CoreGraphics
import Foundation

// Android's PackageSolid.kt, function by function. Lengths are millimetres until `project`,
// which turns them into pixels. Android replays each face through a perspective matrix on a
// canvas. Here a frame is a display list instead (see PackageSolidItem), which PackageSolidView
// shows with one layer per entry.

/// How a bound book differs from a plain box, in millimetres. Two cover boards hold a block of
/// pages. A hardback's boards are thick and stand proud of the pages on three sides, and its
/// spine is rounded. A paperback's cover is thin, flush with the pages, and its spine is nearly flat.
/// The round of the spine sits outside the declared width, so the covers keep their exact size.
nonisolated struct BookShape: Equatable, Sendable {
    var board: Double
    var overhang: Double
    var bulge: Double
}

nonisolated enum PackageSolid {
    // The light sits above and to the right of the viewer. Both vectors are unit length, in view
    // space (x right, y down, z toward the viewer). Half is halfway between the light and the eye.
    static let lightX = 0.351, lightY = -0.551, lightZ = 0.757
    static let halfX = 0.187, halfY = -0.294, halfZ = 0.937
    static let ambient = 0.55
    static let diffuse = 0.50
    static let cameraDistance = 3.4
    static let spineStrips = 8
    static let knuckleStrips = 8
    static let sleeveLift = 0.35
    static let sleeveRim: UInt32 = 0x54FF_FFFF
    static let clearEdge: UInt32 = 0x60FF_FFFF
    static let knuckleColor: UInt32 = 0xFFD6_E0E4
    static let pageBase: UInt32 = 0xFFED_E5D2
    static let tabsCd = [0.16, 0.84]
    static let tabsPs = [0.14, 0.5, 0.86]

    /// Keys of the cached pictures that are not one of the six faces.
    static let pageFore = 10, pageTop = 11
    static let shellFront = 30, shellSpine = 31, shellFore = 32, shellTop = 33, shellBottom = 34

    /// Bound books, comics and bound notebooks are books. Every other package is a closed box.
    static func bookShape(_ spec: PhysicalPackageSpec) -> BookShape? {
        let depth = spec.record.depthMm
        let hardback = BookShape(board: min(2.4, depth * 0.12), overhang: min(3, spec.record.heightMm * 0.016),
                                 bulge: min(max(depth * 0.15, 0.8), 3.6))
        let paperback = BookShape(board: min(0.4, depth * 0.05), overhang: 0, bulge: min(0.9, depth * 0.05))
        switch spec.kind {
        case .boundBook: return hardback
        case .notebookBound: return spec.bindingStyle == "casebound" ? hardback : paperback
        case .comicBook: return paperback
        default: return nil
        }
    }

    /// How strongly a cover catches the light, from 0 (cloth, card) to about .3 (a clear plastic sleeve).
    static func coverGloss(_ spec: PhysicalPackageSpec) -> Double {
        if spec.kind.isKeepCase || spec.kind.isJewelCase { return 0.30 }
        if spec.kind == .notebookBound || spec.kind == .notebookSpiral { return 0.05 }
        if spec.kind.isCarton { return 0.12 }
        return 0.16
    }

    /// A turn in degrees brought into -180 up to 180.
    static func normalizedPackageRotation(_ degrees: Double) -> Double {
        let normalized = (degrees + 180).truncatingRemainder(dividingBy: 360)
        return (normalized < 0 ? normalized + 360 : normalized) - 180
    }

    /// Android's `packageConstructionColor`: the plastic or card a kind is made of.
    static func constructionColor(_ kind: PhysicalPackageKind) -> UInt32 {
        switch kind {
        case .ps2KeepCase: 0xFF10_2B56
        case .ps1JewelCase: 0xFF66_7174
        case .cdJewelCase: 0xFFBA_C5CA
        case .movieKeepCase: 0xFF24_4E68
        case .gameKeepCase: 0xFF30_3738
        case .ndsKeepCase, .ndsPokewalkerCarton: 0xFF20_2627
        case .gbaCarton: 0xFF31_5C50
        case .gbCarton: 0xFF34_3839
        case .gbcCarton: 0xFF4B_4058
        case .snesCarton: 0xFF5A_4635
        case .sfcCarton: 0xFF67_5D50
        case .blurayBoxSet: 0xFF3D_1027
        case .boundBook, .comicBook, .notebookBound, .notebookSpiral: 0xFF6D_3528
        case .collectionSleeve, .generic: 0xFF41_4747
        }
    }

    static func argb(_ alpha: Int, _ red: Int, _ green: Int, _ blue: Int) -> UInt32 {
        func byte(_ value: Int) -> UInt32 { UInt32(min(max(value, 0), 255)) }
        return byte(alpha) << 24 | byte(red) << 16 | byte(green) << 8 | byte(blue)
    }

    static func cgColor(_ argb: UInt32) -> CGColor {
        CGColor(srgbRed: Double(argb >> 16 & 0xff) / 255, green: Double(argb >> 8 & 0xff) / 255,
                blue: Double(argb & 0xff) / 255, alpha: Double(argb >> 24 & 0xff) / 255)
    }

    /// Android's `shade`: always opaque.
    static func shade(_ color: UInt32, _ factor: Double) -> UInt32 {
        PackageColors.shade(color, factor) | 0xFF00_0000
    }
}

/// Maps a rectangle onto four points with perspective, as Android's `Matrix.setPolyToPoly` does:
/// x' = (a x + b y + c) / (g x + h y + 1), y' = (d x + e y + f) / (g x + h y + 1).
nonisolated struct PackageHomography: Equatable, Sendable {
    var a = 1.0, b = 0.0, c = 0.0
    var d = 0.0, e = 1.0, f = 0.0
    var g = 0.0, h = 0.0

    /// The corners of `rect` go to `p0` (top left), `p1` (top right), `p2` (bottom right) and
    /// `p3` (bottom left). Nil when the four points have no area to map onto.
    init?(from rect: CGRect, to p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint) {
        guard rect.width > 0, rect.height > 0 else { return nil }
        // The unit square first.
        let dx1 = p1.x - p2.x, dx2 = p3.x - p2.x, sx = p0.x - p1.x + p2.x - p3.x
        let dy1 = p1.y - p2.y, dy2 = p3.y - p2.y, sy = p0.y - p1.y + p2.y - p3.y
        let det = dx1 * dy2 - dx2 * dy1
        guard det.isFinite, abs(det) > 1e-9 else { return nil }
        let ug = (sx * dy2 - dx2 * sy) / det
        let uh = (dx1 * sy - sx * dy1) / det
        let ua = p1.x - p0.x + ug * p1.x, ub = p3.x - p0.x + uh * p3.x
        let ud = p1.y - p0.y + ug * p1.y, ue = p3.y - p0.y + uh * p3.y
        // Then the rectangle onto the unit square.
        let w = rect.width, t = rect.height, x = rect.minX, y = rect.minY
        let scale = 1 - ug * x / w - uh * y / t
        guard scale.isFinite, abs(scale) > 1e-9 else { return nil }
        a = ua / w / scale
        b = ub / t / scale
        c = (p0.x - ua * x / w - ub * y / t) / scale
        d = ud / w / scale
        e = ue / t / scale
        f = (p0.y - ud * x / w - ue * y / t) / scale
        g = ug / w / scale
        h = uh / t / scale
        guard [a, b, c, d, e, f, g, h].allSatisfy(\.isFinite) else { return nil }
    }

    func apply(_ point: CGPoint) -> CGPoint {
        let w = g * point.x + h * point.y + 1
        return CGPoint(x: (a * point.x + b * point.y + c) / w, y: (d * point.x + e * point.y + f) / w)
    }
}

/// One entry of a frame's display list, in Android's canvas order. Screen lengths are pixels.
///
/// An entry is a path, a face, or both. The path is drawn first, straight on screen: the
/// hairline under a face's outline, or the whole of a small plain face. The face is a rectangle
/// of a picture (or of one colour) carried onto four screen points, with its light on top.
nonisolated struct PackageSolidItem {
    /// A closed outline on screen. Empty for none.
    var path: [CGPoint] = []
    var pathFill: UInt32 = 0
    var pathStroke: UInt32 = 0
    var pathStrokeWidth = 0.0

    /// Where the corners of `source` land: top left, top right, bottom right, bottom left. Nil for a path alone.
    var homography: PackageHomography?
    var corners: [CGPoint] = []
    /// The part of the picture this face shows, in the picture's pixels.
    var source = CGRect.zero
    var picture: CGImage?
    /// The fill when there is no picture. 0 for none.
    var color: UInt32 = 0
    /// An outline inside `source` the face is cut to. Empty for the whole rectangle.
    var clip: [CGPoint] = []
    /// The light: black or white at some alpha over the face. 0 for none.
    var light: UInt32 = 0
    /// A narrow strip's glint: white at some alpha over the face. 0 for none.
    var glint: UInt32 = 0
    /// The soft band of light across a glossy face: its alpha, and how far it has slid, in face widths.
    var glossAlpha = 0.0
    var glossShift = 0.0
    var alpha = 1.0
}

/// Draws one package as a lit solid seen in perspective. Each flat face is drawn once into an
/// image, then placed through a perspective mapping on every frame.
///
/// The solid is convex pieces drawn back to front: a box is one piece; a book is two boards,
/// a page block and a spine. Faces that point away from the eye are skipped, so no two drawn
/// faces of one piece overlap and no depth sort is needed inside a piece.
///
/// Not thread safe: use one renderer per view and call it from one thread.
nonisolated final class PackageSolidRenderer {
    /// The last frame's display list.
    private(set) var items: [PackageSolidItem] = []
    /// What draws a cover, spine or side. Tests swap it to mark each face.
    var drawFace: (CGContext, PackageFaceRole, CGRect, PackageFaceContent) -> Void = { context, role, rect, content in
        PackageFaceDrawing.drawFace(context, role: role, rect: rect, content: content)
    }

    private var pictures: [Int: CGImage] = [:]
    private var pictureContent: PackageFaceContent?
    private var pictureScale = 0.0
    private var arcX: [Double] = []
    private var arcZ: [Double] = []
    private var arcDepth = 0.0
    private var arcBulge = 0.0
    private var softShadow: CGImage?
    private var floorLight: CGImage?
    private var floorLightColor: UInt32 = 0

    private var cosX = 1.0, sinX = 0.0, cosY = 1.0, sinY = 0.0
    private(set) var camera = 1.0
    /// Pixels per millimetre at the object's centre.
    private(set) var pixels = 1.0
    private(set) var centerX = 0.0, centerY = 0.0
    private var eyeX = 0.0, eyeY = 0.0, eyeZ = 0.0
    private var gloss = 0.0
    private var viewX = 0.0, viewY = 0.0, viewZ = 0.0
    private var target = [CGPoint](repeating: .zero, count: 4)
    private let outline = CaseOutline()

    /// How a face is cut. The outline and the box lie in the face's own plane.
    private enum Clip {
        case none
        /// The case outline, inset, at a depth.
        case outline(z: Double, inset: Double)
        /// A rectangle given by two opposite corners.
        case box(Double, Double, Double, Double, Double, Double)
    }

    private static let gradientSize = 256

    /// Builds the frame. `floorColor` is a soft pool of light on the surface under the object, or
    /// 0 for none. On a dark screen a shadow needs it to be seen at all.
    @discardableResult
    func draw(width: Double, height: Double, content: PackageFaceContent, pitchDegrees: Double, yawDegrees: Double,
              floorColor: UInt32 = 0) -> [PackageSolidItem] {
        items.removeAll(keepingCapacity: true)
        guard pose(width: width, height: height, spec: content.spec, pitchDegrees: pitchDegrees, yawDegrees: yawDegrees) else { return items }
        let record = content.spec.record
        let w = record.widthMm, h = record.heightMm, d = record.depthMm
        let shape = PackageSolid.bookShape(content.spec)
        let bulge = shape?.bulge ?? 0

        if pictureContent != content || abs(pictureScale - pixels) > pixels * 0.004 {
            pictures.removeAll(keepingCapacity: true)
            pictureContent = content
            pictureScale = pixels
        }
        let edge = PackageSolid.shade(PackageColors.configured(content.spec, artworkColor: content.materialColor), 0.5)

        floor(w, h, floorColor)
        shadow(w, h, d, bulge)
        if let shape {
            book(content, shape, w, h, d, edge)
        } else if content.spec.kind.isKeepCase {
            keepCase(content, w, h, d)
        } else if content.spec.kind.isJewelCase {
            jewelCase(content, w, h, d)
        } else {
            box(content, w, h, d, edge)
        }
        return items
    }

    /// Sets the camera, the fit and the turn. False when the stage has no room for the object.
    @discardableResult
    func pose(width: Double, height: Double, spec: PhysicalPackageSpec, pitchDegrees: Double, yawDegrees: Double) -> Bool {
        let w = spec.record.widthMm, h = spec.record.heightMm, d = spec.record.depthMm
        let bulge = PackageSolid.bookShape(spec)?.bulge ?? 0
        // Fit the object at any turn: its widest reach from the centre, enlarged by perspective.
        camera = max(w, h) * PackageSolid.cameraDistance
        let reach = max(w / 2 + bulge, hypot(w / 2, d / 2))
        let nearest = camera / (camera - reach)
        pixels = min(width * 0.86 / (2 * reach * nearest), height * 0.86 / (h * nearest))
        guard pixels > 0, pixels.isFinite else { return false }
        centerX = width / 2
        centerY = height * 0.47
        let pitch = pitchDegrees / 180 * .pi
        let yaw = PackageSolid.normalizedPackageRotation(yawDegrees) / 180 * .pi
        cosX = cos(pitch); sinX = sin(pitch); cosY = cos(yaw); sinY = sin(yaw)
        // The eye, turned back into the object's own space. Used to tell which faces look at it.
        eyeX = -camera * sinY
        eyeY = camera * cosY * sinX
        eyeZ = camera * cosY * cosX
        gloss = PackageSolid.coverGloss(spec)
        return true
    }

    /// A closed case, carton or sleeve: six faces, of which at most three face the eye.
    private func box(_ content: PackageFaceContent, _ w: Double, _ h: Double, _ d: Double, _ edge: UInt32) {
        let hw = w / 2, hh = h / 2, hd = d / 2
        face(-hw, -hh, -hd, w, 0, 0, 0, 0, d, 0, -1, 0, facePicture(content, .top, w, d), 0, edge, 0)
        face(-hw, hh, hd, w, 0, 0, 0, 0, -d, 0, 1, 0, facePicture(content, .bottom, w, d), 0, edge, 0)
        face(hw, -hh, hd, 0, 0, -d, 0, h, 0, 1, 0, 0, facePicture(content, .foreEdge, d, h), 0, edge, gloss * 0.4)
        face(-hw, -hh, -hd, 0, 0, d, 0, h, 0, -1, 0, 0, facePicture(content, .spine, d, h), 0, edge, gloss * 0.6)
        face(hw, -hh, -hd, -w, 0, 0, 0, h, 0, 0, 0, -1, facePicture(content, .back, w, h), 0, edge, gloss)
        face(-hw, -hh, hd, w, 0, 0, 0, h, 0, 0, 0, 1, facePicture(content, .front, w, h), 0, edge, gloss)
    }

    /// A plastic keep case (DVD, PS2, DS, movie). Seen from the front its outline has rounded
    /// corners, rounder at the opening than at the hinge. Every edge is rounded too: the outline is
    /// swept back through the depth in five bands (two for the round on each face, one flat wall).
    /// The insert wraps the spine, so the spine drawing runs over its rounds as narrow strips, each
    /// lit on its own. A clear sleeve stands a little proud of the front and back and carries the
    /// gloss, so the light slides over the art instead of being painted into it.
    private func keepCase(_ content: PackageFaceContent, _ w: Double, _ h: Double, _ d: Double) {
        let hw = w / 2, hh = h / 2, hd = d / 2
        let round = min(2.2, d * 0.16)
        let spineCorner = round * 1.05
        let foreCorner = max(round * 1.05, min(w, h) * 0.034)
        outline.build(w, h, d, round: round, spineCorner: spineCorner, foreCorner: foreCorner)
        let plastic = PackageSolid.shade(PackageSolid.constructionColor(content.spec.kind), 0.92)
        let dark = PackageSolid.shade(plastic, 0.6)
        let plasticShine = gloss * 0.9
        let o = outline
        let count = o.count
        let inset = o.ringInset
        let ringZ = o.ringZ

        // The rounds and corners, in the case's own plastic.
        for i in 0..<count {
            let side = o.side[i]
            if side == CaseOutline.spine { continue }
            let j = i + 1 == count ? 0 : i + 1
            for band in 0..<CaseOutline.bands {
                if band == CaseOutline.wall && side != CaseOutline.corner { continue }
                let a = inset[band], b = inset[band + 1]
                let c = o.bandCos[band]
                flat(o.x[i] - o.nx[i] * a, o.y[i] - o.ny[i] * a, ringZ[band],
                     o.x[j] - o.nx[j] * a, o.y[j] - o.ny[j] * a, ringZ[band],
                     o.x[j] - o.nx[j] * b, o.y[j] - o.ny[j] * b, ringZ[band + 1],
                     o.x[i] - o.nx[i] * b, o.y[i] - o.ny[i] * b, ringZ[band + 1],
                     o.sx[i] * c, o.sy[i] * c, o.bandSin[band], plastic, plasticShine)
            }
        }

        // The flat walls of the top, the opening and the bottom carry their own drawings.
        let px = pixels
        for i in 0..<count {
            let j = i + 1 == count ? 0 : i + 1
            let back = ringZ[CaseOutline.wall + 1]
            let front = ringZ[CaseOutline.wall]
            switch o.side[i] {
            case CaseOutline.top:
                face(o.x[i], -hh, back, o.x[j] - o.x[i], 0, 0, 0, 0, front - back, 0, -1, 0,
                     facePicture(content, .top, w, d), 0, dark, 0,
                     sourceLeft: (o.x[i] + hw) * px, sourceRight: (o.x[j] + hw) * px,
                     sourceTop: (back + hd) * px, sourceBottom: (front + hd) * px)
            case CaseOutline.bottom:
                face(o.x[j], hh, front, o.x[i] - o.x[j], 0, 0, 0, 0, back - front, 0, 1, 0,
                     facePicture(content, .bottom, w, d), 0, dark, 0,
                     sourceLeft: (o.x[j] + hw) * px, sourceRight: (o.x[i] + hw) * px,
                     sourceTop: (hd - front) * px, sourceBottom: (hd - back) * px)
            case CaseOutline.fore:
                face(hw, o.y[i], front, 0, 0, back - front, 0, o.y[j] - o.y[i], 0, 1, 0, 0,
                     facePicture(content, .foreEdge, d, h), 0, dark, gloss * 0.4,
                     sourceLeft: (hd - front) * px, sourceRight: (hd - back) * px,
                     sourceTop: (o.y[i] + hh) * px, sourceBottom: (o.y[j] + hh) * px)
            case CaseOutline.spine:
                spineWrap(content, bottom: i, top: j, w, h, d)
            default:
                break
            }
        }

        // Front and back: the insert under the clear sleeve, which stands a little proud of it.
        let lift = PackageSolid.sleeveLift
        if eyeZ > hd {
            face(-hw, -hh, hd, w, 0, 0, 0, h, 0, 0, 0, 1, facePicture(content, .front, w, h), 0, dark, 0,
                 clip: .outline(z: hd, inset: inset[0]))
            face(-hw, -hh, hd + lift, w, 0, 0, 0, h, 0, 0, 0, 1, nil, 0, PackageSolid.sleeveRim, gloss * 1.25,
                 clip: .outline(z: hd + lift, inset: inset[0]), clear: true)
        } else if eyeZ < -hd {
            face(hw, -hh, -hd, -w, 0, 0, 0, h, 0, 0, 0, -1, facePicture(content, .back, w, h), 0, dark, 0,
                 clip: .outline(z: -hd, inset: inset[0]))
            face(hw, -hh, -hd - lift, -w, 0, 0, 0, h, 0, 0, 0, -1, nil, 0, PackageSolid.sleeveRim, gloss * 1.25,
                 clip: .outline(z: -hd - lift, inset: inset[0]), clear: true)
        }
    }

    /// The spine of a keep case, from the back's round over the flat to the front's round. The
    /// spine drawing is laid along that path as one strip per band, so it bends with the plastic.
    private func spineWrap(_ content: PackageFaceContent, bottom: Int, top: Int, _ w: Double, _ h: Double, _ d: Double) {
        let hw = w / 2, hh = h / 2
        let inset = outline.ringInset
        let ringZ = outline.ringZ
        let yTop = outline.y[top]
        let yBottom = outline.y[bottom]
        let total = outline.wrapLength
        let spineWidth = d * pixels
        var along = 0.0
        // From the back (the last band) to the front (the first), as the drawing runs.
        for step in 0..<CaseOutline.bands {
            let band = CaseOutline.bands - 1 - step
            let fromX = -hw + inset[band + 1]
            let fromZ = ringZ[band + 1]
            let length = outline.bandLength[band]
            // Every strip but the last runs a little under the next one, so no gap can open between them.
            let lap = step < CaseOutline.bands - 1 ? 1.08 : 1
            let dx = (inset[band] - inset[band + 1]) * lap
            let dz = (ringZ[band] - ringZ[band + 1]) * lap
            face(fromX, yTop, fromZ, dx, 0, dz, 0, yBottom - yTop, 0,
                 -outline.bandCos[band], 0, outline.bandSin[band], facePicture(content, .spine, d, h), 0, 0, gloss * 0.6,
                 sourceLeft: spineWidth * along / total, sourceRight: spineWidth * (along + length * lap) / total, strip: true,
                 sourceTop: (yTop + hh) * pixels, sourceBottom: (yBottom + hh) * pixels)
            along += length
        }
    }

    /// A CD jewel case (and a PlayStation one). It is clear plastic with thin, hard edges. Inside
    /// it, and drawn first, are the tray and the paper: the booklet under the lid, the back insert
    /// behind the tray, and the insert's spine strips at both ends. Then the clear shell goes over
    /// them, faintly tinted, with a line of light along each edge and the lid's details: the hinge
    /// rib, the tabs that hold the booklet, and the seam where the lid meets the base. Two hinge
    /// knuckles stand at the top and bottom of the hinge.
    private func jewelCase(_ content: PackageFaceContent, _ w: Double, _ h: Double, _ d: Double) {
        let hw = w / 2, hh = h / 2, hd = d / 2
        let wall = min(0.8, d * 0.08)
        let lid = min(1.6, d * 0.16)
        let base = min(1.2, d * 0.12)
        let left = -hw + wall, right = hw - wall
        let top = -hh + wall, bottom = hh - wall
        let back = -hd + base, front = hd - lid
        let tray = PackageSolid.shade(PackageSolid.constructionColor(content.spec.kind), 0.55)
        // From behind and away from the hinge, the knuckles are hidden by what is inside.
        let knucklesBehind = eyeZ < 0 && eyeX > -hw
        if knucklesBehind { knuckles(w, h, d, lid) }

        face(-hw, -hh, front, w, 0, 0, 0, h, 0, 0, 0, 1, facePicture(content, .front, w, h), 0, tray, 0,
             clip: .box(left, top, front, right, bottom, front))
        face(hw, -hh, back, -w, 0, 0, 0, h, 0, 0, 0, -1, facePicture(content, .back, w, h), 0, tray, 0,
             clip: .box(left, top, back, right, bottom, back))
        // The back insert folds round both ends of the tray, so its spine shows at each end.
        face(left, -hh, -hd, 0, 0, d, 0, h, 0, -1, 0, 0, facePicture(content, .spine, d, h), 0, tray, 0,
             clip: .box(left, top, back, left, bottom, front))
        face(right, -hh, hd, 0, 0, -d, 0, h, 0, 1, 0, 0, facePicture(content, .spine, d, h), 0, tray, 0,
             clip: .box(right, top, back, right, bottom, front))
        face(-hw, top, -hd, w, 0, 0, 0, 0, d, 0, -1, 0, facePicture(content, .top, w, d), 0, tray, 0,
             clip: .box(left, top, back, right, top, front))
        face(-hw, bottom, hd, w, 0, 0, 0, 0, -d, 0, 1, 0, facePicture(content, .bottom, w, d), 0, tray, 0,
             clip: .box(left, bottom, back, right, bottom, front))

        // The clear shell.
        let clearEdge = PackageSolid.clearEdge
        face(-hw, -hh, hd, w, 0, 0, 0, h, 0, 0, 0, 1, shellPicture(content, PackageSolid.shellFront, w, h, lid), 0, clearEdge, gloss * 1.3, clear: true)
        face(hw, -hh, -hd, -w, 0, 0, 0, h, 0, 0, 0, -1, nil, 0, clearEdge, gloss, clear: true)
        face(-hw, -hh, -hd, 0, 0, d, 0, h, 0, -1, 0, 0, shellPicture(content, PackageSolid.shellSpine, d, h, lid), 0, clearEdge, gloss * 0.5, clear: true)
        face(hw, -hh, hd, 0, 0, -d, 0, h, 0, 1, 0, 0, shellPicture(content, PackageSolid.shellFore, d, h, lid), 0, clearEdge, gloss * 0.5, clear: true)
        face(-hw, -hh, -hd, w, 0, 0, 0, 0, d, 0, -1, 0, shellPicture(content, PackageSolid.shellTop, w, d, lid), 0, clearEdge, gloss * 0.5, clear: true)
        face(-hw, hh, hd, w, 0, 0, 0, 0, -d, 0, 1, 0, shellPicture(content, PackageSolid.shellBottom, w, d, lid), 0, clearEdge, gloss * 0.5, clear: true)
        if !knucklesBehind { knuckles(w, h, d, lid) }
    }

    /// The lid's two hinge knuckles: short clear cylinders along the hinge edge, at the top and the
    /// bottom. Each is a few lit strips around its axis; those turned away are skipped.
    private func knuckles(_ w: Double, _ h: Double, _ d: Double, _ lid: Double) {
        let radius = min(lid * 1.3, 2.2)
        let length = h * 0.085
        let axisX = -w / 2 + radius
        let axisZ = d / 2 - radius
        let hh = h / 2
        let strips = PackageSolid.knuckleStrips
        for end in 0...1 {
            let y0 = end == 0 ? -hh : hh - length
            for index in 0..<strips {
                let a0 = 2 * Double.pi * Double(index) / Double(strips)
                let a1 = 2 * Double.pi * Double(index + 1) / Double(strips)
                let mid = (a0 + a1) / 2
                let x0 = axisX + radius * cos(a0), z0 = axisZ + radius * sin(a0)
                let x1 = axisX + radius * cos(a1), z1 = axisZ + radius * sin(a1)
                flat(x0, y0, z0, x1, y0, z1, x1, y0 + length, z1, x0, y0 + length, z0,
                     cos(mid), 0, sin(mid), PackageSolid.knuckleColor, gloss * 2, alpha: 190)
            }
        }
    }

    /// The details moulded into a jewel case's clear shell, drawn once like a face: on the lid,
    /// the hinge bar, the rib where the booklet starts and the tabs that hold it; on the sides, the
    /// seam where the lid's rim meets the base. Transparent everywhere else.
    private func shellPicture(_ content: PackageFaceContent, _ key: Int, _ widthMm: Double, _ heightMm: Double, _ lid: Double) -> CGImage? {
        picture(key, widthMm, heightMm) { [pixels] canvas, width, height in
            let px = pixels
            func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, _ color: UInt32, _ strokeWidth: Double) {
                canvas.setStrokeColor(PackageSolid.cgColor(color))
                canvas.setLineWidth(strokeWidth)
                canvas.move(to: CGPoint(x: x0, y: y0))
                canvas.addLine(to: CGPoint(x: x1, y: y1))
                canvas.strokePath()
            }
            func seam(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) {
                line(x0, y0, x1, y1, PackageSolid.argb(90, 10, 16, 18), max(1, 0.3 * px))
                let shift = 0.35 * px
                let light = PackageSolid.argb(110, 255, 255, 255)
                if x0 == x1 {
                    line(x0 + shift, y0, x1 + shift, y1, light, max(1, 0.18 * px))
                } else {
                    line(x0, y0 + shift, x1, y1 + shift, light, max(1, 0.18 * px))
                }
            }
            // The lid's rim reaches back over the base on three sides.
            let rim = min(4.6, content.spec.record.depthMm * 0.44) * px
            switch key {
            case PackageSolid.shellFront:
                let compactDisc = content.spec.kind == .cdJewelCase
                let hinge = width * 0.035
                let rib = width * content.spec.frontArtworkInset
                canvas.setFillColor(PackageSolid.cgColor(PackageSolid.argb(26, 255, 255, 255)))
                canvas.fill(CGRect(x: 0, y: 0, width: hinge, height: height))
                line(hinge, 0, hinge, height, PackageSolid.argb(80, 20, 30, 34), max(1, 0.28 * px))
                line(rib, height * 0.012, rib, height * 0.988, PackageSolid.argb(120, 18, 26, 30), max(1, 0.4 * px))
                line(rib + 0.45 * px, height * 0.012, rib + 0.45 * px, height * 0.988, PackageSolid.argb(120, 255, 255, 255), max(1, 0.22 * px))
                for tab in compactDisc ? PackageSolid.tabsCd : PackageSolid.tabsPs {
                    line(hinge + 0.6 * px, height * tab, rib - 0.4 * px, height * tab, PackageSolid.argb(150, 235, 245, 245), max(1, 0.5 * px))
                }
                let inner = 0.9 * px
                canvas.setStrokeColor(PackageSolid.cgColor(PackageSolid.argb(60, 255, 255, 255)))
                canvas.setLineWidth(max(1, 0.18 * px))
                canvas.stroke(CGRect(x: inner, y: inner, width: width - 2 * inner, height: height - 2 * inner))
            case PackageSolid.shellSpine:
                line(width - lid * px, 0, width - lid * px, height, PackageSolid.argb(70, 255, 255, 255), max(1, 0.25 * px))
            case PackageSolid.shellFore:
                seam(rim, 0, rim, height)
            case PackageSolid.shellTop:
                seam(0, height - rim, width, height - rim)
            case PackageSolid.shellBottom:
                seam(0, rim, width, rim)
            default:
                break
            }
        }
    }

    /// A bound book. The boards and the page block are stacked along the depth, so the piece
    /// farthest from the eye along that axis is drawn first. The spine lies wholly to one side
    /// of them: it goes first when the eye is on the cover side of that edge and last otherwise.
    private func book(_ content: PackageFaceContent, _ shape: BookShape, _ w: Double, _ h: Double, _ d: Double, _ edge: UInt32) {
        let hw = w / 2, hd = d / 2
        let spineNearest = eyeX < -hw
        if !spineNearest { spine(content, shape, w, h, d, edge) }
        let backDistance = abs(-hd + shape.board / 2 - eyeZ)
        let pagesDistance = abs(eyeZ)
        let frontDistance = abs(hd - shape.board / 2 - eyeZ)
        var drawn = 0
        for _ in 0..<3 {
            var next = -1
            var farthest = -1.0
            if drawn & 1 == 0 && backDistance > farthest { next = 0; farthest = backDistance }
            if drawn & 2 == 0 && pagesDistance > farthest { next = 1; farthest = pagesDistance }
            if drawn & 4 == 0 && frontDistance > farthest { next = 2; farthest = frontDistance }
            switch next {
            case 0: board(content, shape, w, h, d, edge, front: false)
            case 1: pages(shape, w, h, d)
            default: board(content, shape, w, h, d, edge, front: true)
            }
            drawn |= 1 << next
        }
        if spineNearest { spine(content, shape, w, h, d, edge) }
    }

    private func board(_ content: PackageFaceContent, _ shape: BookShape, _ w: Double, _ h: Double, _ d: Double, _ edge: UInt32, front: Bool) {
        let hw = w / 2, hh = h / 2, hd = d / 2
        let t = shape.board
        let rim = PackageSolid.shade(content.materialColor ?? PackageColors.configured(content.spec, artworkColor: nil), 0.72)
        let lining = PackageSolid.shade(PackageSolid.pageBase, 0.74)
        if front {
            let inner = hd - t
            if shape.overhang > 0 { face(hw, -hh, inner, -w, 0, 0, 0, h, 0, 0, 0, -1, nil, lining, lining, 0) }
            face(-hw, -hh, inner, w, 0, 0, 0, 0, t, 0, -1, 0, nil, rim, rim, 0)
            face(-hw, hh, hd, w, 0, 0, 0, 0, -t, 0, 1, 0, nil, rim, rim, 0)
            face(hw, -hh, hd, 0, 0, -t, 0, h, 0, 1, 0, 0, nil, rim, rim, 0)
            face(-hw, -hh, hd, w, 0, 0, 0, h, 0, 0, 0, 1, facePicture(content, .front, w, h), 0, edge, gloss)
        } else {
            let inner = -hd + t
            if shape.overhang > 0 { face(-hw, -hh, inner, w, 0, 0, 0, h, 0, 0, 0, 1, nil, lining, lining, 0) }
            face(-hw, -hh, -hd, w, 0, 0, 0, 0, t, 0, -1, 0, nil, rim, rim, 0)
            face(-hw, hh, inner, w, 0, 0, 0, 0, -t, 0, 1, 0, nil, rim, rim, 0)
            face(hw, -hh, inner, 0, 0, -t, 0, h, 0, 1, 0, 0, nil, rim, rim, 0)
            face(hw, -hh, -hd, -w, 0, 0, 0, h, 0, 0, 0, -1, facePicture(content, .back, w, h), 0, edge, gloss)
        }
    }

    /// The paper between the boards. Only its three cut edges can be seen.
    private func pages(_ shape: BookShape, _ w: Double, _ h: Double, _ d: Double) {
        let hw = w / 2, hh = h / 2
        let o = shape.overhang
        let thickness = d - 2 * shape.board
        if thickness <= 0 { return }
        let half = thickness / 2
        let under = PackageSolid.shade(PackageSolid.pageBase, 0.7)
        face(-hw, -hh + o, -half, w - o, 0, 0, 0, 0, thickness, 0, -1, 0, pagePicture(PackageSolid.pageTop, w - o, thickness), 0, under, 0)
        face(-hw, hh - o, half, w - o, 0, 0, 0, 0, -thickness, 0, 1, 0, pagePicture(PackageSolid.pageTop, w - o, thickness), 0, under, 0)
        face(hw - o, -hh + o, half, 0, 0, -thickness, 0, h - 2 * o, 0, 1, 0, 0, pagePicture(PackageSolid.pageFore, thickness, h - 2 * o), 0, under, 0)
    }

    /// The spine, as narrow strips along an arc from the back cover's edge to the front cover's.
    /// Each strip shows its slice of the spine artwork and takes its own light, which is what
    /// makes the round read as a round.
    private func spine(_ content: PackageFaceContent, _ shape: BookShape, _ w: Double, _ h: Double, _ d: Double, _ edge: UInt32) {
        let hw = w / 2, hh = h / 2, hd = d / 2
        if shape.bulge < 0.15 {
            face(-hw, -hh, -hd, 0, 0, d, 0, h, 0, -1, 0, 0, facePicture(content, .spine, d, h), 0, edge, gloss * 0.6)
            return
        }
        arc(d, shape.bulge)
        // The ends of the round, seen from above or below.
        let cap = PackageSolid.shade(edge, 0.7)
        if eyeY < -hh { spineEnd(-hw, -hh, cap) } else if eyeY > hh { spineEnd(-hw, hh, cap) }
        let spineWidth = d * pixels
        let strips = PackageSolid.spineStrips
        for index in 0..<strips {
            let x0 = -hw + arcX[index]
            let z0 = arcZ[index]
            // Every strip but the last runs a little under the next one, so no gap can open between them.
            let lap = index < strips - 1 ? 1.08 : 1
            let dx = (arcX[index + 1] - arcX[index]) * lap
            let dz = (arcZ[index + 1] - arcZ[index]) * lap
            let length = hypot(dx, dz)
            // Outward is the strip's direction turned a quarter toward the spine side.
            face(x0, -hh, z0, dx, 0, dz, 0, h, 0, -dz / length, 0, dx / length, facePicture(content, .spine, d, h), 0, edge, gloss * 0.6,
                 sourceLeft: spineWidth * Double(index) / Double(strips), sourceRight: spineWidth * (Double(index) + lap) / Double(strips), strip: true)
        }
    }

    private func spineEnd(_ chordX: Double, _ y: Double, _ color: UInt32) {
        var item = PackageSolidItem()
        for index in 0...PackageSolid.spineStrips {
            item.path.append(project(chordX + arcX[index], y, arcZ[index]))
        }
        item.pathFill = color
        item.pathStroke = color
        item.pathStrokeWidth = 1
        items.append(item)
    }

    /// Points along the spine's round, as offsets from the hinge line: x outward (negative), z across the depth.
    private func arc(_ depth: Double, _ bulge: Double) {
        let strips = PackageSolid.spineStrips
        if arcX.count == strips + 1 && arcDepth == depth && arcBulge == bulge { return }
        arcX = [Double](repeating: 0, count: strips + 1)
        arcZ = [Double](repeating: 0, count: strips + 1)
        arcDepth = depth
        arcBulge = bulge
        let half = depth / 2
        let radius = (half * half + bulge * bulge) / (2 * bulge)
        let sweep = asin(min(max(half / radius, -1), 1))
        for index in 0...strips {
            let angle = -sweep + 2 * sweep * Double(index) / Double(strips)
            arcX[index] = -(radius * cos(angle) - radius * cos(sweep))
            arcZ[index] = radius * sin(angle)
        }
    }

    /// One flat, four-cornered face. It starts at the corner (x, y, z); U runs along its top edge
    /// and V down its side; N points out of the solid. A face turned away from the eye is skipped.
    /// The face shows `picture` (or a flat `color`), then takes the light for the way it is turned.
    /// Android records every picture up front. Here one is drawn the first time its face is seen.
    private func face(
        _ x: Double, _ y: Double, _ z: Double,
        _ ux: Double, _ uy: Double, _ uz: Double,
        _ vx: Double, _ vy: Double, _ vz: Double,
        _ nx: Double, _ ny: Double, _ nz: Double,
        _ picture: @autoclosure () -> CGImage?, _ color: UInt32, _ under: UInt32, _ shine: Double,
        sourceLeft: Double = 0, sourceRight: Double = -1, strip: Bool = false,
        sourceTop: Double = 0, sourceBottom: Double = -1,
        clip: Clip = .none, clear: Bool = false
    ) {
        guard quad(x, y, z, x + ux, y + uy, z + uz, x + ux + vx, y + uy + vy, z + uz + vz, x + vx, y + vy, z + vz, nx, ny, nz) else { return }
        var top = sourceTop
        var bottom = sourceBottom < 0 ? sqrt(vx * vx + vy * vy + vz * vz) * pixels : sourceBottom
        var left = sourceLeft
        var right = sourceRight < 0 ? sqrt(ux * ux + uy * uy + uz * uz) * pixels : sourceRight

        var item = PackageSolidItem()
        var outlinePath = target
        // Where a point of the face's plane falls in the picture.
        let uu = ux * ux + uy * uy + uz * uz
        let vv = vx * vx + vy * vy + vz * vz
        func along(_ px: Double, _ py: Double, _ pz: Double) -> (Double, Double) {
            (((px - x) * ux + (py - y) * uy + (pz - z) * uz) / uu, ((px - x) * vx + (py - y) * vy + (pz - z) * vz) / vv)
        }
        switch clip {
        case .none:
            break
        case .outline(let depth, let inset):
            // Android clips the canvas to the projected outline. The outline lies in the face's
            // plane, so here it is cut out of the picture's rectangle instead.
            outlinePath.removeAll(keepingCapacity: true)
            for i in 0..<outline.count {
                let px = outline.x[i] - outline.nx[i] * inset, py = outline.y[i] - outline.ny[i] * inset
                outlinePath.append(project(px, py, depth))
                let (s, t) = along(px, py, depth)
                item.clip.append(CGPoint(x: left + s * (right - left), y: top + t * (bottom - top)))
            }
        case .box(let x0, let y0, let z0, let x1, let y1, let z1):
            // A rectangle cut is the same as a smaller face. Only faces without gloss are cut this way.
            let (s0, t0) = along(x0, y0, z0)
            let (s1, t1) = along(x1, y1, z1)
            let sLow = min(s0, s1), sHigh = max(s0, s1), tLow = min(t0, t1), tHigh = max(t0, t1)
            func corner(_ s: Double, _ t: Double) -> CGPoint {
                project(x + ux * s + vx * t, y + uy * s + vy * t, z + uz * s + vz * t)
            }
            target[0] = corner(sLow, tLow); target[1] = corner(sHigh, tLow)
            target[2] = corner(sHigh, tHigh); target[3] = corner(sLow, tHigh)
            outlinePath = target
            let width = right - left, height = bottom - top
            (left, right) = (left + sLow * width, left + sHigh * width)
            (top, bottom) = (top + tLow * height, top + tHigh * height)
        }
        let source = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        guard let homography = PackageHomography(from: source, to: target[0], target[1], target[2], target[3]) else { return }
        item.homography = homography
        item.corners = target
        item.source = source

        // A hairline of the face's own dark tone under its outline. Where two faces meet, the
        // soft edges of both would otherwise let the background show through as a thin seam.
        // A strip of the spine's round skips it: its neighbours already lie under its edges.
        // Clear plastic draws its edge as a thin line of light instead.
        if !strip {
            item.path = outlinePath
            item.pathStroke = under
            item.pathStrokeWidth = clear ? 1 : 1.3
        }

        if let picture = picture() { item.picture = picture } else if !clear { item.color = color }

        let brightness = light(nx, ny, nz)
        if clear {
            // Clear plastic tints what lies behind it a little, more where it faces the light.
            item.light = PackageSolid.argb(Int(10 + 26 * (brightness - PackageSolid.ambient)), 255, 255, 255)
        } else if brightness < 1 {
            item.light = PackageSolid.argb(Int((1 - brightness) * 255), 0, 0, 0)
        } else if brightness > 1 {
            item.light = PackageSolid.argb(Int((brightness - 1) * 150), 255, 255, 255)
        }
        if shine > 0 {
            let offX = viewX - PackageSolid.halfX
            let offY = viewY - PackageSolid.halfY
            if strip {
                // A narrow strip is lit as a whole: bright when it mirrors the light into the eye.
                let mirror = (viewX * PackageSolid.halfX + viewY * PackageSolid.halfY + viewZ * PackageSolid.halfZ - 0.93) / 0.07
                if mirror > 0 { item.glint = PackageSolid.argb(Int(shine * mirror * mirror * 255), 255, 255, 255) }
            } else {
                // A soft band of light that crosses the face as it turns and fades as it turns away.
                let fade = 1 - (offX * offX + offY * offY) / 0.5
                if fade > 0 {
                    item.glossAlpha = Double(min(max(Int(shine * fade * 255), 0), 255)) / 255
                    item.glossShift = -offX * 1.5 - offY * 0.5
                }
            }
        }
        items.append(item)
    }

    /// Projects a four-cornered face into `target`. False when it faces away from the eye, which
    /// is all the hiding a convex piece needs.
    private func quad(
        _ ax: Double, _ ay: Double, _ az: Double,
        _ bx: Double, _ by: Double, _ bz: Double,
        _ cx: Double, _ cy: Double, _ cz: Double,
        _ dx: Double, _ dy: Double, _ dz: Double,
        _ nx: Double, _ ny: Double, _ nz: Double
    ) -> Bool {
        let middleX = (ax + bx + cx + dx) / 4
        let middleY = (ay + by + cy + dy) / 4
        let middleZ = (az + bz + cz + dz) / 4
        if nx * (eyeX - middleX) + ny * (eyeY - middleY) + nz * (eyeZ - middleZ) <= 0 { return false }
        target[0] = project(ax, ay, az)
        target[1] = project(bx, by, bz)
        target[2] = project(cx, cy, cz)
        target[3] = project(dx, dy, dz)
        return true
    }

    /// How brightly a face turned along (nx, ny, nz) is lit, from `ambient` up. It also leaves the
    /// face's direction as the eye sees it in `viewX`, `viewY` and `viewZ`, for the shine.
    @discardableResult
    func light(_ nx: Double, _ ny: Double, _ nz: Double) -> Double {
        viewY = ny * cosX - nz * sinX
        let turnedZ = ny * sinX + nz * cosX
        viewX = nx * cosY + turnedZ * sinY
        viewZ = -nx * sinY + turnedZ * cosY
        // Light wraps a little past the edge, so a face turned side-on dims instead of going black.
        let facing = max((viewX * PackageSolid.lightX + viewY * PackageSolid.lightY + viewZ * PackageSolid.lightZ + 0.25) / 1.25, 0)
        return PackageSolid.ambient + PackageSolid.diffuse * facing
    }

    /// A small face of one plain colour, lit, drawn as a single path: the rounded edges and
    /// corners of a case, a hinge knuckle. `shine` adds a glint when it mirrors the light into the
    /// eye. Opaque faces are stroked as well as filled so neighbours close over their seams.
    private func flat(
        _ ax: Double, _ ay: Double, _ az: Double,
        _ bx: Double, _ by: Double, _ bz: Double,
        _ cx: Double, _ cy: Double, _ cz: Double,
        _ dx: Double, _ dy: Double, _ dz: Double,
        _ nx: Double, _ ny: Double, _ nz: Double,
        _ color: UInt32, _ shine: Double, alpha: Int = 255
    ) {
        guard quad(ax, ay, az, bx, by, bz, cx, cy, cz, dx, dy, dz, nx, ny, nz) else { return }
        let brightness = light(nx, ny, nz)
        var red = Double(color >> 16 & 0xff)
        var green = Double(color >> 8 & 0xff)
        var blue = Double(color & 0xff)
        if brightness < 1 {
            red *= brightness; green *= brightness; blue *= brightness
        } else {
            let lift = (brightness - 1) * 0.59
            red += (255 - red) * lift; green += (255 - green) * lift; blue += (255 - blue) * lift
        }
        // A wider glint than a cover's: a narrow round catches the light over a range of turns.
        let mirror = (viewX * PackageSolid.halfX + viewY * PackageSolid.halfY + viewZ * PackageSolid.halfZ - 0.8) / 0.2
        var a = Double(alpha)
        if shine > 0 && mirror > 0 {
            let glint = shine * mirror * mirror
            red += (255 - red) * glint; green += (255 - green) * glint; blue += (255 - blue) * glint
            a += (255 - a) * glint
        }
        var item = PackageSolidItem()
        item.path = target
        item.pathFill = PackageSolid.argb(Int(a), Int(red), Int(green), Int(blue))
        if alpha >= 255 {
            item.pathStroke = item.pathFill
            item.pathStrokeWidth = 1
        }
        items.append(item)
    }

    /// The shadow on the surface the object stands on: a tight dark patch where it touches and
    /// a wide soft one around it, pushed away from the light. Both lie on the floor under the
    /// object and turn with it. Seen from below there is no floor, so no shadow.
    private func shadow(_ w: Double, _ h: Double, _ d: Double, _ bulge: Double) {
        let floor = h / 2
        let above = min(max((floor - eyeY) / (h * 0.5), 0), 1)
        if above <= 0 { return }
        // The light comes from the right and the front, so the shadow leans left and back.
        // That lean is fixed for the viewer, so turn it into the object's own space.
        let lean = max(w, d) * 0.05
        let leanX = -lean * cosY + lean * 0.6 * sinY
        let leanZ = -lean * sinY - lean * 0.6 * cosY
        let left = -w / 2 - bulge
        if softShadow == nil {
            softShadow = Self.radialPicture([(0, 0xFF00_0000), (0.45, 0x9600_0000), (0.8, 0x2800_0000), (1, 0)])
        }
        patch(left + leanX * 2 - w * 0.10, floor, -d / 2 + leanZ * 2 - d * 0.5 - 5, w + bulge + w * 0.20, d * 2 + 10, Int(above * 105), softShadow)
        patch(left + leanX * 0.4 - 2, floor, -d / 2 + leanZ * 0.4 - 2.5, w + bulge + 4, d + 5, Int(above * 150), softShadow)
    }

    private func floor(_ w: Double, _ h: Double, _ color: UInt32) {
        if color == 0 || eyeY >= h / 2 { return }
        if floorLight == nil || floorLightColor != color {
            floorLightColor = color
            let alpha = color >> 24
            floorLight = Self.radialPicture([(0, color), (0.5, (alpha * 6 / 10) << 24 | color & 0x00FF_FFFF), (1, color & 0x00FF_FFFF)])
        }
        let radius = max(w, h) * 0.68
        patch(-radius, h / 2, -radius, radius * 2, radius * 2, 255, floorLight)
    }

    private func patch(_ x: Double, _ y: Double, _ z: Double, _ width: Double, _ depth: Double, _ alpha: Int, _ shader: CGImage?) {
        guard let shader else { return }
        let source = CGRect(x: 0, y: 0, width: shader.width, height: shader.height)
        let corners = [project(x, y, z), project(x + width, y, z), project(x + width, y, z + depth), project(x, y, z + depth)]
        guard let homography = PackageHomography(from: source, to: corners[0], corners[1], corners[2], corners[3]) else { return }
        var item = PackageSolidItem()
        item.homography = homography
        item.corners = corners
        item.source = source
        item.picture = shader
        item.alpha = Double(min(max(alpha, 0), 255)) / 255
        items.append(item)
    }

    /// Turns a point of the object by the tilt, then the turn, and returns where it lands on screen.
    func project(_ x: Double, _ y: Double, _ z: Double) -> CGPoint {
        let tiltedY = y * cosX - z * sinX
        let tiltedZ = y * sinX + z * cosX
        let turnedX = x * cosY + tiltedZ * sinY
        let turnedZ = -x * sinY + tiltedZ * cosY
        let size = camera / (camera - turnedZ) * pixels
        return CGPoint(x: centerX + turnedX * size, y: centerY + tiltedY * size)
    }

    /// A cover, spine or side as the shelf draws it, drawn once at this size.
    private func facePicture(_ content: PackageFaceContent, _ role: PackageFaceRole, _ widthMm: Double, _ heightMm: Double) -> CGImage? {
        let key: Int
        switch role {
        case .front: key = 0
        case .back: key = 1
        case .spine: key = 2
        case .foreEdge: key = 3
        case .top: key = 4
        case .bottom: key = 5
        }
        return picture(key, widthMm, heightMm) { [drawFace] canvas, width, height in
            drawFace(canvas, role, CGRect(x: 0, y: 0, width: width, height: height), content)
        }
    }

    /// The cut edge of the page block. The sheets show as fine lines along the edge, uneven the
    /// way real paper is. It is darker where the boards shade it and, on the top and bottom,
    /// where the pages run into the binding.
    private func pagePicture(_ key: Int, _ widthMm: Double, _ heightMm: Double) -> CGImage? {
        picture(key, widthMm, heightMm) { canvas, width, height in
            // Sheets are stacked across the fore-edge's width, and down the top edge's height.
            let stackedAcross = key == PackageSolid.pageFore
            let stack = stackedAcross ? width : height
            let base = PackageSolid.pageBase
            let tones = [PackageSolid.shade(base, 0.80), base, PackageSolid.shade(base, 0.96), PackageSolid.shade(base, 0.78)]
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            let all: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            if let paper = CGGradient(colorsSpace: space, colors: tones.map(PackageSolid.cgColor) as CFArray, locations: [0, 0.22, 0.7, 1]) {
                canvas.saveGState()
                canvas.clip(to: CGRect(x: 0, y: 0, width: width, height: height))
                canvas.drawLinearGradient(paper, start: .zero, end: CGPoint(x: stackedAcross ? width : 0, y: stackedAcross ? 0 : height), options: all)
                canvas.restoreGState()
            }
            let lines = min(max(Int(stack / 2.4), 3), 90)
            for line in 1..<lines {
                // A fixed scatter: the same book always shows the same sheets.
                let noise = Int((UInt64(line * 73 + 11) &* 2_654_435_761) >> 8 & 0xff)
                let position = stack * Double(line) / Double(lines) + Double(noise - 128) / 128 * 0.35
                canvas.setLineWidth(noise > 200 ? 1.1 : 0.7)
                canvas.setStrokeColor(PackageSolid.cgColor(PackageSolid.argb(22 + noise / 5, 96, 78, 52)))
                if stackedAcross {
                    canvas.move(to: CGPoint(x: position, y: 0)); canvas.addLine(to: CGPoint(x: position, y: height))
                } else {
                    canvas.move(to: CGPoint(x: 0, y: position)); canvas.addLine(to: CGPoint(x: width, y: position))
                }
                canvas.strokePath()
            }
            if !stackedAcross {
                let dark = [PackageSolid.argb(120, 40, 28, 16), PackageSolid.argb(0, 40, 28, 16)].map(PackageSolid.cgColor)
                if let binding = CGGradient(colorsSpace: space, colors: dark as CFArray, locations: [0, 1]) {
                    canvas.saveGState()
                    canvas.clip(to: CGRect(x: 0, y: 0, width: width * 0.16, height: height))
                    canvas.drawLinearGradient(binding, start: .zero, end: CGPoint(x: width * 0.16, y: 0), options: all)
                    canvas.restoreGState()
                }
            }
        }
    }

    /// The cached picture for `key`, or a new one drawn by `body` into a canvas whose origin is
    /// the top left, in pixels.
    private func picture(_ key: Int, _ widthMm: Double, _ heightMm: Double, _ body: (CGContext, Double, Double) -> Void) -> CGImage? {
        if let cached = pictures[key] { return cached }
        let width = widthMm * pixels
        let height = heightMm * pixels
        guard let canvas = Self.canvas(max(Int(width.rounded(.up)), 1), max(Int(height.rounded(.up)), 1)) else { return nil }
        body(canvas, width, height)
        let image = canvas.makeImage()
        pictures[key] = image
        return image
    }

    private static func canvas(_ width: Int, _ height: Int) -> CGContext? {
        guard width > 0, height > 0, width <= 8192, height <= 8192,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.translateBy(x: 0, y: Double(height))
        context.scaleBy(x: 1, y: -1)
        return context
    }

    /// A round gradient from the centre of a square to its edge, as Android's `RadialGradient`.
    private static func radialPicture(_ stops: [(Double, UInt32)]) -> CGImage? {
        let size = gradientSize
        guard let canvas = canvas(size, size), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let gradient = CGGradient(colorsSpace: space, colors: stops.map { PackageSolid.cgColor($0.1) } as CFArray,
                                        locations: stops.map { CGFloat($0.0) })
        else { return nil }
        let middle = CGPoint(x: Double(size) / 2, y: Double(size) / 2)
        canvas.drawRadialGradient(gradient, startCenter: middle, startRadius: 0, endCenter: middle, endRadius: Double(size) / 2, options: [])
        return canvas.makeImage()
    }
}

/// A keep case's outline seen from the front, in millimetres about its centre, and how its
/// rounded edges sweep back through the depth. Corners are arcs of a few points; the spine side is
/// the left. Built once per size; a frame only reads it.
nonisolated final class CaseOutline {
    static let corner = 0, spine = 1, top = 2, fore = 3, bottom = 4
    static let bands = 5
    /// The band that is the flat wall; the two before it round onto the front, the two after onto the back.
    static let wall = 2
    private static let spineSteps = 2
    private static let foreSteps = 4
    private static let maxPoints = 2 * (spineSteps + 1) + 2 * (foreSteps + 1)

    private(set) var count = 0
    private(set) var x = [Double](repeating: 0, count: maxPoints)
    private(set) var y = [Double](repeating: 0, count: maxPoints)
    /// Each point's outward direction in the plane of the front.
    private(set) var nx = [Double](repeating: 0, count: maxPoints)
    private(set) var ny = [Double](repeating: 0, count: maxPoints)
    /// The outward direction of the segment from point i to the next.
    private(set) var sx = [Double](repeating: 0, count: maxPoints)
    private(set) var sy = [Double](repeating: 0, count: maxPoints)
    /// What the segment from point i to the next is: a corner, or one of the four straight sides.
    private(set) var side = [Int](repeating: 0, count: maxPoints)
    /// Six rings from the front face round to the wall and on to the back face.
    private(set) var ringInset = [Double](repeating: 0, count: bands + 1)
    private(set) var ringZ = [Double](repeating: 0, count: bands + 1)
    /// The five bands between the rings: how each one leans, and how long it is across.
    private(set) var bandCos = [Double](repeating: 0, count: bands)
    private(set) var bandSin = [Double](repeating: 0, count: bands)
    private(set) var bandLength = [Double](repeating: 0, count: bands)
    private(set) var wrapLength = 0.0
    private var key: [Double] = []

    func build(_ w: Double, _ h: Double, _ d: Double, round: Double, spineCorner: Double, foreCorner: Double) {
        let newKey = [w, h, d, round, spineCorner, foreCorner]
        if count > 0 && key == newKey { return }
        key = newKey
        let hw = w / 2, hh = h / 2, hd = d / 2
        count = 0
        // Clockwise on screen from the hinge's top: top left, top right, bottom right, bottom left.
        corner(-hw + spineCorner, -hh + spineCorner, spineCorner, 180, Self.spineSteps)
        corner(hw - foreCorner, -hh + foreCorner, foreCorner, 270, Self.foreSteps)
        corner(hw - foreCorner, hh - foreCorner, foreCorner, 0, Self.foreSteps)
        corner(-hw + spineCorner, hh - spineCorner, spineCorner, 90, Self.spineSteps)
        for i in 0..<count {
            let j = i + 1 == count ? 0 : i + 1
            let mx = nx[i] + nx[j]
            let my = ny[i] + ny[j]
            let length = max(sqrt(mx * mx + my * my), 1e-6)
            sx[i] = mx / length
            sy[i] = my / length
            // A straight side joins the last point of one corner to the first of the next.
            let straight = nx[i] == nx[j] && ny[i] == ny[j]
            side[i] =
                straight && nx[i] < -0.5 ? Self.spine
                : straight && ny[i] < -0.5 ? Self.top
                : straight && nx[i] > 0.5 ? Self.fore
                : straight && ny[i] > 0.5 ? Self.bottom
                : Self.corner
        }
        // Normal elevations of the rings: the front face, halfway round, the wall, then the same at the back.
        let elevations = [90.0, 45, 0, 0, -45, -90]
        for ring in 0...Self.bands {
            let angle = elevations[ring] / 180 * .pi
            ringInset[ring] = round * (1 - cos(angle))
            ringZ[ring] = ring <= Self.wall ? hd - round + round * sin(angle) : -hd + round + round * sin(angle)
        }
        wrapLength = 0
        for band in 0..<Self.bands {
            let angle = (elevations[band] + elevations[band + 1]) / 2 / 180 * .pi
            bandCos[band] = cos(angle)
            bandSin[band] = sin(angle)
            bandLength[band] = hypot(ringInset[band] - ringInset[band + 1], ringZ[band] - ringZ[band + 1])
            wrapLength += bandLength[band]
        }
    }

    private func corner(_ cx: Double, _ cy: Double, _ radius: Double, _ startDegrees: Double, _ steps: Int) {
        for step in 0...steps {
            let angle = (startDegrees + 90 * Double(step) / Double(steps)) / 180 * .pi
            // Exact axis directions at the ends, so the straight sides are recognised exactly.
            let ends = step == 0 || step == steps
            let c = ends ? cos(angle).rounded() : cos(angle)
            let s = ends ? sin(angle).rounded() : sin(angle)
            x[count] = cx + radius * c
            y[count] = cy + radius * s
            nx[count] = c
            ny[count] = s
            count += 1
        }
    }
}
