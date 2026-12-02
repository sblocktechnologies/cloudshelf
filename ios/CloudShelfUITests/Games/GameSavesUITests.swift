import XCTest

/// The game page, the Saves page, the guided restore and the play timer, against the demo
/// library's Game Boy Advance game. Nothing leaves the app: `-gameHandOff stub` stands in for the
/// emulator and writes a new in-game save, and `-saveFolderPick` answers the folder picker with a
/// folder inside the app's Documents, laid out as RetroArch's.
///
/// `TEST_RUNNER_GAMES_SHOTS=/folder` makes the tests write pictures there.
final class GameSavesUITests: CloudShelfUITestCase {
    private var gameID = ""
    private var unplayableID = ""
    private let folder = "UITest-\(UUID().uuidString.prefix(8))/RetroArch"

    /// A GET on the development server that blocks until it is answered.
    private func fetchItems() throws -> [[String: Any]] {
        var request = URLRequest(url: URL(string: Self.serverAddress + "/api/v1/libraries/games/items")!)
        request.setValue("Bearer \(Self.serverToken)", forHTTPHeaderField: "Authorization")
        let done = expectation(description: "games")
        nonisolated(unsafe) var body = Data()
        URLSession.shared.dataTask(with: request) { data, _, _ in
            body = data ?? Data()
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 30)
        let data = (try JSONSerialization.jsonObject(with: body) as? [String: Any])?["data"]
        return (data as? [String: Any])?["items"] as? [[String: Any]] ?? data as? [[String: Any]] ?? []
    }

    private func platform(_ item: [String: Any]) -> String {
        (((item["media"] as? [String: Any])?["game"] as? [String: Any])?["platformId"] as? String) ?? ""
    }

    private func prepare() throws {
        let items = try fetchItems()
        gameID = items.first { $0["title"] as? String == "Demo Cartridge" }?["id"] as? String ?? ""
        unplayableID = items.first { ["ps2", "gc"].contains(platform($0)) }?["id"] as? String ?? ""
        try XCTSkipIf(gameID.isEmpty, "The demo library has no Demo Cartridge game.")
    }

    private func shot(_ name: String) {
        attachScreenshot(name)
        guard let folder = ProcessInfo.processInfo.environment["GAMES_SHOTS"] else { return }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(device)-\(name).png"))
    }

    private func launchGame() {
        launchApp(arguments: ["-showDetails", gameID, "-downloadItem", gameID, "-saveFolderPick", folder, "-saveFolderSeed", "YES", "-gameHandOff", "stub"])
    }

