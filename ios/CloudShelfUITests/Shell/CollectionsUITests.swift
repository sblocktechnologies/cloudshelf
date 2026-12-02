import XCTest

/// Collections, a collection's own screen and Search, against the demo library.
final class CollectionsUITests: CloudShelfUITestCase {
    private func openCollections() {
        launchApp(arguments: ["-tab", "collections"])
        waitFor(element("collections-screen"), timeout: 30)
        waitFor(element("shelf-library-books"), timeout: 30)
    }

    /// Taps a pill of the Collections toolbar, scrolling the row sideways until it can be reached.
    private func tapToolbarPill(_ id: String) {
        let pill = element(id)
        let toolbar = element("collections-toolbar")
        for _ in 0..<5 where pill.frame.maxX > toolbar.frame.maxX - 8 { toolbar.swipeLeft() }
        for _ in 0..<5 where pill.frame.minX < toolbar.frame.minX + 8 { toolbar.swipeRight() }
        pill.tap()
    }

    func testToolbarFiltersByKindAndSwitchesLayout() {
        openCollections()
        XCTAssertTrue(element("pill-all").isSelected)
        XCTAssertTrue(element("pill-spines").isSelected)
        XCTAssertTrue(app.staticTexts["Recently Added"].exists)
        attachScreenshot("collections-spines")

        tapToolbarPill("pill-comics")
        XCTAssertTrue(element("pill-comics").isSelected)
        waitForGone(element("shelf-library-books"))
        XCTAssertTrue(element("shelf-library-comics").exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "\\d+ pieces · \\d+ series")).firstMatch.exists)

        tapToolbarPill("pill-all")
        waitFor(element("shelf-library-books"))

        tapToolbarPill("pill-covers")
        XCTAssertTrue(element("pill-covers").isSelected)
        waitFor(element("cover-shelf"))
        attachScreenshot("collections-covers")
        tapToolbarPill("pill-spines")
        waitFor(element("spine-shelf"))
    }

    func testOfflineIsAFilterWithASummaryLine() {
        openCollections()
        // The pills scroll sideways. Offline is the last one.
        tapToolbarPill("pill-offline")
        let summary = waitFor(element("offline-summary"))
        XCTAssertEqual(summary.label, "Nothing is downloaded yet. Download an item from its details screen to keep it on this device.")
        waitForGone(element("shelf-library-books"))
        tapToolbarPill("pill-offline")
        waitFor(element("shelf-library-books"))
    }

    func testViewAllOpensTheCollectionWithItsLayoutsAndSearch() {
        openCollections()
        element("view-all-library-books").tap()
        waitFor(element("library-screen"))
        XCTAssertEqual(element("library-title").label, "Books, BOOKS")
        // The demo library grows, so the test reads the count instead of knowing it.
        let all = element("library-count").label
        let total = all.split(separator: " ")[0]
        XCTAssertEqual(all, "\(total) of \(total) editions")
        XCTAssertTrue(element("pill-covers").isSelected)
        // Collections stays lit on a collection's own screen.
        XCTAssertTrue(element(ShellID.barCollections).isSelected)
        attachScreenshot("library-covers")

        element("pill-details").tap()
        waitFor(element("library-details"))
        attachScreenshot("library-details")
        element("pill-spines").tap()
        waitFor(element("spine-shelf"))
        attachScreenshot("library-spines")

        let field = element(ShellID.searchField)
        field.tap()
        field.typeText("lighthouse")
        XCTAssertEqual(element("library-count").label, "1 of \(total) editions")
        field.typeText("zzz")
        waitFor(app.staticTexts["No matches"])
        element("clear-filters").tap()
        XCTAssertEqual(element("library-count").label, all)

        element(ShellID.back).tap()
        waitFor(element("collections-screen"))
    }

    /// A collection's search text lasts as long as its screen. Opened again, it starts empty.
    func testACollectionOpenedAgainStartsOver() {
        openCollections()
        element("view-all-library-books").tap()
        let all = waitFor(element("library-count")).label
        let field = element(ShellID.searchField)
        field.tap()
        field.typeText("lighthouse\n")
        XCTAssertNotEqual(element("library-count").label, all)
        element("pill-details").tap()
        waitFor(element("library-details"))
        // The count, the field and the pills stay in place over the list.
        element("library-list").swipeUp()
        XCTAssertTrue(field.isHittable)
        XCTAssertTrue(element("pill-details").isHittable)

        element(ShellID.back).tap()
        waitFor(element("collections-screen"))
        element("view-all-library-books").tap()
        XCTAssertEqual(waitFor(element("library-count")).label, all)
        XCTAssertTrue(element("pill-covers").isSelected)
    }

    /// Collections keeps its place while Activity shows, the scroll included.
    func testCollectionsKeepsItsScrollWhileActivityShows() {
        openCollections()
        let screen = element("collections-screen")
        let last = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'view-all-library-'")).allElementsBoundByIndex.last
        guard let last, !last.isHittable else { return }
        for _ in 0..<6 where !last.isHittable { screen.swipeUp() }
        XCTAssertTrue(last.isHittable)
        let place = last.frame.minY
        element(ShellID.barActivity).tap()
        waitForGone(screen)
        element(ShellID.barCollections).tap()
        waitFor(screen)
        XCTAssertTrue(waitFor(last).isHittable)
        XCTAssertEqual(last.frame.minY, place, accuracy: 4)
    }

    /// The top-left arrow leaves at once, with an object selected too. Only Back's own order clears first.
    func testTheBackArrowLeavesWithASelection() {
        openCollections()
        element("view-all-library-comics").tap()
        waitFor(element("library-covers"))
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'card-'")).firstMatch.tap()
        waitFor(element("shelf-actions-dock"))
        element(ShellID.back).tap()
        waitForGone(element("library-screen"))
        waitFor(element("collections-screen"))
    }

    func testFirstTapSelectsAndShowsTheDockThenDetailsOpens() async throws {
        openCollections()
        element("view-all-library-comics").tap()
        waitFor(element("library-covers"))
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'card-'"))
        XCTAssertGreaterThanOrEqual(cards.count, 2)
        let first = cards.element(boundBy: 0)
        first.tap()
        waitFor(element("shelf-actions-dock"))
        XCTAssertTrue(first.isSelected)
        XCTAssertEqual(element("shelf-actions-primary").label, "Read")
        attachScreenshot("library-dock")
        element("shelf-actions-details").tap()
        waitForGone(element("library-screen"))
    }

    func testSearchFindsAcrossCollectionsAndOpensDetails() {
        launchApp()
        waitForShelf()
        element(ShellID.barSearch).tap()
        let field = waitFor(element(ShellID.searchField))
        XCTAssertTrue(element("search-hint").exists)
        // The field has the keyboard when the screen opens empty.
        field.typeText("paper rockets")
        XCTAssertEqual(waitFor(element("search-count")).label, "2 found")
        attachScreenshot("search-results")
        field.typeText("zzz")
        waitFor(app.staticTexts["No matches"])
        element("clear-filters").tap()
        waitFor(element("search-hint"))
        field.tap()
        field.typeText("tides")
        XCTAssertEqual(waitFor(element("search-count")).label, "1 found")
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'row-item-'")).firstMatch.tap()
        waitForGone(element("search-screen"))
    }
}
