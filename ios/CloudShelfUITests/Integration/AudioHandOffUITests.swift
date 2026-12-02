import XCTest

/// Music, narration and video share the sound. One plays at a time: the one that started last.
/// Music goes on under browsing and reading, stops for narration and for a video, and comes back
/// only when the listener starts it again, as on Android, where each takes the audio focus.
final class AudioHandOffUITests: IntegrationUITestCase {
    private var pageNumber: XCUIElement { element("page-number") }
    private var picture: XCUIElement { element("video-picture") }
    private func pictureValue() -> [String] { (picture.value as? String ?? "").components(separatedBy: ", ") }

    /// Now Playing's elapsed time, in seconds. Opens Now Playing and goes back.
    private func elapsed() -> (title: String, seconds: Int) {
        element("mini-player-open").tap()
        let label = waitFor(element("now-playing-elapsed")).label
        let title = element("now-playing-title").label
        element(ShellID.back).tap()
        waitForGone(element("now-playing"))
        return (title, seconds(label))
    }

    /// Starts the three-track demo album on repeat, so it outlasts the test.
    private func startMusic() throws {
        launchApp(defaults: ["epub_reader.swipeHintShown": "YES", "epub_reader.swipeHintShown.rtl": "YES"])
        waitForShelf()
        try playTrack("First Light")
        element("mini-player-open").tap()
        let again = waitFor(element("repeat"))
        for _ in 0..<3 where again.label != "Repeat all" { again.tap() }
        XCTAssertEqual(again.label, "Repeat all")
        element(ShellID.back).tap()
        waitForGone(element("now-playing"))
    }

    private func openBook(_ title: String) throws {
        try openDetails(title)
        waitFor(element("detail-primary")).tap()
        waitFor(pageNumber, timeout: 40)
        waitUntil("The page settles", timeout: 30) { pageNumber.value as? String == "ready" }
    }

    private func showReaderBar() {
        pause(0.8)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        waitFor(element("bar-contents"))
    }

    private func leaveReader() {
        frontBar(ShellID.barShelf).tap()
        waitFor(element("shelf-primary"))
    }

    func testMusicPlaysOnWhileBrowsingAndReading() throws {
        try startMusic()
        // Every place of the bar keeps the mini player, still playing.
        for (place, screen) in [(ShellID.barCollections, "collections-screen"), (ShellID.barActivity, "activity-title"), (ShellID.barSearch, ShellID.searchField)] {
            element(place).tap()
            waitFor(element(screen))
            XCTAssertTrue(musicIsPlaying(), "Music stopped at \(screen)")
        }
        // Return puts the keyboard away. The mini player sits above the bar, not over the results.
        element(ShellID.searchField).typeText("paper\n")
        XCTAssertGreaterThanOrEqual(element(ShellID.barShelf).frame.minY, miniPlayer.frame.maxY - 1)
        showShelf()

        // A book opens over the player and the music goes on under it.
        try openBook("The Lighthouse Log")
        XCTAssertFalse(miniPlayer.isHittable, "The mini player shows over the page")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.45)).tap()
        pause(8)
        showReaderBar()
        leaveReader()
        XCTAssertTrue(musicIsPlaying(), "Music stopped while the book was read")
        // It really played: the position moved on, or a later track is on.
        let first = elapsed()
        pause(3)
        let second = elapsed()
        XCTAssertTrue(second.title != first.title || second.seconds > first.seconds, "The position stands still: \(first) then \(second)")

        // A comic too.
        try openDetails("Paper Rockets 01")
        waitFor(element("detail-primary")).tap()
        waitFor(pageNumber, timeout: 60)
        pause(3)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        waitFor(element("bar-display"))
        leaveReader()
        XCTAssertTrue(musicIsPlaying(), "Music stopped while the comic was read")
    }

    func testNarrationTakesTheSoundFromMusicAndGivesItBackOnlyByHand() throws {
        try startMusic()
        try openBook("Narrated Tale")
        showReaderBar()
        frontBar("bar-more").tap()
        waitFor(element("panel-more"))
        waitFor(element("row-listen-from-this-page"), timeout: 20).tap()
        waitFor(element("row-pause-narration"), timeout: 20)
        let position = waitFor(element("narration-position"))
        let start = position.label
        waitUntil("The narration moves") { position.label != start }

        // The narration reads on after the book closes, and music is paused under it.
        leaveReader()
        waitFor(miniPlayer)
        XCTAssertFalse(musicIsPlaying(), "Music plays under the narration")
        let held = elapsed()
        pause(2)
        XCTAssertEqual(elapsed().seconds, held.seconds, "Music moved on while it read Paused")

        // Music started by hand takes the sound back: the narration pauses.
        miniPlayPause.tap()
        waitUntil("Music resumes") { musicIsPlaying() }
        try openBook("Narrated Tale")
        showReaderBar()
        frontBar("bar-more").tap()
        waitFor(element("panel-more"))
        waitFor(element("row-listen-from-this-page"), timeout: 10)
        XCTAssertFalse(element("row-pause-narration").exists, "The narration plays under the music")
        let paused = element("narration-position").label
        pause(2)
        XCTAssertEqual(element("narration-position").label, paused)
        frontBar("bar-more").tap()
        leaveReader()
        XCTAssertTrue(musicIsPlaying(), "Music stopped when the narrated book opened")
    }

    func testAVideoPausesMusicDirectAndOverHLS() throws {
        try startMusic()
        for (number, source) in [(2, "Remote direct"), (1, "HLS copy")] {
            let episode = try episodeID(season: 1, episode: number)
            try openDetails("Sample Show")
            let row = waitFor(element("episode-\(episode)"), timeout: 30)
            for _ in 0..<6 where !row.isHittable { app.swipeUp() }
            row.tap()
            waitFor(picture, timeout: 30)
            waitUntil("Episode \(number) plays as \(source): \(pictureValue())", timeout: 90) {
                pictureValue().first == "Playing" && pictureValue().contains(source)
            }
            // Leave by the player's own bar.
            try leaveVideoPlayer()
            // The video took the sound. Music waits, paused, and does not start by itself.
            waitFor(miniPlayer)
            pause(1.5)
            XCTAssertFalse(musicIsPlaying(), "Music plays by itself after episode \(number)")
            let held = elapsed()
            miniPlayPause.tap()
            waitUntil("Music resumes after episode \(number)") { musicIsPlaying() }
            pause(3)
            let after = elapsed()
            XCTAssertTrue(after.title != held.title || after.seconds > held.seconds, "Music does not move after the video: \(held) then \(after)")
            showShelf()
        }
    }
}
