import ActivityKit
import Foundation
import Observation

/// Keeps the Live Activity in step with the activity timer, where Android's service keeps its
/// notification. It watches `ActivityTimer.shared.state`: a timer that begins starts the activity,
/// Pause and Resume update it, and the end of the timer ends it. The system counts the seconds, so
/// nothing is sent while a timer just runs.
///
/// The buttons are `LiveActivityIntent`s, which run in this process, so they call the timer itself
/// and the timer's saved state needs no shared container.
final class ActivityTimerLive {
    static let shared = ActivityTimerLive()

    private weak var app: AppModel?
    private var shown: Shown?
    private var started = false
    /// The last change being sent. Changes go one after another, in order.
    private var pending: Task<Void, Never>?

    /// What the activity shows now, to tell a real change from a tick.
    struct Shown: Equatable {
        var itemID: String
        var title: String
        var state: ActivityTimerAttributes.ContentState
    }

    private init() {}

    /// Called once at launch, also when the system starts the app in the background for a button.
    func start(_ app: AppModel) {
        self.app = app
        ActivityTimerControl.handler = { [weak self] command in await self?.run(command) }
        guard !started else { return }
        started = true
        // An activity from before the app was ended is taken up again.
        if let activity = Activity<ActivityTimerAttributes>.activities.first { shown = Shown(itemID: activity.attributes.itemID, title: activity.attributes.title, state: activity.content.state) }
        observe()
    }

    private func observe() {
        let state = withObservationTracking { ActivityTimer.shared.state } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        enqueue(state)
    }

    @discardableResult
    private func enqueue(_ state: ActivityTimer.State?) -> Task<Void, Never> {
        let previous = pending
        let task = Task {
            await previous?.value
            await sync(state)
        }
        pending = task
        return task
    }

    /// A button of the Live Activity. The timer may not have its model yet when the system started
    /// the app for the button, and Stop records through it.
    func run(_ command: ActivityTimerCommand) async {
        let timer = ActivityTimer.shared
        if timer.app == nil { timer.app = app }
        switch command {
        case .togglePause:
            // `pause` and `resume` each read the saved timer when none is in memory.
            if Self.savedPaused(timer) { timer.resume() } else { timer.pause() }
        case .stop:
            timer.stop()
        }
        await enqueue(timer.state).value
    }

    private static func savedPaused(_ timer: ActivityTimer) -> Bool {
        timer.state?.paused ?? UserDefaults.standard.bool(forKey: ActivityTimer.Key.paused)
    }

    // MARK: The activity

    static func shown(for state: ActivityTimer.State) -> Shown {
        Shown(itemID: state.itemID, title: state.title,
              state: .init(paused: state.paused, elapsedSeconds: state.elapsedSeconds, countedAt: state.segmentStartedAt))
    }

    /// True when the activity must be told. A running timer moves `elapsedSeconds` and `countedAt`
    /// together every second, which changes nothing on screen.
    static func differs(_ next: Shown, from old: Shown?) -> Bool {
        guard let old, old.itemID == next.itemID, old.title == next.title, old.state.paused == next.state.paused else { return true }
        if next.state.paused { return old.state.elapsedSeconds != next.state.elapsedSeconds }
        return abs(old.state.zero.timeIntervalSince(next.state.zero)) >= 1
    }

    private func sync(_ state: ActivityTimer.State?) async {
        guard let state else {
            // A saved timer the app has not read yet keeps its activity: this may be a launch for a button.
            guard !UserDefaults.standard.bool(forKey: ActivityTimer.Key.active) else { return }
            shown = nil
            for activity in Activity<ActivityTimerAttributes>.activities { await activity.end(nil, dismissalPolicy: .immediate) }
            return
        }
        let next = Self.shown(for: state)
        guard Self.differs(next, from: shown) else { return }
        let content = ActivityContent(state: next.state, staleDate: nil)
        var updated = false
        for activity in Activity<ActivityTimerAttributes>.activities {
            let live = activity.activityState == .active || activity.activityState == .stale
            if !updated, live, activity.attributes.itemID == next.itemID, activity.attributes.title == next.title {
                updated = true
                await activity.update(content)
            } else {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        if updated {
            shown = next
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        // This fails while the app is in the background. The timer goes on without it.
        let started = try? Activity.request(attributes: ActivityTimerAttributes(itemID: next.itemID, title: next.title), content: content)
        shown = started == nil ? nil : next
    }
}
