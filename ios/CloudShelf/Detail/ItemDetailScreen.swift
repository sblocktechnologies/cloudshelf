import SwiftUI

extension EnvironmentValues {
    /// Hands a downloaded game to another app. The games work sets it. Until then the game's
    /// button goes through the shelf's open action, which says what is missing.
    @Entry var gameOpenIn: ((ShelfItem) -> Void)? = nil
}

/// `item/{id}`: the details page for the item's kind. A track id shows its album and an episode
/// id its series, as on Android. An id the catalog does not hold shows "Item unavailable".
struct ItemDetailScreen: View {
    let itemID: String

    @Environment(AppModel.self) private var app
    @Environment(\.shelfStore) private var store
    @Environment(\.shelfActions) private var actions
    @Environment(\.shellRouter) private var router
    @Environment(\.gameOpenIn) private var gameOpenIn
    @Environment(\.appColors) private var colors
    @Environment(\.dismiss) private var dismiss
    @State private var picksPlaylist: PlaylistPick?
    /// A game's Saves page. Held here, above the page's two layouts, so a turn of the device keeps it open.
    @State private var showsSaves = false

    var body: some View {
        // The lookups below are not observed. The version is, so a page pushed before the store was built fills in.
        let _ = store.version
        if let object = store.shelfObject(itemID) ?? store.item(itemID) {
            page(object)
                .id(object.id)
                .playlistPicker($picksPlaylist)
                .fullScreenCover(isPresented: $showsSaves) {
                    if let item = app.item(object.id) {
                        GameSavesScreen(item: item) { showsSaves = false }
                            .environment(app)
                            .appThemed()
                    }
                }
        } else {
            MissingDestination(title: "Item unavailable", message: "This edition may have been moved or removed.")
        }
    }

    private func back() {
        if let router { router.pop() } else { dismiss() }
    }

    // MARK: Pages

    @ViewBuilder private func page(_ object: ShelfItem) -> some View {
        let members = store.members(of: object)
        let activityIDs = Set(members.map(\.id)).union([object.id])
        let facts = DetailRules.facts(object, members: members) + [timeFact(activityIDs)].compactMap { $0 }
        let activity = DetailPageAction(label: "Activity", symbol: "chart.bar") { router?.push(.activityItem(object.id)) }
        switch object.details {
        case .music:
            let tracks = ShelfRules.orderedAlbumTracks(members)
            DetailPage(item: object, byline: DetailRules.byline(object, members: members), primary: albumPrimary(object, tracks),
                       status: DetailRules.albumStatus(tracks), secondary: albumSecondary(tracks), more: albumMore(object, tracks) + [activity],
                       facts: facts, summary: nil, showFiles: false, onBack: back) {
                DetailPageSection("Tracks") { AlbumTrackList(tracks: tracks, onPlaylist: { picksPlaylist = PlaylistPick(trackIDs: [$0.id]) }) }
            }
        case .anime:
            let episodes = DetailRules.orderedEpisodes(members)
            DetailPage(item: object, byline: DetailRules.byline(object, members: members),
                       primary: episodes.isEmpty ? nil : DetailPageAction(label: "Play", symbol: "play.fill") { actions.open(object) },
                       unavailable: "This series has no episodes yet.", more: [activity], facts: facts, summary: nil, showFiles: false,
                       onBack: back) {
                if !episodes.isEmpty { DetailPageSection("Episodes") { SeriesEpisodeList(episodes: episodes) } }
            }
        case .game:
            DetailPage(item: object, byline: DetailRules.byline(object), primary: gamePrimary(object),
                       unavailable: "Not playable on this device.",
                       status: DetailRules.downloadStatus(object, estimate: app.item(object.id).flatMap(app.offline.estimateText)),
                       more: gameMore(object) + [activity], facts: facts, summary: DetailRules.summary(object),
                       related: related(object), onBack: back, onRelatedDetails: showDetails) {
                // RetroArch games only, as on Android: the other launchers have no save sync.
                if let item = app.item(object.id), GameSaveCoordinator.isRetroArch(item), ShelfRules.gamePlayableHere(object) {
                    DetailPageSection("Saves") { GameSavesCard(item: item, open: $showsSaves) }
                }
            }
        case .movie:
            DetailPage(item: object, byline: DetailRules.byline(object), primary: nil,
                       unavailable: "Playback is not available on this device.", more: [activity], facts: facts,
                       summary: DetailRules.summary(object), related: related(object), onBack: back, onRelatedDetails: showDetails) { EmptyView() }
        case .notebook:
            DetailPage(item: object, byline: DetailRules.byline(object),
                       primary: DetailPageAction(label: "Open", symbol: "pencil") { actions.open(object) },
                       more: [activity], facts: facts, summary: DetailRules.summary(object), related: related(object), onBack: back,
                       onRelatedDetails: showDetails) { EmptyView() }
        case .book, .comic, .unknown:
            // A comic, a book, and anything unknown, which uses the book page.
            let offered = DetailRules.documentActions(object)
            DetailPage(item: object, byline: DetailRules.byline(object), primary: readPrimary(object, offered),
                       unavailable: "This format cannot be read here yet.",
                       status: offered.showsStatus ? DetailRules.downloadStatus(object) : nil,
                       secondary: documentSecondary(object, offered),
                       more: removeAction(object, when: offered.remove) + [activity],
                       facts: facts, summary: DetailRules.summary(object), related: related(object), onBack: back,
                       onRelatedDetails: showDetails) { EmptyView() }
        }
    }

