import SwiftUI

/// Up to four covers in a square, like a stack of discs (`CoverMosaic`). One to three covers show
/// the first. Four show a two by two grid.
struct CoverMosaic: View {
    var covers: [URL]
    var size: CGFloat

    @Environment(\.appColors) private var colors

    var body: some View {
        ZStack {
            colors.surfaceContainerHighest
            if covers.count >= 4 {
                VStack(spacing: 0) {
                    HStack(spacing: 0) { tile(covers[0], size / 2); tile(covers[1], size / 2) }
                    HStack(spacing: 0) { tile(covers[2], size / 2); tile(covers[3], size / 2) }
                }
            } else if let first = covers.first {
                tile(first, size)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size / 10))
        .accessibilityHidden(true)
    }

    private func tile(_ url: URL, _ side: CGFloat) -> some View {
        RemoteImage(url: url, maxPixel: 256, contentMode: .fill) { Color.clear }
            .frame(width: side, height: side)
            .clipped()
    }
}

/// A square cover cropped to fill, for rows.
struct TrackCover: View {
    var url: URL?
    var size: CGFloat
    var radius: CGFloat = 4

    @Environment(\.appColors) private var colors

    var body: some View {
        RemoteImage(url: url, maxPixel: 256, contentMode: .fill) { colors.surfaceContainerHighest }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: radius))
            .accessibilityHidden(true)
    }
}

/// Material's filter chip: 32 points high, outlined, filled with a check when chosen.
struct MusicChip: View {
    var label: String
    var selected: Bool
    var enabled = true
    var action: () -> Void

    @Environment(\.appColors) private var colors

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if selected { Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)) }
                Text(label).shelfText(.labelLarge).lineLimit(1)
            }
            .padding(.horizontal, 14)
            .frame(height: 32)
            .foregroundStyle(selected ? colors.onSecondaryContainer : colors.onSurfaceVariant)
            .background(selected ? colors.secondaryContainer : .clear, in: RoundedRectangle(cornerRadius: ShelfShape.small))
            .overlay { if !selected { RoundedRectangle(cornerRadius: ShelfShape.small).strokeBorder(colors.outlineVariant) } }
            .opacity(enabled ? 1 : 0.38)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .inputFocus(enabled: enabled, action: action)
        .disabled(!enabled)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("chip-\(label.lowercased().replacingOccurrences(of: " ", with: "-"))")
    }
}

/// A section's heading with something at its right (`SectionHeader`).
struct MusicSectionHeader<Trailing: View>: View {
    var title: String
    var margin: CGFloat
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 0) {
            Text(title).shelfText(.headlineSmall).frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            trailing()
        }
        .padding(.leading, margin).padding(.trailing, margin - 4).padding(.top, 14).padding(.bottom, 4)
    }
}

/// Material's filled, outlined and text buttons, 40 points high.
struct MusicButton: View {
    enum Kind { case filled, outlined, text }

    var label: String
    var kind: Kind = .outlined
    var icon: String?
    var enabled = true
    var fills = false
    var action: () -> Void

    @Environment(\.appColors) private var colors

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(.system(size: 14, weight: .semibold)) }
                Text(label).shelfText(.labelLarge).lineLimit(1)
            }
            .padding(.horizontal, kind == .text ? 12 : 24)
            .frame(height: 40)
            .frame(maxWidth: fills ? .infinity : nil)
            .foregroundStyle(foreground)
            .background(kind == .filled ? (enabled ? colors.primary : colors.onSurface.opacity(0.12)) : .clear, in: Capsule())
            .overlay { if kind == .outlined { Capsule().strokeBorder(enabled ? colors.outline : colors.onSurface.opacity(0.12)) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .inputFocus(enabled: enabled, cornerRadius: 20, action: action)
        .disabled(!enabled)
    }

    private var foreground: Color {
        guard enabled else { return colors.onSurface.opacity(0.38) }
        return kind == .filled ? colors.onPrimary : colors.primary
    }
}

/// A round icon button with a 48 point touch area.
struct MusicIconButton: View {
    var symbol: String
    var label: String
    var size: CGFloat = 20
    var frame: CGFloat = 48
    var tint: Color?
    var enabled = true
    var action: () -> Void

    @Environment(\.appColors) private var colors

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .medium))
                .foregroundStyle((tint ?? colors.onSurfaceVariant).opacity(enabled ? 1 : 0.38))
                .frame(width: frame, height: frame)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .inputFocus(enabled: enabled, cornerRadius: 24, action: action)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

/// Play or pause from the player's state (`PlayPauseButton`): Pause shows as soon as the player
/// means to play, with a ring until audio flows, so a second tap never undoes the first.
struct PlayPauseButton: View {
    var size: CGFloat
    var iconSize: CGFloat
    var filled = false

    @Environment(AppModel.self) private var app
    @Environment(\.appColors) private var colors

    var body: some View {
        let music = app.music
        Button { music.togglePlay() } label: {
            ZStack {
                if filled { Circle().fill(colors.primary) }
                Image(systemName: music.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: iconSize * 0.72, weight: .semibold))
                    .foregroundStyle(filled ? colors.onPrimary : colors.onSurface)
                if music.isPlaying, music.isBuffering {
                    ProgressRing(color: filled ? colors.onPrimary : colors.primary)
                }
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(music.isPlaying ? "Pause" : "Play")
        .accessibilityIdentifier("play-pause")
    }
}

/// A turning 2 point ring, Material's indeterminate circle.
private struct ProgressRing: View {
    var color: Color
    @State private var turning = false

    var body: some View {
        Circle().trim(from: 0.1, to: 0.8)
            .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .rotationEffect(.degrees(turning ? 360 : 0))
            .animation(.linear(duration: 1).repeatForever(autoreverses: false), value: turning)
            .onAppear { turning = true }
            .accessibilityHidden(true)
    }
}

extension View {
    /// A dialog with one "Name" field (`PlaylistNameDialog`). The name is trimmed and the confirm
    /// button is off while it is blank.
    func playlistNameDialog(_ title: String, isPresented: Binding<Bool>, initial: String = "", confirm: String,
                            onConfirm: @escaping (String) -> Void) -> some View {
        modifier(PlaylistNameDialog(title: title, isPresented: isPresented, initial: initial, confirm: confirm, onConfirm: onConfirm))
    }

    /// A sheet in the app's colours.
    func musicSheet() -> some View {
        let colors = AppThemeStore.shared.colors
        return presentationBackground(colors.surfaceContainerLow)
            .presentationDragIndicator(.visible)
            .appThemed()
    }
}

private struct PlaylistNameDialog: ViewModifier {
    var title: String
    @Binding var isPresented: Bool
    var initial: String
    var confirm: String
    var onConfirm: (String) -> Void

    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: $isPresented) {
                TextField("Name", text: $name)
                    .accessibilityIdentifier("playlist-name")
                Button(confirm) { onConfirm(name.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Cancel", role: .cancel) {}
            }
            .onChange(of: isPresented) { _, shown in if shown { name = initial } }
    }
}

extension AppModel {
    /// The catalog's tracks for shelf items, for the player.
    func mediaItems(_ tracks: [ShelfItem]) -> [MediaItem] { tracks.compactMap { item($0.id) } }

    /// Android's `onPlayAll`: shuffle off plays the collection, shuffle on starts at a random track.
    func playAll(_ tracks: [ShelfItem], shuffle: Bool) {
        let items = mediaItems(tracks)
        music.shuffle = shuffle
        music.playCollection(items, startID: shuffle ? items.randomElement()?.id : nil)
    }
}
