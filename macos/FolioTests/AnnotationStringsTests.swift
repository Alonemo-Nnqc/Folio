import AppKit
import PDFKit
import Testing

/// Text boxes keep their look and notes their text when the file is saved and opened again.
@Suite struct AnnotationStringsTests {
    private final class Classes: NSObject, PDFDocumentDelegate {
        nonisolated func `class`(forAnnotationType type: String) -> AnyClass {
            type == "FreeText" ? TextBoxAnnotation.self : PDFAnnotation.self
        }
    }

    private let folder: URL
    private let classes = Classes()
    private let red = NSColor(srgbRed: 1, green: 0.35, blue: 0.35, alpha: 1)
    private let blue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "folio-strings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// PDFKit only goes wrong with a document that came from a file.
    private func blank() throws -> PDFDocument {
        let source = PDFDocument()
        let page = PDFPage()
        page.setBounds(CGRect(x: 0, y: 0, width: 400, height: 400), for: .mediaBox)
        source.insert(page, at: 0)
        let url = folder.appending(path: "blank.pdf")
        try #require(source.write(to: url))
        return try open(url)
    }

    private func open(_ url: URL) throws -> PDFDocument {
        let document = try #require(PDFDocument(url: url))
        document.delegate = classes
        return document
    }

    private func saved(_ document: PDFDocument) throws -> PDFDocument {
        let url = folder.appending(path: "\(UUID().uuidString).pdf")
        try #require(AnnotationStrings.write(document, to: url))
        let file = try #require(CGPDFDocument(url as CFURL))
        #expect(AnnotationStrings.misplaced(in: file).isEmpty)
        return try open(url)
    }

    private func annotations(_ document: PDFDocument) throws -> [PDFAnnotation] {
        // PDFKit adds a popup to a note.
        try #require(document.page(at: 0)).annotations.filter { $0.type != "Popup" }
    }

    private func add(_ annotation: PDFAnnotation, _ text: String, to document: PDFDocument) throws {
        annotation.contents = text
        try #require(document.page(at: 0)).addAnnotation(annotation)
    }

    private func textBox(y: CGFloat, font: NSFont, color: NSColor, plain: Bool = false) -> PDFAnnotation {
        let rect = CGRect(x: 50, y: y, width: 200, height: 30)
        let box = plain ? PDFAnnotation(bounds: rect, forType: .freeText, withProperties: nil)
            : TextBoxAnnotation(bounds: rect, forType: .freeText, withProperties: nil)
        box.font = font
        box.fontColor = color
        return box
    }

