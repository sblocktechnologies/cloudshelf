import Foundation
import Testing
@testable import CloudShelf

/// The music screens' rules, with the cases of Android's `MusicHomeScreenTest`.
struct MusicBrowseTests {
    private static func track(_ id: String, album: String, albumID: String? = nil, artist: String = "Artist", artistID: String? = nil,
                              year: Int? = 2020, genres: [String] = [], library: String = "music", seconds: Double = 60, cover: String? = nil,
                              backdrop: String? = nil) -> ShelfItem {
        var artwork: [String: [URL]] = [:]
        if let cover { artwork["cover"] = [URL(string: "https://x.test/\(cover)")!] }
        if let backdrop { artwork["background"] = [URL(string: "https://x.test/\(backdrop)")!] }
        return ShelfItem(id: id, libraryId: library, kind: .music, title: "Track \(id)", sortTitle: "Track \(id)", artwork: artwork,
                         files: [ShelfFile(id: "f-\(id)", name: "\(id).mp3")],
                         details: .music(.init(artist: artist, artistId: artistID ?? artist.lowercased(), album: album, albumId: albumID ?? album.lowercased(),
                                               trackNumber: 1, discNumber: 1, year: year, genres: genres, durationSeconds: seconds, codec: "mp3")))
    }

    private static let tracks = [
        track("1", album: "Zebra", artist: "The Beatles", year: 1969, genres: ["Rock", " Pop "], cover: "z.png"),
        track("2", album: "Apple", artist: "Miles", year: nil, genres: ["jazz"]),
        track("3", album: "The Middle", artist: "Abba", year: 2001, genres: ["Pop"], backdrop: "abba.png"),
        track("4", album: "The Middle", artist: "Abba", year: 2001, genres: ["Pop", ""]),
    ]
    private static let albums = ShelfRules.albumFirstItems(tracks)

    @Test func titleKeepsAlbumOrderAndOtherSortsFollowAndroid() {
        #expect(MusicBrowse.sortedAlbums(Self.albums, sort: .title, genre: nil, query: "").map(\.title) == ["Apple", "The Middle", "Zebra"])
        // "The" is skipped for artists too: Abba, Beatles, Miles.
        #expect(MusicBrowse.sortedAlbums(Self.albums, sort: .artist, genre: nil, query: "").map(\.title) == ["The Middle", "Zebra", "Apple"])
        // Newest first, an unknown year last.
        #expect(MusicBrowse.sortedAlbums(Self.albums, sort: .year, genre: nil, query: "").map(\.title) == ["The Middle", "Zebra", "Apple"])
    }

    @Test func genreAndSearchFilter() {
        #expect(MusicBrowse.genres(Self.albums) == ["jazz", "Pop", "Rock"])
        #expect(MusicBrowse.sortedAlbums(Self.albums, sort: .title, genre: "pop", query: "").map(\.title) == ["The Middle"])
        #expect(MusicBrowse.sortedAlbums(Self.albums, sort: .title, genre: "JAZZ", query: "").map(\.title) == ["Apple"])
        #expect(MusicBrowse.sortedAlbums(Self.albums, sort: .title, genre: nil, query: "beat").map(\.title) == ["Zebra"])
        #expect(MusicBrowse.sortedAlbums(Self.albums, sort: .title, genre: "Rock", query: "nothing").isEmpty)
    }

    @Test func artistsGroupByLibraryAndIdAndSortByName() {
        let more = Self.tracks + [Self.track("5", album: "Other", artist: "Abba", library: "second", cover: "o.png")]
        let artists = MusicBrowse.artists(more)
        #expect(artists.map(\.name) == ["Abba", "Abba", "The Beatles", "Miles"])
        let abba = artists.first { $0.libraryId == "music" && $0.artistId == "abba" }
        #expect(abba?.albumCount == 1)
        // The backdrop wins over a cover.
        #expect(abba?.artworkURL?.lastPathComponent == "abba.png")
        #expect(artists.first { $0.libraryId == "second" }?.artworkURL?.lastPathComponent == "o.png")
    }

    @Test func recentlyPlayedMapsHistoryToAlbumsOnce() {
        let recent = MusicBrowse.recentlyPlayedAlbums(history: ["4", "3", "1", "missing", "4"], tracks: Self.tracks, albums: Self.albums)
        #expect(recent.map(\.title) == ["The Middle", "Zebra"])
        #expect(MusicBrowse.recentlyPlayedAlbums(history: ["4", "1", "2"], tracks: Self.tracks, albums: Self.albums, limit: 2).count == 2)
        #expect(MusicBrowse.recentlyPlayedAlbums(history: [], tracks: Self.tracks, albums: Self.albums).isEmpty)
    }

