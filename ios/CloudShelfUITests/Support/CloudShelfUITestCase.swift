import XCTest

/// The base of every UI test. It launches the app connected to the development server
/// (`tools/ios-dev-server.sh`), with a new data folder and fresh settings for each test.
///
/// Where the server and token come from, first match wins:
/// - `CLOUDSHELF_UITEST_SERVER`: the address. Default `http://127.0.0.1:8791`.
/// - `CLOUDSHELF_UITEST_TOKEN`: the token itself.
/// - `CLOUDSHELF_UITEST_TOKEN_FILE`: a file that holds the token.
/// - `.local/ios-dev/token` in this checkout, found from this file's own path.
///
/// `xcodebuild` hands a variable to the test runner when its name starts with `TEST_RUNNER_`,
/// as in `TEST_RUNNER_CLOUDSHELF_UITEST_TOKEN_FILE=/path/token xcodebuild test …`.
///
/// Each area keeps its tests in its own folder under `ios/CloudShelfUITests/`. A subclass needs
/// no annotation: it is on the main actor because this class is.
@MainActor
class CloudShelfUITestCase: XCTestCase {
    /// The app under test. Set by `launchApp`.
    private(set) var app: XCUIApplication!
    /// The data folder of the current launch (`CLOUDSHELF_DATA_DIR`). Removed after the test.
    private(set) var dataDirectory: URL?
    /// Set by a test that makes highlights: the book, and the highlights it had before. The tear
    /// down deletes the rest from the server once the app has ended.
    var highlightsToRemove: (book: String, kept: Set<String>)?

    override func setUp() async throws {
        continueAfterFailure = false
    }

    /// Ends the app and removes its data folder. This is the plain tear down on purpose. When a
    /// test fails, XCTest runs the tear down from inside the failing call. In an `async` test that
    /// call is on the main actor, so an `async` tear down that needs the main actor waits for
    /// ever. A subclass that cleans up should use `addTeardownBlock` with a plain closure or
    /// override this method, not `tearDown() async`.
    nonisolated override func tearDown() {
        // XCTest calls this on the main thread.
        nonisolated(unsafe) let test = self
        MainActor.assumeIsolated {
            test.app?.terminate()
            if let leftover = test.highlightsToRemove { test.deleteServerHighlights(leftover.book, keeping: leftover.kept) }
            if let folder = test.dataDirectory { try? FileManager.default.removeItem(at: folder) }
        }
        super.tearDown()
    }

    /// Kept off the main actor so a failed `async` test can pass through it. See `tearDown()`.
    nonisolated override func tearDown() async throws {}

    /// Launches the app and returns it.
    /// - Parameters:
    ///   - connected: false starts with no server, so the setup screen shows.
    ///   - arguments: extra launch arguments, such as `["-openItem", id]`.
    ///   - defaults: settings for this run only, passed as `-key value`.
    ///   - environment: extra environment for the app.
    ///   - keepData: true reuses the data folder and settings of the previous launch in this test.
    @discardableResult
    func launchApp(connected: Bool = true, arguments: [String] = [], defaults: [String: String] = [:],
                   environment: [String: String] = [:], keepData: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        if !keepData || dataDirectory == nil {
            if let dataDirectory { try? FileManager.default.removeItem(at: dataDirectory) }
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("cloudshelf-uitest-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            dataDirectory = directory
            // The app clears its saved settings when it sees this. See `LaunchArguments.resetsSettings`.
            app.launchArguments += ["-uiTestReset", "YES"]
        }
        app.launchEnvironment["CLOUDSHELF_DATA_DIR"] = dataDirectory?.path
        // Tests never sound. See `AudioMute`.
        app.launchArguments += ["-uiTest", "YES", "-muteAudio", "YES"]
        if connected {
            app.launchArguments += ["-serverURL", Self.serverAddress, "-serverToken", Self.serverToken]
        }
        for (key, value) in defaults.sorted(by: { $0.key < $1.key }) { app.launchArguments += ["-\(key)", value] }
        app.launchArguments += arguments
        app.launchEnvironment.merge(environment) { _, new in new }
        app.launch()
        self.app = app
        return app
    }

    // MARK: Server

    static var serverAddress: String {
        ProcessInfo.processInfo.environment["CLOUDSHELF_UITEST_SERVER"] ?? "http://127.0.0.1:8791"
    }

    static var serverToken: String {
        let environment = ProcessInfo.processInfo.environment
        if let token = environment["CLOUDSHELF_UITEST_TOKEN"], !token.isEmpty { return token }
        let file = environment["CLOUDSHELF_UITEST_TOKEN_FILE"].map { URL(fileURLWithPath: $0) } ?? checkoutTokenFile
        let token = (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        XCTAssertFalse(token.isEmpty, "No server token. Start tools/ios-dev-server.sh or set CLOUDSHELF_UITEST_TOKEN_FILE.")
        return token
    }

    /// `.local/ios-dev/token`, three folders up from this file. The simulator reads the Mac's files.
    private static var checkoutTokenFile: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".local/ios-dev/token")
    }

