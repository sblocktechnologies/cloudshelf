import CoreGraphics
import Foundation
import Testing
@testable import CloudShelf

private let sha = String(repeating: "a", count: 64)
private let oldSha = String(repeating: "b", count: 64)

private func state(_ page: Int, _ count: Int, _ mode: PageReaderMode) -> PageReaderState {
    var state = PageReaderReducer.restore(itemID: "comic", fileSha256: sha, pageCount: count, defaultMode: mode)
    state.pageIndex = page
    return state
}

private func checkpoint(page: Int, fraction: Double = 0, mode: PageReaderMode = .page, direction: PageDirection? = nil, sha file: String = sha) -> PageCheckpoint {
    PageCheckpoint(itemID: "comic", fileSha256: file, manifestVersion: 1, pageIndex: page, withinPageFraction: fraction, mode: mode, directionOverride: direction, updatedAt: 10)
}

/// Android's `ReaderReducerTest`, case for case.
@Suite struct PageReaderReducerTests {
    @Test func restoreClampsExactCheckpointAndPreservesItsLayout() {
        let state = PageReaderReducer.restore(itemID: "comic", fileSha256: sha, pageCount: 5, defaultMode: .scroll,
                                              exactCheckpoint: checkpoint(page: 99, fraction: 1.4, mode: .manga, direction: .rtl))
        #expect(state.pageIndex == 4)
        #expect(state.withinPageFraction == 1)
        #expect(state.mode == .manga)
        #expect(state.resolvedDirection == .rtl)
    }

    @Test func manifestChangeUsesSameDocumentCheckpointOnlyAsLocatorSeed() {
        let state = PageReaderReducer.restore(itemID: "comic", fileSha256: sha, pageCount: 8, defaultMode: .page,
                                              exactCheckpoint: checkpoint(page: 3, fraction: 0.75, mode: .manga, direction: .rtl), manifestVersion: 2)
        #expect(state.pageIndex == 3)
        #expect(state.withinPageFraction == 0)
        #expect(state.mode == .page)
        #expect(state.directionOverride == nil)
        #expect(state.manifestVersion == 2)
    }

    @Test func checkpointForAnotherRevisionSeedsOnlyClampedLocator() {
        let state = PageReaderReducer.restore(itemID: "comic", fileSha256: sha, pageCount: 4, defaultMode: .page,
                                              previousRevisionCheckpoint: checkpoint(page: 8, fraction: 0.75, mode: .manga, direction: .rtl, sha: oldSha))
        #expect(state.pageIndex == 3)
        #expect(state.withinPageFraction == 0)
        #expect(state.mode == .page)
        #expect(state.directionOverride == nil)
        #expect(state.checkpoint(updatedAt: 50).fileSha256 == sha)
    }

    @Test func checkpointForAnotherItemNeverSeedsLocator() {
        var other = checkpoint(page: 3)
        other.itemID = "other"
        #expect(PageReaderReducer.restore(itemID: "comic", fileSha256: sha, pageCount: 8, defaultMode: .scroll, previousRevisionCheckpoint: other).pageIndex == 0)
    }

    @Test func pageNavigationClampsAtBothDocumentEnds() {
        var current = state(0, 3, .page)
        current = PageReaderReducer.reduce(current, .previous)
        #expect(current.pageIndex == 0)
        for _ in 0..<5 { current = PageReaderReducer.reduce(current, .next) }
        #expect(current.pageIndex == 2)
    }

    @Test func spreadNavigationPreservesLocatorPositionWithinSlot() {
        var current = state(1, 8, .page)
        current = PageReaderReducer.reduce(current, .next, twoPages: true)
        #expect(current.pageIndex == 3)
        current = PageReaderReducer.reduce(current, .previous, twoPages: true)
        #expect(current.pageIndex == 1)
    }

