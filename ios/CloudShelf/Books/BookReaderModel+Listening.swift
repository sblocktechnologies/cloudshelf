import Foundation
import UIKit

/// The book's file on this device. Every call into the offline store is here, so a change there
/// touches one place.
enum BookFiles {
    static let maxBytes: Int64 = 256 << 20

    static func isEpub(_ file: MediaFile) -> Bool {
        file.mediaType.lowercased() == "application/epub+zip" || file.name.lowercased().hasSuffix(".epub")
    }

    /// The verified EPUB, downloaded now if it is not here, with Android's checks and loading lines.
    static func open(_ item: MediaItem, file: MediaFile, app: AppModel,
                     status: @escaping @MainActor (_ message: String, _ detail: String, _ fraction: Double?) -> Void) async throws -> URL {
        guard file.sha256.range(of: "^[a-fA-F0-9]{64}$", options: .regularExpression) != nil else { throw EpubError("Book checksum is unavailable") }
        guard file.size >= 1, file.size <= maxBytes else { throw EpubError("EPUB exceeds the 256 MB reader limit") }
        if app.offline.isLocal(file, of: item) {
            status("Returning to your book", "Preparing your saved copy…", nil)
        } else {
            status("Saving for offline reading", "Starting the secure download…", 0)
        }
        let size = file.size
        let step = max(256 * 1024, size / 100)
        let reported = Reported()
        return try await app.offline.open(item) { fraction in
            let downloaded = Int64((fraction * Double(size)).rounded())
            guard reported.advance(to: downloaded, step: step, total: size) else { return }
            Task { @MainActor in
                status("Saving for offline reading", "\(byteText(downloaded)) of \(byteText(size)) downloaded", min(max(fraction, 0), 1))
            }
        }
    }

    static func byteText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(bytes, 0), countStyle: .file)
    }

    /// The last byte count shown, so the loading line changes at most a hundred times.
    nonisolated private final class Reported: @unchecked Sendable {
        private let lock = NSLock()
        private var last: Int64 = 0

        func advance(to bytes: Int64, step: Int64, total: Int64) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard bytes == total || bytes - last >= step else { return false }
            last = bytes
            return true
        }
    }
}

/// A narrated book's package on this device. Every call into the offline store is here.
enum BookNarrationPackages {
    static func load(_ item: MediaItem, app: AppModel) -> LocalNarrationPackage? { app.offline.narrationPackage(for: item) }

    /// A book that no longer has a narration keeps no package (Android's `BookOfflinePackageStore.remove`,
    /// called when a book without a narration file opens). The audio can be gigabytes.
    static func remove(itemID: String, app: AppModel) { OfflineStore.removeNarrationPackage(itemID: itemID, root: app.offline.root) }

    /// Brings the package on this device up to what the server has now (Android's
    /// `BookDownloadWorker.enqueue(…, refreshDetachedMedia = true)`): the reader found pictures the
    /// package lacks, or other pictures for the same recording. The offline store runs the book's
    /// job again, which fetches only what changed. A failure leaves the old package.
    static func refresh(_ item: MediaItem, app: AppModel) { app.offline.refreshNarrationPackage(item) }

    /// Android's two cases for an upgrade: the package has no pictures and the server has a valid
    /// set, or both have pictures and they differ.
    nonisolated static func needsRefresh(local: IllustrationManifest?, remote: IllustrationManifest?) -> Bool {
        guard let remote else { return false }
        guard let local else { return true }
        return !NarrationMath.sameIllustrationRevision(local, remote)
    }
}

/// A picture opened from the text, decoded no larger than the reader shows it.
nonisolated enum ReaderZoomImage {
    /// Downsampled by powers of two until the longer side is at most 4,096 pixels, as on Android.
    static func decode(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return UIImage(data: data) }
        var sample = 1
        while max(width, height) / sample > 4096 { sample *= 2 }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height) / sample,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return UIImage(data: data) }
        return UIImage(cgImage: image, scale: 1, orientation: .up)
    }
}

// MARK: Narration and timed illustrations

extension BookReaderModel {
    fileprivate var player: BookNarrationPlayer { .shared }

    /// The player, when it holds this book's recording.
    private func matchingPlayer(_ value: NarrationManifest) -> BookNarrationPlayer? {
        player.holds(itemID: item.id, audioSha256: value.audio.sha256) ? player : nil
    }

    /// The audio position to save with a place, while this book is loaded in the player.
    func narrationPositionIfLoaded() -> Int64? { player.itemID == item.id ? player.positionMs : nil }

