import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import CloudShelf

/// Ink geometry and the stored format, against Android's `NotebookInkTest` and `InkJson`.
struct NotebookInkTests {
    @Test func pointerCoordinatesNormalizeToPageMillimetresAndClampPressure() {
        let point = NotebookInk.normalize(x: 50, y: 25, canvasWidth: 100, canvasHeight: 100, pageWidthMm: 200, pageHeightMm: 300, pressure: 1.4)
        #expect(abs(point.x - 100) < 0.001 && abs(point.y - 75) < 0.001 && point.pressure == 1)
        #expect(NotebookInk.normalize(x: 0, y: 0, canvasWidth: 0, canvasHeight: 0, pageWidthMm: 200, pageHeightMm: 300, pressure: .nan).pressure == nil)
        let outside = NotebookInk.normalize(x: -5, y: 900, canvasWidth: 100, canvasHeight: 100, pageWidthMm: 200, pageHeightMm: 300, pressure: nil)
        #expect(outside.x == 0 && outside.y == 300 && outside.pressure == nil)
    }

    /// Android's pointer rule: one pointer draws, a second one cancels, whatever the first was.
    @Test func onlyASinglePointerStartsAStrokeAndTheBusyPageIsDisabled() {
        #expect(NotebookInk.startsStroke(tracking: false, touchesDown: 1))
        #expect(!NotebookInk.startsStroke(tracking: true, touchesDown: 2))
        #expect(!NotebookInk.startsStroke(tracking: false, touchesDown: 2))
        #expect(!NotebookInk.startsStroke(tracking: true, touchesDown: 1))
        #expect(NotebookInk.pageTraits(busy: true).contains(.notEnabled))
        #expect(!NotebookInk.pageTraits(busy: false).contains(.notEnabled))
        #expect(NotebookInk.pageTraits(busy: true).contains(.allowsDirectInteraction))
    }

    @Test func paperGeometryUsesConfiguredMillimetreSpacing() {
        #expect(NotebookInk.paperLines(lengthMm: 30, spacingMm: 7) == [7, 14, 21, 28])
        #expect(abs(NotebookInk.aspectRatio(widthMm: 148, heightMm: 210) - 148.0 / 210.0) < 0.0001)
        #expect(NotebookInk.paperLines(lengthMm: 30, spacingMm: 0).isEmpty)
        #expect(abs(NotebookInk.aspectRatio(widthMm: 0, heightMm: 0) - 210.0 / 297.0) < 0.0001)
    }

    @Test func penValuesAreAndroids() {
        #expect(NotebookInk.penColors.map(\.hex) == ["#18332A", "#1D4ED8", "#B91C1C", "#111111"])
        #expect(NotebookInk.penWidths.map(\.mm) == [1, 1.5, 3])
        #expect(NotebookInk.clampedWidth(0.1) == 0.5 && NotebookInk.clampedWidth(20) == 8 && NotebookInk.clampedWidth(1.5) == 1.5)
        // Width in pixels: stroke width times scale times (0.45 + pressure x 0.55), never under one pixel.
        #expect(abs(NotebookInk.width(strokeMm: 1.5, pxPerMm: 4, pressure: 1) - 6) < 0.0001)
        #expect(abs(NotebookInk.width(strokeMm: 1.5, pxPerMm: 4, pressure: 0) - 2.7) < 0.0001)
        #expect(abs(NotebookInk.width(strokeMm: 1.5, pxPerMm: 4, pressure: nil) - 6) < 0.0001)
        #expect(NotebookInk.width(strokeMm: 0.5, pxPerMm: 0.5, pressure: 0) == 1)
    }

    @Test func coloursParseAsAndroidDoes() {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        NotebookInk.color("#18332A").getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        #expect(Int((red * 255).rounded()) == 0x18 && Int((green * 255).rounded()) == 0x33 && Int((blue * 255).rounded()) == 0x2A && alpha == 1)
        // Eight digits have the alpha first.
        NotebookInk.color("#80FF0000").getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        #expect(red == 1 && green == 0 && blue == 0 && abs(alpha - 128.0 / 255.0) < 0.001)
        NotebookInk.color("nonsense").getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        #expect(red == 0 && green == 0 && blue == 0 && alpha == 1)
    }

