import Foundation
import Testing
@testable import CloudShelf

/// The live timer's rules (`ActivityTimerService.kt`), with a clock the test moves.
@MainActor
struct ActivityTimerTests {
    /// A timer over its own defaults, a clock and a list of what it recorded.
    @MainActor
    final class Rig {
        let defaults: UserDefaults
        var clock = Date(timeIntervalSince1970: 1_790_000_000)
        var boot: Date? = Date(timeIntervalSince1970: 1_789_000_000)
        var recorded: [(item: String, kind: ActivityKind, start: Date, end: Date, seconds: Int)] = []

        init() {
            let suite = "activity-timer-tests-\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: suite)!
            defaults.removePersistentDomain(forName: suite)
        }

        /// A timer as a new launch would make it.
        func timer() -> ActivityTimer {
            let timer = ActivityTimer(defaults: defaults, now: { [unowned self] in self.clock }, bootTime: { [unowned self] in self.boot }, observesApp: false)
            timer.record = { [unowned self] item, kind, start, end, seconds in self.recorded.append((item, kind, start, end, seconds)) }
            return timer
        }

        func advance(_ seconds: TimeInterval) { clock = clock.addingTimeInterval(seconds) }
    }

    @Test func stopRecordsTheElapsedTimeFromTheStart() {
        let rig = Rig()
        let timer = rig.timer()
        let started = rig.clock
        timer.start(itemID: "game", title: "A Game", kind: .play, endsOnReturn: false)
        #expect(timer.state?.elapsedSeconds == 0 && timer.state?.paused == false)
        rig.advance(125)
        timer.tick()
        #expect(timer.state?.elapsedSeconds == 125)
        timer.stop()
        #expect(timer.state == nil)
        #expect(rig.recorded.count == 1)
        #expect(rig.recorded[0].item == "game" && rig.recorded[0].kind == .play && rig.recorded[0].seconds == 125)
        #expect(rig.recorded[0].start == started && rig.recorded[0].end == rig.clock)
        #expect(!rig.defaults.bool(forKey: ActivityTimer.Key.active))
    }

    @Test func underAMinuteRecordsNothing() {
        let rig = Rig()
        let timer = rig.timer()
        timer.start(itemID: "game", title: "A Game", kind: .play, endsOnReturn: false)
        rig.advance(59)
        timer.stop()
        #expect(rig.recorded.isEmpty && timer.state == nil)
        // Sixty seconds is enough.
        timer.start(itemID: "game", title: "A Game", kind: .play, endsOnReturn: false)
        rig.advance(60)
        timer.stop()
        #expect(rig.recorded.map(\.seconds) == [60])
    }

    @Test func pausedTimeIsNotCounted() {
        let rig = Rig()
        let timer = rig.timer()
        timer.start(itemID: "book", title: "A Book", kind: .read, endsOnReturn: false)
        rig.advance(90)
        timer.pause()
        #expect(timer.state?.paused == true && timer.state?.elapsedSeconds == 90)
        timer.pause() // Already paused.
        rig.advance(600)
        timer.tick()
        #expect(timer.state?.elapsedSeconds == 90)
        timer.resume()
        timer.resume() // Already running.
        rig.advance(30)
        timer.stop()
        #expect(rig.recorded.map(\.seconds) == [120])
        // The session still spans the wall time from start to stop.
        #expect(rig.recorded[0].end.timeIntervalSince(rig.recorded[0].start) == 720)
    }

    @Test func aSecondStartIsIgnoredAndABlankOneToo() {
        let rig = Rig()
        let timer = rig.timer()
        timer.start(itemID: "", title: "Nothing", kind: .read, endsOnReturn: false)
        timer.start(itemID: "x", title: "  ", kind: .read, endsOnReturn: false)
        #expect(timer.state == nil)
        timer.start(itemID: "first", title: "First", kind: .read, endsOnReturn: false)
        rig.advance(10)
        timer.start(itemID: "second", title: "Second", kind: .play, endsOnReturn: true)
        #expect(timer.state?.itemID == "first" && timer.state?.endsOnReturn == false)
        // Another launch with a saved timer does not start a new one either: the saved one comes back.
        let relaunched = rig.timer()
        relaunched.start(itemID: "third", title: "Third", kind: .watch, endsOnReturn: false)
        #expect(relaunched.state?.itemID == "first")
    }

    @Test func stopsItselfAtTwentyFourHours() {
        let rig = Rig()
        let timer = rig.timer()
        timer.start(itemID: "book", title: "A Book", kind: .read, endsOnReturn: false)
        rig.advance(86_399)
        timer.tick()
        #expect(timer.state?.elapsedSeconds == 86_399)
        rig.advance(500)
        timer.tick()
        #expect(timer.state == nil)
        #expect(rig.recorded.map(\.seconds) == [86_400])
    }