    @Test func spreadNavigationAtFullBoundarySpreadDoesNotMutateLocator() {
        for (page, action) in [(1, PageReaderAction.previous), (4, .next), (5, .next)] {
            var edge = state(page, 6, .page)
            edge.withinPageFraction = 0.4
            #expect(PageReaderReducer.reduce(edge, action, twoPages: true) == edge)
        }
    }

    @Test func singlePageFallbackNavigatesEverySpreadAndMangaPage() {
        for mode in [PageReaderMode.page, .manga] {
            for start in [0, 1] {
                let next = PageReaderReducer.reduce(state(start, 5, mode), .next, twoPages: false)
                #expect(next.pageIndex == start + 1)
                #expect(PageReaderReducer.reduce(next, .previous, twoPages: false).pageIndex == start)
            }
        }
        let manga = state(2, 5, .manga)
        #expect(PageReaderReducer.reduce(manga, .physicalLeft).pageIndex == 3)
        #expect(PageReaderReducer.reduce(manga, .physicalRight).pageIndex == 1)
    }

    @Test func oddFinalSpreadPreservesAvailableLocatorOffsetAndNeverDuplicatesAPage() {
        let final = PageReaderReducer.reduce(state(3, 5, .page), .next, twoPages: true)
        #expect(final.pageIndex == 4)
        #expect(PageReaderReducer.reduce(final, .next, twoPages: true) == final)
        #expect(PageReaderReducer.reduce(final, .previous, twoPages: true).pageIndex == 2)
        let pages = PageReaderReducer.spreadPages(state(4, 5, .page))
        #expect(pages.left == 4 && pages.right == nil)
    }

    @Test func spreadsPlaceLowerPageOnOppositeSides() {
        let ltr = state(1, 4, .page)
        var rtl = ltr
        rtl.directionOverride = .rtl
        #expect(PageReaderReducer.spreadPages(ltr).left == 0 && PageReaderReducer.spreadPages(ltr).right == 1)
        #expect(PageReaderReducer.spreadPages(rtl).left == 1 && PageReaderReducer.spreadPages(rtl).right == 0)
        #expect(ltr.pageIndex == 1 && rtl.pageIndex == 1)
    }

    @Test func mangaAlwaysResolvesRTLAndReversesPhysicalNavigation() {
        var current = state(2, 7, .manga)
        current.metadataDirection = .ltr
        current.directionOverride = .ltr
        #expect(current.resolvedDirection == .rtl)
        current = PageReaderReducer.reduce(current, .physicalLeft, twoPages: true)
        #expect(current.pageIndex == 4)
        current = PageReaderReducer.reduce(current, .physicalRight, twoPages: true)
        #expect(current.pageIndex == 2)
        var firstUpper = current
        firstUpper.pageIndex = 1
        #expect(PageReaderReducer.reduce(firstUpper, .physicalRight, twoPages: true) == firstUpper)
    }

    @Test func modeAndDirectionChangesNeverRewriteLocator() {
        var current = state(5, 9, .page)
        current.withinPageFraction = 0.6
        current = PageReaderReducer.reduce(current, .setMode(.manga))
        #expect(current.pageIndex == 5 && current.withinPageFraction == 0)
        current = PageReaderReducer.reduce(current, .setDirectionOverride(.rtl))
        #expect(current.pageIndex == 5 && current.directionOverride == .rtl)
    }

    @Test func explicitLocatorAndScrollFractionAreClamped() {
        var current = state(1, 4, .scroll)
        current = PageReaderReducer.reduce(current, .selectPage(-3, fraction: -0.2))
        #expect(current.pageIndex == 0 && current.withinPageFraction == 0)
        current = PageReaderReducer.reduce(current, .selectPage(10, fraction: 2))
        #expect(current.pageIndex == 3 && current.withinPageFraction == 1)
        current = PageReaderReducer.reduce(current, .selectPage(2, fraction: .nan))
        #expect(current.withinPageFraction == 0)
    }

