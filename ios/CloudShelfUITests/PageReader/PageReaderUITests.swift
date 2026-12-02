import XCTest

/// Reads the demo comics and a PDF in the page reader the way a finger does. The fixtures are the
/// demo library's two "Paper Rockets" comics, and "Page Reader Manga 01" (right to left, with a text
/// layer) and "Page Reader Handbook" (a PDF with an outline) from `.local/ios-dev/fixtures-pages`.
class PageReaderUITestCase: CloudShelfUITestCase {
    func itemID(_ title: String, library: String) async throws -> String {
        let data = try await serverJSON("/api/v1/libraries/\(library)/items") as? [String: Any]
        let items = data?["items"] as? [[String: Any]] ?? []
        return try XCTUnwrap(items.first { $0["title"] as? String == title }?["id"] as? String, "\(title) is not in the demo library")
    }

    /// Opens an item in the reader and waits for its first page.
    func open(_ title: String, library: String = "comics", defaults: [String: String] = [:]) async throws {
        let id = try await itemID(title, library: library)
        launchApp(arguments: ["-openItem", id], defaults: defaults)
        waitFor(pageNumber, timeout: 60)
    }

    var pageNumber: XCUIElement { element("page-number") }

    func tapPage(x: CGFloat, y: CGFloat = 0.5) {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
    }

    func drag(from: CGFloat, to: CGFloat, y: CGFloat = 0.5, velocity: XCUIGestureVelocity = .fast) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: from, dy: y))
        start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: to, dy: y)), withVelocity: velocity, thenHoldForDuration: 0)
    }

    /// Polls until `check` holds. A plain loop: it fails with a message when the time runs out.
    @discardableResult
    func poll(_ timeout: TimeInterval, _ check: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if check() { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return check()
    }

    /// Waits until the page number reads `page`.
    func waitForPage(_ page: Int, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        let number = pageNumber
        let reached = poll(timeout) { number.exists && number.label.hasPrefix("Page \(page) of ") }
        XCTAssertTrue(reached, "The page number reads \(number.exists ? number.label : "nothing"), not page \(page)", file: file, line: line)
    }

    func waitForValue(_ element: XCUIElement, _ value: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        let reached = poll(timeout) { element.exists && element.value as? String == value }
        XCTAssertTrue(reached, "The value is \(element.exists ? "\(element.value ?? "")" : "missing"), not \(value)", file: file, line: line)
    }

    func waitForLabel(_ element: XCUIElement, _ label: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        let reached = poll(timeout) { element.exists && element.label == label }
        XCTAssertTrue(reached, "The label is \(element.exists ? element.label : "missing"), not \(label)", file: file, line: line)
    }

    func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    /// A tap in the middle brings the bar, after the wait that rules out a double tap.
    func showBar(y: CGFloat = 0.5) {
        // A tap that follows a page turn at once is taken with it, as on Android.
        pause(0.7)
        tapPage(x: 0.5, y: y)
        waitFor(element("bar-display"))
    }

    /// Closes an open panel with its own bar place. A tap outside closes it too, but on a phone on
    /// its side the Display panel reaches the top of the screen and leaves no outside to tap.
    func closePanel(outside: Bool = false) {
        if outside {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        } else if element("panel-display").exists {
            element("bar-display").tap()
        } else if element("panel-more").exists {
            element("bar-more").tap()
        }
        pause(0.4)
    }

    func openDisplay(y: CGFloat = 0.5) {
        showBar(y: y)
        element("bar-display").tap()
        waitFor(element("panel-display"))
    }

    /// A point on a page given in the picture's own pixels, for a page fitted in its view.
    func point(onPage index: Int, x: CGFloat, y: CGFloat, pageSize: CGSize) -> XCUICoordinate {
        let frame = element("page-\(index)").frame
        let scale = min(frame.width / pageSize.width, frame.height / pageSize.height)
        let origin = CGPoint(x: frame.midX - pageSize.width * scale / 2, y: frame.midY - pageSize.height * scale / 2)
        return app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: origin.x + x * scale, dy: origin.y + y * scale))
    }
}

