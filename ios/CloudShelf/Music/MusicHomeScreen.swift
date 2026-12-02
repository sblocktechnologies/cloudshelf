import SwiftUI

/// The music library as sections: recently played, playlists, artists and albums, with sort and
/// genre filters (`MusicHomeScreen.kt`). `libraryID` nil shows every music track, titled "Music".
struct MusicHomeScreen: View {
    var title: String
    var libraryID: String?

    @Environment(AppModel.self) private var app
    @Environment(\.shelfStore) private var store
    @Environment(\.shellRouter) private var router
    @Environment(\.appColors) private var colors
    @FocusState private var searching: Bool
    @State private var search = ""
    @State private var sort = MusicSort.title
    @State private var genre = ""
    @State private var creating = false
    @State private var selection = ShelfSelectionState()
    @State private var tracks: [ShelfItem] = []
    @State private var albums: [ShelfItem] = []
    @State private var artists: [MusicArtist] = []
    @State private var genres: [String] = []

    var body: some View {
        let music = app.music
        let visible = MusicBrowse.sortedAlbums(albums, sort: sort, genre: genre.isEmpty ? nil : genre, query: search)
        let recent = MusicBrowse.recentlyPlayedAlbums(history: music.historyIDs, tracks: tracks, albums: albums)
        let browsing = !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !genre.isEmpty
        let byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        VStack(spacing: 0) {
            ShellTopBar(onBack: { router?.pop() }) {
                Text(title).shelfText(.titleLarge).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("music-title")
                MusicButton(label: "Shuffle all", kind: .text, enabled: !tracks.isEmpty) { app.playAll(tracks, shuffle: true) }
                    .accessibilityIdentifier("music-shuffle-all")
            }
            ShelfSelectionHost(selection: selection, shelves: [("recent", browsing ? [] : recent), ("albums", visible)],
                               onDetails: { router?.push(.item($0.id)) }) { primary, dockHeight in
                GeometryReader { proxy in
                    let width = proxy.size.width
                    let margin = MusicBrowse.margin(width: width)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ShelfSearchField(text: $search, placeholder: "Search albums, artists, genres", focused: $searching)
                                .padding(.horizontal, margin).padding(.vertical, 8)
                            chips(margin: margin)
                            if !browsing, !recent.isEmpty {
                                CollectionShelf(title: "Recently played", subtitle: "\(recent.count) albums", collection: recent,
                                                layout: .covers, selection: selection, shelfKey: "recent", onPrimary: primary, width: width)
                            }
                            if !browsing {
                                playlists(byID: byID, margin: margin)
                                if !artists.isEmpty { artistRow(margin: margin) }
                            }
                            MusicSectionHeader(title: browsing ? "Results" : "Albums", margin: margin) {
                                Text("\(visible.count) of \(albums.count)").shelfText(.labelSmall).foregroundStyle(colors.onSurfaceVariant)
                                    .padding(.trailing, 4)
                                    .accessibilityIdentifier("music-album-count")
                            }
                            if visible.isEmpty {
                                Text("No albums match.").shelfText(.bodyLarge).foregroundStyle(colors.onSurfaceVariant)
                                    .padding(.horizontal, margin).padding(.vertical, 24)
                            }
                            AlbumGrid(albums: visible, selection: selection, primary: primary, width: width)
                        }
                        .padding(.bottom, 24 + dockHeight)
                    }
                    .scrollDismissesKeyboard(.immediately)
                    .accessibilityIdentifier("music-home")
                }
            }
        }
        .foregroundStyle(colors.onSurface)
        .background(colors.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: store.version, initial: true) { rebuild() }
        .playlistNameDialog("New playlist", isPresented: $creating, confirm: "Create") { name in
            Task { await music.createPlaylist(named: name) }
        }
    }

    private func rebuild() {
        tracks = store.allItems.filter { $0.kind == .music && MusicBrowse.music($0) != nil && (libraryID == nil || $0.libraryId == libraryID) }
        albums = ShelfRules.albumFirstItems(tracks)
        artists = MusicBrowse.artists(tracks)
        genres = MusicBrowse.genres(albums)
    }

    private func chips(margin: CGFloat) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(MusicSort.allCases, id: \.self) { option in
                    MusicChip(label: option.label, selected: sort == option) { sort = option }
                }
                if !genres.isEmpty {
                    Rectangle().fill(colors.outlineVariant).frame(width: 1, height: 32)
                    ForEach(genres, id: \.self) { value in
                        let chosen = genre.caseInsensitiveCompare(value) == .orderedSame
                        MusicChip(label: value, selected: chosen) { genre = chosen ? "" : value }
                    }
                }
            }
            .padding(.horizontal, margin)
        }
        .padding(.bottom, 4)
    }

    @ViewBuilder private func playlists(byID: [String: ShelfItem], margin: CGFloat) -> some View {
        let music = app.music
        MusicSectionHeader(title: "Playlists", margin: margin) {
            MusicButton(label: "New", kind: .text, icon: "plus") { creating = true }
                .accessibilityIdentifier("playlist-new")
        }
        let favorites = MusicBrowse.favoriteIDs(music.favorites).compactMap { byID[$0] }
        PlaylistRow(name: "Favorites", count: favorites.count, covers: MusicBrowse.covers(favorites), heart: true, margin: margin) {
            router?.push(.playlist(MusicBrowse.favoritesID))
        }
        .accessibilityIdentifier("playlist-favorites")
        ForEach(music.state.playlists) { playlist in
            PlaylistRow(name: playlist.name + (playlist.isLocal ? " · not synced yet" : ""), count: playlist.trackIds.count,
                        covers: MusicBrowse.covers(playlist.trackIds.compactMap { byID[$0] }), heart: false, margin: margin) {
                router?.push(.playlist(playlist.id))
            }
            .accessibilityIdentifier("playlist-\(playlist.name)")
        }
    }

    @ViewBuilder private func artistRow(margin: CGFloat) -> some View {
        MusicSectionHeader(title: "Artists", margin: margin) {
            Text("\(artists.count)").shelfText(.labelSmall).foregroundStyle(colors.onSurfaceVariant).padding(.trailing, 4)
        }
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(artists) { artist in
                    ArtistBubble(artist: artist) { router?.push(.artist(libraryID: artist.libraryId, artistID: artist.artistId)) }
                }
            }
            .padding(.horizontal, margin)
        }
    }
}

