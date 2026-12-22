import CoreGraphics
import Foundation
import PDFKit

public extension SelectionLayout {
    /// The text of a page: what is drawn on it, and the hidden text of a scan that was recognised. Nil where only PDFKit can
    /// tell what the page says: one set from top to bottom.
    init?(page: PDFPage) {
        guard let cgPage = page.pageRef else { return nil }
        let interpreter = ContentInterpreter()
        interpreter.run(page: cgPage)
        if interpreter.fonts.contains(where: \.encoding.isVertical) { return nil }
        self.init(glyphs: Self.glyphs(interpreter, on: page, within: ScannedPDF.effectiveCrop(cgPage).insetBy(dx: -1, dy: -1)))
    }

    /// The glyphs of a page in the order they are drawn, without white space and what is not on the page.
    internal static func glyphs(_ interpreter: ContentInterpreter, on page: PDFPage, within box: CGRect) -> [SelectionGlyph] {
        let glyphs = interpreter.glyphs
        // Where the font does not say what a glyph is, what PDFKit reads there is used.
        let unsure = glyphs.contains { !$0.reliable }
        let fallback = unsure ? PageText.FallbackText(page: page) : nil
        var result: [SelectionGlyph] = []
        result.reserveCapacity(glyphs.count)
        let spacing = PageText.letterSpacing(interpreter)
        var space = false, last: Glyph?
        for g in glyphs where g.size > 0.5 && g.size < 2000 {
            let text = (g.reliable ? g.text : fallback?.text(at: g) ?? g.text) ?? ""
            if !text.isEmpty, text.unicodeScalars.allSatisfy({ CharacterSet.whitespacesAndNewlines.contains($0) }) {
                space = true
                continue
            }
            // Text of a page a figure was cropped from. (Hidden text is not drawn, so no clipping area says anything about it.)
            if g.isClipped, g.isVisible || g.renderMode != 3 { continue }
            let origin = g.origin, end = g.end
            guard box.contains(CGPoint(x: (origin.x + end.x) / 2, y: (origin.y + end.y) / 2 + (g.depth == nil ? 0 : -g.size / 2))) else { continue }
            // Fonts often have no space: the words are only set apart.
            if !space, let last, hypot(end.x - origin.x, end.y - origin.y) > 0 {
                let along = CGVector(dx: cos(g.angle), dy: sin(g.angle)), gap = CGVector(dx: origin.x - last.end.x, dy: origin.y - last.end.y)
                let threshold = PageText.wordGap + (last.run == g.run ? spacing[g.run] ?? 0 : 0)
                space = gap.dx * along.dx + gap.dy * along.dy > min(g.size, last.size) * threshold && abs(gap.dy * along.dx - gap.dx * along.dy) < g.size
            }
            last = g
            result.append(SelectionGlyph(text: text, x: origin.x, y: origin.y, dx: end.x - origin.x, dy: end.y - origin.y, size: g.size, space: space, hangs: g.depth != nil, loose: g.renderMode == 3))
            space = false
        }
        return result
    }
}
