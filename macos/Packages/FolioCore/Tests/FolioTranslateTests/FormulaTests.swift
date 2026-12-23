import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import FolioTranslate

/// Formulas are found whatever their fonts are called, and whole (as the Windows FormulaTests).
@Suite struct FormulaTests {
    // MARK: Pages

    /// T: the text. S: a journal's symbol font, its glyphs named after their places. V: its variables.
    enum Face: String { case T, S, V }

    /// Pieces of a line in their fonts, each character half an em wide.
    static func line(_ pieces: [(Face, String)], x: Double = 50, y: Double, size: Double = 10) -> String {
        var x = x, out = ""
        for (face, text) in pieces {
            let escaped = text.replacingOccurrences(of: "(", with: "\\(").replacingOccurrences(of: ")", with: "\\)")
            out += "BT /\(face.rawValue) \(size) Tf \(x) \(y) Td (\(escaped)) Tj ET\n"
            x += Double(text.count) * size / 2
        }
        return out
    }

    static func layout(_ content: String) -> PageLayout {
        let widths = "/FirstChar 32 /LastChar 126 /Widths [\(Array(repeating: "500", count: 95).joined(separator: " "))]"
        let places = "[33 /exclam 35 /uniFF11 40 /eth /Thorn 43 /thorn 45 /C0 50 /two 61 /onequarter 91 /onehalf 93 /C138 109 /C18 123 /f 125 /g]"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /T 5 0 R /S 6 0 R /V 7 0 R >> >> >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Times-Roman /Encoding /WinAnsiEncoding \(widths) >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /AdvUnknown1 /Encoding << /Type /Encoding /Differences \(places) >> \(widths) >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /AdvUnknown2 /Encoding /WinAnsiEncoding \(widths) >>",
        ]
        var out = "%PDF-1.4\n", offsets: [Int] = []
        for (i, object) in objects.enumerated() {
            offsets.append(out.utf8.count)
            out += "\(i + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = out.utf8.count
        out += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { out += String(format: "%010d 00000 n \n", offset) }
        out += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        let data = Data(out.utf8)
        var analyzer = LayoutAnalyzer()
        return analyzer.analyze(document: PDFDocument(data: data)!, cgDocument: CGPDFDocument(CGDataProvider(data: data as CFData)!)!, pages: [1])[0]
    }

    /// Text around the formulas, so that the page has a text face.
    static func body(top: Double) -> String {
        (0..<8).map { line([(.T, "The running text of the paper goes on for a number of lines here, as text does \($0).")], y: top - Double($0) * 12) }.joined()
    }

    @Test func formulasInFontsWithUnknownNamesAreKept() {
        let page = Self.line([(.T, "Let "), (.V, "G"), (.S, " = ("), (.V, "V, E"), (.S, ")"), (.T, " be the graph of all voxels and "), (.V, "x"), (.S, " 2 {"),
                              (.V, "a, b"), (.S, "}"), (.T, " one of them,")], y: 700)
            + Self.line([(.T, "where "), (.V, "G"), (.S, "!{"), (.T, "C, B, M"), (.S, "}"), (.T, " maps the graph and "), (.S, "["), (.V, "u, v, w"), (.S, "]"), (.T, " lists its edges.")], y: 688)
            + Self.body(top: 640)
        let layout = Self.layout(page)
        let segments = SegmentBuilder.segments(for: layout)
        #expect(segments.first?.source == "Let {v1} be the graph of all voxels and {v2} one of them, where {v3} maps the graph and {v4} lists its edges.")
        let text = layout.blocks.first?.text ?? ""
        #expect(text.contains("G = (V, E)") && text.contains("x ∈ {a, b}") && text.contains("G→{C, B, M}"), "\(text)")
    }