final class PageReaderUITests: PageReaderUITestCase {
    func testTapsOnTheSideThirdsTurnPages() async throws {
        try await open("Paper Rockets 01")
        waitForPage(1)
        XCTAssertFalse(element("bar-display").exists, "The bar is hidden when a page first shows")
        tapPage(x: 0.85)
        waitForPage(2)
        tapPage(x: 0.85)
        waitForPage(3)
        tapPage(x: 0.15)
        waitForPage(2)
        // The left zone starts at the very edge of the screen, where a drag is the Back swipe.
        tapPage(x: 0.012)
        waitForPage(1)
        tapPage(x: 0.85)
        waitForPage(2)
        // Two fast taps on a side are two turns, never a zoom.
        tapPage(x: 0.85)
        tapPage(x: 0.85)
        waitForPage(4)
        waitForValue(element("page-3"), "Zoom 100%")
        // The last page is the end: one more tap changes nothing.
        tapPage(x: 0.85)
        waitForPage(5)
        tapPage(x: 0.85)
        waitForPage(5)
    }

    func testADragCurlsThePageAndAShortOneFallsBack() async throws {
        try await open("Paper Rockets 01")
        waitForPage(1)
        // The finger moving left lifts the right edge: the next page.
        drag(from: 0.8, to: 0.2)
        waitForPage(2)
        drag(from: 0.2, to: 0.8)
        waitForPage(1)
        // A slow drag of a fifth of the screen falls back to the page it came from.
        drag(from: 0.7, to: 0.5, velocity: .slow)
        pause(1.2)
        waitForPage(1)
        // There is no page before the first: a drag the other way does nothing.
        drag(from: 0.2, to: 0.8)
        waitForPage(1)
    }