    /// GET on the development server's API, for tests that need an item ID. Returns the `data` member.
    func serverJSON(_ path: String) async throws -> Any {
        var request = URLRequest(url: URL(string: Self.serverAddress + path)!)
        request.setValue("Bearer \(Self.serverToken)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: request)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return object?["data"] ?? NSNull()
    }

    /// The items of one of the server's libraries, for a test that is not `async`: a failed async test does not get through tear down.
    func serverItems(_ library: String) throws -> [[String: Any]] {
        var request = URLRequest(url: URL(string: Self.serverAddress + "/api/v1/libraries/\(library)/items")!)
        request.setValue("Bearer \(Self.serverToken)", forHTTPHeaderField: "Authorization")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var body: Data?
        URLSession.shared.dataTask(with: request) { data, _, _ in
            body = data
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 20)
        let root = body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        return try XCTUnwrap((root?["data"] as? [String: Any])?["items"] as? [[String: Any]], "The server did not list \(library)")
    }

    /// One request to the development server that blocks until it is answered. Returns the body, or nil.
    @discardableResult
    func serverRequest(_ method: String, _ path: String, json body: Any? = nil) -> Data? {
        var request = URLRequest(url: URL(string: Self.serverAddress + path)!)
        request.httpMethod = method
        request.setValue("Bearer \(Self.serverToken)", forHTTPHeaderField: "Authorization")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var answer: Data?
        URLSession.shared.dataTask(with: request) { data, _, _ in
            answer = data
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 20)
        return answer
    }

    /// A book's highlights on the server that are not deleted.
    func serverHighlights(_ bookID: String) -> [[String: Any]] {
        let root = serverRequest("GET", "/api/v1/books/\(bookID)/annotations").flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let rows = root?["data"] as? [[String: Any]] ?? (root?["data"] as? [String: Any])?["annotations"] as? [[String: Any]] ?? []
        return rows.filter { $0["deletedAt"] == nil || $0["deletedAt"] is NSNull }
    }

    /// Deletes highlights on the server, as a device does: the same record with its deletion time.
    /// A test that makes a highlight removes it, because every test and both simulators share the server.
    func deleteServerHighlights(_ bookID: String, keeping kept: Set<String>) {
        for var row in serverHighlights(bookID) {
            guard let id = row["id"] as? String, !kept.contains(id) else { continue }
            row["deletedAt"] = ISO8601DateFormatter().string(from: Date())
            serverRequest("PUT", "/api/v1/books/\(bookID)/annotations/\(id)", json: row)
        }
    }

    // MARK: Finding and waiting

    /// Any element with this accessibility identifier, whatever its kind.
    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Waits for the element and fails the test if it does not appear.
    @discardableResult
    func waitFor(_ element: XCUIElement, timeout: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "\(element) did not appear", file: file, line: line)
        return element
    }

    /// Waits until the element is gone and fails the test if it stays.
    func waitForGone(_ element: XCUIElement, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForNonExistence(timeout: timeout), "\(element) did not go away", file: file, line: line)
    }

    /// Waits for the shelf: the bar is up and the catalog has loaded.
    func waitForShelf(timeout: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line) {
        waitFor(element(ShellID.barShelf), timeout: timeout, file: file, line: line)
    }

    /// Saves a screenshot with the test's results.
    func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

/// Accessibility identifiers of the shell's controls. The app sets the same strings.
enum ShellID {
    static let barShelf = "bar-shelf"
    static let barCollections = "bar-collections"
    static let barSearch = "bar-search"
    static let barActivity = "bar-activity"
    static let barMore = "bar-more"
    static let morePanel = "panel-more"
    static let scrim = "panel-scrim"
    static let back = "nav-back"
    static let searchField = "search-field"
    static let serverAddress = "server-address"
    static let serverToken = "server-token"
    static let serverSave = "server-save"
    static let serverError = "server-error"
}
