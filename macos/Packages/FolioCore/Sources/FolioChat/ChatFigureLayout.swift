import CoreGraphics
import Foundation

/// Where a figure is on its page, for a figure tour (CHAT-20): from the places of the words printed in it (its parts'
/// labels), its caption and the page's ink. Rects are in points of the page as it is shown, the origin at the bottom
/// left, y going up. `ChatFigureFinder` reads them from a PDF. Port: the Windows transcript host (figureLayout.ts).
public enum ChatFigureLayout {
    /// A place where a label's words are on the page.
    public struct Place: Equatable, Sendable {
        public var rect: CGRect
        /// In a line of body text, or inside a longer word: the figure's only when it turns out to be in the figure.
        public var isDoubtful: Bool
        public init(_ rect: CGRect, isDoubtful: Bool = false) {
            self.rect = rect
            self.isDoubtful = isDoubtful
        }
    }

    /// A line that may be the figure's caption, and how much it looks like one (`captions(of:in:)`).
    public struct Caption: Equatable, Sendable {
        public var rect: CGRect
        public var score: Int
        public init(_ rect: CGRect, score: Int) {
            self.rect = rect
            self.score = score
        }
    }

    public struct Result: Equatable, Sendable {
        /// The part of the page to show.
        public var region: CGRect
        /// Each label's place in it, or nil where it was not found.
        public var labels: [CGRect?]
    }

    /// The page drawn small (a pixel a point, fewer for a very large page), as whether each pixel has ink, rows from
    /// the top.
    public struct Ink: Sendable {
        public var width: Int
        public var height: Int
        public var mark: [Bool]
        public init(width: Int, height: Int, mark: [Bool]) {
            self.width = width
            self.height = height
            self.mark = mark
        }

        /// Pixels a point for a page of this size.
        public static func scale(for size: CGSize) -> CGFloat { min(1, 1400 / max(size.width, size.height, 1)) }
    }

    // MARK: The figure

    /// `labels`: for each label, every place its words are on the page. `captions`: the lines that may be the caption.
    /// `text`: the page's text in a rect.
    public static func locate(labels: [[Place]], captions: [Caption], page: CGSize, ink: Ink, text: @escaping (CGRect) -> String) -> Result {
        let bounds = CGRect(origin: .zero, size: page)
        let reach = page.height * 0.85
        func above(_ place: CGRect, _ caption: CGRect) -> Bool { place.midY > caption.maxY && place.minY < caption.maxY + reach }
        func below(_ place: CGRect, _ caption: CGRect) -> Bool { place.midY < caption.minY && place.maxY > caption.minY - reach }
        let sure = labels.map { $0.filter { !$0.isDoubtful }.map(\.rect) }

        // The line that looks most like a caption; of several, the one with the most labels over it.
        let caption = captions.max { a, b in
            (a.score, sure.count { $0.contains { above($0, a.rect) } }) < (b.score, sure.count { $0.contains { above($0, b.rect) } })
        }?.rect
        // Over its caption, as figures are, unless the labels are all under it.
        let isUnder = caption.map { caption in
            !sure.contains { $0.contains { above($0, caption) } } && sure.contains { $0.contains { below($0, caption) } }
        } ?? false
        func isBeside(_ place: CGRect) -> Bool { caption.map { isUnder ? below(place, $0) : above(place, $0) } ?? true }

        // Each label once: the place nearest to the labels that are in one place only, else to the caption.
        let places = sure.map { $0.filter(isBeside) }
        let settled = places.filter { $0.count == 1 }.map { $0[0] }
        let center: CGPoint? = if !settled.isEmpty {
            CGPoint(x: settled.map(\.midX).reduce(0, +) / CGFloat(settled.count), y: settled.map(\.midY).reduce(0, +) / CGFloat(settled.count))
        } else {
            caption.map { CGPoint(x: $0.midX, y: isUnder ? $0.minY - page.height * 0.15 : $0.maxY + page.height * 0.15) }
        }
        func nearest(_ places: [CGRect]) -> CGRect? {
            guard let center else { return places.first }
            return places.min { hypot($0.midX - center.x, $0.midY - center.y) < hypot($1.midX - center.x, $1.midY - center.y) }
        }
        var chosen = places.map(nearest)

        var region: CGRect?
        if let core = union(chosen) {
            region = extent(around: core, caption: caption, isUnder: isUnder, page: page, ink: ink, text: text)
        } else if let caption {
            // No label is surely the figure's (a picture without words): what is over the caption.
            let start = CGRect(x: caption.minX, y: caption.maxY, width: caption.width, height: 1)
            region = extent(around: start, caption: caption, isUnder: false, page: page, ink: ink, text: text)
            if region.map({ $0.height < 24 || $0.width < 24 }) ?? true {
                let wide = isWide(caption, page)
                let x = wide ? page.width * 0.06 : caption.minX - 6
                region = CGRect(x: x, y: caption.maxY + 2, width: wide ? page.width * 0.88 : page.width * 0.48, height: page.height * 0.38)
            }
        } else if let around = union(labels.map { nearest($0.map(\.rect)) }) {
            region = around.insetBy(dx: -page.width * 0.06, dy: -page.height * 0.045)
        }
        var shown = (region ?? bounds).intersection(bounds)
        if shown.isNull || shown.width < 20 || shown.height < 20 { shown = bounds }

        // Words that might have been the text's are the figure's when they are in it.
        for index in chosen.indices where chosen[index] == nil {
            chosen[index] = nearest(labels[index].map(\.rect).filter { shown.insetBy(dx: -1, dy: -1).contains($0) })
        }
        return Result(region: shown, labels: chosen.map { $0.flatMap { shown.intersects($0) ? $0 : nil } })
    }

