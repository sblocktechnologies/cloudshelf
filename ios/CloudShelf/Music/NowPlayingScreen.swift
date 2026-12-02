import SwiftUI

/// Full-screen transport: the disc in the player, with the queue a sheet away (`NowPlayingScreen.kt`).
/// The queue opens from the bar's second place, which reads "Queue" on this screen.
struct NowPlayingScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.shellRouter) private var router
    @Environment(\.appColors) private var colors
    @State private var showQueue = false
    @State private var handledQueueRequests: Int?
    @State private var pick: PlaylistPick?
    @State private var showSound = false
    @State private var showLyrics = false
    @State private var scrubbing: Double?

    var body: some View {
        let music = app.music
        let track = music.current
        let hasLyrics = track?.media?.music?.lyrics != nil
        GeometryReader { proxy in
            let wide = MusicBrowse.nowPlayingIsWide(width: proxy.size.width)
            let artSize = MusicBrowse.artSize(width: proxy.size.width, height: proxy.size.height)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    MusicIconButton(symbol: "chevron.down", label: "Back") { router?.pop() }
                        .accessibilityIdentifier("nav-back")
                    Text("Now playing").shelfText(.labelLarge).foregroundStyle(colors.onSurfaceVariant).frame(maxWidth: .infinity)
                        .accessibilityAddTraits(.isHeader)
                    if hasLyrics {
                        MusicIconButton(symbol: "quote.bubble", label: showLyrics ? "Hide lyrics" : "Show lyrics",
                                        tint: showLyrics ? colors.primary : colors.onSurfaceVariant) { showLyrics.toggle() }
                            .accessibilityIdentifier("lyrics-toggle")
                    } else {
                        Color.clear.frame(width: 48, height: 48)
                    }
                }
                .padding(.horizontal, 4).padding(.vertical, 2)
                if let track {
                    if wide {
                        // Android's row: the art centred in a box of weight 1 at its full size, the
                        // controls beside it with weight 1.1 and at most 520 wide, both from the left.
                        let columns = MusicBrowse.nowPlayingColumns(width: proxy.size.width)
                        HStack(spacing: 40) {
                            art(track, size: artSize, showLyrics: showLyrics && hasLyrics).frame(width: columns.art)
                            controls(track).frame(width: columns.controls)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 32)
                        .frame(maxHeight: .infinity)
                    } else {
                        // Android's weights: 0.6 above the art and 1 below.
                        ForEach(0..<3, id: \.self) { _ in Spacer(minLength: 0) }
                        art(track, size: artSize, showLyrics: showLyrics && hasLyrics)
                        ForEach(0..<5, id: \.self) { _ in Spacer(minLength: 0) }
                        controls(track).padding(.horizontal, 24).padding(.vertical, 8)
                        Color.clear.frame(height: 16)
                    }
                } else {
                    Text("Nothing playing").shelfText(.bodyLarge).foregroundStyle(colors.onSurfaceVariant)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .foregroundStyle(colors.onSurface)
        .background(LinearGradient(colors: [colors.surfaceContainerHighest, colors.surface], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .overlay(alignment: .topLeading) { probe }
        .onChange(of: router?.queueRequests ?? 0, initial: true) { _, requests in
            // The count as the screen opened is not a request.
            if let handled = handledQueueRequests, handled != requests { showQueue = true }
            handledQueueRequests = requests
        }
        .sheet(isPresented: $showQueue) {
            QueueSheet().environment(app)
        }
        .sheet(isPresented: $showSound) {
            MusicSoundSheet(onEqualizer: { router?.push(.equalizer) }).environment(app)
        }
        .playlistPicker($pick)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("now-playing")
    }

    // MARK: Art

    @ViewBuilder private func art(_ track: MediaItem, size: CGFloat, showLyrics: Bool) -> some View {
        let music = app.music
        if showLyrics {
            LyricsPanel(itemID: track.id).frame(width: size, height: size)
        } else {
            DiscArtwork(cover: track.cover, playing: music.isPlaying)
                .frame(width: size, height: size)
                .contentShape(Rectangle())
                // A sideways swipe skips: left for the next track, right for the one before.
                .gesture(DragGesture(minimumDistance: 10).onEnded { value in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    if value.translation.width < -80 { music.next() } else if value.translation.width > 80 { music.previous() }
                })
                .accessibilityElement()
                .accessibilityLabel(track.media?.music?.album ?? track.title)
                .accessibilityAddTraits(.isImage)
                .accessibilityIdentifier("now-playing-art")
        }
    }

    // MARK: Controls

    private func controls(_ track: MediaItem) -> some View {
        let music = app.music
        let details = track.media?.music
        let favorite = music.isFavorite(track.id)
        let duration = max(music.duration, 0.001)
        let shown = scrubbing ?? min(max(music.position / duration, 0), 1)
        let position = shown * duration
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).shelfText(.titleLarge).fontWeight(.semibold).lineLimit(2)
                        .accessibilityIdentifier("now-playing-title")
                    Text([details?.artist, details?.album].compactMap { $0 }.joined(separator: " · "))
                        .shelfText(.bodyMedium).foregroundStyle(colors.onSurfaceVariant).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                MusicIconButton(symbol: favorite ? "heart.fill" : "heart", label: favorite ? "Remove from favorites" : "Add to favorites",
                                tint: favorite ? colors.primary : colors.onSurfaceVariant) { music.toggleFavorite(track.id) }
                    .accessibilityIdentifier("now-playing-favorite")
                Menu {
                    Button("Go to album", systemImage: "opticaldisc") { router?.push(.item(track.id)) }
                    Button("Go to artist") {
                        if let artist = details?.artistId { router?.push(.artist(libraryID: track.libraryId, artistID: artist)) }
                    }
                    Button("Add to playlist") { pick = PlaylistPick(trackIDs: [track.id]) }
                    Button("Sound", systemImage: "slider.horizontal.3") { showSound = true }
                } label: {
                    Image(systemName: "ellipsis").rotationEffect(.degrees(90)).font(.system(size: 20, weight: .medium))
                        .foregroundStyle(colors.onSurfaceVariant).frame(width: 48, height: 48).contentShape(Rectangle())
                }
                .accessibilityLabel("More")
                .accessibilityIdentifier("now-playing-more")
            }
            Slider(value: Binding(get: { shown }, set: { scrubbing = $0 }), in: 0...1) { editing in
                // The seek happens on release.
                if !editing, let value = scrubbing {
                    music.seek(to: value * duration)
                    scrubbing = nil
                }
            }
            .tint(colors.primary)
            .disabled(music.duration <= 0)
            .padding(.top, 8)
            .accessibilityLabel("Position")
            .accessibilityIdentifier("seek-bar")
            HStack {
                Text(MusicRules.formatPlaybackTime(seconds: position)).accessibilityIdentifier("now-playing-elapsed")
                Spacer()
                Text("-" + MusicRules.formatPlaybackTime(seconds: music.duration - position))
            }
            .shelfText(.labelMedium).foregroundStyle(colors.onSurfaceVariant).monospacedDigit()
            .padding(.horizontal, 4)
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                MusicIconButton(symbol: "shuffle", label: music.shuffle ? "Shuffle on" : "Shuffle off",
                                tint: music.shuffle ? colors.primary : colors.onSurfaceVariant) { music.shuffle.toggle() }
                    .accessibilityIdentifier("shuffle")
                Spacer(minLength: 0)
                MusicIconButton(symbol: "backward.end.fill", label: "Previous", size: 28, frame: 56, tint: colors.onSurface,
                                enabled: music.hasPrevious) { music.previous() }
                    .accessibilityIdentifier("previous")
                Spacer(minLength: 0)
                PlayPauseButton(size: 72, iconSize: 40, filled: true)
                Spacer(minLength: 0)
                MusicIconButton(symbol: "forward.end.fill", label: "Next", size: 28, frame: 56, tint: colors.onSurface,
                                enabled: music.hasNext) { music.next() }
                    .accessibilityIdentifier("next")
                Spacer(minLength: 0)
                MusicIconButton(symbol: music.repeatMode == .one ? "repeat.1" : "repeat",
                                label: music.repeatMode == .one ? "Repeat one" : music.repeatMode == .all ? "Repeat all" : "Repeat off",
                                tint: music.repeatMode == .off ? colors.onSurfaceVariant : colors.primary) { music.cycleRepeat() }
                    .accessibilityIdentifier("repeat")
                Spacer(minLength: 0)
            }
            .padding(.top, 4)
            if let error = music.playbackError {
                HStack {
                    Text(error).shelfText(.bodySmall).foregroundStyle(colors.error).frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("playback-error")
                    MusicButton(label: "Retry", kind: .text) { music.retry() }
                        .accessibilityIdentifier("playback-retry")
                }
                .padding(.top, 4)
            }
        }
    }

    /// `-musicProbe YES` puts the player's position and what its sound tap put out where a test can read them.
    @ViewBuilder private var probe: some View {
        if UserDefaults.standard.bool(forKey: "musicProbe") {
            let music = app.music
            let sound = music.soundProbe
            Color.clear.frame(width: 2, height: 2)
                .accessibilityElement()
                .accessibilityIdentifier("music-probe")
                .accessibilityValue(String(format: "position=%.2f tap=%d local=%d frames=%d peak=%.4f", music.position, sound.tap ? 1 : 0,
                                           sound.local ? 1 : 0, sound.frames, sound.peak))
        }
    }
}

