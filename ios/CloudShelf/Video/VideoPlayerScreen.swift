import AVFoundation
import SwiftUI
import UIKit

/// The player screen, laid out as Android's `VideoPlayerActivity`: the picture on black, kept clear
/// of where the bar comes and goes, the player's own controls over it, and the app's bar (Shelf,
/// Tracks, More) on screen exactly while those controls are. The player itself is
/// `VideoPlayerController`: this screen only shows it.
///
/// There is no system Back here. A swipe in from the left edge returns to where the video was
/// opened. Shelf goes to the shelf.
struct VideoPlayerScreen: View {
    let item: MediaItem

    @Environment(AppModel.self) private var app
    @Environment(\.shellRouter) private var router
    @State private var controlsShown = true
    @State private var statusShown = false
    @State private var tracksShown = false
    @State private var languagesShown = false
    @State private var externalShown = false
    @State private var trackDetails: String?
    @State private var forSeries = false
    /// Bumps on every touch of the controls, which starts their timeout again.
    @State private var touches = 0
    @State private var scrub: Double?
    @State private var closed = false

    private var video: VideoPlayerController { .shared }

    var body: some View {
        let theme = AppThemeStore.shared.theme
        let colors = AppColors(theme)
        let pip = video.pipActive
        ZStack {
            Color.black.ignoresSafeArea()
            // The picture keeps clear of the bar at all times, so showing the bar never resizes the video.
            VStack(spacing: 0) {
                picture
                if !pip { Color.clear.frame(height: ShelfBar.height) }
            }
            if !pip {
                VStack(spacing: 0) {
                    statusPanel(colors)
                    Spacer(minLength: 0)
                    // The same bar as everywhere else, on screen with the player's own controls.
                    if controlsShown {
                        ShelfBar(onShelf: { leave(toShelf: true) },
                                 onDisplay: { touches += 1; tracksShown = true },
                                 displayLabel: "Tracks",
                                 onMore: { touches += 1; statusShown.toggle() })
                    }
                }
                if tracksShown { tracksDialog(colors) }
                if languagesShown {
                    VideoLanguagesDialog(initial: video.languagePreferences, onCancel: { languagesShown = false }) { value in
                        video.saveLanguages(value)
                        languagesShown = false
                    }
                }
            }
        }
        // The left-edge swipe closes a dialog first, then returns to where the video was opened.
        .background(EdgeBackSwipe { back() })
        .environment(\.appColors, colors)
        .environment(\.readerChromeTheme, theme)
        .preferredColorScheme(.dark)
        .toolbar(.hidden, for: .navigationBar)
        .alert("External playback", isPresented: $externalShown) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Remote handoff is not available: generic players cannot safely receive CloudShelf bearer headers. Use a local copy opened with a compatible player. No token will be placed in a URL.")
        }
        .alert("Track details", isPresented: Binding(get: { trackDetails != nil }, set: { if !$0 { trackDetails = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(trackDetails ?? "")
        }
        .task { await start() }
        .task(id: hideKey) {
            // The controls stay while nothing plays. While a video plays they leave after five seconds.
            // `-videoControlsStay YES` keeps them up, for UI tests that work the controls.
            guard !UserDefaults.standard.bool(forKey: "videoControlsStay") else { return }
            guard controlsShown, video.playWhenReady, !video.idle, !video.ended, !tracksShown, !languagesShown, scrub == nil else { return }
            try? await Task.sleep(for: VideoRules.controlsTimeout)
            if !Task.isCancelled { controlsShown = false }
        }
        .onChange(of: video.ended) { _, ended in if ended { controlsShown = true } }
        .onChange(of: video.failure) { _, failure in if !failure.isEmpty { controlsShown = true } }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            if !closed { video.close() }
        }
    }

    private var hideKey: String { "\(controlsShown)|\(video.playWhenReady)|\(video.idle)|\(video.ended)|\(tracksShown)|\(languagesShown)|\(touches)|\(scrub != nil)" }

    // MARK: Start and leave

    /// Works out where to resume, then hands the series to the player. A screen that comes back to a
    /// player already on this queue starts nothing.
    private func start() async {
        video.app = app
        if video.queue.contains(where: { $0.id == item.id }), video.current != nil { return }
        // The system ended the app with this player open: the saved queue comes back as it was,
        // at its place, playing or paused.
        if let saved = video.queueToRestore(for: item.id) {
            video.play(saved.items, start: saved.start, resume: Double(saved.resumeMs) / 1000, playWhenReady: saved.playWhenReady)
            return
        }
        let (queue, first) = VideoRules.queue(selected: item, episodes: VideoRules.episodes(of: item, in: app.items(in: item.libraryId)))
        guard queue.indices.contains(first) else { return }
        await app.progress.pull()
        let entry = queue[first]
        // A device that has never fetched the watch state has no row to resume from yet.
        if app.watchState.state(entry.id) == nil { try? await app.watchState.refresh() }
        let synced = app.progress.resolved(itemID: entry.id, kind: "video", content: entry.sha256.lowercased())
        let resume = VideoRules.resume(synced: synced, saved: app.watchState.state(entry.id), sha256: entry.sha256)
        guard !closed else { return }
        video.play(queue, start: first, resume: resume)
    }

    private func back() {
        if languagesShown { languagesShown = false } else if tracksShown { tracksShown = false } else { leave(toShelf: false) }
    }

    private func leave(toShelf: Bool) {
        closed = true
        video.close()
        if toShelf, let router { router.returnToShelf(app: app) } else { app.presentedReaderID = nil }
    }

    // MARK: Picture and controls

    private var picture: some View {
        ZStack {
            // A tap on the picture shows or hides the controls.
            VideoLayerView(player: video.player, onLayer: { video.attach($0) }, onTap: { controlsShown.toggle(); touches += 1 })
                .accessibilityElement()
                .accessibilityIdentifier("video-picture")
                .accessibilityLabel("Video")
                .accessibilityValue("\(video.stateLabel), \(Int(video.position)) s, \(video.sourceLabel), \(video.current?.title ?? "")")
            if !video.cueText.isEmpty, !video.pipActive {
                Text(video.cueText)
                    .font(.system(size: 17, weight: .medium))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                    .padding(.horizontal, 24).padding(.bottom, controlsShown ? 76 : 18)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("video-caption")
            }
            if !video.pictureError.isEmpty {
                Text(video.pictureError)
                    .shelfText(.bodyMedium)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                    .padding(24)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("video-error")
            } else if video.isBuffering || (video.idle && video.failure.isEmpty && video.current != nil && video.playWhenReady) {
                ProgressView().controlSize(.large).tint(.white).allowsHitTesting(false).accessibilityIdentifier("video-buffering")
            }
            if controlsShown, !video.pipActive { controls }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Media3's controller: previous, back ten seconds, play or pause, forward ten seconds, next,
    /// and a time bar with the position and the length.
    private var controls: some View {
        ZStack {
            Color.black.opacity(0.38).allowsHitTesting(false)
            HStack(spacing: 22) {
                transport("backward.end.fill", "Previous", id: "video-previous", size: 22, enabled: video.current != nil) { video.previous() }
                transport("gobackward.10", "Rewind 10 seconds", id: "video-rewind", size: 26, enabled: !video.idle) { video.seek(by: -VideoRules.seekStep) }
                transport(video.playWhenReady && !video.ended ? "pause.fill" : "play.fill", video.playWhenReady && !video.ended ? "Pause" : "Play",
                          id: "video-play", size: 38, enabled: video.current != nil) { video.togglePlay() }
                transport("goforward.10", "Fast forward 10 seconds", id: "video-forward", size: 26, enabled: !video.idle) { video.seek(by: VideoRules.seekStep) }
                transport("forward.end.fill", "Next", id: "video-next", size: 22, enabled: video.hasNext) { video.next() }
            }
            VStack(spacing: 2) {
                Spacer(minLength: 0)
                VideoTimeBar(position: scrub ?? video.position, duration: video.duration, buffered: video.buffered,
                             onScrub: { scrub = $0; touches += 1 },
                             onCommit: { video.seek(to: $0); scrub = nil; touches += 1 })
                    .padding(.horizontal, 16)
                HStack(spacing: 4) {
                    Text(VideoRules.clock(scrub ?? video.position)).accessibilityIdentifier("video-position")
                    Text("·").opacity(0.7)
                    Text(VideoRules.clock(video.duration)).opacity(0.7).accessibilityIdentifier("video-duration")
                    Spacer()
                    Text(video.current?.title ?? "").lineLimit(1).opacity(0.7).accessibilityIdentifier("video-title")
                }
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 20).padding(.bottom, 8)
            }
        }
    }

    private func transport(_ symbol: String, _ label: String, id: String, size: CGFloat, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button { touches += 1; action() } label: {
            Image(systemName: symbol).font(.system(size: size, weight: .medium)).foregroundStyle(.white.opacity(enabled ? 1 : 0.33))
                .frame(width: 52, height: 52).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    // MARK: Status panel

    /// Nothing sits at the top while a video plays. The status shows when More asks for it, or when
    /// something has gone wrong. A notice alone shows as one line.
    @ViewBuilder private func statusPanel(_ colors: AppColors) -> some View {
        let open = statusShown || !video.failure.isEmpty
        if open || !video.notice.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                if open {
                    Text("\(video.sourceLabel) · \(video.current == nil ? "Loading" : video.stateLabel)")
                        .shelfText(.labelLarge).padding(.top, 8)
                        .accessibilityIdentifier("video-status-line")
                    let selected = video.rows.filter(\.selected).map { "\($0.track.kind): \($0.track.title.isEmpty ? $0.track.id : $0.track.title)" }
                    Text(selected.isEmpty ? "No selected tracks yet" : selected.joined(separator: "\n"))
                        .shelfText(.bodySmall).accessibilityIdentifier("video-status-tracks")
                    let lines = [video.sourceNotice, video.notice, video.failure].filter { !$0.isEmpty }
                    if !lines.isEmpty { Text(lines.joined(separator: "\n")).shelfText(.bodySmall).accessibilityIdentifier("video-status-notes") }
                    HStack(spacing: 4) {
                        textButton("Retry", colors) { video.retry() }
                        textButton("Cancel loading", colors) { video.cancelLoading() }
                        textButton("External player", colors) { externalShown = true }
                    }
                } else {
                    Text(video.notice).shelfText(.bodySmall).padding(.vertical, 4).accessibilityIdentifier("video-notice")
                }
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(colors.onSurface)
            // Not under the status bar: its marks are white for the black picture and would vanish on a light theme's surface.
            .background(colors.surface.opacity(0.94).ignoresSafeArea(edges: .horizontal))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("video-status")
        }
    }

    private func textButton(_ label: String, _ colors: AppColors, action: @escaping () -> Void) -> some View {
        Button { touches += 1; action() } label: {
            Text(label).shelfText(.labelLarge).foregroundStyle(colors.primary)
                .padding(.horizontal, 12).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("video-\(label.lowercased().replacingOccurrences(of: " ", with: "-"))")
    }

    // MARK: Tracks dialog

    private func tracksDialog(_ colors: AppColors) -> some View {
        let itemID = video.current?.id ?? "", revision = video.current?.sha256 ?? ""
        func choose(_ kind: String, _ mode: String, _ track: String = "") {
            video.select(itemID: itemID, revision: revision, kind: kind, mode: mode, trackID: track, forSeries: forSeries)
        }
        return VideoDialog(title: "Audio and subtitles", id: "tracks", confirm: ("Done", { tracksShown = false }),
                           dismiss: ("Languages", { languagesShown = true }), onOutside: { tracksShown = false }) {
            if video.hasSeries {
                VideoCheckRow(label: "Remember for this series", checked: forSeries, id: "tracks-series") { forSeries.toggle() }
            }
            Text("Otherwise, choices apply to this item only.").shelfText(.bodySmall)
            ForEach(["text", "audio"], id: \.self) { kind in
                Text(kind == "text" ? "Subtitles (\(video.textMode))" : "Audio (\(video.audioMode))")
                    .shelfText(.titleMedium).padding(.top, 12)
                    .accessibilityIdentifier("tracks-\(kind)-mode")
                dialogButton("Auto", colors, id: "track-\(kind)-auto") { choose(kind, "auto") }
                if kind == "text" { dialogButton("Off (including forced)", colors, id: "track-text-off") { choose(kind, "off") } }
                let rows = video.rows.filter { $0.track.kind == kind }
                if rows.isEmpty { Text("No tracks discovered yet").shelfText(.bodySmall) }
                ForEach(rows) { row in
                    let description = TrackText.description(row.track) + "\n" + row.status
                    Button {
                        if row.playable { choose(kind, "manual", row.track.id) } else {
                            trackDetails = description + "\nTry a compatible external player. No conversion or track substitution will run automatically."
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text((row.selected ? "✓ " : "") + (row.track.title.isEmpty ? "Track \(row.track.id)" : row.track.title)).shelfText(.titleSmall)
                            Text(description).shelfText(.bodySmall).multilineTextAlignment(.leading)
                        }
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(row.selected ? [.isButton, .isSelected] : [.isButton])
                    .accessibilityIdentifier("track-\(kind)-\(row.track.id)")
                    Divider().overlay(colors.outlineVariant)
                }
            }
            Text("ASS: plain dialogue text only. No styles, positions, animation, karaoke or attached fonts. PGS and other bitmap subtitles are not shown. Audio/video decoding depends on the device and output route.")
                .shelfText(.bodySmall).padding(.top, 12)
        }
    }

    private func dialogButton(_ label: String, _ colors: AppColors, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).shelfText(.labelLarge).foregroundStyle(colors.primary)
                .padding(.horizontal, 12).frame(minHeight: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

/// The picture: a view whose layer is the player's, so rotation never rebuilds anything.
private struct VideoLayerView: UIViewRepresentable {
    let player: AVPlayer
    let onLayer: (AVPlayerLayer) -> Void
    let onTap: () -> Void

    final class LayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var onTap: () -> Void = {}

        @objc func tapped() { onTap() }
    }

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        view.backgroundColor = .black
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.onTap = onTap
        view.addGestureRecognizer(UITapGestureRecognizer(target: view, action: #selector(LayerView.tapped)))
        onLayer(view.playerLayer)
        return view
    }

    func updateUIView(_ view: LayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
        view.onTap = onTap
    }
}

/// The time bar: what has played, what has loaded, and a thumb to drag.
private struct VideoTimeBar: View {
    let position: Double
    let duration: Double
    let buffered: Double
    let onScrub: (Double) -> Void
    let onCommit: (Double) -> Void

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let played = duration > 0 ? min(max(position / duration, 0), 1) : 0
            let loaded = duration > 0 ? min(max((position + buffered) / duration, 0), 1) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2)).frame(height: 4)
                Capsule().fill(.white.opacity(0.4)).frame(width: width * loaded, height: 4)
                Capsule().fill(.white).frame(width: width * played, height: 4)
                Circle().fill(.white).frame(width: 14, height: 14).offset(x: width * played - 7)
            }
            .frame(height: 32)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { onScrub(duration * min(max($0.location.x / width, 0), 1)) }
                .onEnded { onCommit(duration * min(max($0.location.x / width, 0), 1)) })
        }
        .frame(height: 32)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(Int(position)) of \(Int(duration)) seconds")
        .accessibilityAdjustableAction { direction in
            onCommit(position + (direction == .increment ? VideoRules.seekStep : -VideoRules.seekStep))
        }
        .accessibilityIdentifier("video-timebar")
    }
}

/// A dialog in the middle of the screen with a title, scrolling content and two text buttons, as
/// Material's `AlertDialog`.
struct VideoDialog<Content: View>: View {
    let title: String
    let id: String
    let confirm: (label: String, action: () -> Void)
    let dismiss: (label: String, action: () -> Void)
    let onOutside: () -> Void
    @ViewBuilder let content: Content
    @Environment(\.appColors) private var colors

