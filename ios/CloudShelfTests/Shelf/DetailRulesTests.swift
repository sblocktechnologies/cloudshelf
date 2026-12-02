import Foundation
import Testing
@testable import CloudShelf

@Suite struct PackageSpecTests {
    typealias F = ShelfFixtures

    private func ratio(_ item: ShelfItem) -> Double { PackageSpecs.spec(for: item).faceRatio }
    private func depthRatio(_ item: ShelfItem) -> Double { PackageSpecs.spec(for: item).depthRatio }
    private func near(_ a: Double, _ b: Double, _ tolerance: Double = 0.001) -> Bool { abs(a - b) <= tolerance }

    @Test func gamePackageRatiosFollowThePlatform() {
        #expect(near(ratio(F.game("gba")), 1.59))
        #expect(near(ratio(F.game("nds")), 1.09))
        #expect(near(ratio(F.game("gbc", language: "ja")), 0.79))
        // Language is not region evidence.
        #expect(near(ratio(F.game("gbc", language: "en")), 0.79))
        #expect(near(ratio(F.game("psx")), 1.13))
        #expect(near(ratio(F.game("PS2")), 0.711))
        #expect(near(ratio(F.game("snes")), 1.38))
        #expect(near(ratio(F.game("sfc")), 105.0 / 190))
        #expect(near(ratio(F.game("wii")), 0.72))
    }

    @Test func gameBoxesUsePlatformSpecificDepth() {
        #expect(near(depthRatio(F.game("gba")), 0.23))
        #expect(near(depthRatio(F.game("nds")), 0.115))
        #expect(near(depthRatio(F.game("gbc")), 0.18))
        #expect(near(depthRatio(F.game("psx")), 0.078))
        #expect(near(depthRatio(F.game("ps2")), 0.074))
        #expect(near(depthRatio(F.game("snes")), 0.255))
        #expect(near(depthRatio(F.game("sfc")), 28.0 / 190))
    }

