import ImageIO
import Synchronization
import SwiftUI

/// Loads authenticated images, downsampling with ImageIO so large scans never decode at full size.
nonisolated final class ImageLoader: Sendable {
    let client: APIClient
    private let cache = ImageCache()
    /// Loads in progress, so a page requested again while downloading joins the first request
    /// instead of fetching the same 10 MB scan twice.
    private let inFlight = Mutex<[String: Task<PlatformImage, any Error>]>([:])

    init(client: APIClient) { self.client = client }

    /// Runs off the main actor: archive reads and ImageIO decoding of large scans are slow.
    @concurrent func image(_ url: URL, maxPixel: Int) async throws -> PlatformImage {
        let key = "\(url.absoluteString)#\(maxPixel)"
        if let hit = cache.get(key as NSString) { return hit }
        let task = inFlight.withLock { running in
            if let existing = running[key] { return existing }
            let task = Task<PlatformImage, any Error> {
                defer { _ = self.inFlight.withLock { $0.removeValue(forKey: key) } }
                let data: Data
                if url.scheme == LocalComicArchives.scheme {
                    data = try LocalComicArchives.shared.data(for: url)
                } else if url.isFileURL {
                    // A picture of a downloaded narration package.
                    data = try Data(contentsOf: url, options: .mappedIfSafe)
                } else {
                    data = try await self.client.data(for: self.client.artworkRequest(url)).0
                }
                guard let image = Self.decode(data, maxPixel: maxPixel) else { throw URLError(.cannotDecodeContentData) }
                self.cache.set(key as NSString, image)
                return image
            }
            running[key] = task
            return task
        }
        return try await task.value
    }

    static func decode(_ data: Data, maxPixel: Int) -> PlatformImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return PlatformImage(pixels: cg)
    }

    /// The most decoded pixels to keep in memory, in bytes. A Mac keeps 512 MB. An iPhone or
    /// iPad keeps a thirty-second of its memory, held between 64 and 192 MB.
    static func memoryLimit(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Int {
        #if os(macOS)
        512 << 20
        #else
        min(max(Int(physicalMemory / 32), 64 << 20), 192 << 20)
        #endif
    }
}

nonisolated private final class ImageCache: @unchecked Sendable {
    private let storage: NSCache<NSString, PlatformImage> = {
        let cache = NSCache<NSString, PlatformImage>()
        cache.totalCostLimit = ImageLoader.memoryLimit()
        return cache
    }()

    #if !os(macOS)
    /// iOS ends an app that holds on to memory after a warning, so the decoded images go.
    private nonisolated(unsafe) var warning: (any NSObjectProtocol)?

    init() {
        warning = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                                         object: nil, queue: nil) { [weak self] _ in
            self?.storage.removeAllObjects()
        }
    }

    deinit {
        if let warning { NotificationCenter.default.removeObserver(warning) }
    }
    #endif

    func get(_ key: NSString) -> PlatformImage? { storage.object(forKey: key) }

    func set(_ key: NSString, _ image: PlatformImage) {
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
    @State private var image: PlatformImage?
    /// The URL `image` belongs to, so a retry of the same URL keeps what is on screen.
    @State private var imageURL: URL?
    /// Rises to load again after `ArtworkRetry` asked and the image was still missing.
    @State private var retry = 0
    @State private var failed = false

    nonisolated private struct Load: Hashable {
        let url: URL?
        let retry: Int
    }

    var body: some View {
        Group {
            if let image {
                Image(platformImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: contentMode)
            } else {
                placeholder()
            }
        }
        .onChange(of: ArtworkRetry.shared.generation) {
            if image == nil, url != nil { retry += 1 }
        }
        .task(id: Load(url: url, retry: retry)) {
            if imageURL != url {
                image = nil
                imageURL = url
            }
            guard image == nil, let url, let loader = app.images else { return }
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