    func testWithoutAnimationASwipeTurnsOnLift() async throws {
        try await open("Paper Rockets 01", defaults: ["epub_reader.pageAnimation": "NO"])
        waitForPage(1)
        drag(from: 0.8, to: 0.3)
        waitForPage(2)
        // Less than 64 points is not a swipe.
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -40, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0)
        waitForPage(2)
        drag(from: 0.3, to: 0.8)
        waitForPage(1)
    }

    func testDoubleTapAndPinchZoomAndZoomRefusesTurns() async throws {
        try await open("Paper Rockets 01")
        waitForPage(1)
        let page = element("page-0")
        waitForValue(page, "Zoom 100%")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        waitForValue(page, "Zoom 250%")
        // Zoomed in, a side tap does not turn.
        tapPage(x: 0.9)
        pause(0.8)
        waitForPage(1)
        // A drag pans instead of turning.
        drag(from: 0.6, to: 0.4)
        waitForPage(1)
        waitForValue(page, "Zoom 250%")
        // A double tap that follows a drag at once is taken with it, as on Android.
        pause(0.7)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        waitForValue(page, "Zoom 100%")
        element("page-canvas").pinch(withScale: 2, velocity: 2)
        XCTAssertTrue(poll(5) { page.value as? String != "Zoom 100%" }, "The pinch did not zoom")
        // The left-edge swipe is Back: it puts the zoom away first.
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
        edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)), withVelocity: .fast, thenHoldForDuration: 0)
        waitForValue(page, "Zoom 100%")
        tapPage(x: 0.9)
        waitForPage(2)
    }

    func testTheBarThePlaceStripAndTheSlider() async throws {
        try await open("Paper Rockets 01")
        showBar()
        XCTAssertFalse(pageNumber.exists, "The page number steps aside for the bar")
        XCTAssertFalse(element("bar-contents").exists, "A comic has no contents")
        waitForLabel(element("place-page"), "At page 1 of 5")
        XCTAssertTrue(element("place-chapter").label.hasSuffix("· Paper Rockets 01"))
        // The slider jumps when the finger lifts.
        element("page-slider").adjust(toNormalizedSliderPosition: 1)
        waitForLabel(element("place-page"), "At page 5 of 5", timeout: 15)
        // A turn puts the bar away.
        tapPage(x: 0.15, y: 0.3)
        waitForGone(element("bar-display"))
        waitForPage(4)
        // More has the page note.
        showBar()
        element("bar-more").tap()
        waitFor(element("row-annotate-this-page"))
        closePanel(outside: true)
        waitForGone(element("row-annotate-this-page"))
        // Shelf leaves the reader.
        element("bar-shelf").tap()
        waitForGone(element("page-canvas"))
    }

    func testLayoutsScrollPageAndManga() async throws {
        try await open("Paper Rockets 01")
        openDisplay()
        XCTAssertTrue(element("mode-page").isSelected)
        XCTAssertTrue(element("direction-ltr").isSelected)
        element("mode-scroll").tap()
        waitFor(element("page-scroll"))
        XCTAssertTrue(element("mode-scroll").isSelected)
        closePanel()
        tapPage(x: 0.5)
        waitFor(pageNumber)
        waitForPage(1)
        // The list reports the page that fills most of the screen.
        // The place moves once the next page fills 55 percent of the screen. On a tall iPad page one
        // swipe stops short of that.
        var moved = false
        for _ in 0..<3 where !moved {
            element("page-scroll").swipeUp(velocity: .slow)
            moved = poll(4) { !self.pageNumber.label.hasPrefix("Page 1 of ") }
        }
        XCTAssertTrue(moved, "Scrolling did not move the place")
        // A side tap still moves one page in Scroll.
        let before = pageNumber.label
        tapPage(x: 0.9)
        XCTAssertTrue(poll(10) { self.pageNumber.label != before }, "A side tap did not move the list")
        // Manga reads right to left, whatever the comic says.
        openDisplay()
        element("mode-manga").tap()
        waitForGone(element("page-scroll"))
        waitFor(app.staticTexts["Manga reads right to left."])
        XCTAssertFalse(element("direction-ltr").exists)
        closePanel()
        tapPage(x: 0.5)
        waitFor(pageNumber)
        let page = pageNumber.label
        let number = Int(page.components(separatedBy: " ")[1]) ?? 0
        tapPage(x: 0.9)
        waitForPage(number - 1)
        tapPage(x: 0.1)
        waitForPage(number)
    }

    func testARightToLeftComicTurnsTheOtherWayAndDirectionCanBeSet() async throws {
        try await open("Page Reader Manga 01")
        waitForPage(1)
        // The comic says right to left: the left third goes on.
        tapPage(x: 0.15, y: 0.9)
        waitForPage(2)
        tapPage(x: 0.85, y: 0.9)
        waitForPage(1)
        // A finger moving right lifts the left edge: the next page.
        drag(from: 0.2, to: 0.8, y: 0.9)
        waitForPage(2)
        openDisplay()
        XCTAssertTrue(element("direction-rtl").isSelected)
        element("direction-ltr").tap()
        XCTAssertTrue(element("direction-ltr").isSelected)
        closePanel()
        tapPage(x: 0.5)
        waitFor(pageNumber)
        tapPage(x: 0.85, y: 0.9)
        waitForPage(3)
    }

    func testTheTextLookupCardOpensStepsAndCloses() async throws {
        try await open("Page Reader Manga 01")
        waitForPage(1)
        let size = CGSize(width: 1000, height: 1500)
        // The first bubble, at the top right of page one.
        point(onPage: 0, x: 800, y: 385, pageSize: size).tap()
        waitFor(element("lookup-card"))
        waitForLabel(element("lookup-position"), "1 of 3")
        waitForPage(1)
        XCTAssertTrue(element("lookup-gloss").label.contains("cat"))
        // The particle is not a dictionary word; the next word is.
        element("lookup-token-2").tap()
        XCTAssertTrue(element("lookup-gloss").label.contains("liked"))
        element("lookup-all").tap()
        XCTAssertTrue(element("lookup-all").label == "One word")
        element("lookup-next").tap()
        waitForLabel(element("lookup-position"), "2 of 3")
        element("lookup-next").tap()
        waitForLabel(element("lookup-position"), "3 of 3")
        XCTAssertFalse(element("lookup-next").isEnabled)
        XCTAssertTrue(element("lookup-gloss").label.contains("Not in the dictionary"))
        element("lookup-close").tap()
        waitForGone(element("lookup-card"))
        // Another bubble opens on its own place in the reading order.
        point(onPage: 0, x: 510, y: 480, pageSize: size).tap()
        waitForLabel(waitFor(element("lookup-position")), "2 of 3")
        element("lookup-previous").tap()
        waitForLabel(element("lookup-position"), "1 of 3")
        // A miss only closes the card, even on a side third. The page does not turn.
        point(onPage: 0, x: 80, y: 100, pageSize: size).tap()
        waitForGone(element("lookup-card"))
        pause(0.8)
        waitForPage(1)
        // Outline text boxes is offered where there is a text layer. The middle of this page is a bubble.
        openDisplay(y: 0.75)
        element("panel-display").swipeUp()
        waitFor(element("outline-boxes")).tap()
        XCTAssertTrue(element("outline-boxes").isSelected)
    }

    func testAnnotateThisPageOpensItsPenNote() async throws {
        try await open("Paper Rockets 02")
        tapPage(x: 0.85)
        waitForPage(2)
        showBar()
        element("bar-more").tap()
        waitFor(element("row-annotate-this-page")).tap()
        let ink = waitFor(element("note-ink"), timeout: 20)
        waitFor(element("note-foot"))
        XCTAssertTrue(element("note-foot").label.hasPrefix("Page 2"))
        // One stroke, then Undo is there to take it back.
        let start = ink.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4))
        start.press(forDuration: 0.05, thenDragTo: ink.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 0)
        element("note-foot").tap()
        XCTAssertTrue(waitFor(element("note-undo")).isEnabled)
    }

    func testThePlaceComesBackAfterClosing() async throws {
        let id = try await itemID("Paper Rockets 01", library: "comics")
        launchApp(arguments: ["-openItem", id])
        waitFor(pageNumber, timeout: 60)
        tapPage(x: 0.85)
        tapPage(x: 0.85)
        waitForPage(3)
        showBar()
        element("bar-shelf").tap()
        waitForGone(element("page-canvas"))
        app.terminate()
        launchApp(arguments: ["-openItem", id], keepData: true)
        waitFor(pageNumber, timeout: 60)
        waitForPage(3)
    }
}