    @Test func anEquationIsKeptWhenItsNumberStandsUnderIt() {
        let page = Self.body(top: 740)
            + Self.line([(.V, "L"), (.S, "("), (.V, "x, y"), (.S, ") = "), (.T, "max"), (.S, "("), (.V, "x"), (.S, " + "), (.V, "y, x"), (.S, ")"), (.T, " for all inner "), (.V, "x"), (.S, " 2 {"),
                         (.V, "a, b, c"), (.S, "}")], x: 80, y: 620)
            + Self.line([(.T, "(9)")], x: 320, y: 607) + Self.body(top: 570)
        let sources = SegmentBuilder.segments(for: Self.layout(page)).map(\.source)
        #expect(!sources.isEmpty && !sources.contains { $0.contains("inner") }, "\(sources)")
    }

    @Test func aTableOfSymbolsStaysATable() {
        var page = Self.body(top: 740)
        for y in [620.0, 604, 540] { page += "50 \(y) 330 0.5 re f\n" }
        for (row, name) in ["Loss", "Dice", "Ours", "Other"].enumerated() {
            let y = 608 - Double(row) * 17
            page += Self.line([(.T, name)], x: 54, y: y)
            for column in 0..<6 { page += Self.line([(.V, "uvwxyz".map { String($0) }[(row + column) % 6]), (.S, "="), (.V, "abcdef".map { String($0) }[column])], x: 120 + Double(column) * 42, y: y) }
        }
        let layout = Self.layout(page + Self.body(top: 500))
        let cells = layout.blocks.filter { $0.kind == .tableCell }.map(\.text)
        #expect(cells.contains("Loss") && cells.contains("Other"), "\(layout.blocks.map(\.text))")
    }

    @Test func linesNumberedInFullWidthDigitsAreRead() {
        let lines = (0..<4).map { Self.line([(.S, "#"), (.T, " for each item of the list do")], y: 700 - Double($0) * 12) }.joined()
        #expect(Self.layout(lines + Self.body(top: 600)).blocks.contains { $0.text.contains("１ for each item") })
    }

    // MARK: Characters

    /// Characters half an em wide in fonts by name.
    static func chars(_ pieces: [(String, String)]) -> [PageChar] {
        var result: [PageChar] = []
        for (name, text) in pieces {
            var font = FontInfo.unknown
            font.name = name
            for ch in text {
                result.append(PageChar(text: String(ch), rect: CGRect(x: Double(result.count) * 5, y: 0, width: 5, height: 12), isSpace: ch == " ", isNewline: false,
                                       size: 10, baseline: 2, font: font, color: .black, run: 0, isRotated: false))
            }
        }
        return result
    }

    /// The text with what is marked as a formula in ⟦⟧.
    static func marked(_ pieces: [(String, String)]) -> String {
        var line = chars(pieces)
        MathDetector.mark(&line)
        var out = "", inside = false
        for c in line {
            if c.isMath != inside { out += inside ? "⟧" : "⟦"; inside = c.isMath }
            out += c.text
        }
        return out + (inside ? "⟧" : "")
    }

    @Test func numbersBelongToTheirFormula() {
        #expect(Self.marked([("Times", "with a 3 × 3 kernel")]) == "with a ⟦3 × 3⟧ kernel")
        #expect(Self.marked([("Times", "crops of 700 × 605 pixels")]) == "crops of ⟦700 × 605⟧ pixels")
        #expect(Self.marked([("Times", "and "), ("CMMI10", "σ"), ("Times", " = 0.25 for all")]) == "and ⟦σ = 0.25⟧ for all")
        #expect(Self.marked([("Times", "a seed = 42 is set")]) == "a seed = 42 is set")
        #expect(Self.marked([("Times", "about "), ("CMMI10", "k"), ("Times", " = 5-fold runs")]) == "about ⟦k⟧ = 5-fold runs")
    }

