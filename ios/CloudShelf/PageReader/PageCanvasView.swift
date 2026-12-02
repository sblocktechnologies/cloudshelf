import SwiftUI
import UIKit

/// Rectangles to tint on a page, as page fractions: search matches and the picked paragraph.
struct PageMarks: Equatable {
    var matches: [Int: [CGRect]] = [:]
    var currentMatch: (page: Int, rects: [CGRect])?
    var selection: PageReaderModel.TextSelection?

    static func == (a: PageMarks, b: PageMarks) -> Bool {
        a.matches == b.matches && a.currentMatch?.page == b.currentMatch?.page && a.currentMatch?.rects == b.currentMatch?.rects && a.selection == b.selection
    }
}

/// Everything the page area draws besides the pages themselves.
struct PageCanvasState: Equatable {
    var screen: PageReaderModel.Screen
    var title: String
    var marks = PageMarks()
    var lookup: PageReaderModel.Lookup?
    var showTextBoxes = false
    var hasTextLayer = false
    var selectsText = false
    var animatesTurns = false
    var surround: UIColor = .black
}

/// One page: its picture fitted in the view, zoomed about the view's centre, with the marks over it
/// (`LeasedPageImage`). Touches are the canvas's business.
final class PageImageView: UIView {
    private let imageLayer = CALayer()
    private let marksView = PageMarksView()
    private(set) var bitmap: PageBitmap?
    private(set) var pageIndex = 0
    private(set) var zoom = PageZoom()

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        layer.cornerRadius = 2
        imageLayer.contentsGravity = .resizeAspect
        imageLayer.minificationFilter = .trilinear
        layer.addSublayer(imageLayer)
        marksView.isOpaque = false
        marksView.backgroundColor = .clear
        marksView.isUserInteractionEnabled = false
        addSubview(marksView)
        isAccessibilityElement = true
        accessibilityTraits = .image
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        marksView.frame = bounds
        applyTransform()
    }

    func show(_ bitmap: PageBitmap, pageIndex: Int, pageCount: Int, zoom: PageZoom) {
        if self.bitmap !== bitmap {
            self.bitmap = bitmap
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            imageLayer.contents = bitmap.image
            CATransaction.commit()
        }
        self.pageIndex = pageIndex
        self.zoom = zoom
        accessibilityLabel = "Page \(pageIndex + 1) of \(pageCount)"
        accessibilityIdentifier = "page-\(pageIndex)"
        accessibilityValue = "Zoom \(Int((zoom.scale * 100).rounded()))%"
        marksView.pageSize = bitmap.size
        marksView.zoom = zoom
        applyTransform()
    }

    func setMarks(_ marks: PageMarks, layerPage: TextLayerPage?, openBox: Int?, showBoxes: Bool) {
        marksView.set(selection: marks.selection.flatMap { $0.pageIndex == pageIndex ? $0.rects : nil } ?? [],
                      matches: marks.matches[pageIndex] ?? [],
                      current: marks.currentMatch.flatMap { $0.page == pageIndex ? $0.rects : nil } ?? [],
                      layerPage: layerPage, openBox: openBox, showBoxes: showBoxes)
    }

    private func applyTransform() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.setAffineTransform(.identity)
        imageLayer.frame = bounds
        let translate = CGAffineTransform(translationX: zoom.panX * (zoom.scale - 1) * bounds.width / 2, y: zoom.panY * (zoom.scale - 1) * bounds.height / 2)
        imageLayer.setAffineTransform(CGAffineTransform(scaleX: zoom.scale, y: zoom.scale).concatenating(translate))
        CATransaction.commit()
    }

    /// Page fractions under a point of this view, or nil beside the picture.
    func fractions(at point: CGPoint) -> CGPoint? {
        guard let bitmap else { return nil }
        return FitHitTest.pageFractions(point, view: bounds.size, page: bitmap.size, zoom: zoom)
    }

    func rect(of box: TextBox, on layerPage: TextLayerPage) -> CGRect? {
        guard let bitmap else { return nil }
        return FitHitTest.viewRect(box, on: layerPage, view: bounds.size, page: bitmap.size, zoom: zoom)
    }
}

/// Draws search marks, the picked paragraph and text box outlines through the page's fit, zoom and pan.
private final class PageMarksView: UIView {
    var pageSize = CGSize.zero { didSet { if pageSize != oldValue { setNeedsDisplay() } } }
    var zoom = PageZoom() { didSet { if zoom != oldValue { setNeedsDisplay() } } }
    private var selection: [CGRect] = []
    private var matches: [CGRect] = []
    private var current: [CGRect] = []
    private var layerPage: TextLayerPage?
    private var openBox: Int?
    private var showBoxes = false

    private static let boxHighlight = UIColor(red: 0x8E / 255, green: 0xC5 / 255, blue: 1, alpha: 1)
    private static let searchMatch = UIColor(red: 1, green: 0xC9 / 255, blue: 0x4D / 255, alpha: 0.34)
    private static let searchCurrent = UIColor(red: 1, green: 0x8A / 255, blue: 0x3D / 255, alpha: 0.5)