    var body: some View {
        ZStack {
            Color.black.opacity(0.5).ignoresSafeArea().contentShape(Rectangle()).onTapGesture(perform: onOutside)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).shelfText(.headlineSmall).padding(.bottom, 12).accessibilityAddTraits(.isHeader)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) { content }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                HStack(spacing: 8) {
                    Spacer()
                    button(dismiss.label, dismiss.action)
                    button(confirm.label, confirm.action)
                }
                .padding(.top, 12)
            }
            .padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 12)
            .frame(maxWidth: 560)
            .foregroundStyle(colors.onSurface)
            .background(colors.surfaceContainerHigh, in: RoundedRectangle(cornerRadius: 28))
            .padding(.horizontal, 24).padding(.vertical, 24)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("dialog-\(id)")
        }
    }

    private func button(_ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).shelfText(.labelLarge).foregroundStyle(colors.primary)
                .padding(.horizontal, 12).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("dialog-\(id)-\(label.lowercased())")
    }
}

/// A checkbox with its label. A tap anywhere on the row flips it.
struct VideoCheckRow: View {
    let label: String
    let checked: Bool
    let id: String
    let action: () -> Void
    @Environment(\.appColors) private var colors

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: checked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 22)).foregroundStyle(checked ? colors.primary : colors.onSurfaceVariant)
                Text(label).shelfText(.bodyLarge).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .inputFocus(action: action)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(checked ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(id)
    }
}

