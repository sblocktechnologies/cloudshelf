import XCTest

/// Writes pictures of the shelf and the details page, upright and on its side, for review against
/// the Android layouts. It runs only when `SHELF_SHOTS` names a folder
/// (`TEST_RUNNER_SHELF_SHOTS=/path xcodebuild test …`).
final class ShelfScreenshotTests: CloudShelfUITestCase {
    private var folder: URL?

    private func save(_ name: String) {
        guard let folder else { return }
        Thread.sleep(forTimeInterval: 1.2)
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        let side = XCUIDevice.shared.orientation.isLandscape ? "landscape" : "portrait"
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appendingPathComponent("\(device)-\(side)-\(name).png"))
    }

    private func spine(_ title: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'spine-' AND label BEGINSWITH %@", title)).firstMatch
    }

    private func select(_ title: String) {
        let target = spine(title)
        // An edition past the window's edge is reached by dragging, as a finger would.
        var tries = 0
        while !(target.exists && target.frame.maxX > 12 && target.frame.maxX < app.frame.width - 4), tries < 12 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.45))
            let back = target.exists && target.frame.maxX < app.frame.width / 2
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: back ? 70 : -70, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.1)
            tries += 1
        }
        if target.exists, !target.label.contains("cover revealed") {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: target.frame.maxX - 4, dy: target.frame.maxY - 30)).tap()
        }
        Thread.sleep(forTimeInterval: 0.8)
    }

    private func details(_ title: String, _ name: String) {
        select(title)
        element("shelf-details").tap()
        waitFor(element("detail-title"))
        // Stop the opening turn at its rest pose for the picture.
        Thread.sleep(forTimeInterval: 8)
        save("details-\(name)")
        element("detail-scroll").swipeUp()
        save("details-\(name)-scrolled")
        element("nav-back").tap()
        waitFor(element("collection-filter"))
    }

    private func pictures() {
        waitFor(element("collection-filter"), timeout: 30)
        Thread.sleep(forTimeInterval: 3)
        save("shelf")
        select("Sine Waves")
        save("shelf-album")
        select("Demo Cartridge")
        save("shelf-game")
        element("collection-filter").tap()
        waitFor(element("collection-menu"))
        save("shelf-menu")
        element("collection-option-all").tap()
        details("The Lighthouse Log", "book")
        details("Sine Waves", "album")
        details("Sample Show", "series")
        details("Demo Cartridge", "game")
        details("Demo Notebook", "notebook")
    }

    func testPictures() throws {
        guard let path = ProcessInfo.processInfo.environment["SHELF_SHOTS"], !path.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_SHELF_SHOTS to a folder to write the pictures.")
        }
        folder = URL(fileURLWithPath: path, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder!, withIntermediateDirectories: true)
        XCUIDevice.shared.orientation = .portrait
        launchApp()
        waitForShelf()
        pictures()
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 2)
        pictures()
        XCUIDevice.shared.orientation = .portrait
    }
}
