import Foundation
import Testing
@testable import CloudShelf

/// Makers of shelf items for the tests, shaped like the Android tests' helpers.
enum ShelfFixtures {
    static func file(_ id: String, _ name: String, type: String = "application/octet-stream", size: Int64 = 10, sha: String? = nil,
                     role: String = "primary", local: Bool = false) -> ShelfFile {
        ShelfFile(id: id, role: role, order: 0, name: name, mediaType: type, size: size,
                  sha256: sha ?? id.padding(toLength: 64, withPad: "0", startingAt: 0), isLocal: local)
    }

    static func book(_ id: String, title: String? = nil, addedAt: Int64? = nil, filename: String? = nil, pages: Int? = nil,
                     series: String? = nil, artwork: [String: [URL]] = [:], local: Bool = false) -> ShelfItem {
        let name = filename ?? "\(id).epub"
        return ShelfItem(id: id, libraryId: "books", kind: .book, title: title ?? "Book \(id)", sortTitle: title ?? "Book \(id)",
                         artwork: artwork, files: [file(id, name, type: name.hasSuffix(".epub") ? "application/epub+zip" : "application/octet-stream", local: local)],
                         details: .book(.init(series: series, pageCount: pages)), downloadState: local ? .cached : .remote, addedAt: addedAt)
    }

    static func comic(_ id: String, title: String? = nil, series: String? = "Series", number: Double? = nil, addedAt: Int64? = nil,
                      library: String = "comics", pages: Int? = nil, sha: String? = nil, artwork: [String: [URL]] = [:]) -> ShelfItem {
        ShelfItem(id: id, libraryId: library, kind: .comic, title: title ?? "Comic \(id)", sortTitle: title ?? "Comic \(id)", artwork: artwork,
                  files: [file(id, "\(id).cbz", type: "application/vnd.comicbook+zip", sha: sha)],
                  details: .comic(.init(series: series, number: number, pageCount: pages)), addedAt: addedAt)
    }

    static func track(_ id: String, album: String, number: Int, addedAt: Int64? = nil, disc: Int? = 1, local: Bool = false,
                      state: ShelfDownloadState? = nil, cover: URL? = nil, size: Int64 = 10) -> ShelfItem {
        ShelfItem(id: id, libraryId: "music", kind: .music, title: "Track \(id)", sortTitle: "Track \(id)",
                  artwork: cover.map { ["cover": [$0]] } ?? [:], files: [file(id, "\(id).mp3", type: "audio/mpeg", size: size, local: local)],
                  details: .music(.init(artist: "Artist", artistId: "artist", album: "Album \(album)", albumId: album, albumArtist: "Album Artist",
                                        trackNumber: number, discNumber: disc, year: 2024, date: "2024", durationSeconds: 60, codec: "mp3")),
                  downloadState: state ?? (local ? .cached : .remote), addedAt: addedAt)
    }

    static func episode(_ id: String, series: String = "show", season: Int = 1, episode: Int, cover: URL? = nil) -> ShelfItem {
        ShelfItem(id: id, libraryId: "video", kind: .anime, title: "Episode \(episode)", sortTitle: "Episode \(episode)",
                  artwork: cover.map { ["cover": [$0]] } ?? [:], files: [file(id, "\(id).mkv")],
                  details: .anime(.init(series: "The Show", seriesId: series, season: season, episode: episode, year: 2024, durationSeconds: 1440)))
    }

    static func game(_ platform: String, id: String = "game", title: String = "Game", local: Bool = false, state: ShelfDownloadState? = nil,
                     progress: Double = 0, language: String? = nil) -> ShelfItem {
        ShelfItem(id: id, libraryId: "games", kind: .game, title: title, sortTitle: title, files: [file("\(id)-file", "game.rom", local: local)],
                  details: .game(.init(platformId: platform, platformName: platform.uppercased(), launchType: "retroarch", language: language)),
                  downloadState: state ?? (local ? .cached : .remote), downloadProgress: progress)
    }

    static func notebook(binding: String = "spiral", pages: Int = 200) -> ShelfItem {
        ShelfItem(id: "note", libraryId: "notes", kind: .notebook, title: "Field Notes", sortTitle: "Field Notes", description: "Ideas",
                  details: .notebook(.init(description: "Ideas", coverColor: "#31546f", coverStyle: "linen", bindingStyle: binding,
                                           pageWidthMm: 148, pageHeightMm: 210, paperStyle: "grid", pageCount: pages)))
    }

    static func movie() -> ShelfItem {
        ShelfItem(id: "movie", libraryId: "movies", kind: .movie, title: "Movie", sortTitle: "Movie", details: .movie(.init(year: 1999)))
    }
}

@Suite struct ShelfPresentationTests {
    typealias F = ShelfFixtures

