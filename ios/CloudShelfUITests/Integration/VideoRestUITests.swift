import XCTest

/// After a video is held and its player is left, the app must come to rest: nothing may go on
/// animating behind the shelf. XCUITest waits for that rest before every touch, so a tap that
/// follows is the check.
final class VideoRestUITests: IntegrationUITestCase {
    private var picture: XCUIElement { element("video-picture") }
    private func pictureValue() -> [String] { (picture.value as? String ?? "").components(separatedBy: ", ") }

    private func openEpisodeAndHold() throws {
        let episode = try episodeID(season: 1, episode: 2)
        launchApp(arguments: ["-openItem", episode], defaults: ["videoControlsStay": "YES"])
        waitFor(picture, timeout: 40)
        waitUntil("The episode plays: \(pictureValue())", timeout: 40) { pictureValue().first == "Playing" }
        waitFor(element("video-play")).tap()
        waitUntil("The episode is held: \(pictureValue())") { pictureValue().first == "Paused" }
    }

    private func leaveAndTouch() throws {
        try leaveVideoPlayer()
        waitFor(element("shelf-primary"), timeout: 20)
        // Each of these waits for the app to be at rest first.
        element(ShellID.barCollections).tap()
        waitFor(element("collections-screen"))
        app.swipeUp()
        element(ShellID.barShelf).tap()
        waitFor(element("shelf-primary"))
    }

    func testAHeldVideoLeavesTheAppAtRest() throws {
        try openEpisodeAndHold()
        try leaveAndTouch()
    }

    func testAHeldVideoTurnedOnItsSideLeavesTheAppAtRest() throws {
        defer { XCUIDevice.shared.orientation = .portrait }
        try openEpisodeAndHold()
        rotate(.landscapeLeft)
        rotate(.portrait)
        try leaveAndTouch()
    }

    func testAHeldVideoWithItsStatusShownLeavesTheAppAtRest() throws {
        try openEpisodeAndHold()
        frontBar("bar-more").tap()
        waitFor(element("video-status"))
        frontBar("bar-more").tap()
        try leaveAndTouch()
    }
}
