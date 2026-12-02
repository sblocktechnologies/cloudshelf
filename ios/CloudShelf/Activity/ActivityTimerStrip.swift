import SwiftUI

/// The live timer above the mini player and the bar, while a timer exists (`ActivityTimerStrip` in
/// `ActivityScreens.kt`): a dot, the title, the state and time, Pause or Resume, and Stop.
struct ActivityTimerStrip: View {
    @Environment(\.appColors) private var colors

    var body: some View {
        if let timer = ActivityTimer.shared.state {
            HStack(spacing: 0) {
                Circle().fill(timer.paused ? colors.outline : colors.tertiary).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 0) {
                    Text(timer.title).shelfText(.labelLarge).lineLimit(1)
                    Text("\(timer.paused ? "Paused" : "Tracking") · \(ActivityRules.timerDuration(timer.elapsedSeconds))")
                        .shelfText(.labelSmall).foregroundStyle(colors.onSurfaceVariant)
                        .accessibilityIdentifier("timer-strip-state")
                }
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                button(timer.paused ? "play" : "pause", label: timer.paused ? "Resume timer" : "Pause timer", identifier: "timer-strip-pause") {
                    if timer.paused { ActivityTimer.shared.resume() } else { ActivityTimer.shared.pause() }
                }
                button("stop", label: "Stop timer", identifier: "timer-strip-stop") { ActivityTimer.shared.stop() }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .foregroundStyle(colors.onPrimaryContainer)
            .background(colors.primaryContainer)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("timer-strip")
        }
    }

    private func button(_ symbol: String, label: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .medium))
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}