    @Test func favoritesAreOrderedByTrackId() {
        #expect(MusicBrowse.favoriteIDs(["b", "a", "c"]) == ["a", "b", "c"])
    }

    @Test func mosaicTakesFourDistinctCovers() {
        let covered = (0..<6).map { Self.track("c\($0)", album: "A", cover: "\($0 / 2 == 0 ? "same" : "c\($0)").png") }
        #expect(MusicBrowse.covers(covered).map(\.lastPathComponent) == ["same.png", "c2.png", "c3.png", "c4.png"])
        #expect(MusicBrowse.covers([Self.track("x", album: "A")]).isEmpty)
    }

    @Test func words() {
        #expect(MusicBrowse.tracks(1) == "1 track" && MusicBrowse.tracks(0) == "0 tracks" && MusicBrowse.albums(1) == "1 album")
        let list = [Self.track("a", album: "A", seconds: 61), Self.track("b", album: "A", seconds: 3600)]
        #expect(MusicBrowse.playlistLine(tracks: list, synced: true) == "2 tracks · 1:01:01")
        #expect(MusicBrowse.playlistLine(tracks: [], synced: false) == "0 tracks · 0:00 · not synced yet")
        #expect(SoundOptions.speeds.map(MusicBrowse.speedLabel) == ["0.75×", "Normal", "1.25×", "1.5×", "2.0×"])
        #expect(Equalizer.bandCenterHz.map(MusicBrowse.bandLabel) == ["31", "62", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"])
        var sound = SoundSettings()
        #expect(MusicBrowse.equalizerSummary(sound) == "Off")
        sound.equalizerEnabled = true
        #expect(MusicBrowse.equalizerSummary(sound) == "Custom")
        sound.presetName = "Rock"
        #expect(MusicBrowse.equalizerSummary(sound) == "Rock")
    }

    @Test func layout() {
        #expect(MusicBrowse.columns(width: 393) == 2 && MusicBrowse.columns(width: 200) == 2)
        #expect(MusicBrowse.columns(width: 599) == 3 && MusicBrowse.columns(width: 820) == 4 && MusicBrowse.columns(width: 1180) == 6)
        #expect(MusicBrowse.margin(width: 599) == 16 && MusicBrowse.margin(width: 600) == 24)
        #expect(!MusicBrowse.nowPlayingIsWide(width: 640) && MusicBrowse.nowPlayingIsWide(width: 641))
        // Narrow: 74 percent of the width. Wide: 62 percent of the height. Never over 420.
        #expect(abs(MusicBrowse.artSize(width: 400, height: 800) - 296) < 0.001)
        #expect(abs(MusicBrowse.artSize(width: 900, height: 400) - 248) < 0.001)
        #expect(MusicBrowse.artSize(width: 1200, height: 1000) == 420)
        // The wide row: weights 1 and 1.1 of what the margins and the gap leave, the controls at most 520.
        let narrow = MusicBrowse.nowPlayingColumns(width: 734)
        #expect(abs(narrow.art - 300) < 0.001 && abs(narrow.controls - 330) < 0.001)
        let broad = MusicBrowse.nowPlayingColumns(width: 1364)
        #expect(abs(broad.art - 600) < 0.001 && broad.controls == 520)
        #expect(MusicBrowse.dropIndex(from: 2, offset: 130, rowHeight: 60, count: 6) == 4)
        #expect(MusicBrowse.dropIndex(from: 2, offset: -500, rowHeight: 60, count: 6) == 0)
        #expect(MusicBrowse.dropIndex(from: 2, offset: 20, rowHeight: 60, count: 6) == 2)
    }

    @Test func downloadMarks() {
        var track = Self.track("a", album: "A")
        #expect(MusicBrowse.downloadMark(track) == nil)
        track.downloadState = .downloading
        #expect(MusicBrowse.downloadMark(track) == "Downloading")
        track.downloadState = .error
        #expect(MusicBrowse.downloadMark(track) == "Download failed")
        track.files[0].isLocal = true
        #expect(MusicBrowse.downloadMark(track) == "On this device")
    }
}