    @Test func gamePlatformsResolveToTheirConstruction() {
        let kinds: [(String, PhysicalPackageKind)] = [("ps2", .ps2KeepCase), ("psx", .ps1JewelCase), ("gba", .gbaCarton), ("nds", .ndsKeepCase),
                                                      ("gb", .gbCarton), ("gbc", .gbcCarton), ("snes", .snesCarton), ("sfc", .sfcCarton),
                                                      ("n64", .gameKeepCase)]
        for (platform, kind) in kinds { #expect(PackageSpecs.spec(for: F.game(platform)).kind == kind) }
    }

    @Test func bookPageCountSetsThicknessOnlyWithoutSpineArtwork() {
        func depth(_ pages: Int?, spine: Bool = false) -> Double {
            PackageSpecs.spec(for: F.book("b", pages: pages, artwork: spine ? ["spine": [URL(string: "https://example/spine")!]] : [:])).record.depthMm
        }
        #expect(near(depth(nil), 19.95))
        #expect(near(depth(300), 20.4))
        #expect(near(depth(1844), 61))
        #expect(near(depth(10), 5.784))
        #expect(near(depth(1844, spine: true), 19.95))
    }

    @Test func comicPageCountDefinesThicknessEvenWithSpineArtwork() {
        let item = F.comic("c", pages: 234, artwork: ["spine": [URL(string: "https://example/spine")!]])
        #expect(near(depthRatio(item), 0.0807))
    }

    @Test func notebookPackageUsesItsPageSizeBindingAndPageCount() {
        let spiral = PackageSpecs.spec(for: F.notebook(binding: "spiral"))
        #expect(spiral.kind == .notebookSpiral)
        #expect(near(spiral.faceRatio, 148.0 / 210))
        #expect(near(spiral.depthRatio, 0.0975))
        #expect(spiral.coverColor == "#31546f")
        #expect(spiral.record.front == PackagePanel(left: 0.07, top: 0.012, right: 0.988, bottom: 0.988))
        #expect(spiral.record.presentation == .notebook)
        #expect(PackageSpecs.spec(for: F.notebook(binding: "casebound")).kind == .notebookBound)
    }

    @Test func otherKindsUseTheirEstimates() {
        let album = PackageSpecs.spec(for: F.track("t", album: "x", number: 1))
        #expect(album.kind == .cdJewelCase)
        #expect(near(album.record.heightMm, 125) && near(album.faceRatio, 1.136) && near(album.record.depthMm, 10.4))
        #expect(album.record.front == PackagePanel(left: 0.145, top: 0.02, right: 0.99, bottom: 0.98))
        let series = PackageSpecs.spec(for: F.episode("e", episode: 1))
        #expect(series.kind == .movieKeepCase && near(series.record.depthMm, 17.1) && near(series.faceRatio, 0.675))
        let movie = PackageSpecs.spec(for: F.movie())
        #expect(movie.kind == .movieKeepCase && near(movie.record.depthMm, 13.3))
        let unknown = PackageSpecs.spec(for: ShelfItem(id: "u", libraryId: "x", kind: .unknown, title: "U", sortTitle: "U"))
        #expect(unknown.kind == .collectionSleeve && unknown.record.presentation == .unverified)
        #expect(unknown.record.front == PackagePanel(left: 0.03, top: 0.03, right: 0.97, bottom: 0.75))
        #expect(unknown.record.provenance == .estimated)
    }

    @Test func aKnownEditionNeedsBothItsIdentityAndItsFileHash() {
        let hash = "686676e50cc0174d348120b7f8c94509c44894a1918e849775891596a8914684"
        let known = F.comic("294bd5524371e4c45e340283", title: "Renamed", sha: hash)
        #expect(near(ratio(known), 0.69))
        #expect(near(SpineLayout.ObjectSize(PackageSpecs.spec(for: known), scale: 122.0 / 210).spine, 10.37, 0.01))
        // A replaced file does not inherit the evidence, and a title never matches.
        #expect(near(ratio(F.comic("294bd5524371e4c45e340283", title: "Renamed")), 0.66))
        #expect(near(ratio(F.comic("jp", title: "ドラゴンボール 完全版 1", sha: hash)), 0.66))
    }

    @Test func theJapaneseHeartGoldUsesItsOuterCarton() {
        var heartGold = F.game("nds", id: "45f35e82758bbd520fa69fc6", title: "Renamed edition")
        heartGold.files = [F.file("file", "", sha: "e912cb9bcd2a5f122deb1a660af15e4383d249d0a88ba8ed61f670832081d43a")]
        let spec = PackageSpecs.spec(for: heartGold)
        #expect(spec.kind == .ndsPokewalkerCarton)
        #expect(spec.kind.isCarton)
        #expect(near(spec.faceRatio, 1.09))
        #expect(near(spec.depthRatio, 171.0 / 640))
        #expect(spec.record.region == "JP")
        #expect(PackageSpecs.spec(for: F.game("nds")).kind == .ndsKeepCase)
    }

    @Test func aServerRecordIsUsedOnlyForItsOwnEditionAndByProvenance() {
        var item = F.game("gba", id: "g")
        func server(_ identity: String, _ provenance: PackageProvenance) -> PackageRecord {
            PackageRecord(editionIdentity: identity, format: "GBC_CARTON", widthMm: 100, heightMm: 100, depthMm: 20, material: .carton,
                          provenance: provenance, source: "Catalog package sidecar")
        }
        item.packageRecord = server("games:g", .estimated)
        #expect(PackageSpecs.spec(for: item).kind == .gbcCarton)
        #expect(near(PackageSpecs.spec(for: item).faceRatio, 1))
        // A record for another edition is ignored.
        item.packageRecord = server("games:other", .verifiedEdition)
        #expect(PackageSpecs.spec(for: item).kind == .gbaCarton)
        // A record with a size that is not above zero is ignored.
        var broken = server("games:g", .estimated)
        broken.depthMm = 0
        item.packageRecord = broken
        #expect(PackageSpecs.spec(for: item).kind == .gbaCarton)

        // The local registry wins only with the stronger provenance. The server wins a tie.
        var album = F.track("t", album: "8e46c05f0cc7bb944cd48657", number: 1)
        album.packageRecord = PackageRecord(editionIdentity: "music:8e46c05f0cc7bb944cd48657", format: "COLLECTION_SLEEVE", widthMm: 125,
                                            heightMm: 125, depthMm: 5, material: .collection, provenance: .estimated, source: "Server")
        #expect(PackageSpecs.spec(for: album).kind == .cdJewelCase)
        #expect(PackageSpecs.spec(for: album).record.provenance == .verifiedFormat)
        album.packageRecord?.provenance = .verifiedFormat
        #expect(PackageSpecs.spec(for: album).kind == .collectionSleeve)
    }

    @Test func materialChangesTheConstructionNotTheSize() {
        func spec(_ format: PhysicalPackageKind, _ material: PackageMaterial) -> PhysicalPackageSpec {
            PhysicalPackageSpec(formatKind: format, record: PackageRecord(editionIdentity: "x:y", format: format.rawValue, widthMm: 100, heightMm: 150,
                                                                           depthMm: 10, material: material, provenance: .estimated, source: "test"))
        }
        #expect(spec(.gameKeepCase, .paper).kind == .boundBook)
        #expect(spec(.comicBook, .paper).kind == .comicBook)
        #expect(spec(.gameKeepCase, .carton).kind == .gbaCarton)
        #expect(spec(.snesCarton, .carton).kind == .snesCarton)
        #expect(spec(.gameKeepCase, .clearPlastic).kind == .cdJewelCase)
        #expect(spec(.ps1JewelCase, .clearPlastic).kind == .ps1JewelCase)
        #expect(spec(.boundBook, .collection).kind == .collectionSleeve)
        #expect(spec(.boundBook, .plastic).kind == .generic)
        #expect(spec(.ps2KeepCase, .plastic).kind == .ps2KeepCase)
        #expect(near(spec(.gameKeepCase, .paper).faceRatio, 100.0 / 150))
    }

    @Test func artPlacementFitsOrCropsWithOneScale() {
        // A source wider than the target is letterboxed when fitted and trimmed at the sides when cropped.
        #expect(PackageArtPlacement.fittedPanel(sourceRatio: 2, targetRatio: 1) == PackagePanel(left: 0, top: 0.25, right: 1, bottom: 0.75))
        #expect(PackageArtPlacement.croppedSource(sourceRatio: 2, targetRatio: 1) == PackagePanel(left: 0.25, top: 0, right: 0.75, bottom: 1))
        #expect(PackageArtPlacement.fittedPanel(sourceRatio: 0.5, targetRatio: 1) == PackagePanel(left: 0.25, top: 0, right: 0.75, bottom: 1))
        #expect(PackageArtPlacement.croppedSource(sourceRatio: 0.5, targetRatio: 1) == PackagePanel(left: 0, top: 0.25, right: 1, bottom: 0.75))
        #expect(!PackageArtPlacement.geometryConflict(sourceRatio: 1.01, targetRatio: 1))
        #expect(PackageArtPlacement.geometryConflict(sourceRatio: 1.03, targetRatio: 1))
    }

    @Test func artworkRolesMapToTheFacesAndSpinesGetASecondText() {
        func url(_ name: String) -> URL { URL(string: "https://example/\(name)")! }
        var item = F.game("ps2")
        item.artwork = ["cover": [url("front")], "spine": [url("spine")], "boxBack": [url("box")], "backCover": [url("bc")]]
        #expect(PackageArtwork.urls(item) == PackageArtwork.URLs(front: url("front"), spine: url("spine"), back: url("box")))
        item.artwork["back"] = [url("back")]
        #expect(PackageArtwork.urls(item).back == url("back"))
        #expect(PackageArtwork.spineSecondaryText(item) == nil)
        #expect(PackageArtwork.spineSecondaryText(F.track("t", album: "x", number: 1)) == "Album Artist")
        var comic = F.comic("c", number: 4)
        #expect(PackageArtwork.spineSecondaryText(comic) == "No. 4")
        comic.details = .comic(.init(series: "S", number: 4, volume: 2, publisher: "Shueisha"))
        #expect(PackageArtwork.spineSecondaryText(comic) == "Shueisha · Vol. 2")
        #expect(PackageArtwork.spineSecondaryText(F.episode("e", season: 2, episode: 1)) == "2024 · Season 2")
        #expect(PackageArtwork.spineSecondaryText(F.movie()) == "1999")
        #expect(PackageArtwork.spineSecondaryText(F.notebook()) == nil)
        #expect(GameSpineSystem(platformId: "DS") == .nintendoDS && GameSpineSystem(platformId: "ps1") == .playStation)
        #expect(GameSpineSystem(platformId: "wii") == nil)
        #expect(PackageArtwork.content(F.game("gamecube")).spineBrand == GameSpineBrand(system: .gamecube, region: nil))
    }

    @Test func theCoverColourComesFromProminentArtwork() throws {
        let white: UInt32 = 0xFFFF_FFFF, deepRed: UInt32 = 0xFF9A_2418
        let result = try #require(PackageArtwork.representativeColor(pixels: (0..<80).map { $0 < 52 ? deepRed : white }))
        let red = Double(result >> 16 & 0xff), green = Double(result >> 8 & 0xff), blue = Double(result & 0xff)
        #expect(red > green * 2 && red > blue * 2)
        // The strongest channel is held between 0.32 and 0.78.
        #expect(red / 255 >= 0.32 && red / 255 <= 0.78 + 0.01)
        #expect(PackageArtwork.representativeColor(pixels: []) == nil)
        // Nearly black, nearly white and see-through pixels are skipped.
        #expect(PackageArtwork.representativeColor(pixels: [0xFF00_0000, 0xFFFF_FFFF, 0x109A_2418]) == nil)
    }
}

@Suite struct DetailRulesTests {
    typealias F = ShelfFixtures

