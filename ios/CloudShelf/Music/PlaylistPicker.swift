import SwiftUI

/// Tracks waiting for a playlist. Setting it opens the picker.
struct PlaylistPick: Identifiable {
    let id = UUID()
    var trackIDs: [String]
}

/// Choose a playlist for one or more tracks, or make a new one (`PlaylistPickerSheet`). A playlist
/// that already holds them all is marked.
struct PlaylistPickerSheet: View {
    var trackIDs: [String]

    @Environment(AppModel.self) private var app
    @Environment(\.appColors) private var colors
    @Environment(\.dismiss) private var dismiss
    @State private var creating = false

    var body: some View {
        let music = app.music
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Add to playlist").shelfText(.titleLarge).accessibilityAddTraits(.isHeader)
                Text(MusicBrowse.tracks(trackIDs.count)).shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant)
            }
            .padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 8)
            ScrollView {
                LazyVStack(spacing: 0) {
                    row(title: "New playlist", supporting: nil, icon: "plus") {
                        MusicButton(label: "Create", kind: .text) { creating = true }
                            .accessibilityIdentifier("picker-create")
                    }
                    ForEach(music.state.playlists) { playlist in
                        let contains = !trackIDs.isEmpty && trackIDs.allSatisfy(playlist.trackIds.contains)
                        row(title: playlist.name,
                            supporting: MusicBrowse.tracks(playlist.trackIds.count) + (playlist.isLocal ? " · not synced yet" : ""), icon: nil) {
                            if contains {
                                Image(systemName: "checkmark").font(.system(size: 18, weight: .semibold)).foregroundStyle(colors.primary)
                                    .frame(width: 48, height: 40)
                                    .accessibilityLabel("Already added")
                            } else {
                                MusicButton(label: "Add", kind: .text) {
                                    Task { await music.add(trackIDs, to: MusicPlaylist(id: playlist.id, name: playlist.name, trackIds: playlist.trackIds)) }
                                    dismiss()
                                }
                                .accessibilityIdentifier("picker-add-\(playlist.name)")
                            }
                        }
                    }
                }
                .padding(.bottom, 24)
            }
        }
        .foregroundStyle(colors.onSurface)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playlist-picker")
        .playlistNameDialog("New playlist", isPresented: $creating, confirm: "Create") { name in
            Task { await music.createPlaylist(named: name, with: trackIDs) }
            dismiss()
        }
        .presentationDetents([.medium, .large])
        .musicSheet()
    }

    private func row<Trailing: View>(title: String, supporting: String?, icon: String?, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 16) {
            if let icon { Image(systemName: icon).font(.system(size: 18)).foregroundStyle(colors.onSurfaceVariant).frame(width: 24) }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).shelfText(.bodyLarge).lineLimit(1)
                if let supporting { Text(supporting).shelfText(.bodyMedium).foregroundStyle(colors.onSurfaceVariant).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(.leading, 20).padding(.trailing, 12)
        .frame(minHeight: 56)
    }
}

extension View {
    /// Presents the playlist picker for the tracks in `pick`.
    func playlistPicker(_ pick: Binding<PlaylistPick?>) -> some View {
        sheet(item: pick) { PlaylistPickerSheet(trackIDs: $0.trackIDs) }
    }
}