/// The cover with the disc edge showing behind it, slid out a little further while playing.
private struct DiscArtwork: View {
    var cover: URL?
    var playing: Bool

    @Environment(\.appColors) private var colors

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let disc = side * 0.88
            ZStack(alignment: .leading) {
                ZStack {
                    Circle().fill(AngularGradient(colors: [0x2B2B2E, 0x6A6A70, 0x2B2B2E, 0x8A8A92, 0x2B2B2E].map(Self.grey), center: .center))
                    Circle().fill(colors.surfaceContainerHighest).frame(width: disc * 0.3, height: disc * 0.3)
                    Circle().fill(colors.surface).frame(width: disc * 0.09, height: disc * 0.09)
                }
                .frame(width: disc, height: disc)
                .shadow(color: .black.opacity(0.3), radius: 3, y: 2)
                .offset(x: side - disc + disc * (playing ? 0.17 : 0.09))
                .animation(.easeOut(duration: 0.3), value: playing)
                RemoteImage(url: cover, maxPixel: 1200, contentMode: .fill) { colors.surfaceContainerHighest }
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 5)
            }
            .frame(width: side, height: side, alignment: .leading)
        }
    }

    private static func grey(_ hex: Int) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// The queue: tap to jump, hold to reorder, swipe to remove, and save it as a playlist (`QueueSheet`).
