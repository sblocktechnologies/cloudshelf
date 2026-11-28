import SwiftUI

enum InkTool: String, CaseIterable, Identifiable {
    case pen, highlighter, eraser
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .pen: "pencil.tip"
        case .highlighter: "highlighter"
        case .eraser: "eraser"
        }
    }
}

@Observable
final class NotebookEditor {
    enum SyncState: String { case loading = "Loading", saved = "Saved", saving = "Saving", conflict = "Sync conflict", error = "Save error" }

    let item: MediaItem
    weak var app: AppModel?
    var pageIndex = 0
    var pageCount: Int
    var strokes: [InkStroke] = []
    var active: InkStroke?
    var tool = InkTool.pen
    var color = "#18332A"
    var width = 1.5
    var state = SyncState.loading
    var errorText: String?
    private var etag: String?
    private var dirty = false
    private var saveTask: Task<Void, Never>?
    private var undoStack: [[InkStroke]] = []

    init(item: MediaItem) {
        self.item = item
        pageCount = max(item.media?.notebook?.pageCount ?? 1, 1)
    }

    var details: NotebookDetails? { item.media?.notebook }

    func load(page: Int) async {
        await flush()
        guard let client = app?.client else { return }
        pageIndex = min(max(page, 0), pageCount - 1)
        state = .loading
        strokes = []
        undoStack = []
        do {
            let (data, response) = try await client.data(for: client.request(client.url("/api/v1/notebooks/\(item.id)/pages/\(pageIndex)")))
            etag = response.value(forHTTPHeaderField: "ETag")
            strokes = try JSONDecoder().decode(Envelope<NotebookPage>.self, from: data).data.ink.strokes
            state = .saved
        } catch {
            state = .error
            errorText = error.localizedDescription
        }
        UserDefaults.standard.set(pageIndex, forKey: "notebook.page.\(item.id)")
    }

    func begin(_ point: InkPoint, eraser: Bool) {
        active = InkStroke(id: UUID().uuidString.lowercased(), tool: eraser ? InkTool.eraser.rawValue : tool.rawValue,
                           color: color, width: tool == .highlighter && !eraser ? max(width, 4) : width, points: [point])
    }

    func extend(_ point: InkPoint) {
        guard var stroke = active else { return }
        if let last = stroke.points.last, hypot(last.x - point.x, last.y - point.y) < 0.15 { return }
        stroke.points.append(point)
        active = stroke
    }

    func end() {
        guard let stroke = active else { return }
        active = nil
        undoStack.append(strokes)
        strokes.append(stroke)
        markDirty()
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        strokes = previous
        markDirty()
    }

    func clearPage() {
        undoStack.append(strokes)
        strokes = []
        markDirty()
    }

    private func markDirty() {
        dirty = true
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            await flush()
        }
    }

    /// Writes the full page with If-Match. A stale ETag is a conflict the user resolves by reloading.
    func flush() async {
        guard dirty, state != .conflict, let client = app?.client, let etag else { return }
        state = .saving
        var request = client.request(client.url("/api/v1/notebooks/\(item.id)/pages/\(pageIndex)"), method: "PUT")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(etag, forHTTPHeaderField: "If-Match")
        do {
            request.httpBody = try JSONEncoder().encode(InkDocument(strokes: strokes))
            let (_, response) = try await client.data(for: request)
            self.etag = response.value(forHTTPHeaderField: "ETag") ?? etag
            dirty = false
            state = .saved
        } catch let error as APIError where error.statusCode == 412 {
            state = .conflict
            errorText = "This page changed on another device. Reload it to continue."
        } catch {
            state = .error
            errorText = error.localizedDescription
        }
    }

    func reload() async {
        dirty = false
        state = .loading
        await load(page: pageIndex)
    }

    func addPage() async {
        await flush()
        guard let client = app?.client else { return }
        do {
            try await client.send("POST", "/api/v1/notebooks/\(item.id)/pages")
            pageCount += 1
            await load(page: pageCount - 1)
        } catch {
            errorText = error.localizedDescription
        }
    }
}

struct NotebookView: View {
    let item: MediaItem
    @Environment(AppModel.self) private var app
    @State private var editor: NotebookEditor
    @State private var tracker: ActiveUseTracker?

    init(item: MediaItem) {
        self.item = item
        _editor = State(initialValue: NotebookEditor(item: item))
    }

    private let palette = ["#18332A", "#1D1D1F", "#2A4D8F", "#A23B2C", "#7A4FA0", "#F4D03FAA"]

