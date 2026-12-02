import SwiftUI

/// The bar above the navigation while a queue exists, playing or paused (`MusicMiniPlayer.kt`).
/// A tap opens Now Playing. A sideways swipe, or Close while paused, closes the player and keeps
/// the saved queue. Clear in the queue sheet empties it.
struct MusicMiniPlayer: View {
    var onOpen: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.appColors) private var colors
    @State private var drag: CGFloat = 0
    @State private var width: CGFloat = 320

    var body: some View {
        let music = app.music
        if let track = music.current {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Button(action: onOpen) {
                        HStack(spacing: 10) {
                            TrackCover(url: track.cover, size: 46)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(track.title).shelfText(.bodyLarge).fontWeight(.medium).lineLimit(1)
                                    .accessibilityIdentifier("mini-player-title")
                                Text(music.playbackError ?? track.media?.music?.artist ?? "").shelfText(.bodySmall).lineLimit(1)
                                    .foregroundStyle(music.playbackError != nil ? colors.error : colors.onSurfaceVariant)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("mini-player-open")
                    PlayPauseButton(size: 40, iconSize: 28)
                    if music.isPlaying {
                        MusicIconButton(symbol: "forward.end.fill", label: "Next", enabled: music.hasNext) { music.next() }
                            .accessibilityIdentifier("mini-player-next")
                    } else {
                        MusicIconButton(symbol: "xmark", label: "Close player, keep the queue") { music.close() }
                            .accessibilityIdentifier("mini-player-close")
                    }
                }
                .padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 6)
                GeometryReader { proxy in
                    let progress = music.duration > 0 ? min(max(music.position / music.duration, 0), 1) : 0
                    ZStack(alignment: .leading) {
                        colors.surfaceContainerHighest
                        colors.primary.frame(width: proxy.size.width * progress)
                    }
                    .onChange(of: proxy.size.width, initial: true) { _, new in width = new }
                }
                .frame(height: 2)
                .accessibilityHidden(true)
            }
            .foregroundStyle(colors.onSurface)
            .background(colors.surfaceContainerHigh)
            .offset(x: drag)
            .opacity(1 - min(abs(drag) / max(width, 1), 0.7))
            // Either direction dismisses, past half the bar or on a quick flick.
            .simultaneousGesture(DragGesture(minimumDistance: 20).onChanged { value in
                if abs(value.translation.width) > abs(value.translation.height) { drag = value.translation.width }
            }.onEnded { value in
                let far = abs(value.translation.width) > width / 2 || abs(value.predictedEndTranslation.width) > width
                if far, abs(value.translation.width) > abs(value.translation.height) { music.close() }
                withAnimation(.easeOut(duration: 0.15)) { drag = 0 }
            })
            // A new queue never inherits a half-finished swipe.
            .id(track.id)
            .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mini-player")
        }
    }
}