    /// Loads the narration and the illustrations: from the package on this device when there is one,
    /// else from the server. Neither ever blocks reading.
    func loadReaderFeatures(_ opened: EpubBook, audioSha256: String) {
        readerFeatureGeneration += 1
        let generation = readerFeatureGeneration
        narration = nil
        illustrations = nil
        narrationMessage = nil
        illustrationMessage = nil
        narrationLoadState = .loading
        illustrationLoadState = .loading
        startNarrationTimer()
        let id = item.id, source = revision
        Task {
            let offline = BookNarrationPackages.load(item, app: app)
            var failed = false
            var fetched = offline?.narration
            if fetched == nil {
                do { fetched = try await fetch("/api/v1/items/\(APIClient.encodeSegment(id))/narration") as NarrationManifest } catch { failed = true }
            }
            guard book === opened, generation == readerFeatureGeneration else { return }
            guard let loaded = fetched, loaded.itemId == id, loaded.sourceSha256.lowercased() == source else {
                narrationLoadState = .failed
                illustrationLoadState = .unavailable
                narrationMessage = failed ? "Listening could not load. Check the connection and retry."
                    : "Listening metadata does not match this edition of the book."
                return
            }
            narration = loaded
            narrationLoadState = .ready
            if resumeAudioPositionMs == 0 {
                resumeAudioPositionMs = BookNarrationPlayer.savedPosition(itemID: id, audioSha256: loaded.audio.sha256) ?? 0
                if narrationPositionMs == 0 { narrationPositionMs = resumeAudioPositionMs }
            }
            if player.itemID == id {
                player.setSpeed(narrationSpeed)
                if player.isPlaying {
                    readerMovedSinceNarration = false
                    updateNarrationPlayback()
                }
            }
            // The first page can finish before narration metadata arrives. Install the synchronized
            // markup now instead of waiting for another chapter load.
            if documentReady { installNarrationMarkup() }

            var missing = false, broken = false
            var images = offline?.illustrations
            if images == nil {
                do { images = try await fetch("/api/v1/items/\(APIClient.encodeSegment(id))/illustrations") as IllustrationManifest } catch let error as APIError where error.statusCode == 404 {
                    missing = true
                } catch { broken = true }
            }
            guard book === opened, generation == readerFeatureGeneration else { return }
            let valid = images.flatMap { NarrationMath.validIllustrations($0, itemID: id, sourceSha256: source, narration: loaded) ? $0 : nil }
            illustrations = valid
            // The package was saved before the book had pictures: fetch them into it behind the reader.
            if let offline, BookNarrationPackages.needsRefresh(local: offline.illustrations, remote: valid) {
                BookNarrationPackages.refresh(item, app: app)
            }
            if let valid {
                illustrationLoadState = .ready
                if requestedIllustrationMode { illustrationMode = true }
                prefetch(NarrationMath.currentIllustration(at: narrationPositionMs, images: valid.images).current ?? valid.images.first)
            } else if offline != nil || missing {
                illustrationLoadState = .unavailable
            } else if broken {
                illustrationLoadState = .failed
                illustrationMessage = "Timed illustrations could not load."
            } else {
                illustrationLoadState = .failed
                illustrationMessage = "Timed illustrations do not match this recording."
            }
            if let local = offline?.illustrations { refreshOfflineIllustrations(opened, local: local, narration: loaded, generation: generation) }
        }
    }

    private func fetch<T: Decodable>(_ path: String) async throws -> T {
        guard let client = app.client else { throw APIError.notConfigured }
        return try await client.get(path)
    }

    /// The package on this device shows at once. If the server now has other pictures for the same
    /// recording, they take over.
    private func refreshOfflineIllustrations(_ opened: EpubBook, local: IllustrationManifest, narration: NarrationManifest, generation: Int) {
        let id = item.id, source = revision
        Task {
            guard let remote = try? await fetch("/api/v1/items/\(APIClient.encodeSegment(id))/illustrations") as IllustrationManifest,
                  NarrationMath.validIllustrations(remote, itemID: id, sourceSha256: source, narration: narration),
                  book === opened, generation == readerFeatureGeneration, !NarrationMath.sameIllustrationRevision(local, remote) else { return }
            illustrations = remote
            illustrationLoadState = .ready
            prefetch(NarrationMath.currentIllustration(at: narrationPositionMs, images: remote.images).current ?? remote.images.first)
            // The copy on this device is stale: bring it up to date, so the next open is right offline too.
            BookNarrationPackages.refresh(item, app: app)
        }
    }

    func retryReaderFeatures() {
        guard let book, !revision.isEmpty, let audio = narrationAudioSha256 else { return }
        loadReaderFeatures(book, audioSha256: audio)
    }

    func prefetch(_ image: BookIllustration?) {
        guard let image, let loader = app.images else { return }
        Task { _ = try? await loader.image(image.url, maxPixel: 2400) }
    }

    func applyIllustrationMode(_ enabled: Bool) {
        requestedIllustrationMode = enabled
        illustrationMode = enabled && illustrations != nil
        if !revision.isEmpty { defaults.set(enabled, forKey: bookKey("illustrationMode")) }
    }

    /// The narration timing for the chapter on the page, matched by its archive path.
    func currentNarrationChapter() -> NarrationChapter? {
        guard let path = book?.chapters.indices.contains(chapter) == true ? book?.chapters[chapter].path : nil else { return nil }
        return narration?.chapters.first { $0.href == path }
    }

