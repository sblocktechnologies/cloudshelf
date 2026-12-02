import Observation
import SwiftUI
import UIKit

/// Pen notes over a saved picture of a page (Android's `BookNoteActivity`). Annotations never change
/// the book or move when its text reflows.
///
/// The bar works as on Android's drawing screens: it shows when the note opens, the first stroke puts
/// it away, and the band at the foot brings it back. Nothing on the page itself opens chrome, so ink
/// never starts or stops by accident. There is no system Back here: Shelf and "Return to the book"
/// are the ways out.
struct PageNoteScreen: View {
    @State private var model: PageNoteModel
    @Environment(\.displayScale) private var displayScale
    @Environment(\.scenePhase) private var scenePhase

    init(noteID: String, onShelf: @escaping () -> Void, onClose: @escaping () -> Void) {
        _model = State(initialValue: PageNoteModel(noteID: noteID, onShelf: onShelf, onClose: onClose))
    }

    var body: some View {
        @Bindable var model = model
        let theme = model.theme
        ZStack(alignment: .bottom) {
            theme.page.ignoresSafeArea()
            if let note = model.note, let ink = model.ink {
                // The page keeps the room the reader had below it, so opening a note does not move it.
                let foot = PageNote.footBand(footPx: note.footPx, scale: displayScale)
                PageNoteInkCanvas(view: ink, erasing: model.erasing)
                    .id(ObjectIdentifier(ink))
                    .padding(.bottom, foot)
                    .ignoresSafeArea()
                footBand(note.placeLabel, theme: theme)
                    .frame(height: foot)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea()
                if model.barShown {
                    if model.panel != nil {
                        // Any touch outside an open panel closes it and does nothing else.
                        BarScrim { model.panel = nil }
                            .simultaneousGesture(DragGesture(minimumDistance: 0).onEnded { _ in model.panel = nil })
                    }
                    chrome(note, theme: theme)
                }
            }
            if let banner = model.banner {
                PageNoteBanner(text: banner.text)
                    .padding(.bottom, 132)
                    .task(id: banner.id) {
                        try? await Task.sleep(for: .seconds(banner.long ? 3.5 : 2))
                        if !Task.isCancelled { model.dismiss(banner) }
                    }
            }
        }
        .environment(\.readerChromeTheme, theme)
        .environment(\.appColors, AppColors(theme))
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear { model.start() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.pause() }
        }
        // Escape or a controller's B: Android's Back order on this screen.
        .onInputCommand { command in
            guard command == .back else { return false }
            model.back()
            return true
        }
        .sheet(item: $model.exportFile) { file in
            PageNoteExportPicker(url: file.url) { exported in model.exportFinished(file, exported: exported) }
                .ignoresSafeArea()
        }
    }

    /// The band under the page. It is never part of the page, so a tap here never draws.
    private func footBand(_ label: String, theme: ReaderTheme) -> some View {
        Button { model.barShown = true } label: {
            Text(label).shelfText(.labelMedium).lineLimit(1)
                .foregroundStyle(theme.ink.opacity(0.62))
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label). Show the bar")
        .accessibilityIdentifier("note-foot")
    }

    private func chrome(_ note: PageNote, theme: ReaderTheme) -> some View {
        VStack(spacing: 0) {
            switch model.panel {
            case .pages:
                BarPanel(title: "Saved pages") { savedPages(note) }
            case .pen:
                BarPanel(title: "Pen") {
                    ReaderControlGroup(title: "Tool") {
                        HStack(spacing: 8) {
                            ReaderChip(label: "Pen", selected: !model.erasing, fill: true) { model.erasing = false }
                            ReaderChip(label: "Eraser", selected: model.erasing, fill: true) { model.erasing = true }
                        }
                        Text("Double-tap the pencil to switch to the eraser.")
                            .shelfText(.bodySmall)
                            .foregroundStyle(Color(hex: theme.chrome.onSurfaceVariant))
                    }
                    .padding(.horizontal, 20).padding(.bottom, 12)
                }
            case .more:
                BarPanel(title: "More") {
                    BarPanelRow(icon: "doc.richtext", label: "Export as PDF", value: "This page and its notes") { model.exportPDF() }
                    BarPanelRow(icon: "book", label: "Return to the book") { model.returnToBook() }
                }
            case nil:
                placeStrip(note, theme: theme)
            }
            ShelfBar(
                onShelf: { model.openShelf() },
                place: BarAction(label: "Pages", icon: "photo.on.rectangle", selected: model.panel == .pages,
                                 description: "Saved pages") { model.toggle(.pages) },
                fourth: BarAction(label: "Pen", icon: "pencil", selected: model.panel == .pen) { model.toggle(.pen) },
                onMore: { model.toggle(.more) },
                moreSelected: model.panel == .more
            )
        }
    }

    /// The strip above the bar: the time and the place on the left, Undo on the right.
    private func placeStrip(_ note: PageNote, theme: ReaderTheme) -> some View {
        let colors = theme.chrome
        let enabled = model.strokeCount > 0
        return HStack(spacing: 0) {
            TimelineView(.everyMinute) { timeline in
                Text("\(timeline.date.formatted(date: .omitted, time: .shortened)) · \(note.title ?? "") · \(note.placeLabel)")
                    .shelfText(.labelMedium).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 8)
            }
            Button { model.undo() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.uturn.backward").font(.system(size: 14, weight: .medium))
                    Text("Undo").shelfText(.labelLarge)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(enabled ? Color(hex: colors.primary) : Color(hex: colors.onSurface).opacity(0.38))
            .disabled(!enabled)
            .accessibilityIdentifier("note-undo")
        }
        .padding(.leading, 16).padding(.trailing, 4).padding(.top, 4)
        .foregroundStyle(Color(hex: colors.onSurface))
        .background(Color(hex: colors.surfaceContainerLow).ignoresSafeArea(edges: .horizontal))
    }

    /// This book's saved pages in book order. The list scrolls only when it is taller than 440 pt.
    private func savedPages(_ note: PageNote) -> some View {
        let rows = VStack(alignment: .leading, spacing: 0) {
            if let pages = model.savedPages {
                ForEach(pages, id: \.id) { page in
                    BarPanelRow(icon: "doc.text", label: page.listLabel, value: page.strokeCountLabel, selected: page.id == note.id) {
                        model.choose(page)
                    }
                }
            } else {
                Text("Finding saved pages…").shelfText(.bodyMedium)
                    .padding(.horizontal, 20).padding(.vertical, 12)
            }
        }
        .padding(.bottom, 8)
        return ViewThatFits(in: .vertical) {
            rows
            ScrollView { rows }
        }
        .frame(maxHeight: 440)
    }
}

