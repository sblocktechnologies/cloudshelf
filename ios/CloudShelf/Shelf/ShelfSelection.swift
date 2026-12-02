import CoreGraphics
import Foundation
import Observation

/*
 * One tap rule for every spine, cover, case and box in the app, as on Android:
 *
 * - The first tap selects the item and shows its action row.
 * - A tap on the item that is already selected does the primary action, the same as the filled
 *   button. A double tap is two taps, so it selects and starts in one go.
 * - Details is the text button in the row.
 */

/// The tap rule's memory. When the first tap of a double tap selects, the shelf moves the item
/// into place, so the second tap can land on a neighbour or in a gap. A tap that comes within the
/// double-tap time and close to the tap that selected starts the item just selected. A third tap
/// in the same window does not start it again. Times are milliseconds on a steady clock.
nonisolated struct ShelfTaps: Sendable {
    static let doubleTapMillis: Int64 = 300
    static let startGapMillis: Int64 = 450
    /// How far the second tap of a double tap may land from the first, in points.
    static let slop = 64.0

    enum Outcome: Equatable, Sendable {
        case select(ShelfItem)
        case start(ShelfItem)
        case ignored
    }

    private var lastStart = -startGapMillis
    private var downTime: Int64 = 0
    private var downX = 0.0
    private var downY = 0.0
    private var selectTime = -doubleTapMillis
    private var selectX = 0.0
    private var selectY = 0.0
    private var selectedItem: ShelfItem?

    /// Every touch down inside the shelf or screen, whether or not it becomes a tap.
    mutating func down(x: Double, y: Double, time: Int64) {
        downX = x
        downY = y
        downTime = time
    }

    /// A tap (or a confirm) on `item`: start it when `selected`, otherwise select it.
    mutating func tap(_ item: ShelfItem, selected: Bool, now: Int64) -> Outcome {
        if selected { return start(item, now: now) }
        if let previous = selectedItem, secondHalf { return start(previous, now: now) }
        selectedItem = item
        selectTime = downTime
        selectX = downX
        selectY = downY
        return .select(item)
    }

    /// The touch just recorded is the second half of a double tap on the item just selected.
    var pendingSecondHalf: Bool { selectedItem != nil && secondHalf }

    /// Starts the item the last tap selected, as the second half of a double tap does.
    mutating func startSelected(now: Int64) -> Outcome {
        guard let selectedItem else { return .ignored }
        return start(selectedItem, now: now)
    }

    private var secondHalf: Bool {
        let gap = downTime - selectTime
        return gap >= 1 && gap <= Self.doubleTapMillis && hypot(downX - selectX, downY - selectY) <= Self.slop
    }

    private mutating func start(_ item: ShelfItem, now: Int64) -> Outcome {
        if now - lastStart < Self.startGapMillis { return .ignored }
        lastStart = now
        return .start(item)
    }

    /// Milliseconds on the clock the rule uses.
    static var now: Int64 { Int64(ProcessInfo.processInfo.systemUptime * 1000) }
}

/// The one selected object of a screen with several shelves or a grid. The shelf key tells apart
/// the same item on two shelves, so only the tapped one opens. Keys: `recent`, `recently-added`,
/// `library-<id>`, `library`, `related`.
@Observable
final class ShelfSelectionState {
    private(set) var shelfKey = ""
    private(set) var itemID = ""
    @ObservationIgnored var taps = ShelfTaps()

    var isEmpty: Bool { itemID.isEmpty }

    /// The selected item's id on `shelf`, or "" when the selection is elsewhere.
    func selected(in shelf: String) -> String { shelfKey == shelf ? itemID : "" }

    func isSelected(_ shelf: String, _ item: ShelfItem) -> Bool { shelfKey == shelf && itemID == item.id }

    func select(_ shelf: String, _ id: String) {
        shelfKey = shelf
        itemID = id
    }

    func clear() {
        shelfKey = ""
        itemID = ""
    }

    /// The tap rule: select, or hand back the item to start.
    func tap(_ shelf: String, _ item: ShelfItem, now: Int64 = ShelfTaps.now) -> ShelfItem? {
        switch taps.tap(item, selected: isSelected(shelf, item), now: now) {
        case .select(let item):
            select(shelf, item.id)
            return nil
        case .start(let item): return item
        case .ignored: return nil
        }
    }
}

/// The horizontal drag on a spine shelf: an edition cursor, not a scroll. One edition per 30
/// points, left for the next and right for the previous, stopping at both ends. No inertia.
nonisolated struct SpineCursorDrag: Sendable {
    static let step = 30.0

    private var distance = 0.0
    private(set) var cursor: Int

    /// `selected` is the index of the selected edition when the drag starts, or -1.
    init(selected: Int) { cursor = selected }

    /// Feeds the finger's movement since the last call. Returns the indexes to select, in order.
    mutating func drag(by amount: Double, count: Int) -> [Int] {
        guard count > 0 else { return [] }
        var steps: [Int] = []
        distance += amount
        while distance <= -Self.step {
            cursor = cursor < 0 ? 0 : min(cursor + 1, count - 1)
            steps.append(cursor)
            distance += Self.step
        }
        while distance >= Self.step {
            cursor = cursor < 0 ? 0 : max(cursor - 1, 0)
            steps.append(cursor)
            distance -= Self.step
        }
        return steps
    }
}

