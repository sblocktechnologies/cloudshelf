import Foundation
import Testing
@testable import CloudShelf

/// The cases of Android's `PageTurnTest`, `PageLayoutStabilityTest`, `BookProgressTest` and the page-turn
/// cases of `ReaderLayoutTest`, `BookSearchTest` and `ReaderSettingsTest`, with the same numbers.
@Suite struct PageTurnRuleTests {
    // MARK: PageTurnTest

    @Test func horizontalSwipesChooseReadingDirection() {
        #expect(PageTurnRules.swipeDirection(dx: -240, dy: 25, minimum: 48) == 1)
        #expect(PageTurnRules.swipeDirection(dx: 240, dy: 25, minimum: 48) == -1)
    }

    @Test func tapsVerticalAndDiagonalGesturesDoNotTurnPages() {
        #expect(PageTurnRules.swipeDirection(dx: 20, dy: 0, minimum: 48) == 0)
        #expect(PageTurnRules.swipeDirection(dx: 30, dy: 300, minimum: 48) == 0)
        #expect(PageTurnRules.swipeDirection(dx: 240, dy: 240, minimum: 48) == 0)
    }

    @Test func forwardAndBackwardCurlEdgesMirrorExactly() {
        for progress in [0, 0.1, 0.5, 0.9, 1] {
            let forward = PageTurnRules.curlEdgeX(width: 1000, progress: progress, forward: true)
            let backward = PageTurnRules.curlEdgeX(width: 1000, progress: progress, forward: false)
            #expect(abs(forward + backward - 1000) <= 0.001)
        }
        #expect(PageTurnRules.curlEdgeX(width: 1000, progress: 0, forward: true) == 1000)
        #expect(PageTurnRules.curlEdgeX(width: 1000, progress: 1, forward: true) == 0)
        #expect(PageTurnRules.curlEdgeX(width: 1000, progress: 0, forward: false) == 0)
        #expect(PageTurnRules.curlEdgeX(width: 1000, progress: 1, forward: false) == 1000)
    }

    @Test func curlReleaseCompletesOrCancelsAtStableThresholds() {
        #expect(!PageTurnRules.curlReleaseCompletes(progress: 0.35, velocityPointsPerSecond: 899))
        #expect(PageTurnRules.curlReleaseCompletes(progress: 0.36, velocityPointsPerSecond: 0))
        #expect(PageTurnRules.curlReleaseCompletes(progress: 0.08, velocityPointsPerSecond: 900))
        #expect(!PageTurnRules.curlReleaseCompletes(progress: 0.079, velocityPointsPerSecond: 4000))
        #expect(!PageTurnRules.curlReleaseCompletes(progress: 0, velocityPointsPerSecond: 0))
    }

    @Test func curlProgressTracksFingerAndClampsToViewport() {
        #expect(PageTurnRules.curlDragProgress(directedDistance: -10, width: 1000) == 0)
        #expect(PageTurnRules.curlDragProgress(directedDistance: 250, width: 1000) == 0.25)
        #expect(PageTurnRules.curlDragProgress(directedDistance: 1200, width: 1000) == 1)
        #expect(PageTurnRules.curlDragProgress(directedDistance: 100, width: 0) == 0)
    }

    @Test func turnTargetPageNumberIsKnownAsTheTurnStarts() {
        #expect(PageTurnRules.turnTargetPageNumber(pageIndex: 3, lastPage: 9, forward: true) == 5)
        #expect(PageTurnRules.turnTargetPageNumber(pageIndex: 3, lastPage: 9, forward: false) == 3)
        #expect(PageTurnRules.turnTargetPageNumber(pageIndex: 9, lastPage: 9, forward: true) == 1)
        #expect(PageTurnRules.turnTargetPageNumber(pageIndex: 0, lastPage: 9, forward: false) == nil)
    }

    // MARK: ReaderLayoutTest

    @Test func rtlProgressionMirrorsGesturesAndCurlEdge() {
        #expect(PageTurnRules.logicalForward(physicalLeft: true, progression: .ltr))
        #expect(!PageTurnRules.logicalForward(physicalLeft: true, progression: .rtl))
        #expect(PageTurnRules.logicalForward(physicalLeft: false, progression: .rtl))
        #expect(!PageTurnRules.physicalLeft(logicalForward: true, progression: .rtl))
        #expect(PageTurnRules.physicalLeft(logicalForward: false, progression: .rtl))
    }

    @Test func sideTapsFollowPageProgressionAndMiddleTapRemainsControls() {
        #expect(PageTurnRules.turnForTap(x: 10, width: 1000, progression: .ltr) == false)
        #expect(PageTurnRules.turnForTap(x: 990, width: 1000, progression: .ltr) == true)
        #expect(PageTurnRules.turnForTap(x: 10, width: 1000, progression: .rtl) == true)
        #expect(PageTurnRules.turnForTap(x: 990, width: 1000, progression: .rtl) == false)
        #expect(PageTurnRules.turnForTap(x: 500, width: 1000, progression: .rtl) == nil)
        #expect(PageTurnRules.turnForTap(x: 0, width: 0, progression: .rtl) == nil)
    }

