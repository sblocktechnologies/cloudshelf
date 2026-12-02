import XCTest

/// The Activity screens against the development server's demo library: the overview, one item's
/// screen, adding, editing and deleting a session by hand, and the live timer's strip.
///
/// Most tests start from sessions written into the app's data folder and pass `-activityLocal YES`,
/// so nothing they do reaches the shared server. One test syncs a session and removes it again.
/// `TEST_RUNNER_ACTIVITY_SHOTS=/folder` makes the tests write pictures there, named by device.
final class ActivityUITests: CloudShelfUITestCase {
    private var folder: URL?
    /// The note of the one session a test sends to the server. Tear down removes what carries it.
    private var marker: String?

    /// Plain, not `async`: an async tear down does not come back after a failed async test.
    nonisolated override func tearDown() {
        nonisolated(unsafe) let test = self
        MainActor.assumeIsolated {
            // The safety net of the sync test: tombstone anything it left on the server.
            if let marker = test.marker {
                for row in (Self.send("GET", "/api/v1/activity/sessions")?["data"] as? [[String: Any]]) ?? []
                where row["note"] as? String == marker && row["deletedAt"] == nil {
                    var deleted = row
                    deleted["deletedAt"] = ISO8601DateFormatter().string(from: Date())
                    _ = Self.send("PUT", "/api/v1/activity/sessions/\(row["id"] as? String ?? "")", body: deleted)
                }
            }
            if let folder = test.folder { try? FileManager.default.removeItem(at: folder) }
        }
        super.tearDown()
    }

    /// A request to the development server that blocks until it is answered.
    private static func send(_ method: String, _ path: String, body: [String: Any]? = nil) -> [String: Any]? {
        var request = URLRequest(url: URL(string: serverAddress + path)!)
        request.httpMethod = method
        request.setValue("Bearer \(serverToken)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: [String: Any]?
        URLSession.shared.dataTask(with: request) { data, _, _ in
            result = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 20)
        return result
    }

    // MARK: Server and seed

    /// A request to the development server, without `async`: a failed async test does not get through tear down.
    private func request(_ path: String) -> Any? {
        var request = URLRequest(url: URL(string: Self.serverAddress + path)!)
        request.setValue("Bearer \(Self.serverToken)", forHTTPHeaderField: "Authorization")
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var data: Data?
        URLSession.shared.dataTask(with: request) { received, _, _ in
            data = received
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 20)
        return (data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any])?["data"]
    }

    private func serverSessions() -> [[String: Any]] { request("/api/v1/activity/sessions") as? [[String: Any]] ?? [] }

    private func items(_ library: String) -> [[String: Any]] {
        (request("/api/v1/libraries/\(library)/items") as? [String: Any])?["items"] as? [[String: Any]] ?? []
    }

    private func itemID(_ library: String, _ title: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        try XCTUnwrap(items(library).first { $0["title"] as? String == title }?["id"] as? String,
                      "The demo library has no \(title)", file: file, line: line)
    }

    private struct Seed {
        var id: String
        var item: String
        var title: String
        var kind: String
        var start: Date
        var seconds: Int
        var source = "automatic"
    }

