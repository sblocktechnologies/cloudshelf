import SwiftUI

/// Loudness normalization, the sleep timer, playback speed and the way to the equalizer (`SoundSheet.kt`).
struct MusicSoundSheet: View {
    var onEqualizer: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.appColors) private var colors
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let music = app.music
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Sound").shelfText(.titleLarge).padding(.horizontal, 20).padding(.vertical, 4)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Loudness normalization").shelfText(.bodyLarge)
                        Text("Match every album and track to the same level. Uses the album's gain when you play a whole album.")
                            .shelfText(.bodyMedium).foregroundStyle(colors.onSurfaceVariant)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Toggle("Loudness normalization", isOn: Binding(get: { music.sound.loudnessNormalization },
                                                                  set: { music.sound.loudnessNormalization = $0 }))
                        .labelsHidden()
                        .tint(colors.primary)
                        .accessibilityIdentifier("loudness-switch")
                }
                .padding(.horizontal, 20).padding(.vertical, 10)
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Equalizer").shelfText(.bodyLarge)
                        Text(MusicBrowse.equalizerSummary(music.sound)).shelfText(.bodyMedium).foregroundStyle(colors.onSurfaceVariant)
                            .accessibilityIdentifier("equalizer-summary")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    MusicButton(label: "Open", kind: .text) {
                        dismiss()
                        onEqualizer()
                    }
                    .accessibilityIdentifier("equalizer-open")
                }
                .padding(.leading, 20).padding(.trailing, 12).padding(.vertical, 10)
                Text("Sleep timer").shelfText(.titleMedium).padding(.horizontal, 20).padding(.vertical, 6)
                if let endsAt = music.sleepEndsAt {
                    HStack {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text("Pausing in \(MusicRules.formatPlaybackTime(seconds: max(endsAt.timeIntervalSince(context.date), 0)))")
                                .shelfText(.bodyLarge).foregroundStyle(colors.primary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("sleep-countdown")
                        MusicButton(label: "Cancel", kind: .text) { music.setSleepTimer(minutes: nil) }
                            .accessibilityIdentifier("sleep-cancel")
                    }
                    .padding(.leading, 20).padding(.trailing, 12)
                }
                chipRow {
                    ForEach(SoundOptions.sleepMinutes, id: \.self) { minutes in
                        MusicChip(label: "\(minutes) min", selected: false) { music.setSleepTimer(minutes: minutes) }
                    }
                    MusicChip(label: "End of track", selected: false, enabled: music.duration > 0) { music.sleepAtEndOfTrack() }
                }
                Text("Speed").shelfText(.titleMedium).padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 6)
                chipRow {
                    ForEach(SoundOptions.speeds, id: \.self) { speed in
                        MusicChip(label: MusicBrowse.speedLabel(speed), selected: abs(music.sound.playbackSpeed - speed) < 0.01) {
                            music.sound.playbackSpeed = speed
                        }
                    }
                }
            }
            .padding(.top, 20).padding(.bottom, 24)
        }
        .foregroundStyle(colors.onSurface)
        .accessibilityIdentifier("sound-sheet")
        .presentationDetents([.medium, .large])
        .musicSheet()
    }

    private func chipRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) { content() }.padding(.horizontal, 20)
        }
    }
}
