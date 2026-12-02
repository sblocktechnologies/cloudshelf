import Foundation
import Testing
@testable import CloudShelf

/// Android's `ActivityAnalyticsTest` cases, and the rest of the rules both apps share with it.
struct ActivityRulesTests {
    private let calendar = ActivityRules.calendar(zone: TimeZone(identifier: "UTC")!, locale: Locale(identifier: "en_US"))

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func session(_ start: Date, _ end: Date, _ seconds: Int, kind: ActivityKind = .read, item: String = "item",
                         deleted: Bool = false) -> ActivitySession {
        ActivitySession(id: "session-\(item)-\(ActivityRules.millis(start))", itemId: item, itemTitle: "Title", itemCoverUrl: nil, kind: kind,
                        startedAt: start, endedAt: end, timezoneOffsetMinutes: 0, activeSeconds: seconds, source: "manual",
                        deviceId: "device", note: "", revision: 1, deletedAt: deleted ? end : nil)
    }

    // MARK: ActivityAnalyticsTest.kt

    @Test func weekStartsMondayAndEndsExclusively() {
        let range = ActivityRules.range(.week, anchor: date(2026, 9, 17), calendar: calendar)
        #expect(range.start == date(2026, 9, 14))
        #expect(range.endExclusive == date(2026, 9, 21))
        // Whatever the locale's own first day.
        let american = ActivityRules.calendar(zone: TimeZone(identifier: "UTC")!, locale: Locale(identifier: "en_US"))
        #expect(ActivityRules.range(.week, anchor: date(2026, 9, 20), calendar: american).start == date(2026, 9, 14))
        #expect(ActivityRules.range(.week, anchor: date(2026, 9, 21), calendar: american).start == date(2026, 9, 21))
    }

    @Test func sessionAcrossMidnightIsSplitProportionally() {
        let start = date(2026, 9, 19, 23, 30)
        let crossing = session(start, start.addingTimeInterval(3600), 3600)
        let friday = ActivityRules.slices([crossing], in: ActivityRules.range(.day, anchor: date(2026, 9, 19), calendar: calendar))
        let saturday = ActivityRules.slices([crossing], in: ActivityRules.range(.day, anchor: date(2026, 9, 20), calendar: calendar))
        #expect(friday.map(\.seconds) == [1800])
        #expect(saturday.map(\.seconds) == [1800])
    }

    @Test func streakUsesTodayOrMostRecentYesterday() {
        let today = date(2026, 9, 20)
        func at(_ daysAgo: Int) -> ActivitySession {
            let start = date(2026, 9, 20 - daysAgo, 20)
            return session(start, start.addingTimeInterval(60), 60)
        }
        #expect(ActivityRules.streak([at(0), at(1), at(2)], today: today, calendar: calendar) == 3)
        #expect(ActivityRules.streak([at(1), at(2)], today: today, calendar: calendar) == 2)
        #expect(ActivityRules.streak([at(2)], today: today, calendar: calendar) == 0)
        #expect(ActivityRules.streak([], today: today, calendar: calendar) == 0)
    }

    // MARK: Ranges and labels

    @Test func rangesAndLabelsFollowAndroid() {
        let anchor = date(2026, 9, 17)
        let day = ActivityRules.range(.day, anchor: anchor, calendar: calendar)
        #expect(day.start == date(2026, 9, 17) && day.endExclusive == date(2026, 9, 18))
        #expect(day.label == "Thu, Sep 17")
        #expect(ActivityRules.range(.week, anchor: anchor, calendar: calendar).label == "Sep 14 to Sep 20")
        let month = ActivityRules.range(.month, anchor: anchor, calendar: calendar)
        #expect(month.start == date(2026, 9, 1) && month.endExclusive == date(2026, 10, 1))
        #expect(month.label == "September 2026")
        let year = ActivityRules.range(.year, anchor: anchor, calendar: calendar)
        #expect(year.start == date(2026, 1, 1) && year.endExclusive == date(2027, 1, 1))
        #expect(year.label == "2026")
    }