    func set(selection: [CGRect], matches: [CGRect], current: [CGRect], layerPage: TextLayerPage?, openBox: Int?, showBoxes: Bool) {
        let boxesChanged = openBox != self.openBox || showBoxes != self.showBoxes || (layerPage == nil) != (self.layerPage == nil) || layerPage?.boxes.count != self.layerPage?.boxes.count
        guard boxesChanged || selection != self.selection || matches != self.matches || current != self.current else { return }
        self.selection = selection
        self.matches = matches
        self.current = current
        self.layerPage = layerPage
        self.openBox = openBox
        self.showBoxes = showBoxes
        setNeedsDisplay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard pageSize.width > 0 else { return }
        func mark(_ rects: [CGRect], _ color: UIColor) {
            color.setFill()
            for fractions in rects {
                guard let r = FitHitTest.viewRect(fractions, view: bounds.size, page: pageSize, zoom: zoom) else { continue }
                UIBezierPath(roundedRect: r.insetBy(dx: -1.5, dy: -1.5), cornerRadius: 3).fill()
            }
        }
        mark(selection, Self.boxHighlight.withAlphaComponent(0.28))
        mark(matches, Self.searchMatch)
        mark(current, Self.searchCurrent)
        guard let layerPage, showBoxes || openBox != nil else { return }
        func outline(_ index: Int) -> UIBezierPath? {
            FitHitTest.viewRect(layerPage.boxes[index], on: layerPage, view: bounds.size, page: pageSize, zoom: zoom)
                .map { UIBezierPath(roundedRect: $0.insetBy(dx: -3, dy: -3), cornerRadius: 6) }
        }
        if showBoxes {
            UIColor(white: 1, alpha: 0.38).setStroke()
            for index in layerPage.boxes.indices where index != openBox {
                guard let path = outline(index) else { continue }
                path.lineWidth = 1
                path.stroke()
            }
        }
        if let openBox, layerPage.boxes.indices.contains(openBox), let path = outline(openBox) {
            Self.boxHighlight.withAlphaComponent(0.14).setFill()
            path.fill()
            Self.boxHighlight.setStroke()
            path.lineWidth = 2
            path.stroke()
        }
    }
}

