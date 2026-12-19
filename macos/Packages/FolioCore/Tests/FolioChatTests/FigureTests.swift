import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import FolioChat

/// Cutting a figure out of a paper (CHAT-20, issue 44), on pages laid out as papers are.
@Suite struct FigureTests {
    @Test(arguments: FigurePage.all.map(\.name))
    func figureIsCutWhole(_ name: String) throws {
        let page = try #require(FigurePage.all.first { $0.name == name })
        let url = FileManager.default.temporaryDirectory.appending(path: "folio-figure-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try page.write(to: url)
        let document = try #require(PDFDocument(url: url))
        let found = try #require(ChatFigureFinder.find(in: document, page: page.asked, figure: page.figure, anchors: page.anchors))
        #expect(found.number == page.page)
        #expect(found.size == page.size, "\(found.size)")
        #expect(found.region.insetBy(dx: -1, dy: -1).contains(page.drawing), "all of the drawing \(page.drawing) is in \(found.region)")
        #expect(page.drawing.insetBy(dx: -14, dy: -14).contains(found.region), "nothing else is: \(found.region)")
        for other in page.others { #expect(!found.region.insetBy(dx: 1, dy: 1).intersects(other), "\(other) is not in \(found.region)") }
        for (index, part) in found.parts.enumerated() where page.anchors[index] != [["Not printed"]][0] {
            let part = try #require(part, "\(page.anchors[index]) is found")
            #expect(page.drawing.contains(part), "\(page.anchors[index]) is the figure's own: \(part)")
        }
    }

    @Test func captionsAreLinesThatStartWithTheFigure() {
        func lines(_ figure: String, _ text: String) -> [String] {
            ChatFigureLayout.captions(of: figure, in: text).map { (text as NSString).substring(with: $0.line).trimmingCharacters(in: .newlines) + " \($0.score)" }
        }
        let text = "As shown in Fig. 1. The model\nFigure 12: Ablation.\nFig. 1. Overview.\nFigure 1 shows that\nFigure 1.2: Other\nTable 1. Data"
        #expect(lines("Figure 1", text) == ["Fig. 1. Overview. 2", "Figure 1 shows that 1"])
        #expect(lines("Fig. 12", text) == ["Figure 12: Ablation. 2"])
        #expect(lines("Figure 1.2", text) == ["Figure 1.2: Other 2"])
        #expect(lines("Figure 1a", text).first == "Fig. 1. Overview. 2")
        #expect(lines("Figure 1(b)", text).first == "Fig. 1. Overview. 2")
        #expect(lines("Table 1", text) == ["Table 1. Data 2"])
        #expect(lines("图 2", "如图2所示\n图2 方法流程\n图 2-1 其他") == ["图2 方法流程 1"])
        #expect(lines("图2", "图 2：方法流程") == ["图 2：方法流程 2"])
        #expect(lines("Figure S3", "Figure 3. Main\nFigure S3. More") == ["Figure S3. More 2"])
        #expect(lines("Figure 3", "Figure S3. More\nFIGURE 3 | Main") == ["FIGURE 3 | Main 2"])
        #expect(lines("the overview", text).isEmpty)
    }

    @Test func paragraphsAreDenserThanLabels() {
        let line = CGRect(x: 0, y: 0, width: 300, height: 12)
        #expect(ChatFigureLayout.readsAsParagraph(String(repeating: "word ", count: 14), in: line))
        #expect(!ChatFigureLayout.readsAsParagraph("Encoder Decoder Head", in: line))
        #expect(ChatFigureLayout.readsAsParagraph(String(repeating: "方法", count: 14), in: line))
        #expect(ChatFigureLayout.endsFigure("Fig. 6. Loss.", in: line) && ChatFigureLayout.endsFigure("图6 损失", in: line))
        #expect(!ChatFigureLayout.endsFigure("Figure skating", in: line))
    }

    @Test func pagesWithNothingToGoBySayOnlyWhatTheyAre() throws {
        let url = try makePDF(pages: ["Nothing here"])
        defer { try? FileManager.default.removeItem(at: url) }
        let document = try #require(PDFDocument(url: url))
        let found = try #require(ChatFigureFinder.find(in: document, page: 1, figure: "Figure 1", anchors: [["Encoder"], []]))
        #expect(found.region == CGRect(x: 0, y: 0, width: 400, height: 300) && found.parts == [nil, nil])
        #expect(ChatFigureFinder.find(in: document, page: 2, figure: nil, anchors: []) == nil)
        #expect(ChatFigureFinder.find(in: document, page: 0, figure: nil, anchors: []) == nil)
    }
}