struct QueueSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.appColors) private var colors
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false

    var body: some View {
        let music = app.music
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Queue").shelfText(.titleLarge).accessibilityAddTraits(.isHeader)
                    Text("\(MusicBrowse.tracks(music.queue.count)) · hold to reorder, swipe to remove")
                        .shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant)
                        .accessibilityIdentifier("queue-count")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                MusicButton(label: "Save", kind: .text, enabled: !music.queue.isEmpty) { saving = true }
                    .accessibilityIdentifier("queue-save")
                MusicButton(label: "Clear", kind: .text, enabled: !music.queue.isEmpty) {
                    music.stop()
                    dismiss()
                }
                .accessibilityIdentifier("queue-clear")
            }
            .padding(.leading, 20).padding(.trailing, 8).padding(.top, 24).padding(.bottom, 4)
            ScrollViewReader { proxy in
                List {
                    ForEach(Array(music.queue.enumerated()), id: \.offset) { index, track in
                        let current = index == music.index
                        QueueRow(track: track, index: index, current: current, onJump: { music.jump(to: index) }, onRemove: { music.remove(at: index) })
                            .listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
                            .listRowBackground(current ? colors.primaryContainer.opacity(0.45) : Color.clear)
                            .id(index)
                    }
                    .onMove { source, destination in music.move(from: source, to: destination) }
                    .onDelete { offsets in music.remove(at: offsets) }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, 1)
                .accessibilityIdentifier("queue-list")
                // Opens one row above the current track.
                .onAppear { proxy.scrollTo(max(music.index - 1, 0), anchor: .top) }
            }
        }
        .foregroundStyle(colors.onSurface)
        .playlistNameDialog("Save queue as playlist", isPresented: $saving, confirm: "Save") { name in
            let ids = music.queue.map(\.id)
            Task { await music.createPlaylist(named: name, with: ids) }
            dismiss()
        }
        .presentationDetents([.large])
        .musicSheet()
    }
}

private struct QueueRow: View {
    var track: MediaItem
    var index: Int
    var current: Bool
    var onJump: () -> Void
    var onRemove: () -> Void

    @Environment(\.appColors) private var colors

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onJump) {
                HStack(spacing: 12) {
                    TrackCover(url: track.cover, size: 40)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(track.title).shelfText(.bodyLarge).fontWeight(current ? .semibold : .regular).lineLimit(1)
                        Text(track.media?.music?.artist ?? "").shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(current ? [.isSelected] : [])
            .accessibilityIdentifier("queue-row-\(index)")
            MusicIconButton(symbol: "xmark", label: "Remove from queue", size: 16, action: onRemove)
                .accessibilityIdentifier("queue-remove-\(index)")
            Image(systemName: "line.3.horizontal").font(.system(size: 17)).foregroundStyle(colors.onSurfaceVariant).frame(width: 32)
                .accessibilityLabel("Drag to reorder")
                .accessibilityIdentifier("queue-handle-\(index)")
        }
        .padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 8)
    }
}