    /// Launches on Activity with these sessions already on the device and nothing sent to the server.
    private func launch(seeded seeds: [Seed], arguments: [String] = ["-tab", "activity"]) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cloudshelf-activity-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        folder = directory
        let formatter = ISO8601DateFormatter()
        let sessions: [[String: Any]] = seeds.map { seed in
            ["id": seed.id, "itemId": seed.item, "itemTitle": seed.title, "kind": seed.kind,
             "startedAt": formatter.string(from: seed.start), "endedAt": formatter.string(from: seed.start.addingTimeInterval(TimeInterval(seed.seconds))),
             "timezoneOffsetMinutes": 0, "activeSeconds": seed.seconds, "source": seed.source, "deviceId": "seed-device", "note": "", "revision": 1]
        }
        let saved: [String: Any] = ["sessions": sessions, "pending": [String]()]
        try? JSONSerialization.data(withJSONObject: saved).write(to: directory.appendingPathComponent("activity.json"))
        launchApp(arguments: arguments + ["-activityLocal", "YES"], environment: ["CLOUDSHELF_DATA_DIR": directory.path])
    }

    /// Noon today, so a seeded session never straddles midnight while the test runs in daytime.
    private var noon: Date { Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())! }

    private func shot(_ name: String) {
        attachScreenshot(name)
        guard let path = ProcessInfo.processInfo.environment["ACTIVITY_SHOTS"], !path.isEmpty else { return }
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: directory.appendingPathComponent("\(device)-\(name).png"))
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            Thread.sleep(forTimeInterval: 0.3)
        }
        XCTFail("Timed out waiting for \(what)", file: file, line: line)
    }

    private func label(_ identifier: String) -> String { element(identifier).label }

    /// Scrolls the screen until the element can be tapped.
    private func reveal(_ element: XCUIElement) {
        var tries = 0
        while !(element.exists && element.isHittable) && tries < 8 {
            app.swipeUp()
            tries += 1
        }
    }

    /// The demo sessions: two readings of one book, two tracks of one album, a game eight days ago.
    private func demoSeeds() throws -> (seeds: [Seed], book: String, track: String) {
        let book = try itemID("books", "The Lighthouse Log")
        let tracks = items("music").filter { (($0["media"] as? [String: Any])?["music"] as? [String: Any])?["album"] as? String == "Night Signals" }
        let first = try XCTUnwrap(tracks.first?["id"] as? String, "The demo library has no Night Signals album")
        let second = try XCTUnwrap(tracks.dropFirst().first?["id"] as? String, "Night Signals needs two tracks")
        let game = try itemID("games", "Demo Cartridge")
        let seeds = [
            Seed(id: "seed-session-book-0001", item: book, title: "The Lighthouse Log", kind: "read", start: noon.addingTimeInterval(-3 * 3600), seconds: 3600),
            Seed(id: "seed-session-book-0002", item: book, title: "The Lighthouse Log", kind: "read", start: noon.addingTimeInterval(-1 * 3600), seconds: 1500, source: "manual"),
            Seed(id: "seed-session-book-0003", item: book, title: "The Lighthouse Log", kind: "read", start: noon.addingTimeInterval(-40 * 86_400), seconds: 1800),
            Seed(id: "seed-session-song-0001", item: first, title: tracks[0]["title"] as? String ?? "Track", kind: "listen", start: noon.addingTimeInterval(-5 * 3600), seconds: 900),
            Seed(id: "seed-session-song-0002", item: second, title: tracks[1]["title"] as? String ?? "Track", kind: "listen", start: noon.addingTimeInterval(-6 * 3600), seconds: 600),
            Seed(id: "seed-session-game-0001", item: game, title: "Demo Cartridge", kind: "play", start: noon.addingTimeInterval(-8 * 86_400), seconds: 5400, source: "timer"),
        ]
        return (seeds, book, first)
    }

    // MARK: Tests

    func testOverviewShowsThePeriodItsTotalsAndItsSessions() throws {
        let demo = try demoSeeds()
        launch(seeded: demo.seeds)
        waitFor(element("activity-screen"))
        XCTAssertEqual(label("activity-title"), "Activity")
        XCTAssertEqual(label("activity-period-name"), "This week")
        XCTAssertTrue(element("activity-chart").exists)
        XCTAssertEqual(element("activity-bar-0").exists, true)
        XCTAssertFalse(element("activity-bar-7").exists, "A week has seven bars")
        shot("overview-week")

        // The day: six bars, and today's four sessions.
        element("activity-period-day").tap()
        XCTAssertEqual(label("activity-period-name"), "This day")
        XCTAssertEqual(label("activity-total"), "1h 50m")
        XCTAssertTrue(element("activity-bar-5").exists)
        XCTAssertFalse(element("activity-bar-6").exists, "A day has six bars")
        XCTAssertTrue(element("activity-bar-2").label.hasPrefix("8am: "))
        XCTAssertTrue(element("activity-kind-read").label.contains("1h 25m"))
        XCTAssertTrue(element("activity-kind-listen").label.contains("25m"))
        XCTAssertFalse(element("activity-kind-play").exists)
        XCTAssertTrue(element("activity-top-\(demo.book)").label.contains("77%"))
        shot("overview-day")

        // A step back: the name loses "This", and yesterday is empty.
        element("activity-previous").tap()
        XCTAssertEqual(label("activity-period-name"), "Day")
        XCTAssertEqual(label("activity-total"), "<1m")
        XCTAssertEqual(label("activity-comparison"), "Add time or open something from your shelf")
        element("activity-next").tap()
        XCTAssertEqual(label("activity-comparison"), "4 tracked sessions")

        // The year holds everything.
        element("activity-period-year").tap()
        XCTAssertEqual(label("activity-period-name"), "This year")
        XCTAssertEqual(label("activity-total"), "3h 50m")
        XCTAssertTrue(element("activity-bar-11").exists)
        XCTAssertTrue(element("activity-kind-play").label.contains("1h 30m"))
        shot("overview-year")
        reveal(element("activity-session-seed-session-game-0001"))
        XCTAssertTrue(element("activity-session-seed-session-game-0001").label.contains("Timer"))
        XCTAssertTrue(element("activity-session-seed-session-book-0002").exists)
        shot("overview-sessions")

        // A month has a bar for each day.
        app.swipeDown()
        app.swipeDown()
        element("activity-period-month").tap()
        XCTAssertEqual(label("activity-period-name"), "This month")
        XCTAssertTrue(element("activity-bar-27").exists)
        shot("overview-month")
    }

    func testATapOnABarFiltersTheSessionList() throws {
        let demo = try demoSeeds()
        launch(seeded: demo.seeds)
        waitFor(element("activity-screen"))
        element("activity-period-month").tap()
        let today = Calendar.current.component(.day, from: Date())
        try XCTSkipIf(today < 10, "Needs the seeded game of eight days ago in this month")
        reveal(element("activity-sessions-title"))
        XCTAssertEqual(label("activity-sessions-title"), "Recent sessions")
        XCTAssertTrue(element("activity-session-seed-session-game-0001").exists)
        app.swipeDown()
        app.swipeDown()
        element("activity-bar-\(today - 1)").tap()
        reveal(element("activity-sessions-title"))
        XCTAssertTrue(label("activity-sessions-title").hasPrefix("Sessions · "))
        XCTAssertFalse(element("activity-session-seed-session-game-0001").exists)
        XCTAssertTrue(element("activity-session-seed-session-book-0001").exists)
        shot("overview-bar-filter")
        app.swipeDown()
        app.swipeDown()
        element("activity-bar-\(today - 1)").tap()
        reveal(element("activity-sessions-title"))
        XCTAssertEqual(label("activity-sessions-title"), "Recent sessions")
    }

    func testItemScreenCoversAnAlbumAndOpensTheEditor() throws {
        let demo = try demoSeeds()
        launch(seeded: demo.seeds)
        waitFor(element("activity-screen"))
        element("activity-period-day").tap()

        // A book: three sessions, so the heat map shows.
        reveal(element("activity-top-\(demo.book)"))
        element("activity-top-\(demo.book)").tap()
        waitFor(element("item-activity-screen"))
        XCTAssertEqual(label("item-activity-title"), "The Lighthouse Log")
        XCTAssertEqual(label("item-activity-all"), "1h 55m all time")
        XCTAssertTrue(element("item-activity-sessions").label.contains("3"))
        XCTAssertTrue(element("item-activity-average").label.contains("38m"))
        XCTAssertTrue(element("item-activity-streak").label.contains("1 days"))
        XCTAssertTrue(element("activity-trend").exists)
        XCTAssertTrue(element("activity-heat-map").exists)
        shot("item-book")

        // Add time from here: the item is already chosen.
        element("item-activity-add").tap()
        waitFor(element("activity-editor"))
        XCTAssertEqual(label("activity-editor-title"), "Add time")
        XCTAssertEqual(label("activity-editor-item"), "The Lighthouse Log")
        element(ShellID.back).tap()
        waitFor(element("item-activity-screen"))
        element(ShellID.back).tap()
        waitFor(element("activity-screen"))

        // A track: the screen is its album's, with both tracks' sessions, and no heat map under three.
        reveal(element("activity-top-\(demo.track)"))
        element("activity-top-\(demo.track)").tap()
        waitFor(element("item-activity-screen"))
        XCTAssertEqual(label("item-activity-title"), "Night Signals")
        XCTAssertEqual(label("item-activity-all"), "25m all time")
        XCTAssertTrue(element("item-activity-sessions").label.contains("2"))
        XCTAssertFalse(element("activity-heat-map").exists)
        shot("item-album")
    }

    func testAddingEditingAndDeletingASessionByHand() throws {
        let book = try itemID("books", "Field Notes on Tides")
        launch(seeded: [])
        waitFor(element("activity-empty"))
        XCTAssertEqual(label("activity-comparison"), "Add time or open something from your shelf")
        shot("overview-empty")

        // Add: nothing chosen, so Save is off until an item is picked.
        element("activity-empty-add").tap()
        waitFor(element("activity-editor"))
        XCTAssertEqual(label("activity-editor-title"), "Add time")
        XCTAssertEqual(label("activity-editor-item"), "Choose an item")
        XCTAssertFalse(element("activity-save").isEnabled)
        XCTAssertEqual(label("activity-duration"), "1h 00m")
        XCTAssertEqual(label("activity-date-value"), "Today")
        shot("editor-empty")
        element("activity-editor-choose").tap()
        waitFor(element("activity-item-picker"))
        let field = element(ShellID.searchField)
        field.tap()
        field.typeText("tides")
        shot("editor-picker")
        waitFor(element("activity-pick-\(book)")).tap()
        waitForGone(element("activity-item-picker"))
        XCTAssertEqual(label("activity-editor-item"), "Field Notes on Tides")

        // Duration: a quick button, then the stepper.
        element("activity-quick-30").tap()
        XCTAssertEqual(label("activity-duration"), "30m")
        element("activity-plus").tap()
        XCTAssertEqual(label("activity-duration"), "35m")
        element("activity-minus").tap()
        XCTAssertTrue(element("activity-save").label.contains("Save 30m"))

        // The pickers open and close.
        element("activity-end").tap()
        waitFor(element("activity-picker-done"))
        XCTAssertTrue(app.staticTexts["End time"].exists)
        shot("editor-end-time")
        element("activity-picker-done").tap()
        waitForGone(element("activity-picker-done"))
        element("activity-date").tap()
        waitFor(element("activity-picker-cancel"))
        shot("editor-date")
        element("activity-picker-cancel").tap()
        waitForGone(element("activity-picker-cancel"))

        let note = element("activity-note")
        reveal(note)
        note.tap()
        note.typeText("By hand")
        shot("editor-filled")
        reveal(element("activity-save"))
        element("activity-save").tap()
        waitFor(element("activity-screen"))
        element("activity-period-year").tap()
        XCTAssertEqual(label("activity-total"), "30m")
        XCTAssertEqual(label("activity-comparison"), "1 tracked session")
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'activity-session-'")).firstMatch
        reveal(row)
        XCTAssertTrue(row.label.contains("Field Notes on Tides"))
        XCTAssertTrue(row.label.contains("Manual"))
        XCTAssertTrue(row.label.contains("30m"))
        shot("overview-after-add")

        // Edit: the item cannot change, the time can.
        row.tap()
        waitFor(element("activity-editor"))
        XCTAssertEqual(label("activity-editor-title"), "Edit session")
        XCTAssertEqual(label("activity-duration"), "30m")
        XCTAssertFalse(element("activity-start-timer").exists)
        element("activity-quick-45").tap()
        shot("editor-edit")
        reveal(element("activity-save"))
        XCTAssertEqual(label("activity-save"), "Save changes")
        element("activity-save").tap()
        waitFor(element("activity-screen"))
        waitUntil("the edited total") { self.label("activity-total") == "45m" }

        // Delete, with Android's question.
        reveal(row)
        row.tap()
        waitFor(element("activity-delete")).tap()
        let alert = app.alerts["Delete this session?"]
        waitFor(alert)
        XCTAssertTrue(alert.staticTexts["The session will be removed from activity totals on every synced device."].exists)
        shot("editor-delete")
        alert.buttons["Delete"].tap()
        waitFor(element("activity-empty"))
        XCTAssertEqual(label("activity-total"), "<1m")
    }

    func testTheLiveTimerStripPausesComesBackAndStops() throws {
        let book = try itemID("books", "Field Notes on Tides")
        launchApp(arguments: ["-tab", "activity", "-activityLocal", "YES"])
        waitFor(element("activity-screen"))
        XCTAssertFalse(element("timer-strip").exists)
        element("activity-add").tap()
        waitFor(element("activity-editor"))
        XCTAssertFalse(element("activity-start-timer").isEnabled)
        element("activity-editor-choose").tap()
        let field = waitFor(element(ShellID.searchField))
        field.tap()
        field.typeText("tides")
        waitFor(element("activity-pick-\(book)")).tap()
        reveal(element("activity-start-timer"))
        element("activity-start-timer").tap()

        // Back on Activity with the strip above the bar.
        waitFor(element("timer-strip"))
        waitFor(element("activity-screen"))
        XCTAssertEqual(label("timer-strip-state"), "Tracking · 0m")
        XCTAssertEqual(label("timer-strip-pause"), "Pause timer")
        XCTAssertLessThan(element("timer-strip").frame.maxY, element(ShellID.barShelf).frame.midY)
        shot("timer-tracking")
        element("timer-strip-pause").tap()
        waitUntil("the paused strip") { self.label("timer-strip-state") == "Paused · 0m" }
        XCTAssertEqual(label("timer-strip-pause"), "Resume timer")
        shot("timer-paused")

        // The strip is on every browse screen, and a new launch brings the timer back as it was.
        element(ShellID.barShelf).tap()
        XCTAssertTrue(element("timer-strip").exists)
        app.terminate()
        launchApp(arguments: ["-activityLocal", "YES"], keepData: true)
        waitFor(element("timer-strip"))
        XCTAssertEqual(label("timer-strip-state"), "Paused · 0m")
        element("timer-strip-pause").tap()
        waitUntil("the running strip") { self.label("timer-strip-state") == "Tracking · 0m" }

        // Stop under a minute: the strip goes and no session is kept.
        element("timer-strip-stop").tap()
        waitForGone(element("timer-strip"))
        element(ShellID.barActivity).tap()
        waitFor(element("activity-empty"))
    }

    func testASessionAddedByHandReachesTheServerAndItsDeleteDoesToo() throws {
        let book = try itemID("books", "Field Notes on Tides")
        let note = "ui-test-\(UUID().uuidString.prefix(8))"
        marker = note
        launchApp(arguments: ["-tab", "activity"])
        waitFor(element("activity-screen"))
        element("activity-add").tap()
        waitFor(element("activity-editor"))
        element("activity-editor-choose").tap()
        let field = waitFor(element(ShellID.searchField))
        field.tap()
        field.typeText("tides")
        waitFor(element("activity-pick-\(book)")).tap()
        element("activity-quick-15").tap()
        let noteField = element("activity-note")
        reveal(noteField)
        noteField.tap()
        noteField.typeText(note)
        reveal(element("activity-save"))
        element("activity-save").tap()
        waitFor(element("activity-screen"))

        // On the server, in Android's shape.
        var saved: [String: Any]?
        waitUntil("the session on the server") {
            saved = self.serverSessions().first { $0["note"] as? String == note }
            return saved != nil
        }
        XCTAssertEqual(saved?["source"] as? String, "manual")
        XCTAssertEqual(saved?["kind"] as? String, "read")
        XCTAssertEqual(saved?["activeSeconds"] as? Int, 900)
        XCTAssertEqual(saved?["itemId"] as? String, book)
        XCTAssertEqual(saved?["revision"] as? Int, 1)
        XCTAssertNil(saved?["deletedAt"])
        let id = try XCTUnwrap(saved?["id"] as? String)

        // Deleting it here leaves a tombstone there.
        let row = element("activity-session-\(id)")
        reveal(row)
        row.tap()
        waitFor(element("activity-delete")).tap()
        waitFor(app.alerts["Delete this session?"]).buttons["Delete"].tap()
        waitFor(element("activity-screen"))
        waitUntil("the tombstone on the server") {
            self.serverSessions().first { $0["id"] as? String == id }?["deletedAt"] != nil
        }
        waitForGone(row)
    }
}
