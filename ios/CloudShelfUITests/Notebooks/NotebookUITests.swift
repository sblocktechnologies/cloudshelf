import XCTest

/// The notebook editor against the demo library's notebook: draw, erase, undo, pages and saving.
/// Every stroke the test adds it takes away again, so the notebook ends as it began.
///
/// `TEST_RUNNER_NOTEBOOK_SHOTS=/folder` makes the tests write pictures there, and
/// `TEST_RUNNER_NOTEBOOK_DRAFT_OUT=/file` a copy of the page as the app stored it after a stroke.
final class NotebookUITests: CloudShelfUITestCase {
    private var notebookID = ""

    /// Looks up the fixtures. Every test calls it first.
    private func prepare() throws {
        let data = try fetchJSON("/api/v1/libraries/notebooks/items")
        let items = (data as? [String: Any])?["items"] as? [[String: Any]] ?? data as? [[String: Any]] ?? []
        notebookID = items.first?["id"] as? String ?? ""
        try XCTSkipIf(notebookID.isEmpty, "The demo library has no notebook.")
    }

    /// A request to the development server that blocks until it is answered. The tests here are not
    /// `async`: a failed assertion in an async test method does not come back from its tear-down.
    @discardableResult
    private func send(_ method: String, _ path: String) throws -> Data {
        var request = URLRequest(url: URL(string: Self.serverAddress + path)!)
        request.httpMethod = method
        request.setValue("Bearer \(Self.serverToken)", forHTTPHeaderField: "Authorization")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let done = expectation(description: "\(method) \(path)")
        nonisolated(unsafe) var result: Result<Data, any Error> = .success(Data())
        URLSession.shared.dataTask(with: request) { data, _, error in
            result = error.map { .failure($0) } ?? .success(data ?? Data())
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 30)
        return try result.get()
    }

    /// The `data` member of a GET on the development server.
    private func fetchJSON(_ path: String) throws -> Any {
        (try JSONSerialization.jsonObject(with: send("GET", path)) as? [String: Any])?["data"] ?? NSNull()
    }

    private var page: XCUIElement { element("notebook-page") }
    private var foot: XCUIElement { element("notebook-foot") }

    private func strokes() -> Int { Int((page.value as? String ?? "").components(separatedBy: " ").first ?? "") ?? -1 }

    private func serverStrokes(_ index: Int = 0) throws -> [[String: Any]] {
        let data = try fetchJSON("/api/v1/notebooks/\(notebookID)/pages/\(index)") as? [String: Any]
        return (data?["ink"] as? [String: Any])?["strokes"] as? [[String: Any]] ?? []
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 20, _ condition: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        var met = condition()
        while !met, Date() < end {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            met = condition()
        }
        XCTAssertTrue(met, "\(what). Page: \(page.value as? String ?? "?"), foot: \(foot.label)")
    }

    private func waitSaved() { waitUntil("The page is saved") { foot.label.contains("· Saved.") } }

    private func draw(from: CGVector, to: CGVector) {
        page.coordinate(withNormalizedOffset: from).press(forDuration: 0.05, thenDragTo: page.coordinate(withNormalizedOffset: to))
    }

    private func shot(_ name: String) {
        attachScreenshot(name)
        guard let folder = ProcessInfo.processInfo.environment["NOTEBOOK_SHOTS"] else { return }
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(device)-\(name).png"))
    }

