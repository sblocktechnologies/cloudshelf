import XCTest

/// The five-place bar, the More panel and the Back order.
final class ShellBarTests: CloudShelfUITestCase {
    func testBarPlacesOpenTheirScreensAndOnlyOneIsLit() {
        launchApp()
        waitForShelf()
        XCTAssertTrue(element(ShellID.barShelf).isSelected)
        for id in [ShellID.barCollections, ShellID.barSearch, ShellID.barActivity, ShellID.barMore] {
            XCTAssertTrue(element(id).exists, id)
            XCTAssertFalse(element(id).isSelected, id)
        }

        element(ShellID.barCollections).tap()
        waitFor(element("collections-screen"))
        XCTAssertTrue(element(ShellID.barCollections).isSelected)
        XCTAssertFalse(element(ShellID.barShelf).isSelected)

        element(ShellID.barSearch).tap()
        waitFor(element(ShellID.searchField))
        XCTAssertTrue(element(ShellID.barSearch).isSelected)
        XCTAssertFalse(element(ShellID.barCollections).isSelected)
        // The keyboard covers the bar, as on Android. Return puts it away.
        element(ShellID.searchField).typeText("\n")

        element(ShellID.barActivity).tap()
        XCTAssertTrue(element(ShellID.barActivity).isSelected)
        waitForGone(element(ShellID.searchField))

        // Collections kept its stack while Activity showed: Search was open over it.
        element(ShellID.barCollections).tap()
        waitFor(element(ShellID.searchField))
        XCTAssertTrue(element(ShellID.barSearch).isSelected)
        // The empty field took the keyboard again.
        element(ShellID.searchField).typeText("\n")

        element(ShellID.barShelf).tap()
        waitForGone(element(ShellID.searchField))
        XCTAssertTrue(element(ShellID.barShelf).isSelected)
    }

    func testMorePanelOpensAboveTheBarAndClosesOnScrimAndOnTheSamePlace() {
        launchApp()
        waitForShelf()
        element(ShellID.barMore).tap()
        waitFor(element(ShellID.morePanel))
        // The open panel takes the light from the screen behind it.
        XCTAssertTrue(element(ShellID.barMore).isSelected)
        XCTAssertFalse(element(ShellID.barShelf).isSelected)
        for row in ["row-theme", "row-cloud-sync", "row-screen-rotation", "row-server", "row-refresh-the-library"] {
            XCTAssertTrue(element(row).exists, row)
        }
        attachScreenshot("more-panel")

        element(ShellID.scrim).tap()
        waitForGone(element(ShellID.morePanel))
        XCTAssertTrue(element(ShellID.barShelf).isSelected)

        element(ShellID.barMore).tap()
        waitFor(element(ShellID.morePanel))
        element(ShellID.barMore).tap()
        waitForGone(element(ShellID.morePanel))

        // Another place closes it too.
        element(ShellID.barMore).tap()
        waitFor(element(ShellID.morePanel))
        element(ShellID.barCollections).tap()
        waitForGone(element(ShellID.morePanel))
        waitFor(element("collections-screen"))
    }

    func testMorePanelSettings() {
        launchApp()
        waitForShelf()
        element(ShellID.barMore).tap()
        waitFor(element(ShellID.morePanel))

        // Theme: the row steps to the next choice, a chip picks one directly.
        let theme = element("row-theme")
        XCTAssertEqual(theme.value as? String, "Follow System")
        theme.tap()
        XCTAssertEqual(theme.value as? String, "Daylight")
        element("theme-night").tap()
        XCTAssertEqual(theme.value as? String, "Night")
        XCTAssertTrue(element("theme-night").isSelected)
        attachScreenshot("more-panel-night")

        // The development server is plain HTTP, which offers no sync.
        XCTAssertEqual(element("row-cloud-sync").value as? String, "Unavailable")
        XCTAssertEqual(element("sync-caption").label, "Cloud sync needs an HTTPS server address.")

        let rotation = element("row-screen-rotation")
        XCTAssertEqual(rotation.value as? String, "Follow System")
        rotation.tap()
        XCTAssertEqual(rotation.value as? String, "Lock current")
        rotation.tap()
        XCTAssertEqual(rotation.value as? String, "Follow System")

        XCTAssertEqual(element("row-server").value as? String, "127.0.0.1")

        // Refresh closes the panel first.
        element("row-refresh-the-library").tap()
        waitForGone(element(ShellID.morePanel))
    }

    /// "Lock current" keeps the screen as it is while the device turns, on an iPad too.
    func testLockCurrentKeepsTheScreenThroughATurn() {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        launchApp()
        waitForShelf()
        XCTAssertLessThan(app.frame.width, app.frame.height)
        element(ShellID.barMore).tap()
        let rotation = waitFor(element("row-screen-rotation"))
        rotation.tap()
        XCTAssertEqual(rotation.value as? String, "Lock current")
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 2)
        XCTAssertLessThan(app.frame.width, app.frame.height, "the locked screen turned")
        attachScreenshot("rotation-locked")
        // Follow System again: the screen turns with the device from its next turn.
        rotation.tap()
        XCTAssertEqual(rotation.value as? String, "Follow System")
        XCUIDevice.shared.orientation = .portrait
        XCUIDevice.shared.orientation = .landscapeLeft
        for _ in 0..<20 where app.frame.width <= app.frame.height { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
    }

    /// An address without a token is not a server yet: setup shows, with the address filled in.
    func testASavedServerWithoutATokenShowsSetup() {
        launchApp(connected: false, arguments: ["-serverURL", Self.serverAddress])
        let address = waitFor(element(ShellID.serverAddress))
        XCTAssertEqual(address.value as? String, Self.serverAddress)
        XCTAssertFalse(element(ShellID.barShelf).exists)
    }

    func testServerRowOpensSetupPrefilledWithBack() {
        launchApp()
        waitForShelf()
        element(ShellID.barMore).tap()
        waitFor(element("row-server")).tap()
        let address = waitFor(element(ShellID.serverAddress))
        XCTAssertEqual(address.value as? String, Self.serverAddress)
        // Back only, as on Android: the screen has no title of its own.
        XCTAssertFalse(app.staticTexts["Server"].exists)
        attachScreenshot("server-from-more")
        element(ShellID.back).tap()
        waitForGone(element(ShellID.serverAddress))
        waitForShelf()
    }

    func testMissingCollectionAndItemShowBack() {
        launchApp(arguments: ["-route", "library:no-such-collection"])
        waitFor(app.staticTexts["Collection unavailable"])
        XCTAssertTrue(app.staticTexts["This collection may have been moved or removed."].exists)
        element("missing-back").tap()
        waitForGone(app.staticTexts["Collection unavailable"])
        XCTAssertTrue(element(ShellID.barShelf).isSelected)

        // The same screen as every other missing route, with its filled Back button.
        launchApp(arguments: ["-route", "item:no-such-item"])
        waitFor(app.staticTexts["Item unavailable"])
        XCTAssertTrue(app.staticTexts["This edition may have been moved or removed."].exists)
        element("missing-back").tap()
        waitForGone(app.staticTexts["Item unavailable"])
        XCTAssertTrue(element(ShellID.barShelf).isSelected)
    }
}