/// What Back does on the note screen, one step at a time.
nonisolated enum PageNoteBack: Equatable {
    case closePanel, hideBar, leave

    static func step(panelOpen: Bool, barShown: Bool) -> PageNoteBack {
        panelOpen ? .closePanel : barShown ? .hideBar : .leave
    }
}

/// The note screen's state: the open note, its ink view, the bar and the panels.
@Observable
private final class PageNoteModel {
    enum Panel { case pages, pen, more }

    struct Banner: Equatable {
        let id = UUID()
        let text: String
        let long: Bool
    }

    struct ExportFile: Identifiable {
        let id = UUID()
        let url: URL
    }

    private(set) var note: PageNote?
    private(set) var ink: PageNoteInkView?
    /// The note keeps the theme it was captured in, so ink and paper match its picture.
    private(set) var theme = ReaderTheme.paper
    var barShown = true
    var panel: Panel?
    var erasing = false
    private(set) var strokeCount = 0
    private(set) var savedPages: [PageNote]?
    private(set) var banner: Banner?
    var exportFile: ExportFile?

    @ObservationIgnored private let firstID: String
    @ObservationIgnored private let onShelf: () -> Void
    @ObservationIgnored private let onClose: () -> Void
    @ObservationIgnored private var started = false

    init(noteID: String, onShelf: @escaping () -> Void, onClose: @escaping () -> Void) {
        firstID = noteID
        self.onShelf = onShelf
        self.onClose = onClose
    }

    func start() {
        guard !started else { return }
        started = true
        // An id that is not a note id closes the screen without a word.
        guard PageNoteStore.isValidID(firstID) else { onClose(); return }
        open(firstID)
    }

