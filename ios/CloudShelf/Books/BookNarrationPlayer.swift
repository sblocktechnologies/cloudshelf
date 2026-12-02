import AVFoundation
import MediaPlayer
import Observation
import UIKit

/// Plays a book's narration for as long as the app lives, like Android's `BookNarrationService`
/// with its `MediaController`. The reader starts it and follows its position. Closing the reader
/// does not stop it, so it keeps playing in the background and a reopened reader re-attaches.
///
/// Music and narration share the one Now Playing slot. Whichever started last owns the Now
/// Playing info and the remote commands, and starting one pauses the other.
@Observable
final class BookNarrationPlayer {
    static let shared = BookNarrationPlayer()

    static let playbackError = "Narration could not continue. Check the connection and try again."

    /// What is loaded (Android: `currentMediaItem.mediaId` and its `audioSha256` extra). Nil when nothing is.
    private(set) var itemID: String?
    private(set) var audioSha256: String?
    /// Audio is actually advancing.
    private(set) var isPlaying = false
    /// Asked to play. It may still be buffering.
    private(set) var playWhenReady = false
    /// The recording is loaded and can play (Android: `Player.STATE_READY`).
    private(set) var isReady = false
    private(set) var positionMs: Int64 = 0
    /// Set on a player error and cleared by a new start.
    private(set) var errorMessage: String?

    @ObservationIgnored private let player = AudioMute.player()
    @ObservationIgnored private let tracker = PlaybackTracker(kind: .listen)
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var sourceSha256 = ""
    @ObservationIgnored private var title = ""
    @ObservationIgnored private var narrator = ""
    @ObservationIgnored private var durationMs: Int64 = 0
    @ObservationIgnored private var speed = 1.0
    @ObservationIgnored private var ended = false
    /// Counts loaded recordings, so a callback from a replaced one is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var seekGeneration = 0
    @ObservationIgnored private var seekPending = false
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var timeControlObservation: NSKeyValueObservation?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var lastCheckpoint = Date.distantPast
    @ObservationIgnored private var lastSynced: (itemID: String, positionMs: Int64)?
    @ObservationIgnored private var resumeAfterInterruption = false

    /// True while narration started after music did, so it owns Now Playing and the remote commands.
    @ObservationIgnored private var ownsNowPlaying = false
    @ObservationIgnored private var commandsRegistered = false
    @ObservationIgnored private var watchingMusic = false
    @ObservationIgnored private var lastRemoteCommand = Date.distantPast
    /// Music's position while it is not the one being controlled. See `settleMusic`.
    @ObservationIgnored private var musicPosition: Double = 0
    @ObservationIgnored private var artwork: MPMediaItemArtwork?
    @ObservationIgnored private var artworkURL: URL?
    @ObservationIgnored private var lastInfoCheck = Date.distantPast