    @Test func shiftingMovesByWholePeriodsAndStopsAYearAhead() {
        #expect(ActivityRules.shiftAnchor(.day, anchor: date(2026, 9, 17), by: -1, calendar: calendar) == date(2026, 9, 16))
        #expect(ActivityRules.shiftAnchor(.week, anchor: date(2026, 9, 17), by: 1, calendar: calendar) == date(2026, 9, 24))
        // A month step keeps the day where the month has it.
        #expect(ActivityRules.shiftAnchor(.month, anchor: date(2026, 1, 31), by: 1, calendar: calendar) == date(2026, 2, 28))
        #expect(ActivityRules.shiftAnchor(.year, anchor: date(2024, 2, 29), by: 1, calendar: calendar) == date(2025, 2, 28))
        let today = date(2026, 9, 17)
        #expect(ActivityRules.canShiftForward(.year, anchor: today, today: today, calendar: calendar))
        #expect(!ActivityRules.canShiftForward(.year, anchor: date(2027, 9, 17), today: today, calendar: calendar))
        #expect(ActivityRules.canShiftForward(.day, anchor: date(2027, 9, 16), today: today, calendar: calendar))
        #expect(!ActivityRules.canShiftForward(.day, anchor: date(2027, 9, 17), today: today, calendar: calendar))
    }

    // MARK: Slices

    @Test func sliceRoundsDownButNeverBelowOneSecondOrAboveTheSession() {
        // 100 active seconds over three hours, one third in the range: 33, not 33.3.
        let start = date(2026, 9, 19, 23)
        let long = session(start, start.addingTimeInterval(3 * 3600), 100)
        let friday = ActivityRules.range(.day, anchor: date(2026, 9, 19), calendar: calendar)
        let saturday = ActivityRules.range(.day, anchor: date(2026, 9, 20), calendar: calendar)
        #expect(ActivityRules.slices([long], in: friday).map(\.seconds) == [33])
        #expect(ActivityRules.slices([long], in: saturday).map(\.seconds) == [66])
        // A sliver still counts one second.
        let sliver = session(date(2026, 9, 19, 23, 59), date(2026, 9, 21), 60)
        #expect(ActivityRules.slices([sliver], in: friday).map(\.seconds) == [1])
        // More active time than wall time cannot give more than the session has.
        let dense = session(date(2026, 9, 19, 10), date(2026, 9, 19, 10, 1), 120)
        #expect(ActivityRules.slices([dense], in: friday).map(\.seconds) == [120])
        // Deleted sessions and ones outside the range give nothing. The end is exclusive.
        #expect(ActivityRules.slices([session(date(2026, 9, 19, 10), date(2026, 9, 19, 11), 600, deleted: true)], in: friday).isEmpty)
        #expect(ActivityRules.slices([session(date(2026, 9, 20), date(2026, 9, 20, 1), 600)], in: friday).isEmpty)
    }

    // MARK: Buckets

    @Test func dayHasSixFourHourBars() {
        let sessions = [session(date(2026, 9, 17, 3), date(2026, 9, 17, 5), 7200), session(date(2026, 9, 17, 13), date(2026, 9, 17, 13, 30), 1800, kind: .listen)]
        let buckets = ActivityRules.buckets(sessions, period: .day, anchor: date(2026, 9, 17), calendar: calendar)
        #expect(buckets.map(\.label) == ["12am", "4am", "8am", "12pm", "4pm", "8pm"])
        #expect(buckets.map(\.seconds) == [3600, 3600, 0, 1800, 0, 0])
        #expect(buckets[3].byKind == [.listen: 1800])
        // Every bar of a day carries that day, so a tap on any of them filters to it.
        #expect(Set(buckets.map(\.date)) == [date(2026, 9, 17)])
    }

    @Test func weekMonthAndYearBars() {
        let sessions = [session(date(2026, 9, 16, 9), date(2026, 9, 16, 10), 3600), session(date(2026, 9, 16, 12), date(2026, 9, 16, 12, 30), 1800, kind: .play)]
        let week = ActivityRules.buckets(sessions, period: .week, anchor: date(2026, 9, 17), calendar: calendar)
        #expect(week.map(\.label) == ["M", "T", "W", "T", "F", "S", "S"])
        #expect(week.map(\.seconds) == [0, 0, 5400, 0, 0, 0, 0])
        #expect(week[2].byKind == [.read: 3600, .play: 1800])
        #expect(week[2].date == date(2026, 9, 16))
        let month = ActivityRules.buckets(sessions, period: .month, anchor: date(2026, 9, 17), calendar: calendar)
        #expect(month.count == 30)
        #expect(month.enumerated().filter { !$0.element.label.isEmpty }.map(\.element.label) == ["1", "6", "11", "16", "21", "26"])
        #expect(month[15].seconds == 5400)
        #expect(ActivityRules.buckets([], period: .month, anchor: date(2026, 2, 10), calendar: calendar).count == 28)
        let year = ActivityRules.buckets(sessions, period: .year, anchor: date(2026, 9, 17), calendar: calendar)
        #expect(year.map(\.label) == ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"])
        #expect(year[8].seconds == 5400)
        // A year's bar carries the first of its month.
        #expect(year[8].date == date(2026, 9, 1))
    }

