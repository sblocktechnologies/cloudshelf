import SwiftUI

struct AlbumRef: Hashable, Identifiable {
    let libraryId: String
    let albumId: String
    let title: String
    let artist: String?
    let artistId: String?
    let year: Int?
    let cover: URL?
    let spine: URL?
    let spinePanel: PanelBounds?
    let size: PhysicalSize
    var id: String { "\(libraryId)/\(albumId)" }
}

struct ArtistRef: Hashable, Identifiable {
    let libraryId: String
    let artistId: String
    let name: String
    let image: URL?
    var id: String { "\(libraryId)/\(artistId)" }
}

struct PlaylistRef: Hashable {
    let id: String
    var isFavorites: Bool { id == PlaylistRef.favorites.id }
    static let favorites = PlaylistRef(id: "favorites")
}

extension AppModel {
    func albums(in libraryID: String) -> [AlbumRef] {
        var seen: [String: AlbumRef] = [:]
        for track in catalogs[libraryID]?.items ?? [] {
            guard let m = track.media?.music, let albumId = m.albumId, seen[albumId] == nil else { continue }
            seen[albumId] = AlbumRef(libraryId: libraryID, albumId: albumId, title: m.album ?? track.title,
                                     artist: m.albumArtist ?? m.artist, artistId: m.artistId, year: m.year, cover: track.cover,
                                     spine: track.spine, spinePanel: track.package?.spine, size: PhysicalSize.of(track))
        }
        return seen.values.sorted { ($0.artist ?? "", $0.year ?? 0, $0.title) < ($1.artist ?? "", $1.year ?? 0, $1.title) }
    }

    func tracks(for album: AlbumRef) -> [MediaItem] {
        (catalogs[album.libraryId]?.items ?? [])
            .filter { $0.media?.music?.albumId == album.albumId }
            .sorted {
                let a = $0.media?.music, b = $1.media?.music
                return (a?.discNumber ?? 1, a?.trackNumber ?? 0, $0.title) < (b?.discNumber ?? 1, b?.trackNumber ?? 0, $1.title)
            }
    }

    func artists(in libraryID: String) -> [ArtistRef] {
        var seen: [String: ArtistRef] = [:]
        for track in catalogs[libraryID]?.items ?? [] {
            guard let m = track.media?.music, let id = m.artistId, seen[id] == nil else { continue }
            seen[id] = ArtistRef(libraryId: libraryID, artistId: id, name: m.albumArtist ?? m.artist ?? "Unknown",
                                 image: track.background ?? track.cover)
        }
        return seen.values.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    func albums(by artist: ArtistRef) -> [AlbumRef] {
        albums(in: artist.libraryId).filter { $0.artistId == artist.artistId }
    }
}

struct MusicLibraryView: View {
    let library: Library
    @Environment(AppModel.self) private var app
    @State private var tab = Tab.albums

    enum Tab: String, CaseIterable { case albums = "Albums", artists = "Artists", playlists = "Playlists", recent = "Recently played" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                switch tab {
                case .albums:
                    CoverGrid(entries: app.albums(in: library.id).map(ShelfEntry.album), cardHeight: 190)
                case .artists:
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 24)], spacing: 24) {
                        ForEach(app.artists(in: library.id)) { artist in
                            NavigationLink(value: artist) {
                                VStack {
                                    RemoteImage(url: artist.image, maxPixel: 400, contentMode: .fill) { GeneratedCover(title: artist.name) }
                                        .frame(width: 140, height: 140)
                                        .clipShape(Circle())
                                    Text(artist.name).font(.callout.weight(.medium)).lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                case .playlists:
                    PlaylistsList()
                case .recent:
                    TrackList(tracks: app.music.historyIDs.compactMap(app.item))
                }
            }
            .padding(24)
        }
        .navigationTitle(library.name)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
            }
        }
    }
}

struct PlaylistsList: View {
    @Environment(AppModel.self) private var app
    @State private var newName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            NavigationLink(value: PlaylistRef.favorites) {
                Label("Favorites (\(app.music.favorites.count))", systemImage: "heart.fill")
            }
            ForEach(app.music.playlists) { playlist in
                NavigationLink(value: PlaylistRef(id: playlist.id)) {
                    Label("\(playlist.name) (\(playlist.trackIds.count))", systemImage: "music.note.list")
                }
                .contextMenu {
                    Button("Delete Playlist", role: .destructive) { Task { await app.music.deletePlaylist(playlist) } }
                }
            }
            HStack {
                TextField("New playlist", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                    .onSubmit(create)
                Button("Create", action: create).disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.top, 12)
        }
        .buttonStyle(.plain)
        .font(.title3)
    }

    private func create() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        newName = ""
        Task { await app.music.createPlaylist(named: name) }
    }
}