/// Sees every touch on the page area without taking any, so the canvas can judge taps, drags and
/// pinches by Android's rules while a scroll list underneath still scrolls.
private final class PageTouchRecognizer: UIGestureRecognizer {
    var began: ((Set<UITouch>, UIEvent) -> Void)?
    var moved: ((Set<UITouch>, UIEvent) -> Void)?
    var ended: ((Set<UITouch>, UIEvent, Bool) -> Void)?
    private var active = 0

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        active += touches.count
        began?(touches, event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { moved?(touches, event) }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { finish(touches, event, cancelled: false) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finish(touches, event, cancelled: true) }

    private func finish(_ touches: Set<UITouch>, _ event: UIEvent, cancelled: Bool) {
        active = max(active - touches.count, 0)
        ended?(touches, event, cancelled)
        if active == 0 { state = .failed }
    }

    override func reset() {
        super.reset()
        active = 0
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

/// The page area (`ReaderContent` and `ScrollReader`): the pages in their regions, or the scroll
/// list, with the curl sheet over them. It owns every touch.
final class PageCanvasView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    weak var model: PageReaderModel?

    private static let touchSlop: CGFloat = 10
    private static let longPressSeconds: TimeInterval = 0.5
    private static let doubleTapSeconds: TimeInterval = 0.3
    /// A drag that starts this close to the left edge is the Back swipe, not a page gesture. A tap
    /// there is a tap like any other: the left zone runs to the very edge, as on Android.
    private static let edgeWidth: CGFloat = 24

    private var state: PageCanvasState?
    private var textLayer: TextLayer?
    private var pageViews: [PageImageView] = []
    private let curl = PageCurlView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let spinnerDisc = UIView()
    private var list: PageScrollList?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        clipsToBounds = true
        curl.frame = bounds
        curl.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(curl)
        spinnerDisc.backgroundColor = UIColor(white: 0, alpha: 0.55)
        spinnerDisc.layer.cornerRadius = 15
        spinnerDisc.isHidden = true
        spinnerDisc.isUserInteractionEnabled = false
        spinner.color = .white
        spinner.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
        spinnerDisc.addSubview(spinner)
        addSubview(spinnerDisc)

        let touches = PageTouchRecognizer()
        touches.cancelsTouchesInView = false
        touches.delaysTouchesBegan = false
        touches.delaysTouchesEnded = false
        touches.delegate = self
        touches.began = { [weak self] in self?.touchesDown($0, $1) }
        touches.moved = { [weak self] in self?.touchesMove($0, $1) }
        touches.ended = { [weak self] in self?.touchesUp($0, $1, cancelled: $2) }
        addGestureRecognizer(touches)
        let back = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(edgeSwiped(_:)))
        back.edges = .left
        back.delegate = self
        addGestureRecognizer(back)
        accessibilityIdentifier = "page-canvas"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    @objc private func edgeSwiped(_ recognizer: UIScreenEdgePanGestureRecognizer) {
        if recognizer.state == .ended, recognizer.translation(in: self).x > 40 { model?.back() }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { finishTurn() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        spinnerDisc.frame = CGRect(x: bounds.midX - 15, y: bounds.midY - 15, width: 30, height: 30)
        spinner.frame = spinnerDisc.bounds
        layoutPages()
    }

    // MARK: Showing a state

    func apply(_ next: PageCanvasState, textLayer: TextLayer?) {
        let previous = state
        state = next
        self.textLayer = textLayer
        curl.backColor = next.surround
        accessibilityLabel = "\(next.title), \(next.screen.reader.mode.rawValue.lowercased()) mode"
        let scroll = next.screen.reader.mode == .scroll
        if scroll {
            finishTurn()
            shown = []
            pageViews.forEach { $0.removeFromSuperview() }
            pageViews = []
            showList(next, changedDocument: previous?.screen.reader.itemID != next.screen.reader.itemID || previous?.screen.reader.fileSha256 != next.screen.reader.fileSha256
                     || previous?.screen.reader.mode != .scroll)
        } else {
            list?.removeFromSuperview()
            list = nil
            noticeTurn(next)
            showPages(next)
        }
        updateSpinner()
        publishAnchor()
    }

    private func showPages(_ state: PageCanvasState) {
        let pages = state.screen.pages
        while pageViews.count > pages.count { pageViews.removeLast().removeFromSuperview() }
        while pageViews.count < pages.count {
            let view = PageImageView()
            insertSubview(view, belowSubview: curl)
            pageViews.append(view)
        }
        for (view, page) in zip(pageViews, pages) {
            view.show(page.bitmap, pageIndex: page.pageIndex, pageCount: state.screen.pageCount, zoom: state.screen.zoom)
            decorate(view, state)
        }
        layoutPages()
    }

    private func decorate(_ view: PageImageView, _ state: PageCanvasState) {
        let layerPage = textLayer?.page(view.pageIndex)
        view.setMarks(state.marks, layerPage: layerPage, openBox: state.lookup.flatMap { $0.pageIndex == view.pageIndex ? $0.boxIndex : nil }, showBoxes: state.showTextBoxes)
    }

    private func layoutPages() {
        guard let state else { return }
        if let list {
            let region = state.screen.layout.regions.first ?? bounds
            if list.frame != region { list.frame = region }
            return
        }
        let regions = state.screen.layout.regions
        for (view, page) in zip(pageViews, state.screen.pages) {
            let region = regions.indices.contains(page.regionIndex) ? regions[page.regionIndex] : regions.first ?? bounds
            if view.frame != region { view.frame = region }
            // Under a held page the next pages are not drawn yet: show the surround, not the old pages twice.
            view.alpha = awaitingDestination ? 0 : 1
        }
    }

    // MARK: The spinner

    private var slowRender: DispatchWorkItem?

    /// For a page that is really taking a while, not for the instant before one drawn ahead shows.
    private func updateSpinner() {
        let rendering = state?.screen.isRendering == true && list == nil
        if !rendering {
            slowRender?.cancel()
            slowRender = nil
            spinnerDisc.isHidden = true
            spinner.stopAnimating()
            return
        }
        guard slowRender == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.state?.screen.isRendering == true, self.curl.snapshot == nil else { return }
            self.spinnerDisc.isHidden = false
            self.spinner.startAnimating()
            self.bringSubviewToFront(self.spinnerDisc)
        }
        slowRender = work
        DispatchQueue.main.asyncAfter(deadline: .now() + PageCurlRules.slowRenderSeconds, execute: work)
    }

    // MARK: The page curl (PageTurn)

    private var shown: [PageReaderModel.RenderedPage] = []
    private var shownLayout: PageLayoutResult?
    private var shownLocator = -1
    private var outgoingIndexes: [Int]?
    private var held = false
    private var awaitingDestination = false
    private var generation = 0
    private var displayLink: CADisplayLink?
    private var animation: (from: CGFloat, to: CGFloat, start: CFTimeInterval, seconds: Double, lands: Bool, generation: Int, done: () -> Void)?

    /// Notices that the reader moved one step, so the pages that were showing lift away as a sheet.
    private func noticeTurn(_ state: PageCanvasState) {
        let pages = state.screen.pages
        let indexes = pages.map(\.pageIndex)
        guard !pages.isEmpty else { return }
        if indexes == shown.map(\.pageIndex), zip(pages, shown).allSatisfy({ $0.bitmap === $1.bitmap }) { return }
        let locator = indexes.min() ?? 0
        if held {
            // The sheet is already up: these are the pages under it.
            awaitingDestination = false
            keep(state, locator)
            return
        }
        let step = locator - shownLocator
        let turned = !shown.isEmpty && indexes != shown.map(\.pageIndex) && PageCurlRules.isTurn(step: step)
        if turned, state.animatesTurns, state.screen.zoom.scale == 1, state.screen.layout.sameGeometry(shownLayout ?? state.screen.layout), window != nil {
            generation += 1
            let current = generation
            curl.snapshot = sheet(state.surround)
            outgoingIndexes = shown.map(\.pageIndex)
            // Going on lifts the sheet from the edge the next page comes from.
            curl.forward = PageCurlRules.liftsRightEdge(step: step, direction: state.screen.reader.resolvedDirection)
            curl.fromTop = false
            curl.touchY = bounds.height * PageCurlRules.tapHoldFraction
            curl.progress = 0
            animate(from: 0, to: 1, seconds: PageCurlRules.turnSeconds, lands: true, generation: current) { [weak self] in
                if self?.generation == current { self?.finishTurn() }
            }
        }
        keep(state, locator)
    }

    private func keep(_ state: PageCanvasState, _ locator: Int) {
        shown = state.screen.pages
        shownLayout = state.screen.layout
        shownLocator = locator
    }

    /// Lifts the pages on screen as a sheet for the finger to move. False when there is nothing to lift.
    private func hold(liftsRight: Bool, y: CGFloat, fromTop: Bool) -> Bool {
        guard !shown.isEmpty, let state else { return false }
        generation += 1
        stopAnimation()
        curl.snapshot = sheet(state.surround)
        outgoingIndexes = shown.map(\.pageIndex)
        curl.forward = liftsRight
        curl.fromTop = fromTop
        curl.touchY = y
        curl.progress = 0
        held = true
        awaitingDestination = true
        layoutPages()
        return true
    }

    private func finishTurn() {
        stopAnimation()
        curl.snapshot = nil
        outgoingIndexes = nil
        held = false
        awaitingDestination = false
        layoutPages()
    }

    /// The screen as it is: the surround, then each page fitted in its region. The sheet is drawn
    /// from it, so the turn needs no second copy of the pages.
    private func sheet(_ background: UIColor) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = min(window?.screen.scale ?? 2, 2)
        let regions = shownLayout?.regions ?? []
        return UIGraphicsImageRenderer(size: bounds.size, format: format).image { context in
            background.setFill()
            context.fill(bounds)
            for page in shown {
                guard let region = regions.indices.contains(page.regionIndex) ? regions[page.regionIndex] : regions.first else { continue }
                let fitted = PageGeometry.fitted(page.bitmap.size, in: region)
                UIImage(cgImage: page.bitmap.image).draw(in: fitted)
            }
        }
    }

