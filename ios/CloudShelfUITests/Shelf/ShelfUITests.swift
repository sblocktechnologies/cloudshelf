import XCTest

/// The main shelf's touch rules against the development server's demo library: the first tap
/// selects, a tap on the selected object starts it, a double tap does both, a drag moves the
/// selection and never opens anything.
final class ShelfUITests: CloudShelfUITestCase {
    private var spines: XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'spine-'"))
    }

    /// The spines on screen, left to right.
    private func orderedSpines() -> [XCUIElement] {
        spines.allElementsBoundByIndex.filter(\.exists).sorted { $0.frame.minX < $1.frame.minX }
    }

    private func selectedSpine() -> XCUIElement {
        spines.matching(NSPredicate(format: "label CONTAINS 'cover revealed'")).firstMatch
    }

    private func selectedIdentifier() -> String { selectedSpine().identifier }

    private func waitForSelection(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        let selected = spines.matching(NSPredicate(format: "label CONTAINS 'cover revealed' AND identifier == %@", identifier)).firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 5), "\(identifier) was not selected", file: file, line: line)
    }

    private func launchShelf() {
        launchApp()
        waitForShelf()
        waitFor(selectedSpine(), timeout: 30)
    }

    /// A reader or player covers the whole screen, bar included. The shelf stays in the tree under it.
    private func waitForSomethingOverTheShelf(file: StaticString = #filePath, line: UInt = #line) {
        let bar = element(ShellID.barShelf)
        let deadline = Date().addingTimeInterval(15)
        while bar.exists, bar.isHittable, Date() < deadline { Thread.sleep(forTimeInterval: 0.3) }
        XCTAssertFalse(bar.exists && bar.isHittable, "nothing opened over the shelf", file: file, line: line)
    }

    /// Lets a following tap count as a new tap, not the second half of a double tap.
    private func pause() { Thread.sleep(forTimeInterval: 0.6) }

    func testShelfStartsWithASelectionAndItsActionRow() {
        launchShelf()
        let filter = waitFor(element("collection-filter"))
        XCTAssertTrue(filter.label.contains("ALL COLLECTIONS"), filter.label)
        XCTAssertTrue(filter.label.contains("editions"), filter.label)
        // The first edition is selected on a new install, and the row says what a tap will do.
        XCTAssertEqual(selectedIdentifier(), orderedSpines().first?.identifier)
        XCTAssertTrue(selectedSpine().label.contains("activate again to"), selectedSpine().label)
        waitFor(element("shelf-actions-title"))
        waitFor(element("shelf-primary"))
        waitFor(element("shelf-details"))
        attachScreenshot("shelf")
    }

    func testFirstTapSelectsAndASecondTapStarts() {
        launchShelf()
        let all = orderedSpines()
        XCTAssertGreaterThan(all.count, 3)
        let title = element("shelf-actions-title").label
        // A comic: it opens in the reader without a download.
        let comic = spines.matching(NSPredicate(format: "label CONTAINS 'Comic' AND NOT (label CONTAINS 'cover revealed')")).firstMatch
        let id = waitFor(comic).identifier
        comic.tap()
        waitForSelection(id)
        XCTAssertNotEqual(element("shelf-actions-title").label, title)
        XCTAssertEqual(element("shelf-primary").label, "Read")
        // One tap only selects: the shelf is still here.
        pause()
        XCTAssertTrue(element(ShellID.barShelf).isHittable)
        selectedSpine().tap()
        waitForSomethingOverTheShelf()
    }

    func testADoubleTapSelectsAndStartsOnce() {
        launchShelf()
        let comic = spines.matching(NSPredicate(format: "label CONTAINS 'Comic' AND NOT (label CONTAINS 'cover revealed')")).firstMatch
        waitFor(comic).doubleTap()
        waitForSomethingOverTheShelf()
    }

    func testADragMovesTheSelectionAndOpensNothing() {
        launchShelf()
        let ids = orderedSpines().map(\.identifier)
        XCTAssertGreaterThan(ids.count, 4)
        XCTAssertEqual(selectedIdentifier(), ids[0])
        // Drag on the row itself, beside the selected cover.
        let shelf = selectedSpine()
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0)).withOffset(CGVector(dx: 0, dy: shelf.frame.midY))
        // Left by a little over three steps of 30 points (plus the slop the drag starts after).
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -105, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.2)
        waitForSelection(ids[3])
        XCTAssertTrue(shelf.exists)
        XCTAssertFalse(element("detail-title").exists)
        // A fast swipe has no inertia: it moves only as far as the finger did, and stops at the first edition.
        let back = app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0)).withOffset(CGVector(dx: 0, dy: shelf.frame.midY))
        back.press(forDuration: 0.05, thenDragTo: back.withOffset(CGVector(dx: 75, dy: 0)), withVelocity: .fast, thenHoldForDuration: 0.2)
        waitForSelection(ids[1])
        back.press(forDuration: 0.05, thenDragTo: back.withOffset(CGVector(dx: 220, dy: 0)), withVelocity: .fast, thenHoldForDuration: 0.2)
        waitForSelection(ids[0])
        XCTAssertTrue(shelf.exists)
    }

    func testFilterAndSelectionSurviveARelaunch() throws {
        launchShelf()
        element("collection-filter").tap()
        waitFor(element("collection-menu"))
        waitFor(element("collection-option-all"))
        waitFor(element("collection-option-comics")).tap()
        waitForGone(element("collection-menu"))
        let filter = element("collection-filter")
        XCTAssertTrue(filter.label.contains("COMICS"), filter.label)
        // Every comic is its own edition. The demo library decides how many there are.
        let comics = try serverItems("comics").count
        XCTAssertGreaterThanOrEqual(comics, 2)
        XCTAssertTrue(filter.label.contains("\(comics) editions"), filter.label)
        XCTAssertEqual(orderedSpines().count, comics)
        let second = orderedSpines()[1]
        let id = second.identifier
        second.tap()
        waitForSelection(id)
        // Settings reach the disk a moment after they change.
        Thread.sleep(forTimeInterval: 2)

        launchApp(keepData: true)
        waitForShelf()
        waitFor(selectedSpine(), timeout: 30)
        XCTAssertTrue(element("collection-filter").label.contains("COMICS"))
        XCTAssertEqual(selectedIdentifier(), id)
    }

    func testDetailsButtonOpensTheDetailsPageAndBackReturns() {
        launchShelf()
        let title = element("shelf-actions-title").label
        element("shelf-details").tap()
                XCTAssertEqual(waitFor(element("detail-title")).label, title)
        let object = waitFor(element("package-object"))
        XCTAssertTrue(object.label.contains("interactive physical package"), object.label)
        attachScreenshot("details")
        element("nav-back").tap()
        waitFor(selectedSpine())
    }

    func testTheDetailsObjectTurnsWithAFingerAndAVerticalDragScrollsThePage() {
        launchShelf()
        element("shelf-details").tap()
        let object = waitFor(element("package-object"))
        // Let the opening turn start, then stop it with a touch.
        Thread.sleep(forTimeInterval: 0.5)
        object.tap()
        Thread.sleep(forTimeInterval: 0.3)
        let before = object.value as? String ?? ""
        let centre = object.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        centre.press(forDuration: 0.05, thenDragTo: centre.withOffset(CGVector(dx: 120, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.3)
        let after = object.value as? String ?? ""
        XCTAssertNotEqual(before, after, "the object did not turn")
        XCTAssertTrue(after.hasPrefix("yaw "), after)
        // Upright on a phone the page is stacked: a vertical drag on the stage scrolls it.
        guard XCUIDevice.shared.orientation.isPortrait || app.frame.height > app.frame.width, app.frame.width < 600 else { return }
        let top = object.frame.minY
        centre.press(forDuration: 0.05, thenDragTo: centre.withOffset(CGVector(dx: 0, dy: -200)), withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertLessThan(object.frame.minY, top - 50, "the page did not scroll")
    }
}