struct AlbumView: View {
    let album: AlbumRef
    @Environment(AppModel.self) private var app

    var body: some View {
        let tracks = app.tracks(for: album)
        let first = tracks.first
        let downloads = app.offline
        let state = downloads.state(of: tracks)
        let transferring = downloads.isTransferring(tracks)
        let playing = app.music.isPlaying && app.music.current?.media?.music?.albumId == album.albumId
        MediaDetailLayout(
            title: album.title,
            byline: [album.artist, album.year.map(String.init), "\(tracks.count) \(tracks.count == 1 ? "track" : "tracks")"]
                .compactMap { $0 }.joined(separator: " · "),
            primary: tracks.isEmpty ? nil : (playing
                ? DetailAction(label: "Pause", systemImage: "pause.fill") { app.music.togglePlay() }
                : DetailAction(label: "Play", systemImage: "play.fill") { app.music.shuffle = false; app.music.play(tracks) }),
            status: transferring
                ? DetailStatus(text: "Downloading \(tracks.filter(downloads.isDownloaded).count) of \(tracks.count)",
                               progress: (Double(tracks.filter(downloads.isDownloaded).count) + tracks.compactMap { downloads.transfers[$0.id] }.reduce(0, +)) / Double(max(tracks.count, 1)))
                : nil,
            secondary: secondary(tracks, state: state, transferring: transferring),
            summary: detailSummary(summary: first?.summary, description: first?.description),
            facts: facts(tracks, state: state),
            related: app.relatedEntries(for: album),
            backdrop: album.cover,
            object: {
                PackageObject(kind: PackageKind.of(type: .music, format: first?.package?.format, platform: nil), size: album.size,
                              title: album.title, front: album.cover, spine: album.spine, back: first?.assets?["back"]?.first,
                              frontPanel: first?.package?.front, spinePanel: album.spinePanel)
            },
            more: {
                Button("Play Next") { app.music.playNext(tracks) }
                Button("Add to Queue") { app.music.addToQueue(tracks) }
                AddToPlaylistMenu(trackIDs: tracks.map(\.id))
                if state != .none {
                    Divider()
                    if state == .some && !transferring { Button("Download Remaining") { downloads.enqueue(tracks) } }
                    Button("Remove Download", role: .destructive) { downloads.remove(tracks) }
                }
            },
            sections: {
                DetailSection("Tracks") { TrackList(tracks: tracks, showsArtwork: false) }
            })
        .navigationTitle(album.title)
    }

    /// Shuffle, and Download or Cancel Download.
    private func secondary(_ tracks: [MediaItem], state: OfflineStore.State, transferring: Bool) -> [DetailAction] {
        guard !tracks.isEmpty else { return [] }
        var actions = [DetailAction(label: "Shuffle", systemImage: "shuffle") {
            app.music.shuffle = true
            app.music.play(tracks, startAt: Int.random(in: 0..<max(tracks.count, 1)))
        }]
        if transferring {
            actions.append(DetailAction(label: "Cancel Download", systemImage: "xmark.circle") { app.offline.cancel(tracks) })
        } else if state == .none {
            actions.append(DetailAction(label: "Download", systemImage: "arrow.down.circle") { app.offline.enqueue(tracks) })
        }
        return actions
    }

    private func facts(_ tracks: [MediaItem], state: OfflineStore.State) -> [(String, String)] {
        let music = tracks.first?.media?.music
        var rows: [(String, String)] = []
        func add(_ label: String, _ value: String?) { if let value, !value.isEmpty { rows.append((label, value)) } }
        add("Artist", album.artist)
        add("Year", album.year.map(String.init))
        add("Tracks", String(tracks.count))
        add("Length", totalDuration(tracks))
        add("Genres", displayGenres(music?.genres))
        add("Format", music?.codec?.uppercased())
        let bytes = tracks.flatMap(\.files).reduce(0) { $0 + $1.size }
        add("Size", bytes > 0 ? ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) : nil)
        add("Stored", state == .all ? "On this \(Platform.device)" : state == .some ? "Partly on this \(Platform.device)" : nil)
        if let time = app.timeSpentFact(itemIDs: Set(tracks.map(\.id))) { rows.append(time) }
        return rows
    }

    private func totalDuration(_ tracks: [MediaItem]) -> String? {
        let total = tracks.compactMap { $0.media?.music?.durationSeconds }.reduce(0, +)
        return total > 0 ? Duration.seconds(total).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)) : nil
    }
}