    @Test func pageModeStepsAPairOnlyWhileFacingPagesAreShown() {
        let start = state(2, 9, .page)
        #expect(PageReaderReducer.reduce(start, .next, twoPages: true).pageIndex == 4)
        #expect(PageReaderReducer.reduce(start, .previous, twoPages: true).pageIndex == 0)
        #expect(PageReaderReducer.reduce(start, .next, twoPages: false).pageIndex == 3)
        #expect(PageReaderReducer.reduce(start, .next).pageIndex == 3)
        // Scroll moves page by page whatever the screen.
        #expect(PageReaderReducer.reduce(state(2, 9, .scroll), .next, twoPages: true).pageIndex == 3)
    }

    @Test func aLayoutSavedAsSpreadReadsAsPage() {
        #expect(PageReaderMode.parse("SPREAD") == .page)
        #expect(PageReaderMode.parse("MANGA") == .manga)
        #expect(PageReaderMode.parse("SCROLL") == .scroll)
        #expect(PageReaderMode.parse("SIDEWAYS") == nil)
        #expect(PageReaderMode.parse("TEXT") == nil)
        #expect(PageReaderMode.parse(nil) == nil)
    }

    /// The record the page reader syncs: Android's four fields, with "" for no direction override.
    @MainActor @Test func theSyncedLocatorIsAndroids() throws {
        var current = state(41, 90, .manga)
        current.withinPageFraction = 0.25
        let locator = PageReaderModel.locator(for: current.checkpoint(updatedAt: 1))
        #expect(locator.page == 41 && locator.fraction == 0.25 && locator.mode == "MANGA" && locator.direction == "")
        current.directionOverride = .rtl
        #expect(PageReaderModel.locator(for: current.checkpoint(updatedAt: 1)).direction == "RTL")
    }
}

/// Android's `ReaderInteractionTest`.
@Suite struct PageInteractionTests {
    private func gesture(dx: CGFloat, dy: CGFloat = 0, zoom: CGFloat = 1, left: Bool = false, right: Bool = false, pinched: Bool = false, cancelled: Bool = false) -> PageGestureResult {
        PageInteraction.arbitrate(PageDrag(deltaX: dx, deltaY: dy, zoomScale: zoom, atLeftEdge: left, atRightEdge: right, pinched: pinched, cancelled: cancelled))
    }

    @Test func doubleTapTogglesFitAndHighDetail() {
        let zoomed = PageInteraction.doubleTap(PageZoom())
        #expect(zoomed.scale == 2.5)
        #expect(PageInteraction.doubleTap(zoomed) == PageZoom())
    }

    @Test func pinchClampsScaleAndResetClearsPan() {
        var zoom = PageInteraction.setScale(PageZoom(), 20)
        #expect(zoom.scale == 8)
        zoom = PageInteraction.pan(zoom, dxFraction: 2, dyFraction: -2)
        #expect(zoom.panX == 1 && zoom.panY == -1)
        #expect(PageInteraction.setScale(zoom, 1) == PageZoom())
        #expect(PageInteraction.pan(PageZoom(), dxFraction: 0.5, dyFraction: 0.5) == PageZoom())
    }

    @Test func fitSwipeTurnsOnceWhileVerticalPinchAndCancellationDoNot() {
        #expect(gesture(dx: -80) == .physicalRight)
        #expect(gesture(dx: 80) == .physicalLeft)
        #expect(gesture(dx: -63) == .none)
        #expect(gesture(dx: -80, dy: 90) == .none)
        #expect(gesture(dx: -80, pinched: true) == .none)
        #expect(gesture(dx: -80, cancelled: true) == .none)
    }

    @Test func zoomDragPansUntilAGestureStartsAtTheEdgeAndCrossesTheHandoff() {
        #expect(gesture(dx: -200, zoom: 3, right: false) == .pan)
        #expect(gesture(dx: -40, zoom: 3, right: true) == .pan)
        #expect(gesture(dx: -60, zoom: 3, right: true) == .physicalRight)
        #expect(gesture(dx: 60, zoom: 3, left: true) == .physicalLeft)
    }