    @Test func uprightGreekCapitalsAreVariables() {
        #expect(Self.marked([("Times", "the parameters Θ of it")]) == "the parameters ⟦Θ⟧ of it")
        #expect(Self.marked([("Times", "a load of 10 kΩ or so")]) == "a load of 10 kΩ or so")
        #expect(Self.marked([("Times", "the ΔF508 mutation")]) == "the ΔF508 mutation")
        #expect(Self.marked([("Times", "ΤΟ ΣΥΣΤΗΜΑ ΤΩΝ ΘΕΩΝ")]) == "ΤΟ ΣΥΣΤΗΜΑ ΤΩΝ ΘΕΩΝ")
    }

    @Test func fontsOfFormulasAreToldByWhatIsSetInThem() {
        let text = String(repeating: "the running text of the paper goes on ", count: 12)
        let page = Self.chars([("F1", text), ("F13", "x"), ("F7", "(1)"), ("F1", " and "), ("F13", "y"), ("F7", "(2)"), ("F1", " and "), ("F13", "z"), ("F7", "max"), ("F1", " and "),
                               ("F13", "u"), ("F1", " and "), ("F13", "v"), ("F1", " and "), ("F13", "w"), ("F1", " and "),
                               // A heading spaced out, code, and a bold word are text.
                               ("F20", "a r t i c l e"), ("F1", " and "), ("CMTT10", "a = b + c * d / e - f"), ("F1", " and "), ("F21", "bold words here")])
        #expect(MathDetector.faces(in: [page]) == ["F13", "F7"])
        // Once is enough right against a formula; a letter by itself in the text is not one.
        #expect(MathDetector.faces(in: [Self.chars([("F1", text), ("F9", "s"), ("CMSY10", "("), ("F1", " and "), ("F8", "b"), ("F1", " and so on")])]) == ["F9"])
        // Icelandic is no symbol font.
        #expect(MathDetector.faces(in: [Self.chars([("F1", "það er góð þýðing og það er satt")])]).isEmpty)
    }

    @Test func symbolFontsNamedAfterTheirPlacesAreReadByPlace() {
        #expect(FontEncoding.isRenamedSymbolFont([1: "onequarter", 2: "eth", 3: "Thorn", 4: "C18"]))
        #expect(FontEncoding.isRenamedSymbolFont([1: "C0", 2: "two"]))
        // A text font that has them all, a font of big signs, TeX's own symbol font.
        #expect(!FontEncoding.isRenamedSymbolFont([1: "onequarter", 2: "eth", 3: "a", 4: "e"]))
        #expect(!FontEncoding.isRenamedSymbolFont([1: "C80", 2: "C90"]))
        #expect(!FontEncoding.isRenamedSymbolFont([1: "minus", 2: "element", 3: "braceleft"]))
        let signs = ["onequarter", "eth", "Thorn", "thorn", "onehalf", "C138", "C0", "C18", "two", "f", "g", "j", "eight", "seven", "exclam", "P"].map { FontEncoding.renamedSymbol($0) ?? "?" }
        #expect(signs.joined() == "=()+[]−⊆∈{}|∀↦→P")
        #expect(FontEncoding.renamedSymbol("C200") == nil)
        #expect(MathDetector.isMathFont("AdvP4C4E59") && !MathDetector.isMathFont("AdvTT5235d5a9"))
    }

    @Test func accentsDrawnApartJoinTheirLetters() {
        /// The accent is drawn over the letter after it.
        func word(_ font: String, _ text: String) -> [PageChar] {
            var line = Self.chars([(font, text)])
            var shift = 0.0
            for i in line.indices {
                line[i].rect.origin.x -= shift
                if "˜´¨".contains(line[i].text) { shift += 5 }
                line[i].glyphs = [i]
            }
            PageText.joinAccents(&line)
            return line
        }
        let name = word("SFRM1000", "Galv˜ao")
        #expect(name.map(\.text).joined() == "Galvão")
        #expect(name[4].glyphs == [4, 5], "both glyphs are taken out together")
        #expect(word("SFRM1000", "na¨ıve").map(\.text).joined() == "naïve")
        // Over a variable.
        #expect(word("CMMI10", "a˜xb").map(\.text).joined() == "a˜xb")
    }
}
