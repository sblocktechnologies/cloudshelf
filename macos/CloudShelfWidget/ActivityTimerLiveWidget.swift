#if os(iOS)
import ActivityKit
import SwiftUI
import WidgetKit

/// The activity timer on the Lock Screen and in the Dynamic Island. The app starts, updates and
/// ends it (`ActivityTimerLive`); the views are in `macos/Shared/ActivityTimerLiveViews.swift`.
struct ActivityTimerLiveWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ActivityTimerAttributes.self) { context in
            ActivityTimerLiveView(title: context.attributes.title, state: context.state)
                .activityBackgroundTint(Color(red: 0x12 / 255, green: 0x1C / 255, blue: 0x29 / 255))
                .activitySystemActionForegroundColor(RecentWidgetStyle.title)
                // A tap anywhere else brings the app forward, as the notification does.
                .widgetURL(CloudShelfLink.app.widgetURL)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.state.paused ? "pause.circle" : "timer").foregroundStyle(RecentWidgetStyle.muted)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.attributes.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        ActivityTimerStatusText(state: context.state).font(.system(size: 13)).foregroundStyle(RecentWidgetStyle.muted)
                        Spacer()
                        ActivityTimerButtons(state: context.state)
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.paused ? "pause.circle" : "timer")
            } compactTrailing: {
                ActivityTimerCompactText(state: context.state)
            } minimal: {
                Image(systemName: context.state.paused ? "pause.circle" : "timer")
            }
            .widgetURL(CloudShelfLink.app.widgetURL)
        }
    }
}

/// The time alone, for the narrow side of the Dynamic Island.
private struct ActivityTimerCompactText: View {
    let state: ActivityTimerAttributes.ContentState

    var body: some View {
        if state.paused {
            Text(ActivityTimerAttributes.duration(state.elapsedSeconds))
        } else {
            let end = state.zero.addingTimeInterval(ActivityTimerAttributes.maximumSeconds)
            Text(timerInterval: state.zero...end, countsDown: false)
                .monospacedDigit().multilineTextAlignment(.trailing).frame(maxWidth: 56)
        }
    }
}
#endif
