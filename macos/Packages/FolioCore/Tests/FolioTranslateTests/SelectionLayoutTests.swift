import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import FolioTranslate

/// What a drag on a page selects. `shared/text-selection/` holds pages and drags that Windows checks as well
/// (`windows/web/scripts/text-selection.test.mjs`).
@Suite struct SelectionLayoutTests {
    struct Sample: Decodable, Sendable {
        struct Run: Decodable, Sendable { var text: String; var x: Double, y: Double, size: Double; var at: [Double], wide: [Double]; var hangs: Bool? }
        struct Case: Decodable, Sendable { var name: String; var from: [Double], to: [Double]; var unit: String?; var text: String; var boxes: [[Double]] }
        var height: Double
        var runs: [Run]
        var cases: [Case]

        init(_ name: String) throws {
            let root = (0..<6).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
            self = try JSONDecoder().decode(Sample.self, from: Data(contentsOf: root.appending(path: "shared/text-selection/\(name).json")))
        }

        var glyphs: [SelectionGlyph] {
            runs.flatMap { run -> [SelectionGlyph] in
                var letters: [SelectionGlyph] = [], space = false
                for c in run.text.unicodeScalars {
                    if c == " " { space = true; continue }
                    if CharacterSet.nonBaseCharacters.contains(c), !letters.isEmpty, letters.count == run.at.count { letters[letters.count - 1].text.unicodeScalars.append(c); continue }
                    let i = letters.count
                    letters.append(SelectionGlyph(text: String(c), x: run.x + run.at[i], y: run.y, dx: run.wide[i], dy: 0, size: run.size, space: space, hangs: run.hangs ?? false))
                    space = false
                }
                return letters
            }
        }
    }

    private func drag(_ layout: SelectionLayout, from: (Double, Double), to: (Double, Double), unit: SelectionLayout.Unit = .letter) throws -> Range<SelectionLayout.Place>? {
        let anchor = try #require(layout.spot(x: from.0, y: from.1)).place, focus = try #require(layout.spot(x: to.0, y: to.1, anchor: anchor)).place
        let a = layout.unit(unit, around: anchor), b = layout.unit(unit, around: focus)
        return layout.range(min(a.lowerBound, b.lowerBound), max(a.upperBound, b.upperBound))
    }

