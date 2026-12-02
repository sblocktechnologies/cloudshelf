import UIKit
import WebKit

/// The page of the text reader: a locked-down web view showing one chapter, and everything that turns
/// it. A port of Android's `BookPageView.kt`. This view owns every touch (the web view takes none):
/// tap zones, swipes, the page curl drawn from a copy of the screen, and touches queued while a page
/// is still turning. Publication scripts and remote resources stay disabled.
final class BookPageView: UIView {
    let webView: WKWebView

    /// Asks the reader for one page turn. True is the next page.
    var onTurn: ((Bool) -> Void)?
    /// A single tap in the middle third, once a double tap is ruled out.
    var onMiddleTap: ((CGPoint) -> Void)?
    /// A tap on a side third of a chapter that has links: the reader follows a link under the finger,
    /// and turns the page otherwise. Without links the tap goes straight to `onTurn`.
    var onSideTap: ((CGPoint, _ forward: Bool) -> Void)?
    /// The chapter on the page has at least one link. The reader sets it when a chapter loads.
    var hasLinks = false
    var onDoubleTap: ((CGPoint) -> Void)?
    var onLongPress: ((CGPoint) -> Void)?
    /// A swipe in from the left edge of the screen: iOS's Back.
    var onBack: (() -> Void)?
    /// Any touch, for the reading-time tracker.
    var onInteraction: (() -> Void)?
    /// The page is about to take a new size, in points.
    var onViewportChanging: ((CGSize) -> Void)?
    /// The page moved to another offset: a turn, a jump, the narration following its word.
    var onScrollChanged: (() -> Void)?
    var onTurnCancellationRequested: (() -> Void)?
    var onTurnFinished: ((Bool) -> Void)?
    /// The turn will land: a tap or fling as it starts, a held curl when the finger lets go.
    var onTurnCommitted: (() -> Void)?
    /// The curl starts falling back to the page it came from.
    var onTurnCancelling: (() -> Void)?

    var animateTurns = true
    var readerLayout = ResolvedReaderLayout.horizontal {
        didSet {
            guard readerLayout != oldValue else { return }
            verticalPageIndex = 0
            verticalLastPage = -1
        }
    }
    /// The theme's page colour: behind the page, and the blank back of the curling sheet.
    var pageColor = UIColor.white {
        didSet { backgroundColor = pageColor }
    }

    private(set) var turning = false
    /// True from a tap until its page image has been copied off the screen, a frame or two later.
    private(set) var capturingTurn = false
    var awaitingInteractiveNavigation: Bool { interactiveNavigationPending }
    var awaitingCancellationRestore: Bool { waitingForCancellationRestore }
    var shouldRestoreOriginOnInterruption: Bool { turning && (interactiveTurn || cancellationPending || waitingForCancellationRestore) }

    // Android's touch slop is 8 dp and its long press 400 ms. These are the iOS counterparts.
    private static let touchSlop: CGFloat = 10
    private static let longPressSeconds: TimeInterval = 0.5
    private static let doubleTapSeconds: TimeInterval = 0.3
    private static let doubleTapSlop: CGFloat = 100
    /// A touch that starts this close to the left edge is the system's Back swipe, not a page swipe.
    private static let edgeWidth: CGFloat = 24

    // MARK: Paging

    private var verticalPageIndex = 0
    private var verticalLastPage = -1
    private var pageGeneration = 0
    private var laidOutSize = CGSize.zero

    private var viewportWidth: CGFloat { webView.bounds.width }
    private var travel: CGFloat { max(webView.scrollView.contentSize.width - viewportWidth, 0) }

    /// The last page of the chapter, from 0. Horizontal text counts whole columns of the scroll range.
    /// Vertical text takes the page script's measured line grid, and until its first answer an estimate.
    var lastPage: Int {
        guard viewportWidth > 0 else { return 0 }
        if readerLayout.vertical { return verticalLastPage >= 0 ? verticalLastPage : Int((travel / viewportWidth).rounded(.up)) }
        return Int((travel / viewportWidth).rounded())
    }

