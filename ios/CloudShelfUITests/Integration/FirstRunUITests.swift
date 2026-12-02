import XCTest

/// The first run, typed by hand: after the server is saved the shelf must be on screen, drawn,
/// not only present for accessibility.
final class FirstRunUITests: IntegrationUITestCase {
    func testTheShelfIsDrawnAfterSetup() throws {
        launchApp(connected: false)
        let address = waitFor(element(ShellID.serverAddress))
        address.tap()
        address.typeText(Self.serverAddress)
        let token = element(ShellID.serverToken)
        token.tap()
        token.typeText(Self.serverToken)
        element(ShellID.serverSave).tap()
        waitForShelf()
        // Long enough for the system to offer to keep the token as a password, which it must not.
        pause(5)
        waitFor(element("shelf-primary"), timeout: 30)
        pause(1.5)
        attachScreenshot("shelf-after-setup")
        XCTAssertGreaterThan(coloursAtTheFoot(), 3, "The shelf is in the tree but not drawn")

        // Every place of the bar draws too.
        element(ShellID.barCollections).tap()
        waitFor(element("collections-screen"))
        waitFor(element("shelf-library-books"), timeout: 30)
        pause(1)
        attachScreenshot("collections-after-setup")
        XCTAssertGreaterThan(coloursAtTheFoot(), 3, "Collections is not drawn")
    }

    func testTheShelfIsDrawnAfterTheServerIsSavedAgain() throws {
        launchApp()
        waitForShelf()
        element(ShellID.barMore).tap()
        waitFor(element("row-server")).tap()
        waitFor(element(ShellID.serverAddress))
        element(ShellID.serverSave).tap()
        waitForGone(element(ShellID.serverAddress), timeout: 20)
        waitForShelf()
        waitFor(element("shelf-primary"), timeout: 30)
        pause(4)
        attachScreenshot("shelf-after-saving-again")
        XCTAssertGreaterThan(coloursAtTheFoot(), 3, "The shelf is in the tree but not drawn")
    }
}