    /// `defaults` holds the last checkpointed position. Tests pass their own suite.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        player.automaticallyWaitsToMinimizeStalling = true
        // The system calls time observers on the main queue as asked.
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 30, timescale: 1000), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        timeControlObservation = player.observe(\.timeControlStatus) { [weak self] _, _ in
            Task { @MainActor in self?.timeControlChanged() }
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let item = (note.object as? AVPlayerItem).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { self?.itemEnded(item, failed: false) }
        })
        observers.append(center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let item = (note.object as? AVPlayerItem).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { self?.itemEnded(item, failed: true) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
            let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated { self?.interrupted(type, shouldResume: options.contains(.shouldResume)) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
            // Headphones unplugged. Pausing is the iOS norm, though Android's narration plays on.
            if reason == .oldDeviceUnavailable { MainActor.assumeIsolated { self?.pause() } }
        })
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willTerminateNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkpoint() }
            })
        }
    }

    isolated deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    // MARK: Starting

    /// Android's `open` check: no blank id or URL, and both hashes are 64 hex digits.
    nonisolated static func accepts(itemID: String, url: URL, audioSha256: String, sourceSha256: String) -> Bool {
        !itemID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && NarrationMath.isSha256(audioSha256) && NarrationMath.isSha256(sourceSha256)
    }

    /// The headers of a narration audio request. `If-Match` pins the recording, so a changed one
    /// fails instead of playing against old timings. The token goes only to the configured
    /// server (same scheme, host and port). A local file gets no headers.
    /// The pin of a streamed recording: `If-Match` with its hash, so a changed file fails instead
    /// of playing under the old timings. A file on the device, or an unknown hash, has none. The
    /// bearer token is not decided here: `StreamAsset.make` adds it per request, for the server only.
    nonisolated static func pinHeaders(for url: URL, audioSha256: String) -> [String: String] {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return [:] }
        let sha = audioSha256.lowercased()
        return NarrationMath.isSha256(sha) ? ["If-Match": "\"sha256-\(sha)\""] : [:]
    }

    /// Starts a recording at a position and plays it. Refuses blank ids and hashes that are not
    /// 64 hex digits, and then leaves whatever was loaded alone.
    @discardableResult
    func start(app: AppModel, itemID: String, url: URL, audioSha256: String, sourceSha256: String, title: String,
               narrator: String, artworkURL: URL?, positionMs: Int64, speed: Double, durationMs: Int64, mediaType: String? = nil) -> Bool {
        guard Self.accepts(itemID: itemID, url: url, audioSha256: audioSha256, sourceSha256: sourceSha256) else { return false }
        // The recording being replaced keeps its place.
        setPlaying(false)
        checkpoint()

        self.app = app
        tracker.app = app
        generation += 1
        let generation = generation
        self.itemID = itemID
        self.audioSha256 = audioSha256.lowercased()
        self.sourceSha256 = sourceSha256.lowercased()
        self.title = title
        self.narrator = narrator
        self.durationMs = max(durationMs, 0)
        self.speed = NarrationMath.normalizedSpeed(speed)
        errorMessage = nil
        isReady = false
        ended = false
        lastSynced = nil
        lastCheckpoint = Date()
        self.positionMs = clamped(positionMs)

        let asset: AVURLAsset
        if !url.isFileURL, let client = app.client {
            asset = StreamAsset.make(url, client: client, headers: Self.pinHeaders(for: url, audioSha256: audioSha256), mediaType: mediaType)
        } else {
            asset = Self.localAsset(url, mediaType: mediaType)
        }
        let item = AVPlayerItem(asset: asset)
        // Keeps the voice's pitch at every speed.
        item.audioTimePitchAlgorithm = .timeDomain
        statusObservation = item.observe(\.status) { [weak self] item, _ in
            let status = item.status
            Task { @MainActor in self?.statusChanged(status, generation: generation) }
        }
        player.replaceCurrentItem(with: item)
        if self.positionMs > 0 { seekPlayer(to: self.positionMs) }

        if artworkURL != self.artworkURL {
            self.artworkURL = artworkURL
            artwork = nil
            loadArtwork(artworkURL)
        }
        watchMusic()
        resume()
        return true
    }

    /// A recording in a narration package on this device. The file is named `narration.audio`, which
    /// tells the system nothing, so the manifest's media type says what it is. ExoPlayer on Android
    /// reads the container itself.
    nonisolated static func localAsset(_ url: URL, mediaType: String?) -> AVURLAsset {
        guard let mediaType = mediaType?.trimmingCharacters(in: .whitespaces), !mediaType.isEmpty else { return AVURLAsset(url: url) }
        return AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: mediaType])
    }

    /// Android's `matchingNarrationController`: the hash compares without case, and nil asks for the item only.
    func holds(itemID: String, audioSha256: String?) -> Bool {
        guard let loaded = self.itemID, loaded == itemID else { return false }
        guard let audioSha256 else { return true }
        return self.audioSha256?.caseInsensitiveCompare(audioSha256) == .orderedSame
    }

    // MARK: Transport

    func play() {
        guard itemID != nil, errorMessage == nil else { return }
        resume()
    }

    func pause() {
        guard itemID != nil else { return }
        playWhenReady = false
        player.pause()
        refreshPosition()
        setPlaying(false)
        updateNowPlaying()
    }

    func seek(to ms: Int64) {
        guard itemID != nil else { return }
        positionMs = clamped(ms)
        if ended {
            ended = false
            isReady = player.currentItem?.status == .readyToPlay
        }
        seekPlayer(to: positionMs)
        updateNowPlaying()
    }

    func setSpeed(_ speed: Double) {
        self.speed = NarrationMath.normalizedSpeed(speed)
        player.defaultRate = Float(self.speed)
        if player.rate > 0 { player.rate = Float(self.speed) }
        updateNowPlaying()
    }

    /// Unloads everything. The reader does not call this on close.
    func stop() {
        guard itemID != nil else { return }
        playWhenReady = false
        player.pause()
        refreshPosition()
        setPlaying(false)
        checkpoint()
        generation += 1
        statusObservation = nil
        player.replaceCurrentItem(with: nil)
        itemID = nil
        audioSha256 = nil
        sourceSha256 = ""
        isReady = false
        ended = false
        positionMs = 0
        errorMessage = nil
        artwork = nil
        artworkURL = nil
        NowPlayingSlot.shared.release(.narration)
        if ownsNowPlaying {
            ownsNowPlaying = false
            applyCommandOwnership()
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        }
    }

    private func resume() {
        takeNowPlaying()
        playWhenReady = true
        player.defaultRate = Float(speed)
        player.play()
        updateNowPlaying()
    }

    private func clamped(_ ms: Int64) -> Int64 {
        durationMs > 0 ? max(0, min(ms, durationMs)) : max(0, ms)
    }

    private func seekPlayer(to ms: Int64) {
        seekGeneration += 1
        let seek = seekGeneration
        seekPending = true
        player.seek(to: CMTime(value: ms, timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, seek == self.seekGeneration else { return }
                self.seekPending = false
            }
        }
    }

    /// The player's own time. During a seek it still reports the old place, so the target stands.
    private func refreshPosition() {
        guard !seekPending, player.currentItem != nil else { return }
        let seconds = player.currentTime().seconds
        if seconds.isFinite { positionMs = clamped(Int64(seconds * 1000)) }
    }

    // MARK: Player events

    private func tick(_ time: CMTime) {
        guard itemID != nil, !seekPending, time.seconds.isFinite else { return }
        positionMs = clamped(Int64(time.seconds * 1000))
        guard isPlaying else { return }
        let now = Date()
        if now.timeIntervalSince(lastCheckpoint) >= 15 { checkpoint() }
        if now.timeIntervalSince(lastInfoCheck) >= 1 {
            lastInfoCheck = now
            reclaimNowPlayingInfo()
        }
    }

    private func timeControlChanged() {
        guard itemID != nil else { return }
        setPlaying(player.timeControlStatus == .playing && playWhenReady)
        updateNowPlaying()
    }

    /// One place for the playing flag: activity intervals are exact, and every stop is a checkpoint.
    private func setPlaying(_ playing: Bool) {
        guard playing != isPlaying else { return }
        isPlaying = playing
        if playing {
            tracker.playing(itemID)
        } else {
            tracker.stopped()
            checkpoint()
        }
    }

    private func statusChanged(_ status: AVPlayerItem.Status, generation: Int) {
        guard generation == self.generation, itemID != nil else { return }
        switch status {
        case .readyToPlay:
            isReady = !ended
            if durationMs <= 0, let seconds = player.currentItem?.duration.seconds, seconds.isFinite, seconds > 0 {
                durationMs = Int64(seconds * 1000)
            }
            updateNowPlaying()
        case .failed:
            fail()
        default:
            break
        }
    }

    private func itemEnded(_ item: ObjectIdentifier?, failed: Bool) {
        guard itemID != nil, let current = player.currentItem, item == ObjectIdentifier(current) else { return }
        if failed { return fail() }
        // Pause at the end and keep the place. Play needs a seek first, as on Android.
        ended = true
        isReady = false
        playWhenReady = false
        player.pause()
        if durationMs > 0 { positionMs = durationMs } else { refreshPosition() }
        if isPlaying { setPlaying(false) } else { checkpoint() }
        updateNowPlaying()
    }

    /// A rejected or broken source. The message is set first so the stop is not checkpointed:
    /// a recording that never played must not publish a false position.
    private func fail() {
        errorMessage = Self.playbackError
        isReady = false
        playWhenReady = false
        player.pause()
        setPlaying(false)
        updateNowPlaying()
    }

    private func interrupted(_ type: AVAudioSession.InterruptionType?, shouldResume: Bool) {
        guard itemID != nil else { return }
        switch type {
        case .began:
            resumeAfterInterruption = playWhenReady
            pause()
        case .ended:
            if resumeAfterInterruption, shouldResume, ownsNowPlaying { play() }
            resumeAfterInterruption = false
        default:
            break
        }
    }

    // MARK: Checkpoints

    /// The last checkpointed position for this item and recording on this device, or nil.
    nonisolated static func savedPosition(itemID: String, audioSha256: String) -> Int64? {
        savedPosition(itemID: itemID, audioSha256: audioSha256, defaults: .standard)
    }

    nonisolated static func savedPosition(itemID: String, audioSha256: String, defaults: UserDefaults) -> Int64? {
        guard defaults.string(forKey: Keys.itemID) == itemID,
              defaults.string(forKey: Keys.sha256)?.caseInsensitiveCompare(audioSha256) == .orderedSame,
              let position = (defaults.object(forKey: Keys.positionMs) as? NSNumber)?.int64Value, position >= 0 else { return nil }
        return position
    }

    /// One recording at a time, as on Android: a newer item replaces the last one.
    nonisolated static func storePosition(itemID: String, audioSha256: String, positionMs: Int64, defaults: UserDefaults) {
        defaults.set(itemID, forKey: Keys.itemID)
        defaults.set(audioSha256.lowercased(), forKey: Keys.sha256)
        defaults.set(NSNumber(value: max(positionMs, 0)), forKey: Keys.positionMs)
    }

    /// Android's prefs file `cloudshelf_book_narration` and its three keys.
    nonisolated private enum Keys {
        static let itemID = "cloudshelf_book_narration.itemId"
        static let sha256 = "cloudshelf_book_narration.sha256"
        static let positionMs = "cloudshelf_book_narration.positionMs"
    }

    /// Android's `savePosition`. Only a recording that is ready or has ended, with no error, has
    /// a position worth keeping.
    private func checkpoint() {
        guard let itemID, let audioSha256, isReady || ended, errorMessage == nil else { return }
        if !ended { refreshPosition() }
        lastCheckpoint = Date()
        let position = max(positionMs, 0)
        Self.storePosition(itemID: itemID, audioSha256: audioSha256, positionMs: position, defaults: defaults)
        // The same place twice would only add a record and claim the book was read again.
        if let lastSynced, lastSynced.itemID == itemID, lastSynced.positionMs == position { return }
        guard let app, NarrationMath.isSha256(sourceSha256) else { return }
        lastSynced = (itemID, position)
        let source = sourceSha256
        // A paused app is suspended soon after it leaves the screen. Ask for time to finish.
        let background = UIApplication.shared.beginBackgroundTask(withName: "Narration checkpoint")
        Task {
            await Self.saveProgress(app: app, itemID: itemID, sourceSha256: source, positionMs: position)
            UIApplication.shared.endBackgroundTask(background)
        }
    }

    /// The only use of `ProgressSync` here: the book's current place with the audio position added.
    private static func saveProgress(app: AppModel, itemID: String, sourceSha256: String, positionMs: Int64) async {
        var locator = app.progress.locator(itemID: itemID, kind: "book", content: sourceSha256) ?? SyncLocator(page: 0, fraction: 0)
        locator.audioPositionMs = positionMs
        await app.progress.save(itemID: itemID, kind: "book", content: sourceSha256, locator: locator)
    }

    // MARK: Now Playing and remote commands
    //
    // `MusicPlayer` registers its command handlers once and they always run. So both players'
    // handlers fire for every command. The rule here is "narration started last":
    // - Narration's handlers act only while `ownsNowPlaying`. Otherwise they report no item.
    // - While narration owns the slot, a remote command also reaches music. `settleMusic` undoes
    //   that: it pauses music again, puts its position back and rewrites the Now Playing info.
    //   It runs in the handler and once more on the next main-queue turn, so the order the
    //   system calls the two handlers in does not matter.
    // - Music that starts any other way (the app's own controls) takes the slot: narration
    //   pauses and stops acting on commands until it is played again.

    private func takeNowPlaying() {
        guard let app else { return }
        app.music.pause()
        musicPosition = app.music.position
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback || session.mode != .spokenAudio { try? session.setCategory(.playback, mode: .spokenAudio) }
        try? session.setActive(true)
        registerCommands()
        NowPlayingSlot.shared.claim(.narration)
        if !ownsNowPlaying {
            ownsNowPlaying = true
            applyCommandOwnership()
        }
        // Music rewrites the info a moment after it pauses. Take it back once that has happened.
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            reclaimNowPlayingInfo()
        }
    }

    /// Music started from its own controls. It has already written its Now Playing info.
    private func yieldNowPlaying() {
        ownsNowPlaying = false
        resumeAfterInterruption = false
        applyCommandOwnership()
        playWhenReady = false
        player.pause()
        refreshPosition()
        setPlaying(false)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
    }

    /// Follows music's playing flag and position. Observation fires once, so it re-arms itself.
    private func watchMusic() {
        guard !watchingMusic, let app else { return }
        watchingMusic = true
        withObservationTracking {
            _ = app.music.isPlaying
            _ = app.music.position
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.watchingMusic = false
                self.musicChanged()
                self.watchMusic()
            }
        }
    }

    private func musicChanged() {
        guard let app, itemID != nil, ownsNowPlaying else { return }
        if Date().timeIntervalSince(lastRemoteCommand) < 0.5 { return settleMusic() }
        if app.music.isPlaying { yieldNowPlaying() } else { musicPosition = app.music.position }
    }

    /// Undoes what a remote command meant for narration did to music.
    private func settleMusic() {
        guard let app, ownsNowPlaying else { return }
        if app.music.isPlaying { app.music.pause() }
        if abs(app.music.position - musicPosition) > 0.05 { app.music.seek(to: musicPosition) }
        updateNowPlaying()
    }

    private func registerCommands() {
        guard !commandsRegistered else { return }
        commandsRegistered = true
        let center = MPRemoteCommandCenter.shared()
        center.skipBackwardCommand.preferredIntervals = [10]
        center.skipForwardCommand.preferredIntervals = [10]
        center.playCommand.addTarget { [weak self] _ in
            self?.remote { player in
                // The system's Play restarts a finished recording, as Media3's session does.
                if player.ended { player.seek(to: 0) }
                player.play()
            } ?? .commandFailed
        }
        center.pauseCommand.addTarget { [weak self] _ in self?.remote { $0.pause() } ?? .commandFailed }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.remote { player in
                if player.playWhenReady { return player.pause() }
                if player.ended { player.seek(to: 0) }
                player.play()
            } ?? .commandFailed
        }
        center.skipBackwardCommand.addTarget { [weak self] _ in self?.remote { $0.seek(to: $0.positionMs - 10_000) } ?? .commandFailed }
        center.skipForwardCommand.addTarget { [weak self] _ in self?.remote { $0.seek(to: $0.positionMs + 10_000) } ?? .commandFailed }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let target = Int64(event.positionTime * 1000)
            return self?.remote { $0.seek(to: target) } ?? .commandFailed
        }
    }

    private func remote(_ action: (BookNarrationPlayer) -> Void) -> MPRemoteCommandHandlerStatus {
        guard ownsNowPlaying, itemID != nil else { return .noActionableNowPlayingItem }
        lastRemoteCommand = Date()
        refreshPosition()
        action(self)
        settleMusic()
        Task { settleMusic() }
        return .success
    }

    /// Narration skips by ten seconds and has no tracks. Music has tracks and no skip.
    private func applyCommandOwnership() {
        let center = MPRemoteCommandCenter.shared()
        center.skipBackwardCommand.isEnabled = ownsNowPlaying
        center.skipForwardCommand.isEnabled = ownsNowPlaying
        center.nextTrackCommand.isEnabled = !ownsNowPlaying
        center.previousTrackCommand.isEnabled = !ownsNowPlaying
    }

    private func updateNowPlaying() {
        guard ownsNowPlaying, itemID != nil else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: narrator,
            MPMediaItemPropertyPlaybackDuration: Double(durationMs) / 1000,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(positionMs) / 1000,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? speed : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: speed,
        ]
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// Rewrites the info when something else (music settling after its pause) replaced it.
    private func reclaimNowPlayingInfo() {
        guard ownsNowPlaying, itemID != nil else { return }
        let info = MPNowPlayingInfoCenter.default().nowPlayingInfo
        if info?[MPMediaItemPropertyTitle] as? String != title || info?[MPMediaItemPropertyArtist] as? String != narrator
            || info?[MPMediaItemPropertyAlbumTitle] != nil {
            updateNowPlaying()
        }
    }

    /// The system asks for artwork on its own queue, so the closure must not be main-actor isolated.
    nonisolated private static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    private func loadArtwork(_ url: URL?) {
        guard let url, let loader = app?.images else { return }
        Task {
            guard let image = try? await loader.image(url, maxPixel: 600), url == artworkURL else { return }
            artwork = Self.makeArtwork(image)
            updateNowPlaying()
        }
    }
}
