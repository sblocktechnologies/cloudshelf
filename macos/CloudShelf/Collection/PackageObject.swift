import SceneKit
import SwiftUI

/// What kind of physical object an edition is, Android's `PhysicalPackageKind` reduced to how it is built.
nonisolated enum PackageKind: Equatable, Sendable {
    /// A bound book: a hardback has thick boards standing proud of the pages and a rounded spine.
    case book(hardback: Bool)
    /// A moulded plastic keep case with a clear sleeve (DVD, PS2, DS, game, movie).
    case keepCase(plastic: UInt32)
    /// A CD or PlayStation jewel case: clear shell, hinge, tray, booklet and back insert.
    case jewelCase(tray: UInt32)
    /// A closed carton or sleeve.
    case box(material: UInt32)

    /// Android's kind names in the catalog's `package.format`, and the same estimates without one.
    static func of(type: MediaType, format: String?, platform: String?) -> PackageKind {
        switch format {
        case "PS2_KEEP_CASE": return .keepCase(plastic: 0x102B56)
        case "MOVIE_KEEP_CASE": return .keepCase(plastic: 0x244E68)
        case "GAME_KEEP_CASE": return .keepCase(plastic: 0x303738)
        case "NDS_KEEP_CASE": return .keepCase(plastic: 0x202627)
        case "CD_JEWEL_CASE": return .jewelCase(tray: 0xBAC5CA)
        case "PS1_JEWEL_CASE": return .jewelCase(tray: 0x2A2F31)
        case "BOUND_BOOK", "NOTEBOOK_BOUND": return .book(hardback: true)
        case "COMIC_BOOK", "NOTEBOOK_SPIRAL": return .book(hardback: false)
        case "GBA_CARTON": return .box(material: 0x315C50)
        case "GB_CARTON": return .box(material: 0x343839)
        case "GBC_CARTON": return .box(material: 0x4B4058)
        case "SNES_CARTON": return .box(material: 0x5A4635)
        case "SFC_CARTON": return .box(material: 0x675D50)
        case "COLLECTION_SLEEVE", "GENERIC", "BLURAY_BOX_SET": return .box(material: 0x414747)
        default: break
        }
        switch type {
        case .book: return .book(hardback: true)
        case .comic: return .book(hardback: false)
        case .notebook: return .book(hardback: true)
        case .music: return .jewelCase(tray: 0xBAC5CA)
        case .anime, .movie: return .keepCase(plastic: 0x244E68)
        case .game:
            switch platform?.lowercased() {
            case "ps2": return .keepCase(plastic: 0x102B56)
            case "psx": return .jewelCase(tray: 0x2A2F31)
            case "nds": return .keepCase(plastic: 0x202627)
            case "gba": return .box(material: 0x315C50)
            case "gb": return .box(material: 0x343839)
            case "gbc": return .box(material: 0x4B4058)
            case "snes": return .box(material: 0x5A4635)
            case "sfc": return .box(material: 0x675D50)
            default: return .keepCase(plastic: 0x303738)
            }
        case .unknown: return .box(material: 0x414747)
        }
    }
}

/// Everything needed to build an object: its kind, size in millimetres and face art.
struct PackageModel {
    let kind: PackageKind
    let size: PhysicalSize
    let title: String
    var front: PlatformImage?
    var spine: PlatformImage?
    var back: PlatformImage?
    /// The front art's own panel inside its image (a jewel case's booklet sits right of the hinge).
    var frontPanel: PanelBounds?
    var spinePanel: PanelBounds?

    var identity: String {
        "\(title)|\(size.widthMm)|\(size.heightMm)|\(size.depthMm)|\(front.map { ObjectIdentifier($0).hashValue } ?? 0)|\(spine.map { ObjectIdentifier($0).hashValue } ?? 0)|\(back.map { ObjectIdentifier($0).hashValue } ?? 0)"
    }
}

/// Builds the SceneKit scene for an object: one light above and to the right of the viewer, a faint pool
/// of light on the floor with a tight contact shadow and a wide soft one, all turning with the object.
enum PackageScene {
    nonisolated static let restYaw = 0.42
    nonisolated static let restPitch = 0.08

    struct Built {
        let scene: SCNScene
        /// Turns left and right; the floor marks turn with it.
        let turntable: SCNNode
        /// Tilts the object up and down.
        let tilt: SCNNode
        let camera: SCNNode
    }