    /// Where the timed illustrations stand: the rapid reader's word when it is open, else the audio.
    var visualTimelinePositionMs: Int64 {
        NarrationMath.illustrationTimelinePosition(rsvpIndex: rsvpMode ? rsvpIndex : nil, rsvpTotal: rsvpWindow?.total,
                                                   wordStartsMs: currentNarrationChapter()?.wordStartsMs,
                                                   narrationPositionMs: narrationPositionMs, resumeAudioPositionMs: resumeAudioPositionMs)
    }

    private func narrationPositionForReader() -> Int64 {
        if resumeAudioPositionMs > 0 && !readerMovedSinceNarration {
            defer { resumeAudioPositionMs = 0 }
            return resumeAudioPositionMs
        }
        guard let timing = currentNarrationChapter(), !timing.wordStartsMs.isEmpty else { return 0 }
        return NarrationMath.estimatedStart(wordStartsMs: timing.wordStartsMs, pageFraction: pageView.map { $0.pageFraction } ?? restorePosition)
    }

    func toggleNarration() {
        if rsvpMode { return toggleRsvpListeningMode() }
        guard let value = narration else { return }
        if let playing = matchingPlayer(value), playing.isPlaying { return playing.pause() }
        narrationStartGeneration += 1
        narrationStartPending = true
        narrationMessage = "Preparing this page for listening…"
        resolveNarrationStartFromVisiblePage(narrationStartGeneration)
    }

    private func resolveNarrationStartFromVisiblePage(_ generation: Int) {
        guard narrationStartPending, generation == narrationStartGeneration else { return }
        guard let timing = currentNarrationChapter(), !timing.wordStartsMs.isEmpty, let view = pageView else {
            return completeNarrationStart(narrationPositionForReader())
        }
        guard documentReady, !loadingPage else { return }
        if !narrationMarkupReady { return installNarrationMarkup() }
        let navigation = navigationGeneration, expectedChapter = chapter
        Task {
            let result = await ReaderEngine.callString("CloudShelfReader.visibleWords()", in: view.webView)
            guard narrationStartPending, generation == narrationStartGeneration, chapter == expectedChapter,
                  pageView === view, navigation == navigationGeneration, let value = narration else { return }
            let live = matchingPlayer(value)
            let resumable = live.flatMap { $0.errorMessage == nil ? max($0.positionMs, 0) : nil } ?? (resumeAudioPositionMs > 0 ? resumeAudioPositionMs : nil)
            let target = NarrationMath.visibleWords(result).flatMap {
                NarrationMath.playTarget(starts: timing.wordStartsMs, ends: timing.wordEndsMs, first: $0.first, last: $0.last, resumable: resumable)
            } ?? narrationPositionForReader()
            completeNarrationStart(target)
        }
    }

    func completeNarrationStart(_ positionMs: Int64) {
        guard let value = narration else { return }
        let target = min(max(positionMs, 0), value.audio.durationMs)
        narrationStartPending = false
        resumeAudioPositionMs = 0
        readerMovedSinceNarration = false
        narrationMessage = nil
        if let live = matchingPlayer(value), live.errorMessage == nil {
            if abs(live.positionMs - target) > 250 { live.seek(to: target) }
            live.setSpeed(narrationSpeed)
            live.play()
        } else {
            startNarration(at: target)
        }
    }

    private func startNarration(at positionMs: Int64) {
        guard let value = narration else { return }
        narrationStartPending = false
        readerMovedSinceNarration = false
        narrationMessage = nil
        let position = min(max(positionMs, 0), value.audio.durationMs)
        let started = player.start(app: app, itemID: item.id, url: value.audio.url, audioSha256: value.audio.sha256, sourceSha256: revision,
                                   title: value.title ?? item.title, narrator: value.narrator ?? "", artworkURL: item.cover,
                                   positionMs: position, speed: narrationSpeed, durationMs: value.audio.durationMs,
                                   mediaType: value.audio.mediaType)
        guard started else {
            narrationMessage = "Narration controls are not available."
            return
        }
        narrationPlaying = true
        narrationPositionMs = position
    }

    func changeNarrationSpeed(_ value: Double) {
        let speed = NarrationMath.normalizedSpeed(value)
        narrationSpeed = speed
        defaults.set(speed, forKey: key(Self.narrationSpeedKey))
        if player.itemID == item.id { player.setSpeed(speed) }
    }

    func stepNarrationSpeed(_ direction: Int) { changeNarrationSpeed(NarrationMath.steppedSpeed(narrationSpeed, direction: direction)) }

    func seekNarration(by deltaMs: Int64) {
        guard let value = narration else { return }
        if player.itemID == item.id {
            player.seek(to: min(max(player.positionMs + deltaMs, 0), value.audio.durationMs))
            updateNarrationPlayback()
        } else {
            startNarration(at: min(max(narrationPositionForReader() + deltaMs, 0), value.audio.durationMs))
        }
    }

    /// The reader went somewhere by hand: a page turn, Contents, the slider, a search result, a link,
    /// the rapid reader. Narration pauses and stops leading the page until Play is pressed again.
    func markReaderNavigation() {
        readerMovedSinceNarration = true
        narrationStartPending = false
        narrationStartGeneration += 1
        if player.itemID == item.id, player.playWhenReady { player.pause() }
    }

