import XCTest

/// The links the widgets use, opened the way the system opens them, and the reader that comes
/// back after the app was ended behind the user's back.
final class DeepLinkUITests: CloudShelfUITestCase {
    private func itemID(in library: String, titled title: String? = nil) async throws -> String {
        let data = try await serverJSON("/api/v1/libraries/\(library)/items") as? [String: Any]
        let items = data?["items"] as? [[String: Any]] ?? []
        let item = title.map { wanted in items.first { $0["title"] as? String == wanted } } ?? items.first
        return try XCTUnwrap(item?["id"] as? String, "No item in the demo library \(library)")
    }

    private func bookID() async throws -> String {
        let data = try await serverJSON("/api/v1/libraries/books/items") as? [String: Any]
        let items = data?["items"] as? [[String: Any]] ?? []
        let epub = items.first { item in
            (item["files"] as? [[String: Any]] ?? []).contains { ($0["name"] as? String)?.hasSuffix(".epub") == true }
        }
        return try XCTUnwrap(epub?["id"] as? String, "No EPUB in the demo library")
    }

    private func open(_ link: String) {
        XCUIDevice.shared.system.open(URL(string: link)!)
        confirmOpen(timeout: 1.5)
    }

    /// The simulator asks "Open in CloudShelf?" before it hands a link over.
    @discardableResult
    private func confirmOpen(timeout: TimeInterval) -> Bool {
        let button = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Open"]
        guard button.waitForExistence(timeout: timeout) else { return false }
        button.tap()
        return true
    }

    // MARK: With a script beside the run

    private let token = UUID().uuidString

    /// `TEST_RUNNER_LINK_STEPS=/folder` turns the two tests below on. A script beside the run does
    /// what a test cannot: it sends links with `xcrun simctl openurl` and ends the app the way the
    /// system does. The test writes a file named after what it wants and waits for `<name>.done`.
    /// `tools/ios-link-tests.sh` is that script.
    private func ask(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        guard let folder = ProcessInfo.processInfo.environment["LINK_STEPS"] else { throw XCTSkip("Needs LINK_STEPS and the script that serves it") }
        let request = URL(fileURLWithPath: folder).appendingPathComponent("\(token).\(name)")
        try Data().write(to: request)
        let done = request.appendingPathExtension("done")
        for _ in 0..<120 where !FileManager.default.fileExists(atPath: done.path) { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: done.path), "Nothing served \(name)", file: file, line: line)
    }

    private func shot(_ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["WIDGET_SHOTS"], !folder.isEmpty else { return }
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(device)-\(name).png"))
    }

    /// Each link, sent by `simctl openurl`: book, app, library, a game not on the device, a track, an unknown link.
    func testLinksSentBySimctl() async throws {
        try ask("hello")
        launchApp(defaults: ["epub_reader.swipeHintShown": "YES", "epub_reader.swipeHintShown.rtl": "YES"])
        waitForShelf()
        func link(_ name: String, check: () -> Void) throws {
            try ask("link-\(name)")
            // The simulator asks about the first link only. A message stays four seconds.
            confirmOpen(timeout: name == "open-book" ? 3 : 1)
            check()
            try shot("link-\(name)")
        }
        try link("open-book") { waitFor(pageNumber, timeout: 40) }
        try link("app") { XCTAssertTrue(pageNumber.waitForExistence(timeout: 5)) }
        try link("library") { waitForGone(pageNumber); waitForShelf() }
        try link("open-game") { XCTAssertEqual(waitFor(element("toast")).label, "Open More details for available actions") }
        // A track plays its album and shows Now Playing, whose second place is Queue.
        try link("open-track") { waitFor(app.buttons["Queue"].firstMatch, timeout: 20) }
        try link("unknown") { XCTAssertTrue(element(ShellID.barShelf).waitForExistence(timeout: 5)) }
    }

    /// The system ends the app with a book open: the next launch shows the book. A book the user
    /// closed stays closed. The script ends the process, as the system does with a suspended app.
    func testTheOpenReaderComesBackAfterTheSystemEndsTheApp() async throws {
        try ask("hello")
        let id = try await bookID()
        let defaults = ["epub_reader.swipeHintShown": "YES", "epub_reader.swipeHintShown.rtl": "YES"]
        launchApp(defaults: defaults)
        waitForShelf()
        open("cloudshelf://open/\(id)")
        waitFor(pageNumber, timeout: 40)
        func leaveAndEnd(_ step: String) async throws {
            XCUIDevice.shared.press(.home)
            try await Task.sleep(for: .seconds(3))
            try ask(step)
            XCTAssertTrue(app.wait(for: .notRunning, timeout: 10), "The app was not ended")
        }
        try await leaveAndEnd("kill-1")
        launchApp(defaults: defaults, keepData: true)
        waitFor(pageNumber, timeout: 40)
        try shot("restored-reader")

        open("cloudshelf://library")
        waitForGone(pageNumber)
        try await leaveAndEnd("kill-2")
        launchApp(defaults: defaults, keepData: true)
        waitForShelf()
        XCTAssertFalse(pageNumber.waitForExistence(timeout: 4), "A closed book came back")
    }

    private var pageNumber: XCUIElement { element("page-number") }

    func testAnOpenLinkOpensTheReaderAndALibraryLinkReturnsToTheShelf() async throws {
        let id = try await bookID()
        launchApp(defaults: ["epub_reader.swipeHintShown": "YES", "epub_reader.swipeHintShown.rtl": "YES"])
        waitForShelf()
        open("cloudshelf://open/\(id)")
        waitFor(pageNumber, timeout: 40)
        attachScreenshot("link-open")
        // The widgets' Open only brings the app forward: the book stays.
        open("cloudshelf://app")
        XCTAssertTrue(pageNumber.waitForExistence(timeout: 5))
        open("cloudshelf://library")
        waitForGone(pageNumber)
        waitForShelf()
    }

    func testALinkToWhatCannotOpenHereSaysSoAndStaysOnTheShelf() async throws {
        // The demo game is not on the device.
        let id = try await itemID(in: "games")
        launchApp()
        waitForShelf()
        open("cloudshelf://open/\(id)")
        let toast = waitFor(element("toast"))
        XCTAssertEqual(toast.label, "Open More details for available actions")
        XCTAssertTrue(element(ShellID.barShelf).exists)
        // An unknown item and an unknown link do nothing.
        open("cloudshelf://open/no-such-item")
        open("cloudshelf://settings")
        XCTAssertTrue(element(ShellID.barShelf).waitForExistence(timeout: 3))
        XCTAssertFalse(pageNumber.exists)
    }
}