    var pageIndex: Int {
        if readerLayout.vertical { return min(max(verticalPageIndex, 0), lastPage) }
        let last = lastPage
        guard last > 0 else { return 0 }
        let distance = min(max(webView.scrollView.contentOffset.x, 0), travel)
        if distance >= travel - 0.5 { return last }
        return min(max(Int((distance / viewportWidth).rounded()), 0), last)
    }

    /// How far into the chapter the page is: the page over the last page, as Android writes it.
    var pageFraction: Double { lastPage == 0 ? 0 : Double(Float(pageIndex) / Float(lastPage)) }

    func resetPagePosition() {
        verticalPageIndex = 0
        verticalLastPage = -1
        pageGeneration += 1
    }

    /// Moves to a page. Horizontal pages are whole viewports of the web view's own scroll range.
    /// Vertical pages are laid on the line grid by the page script, which answers a moment later.
    func openPage(_ index: Int) {
        let logical = min(max(index, 0), lastPage)
        if !readerLayout.vertical {
            let x = min(CGFloat(logical) * viewportWidth, travel)
            if webView.scrollView.contentOffset != CGPoint(x: x, y: 0) {
                webView.scrollView.setContentOffset(CGPoint(x: x, y: 0), animated: false)
            }
            onScrollChanged?()
            return
        }
        verticalPageIndex = logical
        let generation = pageGeneration
        Task { [weak self] in
            guard let self else { return }
            let result = await ReaderEngine.callString("CloudShelfReader.verticalPage(\(logical))", in: webView)
            guard generation == pageGeneration else { return }
            let values = (result ?? "").split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if values.count >= 2 {
                verticalPageIndex = max(values[0], 0)
                verticalLastPage = max(values[1], 0)
            }
            onScrollChanged?()
        }
    }

    /// Runs `done` once the web view has drawn a frame after what was just asked of it, or after
    /// `timeout`. WKWebView has no visual-state callback, so two animation frames stand in for it.
    func whenDrawn(timeout: TimeInterval, _ done: @escaping () -> Void) {
        var fired = false
        let fire = {
            guard !fired else { return }
            fired = true
            done()
        }
        webView.callAsyncJavaScript("await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));",
                                    arguments: [:], in: nil, in: .defaultClient) { _ in fire() }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { fire() }
    }

    // MARK: Setup