    /// Reads the player every 100 ms, and every 30 ms while it drives the rapid reader.
    func startNarrationTimer() {
        narrationTimer?.invalidate()
        let timer = Timer(timeInterval: rsvpMode && rsvpListening ? 0.03 : 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateNarrationPlayback() }
        }
        RunLoop.main.add(timer, forMode: .common)
        narrationTimer = timer
    }

    func updateNarrationPlayback() {
        let current = player.itemID == item.id
        let playing = current && player.isPlaying
        if narrationPlaying != playing { narrationPlaying = playing }
        guard current else { return }
        if let message = player.errorMessage, narrationMessage != message { narrationMessage = message }
        let position = max(player.positionMs, 0)
        if narrationPositionMs != position { narrationPositionMs = position }
        if player.isReady, narration != nil, !readerMovedSinceNarration { synchronizeNarration(position) }
    }

    /// Follows the audio: loads the chapter being spoken, lights the spoken word, and turns to its page.
    private func synchronizeNarration(_ positionMs: Int64) {
        guard let value = narration, let book, let timing = NarrationMath.chapter(at: positionMs, chapters: value.chapters),
              let readerChapter = book.chapters.firstIndex(where: { $0.path == timing.href }),
              let word = NarrationMath.word(at: positionMs, starts: timing.wordStartsMs) else { return }
        let count = timing.wordStartsMs.count
        if synchronizeRsvpToNarration(timing, readerChapter: readerChapter, word: word) {
            lastNarrationChapter = timing.index
            return
        }
        if readerChapter != chapter {
            setBookmark(chapter: readerChapter, fraction: count <= 1 ? 0 : Double(Float(word) / Float(count - 1)), persist: false)
            loadChapter()
            lastNarrationChapter = timing.index
            return
        }
        guard documentReady, !loadingPage, narrationMarkupReady, lastNarrationChapter != timing.index || lastNarrationWord != word,
              let view = pageView else { return }
        lastNarrationChapter = timing.index
        lastNarrationWord = word
        let navigation = navigationGeneration, expectedChapter = chapter
        Task {
            let result = await ReaderEngine.call("CloudShelfReader.highlight(\(word))", in: view.webView)
            guard pageView === view, navigation == navigationGeneration, chapter == expectedChapter, !loadingPage,
                  let target = NarrationMath.narrationPage(result, lastPage: view.lastPage) else { return }
            if view.pageIndex != target { view.openPage(target) } else if currentPage != target + 1 { savePosition() }
        }
    }

    /// Wraps the chapter's words so the spoken one can be lit. Highlighting is trusted only when the
    /// page finds as many words as the recording has timings for.
    func installNarrationMarkup() {
        guard let view = pageView else { return }
        guard let timing = currentNarrationChapter(), !timing.wordStartsMs.isEmpty else {
            narrationMarkupReady = false
            settleLayout()
            if narrationStartPending { completeNarrationStart(narrationPositionForReader()) }
            return
        }
        let navigation = navigationGeneration
        Task {
            let count = await ReaderEngine.callInt("CloudShelfReader.installNarration(false)", in: view.webView)
            guard pageView === view, navigation == navigationGeneration else { return }
            narrationMarkupReady = count == timing.wordStartsMs.count
            if !narrationMarkupReady { narrationMessage = "Narration can play, but this chapter cannot show synchronized highlighting." }
            settleLayout()
            if narrationStartPending {
                if narrationMarkupReady { resolveNarrationStartFromVisiblePage(narrationStartGeneration) }
                else { completeNarrationStart(narrationPositionForReader()) }
            }
        }
    }
}

// MARK: Rapid reader

/// Which saved word the rapid reader opens at.
nonisolated enum RsvpRestore {
    /// Opened by hand, the saved word counts only when the rapid reader was last left on this very
    /// page. Brought back by the system, it counts for its chapter whatever page the book reopened on.
    static func pendingIndex(savedChapter: Int, savedPage: Int, savedWord: Int, chapter: Int, page: Int?, restoring: Bool) -> Int? {
        guard savedWord >= 0, savedChapter == chapter else { return nil }
        return restoring || savedPage == page ? savedWord : nil
    }
}

