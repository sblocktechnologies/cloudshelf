import SwiftUI

/// One artist: their picture as the backdrop, every album, and play or shuffle everything
/// (`ArtistScreen.kt`). An artist with no tracks in the catalog shows "Artist unavailable".
struct ArtistScreen: View {
    var libraryID: String
    var artistID: String

    @Environment(AppModel.self) private var app
    @Environment(\.shelfStore) private var store
    @Environment(\.shellRouter) private var router
    @Environment(\.appColors) private var colors
    @State private var selection = ShelfSelectionState()

    var body: some View {
        let tracks = store.allItems.filter { $0.libraryId == libraryID && MusicBrowse.music($0)?.artistId == artistID }
        if let artist = MusicBrowse.artists(tracks).first {
            page(artist, tracks: tracks)
        } else {
            MissingDestination(title: "Artist unavailable", message: "This artist has no tracks in the catalog.")
        }
    }

    private func page(_ artist: MusicArtist, tracks: [ShelfItem]) -> some View {
        let albums = ShelfRules.albumFirstItems(tracks)
        let items = app.mediaItems(tracks)
        let enabled = !tracks.isEmpty
        return ShelfSelectionHost(selection: selection, shelves: [("albums", albums)], onDetails: { router?.push(.item($0.id)) }) { primary, dockHeight in
            GeometryReader { proxy in
                let width = proxy.size.width
                let margin = MusicBrowse.margin(width: width)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        backdrop(artist, albums: albums, tracks: tracks, height: MusicBrowse.isCompact(width: width) ? 240 : 300, margin: margin)
                        HStack(spacing: 8) {
                            MusicButton(label: "Play all", kind: .filled, enabled: enabled, fills: true) { app.playAll(tracks, shuffle: false) }
                                .accessibilityIdentifier("artist-play")
                            MusicButton(label: "Shuffle", enabled: enabled, fills: true) { app.playAll(tracks, shuffle: true) }
                        }
                        .padding(.horizontal, margin).padding(.vertical, 6)
                        HStack(spacing: 8) {
                            MusicButton(label: "Play next", enabled: enabled, fills: true) { app.music.playNext(items) }
                            MusicButton(label: "Add to queue", enabled: enabled, fills: true) { app.music.addToQueue(items) }
                        }
                        .padding(.horizontal, margin).padding(.bottom, 8)
                        AlbumGrid(albums: albums, selection: selection, primary: primary, width: width)
                    }
                    .padding(.bottom, 24 + dockHeight)
                }
                .accessibilityIdentifier("artist-screen")
            }
        }
        .foregroundStyle(colors.onSurface)
        .background(colors.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    private func backdrop(_ artist: MusicArtist, albums: [ShelfItem], tracks: [ShelfItem], height: CGFloat, margin: CGFloat) -> some View {
        ZStack {
            GeometryReader { proxy in
                RemoteImage(url: artist.artworkURL ?? albums.lazy.compactMap(\.coverURL).first, maxPixel: 1200, contentMode: .fill) { colors.surfaceContainerHighest }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
                    .opacity(0.9)
            }
            LinearGradient(colors: [.black.opacity(0.35), .clear, colors.background], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    MusicIconButton(symbol: "arrow.left", label: "Back", tint: .white) { router?.pop() }
                        .accessibilityIdentifier("nav-back")
                    Spacer()
                }
                .padding(4)
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 0) {
                    Text(artist.name).shelfText(.headlineMedium).fontWeight(.semibold).lineLimit(2)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("artist-name")
                    Text("\(MusicBrowse.albums(albums.count)) · \(MusicBrowse.tracks(tracks.count))")
                        .shelfText(.bodyMedium).foregroundStyle(colors.onSurfaceVariant)
                }
                .padding(.horizontal, margin).padding(.vertical, 10)
            }
        }
        .frame(height: height)
    }
}