    static func build(_ model: PackageModel) -> Built {
        let scene = SCNScene()
        scene.background.contents = PlatformColor.clear
        let w = model.size.widthMm, h = model.size.heightMm, d = max(model.size.depthMm, 2)
        let turntable = SCNNode()
        let tilt = SCNNode()
        turntable.addChildNode(tilt)
        scene.rootNode.addChildNode(turntable)
        switch model.kind {
        case .book(let hardback): addBook(model, hardback: hardback, to: tilt, w: w, h: h, d: d)
        case .keepCase(let plastic): addKeepCase(model, plastic: color(plastic), to: tilt, w: w, h: h, d: d)
        case .jewelCase(let tray): addJewelCase(model, tray: color(tray), to: tilt, w: w, h: h, d: d)
        case .box(let material): addBox(model, material: color(material), to: tilt, w: w, h: h, d: d)
        }
        addFloor(to: turntable, w: w, h: h, d: d)

        let light = SCNNode()
        light.light = SCNLight()
        light.light?.type = .directional
        light.light?.intensity = 1050
        light.light?.color = PlatformColor(white: 1, alpha: 1)
        light.eulerAngles = SCNVector3(-0.62, 0.55, 0)
        scene.rootNode.addChildNode(light)
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 330
        scene.rootNode.addChildNode(ambient)

        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 24
        camera.camera?.zNear = 1
        camera.camera?.zFar = 5000
        let reach = max(h, w * 1.25, d * 2) * 2.55
        camera.position = SCNVector3(0, h * 0.10, reach)
        camera.look(at: SCNVector3(0, -h * 0.02, 0))
        scene.rootNode.addChildNode(camera)
        turntable.eulerAngles.y = SCNFloat(restYaw)
        tilt.eulerAngles.x = SCNFloat(restPitch)
        return Built(scene: scene, turntable: turntable, tilt: tilt, camera: camera)
    }

    // MARK: Kinds

    private static func addBook(_ model: PackageModel, hardback: Bool, to parent: SCNNode, w: Double, h: Double, d: Double) {
        let board = hardback ? min(3.0, d * 0.16) : min(0.6, d * 0.1)
        let overhang = hardback ? 3.0 : 0
        let coverColor = averageColor(model.front) ?? color(0x6D3528)
        let front = image(model.front, panel: model.frontPanel, aspect: w / h) ?? generatedFace(model.title, color: coverColor, size: CGSize(width: w, height: h))
        let spineArt = image(model.spine, panel: model.spinePanel, aspect: d / h, extend: true) ?? generatedSpine(model.title, color: coverColor, size: CGSize(width: d, height: h))
        let back = image(model.back, panel: nil, aspect: w / h)
        let edge = material(coverColor.blended(withFraction: 0.25, of: .black) ?? coverColor, shine: 0.15)

        let boards = [(z: d / 2 - board / 2, art: front as PlatformImage?, outer: 0), (z: -d / 2 + board / 2, art: back, outer: 2)]
        for b in boards {
            let box = SCNBox(width: w, height: h, length: board, chamferRadius: hardback ? 0.6 : 0.15)
            var materials = Array(repeating: edge, count: 6)
            materials[b.outer] = b.art.map { material($0, shine: hardback ? 0.2 : 0.3) } ?? edge
            box.materials = materials
            let node = SCNNode(geometry: box)
            node.position = SCNVector3(0, 0, b.z)
            parent.addChildNode(node)
        }
        // The page block, inset from the boards' edges and the spine.
        let blockW = w - overhang - 1.2, blockH = h - 2 * overhang, blockD = d - 2 * board
        let pages = SCNBox(width: blockW, height: blockH, length: blockD, chamferRadius: 0.3)
        let paper = material(PlatformColor(srgbRed: 0.94, green: 0.91, blue: 0.84, alpha: 1), shine: 0)
        let foreEdge = material(pageEdges(size: CGSize(width: 512, height: 64), vertical: true), shine: 0.02)
        let topEdge = material(pageEdges(size: CGSize(width: 512, height: 64), vertical: false), shine: 0.02)
        pages.materials = [paper, foreEdge, paper, paper, topEdge, topEdge]
        let block = SCNNode(geometry: pages)
        block.position = SCNVector3(-w / 2 + 1.2 + blockW / 2, 0, 0)
        parent.addChildNode(block)
        // The spine: a curved strip from the back board to the front board, rounded for a hardback.
        let bulge = hardback ? d * 0.2 : d * 0.05
        let spine = SCNNode(geometry: curvedSpine(height: h, depth: d, bulge: bulge, art: spineArt))
        spine.position = SCNVector3(-w / 2, 0, 0)
        parent.addChildNode(spine)
    }