    @Test func inputMappingReversesShoulderSemanticsForRTL() {
        #expect(PageInputMapper.map(.l1, direction: .ltr) == .previous)
        #expect(PageInputMapper.map(.l1, direction: .rtl) == .next)
        #expect(PageInputMapper.map(.r1, direction: .rtl) == .previous)
        #expect(PageInputMapper.map(.pageUp, direction: .rtl) == .previous)
        #expect(PageInputMapper.map(.down, direction: .rtl) == .next)
        #expect(PageInputMapper.map(.left, direction: .rtl) == .physicalLeft)
        #expect(PageInputMapper.map(.activate, direction: .ltr) == .toggleChrome)
        #expect(PageInputMapper.map(.back, direction: .ltr) == .back)
    }

    @Test func tapZonesAreThirdsOfTheScreen() {
        #expect(PageInteraction.screenSide(x: 339, width: 1000) == -1)
        #expect(PageInteraction.screenSide(x: 341, width: 1000) == 0)
        #expect(PageInteraction.screenSide(x: 659, width: 1000) == 0)
        #expect(PageInteraction.screenSide(x: 661, width: 1000) == 1)
    }
}

/// Android's `DominantPageTrackerTest`.
@Suite struct DominantPageTests {
    @Test func greatestVisiblePageWinsOnlyAboveTheThreshold() {
        let dominant = DominantPage.select([PageVisibility(pageIndex: 3, visible: 550, total: 1000, topOffset: -450, viewport: 1000),
                                            PageVisibility(pageIndex: 4, visible: 800, total: 1000, topOffset: 550, viewport: 1000)])
        #expect(dominant?.pageIndex == 4)
        #expect(dominant?.withinPageFraction == 0)
    }

    @Test func noPageBelow55PercentIsReported() {
        #expect(DominantPage.select([PageVisibility(pageIndex: 2, visible: 549, total: 1000, topOffset: -100, viewport: 1000)]) == nil)
    }

    @Test func withinPageFractionComesFromTheOffset() {
        #expect(DominantPage.select([PageVisibility(pageIndex: 2, visible: 600, total: 1000, topOffset: -400, viewport: 1000)])?.withinPageFraction == 0.4)
    }

    @Test func aPageTallerThanTheViewportCanBeDominant() {
        let dominant = DominantPage.select([PageVisibility(pageIndex: 7, visible: 1080, total: 2880, topOffset: -900, viewport: 1080)])
        #expect(dominant?.pageIndex == 7)
        #expect(dominant?.visibleFraction == 1)
        #expect(dominant?.withinPageFraction == 900.0 / 2880.0)
    }

    @Test func tiesGoToTheEarlierPage() {
        let dominant = DominantPage.select([PageVisibility(pageIndex: 5, visible: 600, total: 1000, topOffset: 0, viewport: 1000),
                                            PageVisibility(pageIndex: 4, visible: 600, total: 1000, topOffset: 0, viewport: 1000)])
        #expect(dominant?.pageIndex == 4)
    }
}

/// Android's `ReaderLayoutPolicyTest`, without the hinge cases. Points stand for its pixels.
@Suite struct PageLayoutPolicyTests {
    private func policy(_ width: CGFloat, _ height: CGFloat, _ mode: PageReaderMode, _ pages: PageSpread = .auto, aspect: CGFloat? = nil) -> PageLayoutResult {
        PageLayoutPolicy.calculate(PageLayoutInput(mode: mode, width: width, height: height, pageAspect: aspect, pages: pages))
    }