    /// The finger let go of a held turn: the sheet goes on over when it lands, else falls back flat.
    private func settle(lands: Bool) {
        model?.endDragTurn(commit: lands)
        let current = generation
        let from = curl.progress
        animate(from: from, to: lands ? 1 : 0, seconds: PageCurlRules.settleSeconds(from: from, lands: lands), lands: lands, generation: current) { [weak self] in
            // Lift the sheet away only once the page meant to be under it is there.
            self?.awaitUnderneath(lands: lands, generation: current, deadline: CACurrentMediaTime() + PageCurlRules.settleWaitSeconds)
        }
    }

    private func awaitUnderneath(lands: Bool, generation current: Int, deadline: CFTimeInterval) {
        guard generation == current else { return }
        let ready = !awaitingDestination && (lands || shown.map(\.pageIndex) == outgoingIndexes)
        if ready || CACurrentMediaTime() >= deadline {
            finishTurn()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in self?.awaitUnderneath(lands: lands, generation: current, deadline: deadline) }
        }
    }

    /// A sheet that lands uses the turn's easing; one that falls back, fast-out-slow-in.
    private func animate(from: CGFloat, to: CGFloat, seconds: Double, lands: Bool, generation: Int, done: @escaping () -> Void) {
        stopAnimation()
        animation = (from, to, CACurrentMediaTime(), max(seconds, 0.001), lands, generation, done)
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopAnimation() {
        displayLink?.invalidate()
        displayLink = nil
        animation = nil
    }

    @objc private func step() {
        guard let animation else { return stopAnimation() }
        guard animation.generation == generation else { return stopAnimation() }
        let t = min((CACurrentMediaTime() - animation.start) / animation.seconds, 1)
        let eased = animation.lands ? PageCurlRules.turnEasing(t) : PageCurlRules.fallBackEasing(t)
        curl.progress = animation.from + (animation.to - animation.from) * CGFloat(eased)
        if t >= 1 {
            stopAnimation()
            animation.done()
        }
    }

    // MARK: Scroll layout

    private var selfReported: (page: Int, fraction: Double)?
    /// The last place the list was sent to from outside.
    private var appliedLocator: (page: Int, fraction: Double)?
    private var programmaticUntil: CFTimeInterval = 0
    private var userScrollArmed = false
    private var liveIndex = -1
    private var scrollDragged = false

    private func showList(_ state: PageCanvasState, changedDocument: Bool) {
        let reader = state.screen.reader
        let list = self.list ?? {
            let made = PageScrollList()
            made.delegate = self
            made.panGestureRecognizer.maximumNumberOfTouches = 1
            insertSubview(made, belowSubview: curl)
            self.list = made
            return made
        }()
        if changedDocument { selfReported = nil }
        let region = state.screen.layout.regions.first ?? bounds
        if list.frame != region { list.frame = region }
        list.isScrollEnabled = state.screen.zoom.scale == 1
        list.show(pages: state.screen.pages, pageCount: reader.pageCount, zoom: state.screen.zoom, reset: changedDocument) { [weak self] view in
            guard let self, let state = self.state else { return }
            self.decorate(view, state)
        }
        // The list never scrolls back to a place it reported itself. It follows the reader only for
        // navigation from outside: restore, a layout change, keys, the slider, contents, search.
        let target = (page: reader.pageIndex, fraction: reader.withinPageFraction)
        if let reported = selfReported, reported == target {
            appliedLocator = target
            return
        }
        if let applied = appliedLocator, applied == target, !changedDocument { return }
        appliedLocator = target
        selfReported = nil
        programmaticUntil = CACurrentMediaTime() + DominantPage.settleSeconds
        list.scroll(to: reader.pageIndex, fraction: reader.withinPageFraction)
    }

    private func dominant() -> DominantPage? { list.flatMap { DominantPage.select($0.visibilities()) } }

    private func report(_ page: DominantPage) {
        selfReported = (page.pageIndex, page.withinPageFraction)
        model?.selectScrollPage(page.pageIndex, fraction: page.withinPageFraction)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { scrollDragged = true }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        list?.layoutRows()
        publishAnchor()
        guard CACurrentMediaTime() >= programmaticUntil, state?.screen.zoom.scale == 1, scrollView.isDragging || scrollView.isDecelerating else { return }
        // While the finger or a fling moves the list, each new dominant page is reported at once,
        // so the pages ahead are drawn before they reach the screen.
        userScrollArmed = true
        guard let page = dominant(), page.pageIndex != liveIndex else { return }
        liveIndex = page.pageIndex
        report(page)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { scrollSettled() } }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { scrollSettled() }

    /// When scrolling stops, the page and its exact fraction are reported once more.
    private func scrollSettled() {
        guard userScrollArmed, CACurrentMediaTime() >= programmaticUntil, state?.screen.zoom.scale == 1 else { return }
        userScrollArmed = false
        liveIndex = -1
        if let page = dominant() { report(page) }
    }

    // MARK: The lookup card's anchor

    private var anchored = false
    private var anchorLookup: PageReaderModel.Lookup?

    private var visiblePageViews: [PageImageView] { list?.pageViews ?? pageViews }

    /// Says where the open text box is drawn, so the card can sit beside it. The card closes once
    /// its box has been on screen and then leaves, or its page goes.
    private func publishAnchor() {
        guard let model else { return }
        let lookup = state?.lookup
        if lookup != anchorLookup {
            anchorLookup = lookup
            anchored = false
        }
        guard let lookup, let layerPage = textLayer?.page(lookup.pageIndex), layerPage.boxes.indices.contains(lookup.boxIndex) else { return }
        var rect: CGRect?
        if let view = visiblePageViews.first(where: { $0.pageIndex == lookup.pageIndex }), let local = view.rect(of: layerPage.boxes[lookup.boxIndex], on: layerPage) {
            rect = view.convert(local, to: nil)
        }
        let screenBounds = window?.bounds ?? bounds
        let visible = rect.map { $0.maxY > 0 && $0.minY < screenBounds.height && $0.maxX > 0 && $0.minX < screenBounds.width } ?? false
        DispatchQueue.main.async { [weak self] in
            guard let self, model.lookup == lookup else { return }
            if visible {
                self.anchored = true
                if model.lookupAnchor != rect { model.lookupAnchor = rect }
            } else if self.anchored {
                model.closeLookup()
            }
        }
    }

    // MARK: Touches

    private struct Gesture {
        var first: UITouch
        var down: CGPoint
        var downTime: TimeInterval
        var last: CGPoint
        var farthest: CGFloat = 0
        var pinched = false
        var zoom: PageZoom
        var startedAtLeft: Bool
        var startedAtRight: Bool
        /// The page under the first touch, or nil beside the pages.
        var page: PageImageView?
        var lifting: Bool?
        var curlRejected = false
        var settled = false
        var longPressed = false
        var samples: [(time: TimeInterval, x: CGFloat)] = []
        var pinchDistance: CGFloat?
        var pinchCentre: CGPoint?
    }

    private var gesture: Gesture?
    private var activeTouches: [UITouch] = []
    private var ignoringGesture = false
    private var longPress: DispatchWorkItem?
    private var pendingTap: DispatchWorkItem?
    private var pendingTapTime: TimeInterval = 0
    /// When a touch last turned a page or dragged, so a later tap verdict on it is dropped.
    private var lastSideTurn: TimeInterval = -10

    private func pageView(at point: CGPoint) -> PageImageView? {
        visiblePageViews.first { $0.convert($0.bounds, to: self).contains(point) }
    }

    private func touchesDown(_ touches: Set<UITouch>, _ event: UIEvent) {
        model?.touched()
        InputCommands.shared.touchUsed()
        let wasEmpty = activeTouches.isEmpty
        activeTouches.append(contentsOf: touches)
        guard let state else { return }
        if wasEmpty, let touch = touches.first {
            ignoringGesture = touch.location(in: nil).x < Self.edgeWidth
            scrollDragged = false
            let point = touch.location(in: self)
            let zoom = state.screen.zoom
            gesture = Gesture(first: touch, down: point, downTime: touch.timestamp, last: point, zoom: zoom,
                              startedAtLeft: zoom.panX >= PageInteraction.edgePan, startedAtRight: zoom.panX <= -PageInteraction.edgePan,
                              page: pageView(at: point), curlRejected: !state.animatesTurns || zoom.scale != 1 || held || list != nil,
                              samples: [(touch.timestamp, point.x)])
            longPress?.cancel()
            if state.selectsText, gesture?.page != nil, !ignoringGesture {
                let work = DispatchWorkItem { [weak self] in self?.longPressed() }
                longPress = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.longPressSeconds, execute: work)
            }
        }
        if activeTouches.count > 1 {
            gesture?.pinched = true
            gesture?.pinchDistance = nil
            longPress?.cancel()
            // A second finger puts a held page back.
            if gesture?.lifting != nil, gesture?.settled == false {
                gesture?.settled = true
                settle(lands: false)
            }
        }
    }

    /// A long press on a PDF picks the paragraph under the finger.
    private func longPressed() {
        guard var current = gesture, !current.pinched, current.lifting == nil, current.farthest <= Self.touchSlop, let page = current.page,
              let fraction = page.fractions(at: convert(current.last, to: page)) else { return }
        current.longPressed = true
        gesture = current
        model?.selectText(pageIndex: page.pageIndex, at: fraction)
    }

    private func touchesMove(_ touches: Set<UITouch>, _ event: UIEvent) {
        guard var current = gesture, !ignoringGesture, let state, let model else { return }
        defer { if gesture != nil { gesture = current } }
        if activeTouches.count >= 2 {
            // A pinch: the scale follows the fingers, and the page moves with them once zoomed.
            let a = activeTouches[0].location(in: self), b = activeTouches[1].location(in: self)
            let distance = hypot(a.x - b.x, a.y - b.y), centre = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            if let before = current.pinchDistance, before > 0, let from = current.pinchCentre, current.page != nil || list != nil {
                model.setZoom(state.screen.zoom.scale * distance / before)
                if (model.screen?.zoom.scale ?? 1) > 1 { model.pan(dx: centre.x - from.x, dy: centre.y - from.y) }
            }
            current.pinchDistance = distance
            current.pinchCentre = centre
            return
        }
        guard touches.contains(current.first) else { return }
        let point = current.first.location(in: self)
        let previous = current.last
        current.last = point
        let dx = point.x - current.down.x, dy = point.y - current.down.y
        current.farthest = max(current.farthest, hypot(dx, dy))
        if current.farthest > Self.touchSlop { longPress?.cancel() }
        current.samples.append((current.first.timestamp, point.x))
        if current.samples.count > 6 { current.samples.removeFirst() }
        if current.lifting == nil, !current.curlRejected, !current.pinched {
            // Not a drag yet: a still finger is a long press, an upward or downward one nothing.
            if current.first.timestamp - current.downTime >= Self.longPressSeconds || current.longPressed {
                current.curlRejected = true
            } else if let starts = PageCurlRules.dragStarts(dx: dx, dy: dy, slop: Self.touchSlop) {
                current.curlRejected = true
                if starts {
                    // The finger moving left lifts the right edge, whichever way the book reads.
                    let liftsRight = dx < 0
                    if hold(liftsRight: liftsRight, y: point.y, fromTop: current.down.y < bounds.height / 2) {
                        if model.beginDragTurn(physicalRight: liftsRight) {
                            current.lifting = liftsRight
                            longPress?.cancel()
                        } else {
                            finishTurn()
                        }
                    }
                }
            }
        }
        if let lifting = current.lifting {
            guard !current.settled else { return }
            curl.progress = CGFloat(PageTurnRules.curlDragProgress(directedDistance: Double(lifting ? -dx : dx), width: Double(bounds.width)))
            curl.touchY = point.y
        } else if state.screen.zoom.scale > 1, current.page != nil, !current.pinched {
            // Zoomed in, a drag moves the page.
            model.pan(dx: point.x - previous.x, dy: point.y - previous.y)
        }
    }

    private func touchesUp(_ touches: Set<UITouch>, _ event: UIEvent, cancelled: Bool) {
        activeTouches.removeAll { touches.contains($0) }
        guard var current = gesture else { return }
        if !activeTouches.isEmpty {
            gesture?.pinchDistance = nil
            return
        }
        gesture = nil
        longPress?.cancel()
        if ignoringGesture {
            // Moves in the edge strip were not followed. Only a finger that stayed put is a tap;
            // anything else was the Back swipe's.
            current.last = current.first.location(in: self)
            current.farthest = hypot(current.last.x - current.down.x, current.last.y - current.down.y)
            guard PageInteraction.edgeTouchIsTap(travelled: current.farthest, slop: Self.touchSlop, pinched: current.pinched) else { return }
        }
        guard let state, let model else { return }
        let time = touches.map(\.timestamp).max() ?? current.downTime
        if let lifting = current.lifting {
            // The reader's held turn took this touch.
            lastSideTurn = time
            guard !current.settled else { return }
            if cancelled { return settle(lands: false) }
            let velocity = Self.velocity(current.samples)
            let toward = lifting ? -velocity : velocity
            return settle(lands: PageTurnRules.curlReleaseCompletes(progress: Double(curl.progress), velocityPointsPerSecond: Double(toward)))
        }
        if cancelled || current.longPressed { return }
        let dx = current.last.x - current.down.x, dy = current.last.y - current.down.y
        let still = current.farthest <= Self.touchSlop
        guard let page = current.page else {
            // Beside the pages: a tap or swipe there turns the page too. That is where thumbs rest.
            if current.pinched || state.screen.zoom.scale != 1 { return }
            if state.lookup != nil { return model.closeLookup() }
            if still {
                switch PageInteraction.screenSide(x: current.down.x, width: bounds.width) {
                case -1: model.physicalLeft()
                case 1: model.physicalRight()
                default: model.toggleChrome()
                }
            } else if !scrollDragged {
                turn(PageInteraction.arbitrate(PageDrag(deltaX: dx, deltaY: dy)), zoomed: false)
            }
            return
        }
        let tapped = !current.pinched && still && time - current.downTime < Self.longPressSeconds
        let pagePoint = convert(current.down, to: page)
        if tapped {
            let side = sideTurn(page, at: pagePoint, screenX: current.down.x, zoom: current.zoom)
            if side != 0 {
                // A side tap turns the moment the finger lifts. It does not wait for a second tap.
                lastSideTurn = time
                return side < 0 ? model.physicalLeft() : model.physicalRight()
            }
        }
        if !still { lastSideTurn = time }
        if !scrollDragged {
            let result = PageInteraction.arbitrate(PageDrag(deltaX: dx, deltaY: dy, zoomScale: current.zoom.scale, atLeftEdge: current.startedAtLeft,
                                                            atRightEdge: current.startedAtRight, pinched: current.pinched))
            if result == .physicalLeft || result == .physicalRight { return turn(result, zoomed: current.zoom.scale > 1) }
        }
        guard tapped else { return }
        if let pending = pendingTap, time - pendingTapTime <= Self.doubleTapSeconds {
            // A second tap in time: a double tap. One that follows a page turn is not a zoom.
            pending.cancel()
            pendingTap = nil
            if time - lastSideTurn > Self.doubleTapSeconds + 0.25 { model.doubleTapZoom() }
            return
        }
        let pageIndex = page.pageIndex
        let screenX = current.down.x
        let work = DispatchWorkItem { [weak self] in
            self?.pendingTap = nil
            self?.singleTap(pageIndex: pageIndex, pagePoint: pagePoint, screenX: screenX, time: time)
        }
        pendingTap = work
        pendingTapTime = time
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.doubleTapSeconds, execute: work)
    }

    private func turn(_ result: PageGestureResult, zoomed: Bool) {
        guard let model, result == .physicalLeft || result == .physicalRight else { return }
        // A swipe from the edge of a zoomed page first puts the zoom back, then turns.
        if zoomed { model.setZoom(1) }
        if result == .physicalLeft { model.physicalLeft() } else { model.physicalRight() }
    }

    /// The turn zones are thirds of the whole screen, not of one page. A side tap is not a turn
    /// while zoomed, with a card open, or on a text box.
    private func sideTurn(_ page: PageImageView, at point: CGPoint, screenX: CGFloat, zoom: PageZoom) -> Int {
        guard let state, zoom.scale == 1, state.lookup == nil else { return 0 }
        let side = PageInteraction.screenSide(x: screenX, width: bounds.width)
        if side == 0 { return 0 }
        if let layerPage = textLayer?.page(page.pageIndex), let fraction = page.fractions(at: point), layerPage.hitTest(fraction) != nil { return 0 }
        return side
    }

    /// A tap that was not a side turn, once no second tap followed.
    private func singleTap(pageIndex: Int, pagePoint: CGPoint, screenX: CGFloat, time: TimeInterval) {
        guard let model, let state, time - lastSideTurn > Self.doubleTapSeconds + 0.25 else { return }
        // A tap on a text box opens or moves the lookup, at any zoom.
        if let page = visiblePageViews.first(where: { $0.pageIndex == pageIndex }), let layerPage = textLayer?.page(pageIndex),
           let fraction = page.fractions(at: pagePoint), let box = layerPage.hitTest(fraction) {
            return model.openLookup(pageIndex: pageIndex, boxIndex: box)
        }
        // While a card is open a miss only closes it.
        if state.lookup != nil { return model.closeLookup() }
        if state.screen.zoom.scale > 1 { return }
        switch PageInteraction.screenSide(x: screenX, width: bounds.width) {
        case -1: model.physicalLeft()
        case 1: model.physicalRight()
        default: model.toggleChrome()
        }
    }

    /// The finger's sideways speed over its last few samples, in points a second.
    private static func velocity(_ samples: [(time: TimeInterval, x: CGFloat)]) -> CGFloat {
        guard let last = samples.last, let first = samples.first(where: { last.time - $0.time <= 0.1 }), last.time > first.time else { return 0 }
        return (last.x - first.x) / CGFloat(last.time - first.time)
    }
}