    @Test func shelfTitlesHideReleaseAndDumpTagsWithoutChangingCatalogTitles() {
        let item = F.game("nds", title: "Pocket Monsters - Black 2 (Japan) (Rev 1) (NDSi Enhanced) [b]")
        #expect(ShelfRules.shelfTitle(item) == "Pocket Monsters - Black 2")
        #expect(item.title == "Pocket Monsters - Black 2 (Japan) (Rev 1) (NDSi Enhanced) [b]")
        #expect(ShelfRules.shelfTitle("Moonlit Ring Bay: Reframed") == "Moonlit Ring Bay: Reframed")
        #expect(ShelfRules.shelfTitle("Game (usa) [!]") == "Game")
        #expect(ShelfRules.shelfTitle("Game (Revision 12) [h2] [C]") == "Game")
        // A title that is only a tag keeps it, and a tag in the middle stays.
        #expect(ShelfRules.shelfTitle("(Japan)") == "(Japan)")
        #expect(ShelfRules.shelfTitle("Game (Japan) Deluxe") == "Game (Japan) Deluxe")
        #expect(ShelfRules.shelfTitle("Game (France)") == "Game (France)")
    }

    @Test func alphabeticalSortingIgnoresALeadingThe() {
        let items = [F.comic("zoo", title: "Zoo"), F.comic("there", title: "There and Back Again"), F.comic("hobbit", title: "The Hobbit"),
                     F.comic("apple", title: "Apple")]
        #expect(ShelfRules.albumFirstItems(items).map(\.title) == ["Apple", "The Hobbit", "There and Back Again", "Zoo"])
        #expect(ShelfRules.alphabeticalTitleSortKey("  THE Hobbit") == "hobbit")
        #expect(ShelfRules.alphabeticalTitleSortKey("The ") == "the")
    }

    @Test func combinedShelfFollowsLibraryOrderAndKeepsUnknownLibraries() {
        let comic = F.comic("comic"), unlisted = F.comic("unlisted", library: "new"), book = F.book("book")
        let shelf = ShelfRules.allCollectionShelfItems(libraryIDs: ["books", "comics"], items: [comic, unlisted, book])
        #expect(shelf.map(\.id) == ["book", "comic", "unlisted"])
    }

    @Test func albumsAreOneObjectWithMergedStateAndArtwork() throws {
        let cover = URL(string: "https://example/cover.jpg")!
        let tracks = [F.track("t2", album: "x", number: 2, local: true, cover: cover, size: 30), F.track("t1", album: "x", number: 1, state: .downloading, size: 10),
                      F.track("t3", album: "y", number: 1)]
        let albums = ShelfRules.albumFirstItems(tracks)
        #expect(albums.count == 2)
        let album = try #require(albums.first)
        // The representative is the first track in order that has a cover.
        #expect(album.id == "t2")
        #expect(album.title == "Album x")
        #expect(album.summary == "Album Artist · 2 tracks")
        #expect(album.coverURL == cover)
        #expect(album.files.count == 2)
        #expect(album.downloadState == .downloading)
        #expect(album.editionIdentity == "music:x")
        #expect(ShelfRules.subtitle(album) == "Album Artist · 2 tracks")
        #expect(albums[1].summary == "Album Artist · 1 track")
        #expect(ShelfRules.kindLabel(album) == "Album")
        let allLocal = ShelfRules.albumFirstItems([F.track("a", album: "z", number: 1, local: true), F.track("b", album: "z", number: 2, local: true)])
        #expect(allLocal.first?.downloadState == .cached)
        let partly = ShelfRules.albumFirstItems([F.track("a", album: "z", number: 1, local: true), F.track("b", album: "z", number: 2)])
        #expect(partly.first?.downloadState == .stale)
    }

    @Test func seriesAreOneObjectNamedForTheSeries() throws {
        let episodes = [F.episode("e2", episode: 2), F.episode("e1", episode: 1), F.episode("s2", season: 2, episode: 1)]
        let series = try #require(ShelfRules.albumFirstItems(episodes).first)
        #expect(ShelfRules.albumFirstItems(episodes).count == 1)
        #expect(series.id == "e1")
        #expect(series.title == "The Show")
        #expect(series.summary == "2 seasons · 3 videos")
        #expect(series.files.count == 3)
        #expect(series.editionIdentity == "video:show")
        #expect(ShelfRules.kindLabel(series) == "Video series")
    }

    @Test func offlineOnlyKeepsWholeAlbumsAndMatchingQueriesOnly() {
        let tracks = [F.track("a", album: "x", number: 1, local: true), F.track("b", album: "x", number: 2), F.track("c", album: "y", number: 1, local: true)]
        #expect(ShelfRules.albumFirstItems(tracks, offlineOnly: true).map(\.editionIdentity) == ["music:y"])
        #expect(ShelfRules.albumFirstItems(tracks + [F.book("k", title: "Kites")], query: "kite").map(\.id) == ["k"])
    }