    @Test func twoPagesNeedTwoPanesOf240Points() {
        #expect(policy(540, 400, .page, .two).showsTwoPages)
        #expect(policy(540, 400, .page, .two).canShowTwo)
        #expect(!policy(450, 400, .page, .two).showsTwoPages)
        #expect(!policy(450, 400, .page, .two).canShowTwo)
        #expect(!policy(540, 400, .page).showsTwoPages)
        #expect(!policy(540, 400, .page, .one).showsTwoPages)
        // Scroll is one column whatever the setting.
        #expect(!policy(540, 400, .scroll, .two).showsTwoPages)
        #expect(!policy(540, 400, .scroll, .two).canShowTwo)
    }

    @Test func thePagesSettingDecidesBetweenOneAndTwoFacingPages() {
        #expect(policy(1972, 1100, .manga, aspect: 2.0 / 3).showsTwoPages)
        #expect(!policy(1972, 1100, .manga, .one, aspect: 2.0 / 3).showsTwoPages)
        #expect(policy(1972, 1100, .manga, .one, aspect: 2.0 / 3).pages == .one)
        // A near-square screen: Auto keeps one page at full height, Two puts two smaller pages side by side.
        #expect(!policy(2176, 1812, .page, aspect: 0.7).showsTwoPages)
        let two = policy(2176, 1812, .page, .two, aspect: 0.7)
        #expect(two.showsTwoPages)
        #expect(two.regions[0].maxX == two.regions[1].minX)
        #expect(two.regions[0].maxX == 1088)
        // Without a page shape, two pages share the screen in halves.
        #expect(policy(1200, 800, .page, .two).regions == [CGRect(x: 0, y: 0, width: 600, height: 800), CGRect(x: 600, y: 0, width: 600, height: 800)])
    }

    @Test func sideInsetsNarrowThePageArea() {
        let result = PageLayoutPolicy.calculate(PageLayoutInput(mode: .page, width: 800, height: 1000, insetLeft: 20, insetRight: 40))
        #expect(result.regions == [CGRect(x: 20, y: 0, width: 740, height: 1000)])
    }

    @Test func layoutsShareGeometryWhateverTheLocator() {
        #expect(policy(1848, 2448, .scroll).sameGeometry(policy(1848, 2448, .scroll)))
        #expect(!policy(1848, 2448, .scroll).sameGeometry(policy(1080, 2448, .scroll)))
    }

    @Test func pageModeShowsTwoFacingPagesOnAWideScreenAndOneOnATallOne() {
        let wide = policy(1972, 1100, .page, aspect: 2.0 / 3)
        #expect(wide.showsTwoPages)
        #expect(wide.regions == [CGRect(x: 253, y: 0, width: 733, height: 1100), CGRect(x: 986, y: 0, width: 733, height: 1100)])
        let tall = policy(1248, 1820, .page, aspect: 2.0 / 3)
        #expect(!tall.showsTwoPages)
        #expect(tall.regions == [CGRect(x: 0, y: 0, width: 1248, height: 1820)])
    }

    @Test func pageModeKeepsOnePageForLandscapePagesAndUnknownShapes() {
        #expect(!policy(1972, 1100, .page, aspect: 4.0 / 3).showsTwoPages)
        #expect(!policy(1972, 1100, .page).showsTwoPages)
        #expect(!policy(1972, 1100, .scroll, aspect: 2.0 / 3).showsTwoPages)
    }
}

/// The curl's rules (`PageReaderCurlTest`, `PageTurnTest`) and Android's sizes.
@Suite struct PageCurlRulesTests {
    @Test func goingOnLiftsTheEdgeTheNextPageComesFrom() {
        #expect(PageCurlRules.liftsRightEdge(step: 1, direction: .ltr))
        #expect(!PageCurlRules.liftsRightEdge(step: -1, direction: .ltr))
        #expect(!PageCurlRules.liftsRightEdge(step: 2, direction: .rtl))
        #expect(PageCurlRules.liftsRightEdge(step: -2, direction: .rtl))
    }

