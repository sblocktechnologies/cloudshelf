import CoreGraphics
import SwiftUI

/// Finished flat faces, so a shelf of several hundred spines draws each one once.
nonisolated final class PackageFaceCache: Sendable {
    static let shared = PackageFaceCache()

    /// What one picture depends on: the content, the face and the size in pixels. Art that the
    /// face does not show is left out, so a spine is not redrawn when the cover arrives. The key
    /// holds the art it names, so an image's identity is never reused while its picture is cached.
    final class Key: NSObject, @unchecked Sendable {
        let content: PackageFaceContent
        let role: PackageFaceRole
        let width: Int
        let height: Int

        init(content: PackageFaceContent, role: PackageFaceRole, width: Int, height: Int) {
            var shown = content
            if role != .front { shown.cover = nil }
            if role != .spine || content.spec.kind == .notebookSpiral { shown.spine = nil }
            if role != .back { shown.back = nil }
            self.content = shown
            self.role = role
            self.width = width
            self.height = height
        }

        /// True when the face has no art to scale: quick enough to draw while laying out.
        var isGenerated: Bool { content.cover == nil && content.spine == nil && content.back == nil }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? Key else { return false }
            return role == other.role && width == other.width && height == other.height && content == other.content
        }

        override var hash: Int {
            var hasher = Hasher()
            hasher.combine(role)
            hasher.combine(width)
            hasher.combine(height)
            hasher.combine(content.spec)
            hasher.combine(content.title)
            hasher.combine(content.materialColor)
            for image in [content.cover, content.spine, content.back] { hasher.combine(image.map(ObjectIdentifier.init)) }
            return hasher.finalize()
        }
    }

    private final class Picture {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    // NSCache is safe to use from any thread.
    nonisolated(unsafe) private let pictures: NSCache<Key, Picture> = {
        let cache = NSCache<Key, Picture>()
        cache.totalCostLimit = 96 << 20
        return cache
    }()

    func cached(_ key: Key) -> CGImage? {
        pictures.object(forKey: key)?.image
    }

    /// The cached picture, or a new one drawn now and kept.
    func image(_ key: Key) -> CGImage? {
        if let hit = cached(key) { return hit }
        guard let image = PackageFaceDrawing.image(role: key.role, content: key.content, width: key.width, height: key.height)
        else { return nil }
        pictures.setObject(Picture(image), forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }

    /// The same, drawn off the main thread.
    @concurrent func render(_ key: Key) async -> CGImage? {
        image(key)
    }
}

/// One face straight on, bottom aligned at the face's own ratio: a shelf spine or a cover.
/// The face is drawn once into a picture the size of the view in pixels, and drawn again only
/// when the content or the size changes.
struct PackageFlatFaceView: View {
    let content: PackageFaceContent
    let role: PackageFaceRole

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { proxy in
            let ratio = role == .spine ? content.spec.depthRatio : content.spec.faceRatio
            let height = min(proxy.size.height, proxy.size.width / ratio)
            let width = height * ratio
            if width > 0, height > 0, width.isFinite, height.isFinite {
                let key = PackageFaceCache.Key(content: content, role: role, width: max(1, Int((width * displayScale).rounded())),
                                               height: max(1, Int((height * displayScale).rounded())))
                FacePicture(key: key)
                    .frame(width: width, height: height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
        }
    }
}

/// Shows the picture for one key. A generated face is drawn at once, so its first frame is never
/// blank. A face with art is drawn off the main thread, and the last picture stays until it is ready.
private struct FacePicture: View {
    let key: PackageFaceCache.Key

    @State private var last: CGImage?

    var body: some View {
        let cache = PackageFaceCache.shared
        let image = cache.cached(key) ?? (key.isGenerated ? cache.image(key) : nil) ?? last
        ZStack {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
            }
        }
        .task(id: key) {
            if let hit = cache.cached(key) {
                last = hit
                return
            }
            let image = await cache.render(key)
            if !Task.isCancelled, let image { last = image }
        }
    }
}

/// A flat face of an item, with its art loaded. The shelf's spines and covers. While the item
/// downloads or verifies, a thin bar along the foot fills (`MediaPackageArtwork` on Android).
struct PackageArtworkView: View {
    let item: ShelfItem
    let flatFace: PackageFaceRole
    var maxPixel = 768
    var showStatus = true

    @Environment(AppModel.self) private var app
    @Environment(\.appColors) private var colors
    @State private var loader: PackageArtworkLoader?

    var body: some View {
        PackageFlatFaceView(content: loader?.content ?? PackageArtwork.content(item), role: flatFace)
            .overlay(alignment: .bottom) {
                if showStatus, let progress = ShelfRules.coverBarProgress(item) {
                    GeometryReader { proxy in
                        colors.secondary.frame(width: proxy.size.width * progress)
                    }
                    .frame(height: 4)
                    .background(Color.black.opacity(0.55))
                    .accessibilityElement()
                    .accessibilityLabel("Download")
                    .accessibilityValue("\(Int(progress * 100)) percent")
                    .accessibilityIdentifier("cover-download-bar")
                }
            }
            .task(id: item) {
                let loader = loader ?? PackageArtworkLoader(item: item)
                self.loader = loader
                await loader.load(item, images: app.images, maxPixel: maxPixel)
            }
    }
}