    private static func addKeepCase(_ model: PackageModel, plastic: PlatformColor, to parent: SCNNode, w: Double, h: Double, d: Double) {
        let front = image(model.front, panel: model.frontPanel, aspect: w / h) ?? generatedFace(model.title, color: plastic, size: CGSize(width: w, height: h))
        let spineArt = image(model.spine, panel: model.spinePanel, aspect: d / h, extend: true) ?? generatedSpine(model.title, color: plastic, size: CGSize(width: d, height: h))
        let back = image(model.back, panel: nil, aspect: w / h)
        let shell = material(plastic, shine: 0.35)
        // Every edge is rounded, more than a book's.
        let box = SCNBox(width: w, height: h, length: d, chamferRadius: min(2.4, d * 0.2))
        box.materials = [material(front, shine: 0.1), shell, back.map { material($0, shine: 0.1) } ?? shell, material(spineArt, shine: 0.1), shell, shell]
        parent.addChildNode(SCNNode(geometry: box))
        // The clear sleeve stands 0.35 mm proud and carries the gloss, so the light slides over the art.
        let sleeve = SCNBox(width: w + 0.7, height: h + 0.4, length: d + 0.7, chamferRadius: min(2.6, d * 0.22))
        sleeve.materials = [clearPlastic(alpha: 0.10)]
        parent.addChildNode(SCNNode(geometry: sleeve))
    }

    private static func addJewelCase(_ model: PackageModel, tray: PlatformColor, to parent: SCNNode, w: Double, h: Double, d: Double) {
        let panel = model.frontPanel ?? PanelBounds(left: 0.145, top: 0.02, right: 0.99, bottom: 0.98)
        let bookletW = w * (panel.right - panel.left), bookletH = h * (panel.bottom - panel.top)
        let booklet = image(model.front, panel: nil, aspect: bookletW / bookletH)
            ?? generatedFace(model.title, color: color(0x3B4A55), size: CGSize(width: bookletW, height: bookletH))
        let spineArt = image(model.spine, panel: model.spinePanel, aspect: d / h, extend: true) ?? generatedSpine(model.title, color: color(0x2C3338), size: CGSize(width: d, height: h))
        let back = image(model.back, panel: nil, aspect: w / h)
        // The tray at the back, holding the back insert.
        let trayDepth = d * 0.55
        let trayBox = SCNBox(width: w - 0.8, height: h - 0.8, length: trayDepth, chamferRadius: 0.2)
        let trayMaterial = material(tray, shine: 0.2)
        trayBox.materials = [trayMaterial, trayMaterial, back.map { material($0, shine: 0.05) } ?? trayMaterial, trayMaterial, trayMaterial, trayMaterial]
        let trayNode = SCNNode(geometry: trayBox)
        trayNode.position = SCNVector3(0, 0, -d / 2 + trayDepth / 2 + 0.4)
        parent.addChildNode(trayNode)
        // The booklet under the lid, 1.6 mm behind it, so the rib and tabs move against the art as it turns.
        let bookletNode = SCNNode(geometry: plane(bookletW, bookletH, material(booklet, shine: 0.05)))
        bookletNode.position = SCNVector3(-w / 2 + w * panel.left + bookletW / 2, h / 2 - h * panel.top - bookletH / 2, d / 2 - 1.6)
        parent.addChildNode(bookletNode)
        // The insert's spine strip at the hinge end.
        let strip = SCNNode(geometry: plane(d - 1.2, h - 1.2, material(spineArt, shine: 0.05)))
        strip.eulerAngles.y = -.pi / 2
        strip.position = SCNVector3(-w / 2 + 0.5, 0, 0)
        parent.addChildNode(strip)
        // The clear shell with hard edges, the hinge bar and the rib where the booklet starts.
        let shell = SCNBox(width: w, height: h, length: d, chamferRadius: 0.5)
        shell.materials = [clearPlastic(alpha: 0.14)]
        parent.addChildNode(SCNNode(geometry: shell))
        let rib = SCNNode(geometry: SCNBox(width: 0.9, height: h - 1, length: 0.6, chamferRadius: 0.2))
        rib.geometry?.materials = [clearPlastic(alpha: 0.35)]
        rib.position = SCNVector3(-w / 2 + w * panel.left - 0.5, 0, d / 2 - 0.3)
        parent.addChildNode(rib)
        for y in [h / 2 - 6, -h / 2 + 6] {
            let knuckle = SCNNode(geometry: SCNCylinder(radius: 1.4, height: 9))
            knuckle.geometry?.materials = [clearPlastic(alpha: 0.4)]
            knuckle.position = SCNVector3(-w / 2 + 0.6, y, d / 2 - 1.2)
            parent.addChildNode(knuckle)
        }
    }