    @Test(arguments: ["two-columns", "chinese"]) func dragsSelectWhatTheyCover(_ name: String) throws {
        let sample = try Sample(name), layout = SelectionLayout(glyphs: sample.glyphs)
        for item in sample.cases {
            let unit: SelectionLayout.Unit = item.unit == "word" ? .word : item.unit == "line" ? .line : .letter
            let range = try #require(try drag(layout, from: (item.from[0], sample.height - item.from[1]), to: (item.to[0], sample.height - item.to[1]), unit: unit), "\(item.name)")
            #expect(layout.text(range) == item.text, "\(item.name)")
            let boxes = layout.quads(range).map { [$0.topLeft.x, sample.height - $0.topLeft.y, $0.topRight.x, sample.height - $0.bottomRight.y] }
            #expect(boxes.count == item.boxes.count, "\(item.name)")
            for (box, expected) in zip(boxes, item.boxes) { #expect(zip(box, expected).allSatisfy { abs($0 - $1) < 0.2 }, "\(item.name): \(box) for \(expected)") }
        }
        // Every letter of the page is in exactly one line.
        #expect(layout.rows.flatMap { $0.glyphs.map(\.id) }.sorted() == Array(sample.glyphs.indices))
    }

    private func line(_ text: String, x: Double = 50, y: Double, size: Double = 10, tilt: Double = 0, wide: Double? = nil, loose: Bool = false) -> [SelectionGlyph] {
        var letters: [SelectionGlyph] = [], space = false
        let step = wide ?? size / 2
        for (i, c) in text.enumerated() {
            if c == " " { space = true; continue }
            letters.append(SelectionGlyph(text: String(c), x: x + Double(i) * step, y: y + Double(i) * step * tilt, dx: step, dy: tilt * step, size: size, space: space, loose: loose))
            space = false
        }
        return letters
    }

    @Test func theNumbersOfTheLinesAreNotPartOfTheText() throws {
        let rows = (0..<12).map { (y: 700 - 12 * Double($0), text: "line \(Array("abcdefghijkl")[$0]) of the manuscript") }
        let layout = SelectionLayout(glyphs: rows.enumerated().flatMap { i, row in line("\(i + 1)", x: 20, y: row.y, size: 7) + line(row.text, y: row.y) })
        #expect(layout.text(try #require(try drag(layout, from: (40, 703), to: (400, 678)))) == "line a of the manuscript\nline b of the manuscript\nline c of the manuscript")
        #expect(layout.text(try #require(try drag(layout, from: (19, 703), to: (30, 691)))) == "1\n2")
    }

    @Test func aScanALittleAskewKeepsItsLinesApart() throws {
        let text = "a rather long line that goes on and on until the other side of the page is near", tilt = 0.012
        let layout = SelectionLayout(glyphs: (0..<6).flatMap { line("\($0) \(text)", y: 700 - 12 * Double($0), tilt: tilt) })
        #expect(layout.text(try #require(try drag(layout, from: (48, 691), to: (520, 691 + 470 * tilt)))) == "1 \(text)")
    }

    @Test func theLinesOfAScanSetAlikeAreSelectedAlike() throws {
        let sizes = [16.1, 13.8, 13.9, 15, 15, 16.5], steps = [0.0, 34, 58, 83, 106, 130]
        let latin = sizes.indices.flatMap { i in
            line(i == 0 ? "the title that stands over all of the page" : "these are the words of line \(Array("abcdef")[i]) of a page that was scanned", y: 700 - steps[i], size: sizes[i], wide: i == 0 ? 8.6 : 6, loose: true)
        }
        let chinese = [(21.9, 0.0), (18.5, 31), (17.4, 55), (16.1, 78)].enumerated().flatMap { i, at in
            line("近年来深度学习方法在图像识别", y: 500 - at.1, size: at.0, wide: i == 0 ? 20 : 14, loose: true)
        }
        let rows = SelectionLayout(glyphs: latin + chinese).rows
        for (first, last, size) in [(1, 5, 15.0), (7, 9, 14.0)] {
            let meets = (first..<last).map { rows[$0].v + rows[$0].below < rows[$0 + 1].v + rows[$0 + 1].above + 0.01 }
            #expect(rows[first...last].allSatisfy { abs($0.s - size) < 0.01 } && Set(meets).count == 1, "\(rows[first...last].map(\.s)) \(meets)")
        }
        #expect(abs(rows[6].s - 20) < 0.01)
    }

    @Test func arabicIsReadFromRightToLeft() throws {
        let drawn = String("مرحبا 2026 سلام".reversed()).replacingOccurrences(of: "6202", with: "2026")
        let layout = SelectionLayout(glyphs: line(drawn, y: 700))
        #expect(layout.text(try #require(layout.wholePage)) == "مرحبا 2026 سلام")
    }

    @Test func fromPageToPageWithoutPageNumbersAndRunningHeads() throws {
        func page(_ n: Int) -> SelectionLayout {
            SelectionLayout(glyphs: line("A running head \(n)", y: 760) + line("the text of page \(["x", "y", "z"][n])", y: 700) + line("goes on here", y: 688) + line("\(n)", x: 300, y: 30))
        }
        let layout = page(2)
        #expect(layout.text(try #require(layout.wholeText(others: [page(1)]))) == "the text of page z\ngoes on here")
    }

    @Test func copiedWordsAreOneParagraph() {
        #expect(SelectionLayout.flowing("a seg-\nmentation of\nimages ") == "a segmentation of images")
        #expect(SelectionLayout.flowing("医学图\n像的 U-Net\n分割") == "医学图像的 U-Net 分割")
    }

    @Test func wordsAreFoundByTheirPlaceInThePagesText() throws {
        let layout = SelectionLayout(glyphs: line("one two three", y: 700) + line("four five six", y: 688)), text = layout.pageText as NSString
        let start = text.range(of: "three").location, end = text.range(of: " five").location
        #expect(layout.text(try #require(layout.range(ofPageText: start..<end))) == "three\nfour")
        #expect(layout.text(try #require(layout.range(ofPageText: 0..<text.length))) == "one two three\nfour five six")
    }

    @Test func theArrowKeysGoLetterByLetterAndLineByLine() throws {
        let layout = SelectionLayout(glyphs: line("abc", y: 700) + line("defgh", y: 688))
        #expect(layout.place(beside: .init(row: 0, index: 3), .right) == .init(row: 1, index: 0))
        #expect(layout.place(beside: .init(row: 0, index: 3), .down) == .init(row: 1, index: 3))
        #expect(layout.place(beside: .init(row: 0, index: 3), .up) == nil)
    }

    @Test func theWordsUnderAHighlightAreThoseItWasMadeFrom() throws {
        for name in ["two-columns", "chinese"] {
            let sample = try Sample(name), layout = SelectionLayout(glyphs: sample.glyphs)
            for item in sample.cases where item.unit == nil {
                let range = try #require(try drag(layout, from: (item.from[0], sample.height - item.from[1]), to: (item.to[0], sample.height - item.to[1])))
                #expect(layout.text(under: layout.quads(range, marked: true)) == item.text, "\(item.name)")
            }
        }
    }

    /// The glyphs of a real page: drawn text, the hidden text of a scan, nothing outside the page.
    @Test func aPagesOwnTextAndHiddenText() throws {
        let data = NSMutableData(), consumer = try #require(CGDataConsumer(data: data))
        var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        for (text, x, y, mode) in [("Drawn words here", 40.0, 200.0, CGTextDrawingMode.fill), ("Hidden words here", 40, 180, .invisible), ("Off the page", 40, -60, .fill)] {
            context.setTextDrawingMode(mode)
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font])), context)
        }
        context.endPDFPage()
        context.closePDF()
        let page = try #require(PDFDocument(data: data as Data)?.page(at: 0)), layout = try #require(SelectionLayout(page: page))
        #expect(layout.pageText == "Drawn words here\nHidden words here\n")
        let quad = try #require(layout.quads(layout.unit(.word, around: .init(row: 0, index: 7))).first)
        #expect(abs(quad.bounds.minX - 40 - 12 * 2.78) < 6 && quad.bounds.height > 11 && quad.bounds.height < 15)
    }
}
