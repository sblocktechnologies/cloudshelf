import SwiftUI

/// The one loading state used everywhere: a small shelf of placeholder spines that breathes,
/// a short title, and optional determinate progress. Readers and Home share it so waiting
/// looks the same wherever it happens.
struct LoadingView: View {
    let title: String
    var detail: String?
    var progress: Double?

    @State private var phase = false

    var body: some View {
        VStack(spacing: 18) {
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(Self.spines.indices, id: \.self) { i in
                    let spine = Self.spines[i]
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Theme.gold.opacity(phase ? spine.high : spine.low))
                        .frame(width: spine.width, height: spine.height)
                        .animation(.easeInOut(duration: 0.9).repeatForever().delay(Double(i) * 0.12), value: phase)
                }
            }
            .padding(.bottom, 4)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Theme.shelf).frame(height: 4).offset(y: 4)
            }
            VStack(spacing: 6) {
                Text(title)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(.primary)
                if let detail {
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
            }
            if let progress {
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.12))
                    Capsule().fill(Theme.gold).frame(width: 220 * min(max(progress, 0), 1))
                }
                .frame(width: 220, height: 5)
                .animation(.easeOut(duration: 0.2), value: progress)
                Text(progress.formatted(.percent.precision(.fractionLength(0))))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { phase = true }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
    }

    private struct Spine {
        let width: CGFloat
        let height: CGFloat
        let low: Double
        let high: Double
    }

    private static let spines: [Spine] = [
        Spine(width: 10, height: 44, low: 0.25, high: 0.7),
        Spine(width: 14, height: 54, low: 0.2, high: 0.6),
        Spine(width: 9, height: 40, low: 0.3, high: 0.75),
        Spine(width: 16, height: 58, low: 0.2, high: 0.55),
        Spine(width: 11, height: 48, low: 0.25, high: 0.65),
    ]
}