    private static func addBox(_ model: PackageModel, material base: PlatformColor, to parent: SCNNode, w: Double, h: Double, d: Double) {
        let front = image(model.front, panel: model.frontPanel, aspect: w / h) ?? generatedFace(model.title, color: base, size: CGSize(width: w, height: h))
        let spineArt = image(model.spine, panel: model.spinePanel, aspect: d / h, extend: true) ?? generatedSpine(model.title, color: base, size: CGSize(width: d, height: h))
        let back = image(model.back, panel: nil, aspect: w / h)
        let card = material(averageColor(model.front) ?? base, shine: 0.08)
        let box = SCNBox(width: w, height: h, length: d, chamferRadius: 0.5)
        box.materials = [material(front, shine: 0.12), card, back.map { material($0, shine: 0.08) } ?? card, material(spineArt, shine: 0.08), card, card]
        parent.addChildNode(SCNNode(geometry: box))
    }

    private static func addFloor(to parent: SCNNode, w: Double, h: Double, d: Double) {
        let floorY = -h / 2 - 0.2
        let glow = SCNNode(geometry: plane(w * 2.2, w * 2.2, unlit(radial(white: 1, alpha: 0.07))))
        glow.eulerAngles.x = -.pi / 2
        glow.position = SCNVector3(0, floorY - 0.1, 0)
        parent.addChildNode(glow)
        // A wide soft shadow, leaning away from the light, then a tight dark patch where it touches.
        let soft = SCNNode(geometry: plane(w * 1.7, d * 5 + w * 0.5, unlit(radial(white: 0, alpha: 0.45))))
        soft.eulerAngles.x = -.pi / 2
        soft.position = SCNVector3(-w * 0.12, floorY, -d * 0.8)
        parent.addChildNode(soft)
        let contact = SCNNode(geometry: plane(w * 1.08, d * 1.9 + 2, unlit(radial(white: 0, alpha: 0.8))))
        contact.eulerAngles.x = -.pi / 2
        contact.position = SCNVector3(0, floorY + 0.05, 0)
        parent.addChildNode(contact)
        for node in [glow, soft, contact] { node.geometry?.firstMaterial?.writesToDepthBuffer = false; node.renderingOrder = -1 }
    }

    // MARK: Pieces

