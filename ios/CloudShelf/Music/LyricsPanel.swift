import Observation
import SwiftUI

/// Lyrics per track, fetched once while the app runs (`LyricsStore`). A track without lyrics is
/// remembered as empty. Failures are not kept. Nothing is written to disk.
@Observable
final class LyricsStore {
    static let shared = LyricsStore()

    enum Outcome { case lyrics(Lyrics), none, failed }

    @ObservationIgnored private var cache: [String: Lyrics?] = [:]

    func lyrics(_ itemID: String, client: APIClient?) async -> Outcome {
        if let known = cache[itemID] { return known.map(Outcome.lyrics) ?? .none }
        guard let client else { return .failed }
        do {
            let lyrics: Lyrics = try await client.get("/api/v1/items/\(APIClient.encodeSegment(itemID))/lyrics")
            cache[itemID] = .some(lyrics)
            return .lyrics(lyrics)
        } catch let error as APIError where error.statusCode == 404 {
            cache[itemID] = .some(nil)
            return .none
        } catch {
            return .failed
        }
    }
}

/// Synced lines follow playback and seek on a tap. Plain lyrics just scroll (`LyricsPanel`).
struct LyricsPanel: View {
    var itemID: String

    @Environment(AppModel.self) private var app
    @Environment(\.appColors) private var colors
    @State private var outcome: LyricsStore.Outcome?
    @State private var followed = -1

    var body: some View {
        ZStack {
            switch outcome {
            case nil: ProgressView().tint(colors.primary)
            case .failed: message("Lyrics could not be loaded.")
            case .some(.none): message("No lyrics for this track.")
            case .lyrics(let lyrics): lines(lyrics)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: itemID) {
            outcome = nil
            followed = -1
            outcome = await LyricsStore.shared.lyrics(itemID, client: app.client)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lyrics-panel")
    }

    private func message(_ text: String) -> some View {
        Text(text).shelfText(.bodyLarge).foregroundStyle(colors.onSurfaceVariant).multilineTextAlignment(.center)
    }

    private func lines(_ lyrics: Lyrics) -> some View {
        let music = app.music
        let synced = lyrics.kind == "synced"
        let active = synced ? MusicRules.activeLyricIndex(timesMs: lyrics.lines.map(\.timeMs), positionMs: Int(music.position * 1000)) : -1
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, line in
                        let current = index == active
                        let blank = line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        Text(blank ? "♪" : line.text)
                            .shelfText(synced ? .titleLarge : .bodyLarge)
                            .fontWeight(current ? .bold : .regular)
                            .foregroundStyle(current ? colors.primary
                                             : synced && (active < 0 || index > active) ? colors.onSurfaceVariant
                                             : synced ? colors.onSurface.opacity(0.55) : colors.onSurface)
                            .multilineTextAlignment(synced ? .center : .leading)
                            .frame(maxWidth: .infinity, alignment: synced ? .center : .leading)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                            .onTapGesture { if synced, let time = line.timeMs { music.seek(to: Double(time) / 1000) } }
                            .accessibilityAddTraits(current ? [.isSelected] : [])
                            .accessibilityIdentifier("lyric-\(index)")
                            .id(index)
                    }
                }
                .padding(.horizontal, 24).padding(.vertical, 32)
            }
            // The current line stays near the top, two lines down.
            .onChange(of: active, initial: true) { _, line in
                guard synced, line >= 0, line != followed else { return }
                followed = line
                withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo(max(line - 2, 0), anchor: .top) }
            }
        }
    }
}