    @Test func onlyAStepOfOneOrTwoPagesCurls() {
        #expect(PageCurlRules.isTurn(step: 1) && PageCurlRules.isTurn(step: -2))
        #expect(!PageCurlRules.isTurn(step: 0) && !PageCurlRules.isTurn(step: 3) && !PageCurlRules.isTurn(step: -7))
    }

    @Test func aDragStartsOnlyWhenClearlySideways() {
        #expect(PageCurlRules.dragStarts(dx: 5, dy: 0, slop: 10) == nil)
        #expect(PageCurlRules.dragStarts(dx: -30, dy: 5, slop: 10) == true)
        #expect(PageCurlRules.dragStarts(dx: 20, dy: 15, slop: 10) == nil)
        #expect(PageCurlRules.dragStarts(dx: 12, dy: 30, slop: 10) == false)
        #expect(PageCurlRules.dragStarts(dx: 0, dy: 11, slop: 10) == false)
    }

    @Test func releaseLandsPastAThirdOrOnAFling() {
        #expect(PageTurnRules.curlReleaseCompletes(progress: 0.36, velocityPointsPerSecond: 0))
        #expect(!PageTurnRules.curlReleaseCompletes(progress: 0.35, velocityPointsPerSecond: 0))
        #expect(PageTurnRules.curlReleaseCompletes(progress: 0.08, velocityPointsPerSecond: 900))
        #expect(!PageTurnRules.curlReleaseCompletes(progress: 0.07, velocityPointsPerSecond: 2000))
        #expect(!PageTurnRules.curlReleaseCompletes(progress: 0.2, velocityPointsPerSecond: -900))
        #expect(PageTurnRules.curlDragProgress(directedDistance: 200, width: 400) == 0.5)
        #expect(PageTurnRules.curlDragProgress(directedDistance: -50, width: 400) == 0)
    }

    @Test func settleTimeScalesWithTheDistanceLeft() {
        #expect(PageCurlRules.settleSeconds(from: 0.5, lands: true) == 0.15)
        #expect(PageCurlRules.settleSeconds(from: 0.95, lands: true) == 0.09)
        #expect(PageCurlRules.settleSeconds(from: 0.2, lands: false) == 0.09)
        #expect(PageCurlRules.settleSeconds(from: 1, lands: false) == 0.3)
    }

    @Test func easingsRunFromZeroToOne() {
        #expect(PageCurlRules.turnEasing(0) == 0 && PageCurlRules.turnEasing(1) == 1)
        #expect(PageCurlRules.fallBackEasing(0) == 0 && PageCurlRules.fallBackEasing(1) == 1)
        // The turn starts fast; a fall back starts slowly.
        #expect(PageCurlRules.turnEasing(0.25) > 0.5)
        #expect(PageCurlRules.fallBackEasing(0.25) < 0.25)
        #expect(abs(PageCurlRules.bezier(0.5, 0, 0, 1, 1) - 0.5) < 1e-3)
    }

    @Test func streamEdgeFollowsTheDisplayInTheServers256PixelSteps() {
        #expect(PageRaster.streamEdge(displayLongestPixels: 2184) == 2560)
        #expect(PageRaster.streamEdge(displayLongestPixels: 3200) == 2816)
        #expect(PageRaster.streamEdge(displayLongestPixels: 200) == 512)
        #expect(PageRaster.streamEdge(displayLongestPixels: 900) == 1024)
    }

    @Test func samplingStaysWithinOneAndAHalfTimesTheTarget() {
        #expect(PageRaster.sampleSize(sourceWidth: 8000, sourceHeight: 12000, targetWidth: 1080, targetHeight: 1920) == 8)
        #expect(PageRaster.sampleSize(sourceWidth: 800, sourceHeight: 1200, targetWidth: 1080, targetHeight: 1920) == 1)
        let budget: Int64 = 32 << 20
        let sample = Int64(PageRaster.sampleSize(sourceWidth: 20_000, sourceHeight: 20_000, targetWidth: 8000, targetHeight: 8000, maxBytes: budget))
        #expect(20_000 / sample * (20_000 / sample) * 4 <= budget)
    }

