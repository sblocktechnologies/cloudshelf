import SwiftUI
import WidgetKit

/// Android's music transport widget.
struct MusicWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: MusicWidgetSnapshot.kind, provider: MusicProvider()) { entry in
            MusicWidgetView(snapshot: entry.snapshot)
        }
        .configurationDisplayName("Now playing")
        .description("Play, pause, and skip the CloudShelf music queue")
        .supportedFamilies([.systemMedium])
        .contentMarginsDisabled()
    }
}
