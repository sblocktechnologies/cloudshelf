import XCTest

/// The base of the cross-area tests: flows that pass through several areas in one run of the app,
/// the way a person uses it. It adds what such a flow needs to the shared helper: finding an item
/// through Search, the music mini player's state, downloads from a details page, and pictures.
///
/// `TEST_RUNNER_INTEGRATION_SHOTS=/folder` makes the tests write pictures there.
class IntegrationUITestCase: CloudShelfUITestCase {
    struct Missing: Error, CustomStringConvertible {
        let description: String
    }

    // MARK: The server's catalog

    func itemID(_ title: String, in library: String) throws -> String {
        try XCTUnwrap(try serverItems(library).first { $0["title"] as? String == title }?["id"] as? String,
                      "\(title) is not in the demo library")
    }

    /// An episode of the demo series by season and number, with its container ("mkv", "mp4").
    func episodeID(season: Int, episode: Int) throws -> String {
        let match = try serverItems("video").first { item in
            let anime = (item["media"] as? [String: Any])?["anime"] as? [String: Any]
            return anime?["series"] as? String == "Sample Show" && anime?["season"] as? Int == season && anime?["episode"] as? Int == episode
        }
        return try XCTUnwrap(match?["id"] as? String, "Sample Show has no season \(season) episode \(episode)")
    }

    // MARK: Waiting

    func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    @discardableResult
    func poll(_ timeout: TimeInterval, _ check: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if check() { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return check()
    }

    func waitUntil(_ what: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line, _ check: () -> Bool) {
        XCTAssertTrue(poll(timeout, check), what, file: file, line: line)
    }

    /// The element, or an error that names it. For flows that go on after one step fails.
    @discardableResult
    func need(_ identifier: String, timeout: TimeInterval = 15) throws -> XCUIElement {
        let found = element(identifier)
        guard found.waitForExistence(timeout: timeout) else { throw Missing(description: "\(identifier) did not appear") }
        return found
    }

    func require(_ condition: @autoclosure () -> Bool, _ what: String, timeout: TimeInterval = 15) throws {
        guard poll(timeout, condition) else { throw Missing(description: what) }
    }

    // MARK: Pictures

    private var shotNumber = 0
    var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }

    /// Saves the screen with the results, and under `INTEGRATION_SHOTS` when that is set.
    func shot(_ name: String) {
        attachScreenshot(name)
        guard let folder = ProcessInfo.processInfo.environment["INTEGRATION_SHOTS"], !folder.isEmpty else { return }
        shotNumber += 1
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let file = String(format: "%@-%03d-%@.png", device, shotNumber, name)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(file))
    }

    /// How many different colours the bar's strip at the foot of the screen shows, on a coarse grid.
    /// A screen that is in the accessibility tree but not drawn has one. The bar's icons and labels
    /// give a drawn one many. A system alert in the middle of the screen does not reach this strip.
    func coloursAtTheFoot() -> Int {
        guard let image = XCUIScreen.main.screenshot().image.cgImage else { return 0 }
        let side = 96
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var seen = Set<UInt32>()
        // The bitmap's first row is the top of the screen. The last tenth is the bar, above the home indicator.
        for index in stride(from: side * (side - side / 10) * 4, to: side * (side - 3) * 4, by: 4) {
            seen.insert(UInt32(pixels[index] >> 3) << 16 | UInt32(pixels[index + 1] >> 3) << 8 | UInt32(pixels[index + 2] >> 3))
        }
        return seen.count
    }

    /// Turns the device and waits for the screen to follow.
    func rotate(_ orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation
        pause(1.5)
    }

    // MARK: The browse shell

    /// The bar a browse screen shows. A reader over the shelf has a bar of its own, drawn later.
    var shellShelf: XCUIElement { app.buttons.matching(identifier: ShellID.barShelf).firstMatch }
    /// The bar place in front: a reader's own when one is open.
    func frontBar(_ identifier: String) -> XCUIElement {
        app.buttons.matching(identifier: identifier).allElementsBoundByIndex.last ?? element(identifier)
    }

    /// Finds an item through Search, as a person does, and opens its details page.
    func openDetails(_ title: String, timeout: TimeInterval = 20) throws {
        try need(ShellID.barSearch).tap()
        let field = try need(ShellID.searchField)
        if let text = field.value as? String, !text.isEmpty, app.buttons["Clear text"].exists { app.buttons["Clear text"].tap() }
        field.tap()
        // Return puts the keyboard away, as a person does before reaching for a result under it.
        field.typeText(title + "\n")
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'row-item-'")).firstMatch
        guard row.waitForExistence(timeout: timeout) else { throw Missing(description: "Search did not find \(title)") }
        row.tap()
        try need("detail-title")
    }

    /// Collections keeps its own stack of screens, so its place may show a page that was left open
    /// there. Back leads to the list of collections: the arrow, or on Search, which has none, the
    /// swipe in from the left edge.
    func openCollections() throws {
        try need(ShellID.barCollections).tap()
        for _ in 0..<6 where !element("collections-screen").waitForExistence(timeout: 2) {
            if app.keyboards.firstMatch.exists { app.typeText("\n") }
            if element(ShellID.back).exists, element(ShellID.back).isHittable {
                element(ShellID.back).tap()
            } else {
                let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
                edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)), withVelocity: .fast, thenHoldForDuration: 0)
            }
        }
        try need("collections-screen")
    }

    /// Leaves a details page for the shelf.
    func showShelf() {
        let bar = shellShelf
        if bar.waitForExistence(timeout: 5) { bar.tap() }
    }

    // MARK: Music

    var miniPlayer: XCUIElement { element("mini-player") }
    /// The mini player's own play button. Now Playing has one with the same identifier.
    var miniPlayPause: XCUIElement { miniPlayer.buttons["play-pause"] }
    /// "Pause" while music plays, "Play" while it does not.
    func musicIsPlaying() -> Bool { miniPlayPause.exists && miniPlayPause.label == "Pause" }

    /// Starts an album from its page by a tap on one of its tracks.
    /// `id` is the track's, for a caller that looked it up while the server still answered.
    func playTrack(_ title: String, id known: String? = nil) throws {
        let id = try known ?? itemID(title, in: "music")
        try openDetails(title)
        let row = try need("track-\(id)", timeout: 30)
        for _ in 0..<6 where !row.isHittable { app.swipeUp() }
        row.tap()
        try need("mini-player")
        try require(musicIsPlaying(), "\(title) did not start playing")
    }

    /// Seconds from Now Playing's "0:07".
    func seconds(_ label: String) -> Int {
        let parts = label.split(separator: ":").compactMap { Int($0) }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    // MARK: Video

    /// Leaves the video player by its own Shelf place. The controls and the bar hide by themselves
    /// after five seconds of playing, so this brings them back and tries again when they just left.
    func leaveVideoPlayer() throws {
        let picture = element("video-picture")
        for _ in 0..<5 where picture.exists {
            if !element("video-play").waitForExistence(timeout: 2) {
                picture.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
                _ = element("video-play").waitForExistence(timeout: 3)
            }
            let places = app.buttons.matching(identifier: ShellID.barShelf)
            let front = places.element(boundBy: max(places.count - 1, 0))
            if places.count > 1, front.exists, front.isHittable { front.tap() }
            if picture.waitForNonExistence(timeout: 3) { return }
        }
        if picture.exists { throw Missing(description: "The video player did not close") }
    }

    // MARK: Downloads

    /// Taps Download on the details page that is open and waits for the copy on the device.
    func downloadFromDetails(timeout: TimeInterval = 90) throws {
        let primary = try need("detail-primary")
        if primary.label == "Download" {
            primary.tap()
            try require(primary.label == "Play", "The game did not finish downloading: \(primary.label)", timeout: timeout)
            return
        }
        let download = app.buttons["Download"]
        if download.waitForExistence(timeout: 3) { download.tap() }
        let stored = element("detail-fact-Stored")
        for _ in 0..<Int(timeout) where !(stored.exists && stored.label.contains("On this device")) {
            if !stored.exists { app.swipeUp() }
            pause(1)
        }
        guard stored.exists, stored.label.contains("On this device") else { throw Missing(description: "The download did not finish") }
        for _ in 0..<4 where !element("detail-title").isHittable { app.swipeDown() }
    }
}