    @Test func subtitlesAndKindLabelsFollowTheKind() {
        #expect(ShelfRules.subtitle(F.notebook(pages: 2)) == "2 pages · Grid · Spiral")
        #expect(ShelfRules.kindLabel(F.notebook()) == "Notebook")
        #expect(ShelfRules.subtitle(F.comic("c", series: "Saga", number: 3)) == "Saga · Issue 3")
        #expect(ShelfRules.subtitle(F.comic("c", series: "Saga", number: 3.5)) == "Saga · Issue 3.5")
        #expect(ShelfRules.subtitle(F.game("psx")) == "PSX")
        #expect(ShelfRules.kindLabel(F.game("psx")) == "PSX")
        #expect(ShelfRules.subtitle(F.movie()) == "1999")
        #expect(ShelfRules.kindLabel(F.movie()) == "Movie")
        #expect(ShelfRules.subtitle(F.episode("e", episode: 4)) == "Season 1 · Episode 4 · 2024")
        // A blank subtitle falls back to the kind in the action row.
        #expect(ShelfRules.aboutLine(F.book("b")) == "Book")
        #expect(ShelfRules.aboutLine(F.book("b", series: "Tides")) == "Tides")
    }

    @Test func cardDescriptionJoinsWithoutRepeats() {
        #expect(ShelfRules.cardDescription(F.comic("c", title: "One", series: "Saga")) == "One, Saga, Comic")
        #expect(ShelfRules.cardDescription(F.game("psx", state: .downloading, progress: 0.426)) == "Game, PSX, Downloading 42 percent")
        #expect(ShelfRules.cardDescription(F.game("psx", state: .error)) == "Game, PSX, Download failed")
        #expect(ShelfRules.cardDescription(F.game("psx", state: .verifying)) == "Game, PSX, Verifying download")
    }

    @Test func directOpenMatchesWhatTheReadersAndPlayersTake() {
        #expect(ShelfRules.canOpen(F.comic("comic")))
        #expect(ShelfRules.canOpen(F.book("book", filename: "book.epub")))
        #expect(ShelfRules.canOpen(F.book("pdf", filename: "book.pdf")))
        #expect(!ShelfRules.canOpen(F.book("mobi", filename: "book.mobi")))
        #expect(!ShelfRules.canOpen(F.game("gba")))
        #expect(ShelfRules.canOpen(F.game("gba", local: true)))
        #expect(!ShelfRules.canOpen(F.movie()))
        #expect(ShelfRules.canOpen(F.notebook()))
        #expect(ShelfRules.canOpen(F.track("t", album: "x", number: 1)))
        // Android's own rule, without the iOS seam: any game on the device opens.
        #expect(ShelfRules.canOpen(F.game("ps2", local: true), gamesOpenHere: { _ in true }))
    }

    @Test func ps2AndGameCubeGamesHaveNothingToRunThemHere() {
        for platform in ["ps2", "gc", "GameCube"] {
            #expect(!ShelfRules.canOpen(F.game(platform, local: true)))
            #expect(!ShelfRules.canDownload(F.game(platform)))
            #expect(ShelfRules.primary(F.game(platform)) == .details)
            #expect(ShelfRules.primaryLabel(F.game(platform)) == "Details")
        }
        #expect(ShelfRules.canDownload(F.game("ps2"), gamesOpenHere: { _ in true }))
    }

    @Test func theFilledButtonFollowsDownloadStateThenOpenThenDetails() {
        let remote = F.game("gba")
        #expect(ShelfRules.primary(remote) == .download)
        #expect(ShelfRules.primaryLabel(remote) == "Download")
        #expect(ShelfRules.primarySymbol(remote) == "arrow.down.circle")
        #expect(ShelfRules.selectedActionDescription(remote) == "activate again to download")

        #expect(ShelfRules.primary(F.game("gba", state: .queued)) == .none)
        #expect(ShelfRules.primaryLabel(F.game("gba", state: .queued)) == "Waiting…")
        #expect(ShelfRules.primaryLabel(F.game("gba", state: .verifying)) == "Verifying…")
        #expect(ShelfRules.primaryLabel(F.game("gba", state: .downloading, progress: 0.379)) == "Downloading 37%")
        #expect(ShelfRules.primaryLabel(F.game("gba", state: .downloading, progress: 7)) == "Downloading 100%")
        #expect(ShelfRules.selectedActionDescription(F.game("gba", state: .downloading)) == "downloading")

        let local = F.game("gba", local: true)
        #expect(ShelfRules.primary(local) == .open)
        #expect(ShelfRules.primaryLabel(local) == "Play")
        #expect(ShelfRules.primarySymbol(local) == "play.fill")
        #expect(ShelfRules.selectedActionDescription(local) == "activate again to play")

        #expect(ShelfRules.primaryLabel(F.book("b")) == "Read")
        #expect(ShelfRules.primarySymbol(F.book("b")) == "book")
        #expect(ShelfRules.selectedActionDescription(F.comic("c")) == "activate again to read")
        #expect(ShelfRules.primaryLabel(F.notebook()) == "Open")
        #expect(ShelfRules.primarySymbol(F.notebook()) == "pencil")
        #expect(ShelfRules.primaryLabel(F.track("t", album: "x", number: 1)) == "Play")

        #expect(ShelfRules.primary(F.movie()) == .details)
        #expect(ShelfRules.primaryLabel(F.movie()) == "Details")
        #expect(ShelfRules.primarySymbol(F.movie()) == "info.circle")
        #expect(ShelfRules.selectedActionDescription(F.book("m", filename: "m.mobi")) == "activate again for details")
    }