    /// The spine as narrow lit strips along an arc, from the back board (texture left) to the front.
    private static func curvedSpine(height: Double, depth: Double, bulge: Double, art: PlatformImage) -> SCNGeometry {
        let steps = 8
        var vertices: [SCNVector3] = [], normals: [SCNVector3] = [], uvs: [CGPoint] = []
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let angle = Double.pi * (t - 0.5)
            let z = depth / 2 * sin(angle)
            let x = -bulge * cos(angle)
            let normal = bulge > 0.01 ? SCNVector3(-cos(angle), 0, sin(angle)) : SCNVector3(-1, 0, 0)
            for (y, v) in [(height / 2, 0.0), (-height / 2, 1.0)] {
                vertices.append(SCNVector3(x, y, z))
                normals.append(normal)
                uvs.append(CGPoint(x: t, y: v))
            }
        }
        var indices: [Int32] = []
        for i in 0..<steps {
            let a = Int32(i * 2), b = a + 1, c = a + 2, e = a + 3
            indices += [a, b, c, c, b, e]
        }
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: normals),
                                             SCNGeometrySource(textureCoordinates: uvs)],
                                   elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
        let m = material(art, shine: 0.15)
        m.isDoubleSided = true
        geometry.materials = [m]
        return geometry
    }

    private static func plane(_ width: Double, _ height: Double, _ material: SCNMaterial) -> SCNPlane {
        let plane = SCNPlane(width: width, height: height)
        plane.materials = [material]
        return plane
    }

    private static func material(_ contents: Any, shine: Double) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .blinn
        m.diffuse.contents = contents
        m.specular.contents = PlatformColor(white: shine, alpha: 1)
        m.shininess = 0.35
        m.locksAmbientWithDiffuse = true
        return m
    }

    private static func clearPlastic(alpha: Double) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .blinn
        m.diffuse.contents = PlatformColor(white: 1, alpha: 1)
        m.transparency = alpha
        m.specular.contents = PlatformColor(white: 1, alpha: 1)
        m.shininess = 0.85
        m.fresnelExponent = 1.6
        m.reflective.contents = PlatformColor(white: 0.25, alpha: 1)
        m.transparencyMode = .dualLayer
        m.writesToDepthBuffer = false
        m.blendMode = .alpha
        return m
    }

    private static func unlit(_ image: CGImage?) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = image
        m.transparencyMode = .aOne
        m.blendMode = .alpha
        m.isDoubleSided = true
        return m
    }

    static func color(_ rgb: UInt32) -> PlatformColor {
        PlatformColor(srgbRed: Double((rgb >> 16) & 0xff) / 255, green: Double((rgb >> 8) & 0xff) / 255, blue: Double(rgb & 0xff) / 255, alpha: 1)
    }

    // MARK: Images

    /// One face's art at the face's shape. Covers are center-cropped. With `extend` (spines), nothing is cut:
    /// the whole art is fitted and its outermost row or column fills the space left (`SpineArt.extended`).
    static func image(_ source: PlatformImage?, panel: PanelBounds?, aspect: Double, extend: Bool = false) -> PlatformImage? {
        guard let source, let cg = source.platformCGImage else { return nil }
        var rect = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        if let p = panel {
            rect = CGRect(x: p.left * rect.width, y: p.top * rect.height, width: (p.right - p.left) * rect.width, height: (p.bottom - p.top) * rect.height)
        }
        if extend {
            guard let art = cg.cropping(to: rect.integral), let filled = SpineArt.extended(art, aspect: aspect) else { return nil }
            return PlatformImage(pixels: filled)
        }
        if rect.height > 0, aspect > 0 {
            let current = rect.width / rect.height
            if current > aspect {
                let width = rect.height * aspect
                rect = CGRect(x: rect.midX - width / 2, y: rect.minY, width: width, height: rect.height)
            } else if current < aspect {
                let height = rect.width / aspect
                rect = CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height)
            }
        }
        guard let cropped = cg.cropping(to: rect.integral) else { return nil }
        return PlatformImage(pixels: cropped)
    }

    static func averageColor(_ image: PlatformImage?) -> PlatformColor? {
        guard let image, let cg = image.platformCGImage,
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let p = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        return PlatformColor(srgbRed: Double(p[0]) / 255, green: Double(p[1]) / 255, blue: Double(p[2]) / 255, alpha: 1)
    }

    private static func generatedFace(_ title: String, color: PlatformColor, size: CGSize) -> PlatformImage {
        let scale = 1024 / max(size.width, size.height)
        let pixel = CGSize(width: size.width * scale, height: size.height * scale)
        return Drawing.image(size: pixel) { rect in
            let base = PlatformColor(hue: stableHue(title), saturation: 0.45, brightness: 0.40, alpha: 1)
            Drawing.gradient([base, base.blended(withFraction: 0.45, of: .black) ?? base], in: rect, angle: -90)
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            let text = NSAttributedString(string: title, attributes: [
                .font: PlatformFont(name: "Georgia-Bold", size: pixel.width * 0.09) ?? .boldSystemFont(ofSize: pixel.width * 0.09),
                .foregroundColor: PlatformColor(white: 1, alpha: 0.9), .paragraphStyle: style])
            Drawing.text(text, in: rect.insetBy(dx: pixel.width * 0.1, dy: pixel.height * 0.2))
        }
    }

    private static func generatedSpine(_ title: String, color: PlatformColor, size: CGSize) -> PlatformImage {
        let pixel = CGSize(width: max(size.width / size.height * 1024, 24), height: 1024)
        return Drawing.image(size: pixel) { rect in
            let base = PlatformColor(hue: stableHue(title), saturation: 0.45, brightness: 0.34, alpha: 1)
            base.setFill()
            Drawing.fill(rect)
            guard let context = Drawing.context else { return }
            context.translateBy(x: rect.midX, y: rect.midY)
            context.rotate(by: -.pi / 2)
            let font = PlatformFont(name: "Georgia-Bold", size: min(pixel.width * 0.42, 40)) ?? .boldSystemFont(ofSize: 20)
            let text = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: PlatformColor(white: 1, alpha: 0.88)])
            let bounds = text.size()
            Drawing.text(text, at: CGPoint(x: -min(bounds.width, pixel.height * 0.9) / 2, y: -bounds.height / 2))
        }
    }

    /// Fine uneven lines for page edges, darker near the boards.
    private static func pageEdges(size: CGSize, vertical: Bool) -> PlatformImage {
        Drawing.image(size: size) { rect in
            PlatformColor(srgbRed: 0.93, green: 0.90, blue: 0.82, alpha: 1).setFill()
            Drawing.fill(rect)
            var generator = SeededLines(seed: 7)
            let count = 140
            for i in 0..<count {
                let t = Double(i) / Double(count)
                let shade = 0.55 + 0.35 * generator.next()
                PlatformColor(srgbRed: 0.70 * shade + 0.2, green: 0.66 * shade + 0.2, blue: 0.58 * shade + 0.18, alpha: 0.55).setFill()
                // Lines run along the page planes: across the strip for the fore-edge, along it for the top.
                if vertical { Drawing.fill(CGRect(x: 0, y: t * rect.height, width: rect.width, height: 0.6)) }
                else { Drawing.fill(CGRect(x: 0, y: t * rect.height, width: rect.width, height: 0.6)) }
            }
            Drawing.gradient([PlatformColor(white: 0, alpha: 0.22), .clear, .clear, PlatformColor(white: 0, alpha: 0.22)], in: rect, angle: 90)
        }
    }

    /// A round soft spot, `white` (0 black, 1 white) at `alpha` in the middle fading to nothing at the rim.
    private static func radial(white: Double, alpha: Double) -> CGImage? {
        let size = 256
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                        colors: [CGColor(srgbRed: white, green: white, blue: white, alpha: alpha),
                                                 CGColor(srgbRed: white, green: white, blue: white, alpha: alpha * 0.45),
                                                 CGColor(srgbRed: white, green: white, blue: white, alpha: 0)] as CFArray,
                                        locations: [0, 0.45, 1]) else { return nil }
        let centre = CGPoint(x: size / 2, y: size / 2)
        context.drawRadialGradient(gradient, startCenter: centre, startRadius: 0, endCenter: centre, endRadius: Double(size) / 2, options: [])
        return context.makeImage()
    }

    /// Renders the object without a window: for previews and tests, and the first frame.
    static func snapshot(_ model: PackageModel, size: CGSize, yaw: Double = restYaw) -> PlatformImage? {
        let built = build(model)
        built.turntable.eulerAngles.y = SCNFloat(yaw)
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = built.scene
        renderer.pointOfView = built.camera
        renderer.autoenablesDefaultLighting = false
        return renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
    }
}

