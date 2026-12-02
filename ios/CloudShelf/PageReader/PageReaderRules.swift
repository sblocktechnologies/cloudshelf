import CoreGraphics
import Foundation

// The page reader's rules, ports of Android's `feature/comics/reader`: `ReaderContract.kt`,
// `ReaderReducer.kt`, `ReaderInteraction.kt`, `DominantPageTracker.kt`, `ReaderLayoutPolicy.kt`,
// `FitHitTest` and `ReaderLayoutSettings.kt`. Lengths are points where Android uses dp. Nothing here
// touches a view, so the unit tests are Android's own cases.

/// How pages flow. Page and Manga turn pages; Manga reads right to left. The raw values are the names
/// stored and synced.
nonisolated enum PageReaderMode: String, CaseIterable, Sendable {
    case scroll = "SCROLL", page = "PAGE", manga = "MANGA"

    /// Reads a saved layout name. "SPREAD", saved before Spread became the Pages setting and still
    /// synced by old Macs, reads as Page.
    static func parse(_ name: String?) -> PageReaderMode? {
        guard let name else { return nil }
        return name == "SPREAD" ? .page : PageReaderMode(rawValue: name)
    }

    var label: String {
        switch self {
        case .scroll: "Scroll"
        case .page: "Page"
        case .manga: "Manga"
        }
    }
}

nonisolated enum PageDirection: String, Sendable {
    case ltr = "LTR", rtl = "RTL"
}

/// A saved place of one file revision.
nonisolated struct PageCheckpoint: Equatable, Sendable {
    var itemID: String
    var fileSha256: String
    var manifestVersion = 1
    var pageIndex: Int
    var withinPageFraction = 0.0
    var mode: PageReaderMode
    var directionOverride: PageDirection?
    var updatedAt: Int64 = 0
}

/// The one locator of the open document. Only `PageReaderReducer` changes it.
nonisolated struct PageReaderState: Equatable, Sendable {
    var itemID: String
    var fileSha256: String
    var manifestVersion: Int
    var pageCount: Int
    var pageIndex: Int
    var withinPageFraction: Double
    var mode: PageReaderMode
    var metadataDirection: PageDirection
    var directionOverride: PageDirection?

    /// Manga always reads right to left; else the override, else what the comic says.
    var resolvedDirection: PageDirection { mode == .manga ? .rtl : directionOverride ?? metadataDirection }

    func checkpoint(updatedAt: Int64) -> PageCheckpoint {
        PageCheckpoint(itemID: itemID, fileSha256: fileSha256, manifestVersion: manifestVersion, pageIndex: pageIndex,
                       withinPageFraction: withinPageFraction, mode: mode, directionOverride: directionOverride, updatedAt: updatedAt)
    }
}

nonisolated enum PageReaderAction: Equatable, Sendable {
    case next, previous, physicalLeft, physicalRight
    case selectPage(Int, fraction: Double = 0)
    case setMode(PageReaderMode)
    case setDirectionOverride(PageDirection?)
}