    @Test func aSeriesIsFoundByItsContainerAndCodec() {
        var episode = F.episode("e1", episode: 1)
        episode.details = .anime(.init(series: "The Show", seriesId: "show", season: 1, episode: 1, container: "matroska", videoCodec: "hevc"))
        #expect(ShelfRules.searchableText(episode).contains("The Show season 1 episode 1 matroska hevc"))
        #expect(ShelfRules.albumFirstItems([episode], query: "HEVC").count == 1)
        #expect(ShelfRules.albumFirstItems([episode], query: "matroska").count == 1)
        #expect(ShelfRules.albumFirstItems([F.episode("e2", episode: 2)], query: "hevc").isEmpty)
    }

    /// Android starts the shelf box's own episode, which is the first with a cover.
    @Test func playOnASeriesStartsTheBoxsOwnEpisode() throws {
        let cover = URL(string: "https://shelf.example/cover.jpg")!
        let episodes = [F.episode("e1", episode: 1), F.episode("e2", episode: 2, cover: cover), F.episode("e3", episode: 3)]
        let box = try #require(ShelfRules.albumFirstItems(episodes).first)
        #expect(box.id == "e2")
        #expect(ShelfRules.seriesStart(box, episodes: episodes)?.id == "e2")
        // A box that is not among the episodes falls back to the first by season and episode.
        #expect(ShelfRules.seriesStart(F.book("b"), episodes: episodes.reversed())?.id == "e1")
        #expect(ShelfRules.seriesStart(box, episodes: []) == nil)
    }

    @Test func aCoverShowsItsBarOnlyWhileDownloadingOrVerifying() {
        #expect(ShelfRules.coverBarProgress(F.game("gba")) == nil)
        #expect(ShelfRules.coverBarProgress(F.game("gba", state: .queued, progress: 0.2)) == nil)
        #expect(ShelfRules.coverBarProgress(F.game("gba", state: .error, progress: 0.2)) == nil)
        #expect(ShelfRules.coverBarProgress(F.game("gba", local: true)) == nil)
        #expect(ShelfRules.coverBarProgress(F.game("gba", state: .downloading, progress: 0.25)) == 0.25)
        #expect(ShelfRules.coverBarProgress(F.game("gba", state: .verifying, progress: 1.4)) == 1)
        #expect(ShelfRules.coverBarProgress(F.game("gba", state: .downloading, progress: -1)) == 0)
    }

    /// Under the Offline pill Android works Recent out from the downloaded items alone.
    @Test func recentUnderOfflineCountsOnlyWhatIsHere() {
        let tracks = [F.track("t1", album: "x", number: 1, local: true), F.track("t2", album: "x", number: 2)]
        let opened: [String: Int64] = ["t1": 5, "t2": 9]
        let offline = ShelfRules.recentlyOpened(lastOpened: opened, items: tracks.filter(\.isCached))
        // The album shows for the track that is here, though the album is not complete.
        #expect(offline.map(\.id) == ["t1"])
        #expect(offline.first?.isCached == true)
        #expect(ShelfRules.recentlyOpened(lastOpened: opened, items: tracks).first?.isCached == false)
    }

    @Test func relatedItemsPreferTheSameSeriesWithoutRepeats() {
        let selected = F.comic("one", series: "Series A"), same = F.comic("two", series: "series a"), other = F.comic("three", series: "Series B")
        #expect(ShelfRules.relatedItems(selected, in: [selected, other, same, F.book("b")]).map(\.id) == ["two", "three"])
        let many = (1...20).map { F.comic("c\($0)") }
        #expect(ShelfRules.relatedItems(selected, in: many).count == 12)
    }
}

@Suite struct RecentShelfTests {
    typealias F = ShelfFixtures

    @Test func newestOpenFirstAcrossHistoryAndSessions() {
        let catalog = [F.book("a"), F.book("b"), F.book("c")]
        // History has a at 100 and b at 300. Sessions have c at 200 and a at 400.
        #expect(ShelfRules.recentlyOpened(lastOpened: ["a": 400, "b": 300, "c": 200], items: catalog).map(\.id) == ["a", "b", "c"])
    }

