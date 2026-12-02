import Foundation

/// The page-turn rules of the text reader, a port of Android's `PageTurn.kt`, the tap and mirroring
/// rules of `ReaderLayout.kt` and the timings of `BookPageView.kt`. Lengths are in points where Android
/// uses dp. The Mac and iOS share them so a turn lands, falls back and queues by the same numbers.
nonisolated enum PageTurnRules {
    // MARK: Constants (BookPageView.kt)

    /// A full turn takes this long, scaled by the progress distance it covers (`TURN_DURATION_MS`).
    static let turnDurationMs: Double = 260
    /// The shortest a normal turn animation runs.
    static let minimumTurnDurationMs: Double = 90
    /// A turn with more queued behind it: quick, but still seen to turn (`HURRIED_TURN_DURATION_MS`).
    static let hurriedTurnDurationMs: Double = 110
    /// The shortest a hurried turn animation runs.
    static let minimumHurriedTurnDurationMs: Double = 24
    /// A tap or fling curl runs at least this far before it waits for the destination page.
    static let holdProgressMinimum: Double = 0.35
    /// The curl waits here until the destination page has drawn (`HOLD_PROGRESS`).
    static let holdProgressMaximum: Double = 0.86
    /// A turn whose destination has not drawn in this time is cancelled (`NAVIGATION_TIMEOUT_MS`).
    static let revealTimeoutMs: Int = 2500
    /// A cancelled turn ends after this long even if the origin page never reports a frame (`CANCELLATION_FALLBACK_MS`).
    static let cancelRestoreFallbackMs: Int = 2000
    /// The shortest horizontal travel that counts as a swipe, in points (48 dp on Android).
    static let minimumSwipePoints: Double = 48
    /// The most pixels a page snapshot may hold; a larger page is scaled down (`MAX_SNAPSHOT_PIXELS`).
    static let maxSnapshotPixels: Int = 5_500_000
    /// Where the finger is taken to be for a tap or fling turn, as a share of the page height.
    static let tapTurnTouchYFraction: Double = 0.75
    /// The factor of Android's `DecelerateInterpolator(1.5f)`.
    static let decelerateFactor: Double = 1.5
    /// A released curl lands from this progress on, whatever its speed.
    static let releaseProgress: Double = 0.36
    /// A fast release lands from this progress on.
    static let fastReleaseProgress: Double = 0.08
    /// The speed, in points a second, that makes a release fast.
    static let fastReleaseVelocity: Double = 900
    /// The outer share of the width on each side where a tap turns the page.
    static let tapZoneFraction: Double = 0.34

    // MARK: Timing

    /// Where a tap or fling curl holds while the destination page draws.
    static func holdProgress(_ progress: Double) -> Double {
        min(max(progress, holdProgressMinimum), holdProgressMaximum)
    }

    /// How long the curl takes to cover `distance` of progress, in seconds.
    static func turnDuration(distance: Double, hurried: Bool) -> Double {
        let span = abs(distance)
        let ms = hurried
            ? max(minimumHurriedTurnDurationMs, roundHalfUp(hurriedTurnDurationMs * span))
            : max(minimumTurnDurationMs, roundHalfUp(turnDurationMs * span))
        return ms / 1000
    }

    /// Android's `DecelerateInterpolator(1.5f)`: 1 - (1 - t)^(2 * 1.5).
    static func decelerate(_ t: Double) -> Double {
        1 - pow(1 - t, 2 * decelerateFactor)
    }

    // MARK: Gestures (PageTurn.kt)

    /// Positive means next; short and mostly vertical gestures give 0.
    static func swipeDirection(dx: Double, dy: Double, minimum: Double) -> Int {
        if abs(dx) < minimum || abs(dx) < abs(dy) * 1.5 { return 0 }
        return dx < 0 ? 1 : -1
    }

    /// Drag distance as a curl completion fraction, 0 to 1.
    static func curlDragProgress(directedDistance: Double, width: Double) -> Double {
        width <= 0 ? 0 : min(max(directedDistance / width, 0), 1)
    }

    /// A deliberate drag or a short fast swipe completes; dragging back cancels.
    static func curlReleaseCompletes(progress: Double, velocityPointsPerSecond: Double) -> Bool {
        min(max(progress, 0), 1) >= releaseProgress ||
            (progress >= fastReleaseProgress && velocityPointsPerSecond >= fastReleaseVelocity)
    }

    /// The moving fold edge. It mirrors exactly for forward and backward turns.
    static func curlEdgeX(width: Double, progress: Double, forward: Bool) -> Double {
        let span = max(width, 0)
        let travelled = span * min(max(progress, 0), 1)
        return forward ? span - travelled : travelled
    }

    /// The page number a turn lands on, known before its curl finishes. Nil when it needs the next chapter's layout.
    static func turnTargetPageNumber(pageIndex: Int, lastPage: Int, forward: Bool) -> Int? {
        let target = pageIndex + (forward ? 1 : -1)
        if target >= 0 && target <= lastPage { return target + 1 }
        return forward ? 1 : nil
    }

    // MARK: Direction (ReaderLayout.kt)

    /// A physical turn to the left is the next page, except in a right-to-left book.
    static func logicalForward(physicalLeft: Bool, progression: PageProgression) -> Bool {
        progression == .rtl ? !physicalLeft : physicalLeft
    }

    static func physicalLeft(logicalForward: Bool, progression: PageProgression) -> Bool {
        progression == .rtl ? !logicalForward : logicalForward
    }

    /// Side taps are page turns: true for next, false for previous. The middle is left for the reader controls.
    static func turnForTap(x: Double, width: Double, progression: PageProgression) -> Bool? {
        guard width > 0 else { return nil }
        if x < width * tapZoneFraction { return progression == .rtl }
        if x > width * 0.66 { return progression == .ltr }
        return nil
    }

    /// What a touch made while a page is still turning asks for: true for the next page, false for the
    /// previous one, nil for nothing. A tap on a side third and a swipe both count, so fast flipping never
    /// loses a turn. A tap in the middle or a long press does nothing until the turn is over.
    static func queuedTurnGesture(downX: Double, dx: Double, dy: Double, durationMs: Int, width: Double,
                                  touchSlop: Double, minimumSwipe: Double, longPressMs: Int,
                                  progression: PageProgression) -> Bool? {
        if abs(dx) <= touchSlop && abs(dy) <= touchSlop {
            if durationMs >= longPressMs { return nil }
            return turnForTap(x: downX, width: width, progression: progression)
        }
        let swipe = swipeDirection(dx: dx, dy: dy, minimum: minimumSwipe)
        if swipe == 0 { return nil }
        return logicalForward(physicalLeft: swipe > 0, progression: progression)
    }

    /// Kotlin's `roundToInt`: a half rounds up.
    private static func roundHalfUp(_ value: Double) -> Double { (value + 0.5).rounded(.down) }
}

/// One reading of the page layout, as Android's `PageLayout`.
nonisolated struct PageLayoutSample: Equatable, Sendable {
    var width: Int
    var height: Int
    var lastPage: Int
    var textZoom: Int
}

/// Android's `PageLayoutStability`: the layout counts as settled after three identical samples in a row,
/// so extents seen while fonts, pictures or the viewport are still changing are ignored. A zero size resets.
nonisolated struct PageLayoutStability {
    private let requiredSamples: Int
    private var previous: PageLayoutSample?
    private var samples = 0

    init(requiredSamples: Int = 3) {
        precondition(requiredSamples > 0)
        self.requiredSamples = requiredSamples
    }

    mutating func observe(_ sample: PageLayoutSample) -> Bool {
        guard sample.width > 0, sample.height > 0 else {
            previous = nil
            samples = 0
            return false
        }
        samples = sample == previous ? samples + 1 : 1
        previous = sample
        return samples >= requiredSamples
    }
}
