import CoreGraphics
import Foundation
import Observation

// The contract between the face drawings (Shelf/Faces), the turning solid (Detail/Package) and
// the screens. It mirrors Android's ProjectedPackageArtwork.kt: one content value per package,
// drawn either as one flat face or as a lit solid whose faces are the same drawings.

nonisolated enum PackageFaceRole: Hashable, Sendable, CaseIterable {
    case front, back, spine, foreEdge, top, bottom
}

/// The platform mark on a generated game spine. Android's `GameSpineSystem`.
nonisolated enum GameSpineSystem: String, Hashable, Sendable {
    case gamecube = "gc", gameBoy = "gb", gameBoyColor = "gbc", gameBoyAdvance = "gba", nintendoDS = "nds"
    case playStation = "psx", playStation2 = "ps2", superNintendo = "snes", superFamicom = "sfc"

    /// The asset catalog image `spine_brand_<rawValue>`. Super Famicom has none: its mark is drawn.
    var logoAssetName: String? { self == .superFamicom ? nil : "spine_brand_\(rawValue)" }

    init?(platformId: String?) {
        switch platformId?.lowercased() {
        case "gc", "gamecube": self = .gamecube
        case "gb": self = .gameBoy
        case "gbc": self = .gameBoyColor
        case "gba": self = .gameBoyAdvance
        case "nds", "ds": self = .nintendoDS
        case "psx", "ps1": self = .playStation
        case "ps2": self = .playStation2
        case "snes": self = .superNintendo
        case "sfc": self = .superFamicom
        default: return nil
        }
    }
}

nonisolated struct GameSpineBrand: Hashable, Sendable {
    var system: GameSpineSystem
    var region: String?
}

/// Everything the faces of one package are drawn from. Equal content means cached faces are still good.
/// Colours are ARGB integers, as in the Android code these drawings are ported from.
nonisolated struct PackageFaceContent: Equatable, @unchecked Sendable {
    var spec: PhysicalPackageSpec
    var cover: CGImage?
    var spine: CGImage?
    var back: CGImage?
    /// The cover's representative colour, once the cover has loaded.
    var materialColor: UInt32?
    var title: String
    var spineBrand: GameSpineBrand?
    var spineSecondaryText: String?
    var mediaKind: ShelfKind

    static func == (a: Self, b: Self) -> Bool {
        a.spec == b.spec && a.cover === b.cover && a.spine === b.spine && a.back === b.back
            && a.materialColor == b.materialColor && a.title == b.title && a.spineBrand == b.spineBrand
            && a.spineSecondaryText == b.spineSecondaryText && a.mediaKind == b.mediaKind
    }
}