nonisolated enum PageReaderReducer {
    /// The place a document opens at. An exact checkpoint (same item, file and manifest version)
    /// restores everything. One for the same file with another manifest version, or the newest one
    /// of another revision of the item, seeds only the page.
    static func restore(itemID: String, fileSha256: String, pageCount: Int, defaultMode: PageReaderMode,
                        metadataDirection: PageDirection = .ltr, exactCheckpoint: PageCheckpoint? = nil,
                        previousRevisionCheckpoint: PageCheckpoint? = nil, manifestVersion: Int = 1) -> PageReaderState {
        precondition(pageCount > 0, "A reader document must contain at least one page")
        let sameDocument = exactCheckpoint.flatMap { $0.itemID == itemID && $0.fileSha256.lowercased() == fileSha256.lowercased() ? $0 : nil }
        let exact = sameDocument.flatMap { $0.manifestVersion == manifestVersion ? $0 : nil }
        let seed = exact ?? sameDocument ?? previousRevisionCheckpoint.flatMap { $0.itemID == itemID ? $0 : nil }
        return PageReaderState(itemID: itemID, fileSha256: fileSha256, manifestVersion: manifestVersion, pageCount: pageCount,
                               pageIndex: clamp(seed?.pageIndex ?? 0, pageCount),
                               withinPageFraction: exact.map { normalize($0.withinPageFraction) } ?? 0,
                               mode: exact?.mode ?? defaultMode, metadataDirection: metadataDirection,
                               directionOverride: exact?.directionOverride)
    }

    /// `twoPages` says two facing pages are on screen, so a turn steps a pair at a time.
    static func reduce(_ state: PageReaderState, _ action: PageReaderAction, twoPages: Bool = false) -> PageReaderState {
        var next = state
        switch action {
        case .next: return navigate(state, 1, twoPages)
        case .previous: return navigate(state, -1, twoPages)
        case .physicalLeft: return navigate(state, state.resolvedDirection == .rtl ? 1 : -1, twoPages)
        case .physicalRight: return navigate(state, state.resolvedDirection == .rtl ? -1 : 1, twoPages)
        case .selectPage(let page, let fraction):
            next.pageIndex = clamp(page, state.pageCount)
            next.withinPageFraction = normalize(fraction)
        case .setMode(let mode):
            next.mode = mode
            next.withinPageFraction = 0
        case .setDirectionOverride(let direction):
            next.directionOverride = direction
        }
        return next
    }

    /// The pair on screen: pages 1 and 2, then 3 and 4. The first page is never alone.
    static func spreadPages(_ state: PageReaderState) -> (left: Int?, right: Int?) {
        let first = (state.pageIndex / 2) * 2
        let second = first + 1 < state.pageCount ? first + 1 : nil
        return state.resolvedDirection == .ltr ? (first, second) : (second, first)
    }

    private static func navigate(_ state: PageReaderState, _ delta: Int, _ twoPages: Bool) -> PageReaderState {
        var next = state
        if !twoPages || state.mode == .scroll {
            let target = clamp(state.pageIndex + delta, state.pageCount)
            if target == state.pageIndex { return state }
            next.pageIndex = target
            next.withinPageFraction = 0
            return next
        }
        let currentSlot = state.pageIndex / 2
        let finalSlot = (state.pageCount - 1) / 2
        let targetSlot = min(max(currentSlot + delta, 0), finalSlot)
        if targetSlot == currentSlot { return state }
        next.pageIndex = min(targetSlot * 2 + state.pageIndex % 2, state.pageCount - 1)
        next.withinPageFraction = 0
        return next
    }

    private static func clamp(_ index: Int, _ pageCount: Int) -> Int { min(max(index, 0), pageCount - 1) }
    private static func normalize(_ value: Double) -> Double { value.isFinite ? min(max(value, 0), 1) : 0 }
}

// MARK: Zoom, swipes and keys (ReaderInteraction.kt)

/// The page is scaled about the centre of its own view and moved by `pan × (scale − 1) × size / 2`,
/// so a pan fraction of ±1 is exactly the edge.
nonisolated struct PageZoom: Equatable, Sendable {
    var scale: CGFloat = 1
    var panX: CGFloat = 0
    var panY: CGFloat = 0
}

nonisolated enum PageGestureResult: Equatable, Sendable { case none, pan, physicalLeft, physicalRight }

nonisolated struct PageDrag: Sendable {
    var deltaX: CGFloat
    var deltaY: CGFloat
    var zoomScale: CGFloat = 1
    var atLeftEdge = false
    var atRightEdge = false
    var pinched = false
    var cancelled = false
}

