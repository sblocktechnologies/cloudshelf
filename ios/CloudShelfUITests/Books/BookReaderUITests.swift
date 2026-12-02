import XCTest

/// Reads the demo books in the text reader the way a finger does: taps and swipes turn pages, a tap
/// in the middle brings the bar, and the bar's places do what Android's do. The books are the demo
/// library's own (`tools/ios-dev-server.sh`) and the reader fixtures beside it.
final class BookReaderUITests: CloudShelfUITestCase {
    /// The id of a book in the development server's Books library, by title.
    private func bookID(_ title: String) async throws -> String {
        let data = try await serverJSON("/api/v1/libraries/books/items") as? [String: Any]
        let items = data?["items"] as? [[String: Any]] ?? []
        let id = items.first { $0["title"] as? String == title }?["id"] as? String
        return try XCTUnwrap(id, "\(title) is not in the demo library")
    }

    /// Opens a book and waits for its first page to settle.
    private func openBook(_ title: String, defaults: [String: String] = [:]) async throws {
        let id = try await bookID(title)
        // The swipe hint is shown once on a new install. It has its own test.
        var settings = ["epub_reader.swipeHintShown": "YES", "epub_reader.swipeHintShown.rtl": "YES"]
        settings.merge(defaults) { _, new in new }
        launchApp(arguments: ["-openItem", id], defaults: settings)
        waitFor(pageNumber, timeout: 40)
        waitForSettledPage(timeout: 30)
    }

