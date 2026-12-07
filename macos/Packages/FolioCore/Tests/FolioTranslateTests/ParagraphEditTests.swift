import CoreText
import Foundation
import PDFKit
import Testing
@testable import FolioTranslate

/// EDIT-01: a paragraph edited in place keeps the page's fonts and lines; only the lines a change reaches are set again.
@Suite struct ParagraphEditTests {
    static let text = "Extensive work has been carried out towards automatic vessel segmentation or fiber tracing for an extensive review. "
        + "As vasculatures or fibers are curvilinear structures distributed across different orientations and scales, various filtering "
        + "methods have been proposed, including Hessian matrix based filters, symmetry filters, and tensor based filters, to name only the "
        + "most widely used ones. These approaches aim to remove undesired intensity variations in the image, and suppress background "
        + "structures and image noise, thereby easing the subsequent segmentation problem."

    /// A page with one justified paragraph in Times, set by Core Text (its font embedded as a subset).
    static func pdf() -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 420, height: 400)
        let context = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        let style = NSMutableParagraphStyle()
        style.alignment = .justified
        let font = CTFontCreateWithName("Times New Roman" as CFString, 10, nil)
        let string = NSAttributedString(string: text, attributes: [.font: font, .paragraphStyle: style])
        let setter = CTFramesetterCreateWithAttributedString(string)
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: CGRect(x: 50, y: 150, width: 300, height: 200), transform: nil), nil)
        CTFrameDraw(frame, context)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    static func paragraph(_ data: Data) throws -> (PDFTextEditor, PDFParagraph) {
        let editor = try PDFTextEditor(data: data)
        let block = try #require(editor.blocks(onPage: 0).max { $0.text.count < $1.text.count })
        let paragraph = try #require(editor.paragraph(page: 0, block: block.index))
        return (editor, paragraph)
    }

    static func pageText(_ data: Data) -> String {
        (PDFDocument(data: data)?.page(at: 0)?.string ?? "").replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    @Test func untouchedParagraphWritesNothing() throws {
        let data = Self.pdf()
        let (editor, paragraph) = try Self.paragraph(data)
        #expect(paragraph.string.contains("Extensive work"))
        #expect(!paragraph.isModified)
        #expect(try editor.apply(paragraph) == data)
    }

    @Test func deletingAWordKeepsTheEditInItsLines() throws {
        let data = Self.pdf()
        let (editor, paragraph) = try Self.paragraph(data)
        let range = try #require(paragraph.range(of: "automatic "))
        paragraph.replace(range, with: "")
        // The line it was in, and at most the next two: the rest of the paragraph keeps its lines.
        #expect(!paragraph.rewrittenLines.isEmpty && paragraph.rewrittenLines.count <= 3, "\(paragraph.rewrittenLines)")
        #expect(paragraph.rewrittenLines.first == 0)
        let out = try editor.apply(paragraph)
        let text = Self.pageText(out)
        #expect(text.contains("towards vessel segmentation") || text.contains("towards vessel seg"))
        #expect(!text.contains("automatic"))
        #expect(text.contains("subsequent segmentation problem"))
    }

    @Test func deletingACommaChangesOneLine() throws {
        let data = Self.pdf()
        let (editor, paragraph) = try Self.paragraph(data)
        let range = try #require(paragraph.range(of: "image, and"))
        paragraph.replace(range.lowerBound + 5..<range.lowerBound + 6, with: "")
        #expect(paragraph.rewrittenLines.count == 1, "\(paragraph.rewrittenLines)")
        let text = Self.pageText(try editor.apply(paragraph))
        #expect(text.contains("image and suppress") || text.contains("image and"))
    }

    @Test func typingUsesThePagesGlyphsAndOthersStillShow() throws {
        let data = Self.pdf()
        let (editor, paragraph) = try Self.paragraph(data)
        let range = try #require(paragraph.range(of: "image noise"))
        paragraph.replace(range.upperBound..<range.upperBound, with: " (噪声)")
        #expect(paragraph.isModified)
        let preview = paragraph.preview()
        #expect(!preview.cover.isEmpty)
        #expect(preview.page != nil)
        let text = Self.pageText(try editor.apply(paragraph))
        #expect(text.contains("image noise"))
        #expect(text.contains("噪声"))
    }

    /// Where atom `index` stands (its line and x), as the editor shows the paragraph.
    static func place(of index: Int, in paragraph: PDFParagraph) -> (line: Int, x: Double)? {
        for (l, line) in paragraph.shownLines.enumerated() {
            if let stop = line.stops.first(where: { $0.index == index }) { return (l, stop.x) }
        }
        return nil
    }

    @Test func chineseTypedAmongWordsStaysTogether() throws {
        let (_, paragraph) = try Self.paragraph(Self.pdf())
        let range = try #require(paragraph.range(of: "Hessian"))
        paragraph.replace(range.upperBound..<range.upperBound, with: " 测试")
        let typed = try #require(paragraph.range(of: "测试"))
        let first = try #require(Self.place(of: typed.lowerBound, in: paragraph)), second = try #require(Self.place(of: typed.lowerBound + 1, in: paragraph))
        try #require(first.line == second.line)
        // One character's width apart: the line's slack goes to its word spaces, not between the two characters
        // (which would read, and be found, as "测 试").
        #expect(second.x - first.x < 10.6, "\(second.x - first.x)")
    }

    @Test func aWordWithALetterThePageLacksIsSetInOneFont() throws {
        let (editor, paragraph) = try Self.paragraph(Self.pdf())
        let range = try #require(paragraph.range(of: "image noise"))
        // The page's font has an "a", but neither "j" nor "z": the word is not pieced together from two fonts.
        paragraph.replace(range.upperBound..<range.upperBound, with: " jazz")
        let drawing = paragraph.drawing()
        // (A hyphen the editor adds at a line's end is a piece of its own: the page's font has none.)
        #expect(drawing.fallback.map(\.text).filter { $0 != "-" } == ["jazz"], "\(drawing.fallback.map(\.text))")
        #expect(Self.pageText(try editor.apply(paragraph)).contains("jazz"), "found as a word when searching")
        // A word the page's font has all the letters of is drawn with them.
        let (_, other) = try Self.paragraph(Self.pdf())
        let place = try #require(other.range(of: "image noise"))
        other.replace(place.upperBound..<place.upperBound, with: " mean")
        #expect(other.drawing().fallback.allSatisfy { $0.text == "-" })
    }

    /// A translated page: a Chinese paragraph in Songti, e-mail addresses (drawn first, and with no "m") in Courier and
    /// in Georgia (a serif like the text's), and a paragraph in Times — the shape of a paper's first page after translation.
    static func translatedPDF() -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 420, height: 500)
        let context = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        func set(_ text: String, font name: String, size: CGFloat, in rect: CGRect) {
            let string = NSAttributedString(string: text, attributes: [.font: CTFontCreateWithName(name as CFString, size, nil)])
            let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(string), CFRange(location: 0, length: 0),
                                                 CGPath(rect: rect, transform: nil), nil)
            CTFrameDraw(frame, context)
        }
        set("zhoujiale@westlake.edu.cn", font: "Courier", size: 9, in: CGRect(x: 50, y: 460, width: 320, height: 20))
        set("linxun@buaa.edu.cn  zhengyefeng@westlake.edu.cn", font: "Georgia", size: 9, in: CGRect(x: 50, y: 440, width: 320, height: 20))
        set("管状结构分割（TSS）在血流动力学分析和路径导航等诸多应用中具有重要意义。尽管已取得显著进展，但域偏移仍然是一个主要挑战，会导致模型在未见目标域中性能下降。"
            + "与其他分割任务不同，管状结构对域偏移更为敏感，因为拓扑结构的变化会损害分割的完整性。",
            font: "STSongti-SC-Regular", size: 10, in: CGRect(x: 50, y: 300, width: 320, height: 120))
        set(text, font: "Times New Roman", size: 10, in: CGRect(x: 50, y: 60, width: 320, height: 200))
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    @Test func aLatinWordTypedInChineseComesFromOneFontOfThePagesText() throws {
        let editor = try PDFTextEditor(data: Self.translatedPDF())
        let block = try #require(editor.blocks(onPage: 0).first { $0.text.contains("但域偏移") })
        let paragraph = try #require(editor.paragraph(page: 0, block: block.index))
        let range = try #require(paragraph.range(of: "但域偏移"))
        paragraph.replace(range.upperBound..<range.upperBound, with: "（domain shift）")
        let drawing = paragraph.drawing()
        #expect(drawing.fallback.filter { $0.text != "-" }.isEmpty, "\(drawing.fallback.map(\.text))")
        let letters = drawing.glyphs.filter { ($0.text ?? "").allSatisfy(\.isLetter) && ($0.text ?? "").allSatisfy(\.isASCII) && $0.run == -1 }
        let fonts = Set(letters.map { paragraph.interpreter.fonts[$0.font].info.name })
        // "domainshift": all of it borrowed, and from the Times paragraph: not pieced together from an address's font
        // (which has no "m") and the text's.
        #expect(letters.compactMap(\.text).joined() == "domainshift", "\(letters.compactMap(\.text))")
        #expect(fonts.count == 1 && fonts.allSatisfy { $0.contains("Times") }, "\(fonts)")
    }

    @Test func aWordTypedOverItselfLeavesItsNeighboursWhereTheyWere() throws {
        let (_, paragraph) = try Self.paragraph(Self.pdf())
        let range = try #require(paragraph.range(of: "symmetry"))
        // The word after it (past the space), before and after.
        let next = range.upperBound + 1
        let before = try #require(Self.place(of: next, in: paragraph))
        paragraph.replace(range, with: "symmetry")
        let after = try #require(Self.place(of: next, in: paragraph))
        #expect(before.line == after.line && abs(before.x - after.x) < 0.6, "\(before) \(after)")
    }

    @Test func undoingToTheOriginalSnapshotIsUnmodified() throws {
        let data = Self.pdf()
        let (_, paragraph) = try Self.paragraph(data)
        let before = paragraph.snapshot
        let range = try #require(paragraph.range(of: "various"))
        paragraph.replace(range, with: "many")
        #expect(paragraph.isModified)
        paragraph.snapshot = before
        #expect(!paragraph.isModified)
        #expect(paragraph.rewrittenLines.isEmpty)
    }

    @Test func hyphenationPlacesFollowTheDictionary() {
        let points = PDFParagraph.hyphenationPoints("segmentation")
        #expect(!points.isEmpty)
        #expect(points.allSatisfy { $0 >= 2 && $0 <= "segmentation".count - 3 })
    }
}
