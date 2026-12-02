import AppIntents
import SwiftUI
import WidgetKit

/// What a button of the Now playing widget asks of the player.
nonisolated enum MusicWidgetCommand: String, Sendable {
    case previous, toggle, next
}

/// The app sets `handler` when it starts. The intents below run in the app's process, which the
/// system starts in the background for them, so the widget itself never plays anything. An intent
/// waits for the handler, so the app stays awake until the player has been told.
enum MusicWidgetControl {
    static var handler: ((MusicWidgetCommand) async -> Void)?
}

struct MusicPreviousIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Previous"
    @MainActor func perform() async throws -> some IntentResult {
        await MusicWidgetControl.handler?(.previous)
        return .result()
    }
}

struct MusicPlayPauseIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play or pause"
    @MainActor func perform() async throws -> some IntentResult {
        await MusicWidgetControl.handler?(.toggle)
        return .result()
    }
}

struct MusicNextIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Next"
    @MainActor func perform() async throws -> some IntentResult {
        await MusicWidgetControl.handler?(.next)
        return .result()
    }
}

struct MusicTimelineEntry: TimelineEntry {
    let date: Date
    let snapshot: MusicWidgetSnapshot?
}

struct MusicProvider: TimelineProvider {
    func placeholder(in context: Context) -> MusicTimelineEntry { MusicTimelineEntry(date: Date(), snapshot: nil) }

    func getSnapshot(in context: Context, completion: @escaping (MusicTimelineEntry) -> Void) {
        completion(MusicTimelineEntry(date: Date(), snapshot: MusicWidgetSnapshot.load()))
    }

    /// The app reloads the timeline on every track and play-state change.
    func getTimeline(in context: Context, completion: @escaping (Timeline<MusicTimelineEntry>) -> Void) {
        completion(Timeline(entries: [MusicTimelineEntry(date: Date(), snapshot: MusicWidgetSnapshot.load())], policy: .never))
    }
}

/// Android's "Now playing" widget (`widget_music.xml`): the cover, the title over the artist, and
/// Previous, Play or Pause, Next. A tap anywhere else opens the app.
struct MusicWidgetView: View {
    let snapshot: MusicWidgetSnapshot?
    var container: URL? = WidgetSnapshot.container

    static let emptyText = "Play music in CloudShelf to control it here"

    var body: some View {
        Group {
            if let snapshot {
                HStack(spacing: 0) {
                    art(snapshot).frame(width: 52, height: 52).clipped()
                    VStack(alignment: .leading, spacing: 0) {
                        Text(snapshot.title).font(.system(size: 13, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                        Text(snapshot.artist).font(.system(size: 11)).foregroundStyle(RecentWidgetStyle.muted).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 8).padding(.trailing, 4)
                    button("backward.end.fill", label: "Previous", intent: MusicPreviousIntent())
                    button(snapshot.playing ? "pause.fill" : "play.fill", label: snapshot.playing ? "Pause" : "Play", intent: MusicPlayPauseIntent())
                    button("forward.end.fill", label: "Next", intent: MusicNextIntent())
                }
                .padding(6)
            } else {
                Text(Self.emptyText).font(.system(size: 12)).foregroundStyle(RecentWidgetStyle.muted)
                    .multilineTextAlignment(.center).padding(8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .containerBackground(for: .widget) { RecentWidgetStyle.background }
    }

    @ViewBuilder private func art(_ snapshot: MusicWidgetSnapshot) -> some View {
        if let name = snapshot.coverFile, let url = container?.appendingPathComponent("\(MusicWidgetSnapshot.coverFolder)/\(name)"),
           let image = WidgetPictures.image(url) {
            image.resizable().widgetAccentedRenderingMode(.fullColor).scaledToFill()
        } else {
            // The disc that stands in until the cover is drawn.
            Image(systemName: "opticaldisc").resizable().scaledToFit().foregroundStyle(RecentWidgetStyle.muted).padding(8)
        }
    }

    private func button(_ symbol: String, label: String, intent: some AppIntent) -> some View {
        Button(intent: intent) {
            Image(systemName: symbol).font(.system(size: 20)).foregroundStyle(.white)
                .frame(width: 40, height: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