    private func related(_ object: ShelfItem) -> [ShelfItem] { ShelfRules.relatedItems(object, in: store.allItems) }

    private func showDetails(_ item: ShelfItem) { router?.push(.item(item.id)) }

    private func timeFact(_ ids: Set<String>) -> DetailFact? {
        DetailRules.timeFact(app.activity.visible.filter { ids.contains($0.itemId) }
            .map { DetailRules.Session(start: $0.startedAt, end: $0.endedAt, activeSeconds: $0.activeSeconds) })
    }

    // MARK: Books and comics

    private func readPrimary(_ object: ShelfItem, _ offered: DetailRules.DocumentActions) -> DetailPageAction? {
        guard let label = offered.primary else { return nil }
        return DetailPageAction(label: label, symbol: "book") { actions.open(object) }
    }

    /// Download, Finish download or Retry download, by `DetailRules.documentActions`.
    private func documentSecondary(_ object: ShelfItem, _ offered: DetailRules.DocumentActions) -> [DetailPageAction] {
        guard let label = offered.download, let item = app.item(object.id) else { return [] }
        return [DetailPageAction(label: label, symbol: "arrow.down.circle") { app.offline.enqueue([item]) }]
    }

    private func removeAction(_ object: ShelfItem, when shown: Bool) -> [DetailPageAction] {
        guard shown, let item = app.item(object.id) else { return [] }
        return [DetailPageAction(label: "Remove download", symbol: "trash", destructive: true) { app.offline.remove(item) }]
    }

    // MARK: Games

    /// Not on the device: Download. On the device: the hand-off to another app. PS2 and
    /// GameCube games have nothing to run them here, so they have no button at all.
    private func gamePrimary(_ object: ShelfItem) -> DetailPageAction? {
        guard ShelfRules.gamePlayableHere(object) else { return nil }
        if object.isCached {
            // One operation at a time, as Android's `GameOperationState`.
            let operation = app.games.operation(object.id)
            let label = operation == .launch ? "Opening…" : operation == .remove ? "Removing…" : "Play"
            return DetailPageAction(label: label, symbol: "play.fill", enabled: operation == nil) {
                if let gameOpenIn { gameOpenIn(object) } else { actions.open(object) }
            }
        }
        return DetailPageAction(label: object.downloadState == .error ? "Retry download" : "Download", symbol: "arrow.down.circle",
                                enabled: !ShelfRules.downloadActive(object)) { actions.download(object) }
    }

