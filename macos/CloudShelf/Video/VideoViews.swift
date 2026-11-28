import AVKit
import SwiftUI

struct SeriesRef: Hashable, Identifiable {
    let libraryId: String
    let seriesId: String
    let title: String
    let year: Int?
    let cover: URL?
    let background: URL?
    let aspectRatio: Double
    let spine: URL?
    let spinePanel: PanelBounds?
    let size: PhysicalSize
    var id: String { "\(libraryId)/\(seriesId)" }
}

extension AppModel {
    func seriesList(in libraryID: String) -> [SeriesRef] {
        var seen: [String: SeriesRef] = [:]
        for item in catalogs[libraryID]?.items ?? [] {
            guard let a = item.media?.anime, let id = a.seriesId, seen[id] == nil else { continue }
            seen[id] = SeriesRef(libraryId: libraryID, seriesId: id, title: a.series ?? item.title, year: a.year,
                                 cover: item.cover, background: item.background, aspectRatio: item.aspectRatio,
                                 spine: item.spine, spinePanel: item.package?.spine, size: PhysicalSize.of(item))
        }
        return seen.values.sorted { $0.title.lowercased() < $1.title.lowercased() }
    }

    func episodes(in series: SeriesRef) -> [MediaItem] {
        (catalogs[series.libraryId]?.items ?? [])
            .filter { $0.media?.anime?.seriesId == series.seriesId }
            .sorted {
                let a = $0.media?.anime, b = $1.media?.anime
                return (a?.season ?? 0, a?.episode ?? 0, $0.sortKey) < (b?.season ?? 0, b?.episode ?? 0, $1.sortKey)
            }
    }

    /// The first unfinished episode, falling back to the first episode.
    func nextEpisode(in series: SeriesRef) -> MediaItem? {
        let eps = episodes(in: series)
        return eps.first { !(watch.progress[$0.id]?.completed ?? false) } ?? eps.first
    }
}

/// Server-backed watch progress for video.
@Observable
final class WatchStore {
    weak var app: AppModel?
    private(set) var progress: [String: VideoProgress] = [:]

    func refresh() async {
        guard let client = app?.client else { return }
        if let state: VideoState = try? await client.get("/api/v1/video/state") {
            progress = Dictionary(state.items.map { ($0.itemId, $0) }, uniquingKeysWith: { a, _ in a })
        }
    }

    func save(itemID: String, sha: String, position: Double, duration: Double) async {
        guard let client = app?.client, duration > 0, position.isFinite else { return }
        struct Body: Encodable {
            let fileSha256: String
            let positionSeconds: Double
            let durationSeconds: Double
            let completed: Bool
            let revision: Int?
        }
        let completed = position >= duration * 0.92
        let body = Body(fileSha256: sha, positionSeconds: max(0, position), durationSeconds: duration,
                        completed: completed, revision: progress[itemID]?.revision)
        do {
            let data = try await client.send("PUT", "/api/v1/video/progress/\(itemID)", json: body)
            if let saved = try? JSONDecoder().decode(Envelope<VideoProgress>.self, from: data).data {
                progress[itemID] = saved
            }
        } catch let error as APIError where error.statusCode == 409 {
            // Another device moved on. Take the server's row and try once more.
            await refresh()
            if progress[itemID]?.revision != body.revision {
                await save(itemID: itemID, sha: sha, position: position, duration: duration)
            }
        } catch {}
    }
}

struct VideoLibraryView: View {
    let library: Library
    @Environment(AppModel.self) private var app

    var body: some View {
        ScrollView {
            CoverGrid(entries: app.seriesList(in: library.id).map(ShelfEntry.series))
                .padding(24)
        }
        .navigationTitle(library.name)
        .task { await app.watch.refresh() }
    }
}