/// "Playback languages": the three ordered lists and the five switches behind Auto.
private struct VideoLanguagesDialog: View {
    let onCancel: () -> Void
    let onSave: (TrackJSON.Object) -> Void
    @State private var audio: String
    @State private var subtitles: String
    @State private var understood: String
    @State private var always: Bool
    @State private var captions: Bool
    @State private var description: Bool
    @State private var forced: Bool
    @State private var original: Bool
    @Environment(\.appColors) private var colors

    init(initial: TrackJSON.Object, onCancel: @escaping () -> Void, onSave: @escaping (TrackJSON.Object) -> Void) {
        self.onCancel = onCancel
        self.onSave = onSave
        _audio = State(initialValue: TrackJSON.text(initial, "audio"))
        _subtitles = State(initialValue: TrackJSON.text(initial, "subtitles"))
        _understood = State(initialValue: TrackJSON.text(initial, "understood"))
        _always = State(initialValue: TrackJSON.bool(initial, "always"))
        _captions = State(initialValue: TrackJSON.bool(initial, "captions"))
        _description = State(initialValue: TrackJSON.bool(initial, "audioDescription"))
        _forced = State(initialValue: TrackJSON.bool(initial, "automaticForced", default: true))
        _original = State(initialValue: TrackJSON.bool(initial, "preferOriginal"))
    }