private struct SeededLines {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 33) / Double(1 << 31)
    }
}

/// The object on the details page: turns into view on open, follows a drag (sideways turns, up and down
/// tilts up to 16 degrees and eases back), and keeps turning when let go until friction stops it.
struct PackageObjectView: PlatformViewRepresentable {
    let model: PackageModel

    func makePlatformView(context: Context) -> PackageSCNView {
        let view = PackageSCNView(frame: .zero, options: nil)
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.preferredFramesPerSecond = 120
        view.setPlatformAccessibilityLabel("Interactive physical package")
        view.setModel(model)
        #if !os(macOS)
        view.installDrag()
        #endif
        return view
    }

    func updatePlatformView(_ view: PackageSCNView, context: Context) {
        if view.modelIdentity != model.identity { view.setModel(model, intro: false) }
    }
}

final class PackageSCNView: SCNView, SCNSceneRendererDelegate {
    private(set) var modelIdentity = ""
    private var built: PackageScene.Built?
    private let motion = Motion()

    func setModel(_ model: PackageModel, intro: Bool = true) {
        modelIdentity = model.identity
        let built = PackageScene.build(model)
        self.built = built
        motion.attach(turntable: built.turntable, tilt: built.tilt)
        scene = built.scene
        pointOfView = built.camera
        delegate = self
        let reduce = Platform.reduceMotion
        motion.reset(intro: intro && !reduce)
        isPlaying = true
        loops = true
    }