struct SeriesView: View {
    let series: SeriesRef
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let episodes = app.episodes(in: series)
        let seasons = Dictionary(grouping: episodes) { $0.media?.anime?.season ?? 0 }
        let first = episodes.first
        // A film is a series of one: no episode list, and its file and length are its own facts.
        let isFilm = episodes.count == 1
        MediaDetailLayout(
            title: series.title,
            byline: [series.year.map(String.init), isFilm ? first?.media?.anime?.durationSeconds.map(runtime) : "\(episodes.count) episodes"]
                .compactMap { $0 }.joined(separator: " · "),
            primary: app.nextEpisode(in: series).map { next in
                DetailAction(label: resumeLabel(next, film: isFilm), systemImage: "play.fill") { app.open(next, openWindow: openWindow) }
            },
            unavailable: "No episodes to play.",
            summary: detailSummary(summary: first?.summary, description: first?.description),
            facts: facts(episodes, seasons: seasons.keys.filter { $0 > 0 }.count, film: isFilm),
            related: app.relatedEntries(for: series),
            files: isFilm ? first?.files ?? [] : [],
            backdrop: series.background ?? series.cover,
            object: {
                PackageObject(kind: PackageKind.of(type: .anime, format: first?.package?.format, platform: nil), size: series.size,
                              title: series.title, front: series.cover, spine: series.spine, back: first?.assets?["back"]?.first,
                              frontPanel: first?.package?.front, spinePanel: series.spinePanel)
            },
            more: {},
            sections: {
                if !isFilm {
                    DetailSection("Episodes") {
                        ForEach(seasons.keys.sorted(), id: \.self) { season in
                            if seasons.count > 1 { DetailSubheading(text: season == 0 ? "Specials" : "Season \(season)") }
                            ForEach(seasons[season] ?? []) { episode in
                                EpisodeRow(episode: episode)
                                    .contentShape(Rectangle())
                                    .onTapGesture { app.open(episode, openWindow: openWindow) }
                                    .help("Play")
                                Divider().opacity(0.4)
                            }
                        }
                    }
                }
            })
        .navigationTitle(series.title)
        .task { await app.watch.refresh() }
    }

    private func resumeLabel(_ item: MediaItem, film: Bool) -> String {
        let resumes = app.watch.progress[item.id].map { !$0.completed && $0.positionSeconds > 30 } ?? false
        if film { return resumes ? "Resume" : "Play" }
        let ep = item.media?.anime?.episode.map { "Episode \($0)" } ?? item.title
        return resumes ? "Resume \(ep)" : "Play \(ep)"
    }

    private func facts(_ episodes: [MediaItem], seasons: Int, film: Bool) -> [(String, String)] {
        var rows: [(String, String)] = []
        func add(_ label: String, _ value: String?) { if let value, !value.isEmpty { rows.append((label, value)) } }
        let a = episodes.first?.media?.anime
        add("Year", series.year.map(String.init))
        if film {
            add("Length", a?.durationSeconds.map(runtime))
        } else {
            add("Episodes", String(episodes.count))
            add("Seasons", seasons > 1 ? String(seasons) : nil)
            let watched = episodes.filter { app.watch.progress[$0.id]?.completed == true }.count
            add("Watched", watched > 0 ? "\(watched) of \(episodes.count)" : nil)
        }
        add("Video", a?.videoStreams?.first.flatMap { s in s.height.map { "\(s.codec?.uppercased() ?? "") \($0)p".trimmingCharacters(in: .whitespaces) } })
        add("Audio", a?.audioStreams.map { streams in streams.compactMap { $0.language ?? $0.title }.joined(separator: ", ") })
        if let time = app.timeSpentFact(itemIDs: Set(episodes.map(\.id))) { rows.append(time) }
        return rows
    }
}

/// A film's length, such as "1 hr, 47 min".
func runtime(_ seconds: Double) -> String {
    Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
}

struct EpisodeRow: View {
    let episode: MediaItem
    @Environment(AppModel.self) private var app

    var body: some View {
        let progress = app.watch.progress[episode.id]
        HStack(spacing: 14) {
            Text(episode.media?.anime?.episode.map(String.init) ?? "•")
                .monospacedDigit().foregroundStyle(.secondary).frame(width: 30, alignment: .trailing)
            VStack(alignment: .leading, spacing: 4) {
                Text(episode.title).lineLimit(1)
                if let p = progress, !p.completed, p.durationSeconds > 0 {
                    ProgressView(value: p.positionSeconds, total: p.durationSeconds).tint(Theme.gold).frame(maxWidth: 220)
                }
            }
            Spacer()
            if progress?.completed == true { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.offline) }
            Text(formatTime(episode.media?.anime?.durationSeconds)).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.vertical, 9)
    }
}

/// Plays one episode. MKV and HEVC sources use the server's HLS stream, which AVFoundation can play.
struct VideoPlayerView: View {
    let item: MediaItem
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var player = AVPlayer()
    @State private var playback: VideoPlayback?
    @State private var message: String?
    @State private var lastSaved = Date.distantPast
    @State private var tracker = PlaybackTracker(kind: .watch)