nonisolated enum PackageArtwork {
    struct URLs: Hashable, Sendable {
        var front: URL?
        var spine: URL?
        var back: URL?
    }

    /// Front is `cover`, spine is `spine`, back is the first of `back`, `boxBack`, `backCover`.
    static func urls(_ item: ShelfItem) -> URLs {
        URLs(front: item.coverURL, spine: item.spineURL,
             back: item.artwork["back"]?.first ?? item.artwork["boxBack"]?.first ?? item.artwork["backCover"]?.first)
    }

    /// The second text on a generated spine, after the title.
    static func spineSecondaryText(_ item: ShelfItem) -> String? {
        func filled(_ value: String?) -> String? {
            guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return value
        }
        switch item.details {
        case .music(let d): return filled(d.albumArtist) ?? filled(d.artist)
        case .book(let d): return filled(d.author)
        case .comic(let d):
            let issue = d.volume.map { "Vol. \($0)" } ?? d.number.map { "No. \(Int($0))" }
            let text = [filled(d.publisher), issue].compactMap { $0 }.joined(separator: " · ")
            return filled(text)
        case .anime(let d): return [d.year.map(String.init), "Season \(d.season)"].compactMap { $0 }.joined(separator: " · ")
        case .movie(let d): return d.year.map(String.init)
        case .game, .notebook, .unknown: return nil
        }
    }

    /// The content with no art loaded yet: generated faces.
    static func content(_ item: ShelfItem, cover: CGImage? = nil, spine: CGImage? = nil, back: CGImage? = nil,
                        materialColor: UInt32? = nil) -> PackageFaceContent {
        let spec = PackageSpecs.spec(for: item)
        var brand: GameSpineBrand?
        if case .game(let game) = item.details, let system = GameSpineSystem(platformId: game.platformId) {
            brand = GameSpineBrand(system: system, region: spec.record.region)
        }
        return PackageFaceContent(spec: spec, cover: cover, spine: spine, back: back, materialColor: materialColor,
                                  title: item.title, spineBrand: brand, spineSecondaryText: spineSecondaryText(item),
                                  mediaKind: item.kind)
    }

    /// The cover's representative colour: the heaviest 4-bit colour bucket of a 64 px sample,
    /// weighted towards saturated midtones, then scaled so its strongest channel is 0.32 to 0.78.
    static func representativeColor(_ image: CGImage) -> UInt32? {
        guard image.width > 0, image.height > 0 else { return nil }
        let scale = min(1, 64 / Double(max(image.width, image.height)))
        let width = max(1, Int(Double(image.width) * scale))
        let height = max(1, Int(Double(image.height) * scale))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var pixels = [UInt32](repeating: 0, count: width * height)
        for index in pixels.indices {
            let a = UInt32(bytes[index * 4 + 3])
            // Undo the premultiplication, so a translucent pixel keeps its own colour.
            func channel(_ offset: Int) -> UInt32 { a == 0 ? 0 : min(255, UInt32(bytes[index * 4 + offset]) * 255 / a) }
            pixels[index] = a << 24 | channel(0) << 16 | channel(1) << 8 | channel(2)
        }
        return representativeColor(pixels: pixels)
    }

    static func representativeColor(pixels: [UInt32]) -> UInt32? {
        guard !pixels.isEmpty else { return nil }
        var buckets: [Int: Double] = [:]
        let stride = max(pixels.count / 4096, 1)
        for index in Swift.stride(from: 0, to: pixels.count, by: stride) {
            let pixel = pixels[index]
            let alpha = Int(pixel >> 24 & 0xff), red = Int(pixel >> 16 & 0xff), green = Int(pixel >> 8 & 0xff), blue = Int(pixel & 0xff)
            if alpha < 160 { continue }
            let high = max(red, green, blue), low = min(red, green, blue)
            let light = Double(high + low) / 2
            let saturation = high == 0 ? 0 : Double(high - low) / Double(high)
            if light < 18 || light > 238 { continue }
            let key = (red >> 4) << 8 | (green >> 4) << 4 | blue >> 4
            let midtone = 1 - abs(light - 128) / 180
            buckets[key, default: 0] += 0.35 + saturation * 1.9 + max(midtone, 0)
        }
        // The lowest key wins a tie, so the result does not depend on dictionary order.
        guard let key = buckets.max(by: { ($0.value, -$0.key) < ($1.value, -$1.key) })?.key else { return nil }
        let red = Double((key >> 8 & 0xf) * 17) / 255, green = Double((key >> 4 & 0xf) * 17) / 255, blue = Double((key & 0xf) * 17) / 255
        let strongest = max(red, green, blue)
        let scale = strongest < 0.32 && strongest > 0 ? 0.32 / strongest : strongest > 0.78 ? 0.78 / strongest : 1
        func byte(_ value: Double) -> UInt32 { UInt32((min(max(value * scale, 0), 1) * 255).rounded()) }
        return 0xFF00_0000 | byte(red) << 16 | byte(green) << 8 | byte(blue)
    }
}

/// Loads one package's art and keeps its `PackageFaceContent`. Flat faces load at most 768 px on
/// the long side and the details object 1024 px, as on Android.
@Observable
final class PackageArtworkLoader {
    private(set) var content: PackageFaceContent
    private var loadedFor: PackageArtwork.URLs?
    private var loadedMax = 0

    init(item: ShelfItem) {
        content = PackageArtwork.content(item)
    }

    /// Loads what is missing. Call from `.task(id: item)`; a changed item reloads only changed art.
    func load(_ item: ShelfItem, images: ImageLoader?, maxPixel: Int) async {
        let urls = PackageArtwork.urls(item)
        if urls != loadedFor || maxPixel != loadedMax {
            content = PackageArtwork.content(item)
            loadedFor = nil
        } else {
            content = PackageArtwork.content(item, cover: content.cover, spine: content.spine, back: content.back,
                                             materialColor: content.materialColor)
            return
        }
        guard let images else { return }
        async let cover = Self.fetch(urls.front, images, maxPixel)
        async let spine = Self.fetch(urls.spine, images, maxPixel)
        async let back = Self.fetch(urls.back, images, maxPixel)
        let loaded = await (cover, spine, back)
        if Task.isCancelled { return }
        let color = await Self.color(loaded.0)
        if Task.isCancelled { return }
        content = PackageArtwork.content(item, cover: loaded.0, spine: loaded.1, back: loaded.2, materialColor: color)
        loadedFor = urls
        loadedMax = maxPixel
    }

    @concurrent private static func fetch(_ url: URL?, _ images: ImageLoader, _ maxPixel: Int) async -> CGImage? {
        guard let url else { return nil }
        for attempt in 0..<3 {
            do {
                return try await images.image(url, maxPixel: maxPixel).cgImage
            } catch is CancellationError {
                return nil
            } catch {
                try? await Task.sleep(for: .seconds(Double(attempt + 1)))
            }
        }
        return nil
    }

    @concurrent private static func color(_ image: CGImage?) async -> UInt32? {
        image.flatMap(PackageArtwork.representativeColor)
    }
}
