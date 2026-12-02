import SwiftUI

/// The equalizer's ten bands as vertical sliders, its presets and bass boost (`EqualizerScreen.kt`).
/// Saved per device. Android takes its bands and presets from the phone. Here they are fixed, so
/// they are always known and the "becomes available" notice is not needed.
struct EqualizerScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.shellRouter) private var router
    @Environment(\.appColors) private var colors
    // Local copies so the sliders feel immediate. The player is told on release.
    @State private var levels: [Int] = []
    @State private var bass = 0

    var body: some View {
        let music = app.music
        let sound = music.sound
        VStack(spacing: 0) {
            ShellTopBar(onBack: { router?.pop() }) {
                Text("Equalizer").shelfText(.titleLarge).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                Toggle("Equalizer", isOn: Binding(get: { sound.equalizerEnabled }, set: { on in
                    push { $0.equalizerEnabled = on }
                }))
                .labelsHidden()
                .tint(colors.primary)
                .padding(.trailing, 12)
                .accessibilityIdentifier("equalizer-switch")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Presets").shelfText(.titleMedium)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            MusicChip(label: "Flat", selected: sound.equalizerEnabled && sound.presetName == nil && levels.allSatisfy { $0 == 0 }) {
                                levels = levels.map { _ in 0 }
                                push { $0.equalizerEnabled = true; $0.presetName = nil }
                            }
                            // Flat is the chip above, as on Android, where the phone's own list follows it.
                            ForEach(Equalizer.presets.map(\.name).filter { $0 != "Flat" }, id: \.self) { name in
                                MusicChip(label: name, selected: sound.equalizerEnabled && sound.presetName == name) { music.usePreset(name) }
                            }
                        }
                    }
                    .padding(.vertical, 8)
                    Text("Bands").shelfText(.titleMedium).padding(.top, 12)
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(Array(Equalizer.bandCenterHz.enumerated()), id: \.offset) { index, hz in
                            let level = levels.indices.contains(index) ? levels[index] : 0
                            VStack(spacing: 4) {
                                Text("\(level / 100) dB").font(.system(size: 10, weight: .medium)).foregroundStyle(colors.onSurfaceVariant)
                                    .lineLimit(1).minimumScaleFactor(0.7)
                                    .accessibilityIdentifier("band-level-\(index)")
                                VerticalSlider(value: Double(level), range: Double(Equalizer.minLevelMb)...Double(Equalizer.maxLevelMb),
                                               enabled: sound.equalizerEnabled, label: "\(MusicBrowse.bandLabel(hz)) hertz",
                                               onChange: { value in if levels.indices.contains(index) { levels[index] = Int(value) } },
                                               onFinished: { push { $0.equalizerEnabled = true; $0.presetName = nil } })
                                    .frame(height: 200)
                                    .accessibilityIdentifier("band-\(index)")
                                Text(MusicBrowse.bandLabel(hz)).font(.system(size: 10, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.vertical, 8)
                    HStack {
                        Text("Bass boost").shelfText(.titleMedium).frame(maxWidth: .infinity, alignment: .leading)
                        Text("\(bass / 10)%").shelfText(.labelMedium).foregroundStyle(colors.onSurfaceVariant)
                            .accessibilityIdentifier("bass-level")
                    }
                    .padding(.top, 12)
                    Slider(value: Binding(get: { Double(bass) }, set: { bass = Int($0) }), in: 0...1000) { editing in
                        if !editing { push { $0.equalizerEnabled = true } }
                    }
                    .tint(colors.primary)
                    .disabled(!sound.equalizerEnabled)
                    .accessibilityLabel("Bass boost")
                    .accessibilityIdentifier("bass-slider")
                    MusicButton(label: "Reset and turn off", kind: .text) {
                        levels = levels.map { _ in 0 }
                        bass = 0
                        push { $0.equalizerEnabled = false; $0.presetName = nil }
                    }
                    .padding(.top, 8)
                    .accessibilityIdentifier("equalizer-reset")
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
        }
        .foregroundStyle(colors.onSurface)
        .background(colors.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: sound.bandLevelsMb, initial: true) { levels = sound.levels }
        .onChange(of: sound.bassBoostStrength, initial: true) { bass = sound.bassBoostStrength }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("equalizer-screen")
    }

    /// Every change carries the sliders' levels and bass, then what the control itself changes.
    private func push(_ change: (inout SoundSettings) -> Void) {
        var next = app.music.sound
        next.bandLevelsMb = levels
        next.bassBoostStrength = bass
        change(&next)
        app.music.sound = next
    }
}

/// A slider on its side: up is more.
private struct VerticalSlider: View {
    var value: Double
    var range: ClosedRange<Double>
    var enabled: Bool
    var label: String
    var onChange: (Double) -> Void
    var onFinished: () -> Void

    @Environment(\.appColors) private var colors

    var body: some View {
        GeometryReader { proxy in
            let height = max(proxy.size.height - 20, 1)
            let fraction = (min(max(value, range.lowerBound), range.upperBound) - range.lowerBound) / (range.upperBound - range.lowerBound)
            let active = enabled ? colors.primary : colors.onSurface.opacity(0.38)
            ZStack(alignment: .bottom) {
                Capsule().fill(enabled ? colors.surfaceContainerHighest : colors.onSurface.opacity(0.12)).frame(width: 4, height: height + 20)
                Capsule().fill(active).frame(width: 4, height: 10 + height * fraction)
                Circle().fill(active).frame(width: 20, height: 20).offset(y: -height * fraction)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let place = 1 - min(max((drag.location.y - 10) / height, 0), 1)
                onChange((range.lowerBound + place * (range.upperBound - range.lowerBound)).rounded())
            }.onEnded { _ in onFinished() }, isEnabled: enabled)
        }
        .frame(width: 32)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(Int(value) / 100) dB")
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            let step = direction == .increment ? 100.0 : -100.0
            onChange(min(max(value + step, range.lowerBound), range.upperBound))
            onFinished()
        }
    }
}
