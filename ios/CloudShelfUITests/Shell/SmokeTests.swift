import XCTest

final class SmokeTests: CloudShelfUITestCase {
    /// The app starts connected to the development server and shows the shelf, not server setup.
    func testLaunchesConnected() {
        launchApp()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        XCTAssertFalse(element(ShellID.serverAddress).waitForExistence(timeout: 3))
    }

    /// With no server the setup screen shows.
    func testFirstRunShowsServerSetup() {
        launchApp(connected: false)
        waitFor(element(ShellID.serverAddress))
        waitFor(element(ShellID.serverSave))
    }
}
