import Observation
import UIKit

/// The live timer: Android's `ActivityTimerService` without the service. One timer at a time, for a
/// game handed to another app or for any item from "Start a live timer instead". It counts wall time,
/// so it goes on while the app is suspended or ended, and its strip sits above the bar while it exists.
///
/// iOS has no foreground service. A Live Activity stands in for Android's notification
/// (`Widgets/ActivityTimerLive.swift`), so no notification permission is asked for.
@Observable
final class ActivityTimer {
    static let shared = ActivityTimer()

    /// A timer as the strip shows it. `elapsedSeconds` is counted up to `segmentStartedAt`.
    struct State: Equatable, Sendable {
        var itemID: String
        var title: String
        var kind: ActivityKind
        var startedAt: Date
        var segmentStartedAt: Date
        var elapsedSeconds: Int
        var paused: Bool
        /// A game hand-off: the timer ends by itself when the app comes back from the background.
        var endsOnReturn: Bool
    }

    weak var app: AppModel?
    private(set) var state: State?

    /// Android's preference keys (`activity_timer`), under one prefix in the app's defaults.
    enum Key {
        static let prefix = "activity_timer."
        static let active = prefix + "active"
        static let item = prefix + "item"
        static let title = prefix + "title"
        static let kind = prefix + "kind"
        static let started = prefix + "started"
        static let segment = prefix + "segment"
        static let elapsed = prefix + "elapsed"
        static let paused = prefix + "paused"
        /// Where Android names the emulator package it watches.
        static let endsOnReturn = prefix + "ends_on_return"
        /// Set once the app has been in the background with an `endsOnReturn` timer.
        static let leftApp = prefix + "left_app"
        /// When the device started, as last seen. A different value at launch means a restart.
        static let boot = prefix + "boot"
        static let all = [active, item, title, kind, started, segment, elapsed, paused, endsOnReturn, leftApp, boot]
    }

    static let maximumSeconds = 86_400

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let bootTime: () -> Date?
    /// Stores a finished timer. The app's activity store unless a test replaces it.
    @ObservationIgnored var record: ((_ itemID: String, _ kind: ActivityKind, _ start: Date, _ end: Date, _ seconds: Int) -> Void)?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var leftApp = false
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    /// False in tests: no clock of its own and no app notifications.
    @ObservationIgnored private let live: Bool