    private func rgb(_ color: NSColor?) -> [Int] {
        guard let color = color?.usingColorSpace(.sRGB) else { return [] }
        return [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 100).rounded()) }
    }

    /// Colours as percentages, each within a few points. On some systems (macOS 26) PDFKit reads a pure "0 0 1 rg" back as
    /// `NSColor.blue` in generic RGB, a shade off in sRGB ([2, 20, 100]); a colour that was lost comes back black.
    private func near(_ found: [[Int]], _ wanted: [[Int]]) -> Bool {
        found.count == wanted.count && zip(found, wanted).allSatisfy { a, b in
            a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= 25 }
        }
    }

    @Test func textBoxesKeepTheirLook() throws {
        let document = try blank()
        try add(textBox(y: 50, font: .systemFont(ofSize: 14), color: red), "box", to: document)
        try add(textBox(y: 100, font: try #require(NSFont(name: "PingFangSC-Regular", size: 18)), color: blue), "中文", to: document)
        let second = try saved(document)
        var boxes = try annotations(second)
        #expect(near(boxes.map { rgb($0.fontColor) }, [[100, 35, 35], [0, 0, 100]]))
        #expect(boxes.map { $0.font?.pointSize } == [14, 18])
        // Changed after it was opened, and saved twice more.
        boxes[0].fontColor = blue
        boxes[0].font = .systemFont(ofSize: 20)
        boxes = try annotations(try saved(try saved(second)))
        #expect(near(boxes.map { rgb($0.fontColor) }, [[0, 0, 100], [0, 0, 100]]))
        #expect(boxes.map { $0.font?.pointSize } == [20, 18])
        #expect(boxes.map(\.contents) == ["box", "中文"])
    }

    /// Text that starts with a slash, with everything a PDF string or name has to escape.
    @Test(arguments: ["/usr/(bin) \\path a#b #20 100%", "/中文 笔记\n第二行 😀", "/" + String(repeating: "long text ", count: 80), "/", "/a"])
    func notesMayStartWithASlash(text: String) throws {
        let document = try blank()
        try add(PDFAnnotation(bounds: CGRect(x: 50, y: 50, width: 20, height: 20), forType: .text, withProperties: nil), text, to: document)
        try add(textBox(y: 100, font: .systemFont(ofSize: 14), color: red), text, to: document)
        let second = try saved(document)
        #expect(try annotations(document).map(\.contents) == [text, text])
        #expect(try annotations(second).map(\.contents) == [text, text])
        #expect(try annotations(try saved(second)).map(\.contents) == [text, text])
    }

    /// What an earlier version saved comes back when the file is opened, and stays.
    @Test func lostLooksAndTextsComeBack() throws {
        let document = try blank()
        try add(textBox(y: 50, font: .systemFont(ofSize: 14), color: red, plain: true), "box", to: document)
        try add(PDFAnnotation(bounds: CGRect(x: 50, y: 100, width: 20, height: 20), forType: .text, withProperties: nil), "/中文 a#b", to: document)
        let url = folder.appending(path: "earlier.pdf")
        try #require(document.write(to: url))
        let file = try #require(CGPDFDocument(url as CFURL))
        let names = AnnotationStrings.misplaced(in: file)
        // Only where PDFKit has the fault.
        guard !names.isEmpty else { return }
        let opened = try open(url)
        #expect(rgb(try annotations(opened)[0].fontColor) != [100, 35, 35])
        #expect(AnnotationStrings.recover(opened) == 2)
        for document in [opened, try saved(opened)] {
            let found = try annotations(document)
            #expect(rgb(found[0].fontColor) == [100, 35, 35])
            #expect(found[0].font?.pointSize == 14)
            #expect(found[1].contents == "/中文 a#b")
        }
    }

    /// A text box another app made keeps the picture that app drew, while ours beside it is put right.
    @Test func otherAppsTextBoxesAreLeftAlone() throws {
        let source = """
        %PDF-1.4
        1 0 obj <</Type/Catalog/Pages 2 0 R>> endobj
        2 0 obj <</Type/Pages/Kids[3 0 R]/Count 1>> endobj
        3 0 obj <</Type/Page/Parent 2 0 R/MediaBox[0 0 300 300]/Annots[4 0 R]>> endobj
        4 0 obj <</Type/Annot/Subtype/FreeText/Rect[50 50 150 80]/F 4/DA(/Helv 14 Tf 1 0 0 rg)/Contents(other)/AP<</N 5 0 R>>>> endobj
        5 0 obj <</Type/XObject/Subtype/Form/BBox[0 0 100 30]/Length 30>> stream
        0 0 1 rg 10 10 50 10 re f %OWN
        endstream endobj
        trailer <</Root 1 0 R>>
        """
        let url = folder.appending(path: "other.pdf")
        try Data(source.utf8).write(to: url)
        let document = try open(url)
        #expect(AnnotationStrings.recover(document) == 0)
        try add(textBox(y: 100, font: .systemFont(ofSize: 14), color: blue, plain: true), "/ours", to: document)
        // Some systems' PDFKit draws every text box afresh when it saves (macOS 26 does): ours may not do less than it.
        let plain = folder.appending(path: "plain.pdf")
        try #require(document.write(to: plain))
        let found = try saved(document)
        #expect(near(try annotations(found).map { rgb($0.fontColor) }, [[100, 0, 0], [0, 0, 100]]))
        if try firstPicture(try open(plain)).contains("%OWN") {
            #expect(try firstPicture(found).contains("%OWN"))
        }
    }

    /// The picture (appearance stream) of the first annotation on the first page, as the file has it.
    private func firstPicture(_ document: PDFDocument) throws -> String {
        var annots: CGPDFArrayRef?, entry: CGPDFDictionaryRef?, look: CGPDFDictionaryRef?, picture: CGPDFStreamRef?
        let page = try #require(document.page(at: 0)?.pageRef?.dictionary)
        try #require(CGPDFDictionaryGetArray(page, "Annots", &annots))
        let list = try #require(annots)
        try #require(CGPDFArrayGetDictionary(list, 0, &entry))
        let box = try #require(entry)
        try #require(CGPDFDictionaryGetDictionary(box, "AP", &look))
        let looks = try #require(look)
        try #require(CGPDFDictionaryGetStream(looks, "N", &picture))
        var format = CGPDFDataFormat.raw
        let stream = try #require(picture)
        return String(decoding: try #require(CGPDFStreamCopyData(stream, &format)) as Data, as: UTF8.self)
    }

    /// The file cannot be read back without its password; nothing may be lost all the same.
    @Test func filesWithAPassword() throws {
        let url = folder.appending(path: "locked.pdf")
        let plain = try blank()
        try #require(plain.write(to: url, withOptions: [.userPasswordOption: "u", .ownerPasswordOption: "o"]))
        let document = try open(url)
        try #require(document.unlock(withPassword: "o"))
        try add(textBox(y: 50, font: .systemFont(ofSize: 14), color: red), "/box", to: document)
        let out = folder.appending(path: "locked2.pdf")
        try #require(AnnotationStrings.write(document, to: out))
        let again = try open(out)
        try #require(again.unlock(withPassword: "o"))
        let box = try annotations(again)[0]
        #expect(rgb(box.fontColor) == [100, 35, 35])
        #expect(box.contents?.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}")) == "/box")
    }

    /// A note saved with an empty picture is found although PDFKit gives it another size than the file.
    @Test func notesWithAnEmptyPictureAreMended() throws {
        let source = """
        %PDF-1.4
        1 0 obj <</Type/Catalog/Pages 2 0 R>> endobj
        2 0 obj <</Type/Pages/Kids[3 0 R]/Count 1>> endobj
        3 0 obj <</Type/Page/Parent 2 0 R/MediaBox[0 0 300 300]/Annots[4 0 R]>> endobj
        4 0 obj <</Type/Annot/Subtype/Text/Rect[50 50 66 69]/F 4/Contents(note)/AP<</N 5 0 R>>>> endobj
        5 0 obj <</Type/XObject/Subtype/Form/BBox[0 0 0 0]/Length 4>> stream
        q Q
        endstream endobj
        trailer <</Root 1 0 R>>
        """
        let url = folder.appending(path: "empty.pdf")
        try Data(source.utf8).write(to: url)
        #expect(AppearanceRepair.repair(try open(url)) == 1)
    }

    /// Encrypted against changes only (it opens without a password), as pypdf writes it: PDFKit's own copy of it opens with none.
    @Test func aProtectedFileStillOpensOnceSaved() throws {
        let url = folder.appending(path: "protected.pdf")
        try #require(Data(base64Encoded: "JVBERi0xLjMKJeLjz9MKMiAwIG9iago8PAovVHlwZSAvUGFnZXMKL0NvdW50IDEKL0tpZHMgWyA0IDAgUiBdCj4+CmVuZG9iagozIDAgb2JqCjw8Ci9UeXBlIC9DYXRhbG9nCi9QYWdlcyAyIDAgUgo+PgplbmRvYmoKNCAwIG9iago8PAovVHlwZSAvUGFnZQovUmVzb3VyY2VzIDw8Cj4+Ci9NZWRpYUJveCBbIDAuMCAwLjAgMjAwIDIwMCBdCi9QYXJlbnQgMiAwIFIKPj4KZW5kb2JqCjUgMCBvYmoKPDwKL1YgMgovUiAzCi9MZW5ndGggMTI4Ci9QIDQyOTQ5NjM0NDQKL0ZpbHRlciAvU3RhbmRhcmQKL08gPDU2NmZhODczZWUzM2M3OTdjZDNiOTA0ZmRhZGY4MTRhZmEzNGRmOWEzOGY2ZWQ0MWI5ODRlMmM2ZGEyYWE2ZjU+Ci9VIDxkNzRhN2M1NjI1ZTVhYjRlNGFhYzFkM2Q2YTQ4NWY0MjI4YmY0ZTVlNGU3NThhNDE2NDAwNGU1NmZmZmEwMTA4Pgo+PgplbmRvYmoKeHJlZgowIDYKMDAwMDAwMDAwMSA2NTUzNSBmIAowMDAwMDAwMDAwIDAwMDAxIGYgCjAwMDAwMDAwMTUgMDAwMDAgbiAKMDAwMDAwMDA3NCAwMDAwMCBuIAowMDAwMDAwMTIzIDAwMDAwIG4gCjAwMDAwMDAyMTcgMDAwMDAgbiAKdHJhaWxlcgo8PAovU2l6ZSA2Ci9Sb290IDMgMCBSCi9JRCBbIDwzNTM5MzA2NDM5NjEzODMyMzAzMDMwNjM2MjM1MzA2MjMxMzUzNTYyNjUzNzMyNjEzNDM5MzE2NjYzMzczNDY0PiA8MzUzOTMwNjQzOTYxMzgzMjMwMzAzMDYzNjIzNTMwNjIzMTM1MzU2MjY1MzczMjYxMzQzOTMxNjY2MzM3MzQ2ND4gXQovRW5jcnlwdCA1IDAgUgo+PgpzdGFydHhyZWYKNDMyCiUlRU9GCg==")).write(to: url)
        let document = try open(url)
        #expect(document.isEncrypted && !document.isLocked && document.allowsCommenting)
        try add(PDFAnnotation(bounds: CGRect(x: 20, y: 20, width: 60, height: 12), forType: .highlight, withProperties: nil), "kept", to: document)
        let again = try saved(document)
        #expect(!again.isLocked && again.isEncrypted && again.allowsCommenting && again.allowsCopying)
        #expect(try annotations(again).map(\.contents) == ["kept"])
        // And once more, from the file written here.
        #expect(try !saved(again).isLocked)
    }
}