/// The Scroll layout: every page top to bottom at full width, each row sized by its picture, with
/// 16 points above and below (`ScrollReader`). Only the rows on screen have views.
final class PageScrollList: UIScrollView {
    static let padding: CGFloat = 16
    /// Portrait comic page proportions, used before any page of a document has been drawn.
    static let defaultAspect: CGFloat = 0.7

    private var pageCount = 0
    private var rendered: [Int: PageReaderModel.RenderedPage] = [:]
    private var knownAspects: [Int: CGFloat] = [:]
    private var offsets: [CGFloat] = []
    private var heights: [CGFloat] = []
    private var laidOutWidth: CGFloat = 0
    private var zoom = PageZoom()
    private var rows: [Int: UIView] = [:]
    private var decorate: (PageImageView) -> Void = { _ in }

    var pageViews: [PageImageView] { rows.values.compactMap { $0 as? PageImageView } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        alwaysBounceVertical = true
        delaysContentTouches = false
        accessibilityIdentifier = "page-scroll"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(pages: [PageReaderModel.RenderedPage], pageCount: Int, zoom: PageZoom, reset: Bool, decorate: @escaping (PageImageView) -> Void) {
        self.decorate = decorate
        self.zoom = zoom
        if reset {
            knownAspects = [:]
            rows.values.forEach { $0.removeFromSuperview() }
            rows = [:]
            offsets = []
        }
        var changed = reset || pageCount != self.pageCount
        self.pageCount = pageCount
        rendered = Dictionary(pages.map { ($0.pageIndex, $0) }, uniquingKeysWith: { _, new in new })
        for page in pages {
            let aspect = CGFloat(page.bitmap.width) / CGFloat(max(page.bitmap.height, 1))
            if knownAspects[page.pageIndex] != aspect {
                knownAspects[page.pageIndex] = aspect
                changed = true
            }
        }
        if changed || offsets.isEmpty { measure(keepPlace: !reset) }
        layoutRows()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width != laidOutWidth, pageCount > 0 { measure(keepPlace: true) }
        layoutRows()
    }

    /// A page not drawn yet takes the shape of the nearest page that has been, so the list does
    /// not reflow when its picture arrives.
    private func aspect(_ index: Int) -> CGFloat {
        if let known = knownAspects[index] { return known }
        return knownAspects.min { abs($0.key - index) < abs($1.key - index) }?.value ?? Self.defaultAspect
    }

    private func measure(keepPlace: Bool) {
        let anchor = keepPlace ? place() : nil
        laidOutWidth = bounds.width
        guard bounds.width > 0 else { return }
        heights = (0..<pageCount).map { bounds.width / max(aspect($0), 0.01) }
        offsets = []
        offsets.reserveCapacity(pageCount)
        var y = Self.padding
        for height in heights {
            offsets.append(y)
            y += height
        }
        contentSize = CGSize(width: bounds.width, height: y + Self.padding)
        if let anchor { setContentOffset(CGPoint(x: 0, y: clampOffset(offsets[anchor.page] + anchor.fraction * heights[anchor.page] - anchor.screenY)), animated: false) }
    }

    /// The row at the top of the screen and how far into it the screen starts.
    private func place() -> (page: Int, fraction: CGFloat, screenY: CGFloat)? {
        guard !offsets.isEmpty, offsets.count == heights.count else { return nil }
        let top = contentOffset.y
        let index = min(max((offsets.lastIndex { $0 <= top } ?? 0), 0), offsets.count - 1)
        guard heights[index] > 0 else { return nil }
        let within = (top - offsets[index]) / heights[index]
        return within >= 0 ? (index, min(within, 1), 0) : (index, 0, offsets[index] - top)
    }

    private func clampOffset(_ y: CGFloat) -> CGFloat { min(max(y, 0), max(contentSize.height - bounds.height, 0)) }

    func scroll(to page: Int, fraction: Double) {
        if offsets.isEmpty { measure(keepPlace: false) }
        guard offsets.indices.contains(page) else { return }
        // Stop a fling first, or it would carry the list on past the page.
        setContentOffset(contentOffset, animated: false)
        // The first page opens with the list's top padding showing.
        setContentOffset(CGPoint(x: 0, y: clampOffset(offsets[page] + CGFloat(fraction) * heights[page] - (page == 0 ? Self.padding : 0))), animated: false)
        layoutRows()
    }

    /// Each row on screen, for the dominant page rule.
    func visibilities() -> [PageVisibility] {
        let top = contentOffset.y, bottom = top + bounds.height
        return visibleRange().map { index in
            let start = offsets[index], end = start + heights[index]
            return PageVisibility(pageIndex: index, visible: max(min(end, bottom) - max(start, top), 0), total: heights[index], topOffset: start - top, viewport: bounds.height)
        }
    }

    private func visibleRange() -> Range<Int> {
        guard !offsets.isEmpty, bounds.height > 0 else { return 0..<0 }
        let top = contentOffset.y, bottom = top + bounds.height
        var first = 0, last = offsets.count - 1
        while first < last {
            let middle = (first + last) / 2
            if offsets[middle] + heights[middle] <= top { first = middle + 1 } else { last = middle }
        }
        var end = first
        while end < offsets.count, offsets[end] < bottom { end += 1 }
        return first..<max(end, first)
    }

    func layoutRows() {
        guard offsets.count == pageCount, bounds.width > 0 else { return }
        let visible = visibleRange()
        for (index, view) in rows where !visible.contains(index) {
            view.removeFromSuperview()
            rows[index] = nil
        }
        for index in visible {
            let frame = CGRect(x: 0, y: offsets[index], width: bounds.width, height: heights[index])
            if let page = rendered[index] {
                let view: PageImageView
                if let existing = rows[index] as? PageImageView {
                    view = existing
                } else {
                    rows[index]?.removeFromSuperview()
                    view = PageImageView()
                    addSubview(view)
                    rows[index] = view
                }
                view.frame = frame
                view.show(page.bitmap, pageIndex: index, pageCount: pageCount, zoom: zoom)
                decorate(view)
            } else if let existing = rows[index] as? PageImageView {
                // A page that was drawn keeps its picture while it is drawn again at a new size.
                existing.frame = frame
            } else {
                let view = rows[index] ?? {
                    let made = PagePlaceholderView(label: "Page \(index + 1) of \(pageCount)")
                    addSubview(made)
                    rows[index] = made
                    return made
                }()
                view.frame = frame
            }
        }
    }
}

/// A small spinner in a box the shape the page will have.
private final class PagePlaceholderView: UIView {
    private let spinner = UIActivityIndicatorView(style: .medium)

    init(label: String) {
        super.init(frame: .zero)
        spinner.startAnimating()
        addSubview(spinner)
        isAccessibilityElement = true
        accessibilityLabel = label
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }
}

/// The page area in SwiftUI. It reports its size to the model and shows what the model publishes.
struct PageCanvas: UIViewRepresentable {
    let model: PageReaderModel
    let state: PageCanvasState
    let textLayer: TextLayer?

    func makeUIView(context: Context) -> PageCanvasView {
        let view = PageCanvasView()
        view.model = model
        return view
    }

    func updateUIView(_ view: PageCanvasView, context: Context) {
        view.model = model
        view.backgroundColor = state.surround
        view.apply(state, textLayer: textLayer)
    }
}
