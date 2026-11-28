import AVFoundation
import Foundation
import Observation

nonisolated struct NarrationChapter: Codable, Hashable, Sendable {
    let index: Int
    let href: String
    let title: String?
    let wordStartsMs: [Int64]
    let wordEndsMs: [Int64]
}

nonisolated struct NarrationAudio: Codable, Hashable, Sendable {
    let mediaType: String?
    let size: Int64
    let sha256: String
    let durationMs: Int64
    let url: URL
}

nonisolated struct NarrationManifest: Codable, Sendable {
    let itemId: String
    let sourceSha256: String
    let narrator: String?
    let audio: NarrationAudio
    let chapters: [NarrationChapter]
}

nonisolated struct BookIllustration: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let sha256: String
    let timeMs: Int64
    let chapterIndex: Int?
    let alt: String?
    let url: URL
}

nonisolated struct IllustrationManifest: Codable, Sendable {
    let sourceSha256: String
    let audioSha256: String
    let images: [BookIllustration]
}

/// Timing rules shared with Android's reader, kept pure so they are unit-tested.
nonisolated enum NarrationMath {
    static let speeds: [Double] = [0.5, 1.0, 1.5, 2.0, 2.5, 3.0]

    /// The last word that has started by `positionMs`.
    static func word(at positionMs: Int64, starts: [Int64]) -> Int? {
        guard let first = starts.first, positionMs >= first else { return starts.isEmpty ? nil : 0 }
        var low = 0, high = starts.count - 1, found = 0
        while low <= high {
            let middle = (low + high) / 2
            if starts[middle] <= positionMs { found = middle; low = middle + 1 } else { high = middle - 1 }
        }
        return found
    }

    /// The timed chapter playing at `positionMs`: the last one whose first word has started.
    static func chapter(at positionMs: Int64, chapters: [NarrationChapter]) -> NarrationChapter? {
        let timed = chapters.filter { !$0.wordStartsMs.isEmpty }
        return timed.last { $0.wordStartsMs[0] <= positionMs } ?? timed.first
    }

    /// Where Play starts: the current position if it is on the visible page, else the first visible word.
    /// Mirrors Android's narrationTargetForVisibleWords.
    static func playTarget(starts: [Int64], ends: [Int64], first: Int, last: Int, resumable: Int64?) -> Int64? {
        guard !starts.isEmpty, starts.count == ends.count, starts.indices.contains(first), starts.indices.contains(last) else { return nil }
        if let resumable, resumable >= starts[first], resumable <= ends[last] { return resumable }
        return starts[first]
    }

    /// The illustration on screen at a position: the latest one already reached, else the first.
    static func illustration(at positionMs: Int64, images: [BookIllustration]) -> (current: BookIllustration?, next: BookIllustration?) {
        let sorted = images.sorted { $0.timeMs < $1.timeMs }
        guard let index = sorted.lastIndex(where: { $0.timeMs <= positionMs }) else { return (sorted.first, sorted.dropFirst().first) }
        return (sorted[index], sorted.indices.contains(index + 1) ? sorted[index + 1] : nil)
    }
}

/// Plays a book's detached narration and reports the word to highlight. The reader owns pages;
/// this owns audio, speed and position.
@Observable
final class NarrationController {
    let manifest: NarrationManifest
    private(set) var isPlaying = false
    private(set) var positionMs: Int64 = 0
    var lastError: String?
    var speed: Double = UserDefaults.standard.object(forKey: "book.narration.speed") as? Double ?? 1 {
        didSet {
            UserDefaults.standard.set(speed, forKey: "book.narration.speed")
            if isPlaying { player.rate = Float(speed) }
        }
    }

    /// Called on every position tick while audio plays.
    var onTick: ((Int64) -> Void)?

    private let player = AVPlayer()
    private let tracker = PlaybackTracker(kind: .listen)
    private let itemID: String
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?

    init(manifest: NarrationManifest, itemID: String, app: AppModel, resumeMs: Int64) {
        self.manifest = manifest
        self.itemID = itemID
        tracker.app = app
        positionMs = max(0, min(resumeMs, manifest.audio.durationMs))
        var headers = app.client?.authHeaders ?? [:]
        // A changed recording must never be combined with the old timing data.
        headers["If-Match"] = "\"sha256-\(manifest.audio.sha256)\""
        let asset = AVURLAsset(url: manifest.audio.url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .timeDomain
        player.replaceCurrentItem(with: item)
        statusObservation = item.observe(\.status) { [weak self] item, _ in
            let failed = item.status == .failed
            let message = item.error?.localizedDescription
            Task { @MainActor in
                if failed { self?.lastError = message ?? "Narration could not play."; self?.pause() }
            }
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying, time.seconds.isFinite else { return }
                self.positionMs = Int64(time.seconds * 1000)
                self.onTick?(self.positionMs)
                if self.positionMs >= self.manifest.audio.durationMs - 50 { self.pause() }
            }
        }
        if positionMs > 0 { player.seek(to: Self.time(positionMs), toleranceBefore: .zero, toleranceAfter: .zero) }
    }

    func play(from target: Int64? = nil) {
        if let target {
            positionMs = max(0, target)
            player.seek(to: Self.time(positionMs), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        player.playImmediately(atRate: Float(speed))
        isPlaying = true
        tracker.playing(itemID)
    }

    func pause() {
        guard isPlaying else { return }
        player.pause()
        isPlaying = false
        tracker.stopped()
        let seconds = player.currentTime().seconds
        if seconds.isFinite { positionMs = Int64(seconds * 1000) }
    }

    func seek(to ms: Int64) {
        positionMs = max(0, min(ms, manifest.audio.durationMs))
        player.seek(to: Self.time(positionMs), toleranceBefore: .zero, toleranceAfter: .zero)
        onTick?(positionMs)
    }

    func stop() {
        pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player.replaceCurrentItem(with: nil)
    }

    private static func time(_ ms: Int64) -> CMTime { CMTime(value: ms, timescale: 1000) }
}