    /// The system sheet, a link per emulator that already holds the game, and Remove download.
    private func gameMore(_ object: ShelfItem) -> [DetailPageAction] {
        guard object.isCached, let item = app.item(object.id) else { return [] }
        let idle = app.games.operation(object.id) == nil
        var list: [DetailPageAction] = []
        if ShelfRules.gamePlayableHere(object) {
            list.append(DetailPageAction(label: "Open in another app", symbol: "square.and.arrow.up.on.square", enabled: idle) {
                Task { await app.games.openInSheet(item) }
            })
            for link in app.games.knownEmulatorLinks(item) {
                list.append(DetailPageAction(label: "Open in \(link.name)", symbol: "gamecontroller", enabled: idle) {
                    Task { await app.games.open(item, link: link.url) }
                })
            }
        }
        if GameSaveCoordinator.isRetroArch(item) {
            list.append(DetailPageAction(label: "RetroArch core", symbol: "slider.horizontal.3") { app.games.askCore(for: item) })
        }
        list.append(DetailPageAction(label: "Remove download", symbol: "trash", enabled: idle, destructive: true) {
            Task { await app.games.remove(item) }
        })
        return list
    }

    // MARK: Albums

    private func mediaItems(_ tracks: [ShelfItem]) -> [MediaItem] { tracks.compactMap { app.item($0.id) } }

    private func albumIsQueue(_ tracks: [ShelfItem]) -> Bool {
        // The queue is this album when both hold the same set of tracks.
        !app.music.queue.isEmpty && Set(app.music.queue.map(\.id)) == Set(tracks.map(\.id))
    }

    private func albumPrimary(_ object: ShelfItem, _ tracks: [ShelfItem]) -> DetailPageAction {
        if albumIsQueue(tracks) {
            return app.music.isPlaying
                ? DetailPageAction(label: "Pause", symbol: "pause.fill") { app.music.pause() }
                : DetailPageAction(label: "Resume", symbol: "play.fill") { app.music.resume() }
        }
        return DetailPageAction(label: "Play", symbol: "play.fill", enabled: tracks.contains { !$0.files.isEmpty }) {
            app.music.playCollection(mediaItems(tracks))
        }
    }

    private func albumSecondary(_ tracks: [ShelfItem]) -> [DetailPageAction] {
        var list: [DetailPageAction] = []
        let items = mediaItems(tracks)
        if tracks.contains(where: { ShelfRules.downloadActive($0) }) {
            // Only the tracks still on their way. A failed track keeps its error.
            let active = mediaItems(tracks.filter { ShelfRules.downloadActive($0) })
            list.append(DetailPageAction(label: "Cancel download", symbol: "xmark.circle") { app.offline.cancel(active) })
        } else if !tracks.allSatisfy(\.isCached) {
            list.append(DetailPageAction(label: "Download", symbol: "arrow.down.circle") { app.offline.enqueue(items) })
        }
        list.append(DetailPageAction(label: "Add to playlist", symbol: "text.badge.plus") { picksPlaylist = PlaylistPick(trackIDs: tracks.map(\.id)) })
        return list
    }

    private func albumMore(_ object: ShelfItem, _ tracks: [ShelfItem]) -> [DetailPageAction] {
        let items = mediaItems(tracks)
        let playable = tracks.contains { $0.primaryFile != nil }
        var list = [
            DetailPageAction(label: "Play next", symbol: "text.line.first.and.arrowtriangle.forward", enabled: playable) { app.music.playNext(items) },
            DetailPageAction(label: "Add to queue", symbol: "text.append", enabled: playable) { app.music.addToQueue(items) },
        ]
        // Always listed. It goes to the first track's artist.
        list.append(DetailPageAction(label: "Artist", symbol: "person") {
            if case .music(let d)? = tracks.first?.details { router?.push(.artist(libraryID: object.libraryId, artistID: d.artistId)) }
        })
        list.append(DetailPageAction(label: "Music library", symbol: "music.note.list") { router?.push(.musicState) })
        if !tracks.isEmpty, tracks.allSatisfy(\.isCached) {
            list.append(DetailPageAction(label: "Remove download", symbol: "trash", destructive: true) { app.offline.remove(items) })
        }
        return list
    }
}

