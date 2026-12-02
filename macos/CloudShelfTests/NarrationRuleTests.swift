import Foundation
import Testing
@testable import CloudShelf

/// The cases of Android's BookNarrationSpeedTest and BookNarrationPositionTest, with the same
/// inputs and expected values, plus the illustration package checks of BookReaderActivity.
@Suite struct NarrationRuleTests {
    // MARK: BookNarrationSpeedTest

    @Test func supportedSpeedsAreExactHalfSteps() {
        #expect(NarrationMath.speeds == [0.5, 1, 1.5, 2, 2.5, 3])
    }

    @Test func storedSpeedMustBeSupported() {
        for speed in NarrationMath.speeds { #expect(NarrationMath.normalizedSpeed(speed) == speed) }
        for speed in [Double.nan, 0, 0.75, 3.5] { #expect(NarrationMath.normalizedSpeed(speed) == 1) }
        // Android stores a Float. A value read back from one still matches within 0.01.
        #expect(NarrationMath.normalizedSpeed(Double(Float(2.5))) == 2.5)
        #expect(NarrationMath.normalizedSpeed(1.505) == 1.5)
        #expect(NarrationMath.normalizedSpeed(1.52) == 1)
    }

    @Test func stepsMoveOneSpeedAndHoldAtTheEnds() {
        #expect(NarrationMath.steppedSpeed(1, direction: 1) == 1.5)
        #expect(NarrationMath.steppedSpeed(1, direction: -1) == 0.5)
        #expect(NarrationMath.steppedSpeed(0.5, direction: -1) == 0.5)
        #expect(NarrationMath.steppedSpeed(3, direction: 1) == 3)
        #expect(NarrationMath.steppedSpeed(0.75, direction: 1) == 1.5)
        // A larger direction still moves one step.
        #expect(NarrationMath.steppedSpeed(1, direction: 5) == 1.5)
        #expect(NarrationMath.steppedSpeed(2, direction: -5) == 1.5)
    }

    @Test func speedAndPositionLabels() {
        #expect(NarrationMath.formatSpeed(1) == "1.0x")
        #expect(NarrationMath.formatSpeed(2.5) == "2.5x")
        #expect(NarrationMath.formatPosition(ms: 0) == "0:00")
        #expect(NarrationMath.formatPosition(ms: -5) == "0:00")
        #expect(NarrationMath.formatPosition(ms: 65_999) == "1:05")
        #expect(NarrationMath.formatPosition(ms: 3_599_000) == "59:59")
        #expect(NarrationMath.formatPosition(ms: 3_600_000) == "1:00:00")
        #expect(NarrationMath.formatPosition(ms: 30_744_240) == "8:32:24")
    }

    // MARK: BookNarrationPositionTest

    @Test func visibleWordRangeDecodesWebViewResult() {
        let words = NarrationMath.visibleWords("\"12:47\"")
        #expect(words?.first == 12)
        #expect(words?.last == 47)
        #expect(NarrationMath.visibleWords("\"47:12\"") == nil)
        #expect(NarrationMath.visibleWords("null") == nil)
        // WKWebView hands the string back without JSON quotes.
        #expect(NarrationMath.visibleWords("12:47")?.last == 47)
        #expect(NarrationMath.visibleWords(" 3:3 ")?.first == 3)
        #expect(NarrationMath.visibleWords("") == nil)
        #expect(NarrationMath.visibleWords(nil) == nil)
        #expect(NarrationMath.visibleWords("1:2:3") == nil)
        #expect(NarrationMath.visibleWords("99999999999999999999:99999999999999999999") == nil)
    }

    @Test func illustrationCountdownTracksTheCurrentSceneInterval() {
        let middle = NarrationMath.illustrationCountdown(positionMs: 3_000, imageTimesMs: [2_000, 4_000])
        #expect(middle?.remainingMs == 1_000)
        #expect(middle?.progress == 0.5)
        #expect(middle?.complete == false)
        let done = NarrationMath.illustrationCountdown(positionMs: 4_000, imageTimesMs: [2_000, 4_000])
        #expect(done?.remainingMs == 0)
        #expect(done?.progress == 1)
        #expect(done?.complete == true)
        #expect(NarrationMath.illustrationCountdown(positionMs: 1_000, imageTimesMs: []) == nil)
        #expect(NarrationMath.illustrationCountdown(positionMs: 1_000, imageTimesMs: [2_000, 2_000]) == nil)
        // Before the first image the interval starts at 0.
        let before = NarrationMath.illustrationCountdown(positionMs: 500, imageTimesMs: [2_000, 4_000])
        #expect(before?.remainingMs == 1_500)
        #expect(before?.progress == 0.25)
        #expect(NarrationMath.illustrationCountdown(positionMs: -10, imageTimesMs: [2_000])?.progress == 0)
    }

    @Test func narrationPageDecodesOnlyAValidNativePage() {
        #expect(NarrationMath.narrationPage("8", lastPage: 50) == 8)
        #expect(NarrationMath.narrationPage("\"8\"", lastPage: 50) == 8)
        #expect(NarrationMath.narrationPage("51", lastPage: 50) == nil)
        #expect(NarrationMath.narrationPage("null", lastPage: 50) == nil)
        // WKWebView hands a JavaScript number back as a number.
        #expect(NarrationMath.narrationPage(8, lastPage: 50) == 8)
        #expect(NarrationMath.narrationPage(8.0, lastPage: 50) == 8)
        #expect(NarrationMath.narrationPage(NSNumber(value: 50), lastPage: 50) == 50)
        #expect(NarrationMath.narrationPage(8.5, lastPage: 50) == nil)
        #expect(NarrationMath.narrationPage(-1, lastPage: 50) == nil)
        #expect(NarrationMath.narrationPage(51, lastPage: 50) == nil)
        #expect(NarrationMath.narrationPage("", lastPage: 50) == nil)
        #expect(NarrationMath.narrationPage(true, lastPage: 50) == nil)
        #expect(NarrationMath.narrationPage(nil, lastPage: 50) == nil)
        #expect(NarrationMath.narrationPage(NSNull(), lastPage: 50) == nil)
    }

    @Test func visiblePageStartsAtItsFirstWordWhenSavedAudioIsElsewhere() {
        let starts: [Int64] = [1_000, 2_000, 3_000, 4_000, 5_000]
        let ends: [Int64] = [1_800, 2_800, 3_800, 4_800, 5_800]
        #expect(NarrationMath.playTarget(starts: starts, ends: ends, first: 2, last: 3, resumable: 1_500) == 3_000)
    }

    @Test func pausedAudioResumesExactlyWhenItIsStillOnVisiblePage() {
        let starts: [Int64] = [1_000, 2_000, 3_000, 4_000, 5_000]
        let ends: [Int64] = [1_800, 2_800, 3_800, 4_800, 5_800]
        #expect(NarrationMath.playTarget(starts: starts, ends: ends, first: 2, last: 3, resumable: 3_450) == 3_450)
    }

    @Test func rapidReaderWordTimingAdvancesIllustrationsWithoutPlayingAudio() {
        let starts: [Int64] = [1_000, 2_000, 3_000]
        #expect(NarrationMath.illustrationTimelinePosition(rsvpIndex: 1, rsvpTotal: 3, wordStartsMs: starts,
                                                           narrationPositionMs: 900, resumeAudioPositionMs: 800) == 2_000)
        #expect(NarrationMath.illustrationTimelinePosition(rsvpIndex: 1, rsvpTotal: 4, wordStartsMs: starts,
                                                           narrationPositionMs: 900, resumeAudioPositionMs: 800) == 1_000)
        #expect(NarrationMath.illustrationTimelinePosition(rsvpIndex: 1, rsvpTotal: 3, wordStartsMs: nil,
                                                           narrationPositionMs: 900, resumeAudioPositionMs: 800) == 0)
        // An index past the timing falls back to the chapter's first word.
        #expect(NarrationMath.illustrationTimelinePosition(rsvpIndex: 3, rsvpTotal: 3, wordStartsMs: starts,
                                                           narrationPositionMs: 900, resumeAudioPositionMs: 800) == 1_000)
    }

    @Test func ordinaryIllustrationModeUsesTheLiveOrResumableAudioPosition() {
        #expect(NarrationMath.illustrationTimelinePosition(rsvpIndex: nil, rsvpTotal: nil, wordStartsMs: nil,
                                                           narrationPositionMs: 900, resumeAudioPositionMs: 800) == 900)
        #expect(NarrationMath.illustrationTimelinePosition(rsvpIndex: nil, rsvpTotal: nil, wordStartsMs: nil,
                                                           narrationPositionMs: 0, resumeAudioPositionMs: 800) == 800)
    }

    @Test func invalidVisibleRangeDoesNotProduceASeekPosition() {
        #expect(NarrationMath.playTarget(starts: [1_000], ends: [1_800], first: 1, last: 1, resumable: nil) == nil)
    }

    // MARK: Reader rules without an Android unit test

    @Test func pageFractionEstimatesTheStartingWord() {
        let starts: [Int64] = [1_000, 2_000, 3_000, 4_000, 5_000]
        #expect(NarrationMath.estimatedStart(wordStartsMs: starts, pageFraction: 0) == 1_000)
        #expect(NarrationMath.estimatedStart(wordStartsMs: starts, pageFraction: 0.5) == 3_000)
        #expect(NarrationMath.estimatedStart(wordStartsMs: starts, pageFraction: 0.74) == 3_000)
        #expect(NarrationMath.estimatedStart(wordStartsMs: starts, pageFraction: 1) == 5_000)
        #expect(NarrationMath.estimatedStart(wordStartsMs: starts, pageFraction: 7) == 5_000)
        #expect(NarrationMath.estimatedStart(wordStartsMs: starts, pageFraction: -1) == 1_000)
        #expect(NarrationMath.estimatedStart(wordStartsMs: starts, pageFraction: .nan) == 1_000)
        #expect(NarrationMath.estimatedStart(wordStartsMs: [], pageFraction: 0.5) == 0)
    }

    @Test func noIllustrationIsCurrentBeforeTheFirstOne() {
        let images = [image("a", at: 100), image("b", at: 500)]
        let before = NarrationMath.currentIllustration(at: 50, images: images)
        #expect(before.current == nil)
        #expect(before.next?.id == "a")
        let first = NarrationMath.currentIllustration(at: 100, images: images)
        #expect(first.current?.id == "a")
        #expect(first.next?.id == "b")
        let last = NarrationMath.currentIllustration(at: 600, images: images)
        #expect(last.current?.id == "b")
        #expect(last.next == nil)
        #expect(NarrationMath.currentIllustration(at: 0, images: []).next == nil)
        // The Mac's rule is unchanged: it shows the first image from the start.
        #expect(NarrationMath.illustration(at: 50, images: images).current?.id == "a")
    }

    // MARK: Illustration packages

    private static let source = String(repeating: "a", count: 64)
    private static let audio = String(repeating: "b", count: 64)
    private static let picture = String(repeating: "c", count: 64)
    private static let url = URL(string: "https://shelf.example/x")!

    private func image(_ id: String, at timeMs: Int64, sha256: String = NarrationRuleTests.picture, chapter: Int? = 0,
                       alt: String? = "A scene", size: Int64? = 10) -> BookIllustration {
        BookIllustration(id: id, sha256: sha256, timeMs: timeMs, chapterIndex: chapter, alt: alt, url: Self.url,
                         mediaType: "image/webp", size: size)
    }

    private var narration: NarrationManifest {
        NarrationManifest(itemId: "book", sourceSha256: Self.source, narrator: "N",
                          audio: NarrationAudio(mediaType: "audio/mp4", size: 1, sha256: Self.audio, durationMs: 10_000, url: Self.url),
                          chapters: [], version: 1, title: "Book")
    }

    private func package(images: [BookIllustration]? = nil, version: Int? = 1, itemId: String? = "book",
                         source: String = NarrationRuleTests.source, audio: String = NarrationRuleTests.audio,
                         duration: Int64? = 10_000) -> IllustrationManifest {
        IllustrationManifest(sourceSha256: source, audioSha256: audio,
                             images: images ?? [image("a", at: 0), image("b", at: 9_999)],
                             version: version, itemId: itemId, audioDurationMs: duration, title: "Book")
    }

    private func valid(_ value: IllustrationManifest, itemID: String = "book", source: String = NarrationRuleTests.source) -> Bool {
        NarrationMath.validIllustrations(value, itemID: itemID, sourceSha256: source, narration: narration)
    }

    @Test func illustrationPackageForThisBookAndRecordingIsAccepted() {
        #expect(valid(package()))
        // Hashes compare without case.
        #expect(valid(package(source: Self.source.uppercased(), audio: Self.audio.uppercased())))
        #expect(valid(package(images: [image("a", at: 5, sha256: Self.picture.uppercased())])))
        #expect(valid(package(), source: Self.source.uppercased()))
    }

    @Test func illustrationPackageThatDoesNotMatchIsRefused() {
        #expect(!valid(package(version: 2)))
        #expect(!valid(package(version: nil)))
        #expect(!valid(package(itemId: "other")))
        #expect(!valid(package(itemId: nil)))
        #expect(!valid(package(), itemID: "other"))
        #expect(!valid(package(source: String(repeating: "d", count: 64))))
        #expect(!valid(package(audio: String(repeating: "d", count: 64))))
        #expect(!valid(package(duration: 9_999)))
        #expect(!valid(package(duration: nil)))
        #expect(!valid(package(images: [])))
    }

    @Test func illustrationPackageWithABadImageIsRefused() {
        #expect(!valid(package(images: [image("a", at: -1)])))
        #expect(!valid(package(images: [image("a", at: 10_000)])))
        #expect(!valid(package(images: [image("a", at: 0, size: 0)])))
        #expect(!valid(package(images: [image("a", at: 0, size: nil)])))
        #expect(!valid(package(images: [image("a", at: 0, sha256: "abc")])))
        #expect(!valid(package(images: [image("a", at: 0, sha256: String(repeating: "g", count: 64))])))
        #expect(!valid(package(images: [image("a", at: 0, alt: "  ")])))
        #expect(!valid(package(images: [image("a", at: 0, alt: nil)])))
        #expect(!valid(package(images: [image("a", at: 500), image("b", at: 500)])))
        #expect(!valid(package(images: [image("a", at: 500), image("b", at: 100)])))
    }

    @Test func illustrationRevisionComparesPicturesAndTimes() {
        let local = package()
        #expect(NarrationMath.sameIllustrationRevision(local, package()))
        #expect(NarrationMath.sameIllustrationRevision(local, package(source: Self.source.uppercased(), audio: Self.audio.uppercased())))
        #expect(NarrationMath.sameIllustrationRevision(local, package(images: [image("a", at: 0, sha256: Self.picture.uppercased()), image("b", at: 9_999)])))
        #expect(!NarrationMath.sameIllustrationRevision(local, package(source: String(repeating: "d", count: 64))))
        #expect(!NarrationMath.sameIllustrationRevision(local, package(audio: String(repeating: "d", count: 64))))
        #expect(!NarrationMath.sameIllustrationRevision(local, package(images: [image("a", at: 0)])))
        #expect(!NarrationMath.sameIllustrationRevision(local, package(images: [image("x", at: 0), image("b", at: 9_999)])))
        #expect(!NarrationMath.sameIllustrationRevision(local, package(images: [image("a", at: 0, sha256: String(repeating: "d", count: 64)), image("b", at: 9_999)])))
        #expect(!NarrationMath.sameIllustrationRevision(local, package(images: [image("a", at: 0, size: 11), image("b", at: 9_999)])))
        #expect(!NarrationMath.sameIllustrationRevision(local, package(images: [image("a", at: 1), image("b", at: 9_999)])))
        #expect(!NarrationMath.sameIllustrationRevision(local, package(images: [image("a", at: 0, chapter: 1), image("b", at: 9_999)])))
    }

    @Test func manifestsDecodeTheFieldsAndroidReads() throws {
        let narrationJSON = """
        {"version":1,"itemId":"book","sourceSha256":"\(Self.source)","title":"Book","narrator":"N",
         "audio":{"url":"https://shelf.example/a","mediaType":"audio/mp4","size":5,"sha256":"\(Self.audio)","durationMs":10000},
         "chapters":[{"index":0,"href":"ch1.xhtml","title":"One","wordStartsMs":[0,400],"wordEndsMs":[380,800],"sentenceEnds":[1]}]}
        """
        let manifest = try JSONDecoder().decode(NarrationManifest.self, from: Data(narrationJSON.utf8))
        #expect(manifest.version == 1)
        #expect(manifest.title == "Book")
        #expect(manifest.chapters[0].sentenceEnds == [1])
        let illustrationJSON = """
        {"version":1,"itemId":"book","sourceSha256":"\(Self.source)","audioSha256":"\(Self.audio)","audioDurationMs":10000,"title":"Book",
         "images":[{"id":"scene-1","file":"x","mediaType":"image/webp","size":183211,"sha256":"\(Self.picture)","timeMs":1000,
                    "chapterIndex":0,"alt":"A scene","url":"https://shelf.example/i"}]}
        """
        let illustrations = try JSONDecoder().decode(IllustrationManifest.self, from: Data(illustrationJSON.utf8))
        #expect(illustrations.version == 1)
        #expect(illustrations.itemId == "book")
        #expect(illustrations.audioDurationMs == 10_000)
        #expect(illustrations.title == "Book")
        #expect(illustrations.images[0].mediaType == "image/webp")
        #expect(illustrations.images[0].size == 183_211)
        #expect(valid(illustrations))
        // A manifest without the new fields still decodes, as before.
        let old = try JSONDecoder().decode(IllustrationManifest.self,
                                           from: Data("{\"sourceSha256\":\"s\",\"audioSha256\":\"a\",\"images\":[]}".utf8))
        #expect(old.version == nil)
    }
}
