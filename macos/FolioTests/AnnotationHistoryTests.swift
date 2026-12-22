import AppKit
import PDFKit
import Testing

/// Annotations made here while another program wrote the file: both sides' stay.
@MainActor @Suite struct AnnotationHistoryTests {
    private static func document(pages: Int = 2, width: CGFloat = 612) -> PDFDocument {
        let document = PDFDocument()
        for index in 0..<pages {
            let page = PDFPage()
            page.setBounds(CGRect(x: 0, y: 0, width: width, height: 792), for: .mediaBox)
            document.insert(page, at: index)
        }
        return document
    }

    private static func highlight(_ y: CGFloat, _ comment: String? = nil, _ color: NSColor = .yellow) -> PDFAnnotation {
        let highlight = PDFAnnotation(bounds: CGRect(x: 100, y: y, width: 200, height: 14), forType: .highlight, withProperties: nil)
        highlight.color = color
        highlight.contents = comment
        return highlight
    }

    /// The file: highlights at 700 ("a"), 600 ("b") and 500 ("c") on the first page.
    private let file: Data = {
        let document = Self.document()
        for (y, name) in [(700.0, "a"), (600, "b"), (500, "c")] { document.page(at: 0)?.addAnnotation(Self.highlight(y, name)) }
        return document.dataRepresentation()!
    }()

    private func open(_ data: Data) throws -> (document: PDFDocument, page: PDFPage) {
        let document = try #require(PDFDocument(data: data))
        return (document, try #require(document.page(at: 0)))
    }

    private func marks(_ document: PDFDocument, page: Int = 0) throws -> [String] {
        // As written and read again.
        let written = try #require(document.dataRepresentation()), page = try #require(PDFDocument(data: written)?.page(at: page))
        return page.annotations.filter { $0.type == "Highlight" }.sorted { $0.bounds.minY > $1.bounds.minY }.map { "\(Int($0.bounds.minY.rounded())) \($0.contents ?? "")" }
    }

    private func at(_ y: CGFloat, on page: PDFPage) throws -> PDFAnnotation {
        try #require(page.annotations.first { $0.type == "Highlight" && abs($0.bounds.minY - y) < 1 })
    }

    @Test func bothSidesAdditionsRemovalsAndCommentsStay() throws {
        let mine = try open(file), history = AnnotationHistory(mine.document), theirs = try open(file)
        mine.page.addAnnotation(Self.highlight(300, "mine"))
        mine.page.removeAnnotation(try at(700, on: mine.page))
        try at(600, on: mine.page).contents = "b, commented here"
        theirs.page.addAnnotation(Self.highlight(200, "theirs"))
        try at(500, on: theirs.page).contents = "c, commented there"
        #expect(history.replay(mine.document, in: theirs.document))
        #expect(try marks(theirs.document) == ["600 b, commented here", "500 c, commented there", "300 mine", "200 theirs"])
    }

    @Test func whatBothSidesChangedIsKeptTwiceAndRemovedNowhere() throws {
        let mine = try open(file), history = AnnotationHistory(mine.document), theirs = try open(file)
        try at(700, on: mine.page).contents = "here"
        try at(700, on: theirs.page).contents = "there"
        mine.page.removeAnnotation(try at(600, on: mine.page))
        try at(600, on: theirs.page).contents = "changed there"
        try at(500, on: mine.page).contents = "changed here"
        theirs.page.removeAnnotation(try at(500, on: theirs.page))
        #expect(history.replay(mine.document, in: theirs.document))
        #expect(try marks(theirs.document).sorted() == ["500 changed here", "600 changed there", "700 here", "700 there"])
    }

    @Test func theSameChangeOnBothSidesIsThereOnce() throws {
        let mine = try open(file), history = AnnotationHistory(mine.document), theirs = try open(file)
        for side in [mine, theirs] {
            side.page.addAnnotation(Self.highlight(300, "both"))
            side.page.removeAnnotation(try at(700, on: side.page))
        }
        #expect(history.replay(mine.document, in: theirs.document))
        #expect(try marks(theirs.document) == ["600 b", "500 c", "300 both"])
        // Another just like one that was there before is a new one.
        let again = try open(file), before = AnnotationHistory(again.document), other = try open(file)
        again.page.addAnnotation(Self.highlight(700, "a"))
        #expect(before.replay(again.document, in: other.document))
        #expect(try marks(other.document) == ["700 a", "700 a", "600 b", "500 c"])
    }

    /// Every kind the reader makes comes over with its looks, also when it was in the file before.
    @Test func everyKindComesOverAsItWas() throws {
        let made = Self.document(), first = try #require(made.page(at: 0))
        let note = NoteAnnotation(bounds: CGRect(x: 50, y: 700, width: 16, height: 19), forType: .text, withProperties: nil)
        (note.contents, note.color) = ("a note", .green)
        let box = TextBoxAnnotation(bounds: CGRect(x: 50, y: 600, width: 100, height: 20), forType: .freeText, withProperties: nil)
        (box.contents, box.font, box.fontColor, box.color) = ("a box", NSFont(name: "Helvetica", size: 15), .red, .clear)
        let ink = InkAnnotation(bounds: CGRect(x: 50, y: 400, width: 100, height: 100), forType: .ink, withProperties: nil), path = NSBezierPath()
        path.move(to: CGPoint(x: 5, y: 5))
        path.line(to: CGPoint(x: 90, y: 80))
        ink.add(path)
        ink.color = .blue
        ink.border = PDFBorder()
        ink.border?.lineWidth = 3
        for annotation in [note, box, ink] { first.addAnnotation(annotation) }

        final class Kinds: NSObject, PDFDocumentDelegate {
            func `class`(forAnnotationType type: String) -> AnyClass {
                switch type { case "Text": NoteAnnotation.self; case "FreeText": TextBoxAnnotation.self; case "Ink": InkAnnotation.self; default: PDFAnnotation.self }
            }
        }
        let kinds = Kinds(), saved = try #require(made.dataRepresentation().flatMap(PDFDocument.init))
        saved.delegate = kinds
        let history = AnnotationHistory(saved), page = try #require(saved.page(at: 0))
        // Moved here: each is a change.
        for annotation in page.annotations where annotation.type != "Popup" { annotation.bounds.origin.x += 200 }
        let file = Self.document()
        #expect(history.replay(saved, in: file))
        let written = try #require(file.dataRepresentation().flatMap(PDFDocument.init)), result = try #require(written.page(at: 0))
        func the(_ type: String) throws -> PDFAnnotation { try #require(result.annotations.first { $0.type == type }) }
        #expect(try the("Text").contents == "a note" && abs(the("Text").bounds.midX - 258) < 5)
        #expect(try the("FreeText").contents == "a box" && the("FreeText").font?.pointSize == 15)
        #expect(try the("FreeText").fontColor?.usingColorSpace(.sRGB)?.redComponent ?? 0 > 0.9)
        #expect(try the("Ink").paths?.count == 1 && the("Ink").border?.lineWidth == 3 && the("Ink").color.usingColorSpace(.sRGB)?.blueComponent ?? 0 > 0.9)
    }

    @Test func nothingIsDoneWhenThePagesAreOthers() throws {
        let mine = try open(file), history = AnnotationHistory(mine.document)
        mine.page.addAnnotation(Self.highlight(300, "mine"))
        for other in [Self.document(pages: 3), Self.document(width: 400)] {
            #expect(!history.replay(mine.document, in: other))
            #expect(other.page(at: 0)?.annotations.isEmpty == true)
        }
        #expect(mine.page.annotations.contains { $0.contents == "mine" })
    }
}