nonisolated enum PageInteraction {
    static let maxScale: CGFloat = 8
    static let doubleTapScale: CGFloat = 2.5
    static let swipePoints: CGFloat = 64
    static let edgeHandoffPoints: CGFloat = 48
    /// A pan this close to an edge counts as resting on it, so a swipe there turns the page.
    static let edgePan: CGFloat = 0.98
    /// The outer shares of the screen width where a tap turns the page.
    static let leftZone: CGFloat = 0.34
    static let rightZone: CGFloat = 0.66

    static func setScale(_ zoom: PageZoom, _ value: CGFloat) -> PageZoom {
        PageZoom(scale: min(max(value, 1), maxScale),
                 panX: value <= 1 ? 0 : min(max(zoom.panX, -1), 1),
                 panY: value <= 1 ? 0 : min(max(zoom.panY, -1), 1))
    }

    static func doubleTap(_ zoom: PageZoom) -> PageZoom { zoom.scale > 1 ? PageZoom() : PageZoom(scale: doubleTapScale) }

    static func pan(_ zoom: PageZoom, dxFraction: CGFloat, dyFraction: CGFloat) -> PageZoom {
        guard zoom.scale > 1 else { return zoom }
        return PageZoom(scale: zoom.scale, panX: min(max(zoom.panX + dxFraction, -1), 1), panY: min(max(zoom.panY + dyFraction, -1), 1))
    }

    /// What a finished drag means. A finger that moved right asks for the physical left page.
    static func arbitrate(_ drag: PageDrag) -> PageGestureResult {
        if drag.cancelled || drag.pinched { return .none }
        let zoomed = drag.zoomScale > 1
        if abs(drag.deltaY) >= abs(drag.deltaX) { return zoomed ? .pan : .none }
        let threshold = zoomed ? edgeHandoffPoints : swipePoints
        if abs(drag.deltaX) < threshold { return zoomed ? .pan : .none }
        if zoomed {
            if drag.deltaX > 0 && !drag.atLeftEdge { return .pan }
            if drag.deltaX < 0 && !drag.atRightEdge { return .pan }
        }
        return drag.deltaX > 0 ? .physicalLeft : .physicalRight
    }

    /// A touch that began in the left edge strip, where a drag is the Back swipe. It still counts as
    /// a tap when the finger did not travel, so the left tap zone starts at the edge of the screen.
    static func edgeTouchIsTap(travelled: CGFloat, slop: CGFloat, pinched: Bool) -> Bool {
        !pinched && travelled <= slop
    }

    /// The small page number. Every page on screen is named, first to last, in every layout: two
    /// facing pages read "7–8", and Scroll, which holds a page and its neighbours, reads "4–6", as
    /// on Android.
    static func pageNumberText(shown: [Int], current: Int) -> String {
        shown.count > 1 ? pageLabel(shown) : "\(current + 1)"
    }

    /// The third of the screen a point is in: -1 left, 1 right, 0 the middle.
    static func screenSide(x: CGFloat, width: CGFloat) -> Int {
        if x < width * leftZone { return -1 }
        if x > width * rightZone { return 1 }
        return 0
    }
}

nonisolated enum PageInput: Sendable { case left, right, up, down, pageUp, pageDown, l1, r1, activate, back }
nonisolated enum PageInputCommand: Equatable, Sendable { case physicalLeft, physicalRight, previous, next, toggleChrome, back }

nonisolated enum PageInputMapper {
    static func map(_ input: PageInput, direction: PageDirection) -> PageInputCommand {
        switch input {
        case .left: .physicalLeft
        case .right: .physicalRight
        case .up, .pageUp: .previous
        case .down, .pageDown: .next
        case .l1: direction == .rtl ? .next : .previous
        case .r1: direction == .rtl ? .previous : .next
        case .activate: .toggleChrome
        case .back: .back
        }
    }
}

// MARK: Scroll layout (DominantPageTracker.kt)

nonisolated struct PageVisibility: Sendable {
    var pageIndex: Int
    var visible: CGFloat
    var total: CGFloat
    var topOffset: CGFloat
    var viewport: CGFloat
}

nonisolated struct DominantPage: Equatable, Sendable {
    var pageIndex: Int
    var withinPageFraction: Double
    var visibleFraction: Double

    static let minimumVisibleFraction = 0.55
    /// After a scroll the reader made itself, the list ignores its own reports for this long.
    static let settleSeconds = 0.25

    /// The page that fills most of the viewport, or nil when none shows 55 percent. Ties go to the
    /// earlier page.
    static func select(_ values: [PageVisibility]) -> DominantPage? {
        var best: DominantPage?
        for value in values where value.total > 0 && value.viewport > 0 && value.visible >= 0 {
            let viewable = min(value.total, value.viewport)
            let visible = min(max(Double(value.visible / viewable), 0), 1)
            let within = min(max(Double(-value.topOffset / value.total), 0), 1)
            guard visible >= minimumVisibleFraction else { continue }
            if let current = best, current.visibleFraction > visible || (current.visibleFraction == visible && current.pageIndex < value.pageIndex) { continue }
            best = DominantPage(pageIndex: value.pageIndex, withinPageFraction: within, visibleFraction: visible)
        }
        return best
    }
}