    @Test func summaryPrefersTheLongTextAndDoesNotRepeatTheShortOne() {
        #expect(DetailRules.summary(summary: nil, description: " ") == nil)
        #expect(DetailRules.summary(summary: "Short.", description: nil) == "Short.")
        #expect(DetailRules.summary(summary: "Short.", description: "Short. Then the rest.") == "Short. Then the rest.")
        #expect(DetailRules.summary(summary: "A puzzle game.", description: "The North American edition.") == "A puzzle game.\nThe North American edition.")
        #expect(DetailRules.summary(summary: "A puzzle game…  ", description: "It is a puzzle game, and more.") == "A puzzle game…\nIt is a puzzle game, and more.")
    }

    @Test func publisherMarkupBecomesPlainText() {
        #expect(DetailRules.plainText("Plain & simple") == "Plain & simple")
        #expect(DetailRules.plainText("<p>One &amp; two</p><p>Three&nbsp;four</p>") == "One & two\n\nThree four")
        #expect(DetailRules.plainText("Line<br>break &#8212; dash &#x2014;") == "Line\nbreak \u{2014} dash \u{2014}")
        #expect(DetailRules.plainText("<b>Bold</b> and <i>italic</i>") == "Bold and italic")
        #expect(DetailRules.plainText("<p>A</p>\n\n\n<p>B</p><p></p><p>C</p>") == "A\n\nB\n\nC")
    }

