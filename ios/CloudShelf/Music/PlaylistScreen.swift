import SwiftUI

/// A playlist, or Favorites: a cover mosaic, play and shuffle, and rows to drag and remove
/// (`PlaylistScreen.kt`). Favorites cannot be renamed, deleted or reordered.
struct PlaylistScreen: View {
    var playlistID: String

    @Environment(AppModel.self) private var app
    @Environment(\.shelfStore) private var store
    @Environment(\.shellRouter) private var router
    @Environment(\.appColors) private var colors
    @State private var renaming = false
    @State private var confirmingDelete = false
    /// Set while Delete pops the screen, so the missing playlist does not flash its own message.
    @State private var deleted = false

    private var isFavorites: Bool { playlistID == MusicBrowse.favoritesID }

    var body: some View {
        let music = app.music
        let playlist = isFavorites ? nil : music.state.playlist(playlistID)
        if isFavorites || playlist != nil || deleted {
            let ids = isFavorites ? MusicBrowse.favoriteIDs(music.favorites) : playlist?.trackIds ?? []
            // Tracks the catalog no longer holds are skipped.
            page(name: isFavorites ? "Favorites" : playlist?.name ?? "", tracks: ids.compactMap(store.item),
                 synced: isFavorites || playlist?.isLocal == false)
        } else {
            MissingDestination(title: "Playlist unavailable", message: "This playlist may have been deleted on another device.")
        }
    }

    private func page(name: String, tracks: [ShelfItem], synced: Bool) -> some View {
        let music = app.music
        let editable = !isFavorites
        return VStack(spacing: 0) {
            ShellTopBar(onBack: { router?.pop() }) {
                Text(name).shelfText(.titleLarge).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("playlist-title")
                // Favorites cannot be renamed or deleted, so it has no menu.
                if editable {
                    Menu {
                        Button("Rename") { renaming = true }
                        Button("Delete playlist", role: .destructive) { confirmingDelete = true }
                    } label: {
                        Image(systemName: "ellipsis").rotationEffect(.degrees(90)).font(.system(size: 20, weight: .medium))
                            .frame(width: 48, height: 48).contentShape(Rectangle())
                    }
                    .accessibilityLabel("More")
                    .accessibilityIdentifier("playlist-more")
                }
            }
            GeometryReader { proxy in
                let margin = MusicBrowse.margin(width: proxy.size.width)
                List {
                    header(name: name, tracks: tracks, synced: synced, editable: editable, margin: margin)
                        .listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
                        .moveDisabled(true)
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        let current = music.current?.id == track.id
                        PlaylistTrackRow(track: track, index: index, current: current, playing: music.isPlaying, editable: editable, margin: margin,
                                         onPlay: { music.playCollection(app.mediaItems(tracks), startID: track.id) },
                                         onAlbum: { router?.push(.item(track.id)) },
                                         onRemove: { remove(track) })
                            .listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
                            .listRowBackground(current ? colors.primaryContainer.opacity(0.45) : Color.clear)
                    }
                    .onMove(perform: editable ? { source, destination in move(source, destination, count: tracks.count) } : nil)
                    Color.clear.frame(height: 24).listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
                        .moveDisabled(true)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, 1)
                .accessibilityIdentifier("playlist-screen")
            }
        }
        .foregroundStyle(colors.onSurface)
        .background(colors.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .playlistNameDialog("Rename playlist", isPresented: $renaming, initial: name, confirm: "Save") { name in
            Task { await music.state.renamePlaylist(playlistID, to: name) }
        }
        .alert("Delete this playlist?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) {
                deleted = true
                Task { await music.state.deletePlaylist(playlistID) }
                router?.back()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The tracks stay in your library.")
        }
    }

