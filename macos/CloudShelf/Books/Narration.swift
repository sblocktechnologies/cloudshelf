import AVFoundation
import Foundation
import Observation

nonisolated struct NarrationChapter: Codable, Hashable, Sendable {
    let index: Int
    let href: String
    let title: String?
    let wordStartsMs: [Int64]
    let wordEndsMs: [Int64]
    /// Inclusive word ordinals that end a sentence, ascending. Android requires it.
    var sentenceEnds: [Int]? = nil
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
    var version: Int? = nil
    var title: String? = nil
}

nonisolated struct BookIllustration: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let sha256: String
    let timeMs: Int64
    let chapterIndex: Int?
    let alt: String?
    let url: URL
    var mediaType: String? = nil
    var size: Int64? = nil
}

nonisolated struct IllustrationManifest: Codable, Sendable {
    let sourceSha256: String
    let audioSha256: String
    let images: [BookIllustration]
    var version: Int? = nil
    var itemId: String? = nil
    var audioDurationMs: Int64? = nil
    var title: String? = nil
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

    // MARK: Speed

    /// A stored speed that is not one of the six (within 0.01, as Android's Float compare) becomes 1.
    static func normalizedSpeed(_ value: Double) -> Double {
        speeds.first { abs($0 - value) < 0.01 } ?? 1
    }

    /// The next supported speed up (direction > 0) or down, held at the ends.
    static func steppedSpeed(_ current: Double, direction: Int) -> Double {
        let index = speeds.firstIndex(of: normalizedSpeed(current)) ?? 1
        return speeds[min(max(index + min(max(direction, -1), 1), 0), speeds.count - 1)]
    }

    static func formatSpeed(_ speed: Double) -> String {
        String(format: "%.1fx", locale: Locale(identifier: "en_US_POSIX"), speed)
    }

    /// m:ss, or h:mm:ss from one hour.
    static func formatPosition(ms: Int64) -> String {
        let total = max(ms, 0) / 1000
        let hours = total / 3600, minutes = total % 3600 / 60, seconds = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, seconds) : String(format: "%d:%02d", minutes, seconds)
    }

    // MARK: Page results

    /// Decodes `CloudShelfReader.visibleWords()`: "first:last", with or without JSON quotes.
    /// Mirrors Android's decodeVisibleNarrationWords.
    static func visibleWords(_ result: String?) -> (first: Int, last: Int)? {
        let pattern = #/\s*"?(\d+):(\d+)"?\s*/#.asciiOnlyDigits().asciiOnlyWhitespace()
        guard let match = try? pattern.wholeMatch(in: result ?? ""),
              let first = Int(match.1), let last = Int(match.2), first <= last else { return nil }
        return (first, last)
    }

    /// The page a highlight script returned, only when it is a whole number in `0...lastPage`.
    /// WKWebView hands back a number or a string. Mirrors Android's decodeNarrationPage.
    static func narrationPage(_ result: Any?, lastPage: Int) -> Int? {
        let page: Int?
        if let text = result as? String {
            var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= 2, trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") { trimmed = String(trimmed.dropFirst().dropLast()) }
            page = Int(trimmed)
        } else if let number = result as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            page = Int(exactly: number.doubleValue)
        } else {
            page = nil
        }
        guard let page, page >= 0, page <= lastPage else { return nil }
        return page
    }

    /// The page-fraction estimate of Android's narrationPositionForReader: the start of the word
    /// that far through the chapter. 0 without timing.
    static func estimatedStart(wordStartsMs starts: [Int64], pageFraction: Double) -> Int64 {
        guard !starts.isEmpty else { return 0 }
        let scaled = pageFraction * Double(starts.count - 1)
        let index = scaled.isFinite ? Int(max(min(scaled, Double(starts.count - 1)), 0)) : 0
        return starts[index]
    }

    // MARK: Timed illustrations

    /// Progress through the current scene, for the bar under the header. Nil when the times are
    /// empty or not strictly increasing. Mirrors Android's illustrationCountdown.
    static func illustrationCountdown(positionMs: Int64, imageTimesMs times: [Int64]) -> (remainingMs: Int64, progress: Double, complete: Bool)? {
        guard !times.isEmpty, zip(times, times.dropFirst()).allSatisfy({ $0 < $1 }) else { return nil }
        let position = max(positionMs, 0)
        guard let next = times.firstIndex(where: { $0 > position }) else { return (0, 1, true) }
        let start = next == 0 ? 0 : times[next - 1]
        let end = times[next]
        let progress = Double(max(position - start, 0)) / Double(max(end - start, 1))
        return (max(end - position, 0), min(max(progress, 0), 1), false)
    }

    /// The position that picks the picture. In the rapid reader it follows the word shown, so
    /// pictures advance without audio. Otherwise the live position, else the resumable one.
    static func illustrationTimelinePosition(rsvpIndex: Int?, rsvpTotal: Int?, wordStartsMs: [Int64]?,
                                             narrationPositionMs: Int64, resumeAudioPositionMs: Int64) -> Int64 {
        if let rsvpIndex {
            if let wordStartsMs, wordStartsMs.count == rsvpTotal, wordStartsMs.indices.contains(rsvpIndex) {
                return wordStartsMs[rsvpIndex]
            }
            return wordStartsMs?.first ?? 0
        }
        return narrationPositionMs > 0 ? narrationPositionMs : resumeAudioPositionMs
    }

    /// Android's rule: the last image already reached, and none before the first one (the reader
    /// shows the book's artwork then). Next is the image after it, so the first one at the start.
    static func currentIllustration(at positionMs: Int64, images: [BookIllustration]) -> (current: BookIllustration?, next: BookIllustration?) {
        guard let index = images.lastIndex(where: { $0.timeMs <= positionMs }) else { return (nil, images.first) }
        return (images[index], images.indices.contains(index + 1) ? images[index + 1] : nil)
    }

    /// Whether timed illustrations belong to this book and this recording.
    /// Mirrors Android's validIllustrationPackage.
    static func validIllustrations(_ value: IllustrationManifest, itemID: String, sourceSha256: String, narration: NarrationManifest) -> Bool {
        guard value.version == 1, value.itemId == itemID, sameHash(value.sourceSha256, sourceSha256),
              sameHash(value.audioSha256, narration.audio.sha256),
              let duration = value.audioDurationMs, duration == narration.audio.durationMs, !value.images.isEmpty else { return false }
        let imagesValid = value.images.allSatisfy { image in
            image.timeMs >= 0 && image.timeMs < duration && (image.size ?? 0) > 0 && isSha256(image.sha256)
                && !(image.alt ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return imagesValid && zip(value.images, value.images.dropFirst()).allSatisfy { $0.timeMs < $1.timeMs }
    }

    /// Whether a downloaded package and the server's list are the same pictures at the same times.
    static func sameIllustrationRevision(_ left: IllustrationManifest, _ right: IllustrationManifest) -> Bool {
        sameHash(left.sourceSha256, right.sourceSha256) && sameHash(left.audioSha256, right.audioSha256)
            && left.images.count == right.images.count
            && zip(left.images, right.images).allSatisfy { local, remote in
                local.id == remote.id && sameHash(local.sha256, remote.sha256) && local.size == remote.size
                    && local.timeMs == remote.timeMs && local.chapterIndex == remote.chapterIndex
            }
    }

    /// 64 hex digits in either case.
    static func isSha256(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 70) || ($0 >= 97 && $0 <= 102) }
    }

    private static func sameHash(_ left: String, _ right: String) -> Bool {
        left.caseInsensitiveCompare(right) == .orderedSame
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

    private let player = AudioMute.player()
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
