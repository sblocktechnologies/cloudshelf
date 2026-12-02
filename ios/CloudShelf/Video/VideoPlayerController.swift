import AVFoundation
import AVKit
import MediaPlayer
import Observation
import UIKit

/// The one video player of the app, with the rules of Android's `VideoPlayerService` and
/// `VideoTrackController`: the series as a queue, the next episode by itself, track choice by
/// policy and memory, checkpoints into the watch state, exact playing time for the activity log,
/// the lock screen's controls and Picture in Picture. No view owns it, so a rotation, Picture in
/// Picture and the app leaving the screen never rebuild the player.
@Observable
final class VideoPlayerController {
    static let shared = VideoPlayerController()

    /// One row of the Tracks dialog.
    struct TrackRow: Identifiable, Equatable {
        var track: VideoTrack
        var status: String
        var playable: Bool
        var selected: Bool
        var id: String { "\(track.kind):\(track.id)" }
    }

    /// How a track is switched on.
    private enum Route {
        /// A rendition of the stream, or a track of the file.
        case option(AVMediaSelectionOption)
        /// The server's WebVTT copy, drawn over the picture by the app.
        case overlay(URL)
        /// The file's only audio track: there is nothing to select.
        case implicit
    }

    weak var app: AppModel?
    @ObservationIgnored let player = AudioMute.player()

    private(set) var queue: [VideoQueueItem] = []
    private(set) var index = 0
    private(set) var position = 0.0
    private(set) var duration = 0.0
    private(set) var buffered = 0.0
    /// The player means to play. The picture may still be loading.
    private(set) var playWhenReady = false
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var ended = false
    /// No item is ready: loading, stopped or failed.
    private(set) var idle = true
    private(set) var rows: [TrackRow] = []
    private(set) var audioMode = "auto"
    private(set) var textMode = "auto"
    private(set) var notice = ""
    private(set) var failure = ""
    private(set) var sourceNotice = ""
    /// The error text over the picture.
    private(set) var pictureError = ""
    private(set) var path: VideoPath?
    /// The caption drawn by the app, for a track that plays from a WebVTT copy.
    private(set) var cueText = ""
    private(set) var pipActive = false

    @ObservationIgnored private var store = VideoTrackStore()
    @ObservationIgnored private let inventories = VideoInventoryStore()
    @ObservationIgnored private let tracker = PlaybackTracker(kind: .watch)
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var readyIDs: Set<String> = []
    @ObservationIgnored private var inventoryJSON = "{}"
    @ObservationIgnored private var webVTT: [String: URL] = [:]
    @ObservationIgnored private var routes: [String: Route] = [:]
    @ObservationIgnored private var audible: AVMediaSelectionGroup?
    @ObservationIgnored private var legible: AVMediaSelectionGroup?
    @ObservationIgnored private var cues: [VideoCue] = []
    @ObservationIgnored private var cueTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var checkpoints: Task<Void, Never>?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var itemObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var appObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var pip: AVPictureInPictureController?
    @ObservationIgnored private var pipObservation: NSKeyValueObservation?
    @ObservationIgnored private var commandsRegistered = false
    @ObservationIgnored private var watchingSlot = false
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var artwork: MPMediaItemArtwork?
    @ObservationIgnored private var artworkURL: URL?
    @ObservationIgnored private var started = false

    static let queueKey = "cloudshelf_video_playback.queue"

    var current: VideoQueueItem? { queue.indices.contains(index) ? queue[index] : nil }
    var hasNext: Bool { index + 1 < queue.count }
    var hasPrevious: Bool { index > 0 }
    var seriesID: String { current.flatMap { app?.item($0.id)?.media?.anime?.seriesId } ?? TrackJSON.text(TrackJSON.object(inventoryJSON), "seriesId") }
    var hasSeries: Bool { !seriesID.isEmpty }
    /// The first line of the status panel.
    var sourceLabel: String { path?.rawValue ?? "Direct" }

