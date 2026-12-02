import AVFoundation
import MediaPlayer
import Observation

/// Music and book narration share the system's one Now Playing slot. Whichever started last owns
/// the Now Playing info and the remote commands, and the other one leaves them alone.
@Observable
final class NowPlayingSlot {
    static let shared = NowPlayingSlot()

    enum Owner: Sendable { case music, narration, video }

    private(set) var owner: Owner?

    /// Narration or a video holds the slot: music leaves the info and the commands alone.
    var heldFromMusic: Bool { owner == .narration || owner == .video }

    func claim(_ owner: Owner) { self.owner = owner }

    func release(_ owner: Owner) { if self.owner == owner { self.owner = nil } }
}

/// Owns the single AVPlayer for music, with the rules of Android's `MusicPlayerService` and
/// `MusicPlayerConnection`. Queue, position and modes persist across launches without autoplay.
@Observable
final class MusicPlayer {
    weak var app: AppModel? { didSet { restoreIfNeeded() } }

    private(set) var queue: [MediaItem] = []
    private(set) var index = 0
    /// The player means to play. Audio may still be buffering.
    private(set) var playWhenReady = false
    /// The last track of the queue played to its end.
    private(set) var ended = false
    private(set) var isBuffering = false
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    /// Favorites, playlists and history, offline first. The three properties below read through to it.
    let state = MusicStateStore()
    var favorites: Set<String> { state.favorites }
    var playlists: [MusicPlaylist] { state.playlists.map { MusicPlaylist(id: $0.id, name: $0.name, trackIds: $0.trackIds) } }
    var historyIDs: [String] { state.history.map(\.trackId) }
    /// A player mode, as in Media3: the queue keeps its order and the player walks a shuffled one.
    var shuffle = false {
        didSet {
            // The order was made with the queue, as Media3's is. Turning shuffle on only starts using it.
            guard shuffle != oldValue else { return }
            persist()
        }
    }
    var repeatMode: RepeatMode = .off { didSet { persist() } }
    /// Android's error line for the current track, or nil. Retry clears it.
    private(set) var playbackError: String?
    var lastError: String?
    var volume: Double = 1 { didSet { applySound(); UserDefaults.standard.set(volume, forKey: "music.volume") } }
    /// Loudness, equalizer, bass and speed, saved per device like Android's `music_sound`.
    var sound = SoundSettings.load() { didSet { sound.save(); applySound() } }
    private(set) var sleepEndsAt: Date?

    enum RepeatMode: String, Codable {
        case off, all, one

        /// Media3's integers, as the saved queue holds them.
        var media3: Int { self == .off ? 0 : self == .one ? 1 : 2 }
        init(media3: Int) { self = media3 == 1 ? .one : media3 == 2 ? .all : .off }
    }

    private let player = AudioMute.player()
    let tracker = PlaybackTracker(kind: .listen)
    private var timeObserver: Any?
    private var observers: [NSObjectProtocol] = []
    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    /// The queue index whose item is loaded or loading. Nil while idle: after a restore, a close or an error.
    private var preparedIndex: Int?
    private var recordedStart = false
    private var processor: SoundProcessor?
    private var prepareGeneration = 0
    private var isPreparing = false
    private var sleepTask: Task<Void, Never>?
    private var sleepFade = 1.0
    private var order = PlayOrder()
    private var random = SystemRandomNumberGenerator()
    private var retriedErrorFor: String?
    private var retryTask: Task<Void, Never>?
    /// The current item reached ready, so its position is worth a checkpoint.
    private var reachedReady = false
    private var lastCheckpoint: (id: String, position: Double, completed: Bool)?
    private var lastSave = Date.distantPast
    private var playedAtMs: Int64 = 0
    /// Set by Close and the idle close until a new queue arrives, so the empty player keeps the saved queue.
    private var keepsSnapshot = false
    private var restored = false
    private var idleTask: Task<Void, Never>?
    private var resumeAfterInterruption = false
    private var playsLocalFile = false

    var current: MediaItem? { queue.indices.contains(index) ? queue[index] : nil }