    // MARK: Totals

    @Test func topItemsSortByTimeAndKeepFirstMetOrderOnATie() {
        let range = ActivityRules.range(.week, anchor: date(2026, 9, 17), calendar: calendar)
        let sessions = [
            session(date(2026, 9, 17, 9), date(2026, 9, 17, 10), 600, item: "a"),
            session(date(2026, 9, 16, 9), date(2026, 9, 16, 10), 1200, item: "b"),
            session(date(2026, 9, 15, 9), date(2026, 9, 15, 10), 600, item: "a"),
            session(date(2026, 9, 14, 9), date(2026, 9, 14, 10), 1200, item: "c"),
        ]
        let top = ActivityRules.topItems(ActivityRules.slices(sessions, in: range))
        #expect(top.map(\.itemID) == ["a", "b", "c"])
        #expect(top.map(\.seconds) == [1200, 1200, 1200])
        #expect(top[0].sample.startedAt == date(2026, 9, 17, 9))
    }

    @Test func headerLineComparesWithThePreviousPeriod() {
        #expect(ActivityRules.headerLine(total: 150, previous: 100, sliceCount: 2, period: .week) == "+50% from the previous week")
        #expect(ActivityRules.headerLine(total: 50, previous: 120, sliceCount: 2, period: .month) == "-58% from the previous month")
        #expect(ActivityRules.headerLine(total: 100, previous: 100, sliceCount: 2, period: .day) == "+0% from the previous day")
        #expect(ActivityRules.headerLine(total: 0, previous: 0, sliceCount: 0, period: .week) == "Add time or open something from your shelf")
        #expect(ActivityRules.headerLine(total: 60, previous: 0, sliceCount: 1, period: .week) == "1 tracked session")
        #expect(ActivityRules.headerLine(total: 60, previous: 0, sliceCount: 3, period: .year) == "3 tracked sessions")
    }

    @Test func trendCoversEightMondayWeeksEndingNow() {
        let today = date(2026, 9, 17)
        let sessions = [session(date(2026, 9, 14, 9), date(2026, 9, 14, 10), 3600), session(date(2026, 7, 27, 9), date(2026, 7, 27, 10), 1800),
                        session(date(2026, 7, 26, 9), date(2026, 7, 26, 10), 900)]
        #expect(ActivityRules.weeklyTrend(sessions, today: today, calendar: calendar) == [1800, 0, 0, 0, 0, 0, 0, 3600])
    }

    @Test func heatMapPutsAWholeSessionInTheCellItStartedIn() {
        // Thursday 23:30 for an hour: all of it is Thursday evening.
        let values = ActivityRules.heatMap([session(date(2026, 9, 17, 23, 30), date(2026, 9, 18, 0, 30), 3600),
                                            session(date(2026, 9, 14, 5, 59), date(2026, 9, 14, 7), 600),
                                            session(date(2026, 9, 20, 12), date(2026, 9, 20, 13), 900)], calendar: calendar)
        #expect(values[3][3] == 3600)
        #expect(values[0][0] == 600)
        #expect(values[2][6] == 900)
        #expect(values.flatMap { $0 }.reduce(0, +) == 5100)
        #expect(ActivityRules.heatAlpha(seconds: 0, maximum: 3600) == 0.08)
        #expect(abs(ActivityRules.heatAlpha(seconds: 3600, maximum: 3600) - 0.9) < 0.0001)
        #expect(abs(ActivityRules.heatAlpha(seconds: 1, maximum: 3600) - 0.22) < 0.001)
    }

    @Test func barHeightsKeepThreePointsForAnyTime() {
        #expect(ActivityRules.barHeight(seconds: 0, maximum: 100, full: 112) == 0)
        #expect(ActivityRules.barHeight(seconds: 1, maximum: 1000, full: 112) == 3)
        #expect(ActivityRules.barHeight(seconds: 500, maximum: 1000, full: 112) == 56)
    }

    // MARK: Text