    var body: some View {
        VStack(spacing: 0) {
            if let details = editor.details {
                GeometryReader { geo in
                    let aspect = details.pageWidthMm / details.pageHeightMm
                    let height = min(geo.size.height - 24, (geo.size.width - 24) / aspect)
                    NotebookCanvas(editor: editor, details: details)
                        .frame(width: height * aspect, height: height)
                        .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(12)
            }
            HStack(spacing: 14) {
                Button { Task { await editor.load(page: editor.pageIndex - 1) } } label: { Image(systemName: "chevron.left") }
                    .disabled(editor.pageIndex == 0)
                Text("Page \(editor.pageIndex + 1) of \(editor.pageCount)").monospacedDigit()
                Button { Task { await editor.load(page: editor.pageIndex + 1) } } label: { Image(systemName: "chevron.right") }
                    .disabled(editor.pageIndex + 1 >= editor.pageCount)
                Button("Add Page") { Task { await editor.addPage() } }
                Spacer()
                Text(editor.state.rawValue)
                    .foregroundStyle(editor.state == .saved ? Theme.offline : editor.state == .conflict || editor.state == .error ? .orange : .secondary)
                    .help(editor.errorText ?? "")
                if editor.state == .conflict {
                    Button("Reload Page") { Task { await editor.reload() } }
                }
            }
            .padding(12)
            .background(.bar)
        }
        .background(Color(white: 0.12))
        .toolbar {
            Picker("Tool", selection: $editor.tool) {
                ForEach(InkTool.allCases) { Label($0.rawValue.capitalized, systemImage: $0.symbol).tag($0) }
            }
            .pickerStyle(.segmented)
            ForEach(palette, id: \.self) { hex in
                Button { editor.color = hex; if editor.tool == .eraser { editor.tool = .pen } } label: {
                    Circle().fill(Color(hex: hex)).frame(width: 16, height: 16)
                        .overlay(Circle().strokeBorder(editor.color == hex ? Theme.gold : .clear, lineWidth: 2))
                }
                .buttonStyle(.plain)
            }
            Slider(value: $editor.width, in: 0.5...8) { Text("Width") }.frame(width: 90)
            Button { editor.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .keyboardShortcut("z")
        }
        .task {
            tracker = ActiveUseTracker(app: app, itemID: item.id, kind: .create)
            tracker?.start()
            editor.app = app
            app.recents.record(item.id)
            await editor.load(page: UserDefaults.standard.integer(forKey: "notebook.page.\(item.id)"))
        }
        .onDisappear { Task { await editor.flush() }; tracker?.stop() }
        .onChange(of: editor.strokes.count) { tracker?.touch() }
    }
}

struct NotebookCanvas: View {
    let editor: NotebookEditor
    let details: NotebookDetails

    var body: some View {
        GeometryReader { geo in
            let scale = geo.size.width / details.pageWidthMm
            ZStack {
                Canvas { context, size in drawPaper(context, size: size, scale: scale) }
                Canvas { context, size in
                    for stroke in editor.strokes + (editor.active.map { [$0] } ?? []) {
                        draw(stroke, in: &context, scale: scale)
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let point = InkPoint(x: clamp(value.location.x / scale, details.pageWidthMm),
                                         y: clamp(value.location.y / scale, details.pageHeightMm),
                                         pressure: currentPressure())
                    if editor.active == nil {
                        editor.begin(point, eraser: NSEvent.modifierFlags.contains(.option) || editor.tool == .eraser)
                    } else {
                        editor.extend(point)
                    }
                }
                .onEnded { _ in editor.end() })
        }
    }

    private func clamp(_ v: Double, _ max: Double) -> Double { min(Swift.max(v, 0), max) }

    /// Tablet pressure when a stylus is used, otherwise a steady mid value.
    private func currentPressure() -> Double {
        if let event = NSApp.currentEvent, event.subtype == .tabletPoint, event.pressure > 0 { return Double(event.pressure) }
        return 0.6
    }

    private func drawPaper(_ context: GraphicsContext, size: CGSize, scale: Double) {
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.98, green: 0.97, blue: 0.94)))
        let spacing = (details.lineSpacingMm ?? 7) * scale
        let line = Color(red: 0.55, green: 0.66, blue: 0.8).opacity(0.45)
        switch details.paperStyle {
        case "ruled":
            var y = spacing * 2
            while y < size.height {
                context.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) }, with: .color(line), lineWidth: 1)
                y += spacing
            }
        case "grid":
            var y = spacing
            while y < size.height {
                context.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) }, with: .color(line), lineWidth: 1)
                y += spacing
            }
            var x = spacing
            while x < size.width {
                context.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) }, with: .color(line), lineWidth: 1)
                x += spacing
            }
        case "dotted":
            var y = spacing
            while y < size.height {
                var x = spacing
                while x < size.width {
                    context.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)), with: .color(line))
                    x += spacing
                }
                y += spacing
            }
        default:
            break
        }
    }

    private func draw(_ stroke: InkStroke, in context: inout GraphicsContext, scale: Double) {
        guard let first = stroke.points.first else { return }
        var layer = context
        if stroke.tool == InkTool.eraser.rawValue { layer.blendMode = .clear }
        let color = stroke.tool == InkTool.eraser.rawValue ? Color.black : Color(hex: stroke.color)
        func width(_ p: InkPoint) -> Double { max(stroke.width * scale * (0.45 + (p.pressure ?? 1) * 0.55), 1) }
        func point(_ p: InkPoint) -> CGPoint { CGPoint(x: p.x * scale, y: p.y * scale) }
        if stroke.points.count == 1 {
            let w = width(first)
            layer.fill(Path(ellipseIn: CGRect(x: point(first).x - w / 2, y: point(first).y - w / 2, width: w, height: w)), with: .color(color))
            return
        }
        for (a, b) in zip(stroke.points, stroke.points.dropFirst()) {
            let path = Path { $0.move(to: point(a)); $0.addLine(to: point(b)) }
            layer.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: (width(a) + width(b)) / 2, lineCap: .round))
        }
    }
}