    /// The body `CloudShelfApiNotebookTest` sends: `InkStroke(id = "stroke", width = 1.5f, points = [InkPoint(12.4f, 31.8f, .65f)])`.
    @Test func encodedPageIsByteForByteWhatAndroidWrites() {
        let stroke = InkStroke(id: "stroke", tool: "pen", color: "#18332A", width: 1.5,
                               points: [InkPoint(x: Double(Float(12.4)), y: Double(Float(31.8)), pressure: Double(Float(0.65)))])
        #expect(NotebookInkJSON.encode(InkDocument(strokes: [stroke]))
            == ##"{"strokes":[{"id":"stroke","tool":"pen","color":"#18332A","width":1.5,"points":[{"x":12.399999618530273,"y":31.799999237060547,"pressure":0.6499999761581421}]}]}"##)
        #expect(NotebookInkJSON.encode(InkDocument(strokes: [])) == #"{"strokes":[]}"#)
        // A point with no pressure has no member, and whole numbers have no fraction.
        let plain = InkStroke(id: "a/b", tool: "eraser", color: "#111111", width: 3, points: [InkPoint(x: 1, y: 148, pressure: nil), InkPoint(x: 0, y: 0.5, pressure: 1)])
        #expect(NotebookInkJSON.encode(InkDocument(strokes: [plain]))
            == ##"{"strokes":[{"id":"a\/b","tool":"eraser","color":"#111111","width":3,"points":[{"x":1,"y":148},{"x":0,"y":0.5,"pressure":1}]}]}"##)
    }

    @Test func numbersPrintAsJavaPrintsADouble() {
        #expect(NotebookInkJSON.number(1.5) == "1.5")
        #expect(NotebookInkJSON.number(210) == "210")
        // A double that is not a float value is written as the float Android would hold.
        #expect(NotebookInkJSON.number(12.4) == "12.399999618530273")
        #expect(NotebookInkJSON.number(0.001) == "0.0010000000474974513")
        #expect(NotebookInkJSON.number(0.0001) == "9.999999747378752E-5")
        #expect(NotebookInkJSON.number(Double(Float(0.00048828125))) == "4.8828125E-4")
        #expect(NotebookInkJSON.number(Double(Float(0.5) / 1024 / 1024)) == "4.76837158203125E-7")
        #expect(NotebookInkJSON.number(12_345_678.5) == "1.2345678E7" || NotebookInkJSON.number(12_345_678.5) == "12345678")
        #expect(NotebookInkJSON.number(-2.25) == "-2.25")
        #expect(NotebookInkJSON.number(.nan) == "0")
    }

    @Test func aPageRoundTripsUnchanged() {
        let json = ##"{"strokes":[{"id":"3f0c1b0e-7c55-4d1a-9a0e-2f6d2f1c9b11","tool":"pen","color":"#18332A","width":1.5,"points":[{"x":12.399999618530273,"y":31.799999237060547,"pressure":0.6499999761581421},{"x":12.899999618530273,"y":32.099998474121094}]},{"id":"e","tool":"eraser","color":"#1D4ED8","width":3,"points":[{"x":5,"y":5,"pressure":1}]}]}"##
        let document = NotebookInkJSON.decode(json)
        #expect(document.strokes.count == 2 && document.strokes[0].points[1].pressure == nil && document.strokes[1].tool == "eraser")
        #expect(NotebookInkJSON.encode(document) == json)
    }