    // MARK: BookSearchTest

    @Test func aTapOrSwipeDuringATurnAsksForOneMoreTurn() {
        func gesture(_ x: Double, _ dx: Double, dy: Double = 0, ms: Int = 80, progression: PageProgression = .ltr) -> Bool? {
            PageTurnRules.queuedTurnGesture(downX: x, dx: dx, dy: dy, durationMs: ms, width: 1000, touchSlop: 8,
                                            minimumSwipe: 48, longPressMs: 400, progression: progression)
        }
        #expect(gesture(900, 2) == true)
        #expect(gesture(100, -3) == false)
        #expect(gesture(500, 0) == nil, "The middle third does not turn")
        #expect(gesture(900, 0, ms: 600) == nil, "A long press does not turn")
        #expect(gesture(800, -200) == true)
        #expect(gesture(200, 200) == false)
        #expect(gesture(500, 10, dy: 200) == nil, "A vertical drag does not turn")
        // Vertical Japanese runs right to left: the left side and a left-to-right swipe go on.
        #expect(gesture(100, 0, progression: .rtl) == true)
        #expect(gesture(200, 200, progression: .rtl) == true)
    }

    // MARK: BookPageView constants

    @Test func timingsAndThresholdsMatchAndroid() {
        #expect(PageTurnRules.turnDuration(distance: 1, hurried: false) == 0.26)
        #expect(PageTurnRules.turnDuration(distance: 0.1, hurried: false) == 0.09)
        #expect(PageTurnRules.turnDuration(distance: -0.5, hurried: false) == 0.13)
        #expect(PageTurnRules.turnDuration(distance: 1, hurried: true) == 0.11)
        #expect(PageTurnRules.turnDuration(distance: 0.1, hurried: true) == 0.024)
        #expect(PageTurnRules.holdProgress(0) == 0.35)
        #expect(PageTurnRules.holdProgress(0.5) == 0.5)
        #expect(PageTurnRules.holdProgress(0.95) == 0.86)
        #expect(PageTurnRules.decelerate(0) == 0)
        #expect(PageTurnRules.decelerate(1) == 1)
        #expect(abs(PageTurnRules.decelerate(0.5) - 0.875) < 1e-12)
        #expect(PageTurnRules.revealTimeoutMs == 2500)
        #expect(PageTurnRules.cancelRestoreFallbackMs == 2000)
        #expect(PageTurnRules.minimumSwipePoints == 48)
        #expect(PageTurnRules.maxSnapshotPixels == 5_500_000)
        #expect(PageTurnRules.tapTurnTouchYFraction == 0.75)
    }

    // MARK: PageLayoutStabilityTest

    private let portrait = PageLayoutSample(width: 1248, height: 1800, lastPage: 20, textZoom: 100)