extension BookReaderModel {
    /// `restoring` is the reader coming back after the system ended the app: the rapid reader opens
    /// at its saved word, in listening mode if it was, and paused (Android's saved `rsvpChapter`,
    /// `rsvpIndex` and `rsvpListening`).
    func enterRsvpMode(restoring: Bool = false) {
        guard pageView != nil, documentReady, !loadingPage else { return show("Wait for the page to finish loading.") }
        setControlsVisible(false)
        markReaderNavigation()
        pageView?.endTurn()
        rsvpMode = true
        rsvpPlaying = false
        rsvpListening = false
        rsvpNarrationNeedsSeek = false
        rsvpLoading = true
        rsvpMessage = nil
        rsvpWindow = nil
        rsvpToken = nil
        // The saved word, when the rapid reader was last left on this very page.
        let savedChapter = defaults.object(forKey: bookKey("rsvpChapter")) as? Int ?? -1
        let savedPage = defaults.object(forKey: bookKey("rsvpPage")) as? Int ?? -1
        let savedWord = defaults.object(forKey: bookKey("rsvpWord")) as? Int ?? -1
        rsvpPendingIndex = RsvpRestore.pendingIndex(savedChapter: savedChapter, savedPage: savedPage, savedWord: savedWord,
                                                    chapter: chapter, page: pageView?.pageIndex, restoring: restoring)
        if restoring, rsvpPendingIndex != nil, narrationAudioSha256 != nil, defaults.bool(forKey: bookKey("rsvpListening")) {
            // Listening comes back paused: Play seeks the narration to the word first.
            rsvpListening = true
            rsvpNarrationNeedsSeek = true
            startNarrationTimer()
        }
        rsvpLastSyncedPage = -1
        installRsvpIndex()
    }

    func exitRsvpMode() {
        pauseRsvp()
        syncRsvpPage(rsvpToken)
        let wasListening = rsvpListening
        rsvpMode = false
        rsvpListening = false
        rsvpNarrationNeedsSeek = false
        rsvpLoading = false
        rsvpMessage = nil
        rsvpWindow = nil
        rsvpToken = nil
        rsvpPendingIndex = nil
        rsvpRequestGeneration += 1
        if wasListening { startNarrationTimer() }
    }

    func installRsvpIndex() {
        guard rsvpMode, let view = pageView, documentReady else { return }
        rsvpRequestGeneration += 1
        let generation = rsvpRequestGeneration, navigation = navigationGeneration
        rsvpLoading = true
        Task {
            let result = await ReaderEngine.callString("CloudShelfReader.installRsvp()", in: view.webView)
            guard rsvpMode, generation == rsvpRequestGeneration, pageView === view, navigation == navigationGeneration else { return }
            guard let installed = RsvpMath.decodeInstall(result), installed.count > 0 else {
                pauseRsvp()
                rsvpLoading = false
                rsvpMessage = RsvpMath.decodeInstall(result) == nil ? "This chapter is too large for rapid reading. Use page view instead."
                    : "This chapter has no readable text. Use page view to see its contents."
                return
            }
            let target = min(max(rsvpPendingIndex ?? installed.visible, 0), installed.count - 1)
            rsvpPendingIndex = nil
            requestRsvpWindow(target, installGeneration: generation)
        }
    }

    private func requestRsvpWindow(_ target: Int, installGeneration: Int? = nil) {
        guard rsvpMode, let view = pageView else { return }
        if installGeneration == nil { rsvpRequestGeneration += 1 }
        let generation = installGeneration ?? rsvpRequestGeneration, navigation = navigationGeneration
        rsvpTick?.cancel()
        rsvpLoading = true
        Task {
            let result = await ReaderEngine.callString("CloudShelfReader.rsvpWindow(\(max(target, 0)))", in: view.webView)
            guard rsvpMode, generation == rsvpRequestGeneration, pageView === view, navigation == navigationGeneration else { return }
            guard let loaded = RsvpMath.decodeWindow(result), !loaded.tokens.isEmpty else {
                pauseRsvp()
                rsvpLoading = false
                rsvpMessage = "Rapid reading could not prepare this chapter."
                return
            }
            let resolved = min(max(target, 0), loaded.total - 1)
            guard let value = loaded.token(resolved) else {
                pauseRsvp()
                rsvpLoading = false
                rsvpMessage = "Rapid reading lost its place. Return to page view and try again."
                return
            }
            rsvpWindow = loaded
            rsvpIndex = resolved
            rsvpToken = value
            updateRsvpProgress(value, total: loaded.total)
            rsvpLoading = false
            let narrationTokens = currentNarrationChapter()?.wordStartsMs.count
            rsvpMessage = rsvpListening && narrationTokens != nil && narrationTokens != loaded.total
                ? "Narration can play, but its word timing does not match this chapter. Rapid reading is paused." : nil
            syncRsvpPage(value)
            if rsvpPlaying, value.visualBreak == true {
                pauseRsvp()
                rsvpMessage = "This section includes visual content. Use page view to inspect it, or press Play to continue."
            } else if rsvpPlaying {
                scheduleRsvpAdvance(value)
            }
        }
    }

    func toggleRsvpTransport() {
        if rsvpListening { toggleRsvpNarrationPlayback() } else { toggleRsvpPlayback() }
    }

    private func toggleRsvpPlayback() {
        guard let token = rsvpToken, !rsvpLoading else { return }
        if rsvpPlaying { return pauseRsvp() }
        rsvpMessage = nil
        rsvpPlaying = true
        touched()
        scheduleRsvpAdvance(token)
    }