    var stateLabel: String {
        if idle { return "Loading / stopped" }
        if ended { return "Ended" }
        // Meant to play and not moving yet is buffering, not a pause.
        if isBuffering || (playWhenReady && !isPlaying) { return "Buffering" }
        return isPlaying ? "Playing" : "Paused"
    }

    var languagePreferences: TrackJSON.Object { store.preferenceJSON() }

    // MARK: Starting

    /// Plays a queue from `start`, which resumes at `resume` seconds. Every other item starts at 0.
    func play(_ items: [VideoQueueItem], start: Int, resume: Double, playWhenReady: Bool = true) {
        guard !items.isEmpty else { return }
        setUp()
        saveProgress()
        player.pause()
        readyIDs.removeAll()
        queue = items
        self.playWhenReady = playWhenReady
        let first = min(max(start, 0), items.count - 1)
        persistQueue(start: first, resumeMs: Int64(resume * 1000))
        // Video takes the sound from music and narration, as a new media session does on Android.
        app?.music.pause()
        BookNarrationPlayer.shared.stop()
        claimNowPlaying()
        prepare(first, at: resume)
    }

    private func setUp() {
        guard !started else { return }
        started = true
        tracker.app = app
        player.appliesMediaSelectionCriteriaAutomatically = false
        player.allowsExternalPlayback = true
        observations.append(player.observe(\.timeControlStatus) { [weak self] _, _ in Task { @MainActor in self?.playingChanged() } })
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        checkpoints = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: VideoRules.checkpointInterval)
                guard let self else { return }
                if self.isPlaying { self.saveProgress() }
            }
        }
        observeApp()
    }

    /// Loads one queue item. Nothing is selected and nothing plays until the track rules have run.
    private func prepare(_ target: Int, at resume: Double) {
        generation += 1
        let request = generation
        loadTask?.cancel()
        releaseItem()
        index = target
        idle = true
        ended = false
        isBuffering = playWhenReady
        position = max(resume, 0)
        buffered = 0
        failure = ""
        pictureError = ""
        sourceNotice = ""
        notice = "Assessing tracks"
        path = nil
        cues = []
        cueText = ""
        routes = [:]
        audible = nil
        legible = nil
        let entry = queue[target]
        duration = entry.duration
        inventoryJSON = inventories.load(id: entry.id, sha: entry.sha256, catalog: app?.item(entry.id)) ?? "{}"
        webVTT = [:]
        rows = TrackJSON.inventory(TrackJSON.object(inventoryJSON)).map { TrackRow(track: $0, status: "Not yet assessed", playable: false, selected: false) }
        updateNowPlaying()
        loadTask = Task { await load(entry, request: request, resume: max(resume, 0)) }
    }

    private func load(_ entry: VideoQueueItem, request: Int, resume: Double) async {
        let descriptor = await descriptor(for: entry)
        guard request == generation, let app, let client = app.client else { return }
        if let descriptor {
            inventoryJSON = descriptor.inventoryJSON
            webVTT = descriptor.webVTT
            inventories.save(id: entry.id, json: descriptor.inventoryJSON)
        }
        let catalog = app.item(entry.id)
        let inventory = TrackJSON.inventory(TrackJSON.object(inventoryJSON))
        var notices: [String] = []
        if inventory.isEmpty { notices.append("Source inventory unavailable. Track names and languages come from the stream and are unverified.") }
        let chosen = VideoRules.source(
            descriptor: descriptor, catalogURL: URL(string: entry.url), catalogMediaType: catalog?.primaryFile?.mediaType ?? "",
            sha256: entry.sha256, videoCodecs: catalog?.media?.anime?.videoStreams?.compactMap(\.codec) ?? [],
            audioCodecs: inventory.filter { $0.kind == "audio" }.map(\.codec).filter { !$0.isEmpty })
        guard case .success(let source) = chosen else {
            if case .failure(let unavailable) = chosen { stop(with: unavailable.message, picture: unavailable.message) }
            return
        }
        if !source.notice.isEmpty { notices.append(source.notice) }
        sourceNotice = notices.joined(separator: "\n")
        path = source.path
        // The revision pin rides on every Range request.
        let asset = StreamAsset.make(source.url, client: client, headers: source.headers)
        let item = AVPlayerItem(asset: asset)
        observe(item, id: entry.id)
        player.replaceCurrentItem(with: item)
        await Self.settled(item)
        guard request == generation, player.currentItem === item else { return }
        if item.status == .failed { return failed(item) }
        readyIDs.insert(entry.id)
        refreshDuration()
        // A stream the server is still writing looks live and would start near its newest part.
        await player.seek(to: CMTime(seconds: resume, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        guard request == generation else { return }
        audible = try? await asset.loadMediaSelectionGroup(for: .audible)
        legible = try? await asset.loadMediaSelectionGroup(for: .legible)
        guard request == generation else { return }
        await buildRoutes()
        guard request == generation else { return }
        resolve()
        idle = false
        isBuffering = false
        if playWhenReady { player.play() }
        updateNowPlaying()
    }

    /// Returns once the item is ready or has failed. A cancelled wait returns too.
    nonisolated private static func settled(_ item: AVPlayerItem) async {
        let box = ReadyWait()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                box.continuation = continuation
                // The first report carries the status the item already has.
                box.observation = item.observe(\.status, options: [.initial, .new]) { item, _ in
                    if item.status != .unknown { box.finish() }
                }
                if Task.isCancelled { box.finish() }
            }
        } onCancel: {
            box.finish()
        }
        box.observation = nil
    }

    /// The descriptor, used only when it is for the file revision the queue names.
    private func descriptor(for entry: VideoQueueItem) async -> VideoDescriptor? {
        guard let client = app?.client else { return nil }
        let request = client.jsonRequest(client.url("/api/v1/items/\(APIClient.encodeSegment(entry.id))/playback"))
        guard let (body, _) = try? await client.data(for: request), let parsed = VideoDescriptor.parse(body),
              parsed.fileSha256.caseInsensitiveCompare(entry.sha256) == .orderedSame else { return nil }
        return parsed
    }

    // MARK: Transport

    func togglePlay() { playWhenReady && !ended ? pause() : resume() }

    func resume() {
        guard current != nil else { return }
        claimNowPlaying()
        playWhenReady = true
        if ended {
            ended = false
            seek(to: 0)
        }
        if !idle { player.play() } else if failure.isEmpty, loadTask == nil { retry() }
        updateNowPlaying()
    }

    func pause() {
        playWhenReady = false
        player.pause()
        updateNowPlaying()
    }

    func seek(by seconds: Double) { seek(to: position + seconds) }

    func seek(to seconds: Double) {
        guard !idle else { return }
        let target = min(max(seconds, 0), duration > 0 ? duration : seconds)
        position = target
        if target < duration { ended = false }
        updateCue()
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in self?.updateNowPlaying() }
        }
    }

    /// A manual skip saves nothing extra: the episode keeps its last checkpoint.
    func next() {
        guard hasNext else { return }
        prepare(index + 1, at: 0)
    }

    func previous() {
        guard current != nil else { return }
        if let target = VideoRules.previousIndex(index: index, position: position) { prepare(target, at: 0) } else if idle { prepare(index, at: 0) } else { seek(to: 0) }
    }

    /// "Retry": the same queue at the same episode and position, with the same wish to play.
    func retry() {
        guard current != nil else { return }
        readyIDs.removeAll()
        prepare(index, at: position)
    }

    /// "Cancel loading".
    func cancelLoading() {
        generation += 1
        loadTask?.cancel()
        loadTask = nil
        playWhenReady = false
        player.pause()
        releaseItem()
        idle = true
        isBuffering = false
        updateNowPlaying()
    }

    /// The player screen is gone: keep the place, stop, and give the sound and the lock screen back.
    func close() {
        saveProgress()
        generation += 1
        loadTask?.cancel()
        loadTask = nil
        playWhenReady = false
        player.pause()
        tracker.stopped()
        releaseItem()
        if pip?.isPictureInPictureActive == true { pip?.stopPictureInPicture() }
        pip = nil
        pipObservation = nil
        pipActive = false
        queue = []
        index = 0
        idle = true
        rows = []
        notice = ""
        failure = ""
        pictureError = ""
        // A closed player does not come back at the next launch.
        UserDefaults.standard.removeObject(forKey: Self.queueKey)
        releaseNowPlaying()
    }

    private func releaseItem() {
        for observer in itemObservers { NotificationCenter.default.removeObserver(observer) }
        itemObservers = []
        cueTask?.cancel()
        player.replaceCurrentItem(with: nil)
    }

    // MARK: Player events

    private func observe(_ item: AVPlayerItem, id: String) {
        let center = NotificationCenter.default
        itemObservers.append(center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.playedToEnd(id) }
        })
        itemObservers.append(center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self, weak item] _ in
            MainActor.assumeIsolated { if let self, let item, self.player.currentItem === item { self.failed(item) } }
        })
    }

    private func tick() {
        guard !idle, let item = player.currentItem else { return }
        let now = item.currentTime().seconds
        if now.isFinite, !ended { position = max(now, 0) }
        refreshDuration()
        if let range = item.loadedTimeRanges.last?.timeRangeValue, range.end.seconds.isFinite { buffered = max(range.end.seconds - position, 0) }
        updateCue()
    }

    /// The stream's own length once it is known. A stream still being written has none, so the
    /// catalog's length stands in.
    private func refreshDuration() {
        if let seconds = player.currentItem?.duration.seconds, seconds.isFinite, seconds > 0 { duration = seconds }
    }

    private func playingChanged() {
        let status = player.timeControlStatus
        let playing = status == .playing && !idle
        isBuffering = status == .waitingToPlayAtSpecifiedRate && playWhenReady && !ended
        guard playing != isPlaying else { return }
        isPlaying = playing
        // Exact playing time: a stall or a pause ends the interval.
        if playing { tracker.playing(current?.id) } else { tracker.stopped() }
        if !playing, !ended { saveProgress() }
        updateNowPlaying()
    }

    /// The end of the file is the only thing that marks an episode watched. The next one then starts by itself.
    private func playedToEnd(_ id: String) {
        guard current?.id == id else { return }
        refreshDuration()
        position = duration
        saveProgress(completed: true)
        if hasNext {
            prepare(index + 1, at: 0)
        } else {
            ended = true
            playWhenReady = false
            persistQueue(start: index, resumeMs: Int64(position * 1000))
            updateNowPlaying()
        }
    }

    private func failed(_ item: AVPlayerItem) {
        if let id = current?.id { readyIDs.remove(id) }
        let event = item.errorLog()?.events.last
        let status = StreamLoader.httpStatus(of: item.error) ?? VideoRules.httpStatus(inComment: event?.errorComment) ?? event.map { Int($0.errorStatusCode) }.flatMap { (400..<600).contains($0) ? $0 : nil }
        let error = item.error as NSError?
        let underlying = error?.userInfo[NSUnderlyingErrorKey] as? NSError
        let kind = [error, underlying].compactMap { $0 }.map { VideoRules.errorKind(domain: $0.domain, code: $0.code, httpStatus: status) }
            .first { $0 != .other } ?? VideoRules.errorKind(domain: "", code: 0, httpStatus: status)
        // Never log an address, a header or subtitle text.
        NSLog("VideoPlayback code=%@ domain=%@ error=%ld underlying=%@ %ld http=%ld item=%@", kind.rawValue, error?.domain ?? "", error?.code ?? 0,
              underlying?.domain ?? "", underlying?.code ?? 0, status ?? 0, current?.id ?? "")
        stop(with: VideoRules.failureLine(kind: kind, httpStatus: status), picture: VideoRules.errorMessage(kind))
    }

    private func stop(with line: String, picture: String) {
        failure = line
        pictureError = picture
        notice = ""
        idle = true
        isBuffering = false
        player.pause()
        updateNowPlaying()
    }

    // MARK: Tracks

    /// Matches the inventory to what this path can deliver: the stream's renditions by their
    /// number, a file's tracks by their order, and the server's WebVTT copies by file.
    private func buildRoutes() async {
        let inventory = TrackJSON.inventory(TrackJSON.object(inventoryJSON))
        var found: [String: Route] = [:]
        var extra: [TrackRow] = []
        let stream = path != .direct
        func key(_ track: VideoTrack) -> String { "\(track.kind):\(track.id)" }
        func unmatched(_ option: AVMediaSelectionOption, kind: String, name: String, at place: Int) {
            let track = VideoTrack(id: "runtime:\(kind):\(place)", kind: kind, title: name, languageKnown: false,
                                   languageHint: option.extendedLanguageTag ?? "", hintBasis: "stream report; source match unavailable")
            found[key(track)] = .option(option)
            extra.append(TrackRow(track: track, status: "Available; source metadata unverified", playable: true, selected: false))
        }
        let audio = stream ? VideoRules.hlsAudioTracks(inventory) : inventory.filter { $0.kind == "audio" }
        for (place, option) in (audible?.options ?? []).enumerated() {
            let name = await Self.name(option)
            let ordinal = stream ? VideoRules.renditionOrdinal(name).map { $0 - 1 } : (audible?.options.count == audio.count ? place : nil)
            if let ordinal, audio.indices.contains(ordinal) { found[key(audio[ordinal])] = .option(option) } else { unmatched(option, kind: "audio", name: name, at: place) }
        }
        if audible == nil || audible?.options.isEmpty == true, let only = audio.first(where: \.isDefault) ?? audio.first { found[key(only)] = .implicit }
        let text = path == .hlsCopy ? VideoRules.hlsTextTracks(inventory) : []
        for (place, option) in (legible?.options ?? []).enumerated() {
            let name = await Self.name(option)
            if let ordinal = VideoRules.renditionOrdinal(name).map({ $0 - 1 }), text.indices.contains(ordinal) {
                found[key(text[ordinal])] = .option(option)
            } else if stream || inventory.isEmpty {
                unmatched(option, kind: "text", name: name, at: place)
            }
        }
        for track in inventory where track.kind == "text" && found[key(track)] == nil {
            let file = track.external ? track.fileId : "stream-\(track.sourceIndex ?? -1)"
            if let copy = webVTT[file] { found[key(track)] = .overlay(copy) }
        }
        routes = found
        rows = inventory.map { track in
            TrackRow(track: track, status: Self.status(track, route: found[key(track)]), playable: found[key(track)] != nil, selected: false)
        } + extra
    }

    private static func status(_ track: VideoTrack, route: Route?) -> String {
        let bitmap = ["hdmv_pgs_subtitle", "pgs", "dvd_subtitle", "dvb_subtitle", "xsub"].contains(track.codec.lowercased())
        switch route {
        case .option where VideoRules.isASS(track.codec): return "Limited fidelity: plain dialogue text only; no styles, positions, fonts, animation or karaoke"
        case .overlay: return "Available as plain text, from the server's WebVTT copy"
        case .option, .implicit: return "Available"
        case nil where bitmap: return "Unsupported on this device: bitmap subtitles are not shown"
        case nil where VideoRules.isASS(track.codec): return "Unavailable in this path: no plain-text copy of this ASS track is offered"
        case nil: return "Unavailable in this path: the stream does not carry this track"
        }
    }

    /// The rendition's NAME from the playlist, which carries the release title.
    private static func name(_ option: AVMediaSelectionOption) async -> String {
        let title = option.commonMetadata.first { $0.commonKey == .commonKeyTitle }
        return (try? await title?.load(.stringValue)) ?? option.displayName
    }

    /// Runs the track rules for the current item and switches the tracks they pick.
    private func resolve() {
        guard let entry = current, let item = player.currentItem else { return }
        let outcome = store.decide(itemID: entry.id, seriesID: seriesID, revision: entry.sha256, available: rows.filter(\.playable).map(\.track))
        audioMode = outcome.audioMode
        textMode = outcome.textMode
        notice = outcome.notice
        let audioKey = outcome.audio.map { "audio:\($0.id)" }, textKey = outcome.text.map { "text:\($0.id)" }
        if let audioKey, case .option(let option)? = routes[audioKey], let audible { item.select(option, in: audible) }
        // No safe main audio: nothing is chosen for the listener, so nothing sounds.
        player.isMuted = AudioMute.isOn || outcome.audio == nil && rows.contains { $0.track.kind == "audio" }
        cueTask?.cancel()
        cues = []
        cueText = ""
        switch textKey.flatMap({ routes[$0] }) {
        case .option(let option):
            if let legible { item.select(option, in: legible) }
        case .overlay(let copy):
            if let legible { item.select(nil, in: legible) }
            loadCues(copy, label: outcome.text?.title ?? "")
        default:
            if let legible { item.select(nil, in: legible) }
        }
        for place in rows.indices { rows[place].selected = rows[place].id == audioKey || rows[place].id == textKey }
    }

    private func loadCues(_ url: URL, label: String) {
        guard let client = app?.client else { return }
        let request = generation
        cueTask = Task {
            let loaded = (try? await client.data(for: client.request(url))).map { WebVTT.cues(String(decoding: $0.0, as: UTF8.self)) }
            guard !Task.isCancelled, request == generation else { return }
            if let loaded, !loaded.isEmpty {
                cues = loaded
                updateCue()
            } else {
                failure = "Subtitle \(label.isEmpty ? "sidecar" : label) could not load or parse. Audio/video may continue. Retry or choose another track. No converted substitute was added."
            }
        }
    }

    private func updateCue() {
        let text = cues.isEmpty ? "" : WebVTT.text(at: position, in: cues)
        if text != cueText { cueText = text }
    }

    /// A choice from the Tracks dialog: Auto, Off or one track, for this item or for its series.
    /// A dialog left open from the last episode must not change the new one.
    func select(itemID: String, revision: String, kind: String, mode: String, trackID: String = "", forSeries: Bool) {
        guard let entry = current, entry.id == itemID, entry.sha256 == revision else { return }
        let matches = rows.filter { $0.track.id == trackID && $0.track.kind == kind && $0.playable }
        if mode == "manual", matches.count != 1 { return }
        guard store.saveChoice(itemID: itemID, seriesID: seriesID, revision: revision, kind: kind, mode: mode,
                               track: mode == "manual" ? matches[0].track : nil, forSeries: forSeries) else { return }
        resolve()
    }

    func saveLanguages(_ value: TrackJSON.Object) {
        store.savePreferences(value)
        resolve()
    }

    // MARK: Progress

    private var canCheckpoint: Bool {
        VideoRules.canCheckpoint(itemID: current?.id, readyIDs: readyIDs, failed: !failure.isEmpty && idle,
                                 ready: !idle && player.currentItem?.status == .readyToPlay, duration: duration)
    }

    private func saveProgress(completed: Bool = false) {
        guard canCheckpoint, let entry = current, let app else { return }
        persistQueue(start: index, resumeMs: Int64(position * 1000))
        let seconds = completed ? duration : min(max(position, 0), duration), length = duration
        Task { await app.watchState.update(itemID: entry.id, sha256: entry.sha256, position: seconds, duration: length, completed: completed) }
    }

    /// A last checkpoint that does not wait for the network, for when the app leaves or ends.
    private func saveProgressNow() {
        guard canCheckpoint, let entry = current else { return }
        persistQueue(start: index, resumeMs: Int64(position * 1000))
        app?.watchState.saveLocal(itemID: entry.id, sha256: entry.sha256, position: min(max(position, 0), duration), duration: duration, completed: ended)
    }

    private func persistQueue(start: Int, resumeMs: Int64) {
        UserDefaults.standard.set(VideoRules.queueJSON(queue, start: start, resumeMs: resumeMs, playWhenReady: playWhenReady && !ended), forKey: Self.queueKey)
    }

    /// The queue as it was when the app last ran, for a player that opens again on the same episode.
    static var savedQueue: VideoRules.SavedQueue? {
        UserDefaults.standard.string(forKey: queueKey).flatMap(VideoRules.savedQueue)
    }

    /// The saved queue, when the system ended the app with the player open on `itemID` and the
    /// shell has put its screen back (Android: the sticky service's `restorePlaybackIntent`). Only
    /// before anything has played in this run: after that the saved queue is this run's own.
    func queueToRestore(for itemID: String) -> VideoRules.SavedQueue? {
        // A launch that names its own item is a new start, as for the shell's restoration.
        guard !started, !SceneRestoration.isOff else { return nil }
        return VideoRules.restorable(Self.savedQueue, openItemID: itemID, exists: { app?.item($0) != nil })
    }

    // MARK: Leaving the screen, Picture in Picture

    /// The screen hands over its layer once, so leaving the app while a video plays moves the
    /// picture into Picture in Picture, as `onUserLeaveHint` does on Android.
    func attach(_ layer: AVPlayerLayer) {
        guard pip?.playerLayer !== layer, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let controller = AVPictureInPictureController(playerLayer: layer)
        controller?.canStartPictureInPictureAutomaticallyFromInline = true
        pip = controller
        pipObservation = controller?.observe(\.isPictureInPictureActive) { [weak self] controller, _ in
            let active = controller.isPictureInPictureActive
            Task { @MainActor in self?.pipActive = active }
        }
    }

    private func observeApp() {
        let center = NotificationCenter.default
        appObservers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.enteredBackground() }
        })
        appObservers.append(center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.saveProgressNow()
                // The app was closed by hand, which is not the system ending it: the next launch starts on the shelf.
                UserDefaults.standard.removeObject(forKey: Self.queueKey)
            }
        })
        appObservers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
            let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated { self?.interrupted(type, shouldResume: options.contains(.shouldResume)) }
        })
        appObservers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
            if reason == .oldDeviceUnavailable { MainActor.assumeIsolated { if self?.owns == true { self?.pause() } } }
        })
    }

    /// Off screen a video goes on only in Picture in Picture. Otherwise it pauses, as Android's
    /// player does in `onStop`: there is no sound-only playback behind another app.
    private func enteredBackground() {
        guard current != nil else { return }
        saveProgressNow()
        Task {
            // Picture in Picture starts a moment after the app leaves.
            try? await Task.sleep(for: .milliseconds(700))
            guard UIApplication.shared.applicationState == .background, pip?.isPictureInPictureActive != true else { return }
            pause()
        }
    }

    private func interrupted(_ type: AVAudioSession.InterruptionType?, shouldResume: Bool) {
        guard owns, current != nil else { return }
        switch type {
        case .began:
            resumeAfterInterruption = playWhenReady
            if playWhenReady { pause() }
        case .ended:
            if resumeAfterInterruption, shouldResume { resume() }
            resumeAfterInterruption = false
        default:
            break
        }
    }

    // MARK: Now Playing and remote commands
    //
    // Music, narration and video share one Now Playing slot (`NowPlayingSlot`). Whichever started
    // last owns the info and the commands. Video's handlers act only while video owns it.

    private var owns: Bool { NowPlayingSlot.shared.owner == .video }

    private func claimNowPlaying() {
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback || session.mode != .moviePlayback { try? session.setCategory(.playback, mode: .moviePlayback) }
        try? session.setActive(true)
        registerCommands()
        NowPlayingSlot.shared.claim(.video)
        applyCommandOwnership()
        watchSlot()
    }

    private func releaseNowPlaying() {
        guard owns else { return }
        NowPlayingSlot.shared.release(.video)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        let center = MPRemoteCommandCenter.shared()
        center.skipBackwardCommand.isEnabled = false
        center.skipForwardCommand.isEnabled = false
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
    }

    /// Music or narration started: they have the slot now, and the video stops.
    private func watchSlot() {
        guard !watchingSlot else { return }
        watchingSlot = true
        withObservationTracking { _ = NowPlayingSlot.shared.owner } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.watchingSlot = false
                if self.current != nil {
                    if !self.owns, self.playWhenReady { self.pause() }
                    self.watchSlot()
                }
            }
        }
    }

    private func registerCommands() {
        guard !commandsRegistered else { return }
        commandsRegistered = true
        let center = MPRemoteCommandCenter.shared()
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: VideoRules.seekStep)]
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: VideoRules.seekStep)]
        center.playCommand.addTarget { [weak self] _ in self?.remote { $0.resume() } ?? .commandFailed }
        center.pauseCommand.addTarget { [weak self] _ in self?.remote { $0.pause() } ?? .commandFailed }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in self?.remote { $0.togglePlay() } ?? .commandFailed }
        center.skipBackwardCommand.addTarget { [weak self] _ in self?.remote { $0.seek(by: -VideoRules.seekStep) } ?? .commandFailed }
        center.skipForwardCommand.addTarget { [weak self] _ in self?.remote { $0.seek(by: VideoRules.seekStep) } ?? .commandFailed }
        center.nextTrackCommand.addTarget { [weak self] _ in self?.remote { $0.next() } ?? .commandFailed }
        center.previousTrackCommand.addTarget { [weak self] _ in self?.remote { $0.previous() } ?? .commandFailed }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let target = event.positionTime
            return self?.remote { $0.seek(to: target) } ?? .commandFailed
        }
    }

    private func remote(_ action: (VideoPlayerController) -> Void) -> MPRemoteCommandHandlerStatus {
        guard owns, current != nil else { return .noActionableNowPlayingItem }
        action(self)
        return .success
    }

    private func applyCommandOwnership() {
        guard owns else { return }
        let center = MPRemoteCommandCenter.shared()
        center.skipBackwardCommand.isEnabled = true
        center.skipForwardCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = hasNext
        center.previousTrackCommand.isEnabled = true
    }

    /// The system asks for artwork on its own queue, so the closure must not be main-actor isolated.
    nonisolated private static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    /// The episode's title, with its series where an artist goes, as Media3's session shows them.
    private func updateNowPlaying() {
        guard owns, let entry = current else { return }
        let cover = app?.item(entry.id)?.cover
        if artworkURL != cover {
            artworkURL = cover
            artwork = nil
            if let cover, let loader = app?.images {
                Task {
                    guard let image = try? await loader.image(cover, maxPixel: 600), artworkURL == cover else { return }
                    artwork = Self.makeArtwork(image)
                    updateNowPlaying()
                }
            }
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: entry.title,
            MPMediaItemPropertyArtist: entry.series,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: index,
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.count,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
        ]
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        applyCommandOwnership()
    }
}

/// One wait for a player item to settle. The item reports from its own queue.
nonisolated private final class ReadyWait: @unchecked Sendable {
    let lock = NSLock()
    var continuation: CheckedContinuation<Void, Never>?
    var observation: NSKeyValueObservation?

    func finish() {
        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume()
    }
}