struct ArtistView: View {
    let artist: ArtistRef
    @Environment(AppModel.self) private var app

    var body: some View {
        let albums = app.albums(by: artist)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(artist.name).font(.largeTitle.weight(.semibold))
                PlayButtons(tracks: albums.flatMap(app.tracks(for:)))
                CoverGrid(entries: albums.map(ShelfEntry.album), cardHeight: 190)
            }
            .padding(32)
        }
        .background { HeroBackdrop(url: artist.image) }
        .navigationTitle(artist.name)
    }
}

struct PlaylistView: View {
    let ref: PlaylistRef
    @Environment(AppModel.self) private var app

    var body: some View {
        let playlist = app.music.playlists.first { $0.id == ref.id }
        let ids = ref.isFavorites ? Array(app.music.favorites) : (playlist?.trackIds ?? [])
        let tracks = ids.compactMap(app.item)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(ref.isFavorites ? "Favorites" : playlist?.name ?? "Playlist").font(.largeTitle.weight(.semibold))
                PlayButtons(tracks: tracks)
                TrackList(tracks: tracks, playlist: playlist)
            }
            .padding(32)
        }
    }
}

struct PlayButtons: View {
    let tracks: [MediaItem]
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack {
            Button { app.music.shuffle = false; app.music.play(tracks) } label: { Label("Play", systemImage: "play.fill") }
                .buttonStyle(.borderedProminent).tint(Theme.gold)
            Button { app.music.shuffle = true; app.music.play(tracks, startAt: Int.random(in: 0..<max(tracks.count, 1))) } label: {
                Label("Shuffle", systemImage: "shuffle")
            }
            Menu {
                Button("Play Next") { app.music.playNext(tracks) }
                Button("Add to Queue") { app.music.addToQueue(tracks) }
                AddToPlaylistMenu(trackIDs: tracks.map(\.id))
                Divider()
                DownloadMenuItems(tracks: tracks)
            } label: { Image(systemName: "ellipsis") }
            .menuIndicator(.hidden)
            .fixedSize()
            DownloadStatus(tracks: tracks)
        }
        .controlSize(.large)
        .disabled(tracks.isEmpty)
    }
}

struct AddToPlaylistMenu: View {
    let trackIDs: [String]
    @Environment(AppModel.self) private var app

    var body: some View {
        Menu("Add to Playlist") {
            ForEach(app.music.playlists) { playlist in
                Button(playlist.name) { Task { await app.music.add(trackIDs, to: playlist) } }
            }
        }
    }
}

struct TrackList: View {
    let tracks: [MediaItem]
    var showsArtwork = true
    var playlist: MusicPlaylist?
    @Environment(AppModel.self) private var app

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(tracks.enumerated()), id: \.offset) { i, track in
                TrackRow(track: track, number: showsArtwork ? nil : track.media?.music?.trackNumber, showsArtwork: showsArtwork)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { app.music.play(tracks, startAt: i) }
                    .contextMenu {
                        Button("Play") { app.music.play(tracks, startAt: i) }
                        Button("Play Next") { app.music.playNext([track]) }
                        Button("Add to Queue") { app.music.addToQueue([track]) }
                        Button(app.music.isFavorite(track.id) ? "Remove from Favorites" : "Add to Favorites") {
                            app.music.toggleFavorite(track.id)
                        }
                        AddToPlaylistMenu(trackIDs: [track.id])
                        DownloadMenuItems(tracks: [track])
                        if let playlist {
                            Button("Remove from Playlist", role: .destructive) {
                                var ids = playlist.trackIds
                                ids.remove(at: i)
                                Task { await app.music.setTracks(ids, of: playlist) }
                            }
                        }
                    }
                Divider().opacity(0.4)
            }
        }
    }
}

struct TrackRow: View {
    let track: MediaItem
    var number: Int?
    var showsArtwork = true
    @Environment(AppModel.self) private var app