    func toggleRsvpListeningMode() {
        guard let value = narration else { return }
        if rsvpListening {
            narrationStartPending = false
            narrationStartGeneration += 1
            if player.holds(itemID: item.id, audioSha256: value.audio.sha256) { player.pause() }
            narrationPlaying = false
            rsvpListening = false
            rsvpNarrationNeedsSeek = false
            rsvpMessage = nil
            readerMovedSinceNarration = true
            saveRsvpCursor()
            startNarrationTimer()
            return
        }
        pauseRsvp()
        rsvpListening = true
        rsvpNarrationNeedsSeek = true
        startNarrationTimer()
        toggleRsvpNarrationPlayback()
    }

    private func toggleRsvpNarrationPlayback() {
        guard let value = narration, rsvpListening, !rsvpLoading, !narrationStartPending else { return }
        let live = player.holds(itemID: item.id, audioSha256: value.audio.sha256) ? player : nil
        if let live, live.playWhenReady {
            live.pause()
            narrationPlaying = false
            saveRsvpCursor()
            return
        }
        if let live, live.errorMessage == nil, !rsvpNarrationNeedsSeek {
            readerMovedSinceNarration = false
            rsvpMessage = nil
            live.setSpeed(narrationSpeed)
            live.play()
            narrationPlaying = true
            return
        }
        let target = RsvpMath.narrationPosition(wordStartsMs: currentNarrationChapter()?.wordStartsMs, total: rsvpWindow?.total, index: rsvpIndex)
        rsvpMessage = target == nil ? "Narration can play, but its word timing does not match this chapter. Rapid reading is paused." : nil
        rsvpNarrationNeedsSeek = false
        completeNarrationStart(target ?? currentNarrationChapter().map { NarrationMath.estimatedStart(wordStartsMs: $0.wordStartsMs, pageFraction: restorePosition) } ?? 0)
        narrationPlaying = true
    }

    func pauseRsvp() {
        rsvpTick?.cancel()
        rsvpPlaying = false
        saveRsvpCursor()
    }

