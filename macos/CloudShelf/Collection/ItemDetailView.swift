import SwiftUI

extension AppModel {
    /// Opens an item the way its medium expects: readers and players get their own window,
    /// music starts playing, and games go to the emulator.
    func open(_ item: MediaItem, openWindow: OpenWindowAction) {
        recents.record(item.id)
        widgets.schedule()
        switch item.type {
        case .music:
            let album = albums(in: item.libraryId).first { $0.albumId == item.media?.music?.albumId }
            let queue = album.map(tracks(for:)) ?? [item]
            music.play(queue, startAt: queue.firstIndex(of: item) ?? 0)
        case .game:
            Task { await games.launch(item) }
        case .comic, .book, .anime, .notebook:
            showReader(item.id, openWindow: openWindow)
        case .movie, .unknown:
            break
        }
    }

    /// Up to twelve related shelf objects, the same series first, then the rest of the collection,
    /// as Android's `relatedItems`.
    func relatedEntries(for item: MediaItem, limit: Int = 12) -> [ShelfEntry] {
        let sameLibrary = items(in: item.libraryId).filter { $0.id != item.id }
        let series: [MediaItem] = switch item.type {
        case .comic: (item.media?.comic?.series).map { s in sameLibrary.filter { $0.media?.comic?.series?.caseInsensitiveCompare(s) == .orderedSame } } ?? []
        case .book: (item.media?.book?.series).map { s in sameLibrary.filter { $0.media?.book?.series?.caseInsensitiveCompare(s) == .orderedSame } } ?? []
        case .notebook: sameLibrary.filter { $0.media?.notebook?.paperStyle == item.media?.notebook?.paperStyle }
        default: []
        }
        var seen = Set<String>()
        return (series + sameLibrary).filter { seen.insert($0.id).inserted }.prefix(limit).map(ShelfEntry.item)
    }

    /// Other albums of the collection, the same artist's first.
    func relatedEntries(for album: AlbumRef, limit: Int = 12) -> [ShelfEntry] {
        let others = albums(in: album.libraryId).filter { $0.id != album.id }
        let mine = others.filter { $0.artistId != nil && $0.artistId == album.artistId }
        var seen = Set<String>()
        return (mine + others).filter { seen.insert($0.id).inserted }.prefix(limit).map(ShelfEntry.album)
    }

    func relatedEntries(for series: SeriesRef, limit: Int = 12) -> [ShelfEntry] {
        seriesList(in: series.libraryId).filter { $0.id != series.id }.prefix(limit).map(ShelfEntry.series)
    }

    /// "Time spent" as a fact, from activity sessions on every device, once it is a minute or more.
    func timeSpentFact(itemIDs: Set<String>) -> (String, String)? {
        let sessions = activity.visible.filter { itemIDs.contains($0.itemId) }
        let all = sessions.reduce(0) { $0 + $1.activeSeconds }
        guard all >= 60 else { return nil }
        let weekStart = Calendar.current.dateInterval(of: .weekOfYear, for: Date())?.start ?? .distantPast
        let week = sessions.filter { $0.startedAt >= weekStart }.reduce(0) { $0 + $1.activeSeconds }
        func format(_ seconds: Int) -> String {
            Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
        }
        return ("Time spent", week >= 60 ? "\(format(all)) · \(format(week)) this week" : format(all))
    }
}

