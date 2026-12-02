import Foundation
import Testing
@testable import CloudShelf

/// The browse tree, the resolve rule and the spoken search of Android's `MusicLibraryBrowser.kt`.
struct MusicLibraryBrowserTests {
    private func track(_ id: String, title: String, album: String, albumID: String, artist: String = "The Kestrels", artistID: String = "kestrels",
                       number: Int? = nil, disc: Int? = nil, file: Bool = true, cover: Bool = true) -> MediaItem {
        var music: [String: Any] = ["artist": artist, "artistId": artistID, "album": album, "albumId": albumID]
        if let number { music["trackNumber"] = number }
        if let disc { music["discNumber"] = disc }
        let files: [[String: Any]] = file ? [["id": "f-\(id)", "role": "primary", "order": 0, "relativePath": "\(id).mp3", "name": "\(id).mp3",
                                              "mediaType": "audio/mpeg", "size": 1, "sha256": String(repeating: "a", count: 64),
                                              "contentUrl": "https://example.invalid/\(id)"]] : []
        var object: [String: Any] = ["id": id, "libraryId": "music", "type": "music", "title": title, "files": files, "media": ["music": music]]
        if cover { object["assets"] = ["cover": ["https://example.invalid/cover/\(albumID).jpg"]] }
        return try! JSONDecoder().decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private var library: [MediaItem] {
        [track("n2", title: "Low Tide", album: "Night Signals", albumID: "night", number: 2),
         track("n1", title: "Harbor", album: "Night Signals", albumID: "night", number: 1),
         track("f1", title: "Kites", album: "The Field Day", albumID: "field", artist: "Aster", artistID: "aster", number: 1),
         track("r2", title: "Second Room", album: "Two Rooms", albumID: "rooms", number: 1, disc: 2),
         track("r1", title: "First Room", album: "Two Rooms", albumID: "rooms", number: 1, disc: 1),
         track("gone", title: "No File", album: "Two Rooms", albumID: "rooms", number: 9, file: false)]
    }

    private var state: MusicLibraryBrowser.State {
        .init(favorites: ["r2", "n1", "missing"],
              playlists: [MusicPlaylistRecord(id: "p1", name: "Road", trackIds: ["f1", "missing", "n2"], createdAt: "", updatedAt: "")],
              history: ["n2", "f1", "n2", "missing"])
    }

    @Test func rootAndFolders() {
        let root = MusicLibraryBrowser.children(of: "root", tracks: library, state: state)
        #expect(root.map(\.id) == ["recent", "albums", "artists", "playlists", "favorites"])
        #expect(root.map(\.title) == ["Recently played", "Albums", "Artists", "Playlists", "Favorites"])
        #expect(root.allSatisfy { $0.browsable })

        // Albums by title, a leading "The" ignored. The album's ID carries its library.
        let albums = MusicLibraryBrowser.children(of: "albums", tracks: library, state: state)
        #expect(albums.map(\.title) == ["The Field Day", "Night Signals", "Two Rooms"])
        #expect(albums.map(\.id) == ["album:music:field", "album:music:night", "album:music:rooms"])
        #expect(albums[1].subtitle == "The Kestrels" && albums[1].artwork?.absoluteString == "https://example.invalid/cover/night.jpg")

        let artists = MusicLibraryBrowser.children(of: "artists", tracks: library, state: state)
        #expect(artists.map(\.title) == ["Aster", "The Kestrels"])
        #expect(artists.map(\.subtitle) == ["1 album", "2 albums"])
        #expect(MusicLibraryBrowser.children(of: "artist:music:kestrels", tracks: library, state: state).map(\.title) == ["Night Signals", "Two Rooms"])

        // An album's tracks in disc and track order. A track with no file is not playable and not listed.
        #expect(MusicLibraryBrowser.children(of: "album:music:rooms", tracks: library, state: state).map(\.id) == ["r1", "r2"])
        #expect(MusicLibraryBrowser.children(of: "album:music:night", tracks: library, state: state).allSatisfy { !$0.browsable })

        // History once per track, newest first. Favorites by title. Unknown tracks are skipped.
        #expect(MusicLibraryBrowser.children(of: "recent", tracks: library, state: state).map(\.id) == ["n2", "f1"])
        #expect(MusicLibraryBrowser.children(of: "favorites", tracks: library, state: state).map(\.id) == ["n1", "r2"])
        let playlists = MusicLibraryBrowser.children(of: "playlists", tracks: library, state: state)
        #expect(playlists == [MusicBrowseEntry(id: "playlist:p1", title: "Road", subtitle: "3 tracks",
                                               artwork: URL(string: "https://example.invalid/cover/field.jpg"))])
        #expect(MusicLibraryBrowser.children(of: "playlist:p1", tracks: library, state: state).map(\.id) == ["f1", "n2"])
        #expect(MusicLibraryBrowser.children(of: "n1", tracks: library, state: state).isEmpty)
        #expect(MusicLibraryBrowser.children(of: "nothing", tracks: library, state: state).isEmpty)
    }

    @Test func oneItemByID() {
        #expect(MusicLibraryBrowser.item("root", tracks: library, state: state)?.title == "CloudShelf")
        #expect(MusicLibraryBrowser.item("n1", tracks: library, state: state)?.trackID == "n1")
        #expect(MusicLibraryBrowser.item("album:music:night", tracks: library, state: state)?.title == "Night Signals")
        #expect(MusicLibraryBrowser.item("artist:music:aster", tracks: library, state: state)?.title == "Aster")
        #expect(MusicLibraryBrowser.item("playlist:p1", tracks: library, state: state)?.title == "Road")
        #expect(MusicLibraryBrowser.item("favorites", tracks: library, state: state)?.title == "Favorites")
        #expect(MusicLibraryBrowser.item("gone", tracks: library, state: state) == nil)
    }

    @Test func resolvePlayableExpandsATrackToItsAlbumAndAFolderToItsTracks() {
        // One track: its whole album, starting at that track.
        let album = MusicLibraryBrowser.resolvePlayable(["n2"], tracks: library, state: state)
        #expect(album.tracks.map(\.id) == ["n1", "n2"] && album.start == 1)
        #expect(MusicLibraryBrowser.resolvePlayable(["album:music:rooms"], tracks: library, state: state).tracks.map(\.id) == ["r1", "r2"])
        #expect(MusicLibraryBrowser.resolvePlayable(["playlist:p1"], tracks: library, state: state).tracks.map(\.id) == ["f1", "n2"])
        #expect(MusicLibraryBrowser.resolvePlayable(["favorites"], tracks: library, state: state).tracks.map(\.id) == ["n1", "r2"])
        #expect(MusicLibraryBrowser.resolvePlayable(["recent"], tracks: library, state: state).tracks.map(\.id) == ["n2", "f1"])
        // An artist: every album of theirs, in album order.
        #expect(MusicLibraryBrowser.resolvePlayable(["artist:music:kestrels"], tracks: library, state: state).tracks.map(\.id) == ["n1", "n2", "r1", "r2"])
        // Several IDs are taken as they are. Unknown ones are dropped.
        let several = MusicLibraryBrowser.resolvePlayable(["r2", "nope", "n1"], tracks: library, state: state)
        #expect(several.tracks.map(\.id) == ["r2", "n1"] && several.start == 0)
        #expect(MusicLibraryBrowser.resolvePlayable(["albums"], tracks: library, state: state).tracks.isEmpty)
    }

    @Test func searchPlayablePrefersAlbumsThenArtistsThenTitles() {
        #expect(MusicLibraryBrowser.searchPlayable("night", tracks: library).map(\.id) == ["n1", "n2"])
        #expect(MusicLibraryBrowser.searchPlayable(" ASTER ", tracks: library).map(\.id) == ["f1"])
        // "room" is in an album title, so the album plays, not only the tracks named so.
        #expect(MusicLibraryBrowser.searchPlayable("room", tracks: library).map(\.id) == ["r1", "r2"])
        #expect(MusicLibraryBrowser.searchPlayable("tide", tracks: library).map(\.id) == ["n2"])
        #expect(MusicLibraryBrowser.searchPlayable("zzz", tracks: library).isEmpty)
        // An empty query plays the library, album by album in catalog order.
        #expect(MusicLibraryBrowser.searchPlayable("", tracks: library).map(\.id) == ["n1", "n2", "f1", "r1", "r2"])
    }

    @Test func aLeadingTheDoesNotCountInTitleOrder() {
        #expect(MusicLibraryBrowser.alphabeticalKey("  The Kestrels ") == "kestrels")
        #expect(MusicLibraryBrowser.alphabeticalKey("the ") == "the")
        #expect(MusicLibraryBrowser.alphabeticalKey("Theory") == "theory")
    }
}
