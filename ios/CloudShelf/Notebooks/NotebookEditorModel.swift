import Foundation
import Network
import Observation

/// What the editor needs from the draft store. Tests replace it to hold a reply back.
protocol NotebookPageRepository: AnyObject {
    func openPage(notebookID: String, pageIndex: Int, reloadDirty: Bool) async -> NotebookPageState
    /// Writes the page to its draft at once, with no network.
    @discardableResult func saveLocal(notebookID: String, pageIndex: Int, document: InkDocument) -> NotebookPageDraft
    /// Sends the draft with its stored ETag.
    func retrySave(notebookID: String, pageIndex: Int) async -> NotebookPageState
    func retryConflict(notebookID: String, pageIndex: Int) async -> NotebookPageState
    func addPage(notebookID: String) async -> Result<Int, NotebookAddPageError>
}

extension NotebookDraftStore: NotebookPageRepository {}

/// The editor's state and rules (Android's `NotebookViewModel`). Every finished stroke, undo and
/// clear is on disk before anything is sent. A reply for a page the user has left, or for an older
/// version of the page, changes nothing. A reply that lands while a stroke is being drawn leaves
/// that stroke alone.
@Observable
final class NotebookEditorModel {
    enum Tool: String { case pen, eraser }

    private(set) var details: NotebookDetails?
    private(set) var pageIndex = 0
    private(set) var pageCount = 1
    private(set) var document = InkDocument(strokes: [])
    private(set) var activePoints: [InkPoint] = []
    private(set) var activeTool = Tool.pen
    private(set) var tool = Tool.pen
    private(set) var color = NotebookInk.defaultColor
    private(set) var width = NotebookInk.defaultWidth
    private(set) var syncState = NotebookSyncState.saving
    private(set) var message: String?
    private(set) var addingPage = false
    private(set) var pageLoading = true

    @ObservationIgnored private let notebookID: String
    @ObservationIgnored private let repository: any NotebookPageRepository
    @ObservationIgnored private let lastViewedPage: (NotebookDetails) -> Int
    @ObservationIgnored private let onViewedPage: (NotebookDetails, Int) -> Void
    @ObservationIgnored private var documentVersion = 0
    @ObservationIgnored private var monitor: NWPathMonitor?

    var busy: Bool { pageLoading || addingPage }
    var loaded: Bool { details != nil }
    var hasProblem: Bool { [.conflict, .offline, .error].contains(syncState) }

    /// "Saved", "Saving…" and the rest, as the strip and the foot band show them.
    var syncLabel: String {
        switch syncState {
        case .offline: "Saved locally · Offline"
        case .saving: "Saving…"
        case .saved: "Saved"
        case .conflict: "Sync conflict"
        case .error: "Save error"
        }
    }

    var footLabel: String { loaded ? "Page \(pageIndex + 1) of \(pageCount) · \(syncLabel)" : "Opening…" }

    init(notebookID: String, repository: any NotebookPageRepository, lastViewedPage: @escaping (NotebookDetails) -> Int = { _ in 0 },
         onViewedPage: @escaping (NotebookDetails, Int) -> Void = { _, _ in }) {
        self.notebookID = notebookID
        self.repository = repository
        self.lastViewedPage = lastViewedPage
        self.onViewedPage = onViewedPage
    }

    /// Takes the notebook's details once and opens the page viewed last.
    func configure(_ details: NotebookDetails) {
        guard self.details == nil else { return }
        self.details = details
        pageCount = max(details.pageCount, 1)
        openPage(min(max(lastViewedPage(details), 0), pageCount - 1))
    }

    // MARK: Pen

    func setTool(_ tool: Tool) { self.tool = tool }

    /// Choosing a colour is choosing the pen.
    func setColor(_ color: String) {
        self.color = color
        tool = .pen
    }

    func setWidth(_ width: Double) { self.width = NotebookInk.clampedWidth(width) }

    /// Pencil double-tap: the other tool.
    func switchTool() { tool = tool == .pen ? .eraser : .pen }

    // MARK: Strokes

    func beginStroke(_ point: InkPoint, eraser: Bool = false) {
        guard !busy else { return }
        activePoints = [point]
        activeTool = eraser ? .eraser : tool
    }