    /// Android's `Html.fromHtml` decodes every named entity, not a short list of them.
    @Test func everyNamedEntityIsDecoded() {
        #expect(DetailRules.plainText("Garc&iacute;a M&aacute;rquez &amp; Borges, Le&oacute;n") == "Garc\u{ed}a M\u{e1}rquez & Borges, Le\u{f3}n")
        #expect(DetailRules.plainText("&laquo;&Eacute;t&eacute;&raquo; &yuml; &Omega;&sigmaf;&omega; &euro;5 &frac12; &times; &deg;") == "\u{ab}\u{c9}t\u{e9}\u{bb} \u{ff} \u{3a9}\u{3c2}\u{3c9} \u{20ac}5 \u{bd} \u{d7} \u{b0}")
        #expect(DetailRules.plainText("&Sigma;&Rho;&nbsp;&mdash; &hearts;") == "\u{3a3}\u{3a1} \u{2014} \u{2665}")
        // A name that is not an entity stays as written.
        #expect(DetailRules.plainText("AT&T; R&D <b>now</b>") == "AT&T; R&D now")
    }

    /// `epubActions` and `pageDocumentActions` on Android, and a book that is neither.
    @Test func documentActionsFollowTheFileNotTheKind() {
        typealias Offered = DetailRules.DocumentActions
        var epub = F.book("e", filename: "e.epub")
        #expect(DetailRules.documentActions(epub) == Offered(primary: "Read", download: "Download", remove: false, showsStatus: true))
        epub.files.append(F.file("n", "n.m4b", role: "narration"))
        #expect(DetailRules.documentActions(epub).primary == "Read or listen")
        // The book is here and its narration is not: it can be finished and removed.
        epub.files[0].isLocal = true
        #expect(!DetailRules.bookComplete(epub))
        #expect(DetailRules.documentActions(epub) == Offered(primary: "Read or listen", download: "Finish download", remove: true, showsStatus: true))
        #expect(DetailRules.facts(epub).last == DetailFact("Stored", "Partly on this device"))
        epub.downloadState = .error
        #expect(DetailRules.documentActions(epub).download == "Retry download")
        epub.downloadState = .downloading
        #expect(DetailRules.documentActions(epub) == Offered(primary: "Read or listen", download: nil, remove: false, showsStatus: true))
        epub.downloadState = .cached
        epub.files[1].isLocal = true
        #expect(DetailRules.bookComplete(epub))
        #expect(DetailRules.documentActions(epub) == Offered(primary: "Read or listen", download: nil, remove: true, showsStatus: true))

        // A PDF always says Read, and needs only its own file, even after an error.
        var pdf = F.book("p", filename: "p.pdf")
        pdf.files.append(F.file("n", "n.m4b", role: "narration"))
        #expect(DetailRules.documentActions(pdf) == Offered(primary: "Read", download: "Download", remove: false, showsStatus: true))
        pdf.downloadState = .error
        #expect(DetailRules.documentActions(pdf).download == "Retry download")
        pdf.files[0].isLocal = true
        #expect(DetailRules.documentActions(pdf) == Offered(primary: "Read", download: nil, remove: true, showsStatus: true))
        #expect(DetailRules.documentActions(F.comic("c")) == Offered(primary: "Read", download: "Download", remove: false, showsStatus: true))

        // Neither an EPUB nor a PDF: nothing to read, download or remove, and no status line.
        var other = F.book("m", filename: "m.mobi", pages: 40)
        other.files[0].isLocal = true
        other.downloadState = .error
        #expect(DetailRules.documentActions(other) == Offered())
        #expect(DetailRules.facts(other).first == DetailFact("Pages", "40"))
    }

