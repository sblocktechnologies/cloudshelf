import XCTest

/// The server setup screen: Android's rules and messages, then the shelf.
final class ServerSetupUITests: CloudShelfUITestCase {
    func testChecksTheAddressAndTokenThenConnects() {
        launchApp(connected: false)
        let address = waitFor(element(ShellID.serverAddress))
        let token = element(ShellID.serverToken)
        let save = element(ShellID.serverSave)
        XCTAssertTrue(app.staticTexts["Connect to your server"].exists)
        attachScreenshot("server-setup")

        save.tap()
        XCTAssertEqual(waitFor(element(ShellID.serverError)).label, "Enter a server address, such as https://example.ts.net:8765.")

        address.tap()
        address.typeText(Self.serverAddress)
        // Typing clears the error.
        waitForGone(element(ShellID.serverError))
        save.tap()
        XCTAssertEqual(waitFor(element(ShellID.serverError)).label, "Enter the server's access token.")

        token.tap()
        token.typeText("not-the-token")
        save.tap()
        XCTAssertEqual(waitFor(element(ShellID.serverError)).label,
                       "The server didn't accept this access token. Check the token in the server's config.")

        token.tap()
        token.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20))
        token.typeText(Self.serverToken + "\n")
        // Done on the token field submits. The app starts over with the server and shows the shelf.
        waitForShelf()
        XCTAssertFalse(element(ShellID.serverAddress).exists)
    }

    func testAnUnreachableServerSaysSo() {
        launchApp(connected: false)
        let address = waitFor(element(ShellID.serverAddress))
        address.tap()
        address.typeText("http://127.0.0.1:9")
        let token = element(ShellID.serverToken)
        token.tap()
        token.typeText("t")
        element(ShellID.serverSave).tap()
        XCTAssertEqual(waitFor(element(ShellID.serverError)).label,
                       "Couldn't reach http://127.0.0.1:9. Check the address and that the server is running.")
    }
}