/// Sizes of the spine shelf, in points where Android has dp. Android's SpineLayout.kt and the
/// scale rule of ImmersiveShelfScreen.kt.
nonisolated enum SpineLayout {
    static let pointsPerMm = 1.0
    static let gap = 2.0
    static let foot = 12.0
    static let lift = 7.0
    static let headroom = 12.0
    /// How much the selected object grows on the main shelf.
    static let selectedScale = 1.10

    static func isCompact(width: Double) -> Bool { width < 600 }
    static func isShort(height: Double) -> Bool { height < 480 }
    static func margin(width: Double) -> Double { isCompact(width: width) ? 14 : 28 }

    /// Points per millimetre on the main shelf: 1.32 on a compact window and 1.62 otherwise,
    /// less when the tallest object would not fit above the title and actions.
    static func mainShelfScale(width: Double, height: Double, tallestMm: Double) -> Double {
        let short = isShort(height: height)
        let desired = isCompact(width: width) ? 1.32 : 1.62
        let reserved = short ? 192.0 : 262.0
        let available = max(height - reserved, short ? 84 : 142)
        return max(min(desired, available / tallestMm), short ? 0.4 : 0.64)
    }

    static func stageHeight(tallestMm: Double, scale: Double = pointsPerMm) -> Double {
        tallestMm * scale + foot + headroom
    }

    /// One object's sizes at a scale: its height, its spine's width and its cover's width.
    struct ObjectSize: Equatable, Sendable {
        var height: Double
        var spine: Double
        var cover: Double

        init(_ spec: PhysicalPackageSpec, scale: Double) {
            height = spec.record.heightMm * scale
            spine = height * spec.depthRatio
            cover = height * spec.faceRatio
        }

        init(height: Double, spine: Double, cover: Double) {
            self.height = height
            self.spine = spine
            self.cover = cover
        }
    }

    /// Where every slot of the row sits once the selection has settled.
    struct Row: Equatable, Sendable {
        /// Leading edge of each slot, in the row's own space.
        var origins: [Double] = []
        var widths: [Double] = []
        var contentWidth = 0.0
        /// How far the row is scrolled, so the selected slot's centre is at the viewport's centre.
        var scroll = 0.0

        /// The indexes whose slots touch the viewport widened by `overscan` on each side.
        func visible(viewport: Double, overscan: Double) -> Range<Int> {
            let low = scroll - overscan, high = scroll + viewport + overscan
            var first = origins.count, last = -1
            // Origins rise, so a binary search finds the first slot that ends after `low`.
            var lower = 0, upper = origins.count
            while lower < upper {
                let middle = (lower + upper) / 2
                if origins[middle] + widths[middle] < low { lower = middle + 1 } else { upper = middle }
            }
            first = lower
            var index = first
            while index < origins.count, origins[index] <= high {
                last = index
                index += 1
            }
            return last < first ? first..<first : first..<(last + 1)
        }
    }

    /// The row with `selected` turned out: its slot is its cover's width times `selectedScale`.
    /// Start and end padding let the first and last objects sit in the centre when selected.
    static func row(_ sizes: [ObjectSize], selected: Int?, viewport: Double, margin: Double,
                    selectedScale: Double = selectedScale) -> Row {
        guard let first = sizes.first, let last = sizes.last else { return Row() }
        let start = max((viewport - first.cover * selectedScale) / 2, margin)
        let end = max((viewport - last.cover * selectedScale) / 2, margin)
        var row = Row()
        row.origins.reserveCapacity(sizes.count)
        row.widths.reserveCapacity(sizes.count)
        var x = start
        for (index, size) in sizes.enumerated() {
            let width = index == selected ? size.cover * selectedScale : size.spine
            row.origins.append(x)
            row.widths.append(width)
            x += width + gap
        }
        row.contentWidth = x - gap + end
        if let selected, sizes.indices.contains(selected) {
            let centre = row.origins[selected] + row.widths[selected] / 2
            row.scroll = min(max(centre - viewport / 2, 0), max(row.contentWidth - viewport, 0))
        }
        return row
    }

    /// How far the centre of slot `selected` travels on screen from one settled row to the next.
    /// Zero when the two rows do not hold the same slots.
    static func glideDistance(from old: Row, to new: Row, selected: Int) -> Double {
        guard old.origins.count == new.origins.count, new.origins.indices.contains(selected) else { return 0 }
        func centre(_ row: Row) -> Double { row.origins[selected] + row.widths[selected] / 2 - row.scroll }
        return centre(new) - centre(old)
    }
}

/// Android's spring numbers for a spine turning out, as SwiftUI spring parameters
/// (response = 2π / √stiffness for a mass of 1).
nonisolated enum SpineMotion {
    static let widthDamping = 0.82
    static let widthResponse = 2 * Double.pi / 720.0.squareRoot()
    static let revealDamping = 0.78
    static let revealResponse = 2 * Double.pi / 680.0.squareRoot()
    static let liftDamping = 0.74
    static let liftResponse = 2 * Double.pi / 760.0.squareRoot()
    /// Android's `cameraDistance = 18 × density` is an eye 18 × 72 dp from the layer.
    static let cameraDistance = 1296.0
    /// A selected object reaches the middle of its row in 90 ms.
    static let glideSeconds = 0.09
}