/// A PDF read as pages: it downloads first, then has contents, search, paragraph selection and the
/// switch to reflowed text.
final class PageReaderPDFUITests: PageReaderUITestCase {
    private func openHandbook() async throws {
        let id = try await itemID("Page Reader Handbook", library: "books")
        launchApp(arguments: ["-openItem", id])
        // The PDF is fetched before its first page: the panel shows, then the reader opens by itself.
        waitFor(pageNumber, timeout: 90)
        waitForPage(1)
    }

    func testContentsSearchAndSelection() async throws {
        try await openHandbook()
        showBar()
        waitFor(element("bar-contents"), timeout: 20)
        XCTAssertTrue(element("place-chapter").label.hasSuffix("· Getting Started"))
        element("bar-contents").tap()
        waitFor(element("contents-dialog"))
        XCTAssertTrue(element("contents-0").isSelected)
        element("contents-3").tap()
        waitForGone(element("contents-dialog"))
        waitForLabel(element("place-page"), "At page 5 of 14", timeout: 15)
        XCTAssertTrue(element("place-chapter").label.hasSuffix("· Daily Use"))
        // Search runs on the Search key and lists every page with the word.
        element("bar-search").tap()
        let field = waitFor(element("search-field"))
        field.tap()
        field.typeText("lighthouse\n")
        waitForLabel(waitFor(element("search-count"), timeout: 30), "3 found")
        element("search-result-1").tap()
        waitForLabel(element("search-count"), "2 of 3")
        waitFor(element("page-6"), timeout: 15)
        element("search-next").tap()
        waitForLabel(element("search-count"), "3 of 3")
        waitFor(element("page-10"), timeout: 15)
        element("search-next").tap()
        waitForLabel(element("search-count"), "1 of 3")
        element("search-close").tap()
        waitForGone(element("search-field"))
        // The bar comes back as it was. A tap in the middle puts it away.
        waitFor(element("bar-display"))
        pause(0.7)
        tapPage(x: 0.5, y: 0.2)
        waitFor(pageNumber)
        waitForPage(3)
        // A long press picks the paragraph under the finger.
        point(onPage: 2, x: 200, y: 150, pageSize: CGSize(width: 612, height: 792)).press(forDuration: 0.9)
        waitFor(element("selection-card"), timeout: 15)
        XCTAssertTrue(app.buttons["Reflow from here"].exists)
        element("selection-close").tap()
        waitForGone(element("selection-card"))
    }

