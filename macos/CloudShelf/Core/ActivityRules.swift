import Foundation

/// Android's activity analytics (`ActivityAnalytics.kt`), as pure functions. Totals computed here
/// match the phone's to the second: the same Monday weeks, the same integer split of a session
/// across a boundary, the same labels.
nonisolated enum ActivityRules {
    /// A period on the calendar. The end is exclusive.
    struct Range: Equatable, Sendable {
        let start: Date
        let endExclusive: Date
        let label: String
    }

    /// The part of a session inside a range.
    struct Slice: Equatable, Sendable {
        let session: ActivitySession
        let seconds: Int
    }

    /// One bar of the period chart.
    struct Bucket: Equatable, Sendable {
        let label: String
        /// The start of the local day the bar begins in. A tap on the bar filters the list by it.
        let date: Date
        let byKind: [ActivityKind: Int]

        var seconds: Int { byKind.values.reduce(0, +) }
    }

    /// One row of "Top week": an item with its time in the period.
    struct ItemTotal: Equatable, Sendable {
        let itemID: String
        /// The first slice's session, for the retained title, cover and kind.
        let sample: ActivitySession
        let seconds: Int
    }

    // MARK: Calendar

    /// A Gregorian calendar whose week starts on Monday whatever the locale, as `java.time` gives Android.
    static func calendar(zone: TimeZone = .current, locale: Locale = .current) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        calendar.locale = locale
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }

    /// Epoch milliseconds, the unit Android stores.
    static func millis(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }

    /// A date in a fixed pattern (`DateTimeFormatter.ofPattern`), in the calendar's zone and locale.
    static func format(_ date: Date, _ pattern: String, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        // A locale made from its identifier drops the 24-hour override, so "h:mm a" stays 12-hour as on Android.
        formatter.locale = Locale(identifier: (calendar.locale ?? .current).identifier)
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }

    /// The Monday on or before a day.
    static func weekStart(_ day: Date, calendar: Calendar) -> Date {
        let start = calendar.startOfDay(for: day)
        let back = (calendar.component(.weekday, from: start) + 5) % 7
        return calendar.date(byAdding: .day, value: -back, to: start) ?? start
    }

    // MARK: Ranges

    static func range(_ period: ActivityPeriod, anchor: Date, calendar: Calendar) -> Range {
        let day = calendar.startOfDay(for: anchor)
        let start: Date
        let end: Date
        let label: String
        switch period {
        case .day:
            start = day
            end = add(.day, 1, to: start, calendar)
            label = format(start, "EEE, MMM d", calendar: calendar)
        case .week:
            start = weekStart(day, calendar: calendar)
            end = add(.day, 7, to: start, calendar)
            label = "\(format(start, "MMM d", calendar: calendar)) to \(format(add(.day, 6, to: start, calendar), "MMM d", calendar: calendar))"
        case .month:
            start = calendar.date(from: calendar.dateComponents([.year, .month], from: day)) ?? day
            end = add(.month, 1, to: start, calendar)
            label = format(start, "MMMM yyyy", calendar: calendar)
        case .year:
            start = calendar.date(from: calendar.dateComponents([.year], from: day)) ?? day
            end = add(.year, 1, to: start, calendar)
            label = String(calendar.component(.year, from: start))
        }
        return Range(start: start, endExclusive: end, label: label)
    }

    /// Moves the anchor by whole periods. A month or year step keeps the day where the month has it.
    static func shiftAnchor(_ period: ActivityPeriod, anchor: Date, by delta: Int, calendar: Calendar) -> Date {
        let day = calendar.startOfDay(for: anchor)
        switch period {
        case .day: return add(.day, delta, to: day, calendar)
        case .week: return add(.day, 7 * delta, to: day, calendar)
        case .month: return add(.month, delta, to: day, calendar)
        case .year: return add(.year, delta, to: day, calendar)
        }
    }

    /// Whether the period chooser's Next works: not once the next anchor is more than a year past today.
    static func canShiftForward(_ period: ActivityPeriod, anchor: Date, today: Date, calendar: Calendar) -> Bool {
        shiftAnchor(period, anchor: anchor, by: 1, calendar: calendar) <= add(.year, 1, to: calendar.startOfDay(for: today), calendar)
    }

    private static func add(_ component: Calendar.Component, _ value: Int, to date: Date, _ calendar: Calendar) -> Date {
        calendar.date(byAdding: component, value: value, to: date) ?? date
    }

    // MARK: Slices

    /// Spreads each session's active seconds evenly over its wall-clock span and gives the range the
    /// share that overlaps it, rounded down, at least one second and at most the whole session.
    static func slices(_ sessions: [ActivitySession], in range: Range) -> [Slice] {
        let rangeStart = millis(range.start), rangeEnd = millis(range.endExclusive)
        return sessions.compactMap { session in
            guard !session.isDeleted else { return nil }
            let start = millis(session.startedAt), end = millis(session.endedAt)
            let overlapStart = max(start, rangeStart), overlapEnd = min(end, rangeEnd)
            guard overlapEnd > overlapStart else { return nil }
            let wall = max(end - start, 1)
            let allocated = max(Int(Double(session.activeSeconds) * Double(overlapEnd - overlapStart) / Double(wall)), 1)
            return Slice(session: session, seconds: min(allocated, session.activeSeconds))
        }
    }

    static func total(_ sessions: [ActivitySession], in range: Range) -> Int {
        slices(sessions, in: range).reduce(0) { $0 + $1.seconds }
    }

    /// The bars of a period: six 4-hour bars for a day, the days of a week or month, the months of a year.
    static func buckets(_ sessions: [ActivitySession], period: ActivityPeriod, anchor: Date, calendar: Calendar) -> [Bucket] {
        let range = range(period, anchor: anchor, calendar: calendar)
        let starts: [Date]
        switch period {
        case .day: starts = (0..<6).map { add(.hour, $0 * 4, to: range.start, calendar) }
        case .week: starts = (0..<7).map { add(.day, $0, to: range.start, calendar) }
        case .month:
            let days = calendar.dateComponents([.day], from: range.start, to: range.endExclusive).day ?? 0
            starts = (0..<max(days, 0)).map { add(.day, $0, to: range.start, calendar) }
        case .year: starts = (0..<12).map { add(.month, $0, to: range.start, calendar) }
        }
        return starts.enumerated().map { index, start in
            let end: Date
            let label: String
            switch period {
            case .day:
                end = add(.hour, 4, to: start, calendar)
                label = format(start, "ha", calendar: calendar).lowercased()
            case .week:
                end = add(.day, 1, to: start, calendar)
                label = String(format(start, "E", calendar: calendar).prefix(1))
            case .month:
                end = add(.day, 1, to: start, calendar)
                label = index % 5 == 0 ? String(calendar.component(.day, from: start)) : ""
            case .year:
                end = add(.month, 1, to: start, calendar)
                label = format(start, "MMM", calendar: calendar)
            }
            var byKind: [ActivityKind: Int] = [:]
            for slice in slices(sessions, in: Range(start: start, endExclusive: end, label: "")) {
                byKind[slice.session.kind, default: 0] += slice.seconds
            }
            return Bucket(label: label, date: calendar.startOfDay(for: start), byKind: byKind)
        }
    }

    /// Time by item, most first. Tracks and episodes are their own rows.
    static func topItems(_ slices: [Slice]) -> [ItemTotal] {
        var order: [String] = []
        var totals: [String: (sample: ActivitySession, seconds: Int)] = [:]
        for slice in slices {
            if let known = totals[slice.session.itemId] {
                totals[slice.session.itemId] = (known.sample, known.seconds + slice.seconds)
            } else {
                order.append(slice.session.itemId)
                totals[slice.session.itemId] = (slice.session, slice.seconds)
            }
        }
        // Equal totals keep the order they were met in, as Kotlin's stable sort does.
        return order.enumerated().map { (index: $0.offset, total: ItemTotal(itemID: $0.element, sample: totals[$0.element]!.sample, seconds: totals[$0.element]!.seconds)) }
            .sorted { $0.total.seconds != $1.total.seconds ? $0.total.seconds > $1.total.seconds : $0.index < $1.index }
            .map(\.total)
    }

    /// The header's comparison: percent change from the previous period, or nil when that was empty.
    static func comparison(total: Int, previous: Int) -> Int? {
        previous > 0 ? (total - previous) * 100 / previous : nil
    }

    /// The line under the period total.
    static func headerLine(total: Int, previous: Int, sliceCount: Int, period: ActivityPeriod) -> String {
        if let change = comparison(total: total, previous: previous) {
            return "\(change >= 0 ? "+" : "")\(change)% from the previous \(period.rawValue.lowercased())"
        }
        if total == 0 { return "Add time or open something from your shelf" }
        return "\(sliceCount) tracked \(sliceCount == 1 ? "session" : "sessions")"
    }

    // MARK: One item

    /// Days in a row with a session of a minute or more, counted back from today, or from yesterday
    /// when today has none. Only the day a session started on counts.
    static func streak(_ sessions: [ActivitySession], today: Date, calendar: Calendar) -> Int {
        let days = Set(sessions.filter { !$0.isDeleted && $0.activeSeconds >= 60 }.map { calendar.startOfDay(for: $0.startedAt) })
        var cursor = calendar.startOfDay(for: today)
        if !days.contains(cursor) { cursor = add(.day, -1, to: cursor, calendar) }
        var streak = 0
        while days.contains(cursor) {
            streak += 1
            cursor = add(.day, -1, to: cursor, calendar)
        }
        return streak
    }

    /// Eight Monday weeks, from seven weeks ago to this one.
    static func weeklyTrend(_ sessions: [ActivitySession], today: Date, calendar: Calendar) -> [Int] {
        (0..<8).map { index in
            let anchor = add(.day, -7 * (7 - index), to: calendar.startOfDay(for: today), calendar)
            return total(sessions, in: range(.week, anchor: anchor, calendar: calendar))
        }
    }

    /// Four rows (night, morning, afternoon, evening) by seven columns (Monday first). A session's
    /// whole time goes to the cell it started in.
    static func heatMap(_ sessions: [ActivitySession], calendar: Calendar) -> [[Int]] {
        var values = Array(repeating: Array(repeating: 0, count: 7), count: 4)
        for session in sessions {
            let row = min(max(calendar.component(.hour, from: session.startedAt) / 6, 0), 3)
            let column = (calendar.component(.weekday, from: session.startedAt) + 5) % 7
            values[row][column] += session.activeSeconds
        }
        return values
    }

    static let heatMapRows = ["Night", "Morning", "Afternoon", "Evening"]

    /// A heat map cell's opacity over the primary colour.
    static func heatAlpha(seconds: Int, maximum: Int) -> Double {
        seconds == 0 ? 0.08 : min(max(0.22 + 0.68 * Double(seconds) / Double(max(maximum, 1)), 0.22), 0.9)
    }

    /// A bar's height: its share of the tallest, at least 3 points when it has any time.
    static func barHeight(seconds: Int, maximum: Int, full: Double) -> Double {
        max(full * Double(seconds) / Double(max(maximum, 1)), seconds > 0 ? 3 : 0)
    }

    // MARK: Text

    /// "1h 05m", "12m" or "<1m" (`formatActivityDuration`).
    static func duration(_ seconds: Int) -> String {
        let safe = max(seconds, 0)
        let hours = safe / 3600, minutes = (safe % 3600) / 60
        if hours > 0 { return "\(hours)h \(minutes < 10 ? "0" : "")\(minutes)m" }
        return minutes > 0 ? "\(minutes)m" : "<1m"
    }

    /// The live timer's text: as `duration`, but "0m" in the first minute (`formatDuration`).
    static func timerDuration(_ seconds: Int) -> String {
        let hours = seconds / 3600, minutes = (seconds % 3600) / 60
        return hours > 0 ? "\(hours)h \(minutes < 10 ? "0" : "")\(minutes)m" : "\(minutes)m"
    }

    /// "Automatic", "Manual" or "Timer": the wire string with its first letter in upper case.
    static func sourceLabel(_ source: String) -> String { source.prefix(1).uppercased() + source.dropFirst() }

    /// What to call the device a session came from. Android writes a bare UUID.
    static func deviceLabel(_ deviceID: String) -> String {
        if deviceID.hasPrefix("mac-") { return "Mac" }
        if deviceID.hasPrefix("ipad-") { return "iPad" }
        if deviceID.hasPrefix("iphone-") || deviceID.hasPrefix("ios-") { return "iPhone" }
        return "Phone"
    }
}