    var body: some View {
        let isCurrent = app.music.current?.id == track.id
        HStack(spacing: 12) {
            if showsArtwork {
                RemoteImage(url: track.cover, maxPixel: 120) { GeneratedCover(title: track.title) }
                    .frame(width: 36, height: 36).clipShape(RoundedRectangle(cornerRadius: 3))
            } else {
                Group {
                    if isCurrent { Image(systemName: app.music.isPlaying ? "speaker.wave.2.fill" : "speaker.fill").foregroundStyle(Theme.gold) }
                    else { Text(number.map(String.init) ?? "").foregroundStyle(.secondary) }
                }
                .frame(width: 28, alignment: .trailing)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).foregroundStyle(isCurrent ? Theme.gold : .primary).lineLimit(1)
                if showsArtwork, let artist = track.media?.music?.artist {
                    Text(artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if let fraction = app.offline.transfers[track.id] {
                ProgressView(value: fraction).progressViewStyle(.circular).controlSize(.mini)
            } else if app.offline.isDownloaded(track) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.offline).help("Available offline")
            }
            Button { app.music.toggleFavorite(track.id) } label: {
                Image(systemName: app.music.isFavorite(track.id) ? "heart.fill" : "heart")
                    .foregroundStyle(app.music.isFavorite(track.id) ? Theme.gold : .secondary)
            }
            .buttonStyle(.plain)
            Text(formatTime(track.media?.music?.durationSeconds)).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 50, alignment: .trailing)
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 8)
    }
}