    @Test func itemsNoLongerInTheCatalogAreIgnored() {
        let catalog = [F.book("a")]
        #expect(ShelfRules.recentlyOpened(lastOpened: ["gone": 900, "a": 100], items: catalog).map(\.id) == ["a"])
        #expect(ShelfRules.recentlyOpened(lastOpened: [:], items: catalog).isEmpty)
        #expect(ShelfRules.recentlyOpened(lastOpened: ["a": 1], items: []).isEmpty)
    }

    @Test func tracksStandForTheirAlbumOnce() {
        let catalog = [F.track("t1", album: "album-x", number: 1), F.track("t2", album: "album-x", number: 2), F.track("t3", album: "album-y", number: 1), F.book("a")]
        let recent = ShelfRules.recentlyOpened(lastOpened: ["t2": 50, "t1": 70, "a": 60, "t3": 10], items: catalog)
        #expect(recent.map(\.editionIdentity) == ["music:album-x", "books:a", "music:album-y"])
        #expect(recent.map(\.kind) == [.music, .book, .music])
        #expect(recent.first?.title == "Album album-x")
    }

    @Test func recentIsCappedAtFiftyNewest() {
        let catalog = (1...60).map { F.book("b\($0)") }
        let opened = Dictionary(uniqueKeysWithValues: (1...60).map { ("b\($0)", Int64($0)) })
        let recent = ShelfRules.recentlyOpened(lastOpened: opened, items: catalog)
        #expect(recent.count == 50)
        #expect(recent.first?.id == "b60")
        #expect(recent.last?.id == "b11")
    }

    @Test func tiesGoBySortTitleThenID() {
        let catalog = [F.book("z", title: "Alpha"), F.book("a", title: "Beta"), F.book("b", title: "Alpha")]
        #expect(ShelfRules.recentlyOpened(lastOpened: ["z": 5, "a": 5, "b": 5], items: catalog).map(\.id) == ["b", "z", "a"])
    }

    @Test func recentlyAddedIsNewestFirstAndSkipsUnknownTimes() {
        let catalog = [F.book("a", addedAt: 100), F.book("b", addedAt: 300), F.book("c"), F.book("d", addedAt: 200)]
        #expect(ShelfRules.recentlyAdded(catalog).map(\.id) == ["b", "d", "a"])
        #expect(ShelfRules.recentlyAdded([F.book("x"), F.book("y")]).isEmpty)
    }

    @Test func recentlyAddedAlbumMovesForwardWithItsNewestTrack() {
        let catalog = [F.track("t1", album: "album-x", number: 1, addedAt: 10), F.track("t2", album: "album-x", number: 2, addedAt: 500),
                       F.track("t3", album: "album-y", number: 1, addedAt: 400), F.book("a", addedAt: 450)]
        #expect(ShelfRules.recentlyAdded(catalog).map(\.editionIdentity) == ["music:album-x", "books:a", "music:album-y"])
    }

    @Test func recentlyAddedIsCappedAtFifty() {
        let added = ShelfRules.recentlyAdded((1...60).map { F.book("b\($0)", addedAt: Int64($0)) })
        #expect(added.count == 50)
        #expect(added.first?.id == "b60")
        #expect(added.last?.id == "b11")
    }

    @Test func aComicSeriesIsOneObjectShownAsItsNewestChapter() {
        let catalog = [F.comic("c1", addedAt: 100), F.comic("c2", addedAt: 300), F.comic("c3", addedAt: 200), F.comic("solo", series: nil, addedAt: 250),
                       F.book("b", addedAt: 150)]
        #expect(ShelfRules.recentlyAdded(catalog).map(\.id) == ["c2", "solo", "b"])
    }

    @Test func recentlyAddedKeepsTheNewestOfEveryKindAfterALargeImport() {
        let oldMusic = (1...3).map { F.track("t\($0)", album: "album-\($0)", number: 1, addedAt: Int64($0)) }
        let newBooks = (1...80).map { F.book("b\($0)", addedAt: 1000 + Int64($0)) }
        let added = ShelfRules.recentlyAdded(oldMusic + newBooks)
        #expect(added.count == 50)
        #expect(added.suffix(3).map(\.editionIdentity) == ["music:album-3", "music:album-2", "music:album-1"])
        #expect(added.first?.id == "b80")
        #expect(added.dropLast(3).map(\.id) == (34...80).reversed().map { "b\($0)" })
    }
}

@Suite struct ShelfTapRuleTests {
    typealias F = ShelfFixtures
    let one = ShelfFixtures.comic("comic-1"), two = ShelfFixtures.comic("comic-2"), three = ShelfFixtures.comic("comic-3")

    @Test func theFirstTapSelectsAndASecondTapOnTheSelectedItemStartsIt() {
        var taps = ShelfTaps()
        taps.down(x: 10, y: 10, time: 1000)
        #expect(taps.tap(one, selected: false, now: 1000) == .select(one))
        // Well after the double-tap time.
        taps.down(x: 10, y: 10, time: 2000)
        #expect(taps.tap(one, selected: true, now: 2000) == .start(one))
    }