    @Test func savesAndroidsFieldsAndComesBackCountingTheTimeAway() {
        let rig = Rig()
        let timer = rig.timer()
        let started = rig.clock
        timer.start(itemID: "book", title: "A Book", kind: .create, endsOnReturn: false)
        #expect(rig.defaults.bool(forKey: "activity_timer.active"))
        #expect(rig.defaults.string(forKey: "activity_timer.item") == "book")
        #expect(rig.defaults.string(forKey: "activity_timer.title") == "A Book")
        #expect(rig.defaults.string(forKey: "activity_timer.kind") == "create")
        #expect(rig.defaults.object(forKey: "activity_timer.started") as? Int64 == ActivityRules.millis(started))
        #expect(rig.defaults.object(forKey: "activity_timer.segment") as? Int64 == ActivityRules.millis(started))
        #expect(rig.defaults.integer(forKey: "activity_timer.elapsed") == 0)
        #expect(!rig.defaults.bool(forKey: "activity_timer.paused"))

        // The app is ended and opened forty minutes later: the running timer counted on.
        rig.advance(2400)
        let relaunched = rig.timer()
        relaunched.restore()
        #expect(relaunched.state?.elapsedSeconds == 2400 && relaunched.state?.paused == false)
        #expect(relaunched.state?.startedAt == started && relaunched.state?.kind == .create)

        // A paused timer comes back paused with its banked time.
        relaunched.pause()
        rig.advance(900)
        let again = rig.timer()
        again.restore()
        #expect(again.state?.elapsedSeconds == 2400 && again.state?.paused == true)
        again.stop()
        #expect(rig.recorded.map(\.seconds) == [2400])
        #expect(rig.timer().state == nil)
        let empty = rig.timer()
        empty.restore()
        #expect(empty.state == nil)
    }

    @Test func savesEveryFifteenSecondsWhileRunning() {
        let rig = Rig()
        let timer = rig.timer()
        timer.start(itemID: "book", title: "A Book", kind: .read, endsOnReturn: false)
        for _ in 0..<14 {
            rig.advance(1)
            timer.tick()
        }
        #expect(rig.defaults.integer(forKey: ActivityTimer.Key.elapsed) == 0)
        rig.advance(1)
        timer.tick()
        #expect(rig.defaults.integer(forKey: ActivityTimer.Key.elapsed) == 15)
    }

    @Test func afterADeviceRestartTheTimerComesBackPaused() {
        let rig = Rig()
        let timer = rig.timer()
        timer.start(itemID: "book", title: "A Book", kind: .read, endsOnReturn: false)
        rig.advance(300)
        timer.enteredBackground() // Saved at five minutes.
        rig.advance(3600)
        rig.boot = rig.clock.addingTimeInterval(-120) // The device started again two minutes ago.
        let relaunched = rig.timer()
        relaunched.restore()
        #expect(relaunched.state?.paused == true && relaunched.state?.elapsedSeconds == 300)
        relaunched.resume()
        rig.advance(60)
        relaunched.stop()
        #expect(rig.recorded.map(\.seconds) == [360])
    }

    @Test func aGameTimerEndsOnTheFirstReturnFromTheBackground() {
        let rig = Rig()
        let timer = rig.timer()
        let started = rig.clock
        timer.start(itemID: "game", title: "A Game", kind: .play, endsOnReturn: true)
        // Coming to the front without having left (the share sheet closing) ends nothing.
        rig.advance(5)
        timer.returnedToForeground()
        #expect(timer.state != nil && rig.recorded.isEmpty)
        timer.enteredBackground()
        rig.advance(1800)
        timer.returnedToForeground()
        #expect(timer.state == nil)
        #expect(rig.recorded.count == 1)
        #expect(rig.recorded[0].seconds == 1805 && rig.recorded[0].kind == .play)
        #expect(rig.recorded[0].start == started && rig.recorded[0].end == rig.clock)
    }

    @Test func aGameTimerEndsAtTheNextLaunchWhenTheAppWasEndedMeanwhile() {
        let rig = Rig()
        let timer = rig.timer()
        timer.start(itemID: "game", title: "A Game", kind: .play, endsOnReturn: true)
        rig.advance(3)
        timer.enteredBackground()
        rig.advance(1200)
        let relaunched = rig.timer()
        relaunched.restore()
        #expect(relaunched.state == nil)
        #expect(rig.recorded.map(\.seconds) == [1203])
        #expect(rig.recorded[0].end == rig.clock)
    }

