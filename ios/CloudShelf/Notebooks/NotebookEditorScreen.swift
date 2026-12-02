import SwiftUI
import UIKit

/// The notebook editor, laid out as Android's `NotebookEditorScreen`: the page, a band under it, and
/// the app's bar with Shelf, Pages (this notebook's pages and Add page), Pen (tool, colour, width)
/// and More (clear the page, sync fixes). The strip above the bar has the time, the notebook and
/// how it is saved, with the page arrows and Undo.
///
/// A touch on the page draws, so the bar never comes from the page. It shows when the notebook
/// opens, the first stroke puts it away, and a tap on the band under the page brings it back.
/// There is no system Back here: while the bar shows, a swipe in from the left edge closes an open
/// panel, then leaves the notebook. With the bar away the edge belongs to the pen.
struct NotebookEditorScreen: View {
    let item: MediaItem

    @Environment(AppModel.self) private var app
    @Environment(\.shellRouter) private var router
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: NotebookEditorModel?
    @State private var tracker: ActiveUseTracker?
    @State private var barShown = true
    @State private var panel: Panel?
    @State private var confirmClear = false

    private enum Panel { case pages, pen, more }

    var body: some View {
        let theme = AppThemeStore.shared.theme
        let colors = AppColors(theme)
        ZStack(alignment: .bottom) {
            colors.background.ignoresSafeArea()
            if let model {
                // Nothing lives at the top: only clearance for the camera cutout.
                VStack(spacing: 0) {
                    page(model, colors)
                        .padding([.horizontal, .top], 10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    footBand(model, colors)
                }
                if barShown {
                    if panel != nil {
                        // Any touch outside an open panel closes it and does nothing else.
                        BarScrim { panel = nil }.ignoresSafeArea()
                    }
                    chrome(model, colors)
                }
            }
        }
        .background(EdgeBackSwipe(enabled: barShown) { back() })
        .environment(\.appColors, colors)
        .environment(\.readerChromeTheme, theme)
        .preferredColorScheme(theme.isDark ? .dark : .light)
        .toolbar(.hidden, for: .navigationBar)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .alert("Clear this page?", isPresented: $confirmClear) {
            Button("Clear page", role: .destructive) { model?.clearPage() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only page \((model?.pageIndex ?? 0) + 1) will be cleared.")
        }
        .task { await open() }
        .onChange(of: scenePhase) { _, phase in
            // The editor on screen counts as use. Off screen it does not.
            if phase == .active { enterScreen() } else if phase == .background { leaveScreen() }
        }
        .onDisappear { leaveScreen() }
        // Until the notebook opens there is nothing to draw on, so the bar stays.
        .onChange(of: model?.loaded) { _, loaded in if loaded != true { barShown = true } }
    }

    // MARK: Opening and leaving

    private func open() async {
        guard model == nil else { return }
        let id = item.id
        let progress = app.progress
        func identity(_ details: NotebookDetails) -> String {
            ProgressSync.notebookIdentity(id: id, pageWidthMm: details.pageWidthMm, pageHeightMm: details.pageHeightMm)
        }
        let created = NotebookEditorModel(
            notebookID: id, repository: app.notebookDrafts,
            lastViewedPage: { progress.resolved(itemID: id, kind: "notebook", content: identity($0))?.page ?? 0 },
            onViewedPage: { progress.saveInBackground(itemID: id, kind: "notebook", content: identity($0), locator: SyncLocator(page: $1, fraction: 0)) })
        model = created
        tracker = ActiveUseTracker(app: app, itemID: id, kind: .create)
        enterScreen()
        // The page viewed last may come from another device.
        await app.progress.pull()
        if let details = item.media?.notebook { created.configure(details) }
    }

    private func enterScreen() {
        tracker?.start()
        model?.startWatchingNetwork()
    }

    private func leaveScreen() {
        tracker?.stop()
        model?.stopWatchingNetwork()
    }

    private func back() {
        if panel != nil { panel = nil } else { leave(toShelf: false) }
    }

    private func leave(toShelf: Bool) {
        leaveScreen()
        if toShelf, let router { router.returnToShelf(app: app) } else { app.presentedReaderID = nil }
    }

    private func toggle(_ target: Panel) {
        tracker?.touch()
        panel = panel == target ? nil : target
    }

    // MARK: Page and foot band

    @ViewBuilder private func page(_ model: NotebookEditorModel, _ colors: AppColors) -> some View {
        if let details = model.details {
            NotebookInkCanvas(model: model, details: details, onPenDown: {
                // The first stroke puts the bar away, and that same touch still draws.
                barShown = false
                panel = nil
            }, onInteraction: { tracker?.touch() })
                .aspectRatio(CGFloat(NotebookInk.aspectRatio(widthMm: Float(details.pageWidthMm), heightMm: Float(details.pageHeightMm))), contentMode: .fit)
                .accessibilityLabel("Writable page \(model.pageIndex + 1) of \(model.pageCount)")
        } else {
            Text("Opening notebook…").shelfText(.bodyLarge).foregroundStyle(colors.onSurface)
                .accessibilityIdentifier("notebook-opening")
        }
    }

    /// The band under the page. It is outside the page, so a tap here never draws.
    private func footBand(_ model: NotebookEditorModel, _ colors: AppColors) -> some View {
        Button {
            tracker?.touch()
            barShown = true
        } label: {
            Text(model.footLabel).shelfText(.labelMedium).lineLimit(1)
                .foregroundStyle(colors.onBackground.opacity(0.62))
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(height: 28)
        .accessibilityLabel("\(model.footLabel). Show the bar")
        .accessibilityIdentifier("notebook-foot")
    }

    // MARK: Bar, strip and panels

    private func chrome(_ model: NotebookEditorModel, _ colors: AppColors) -> some View {
        let loaded = model.loaded, busy = model.busy
        let hasInk = !model.document.strokes.isEmpty
        return VStack(spacing: 0) {
            switch panel {
            case .pages:
                BarPanel(title: "Pages") {
                    ScrollView {
                        VStack(spacing: 0) {
                            BarPanelRow(icon: "plus", label: model.addingPage ? "Adding a page…" : "Add page", value: "Needs a connection") {
                                if !busy, model.activePoints.isEmpty { panel = nil; model.addPage() }
                            }
                            ForEach(0..<model.pageCount, id: \.self) { index in
                                BarPanelRow(icon: "doc.text", label: "Page \(index + 1)", selected: index == model.pageIndex) {
                                    panel = nil
                                    model.goToPage(index)
                                }
                            }
                        }
                        .padding(.bottom, 8)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: min(CGFloat(model.pageCount + 1) * 52 + 8, 440))
                }
            case .pen:
                BarPanel(title: "Pen", scrollsWhenTall: true) { penControls(model, colors) }
            case .more:
                BarPanel(title: "More", scrollsWhenTall: true) {
                    switch model.syncState {
                    case .conflict:
                        BarPanelRow(icon: "arrow.clockwise", label: "Retry local", value: "Send this device's page") { if !busy { panel = nil; model.retryConflict() } }
                        BarPanelRow(icon: "icloud.and.arrow.down", label: "Reload server", value: "Use the server's page") { if !busy { panel = nil; model.reloadServerPage() } }
                    case .offline, .error:
                        BarPanelRow(icon: "arrow.clockwise", label: "Retry saving") { if !busy { panel = nil; model.retrySave() } }
                    default:
                        EmptyView()
                    }
                    if hasInk {
                        BarPanelRow(icon: "trash", label: "Clear this page", value: "Page \(model.pageIndex + 1)") {
                            if !busy { panel = nil; confirmClear = true }
                        }
                    }
                }
            case nil:
                strip(model, colors)
            }
            ShelfBar(
                onShelf: { leave(toShelf: true) },
                place: loaded ? BarAction(label: "Pages", icon: "rectangle.stack", selected: panel == .pages) { toggle(.pages) } : nil,
                fourth: loaded ? BarAction(label: "Pen", icon: "pencil", selected: panel == .pen) { toggle(.pen) } : nil,
                // More holds only what can be done now: a sync fix, or clearing a page with ink on it.
                onMore: loaded && (hasInk || model.hasProblem || panel == .more) ? { toggle(.more) } : nil,
                moreSelected: panel == .more
            )
        }
    }

    /// The strip above the bar: the time, the notebook and how it is saved on the left. On the right
    /// the page arrows, the page of the count, and Undo.
    private func strip(_ model: NotebookEditorModel, _ colors: AppColors) -> some View {
        let busy = model.busy
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                TimelineView(.everyMinute) { timeline in
                    Text("\(timeline.date.formatted(date: .omitted, time: .shortened)) · \(item.title.isEmpty ? "Notebook" : item.title) · \(model.syncLabel)")
                        .shelfText(.labelMedium).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, 8)
                        .accessibilityIdentifier("notebook-place")
                }
                if model.loaded {
                    stripIcon("arrow.backward", "Previous page", id: "notebook-previous", enabled: !busy && model.pageIndex > 0, colors) { model.previousPage() }
                    Text("\(model.pageIndex + 1) of \(model.pageCount)").shelfText(.labelMedium)
                        .accessibilityLabel("At page \(model.pageIndex + 1) of \(model.pageCount)")
                        .accessibilityIdentifier("notebook-page-count")
                    stripIcon("arrow.forward", "Next page", id: "notebook-next", enabled: !busy && model.pageIndex + 1 < model.pageCount, colors) { model.nextPage() }
                    let canUndo = !busy && !model.document.strokes.isEmpty
                    Button {
                        tracker?.touch()
                        model.undo()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.uturn.backward").font(.system(size: 14, weight: .medium))
                            Text("Undo").shelfText(.labelLarge)
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(canUndo ? colors.primary : colors.onSurface.opacity(0.38))
                    .disabled(!canUndo)
                    .accessibilityIdentifier("notebook-undo")
                }
            }
            if let message = model.message {
                Text(message).shelfText(.bodySmall).foregroundStyle(colors.error)
                    .padding(.trailing, 12).padding(.bottom, 6)
                    .accessibilityIdentifier("notebook-message")
            }
        }
        .padding(.leading, 16).padding(.trailing, 4).padding(.top, 4)
        .foregroundStyle(colors.onSurface)
        .background(colors.surfaceContainerLow.ignoresSafeArea(edges: .horizontal))
    }

    private func stripIcon(_ symbol: String, _ label: String, id: String, enabled: Bool, _ colors: AppColors, action: @escaping () -> Void) -> some View {
        Button {
            tracker?.touch()
            action()
        } label: {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? colors.onSurface : colors.onSurface.opacity(0.38))
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    /// The Pen panel: the same groups and chips as a reader's Display panel.
    private func penControls(_ model: NotebookEditorModel, _ colors: AppColors) -> some View {
        VStack(spacing: 14) {
            ReaderControlGroup(title: "Tool") {
                HStack(spacing: 8) {
                    ReaderChip(label: "Pen", selected: model.tool == .pen, fill: true) { model.setTool(.pen) }
                        .accessibilityIdentifier("pen-tool-pen")
                    ReaderChip(label: "Eraser", selected: model.tool == .eraser, fill: true) { model.setTool(.eraser) }
                        .accessibilityIdentifier("pen-tool-eraser")
                }
                Text("Double-tap the pencil to switch to the eraser.")
                    .shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant)
            }
            ReaderControlGroup(title: "Colour") {
                HStack(spacing: 12) {
                    ForEach(NotebookInk.penColors, id: \.hex) { entry in
                        let chosen = model.color == entry.hex
                        Button { model.setColor(entry.hex) } label: {
                            Circle().fill(Color(uiColor: NotebookInk.color(entry.hex)))
                                .overlay(Circle().strokeBorder(chosen ? colors.primary : colors.outline, lineWidth: chosen ? 3 : 1))
                                .frame(width: 40, height: 40)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Pen color \(entry.name)")
                        .accessibilityAddTraits(chosen ? [.isSelected] : [])
                        .accessibilityIdentifier("pen-color-\(entry.hex.dropFirst())")
                    }
                }
            }
            ReaderControlGroup(title: "Width") {
                HStack(spacing: 8) {
                    ForEach(NotebookInk.penWidths, id: \.label) { entry in
                        ReaderChip(label: entry.label, selected: model.width == entry.mm, fill: true) { model.setWidth(entry.mm) }
                            .accessibilityIdentifier("pen-width-\(entry.label.lowercased())")
                    }
                }
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 12)
    }
}

/// The ink view, fed from the editor's state. The stroke in progress is the view's own until the
/// touch lifts, so drawing never waits for a SwiftUI update.
private struct NotebookInkCanvas: UIViewRepresentable {
    let model: NotebookEditorModel
    let details: NotebookDetails
    let onPenDown: () -> Void
    let onInteraction: () -> Void

    private var paper: NotebookInkView.Paper {
        NotebookInkView.Paper(pageWidthMm: details.pageWidthMm, pageHeightMm: details.pageHeightMm, paperStyle: details.paperStyle,
                              lineSpacingMm: details.lineSpacingMm)
    }

    func makeUIView(context: Context) -> NotebookInkView {
        let view = NotebookInkView(paper: paper)
        let model = model
        view.onAppend = { model.appendPoints($0) }
        view.onCancel = { model.cancelStroke() }
        view.onFinish = { [weak view] in
            model.finishStroke()
            // The finished stroke is on the page before the next frame, with no gap.
            view?.strokes = model.document.strokes
        }
        view.onToolSwitch = { model.switchTool() }
        update(view)
        return view
    }

    func updateUIView(_ view: NotebookInkView, context: Context) { update(view) }

    private func update(_ view: NotebookInkView) {
        let model = model, onPenDown = onPenDown
        view.onBegin = { point, erases in
            onPenDown()
            model.beginStroke(point, eraser: erases)
        }
        view.onInteraction = onInteraction
        view.paper = paper
        view.strokes = model.document.strokes
        view.erasing = model.tool == .eraser
        view.colorHex = model.color
        view.widthMm = model.width
        view.describe(label: "Writable page \(model.pageIndex + 1) of \(model.pageCount)", busy: model.busy)
    }
}