    @Test func albumAndSeriesEdgeCasesFollowAndroid() throws {
        // A blank album artist falls back to the artist, and only a four-digit start of the date is a year.
        var track = F.track("t", album: "x", number: 1)
        track.details = .music(.init(artist: "Solo", album: "Album x", albumId: "x", albumArtist: " ", year: nil, date: "Spring 1999", durationSeconds: 119))
        #expect(DetailRules.byline(track) == "Solo · 1 track")
        #expect(DetailRules.facts(track).map(\.value) == ["Solo", "Spring 1999", "1", "1 min", "10 B"])
        track.details = .music(.init(artist: "Solo", album: "Album x", albumId: "x", year: 1999, durationSeconds: 3599))
        // No date, no Released row. Minutes and seconds are cut, not rounded.
        #expect(DetailRules.facts(track).map(\.label) == ["Artist", "Tracks", "Length", "Size"])
        #expect(DetailRules.length(seconds: 3599) == "59 min")
        #expect(DetailRules.trackTime(185.9) == "3:05")

        // A series shows its own episode's year and language tags, as stored.
        var first = F.episode("e1", episode: 1)
        first.details = .anime(.init(series: "The Show", seriesId: "show", season: 1, episode: 1, year: 2020, audioLanguages: ["ja", "en"], subtitleLanguages: ["en"]))
        var second = F.episode("e2", episode: 2)
        second.details = .anime(.init(series: "The Show", seriesId: "show", season: 1, episode: 2, year: 2019, audioLanguages: ["fr"]))
        #expect(DetailRules.byline(first, members: [first, second]) == "2020 · 2 episodes")
        #expect(DetailRules.facts(first, members: [first, second]) == [DetailFact("Year", "2020"), DetailFact("Seasons", "1"), DetailFact("Episodes", "2"),
                                                                       DetailFact("Audio", "ja, en"), DetailFact("Subtitles", "en")])
    }

    @Test func aGameWithNothingToPlayItHereNamesNoEmulator() {
        var game = F.game("ps2")
        game.details = .game(.init(platformId: "ps2", platformName: "PlayStation 2", launchType: "play"))
        #expect(DetailRules.facts(game).map(\.label) == ["Platform", "Size"])
        #expect(DetailRules.facts(F.game("gba")).contains(DetailFact("Plays in", "RetroArch")))
    }

    @Test func factsDropSubjectChainsAndNameLanguages() {
        #expect(DetailRules.displayGenres(["Science fiction", "Horror tales", "Monsters--Fiction", "Science fiction"]) == "Science fiction, Horror tales")
        #expect(DetailRules.displayGenres(["Scientists--Fiction", " "]) == nil)
        #expect(DetailRules.displayGenres(["a", "b", "c", "d", "e"]) == "a, b, c, d")
        #expect(DetailRules.languageDisplayName("fr") == "French")
        #expect(DetailRules.languageDisplayName("ja") == "日本語")
        #expect(DetailRules.languageDisplayName("en-US") == "English")
        #expect(DetailRules.formatBytes(16_777_216) == "16.0 MB")
        #expect(DetailRules.formatBytes(686_080) == "670 KB")
        #expect(DetailRules.formatBytes(1_610_612_736) == "1.5 GB")
        #expect(DetailRules.formatBytes(12) == "12 B")
        #expect(DetailRules.fileRole("page-map") == "Page map")
    }

    @Test func storedSaysWhetherAllOrPartIsHere() {
        var book = F.book("b")
        #expect(DetailRules.storedFact(book) == nil)
        #expect(DetailRules.sizeFact(book) == DetailFact("Size", "10 B"))
        book.files.append(F.file("n", "n.m4b", role: "narration"))
        book.files[0].isLocal = true
        #expect(DetailRules.storedFact(book) == DetailFact("Stored", "Partly on this device"))
        book.files[1].isLocal = true
        #expect(DetailRules.storedFact(book) == DetailFact("Stored", "On this device"))
        #expect(DetailRules.sizeFact(ShelfItem(id: "x", libraryId: "l", kind: .notebook, title: "N", sortTitle: "N")) == nil)
    }

    @Test func bookBylineAndFacts() {
        var book = F.book("b", filename: "b.epub")
        book.details = .book(.init(author: "Ann Author", series: "Tides", number: 2, publisher: "Press", published: "2019-05-04T00:00:00Z",
                                   language: "en", isbn: "9780000000001", genres: ["Sea", "Sea--Fiction"], pageCount: 320))
        book.files.append(F.file("n", "n.json", role: "narration"))
        #expect(DetailRules.byline(book) == "Ann Author · 2019")
        let facts = DetailRules.facts(book)
        #expect(facts.map(\.label) == ["Author", "Series", "Publisher", "Published", "Pages", "Language", "Genre", "ISBN", "Format", "Size"])
        #expect(facts.map(\.value) == ["Ann Author", "Tides · Book 2", "Press", "2019-05-04", "About 320", "English", "Sea", "9780000000001",
                                       "EPUB with narration", "20 B"])
        var pdf = F.book("p", filename: "p.pdf", pages: 12)
        #expect(DetailRules.facts(pdf).map(\.value) == ["12", "PDF", "10 B"])
        #expect(DetailRules.byline(pdf) == "Book")
        pdf.files[0].isLocal = true
        #expect(DetailRules.facts(pdf).last == DetailFact("Stored", "On this device"))
    }

    @Test func comicBylineAndFacts() {
        var comic = F.comic("c", title: "Paper Rockets 01", series: "Paper Rockets", number: 1)
        comic.details = .comic(.init(series: "Paper Rockets", number: 1, volume: nil, publisher: "Small Press", year: 2021, pageCount: 24,
                                     readingDirection: "rtl", genres: ["Adventure"], language: "ja"))
        #expect(DetailRules.byline(comic) == "Paper Rockets · Issue 1 · 2021")
        #expect(DetailRules.facts(comic).map(\.label) == ["Series", "Issue", "Publisher", "Year", "Pages", "Language", "Reads", "Genre", "Size"])
        #expect(DetailRules.facts(comic).first { $0.label == "Reads" }?.value == "Right to left")
        comic.details = .comic(.init(series: "Paper Rockets 01", number: 1, volume: 3))
        // The series is left out when it is the title. A volume wins over an issue.
        #expect(DetailRules.byline(comic) == "Vol. 3")
        #expect(DetailRules.readingDirection("left-to-right") == "Left to right")
        #expect(DetailRules.readingDirection("vertical") == "Vertical")
        #expect(DetailRules.byline(F.comic("x", series: nil)) == "Comic")
    }

    @Test func gameMovieAndNotebook() {
        let game = F.game("gba", language: "ja")
        #expect(DetailRules.byline(game) == "GBA")
        #expect(DetailRules.facts(game).map(\.label) == ["Platform", "Language", "Plays in", "Size"])
        #expect(DetailRules.facts(game).map(\.value) == ["GBA", "日本語", "RetroArch", "10 B"])
        #expect(DetailRules.gameLauncherName("play") == "Play!")
        #expect(DetailRules.gameLauncherName("dolphin") == "Dolphin")
        #expect(DetailRules.gameLauncherName("some-other") == "Some other")

        var movie = F.movie()
        movie.details = .movie(.init(year: 1999, durationSeconds: 5400))
        #expect(DetailRules.byline(movie) == "1999 · Movie")
        #expect(DetailRules.facts(movie) == [DetailFact("Year", "1999"), DetailFact("Length", "90 min")])

        let notebook = F.notebook(pages: 1)
        #expect(DetailRules.byline(notebook) == "1 page · Grid")
        #expect(DetailRules.facts(notebook) == [DetailFact("Pages", "1"), DetailFact("Paper", "Grid"), DetailFact("Page size", "148 × 210 mm"),
                                                DetailFact("Binding", "Spiral"), DetailFact("Cover", "Linen")])
    }

    @Test func albumBylineFactsAndStatus() throws {
        let tracks = [F.track("t1", album: "x", number: 1, local: true), F.track("t2", album: "x", number: 2), F.track("t3", album: "x", number: 3)]
        let album = try #require(ShelfRules.albumFirstItems(tracks).first)
        #expect(DetailRules.byline(album, members: tracks) == "Album Artist · 2024 · 3 tracks")
        let facts = DetailRules.facts(album, members: tracks)
        #expect(facts.map(\.label) == ["Artist", "Released", "Tracks", "Length", "Format", "Size", "Stored"])
        #expect(facts.map(\.value) == ["Album Artist", "2024", "3", "3 min", "MP3", "30 B", "1 of 3 tracks on this device"])
        #expect(DetailRules.albumStatus(tracks) == nil)
        var busy = tracks
        busy[1].downloadState = .downloading
        #expect(DetailRules.albumStatus(busy) == DetailPageStatus(text: "Downloading. 1 of 3 on this device", progress: 1.0 / 3))
        var failed = tracks
        failed[2].downloadState = .error
        #expect(DetailRules.albumStatus(failed) == DetailPageStatus(text: "Download failed", isError: true))
        #expect(DetailRules.length(seconds: 3900) == "1 hr 5 min")
        // Whole minutes and whole seconds, rounded down, as on Android.
        #expect(DetailRules.length(seconds: 179) == "2 min")
        #expect(DetailRules.length(seconds: 20) == "1 min")
        #expect(DetailRules.length(seconds: 3599) == "59 min")
        #expect(DetailRules.trackTime(185) == "3:05")
        #expect(DetailRules.trackTime(185.9) == "3:05")
        #expect(DetailRules.trackTime(0) == "0:00")
        #expect(DetailRules.trackTime(nil) == nil)
    }

    @Test func albumArtistYearReleasedAndTrackLeadFollowAndroid() {
        var d = ShelfDetails.Music(artist: "Track Artist", album: "A", albumId: "a", albumArtist: "  ", trackNumber: 4, discNumber: 2, date: "24-0")
        var album = F.track("t", album: "a", number: 4)
        album.details = .music(d)
        // A blank album artist is skipped, and a date that does not start with four digits gives no year.
        #expect(DetailRules.byline(album, members: [album]) == "Track Artist · 1 track")
        #expect(DetailRules.facts(album, members: [album]).first == DetailFact("Artist", "Track Artist"))
        // Released is the date only, never the year.
        d.date = nil
        d.year = 2024
        album.details = .music(d)
        #expect(!DetailRules.facts(album, members: [album]).contains { $0.label == "Released" })
        #expect(DetailRules.byline(album, members: [album]) == "Track Artist · 2024 · 1 track")
        // The disc shows from the album's disc total, not from the discs present.
        #expect(DetailRules.trackLead(d) == "4")
        d.discTotal = 2
        #expect(DetailRules.trackLead(d) == "2.4")
        d.trackNumber = nil
        #expect(DetailRules.trackLead(d) == "2.-")
        d.discTotal = 1
        #expect(DetailRules.trackLead(d) == "-")
    }

    @Test func seriesYearAndLanguagesAreTheSeriesObjectsOwn() throws {
        var first = F.episode("e1", episode: 1), second = F.episode("e2", episode: 2)
        first.details = .anime(.init(series: "The Show", seriesId: "show", season: 1, episode: 1, year: 2024, durationSeconds: 0,
                                     audioLanguages: ["jpn", "eng"], subtitleLanguages: ["eng"]))
        second.details = .anime(.init(series: "The Show", seriesId: "show", season: 1, episode: 2, year: 2019, durationSeconds: 1440,
                                      audioLanguages: ["fra"], subtitleLanguages: ["deu"]))
        let facts = DetailRules.facts(first, members: [first, second])
        #expect(facts == [DetailFact("Year", "2024"), DetailFact("Seasons", "1"), DetailFact("Episodes", "2"),
                          DetailFact("Audio", "jpn, eng"), DetailFact("Subtitles", "eng")])
        #expect(DetailRules.byline(first, members: [first, second]) == "2024 · 2 episodes")
        // Any known length shows, a zero one as a minute.
        #expect(DetailRules.episodeMinutes(0) == "1 min")
        #expect(DetailRules.episodeMinutes(1500) == "25 min")
        #expect(DetailRules.episodeMinutes(nil) == nil)
    }

    @Test func seriesBylineFactsAndOrder() throws {
        let episodes = [F.episode("e2", episode: 2), F.episode("s2", season: 2, episode: 1), F.episode("e1", episode: 1), F.episode("sp", season: 0, episode: 0)]
        let series = try #require(ShelfRules.albumFirstItems(episodes).first)
        // Season 0 holds specials and is not counted.
        #expect(DetailRules.byline(series, members: episodes) == "2024 · 2 seasons · 4 episodes")
        #expect(DetailRules.byline(F.episode("only", episode: 1), members: [F.episode("only", episode: 1)]) == "2024 · 1 episode")
        #expect(DetailRules.facts(series, members: episodes) == [DetailFact("Year", "2024"), DetailFact("Seasons", "2"), DetailFact("Episodes", "4")])
        #expect(DetailRules.orderedEpisodes(episodes).map(\.id) == ["sp", "e1", "e2", "s2"])
        #expect(DetailRules.seasonHeading(0) == "Specials and movies")
        #expect(DetailRules.seasonHeading(3) == "Season 3")
    }

    @Test func downloadStatusLines() {
        #expect(DetailRules.downloadStatus(F.book("b")) == nil)
        var book = F.book("b")
        book.downloadState = .queued
        #expect(DetailRules.downloadStatus(book) == DetailPageStatus(text: "Waiting to download…"))
        book.downloadState = .downloading
        book.downloadProgress = 0.418
        #expect(DetailRules.downloadStatus(book) == DetailPageStatus(text: "Downloading 41%", progress: 0.418))
        book.downloadState = .verifying
        #expect(DetailRules.downloadStatus(book)?.text == "Verifying download…")
        book.downloadState = .error
        #expect(DetailRules.downloadStatus(book) == DetailPageStatus(text: "Download failed", isError: true))
        book.downloadError = "Disk full"
        #expect(DetailRules.downloadStatus(book)?.text == "Disk full")
        let game = F.game("gba", state: .downloading, progress: 0.5)
        #expect(DetailRules.downloadStatus(game, estimate: "1.7 MB/s · 9 min left")?.text == "Downloading 50% · 1.7 MB/s · 9 min left")
        #expect(DetailRules.downloadStatus(F.game("gba", state: .verifying))?.text == "Verifying files…")
    }

    @Test func timeSpentCountsOnlyThePartOfASessionInsideTheWeek() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        func date(_ day: Int, _ hour: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour))! }
        // Wednesday 25 November 2026. The week began on Monday the 23rd.
        let now = date(25, 12)
        #expect(DetailRules.timeFact([.init(start: date(24, 10), end: date(24, 11), activeSeconds: 59)], now: now, calendar: calendar) == nil)
        let thisWeek = DetailRules.Session(start: date(24, 10), end: date(24, 12), activeSeconds: 5400)
        let lastWeek = DetailRules.Session(start: date(10, 10), end: date(10, 11), activeSeconds: 1800)
        #expect(DetailRules.timeFact([lastWeek], now: now, calendar: calendar) == DetailFact("Time spent", "30m"))
        #expect(DetailRules.timeFact([thisWeek, lastWeek], now: now, calendar: calendar) == DetailFact("Time spent", "2h 00m · 1h 30m this week"))
        // Sunday 23:00 to Monday 01:00: half of it is in this week.
        let crossing = DetailRules.Session(start: date(22, 23), end: date(23, 1), activeSeconds: 3600)
        #expect(DetailRules.timeFact([crossing], now: now, calendar: calendar) == DetailFact("Time spent", "1h 00m · 30m this week"))
        #expect(DetailRules.activityDuration(45) == "<1m")
        #expect(DetailRules.activityDuration(3_725) == "1h 02m")
    }

    @Test func thePageIsTwoPaneWhenWideOrLow() {
        #expect(DetailPageLayout.isTwoPane(width: 840, height: 1200))
        #expect(!DetailPageLayout.isTwoPane(width: 820, height: 1180))
        #expect(DetailPageLayout.isTwoPane(width: 874, height: 402))
        #expect(DetailPageLayout.isTwoPane(width: 560, height: 400))
        #expect(!DetailPageLayout.isTwoPane(width: 559, height: 400))
        #expect(!DetailPageLayout.isTwoPane(width: 402, height: 874))
        #expect(DetailPageLayout.heroHeight(windowHeight: 874) == 874 * 0.48)
        #expect(DetailPageLayout.heroHeight(windowHeight: 400) == 232)
        #expect(DetailPageLayout.heroHeight(windowHeight: 1366) == 520)
        #expect(DetailPageLayout.margin(width: 402) == 20 && DetailPageLayout.margin(width: 744) == 32)
        #expect(DetailPageLayout.scrimAlpha(scroll: 48) == 0.5)
        #expect(DetailPageLayout.scrimAlpha(scroll: 500) == 1)
        #expect(DetailPageLayout.scrimAlpha(scroll: -20) == 0)
    }
}