    private static func union(_ rects: [CGRect?]) -> CGRect? {
        let found = rects.compactMap { $0 }
        return found.first.map { found.dropFirst().reduce($0) { $0.union($1) } }
    }

    /// A caption as wide as the text, or centred on the page: its figure is as wide as the page's text.
    private static func isWide(_ caption: CGRect, _ page: CGSize) -> Bool {
        caption.width > page.width * 0.5 || abs(caption.midX - page.width / 2) < page.width * 0.05
    }

    // MARK: The drawing's own extent

    /// A box of pixels, both ends included; rows from the top.
    private struct Box: Equatable { var x0: Int, x1: Int, y0: Int, y1: Int }

    /// The whole drawing around `core`: out from it in every direction over the page's ink. A blank band ends it only
    /// when what is beyond is not the figure's: a paragraph, a caption, the running head or foot, what is in the
    /// margin (a figure's panels have blank bands between them too).
    static func extent(around core: CGRect, caption: CGRect?, isUnder: Bool, page: CGSize, ink: Ink, text: (CGRect) -> String) -> CGRect? {
        let scale = CGFloat(ink.width) / page.width
        let width = ink.width, height = ink.height
        guard width > 8, height > 8, ink.mark.count >= width * height else { return nil }
        func column(_ x: CGFloat) -> Int { min(max(Int(x * scale), 0), width - 1) }
        func row(_ y: CGFloat) -> Int { min(max(Int((page.height - y) * scale), 0), height - 1) }
        func rect(_ box: Box) -> CGRect {
            CGRect(x: CGFloat(box.x0) / scale, y: page.height - CGFloat(box.y1 + 1) / scale,
                   width: CGFloat(box.x1 - box.x0 + 1) / scale, height: CGFloat(box.y1 - box.y0 + 1) / scale)
        }
        func rowHasInk(_ y: Int, _ x0: Int, _ x1: Int) -> Bool { x0 <= x1 && (x0...x1).contains { ink.mark[y * width + $0] } }
        func columnHasInk(_ x: Int, _ y0: Int, _ y1: Int) -> Bool { y0 <= y1 && (y0...y1).contains { ink.mark[$0 * width + x] } }

        // The text's width, without what is in the margins (line numbers, a preprint's stamp).
        var sides = (0, width - 1)
        let margin = Int(CGFloat(width) * 0.08), strip = 24
        for left in [true, false] {
            let columns = (0..<min(margin + strip, width)).map { left ? $0 : width - 1 - $0 }
            let inked = columns.map { columnHasInk($0, 0, height - 1) }
            guard let first = inked.firstIndex(of: true),
                  let last = (first..<inked.count).first(where: { $0 + 6 <= inked.count && !inked[$0..<($0 + 6)].contains(true) }),
                  last - first < strip, last < margin else { continue }
            if left { sides.0 = columns[last] } else { sides.1 = columns[last] }
        }

        // What the drawing cannot go past: its caption.
        let top = isUnder ? caption.map { row($0.minY) + 1 } ?? 0 : 0
        let bottom = isUnder ? height - 1 : caption.map { row($0.maxY) - 1 } ?? height - 1
        let wide = core.width > page.width * 0.45 || caption.map { isWide($0, page) } ?? false
        var box = Box(x0: max(column(core.minX), sides.0), x1: min(column(core.maxX), sides.1), y0: max(row(core.maxY), top), y1: min(row(core.minY), bottom))
        guard box.x0 <= box.x1, box.y0 <= box.y1 else { return nil }

        func ends(_ box: Box) -> Bool {
            let rect = rect(box)
            return endsFigure(text(rect), in: rect)
        }
        /// A line or two by themselves at the top or bottom of the page.
        func isRunningHead(_ band: Box, up: Bool) -> Bool {
            let zone = Int(CGFloat(height) * 0.09)
            guard up ? band.y1 < zone : band.y0 > height - 1 - zone else { return false }
            let rest = up ? (0...band.y1) : (band.y0...(height - 1))
            guard let first = rest.first(where: { rowHasInk($0, sides.0, sides.1) }), let last = rest.last(where: { rowHasInk($0, sides.0, sides.1) }) else { return false }
            return CGFloat(last - first) < 26 * scale && letters(text(rect(Box(x0: sides.0, x1: sides.1, y0: first, y1: last)))) > 0
        }
        /// The next rows up or down, across `x0…x1`.
        func grown(_ start: Int, up: Bool, _ x0: Int, _ x1: Int) -> Int {
            let step = up ? -1 : 1, limit = up ? top : bottom
            func inside(_ y: Int) -> Bool { up ? y >= limit : y <= limit }
            var edge = start, blank = 0, y = start + step
            while inside(y) {
                if rowHasInk(y, x0, x1) { edge = y; blank = 0; y += step; continue }
                blank += 1
                if blank < 8 { y += step; continue }
                guard let next = stride(from: y, through: limit, by: step).first(where: { rowHasInk($0, x0, x1) }) else { break }
                var far = next, gap = 0, at = next
                while inside(at), gap < 6 {
                    if rowHasInk(at, x0, x1) { far = at; gap = 0 } else { gap += 1 }
                    at += step
                }
                let rows = (min(next, far), max(next, far))
                let columns = (x0...x1).filter { columnHasInk($0, rows.0, rows.1) }
                let band = Box(x0: columns.first ?? x0, x1: columns.last ?? x1, y0: rows.0, y1: rows.1)
                if isRunningHead(band, up: up) || ends(band) { break }
                edge = far
                blank = 0
                y = far + step
            }
            return edge
        }
        /// The next columns to the left or right, over the box's rows.
        func widened(_ start: Int, left: Bool) -> Int {
            let step = left ? -1 : 1, limit = left ? sides.0 : sides.1
            func inside(_ x: Int) -> Bool { left ? x >= limit : x <= limit }
            var edge = start, blank = 0, x = start + step
            while inside(x) {
                if columnHasInk(x, box.y0, box.y1) { edge = x; blank = 0; x += step; continue }
                blank += 1
                if blank < 8 { x += step; continue }
                guard let next = stride(from: x, through: limit, by: step).first(where: { columnHasInk($0, box.y0, box.y1) }) else { break }
                var far = next, gap = 0, at = next
                while inside(at), gap < 6 {
                    if columnHasInk(at, box.y0, box.y1) { far = at; gap = 0 } else { gap += 1 }
                    at += step
                }
                // The other column: any of its paragraphs or captions beside the drawing.
                if !wide, pieces(Box(x0: min(next, far), x1: max(next, far), y0: box.y0, y1: box.y1)).contains(where: ends) { break }
                edge = far
                blank = 0
                x = far + step
            }
            return edge
        }
        /// The rows of ink in `box`, apart where there is a blank band between them.
        func pieces(_ box: Box) -> [Box] {
            var found: [Box] = [], gap = 6
            for y in box.y0...box.y1 {
                guard rowHasInk(y, box.x0, box.x1) else { gap += 1; continue }
                if gap >= 6 { found.append(Box(x0: box.x0, x1: box.x1, y0: y, y1: y)) } else { found[found.count - 1].y1 = y }
                gap = 0
            }
            return found
        }

        // Wider, it may go higher than it did over its labels alone, and the other way round.
        for _ in 0..<4 {
            let before = box
            let span = wide ? sides : (max(sides.0, box.x0 - 4), min(sides.1, box.x1 + 4))
            box.y0 = grown(box.y0, up: true, span.0, span.1)
            box.y1 = grown(box.y1, up: false, span.0, span.1)
            box.x0 = widened(box.x0, left: true)
            box.x1 = widened(box.x1, left: false)
            if box == before { break }
        }
        var fitted = rect(box).union(core).insetBy(dx: -5, dy: -5)
        if let caption {
            // Up to the caption, not into it.
            if isUnder { fitted.size.height = min(fitted.maxY, caption.minY - 1) - fitted.minY }
            else if fitted.minY < caption.maxY + 1 { fitted = CGRect(x: fitted.minX, y: caption.maxY + 1, width: fitted.width, height: fitted.maxY - caption.maxY - 1) }
        }
        return fitted.intersection(CGRect(origin: .zero, size: page))
    }

