#if os(iOS)
import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// The live timer outside the app: the twin of Android's ongoing notification
/// (`ActivityTimerService.notification`). The title is the item's, the line under it says
/// "Tracking" or "Paused" with the time, and the two buttons are Pause or Resume, and Stop.
nonisolated struct ActivityTimerAttributes: ActivityAttributes {
    nonisolated struct ContentState: Codable, Hashable, Sendable {
        var paused: Bool
        /// Whole seconds counted up to `countedAt`.
        var elapsedSeconds: Int
        /// Where the running segment's count begins. A running timer shows the time since then on top
        /// of `elapsedSeconds`, so the system can count without the app.
        var countedAt: Date

        /// The moment a running timer would have started had it never paused.
        var zero: Date { countedAt.addingTimeInterval(-TimeInterval(elapsedSeconds)) }
    }

    var itemID: String
    var title: String

    /// The timer ends itself at 24 hours, so the count stops there too.
    static let maximumSeconds: TimeInterval = 86_400

    /// Android's `formatDuration`: "1h 05m" or "12m", and "0m" in the first minute.
    static func duration(_ seconds: Int) -> String {
        let hours = seconds / 3600, minutes = (seconds % 3600) / 60
        return hours > 0 ? "\(hours)h \(minutes < 10 ? "0" : "")\(minutes)m" : "\(minutes)m"
    }
}

/// What a button of the live timer asks for.
nonisolated enum ActivityTimerCommand: String, Sendable {
    case togglePause, stop
}

/// The app sets `handler` when it starts. The intents below run in the app's process, which the
/// system starts in the background for them when it is not running.
enum ActivityTimerControl {
    static var handler: ((ActivityTimerCommand) async -> Void)?
}

struct ActivityTimerPauseIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Pause or resume the timer"
    @MainActor func perform() async throws -> some IntentResult {
        await ActivityTimerControl.handler?(.togglePause)
        return .result()
    }
}

struct ActivityTimerStopIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop the timer"
    @MainActor func perform() async throws -> some IntentResult {
        await ActivityTimerControl.handler?(.stop)
        return .result()
    }
}

/// "Tracking · 12:34", counted by the system, or "Paused · 12m".
struct ActivityTimerStatusText: View {
    let state: ActivityTimerAttributes.ContentState

    var body: some View {
        if state.paused {
            Text("Paused · \(ActivityTimerAttributes.duration(state.elapsedSeconds))")
        } else {
            let end = state.zero.addingTimeInterval(ActivityTimerAttributes.maximumSeconds)
            Text("Tracking · \(Text(timerInterval: state.zero...end, countsDown: false))").monospacedDigit()
        }
    }
}

/// The Lock Screen and banner layout: the notification's two lines, then its two actions.
struct ActivityTimerLiveView: View {
    let title: String
    let state: ActivityTimerAttributes.ContentState

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(RecentWidgetStyle.title).lineLimit(1)
                ActivityTimerStatusText(state: state).font(.system(size: 13)).foregroundStyle(RecentWidgetStyle.muted).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ActivityTimerButtons(state: state)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
    }
}

/// Pause or Resume, and Stop, with the notification's words.
struct ActivityTimerButtons: View {
    let state: ActivityTimerAttributes.ContentState

    var body: some View {
        HStack(spacing: 8) {
            button(state.paused ? "Resume" : "Pause", intent: ActivityTimerPauseIntent())
            button("Stop", intent: ActivityTimerStopIntent())
        }
    }

    private func button(_ label: String, intent: some LiveActivityIntent) -> some View {
        Button(intent: intent) {
            Text(label).font(.system(size: 13, weight: .semibold)).foregroundStyle(RecentWidgetStyle.title)
                .padding(.horizontal, 12).frame(minHeight: 32)
                .background(.white.opacity(0.16), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
#endif