    func testDrawEraseUndoAndSave() throws {
        try prepare()
        launchApp(arguments: ["-openItem", notebookID])
        waitFor(page, timeout: 40)
        waitSaved()
        let before = try serverStrokes()
        XCTAssertEqual(strokes(), before.count)
        XCTAssertTrue(page.label.hasPrefix("Writable page 1 of "), page.label)

        // The bar is up when the notebook opens: Shelf, Pages, Pen, and More when there is ink.
        XCTAssertTrue(element("bar-pages").exists && element("bar-pen").exists && element("bar-more").exists)
        XCTAssertTrue(element("notebook-place").label.contains("Demo Notebook · Saved"), element("notebook-place").label)
        XCTAssertTrue(element("notebook-page-count").label.hasPrefix("At page 1 of "))
        XCTAssertFalse(element("notebook-previous").isEnabled)
        shot("editor")

        // Pen: Android's tools, four colours and three widths.
        element("bar-pen").tap()
        waitFor(element("panel-pen"))
        XCTAssertTrue(element("pen-tool-pen").isSelected)
        XCTAssertTrue(element("pen-color-18332A").isSelected && element("pen-width-medium").isSelected)
        element("pen-color-1D4ED8").tap()
        element("pen-width-bold").tap()
        XCTAssertTrue(element("pen-color-1D4ED8").isSelected && element("pen-width-bold").isSelected)
        shot("pen-panel")
        // A touch outside the panel closes it and draws nothing.
        element(ShellID.scrim).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        waitForGone(element("panel-pen"))
        XCTAssertEqual(strokes(), before.count)

        // The first stroke puts the bar away, and that same touch draws.
        draw(from: CGVector(dx: 0.3, dy: 0.62), to: CGVector(dx: 0.7, dy: 0.7))
        waitUntil("One stroke more") { strokes() == before.count + 1 }
        // The shelf under the editor has a bar of its own, so the editor's is told by its Pen place.
        waitForGone(element("bar-pen"))
        waitSaved()
        var saved = try serverStrokes()
        XCTAssertEqual(saved.count, before.count + 1)
        XCTAssertEqual(saved.last?["tool"] as? String, "pen")
        XCTAssertEqual(saved.last?["color"] as? String, "#1D4ED8")
        XCTAssertEqual(saved.last?["width"] as? Double, 3)
        let points = saved.last?["points"] as? [[String: Any]] ?? []
        XCTAssertGreaterThan(points.count, 2)
        // Millimetres inside the page, with a pressure on every point.
        XCTAssertTrue(points.allSatisfy { point in
            guard let x = point["x"] as? Double, let y = point["y"] as? Double, let pressure = point["pressure"] as? Double else { return false }
            return (0...148).contains(x) && (0...210).contains(y) && (0...1).contains(pressure)
        })
        if let out = ProcessInfo.processInfo.environment["NOTEBOOK_DRAFT_OUT"], let folder = dataDirectory {
            let draft = folder.appendingPathComponent("notebook-drafts/\(notebookID)/0.json")
            try? FileManager.default.removeItem(atPath: out)
            try FileManager.default.copyItem(at: draft, to: URL(fileURLWithPath: out))
        }
        shot("drawn")

        // The band under the page brings the bar back. A tap there never draws.
        foot.tap()
        waitFor(element("bar-pen"))
        XCTAssertEqual(strokes(), before.count + 1)

        // The eraser adds a stroke of its own that wipes ink under it.
        element("bar-pen").tap()
        element("pen-tool-eraser").tap()
        XCTAssertTrue(element("pen-tool-eraser").isSelected)
        element(ShellID.scrim).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        draw(from: CGVector(dx: 0.5, dy: 0.55), to: CGVector(dx: 0.5, dy: 0.8))
        waitUntil("The eraser stroke is a stroke") { strokes() == before.count + 2 }
        waitSaved()
        saved = try serverStrokes()
        XCTAssertEqual(saved.last?["tool"] as? String, "eraser")
        shot("erased")

        // Undo takes the last stroke each time: first the eraser's, then the pen's.
        foot.tap()
        waitFor(element("notebook-undo")).tap()
        waitUntil("Undo brings the erased ink back") { strokes() == before.count + 1 }
        element("notebook-undo").tap()
        waitUntil("Undo removes the pen stroke") { strokes() == before.count }
        waitSaved()
        saved = try serverStrokes()
        XCTAssertEqual(saved.map { $0["id"] as? String }, before.map { $0["id"] as? String })
    }

    func testPagesPanelAndArrows() throws {
        try prepare()
        let count = ((try fetchJSON("/api/v1/libraries/notebooks/items") as? [String: Any])?["items"] as? [[String: Any]])?
            .first.flatMap { ($0["media"] as? [String: Any])?["notebook"] as? [String: Any] }?["pageCount"] as? Int ?? 1
        try XCTSkipIf(count < 2, "The demo notebook needs two pages.")
        launchApp(arguments: ["-openItem", notebookID])
        waitFor(page, timeout: 40)
        waitSaved()
        element("bar-pages").tap()
        waitFor(element("panel-pages"))
        XCTAssertTrue(element("row-add-page").exists)
        XCTAssertEqual(element("row-add-page").value as? String, "Needs a connection")
        XCTAssertTrue(element("row-page-1").exists && element("row-page-2").exists)
        shot("pages-panel")
        element("row-page-2").tap()
        waitForGone(element("panel-pages"))
        waitUntil("Page 2 opens") { page.label.hasPrefix("Writable page 2 of \(count)") && foot.label.hasPrefix("Page 2 of \(count) · Saved") }
        XCTAssertTrue(element("notebook-previous").isEnabled)
        element("notebook-previous").tap()
        waitUntil("Previous goes back to page 1") { page.label.hasPrefix("Writable page 1 of \(count)") }
        element("notebook-next").tap()
        waitUntil("Next goes to page 2") { page.label.hasPrefix("Writable page 2 of \(count)") }
        // Shelf leaves the editor for the shelf.
        app.buttons.matching(identifier: "bar-shelf").allElementsBoundByIndex.last?.tap()
        waitForGone(page)
        waitForShelf()
    }
}