/// Album cards in rows of equal columns, as the music home and the artist screen lay them out.
struct AlbumGrid: View {
    var albums: [ShelfItem]
    let selection: ShelfSelectionState
    var primary: (ShelfItem) -> Void
    var width: CGFloat

    var body: some View {
        let margin = MusicBrowse.margin(width: width)
        let columns = Array(repeating: GridItem(.flexible(), spacing: MusicBrowse.gridGap, alignment: .top), count: MusicBrowse.columns(width: width))
        LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
            ForEach(albums) { album in
                MediaGridCard(item: album, selected: selection.isSelected("albums", album)) {
                    selection.tap("albums", album, primary: primary)
                }
            }
        }
        .padding(.horizontal, margin).padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("album-grid")
    }
}

/// A playlist on the music home: its mosaic, name and track count.
private struct PlaylistRow: View {
    var name: String
    var count: Int
    var covers: [URL]
    var heart: Bool
    var margin: CGFloat
    var action: () -> Void

    @Environment(\.appColors) private var colors

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                CoverMosaic(covers: covers, size: 52)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).shelfText(.bodyLarge).fontWeight(.medium).lineLimit(1)
                    Text(MusicBrowse.tracks(count)).shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if heart { Image(systemName: "heart.fill").font(.system(size: 20)).foregroundStyle(colors.primary) }
            }
            .padding(.horizontal, margin).padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// An artist as a round picture with the name and album count under it.
private struct ArtistBubble: View {
    var artist: MusicArtist
    var action: () -> Void

    @Environment(\.appColors) private var colors

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                RemoteImage(url: artist.artworkURL, maxPixel: 256, contentMode: .fill) { colors.surfaceContainerHighest }
                    .frame(width: 84, height: 84)
                    .clipShape(Circle())
                Text(artist.name).shelfText(.labelMedium).lineLimit(2).multilineTextAlignment(.center).padding(.top, 6)
                Text(MusicBrowse.albums(artist.albumCount)).shelfText(.labelSmall).foregroundStyle(colors.onSurfaceVariant)
            }
            .frame(width: 92)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("artist-\(artist.artistId)")
    }
}