    /// `observesApp` is false in tests, which call `tick`, `enteredBackground` and `returnedToForeground` themselves.
    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init,
         bootTime: @escaping () -> Date? = ActivityTimer.systemBootTime, observesApp: Bool = true) {
        self.defaults = defaults
        self.now = now
        self.bootTime = bootTime
        live = observesApp
        if observesApp {
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.enteredBackground() }
            })
            observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.returnedToForeground() }
            })
        }
    }

    /// Called when the shell has its model: the timer records through it, and a saved timer comes back.
    func attach(_ app: AppModel) {
        self.app = app
        restore()
    }

    // MARK: Start, pause, stop

    /// Starts a timer. Ignored while one exists, in memory or saved, and for a blank item or title.
    func start(itemID: String, title: String, kind: ActivityKind, endsOnReturn: Bool) {
        if state != nil || defaults.bool(forKey: Key.active) {
            restore()
            return
        }
        guard !itemID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let time = now()
        leftApp = false
        begin(State(itemID: itemID, title: title, kind: kind, startedAt: time, segmentStartedAt: time,
                    elapsedSeconds: 0, paused: false, endsOnReturn: endsOnReturn))
    }

    /// Banks the whole seconds so far. Paused time is not counted.
    func pause() {
        guard let value = state ?? read(), !value.paused else { return }
        var updated = current(value)
        updated.paused = true
        updated.segmentStartedAt = now()
        state = updated
        persist(updated)
    }

    func resume() {
        guard var value = state ?? read(), value.paused else { return }
        value.paused = false
        value.segmentStartedAt = now()
        state = value
        persist(value)
        startTicker()
    }

    /// Ends the timer. A minute or more is recorded with source `timer`; less leaves nothing.
    func stop() { finish(at: now(), recording: true) }

    /// Drops the timer and records nothing, for a hand-off that never left the app.
    func discard() { finish(at: now(), recording: false) }

    private func finish(at end: Date, recording: Bool) {
        if recording, let value = state ?? read() {
            let ended = current(value, at: end)
            if ended.elapsedSeconds >= 60 {
                let seconds = min(ended.elapsedSeconds, Self.maximumSeconds)
                if let record {
                    record(ended.itemID, ended.kind, ended.startedAt, end, seconds)
                } else {
                    app?.activity.record(itemID: ended.itemID, kind: ended.kind, start: ended.startedAt, end: end,
                                         activeSeconds: seconds, source: .timer)
                }
            }
        }
        for key in Key.all { defaults.removeObject(forKey: key) }
        state = nil
        leftApp = false
        ticker?.invalidate()
        ticker = nil
    }

    // MARK: Launch and the app's comings and goings

    /// Brings a saved timer back at launch. A running timer counts the time since its saved segment
    /// began, so time while the app was not running counts. After a restart of the device it comes
    /// back paused with the time last saved, as Android's boot receiver leaves it. A game timer whose
    /// app had gone to the background ends here: this launch is the return.
    func restore() {
        guard state == nil, var saved = read() else { return }
        leftApp = defaults.bool(forKey: Key.leftApp)
        if saved.endsOnReturn, leftApp {
            state = saved
            finish(at: now(), recording: true)
            return
        }
        if restartedSinceSaved, !saved.paused {
            saved.paused = true
            saved.segmentStartedAt = now()
        }
        begin(current(saved))
    }

    /// The app left the screen. The time so far is saved, and a game timer notes that the hand-off happened.
    func enteredBackground() {
        guard let value = state else { return }
        if value.endsOnReturn { leftApp = true }
        let updated = current(value)
        state = updated
        persist(updated)
    }

    /// The app is back. A game timer that saw the background ends at this moment.
    func returnedToForeground() {
        guard let value = state else { return }
        if value.endsOnReturn, leftApp {
            finish(at: now(), recording: true)
        } else {
            tick()
        }
    }

    // MARK: Counting

    private func begin(_ value: State) {
        state = value
        persist(value)
        ticks = 0
        if value.elapsedSeconds >= Self.maximumSeconds { stop() } else { startTicker() }
    }

    /// The state with the running segment's whole seconds added, capped at 24 hours.
    private func current(_ value: State, at time: Date? = nil) -> State {
        guard !value.paused else { return value }
        let time = time ?? now()
        var updated = value
        let added = max(Int((ActivityRules.millis(time) - ActivityRules.millis(value.segmentStartedAt)) / 1000), 0)
        updated.elapsedSeconds = min(value.elapsedSeconds + added, Self.maximumSeconds)
        // Whole seconds only move the segment, so the part of a second carries over.
        updated.segmentStartedAt = value.segmentStartedAt.addingTimeInterval(TimeInterval(added))
        return updated
    }

    private func startTicker() {
        ticker?.invalidate()
        guard live else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    /// Once a second while the app runs: the strip's time moves on, the state is saved every 15
    /// seconds, and the timer ends itself at 24 hours.
    func tick() {
        guard let value = state else { ticker?.invalidate(); ticker = nil; return }
        let updated = current(value)
        if updated != value { state = updated }
        ticks += 1
        if ticks % 15 == 0 { persist(updated) }
        if updated.elapsedSeconds >= Self.maximumSeconds { stop() }
    }

    // MARK: Saved state

    private func persist(_ value: State) {
        defaults.set(true, forKey: Key.active)
        defaults.set(value.itemID, forKey: Key.item)
        defaults.set(value.title, forKey: Key.title)
        defaults.set(value.kind.rawValue, forKey: Key.kind)
        defaults.set(ActivityRules.millis(value.startedAt), forKey: Key.started)
        defaults.set(ActivityRules.millis(value.segmentStartedAt), forKey: Key.segment)
        defaults.set(value.elapsedSeconds, forKey: Key.elapsed)
        defaults.set(value.paused, forKey: Key.paused)
        defaults.set(value.endsOnReturn, forKey: Key.endsOnReturn)
        defaults.set(leftApp, forKey: Key.leftApp)
        if let boot = bootTime() { defaults.set(boot.timeIntervalSince1970, forKey: Key.boot) }
    }

    private func read() -> State? {
        guard defaults.bool(forKey: Key.active), let item = defaults.string(forKey: Key.item),
              let title = defaults.string(forKey: Key.title) else { return nil }
        func date(_ key: String) -> Date {
            (defaults.object(forKey: key) as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) } ?? now()
        }
        return State(itemID: item, title: title, kind: ActivityKind(rawValue: defaults.string(forKey: Key.kind) ?? "play") ?? .read,
                     startedAt: date(Key.started), segmentStartedAt: date(Key.segment),
                     elapsedSeconds: defaults.integer(forKey: Key.elapsed), paused: defaults.bool(forKey: Key.paused),
                     endsOnReturn: defaults.bool(forKey: Key.endsOnReturn))
    }

    /// True when the device has started again since the timer was last saved.
    private var restartedSinceSaved: Bool {
        guard let saved = defaults.object(forKey: Key.boot) as? Double, let boot = bootTime() else { return false }
        // The system's own figure moves a little when the clock is set.
        return abs(boot.timeIntervalSince1970 - saved) > 30
    }

    /// When the device last started, from the kernel.
    nonisolated static func systemBootTime() -> Date? {
        var value = timeval()
        var size = MemoryLayout<timeval>.stride
        var name: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&name, 2, &value, &size, nil, 0) == 0, value.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(value.tv_sec) + TimeInterval(value.tv_usec) / 1_000_000)
    }
}