func formatTime(_ seconds: Double?) -> String {
    guard let seconds, seconds.isFinite, seconds >= 0 else { return "" }
    let s = Int(seconds)
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

struct MiniPlayerBar: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let music = app.music
        HStack(spacing: 14) {
            if let track = music.current {
                Button { app.showNowPlaying(openWindow: openWindow) } label: {
                    HStack(spacing: 10) {
                        RemoteImage(url: track.cover, maxPixel: 120) { GeneratedCover(title: track.title) }
                            .frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 4))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title).font(.callout.weight(.medium)).lineLimit(1)
                            Text(track.media?.music?.artist ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: 240, alignment: .leading)
                    }
                }
                .buttonStyle(.plain)
                TransportButtons(size: 15)
                SeekBar()
                if let error = music.lastError {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help(error)
                }
                Slider(value: Binding(get: { music.volume }, set: { music.volume = $0 }), in: 0...1) {
                    Image(systemName: "speaker.wave.2")
                }
                .labelsHidden()
                .frame(width: 90)
                SoundButton()
                Button { music.stop() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Clear the queue")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

struct TransportButtons: View {
    var size: CGFloat = 15
    @Environment(AppModel.self) private var app

    var body: some View {
        let music = app.music
        HStack(spacing: 16) {
            Button { music.shuffle.toggle() } label: { Image(systemName: "shuffle") }
                .foregroundStyle(music.shuffle ? Theme.gold : .secondary)
            Button { music.previous() } label: { Image(systemName: "backward.fill") }
            Button { music.togglePlay() } label: {
                Image(systemName: music.isPlaying ? "pause.fill" : "play.fill").font(.system(size: size * 1.5))
                    .frame(width: size * 1.8)
            }
            Button { music.next() } label: { Image(systemName: "forward.fill") }
            Button {
                music.repeatMode = switch music.repeatMode { case .off: .all; case .all: .one; case .one: .off }
            } label: { Image(systemName: music.repeatMode == .one ? "repeat.1" : "repeat") }
                .foregroundStyle(music.repeatMode == .off ? .secondary : Theme.gold)
        }
        .font(.system(size: size))
        .buttonStyle(.plain)
    }
}

struct SeekBar: View {
    @Environment(AppModel.self) private var app
    @State private var scrub: Double?

    var body: some View {
        let music = app.music
        HStack(spacing: 8) {
            Text(formatTime(scrub ?? music.position)).monospacedDigit().font(.caption).foregroundStyle(.secondary)
            Slider(value: Binding(get: { scrub ?? music.position }, set: { scrub = $0 }),
                   in: 0...max(music.duration, 1)) { editing in
                if !editing, let s = scrub { music.seek(to: s); scrub = nil }
            }
            .controlSize(.small)
            Text(formatTime(music.duration)).monospacedDigit().font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct NowPlayingView: View {
    @Environment(AppModel.self) private var app
    @State private var pane = Pane.queue

    enum Pane: String, CaseIterable { case queue = "Queue", lyrics = "Lyrics" }

    var body: some View {
        let music = app.music
        VStack(spacing: 16) {
            if let track = music.current {
                CoverArt(url: track.cover, title: track.title, aspectRatio: 1, maxPixel: 900)
                    .frame(maxWidth: 320, maxHeight: 320)
                    .shadow(color: .black.opacity(0.6), radius: 18, y: 10)
                VStack(spacing: 4) {
                    Text(track.title).font(.title3.weight(.semibold)).lineLimit(1)
                    Text([track.media?.music?.artist, track.media?.music?.album].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(.secondary).lineLimit(1)
                }
                SeekBar()
                HStack(spacing: 18) {
                    TransportButtons(size: 18)
                    SoundButton()
                }
                Picker("", selection: $pane) {
                    ForEach(Pane.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 200)
                switch pane {
                case .queue: QueueList()
                case .lyrics: LyricsView(track: track)
                }
            } else {
                ContentUnavailableView("Nothing playing", systemImage: "music.note")
            }
        }
        .padding(20)
        .windowMinSize(width: 360, height: 520)
        .background { HeroBackdrop(url: music.current?.cover) }
    }
}

struct QueueList: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let music = app.music
        List {
            ForEach(Array(music.queue.enumerated()), id: \.offset) { i, track in
                HStack {
                    Text(track.title).foregroundStyle(i == music.index ? Theme.gold : .primary).lineLimit(1)
                    Spacer()
                    Text(formatTime(track.media?.music?.durationSeconds)).monospacedDigit().foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { music.jump(to: i) }
            }
            .onMove { music.move(from: $0, to: $1) }
            .onDelete { music.remove(at: $0) }
        }
        .scrollContentBackground(.hidden)
    }
}

struct LyricsView: View {
    let track: MediaItem
    @Environment(AppModel.self) private var app
    @State private var lyrics: Lyrics?
    @State private var message: String?

    var body: some View {
        let music = app.music
        ScrollViewReader { proxy in
            ScrollView {
                if let lyrics {
                    let active = activeLine(lyrics, at: music.position)
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { i, line in
                            Text(line.text.isEmpty ? " " : line.text)
                                .font(.title3.weight(i == active ? .bold : .regular))
                                .foregroundStyle(i == active ? .primary : .secondary)
                                .id(i)
                                .onTapGesture { if let t = line.timeMs { music.seek(to: Double(t) / 1000) } }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onChange(of: active) { _, new in
                        if let new { withAnimation { proxy.scrollTo(new, anchor: .center) } }
                    }
                } else {
                    Text(message ?? "Loading lyrics").foregroundStyle(.secondary).padding(.top, 40)
                }
            }
        }
        .task(id: track.id) {
            lyrics = nil
            guard track.media?.music?.lyrics != nil else { message = "No lyrics for this track."; return }
            do { lyrics = try await app.client?.get("/api/v1/items/\(track.id)/lyrics") }
            catch { message = error.localizedDescription }
        }
    }

    private func activeLine(_ lyrics: Lyrics, at position: Double) -> Int? {
        guard lyrics.kind == "synced" else { return nil }
        let ms = Int(position * 1000)
        return lyrics.lines.lastIndex { ($0.timeMs ?? .max) <= ms }
    }
}

// MARK: Offline

struct DownloadMenuItems: View {
    let tracks: [MediaItem]
    @Environment(AppModel.self) private var app

    var body: some View {
        let downloads = app.offline
        switch downloads.state(of: tracks) {
        case .all:
            Button("Remove Download", role: .destructive) { downloads.remove(tracks) }
        case .some:
            Button("Download Remaining") { downloads.enqueue(tracks) }
            Button("Remove Download", role: .destructive) { downloads.remove(tracks) }
        case .none:
            if downloads.isTransferring(tracks) {
                Button("Cancel Download") { downloads.cancel(tracks) }
            } else {
                Button("Download") { downloads.enqueue(tracks) }
            }
        }
    }
}

/// Offline state for an album or playlist header: progress while downloading, a badge once complete.
struct DownloadStatus: View {
    let tracks: [MediaItem]
    @Environment(AppModel.self) private var app

    var body: some View {
        let downloads = app.offline
        if downloads.isTransferring(tracks) {
            let done = tracks.filter(downloads.isDownloaded).count
            Label("Downloading \(done) of \(tracks.count)", systemImage: "arrow.down.circle")
                .foregroundStyle(.secondary)
        } else if !tracks.isEmpty, downloads.state(of: tracks) == .all {
            Label("Offline", systemImage: "arrow.down.circle.fill").foregroundStyle(Theme.offline)
        }
    }
}

// MARK: Sound

struct SoundButton: View {
    @State private var showing = false
    @Environment(AppModel.self) private var app

    var body: some View {
        let music = app.music
        let active = music.sound.equalizerEnabled || music.sleepEndsAt != nil || music.sound.playbackSpeed != 1
        Button { showing.toggle() } label: {
            Image(systemName: "slider.horizontal.3").foregroundStyle(active ? Theme.gold : .secondary)
        }
        .buttonStyle(.plain)
        .help("Sound")
        .popover(isPresented: $showing) { SoundSheet() }
    }
}

/// Loudness, equalizer, bass boost, speed, and sleep timer, as in Android's Sound sheet.
struct SoundSheet: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let music = app.music
        VStack(alignment: .leading, spacing: 14) {
            Toggle("Normalize loudness", isOn: Binding(get: { music.sound.loudnessNormalization },
                                                       set: { music.sound.loudnessNormalization = $0 }))
            Text("Uses the server's EBU R128 measurements, album gain for a whole album, with true peaks kept under -1 dBTP.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            HStack {
                Toggle("Equalizer", isOn: Binding(get: { music.sound.equalizerEnabled },
                                                 set: { music.sound.equalizerEnabled = $0 }))
                Spacer()
                Menu(music.sound.presetName ?? "Custom") {
                    ForEach(Equalizer.presets, id: \.name) { preset in
                        Button(preset.name) { music.usePreset(preset.name) }
                    }
                }
                .fixedSize()
            }
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(Equalizer.bandCenterHz.indices, id: \.self) { band in
                    VStack(spacing: 4) {
                        Slider(value: bandBinding(band), in: Double(Equalizer.minLevelMb)...Double(Equalizer.maxLevelMb))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 110, height: 24)
                            .frame(width: 26, height: 110)
                        Text(bandLabel(Equalizer.bandCenterHz[band])).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(!music.sound.equalizerEnabled)
            .opacity(music.sound.equalizerEnabled ? 1 : 0.5)
            HStack {
                Text("Bass boost")
                Slider(value: Binding(get: { Double(music.sound.bassBoostStrength) }, set: { value in
                    music.sound.bassBoostStrength = Int(value)
                    music.sound.equalizerEnabled = true
                }), in: 0...1000)
                Text("\(music.sound.bassBoostStrength / 10)%").monospacedDigit().frame(width: 40, alignment: .trailing)
            }
            Button("Reset") {
                music.sound.equalizerEnabled = false
                music.sound.bandLevelsMb = []
                music.sound.presetName = nil
                music.sound.bassBoostStrength = 0
            }
            Divider()
            Text("Speed").font(.headline)
            Picker("Speed", selection: Binding(get: { music.sound.playbackSpeed }, set: { music.sound.playbackSpeed = $0 })) {
                ForEach(SoundOptions.speeds, id: \.self) { Text(speedLabel($0)).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            Text("Sleep timer").font(.headline)
            HStack {
                ForEach(SoundOptions.sleepMinutes, id: \.self) { minutes in
                    Button("\(minutes) min") { music.setSleepTimer(minutes: minutes) }
                }
                Button("End of track") { music.sleepAtEndOfTrack() }.disabled(music.duration <= 0)
            }
            .controlSize(.small)
            if let end = music.sleepEndsAt {
                HStack {
                    Text("Stops at \(end.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary)
                    Button("Cancel") { music.setSleepTimer(minutes: nil) }
                }
            }
        }
        .padding(18)
        .panelSize(width: 440)
    }

    private func bandBinding(_ band: Int) -> Binding<Double> {
        let music = app.music
        return Binding(get: { Double(music.sound.levels[band]) }, set: { value in
            var levels = music.sound.levels
            levels[band] = Int(value.rounded())
            music.sound.bandLevelsMb = levels
            music.sound.presetName = nil
            music.sound.equalizerEnabled = true
        })
    }

    private func bandLabel(_ hz: Double) -> String {
        hz >= 1000 ? "\(Int(hz / 1000))k" : "\(Int(hz))"
    }

    private func speedLabel(_ speed: Double) -> String {
        speed == 1 ? "1×" : "\(speed.formatted(.number.precision(.fractionLength(0...2))))×"
    }
}