    @Test func durationsPadMinutesUnderAnHourMark() {
        #expect(ActivityRules.duration(3900) == "1h 05m")
        #expect(ActivityRules.duration(3600) == "1h 00m")
        #expect(ActivityRules.duration(36_000 + 59 * 60) == "10h 59m")
        #expect(ActivityRules.duration(720) == "12m")
        #expect(ActivityRules.duration(59) == "<1m")
        #expect(ActivityRules.duration(-5) == "<1m")
        // The live timer shows 0m in its first minute.
        #expect(ActivityRules.timerDuration(59) == "0m")
        #expect(ActivityRules.timerDuration(60) == "1m")
        #expect(ActivityRules.timerDuration(3900) == "1h 05m")
    }

    @Test func sourceAndDeviceLabels() {
        #expect(ActivityRules.sourceLabel("automatic") == "Automatic")
        #expect(ActivityRules.sourceLabel("manual") == "Manual")
        #expect(ActivityRules.sourceLabel("timer") == "Timer")
        #expect(ActivitySource.fromWire("timer") == .timer)
        #expect(ActivitySource.fromWire("other") == .manual)
        #expect(ActivityRules.deviceLabel("mac-1") == "Mac")
        #expect(ActivityRules.deviceLabel("iphone-1") == "iPhone")
        #expect(ActivityRules.deviceLabel("ipad-1") == "iPad")
        #expect(ActivityRules.deviceLabel("0b0e6a53-6f0a-4a43-9d35-3a8a3f0f6c11") == "Phone")
    }

    @Test func twelveHourTimeWhateverTheDeviceSetting() {
        #expect(ActivityRules.format(date(2026, 9, 17, 15, 5), "h:mm a", calendar: calendar) == "3:05 PM")
        #expect(ActivityRules.format(date(2026, 9, 17, 0, 0), "h:mm a", calendar: calendar) == "12:00 AM")
    }

    // MARK: Limits

    @Test func limitsMatchAndroid() {
        let start = date(2026, 9, 17, 10)
        func allows(_ span: TimeInterval, _ active: Int, note: String = "", checkSpan: Bool = true) -> Bool {
            ActivityLimits.allows(start: start, end: start.addingTimeInterval(span), activeSeconds: active, note: note, checkSpan: checkSpan)
        }
        #expect(allows(3600, 3600))
        #expect(!allows(3600, 59))
        #expect(allows(3600, 60))
        #expect(!allows(0, 60))
        #expect(!allows(-60, 60))
        // Active time may pass the wall span by a minute, no more.
        #expect(allows(3600, 3660))
        #expect(!allows(3600, 3661))
        #expect(allows(90_000, 86_400))
        #expect(!allows(90_000, 86_401))
        // Seven days of wall time for a new session. An edit has no such check.
        #expect(allows(7 * 86_400, 3600))
        #expect(!allows(7 * 86_400 + 1, 3600))
        #expect(allows(7 * 86_400 + 1, 3600, checkSpan: false))
        #expect(allows(3600, 3600, note: String(repeating: "n", count: 1000)))
        #expect(!allows(3600, 3600, note: String(repeating: "n", count: 1001)))
    }

    // MARK: The ten-minute window

    @Test func windowCountsTenMinutesPastTheLastTouch() {
        let start = date(2026, 9, 17, 10)
        var use = ActiveUseWindow()
        use.start(at: start)
        // No touch at all: an hour open counts ten minutes.
        #expect(use.stop(at: start.addingTimeInterval(3600))?.activeSeconds == 600)
        #expect(use.stop(at: start.addingTimeInterval(3601)) == nil)
    }

    @Test func windowExtendsOnATouchAndSkipsTheIdleGap() {
        let start = date(2026, 9, 17, 10)
        var use = ActiveUseWindow()
        use.touch(at: start) // Not running: ignored.
        use.start(at: start)
        use.start(at: start.addingTimeInterval(5)) // Already running: ignored.
        use.touch(at: start.addingTimeInterval(300)) // Extends to 15:00.
        use.touch(at: start.addingTimeInterval(900)) // Exactly on the deadline still extends, to 25:00.
        use.touch(at: start.addingTimeInterval(2400)) // 40:00, after the window closed: 25 minutes banked, 15 idle.
        let ended = use.stop(at: start.addingTimeInterval(2520)) // Two more minutes.
        #expect(ended?.start == start)
        #expect(ended?.activeSeconds == 1500 + 120)
    }

    @Test func windowDropsThePartOfASecond() {
        let start = date(2026, 9, 17, 10)
        var use = ActiveUseWindow()
        use.start(at: start)
        #expect(use.stop(at: start.addingTimeInterval(59.9))?.activeSeconds == 59)
    }
}

/// The store's queue and Android's conflict rule, against a stubbed server.
@MainActor
struct ActivityStoreTests {
    private func file() -> URL { stateStoreTempFolder().appendingPathComponent("activity.json") }