    func appendPoints(_ points: [InkPoint]) {
        guard !busy, !activePoints.isEmpty, !points.isEmpty else { return }
        activePoints += points
    }

    func cancelStroke() {
        guard !busy else { return }
        activePoints = []
    }

    func finishStroke() {
        guard !busy, !activePoints.isEmpty else { return }
        let stroke = InkStroke(id: UUID().uuidString.lowercased(), tool: activeTool.rawValue, color: color, width: width, points: activePoints)
        persist(InkDocument(strokes: document.strokes + [stroke]))
    }

    /// Removes the page's last stroke, whoever drew it and whenever. An eraser stroke is a stroke.
    func undo() {
        guard !busy, !document.strokes.isEmpty else { return }
        persist(InkDocument(strokes: Array(document.strokes.dropLast())))
    }

    func clearPage() {
        guard !busy else { return }
        persist(InkDocument(strokes: []))
    }

    // MARK: Pages

    func previousPage() {
        if !busy, pageIndex > 0 { openPage(pageIndex - 1) }
    }

    func nextPage() {
        if !busy, pageIndex + 1 < pageCount { openPage(pageIndex + 1) }
    }

    func goToPage(_ index: Int) {
        if !busy, activePoints.isEmpty, (0..<pageCount).contains(index), index != pageIndex { openPage(index) }
    }

    func addPage() {
        // Navigation does not start while a stroke still owns the input.
        guard !busy, activePoints.isEmpty else { return }
        documentVersion += 1
        let version = documentVersion
        addingPage = true
        message = nil
        Task {
            let result = await repository.addPage(notebookID: notebookID)
            // A newer page or document owns the editor now: a late reply must not select its page.
            guard version == documentVersion, addingPage else { return }
            addingPage = false
            switch result {
            case .success(let index):
                pageCount = max(pageCount, index + 1)
                openPage(index)
            case .failure(let error):
                syncState = .offline
                message = error.message
            }
        }
    }

    // MARK: Sync fixes

    func retrySave() {
        guard !busy else { return }
        let page = pageIndex, version = documentVersion
        syncState = .saving
        message = nil
        Task { apply(await repository.retrySave(notebookID: notebookID, pageIndex: page), page: page, version: version) }
    }

    /// "Retry local": this device's page replaces the server's.
    func retryConflict() {
        guard !busy else { return }
        let page = pageIndex, version = documentVersion
        syncState = .saving
        message = nil
        Task { apply(await repository.retryConflict(notebookID: notebookID, pageIndex: page), page: page, version: version) }
    }

    /// "Reload server": the server's page replaces this device's.
    func reloadServerPage() {
        if !busy { openPage(pageIndex, reloadDirty: true) }
    }

    /// Sends a page saved offline again when the network comes back, while the editor is on screen.
    func startWatchingNetwork() {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in
                guard let self, self.syncState == .offline, self.loaded else { return }
                self.retrySave()
            }
        }
        monitor.start(queue: .global(qos: .utility))
        self.monitor = monitor
    }

    func stopWatchingNetwork() {
        monitor?.cancel()
        monitor = nil
    }

    // MARK: Steps

    private func openPage(_ index: Int, reloadDirty: Bool = false) {
        documentVersion += 1
        let version = documentVersion
        pageIndex = index
        document = InkDocument(strokes: [])
        activePoints = []
        syncState = .saving
        message = nil
        pageLoading = true
        // A failed write of the last page never stops or replaces the ink.
        if let details { onViewedPage(details, index) }
        Task { apply(await repository.openPage(notebookID: notebookID, pageIndex: index, reloadDirty: reloadDirty), page: index, version: version) }
    }

    private func persist(_ next: InkDocument) {
        guard !busy else { return }
        let page = pageIndex
        documentVersion += 1
        let version = documentVersion
        document = next
        activePoints = []
        syncState = .saving
        message = nil
        // On disk now, before anything can close the editor. Then it is sent.
        repository.saveLocal(notebookID: notebookID, pageIndex: page, document: next)
        Task { apply(await repository.retrySave(notebookID: notebookID, pageIndex: page), page: page, version: version) }
    }

    private func apply(_ state: NotebookPageState, page: Int, version: Int) {
        guard pageIndex == page, version == documentVersion else { return }
        document = state.document
        syncState = state.syncState
        message = state.message
        pageLoading = false
    }
}
