import XCTest

/// One item of each kind is downloaded from its details page, then the app starts again with its
/// server out of reach: the shelf comes from the saved catalog and every downloaded item opens.
final class OfflineUseUITests: IntegrationUITestCase {
    /// Nothing listens on the discard port.
    private let deadServer = "http://127.0.0.1:9"
    private var pageNumber: XCUIElement { element("page-number") }

    private func waitForPage(_ page: Int, file: StaticString = #filePath, line: UInt = #line) {
        waitUntil("The page number reads \(pageNumber.exists ? pageNumber.label : "nothing"), not page \(page)", timeout: 15, file: file, line: line) {
            pageNumber.exists && pageNumber.label.hasPrefix("Page \(page) of ")
        }
    }

    private func read(_ title: String) throws {
        try openDetails(title)
        waitFor(element("detail-primary")).tap()
        waitFor(pageNumber, timeout: 40)
    }

    private func leaveReader(bar: String) {
        pause(0.8)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        waitFor(element(bar))
        frontBar(ShellID.barShelf).tap()
        waitFor(element("shelf-primary"))
    }

    func testDownloadsOfEveryKindOpenWithTheServerUnreachable() throws {
        let settings = ["epub_reader.swipeHintShown": "YES", "epub_reader.swipeHintShown.rtl": "YES"]
        launchApp(defaults: settings)
        waitForShelf()
        // An EPUB, a comic, a PDF, an album and a game. There are no video downloads, as on Android.
        for title in ["The Lighthouse Log", "Paper Rockets 01", "Field Notes on Tides", "First Light", "Demo Cartridge"] {
            try openDetails(title)
            try downloadFromDetails()
        }
        let track = try itemID("First Light", in: "music")
        let other = try itemID("Paper Rockets 02", in: "comics")

        // Collections lists them under Offline.
        try openCollections()
        let toolbar = waitFor(element("collections-toolbar"))
        let offline = element("pill-offline")
        for _ in 0..<5 where offline.frame.maxX > toolbar.frame.maxX - 8 { toolbar.swipeLeft() }
        offline.tap()
        XCTAssertTrue(waitFor(element("offline-summary")).label.hasPrefix("Available without a connection: 5 editions"), element("offline-summary").label)
        attachScreenshot("offline-filter")

        // The same data, and a server that does not answer.
        app.terminate()
        launchApp(connected: false, arguments: ["-serverURL", deadServer, "-serverToken", "unused"], defaults: settings, keepData: true)
        waitForShelf()
        waitFor(element("shelf-primary"), timeout: 30)
        attachScreenshot("offline-shelf")

        try read("The Lighthouse Log")
        waitUntil("The page settles", timeout: 30) { pageNumber.value as? String == "ready" }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.45)).tap()
        waitForPage(2)
        leaveReader(bar: "bar-contents")

        try read("Paper Rockets 01")
        waitForPage(1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.45)).tap()
        waitForPage(2)
        // Every page is on the device, not only the ones already seen.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.45)).tap()
        waitForPage(3)
        XCTAssertFalse(element("reader-error").exists)
        leaveReader(bar: "bar-display")

        try read("Field Notes on Tides")
        waitForPage(1)
        XCTAssertFalse(element("reader-error").exists)
        leaveReader(bar: "bar-display")

        // The album plays from its files: the position moves and no error shows.
        try openDetails("First Light")
        let row = waitFor(element("track-\(track)"), timeout: 30)
        for _ in 0..<6 where !row.isHittable { app.swipeUp() }
        row.tap()
        waitFor(miniPlayer)
        element("mini-player-open").tap()
        let elapsed = waitFor(element("now-playing-elapsed"))
        waitUntil("The downloaded track plays: \(elapsed.label)") { self.seconds(elapsed.label) >= 3 }
        XCTAssertFalse(element("playback-error").exists)
        element("play-pause").tap()
        showShelf()

        // The game is still offered to another app.
        try openDetails("Demo Cartridge")
        XCTAssertEqual(element("detail-primary").label, "Play")

        // A comic that was not downloaded says it cannot be read, and the app goes on.
        showShelf()
        try openDetails("Paper Rockets 02")
        waitFor(element("detail-primary")).tap()
        let failed = app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN %@", ["reader-error", "toast", "banner"])).firstMatch
        XCTAssertTrue(failed.waitForExistence(timeout: 30), "Nothing says that \(other) cannot be read offline")
        attachScreenshot("offline-not-downloaded")
    }
}