    /// Waits until the chapter is laid out and at rest. Turns made before that are ignored, as on Android.
    private func waitForSettledPage(timeout: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line) {
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "ready"), object: pageNumber)
        XCTAssertEqual(XCTWaiter().wait(for: [settled], timeout: timeout), .completed, "The page did not settle", file: file, line: line)
    }

    private var pageNumber: XCUIElement { element("page-number") }

    /// "3" from the page number's "Page 3 of 120. Show the bar".
    private func shownPage() -> String {
        let label = pageNumber.label
        return label.components(separatedBy: " ").dropFirst().first ?? label
    }

    private func tapPage(x: CGFloat, y: CGFloat = 0.45) {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
    }

    private func swipePage(from: CGFloat, to: CGFloat) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: from, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: to, dy: 0.5)), withVelocity: .fast, thenHoldForDuration: 0)
    }

    /// Waits until the page number reads `page`.
    private func waitForPage(_ page: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        let predicate = NSPredicate(format: "label BEGINSWITH %@", "Page \(page) of ")
        let reached = XCTNSPredicateExpectation(predicate: predicate, object: pageNumber)
        XCTAssertEqual(XCTWaiter().wait(for: [reached], timeout: timeout), .completed,
                       "The page number reads \(pageNumber.exists ? pageNumber.label : "nothing"), not page \(page)", file: file, line: line)
    }

    private func showBar() {
        // A tap made while a page is still turning asks for one more turn, as on Android.
        Thread.sleep(forTimeInterval: 0.7)
        tapPage(x: 0.5)
        // The demo server is shared, and highlights sync. A tap that lands on one left by another
        // run opens its bar instead: put that away and tap the foot of the page.
        if !element("bar-contents").waitForExistence(timeout: 3), element("highlight-bar").exists {
            tapPage(x: 0.5, y: 0.12)
            Thread.sleep(forTimeInterval: 0.5)
            tapPage(x: 0.5, y: 0.8)
        }
        waitFor(element("bar-contents"))
    }

    // MARK: Page turns

    func testTapsOnTheSideThirdsTurnPages() async throws {
        try await openBook("Picture Book")
        waitForPage("1")
        tapPage(x: 0.9)
        waitForPage("2")
        tapPage(x: 0.9)
        waitForPage("3")
        tapPage(x: 0.1)
        waitForPage("2")
        // Two quick taps are two pages: none is lost while the first is still turning.
        tapPage(x: 0.9)
        tapPage(x: 0.9)
        waitForPage("4")
    }

    func testSwipesTurnPagesAndTheStartOfTheBookStays() async throws {
        try await openBook("Picture Book")
        waitForPage("1")
        swipePage(from: 0.8, to: 0.2)
        waitForPage("2")
        swipePage(from: 0.2, to: 0.8)
        waitForPage("1")
        // Before the first page there is nothing: the page stays and a message says so.
        tapPage(x: 0.1)
        waitFor(element("toast"))
        XCTAssertEqual(element("toast").label, "Beginning of book")
        waitForPage("1")
    }

    func testStaticTurnsWithTheAnimationOff() async throws {
        try await openBook("Picture Book", defaults: ["epub_reader.pageAnimation": "NO"])
        waitForPage("1")
        tapPage(x: 0.9)
        waitForPage("2")
        swipePage(from: 0.8, to: 0.2)
        waitForPage("3")
        swipePage(from: 0.2, to: 0.8)
        waitForPage("2")
    }

    func testAVerticalBookTurnsRightToLeft() async throws {
        try await openBook("Vertical Ruby")
        waitForPage("1")
        // Pages advance right to left: the left third is the next page.
        tapPage(x: 0.1)
        waitForPage("2")
        tapPage(x: 0.9)
        waitForPage("1")
        // A swipe to the right is the next page too.
        swipePage(from: 0.2, to: 0.8)
        waitForPage("2")
        attachScreenshot("vertical-page-2")
    }

    // MARK: The bar

    func testAMiddleTapShowsTheBarAndTheNextTurnHidesIt() async throws {
        try await openBook("Picture Book")
        showBar()
        // Shelf, Contents, Search, Display, More, in that order, and the strip with the place.
        for place in ["bar-shelf", "bar-contents", "bar-search", "bar-display", "bar-more"] { waitFor(element(place)) }
        let places = ["bar-shelf", "bar-contents", "bar-search", "bar-display", "bar-more"].map { element($0).frame.midX }
        XCTAssertEqual(places, places.sorted())
        XCTAssertTrue(element("place-page").label.hasPrefix("At page 1 of "))
        waitFor(element("page-slider"))
        // The page number steps aside while the bar is up.
        XCTAssertFalse(pageNumber.exists)
        tapPage(x: 0.5, y: 0.3)
        waitForGone(element("bar-contents"))
        // The bar goes when a page turn lands.
        showBar()
        tapPage(x: 0.9, y: 0.3)
        waitForGone(element("bar-contents"))
        waitForPage("2")
    }

    func testContentsOpensAChapter() async throws {
        try await openBook("Picture Book")
        showBar()
        element("bar-contents").tap()
        waitFor(element("contents-dialog"))
        element("contents-2").tap()
        waitForGone(element("contents-dialog"))
        // The bar stays up after a jump, and its strip names the new chapter.
        let named = NSPredicate(format: "label CONTAINS %@", "Measurements")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: named, object: waitFor(element("place-chapter")))], timeout: 10),
                       .completed, "The strip names the chapter: \(element("place-chapter").label)")
    }

    func testTheSliderGoesThroughTheWholeBook() async throws {
        try await openBook("Picture Book")
        showBar()
        let slider = waitFor(element("page-slider"))
        slider.adjust(toNormalizedSliderPosition: 1)
        // The reader goes there when the finger lifts.
        let predicate = NSPredicate(format: "NOT (label BEGINSWITH %@)", "At page 1 of ")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element("place-page"))], timeout: 10), .completed)
    }

    func testDisplayChangesThemeLayoutAndTextSize() async throws {
        try await openBook("Picture Book")
        showBar()
        element("bar-display").tap()
        waitFor(element("panel-display"))
        // Theme: the chips change the whole app, this page with it.
        element("theme-night").tap()
        XCTAssertTrue(element("theme-night").isSelected)
        attachScreenshot("display-night")
        // Text size steps by ten from 110%.
        XCTAssertEqual(waitFor(element("stepper-text size")).label, "110%")
        app.buttons["Increase text size"].tap()
        XCTAssertEqual(element("stepper-text size").label, "120%")
        app.buttons["Decrease text size"].tap()
        app.buttons["Decrease text size"].tap()
        XCTAssertEqual(element("stepper-text size").label, "100%")
        // Layout: vertical Japanese reads top to bottom, and the choice is lit.
        element("layout-vertical-ja").tap()
        XCTAssertTrue(element("layout-vertical-ja").isSelected)
        element("layout-book").tap()
        XCTAssertTrue(element("layout-book").isSelected)
        // A tap outside the panel closes it.
        tapPage(x: 0.5, y: 0.08)
        waitForGone(element("panel-display"))
        // The book is still on a page.
        tapPage(x: 0.5, y: 0.3)
        waitFor(pageNumber)
    }

    // MARK: Search

    func testSearchListsResultsAndStepsThroughThem() async throws {
        try await openBook("Picture Book")
        showBar()
        element("bar-search").tap()
        let field = waitFor(element("search-field"))
        field.tap()
        field.typeText("the\n")
        let count = waitFor(element("search-count"), timeout: 20)
        XCTAssertTrue(count.label.hasSuffix(" found"), count.label)
        waitFor(element("search-result-0")).tap()
        XCTAssertTrue(waitFor(element("search-count")).label.hasPrefix("1 of "), element("search-count").label)
        element("search-next").tap()
        let second = NSPredicate(format: "label BEGINSWITH %@", "2 of ")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: second, object: element("search-count"))], timeout: 10), .completed)
        attachScreenshot("search-marks")
        // One letter is not enough to search for.
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3) + "t\n")
        XCTAssertEqual(waitFor(element("search-message")).label, "Type at least two letters")
        element("search-close").tap()
        waitForGone(field)
        waitFor(pageNumber)
    }

    // MARK: Rapid reader

    func testTheRapidReaderOpensPausedPlaysAndReturns() async throws {
        try await openBook("Picture Book")
        tapPage(x: 0.9)
        waitForPage("2")
        showBar()
        element("bar-more").tap()
        waitFor(element("panel-more"))
        element("row-rapid-reader").tap()
        let word = waitFor(element("rsvp-word"), timeout: 15)
        // It opens paused on a word of the page, and never plays by itself.
        let first = word.value as? String ?? ""
        XCTAssertFalse(first.isEmpty)
        XCTAssertEqual(element("rsvp-speed").label, "250 WPM")
        sleep(1)
        XCTAssertEqual(word.value as? String, first)
        element("rsvp-play").tap()
        let moved = NSPredicate(format: "value != %@", first)
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: moved, object: word)], timeout: 10), .completed)
        element("rsvp-play").tap()
        element("rsvp-faster").tap()
        XCTAssertEqual(element("rsvp-speed").label, "275 WPM")
        attachScreenshot("rapid-reader")
        // The bar stays in the rapid reader. More takes the reader back to the page.
        element("bar-more").tap()
        element("row-return-to-page-view").tap()
        waitForGone(element("rsvp-word"))
        waitFor(pageNumber)
    }

    // MARK: Narration

    func testListeningPlaysFromThePageAndPauses() async throws {
        try await openBook("Narrated Tale")
        showBar()
        element("bar-more").tap()
        waitFor(element("panel-more"))
        let listen = waitFor(element("row-listen-from-this-page"), timeout: 20)
        let position = waitFor(element("narration-position"))
        let start = position.label
        listen.tap()
        // The row turns into Pause, and the position moves.
        waitFor(element("row-pause-narration"), timeout: 20)
        let moved = NSPredicate(format: "label != %@", start)
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: moved, object: position)], timeout: 15), .completed)
        XCTAssertEqual(element("narration-speed").label, "Listening speed 1.0x")
        app.buttons["Faster"].tap()
        XCTAssertEqual(element("narration-speed").label, "Listening speed 1.5x")
        attachScreenshot("listening")
        element("row-pause-narration").tap()
        waitFor(element("row-listen-from-this-page"))
        // Timed illustrations belong to this recording.
        waitFor(element("row-show-timed-illustrations")).tap()
        waitFor(element("illustration-view"))
        attachScreenshot("illustrations")
        element("bar-more").tap()
        waitFor(element("row-show-book-pages")).tap()
        waitForGone(element("illustration-view"))
    }

    /// A narrated book downloaded from its details page plays from its package with the server out
    /// of reach: the audio file opens, the position moves, and a timed illustration is drawn from
    /// its file.
    func testADownloadedNarratedBookPlaysWithTheServerUnreachable() async throws {
        let id = try await bookID("Narrated Tale")
        let settings = ["epub_reader.swipeHintShown": "YES", "epub_reader.swipeHintShown.rtl": "YES"]
        launchApp(arguments: ["-showDetails", id], defaults: settings)
        let download = app.buttons["Download"]
        if download.waitForExistence(timeout: 20) { download.tap() }
        let stored = element("detail-fact-Stored")
        for _ in 0..<90 where !(stored.exists && stored.label.contains("On this device")) {
            if !stored.exists { app.swipeUp() }
            pause(1)
        }
        XCTAssertTrue(stored.exists && stored.label.contains("On this device"), "The narrated book did not finish downloading")

        // The same data, and a server that does not answer.
        app.terminate()
        launchApp(connected: false, arguments: ["-serverURL", "http://127.0.0.1:9", "-serverToken", "unused", "-openItem", id],
                  defaults: settings, keepData: true)
        waitFor(pageNumber, timeout: 40)
        waitForSettledPage(timeout: 30)
        showBar()
        element("bar-more").tap()
        waitFor(element("panel-more"))
        let listen = waitFor(element("row-listen-from-this-page"), timeout: 20)
        let position = waitFor(element("narration-position"))
        let start = position.label
        listen.tap()
        waitFor(element("row-pause-narration"), timeout: 20)
        let moved = NSPredicate(format: "label != %@", start)
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: moved, object: position)], timeout: 15), .completed,
                       "The package's audio did not play")
        XCTAssertFalse(app.staticTexts[BookReaderUITests.playbackError].exists)
        waitFor(element("row-show-timed-illustrations")).tap()
        waitFor(element("illustration-view"))
        // The first timed illustration comes five seconds into the recording. The view is in the
        // tree whether or not its picture loaded, so the screen itself is looked at: without the
        // picture the area above the transcript is black.
        let picture = element("illustration-view")
        pause(8)
        var drawn = false
        for _ in 0..<30 where !drawn {
            drawn = isDrawn(picture)
            if !drawn { pause(0.5) }
        }
        attachScreenshot("offline-illustration")
        XCTAssertTrue(drawn, "The package's picture was not drawn: the view stayed black")
    }

    private static let playbackError = "Narration could not continue. Check the connection and try again."

    private func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    /// True when the upper half of an element is mostly something other than black.
    private func isDrawn(_ element: XCUIElement) -> Bool {
        guard let image = UIImage(data: element.screenshot().pngRepresentation)?.cgImage,
              let data = image.dataProvider?.data as Data?, image.bytesPerRow > 0 else { return false }
        let half = min(data.count, image.bytesPerRow * (image.height / 2))
        var lit = 0, seen = 0
        for index in stride(from: 0, to: half - 4, by: 4 * 97) {
            seen += 1
            if max(data[index], data[index + 1], data[index + 2]) > 40 { lit += 1 }
        }
        return seen > 0 && lit * 4 > seen
    }

    // MARK: Notes

    func testAnnotateThisPageOpensAPenNote() async throws {
        try await openBook("Picture Book")
        showBar()
        element("bar-more").tap()
        waitFor(element("row-annotate-this-page")).tap()
        let ink = waitFor(element("note-ink"), timeout: 15)
        XCTAssertEqual(ink.value as? String, "0 strokes")
        // The first stroke draws, and hides the bar.
        let from = ink.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3))
        from.press(forDuration: 0.05, thenDragTo: ink.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)))
        let drawn = NSPredicate(format: "value == %@", "1 strokes")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: drawn, object: ink)], timeout: 5), .completed)
        waitForGone(element("bar-pen"))
        attachScreenshot("page-note")
        // A tap on the foot band brings the bar back, and More returns to the book.
        element("note-foot").tap()
        waitFor(element("bar-more")).tap()
        waitFor(element("row-return-to-the-book")).tap()
        waitForGone(ink)
        // The book is as it was left, with its bar up.
        waitFor(element("bar-contents"))
    }

    func testALongPressPicksAParagraphAndHighlightsIt() async throws {
        // The highlight goes to the server. Left there, it sits under the taps of every later test of this book.
        let book = try await bookID("Picture Book")
        highlightsToRemove = (book, Set(serverHighlights(book).compactMap { $0["id"] as? String }))
        try await openBook("Picture Book")
        tapPage(x: 0.9)
        waitForPage("2")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).press(forDuration: 0.9)
        let card = waitFor(element("selection-card"))
        XCTAssertTrue(card.exists)
        waitFor(element("highlight-yellow")).tap()
        waitForGone(element("selection-card"))
        // The highlight is in the list, and a tap on it there comes back to the page.
        addTeardownBlock { @MainActor [self] in
            // The demo server is shared and highlights sync: take this one away again.
            if app.buttons["Done"].exists { app.buttons["Done"].tap() }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
            if element("highlight-delete").waitForExistence(timeout: 3) { element("highlight-delete").tap() }
            Thread.sleep(forTimeInterval: 1.5)
        }
        showBar()
        element("bar-more").tap()
        waitFor(element("row-highlights-and-notes")).tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "Chapter")).firstMatch.waitForExistence(timeout: 5)
                      || app.cells.firstMatch.waitForExistence(timeout: 5))
        attachScreenshot("highlights")
    }

    // MARK: Pictures of the reader

    /// Saves the screen under `.local/ios-dev/screenshots/books/` in this checkout, named for the device.
    private func saveScreenshot(_ name: String) {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".local/ios-dev/screenshots/books")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appendingPathComponent("\(device)-\(name).png"))
        attachScreenshot(name)
    }

    /// The page, the bar and the Display panel of a horizontal and a vertical book, upright and on its side.
    func testReaderPicturesInBothOrientations() async throws {
        defer { XCUIDevice.shared.orientation = .portrait }
        for (title, name) in [("Picture Book", "horizontal"), ("Vertical Ruby", "vertical")] {
            XCUIDevice.shared.orientation = .portrait
            try await openBook(title)
            tapPage(x: title == "Vertical Ruby" ? 0.1 : 0.9)
            waitForPage("2")
            tapPage(x: title == "Vertical Ruby" ? 0.1 : 0.9)
            waitForPage("3")
            sleep(1)
            saveScreenshot("\(name)-portrait-page")
            showBar()
            saveScreenshot("\(name)-portrait-bar")
            element("bar-display").tap()
            waitFor(element("panel-display"))
            saveScreenshot("\(name)-portrait-display")
            tapPage(x: 0.5, y: 0.08)
            waitForGone(element("panel-display"))
            tapPage(x: 0.5, y: 0.3)
            waitFor(pageNumber)
            // On its side the chapter is laid out again at the same words, two pages where they fit.
            XCUIDevice.shared.orientation = .landscapeLeft
            sleep(2)
            waitFor(pageNumber)
            waitForSettledPage(timeout: 30)
            sleep(1)
            saveScreenshot("\(name)-landscape-page")
            showBar()
            saveScreenshot("\(name)-landscape-bar")
            app.terminate()
        }
    }
}