    @Test func pdfPagesFitTheTargetAndTheByteCap() {
        let fitted = PageRaster.fittedDimensions(sourceWidth: 612, sourceHeight: 792, targetWidth: 1224, targetHeight: 1584)
        #expect(fitted.width == 1224 && fitted.height == 1584)
        let capped = PageRaster.fittedDimensions(sourceWidth: 612, sourceHeight: 792, targetWidth: 6120, targetHeight: 7920)
        #expect(Double(capped.width * capped.height) <= PageRaster.maxPDFPagePixels)
        #expect(abs(Double(capped.width) / Double(capped.height) - 612.0 / 792) < 0.002)
    }

    @Test func sizesAndProgressReadAsOnAndroid() {
        #expect(PageRaster.formatBytes(512) == "512 bytes")
        #expect(PageRaster.formatBytes(1536) == "1.5 KiB")
        #expect(PageRaster.formatBytes(5 << 20) == "5.0 MiB")
        #expect(PageRaster.formatBytes(3 << 30) == "3.0 GiB")
        #expect(PageRaster.progressText(page: 0, count: 1) == "100.0%")
        #expect(PageRaster.progressText(page: 41, count: 235) == "17.5%")
        #expect(PageRaster.progressText(page: 13, count: 14) == "100.0%")
    }
}

/// `FitHitTest` and the lookup card's placement.
@Suite struct PageFitTests {
    private let view = CGSize(width: 1000, height: 1000), page = CGSize(width: 532, height: 744)

    @Test func tapsMapThroughTheLetterboxToPageFractions() throws {
        let centre = try #require(FitHitTest.pageFractions(CGPoint(x: 500, y: 500), view: view, page: page))
        #expect(abs(centre.x - 0.5) < 1e-3 && abs(centre.y - 0.5) < 1e-3)
        let corner = try #require(FitHitTest.pageFractions(CGPoint(x: 143, y: 1), view: view, page: page))
        #expect(abs(corner.x) < 2e-3)
        #expect(FitHitTest.pageFractions(CGPoint(x: 50, y: 500), view: view, page: page) == nil)
        #expect(FitHitTest.pageFractions(CGPoint(x: 10, y: 10), view: CGSize(width: 0, height: 1000), page: page) == nil)
    }

    @Test func zoomAndPanAreUndoneBeforeTheHitTest() throws {
        let zoomed = PageZoom(scale: 2)
        let centre = try #require(FitHitTest.pageFractions(CGPoint(x: 500, y: 500), view: view, page: page, zoom: zoomed))
        #expect(abs(centre.x - 0.5) < 1e-3)
        let right = try #require(FitHitTest.pageFractions(CGPoint(x: 600, y: 500), view: view, page: page, zoom: zoomed))
        #expect(abs(right.x - (0.5 + 50.0 / 715)) < 1e-3)
        let panned = try #require(FitHitTest.pageFractions(CGPoint(x: 500, y: 500), view: view, page: page, zoom: PageZoom(scale: 2, panX: 1)))
        #expect(abs(panned.x - (0.5 - 250.0 / 715)) < 1e-3)
        // The round trip through viewRect lands where the tap hit.
        let zoom = PageZoom(scale: 2, panX: 1, panY: -0.5)
        let fractions = CGRect(x: 0.6, y: 0.3, width: 0.1, height: 0.2)
        let rect = try #require(FitHitTest.viewRect(fractions, view: view, page: page, zoom: zoom))
        let back = try #require(FitHitTest.pageFractions(rect.origin, view: view, page: page, zoom: zoom))
        #expect(abs(back.x - 0.6) < 1e-3 && abs(back.y - 0.3) < 1e-3)
    }

