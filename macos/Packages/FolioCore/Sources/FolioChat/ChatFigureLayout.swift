import CoreGraphics
import Foundation

/// Where a figure is on its page, for a figure tour (CHAT-20): from the places of the words printed in it (its parts'
/// anchors) and of its caption. PDF coordinates: the origin at the bottom left, y going up. Port: the Windows
/// transcript host (chatFigure.ts).
public enum ChatFigureLayout {
    public struct Result: Equatable, Sendable {
        /// The part of the page to show.
        public var region: CGRect
        /// Each anchor's place on the page, or nil where it was not found.
        public var anchors: [CGRect?]
    }

    /// `candidates`: for each part, every place its anchor's words are on the page (labels may appear in the text too).
    /// `caption`: the caption's first line, when found. `page`: the page's box.
    public static func layout(candidates: [[CGRect]], caption: CGRect?, page: CGRect) -> Result {
        // Each label where the figure is: near the caption, or near the other labels when there is no caption.
        var chosen: [CGRect?] = candidates.map { $0.count == 1 ? $0[0] : nil }
        let settled = chosen.compactMap { $0 }
        let center: CGPoint? = caption.map { CGPoint(x: $0.midX, y: $0.maxY + page.height * 0.15) }
            ?? (settled.isEmpty ? nil : CGPoint(x: settled.map(\.midX).reduce(0, +) / CGFloat(settled.count),
                                                y: settled.map(\.midY).reduce(0, +) / CGFloat(settled.count)))
        for (index, places) in candidates.enumerated() where places.count > 1 {
            chosen[index] = center.map { c in places.min { hypot($0.midX - c.x, $0.midY - c.y) < hypot($1.midX - c.x, $1.midY - c.y) } ?? places[0] } ?? places[0]
        }
        // A label far from the others (the same words in the body text) is not the figure's.
        if let caption {
            for index in chosen.indices {
                if let rect = chosen[index], rect.maxY < caption.minY - 4 || rect.minY > caption.maxY + page.height * 0.6 { chosen[index] = nil }
            }
        }
        let found = chosen.compactMap { $0 }
        var region: CGRect
        if let first = found.first {
            region = found.dropFirst().reduce(first) { $0.union($1) }
            region = region.insetBy(dx: -page.width * 0.06, dy: -page.height * 0.045)
            if let caption, caption.maxY <= region.minY + page.height * 0.05, region.minY - caption.maxY < page.height * 0.3 {
                // Down to the caption, and as wide as it (a figure is usually as wide as its caption).
                region = CGRect(x: min(region.minX, caption.minX - 6), y: caption.maxY + 2,
                                width: max(region.maxX, caption.maxX + 6) - min(region.minX, caption.minX - 6), height: region.maxY - caption.maxY - 2)
            }
        } else if let caption {
            // No label found (a picture without text): the space above the caption.
            let wide = caption.width > page.width * 0.45
            let x = wide ? page.minX + page.width * 0.06 : caption.minX - 6
            let width = wide ? page.width * 0.88 : min(page.width * 0.48, page.maxX - x)
            region = CGRect(x: x, y: caption.maxY + 2, width: width, height: page.height * 0.38)
        } else {
            region = page
        }
        region = region.intersection(page)
        if region.isNull || region.width < 20 || region.height < 20 { region = page }
        return Result(region: region, anchors: chosen.map { rect in rect.flatMap { region.intersects($0) ? $0 : nil } })
    }

    // MARK: The drawing's own extent

    /// Where to look for the whole drawing, once its labels and caption are known: above the caption, as wide as the
    /// text when the caption is (a figure across both columns), else around the labels; up to a quarter page above
    /// them. Nil without a caption or labels (the region from `layout` stands).
    public static func searchArea(labels: CGRect?, caption: CGRect?, page: CGRect) -> CGRect? {
        guard let labels, let caption, caption.maxY <= labels.minY + page.height * 0.05 else { return nil }
        let margin = page.width * 0.04
        let wide = caption.width > page.width * 0.45 || labels.width > page.width * 0.45
        let minX = wide ? page.minX + margin : max(page.minX + margin, min(labels.minX, caption.minX) - page.width * 0.22)
        let maxX = wide ? page.maxX - margin : min(page.maxX - margin, max(labels.maxX, caption.maxX) + page.width * 0.22)
        let top = min(page.maxY - page.height * 0.03, labels.maxY + page.height * 0.25)
        let area = CGRect(x: minX, y: caption.maxY + 1, width: maxX - minX, height: top - caption.maxY - 1)
        return area.width > 20 && area.height > 20 ? area : nil
    }

    /// A picture of `area` at one pixel a point, as whether each pixel has ink (rows from the top).
    public struct Ink: Sendable {
        public var width: Int
        public var height: Int
        public var mark: [Bool]
        public init(width: Int, height: Int, mark: [Bool]) {
            self.width = width
            self.height = height
            self.mark = mark
        }
    }