    /// Answers the "Is RetroArch closed?" question.
    private func confirmClosed(file: StaticString = #filePath, line: UInt = #line) {
        let alert = app.alerts["Is RetroArch closed?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10), file: file, line: line)
        XCTAssertTrue(alert.staticTexts.element(matching: NSPredicate(format: "label CONTAINS %@", "Switching apps or pressing Home isn't enough")).exists, file: file, line: line)
        alert.buttons["It's closed"].tap()
    }

    private func notice(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let label = element("saves-notice")
        XCTAssertTrue(label.waitForExistence(timeout: 20), file: file, line: line)
        let matches = NSPredicate(format: "label == %@", text)
        expectation(for: matches, evaluatedWith: label)
        waitForExpectations(timeout: 20)
    }

    private func scrollTo(_ target: XCUIElement) {
        for _ in 0..<6 where !target.isHittable { app.swipeUp() }
    }

    /// The game is downloaded and its page shows "Play" and the Saves card.
    private func openGamePage() {
        launchGame()
        let primary = waitFor(element("detail-primary"), timeout: 30)
        let ready = NSPredicate(format: "label == %@", "Play")
        expectation(for: ready, evaluatedWith: primary)
        waitForExpectations(timeout: 60)
        scrollTo(element("game-saves-card"))
    }

    func testGamePageOffersTheHandOffAndSaysWhenAGameCannotBePlayed() throws {
        try prepare()
        openGamePage()
        XCTAssertTrue(element("game-saves-card").exists)
        XCTAssertEqual(element("game-saves-card-subtitle").label, "Backed up automatically when you play")
        shot("game-page")
        if !unplayableID.isEmpty {
            launchApp(arguments: ["-showDetails", unplayableID])
            XCTAssertEqual(waitFor(element("detail-unavailable"), timeout: 30).label, "Not playable on this device.")
            XCTAssertFalse(element("detail-primary").exists)
            XCTAssertFalse(element("game-saves-card").exists)
            shot("game-not-playable")
        }
    }

    /// "Open without backups" is one launch's answer, and the core for the platform can be set.
    func testPlayAsksForTheFolderEveryTimeAndMoreOptionsHasTheCore() throws {
        try prepare()
        openGamePage()
        app.swipeDown()
        for _ in 0..<2 {
            waitFor(element("detail-primary")).tap()
            let question = app.alerts["Back up your saves"]
            XCTAssertTrue(question.waitForExistence(timeout: 10))
            question.buttons["Open without backups"].tap()
            XCTAssertTrue(waitFor(element("timer-strip"), timeout: 20).exists)
            XCUIDevice.shared.press(.home)
            Thread.sleep(forTimeInterval: 2)
            app.activate()
            waitForGone(element("timer-strip"), timeout: 20)
        }

        element("detail-more").tap()
        app.buttons["RetroArch core"].firstMatch.tap()
        let alert = app.alerts.element(matching: NSPredicate(format: "label ENDSWITH %@", "in RetroArch"))
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        let field = alert.textFields.firstMatch
        XCTAssertTrue((field.value as? String ?? "").contains("libretro"), "\(String(describing: field.value))")
        shot("game-core")
        field.tap()
        field.typeText("x")
        alert.buttons["Save"].tap()
        // The saved name is offered the next time.
        element("detail-more").tap()
        app.buttons["RetroArch core"].firstMatch.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        let saved = alert.textFields.firstMatch.value as? String ?? ""
        XCTAssertTrue(saved.contains("x") && saved.contains("libretro"), saved)
        alert.buttons["Cancel"].tap()
    }

    func testSavesPageBacksUpRestoresAndUndoes() throws {
        try prepare()
        openGamePage()
        element("game-saves-card").tap()

        // No folder yet: one next step.
        XCTAssertEqual(waitFor(element("saves-hero-title")).label, "Back up your saves")
        shot("saves-choose-folder")
        element("saves-hero-action").tap()
        notice("RetroArch folder found. Backups can start.")
        XCTAssertEqual(element("saves-hero-title").label, "Ready to back up")
        XCTAssertTrue(app.staticTexts["No saves yet. Play the game and CloudShelf keeps each save when you leave RetroArch."].exists)

        // Turn on backups with nothing saved yet, then play: the stand-in emulator writes a save.
        element("saves-hero-action").tap()
        confirmClosed()
        notice("Backups are on. Your current saves were backed up.")
        XCTAssertEqual(element("saves-hero-title").label, "Backups are on")
        XCTAssertEqual(element("saves-version-count").label, "0")
        element("saves-back").tap()

        app.swipeDown()
        waitFor(element("detail-primary")).tap()
        // The timer strip shows the play session. Leaving and coming back ends it and captures the save.
        XCTAssertTrue(waitFor(element("timer-strip"), timeout: 20).exists)
        shot("game-timer-strip")
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        app.activate()
        waitForGone(element("timer-strip"), timeout: 20)

        // Play again for a second version of the same slot.
        waitFor(element("detail-primary")).tap()
        XCTAssertTrue(waitFor(element("timer-strip"), timeout: 20).exists)
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        app.activate()
        waitForGone(element("timer-strip"), timeout: 20)

        scrollTo(element("game-saves-card"))
        let subtitle = element("game-saves-card-subtitle")
        expectation(for: NSPredicate(format: "label BEGINSWITH %@", "2 versions"), evaluatedWith: subtitle)
        waitForExpectations(timeout: 20)
        XCTAssertTrue(subtitle.label.hasSuffix("upload off"), subtitle.label)
        element("game-saves-card").tap()
        XCTAssertEqual(waitFor(element("saves-version-count")).label, "2")
        XCTAssertTrue(app.staticTexts["In-game save"].exists)
        XCTAssertTrue(app.staticTexts["Demo Cartridge.srm"].exists)
        XCTAssertTrue(app.staticTexts.element(matching: NSPredicate(format: "label BEGINSWITH %@", "Cloud sync is off. Backups stay on this")).exists)
        shot("saves-overview")

        // The older version: choose, review, restore.
        let rows = app.buttons.matching(identifier: "saves-version-battery-srm")
        XCTAssertEqual(rows.count, 2)
        rows.element(boundBy: 1).tap()
        XCTAssertEqual(waitFor(element("saves-title")).label, "In-game save")
        XCTAssertTrue(waitFor(element("version-downloaded")).exists)
        scrollTo(element("restore-prepare"))
        XCTAssertTrue(element("restore-title").label.hasPrefix("Restore to this"))
        XCTAssertEqual(element("restore-target").label, "saves/Demo Cartridge.srm")
        shot("restore-choose")
        element("restore-prepare").tap()
        confirmClosed()
        XCTAssertTrue(waitFor(element("restore-now"), timeout: 20).exists)
        XCTAssertEqual(element("restore-title").label, "Ready to restore")
        XCTAssertTrue(app.staticTexts["Games stay locked until you restore or cancel."].exists)
        shot("restore-review")
        element("restore-now").tap()
        confirmClosed()
        notice("Restored. Open the game in RetroArch to load it.")
        scrollTo(element("restore-undo"))
        XCTAssertEqual(element("restore-title").label, "Restored")
        shot("restore-done")

        // Undo from the version page.
        element("restore-undo").tap()
        XCTAssertEqual(waitFor(element("saves-title")).label, "Undo restore")
        XCTAssertTrue(app.staticTexts["Undo the restore for Demo Cartridge"].exists)
        XCTAssertTrue(app.staticTexts["Goes back to the file from before the restore"].exists)
        shot("restore-undo")
        element("recovery-undo").tap()
        let alert = app.alerts["Is RetroArch closed?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.staticTexts.element(matching: NSPredicate(format: "label CONTAINS %@", "Undoing a restore while a game is running")).exists)
        alert.buttons["It's closed"].tap()
        notice("Restore undone. Your earlier save is back.")
        XCTAssertEqual(element("saves-title").label, "Saves")
        XCTAssertFalse(element("saves-undo").exists)
    }

    func testPauseAndAdvancedUseAndroidsWords() throws {
        try prepare()
        openGamePage()
        element("game-saves-card").tap()
        waitFor(element("saves-hero-action")).tap()
        notice("RetroArch folder found. Backups can start.")
        element("saves-hero-action").tap()
        confirmClosed()
        notice("Backups are on. Your current saves were backed up.")
        element("saves-notice-ok").tap()

        scrollTo(element("saves-expand-Advanced"))
        element("saves-expand-How backups work").tap()
        XCTAssertTrue(app.staticTexts["Every version is kept. CloudShelf never deletes old saves."].waitForExistence(timeout: 5))
        element("saves-expand-How backups work").tap()
        element("saves-expand-Advanced").tap()
        scrollTo(element("saves-pause"))
        XCTAssertTrue(app.staticTexts["RetroArch folder"].exists)
        XCTAssertTrue(app.staticTexts["Save states folder"].exists)
        XCTAssertTrue(app.staticTexts["In-game saves folder"].exists)
        shot("saves-advanced")
        element("saves-pause").tap()
        let alert = app.alerts["Pause backups?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        alert.buttons["Pause backups"].tap()
        notice("Backups paused. Your saved versions are kept.")
        for _ in 0..<4 where !element("saves-hero-title").isHittable { app.swipeDown() }
        XCTAssertEqual(element("saves-hero-title").label, "Backups are paused")
        XCTAssertEqual(element("saves-hero-action").label, "Resume backups")
        shot("saves-paused")
    }
}