    /// Pixels of the ink layer after drawing, as premultiplied RGBA.
    private func render(_ strokes: [InkStroke], side: Int = 100) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            NotebookInk.draw(strokes, in: context, size: CGSize(width: side, height: side), pageWidthMm: 100, pageHeightMm: 100, scale: 1)
        }
        return pixels
    }

    private func alpha(_ pixels: [UInt8], x: Int, y: Int, side: Int = 100) -> UInt8 { pixels[(y * side + x) * 4 + 3] }

    @Test func eraserClearsInkAndLaterInkShowsOverIt() {
        let line = InkStroke(id: "l", tool: "pen", color: "#111111", width: 6, points: [InkPoint(x: 10, y: 50, pressure: 1), InkPoint(x: 90, y: 50, pressure: 1)])
        let eraser = InkStroke(id: "e", tool: "eraser", color: "#111111", width: 20, points: [InkPoint(x: 50, y: 40, pressure: 1), InkPoint(x: 50, y: 60, pressure: 1)])
        let dot = InkStroke(id: "d", tool: "highlighter", color: "#B91C1C", width: 4, points: [InkPoint(x: 50, y: 50, pressure: 1)])
        let drawn = render([line])
        #expect(alpha(drawn, x: 50, y: 50) == 255 && alpha(drawn, x: 20, y: 50) == 255 && alpha(drawn, x: 50, y: 20) == 0)
        let erased = render([line, eraser])
        #expect(alpha(erased, x: 50, y: 50) == 0 && alpha(erased, x: 20, y: 50) == 255)
        // Order matters: ink after the eraser shows. Undo of the eraser stroke brings the line back.
        #expect(alpha(render([line, eraser, dot]), x: 50, y: 50) == 255)
        #expect(render(Array([line, eraser].dropLast())) == drawn)
    }
}

/// A repository that answers only when the test lets it.
private final class GatedRepository: NotebookPageRepository {
    var pages: [Int: InkDocument] = [:]
    var saved: [(page: Int, document: InkDocument)] = []
    var sendResult: NotebookSyncState = .saved
    var holdSends = false
    var holdOpens = false
    var holdAdds = false
    var addResult: Result<Int, NotebookAddPageError> = .success(1)
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var opened: [Int] = []
    /// Requests that have arrived and wait for `release`.
    var waitingCount: Int { waiting.count }

    func release() {
        let all = waiting
        waiting = []
        all.forEach { $0.resume() }
    }

    private func hold(_ held: Bool) async {
        if held { await withCheckedContinuation { waiting.append($0) } }
    }

    func openPage(notebookID: String, pageIndex: Int, reloadDirty: Bool) async -> NotebookPageState {
        opened.append(pageIndex)
        await hold(holdOpens)
        return NotebookPageState(document: pages[pageIndex] ?? InkDocument(strokes: []), syncState: .saved)
    }

    func saveLocal(notebookID: String, pageIndex: Int, document: InkDocument) -> NotebookPageDraft {
        saved.append((pageIndex, document))
        pages[pageIndex] = document
        return NotebookPageDraft(notebookId: notebookID, pageIndex: pageIndex, pageJson: NotebookInkJSON.encode(document), serverRevision: 1,
                                 serverEtag: "e", dirty: true, updatedAt: Int64(saved.count))
    }

    func retrySave(notebookID: String, pageIndex: Int) async -> NotebookPageState {
        let sent = pages[pageIndex] ?? InkDocument(strokes: [])
        await hold(holdSends)
        return NotebookPageState(document: sent, syncState: sendResult, message: sendResult == .offline ? "Saved locally. offline" : nil)
    }

    func retryConflict(notebookID: String, pageIndex: Int) async -> NotebookPageState {
        NotebookPageState(document: pages[pageIndex] ?? InkDocument(strokes: []), syncState: .saved)
    }

    func addPage(notebookID: String) async -> Result<Int, NotebookAddPageError> {
        await hold(holdAdds)
        return addResult
    }
}