    var body: some View {
        VideoDialog(title: "Playback languages", id: "languages", confirm: ("Save", save), dismiss: ("Cancel", onCancel), onOutside: onCancel) {
            Text("Ordered language tags, separated by commas. Script and region are kept. Initial defaults use device and caption settings. Manual track choices take priority.")
                .shelfText(.bodySmall)
            field("Audio order (blank: file default)", $audio, id: "languages-audio")
            field("Subtitle order", $subtitles, id: "languages-subtitles")
            field("Understood audio languages", $understood, id: "languages-understood")
            VideoCheckRow(label: "Prefer identified original audio", checked: original, id: "languages-original") { original.toggle() }
            VideoCheckRow(label: "Always show dialogue subtitles", checked: always, id: "languages-always") { always.toggle() }
            VideoCheckRow(label: "Prefer SDH / captions", checked: captions, id: "languages-captions") { captions.toggle() }
            VideoCheckRow(label: "Prefer audio description", checked: description, id: "languages-description") { description.toggle() }
            VideoCheckRow(label: "Auto forced/signs when dialogue is not needed", checked: forced, id: "languages-forced") { forced.toggle() }
            Text("With Always and captions off, Auto uses dialogue subtitles when audio is not understood. No matching language means no automatic subtitles.")
                .shelfText(.bodySmall)
        }
    }

    private func field(_ label: String, _ text: Binding<String>, id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).shelfText(.labelMedium).foregroundStyle(colors.onSurfaceVariant)
            TextField("", text: text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .shelfText(.bodyLarge)
                .padding(.horizontal, 12).frame(minHeight: 44)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(colors.outline, lineWidth: 1))
                .accessibilityLabel(label)
                .accessibilityIdentifier(id)
        }
        .padding(.vertical, 4)
    }

    private func save() {
        onSave(["audio": audio, "subtitles": subtitles, "understood": understood, "always": always, "captions": captions,
                "audioDescription": description, "automaticForced": forced, "preferOriginal": original])
    }
}
