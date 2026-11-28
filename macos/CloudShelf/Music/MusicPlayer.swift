import AVFoundation
import AppKit
import MediaPlayer
import Observation

/// Owns the single AVPlayer for music. Queue, position and modes persist across launches.
@Observable
final class MusicPlayer {
    weak var app: AppModel?

    private(set) var queue: [MediaItem] = []
    private(set) var index = 0
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var favorites: Set<String> = []
    private(set) var playlists: [MusicPlaylist] = []
    private(set) var historyIDs: [String] = []
    var shuffle = false { didSet { persist() } }
    var repeatMode: RepeatMode = .off { didSet { persist() } }
    var lastError: String?
    var volume: Double = 1 { didSet { applySound(); UserDefaults.standard.set(volume, forKey: "music.volume") } }
    /// Loudness, equalizer, bass and speed, saved per Mac like Android's `music_sound`.
    var sound = SoundSettings.load() { didSet { sound.save(); applySound() } }
    private(set) var sleepEndsAt: Date?

    enum RepeatMode: String, Codable { case off, all, one }

    private let player = AVPlayer()
    let tracker = PlaybackTracker(kind: .listen)
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var restoredPosition: Double?
    private var preparedIndex: Int?
    private var recordedStart = false
    private var processor: SoundProcessor?
    private var prepareGeneration = 0
    private var isPreparing = false
    private var sleepTask: Task<Void, Never>?
    private var sleepFade = 1.0

    var current: MediaItem? { queue.indices.contains(index) ? queue[index] : nil }