    @Test func aDoubleTapSelectsAndStartsOnceEvenOnANeighbour() {
        var taps = ShelfTaps()
        taps.down(x: 100, y: 50, time: 1000)
        #expect(taps.tap(two, selected: false, now: 1000) == .select(two))
        // The shelf moved the item, so the second tap lands on a neighbour close by.
        taps.down(x: 120, y: 52, time: 1180)
        #expect(taps.pendingSecondHalf)
        #expect(taps.tap(three, selected: false, now: 1180) == .start(two))
        // A third tap in the same window does not start it again.
        taps.down(x: 120, y: 52, time: 1330)
        #expect(taps.tap(two, selected: true, now: 1330) == .ignored)
    }

    @Test func aSecondTapTooLateOrTooFarSelectsTheOtherItem() {
        var taps = ShelfTaps()
        taps.down(x: 100, y: 50, time: 1000)
        _ = taps.tap(one, selected: false, now: 1000)
        taps.down(x: 100, y: 50, time: 1301)
        #expect(!taps.pendingSecondHalf)
        #expect(taps.tap(two, selected: false, now: 1301) == .select(two))

        var far = ShelfTaps()
        far.down(x: 100, y: 50, time: 1000)
        _ = far.tap(one, selected: false, now: 1000)
        far.down(x: 100 + 65, y: 50, time: 1100)
        #expect(far.tap(two, selected: false, now: 1100) == .select(two))
        // Exactly at the limits it still counts: 300 ms and 64 points.
        var edge = ShelfTaps()
        edge.down(x: 0, y: 0, time: 500)
        _ = edge.tap(one, selected: false, now: 500)
        edge.down(x: 64, y: 0, time: 800)
        #expect(edge.tap(two, selected: false, now: 800) == .start(one))
    }

    @Test func aDoubleTapOnTheSelectedItemStartsItOnlyOnce() {
        var taps = ShelfTaps()
        taps.down(x: 5, y: 5, time: 1000)
        _ = taps.tap(one, selected: false, now: 1000)
        taps.down(x: 5, y: 5, time: 2000)
        #expect(taps.tap(one, selected: true, now: 2000) == .start(one))
        taps.down(x: 5, y: 5, time: 2150)
        #expect(taps.tap(one, selected: true, now: 2150) == .ignored)
        taps.down(x: 5, y: 5, time: 2450)
        #expect(taps.tap(one, selected: true, now: 2450) == .start(one))
    }

    @Test func theDockStartsTheSelectedItemOnASecondHalf() {
        var taps = ShelfTaps()
        #expect(taps.startSelected(now: 10) == .ignored)
        taps.down(x: 5, y: 700, time: 1000)
        _ = taps.tap(one, selected: false, now: 1000)
        taps.down(x: 8, y: 705, time: 1200)
        #expect(taps.pendingSecondHalf)
        #expect(taps.startSelected(now: 1200) == .start(one))
    }

    @Test func aSelectionOnOneShelfIsNotTheSameItemOnAnother() {
        let selection = ShelfSelectionState()
        #expect(selection.isEmpty)
        #expect(selection.tap("recent", one, now: 1000) == nil)
        #expect(selection.isSelected("recent", one))
        #expect(!selection.isSelected("library-comics", one))
        #expect(selection.selected(in: "library-comics") == "")
        // The same item on its library shelf is a new selection, not a start.
        selection.taps.down(x: 0, y: 0, time: 5000)
        #expect(selection.tap("library-comics", one, now: 5000) == nil)
        selection.taps.down(x: 0, y: 0, time: 9000)
        #expect(selection.tap("library-comics", one, now: 9000) == one)
        selection.clear()
        #expect(selection.isEmpty)
    }
}

@Suite struct SpineDragAndLayoutTests {
    @Test func aDragMovesOneEditionPerThirtyPoints() {
        var drag = SpineCursorDrag(selected: 2)
        #expect(drag.drag(by: -29, count: 10).isEmpty)
        // Left selects the next edition.
        #expect(drag.drag(by: -1, count: 10) == [3])
        #expect(drag.drag(by: -65, count: 10) == [4, 5])
        // Right goes back. The 5 points left over from before count.
        #expect(drag.drag(by: 35, count: 10) == [4])
        #expect(drag.drag(by: 90, count: 10) == [3, 2, 1])
    }

    @Test func aDragStopsAtBothEndsAndAFastSwipeHasNoInertia() {
        var drag = SpineCursorDrag(selected: 8)
        #expect(drag.drag(by: -200, count: 10) == [9, 9, 9, 9, 9, 9])
        var back = SpineCursorDrag(selected: 1)
        #expect(back.drag(by: 95, count: 10) == [0, 0, 0])
        var none = SpineCursorDrag(selected: -1)
        #expect(none.drag(by: -30, count: 4) == [0])
        var empty = SpineCursorDrag(selected: 0)
        #expect(empty.drag(by: -300, count: 0).isEmpty)
    }

