import SwiftUI
import WidgetKit

// The views and the timeline are in `macos/Shared`, so the app's tests can draw them.

struct RecentCompactWidget: Widget {
    var body: some WidgetConfiguration { RecentWidgets.configuration(.compact) }
}

struct RecentLargeWidget: Widget {
    var body: some WidgetConfiguration { RecentWidgets.configuration(.large) }
}

struct RecentTallWidget: Widget {
    var body: some WidgetConfiguration { RecentWidgets.configuration(.tall) }
}

enum RecentWidgets {
    static func configuration(_ variant: RecentWidgetVariant) -> some WidgetConfiguration {
        StaticConfiguration(kind: variant.kind, provider: RecentProvider()) { entry in
            RecentWidgetView(variant: variant, snapshot: entry.snapshot)
        }
        .configurationDisplayName(variant.name)
        .description(variant.summary)
        .supportedFamilies([variant.family])
        // Android's own padding, 6 and 8, is inside the views.
        .contentMarginsDisabled()
    }
}

@main
struct CloudShelfWidgets: WidgetBundle {
    var body: some Widget {
        RecentCompactWidget()
        RecentLargeWidget()
        RecentTallWidget()
        MusicWidget()
        #if os(iOS)
        ActivityTimerLiveWidget()
        #endif
    }
}
