import Foundation
import Testing
import WebKit
@testable import CloudShelf

struct AnnotationEngineTests {
    private let html = "<html><body><p>One two three four five six seven</p><p>eight nine</p></body></html>"

    @Test func selectionBecomesWholeWordOrdinals() async throws {
        let harness = EngineHarness()
        await harness.load(html: html)
        // Select from inside "two" to inside "four".
        await ReaderEngine.call("""
            (() => {
              const words = CloudShelfReader.installWordMarkup();
              const range = document.createRange();
              range.setStart(words[1].firstChild, 1);
              range.setEnd(words[3].firstChild, 2);
              const selection = window.getSelection();
              selection.removeAllRanges();
              selection.addRange(range);
              return true;
            })()
            """, in: harness.view)
        let anchor = try #require(SelectionAnchor(await ReaderEngine.call("CloudShelfReader.selectionAnchor()", in: harness.view)))
        #expect(anchor.startToken == 1 && anchor.endToken == 3)
        #expect(anchor.quote == "two three four")
        #expect(anchor.rect.width > 0)
        await ReaderEngine.call("(() => { window.getSelection().removeAllRanges(); return true; })()", in: harness.view)
        #expect(SelectionAnchor(await ReaderEngine.call("CloudShelfReader.selectionAnchor()", in: harness.view)) == nil)
    }

    @Test func paintingLeavesWordMarkupAloneAndHitTestsByOrdinal() async throws {
        let harness = EngineHarness()
        await harness.load(html: html)
        let before = await ReaderEngine.callString("(CloudShelfReader.installWordMarkup(), document.body.innerHTML)", in: harness.view)
        let painted = await ReaderEngine.callInt("""
            CloudShelfReader.paintAnnotations([
              {id: "wide", startToken: 1, endToken: 4, color: "yellow"},
              {id: "inner", startToken: 2, endToken: 2, color: "blue"},
              {id: "outside", startToken: 40, endToken: 41, color: "pink"}
            ])
            """, in: harness.view)
        #expect(painted == 2)
        #expect(await ReaderEngine.callInt("CSS.highlights.get('cs-annotation-yellow').size", in: harness.view) == 1)
        #expect(await ReaderEngine.callInt("CSS.highlights.get('cs-annotation-pink').size", in: harness.view) == 0)
        // The highlight API draws without touching the DOM, so ordinals and RSVP's neighbours are intact.
        let after = await ReaderEngine.callString("document.body.innerHTML", in: harness.view)
        #expect(before != nil && after == before)
        #expect(await ReaderEngine.callInt("CloudShelfReader.installWordMarkup().length", in: harness.view) == 9)

        let ids = await ReaderEngine.call("CloudShelfReader.annotationsAt(2)", in: harness.view) as? [String]
        #expect(ids == ["inner", "wide"])
        #expect((await ReaderEngine.call("CloudShelfReader.annotationsAt(6)", in: harness.view) as? [String])?.isEmpty == true)
        let point = await ReaderEngine.call("""
            (() => { const r = CloudShelfReader.wordElement(3).getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]; })()
            """, in: harness.view) as? [Double]
        let xy = try #require(point)
        #expect(await ReaderEngine.callInt("CloudShelfReader.wordAtPoint(\(xy[0]), \(xy[1]))", in: harness.view) == 3)
        #expect(await ReaderEngine.callInt("CloudShelfReader.paintAnnotations([])", in: harness.view) == 0)
        #expect(await ReaderEngine.callInt("CSS.highlights.get('cs-annotation-yellow').size", in: harness.view) == 0)
    }
}

struct AnnotationStoreTests {
    private func store() -> (AnnotationStore, URL) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("annotations.json")
        return (AnnotationStore(fileURL: file), file)
    }

    @Test func changesApplyOfflineAndSurviveRelaunch() throws {
        let (store, file) = store()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let a = store.add(itemID: "book", contentSha256: String(repeating: "A", count: 64), chapterHref: "OEBPS/ch2.xhtml",
                          startToken: 5, endToken: 9, quote: "a quote", color: .green)
        let b = store.add(itemID: "book", contentSha256: String(repeating: "a", count: 64), chapterHref: "OEBPS/ch1.xhtml",
                          startToken: 1, endToken: 1, quote: "first", color: .yellow, note: "")
        _ = store.add(itemID: "other", contentSha256: String(repeating: "b", count: 64), chapterHref: "x.xhtml",
                      startToken: 0, endToken: 0, quote: "elsewhere", color: .pink)
        #expect(a.contentSha256 == String(repeating: "a", count: 64))
        #expect(b.note == nil)
        #expect(store.annotations(for: "book").map(\.id) == [b.id, a.id])

        store.update(a.id, color: .underline, note: "Remember this")
        store.delete(b.id)
        #expect(store.annotations(for: "book").map(\.id) == [a.id])

        let reloaded = AnnotationStore(fileURL: file)
        let kept = try #require(reloaded.annotations(for: "book").first)
        #expect(kept.color == .underline && kept.note == "Remember this" && kept.revision == 0)
        #expect(reloaded.annotations["\(b.id)"]?.isDeleted == true)
    }

    @Test func wireFormatMatchesTheServer() throws {
        let json = """
        {"id":"note_1234567890abcd","itemId":"book","contentSha256":"\(String(repeating: "a", count: 64))",
         "chapterHref":"OEBPS/ch1.xhtml","startToken":10,"endToken":14,"quote":"q","color":"blue",
         "deviceId":"phone","createdAt":"2026-10-23T06:00:00Z","updatedAt":"2026-10-23T06:00:00Z","revision":2}
        """
        let decoded = try JSONDecoder().decode(BookAnnotation.self, from: Data(json.utf8))
        #expect(decoded.color == .blue && decoded.revision == 2 && decoded.note == nil && !decoded.isDeleted)
        let object = try JSONSerialization.jsonObject(with: AnnotationStore.wireEncoder.encode(decoded)) as? [String: Any]
        let known: Set<String> = ["id", "itemId", "contentSha256", "chapterHref", "startToken", "endToken", "quote", "color",
                                  "note", "deviceId", "createdAt", "updatedAt", "deletedAt", "revision"]
        #expect(Set(object.map { Array($0.keys) } ?? []).isSubset(of: known))
        #expect(object?["note"] == nil && object?["deletedAt"] == nil)
    }
}
