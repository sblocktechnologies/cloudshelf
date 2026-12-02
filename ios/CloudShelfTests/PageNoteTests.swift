import Foundation
import Testing
@testable import CloudShelf

/// Page notes: identity, files and the ink rules, against Android's `BookNoteActivity` and `PageNotes`.
@Suite(.serialized)
struct PageNoteTests {
    /// Runs `body` with the store in its own empty folder, then removes it.
    private func withStore(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("page-note-tests-\(UUID().uuidString)", isDirectory: true)
        PageNoteStore.rootOverride = root
        defer {
            PageNoteStore.rootOverride = nil
            try? FileManager.default.removeItem(at: root)
        }
        try body(root)
    }

    private func json(_ url: URL) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func textID(twoPages: Bool = false, pageNumber: Bool = true) -> String {
        PageNoteStore.textNoteID(layoutSignature: "paged-ltr", revision: "abc123", chapter: 3, pageIndex: 7,
                                 noteSignature: "paper|110|145|32|serif", viewWidth: 1290, viewHeight: 2796,
                                 twoPages: twoPages, pageNumber: pageNumber)
    }

    private let textNote = PageNoteStore.TextNote(
        bookID: "book-1", title: "A Book", revision: "abc123", chapter: 3, page: 7, chapterPages: 21, zoom: 110,
        theme: "night", layout: "paged-ltr", lineHeightPercent: 145, pageMarginPx: 32, fontFamily: "serif",
        width: 1290, height: 2796, footPx: 96)

    // Expected values are `printf '%s' '<identity>' | shasum -a 256`.

    @Test func textNoteIDIsTheHashOfTheIdentityString() {
        // page-grid-v3|paged-ltr|abc123|3|7|paper|110|145|32|serif|1290|2796
        #expect(textID() == "3d17bc40ad81bf1a17d01193c93424e6cfc6d21ea4e818b5e30735def15488c4")
    }

    @Test func twoPagesAndNoPageNumberMakeOtherNotes() {
        #expect(textID(twoPages: true) == "3167303c1e4fa703b01c8dca5471b454c821d8ebf6583bedf2ae3c88ae51aa52")
        #expect(textID(pageNumber: false) == "d407647b1002f41520f92b43d15cd067540d6e510a73fa4ae259de2b38ee64ce")
        // "|pages2" comes before "|nonumber".
        #expect(textID(twoPages: true, pageNumber: false) == "c6658ecb24972b2de17e6351ba8e5dac6c01ae433a2e51608942a8e32e3b809a")
    }

    @Test func fixedNoteIDLowercasesTheDocumentHash() {
        // fixed-page-v1|abcdef0123|4
        let expected = "1b6176d321465adf96acafa2b8574161f1aa0a7e83464199a4ebbb4a5da2f41d"
        #expect(PageNoteStore.fixedNoteID(documentSha256: "abcdef0123", pageIndex: 4) == expected)
        #expect(PageNoteStore.fixedNoteID(documentSha256: "ABCDEF0123", pageIndex: 4) == expected)
        #expect(PageNoteStore.fixedNoteID(documentSha256: "abcdef0123", pageIndex: 5) != expected)
    }

    @Test func onlySixtyFourLowercaseHexDigitsAreAnID() {
        #expect(PageNoteStore.isValidID(textID()))
        #expect(!PageNoteStore.isValidID(textID().uppercased()))
        #expect(!PageNoteStore.isValidID(String(textID().dropLast())))
        #expect(!PageNoteStore.isValidID("../" + textID().dropFirst(3)))
        #expect(throws: PageNoteError.self) { try PageNoteStore.load(id: "nope") }
    }