    func scheduleRsvpAdvance(_ token: RsvpToken) {
        rsvpTick?.cancel()
        guard rsvpMode, rsvpPlaying, !rsvpListening, !rsvpLoading else { return }
        let work = DispatchWorkItem { [weak self] in self?.advanceRsvp(1, fromPlayback: true) }
        rsvpTick = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(RsvpMath.displayMillis(token, wpm: settings.rsvpWordsPerMinute)), execute: work)
    }

    /// Moves the cursor. A move by hand pauses first, and a narration then starts again from the chosen word.
    func advanceRsvp(_ delta: Int, fromPlayback: Bool = false) {
        guard let window = rsvpWindow, let current = rsvpToken else { return }
        if !fromPlayback {
            pauseRsvp()
            if rsvpListening {
                if player.itemID == item.id { player.pause() }
                narrationPlaying = false
                rsvpNarrationNeedsSeek = true
            }
        }
        let target = current.index + delta
        if target >= window.total { return moveRsvpChapter(1, continuePlaying: fromPlayback) }
        if target < 0 { return moveRsvpChapter(-1, continuePlaying: fromPlayback) }
        guard let value = window.token(target) else {
            if fromPlayback { rsvpPlaying = true }
            return requestRsvpWindow(target)
        }
        rsvpIndex = target
        rsvpToken = value
        updateRsvpProgress(value, total: window.total)
        syncRsvpPage(value)
        if value.index == value.sentenceEnd { saveRsvpCursor() }
        if fromPlayback, value.visualBreak == true {
            pauseRsvp()
            rsvpMessage = "This section includes visual content. Use page view to inspect it, or press Play to continue."
        } else if fromPlayback, rsvpPlaying {
            scheduleRsvpAdvance(value)
        }
    }

    func moveRsvpToSentence(_ forward: Bool) {
        guard let current = rsvpToken, let window = rsvpWindow else { return }
        let target: Int
        if forward {
            target = current.sentenceEnd + 1
        } else if current.index > current.sentenceStart {
            target = current.sentenceStart
        } else {
            target = window.token(current.sentenceStart - 1)?.sentenceStart ?? (current.sentenceStart - 1)
        }
        advanceRsvp(target - current.index)
    }

    private func moveRsvpChapter(_ direction: Int, continuePlaying: Bool) {
        guard let book else { return }
        let target = chapter + direction
        guard book.chapters.indices.contains(target) else {
            pauseRsvp()
            rsvpMessage = direction > 0 ? "End of book" : "Beginning of book"
            return
        }
        rsvpTick?.cancel()
        rsvpPlaying = continuePlaying
        rsvpLoading = true
        rsvpMessage = nil
        rsvpWindow = nil
        rsvpToken = nil
        rsvpLastSyncedPage = -1
        rsvpPendingIndex = direction > 0 ? 0 : Int.max
        setBookmark(chapter: target, fraction: direction > 0 ? 0 : 1, persist: true)
        loadChapter()
    }

    private func updateRsvpProgress(_ token: RsvpToken, total: Int) {
        setProgress(BookPages.progress(weights: chapterWeights, chapter: chapter, fraction: total <= 1 ? 0 : Double(Float(token.index) / Float(total - 1))))
    }

    /// Keeps the page behind the rapid reader on the word's page, so the bookmark follows.
    func syncRsvpPage(_ token: RsvpToken?) {
        guard let token, let page = pageView, !loadingPage, token.page != rsvpLastSyncedPage else { return }
        let target = min(max(token.page, 0), page.lastPage)
        rsvpLastSyncedPage = target
        if page.pageIndex != target { page.openPage(target) } else { savePosition() }
    }

    /// Saves the rapid reader's word, and the place it stands for, on every pause and sentence end.
    func saveRsvpCursor() {
        guard let token = rsvpToken, let total = rsvpWindow?.total, rsvpMode, !revision.isEmpty else { return }
        let fraction = total <= 1 ? 0 : Double(Float(token.index) / Float(total - 1))
        setBookmark(chapter: chapter, fraction: fraction, persist: true)
        setProgress(BookPages.progress(weights: chapterWeights, chapter: chapter, fraction: fraction))
        defaults.set(chapter, forKey: bookKey("rsvpChapter"))
        defaults.set(token.page, forKey: bookKey("rsvpPage"))
        defaults.set(rsvpIndex, forKey: bookKey("rsvpWord"))
        defaults.set(rsvpListening, forKey: bookKey("rsvpListening"))
        saveInBackground(SyncLocator(page: chapter, fraction: BookPages.wireFraction(fraction)))
    }

    func changeRsvpTransportSpeed(_ direction: Int) {
        if rsvpListening { stepNarrationSpeed(direction) } else { changeRsvpSpeed(settings.rsvpWordsPerMinute + direction * RsvpMath.wpmStep) }
    }

    func handleRsvpKey(_ key: RsvpKey) -> Bool {
        switch key {
        case .toggle: toggleRsvpTransport()
        case .back5: advanceRsvp(-5)
        case .forward5: advanceRsvp(5)
        case .previousSentence: moveRsvpToSentence(false)
        case .nextSentence: moveRsvpToSentence(true)
        case .slower: changeRsvpTransportSpeed(-1)
        case .faster: changeRsvpTransportSpeed(1)
        }
        return true
    }

    /// The narration drives the rapid reader's word while it listens. True when it loaded another chapter.
    func synchronizeRsvpToNarration(_ timing: NarrationChapter, readerChapter: Int, word: Int) -> Bool {
        guard rsvpMode, rsvpListening else { return false }
        let count = timing.wordStartsMs.count
        if readerChapter != chapter {
            rsvpTick?.cancel()
            rsvpPlaying = false
            rsvpLoading = true
            rsvpMessage = nil
            rsvpWindow = nil
            rsvpToken = nil
            rsvpLastSyncedPage = -1
            rsvpPendingIndex = word
            setBookmark(chapter: readerChapter, fraction: count <= 1 ? 0 : Double(Float(word) / Float(count - 1)), persist: true)
            loadChapter()
            return true
        }
        guard let window = rsvpWindow else { return false }
        guard count == window.total else {
            rsvpMessage = "Narration can play, but its word timing does not match this chapter. Rapid reading is paused."
            return false
        }
        if rsvpLoading || word == rsvpIndex { return false }
        guard let token = window.token(word) else {
            requestRsvpWindow(word)
            return false
        }
        rsvpNarrationNeedsSeek = false
        rsvpIndex = word
        rsvpToken = token
        updateRsvpProgress(token, total: window.total)
        syncRsvpPage(token)
        if token.index == token.sentenceEnd { saveRsvpCursor() }
        if token.visualBreak == true {
            if player.itemID == item.id { player.pause() }
            narrationPlaying = false
            rsvpMessage = "This section includes visual content. Use page view to inspect it, or press Play to continue."
        } else {
            rsvpMessage = nil
        }
        return false
    }
}

// MARK: Page notes and highlights

extension BookReaderModel {
    /// "Annotate this page": saves a picture of the page as it is and opens its pen note.
    func openPageNote() {
        guard let pages = pageView else { return show("The page is not ready yet.") }
        guard !loadingPage else { return show("Wait for the page to finish loading.") }
        if pages.turning { pages.endTurn() }
        savePosition()
        let scale = pages.window?.screen.scale ?? UIScreen.main.scale
        let pageIndex = pages.pageIndex
        let footPoints = max((pages.window?.bounds.height ?? pages.bounds.height) - pages.convert(pages.bounds, to: nil).maxY, 0)
        pages.captureVisiblePage { [weak self] image in
            guard let self, pageView === pages else { return }
            // The picture's own pixel size names the note, so one made on another screen is not reopened here.
            let width = Int((image.size.width * image.scale).rounded()), height = Int((image.size.height * image.scale).rounded())
            let id = PageNoteStore.textNoteID(layoutSignature: layout.signature, revision: revision, chapter: chapter, pageIndex: pageIndex,
                                              noteSignature: settings.noteSignature, viewWidth: width, viewHeight: height,
                                              twoPages: textColumns == 2, pageNumber: settings.pageNumber)
            let note = PageNoteStore.TextNote(bookID: item.id, title: title, revision: revision, chapter: chapter, page: pageIndex,
                                              chapterPages: chapterPages, zoom: settings.textZoom, theme: settings.theme.rawValue,
                                              layout: layout.signature, lineHeightPercent: settings.lineHeightPercent,
                                              pageMarginPx: settings.pageMarginPx, fontFamily: settings.font.rawValue,
                                              width: width, height: height, footPx: Int((footPoints * scale).rounded()))
            do {
                try PageNoteStore.prepareTextNote(id: id, note: note) {
                    guard let data = image.pngData() else { throw EpubError("The page could not be saved as a picture") }
                    return data
                }
                openNoteID = id
            } catch {
                show("Could not prepare page notes: \(error.localizedDescription)", long: true)
            }
        }
    }