    @Test func mainShelfScaleFollowsTheWindow() {
        // A phone upright: compact, and the tallest object fits.
        #expect(SpineLayout.mainShelfScale(width: 402, height: 800, tallestMm: 210) == 1.32)
        // A tablet: 1.62 when there is room.
        #expect(SpineLayout.mainShelfScale(width: 1180, height: 760, tallestMm: 210) == 1.62)
        #expect(abs(SpineLayout.mainShelfScale(width: 820, height: 560, tallestMm: 210) - 298.0 / 210) < 1e-9)
        // A phone on its side is short: 192 points are kept, and the scale may go down to 0.4.
        #expect(abs(SpineLayout.mainShelfScale(width: 874, height: 360, tallestMm: 210) - 168.0 / 210) < 1e-9)
        #expect(SpineLayout.mainShelfScale(width: 874, height: 200, tallestMm: 210) == 0.4)
        // Never under 0.64 on a window that is not short.
        #expect(SpineLayout.mainShelfScale(width: 402, height: 480, tallestMm: 400) == 0.64)
        #expect(SpineLayout.isCompact(width: 599.9) && !SpineLayout.isCompact(width: 600))
        #expect(SpineLayout.isShort(height: 479) && !SpineLayout.isShort(height: 480))
        #expect(SpineLayout.margin(width: 402) == 14 && SpineLayout.margin(width: 700) == 28)
        #expect(SpineLayout.stageHeight(tallestMm: 210, scale: 1.32) == 210 * 1.32 + 24)
    }

    @Test func objectSizesComeFromThePackageWithNoMinimumWidth() {
        let ps2 = SpineLayout.ObjectSize(PackageSpecs.spec(for: ShelfFixtures.game("ps2")), scale: 122.0 / 190)
        #expect(abs(ps2.spine - 9.03) < 0.01)
        #expect(abs(ps2.height - 122) < 1e-9)
        #expect(abs(ps2.cover - 122 * 0.711) < 1e-9)
        let gbc = SpineLayout.ObjectSize(PackageSpecs.spec(for: ShelfFixtures.game("gbc")), scale: 122.0 / 125)
        #expect(abs(gbc.spine - 21.96) < 0.01)
    }

    @Test func theSelectedSlotWidensAndSitsInTheCentre() {
        let sizes = (0..<40).map { _ in SpineLayout.ObjectSize(height: 200, spine: 20, cover: 140) }
        let row = SpineLayout.row(sizes, selected: 20, viewport: 400, margin: 14)
        #expect(abs(row.widths[20] - 154) < 1e-9)
        #expect(row.widths[19] == 20)
        // Two points between neighbours.
        #expect(row.origins[1] - row.origins[0] == 22)
        let centre = row.origins[20] + row.widths[20] / 2 - row.scroll
        #expect(abs(centre - 200) < 1e-9)
        // The first and the last can sit in the centre too.
        let first = SpineLayout.row(sizes, selected: 0, viewport: 400, margin: 14)
        #expect(first.scroll == 0)
        #expect(abs(first.origins[0] + first.widths[0] / 2 - 200) < 1e-9)
        let last = SpineLayout.row(sizes, selected: 39, viewport: 400, margin: 14)
        #expect(abs(last.origins[39] + last.widths[39] / 2 - last.scroll - 200) < 1e-9)
        #expect(abs(last.scroll - (last.contentWidth - 400)) < 1e-9)
        // A cover wider than the window starts at the margin.
        let wide = SpineLayout.row([SpineLayout.ObjectSize(height: 200, spine: 20, cover: 500)], selected: 0, viewport: 400, margin: 14)
        #expect(wide.origins[0] == 14)
        #expect(SpineLayout.row([], selected: nil, viewport: 400, margin: 14) == SpineLayout.Row())
    }

    /// Android glides the selected object to the middle in 90 ms. The row shifts by how far its
    /// centre has to go.
    @Test func theGlideCoversTheSelectedSlotsWayToTheCentre() {
        let size = SpineLayout.ObjectSize(height: 200, spine: 20, cover: 140)
        let sizes = Array(repeating: size, count: 30)
        let old = SpineLayout.row(sizes, selected: 10, viewport: 400, margin: 14, selectedScale: 1)
        let new = SpineLayout.row(sizes, selected: 13, viewport: 400, margin: 14, selectedScale: 1)
        // Slot 13 stood three slots right of the centre as a spine, and ends in the centre as a cover.
        let before = old.origins[13] + old.widths[13] / 2 - old.scroll
        #expect(abs(SpineLayout.glideDistance(from: old, to: new, selected: 13) - (200 - before)) < 0.001)
        #expect(SpineLayout.glideDistance(from: old, to: new, selected: 13) < 0)
        #expect(SpineLayout.glideDistance(from: new, to: new, selected: 13) == 0)
        // Rows that do not hold the same slots are not compared.
        let shorter = SpineLayout.row(Array(sizes.prefix(20)), selected: 13, viewport: 400, margin: 14, selectedScale: 1)
        #expect(SpineLayout.glideDistance(from: old, to: shorter, selected: 13) == 0)
        #expect(SpineLayout.glideDistance(from: old, to: new, selected: 40) == 0)
        #expect(SpineMotion.glideSeconds == 0.09)
    }