    var body: some View {
        ZStack {
            Color.black
            if playback != nil {
                PlayerLayerView(player: player)
            }
            if let message {
                Text(message).foregroundStyle(.secondary).padding()
            } else if playback == nil {
                LoadingView(title: "Preparing \(item.title)", detail: "The first play of an episode can take a minute.")
            }
        }
        .frame(minWidth: 640, minHeight: 360)
        .toolbar {
            if let next = nextEpisode {
                Button { saveNow(); dismissWindow(); app.open(next, openWindow: openWindow) } label: {
                    Label("Next Episode", systemImage: "forward.end")
                }
            }
        }
        .task(id: item.id) { await start() }
        .onDisappear { saveNow(); player.pause(); tracker.stopped() }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.mediaSelectionDidChangeNotification)) { note in
            if let changed = note.object as? AVPlayerItem, changed === player.currentItem { Task { await SubtitleMemory.save(from: changed) } }
        }
        .onReceive(player.publisher(for: \.timeControlStatus)) { status in
            tracker.app = app
            if status == .playing { tracker.playing(item.id) } else if status == .paused { tracker.stopped() }
            // Pausing is the usual step before closing or quitting, so save then.
            if status == .paused { saveNow() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { note in
            guard (note.object as? AVPlayerItem) === player.currentItem else { return }
            saveNow()
        }
    }

    private var nextEpisode: MediaItem? {
        guard let a = item.media?.anime, let sid = a.seriesId,
              let series = app.seriesList(in: item.libraryId).first(where: { $0.seriesId == sid }) else { return nil }
        let eps = app.episodes(in: series)
        guard let i = eps.firstIndex(of: item), i + 1 < eps.count else { return nil }
        return eps[i + 1]
    }

    private func start() async {
        guard let client = app.client else { return }
        await app.watch.refresh()
        do {
            let pb: VideoPlayback = try await client.get("/api/v1/items/\(item.id)/playback")
            let url: URL
            // Prefer direct MP4, then the Apple copy stream, then the server's H.264 transcode.
            if pb.directPlaySupported == true { url = pb.directUrl }
            else if let apple = pb.hlsAppleMasterUrl { url = apple }
            else { url = pb.hlsMasterUrl ?? pb.directUrl }
            let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": client.authHeaders])
            let playerItem = AVPlayerItem(asset: asset)
            player.replaceCurrentItem(with: playerItem)
            await SubtitleMemory.restore(on: playerItem)
            playback = pb
            // The server may still be writing the stream; a growing playlist looks live and
            // would start near its newest segment, so always seek once the item is ready.
            for await status in playerItem.publisher(for: \.status).values where status != .unknown { break }
            var start = CMTime.zero
            if let p = app.watch.progress[item.id], p.fileSha256 == pb.fileSha256, !p.completed, p.positionSeconds > 5 {
                start = CMTime(seconds: p.positionSeconds, preferredTimescale: 600)
            }
            await player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero)
            player.play()
            app.recents.record(item.id)
            app.music.pause()
            // Save every 15 seconds while the window is open.
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(15))
                if player.timeControlStatus == .playing { saveNow() }
            }
        } catch is CancellationError {
        } catch {
            message = error.localizedDescription
        }
    }

    private func saveNow() {
        guard let pb = playback, let current = player.currentItem else { return }
        let position = current.currentTime().seconds
        var duration = current.duration.seconds
        if !duration.isFinite || duration <= 0 { duration = item.media?.anime?.durationSeconds ?? 0 }
        guard position.isFinite, position > 1 else { return }
        Task { await app.watch.save(itemID: item.id, sha: pb.fileSha256, position: position, duration: duration) }
    }
}

/// AVPlayerView keeps native macOS controls, full screen and Picture in Picture.
struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .floating
        view.allowsPictureInPicturePlayback = true
        view.showsFullScreenToggleButton = true
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

/// Remembers the subtitle track you pick, by name and then language, so the next episode
/// opens with the same one. Turning subtitles off is remembered too.
enum SubtitleMemory {
    private static let nameKey = "video.subtitle.name"
    private static let languageKey = "video.subtitle.language"

    static func save(from item: AVPlayerItem) async {
        guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else { return }
        let selected = item.currentMediaSelection.selectedMediaOption(in: group)
        let name = if let selected { await label(selected) } else { "off" }
        UserDefaults.standard.set(name, forKey: nameKey)
        UserDefaults.standard.set(selected?.extendedLanguageTag, forKey: languageKey)
    }

    static func restore(on item: AVPlayerItem) async {
        guard let name = UserDefaults.standard.string(forKey: nameKey),
              let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else { return }
        if name == "off" {
            item.select(nil, in: group)
            return
        }
        let language = UserDefaults.standard.string(forKey: languageKey)
        var named: AVMediaSelectionOption?
        for option in group.options where await label(option) == name { named = option; break }
        if let option = named
            ?? group.options.first(where: { $0.extendedLanguageTag == language && !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }) {
            item.select(option, in: group)
        }
    }

    /// The rendition NAME from the playlist, which carries the release title.
    private static func label(_ option: AVMediaSelectionOption) async -> String {
        let title = option.commonMetadata.first { $0.commonKey == .commonKeyTitle }
        return (try? await title?.load(.stringValue)) ?? option.displayName
    }
}