    /// True when the control should offer Pause: as soon as Play is tapped, while buffering too.
    var isPlaying: Bool { playWhenReady && !ended && playbackError == nil && current != nil }

    var hasNext: Bool {
        current != nil && order.next(after: index, count: queue.count, shuffle: shuffle, repeatAll: repeatMode == .all) != nil
    }

    var hasPrevious: Bool {
        guard current != nil else { return false }
        return position > MusicRules.previousRestartSeconds
            || order.previous(before: index, count: queue.count, shuffle: shuffle, repeatAll: repeatMode == .all) != nil
    }

    init() {
        Platform.prepareAudioPlayback()
        state.client = { [weak self] in self?.app?.client }
        #if !os(macOS)
        // Android's snackbar for a music change that could not be kept.
        state.onLocalFailure = { ShelfMessages.shared.show($0) }
        #endif
        player.automaticallyWaitsToMinimizeStalling = true
        volume = UserDefaults.standard.object(forKey: "music.volume") as? Double ?? 1
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let ended = (note.object as? AVPlayerItem).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, let current = self.player.currentItem, ended == ObjectIdentifier(current) else { return }
                self.trackEnded()
            }
        })
        observers.append(center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let failed = (note.object as? AVPlayerItem).map(ObjectIdentifier.init)
            let kind = PlaybackErrorKind.of(note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? any Error)
            MainActor.assumeIsolated {
                guard let self, let current = self.player.currentItem, failed == ObjectIdentifier(current) else { return }
                self.fail(kind)
            }
        })
        timeControlObservation = player.observe(\.timeControlStatus) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor in self?.timeControlChanged(status) }
        }
        setUpRemoteCommands()
        observeSession()
    }

    // MARK: Queue

    /// Android's `play(items, startItemId)`. Tapping the current track toggles it, tapping another
    /// track of the queued collection jumps to it, and anything else replaces the queue. Without a
    /// start track the collection resumes when it is the one already queued.
    func playCollection(_ tracks: [MediaItem], startID: String? = nil) {
        let playable = Self.playable(tracks)
        guard !playable.isEmpty else { return }
        switch MusicRules.decidePlayAction(queuedIDs: queue.map(\.id), currentID: current?.id, requestedIDs: playable.map(\.id), startID: startID) {
        case .toggle: togglePlay()
        case .seekTo(let index): jump(to: index)
        case .replace(let start): play(playable, startAt: start)
        }
    }

    /// Replaces the queue and starts at `start`. The opened track goes to Recently opened.
    func play(_ tracks: [MediaItem], startAt start: Int = 0) {
        let tracks = Self.playable(tracks)
        guard !tracks.isEmpty else { return }
        let start = min(max(start, 0), tracks.count - 1)
        checkpoint()
        setQueue(tracks, index: start)
        retriedErrorFor = nil
        app?.recents.record(tracks[start].id)
        app?.widgets.schedule()
        prepare(index: start, autoplay: true)
    }

    /// Inserts after the current track. An empty queue takes the tracks without starting.
    func playNext(_ tracks: [MediaItem]) {
        let tracks = Self.playable(tracks)
        guard !tracks.isEmpty else { return }
        guard current != nil else { return load(tracks) }
        queue.insert(contentsOf: tracks, at: index + 1)
        order.insert(count: tracks.count, at: index + 1, using: &random)
        queueChanged()
    }

    /// Appends at the end. An empty queue takes the tracks without starting.
    func addToQueue(_ tracks: [MediaItem]) {
        let tracks = Self.playable(tracks)
        guard !tracks.isEmpty else { return }
        guard current != nil else { return load(tracks) }
        order.insert(count: tracks.count, at: queue.count, using: &random)
        queue.append(contentsOf: tracks)
        queueChanged()
    }

    /// Jumps to a queue index from its start and plays.
    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        checkpoint()
        prepare(index: i, autoplay: true)
    }

    func remove(at offsets: IndexSet) {
        for i in offsets.sorted(by: >) { remove(at: i) }
    }

    /// Removing the current track moves on to the one that takes its place.
    func remove(at i: Int) {
        guard queue.indices.contains(i) else { return }
        let removingCurrent = i == index
        if removingCurrent { checkpoint() }
        queue.remove(at: i)
        order.remove(at: i)
        if queue.isEmpty { stop(); return }
        if i < index { index -= 1 }
        index = min(index, queue.count - 1)
        if removingCurrent {
            if preparedIndex != nil { prepare(index: index, autoplay: playWhenReady) } else { showIdle(at: index, position: 0) }
        } else {
            if preparedIndex != nil { preparedIndex = index }
            queueChanged()
        }
    }

    func move(from source: IndexSet, to destination: Int) {
        guard let from = source.first, source.count == 1 else { return }
        move(from: from, to: destination > from ? destination - 1 : destination)
    }

    /// Android's `moveInQueue`: remove at `from`, insert at `to`. The current track keeps playing.
    func move(from: Int, to: Int) {
        guard queue.indices.contains(from), queue.indices.contains(to), from != to else { return }
        queue.insert(queue.remove(at: from), at: to)
        order.move(from: from, to: to)
        if index == from { index = to } else if from < index, to >= index { index -= 1 } else if from > index, to <= index { index += 1 }
        if preparedIndex != nil { preparedIndex = index }
        queueChanged()
    }

    /// Clears the queue and the saved queue.
    func stop() {
        checkpoint()
        keepsSnapshot = false
        unload()
        persist()
    }

    /// Closes the player but keeps the saved queue, as Android does from the mini player and
    /// after a queue has been left paused for two hours.
    func close() {
        checkpoint()
        persist()
        keepsSnapshot = true
        unload()
    }

    private func unload() {
        prepareGeneration += 1
        retryTask?.cancel()
        idleTask?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        statusObservation = nil
        processor = nil
        preparedIndex = nil
        isPreparing = false
        queue = []
        order = PlayOrder()
        index = 0
        position = 0
        duration = 0
        playWhenReady = false
        ended = false
        isBuffering = false
        playbackError = nil
        reachedReady = false
        tracker.stopped()
        if !NowPlayingSlot.shared.heldFromMusic { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
        NowPlayingSlot.shared.release(.music)
        app?.widgets.musicChanged()
    }

    private static func playable(_ tracks: [MediaItem]) -> [MediaItem] {
        tracks.filter { $0.type == .music && $0.primaryFile != nil }
    }

    private func setQueue(_ tracks: [MediaItem], index: Int) {
        queue = tracks
        self.index = index
        order.reset(count: tracks.count, using: &random)
        keepsSnapshot = false
    }

    /// A queue set without playing: the mini player shows the first track and Play starts it.
    private func load(_ tracks: [MediaItem]) {
        setQueue(tracks, index: 0)
        showIdle(at: 0, position: 0)
        scheduleIdleClose()
    }

    private func showIdle(at index: Int, position: Double) {
        prepareGeneration += 1
        player.pause()
        player.replaceCurrentItem(with: nil)
        statusObservation = nil
        preparedIndex = nil
        isPreparing = false
        self.index = index
        self.position = position
        duration = current?.media?.music?.durationSeconds ?? 0
        ended = false
        playbackError = nil
        reachedReady = false
        persist()
        updateNowPlaying()
    }

    private func queueChanged() {
        applySound()
        persist()
    }

    // MARK: Transport

    /// Media3's rule: idle prepares, ended restarts, otherwise the intent to play flips.
    func togglePlay() {
        guard current != nil else { return }
        if isPlaying { pause() } else { resume() }
    }

    func resume() {
        guard current != nil else { return }
        if playbackError != nil { return retry() }
        if preparedIndex != index || (player.currentItem == nil && !isPreparing) {
            prepare(index: index, autoplay: true, seekTo: ended ? 0 : position)
            return
        }
        if ended {
            ended = false
            position = 0
            player.seek(to: .zero)
        }
        playWhenReady = true
        claimSlot()
        player.play()
        playStateChanged()
    }

    func pause() {
        guard current != nil else { return }
        player.pause()
        playWhenReady = false
        playStateChanged()
    }

    /// The error line's Retry: load the track again where it stopped, and play.
    func retry() {
        guard current != nil else { return }
        retryTask?.cancel()
        prepare(index: index, autoplay: true, seekTo: position)
    }

    func next() {
        guard let target = order.next(after: index, count: queue.count, shuffle: shuffle, repeatAll: repeatMode == .all) else { return }
        checkpoint()
        move(to: target)
    }

    /// Goes back a track, or to the start of this one once it has played three seconds.
    func previous() {
        guard current != nil else { return }
        if position <= MusicRules.previousRestartSeconds,
           let target = order.previous(before: index, count: queue.count, shuffle: shuffle, repeatAll: repeatMode == .all) {
            checkpoint()
            move(to: target)
        } else {
            seek(to: 0)
        }
    }

    /// Next and Previous keep the intent: a paused player stays paused on the new track.
    private func move(to target: Int) {
        if preparedIndex == nil, !playWhenReady { showIdle(at: target, position: 0) } else { prepare(index: target, autoplay: playWhenReady) }
    }

    func seek(to seconds: Double) {
        let seconds = max(seconds, 0)
        position = seconds
        if ended, seconds < duration { ended = false }
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        persist()
        updateNowPlaying()
    }

    /// Off, All, One, Off.
    func cycleRepeat() {
        repeatMode = repeatMode == .off ? .all : repeatMode == .all ? .one : .off
    }

    private func trackEnded() {
        // Every pass that plays to its end is saved as completed, repeat one too.
        checkpoint(completed: true)
        if repeatMode == .one {
            lastCheckpoint = nil
            position = 0
            player.seek(to: .zero)
            player.play()
            return
        }
        if let target = order.next(after: index, count: queue.count, shuffle: shuffle, repeatAll: repeatMode == .all) {
            prepare(index: target, autoplay: true)
        } else {
            ended = true
            position = duration
            playStateChanged()
        }
    }

    private func prepare(index i: Int, autoplay: Bool, seekTo: Double? = nil) {
        guard let app, queue.indices.contains(i) else { return }
        index = i
        let track = queue[i]
        retryTask?.cancel()
        prepareGeneration += 1
        let generation = prepareGeneration
        player.replaceCurrentItem(with: nil)
        statusObservation = nil
        preparedIndex = i
        recordedStart = false
        reachedReady = false
        ended = false
        position = seekTo ?? 0
        duration = track.media?.music?.durationSeconds ?? 0
        playbackError = nil
        lastError = nil
        playWhenReady = autoplay
        guard let file = track.primaryFile, let client = app.client else { return fail(.fileMissing) }
        if MusicRules.undecodable(codec: track.media?.music?.codec, mediaType: file.mediaType, name: file.name) { return fail(.format) }
        // A verified offline copy wins over the stream.
        let local = app.offline.localPrimary(track)
        playsLocalFile = local != nil
        let asset: AVURLAsset
        if let local {
            asset = AVURLAsset(url: local)
        } else {
            // If-Match pins the stream to the catalog's edition.
            var pin: [String: String] = [:]
            if let revision = MusicRules.audioSourceRevisionHeader(scheme: file.contentUrl.scheme, hash: file.sha256) {
                pin["If-Match"] = revision
            }
            asset = StreamAsset.make(file.contentUrl, client: client, headers: pin)
        }
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .spectral
        statusObservation = item.observe(\.status) { [weak self] item, _ in
            let status = item.status
            let kind = PlaybackErrorKind.of(item.error, status: StreamLoader.httpStatus(of: item.error) ?? item.errorLog()?.events.last.map { Int($0.errorStatusCode) })
            Task { @MainActor in
                guard let self, generation == self.prepareGeneration else { return }
                if status == .failed { self.fail(kind) } else if status == .readyToPlay { self.becameReady() }
            }
        }
        isPreparing = true
        isBuffering = autoplay
        if autoplay { claimSlot() }
        let processor = SoundProcessor(gainDb: normalizationGainDb(for: track) ?? 0, settings: sound)
        Task {
            // The tap needs the asset's audio track, so attach it before the item reaches the player.
            let audioTrack = try? await asset.loadTracks(withMediaType: .audio).first
            guard generation == prepareGeneration else { return }
            let mix = audioTrack.flatMap { processor.audioMix(for: $0) }
            item.audioMix = mix
            self.processor = mix == nil ? nil : processor
            // While tests run the tap itself puts out silence. A track with no tap is muted at the player.
            if AudioMute.isOn { player.isMuted = mix == nil }
            isPreparing = false
            player.replaceCurrentItem(with: item)
            applySound()
            if let seekTo, seekTo > 0 {
                await player.seek(to: CMTime(seconds: seekTo, preferredTimescale: 600))
            }
            guard generation == prepareGeneration else { return }
            if playWhenReady { player.play() }
        }
        playStateChanged()
    }

    private func becameReady() {
        reachedReady = true
        retriedErrorFor = nil
        if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 { duration = d }
        checkpoint()
        updateNowPlaying()
    }

    /// The track cannot play. A network error is retried once per track after a moment. After
    /// that the error line and its Retry button stay.
    private func fail(_ kind: PlaybackErrorKind) {
        guard let track = current else { return }
        prepareGeneration += 1
        player.pause()
        player.replaceCurrentItem(with: nil)
        statusObservation = nil
        preparedIndex = nil
        isPreparing = false
        isBuffering = false
        playbackError = kind.text
        lastError = kind.text
        tracker.stopped()
        persist()
        updateNowPlaying()
        guard kind.isNetwork, playWhenReady, retriedErrorFor != track.id else { return }
        retriedErrorFor = track.id
        retryTask = Task {
            try? await Task.sleep(for: MusicRules.retryDelay)
            guard !Task.isCancelled, playbackError != nil, current?.id == track.id else { return }
            prepare(index: index, autoplay: true, seekTo: position)
        }
    }

    private func timeControlChanged(_ status: AVPlayer.TimeControlStatus) {
        isBuffering = playWhenReady && preparedIndex != nil && status == .waitingToPlayAtSpecifiedRate
        if status == .playing {
            tracker.playing(current?.id)
            playedAtMs = Self.nowMs
        } else {
            // A stall closes the interval too, as Android's `isPlaying` does.
            tracker.stopped()
        }
        updateNowPlaying()
    }

    private func tick(_ time: CMTime) {
        guard player.currentItem != nil, preparedIndex == index, !ended else { return }
        position = time.seconds.isFinite ? max(time.seconds, 0) : 0
        if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 { duration = d }
        isBuffering = playWhenReady && player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        guard playWhenReady, player.timeControlStatus == .playing, let id = current?.id else { return }
        if !recordedStart {
            recordedStart = true
            Task { await recordHistory(id) }
        }
        if Date().timeIntervalSince(lastSave) >= MusicRules.checkpointSeconds {
            checkpoint()
            persist()
        }
    }

    /// Runs on every change of the intent to play: saves, checkpoints and restarts the idle timer.
    private func playStateChanged() {
        if playWhenReady, !ended { playedAtMs = Self.nowMs }
        checkpoint()
        persist()
        scheduleIdleClose()
        applySound()
        updateNowPlaying()
    }

    // MARK: Sound

    /// The server's EBU R128 gain for a track: album gain when the queue is one album, otherwise track gain.
    private func normalizationGainDb(for track: MediaItem) -> Double? {
        guard sound.loudnessNormalization, let loudness = track.media?.music?.loudness else { return nil }
        let albums = Set(queue.map { $0.media?.music?.albumId })
        return LoudnessGain.normalizationGainDb(trackGainDb: loudness.trackGainDb, trackPeakDbtp: loudness.trackPeakDbtp,
                                                albumGainDb: loudness.albumGainDb, albumPeakDbtp: loudness.albumPeakDbtp,
                                                albumMode: albums.count == 1 && albums.first != nil)
    }

    /// Sends gain and equalizer settings to the tap, which can boost as well as cut. Without a tap,
    /// player volume can only cut. Speed keeps pitch and the sleep fade scales the output.
    private func applySound() {
        let gainDb = current.flatMap(normalizationGainDb(for:)) ?? 0
        if let processor {
            processor.update(gainDb: gainDb, settings: sound)
            player.volume = Float(volume * sleepFade)
        } else {
            player.volume = Float(volume * LoudnessGain.linear(min(gainDb, 0)) * sleepFade)
        }
        let speed = Float(min(max(sound.playbackSpeed, 0.5), 2))
        player.defaultRate = speed
        if player.rate > 0, player.rate != speed { player.rate = speed }
    }

    func usePreset(_ name: String) {
        guard let preset = Equalizer.presets.first(where: { $0.name == name }) else { return }
        var next = sound
        next.equalizerEnabled = true
        next.bandLevelsMb = preset.levels
        next.presetName = name
        sound = next
    }

    /// What the sound path is doing, for checks: whether a tap is attached, how much it has processed
    /// and how loud its last buffer was.
    var soundProbe: (tap: Bool, local: Bool, frames: Int, peak: Float) {
        let meter = processor?.meter ?? (0, 0)
        return (processor != nil, playsLocalFile, meter.0, meter.1)
    }

    // MARK: Sleep timer

    func setSleepTimer(minutes: Int?) {
        setSleep(minutes.map { Date().addingTimeInterval(Double($0) * 60) })
    }

    /// Ends after what is left of the current track. Speed is not allowed for, as on Android.
    func sleepAtEndOfTrack() {
        guard let remaining = MusicRules.endOfTrackSleep(duration: duration, position: position) else { return }
        setSleep(Date().addingTimeInterval(remaining))
    }

    private func setSleep(_ end: Date?) {
        sleepTask?.cancel()
        sleepEndsAt = end.flatMap { $0 > Date() ? $0 : nil }
        sleepFade = 1
        applySound()
        guard sleepEndsAt != nil else { return }
        sleepTask = Task {
            while !Task.isCancelled, let end = sleepEndsAt {
                let remaining = end.timeIntervalSinceNow
                if remaining <= 0 {
                    pause()
                    sleepEndsAt = nil
                    sleepFade = 1
                    applySound()
                    return
                }
                // Fade through the last ten seconds, as on Android.
                if remaining < MusicRules.sleepFadeSeconds { sleepFade = MusicRules.sleepFade(remaining: remaining); applySound() }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    // MARK: Server state

    /// Replays queued changes and takes the server state. The changes below go through `state`:
    /// each one is kept on disk first, so it works offline and is sent on a later refresh.
    func refreshState() async {
        guard let app, app.client != nil else { return }
        restoreIfNeeded()
        // The catalog is whole here: changes for tracks it no longer holds can never be sent.
        state.prune(knownTrackIDs: Set(app.itemsByID.values.filter { $0.type == .music }.map(\.id)))
        do {
            try await state.refresh()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func isFavorite(_ id: String) -> Bool { favorites.contains(id) }

    func toggleFavorite(_ id: String) {
        Task { await state.setFavorite(id, !state.isFavorite(id)) }
    }

    func createPlaylist(named name: String, with trackIDs: [String] = []) async {
        let playlist = await state.createPlaylist(named: name)
        if !trackIDs.isEmpty { await state.replacePlaylistTracks(playlist.id, with: trackIDs) }
    }

    func add(_ trackIDs: [String], to playlist: MusicPlaylist) async {
        var ids = playlist.trackIds
        for id in trackIDs where !ids.contains(id) { ids.append(id) }
        await state.replacePlaylistTracks(playlist.id, with: ids)
    }

    func setTracks(_ trackIDs: [String], of playlist: MusicPlaylist) async {
        await state.replacePlaylistTracks(playlist.id, with: trackIDs)
    }

    func deletePlaylist(_ playlist: MusicPlaylist) async {
        await state.deletePlaylist(playlist.id)
    }

    private func recordHistory(_ id: String) async {
        await state.recordHistory(id)
    }

    // MARK: Listening position

    /// Saves the current track's position to the progress sync as Android does: stream kind `audio`,
    /// keyed by item and file hash. Only once the track has reached ready and its length is known.
    /// A queue that has played to its end stays completed in every later checkpoint, as on Android.
    private func checkpoint(completed: Bool = false) {
        guard reachedReady, playbackError == nil, duration > 0, let app, let track = current,
              let hash = track.primaryFile?.sha256.lowercased(),
              MusicRules.audioSourceRevisionHeader(scheme: "https", hash: hash) != nil else { return }
        let (place, completed) = MusicRules.checkpoint(position: position, duration: duration, completed: completed, ended: ended)
        if let last = lastCheckpoint, last.id == track.id, last.position == place, last.completed == completed { return }
        lastCheckpoint = (track.id, place, completed)
        app.progress.saveInBackground(itemID: track.id, kind: "audio", content: hash,
                                      locator: SyncLocator(page: 0, fraction: 0, position: place, duration: duration, completed: completed))
    }

    // MARK: Persistence

    static var nowMs: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    /// The queue, index, position and modes, in Android's JSON. An empty queue removes the saved
    /// one, except after Close.
    private func persist() {
        lastSave = Date()
        let defaults = UserDefaults.standard
        if queue.isEmpty {
            if !keepsSnapshot { defaults.removeObject(forKey: QueueSnapshot.key) }
            return
        }
        if playWhenReady, !ended, player.timeControlStatus == .playing { playedAtMs = Self.nowMs }
        let snapshot = QueueSnapshot(trackIDs: queue.map(\.id), index: index, positionMs: Int64(max(position, 0) * 1000),
                                     shuffle: shuffle, repeatMode: repeatMode.media3, playedAtMs: playedAtMs)
        defaults.set(snapshot.encoded(), forKey: QueueSnapshot.key)
    }

    /// Rebuilds a recently played queue from the catalog without loading it, so nothing plays until
    /// Play is tapped. A queue last played over two hours ago is left alone. Runs once per launch.
    private func restoreIfNeeded(anyAge: Bool = false) {
        guard !restored, let app, !app.itemsByID.isEmpty else { return }
        restored = true
        guard queue.isEmpty, let snapshot = QueueSnapshot.decode(UserDefaults.standard.string(forKey: QueueSnapshot.key)),
              anyAge || snapshot.isFresh(nowMs: Self.nowMs) else { return }
        let tracks = Self.playable(snapshot.trackIDs.compactMap(app.item))
        guard !tracks.isEmpty else { return }
        let wanted = snapshot.trackIDs.indices.contains(snapshot.index) ? snapshot.trackIDs[snapshot.index] : nil
        let start = tracks.firstIndex { $0.id == wanted } ?? 0
        queue = tracks
        index = start
        order.reset(count: tracks.count, using: &random)
        shuffle = snapshot.shuffle
        repeatMode = RepeatMode(media3: snapshot.repeatMode)
        playedAtMs = snapshot.playedAtMs
        position = Double(snapshot.positionMs) / 1000
        duration = current?.media?.music?.durationSeconds ?? 0
        persist()
        scheduleIdleClose()
    }

    /// Brings the saved queue back whatever its age, for the widget's Play with nothing loaded, as
    /// Media3's playback resumption does on Android. False when there is no queue to bring back.
    @discardableResult
    func resumeSavedQueue() -> Bool {
        guard current == nil else { return true }
        restored = false
        restoreIfNeeded(anyAge: true)
        // Played now, so the idle check that follows a restore leaves it alone.
        if current != nil { playedAtMs = Self.nowMs }
        return current != nil
    }

    /// A queue left not playing for two hours is closed. The saved queue stays.
    private func scheduleIdleClose() {
        idleTask?.cancel()
        guard !queue.isEmpty, !(playWhenReady && !ended && playbackError == nil) else { return }
        if playedAtMs == 0 { playedAtMs = Self.nowMs }
        idleTask = Task {
            while !Task.isCancelled {
                if closeIfIdle() { return }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    /// Also run when the app returns to the screen: a timer does not run while the app is suspended.
    @discardableResult
    func closeIfIdle(nowMs: Int64 = MusicPlayer.nowMs) -> Bool {
        guard !queue.isEmpty, !isPlaying else { return true }
        guard nowMs - playedAtMs >= MusicRules.idleQueueTimeoutMs else { return false }
        close()
        return true
    }

    // MARK: Audio session

    private func claimSlot() {
        NowPlayingSlot.shared.claim(.music)
        #if !os(macOS)
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback || session.mode != .default { try? session.setCategory(.playback, mode: .default) }
        try? session.setActive(true)
        #endif
    }

    /// A call or another app's audio pauses music and it resumes when the system says so. Headphones
    /// unplugged pauses, as Android does on "becoming noisy". Leaving the screen saves the place.
    private func observeSession() {
        #if !os(macOS)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
            let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated { self?.interrupted(type, shouldResume: options.contains(.shouldResume)) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
            if reason == .oldDeviceUnavailable { MainActor.assumeIsolated { self?.outputLost() } }
        })
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willTerminateNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.checkpoint()
                    self?.persist()
                }
            })
        }
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.closeIfIdle() }
        })
        #endif
    }

    func interrupted(_ type: AVAudioSessionInterruption?, shouldResume: Bool) {
        guard current != nil, !NowPlayingSlot.shared.heldFromMusic else { return }
        switch type {
        case .began:
            resumeAfterInterruption = isPlaying
            if isPlaying { pause() }
        case .ended:
            if resumeAfterInterruption, shouldResume { resume() }
            resumeAfterInterruption = false
        default:
            break
        }
    }

    func outputLost() {
        if isPlaying { pause() }
    }

    // MARK: System media controls

    private func setUpRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in self?.remote { $0.resume() } ?? .commandFailed }
        center.pauseCommand.addTarget { [weak self] _ in self?.remote { $0.pause() } ?? .commandFailed }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in self?.remote { $0.togglePlay() } ?? .commandFailed }
        center.nextTrackCommand.addTarget { [weak self] _ in self?.remote { $0.next() } ?? .commandFailed }
        center.previousTrackCommand.addTarget { [weak self] _ in self?.remote { $0.previous() } ?? .commandFailed }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let target = event.positionTime
            return self?.remote { $0.seek(to: target) } ?? .commandFailed
        }
    }

    /// Commands meant for narration are not music's to act on.
    private func remote(_ action: (MusicPlayer) -> Void) -> MPRemoteCommandHandlerStatus {
        guard current != nil, !NowPlayingSlot.shared.heldFromMusic else { return .noActionableNowPlayingItem }
        action(self)
        return .success
    }

    private var artworkURL: URL?
    private var artwork: MPMediaItemArtwork?

    /// The system asks for artwork on its own queue, so the closure must not be main-actor isolated.
    nonisolated private static func artwork(_ image: PlatformImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    private func updateNowPlaying() {
        app?.widgets.musicChanged()
        guard !NowPlayingSlot.shared.heldFromMusic else { return }
        guard let track = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        if artworkURL != track.cover {
            artworkURL = track.cover
            artwork = nil
            if let url = track.cover, let loader = app?.images {
                Task {
                    guard let image = try? await loader.image(url, maxPixel: 600), artworkURL == url else { return }
                    artwork = Self.artwork(image)
                    updateNowPlaying()
                }
            }
        }
        let speed = min(max(sound.playbackSpeed, 0.5), 2)
        let advancing = isPlaying && !isBuffering
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.media?.music?.artist ?? "",
            MPMediaItemPropertyAlbumTitle: track.media?.music?.album ?? "",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: advancing ? speed : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: speed,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: index,
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.count,
        ]
        if let number = track.media?.music?.trackNumber { info[MPMediaItemPropertyAlbumTrackNumber] = number }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
        let center = MPRemoteCommandCenter.shared()
        center.nextTrackCommand.isEnabled = hasNext
        center.previousTrackCommand.isEnabled = true
    }
}

#if os(macOS)
/// macOS has no audio session. The type exists so the shared player compiles for both.
enum AVAudioSessionInterruption { case began, ended }
#else
typealias AVAudioSessionInterruption = AVAudioSession.InterruptionType
#endif