/// An album's tracks in disc and track order. A tap plays from that track, or pauses the playing one.
private struct AlbumTrackList: View {
    let tracks: [ShelfItem]
    let onPlaylist: (ShelfItem) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.appColors) private var colors

    var body: some View {
        let music = app.music
        let items = tracks.compactMap { app.item($0.id) }
        VStack(spacing: 0) {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                let current = music.current?.id == track.id
                let hasFile = track.primaryFile != nil
                DetailPageRow(title: track.title, leading: lead(track, current: current, playing: music.isPlaying),
                              supporting: supporting(track), highlighted: current, enabled: hasFile, action: {
                    music.playCollection(items, startID: track.id)
                }) {
                    let favorite = music.isFavorite(track.id)
                    Button { music.toggleFavorite(track.id) } label: {
                        Image(systemName: favorite ? "heart.fill" : "heart")
                            .font(.system(size: 17))
                            .foregroundStyle(favorite ? colors.primary : colors.onSurfaceVariant)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(favorite ? "Remove from favorites" : "Add to favorites")
                    Menu {
                        if let item = app.item(track.id) {
                            Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { music.playNext([item]) }.disabled(!hasFile)
                            Button("Add to queue", systemImage: "text.append") { music.addToQueue([item]) }.disabled(!hasFile)
                            Button("Add to playlist", systemImage: "text.badge.plus") { onPlaylist(track) }
                            if ShelfRules.downloadActive(track) {
                                Button("Cancel download", systemImage: "xmark.circle") { app.offline.cancel([item]) }
                            } else if track.isCached {
                                Button("Remove download", systemImage: "trash", role: .destructive) { app.offline.remove(item) }
                            } else {
                                Button("Download", systemImage: "arrow.down.circle") { app.offline.enqueue([item]) }
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .rotationEffect(.degrees(90))
                            .font(.system(size: 17))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("More for \(track.title)")
                }
                .accessibilityIdentifier("track-\(track.id)")
            }
        }
    }

    private func lead(_ track: ShelfItem, current: Bool, playing: Bool) -> String {
        if current { return playing ? "▶" : "❚❚" }
        guard case .music(let d) = track.details else { return "-" }
        return DetailRules.trackLead(d)
    }

    private func supporting(_ track: ShelfItem) -> String {
        var parts: [String] = []
        if case .music(let d) = track.details, let time = DetailRules.trackTime(d.durationSeconds) { parts.append(time) }
        if track.isCached {
            parts.append("On this device")
        } else if ShelfRules.downloadActive(track) {
            parts.append("Downloading")
        } else if track.downloadState == .error {
            parts.append("Download failed")
        }
        return parts.joined(separator: " · ")
    }
}

/// A series' episodes by season and episode, with a sub-heading per season when there is more
/// than one. A tap plays that episode.
private struct SeriesEpisodeList: View {
    let episodes: [ShelfItem]
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @Environment(\.appColors) private var colors

    var body: some View {
        let seasons = Set(episodes.map(season)).count
        VStack(spacing: 0) {
            ForEach(Array(episodes.enumerated()), id: \.element.id) { index, episode in
                if seasons > 1, index == 0 || season(episodes[index - 1]) != season(episode) {
                    DetailPageSubheading(DetailRules.seasonHeading(season(episode)))
                }
                DetailPageRow(title: episode.title, leading: number(episode), supporting: minutes(episode), action: { play(episode) }) {
                    if let state = watched(episode) {
                        Text(state).shelfText(.bodyMedium).foregroundStyle(colors.onSurfaceVariant).padding(.leading, 12)
                    }
                }
                .accessibilityIdentifier("episode-\(episode.id)")
            }
        }
    }

    private func season(_ episode: ShelfItem) -> Int {
        if case .anime(let d) = episode.details { return d.season }
        return 1
    }

    private func number(_ episode: ShelfItem) -> String {
        if case .anime(let d) = episode.details, d.episode > 0 { return "\(d.episode)" }
        return ""
    }

    private func minutes(_ episode: ShelfItem) -> String? {
        guard case .anime(let d) = episode.details else { return nil }
        return DetailRules.episodeMinutes(d.durationSeconds)
    }

    /// "Watched" or "N min in", from the watch state for this item and this file.
    private func watched(_ episode: ShelfItem) -> String? {
        guard let state = app.watch.progress[episode.id],
              state.fileSha256.caseInsensitiveCompare(episode.primaryFile?.sha256 ?? "") == .orderedSame else { return nil }
        return state.completed ? "Watched" : "\(Int(state.positionSeconds / 60)) min in"
    }

    /// The episode itself is opened, and the player queues the rest of the series.
    private func play(_ episode: ShelfItem) {
        if let item = app.item(episode.id) { app.open(item, openWindow: openWindow) }
    }
}