// MARK: Layout (ReaderLayoutPolicy.kt)

nonisolated struct PageLayoutInput: Sendable {
    var mode: PageReaderMode
    var width: CGFloat
    var height: CGFloat
    /// Only the side insets narrow the page area: a notch or island in landscape.
    var insetLeft: CGFloat = 0
    var insetRight: CGFloat = 0
    /// Width over height of the document's typical page, when it can tell.
    var pageAspect: CGFloat?
    var pages: PageSpread = .auto
}

nonisolated struct PageLayoutResult: Equatable, Sendable {
    var regions: [CGRect]
    var showsTwoPages: Bool
    var mode: PageReaderMode
    /// The screen has room for two pages, so the Pages setting does something.
    var canShowTwo: Bool
    var pages: PageSpread

    func sameGeometry(_ other: PageLayoutResult) -> Bool {
        regions == other.regions && showsTwoPages == other.showsTwoPages && mode == other.mode
    }
}

/// Android's policy without the hinge rules: no iPhone or iPad folds.
nonisolated enum PageLayoutPolicy {
    static let minimumPane: CGFloat = 240
    static let facingShare: CGFloat = 0.95

    static func calculate(_ input: PageLayoutInput) -> PageLayoutResult {
        let safe = CGRect(x: input.insetLeft, y: 0, width: max(input.width - input.insetLeft - input.insetRight, 0), height: max(input.height, 0))
        let aspect = input.pageAspect.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let roomForTwo = input.mode != .scroll && safe.width >= minimumPane * 2
        let facingFit = aspect.map { min(safe.width / 2 / $0, safe.height) >= min(safe.width / $0, safe.height) * facingShare } ?? false
        let wantTwo = switch input.pages {
        case .one: false
        case .two: true
        case .auto: facingFit
        }
        let two = roomForTwo && wantTwo
        var regions = [safe]
        if two {
            // Facing pages meet at the spine, like an open book, when the page shape is known.
            let middle = (safe.minX + safe.width / 2).rounded(.down)
            if let aspect {
                let pageWidth = max(min(safe.width / 2, safe.height * aspect).rounded(.down), 1)
                regions = [CGRect(x: middle - pageWidth, y: safe.minY, width: pageWidth, height: safe.height),
                           CGRect(x: middle, y: safe.minY, width: pageWidth, height: safe.height)]
            } else {
                regions = [CGRect(x: safe.minX, y: safe.minY, width: middle - safe.minX, height: safe.height),
                           CGRect(x: middle, y: safe.minY, width: safe.maxX - middle, height: safe.height)]
            }
        }
        return PageLayoutResult(regions: regions, showsTwoPages: two, mode: input.mode, canShowTwo: roomForTwo, pages: input.pages)
    }
}

// MARK: Taps and marks on a fitted, zoomed page (FitHitTest)