    /// The drawing in `area`: from its labels up to where a band of blank page above them begins (the text above the
    /// figure), down to the caption, and across to its ink (to a blank band of its own beside a figure in one column:
    /// the other column's text). PDF coordinates, a few points of margin.
    /// `isBodyText`: whether the page's text in a rect (PDF coordinates) reads as a paragraph — a blank band above
    /// the drawing ends it only when such text is above it (a figure's rows of panels have blank bands between them).
    public static func fit(area: CGRect, labels: CGRect, caption: CGRect, page: CGRect, ink: Ink,
                           isBodyText: (CGRect) -> Bool = { _ in true }) -> CGRect {
        let wide = caption.width > page.width * 0.45 || labels.width > page.width * 0.45
        // Labels in the picture's rows and columns (y down).
        let core = (x0: max(0, Int(labels.minX - area.minX)), x1: min(ink.width - 1, Int(labels.maxX - area.minX)),
                    y0: max(0, Int(area.maxY - labels.maxY)), y1: min(ink.height - 1, Int(area.maxY - labels.minY)))
        guard core.x0 <= core.x1, core.y0 <= core.y1 else { return labels }
        func rowHasInk(_ y: Int, _ x0: Int, _ x1: Int) -> Bool { (x0...x1).contains { ink.mark[y * ink.width + $0] } }
        func columnHasInk(_ x: Int, _ y0: Int, _ y1: Int) -> Bool { (y0...y1).contains { ink.mark[$0 * ink.width + x] } }
        // Up: over the labels' columns and a little beside, to the first blank band.
        let span = (max(0, core.x0 - 20), min(ink.width - 1, core.x1 + 20))
        var top = core.y0, blank = 0
        var y = core.y0 - 1
        while y >= 0 {
            if rowHasInk(y, span.0, span.1) { top = y; blank = 0; y -= 1; continue }
            blank += 1
            if blank < 10 { y -= 1; continue }
            // A blank band: what is above it — the text before the figure, or more of the figure?
            guard let next = stride(from: y - 1, through: 0, by: -1).first(where: { rowHasInk($0, span.0, span.1) }) else { break }
            var bandTop = next, gap = 0
            for row in stride(from: next, through: 0, by: -1) {
                if rowHasInk(row, span.0, span.1) { bandTop = row; gap = 0 } else { gap += 1; if gap >= 6 { break } }
            }
            let band = CGRect(x: area.minX + CGFloat(span.0), y: area.maxY - CGFloat(next + 1),
                              width: CGFloat(span.1 - span.0 + 1), height: CGFloat(next - bandTop + 1))
            if isBodyText(band) { break }
            blank = 0
            y = next
        }
        // Down: everything to the caption.
        var bottom = core.y1
        for y in stride(from: ink.height - 1, to: core.y1, by: -1) where rowHasInk(y, span.0, span.1) { bottom = y; break }
        // Across: all its ink when it spans the page; else out from the labels to a blank band.
        var left = core.x0, right = core.x1
        if wide {
            if let first = (0..<ink.width).first(where: { columnHasInk($0, top, bottom) }) { left = min(left, first) }
            if let last = (0..<ink.width).last(where: { columnHasInk($0, top, bottom) }) { right = max(right, last) }
        } else {
            blank = 0
            for x in stride(from: core.x0 - 1, through: 0, by: -1) {
                if columnHasInk(x, top, bottom) { left = x; blank = 0 } else { blank += 1; if blank >= 14 { break } }
            }
            blank = 0
            for x in core.x1 + 1 ..< ink.width {
                if columnHasInk(x, top, bottom) { right = x; blank = 0 } else { blank += 1; if blank >= 14 { break } }
            }
        }
        let fitted = CGRect(x: area.minX + CGFloat(left), y: area.maxY - CGFloat(bottom + 1), width: CGFloat(right - left + 1), height: CGFloat(bottom - top + 1))
        return fitted.union(labels).insetBy(dx: -5, dy: -5).intersection(page)
    }

    /// Text that fills its rect as a paragraph does: many letters for its size (a figure's labels are sparse).
    public static func readsAsParagraph(letters: Int, in rect: CGRect) -> Bool {
        letters >= 25 && Double(letters) >= 0.012 * rect.width * rect.height
    }

    /// Where an anchor's mark goes in the image of `region` (fractions, from the top left): just before the label, so
    /// that its words stay readable.
    public static func pin(_ anchor: CGRect, in region: CGRect) -> CGPoint {
        // The label's shorter side is its text size (vertical labels are tall and narrow).
        let x = max(anchor.minX - max(min(anchor.width, anchor.height), 7) * 0.9, region.minX + 4)
        return CGPoint(x: (x - region.minX) / region.width, y: 1 - (anchor.midY - region.minY) / region.height)
    }

    /// The words a caption starts with ("Figure 2", "Fig. 2") in the forms papers write them.
    public static func captionForms(_ figure: String) -> [String] {
        guard let number = figure.range(of: #"\d+[a-z]?"#, options: .regularExpression).map({ String(figure[$0]) }) else { return [figure] }
        return ["Figure \(number)", "Fig. \(number)", "Fig \(number)", "图 \(number)", "Figure\(number)"]
    }
}