    init(configuration: WKWebViewConfiguration) {
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init(frame: .zero)
        clipsToBounds = true
        isMultipleTouchEnabled = true
        backgroundColor = pageColor
        // The reader owns every touch: the web view never pans, zooms, selects or follows a link by itself.
        webView.isUserInteractionEnabled = false
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.allowsLinkPreview = false
        webView.clearBackground()
        addSubview(webView)
        let back = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(edgeSwiped(_:)))
        back.edges = .left
        addGestureRecognizer(back)
        accessibilityIdentifier = "book-page"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != laidOutSize {
            // Bookmark writes stop before the web view reports offsets for the new extent.
            laidOutSize = bounds.size
            if bounds.width > 0, bounds.height > 0 { onViewportChanging?(bounds.size) }
        }
        webView.frame = bounds
        frozenPage?.frame = bounds
        overlay?.frame = bounds
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { clearTurnVisuals() }
    }

    @objc private func edgeSwiped(_ recognizer: UIScreenEdgePanGestureRecognizer) {
        if recognizer.state == .ended, recognizer.translation(in: self).x > 40 { onBack?() }
    }

    // MARK: Touches

    private var activeTouch: UITouch?
    private var down = CGPoint.zero
    private var downTime: TimeInterval = 0
    private var severalFingers = false
    private var edgeTouch = false
    private var longPressed = false
    private var longPress: DispatchWorkItem?
    private var pendingSingleTap: DispatchWorkItem?
    private var lastTap: (point: CGPoint, time: TimeInterval)?
    private var horizontal = false
    private var cancelledGesture = false
    private var gestureRequested = false
    private var gestureForward = true
    private var gestureCurlForward = true
    private var gestureProgress: CGFloat = 0
    private var gestureTouchY: CGFloat = 0
    private var gestureFromTop = false
    // A touch that began while a page was turning: on release it asks for one more turn.
    private var queuedGestureActive = false
    private var queuedDown = CGPoint.zero
    private var queuedDownTime: TimeInterval = 0

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        onInteraction?()
        guard activeTouch == nil, let touch = touches.first else {
            // A second finger: no tap, no swipe, and a held curl falls back.
            severalFingers = true
            cancelledGesture = true
            longPress?.cancel()
            if preparingInteractive {
                pendingRelease = false
                horizontal = false
            } else if turning && interactiveTurn {
                cancelAndRestore()
            } else {
                queuedGestureActive = false
            }
            return
        }
        activeTouch = touch
        let point = touch.location(in: self)
        // While a page turns, or while it is being copied to turn, a touch is a request for one more turn.
        if turning || capturingTurn {
            beginQueuedGesture(at: point, time: touch.timestamp)
            return
        }
        down = point
        downTime = touch.timestamp
        severalFingers = false
        longPressed = false
        edgeTouch = touch.location(in: nil).x < Self.edgeWidth
        horizontal = false
        cancelledGesture = false
        gestureRequested = false
        gestureProgress = 0
        gestureTouchY = point.y
        gestureFromTop = point.y < bounds.height * 0.5
        longPress?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, activeTouch === touch, !horizontal, !cancelledGesture, !severalFingers, !turning else { return }
            longPressed = true
            pendingSingleTap?.cancel()
            lastTap = nil
            onLongPress?(down)
        }
        longPress = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.longPressSeconds, execute: work)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        let point = touch.location(in: self)
        if preparingInteractive || (turning && interactiveTurn) {
            let directed = gestureCurlForward ? down.x - point.x : point.x - down.x
            gestureProgress = CGFloat(PageTurnRules.curlDragProgress(directedDistance: directed, width: bounds.width))
            gestureTouchY = point.y
            if !preparingInteractive { setCurlProgress(gestureProgress, touchY: point.y) }
            return
        }
        if turning || queuedGestureActive || horizontal || longPressed { return }
        let dx = point.x - down.x, dy = point.y - down.y
        if abs(dx) > Self.touchSlop || abs(dy) > Self.touchSlop { longPress?.cancel() }
        if abs(dy) > Self.touchSlop, abs(dy) > abs(dx) {
            // A mostly vertical drag is taken and does nothing: the page never leaves its grid.
            cancelledGesture = true
            horizontal = true
            return
        }
        guard !cancelledGesture, !edgeTouch, touch.timestamp - downTime < Self.longPressSeconds,
              abs(dx) > Self.touchSlop, abs(dx) > abs(dy) * 1.5 else { return }
        horizontal = true
        // A vertical page is placed by a script a moment after it is asked for. Its swipe finishes as
        // one snapped turn instead of racing a curl that follows the finger.
        if animateTurns && !readerLayout.vertical {
            gestureCurlForward = dx < 0
            gestureForward = PageTurnRules.logicalForward(physicalLeft: gestureCurlForward, progression: readerLayout.pageProgression)
            gestureProgress = CGFloat(PageTurnRules.curlDragProgress(directedDistance: abs(dx), width: bounds.width))
            gestureTouchY = point.y
            gestureRequested = true
            prepareInteractiveTurn()
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        activeTouch = nil
        longPress?.cancel()
        let point = touch.location(in: self)
        let directed = gestureCurlForward ? down.x - point.x : point.x - down.x
        let seconds = max(touch.timestamp - downTime, 0.001)
        if preparingInteractive {
            // The finger lifted before the page was copied: the same rule applies once it is.
            gestureProgress = CGFloat(PageTurnRules.curlDragProgress(directedDistance: directed, width: bounds.width))
            gestureTouchY = point.y
            pendingRelease = !cancelledGesture && PageTurnRules.curlReleaseCompletes(progress: gestureProgress, velocityPointsPerSecond: directed / seconds)
            if pendingRelease == false { horizontal = false }
            return
        }
        if turning && interactiveTurn {
            let progress = PageTurnRules.curlDragProgress(directedDistance: directed, width: bounds.width)
            interactiveTurn = false
            horizontal = false
            if !cancelledGesture && PageTurnRules.curlReleaseCompletes(progress: progress, velocityPointsPerSecond: directed / seconds) {
                requestCompletion()
            } else {
                cancelAndRestore()
            }
            return
        }
        if turning || queuedGestureActive {
            finishQueuedGesture(at: point, time: touch.timestamp)
            return
        }
        let dx = point.x - down.x, dy = point.y - down.y
        if horizontal {
            // A swipe with no curl: the animation is off, the theme is E-ink, or the text is vertical.
            let result = PageTurnRules.swipeDirection(dx: dx, dy: dy, minimum: PageTurnRules.minimumSwipePoints)
            if !gestureRequested && !cancelledGesture && result != 0 {
                onTurn?(PageTurnRules.logicalForward(physicalLeft: result > 0, progression: readerLayout.pageProgression))
            }
            horizontal = false
            return
        }
        let still = abs(dx) <= Self.touchSlop && abs(dy) <= Self.touchSlop
        guard still, !longPressed, !severalFingers, touch.timestamp - downTime < Self.longPressSeconds else { return }
        // A tap on a side third turns the page the moment the finger lifts. Waiting to rule out a
        // double tap would start each turn late and swallow the second of two quick taps.
        if let forward = PageTurnRules.turnForTap(x: point.x, width: bounds.width, progression: readerLayout.pageProgression) {
            lastTap = nil
            // Android's page takes a tap on a link wherever it is. Only a chapter with links pays
            // for the question, so every other turn still starts as the finger lifts.
            if hasLinks, let onSideTap { onSideTap(point, forward) } else { onTurn?(forward) }
            return
        }
        if let previous = lastTap, touch.timestamp - previous.time < Self.doubleTapSeconds,
           hypot(point.x - previous.point.x, point.y - previous.point.y) < Self.doubleTapSlop {
            pendingSingleTap?.cancel()
            lastTap = nil
            onDoubleTap?(point)
            return
        }
        lastTap = (point, touch.timestamp)
        let single = DispatchWorkItem { [weak self] in
            self?.lastTap = nil
            self?.onMiddleTap?(point)
        }
        pendingSingleTap = single
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.doubleTapSeconds, execute: single)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        activeTouch = nil
        longPress?.cancel()
        queuedGestureActive = false
        if preparingInteractive {
            cancelledGesture = true
            pendingRelease = false
            horizontal = false
        } else if turning && interactiveTurn {
            interactiveTurn = false
            horizontal = false
            cancelAndRestore()
        } else {
            horizontal = false
        }
    }

    private func beginQueuedGesture(at point: CGPoint, time: TimeInterval) {
        queuedGestureActive = true
        queuedDown = point
        queuedDownTime = time
    }

    /// A tap or swipe made while a page is turning. It is not lost: on release it asks for the next
    /// turn, which the reader queues behind this one (see `hurry`).
    private func finishQueuedGesture(at point: CGPoint, time: TimeInterval) {
        guard queuedGestureActive else { return }
        queuedGestureActive = false
        guard let forward = PageTurnRules.queuedTurnGesture(
            downX: queuedDown.x, dx: point.x - queuedDown.x, dy: point.y - queuedDown.y,
            durationMs: Int((time - queuedDownTime) * 1000), width: bounds.width, touchSlop: Self.touchSlop,
            minimumSwipe: PageTurnRules.minimumSwipePoints, longPressMs: Int(Self.longPressSeconds * 1000),
            progression: readerLayout.pageProgression) else { return }
        onTurn?(forward)
    }

    // MARK: Turns

    private var interactiveTurn = false
    private var interactiveOriginUnchanged = false
    private var interactiveNavigationPending = false
    private var incomingReady = false
    private var pendingCompletion = false
    private var cancellationPending = false
    private var waitingForCancellationRestore = false
    private var overlay: PageCurlView?
    private var frozenPage: UIImageView?
    private var preparingInteractive = false
    private var preparedSnapshot: UIImage?
    private var pendingRelease: Bool?
    private var captureGeneration = 0
    private var generation = 0
    /// More turns are waiting: finish this one quickly. Cleared when the turn ends.
    private var hurried = false
    private var displayLink: CADisplayLink?
    private var animationStartedAt: CFTimeInterval = 0
    private var animationDuration: CFTimeInterval = 0
    private var animationFrom: CGFloat = 0
    private var animationTo: CGFloat = 0
    private var animationFinished: (() -> Void)?
    private var timeout: DispatchWorkItem?
    private var cancellationFallback: DispatchWorkItem?

    private var turnProgress: CGFloat { overlay?.progress ?? 0 }

    /// Another turn is waiting behind this one: let this one land quickly rather than play its whole
    /// curl. A held curl is left to the finger; it lands quickly once released.
    func hurry() {
        guard turning, !hurried else { return }
        hurried = true
        if displayLink != nil, !cancellationPending, animationTo >= 1 {
            let finished = animationFinished
            animateTo(1) { finished?() }
        }
    }

    private func prepareInteractiveTurn() {
        guard !preparingInteractive, !turning, bounds.width > 0, bounds.height > 0 else { return }
        preparingInteractive = true
        pendingRelease = nil
        captureGeneration += 1
        let request = captureGeneration
        captureVisiblePage { [weak self] image in
            guard let self, request == captureGeneration, preparingInteractive else { return }
            let release = pendingRelease
            if release == false {
                preparingInteractive = false
                gestureRequested = false
                gestureProgress = 0
                return
            }
            preparedSnapshot = image
            preparingInteractive = false
            horizontal = true
            let preparedProgress = gestureProgress, preparedTouchY = gestureTouchY
            beginTurn(forward: gestureForward)
            setCurlProgress(preparedProgress, touchY: preparedTouchY)
            let destinationRequested = requestInteractiveNavigation()
            if release == true, destinationRequested, turning {
                interactiveTurn = false
                horizontal = false
                requestCompletion()
            }
        }
    }

    /// Copies the page as it is on screen, then runs `turn`, whose `beginTurn` curls that copy.
    /// A tap or fling turn starts here.
    func captureForTurn(_ turn: @escaping () -> Void) {
        if capturingTurn { return }
        if !animateTurns || turning || preparingInteractive || bounds.width <= 0 || bounds.height <= 0 || window == nil {
            turn()
            return
        }
        capturingTurn = true
        captureGeneration += 1
        let request = captureGeneration
        captureVisiblePage { [weak self] image in
            guard let self else { return }
            capturingTurn = false
            // A drag took over, or the reader closed, while the copy was being made.
            if request != captureGeneration || turning || preparingInteractive || window == nil { return }
            preparedSnapshot = image
            turn()
            // A turn that did not begin (the end of the book) leaves the copy unused.
            if preparedSnapshot === image { preparedSnapshot = nil }
        }
    }

    /// The page as it is on screen, as an image. A very large view is copied smaller, as on Android.
    func captureVisiblePage(_ result: @escaping (UIImage) -> Void) {
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = false
        let scale = window?.screen.scale ?? UIScreen.main.scale
        let pixels = bounds.width * scale * bounds.height * scale
        if pixels > CGFloat(PageTurnRules.maxSnapshotPixels) {
            configuration.snapshotWidth = NSNumber(value: Double(bounds.width * scale * sqrt(CGFloat(PageTurnRules.maxSnapshotPixels) / pixels) / scale))
        }
        webView.takeSnapshot(with: configuration) { [weak self] image, _ in
            guard let self else { return }
            result(image ?? drawnSnapshot())
        }
    }

    private func drawnSnapshot() -> UIImage {
        UIGraphicsImageRenderer(bounds: bounds).image { context in
            pageColor.setFill()
            context.fill(bounds)
            webView.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
    }

    private func requestInteractiveNavigation() -> Bool {
        guard turning, interactiveOriginUnchanged, !interactiveNavigationPending else { return false }
        interactiveNavigationPending = true
        onTurn?(gestureForward)
        // A turn at the end of the book never reaches the reader's navigation.
        if interactiveNavigationPending {
            interactiveNavigationPending = false
            cancelAndRestore()
            return false
        }
        return true
    }

    @discardableResult
    func commitInteractiveNavigation() -> Bool {
        guard turning, interactiveNavigationPending else { return false }
        interactiveNavigationPending = false
        interactiveOriginUnchanged = false
        return true
    }

    func beginTurn(forward: Bool) {
        let prepared = preparedSnapshot
        preparedSnapshot = nil
        let curlForward = PageTurnRules.physicalLeft(logicalForward: forward, progression: readerLayout.pageProgression)
        let requestedInteractively = gestureRequested && horizontal && gestureForward == forward && gestureCurlForward == curlForward && animateTurns
        let initialProgress = gestureProgress, initialTouchY = gestureTouchY, initialFromTop = gestureFromTop
        clearTurnVisuals()
        // clearTurnVisuals resets the drag direction; the rest of this drag still measures against it.
        gestureCurlForward = curlForward
        turning = true
        interactiveTurn = requestedInteractively
        interactiveOriginUnchanged = requestedInteractively
        if bounds.width > 0, bounds.height > 0, animateTurns {
            let image = prepared ?? drawnSnapshot()
            let frozen = UIImageView(image: image)
            frozen.frame = bounds
            frozen.isHidden = interactiveTurn
            addSubview(frozen)
            frozenPage = frozen
            let curl = PageCurlView(frame: bounds)
            curl.snapshot = image
            curl.forward = curlForward
            curl.fromTop = interactiveTurn ? initialFromTop : false
            curl.backColor = pageColor
            curl.touchY = interactiveTurn ? initialTouchY : bounds.height * CGFloat(PageTurnRules.tapTurnTouchYFraction)
            addSubview(curl)
            overlay = curl
            setCurlProgress(interactiveTurn ? initialProgress : 0)
        }
        let work = DispatchWorkItem { [weak self] in
            if self?.turning == true { self?.cancelAndRestore() }
        }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(PageTurnRules.revealTimeoutMs), execute: work)
    }

    /// The destination page has settled: show it under the curl and let the turn finish.
    func revealTurn() {
        guard turning else { return }
        if waitingForCancellationRestore {
            completeCancellation()
            return
        }
        guard overlay != nil else {
            finishTurn(true)
            return
        }
        let request = generation
        whenDrawn(timeout: 1.5) { [weak self] in
            guard let self, turning, request == generation, !cancellationPending, !waitingForCancellationRestore else { return }
            incomingReady = true
            // Navigation arrived, so the timeout no longer applies. A held curl waits for the finger.
            timeout?.cancel()
            // The copy of the old page stays as the curling sheet. The live page shows under it.
            frozenPage?.isHidden = true
            if pendingCompletion && displayLink == nil { finishCompletionAnimation() }
            else if !interactiveTurn && !pendingCompletion { requestCompletion() }
        }
    }

    func completeCancellation() {
        guard turning, waitingForCancellationRestore else { return }
        finishTurn(false)
    }

    func endTurn() { clearTurnVisuals() }

    private func requestCompletion() {
        guard turning else { return }
        pendingCompletion = true
        onTurnCommitted?()
        if overlay == nil {
            finishTurn(true)
        } else if incomingReady {
            finishCompletionAnimation()
        } else {
            animateTo(CGFloat(PageTurnRules.holdProgress(Double(turnProgress)))) { [weak self] in
                if self?.incomingReady == true { self?.finishCompletionAnimation() }
            }
        }
    }

    private func finishCompletionAnimation() {
        pendingCompletion = false
        animateTo(1) { [weak self] in self?.finishTurn(true) }
    }

    private func cancelAndRestore() {
        guard turning, !cancellationPending, !waitingForCancellationRestore else { return }
        pendingCompletion = false
        cancellationPending = true
        onTurnCancelling?()
        interactiveTurn = false
        let canFinishWithoutRestore = interactiveOriginUnchanged
        animateTo(0) { [weak self] in
            guard let self, turning else { return }
            if canFinishWithoutRestore {
                finishTurn(false)
                return
            }
            waitingForCancellationRestore = true
            timeout?.cancel()
            let fallback = DispatchWorkItem { [weak self] in
                if self?.turning == true, self?.waitingForCancellationRestore == true { self?.finishTurn(false) }
            }
            cancellationFallback = fallback
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(PageTurnRules.cancelRestoreFallbackMs), execute: fallback)
            if let restore = onTurnCancellationRequested { restore() } else { finishTurn(false) }
        }
    }

    private func animateTo(_ target: CGFloat, _ finished: @escaping () -> Void) {
        stopAnimation()
        let start = turnProgress
        if overlay == nil || abs(target - start) < 0.001 {
            setCurlProgress(target)
            finished()
            return
        }
        animationFrom = start
        animationTo = target
        animationStartedAt = CACurrentMediaTime()
        animationDuration = PageTurnRules.turnDuration(distance: Double(abs(target - start)), hurried: hurried && !cancellationPending)
        animationFinished = finished
        let link = CADisplayLink(target: self, selector: #selector(animationFrame))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func animationFrame() {
        let amount = min(max((CACurrentMediaTime() - animationStartedAt) / max(animationDuration, 0.001), 0), 1)
        setCurlProgress(animationFrom + (animationTo - animationFrom) * CGFloat(PageTurnRules.decelerate(amount)))
        guard amount >= 1 else { return }
        let completed = animationFinished
        stopAnimation()
        completed?()
    }

    private func stopAnimation() {
        displayLink?.invalidate()
        displayLink = nil
        animationFinished = nil
    }

    private func setCurlProgress(_ value: CGFloat, touchY: CGFloat? = nil) {
        guard let overlay else { return }
        if let touchY { overlay.touchY = min(max(touchY, 0), bounds.height) }
        overlay.progress = min(max(value, 0), 1)
    }

    private func finishTurn(_ completed: Bool) {
        clearTurnVisuals()
        onTurnFinished?(completed)
    }

    private func clearTurnVisuals() {
        generation += 1
        captureGeneration += 1
        preparingInteractive = false
        pendingRelease = nil
        preparedSnapshot = nil
        timeout?.cancel()
        cancellationFallback?.cancel()
        stopAnimation()
        overlay?.removeFromSuperview()
        frozenPage?.removeFromSuperview()
        overlay = nil
        frozenPage = nil
        turning = false
        incomingReady = false
        pendingCompletion = false
        cancellationPending = false
        waitingForCancellationRestore = false
        interactiveTurn = false
        interactiveOriginUnchanged = false
        interactiveNavigationPending = false
        hurried = false
        gestureRequested = false
        gestureCurlForward = true
        gestureProgress = 0
        gestureTouchY = 0
        gestureFromTop = false
    }
}