    @Test func anOrdinaryTimerRunsOnThroughTheBackground() {
        let rig = Rig()
        let timer = rig.timer()
        timer.start(itemID: "book", title: "A Book", kind: .read, endsOnReturn: false)
        timer.enteredBackground()
        rig.advance(600)
        timer.returnedToForeground()
        #expect(timer.state?.elapsedSeconds == 600 && rig.recorded.isEmpty)
    }

    @Test func discardDropsTheTimerWithoutASession() {
        let rig = Rig()
        let timer = rig.timer()
        timer.start(itemID: "game", title: "A Game", kind: .play, endsOnReturn: true)
        rig.advance(600)
        timer.discard()
        #expect(timer.state == nil && rig.recorded.isEmpty)
        #expect(!rig.defaults.bool(forKey: ActivityTimer.Key.active))
        let relaunched = rig.timer()
        relaunched.restore()
        #expect(relaunched.state == nil)
    }

    @Test func aPausedGameTimerRecordsOnlyWhatItCounted() {
        let rig = Rig()
        let timer = rig.timer()
        timer.start(itemID: "game", title: "A Game", kind: .play, endsOnReturn: true)
        rig.advance(120)
        timer.pause()
        timer.enteredBackground()
        rig.advance(900)
        timer.returnedToForeground()
        #expect(rig.recorded.map(\.seconds) == [120])
    }
}

/// The editor's own rules.
struct ActivityDraftTests {
    private let calendar = ActivityRules.calendar(zone: TimeZone(identifier: "UTC")!, locale: Locale(identifier: "en_US"))

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 9, day: day, hour: hour, minute: minute))!
    }

    @Test func aNewSessionIsAnHourEndingNow() {
        let draft = ActivityDraft(now: date(19, 14, 20), calendar: calendar)
        #expect(draft.minutes == 60 && draft.activeSeconds == 3600)
        #expect(draft.end(calendar: calendar) == date(19, 14, 20))
        #expect(draft.start(calendar: calendar) == date(19, 13, 20))
        #expect(draft.dayLabel(today: date(19, 23), calendar: calendar) == "Today")
        #expect(draft.dayLabel(today: date(20, 1), calendar: calendar) == "Sep 19, 2026")
    }

    @Test func theStepperMovesFiveMinutesBetweenOneAndADay() {
        var draft = ActivityDraft(now: date(19, 14), calendar: calendar)
        draft.minutes = 3
        draft.step(-5)
        #expect(draft.minutes == 1)
        draft.step(5)
        #expect(draft.minutes == 6)
        draft.minutes = 1438
        draft.step(5)
        #expect(draft.minutes == 1440)
    }

    @Test func anEditStartsFromTheStartDayAndTheEndTime() {
        // Android's quirk, kept: the start's day is applied to the end, so a session over midnight moves.
        let session = ActivitySession(id: "s", itemId: "i", itemTitle: "T", itemCoverUrl: nil, kind: .read, startedAt: date(19, 23, 30),
                                      endedAt: date(20, 0, 30), timezoneOffsetMinutes: 0, activeSeconds: 3600 + 59, source: "manual",
                                      deviceId: "d", note: "note", revision: 2, deletedAt: nil)
        let draft = ActivityDraft(editing: session, calendar: calendar)
        #expect(draft.minutes == 60 && draft.note == "note")
        #expect(draft.day == date(19, 0) && draft.endMinuteOfDay == 30)
        #expect(draft.end(calendar: calendar) == date(19, 0, 30))
        #expect(draft.start(calendar: calendar) == date(18, 23, 30))
    }

    @Test func thePickerListsThirtyTitlesThatHoldTheText() throws {
        func item(_ index: Int, _ title: String, type: String = "book") throws -> MediaItem {
            try JSONDecoder().decode(MediaItem.self, from: Data(#"{"id":"i\#(index)","libraryId":"l","type":"\#(type)","title":"\#(title)","files":[]}"#.utf8))
        }
        let items = try (0..<40).map { try item($0, "Book \($0)") } + [try item(99, "The Long GAME", type: "game")]
        #expect(ActivityDraft.pickerItems(items, query: " ").count == 30)
        #expect(ActivityDraft.pickerItems(items, query: "game").map(\.id) == ["i99"])
        #expect(ActivityDraft.pickerItems(items, query: "Book 3").count == 11)
        #expect(ActivityDraft.kindName(.game) == "Game" && ActivityDraft.kindName(.notebook) == "Notebook")
    }
}