/// Maps between a view that shows a page aspect-fit and centred, then zoomed about the view's centre
/// and panned, and fractions of the page. Search marks, the picked paragraph, text box outlines and
/// tap hit tests all go through it.
nonisolated enum FitHitTest {
    /// Page fractions under a point, or nil when it lands beside the page.
    static func pageFractions(_ point: CGPoint, view: CGSize, page: CGSize, zoom: PageZoom = PageZoom()) -> CGPoint? {
        guard view.width > 0, view.height > 0, page.width > 0, page.height > 0, zoom.scale > 0 else { return nil }
        let ux = (point.x - zoom.panX * (zoom.scale - 1) * view.width / 2 - view.width / 2) / zoom.scale + view.width / 2
        let uy = (point.y - zoom.panY * (zoom.scale - 1) * view.height / 2 - view.height / 2) / zoom.scale + view.height / 2
        let scale = min(view.width / page.width, view.height / page.height)
        let drawn = CGSize(width: page.width * scale, height: page.height * scale)
        let fx = (ux - (view.width - drawn.width) / 2) / drawn.width
        let fy = (uy - (view.height - drawn.height) / 2) / drawn.height
        return (0...1).contains(fx) && (0...1).contains(fy) ? CGPoint(x: fx, y: fy) : nil
    }

    /// Where a rectangle given as page fractions is drawn in the view.
    static func viewRect(_ fractions: CGRect, view: CGSize, page: CGSize, zoom: PageZoom = PageZoom()) -> CGRect? {
        guard view.width > 0, view.height > 0, page.width > 0, page.height > 0 else { return nil }
        let scale = min(view.width / page.width, view.height / page.height)
        let drawn = CGSize(width: page.width * scale, height: page.height * scale)
        let offsetX = (view.width - drawn.width) / 2, offsetY = (view.height - drawn.height) / 2
        func x(_ f: CGFloat) -> CGFloat { (offsetX + f * drawn.width - view.width / 2) * zoom.scale + view.width / 2 + zoom.panX * (zoom.scale - 1) * view.width / 2 }
        func y(_ f: CGFloat) -> CGFloat { (offsetY + f * drawn.height - view.height / 2) * zoom.scale + view.height / 2 + zoom.panY * (zoom.scale - 1) * view.height / 2 }
        return CGRect(x: x(fractions.minX), y: y(fractions.minY), width: x(fractions.maxX) - x(fractions.minX), height: y(fractions.maxY) - y(fractions.minY))
    }

    /// Where a text box is drawn in the view. The box is in the layer page's own pixels.
    static func viewRect(_ box: TextBox, on layerPage: TextLayerPage, view: CGSize, page: CGSize, zoom: PageZoom = PageZoom()) -> CGRect? {
        guard layerPage.width > 0, layerPage.height > 0 else { return nil }
        let w = CGFloat(layerPage.width), h = CGFloat(layerPage.height)
        let fractions = CGRect(x: CGFloat(box.left) / w, y: CGFloat(box.top) / h, width: CGFloat(box.right - box.left) / w, height: CGFloat(box.bottom - box.top) / h)
        return viewRect(fractions, view: view, page: page, zoom: zoom)
    }
}

// MARK: Page curl (NativeComicReaderScreen.kt, PageTurn)