/// The editor's rules, against Android's `NotebookConcurrencyTest` and `NotebookViewModel`.
@MainActor
struct NotebookEditorModelTests {
    private func details(pageCount: Int = 1) throws -> NotebookDetails {
        try JSONDecoder().decode(NotebookDetails.self, from: Data(#"{"pageWidthMm":148,"pageHeightMm":210,"paperStyle":"ruled","lineSpacingMm":7,"pageCount":\#(pageCount)}"#.utf8))
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { await Task.yield(); try? await Task.sleep(for: .milliseconds(2)) }
    }

    private func point(_ value: Double) -> InkPoint { InkPoint(x: value, y: value, pressure: 1) }

    @Test func delayedSaveCompletionPreservesNewActiveStroke() async throws {
        let repository = GatedRepository()
        let model = NotebookEditorModel(notebookID: "note", repository: repository)
        model.configure(try details())
        await settle { !model.pageLoading }
        repository.holdSends = true
        model.beginStroke(point(1))
        model.finishStroke()
        // On disk before anything is sent.
        #expect(repository.saved.count == 1 && model.syncState == .saving && model.document.strokes.count == 1)
        model.beginStroke(point(9))
        await settle { repository.waitingCount > 0 }
        repository.release()
        await settle { model.syncState == .saved }
        #expect(model.syncState == .saved && model.activePoints == [point(9)])
    }

    @Test func delayedOfflineSaveRemainsRetryableAfterAnotherStrokeIsCancelled() async throws {
        let repository = GatedRepository()
        let model = NotebookEditorModel(notebookID: "note", repository: repository)
        model.configure(try details())
        await settle { !model.pageLoading }
        repository.holdSends = true
        repository.sendResult = .offline
        model.beginStroke(point(1))
        model.finishStroke()
        model.beginStroke(point(9))
        model.cancelStroke()
        await settle { repository.waitingCount > 0 }
        repository.release()
        await settle { model.syncState == .offline }
        #expect(model.syncState == .offline && model.hasProblem && model.activePoints.isEmpty && model.document.strokes.count == 1)
        #expect(model.syncLabel == "Saved locally · Offline")
        repository.holdSends = false
        repository.sendResult = .saved
        model.retrySave()
        await settle { model.syncState == .saved }
        #expect(model.syncState == .saved)
    }

    @Test func pageNavigationBlanksAndBlocksMutationUntilDestinationLoads() async throws {
        let repository = GatedRepository()
        repository.pages[1] = InkDocument(strokes: [InkStroke(id: "server", tool: "pen", color: "#18332A", width: 1.5, points: [point(3)])])
        let model = NotebookEditorModel(notebookID: "note", repository: repository)
        model.configure(try details(pageCount: 2))
        await settle { !model.pageLoading }
        model.beginStroke(point(1))
        model.finishStroke()
        await settle { model.syncState == .saved }
        repository.holdOpens = true
        model.nextPage()
        #expect(model.pageIndex == 1 && model.pageLoading && model.document.strokes.isEmpty && model.syncState == .saving)
        // Nothing can be drawn, undone, cleared or opened while the page loads.
        model.beginStroke(point(5))
        model.finishStroke()
        model.undo()
        model.clearPage()
        model.previousPage()
        #expect(model.activePoints.isEmpty && repository.saved.count == 1 && model.pageIndex == 1)
        await settle { repository.waitingCount > 0 }
        repository.release()
        await settle { !model.pageLoading }
        #expect(model.document.strokes.map(\.id) == ["server"] && model.footLabel == "Page 2 of 2 · Saved")
    }

    @Test func aReplyForAPageAlreadyLeftIsIgnored() async throws {
        let repository = GatedRepository()
        repository.pages[0] = InkDocument(strokes: [InkStroke(id: "zero", tool: "pen", color: "#18332A", width: 1.5, points: [point(3)])])
        let model = NotebookEditorModel(notebookID: "note", repository: repository)
        model.configure(try details(pageCount: 2))
        await settle { !model.pageLoading }
        repository.holdSends = true
        model.beginStroke(point(1))
        model.finishStroke()
        repository.holdOpens = false
        model.nextPage()
        await settle { !model.pageLoading && model.pageIndex == 1 }
        await settle { repository.waitingCount > 0 }
        repository.release()
        await settle { false }
        // The late save reply for page 1 did not put its strokes on page 2.
        #expect(model.pageIndex == 1 && model.document.strokes.isEmpty)
    }

    @Test func delayedAddPageBlocksDrawingAndNavigationUntilTheNewPageLoads() async throws {
        let repository = GatedRepository()
        repository.holdAdds = true
        let model = NotebookEditorModel(notebookID: "note", repository: repository)
        model.configure(try details())
        await settle { !model.pageLoading }
        model.addPage()
        #expect(model.addingPage && model.busy)
        model.beginStroke(point(5))
        model.goToPage(0)
        model.reloadServerPage()
        #expect(model.activePoints.isEmpty && repository.opened == [0])
        await settle { repository.waitingCount > 0 }
        repository.release()
        await settle { !model.busy && model.pageIndex == 1 }
        #expect(model.pageCount == 2 && model.pageIndex == 1 && repository.opened == [0, 1])
        // Not while a stroke is in progress.
        model.beginStroke(point(2))
        model.addPage()
        model.goToPage(0)
        #expect(!model.addingPage && model.pageIndex == 1)
    }

    @Test func addPageNeedsAConnection() async throws {
        let repository = GatedRepository()
        repository.addResult = .failure(NotebookAddPageError(message: "A connection is required to add a page. offline", offline: true))
        let model = NotebookEditorModel(notebookID: "note", repository: repository)
        model.configure(try details())
        await settle { !model.pageLoading }
        model.addPage()
        await settle { !model.addingPage }
        #expect(model.syncState == .offline && model.message == "A connection is required to add a page. offline" && model.pageCount == 1)
    }

    @Test func lastViewedPageOpensAndEveryOpenIsRecorded() async throws {
        let repository = GatedRepository()
        var viewed: [Int] = []
        let model = NotebookEditorModel(notebookID: "note", repository: repository, lastViewedPage: { _ in 7 }, onViewedPage: { _, index in viewed.append(index) })
        model.configure(try details(pageCount: 3))
        await settle { !model.pageLoading }
        // Clamped to the page count.
        #expect(model.pageIndex == 2 && viewed == [2])
        model.previousPage()
        await settle { !model.pageLoading }
        #expect(viewed == [2, 1])
        model.configure(try details(pageCount: 9))
        #expect(model.pageCount == 3)
    }

    @Test func penChoicesUndoAndClear() async throws {
        let repository = GatedRepository()
        let model = NotebookEditorModel(notebookID: "note", repository: repository)
        #expect(model.footLabel == "Opening…" && model.tool == .pen && model.color == "#18332A" && model.width == 1.5)
        model.configure(try details())
        await settle { !model.pageLoading }
        model.setTool(.eraser)
        model.setColor("#1D4ED8")
        #expect(model.tool == .pen && model.color == "#1D4ED8")
        model.setWidth(30)
        #expect(model.width == 8)
        model.setWidth(3)
        model.beginStroke(point(1))
        model.appendPoints([point(2), point(3)])
        model.finishStroke()
        // The stylus eraser erases whatever the panel says, and does not change the panel.
        model.beginStroke(point(2), eraser: true)
        model.finishStroke()
        #expect(model.document.strokes.map(\.tool) == ["pen", "eraser"] && model.tool == .pen)
        let first = model.document.strokes[0]
        #expect(first.color == "#1D4ED8" && first.width == 3 && first.points.count == 3 && first.id == first.id.lowercased() && first.id.count == 36)
        model.switchTool()
        #expect(model.tool == .eraser)
        // Undo takes the last stroke, the eraser's too, until the page is empty.
        model.undo()
        #expect(model.document.strokes.map(\.tool) == ["pen"])
        model.undo()
        model.undo()
        #expect(model.document.strokes.isEmpty && repository.saved.count == 4)
        model.beginStroke(point(4))
        model.finishStroke()
        model.clearPage()
        #expect(model.document.strokes.isEmpty && repository.saved.last?.document.strokes.isEmpty == true)
    }
}