    @Test func theCardSitsBesideItsBox() {
        let container = CGSize(width: 1000, height: 800), card = CGSize(width: 400, height: 300)
        // A box in the right half: the card goes to its left, centred on it.
        #expect(LookupCardRules.origin(anchor: CGRect(x: 800, y: 300, width: 100, height: 200), card: card, container: container) == CGPoint(x: 390, y: 250))
        // A box in the left half: to its right.
        #expect(LookupCardRules.origin(anchor: CGRect(x: 100, y: 300, width: 100, height: 200), card: card, container: container) == CGPoint(x: 210, y: 250))
        // A phone: no room beside it, so below a box in the upper part.
        let phone = CGSize(width: 400, height: 800), small = CGSize(width: 376, height: 300)
        #expect(LookupCardRules.origin(anchor: CGRect(x: 150, y: 100, width: 100, height: 150), card: small, container: phone) == CGPoint(x: 12, y: 260))
        #expect(LookupCardRules.origin(anchor: CGRect(x: 150, y: 600, width: 100, height: 150), card: small, container: phone) == CGPoint(x: 12, y: 290))
        // No box known: docked at the bottom centre.
        #expect(LookupCardRules.origin(anchor: nil, card: small, container: phone) == CGPoint(x: 12, y: 488))
        #expect(LookupCardRules.cardWidth(container: phone) == 376)
        #expect(LookupCardRules.cardMaxHeight(container: phone) == 480)
    }
}

/// The layout defaults on this device (`ReaderLayoutSettingsTest`).
@Suite struct PageLayoutSettingsTests {
    private func defaults() -> UserDefaults {
        let name = "page-settings-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func booksAndComicsKeepTheirOwnLayoutAndPages() {
        let settings = PageLayoutSettings(defaults())
        #expect(settings.defaultMode(book: false) == .page && settings.pages(book: true) == .auto)
        settings.setDefaultMode(book: false, .manga)
        settings.setPages(book: false, .two)
        #expect(settings.defaultMode(book: false) == .manga)
        #expect(settings.defaultMode(book: true) == .page)
        #expect(settings.pages(book: false) == .two)
        #expect(settings.pages(book: true) == .auto)
        #expect(settings.defaults.string(forKey: "reader_default_mode") == "MANGA")
    }

    @Test func animationAndPageNumberAreTheTextReadersSettings() {
        let settings = PageLayoutSettings(defaults())
        #expect(settings.turnAnimation && settings.pageNumber && !settings.showTextBoxes)
        settings.setTurnAnimation(false)
        settings.setPageNumber(false)
        settings.setShowTextBoxes(true)
        #expect(settings.defaults.object(forKey: "epub_reader.pageAnimation") as? Bool == false)
        #expect(settings.defaults.object(forKey: "epub_reader.pageNumber") as? Bool == false)
        #expect(settings.defaults.bool(forKey: "reader_show_text_boxes"))
    }

    @Test func savedPlacesAreKeptPerRevision() {
        let store = PageProgressStore(defaults())
        #expect(store.latest(itemID: "comic") == nil)
        store.put(PageCheckpoint(itemID: "comic", fileSha256: oldSha, pageIndex: 7, mode: .manga, directionOverride: .rtl, updatedAt: 10))
        store.put(PageCheckpoint(itemID: "comic", fileSha256: sha, pageIndex: 2, withinPageFraction: 0.5, mode: .scroll, updatedAt: 20))
        #expect(store.progress(itemID: "comic", sha256: oldSha.uppercased())?.pageIndex == 7)
        #expect(store.progress(itemID: "comic", sha256: oldSha)?.directionOverride == .rtl)
        #expect(store.latest(itemID: "comic")?.fileSha256 == sha)
        #expect(store.latest(itemID: "comic")?.withinPageFraction == 0.5)
        #expect(store.progress(itemID: "other", sha256: sha) == nil)
    }
}