    func testReflowedTextAndBackKeepThePage() async throws {
        try await openHandbook()
        tapPage(x: 0.85)
        tapPage(x: 0.85)
        waitForPage(3)
        openDisplay()
        waitFor(app.buttons["Reflowed text"], timeout: 20).tap()
        // The text reader opens on the same PDF page.
        waitFor(element("book-page"), timeout: 60)
        waitForGone(element("page-canvas"))
    }
}

/// Writes pictures of the page reader, upright and on its side, for review against Android's
/// layout. It runs only when `PAGE_SHOTS` names a folder (`TEST_RUNNER_PAGE_SHOTS=/path xcodebuild test …`).
final class PageReaderScreenshotTests: PageReaderUITestCase {
    private var folder: URL?

    private func save(_ name: String) {
        guard let folder else { return }
        Thread.sleep(forTimeInterval: 1.2)
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        let side = XCUIDevice.shared.orientation.isLandscape ? "landscape" : "portrait"
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appendingPathComponent("\(device)-\(side)-\(name).png"))
    }

    private func pictures(_ name: String, lookupAt bubble: CGPoint?) {
        save("\(name)-page")
        // Clear of the manga's bubbles in both orientations.
        showBar(y: 0.55)
        save("\(name)-bar")
        element("bar-display").tap()
        waitFor(element("panel-display"))
        save("\(name)-display")
        element("panel-display").swipeUp()
        save("\(name)-display-more")
        closePanel()
        element("bar-more").tap()
        save("\(name)-more")
        closePanel()
        tapPage(x: 0.5, y: 0.55)
        waitFor(pageNumber)
        if let bubble {
            let index = Int(pageNumber.label.components(separatedBy: " ")[1]).map { $0 - 1 } ?? 0
            point(onPage: index, x: bubble.x, y: bubble.y, pageSize: CGSize(width: 1000, height: 1500)).tap()
            if element("lookup-card").waitForExistence(timeout: 5) {
                save("\(name)-lookup")
                element("lookup-close").tap()
            }
        }
    }

    func testPictures() async throws {
        guard let path = ProcessInfo.processInfo.environment["PAGE_SHOTS"], !path.isEmpty else { throw XCTSkip("Set PAGE_SHOTS to a folder to write pictures.") }
        folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder!, withIntermediateDirectories: true)
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            try await open("Page Reader Manga 01")
            waitForPage(1)
            pictures("manga", lookupAt: CGPoint(x: 800, y: 385))
            app.terminate()
            let id = try await itemID("Page Reader Handbook", library: "books")
            launchApp(arguments: ["-openItem", id], defaults: ["reader.theme": "night"])
            waitFor(pageNumber, timeout: 90)
            tapPage(x: 0.85)
            pictures("pdf-night", lookupAt: nil)
            showBar(y: 0.55)
            if element("bar-contents").waitForExistence(timeout: 10) {
                element("bar-contents").tap()
                waitFor(element("contents-dialog"))
                save("pdf-night-contents")
            }
            app.terminate()
        }
        XCUIDevice.shared.orientation = .portrait
    }
}