    @Test func waitsForConsecutiveIdenticalLayoutSamples() {
        var stable = PageLayoutStability()
        do { let seen = stable.observe(portrait); #expect(!seen) }
        do { let seen = stable.observe(portrait); #expect(!seen) }
        do { let seen = stable.observe(portrait); #expect(seen) }
    }

    @Test func viewportAndFontAndPageCountChangesResetReadiness() {
        var stable = PageLayoutStability()
        var wide = portrait, tall = portrait, zoomed = portrait, longer = portrait
        wide.width = 1848
        tall.height = 2200
        zoomed.textZoom = 130
        longer.lastPage = 25
        for layout in [portrait, wide, tall, zoomed, longer] {
            do { let seen = stable.observe(layout); #expect(!seen) }
            do { let seen = stable.observe(layout); #expect(!seen) }
            do { let seen = stable.observe(layout); #expect(seen) }
        }
    }

    @Test func unmeasuredViewCannotSettleAndInvalidatesPriorSamples() {
        var stable = PageLayoutStability()
        for _ in 0..<2 { do { let seen = stable.observe(portrait); #expect(!seen) } }
        var unmeasured = portrait
        unmeasured.width = 0
        for _ in 0..<5 { do { let seen = stable.observe(unmeasured); #expect(!seen) } }
        do { let seen = stable.observe(portrait); #expect(!seen) }
        do { let seen = stable.observe(portrait); #expect(!seen) }
        do { let seen = stable.observe(portrait); #expect(seen) }
    }

    @Test func invalidBookmarksDoNotCrashOrProduceInvalidProgress() {
        for invalid in [Double.nan, .infinity, -.infinity] {
            #expect(BookPages.pageIndex(forFraction: invalid, lastPage: 20) == 0)
            #expect(BookPages.finiteFraction(invalid) == 0)
            #expect(BookPages.progress(weights: [10, 90], chapter: 0, fraction: invalid) == 0)
        }
        #expect(BookPages.pageIndex(forFraction: -1, lastPage: 20) == 0)
        #expect(BookPages.pageIndex(forFraction: 2, lastPage: 20) == 20)
    }

    // MARK: BookProgressTest

    @Test func bookmarkRestorationSnapsToWholePages() {
        #expect(BookPages.pageIndex(forFraction: 0, lastPage: 8) == 0)
        #expect(BookPages.pageIndex(forFraction: 0.5, lastPage: 8) == 4)
        #expect(BookPages.pageIndex(forFraction: 1, lastPage: 8) == 8)
        #expect(BookPages.pageIndex(forFraction: 0.8, lastPage: 0) == 0)
        // A half rounds up, as Kotlin's roundToInt does.
        #expect(BookPages.pageIndex(forFraction: 0.5, lastPage: 5) == 3)
    }

    @Test func wholeBookPagesCountMeasuredChaptersAndEstimateTheRest() {
        // Chapter 1 measured at 10 pages for 1000 characters: 100 per page, so 500 and 2000 estimate 5 and 20.
        let weights = [500, 1000, 2000]
        #expect(BookPages.pagesBefore(weights: weights, measured: [1: 10], chapter: 0) == 0)
        #expect(BookPages.pagesBefore(weights: weights, measured: [1: 10], chapter: 1) == 5)
        #expect(BookPages.pagesBefore(weights: weights, measured: [1: 10], chapter: 2) == 15)
        #expect(BookPages.pageCount(weights: weights, measured: [1: 10]) == 35)
        // Once laid out, a chapter counts its real pages: the next chapter starts right after its last page.
        #expect(BookPages.pagesBefore(weights: weights, measured: [0: 7, 1: 10], chapter: 2) == 17)
    }

    @Test func bookPagePositionIsTheInverseOfThePageNumbers() {
        let weights = [10, 30, 20]
        let measured = [0: 2, 1: 6]
        // Chapter 0 holds pages 0 and 1, chapter 1 pages 2 to 7, chapter 2 (estimated at 5 text a page) 8 to 11.
        #expect(BookPages.pagePosition(weights: weights, measured: measured, page: 0) == (0, 0))
        #expect(BookPages.pagePosition(weights: weights, measured: measured, page: 1) == (0, 1))
        #expect(BookPages.pagePosition(weights: weights, measured: measured, page: 2) == (1, 0))
        #expect(BookPages.pagePosition(weights: weights, measured: measured, page: 5).chapter == 1)
        #expect(BookPages.pagePosition(weights: weights, measured: measured, page: 5).fraction == Double(Float(0.6)))
        #expect(BookPages.pagePosition(weights: weights, measured: measured, page: 8) == (2, 0))
        #expect(BookPages.pagePosition(weights: weights, measured: measured, page: 11) == (2, 1))
        #expect(BookPages.pagePosition(weights: weights, measured: measured, page: 99) == (2, 1))
        #expect(BookPages.pagePosition(weights: [], measured: [:], page: 3) == (0, 0))
        for page in 0..<BookPages.pageCount(weights: weights, measured: measured) {
            let place = BookPages.pagePosition(weights: weights, measured: measured, page: page)
            let within = BookPages.pageIndex(forFraction: place.fraction,
                                             lastPage: BookPages.pagesIn(weights: weights, measured: measured, chapter: place.chapter) - 1)
            #expect(BookPages.pagesBefore(weights: weights, measured: measured, chapter: place.chapter) + within == page, "page \(page)")
        }
    }

    // MARK: ReaderSettingsTest

    @Test func repeatedReflowsKeepTheBookmarkInsteadOfRoundingItAway() {
        // SHELF-7: six setting changes in a row moved a 0.5 bookmark to 12/22 when each settle saved its rounded page.
        var bookmark = 0.5
        for lastPage in [23, 21, 25, 19, 27, 22] {
            let page = BookPages.pageIndex(forFraction: bookmark, lastPage: lastPage)
            bookmark = BookPages.settledFraction(bookmark: bookmark, pageIndex: page, lastPage: lastPage)
            #expect(bookmark == 0.5)
            #expect(abs(Double(page) / Double(lastPage) - 0.5) <= 0.5 / Double(lastPage) + 0.001)
        }
        // The fraction is Android's 32-bit Float division, widened.
        #expect(BookPages.settledFraction(bookmark: 0.5, pageIndex: 6, lastPage: 10) == Double(Float(6) / Float(10)))
        #expect(abs(BookPages.settledFraction(bookmark: 0.5, pageIndex: 6, lastPage: 10) - 0.6) <= 1e-6)
        #expect(BookPages.settledFraction(bookmark: 0.5, pageIndex: 0, lastPage: 0) == 0)
    }
}