    var bookAnnotations: [BookAnnotation] { app.annotations.annotations(for: item.id) }

    /// Paints this chapter's highlights for this exact edition. Runs after every settle and change.
    func paintAnnotations() {
        guard let view = pageView, documentReady, !loadingPage, let href = book?.chapters[chapter].path else { return }
        let paint = bookAnnotations.filter { $0.chapterHref == href && $0.contentSha256 == revision }.map(\.paint)
        guard !paint.isEmpty || paintedAnnotations > 0, let data = try? JSONSerialization.data(withJSONObject: paint) else { return }
        let navigation = navigationGeneration
        Task {
            await ReaderEngine.call("CloudShelfReader.paintAnnotations(\(String(decoding: data, as: UTF8.self)))", in: view.webView)
            guard pageView === view, navigation == navigationGeneration else { return }
            paintedAnnotations = paint.count
            if let word = pendingAnnotationWord {
                pendingAnnotationWord = nil
                goToWord(word)
            }
        }
    }

    /// Highlights the picked paragraph, or the words of it selected in the card.
    func addAnnotation(color: AnnotationColor, note: String? = nil, selection: NSRange?) {
        guard let picked = selectedParagraph, let href = book?.chapters[chapter].path,
              let range = SelectedWords.range(in: picked.text, words: picked.words, selection: selection) else {
            return show("This paragraph has no words to highlight.")
        }
        app.annotations.add(itemID: item.id, contentSha256: revision, chapterHref: href, startToken: range.start, endToken: range.end,
                            quote: range.quote, color: color, note: note)
        clearSelection()
        paintAnnotations()
    }

    func updateAnnotation(_ id: String, color: AnnotationColor? = nil, note: String? = nil) {
        app.annotations.update(id, color: color, note: note)
        editingAnnotationID = nil
        paintAnnotations()
    }

    func deleteAnnotation(_ id: String) {
        app.annotations.delete(id)
        editingAnnotationID = nil
        paintAnnotations()
    }

    /// Opens the annotation's chapter if needed and turns to the page holding its first word.
    func jump(to annotation: BookAnnotation) {
        showAnnotations = false
        guard let book, let target = book.chapterIndex(for: annotation.chapterHref), annotation.contentSha256 == revision else { return }
        markReaderNavigation()
        if target == chapter, documentReady, !loadingPage {
            goToWord(annotation.startToken)
        } else {
            pendingAnnotationWord = annotation.startToken
            goTo(target)
        }
    }

    private func goToWord(_ word: Int) {
        guard let view = pageView else { return }
        let navigation = navigationGeneration
        Task {
            let page = await ReaderEngine.callInt("CloudShelfReader.pageOf(CloudShelfReader.wordElement(\(word)))", in: view.webView)
            guard pageView === view, navigation == navigationGeneration, let page, page >= 0, page <= view.lastPage, page != view.pageIndex else { return }
            view.openPage(page)
        }
    }
}

/// Which words of a picked paragraph a highlight covers: those under the card's selection, or all.
nonisolated enum SelectedWords {
    /// `words` are the paragraph's word ordinals and texts in order. They are found in `text` one
    /// after another; the first and last that touch `selection` bound the highlight.
    static func range(in text: String, words: [(ordinal: Int, text: String)], selection: NSRange?) -> (start: Int, end: Int, quote: String)? {
        guard let first = words.first, let last = words.last else { return nil }
        let whole = (text as NSString)
        guard let selection, selection.length > 0, selection.location != NSNotFound else {
            return (first.ordinal, last.ordinal, quote(text))
        }
        var cursor = 0
        var covered: [(ordinal: Int, range: NSRange)] = []
        for word in words {
            let found = whole.range(of: word.text, options: [], range: NSRange(location: cursor, length: whole.length - cursor))
            guard found.location != NSNotFound else { continue }
            cursor = found.location + found.length
            if NSIntersectionRange(found, selection).length > 0 { covered.append((word.ordinal, found)) }
        }
        guard let start = covered.first, let end = covered.last else { return nil }
        let span = NSRange(location: start.range.location, length: end.range.location + end.range.length - start.range.location)
        return (start.ordinal, end.ordinal, quote(whole.substring(with: span)))
    }

    /// The words with whitespace collapsed, cut to 4,000 characters, as the engine quotes a selection.
    static func quote(_ text: String) -> String {
        String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(4000))
    }
}