/// The details page for one item: a book, comic, game, notebook, track or video file.
struct ItemDetailView: View {
    let item: MediaItem
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        MediaDetailLayout(
            title: item.title,
            byline: byline,
            primary: primary,
            unavailable: "Nothing to open on this \(Platform.device).",
            status: status,
            secondary: secondary,
            summary: detailSummary(summary: item.summary, description: item.description ?? item.media?.notebook?.description),
            facts: facts,
            related: app.relatedEntries(for: item),
            files: item.files,
            backdrop: item.background ?? item.cover,
            object: {
                PackageObject(kind: PackageKind.of(type: item.type, format: item.package?.format, platform: item.media?.game?.platformId),
                              size: PhysicalSize.of(item), title: item.title, front: item.cover, spine: item.spine,
                              back: item.assets?["back"]?.first, frontPanel: item.package?.front, spinePanel: item.package?.spine)
            },
            more: { moreItems },
            sections: {
                if item.media?.game?.launch?.type == "retroarch" {
                    GameSavesSection(item: item)
                }
            })
        .navigationTitle(item.title)
    }

    // MARK: Actions

    private var downloaded: Bool { app.offline.isDownloaded(item) }
    private var transferring: Bool { app.offline.transfers[item.id] != nil || app.offline.isTransferring([item]) }

    /// The item's verb: Read, Play or Open. A game that is not on this Mac downloads first.
    private var primary: DetailAction? {
        switch item.type {
        case .game:
            if downloaded && !transferring {
                return DetailAction(label: "Play", systemImage: "play.fill") { Task { await app.games.launch(item) } }
            }
            return DetailAction(label: transferring ? "Downloading" : "Download", systemImage: "arrow.down.circle", enabled: !transferring) {
                Task { await app.offline.download(item) }
            }
        case .comic, .book:
            return DetailAction(label: "Read", systemImage: "book") { app.open(item, openWindow: openWindow) }
        case .notebook:
            return DetailAction(label: "Open", systemImage: "pencil") { app.open(item, openWindow: openWindow) }
        case .music, .anime:
            return DetailAction(label: "Play", systemImage: "play.fill") { app.open(item, openWindow: openWindow) }
        case .movie, .unknown:
            return nil
        }
    }

    /// Download, or Cancel Download while one runs; a game's download is its main button instead.
    private var secondary: [DetailAction] {
        guard item.supportsOffline else { return [] }
        if transferring {
            return [DetailAction(label: "Cancel Download", systemImage: "xmark.circle") { app.offline.cancel([item]) }]
        }
        if !downloaded && item.type != .game {
            return [DetailAction(label: "Download", systemImage: "arrow.down.circle") { Task { await app.offline.download(item) } }]
        }
        return []
    }

    @ViewBuilder private var moreItems: some View {
        if item.type == .music {
            Button("Play Next") { app.music.playNext([item]) }
            Button("Add to Queue") { app.music.addToQueue([item]) }
            Button(app.music.isFavorite(item.id) ? "Remove from Favorites" : "Add to Favorites") { app.music.toggleFavorite(item.id) }
            AddToPlaylistMenu(trackIDs: [item.id])
        }
        if item.supportsOffline && downloaded {
            if item.type == .music { Divider() }
            #if os(macOS)
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([app.offline.folder(for: item)]) }
            #endif
            Button("Remove Download", role: .destructive) { app.offline.remove(item) }
        }
    }

    private var status: DetailStatus? {
        if let fraction = app.offline.transfers[item.id] {
            return DetailStatus(text: "Downloading \(fraction.formatted(.percent.precision(.fractionLength(0))))", progress: fraction)
        }
        if let error = app.offline.lastError { return DetailStatus(text: error, isError: true) }
        if item.type == .game {
            if let error = app.games.lastError { return DetailStatus(text: error, isError: true) }
            if let launch = item.media?.game?.launch, GameLauncher.emulator(for: launch).url == nil {
                return DetailStatus(text: "\(GameLauncher.emulator(for: launch).name) is not installed on this \(Platform.device).")
            }
        }
        return nil
    }

    // MARK: Words

    /// Who, when and what, in one line.
    private var byline: String? {
        let m = item.media
        let parts: [String?] = switch item.type {
        case .book: [m?.book?.author, m?.book?.published.map { String($0.prefix(4)) }]
        case .comic: [m?.comic?.series.map { s in m?.comic?.number.map { "\(s) #\($0.formatted())" } ?? s }, m?.comic?.publisher, m?.comic?.year.map(String.init)]
        case .game: [m?.game?.platformName]
        case .music: [m?.music?.artist, m?.music?.album, m?.music?.year.map(String.init)]
        case .anime: [m?.anime?.series, episodeLabel]
        case .notebook: [m?.notebook.map { "\($0.pageCount) \($0.pageCount == 1 ? "page" : "pages")" }]
        case .movie, .unknown: [item.subtitle]
        }
        let line = parts.compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " · ")
        return line.isEmpty ? nil : line
    }

    private var episodeLabel: String? {
        guard let a = item.media?.anime, let episode = a.episode else { return nil }
        return a.season.map { "Season \($0), episode \(episode)" } ?? "Episode \(episode)"
    }

    private var facts: [(String, String)] {
        var rows: [(String, String)] = []
        func add(_ label: String, _ value: String?) {
            if let value, !value.isEmpty { rows.append((label, value)) }
        }
        let m = item.media
        if let c = m?.comic {
            add("Series", c.series)
            add("Number", c.number.map { $0.formatted() })
            add("Publisher", c.publisher)
            add("Year", c.year.map(String.init))
            add("Pages", c.pageCount.map(String.init))
            add("Direction", c.isRightToLeft ? "Right to left" : nil)
            add("Genres", displayGenres(c.genres))
        }
        if let b = m?.book {
            add("Author", b.author)
            add("Series", b.series)
            add("Publisher", b.publisher)
            add("Published", displayPublished(b.published))
            add("Pages", b.pageCount.map(String.init))
            add("Language", b.language)
            add("Genres", displayGenres(b.genres))
        }
        if let g = m?.game {
            add("Platform", g.platformName)
            add("Language", g.language)
            add("Emulator", g.launch.map { GameLauncher.emulatorName(for: $0, platform: g.platformId) })
        }
        if let music = m?.music {
            add("Artist", music.artist)
            add("Album", music.album)
            add("Track", music.trackNumber.map { n in music.trackTotal.map { "\(n) of \($0)" } ?? "\(n)" })
            add("Length", music.durationSeconds.map { formatTime($0) })
            add("Genres", displayGenres(music.genres))
        }
        if let a = m?.anime {
            add("Length", a.durationSeconds.map { formatTime($0) })
            add("Video", a.videoStreams?.first.flatMap { s in s.height.map { "\(s.codec?.uppercased() ?? "") \($0)p".trimmingCharacters(in: .whitespaces) } })
            add("Audio", a.audioStreams.map { streams in streams.compactMap { $0.language ?? $0.title }.joined(separator: ", ") })
        }
        if let n = m?.notebook {
            add("Pages", String(n.pageCount))
            add("Paper", n.paperStyle?.capitalized)
            add("Size", "\(Int(n.pageWidthMm)) × \(Int(n.pageHeightMm)) mm")
        }
        if let file = item.primaryFile {
            add("Format", file.name.split(separator: ".").last.map { $0.uppercased() })
            add("Size", ByteCountFormatter.string(fromByteCount: item.files.reduce(0) { $0 + $1.size }, countStyle: .file))
        }
        if item.supportsOffline && downloaded { add("Stored", "On this \(Platform.device)") }
        if let time = app.timeSpentFact(itemIDs: [item.id]) { rows.append(time) }
        return rows
    }
}

extension MediaItem {
    /// Comics, books, games and music can be kept as verified offline copies.
    var supportsOffline: Bool { [.comic, .book, .game, .music].contains(type) && !files.isEmpty }
}
