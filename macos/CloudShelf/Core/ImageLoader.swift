import AppKit
import ImageIO
import Synchronization
import SwiftUI

/// Loads authenticated images, downsampling with ImageIO so large scans never decode at full size.
nonisolated final class ImageLoader: Sendable {
    let client: APIClient
    private let cache = ImageCache()
    /// Loads in progress, so a page requested again while downloading joins the first request
    /// instead of fetching the same 10 MB scan twice.
    private let inFlight = Mutex<[String: Task<NSImage, any Error>]>([:])

    init(client: APIClient) { self.client = client }

    /// Runs off the main actor: archive reads and ImageIO decoding of large scans are slow.
    @concurrent func image(_ url: URL, maxPixel: Int) async throws -> NSImage {
        let key = "\(url.absoluteString)#\(maxPixel)"
        if let hit = cache.get(key as NSString) { return hit }
        let task = inFlight.withLock { running in
            if let existing = running[key] { return existing }
            let task = Task<NSImage, any Error> {
                defer { _ = self.inFlight.withLock { $0.removeValue(forKey: key) } }
                let data = url.scheme == LocalComicArchives.scheme
                    ? try LocalComicArchives.shared.data(for: url)
                    : try await self.client.data(url)
                guard let image = Self.decode(data, maxPixel: maxPixel) else { throw URLError(.cannotDecodeContentData) }
                self.cache.set(key as NSString, image)
                return image
            }
            running[key] = task
            return task
        }
        return try await task.value
    }

    static func decode(_ data: Data, maxPixel: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}

nonisolated private final class ImageCache: @unchecked Sendable {
    private let storage: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 512 << 20
        return cache
    }()

    func get(_ key: NSString) -> NSImage? { storage.object(forKey: key) }

    func set(_ key: NSString, _ image: NSImage) {
        let cost = Int(image.size.width * image.size.height * 4)
        storage.setObject(image, forKey: key, cost: cost)
    }
}

/// Shows remote artwork aspect-fit. Never stretches the source.
struct RemoteImage<Placeholder: View>: View {
    let url: URL?
    var maxPixel: Int = 800
    var contentMode: ContentMode = .fit
    @ViewBuilder var placeholder: () -> Placeholder

    @Environment(AppModel.self) private var app
    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: contentMode)
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            image = nil
            guard let url, let loader = app.images else { return }
            for attempt in 0..<3 {
                do {
                    let loaded = try await loader.image(url, maxPixel: maxPixel)
                    image = loaded
                    if loaded.size.height > 0, app.artworkRatios[url] == nil {
                        app.artworkRatios[url] = loaded.size.width / loaded.size.height
                    }
                    return
                } catch is CancellationError {
                    return
                } catch {
                    try? await Task.sleep(for: .seconds(Double(attempt + 1)))
                }
            }
            failed = true
        }
    }
}

extension RemoteImage where Placeholder == Color {
    init(url: URL?, maxPixel: Int = 800, contentMode: ContentMode = .fit) {
        self.init(url: url, maxPixel: maxPixel, contentMode: contentMode) { Color.clear }
    }
}