    @Test func textNoteFilesHaveAndroidsKeys() throws {
        try withStore { root in
            let id = textID()
            try PageNoteStore.prepareTextNote(id: id, note: textNote) { Data([1, 2, 3]) }
            let folder = root.appendingPathComponent(id)
            #expect(try Data(contentsOf: folder.appendingPathComponent("page.png")) == Data([1, 2, 3]))
            let object = try json(folder.appendingPathComponent("note.json"))
            #expect(Set(object.keys) == ["schemaVersion", "bookId", "title", "revision", "chapter", "page", "chapterPages", "zoom",
                                         "theme", "layout", "lineHeightPercent", "pageMarginPx", "fontFamily", "width", "height",
                                         "footPx", "createdAt", "strokes"])
            #expect(object["schemaVersion"] as? Int == 2)
            #expect(object["bookId"] as? String == "book-1")
            #expect(object["title"] as? String == "A Book")
            #expect(object["revision"] as? String == "abc123")
            #expect(object["chapter"] as? Int == 3)
            #expect(object["page"] as? Int == 7)
            #expect(object["chapterPages"] as? Int == 21)
            #expect(object["zoom"] as? Int == 110)
            #expect(object["theme"] as? String == "night")
            #expect(object["layout"] as? String == "paged-ltr")
            #expect(object["lineHeightPercent"] as? Int == 145)
            #expect(object["pageMarginPx"] as? Int == 32)
            #expect(object["fontFamily"] as? String == "serif")
            #expect(object["width"] as? Int == 1290)
            #expect(object["height"] as? Int == 2796)
            #expect(object["footPx"] as? Int == 96)
            #expect((object["strokes"] as? [Any])?.isEmpty == true)
            #expect((object["createdAt"] as? String)?.hasSuffix("Z") == true)
        }
    }

    @Test func fixedNoteFilesHaveAndroidsKeys() throws {
        try withStore { root in
            let id = PageNoteStore.fixedNoteID(documentSha256: "ABCDEF0123", pageIndex: 4)
            let note = PageNoteStore.FixedNote(bookID: "comic-1", title: "A Comic", documentSha256: "ABCDEF0123", page: 4, pageCount: 30, width: 600, height: 800)
            try PageNoteStore.prepareFixedNote(id: id, note: note) { Data([9]) }
            let object = try json(root.appendingPathComponent(id).appendingPathComponent("note.json"))
            #expect(Set(object.keys) == ["schemaVersion", "bookId", "title", "revision", "chapter", "page", "chapterPages", "label",
                                         "theme", "layout", "width", "height", "createdAt", "strokes"])
            #expect(object["revision"] as? String == "abcdef0123")
            #expect(object["chapter"] as? Int == 0)
            #expect(object["page"] as? Int == 4)
            #expect(object["chapterPages"] as? Int == 30)
            #expect(object["label"] as? String == "Page 5")
            #expect(object["theme"] as? String == "eink")
            #expect(object["layout"] as? String == "fixed-page")
            let loaded = try PageNoteStore.load(id: id)
            #expect(loaded.footPx == nil)
            #expect(loaded.placeLabel == "Page 5")
            #expect(loaded.listLabel == "Page 5")
            #expect(loaded.exportFileName == "A Comic - p5-notes.pdf")
        }
    }

    @Test func thePictureAndTheNoteAreWrittenOnlyOnce() throws {
        try withStore { root in
            let id = textID()
            try PageNoteStore.prepareTextNote(id: id, note: textNote) { Data([1]) }
            var note = try PageNoteStore.load(id: id)
            note.strokes = [[CGPoint(x: 0.5, y: 0.5)]]
            try PageNoteStore.save(note)
            var other = textNote
            other.title = "Changed"
            try PageNoteStore.prepareTextNote(id: id, note: other) {
                Issue.record("The picture must not be taken again")
                return Data([2])
            }
            #expect(try Data(contentsOf: root.appendingPathComponent(id).appendingPathComponent("page.png")) == Data([1]))
            let again = try PageNoteStore.load(id: id)
            #expect(again.title == "A Book")
            #expect(again.strokes.count == 1)
        }
    }

    @Test func savingRoundTripsStrokesAsFractionPairsAndKeepsEveryField() throws {
        try withStore { root in
            let id = textID()
            try PageNoteStore.prepareTextNote(id: id, note: textNote) { Data([1]) }
            let file = root.appendingPathComponent(id).appendingPathComponent("note.json")
            // A field this version does not know must survive a save.
            var raw = try json(file)
            raw["later"] = "kept"
            try JSONSerialization.data(withJSONObject: raw).write(to: file)

            var note = try PageNoteStore.load(id: id)
            #expect(note.id == id)
            #expect(note.bookID == "book-1")
            #expect(note.title == "A Book")
            #expect(note.chapter == 3)
            #expect(note.page == 7)
            #expect(note.zoom == 110)
            #expect(note.label == nil)
            #expect(note.theme == "night")
            #expect(note.footPx == 96)
            #expect(note.strokes.isEmpty)
            #expect(note.imageURL == root.appendingPathComponent(id).appendingPathComponent("page.png"))

            note.strokes = [[CGPoint(x: 0.25, y: 0.5), CGPoint(x: 0.375, y: 0.5)], [CGPoint(x: 0.75, y: 0.125)]]
            try PageNoteStore.save(note)
            let saved = try json(file)
            #expect(saved["strokes"] as? [[[Double]]] == [[[0.25, 0.5], [0.375, 0.5]], [[0.75, 0.125]]])
            #expect((saved["updatedAt"] as? String)?.hasSuffix("Z") == true)
            #expect(saved["later"] as? String == "kept")
            #expect(saved["createdAt"] as? String == raw["createdAt"] as? String)
            #expect(Set(saved.keys) == Set(raw.keys).union(["updatedAt"]))
            #expect(try PageNoteStore.load(id: id).strokes == note.strokes)
        }
    }

    @Test func aBooksNotesComeInChapterThenPageOrder() throws {
        try withStore { _ in
            func make(_ book: String, chapter: Int, page: Int) throws -> String {
                let id = PageNoteStore.textNoteID(layoutSignature: "l", revision: book, chapter: chapter, pageIndex: page, noteSignature: "s",
                                                  viewWidth: 1, viewHeight: 1, twoPages: false, pageNumber: true)
                var note = textNote
                note.bookID = book
                note.chapter = chapter
                note.page = page
                try PageNoteStore.prepareTextNote(id: id, note: note) { Data([1]) }
                return id
            }
            let third = try make("a", chapter: 2, page: 0)
            let second = try make("a", chapter: 1, page: 9)
            let first = try make("a", chapter: 1, page: 2)
            _ = try make("b", chapter: 0, page: 0)
            #expect(PageNoteStore.notes(forBook: "a").map(\.id) == [first, second, third])
            #expect(PageNoteStore.notes(forBook: "none").isEmpty)
        }
    }

    @Test func placeLabelIsTheNotesLabelOrChapterAndPage() {
        #expect(PageNote.placeLabel(label: nil, chapter: 3, page: 7) == "Chapter 4, page 8")
        #expect(PageNote.placeLabel(label: "", chapter: 0, page: 0) == "Chapter 1, page 1")
        #expect(PageNote.placeLabel(label: "Page 5", chapter: 0, page: 4) == "Page 5")
    }

    @Test func listRowsNameThePageAndCountStrokes() throws {
        try withStore { _ in
            let id = textID()
            try PageNoteStore.prepareTextNote(id: id, note: textNote) { Data([1]) }
            let note = try PageNoteStore.load(id: id)
            #expect(note.listLabel == "Chapter 4 · Page 8 · 110% text")
            #expect(note.placeLabel == "Chapter 4, page 8")
            #expect(note.exportCaption == "Chapter 4 · Page 8 · CloudShelf notes")
        }
        #expect(PageNote.strokeCountLabel(0) == "0 strokes")
        #expect(PageNote.strokeCountLabel(1) == "1 stroke")
        #expect(PageNote.strokeCountLabel(2) == "2 strokes")
    }

    @Test func exportFileNameKeepsLettersDigitsAndAFewMarks() {
        #expect(PageNote.exportFileName(title: "A Book", hasLabel: false, chapter: 3, page: 7) == "A Book - ch4-p8-notes.pdf")
        #expect(PageNote.exportFileName(title: "A Book", hasLabel: true, chapter: 0, page: 4) == "A Book - p5-notes.pdf")
        #expect(PageNote.exportFileName(title: "What/If: \"Q\"? (v1.2_a-b) 吾輩は猫", hasLabel: true, chapter: 0, page: 0)
            == "WhatIf Q v1.2_a-b 吾輩は猫 - p1-notes.pdf")
        #expect(PageNote.exportFileName(title: nil, hasLabel: true, chapter: 0, page: 0) == "Book - p1-notes.pdf")
        #expect(PageNote.exportFileName(title: String(repeating: "x", count: 100), hasLabel: true, chapter: 0, page: 0)
            == String(repeating: "x", count: 80) + " - p1-notes.pdf")
    }

    @Test func footBandKeepsTheReadersRoomButStaysTappable() {
        #expect(PageNote.footBand(footPx: 150, scale: 3) == 50)
        #expect(PageNote.footBand(footPx: 30, scale: 3) == 24)
        #expect(PageNote.footBand(footPx: 0, scale: 2) == 24)
        // Notes without the field keep the reader's old footer.
        #expect(PageNote.footBand(footPx: nil, scale: 3) == 37)
        #expect(PageNote.footBand(footPx: -1, scale: 3) == 37)
    }

    @Test func thePictureIsAspectFitAndCentred() {
        let wide = PageNoteGeometry.imageRect(imageSize: CGSize(width: 600, height: 800), in: CGRect(x: 0, y: 0, width: 400, height: 400))
        #expect(wide == CGRect(x: 50, y: 0, width: 300, height: 400))
        let tall = PageNoteGeometry.imageRect(imageSize: CGSize(width: 600, height: 800), in: CGRect(x: 20, y: 20, width: 555, height: 786))
        #expect(abs(tall.width - 555) < 0.001)
        #expect(abs(tall.height - 740) < 0.001)
        #expect(abs(tall.midY - 413) < 0.001)
    }

    @Test func touchesBecomeFractionsOfThePictureAndOutsideIsDropped() {
        let rect = CGRect(x: 50, y: 0, width: 300, height: 400)
        #expect(PageNoteGeometry.fraction(of: CGPoint(x: 125, y: 100), in: rect) == CGPoint(x: 0.25, y: 0.25))
        #expect(PageNoteGeometry.fraction(of: CGPoint(x: 50, y: 0), in: rect) == CGPoint(x: 0, y: 0))
        #expect(PageNoteGeometry.fraction(of: CGPoint(x: 49.9, y: 100), in: rect) == nil)
        #expect(PageNoteGeometry.fraction(of: CGPoint(x: 350, y: 100), in: rect) == nil)
        #expect(PageNoteGeometry.fraction(of: CGPoint(x: 100, y: 400), in: rect) == nil)
    }

    @Test func penWidthFollowsThePicturesWidth() {
        #expect(PageNoteGeometry.strokeWidth(imageWidth: 1290) == 2.58)
        #expect(PageNoteGeometry.strokeWidth(imageWidth: 600) == 1.5)
        #expect(PageNoteGeometry.strokeWidth(imageWidth: 750) == 1.5)
    }

    @Test func eraserRemovesWholeStrokesWithinSixteenPoints() {
        let size = CGSize(width: 300, height: 400)
        let near = [CGPoint(x: 0.1, y: 0.5), CGPoint(x: 0.5, y: 0.5)]
        let far = [CGPoint(x: 0.5, y: 0.9), CGPoint(x: 0.9, y: 0.9)]
        // 15 pt below the end of the first stroke: inside the radius.
        #expect(PageNoteGeometry.erasing([near, far], at: CGPoint(x: 0.5, y: 0.5 + 15.0 / 400), size: size) == [far])
        // Exactly 16 pt away is not within it.
        #expect(PageNoteGeometry.erasing([near, far], at: CGPoint(x: 0.5, y: 0.54), size: size) == [near, far])
        // Only the stored points count, not the line between them.
        #expect(PageNoteGeometry.erasing([near, far], at: CGPoint(x: 0.3, y: 0.5), size: size) == [near, far])
        // One touch can take several strokes.
        #expect(PageNoteGeometry.erasing([near, near, far], at: CGPoint(x: 0.1, y: 0.5), size: size) == [far])
    }

    @Test func undoDropsTheLastStrokeOnly() {
        let a = [CGPoint(x: 0.1, y: 0.1)], b = [CGPoint(x: 0.2, y: 0.2)]
        #expect(PageNoteGeometry.undoing([a, b]) == [a])
        #expect(PageNoteGeometry.undoing([a]) == [])
        #expect(PageNoteGeometry.undoing([]) == [])
    }
}