    /// Shows a note, with the bar up and the pen chosen, as a freshly opened note screen has them.
    private func open(_ id: String) {
        do {
            // Read behind any save still queued for this note.
            let note = try PageNoteStore.writer.sync { try PageNoteStore.load(id: id) }
            guard let image = UIImage(contentsOfFile: note.imageURL.path), image.cgImage != nil else {
                throw PageNoteError(message: "The page picture cannot be read.")
            }
            let theme = ReaderTheme(rawValue: note.theme) ?? .paper
            let view = PageNoteInkView(image: image, strokes: note.strokes, inkColor: UIColor(theme.ink), pageColor: UIColor(theme.page))
            // The first stroke puts the bar away, as a page turn does in a reader.
            view.onPenDown = { [weak self] in
                self?.barShown = false
                self?.panel = nil
            }
            view.onChange = { [weak self] in
                self?.save()
                self?.strokeCount = self?.ink?.strokes.count ?? 0
            }
            view.onToolSwitch = { [weak self] in self?.erasing.toggle() }
            self.note = note
            self.theme = theme
            ink = view
            strokeCount = note.strokes.count
            barShown = true
            panel = nil
            erasing = false
            savedPages = nil
        } catch {
            note = nil
            ink = nil
            show("Cannot open this saved page: \(PageNoteStore.message(error))", long: true)
            // The message is part of this screen, so it stays up while the message can be read.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3.5))
                self?.onClose()
            }
        }
    }

    /// Queues the whole note behind earlier saves. Finished strokes never change, so the copy is safe.
    func save() {
        guard var note, let ink else { return }
        note.strokes = ink.strokes
        self.note = note
        PageNoteStore.enqueueSave(note) { [weak self] message in
            self?.show("Notes could not be saved: \(message)", long: true)
        }
    }

    func pause() {
        guard let ink else { return }
        ink.finishStroke()
        save()
    }

    func undo() { ink?.undo() }

    func toggle(_ target: Panel) {
        panel = panel == target ? nil : target
        if panel == .pages { loadSavedPages() }
    }

    private func loadSavedPages() {
        savedPages = nil
        save()
        guard let note else { return }
        PageNoteStore.enqueueNotes(forBook: note.bookID) { [weak self] pages in self?.savedPages = pages }
    }

    /// Another saved page opens in this one's place, after this one is saved.
    func choose(_ page: PageNote) {
        panel = nil
        guard page.id != note?.id else { return }
        save()
        open(page.id)
    }

    func openShelf() {
        save()
        onShelf()
    }

    func returnToBook() {
        save()
        onClose()
    }

    /// Back closes a panel, then the bar, then the note (`NoteChrome`'s two `BackHandler`s).
    func back() {
        switch PageNoteBack.step(panelOpen: panel != nil, barShown: barShown) {
        case .closePanel: panel = nil
        case .hideBar: barShown = false
        case .leave: returnToBook()
        }
    }

    func exportPDF() {
        panel = nil
        guard let note, let ink else { return }
        save()
        do {
            exportFile = ExportFile(url: try Self.renderPDF(note: note, image: ink.image, strokes: ink.strokes, theme: theme))
        } catch {
            show("Could not export PDF: \(PageNoteStore.message(error))", long: true)
        }
    }

    func exportFinished(_ file: ExportFile, exported: Bool) {
        exportFile = nil
        try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
        if exported { show("Annotated PDF exported", long: false) }
    }

    func dismiss(_ shown: Banner) {
        if banner == shown { banner = nil }
    }

    private func show(_ text: String, long: Bool) { banner = Banner(text: text, long: long) }

    /// One A4 page: the page colour, the picture and its ink inside the margins, and a caption below.
    private static func renderPDF(note: PageNote, image: UIImage, strokes: [[CGPoint]], theme: ReaderTheme) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("page-note-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(note.exportFileName)
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        try UIGraphicsPDFRenderer(bounds: page).writePDF(to: url) { context in
            context.beginPage()
            PageNoteInkView.drawDocument(image: image, strokes: strokes, inkColor: UIColor(theme.ink), pageColor: UIColor(theme.page),
                                         in: context.cgContext, page: page, bounds: CGRect(x: 20, y: 20, width: 555, height: 786))
            // Android places the caption by its baseline, at y 825.
            let font = UIFont.systemFont(ofSize: 9)
            (note.exportCaption as NSString).draw(at: CGPoint(x: 20, y: 825 - font.ascender), withAttributes: [
                .font: font, .foregroundColor: UIColor(red: 0x44 / 255, green: 0x44 / 255, blue: 0x44 / 255, alpha: 1),
            ])
        }
        return url
    }
}

/// A short message that goes away by itself, where Android shows a toast.
private struct PageNoteBanner: View {
    let text: String

    var body: some View {
        Text(text).shelfText(.bodyMedium)
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 20))
            .padding(.horizontal, 24)
            .allowsHitTesting(false)
            .accessibilityIdentifier("note-banner")
    }
}

/// The system's "save to a place" picker for the exported PDF. `onDone` says whether a place was picked.
private struct PageNoteExportPicker: UIViewControllerRepresentable {
    let url: URL
    let onDone: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onDone: (Bool) -> Void

        init(onDone: @escaping (Bool) -> Void) { self.onDone = onDone }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { onDone(true) }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onDone(false) }
    }
}