    // MARK: Text

    private static func letters(_ text: String) -> Int { text.unicodeScalars.count { CharacterSet.alphanumerics.contains($0) } }

    /// Text beyond a blank band that is not the figure's: a paragraph, or a caption.
    static func endsFigure(_ text: String, in rect: CGRect) -> Bool {
        readsAsParagraph(text, in: rect) || text.prefixMatch(of: /(?i)\s*(?:(?:figure|fig\.?|table|scheme|algorithm)\s*[a-z]?\.?\d|[图表]\s*\d)/) != nil
    }

    /// Text that fills its rect as a paragraph does: many letters for its size (a figure's labels are sparse). A
    /// Chinese character takes the room of two letters.
    public static func readsAsParagraph(_ text: String, in rect: CGRect) -> Bool {
        let count = text.unicodeScalars.reduce(0) { $0 + (CharacterSet.alphanumerics.contains($1) ? (isWideCharacter($1) ? 2 : 1) : 0) }
        return count >= 25 && Double(count) >= 0.012 * rect.width * rect.height
    }

    private static func isWideCharacter(_ scalar: Unicode.Scalar) -> Bool { (0x3040...0x9FFF).contains(scalar.value) || (0xAC00...0xD7AF).contains(scalar.value) }

    /// The lines that may be the caption of `figure` ("Figure 2", "Fig. 2a", "图 3-1"): its name at the start of a
    /// line, followed by a full stop or colon (2) or not (1). A mention within a sentence is none, nor is "Figure 12"
    /// for "Figure 1". Ranges of the whole line.
    public static func captions(of figure: String, in text: String) -> [(line: NSRange, score: Int)] {
        let name = figure.trimmingCharacters(in: .whitespaces)
        guard let match = name.firstMatch(of: /(?i)^(.*?)\s*((?:[A-Z]{1,2}[.\-]?)?\d+(?:[.\-–]\d+)*)/) else { return [] }
        let kinds = [("(?:figure|fig\\.?|图)", /(?i)fig|图/), ("(?:table|tab\\.?|表)", /(?i)tab|表/), ("scheme", /(?i)scheme/), ("algorithm", /(?i)algorithm/)]
        let kind = kinds.first { !match.1.isEmpty && match.1.firstMatch(of: $0.1) != nil }?.0 ?? kinds[0].0
        let number = match.2.map { $0 == "-" || $0 == "–" ? "[-–]" : NSRegularExpression.escapedPattern(for: String($0)) }.joined()
        // After the number: a letter of a part ("2a"), then not more of a number ("12", "2.1").
        let pattern = "^[ \\t]*(?:extended data |supplementary |supp\\. )?\(kind)\\s*\(number)(?![0-9])(?![.\\-–][0-9])\\s*([.:：|｜。]?)"
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .anchorsMatchLines]) else { return [] }
        let string = text as NSString
        return expression.matches(in: text, range: NSRange(location: 0, length: string.length)).map { found in
            (string.lineRange(for: NSRange(location: found.range.location, length: 0)), found.range(at: 1).length > 0 ? 2 : 1)
        }
    }
}