    // Drags turn the object; it keeps the last speed when let go.
    #if os(macOS)
    override func mouseDown(with event: NSEvent) { motion.grab() }

    override func mouseDragged(with event: NSEvent) {
        motion.drag(dx: Double(event.deltaX), dy: Double(event.deltaY), time: event.timestamp)
        isPlaying = true
    }

    override func mouseUp(with event: NSEvent) { motion.release(); isPlaying = true }

    override func scrollWheel(with event: NSEvent) {
        // A horizontal trackpad swipe turns it too; vertical scrolling goes to the page.
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            motion.drag(dx: Double(event.scrollingDeltaX), dy: 0, time: event.timestamp)
            if event.phase == .ended || event.momentumPhase == .ended { motion.release() }
            isPlaying = true
        } else {
            super.scrollWheel(with: event)
        }
    }
    #else
    private var lastDrag = CGPoint.zero

    /// A sideways drag turns the object. One that starts up or down is left to the page's scrolling.
    func installDrag() {
        guard gestureRecognizers?.contains(where: { $0 is UIPanGestureRecognizer }) != true else { return }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
    }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let pan = recognizer as? UIPanGestureRecognizer else { return super.gestureRecognizerShouldBegin(recognizer) }
        let velocity = pan.velocity(in: self)
        return abs(velocity.x) > abs(velocity.y)
    }

    @objc private func dragged(_ pan: UIPanGestureRecognizer) {
        let point = pan.translation(in: self)
        switch pan.state {
        case .began:
            motion.grab()
            lastDrag = point
        case .changed:
            motion.drag(dx: point.x - lastDrag.x, dy: point.y - lastDrag.y, time: ProcessInfo.processInfo.systemUptime)
            lastDrag = point
        default:
            motion.release()
        }
        isPlaying = true
    }
    #endif

    /// Runs on SceneKit's render thread, where changing the nodes is allowed.
    nonisolated func renderer(_ renderer: any SCNSceneRenderer, updateAtTime time: TimeInterval) {
        if !motion.advance(time: time) {
            Task { @MainActor [weak self] in if self?.motion.isSettled == true { self?.isPlaying = false } }
        }
    }

    /// The turn's state, shared between mouse events and the render loop.
    nonisolated final class Motion: @unchecked Sendable {
        private let lock = NSLock()
        private var yaw = PackageScene.restYaw
        private var pitch = PackageScene.restPitch
        private var yawVelocity = 0.0
        private var pitchVelocity = 0.0
        private var held = false
        private var intro = false
        private var last: TimeInterval?
        private var lastDrag: (time: TimeInterval, speed: Double)?
        private var turntable: SCNNode?
        private var tilt: SCNNode?
        private var settled = false

        var isSettled: Bool { lock.lock(); defer { lock.unlock() }; return settled }

        func attach(turntable: SCNNode, tilt: SCNNode) {
            lock.lock(); defer { lock.unlock() }
            self.turntable = turntable
            self.tilt = tilt
        }

        /// Steps the turn, puts it on the nodes, and returns whether anything still moves.
        func advance(time: TimeInterval) -> Bool {
            let (yaw, pitch, moving) = step(time: time)
            lock.lock()
            turntable?.eulerAngles.y = SCNFloat(yaw)
            tilt?.eulerAngles.x = SCNFloat(pitch)
            settled = !moving
            lock.unlock()
            return moving
        }

        func reset(intro: Bool) {
            lock.lock(); defer { lock.unlock() }
            settled = false
            self.intro = intro
            yaw = intro ? PackageScene.restYaw - 2.1 : PackageScene.restYaw
            pitch = PackageScene.restPitch
            yawVelocity = 0
            pitchVelocity = 0
            last = nil
        }

        func grab() {
            lock.lock(); defer { lock.unlock() }
            settled = false
            held = true
            intro = false
            yawVelocity = 0
            pitchVelocity = 0
        }

        func drag(dx: Double, dy: Double, time: TimeInterval) {
            lock.lock(); defer { lock.unlock() }
            intro = false
            let turn = dx * 0.011
            yaw += turn
            // Up and down tilts, resisting past 16 degrees.
            let limit = 16 * Double.pi / 180
            let next = pitch + dy * 0.006
            pitch = abs(next - PackageScene.restPitch) > limit ? pitch + dy * 0.0015 : next
            if let previous = lastDrag, time > previous.time { lastDrag = (time, turn / (time - previous.time)) }
            else { lastDrag = (time, 0) }
        }

        func release() {
            lock.lock(); defer { lock.unlock() }
            settled = false
            held = false
            yawVelocity = min(max(lastDrag?.speed ?? 0, -14), 14)
            lastDrag = nil
        }

        /// Advances the turn and returns the angles and whether anything still moves.
        func step(time: TimeInterval) -> (Double, Double, Bool) {
            lock.lock(); defer { lock.unlock() }
            let dt = min(max(time - (last ?? time), 0), 1.0 / 30)
            last = time
            guard !held else { return (yaw, pitch, true) }
            if intro {
                // A spring to the resting turn that overshoots once: turn into view and sway.
                let stiffness = 26.0, damping = 5.2
                yawVelocity += (-(yaw - PackageScene.restYaw) * stiffness - yawVelocity * damping) * dt
                yaw += yawVelocity * dt
                if abs(yaw - PackageScene.restYaw) < 0.0005 && abs(yawVelocity) < 0.002 { intro = false; yawVelocity = 0 }
            } else {
                yaw += yawVelocity * dt
                yawVelocity *= pow(0.06, dt)
                if abs(yawVelocity) < 0.003 { yawVelocity = 0 }
            }
            // The tilt eases back.
            pitchVelocity += (-(pitch - PackageScene.restPitch) * 40 - pitchVelocity * 11) * dt
            pitch += pitchVelocity * dt
            let moving = intro || yawVelocity != 0 || abs(pitch - PackageScene.restPitch) > 0.0005 || abs(pitchVelocity) > 0.001
            return (yaw, pitch, moving)
        }
    }
}