nonisolated enum PageCurlRules {
    static let turnSeconds = 0.3
    /// How long a settled held turn waits for the page that belongs under it before lifting anyway.
    static let settleWaitSeconds = 1.5
    /// Where a tap turn holds the sheet, as a share of the height. The bottom corner leads.
    static let tapHoldFraction: CGFloat = 0.72
    /// A page is drawn ahead this long after one is shown: a little longer than the curl.
    static let prefetchDelaySeconds = 0.34
    /// The spinner shows only for a page that has been drawing this long.
    static let slowRenderSeconds = 0.35

    /// Going on lifts the sheet from the edge the next page comes from: the right, or the left for
    /// a right-to-left book.
    static func liftsRightEdge(step: Int, direction: PageDirection) -> Bool { (step > 0) != (direction == .rtl) }

    /// A turn plays only for a step of one or two pages; a jump does not curl.
    static func isTurn(step: Int) -> Bool { step != 0 && abs(step) <= 2 }

    /// A finger starts a held curl once it has moved sideways past the slop and clearly more than
    /// up or down. `nil` means not yet; false means this touch never will.
    static func dragStarts(dx: CGFloat, dy: CGFloat, slop: CGFloat) -> Bool? {
        if abs(dy) > slop && abs(dy) >= abs(dx) { return false }
        if abs(dx) <= slop || abs(dx) <= abs(dy) * 1.5 { return nil }
        return true
    }

    static func settleSeconds(from: CGFloat, lands: Bool) -> Double {
        let target: CGFloat = lands ? 1 : 0
        let ms = (300 * Double(abs(target - from))).rounded()
        return min(max(ms, 90), 300) / 1000
    }

    /// The turn's easing, cubic-bezier(0.2, 0.6, 0.35, 1).
    static func turnEasing(_ t: Double) -> Double { bezier(t, 0.2, 0.6, 0.35, 1) }
    /// Material's fast-out-slow-in, for a sheet that falls back.
    static func fallBackEasing(_ t: Double) -> Double { bezier(t, 0.4, 0, 0.2, 1) }

    static func bezier(_ t: Double, _ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> Double {
        if t <= 0 { return 0 }
        if t >= 1 { return 1 }
        func curve(_ s: Double, _ a: Double, _ b: Double) -> Double {
            let u = 1 - s
            return 3 * u * u * s * a + 3 * u * s * s * b + s * s * s
        }
        var low = 0.0, high = 1.0, s = t
        for _ in 0..<24 {
            let x = curve(s, x1, x2)
            if abs(x - t) < 1e-5 { break }
            if x < t { low = s } else { high = s }
            s = (low + high) / 2
        }
        return curve(s, y1, y2)
    }
}

// MARK: Sizes

nonisolated enum PageRaster {
    /// The edge to ask the server for when streaming: the display's longest side plus 10 percent,
    /// in the server's 256 pixel steps, 512 to 2816.
    static func streamEdge(displayLongestPixels: Int) -> Int {
        let wanted = min(max(Int(Double(displayLongestPixels) * 1.1), 512), 2816)
        return min(max((wanted + 255) / 256 * 256, 512), 4096)
    }

    /// Power-of-two subsampling: raised until the decoded image is at most 1.5 times the target on
    /// each side and fits the byte budget.
    static func sampleSize(sourceWidth: Int, sourceHeight: Int, targetWidth: Int, targetHeight: Int, maxBytes: Int64 = .max) -> Int {
        let maxWidth = Int64(targetWidth) * 3 / 2, maxHeight = Int64(targetHeight) * 3 / 2
        var sample = 1
        while true {
            let w = (Int64(sourceWidth) + Int64(sample) - 1) / Int64(sample), h = (Int64(sourceHeight) + Int64(sample) - 1) / Int64(sample)
            let overBudget = maxBytes < 4 || w > (maxBytes / 4) / max(h, 1)
            if w > maxWidth || h > maxHeight || overBudget { sample *= 2 } else { return sample }
            if sample > 1 << 20 { return sample }
        }
    }

    /// A PDF page's bitmap size: fitted to the target, and never more than 3,145,728 pixels.
    static let maxPDFPagePixels = 12.0 * 1024 * 1024 / 4

    static func fittedDimensions(sourceWidth: Double, sourceHeight: Double, targetWidth: Int, targetHeight: Int) -> (width: Int, height: Int) {
        var scale = min(Double(targetWidth) / sourceWidth, Double(targetHeight) / sourceHeight)
        scale = max(scale, 1 / max(sourceWidth, sourceHeight))
        let pixels = sourceWidth * sourceHeight * scale * scale
        if pixels > maxPDFPagePixels { scale *= (maxPDFPagePixels / pixels).squareRoot() }
        return (max(Int((sourceWidth * scale).rounded(.down)), 1), max(Int((sourceHeight * scale).rounded(.down)), 1))
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let value = Double(bytes)
        if bytes >= 1 << 30 { return String(format: "%.1f GiB", value / Double(1 << 30)) }
        if bytes >= 1 << 20 { return String(format: "%.1f MiB", value / Double(1 << 20)) }
        if bytes >= 1024 { return String(format: "%.1f KiB", value / 1024) }
        return "\(bytes) bytes"
    }

    /// "41.5%": the page over the last page, one decimal, whatever the locale.
    static func progressText(page: Int, count: Int) -> String {
        let share = count > 1 ? Float(page) / Float(count - 1) : 1
        return String(format: "%.1f%%", locale: Locale(identifier: "en_US_POSIX"), share * 100)
    }
}

// MARK: Lookup card placement (LookupCardPlacement)

nonisolated enum LookupCardRules {
    static let maxWidth: CGFloat = 400
    static let margin: CGFloat = 12
    static let gap: CGFloat = 10

    static func cardWidth(container: CGSize) -> CGFloat { max(min(maxWidth, container.width - 2 * margin), 0) }
    static func cardMaxHeight(container: CGSize) -> CGFloat { max(min(container.height * 0.6, container.height - 2 * margin), 0) }

    /// The card's origin beside its box: left of a box in the right half, else right, left, below,
    /// above. Without a box it docks at the bottom centre.
    static func origin(anchor: CGRect?, card: CGSize, container: CGSize) -> CGPoint {
        func clampX(_ x: CGFloat) -> CGFloat { min(max(x, margin), max(margin, container.width - margin - card.width)) }
        func clampY(_ y: CGFloat) -> CGFloat { min(max(y, margin), max(margin, container.height - margin - card.height)) }
        guard let anchor else { return CGPoint(x: clampX((container.width - card.width) / 2), y: clampY(container.height - card.height - margin)) }
        let rightFits = anchor.maxX + gap + card.width <= container.width - margin
        let leftFits = anchor.minX - gap - card.width >= margin
        let belowFits = anchor.maxY + gap + card.height <= container.height - margin
        let aboveFits = anchor.minY - gap - card.height >= margin
        let left = CGPoint(x: clampX(anchor.minX - gap - card.width), y: clampY(anchor.midY - card.height / 2))
        let below = CGPoint(x: clampX(anchor.midX - card.width / 2), y: clampY(anchor.maxY + gap))
        let above = CGPoint(x: clampX(anchor.midX - card.width / 2), y: clampY(anchor.minY - gap - card.height))
        if anchor.midX > container.width / 2 && leftFits { return left }
        if rightFits { return CGPoint(x: clampX(anchor.maxX + gap), y: clampY(anchor.midY - card.height / 2)) }
        if leftFits { return left }
        if belowFits { return below }
        if aboveFits { return above }
        return anchor.midY < container.height / 2 ? below : above
    }
}

// MARK: Settings (ReaderLayoutSettings.kt)

/// The page reader's defaults on this device, under Android's names. Books (PDFs in a book library)
/// and comics keep their own, so a manga layout never carries over to a PDF book.
nonisolated struct PageLayoutSettings {
    static let showTextBoxesKey = "reader_show_text_boxes"
    let defaults: UserDefaults

    init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    static func modeKey(book: Bool) -> String { book ? "reader_default_mode_book" : "reader_default_mode" }
    /// Books share the text reader's Pages key, so a PDF keeps its choice in both views.
    static func pagesKey(book: Bool) -> String { book ? PageSpread.bookKey : PageSpread.comicKey }
    static func pdfViewKey(_ itemID: String) -> String { "reader.pdfView.\(itemID)" }

    func defaultMode(book: Bool) -> PageReaderMode { PageReaderMode.parse(defaults.string(forKey: Self.modeKey(book: book))) ?? .page }
    func setDefaultMode(book: Bool, _ mode: PageReaderMode) { defaults.set(mode.rawValue, forKey: Self.modeKey(book: book)) }
    func pages(book: Bool) -> PageSpread { defaults.string(forKey: Self.pagesKey(book: book)).flatMap(PageSpread.init(rawValue:)) ?? .auto }
    func setPages(book: Bool, _ pages: PageSpread) { defaults.set(pages.rawValue, forKey: Self.pagesKey(book: book)) }

    var showTextBoxes: Bool { defaults.bool(forKey: Self.showTextBoxesKey) }
    func setShowTextBoxes(_ value: Bool) { defaults.set(value, forKey: Self.showTextBoxesKey) }

    /// Page-turn animation and Page number are the text reader's settings: one for every book.
    /// They are kept under its `epub_reader.` names, on by default.
    static let animationKey = "epub_reader.\(ReaderSettings.pageAnimationKey)"
    static let pageNumberKey = "epub_reader.\(ReaderSettings.pageNumberKey)"

    var turnAnimation: Bool { defaults.object(forKey: Self.animationKey) as? Bool ?? true }
    func setTurnAnimation(_ value: Bool) { defaults.set(value, forKey: Self.animationKey) }
    var pageNumber: Bool { defaults.object(forKey: Self.pageNumberKey) as? Bool ?? true }
    func setPageNumber(_ value: Bool) { defaults.set(value, forKey: Self.pageNumberKey) }
}