    init() {
        player.automaticallyWaitsToMinimizeStalling = true
        volume = UserDefaults.standard.object(forKey: "music.volume") as? Double ?? 1
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let ended = (note.object as? AVPlayerItem).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, let current = self.player.currentItem, ended == ObjectIdentifier(current) else { return }
                self.trackEnded()
            }
        }
        timeControlObservation = player.observe(\.timeControlStatus) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor in
                guard let self else { return }
                self.isBuffering = status == .waitingToPlayAtSpecifiedRate
                if status == .playing { self.tracker.playing(self.current?.id) }
                else if status == .paused { self.tracker.stopped() }
                self.updateNowPlaying()
            }
        }
        setUpRemoteCommands()
    }

    // MARK: Queue

    func play(_ tracks: [MediaItem], startAt start: Int = 0) {
        guard !tracks.isEmpty else { return }
        var tracks = tracks
        var start = min(max(start, 0), tracks.count - 1)
        if shuffle {
            let first = tracks.remove(at: start)
            tracks.shuffle()
            tracks.insert(first, at: 0)
            start = 0
        }
        queue = tracks
        prepare(index: start, autoplay: true)
    }

    func playNext(_ tracks: [MediaItem]) {
        guard current != nil else { return play(tracks) }
        queue.insert(contentsOf: tracks, at: index + 1)
        persist()
    }

    func addToQueue(_ tracks: [MediaItem]) {
        guard current != nil else { return play(tracks) }
        queue.append(contentsOf: tracks)
        persist()
    }

    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        prepare(index: i, autoplay: true)
    }

    func remove(at offsets: IndexSet) {
        let removingCurrent = offsets.contains(index)
        let before = offsets.filter { $0 < index }.count
        queue.remove(atOffsets: offsets)
        if queue.isEmpty { stop(); return }
        index = min(index - before, queue.count - 1)
        if removingCurrent { prepare(index: index, autoplay: isPlaying) } else { persist() }
    }

    func move(from source: IndexSet, to destination: Int) {
        let currentID = current?.id
        queue.move(fromOffsets: source, toOffset: destination)
        if let currentID, let i = queue.firstIndex(where: { $0.id == currentID }) { index = i }
        persist()
    }

    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        queue = []
        index = 0
        position = 0
        duration = 0
        isPlaying = false
        persist()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: Transport

    func togglePlay() {
        guard current != nil else { return }
        if isPlaying { pause() } else { resume() }
    }

    func resume() {
        guard current != nil else { return }
        if preparedIndex != index || (player.currentItem == nil && !isPreparing) {
            prepare(index: index, autoplay: true, seekTo: position)
            return
        }
        if duration > 0, position >= duration - 0.5 { player.seek(to: .zero) }
        player.play()
        isPlaying = true
        updateNowPlaying()
    }

    func pause() {
        player.pause()
        isPlaying = false
        persist()
        updateNowPlaying()
    }

    func next() {
        guard !queue.isEmpty else { return }
        if index + 1 < queue.count { prepare(index: index + 1, autoplay: true) }
        else if repeatMode == .all { prepare(index: 0, autoplay: true) }
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if position > 3 || index == 0 { seek(to: 0) } else { prepare(index: index - 1, autoplay: true) }
    }

    func seek(to seconds: Double) {
        position = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        persist()
        updateNowPlaying()
    }

    private func trackEnded() {
        if repeatMode == .one { seek(to: 0); player.play(); return }
        if index + 1 < queue.count { prepare(index: index + 1, autoplay: true) }
        else if repeatMode == .all { prepare(index: 0, autoplay: true) }
        else { isPlaying = false; position = duration; persist(); updateNowPlaying() }
    }

    private func prepare(index i: Int, autoplay: Bool, seekTo: Double? = nil) {
        guard let app, let client = app.client, queue.indices.contains(i) else { return }
        index = i
        let track = queue[i]
        guard let file = track.primaryFile else { lastError = "This track has no audio file."; return }
        // A verified offline copy wins over the stream.
        let asset = app.offline.localPrimary(track).map { AVURLAsset(url: $0) }
            ?? AVURLAsset(url: file.contentUrl, options: ["AVURLAssetHTTPHeaderFieldsKey": client.authHeaders])
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .spectral
        statusObservation = item.observe(\.status) { [weak self] item, _ in
            let failed = item.status == .failed
            let message = item.error?.localizedDescription
            Task { @MainActor in
                guard let self else { return }
                if failed { self.lastError = message ?? "Playback failed."; self.isPlaying = false }
            }
        }
        player.replaceCurrentItem(with: nil)
        preparedIndex = i
        recordedStart = false
        position = seekTo ?? 0
        duration = track.media?.music?.durationSeconds ?? 0
        lastError = nil
        if autoplay { isPlaying = true }
        prepareGeneration += 1
        let generation = prepareGeneration
        isPreparing = true
        let processor = SoundProcessor(gainDb: normalizationGainDb(for: track) ?? 0, settings: sound)
        Task {
            // The tap needs the asset's audio track, so attach it before the item reaches the player.
            let audioTrack = try? await asset.loadTracks(withMediaType: .audio).first
            guard generation == prepareGeneration else { return }
            let mix = audioTrack.flatMap { processor.audioMix(for: $0) }
            item.audioMix = mix
            self.processor = mix == nil ? nil : processor
            isPreparing = false
            player.replaceCurrentItem(with: item)
            applySound()
            if let seekTo, seekTo > 0 {
                await player.seek(to: CMTime(seconds: seekTo, preferredTimescale: 600))
            }
            guard generation == prepareGeneration else { return }
            if isPlaying { player.play() }
        }
        app.recents.record(track.id)
        persist()
        updateNowPlaying()
    }

    private func tick(_ time: CMTime) {
        guard player.currentItem != nil, preparedIndex == index else { return }
        position = time.seconds.isFinite ? time.seconds : 0
        if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 { duration = d }
        if isPlaying, !recordedStart, player.timeControlStatus == .playing, let id = current?.id {
            recordedStart = true
            Task { await recordHistory(id) }
        }
        if Int(position * 4) % 20 == 0 { persist() }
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
        player.defaultRate = Float(sound.playbackSpeed)
        if player.rate > 0 { player.rate = Float(sound.playbackSpeed) }
    }

    func usePreset(_ name: String) {
        guard let preset = Equalizer.presets.first(where: { $0.name == name }) else { return }
        sound.equalizerEnabled = true
        sound.bandLevelsMb = preset.levels
        sound.presetName = name
    }

    // MARK: Sleep timer

    func setSleepTimer(minutes: Int?) {
        setSleep(minutes.map { Date().addingTimeInterval(Double($0) * 60) })
    }

    /// Ends after the current track, allowing for playback speed.
    func sleepAtEndOfTrack() {
        guard duration > 0 else { return }
        setSleep(Date().addingTimeInterval(max((duration - position) / sound.playbackSpeed, 1)))
    }

    private func setSleep(_ end: Date?) {
        sleepTask?.cancel()
        sleepEndsAt = end
        sleepFade = 1
        applySound()
        guard end != nil else { return }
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
                if remaining < 10 { sleepFade = remaining / 10; applySound() }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    // MARK: Server state

    func refreshState() async {
        guard let client = app?.client else { return }
        do {
            let state: MusicState = try await client.get("/api/v1/music/state")
            favorites = Set(state.favorites)
            playlists = state.playlists
            historyIDs = state.history.map(\.trackId)
        } catch {
            lastError = error.localizedDescription
        }
        if queue.isEmpty { restore() }
    }

    func isFavorite(_ id: String) -> Bool { favorites.contains(id) }

    func toggleFavorite(_ id: String) {
        let adding = !favorites.contains(id)
        if adding { favorites.insert(id) } else { favorites.remove(id) }
        Task {
            do { try await app?.client?.send(adding ? "PUT" : "DELETE", "/api/v1/music/favorites/\(id)") }
            catch {
                if adding { favorites.remove(id) } else { favorites.insert(id) }
                lastError = error.localizedDescription
            }
        }
    }

    func createPlaylist(named name: String, with trackIDs: [String] = []) async {
        guard let client = app?.client else { return }
        struct Name: Encodable { let name: String }
        struct Tracks: Encodable { let trackIds: [String] }
        do {
            let data = try await client.send("POST", "/api/v1/music/playlists", json: Name(name: name))
            let playlist = try JSONDecoder().decode(Envelope<MusicPlaylist>.self, from: data).data
            if !trackIDs.isEmpty {
                try await client.send("PUT", "/api/v1/music/playlists/\(playlist.id)/tracks", json: Tracks(trackIds: trackIDs))
            }
            await refreshState()
        } catch { lastError = error.localizedDescription }
    }

    func add(_ trackIDs: [String], to playlist: MusicPlaylist) async {
        struct Tracks: Encodable { let trackIds: [String] }
        var ids = playlist.trackIds
        for id in trackIDs where !ids.contains(id) { ids.append(id) }
        do {
            try await app?.client?.send("PUT", "/api/v1/music/playlists/\(playlist.id)/tracks", json: Tracks(trackIds: ids))
            await refreshState()
        } catch { lastError = error.localizedDescription }
    }

    func setTracks(_ trackIDs: [String], of playlist: MusicPlaylist) async {
        struct Tracks: Encodable { let trackIds: [String] }
        do {
            try await app?.client?.send("PUT", "/api/v1/music/playlists/\(playlist.id)/tracks", json: Tracks(trackIds: trackIDs))
            await refreshState()
        } catch { lastError = error.localizedDescription }
    }

    func deletePlaylist(_ playlist: MusicPlaylist) async {
        do {
            try await app?.client?.send("DELETE", "/api/v1/music/playlists/\(playlist.id)")
            await refreshState()
        } catch { lastError = error.localizedDescription }
    }

    private func recordHistory(_ id: String) async {
        struct Start: Encodable { let trackId: String }
        historyIDs.removeAll { $0 == id }
        historyIDs.insert(id, at: 0)
        _ = try? await app?.client?.send("POST", "/api/v1/music/history", json: Start(trackId: id))
    }

    // MARK: Persistence

    private struct Saved: Codable {
        let trackIDs: [String]
        let index: Int
        let position: Double
        let shuffle: Bool
        let repeatMode: RepeatMode
    }

    private func persist() {
        let saved = Saved(trackIDs: queue.map(\.id), index: index, position: position, shuffle: shuffle, repeatMode: repeatMode)
        UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: "music.queue")
    }

    /// Rebuilds the last queue without playing, so the mini player shows where you left off.
    private func restore() {
        guard let app, let data = UserDefaults.standard.data(forKey: "music.queue"),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        let tracks = saved.trackIDs.compactMap(app.item)
        guard !tracks.isEmpty else { return }
        queue = tracks
        index = min(saved.index, tracks.count - 1)
        position = saved.position
        duration = current?.media?.music?.durationSeconds ?? 0
        shuffle = saved.shuffle
        repeatMode = saved.repeatMode
        updateNowPlaying()
    }

    // MARK: System media controls

    private func setUpRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in self?.resume(); return .success }
        center.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in self?.togglePlay(); return .success }
        center.nextTrackCommand.addTarget { [weak self] _ in self?.next(); return .success }
        center.previousTrackCommand.addTarget { [weak self] _ in self?.previous(); return .success }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.seek(to: event.positionTime)
            return .success
        }
    }

    private var artworkURL: URL?

    /// The system asks for artwork on its own queue, so the closure must not be main-actor isolated.
    nonisolated private static func artwork(_ image: NSImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    private func updateNowPlaying() {
        guard let track = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.media?.music?.artist ?? "",
            MPMediaItemPropertyAlbumTitle: track.media?.music?.album ?? "",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let existing = MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtwork], artworkURL == track.cover {
            info[MPMediaItemPropertyArtwork] = existing
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
        if artworkURL != track.cover, let url = track.cover, let loader = app?.images {
            artworkURL = url
            Task {
                guard let image = try? await loader.image(url, maxPixel: 600) else { return }
                let artwork = Self.artwork(image)
                var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                info[MPMediaItemPropertyArtwork] = artwork
                MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            }
        }
    }
}