    private func header(name: String, tracks: [ShelfItem], synced: Bool, editable: Bool, margin: CGFloat) -> some View {
        let music = app.music
        let items = app.mediaItems(tracks)
        let enabled = !tracks.isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                CoverMosaic(covers: MusicBrowse.covers(tracks), size: 120)
                VStack(alignment: .leading, spacing: 0) {
                    Text(name).shelfText(.headlineSmall).fontWeight(.semibold).lineLimit(2)
                        .accessibilityAddTraits(.isHeader)
                    Text(MusicBrowse.playlistLine(tracks: tracks, synced: synced)).shelfText(.bodyMedium).foregroundStyle(colors.onSurfaceVariant)
                        .accessibilityIdentifier("playlist-line")
                    HStack(spacing: 8) {
                        MusicButton(label: "Play", kind: .filled, enabled: enabled) { music.playCollection(items) }
                            .accessibilityIdentifier("playlist-play")
                        MusicButton(label: "Shuffle", enabled: enabled) { app.playAll(tracks, shuffle: true) }
                    }
                    .padding(.top, 10)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, margin).padding(.vertical, 12)
            HStack(spacing: 8) {
                MusicButton(label: "Play next", enabled: enabled, fills: true) { music.playNext(items) }
                MusicButton(label: "Add to queue", enabled: enabled, fills: true) { music.addToQueue(items) }
            }
            .padding(.horizontal, margin)
            if tracks.isEmpty {
                Text(editable ? "Nothing here yet. Add tracks from an album or the queue." : "Tap the heart on a track to keep it here.")
                    .shelfText(.bodyLarge).foregroundStyle(colors.onSurfaceVariant)
                    .padding(.horizontal, margin).padding(.vertical, 24)
            } else if editable {
                Text("Hold a row to reorder").shelfText(.labelSmall).foregroundStyle(colors.onSurfaceVariant)
                    .padding(.horizontal, margin).padding(.vertical, 8)
            }
        }
        .buttonStyle(.plain)
    }

    private func remove(_ track: ShelfItem) {
        let music = app.music
        Task {
            if isFavorites { await music.state.setFavorite(track.id, false) } else { await music.state.removeTrack(track.id, from: playlistID) }
        }
    }

    /// One move writes the whole new order, as on Android.
    private func move(_ source: IndexSet, _ destination: Int, count: Int) {
        guard let from = source.first else { return }
        let to = min(max(destination > from ? destination - 1 : destination, 0), count - 1)
        Task { await app.music.state.moveTrack(in: playlistID, from: from, to: to) }
    }
}

private struct PlaylistTrackRow: View {
    var track: ShelfItem
    var index: Int
    var current: Bool
    var playing: Bool
    var editable: Bool
    var margin: CGFloat
    var onPlay: () -> Void
    var onAlbum: () -> Void
    var onRemove: () -> Void

    @Environment(\.appColors) private var colors

    var body: some View {
        let details = MusicBrowse.music(track)
        HStack(spacing: 12) {
            Button(action: onPlay) {
                HStack(spacing: 12) {
                    Text(current ? (playing ? "▶" : "❚❚") : "\(index + 1)").shelfText(.labelMedium)
                        .foregroundStyle(current ? colors.primary : colors.onSurfaceVariant)
                        .frame(width: 26, alignment: .leading)
                    TrackCover(url: track.coverURL, size: 44)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(track.title).shelfText(.bodyLarge).fontWeight(current ? .semibold : .regular).lineLimit(1)
                            .foregroundStyle(current ? colors.primary : colors.onSurface)
                        Text([details?.artist, details?.album].compactMap { $0 }.joined(separator: " · "))
                            .shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("playlist-track-\(track.id)")
            MusicButton(label: "Album", kind: .text, action: onAlbum)
            MusicIconButton(symbol: "xmark", label: editable ? "Remove from playlist" : "Remove from favorites", size: 16, action: onRemove)
                .accessibilityIdentifier("playlist-remove-\(track.id)")
            if editable {
                Image(systemName: "line.3.horizontal").font(.system(size: 17)).foregroundStyle(colors.onSurfaceVariant).frame(width: 32)
                    .accessibilityLabel("Drag to reorder")
                    .accessibilityIdentifier("playlist-handle-\(track.id)")
            }
        }
        .padding(.leading, margin).padding(.trailing, 4).padding(.vertical, 6)
    }
}