/// Loads an object's art and shows it turning. Without art yet, it is built with generated faces.
struct PackageObject: View {
    let kind: PackageKind
    let size: PhysicalSize
    let title: String
    let front: URL?
    let spine: URL?
    let back: URL?
    var frontPanel: PanelBounds? = nil
    var spinePanel: PanelBounds? = nil
    @Environment(AppModel.self) private var app
    @Environment(\.packageStill) private var still
    @State private var images: (front: PlatformImage?, spine: PlatformImage?, back: PlatformImage?) = (nil, nil, nil)

    var body: some View {
        let model = PackageModel(kind: kind, size: size, title: title,
                                 front: images.front ?? still?.art(front), spine: images.spine ?? still?.art(spine),
                                 back: images.back ?? still?.art(back), frontPanel: frontPanel, spinePanel: spinePanel)
        Group {
            if let still {
                // A picture of the object at rest, for rendering a page without a window.
                if let image = PackageScene.snapshot(model, size: still.size) {
                    Image(platformImage: image).resizable().aspectRatio(contentMode: .fit)
                }
            } else {
                PackageObjectView(model: model)
            }
        }
        .accessibilityLabel("Interactive physical package")
        .task(id: [front, spine, back].map { $0?.absoluteString ?? "" }.joined(separator: "|")) {
            guard still == nil, let loader = app.images else { return }
            async let f = front.asyncMap { try? await loader.image($0, maxPixel: 1400) }
            async let s = spine.asyncMap { try? await loader.image($0, maxPixel: 1400) }
            async let b = back.asyncMap { try? await loader.image($0, maxPixel: 1400) }
            images = (await f ?? nil, await s ?? nil, await b ?? nil)
        }
    }
}

/// Draws the details page's object as a still picture with the given art, for page renders in tests.
struct PackageStill {
    var size = CGSize(width: 640, height: 640)
    var images: [URL: PlatformImage] = [:]

    func art(_ url: URL?) -> PlatformImage? { url.flatMap { images[$0] } }
}

extension EnvironmentValues {
    @Entry var packageStill: PackageStill? = nil
}

extension Optional {
    func asyncMap<T>(_ transform: (Wrapped) async -> T) async -> T? {
        guard let value = self else { return nil }
        return await transform(value)
    }
}