    @Test func onlySlotsNearTheWindowAreDrawn() {
        let sizes = (0..<1000).map { _ in SpineLayout.ObjectSize(height: 200, spine: 20, cover: 140) }
        let row = SpineLayout.row(sizes, selected: 500, viewport: 400, margin: 14)
        let visible = row.visible(viewport: 400, overscan: 400)
        #expect(visible.contains(500))
        #expect(visible.count < 70)
        for index in visible {
            #expect(row.origins[index] + row.widths[index] >= row.scroll - 400)
            #expect(row.origins[index] <= row.scroll + 800)
        }
        #expect(!visible.contains(visible.lowerBound - 1) && row.origins[visible.lowerBound - 1] + 20 < row.scroll - 400)
    }

    @Test func theCollectionMenuListsOnlyWhatHoldsSomething() {
        let libraries = [Library(id: "books", name: "Books", type: .book), Library(id: "comics", name: "Comics", type: .comic),
                         Library(id: "games", name: "Games", type: .game)]
        let shelf = [ShelfFixtures.book("b"), ShelfFixtures.comic("c1"), ShelfFixtures.comic("c2")]
        let all = ShelfCollection.list(libraries: libraries, shelfItems: shelf, recent: [shelf[0]], recentlyAdded: [])
        #expect(all.map(\.id) == ["@recent", "books", "comics"])
        #expect(all.map(\.name) == ["Recent", "Books", "Comics"])
        #expect(all.map(\.items.count) == [1, 1, 2])
        let added = ShelfCollection.list(libraries: libraries, shelfItems: shelf, recent: [], recentlyAdded: shelf)
        #expect(added.first?.id == "@recently-added" && added.first?.name == "Recently Added")
    }
}

@Suite struct DownloadEstimateTests {
    @Test func formatsTransferSpeedAndShortTimeLeft() {
        #expect(ShelfDownloadEstimate(bytesPerSecond: 1_700_000, secondsRemaining: 501).text == "1.7 MB/s · 9 min left")
    }

    @Test func formatsLongTimeLeft() {
        #expect(ShelfDownloadEstimate(bytesPerSecond: 850_000, secondsRemaining: 3661).text == "850 KB/s · 1 hr 2 min left")
        #expect(ShelfDownloadEstimate(bytesPerSecond: 850_000, secondsRemaining: 7200).text == "850 KB/s · 2 hr left")
        #expect(ShelfDownloadEstimate(bytesPerSecond: 200, secondsRemaining: 0).text == "1 KB/s · 1 sec left")
        #expect(ShelfDownloadEstimate(bytesPerSecond: 999_999, secondsRemaining: 59).text == "999 KB/s · 59 sec left")
    }

    @Test func aSampleNeedsTimeAndMoreBytesAndSpeedIsSmoothed() {
        var estimator = ShelfDownloadEstimator()
        estimator.sample(state: .downloading, progress: 0, totalBytes: 10_000_000, now: 1000)
        #expect(estimator.estimate == nil)
        // Too soon.
        estimator.sample(state: .downloading, progress: 0.05, totalBytes: 10_000_000, now: 1500)
        #expect(estimator.estimate == nil)
        estimator.sample(state: .downloading, progress: 0.1, totalBytes: 10_000_000, now: 2000)
        #expect(estimator.estimate == ShelfDownloadEstimate(bytesPerSecond: 1_000_000, secondsRemaining: 9))
        // 2 MB in the next second: three quarters old speed, one quarter new.
        estimator.sample(state: .downloading, progress: 0.3, totalBytes: 10_000_000, now: 3000)
        #expect(estimator.estimate == ShelfDownloadEstimate(bytesPerSecond: 1_250_000, secondsRemaining: 6))
        // Progress going back starts over, and any other state clears it.
        estimator.sample(state: .downloading, progress: 0.1, totalBytes: 10_000_000, now: 4000)
        #expect(estimator.estimate == nil)
        estimator.sample(state: .downloading, progress: 0.5, totalBytes: 10_000_000, now: 5000)
        #expect(estimator.estimate != nil)
        estimator.sample(state: .verifying, progress: 1, totalBytes: 10_000_000, now: 6000)
        #expect(estimator.estimate == nil)
    }
}