    private func item(_ id: String = "book-1") throws -> MediaItem {
        try JSONDecoder().decode(MediaItem.self, from: Data(#"{"id":"\#(id)","libraryId":"l","type":"book","title":"A Book","files":[]}"#.utf8))
    }

    private func makeStore(_ file: URL, _ server: StateStubServer) -> ActivityStore {
        let client = server.client
        let store = ActivityStore(fileURL: file, client: { client })
        store.retryDelay = .seconds(3600)
        return store
    }

    /// Answers a PUT as the server does: the row with the next revision and the server's times.
    private nonisolated static func accept(_ request: StateStubServer.Request) -> StateStubServer.Response {
        var saved = request.json
        saved["revision"] = (saved["revision"] as? Int ?? 0) + 1
        saved["createdAt"] = "2026-09-19T00:00:00Z"
        saved["updatedAt"] = "2026-09-19T00:00:00Z"
        return .init(body: try! JSONSerialization.data(withJSONObject: ["data": saved]))
    }

    private let start = Date(timeIntervalSince1970: 1_790_000_000)

    @Test func manualSessionIsStoredFirstAndSentWithAndroidsFields() async throws {
        let server = StateStubServer()
        let path = file()
        let store = makeStore(path, server)
        let added = try #require(store.add(item: try item(), start: start, end: start.addingTimeInterval(3600), activeSeconds: 3600, note: "  read a lot  "))
        await store.sync()
        #expect(store.visible.map(\.id) == [added.id])
        #expect(store.pending == [added.id])
        #expect(added.source == "manual" && added.kind == .read && added.note == "read a lot" && added.revision == 0)
        #expect(added.id.count == 36 && added.id == added.id.lowercased())

        // A new launch still has the session and sends it.
        let relaunched = makeStore(path, server)
        #expect(relaunched.pending == [added.id])
        let rows = LockedRows()
        server.respond { request in
            if request.method == "PUT" {
                let response = Self.accept(request)
                rows.set(try JSONSerialization.jsonObject(with: response.body) as? [String: Any])
                return response
            }
            return .init(body: try JSONSerialization.data(withJSONObject: ["data": [rows.value?["data"]].compactMap { $0 }]))
        }
        await relaunched.sync()
        #expect(relaunched.pending.isEmpty)
        #expect(relaunched.visible.first?.revision == 1)
        let sent = try #require(server.requests.last { $0.method == "PUT" })
        #expect(sent.path == "/api/v1/activity/sessions/\(added.id)")
        #expect(sent.json["source"] as? String == "manual")
        #expect(sent.json["activeSeconds"] as? Int == 3600)
        #expect(sent.json["revision"] as? Int == 0)
        #expect(sent.json["itemTitle"] as? String == "A Book")
        #expect(sent.json["deletedAt"] == nil)
        #expect((sent.json["deviceId"] as? String)?.isEmpty == false)
    }

    @Test func limitsRefuseASessionBeforeItIsStored() throws {
        let store = makeStore(file(), StateStubServer())
        let book = try item()
        #expect(store.add(item: book, start: start, end: start.addingTimeInterval(3600), activeSeconds: 59) == nil)
        #expect(store.add(item: book, start: start, end: start.addingTimeInterval(8 * 86_400), activeSeconds: 3600) == nil)
        #expect(store.add(item: book, start: start, end: start.addingTimeInterval(3600), activeSeconds: 3600, note: String(repeating: "n", count: 1001)) == nil)
        #expect(store.sessions.isEmpty && store.pending.isEmpty)
    }

    @Test func conflictKeepsTheLocalChangeQueuedAndStopsThePass() async throws {
        // Android's rule: a 409 is not resolved. The row stays as it is here and is tried again.
        let server = StateStubServer { request in
            request.method == "PUT" ? .status(409, error: "activity session revision is stale") : .data("[]")
        }
        let store = makeStore(file(), server)
        let added = try #require(store.add(item: try item(), start: start, end: start.addingTimeInterval(3600), activeSeconds: 3600))
        await store.sync()
        #expect(store.pending == [added.id])
        #expect(store.visible.map(\.id) == [added.id])
        // The pass stopped at the refusal: the server's list was not fetched, so it cannot replace anything.
        #expect(!server.lines.contains("GET /api/v1/activity/sessions"))
        let puts = server.requests.filter { $0.method == "PUT" }.count
        await store.sync()
        #expect(server.requests.filter { $0.method == "PUT" }.count == puts + 1)
        #expect(store.pending == [added.id])

        // The same for a refused row (400).
        server.respond { request in request.method == "PUT" ? .status(400, error: "activity duration is invalid") : .data("[]") }
        await store.sync()
        #expect(store.pending == [added.id] && store.visible.count == 1)
    }

    @Test func aRowBehindAConflictWaitsItsTurn() async throws {
        let server = StateStubServer { request in
            request.method == "PUT" ? .status(409, error: "activity session revision is stale") : .data("[]")
        }
        let store = makeStore(file(), server)
        let first = try #require(store.add(item: try item("a"), start: start, end: start.addingTimeInterval(3600), activeSeconds: 3600))
        let second = try #require(store.add(item: try item("b"), start: start, end: start.addingTimeInterval(3600), activeSeconds: 3600))
        await store.sync()
        // Oldest change first, and nothing after the one that failed.
        #expect(store.pending == [first.id, second.id])
        #expect(server.requests.allSatisfy { $0.path.hasSuffix(first.id) })
    }

    @Test func editKeepsIdentityAndDeleteLeavesATombstone() async throws {
        let server = StateStubServer { request in request.method == "PUT" ? Self.accept(request) : .status(500) }
        let store = makeStore(file(), server)
        let added = try #require(store.add(item: try item(), start: start, end: start.addingTimeInterval(3600), activeSeconds: 3600))
        await store.sync()
        // The list could not be fetched, but the accepted row is clean and on revision 1.
        #expect(store.pending.isEmpty && store.sessions.first?.revision == 1)

        // The screen's copy is older than the stored row: the edit still goes out on the stored revision.
        #expect(store.update(added, start: start.addingTimeInterval(600), end: start.addingTimeInterval(2400), activeSeconds: 1800, note: " less "))
        await store.sync()
        let edit = try #require(server.requests.last { $0.method == "PUT" })
        #expect(edit.json["revision"] as? Int == 1)
        #expect(edit.json["activeSeconds"] as? Int == 1800)
        #expect(edit.json["note"] as? String == "less")
        #expect(edit.json["id"] as? String == added.id && edit.json["source"] as? String == "manual")
        #expect(edit.json["deviceId"] as? String == added.deviceId)
        #expect(!store.update(added, start: start, end: start.addingTimeInterval(3600), activeSeconds: 30, note: ""))

        store.delete(added)
        #expect(store.visible.isEmpty)
        #expect(store.sessions.count == 1 && store.sessions[0].isDeleted)
        await store.sync()
        let tombstone = try #require(server.requests.last { $0.method == "PUT" })
        #expect(tombstone.json["deletedAt"] as? String != nil)
        #expect(tombstone.json["revision"] as? Int == 2)
    }

    @Test func serverListReplacesCleanRowsAndKeepsQueuedOnes() async throws {
        let remote = #"[{"id":"remote-session-0001","itemId":"x","itemTitle":"Elsewhere","kind":"play","startedAt":"2026-09-19T23:30:00Z","endedAt":"2026-09-20T00:30:00Z","timezoneOffsetMinutes":0,"activeSeconds":3600,"source":"timer","deviceId":"d","createdAt":"2026-09-20T00:30:00Z","updatedAt":"2026-09-20T00:30:00Z","revision":3}]"#
        let server = StateStubServer { request in request.method == "PUT" ? Self.accept(request) : .data(remote) }
        let path = file()
        let store = makeStore(path, server)
        let added = try #require(store.add(item: try item(), start: start, end: start.addingTimeInterval(3600), activeSeconds: 3600))
        await store.sync()
        // The server's list did not have the new row, so it goes: the list is the truth for clean rows.
        #expect(store.sessions.map(\.id) == ["remote-session-0001"])
        #expect(store.sessions[0].source == "timer" && store.sessions[0].kind == .play)

        // Offline, a queued row survives a pass and a relaunch.
        server.goOffline()
        let offline = try #require(store.add(item: try item(), start: start, end: start.addingTimeInterval(600), activeSeconds: 600))
        await store.sync()
        #expect(Set(store.sessions.map(\.id)) == ["remote-session-0001", offline.id])
        #expect(makeStore(path, server).pending == [offline.id])
        _ = added
    }
}

/// A box a stub server's handler can write from any thread.
nonisolated final class LockedRows: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String: Any]?

    var value: [String: Any]? { lock.withLock { stored } }
    func set(_ value: [String: Any]?) { lock.withLock { stored = value } }
}
