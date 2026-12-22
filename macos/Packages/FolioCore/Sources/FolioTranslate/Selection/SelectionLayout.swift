import CoreGraphics
import Foundation

/// A letter of a page as it is drawn, for selecting text: where its baseline starts, its advance as a vector, its em.
public struct SelectionGlyph: Sendable {
    public var text: String
    public var x: Double, y: Double
    public var dx: Double, dy: Double
    public var size: Double
    /// A space was drawn before it.
    public var space: Bool
    /// It stands on nothing (TeX's large signs hang from their top), so its baseline says little.
    public var hangs: Bool
    /// It was read off a scan, so its em is only about right.
    public var loose: Bool

    public init(text: String, x: Double, y: Double, dx: Double, dy: Double, size: Double, space: Bool = false, hangs: Bool = false, loose: Bool = false) {
        self.text = text
        self.x = x
        self.y = y
        self.dx = dx
        self.dy = dy
        self.size = size
        self.space = space
        self.hangs = hangs
        self.loose = loose
    }
}

/// The text of a page laid out for selecting: what a drag covers, and where it is drawn.
///
/// A page is only glyphs at places; the order they are drawn in is not the order they are read in, and the box a font
/// gives itself is not the height of a line. So neither PDFKit's selection (which follows an order of its own) nor its
/// boxes are used. The glyphs are put into lines by where they stand, scripts, accents and fractions go to the line they
/// belong to, the lines into columns, and the columns into reading order. A drag is then a stretch of that order, and
/// every line of it one box of the line's own height.
///
/// The same as Windows (`windows/web/public/reader/text-selection.mjs`): change both, and `shared/text-selection/` checks
/// both. Everything is in page space (points, y up), whatever the zoom.
public struct SelectionLayout: Sendable {
    /// Before glyph `index` of line `row`.
    public struct Place: Comparable, Hashable, Sendable {
        public var row: Int
        public var index: Int

        public init(row: Int, index: Int) {
            self.row = row
            self.index = index
        }

        public static func < (a: Place, b: Place) -> Bool { (a.row, a.index) < (b.row, b.index) }
    }

    /// The place a point stands for, and how far the point is from that line's words, along it and across it.
    public struct Spot: Sendable {
        public var place: Place
        public var aside: Double
        public var off: Double
    }

    /// The corners of a line's box as the text runs (the order of `QuadPoints`).
    public struct Quad: Sendable, Equatable {
        public var topLeft: CGPoint, topRight: CGPoint, bottomLeft: CGPoint, bottomRight: CGPoint

        public init(topLeft: CGPoint, topRight: CGPoint, bottomLeft: CGPoint, bottomRight: CGPoint) {
            self.topLeft = topLeft
            self.topRight = topRight
            self.bottomLeft = bottomLeft
            self.bottomRight = bottomRight
        }

        public init(_ rect: CGRect) {
            self.init(topLeft: CGPoint(x: rect.minX, y: rect.maxY), topRight: CGPoint(x: rect.maxX, y: rect.maxY),
                      bottomLeft: CGPoint(x: rect.minX, y: rect.minY), bottomRight: CGPoint(x: rect.maxX, y: rect.minY))
        }

        public var points: [CGPoint] { [topLeft, topRight, bottomLeft, bottomRight] }
        public var bounds: CGRect {
            let xs = points.map(\.x), ys = points.map(\.y)
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        }
    }

    public enum Unit: Sendable { case letter, word, line }
    public enum Direction: Sendable { case left, right, up, down }

    struct Letter: Sendable {
        var text: String
        var u0: Double, u1: Double, v: Double, s: Double
        var space: Bool, hangs: Bool, loose: Bool
        var order: Int
        /// Which of the glyphs given it is.
        var id: Int
        /// Read from right to left.
        var back = false
    }

    struct Row: Sendable {
        var glyphs: [Letter]
        var u0: Double, u1: Double
        /// The em, the height of the baseline in the middle of the line, and how it leans.
        var s: Double, v: Double, slope: Double
        /// The line's own height over and under its baseline, and up to where it meets its neighbours.
        var top: Double, bottom: Double, above: Double, below: Double
        /// The lines of a scan it is set alike with (by the first of them), and the usual distance between those.
        var set: Double?, leading = 0.0
        /// The gutters to both sides of its column (-1 and the number of gutters: the edges of the page).
        var left = -1, right = 0
        /// The numbers of the lines in the margin of a manuscript.
        var aside = false
        var frame = 0

        func height(at u: Double) -> Double { v + slope * (u - (u0 + u1) / 2) }
    }

    struct Gutter: Sendable {
        var a: Double, b: Double, top: Double, bottom: Double
        var from = Double.infinity, to = -Double.infinity
    }

    struct Frame: Sendable {
        var cos: Double, sin: Double
        var letters: [Letter]
        var gutters: [Gutter] = []

        func turned(_ x: Double, _ y: Double) -> (Double, Double) { (x * cos + y * sin, y * cos - x * sin) }
        func back(_ u: Double, _ v: Double) -> CGPoint { CGPoint(x: u * cos - v * sin, y: u * sin + v * cos) }
    }

    var frames: [Frame]
    var rows: [Row]
    /// Of the place of each glyph given: nil for one drawn twice.
    private var placeOfGlyph: [Place?]

    /// `glyphs` in the order they are drawn, without white space.
    public init(glyphs: [SelectionGlyph]) {
        frames = Self.frames(of: glyphs)
        rows = []
        for number in frames.indices {
            for var row in Self.rows(of: &frames[number]) {
                row.frame = number
                rows.append(row)
            }
            frames[number].letters = []
        }
        placeOfGlyph = Array(repeating: nil, count: glyphs.count)
        for (r, row) in rows.enumerated() {
            for (i, letter) in row.glyphs.enumerated() { placeOfGlyph[letter.id] = Place(row: r, index: i) }
        }
    }

    public var isEmpty: Bool { rows.isEmpty }

    /// Where a glyph given to `init` came to stand.
    public func place(ofGlyph id: Int) -> Place? { placeOfGlyph.indices.contains(id) ? placeOfGlyph[id] : nil }
}

// MARK: - What a letter is

private let mathSigns = Set("=+−×÷±<>≤≥≈≠∈∑∏∫√→∞".unicodeScalars)
/// Full-width signs whose ink is in one half of their box: at the edge of a column the other half may reach past it.
private let closing: Set<String> = ["）", "」", "』", "】", "》", "〉", "〕", "，", "。", "、", "；", "：", "！", "？", "’", "”"]
private let opening: Set<String> = ["（", "「", "『", "【", "《", "〈", "〔", "‘", "“"]
/// How a letter is written out: ligatures as their letters, a hyphen at a break as one.
private let ligatures: [String: String] = ["\u{FB00}": "ff", "\u{FB01}": "fi", "\u{FB02}": "fl", "\u{FB03}": "ffi", "\u{FB04}": "ffl", "\u{FB05}": "st", "\u{FB06}": "st", "\u{AD}": "-"]

private extension Unicode.Scalar {
    var isCJK: Bool {
        switch value {
        case 0x2E80...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFFEF, 0x20000...0x3FFFF: true
        default: false
        }
    }

    var isRightToLeft: Bool {
        switch value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFC: true
        default: false
        }
    }

    var isLetter: Bool {
        switch properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: true
        default: false
        }
    }

    var isNumber: Bool {
        switch properties.generalCategory {
        case .decimalNumber, .letterNumber, .otherNumber: true
        default: false
        }
    }
}

private extension String {
    var isCJK: Bool { unicodeScalars.contains(where: \.isCJK) }
    var isRightToLeft: Bool { unicodeScalars.contains(where: \.isRightToLeft) }
    var hasLetter: Bool { unicodeScalars.contains(where: \.isLetter) }
    var hasLetterOrNumber: Bool { unicodeScalars.contains { $0.isLetter || $0.isNumber } }
}

private func overlap(_ a0: Double, _ a1: Double, _ b0: Double, _ b1: Double) -> Double { min(a1, b1) - max(a0, b0) }
private func clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double { min(max(x, lo), hi) }
private func median(_ list: [Double]) -> Double { list.sorted()[list.count / 2] }

private extension Array {
    /// Sorted by the sign of `compare`; what compares equal keeps its order.
    func ordered(_ compare: (Element, Element) -> Double) -> [Element] {
        enumerated().sorted { a, b in
            let c = compare(a.element, b.element)
            return c != 0 ? c < 0 : a.offset < b.offset
        }.map(\.element)
    }
}

// MARK: - Directions

private extension SelectionLayout {
    /// The glyphs by the direction they run in, each turned so that its lines run to the right; the one with most text first.
    static func frames(of glyphs: [SelectionGlyph]) -> [Frame] {
        struct Group { var base: Double; var tilts: [Double] = []; var members: [Int] = [] }
        var groups: [Group] = []
        var known: [Int: Int] = [:]
        var last = 0.0
        for (id, g) in glyphs.enumerated() {
            let angle = hypot(g.dx, g.dy) > g.size * 0.01 ? atan2(g.dy, g.dx) : last
            last = angle
            let turn = (angle / (.pi / 2)).rounded(), tilt = angle - turn * .pi / 2
            // A page scanned a little askew is still upright; a watermark across it is not.
            let upright = abs(tilt) < 0.2
            let key = upright ? ((Int(turn) % 4) + 4) % 4 : 1000 + Int((angle * 180 / .pi).rounded())
            let group = known[key] ?? {
                groups.append(Group(base: upright ? turn * .pi / 2 : angle))
                known[key] = groups.count - 1
                return groups.count - 1
            }()
            groups[group].members.append(id)
            if upright { groups[group].tilts.append(tilt) }
        }
        return groups.ordered { Double($1.members.count - $0.members.count) }.map { group in
            let tilt = group.tilts.isEmpty ? 0 : median(group.tilts)
            let angle = group.base + (abs(tilt) > 0.001 ? tilt : 0)
            let cos = Foundation.cos(angle), sin = Foundation.sin(angle)
            struct Cell: Hashable { var i: Int, j: Int }
            var placed: [Letter] = [], seen: [Cell: [Int]] = [:], space = false
            for id in group.members {
                let g = glyphs[id]
                let a = g.x * cos + g.y * sin, b = (g.x + g.dx) * cos + (g.y + g.dy) * sin, v = g.y * cos - g.x * sin
                let u0 = min(a, b), u1 = max(a, b)
                guard u0.isFinite, u1.isFinite, v.isFinite, abs(u0) < 1e7, abs(v) < 1e7 else { continue }
                space = space || g.space
                // Drawn twice at one place (made bold, or filled and then outlined): it is one letter.
                let cell = Cell(i: Int((u0 / 3).rounded()), j: Int((v / 3).rounded()))
                var twin = false
                search: for i in -1...1 {
                    for j in -1...1 {
                        for k in seen[Cell(i: cell.i + i, j: cell.j + j)] ?? [] {
                            let o = placed[k]
                            if abs(o.u0 - u0) < g.size * 0.15, abs(o.v - v) < g.size * 0.15, abs(o.s - g.size) < g.size * 0.1, o.text == g.text {
                                twin = true
                                break search
                            }
                        }
                    }
                }
                if twin { continue }
                seen[cell, default: []].append(placed.count)
                placed.append(Letter(text: g.text, u0: u0, u1: u1, v: v, s: g.size, space: space, hangs: g.hangs, loose: g.loose, order: placed.count, id: id))
                space = false
            }
            return Frame(cos: cos, sin: sin, letters: placed)
        }
    }
}

// MARK: - Pieces of lines

/// Glyphs drawn one after the other on one baseline.
private final class Piece: Hashable {
    let glyphs: [SelectionLayout.Letter]
    var u0 = Double.infinity, u1 = -Double.infinity
    var v: Double, from: Double, slope: Double, s: Double
    var order: Int
    let hangs: Bool

    init(_ glyphs: [SelectionLayout.Letter]) {
        self.glyphs = glyphs
        let first = glyphs[0], last = glyphs[glyphs.count - 1]
        for g in glyphs {
            u0 = min(u0, g.u0)
            u1 = max(u1, g.u1)
        }
        let run = last.u0 - first.u0
        if last.u1 - last.u0 > 0.7 * last.s, closing.contains(last.text) { u1 -= 0.5 * last.s }
        if first.u1 - first.u0 > 0.7 * first.s, opening.contains(first.text) { u0 += 0.5 * first.s }
        v = first.v
        from = first.u0
        slope = run > first.s * 4 ? (last.v - first.v) / run : 0
        s = first.s
        order = first.order
        hangs = glyphs.allSatisfy(\.hangs)
    }

    var width: Double { u1 - u0 }
    var weight: Double { width * s }
    /// The height of its baseline at `u` (lines of a scan are not quite level).
    func level(_ u: Double) -> Double { v + slope * (clamp(u, u0, u1) - from) }
    func lineLevel(_ u: Double) -> Double { v + slope * (u - from) }

    /// How far it stands above another.
    func rise(over b: Piece) -> Double {
        let u = u1 <= b.u0 ? (u1 + b.u0) / 2 : b.u1 <= u0 ? (b.u1 + u0) / 2 : (max(u0, b.u0) + min(u1, b.u1)) / 2
        return level(u) - b.level(u)
    }

    func distance(to b: Piece) -> Double { max(u0 - b.u1, b.u0 - u1, 0) }

    static func == (a: Piece, b: Piece) -> Bool { a === b }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    static func pieces(of glyphs: [SelectionLayout.Letter]) -> [Piece] {
        var pieces: [Piece] = [], current: [SelectionLayout.Letter] = []
        for g in glyphs {
            if let last = current.last {
                let gap = g.u0 - last.u1, size = max(g.s, last.s)
                if abs(g.v - last.v) > 0.08 * size || abs(g.s - last.s) > 0.08 * size || gap > 0.6 * size || gap < -0.6 * size || g.hangs != last.hangs {
                    pieces.append(Piece(current))
                    current = []
                }
            }
            current.append(g)
        }
        if !current.isEmpty { pieces.append(Piece(current)) }
        // What stands on one baseline a word space apart is one piece, whenever it was drawn.
        var joined: [Piece] = []
        let byLevel = pieces.ordered { $0.v != $1.v ? $1.v - $0.v : $0.u0 - $1.u0 }
        var i = 0
        while i < byLevel.count {
            var group = [byLevel[i]]
            i += 1
            while i < byLevel.count, group[0].v - byLevel[i].v <= 0.12 * min(group[0].s, byLevel[i].s) {
                group.append(byLevel[i])
                i += 1
            }
            group = group.ordered { $0.u0 != $1.u0 ? $0.u0 - $1.u0 : Double($0.order - $1.order) }
            var run = [group[0]]
            func close() {
                if run.count == 1 { joined.append(run[0]); return }
                let lead = run.dropFirst().reduce(run[0]) { $1.width > $0.width ? $1 : $0 }
                let all = Piece(run.flatMap(\.glyphs))
                (all.v, all.from, all.slope, all.s, all.order) = (lead.v, lead.from, lead.slope, lead.s, run.map(\.order).min()!)
                joined.append(all)
            }
            for p in group.dropFirst() {
                let before = run[run.count - 1], size = max(p.s, before.s), gap = p.u0 - before.u1
                if gap <= 0.6 * size, gap >= -0.15 * size, !p.hangs, !before.hangs, min(p.s, before.s) > 0.85 * size {
                    run.append(p)
                } else {
                    close()
                    run = [p]
                }
            }
            close()
        }
        return joined
    }
}

// MARK: - Columns

private extension SelectionLayout {
    /// The empty strips between columns of text: where lines side by side leave the same space between them, and from which
    /// height to which. The columns of a table do not count: a table is read by its rows.
    static func gutters(of pieces: [Piece], total: Double) -> [Gutter] {
        guard total >= 100 else { return [] }
        struct Gap { var a: Double, b: Double; var p: Piece, q: Piece }
        let text = pieces.filter { !$0.hangs && $0.width >= total * 0.12 && $0.width < total * 0.75 }.ordered { $1.v - $0.v }
        var gaps: [Gap] = []
        for (i, p) in text.enumerated() {
            var next: Piece?
            for step in [-1, 1] {
                var k = i + step
                while text.indices.contains(k), abs(text[k].v - p.v) <= 0.75 * p.s {
                    if text[k].u0 >= p.u1 - 1, next == nil || text[k].u0 < next!.u0 { next = text[k] }
                    k += step
                }
            }
            // Two columns of text, or text with notes in the margin.
            guard let next else { continue }
            if min(p.width, next.width) >= total * 0.2 || max(p.width, next.width) >= total * 0.5 { gaps.append(Gap(a: p.u1, b: next.u0, p: p, q: next)) }
        }
        var found: [Gutter] = []
        while gaps.count >= 3 {
            var best: [Gap] = [], at = 0.0
            for gap in gaps {
                for x in [gap.a + 0.5, gap.b - 0.5] {
                    let here = gaps.filter { $0.a <= x && $0.b >= x }
                    if here.count > best.count { (best, at) = (here, x) }
                }
            }
            gaps.removeAll { $0.a <= at && $0.b >= at }
            // Lines across the page divide the columns. One or two lines that happen to break there, above or below, are not
            // columns.
            let over = pieces.filter { $0.u0 < at && $0.u1 > at && $0.width > total * 0.1 }.map(\.v)
            let runs = Dictionary(grouping: best) { gap in over.count { $0 > gap.p.v } }
            var parts = runs.sorted { $0.key < $1.key }.map(\.value)
            while let first = parts.first, first.count < 3 { parts.removeFirst() }
            while let last = parts.last, last.count < 3 { parts.removeLast() }
            if !parts.isEmpty { best = parts.flatMap { $0 } }
            guard Set(best.map(\.p)).count >= 3, Set(best.map(\.q)).count >= 3 else { continue }
            let ends = best.map(\.a).sorted(), starts = best.map(\.b).sorted()
            let a = ends[Int((Double(ends.count - 1) * 0.9).rounded(.down))], b = starts[Int((Double(starts.count - 1) * 0.1).rounded(.up))]
            guard b - a >= 4 else { continue }
            let levels = best.flatMap { [$0.p.v, $0.q.v] }, top = levels.max()!, bottom = levels.min()!
            // What stands in between belongs to one of the columns: the numbers of a list of references, the pages of a table of
            // contents.
            let bins = Int(((b - a) * 2).rounded(.up))
            var taken = [Int](repeating: 0, count: bins)
            for p in pieces where p.v <= top && p.v >= bottom && p.u1 > a && p.u0 < b && !(p.u0 <= a - p.s && p.u1 >= b + p.s) {
                let from = max(0, Int(((p.u0 - a) * 2).rounded(.down))), to = min(bins, Int(((p.u1 - a) * 2).rounded(.up)))
                if from < to { for k in from..<to { taken[k] += 1 } }
            }
            func widest(_ most: Double) -> Gutter {
                var from = 0, to = 0, start = 0
                for k in 0...bins where k == bins || Double(taken[k]) > most {
                    if k - start > to - from { (from, to) = (start, k) }
                    start = k + 1
                }
                return Gutter(a: a + Double(from) / 2, b: a + Double(to) / 2, top: top, bottom: bottom)
            }
            // Now and then a formula or a long word reaches into it.
            if let strip = [0, 1, Double(best.count) * 0.1].lazy.map(widest).first(where: { $0.b - $0.a >= 4 }) { found.append(strip) }
        }
        return found.ordered { $0.a - $1.a }
    }

    /// The numbers of the lines in the margin of a manuscript: pieces of their own beside the text, never part of it.
    static func lineNumbers(_ pieces: [Piece]) -> Set<Piece> {
        func value(_ p: Piece) -> Int? {
            guard p.glyphs.count <= 4 else { return nil }
            let text = p.glyphs.map(\.text).joined()
            return !text.isEmpty && text.utf8.allSatisfy { (48...57).contains($0) } ? Int(text) : nil
        }
        let numbers = pieces.compactMap { p in value(p).map { (piece: p, value: $0) } }
        var found = Set<Piece>()
        for edge in [\Piece.u0, \Piece.u1] {
            var stacks: [[(piece: Piece, value: Int)]] = []
            for p in numbers {
                if let k = stacks.firstIndex(where: { abs($0[0].piece[keyPath: edge] - p.piece[keyPath: edge]) < 2 }) { stacks[k].append(p) } else { stacks.append([p]) }
            }
            for var stack in stacks where stack.count >= 8 {
                stack = stack.ordered { $1.piece.v - $0.piece.v }
                let step = stack[1].value - stack[0].value
                guard step >= 1, step <= 10 else { continue }
                let even = zip(stack, stack.dropFirst()).count { $1.value - $0.value == step }
                guard Double(even) >= Double(stack.count - 1) * 0.8 else { continue }
                // Beside the text, not in it (a table's first column has the row right after it).
                let members = Set(stack.map(\.piece)), lo = stack.map(\.piece.u0).min()!, hi = stack.map(\.piece.u1).max()!
                let others = pieces.filter { !members.contains($0) }
                guard !others.isEmpty else { continue }
                let inner = others.count { overlap($0.u0, $0.u1, lo, hi) > 0 }
                let left = others.count { $0.u1 <= lo }, right = others.count { $0.u0 >= hi }
                let small = stack[0].piece.s < 0.9 * median(others.map(\.s)), few = Double(stack.count) * 0.1
                if Double(inner) <= few, small || Double(min(left, right)) <= few { found.formUnion(members) }
            }
        }
        return found
    }

    /// A frame's lines in reading order: lines across the columns divide the page, and between them each column is read down.
    static func rows(of frame: inout Frame) -> [Row] {
        struct Cell { var left: Int, right: Int; var aside = false; var pieces: [Piece] = []; var rows: [Row]? }
        let all = Piece.pieces(of: frame.letters)
        let aside = lineNumbers(all)
        let pieces = all.filter { !aside.contains($0) }
        let lo = pieces.map(\.u0).min() ?? 0, hi = pieces.map(\.u1).max() ?? 0
        var gutters = gutters(of: pieces, total: hi - lo)
        var cells: [Cell] = []
        if gutters.isEmpty {
            cells.append(Cell(left: -1, right: 0, pieces: pieces))
        } else {
            func crosses(_ p: Piece, _ g: Gutter) -> Bool {
                !p.hangs && (p.u0 < g.a - 0.5 * p.s && p.u1 > g.b + 0.5 * p.s || p.u0 > g.a - 0.5 * p.s && p.u1 < g.b + 0.5 * p.s)
            }
            // Columns go on past the lines that showed them, to the next line set across.
            for k in gutters.indices {
                for p in pieces where crosses(p, gutters[k]) {
                    if p.v > gutters[k].top { gutters[k].from = min(gutters[k].from, p.v) }
                    if p.v < gutters[k].bottom { gutters[k].to = max(gutters[k].to, p.v) }
                }
            }
            func here(_ p: Piece) -> [Int] { gutters.indices.filter { p.v < gutters[$0].from && p.v > gutters[$0].to } }
            var across: [Piece] = [], rest: [Piece] = []
            for p in pieces {
                let near = here(p)
                if near.isEmpty || near.contains(where: { crosses(p, gutters[$0]) }) { across.append(p) } else { rest.append(p) }
            }
            func side(_ p: Piece) -> (left: Int, right: Int) {
                let near = here(p), middle = (p.u0 + p.u1) / 2
                return (near.last { (gutters[$0].a + gutters[$0].b) / 2 <= middle } ?? -1, near.first { (gutters[$0].a + gutters[$0].b) / 2 > middle } ?? gutters.count)
            }
            // The rest of such a line, and the short last line of a paragraph set across the columns.
            var i = 0
            while i < across.count {
                let p = across[i]
                i += 1
                var k = 0
                while k < rest.count {
                    let q = rest[k], dv = p.rise(over: q)
                    let sameLine = abs(dv) <= 0.3 * min(p.s, q.s)
                    let lastLine = !sameLine && dv > 0 && dv < 1.7 * p.s && abs(p.s - q.s) < 0.1 * p.s && abs(p.u0 - q.u0) < p.s && p.width > (hi - lo) * 0.6
                        && !rest.contains { $0 !== q && $0.distance(to: q) > q.s && abs($0.rise(over: q)) < 0.6 * q.s }
                    if sameLine || lastLine {
                        across.append(q)
                        rest.remove(at: k)
                    } else {
                        k += 1
                    }
                }
            }
            if !rest.isEmpty { splitOutside(&rest, into: &across, gutters: gutters, lo: lo, hi: hi, here: here, side: side) }
            let dividers = rows(of: across).ordered { $1.v - $0.v }
            var bands = [[Int: Cell]](repeating: [:], count: dividers.count + 1)
            for p in rest {
                let level = p.level((p.u0 + p.u1) / 2) + 0.3 * p.s, (left, right) = side(p)
                bands[dividers.count { $0.v > level }][left, default: Cell(left: left, right: right)].pieces.append(p)
            }
            for (i, band) in bands.enumerated() {
                cells += band.values.sorted { $0.left < $1.left }
                if i < dividers.count { cells.append(Cell(left: -1, right: gutters.count, rows: [dividers[i]])) }
            }
        }
        if !aside.isEmpty { cells.append(Cell(left: -1, right: gutters.count, aside: true, pieces: all.filter(aside.contains))) }
        frame.gutters = gutters
        var found = cells.flatMap { cell in
            (cell.rows ?? evened(rows(of: cell.pieces).ordered { $1.v - $0.v })).map { row in
                var row = row
                (row.left, row.right, row.aside) = (cell.left, cell.right, cell.aside)
                return row
            }
        }
        meet(&found)
        return found
    }

    /// Above where the columns show: names side by side under a title. At the very top and bottom: the running head and foot.
    static func splitOutside(_ rest: inout [Piece], into across: inout [Piece], gutters: [Gutter], lo: Double, hi: Double,
                             here: (Piece) -> [Int], side: (Piece) -> (left: Int, right: Int)) {
        enum Stance { case flush, middle, right, none }
        let highest = rest.map(\.v).max()!, lowest = rest.map(\.v).min()!
        let outside = rest.filter { p in p.v < lowest + 0.3 * p.s || here(p).allSatisfy { p.v > gutters[$0].top + 0.5 * p.s } }
        let body = median(rest.flatMap { p in p.glyphs.map { _ in p.s } })
        /// How a line stands in its column.
        func stance(_ line: [Piece]) -> Stance {
            let (left, right) = side(line[0]), from = left < 0 ? lo : gutters[left].b, to = right < gutters.count ? gutters[right].a : hi
            let u0 = line.map(\.u0).min()!, u1 = line.map(\.u1).max()!, near = 3 * line[0].s
            if u0 - from < (u1 - u0 > 0.5 * (to - from) ? near : line[0].s) { return .flush }
            return abs(u0 + u1 - from - to) < near ? .middle : to - u1 < near ? .right : .none
        }
        var left = Set(rest)
        for p in outside where left.contains(p) {
            let line = outside.filter { abs(p.rise(over: $0)) <= 0.3 * min(p.s, $0.s) }
            let sides = Dictionary(grouping: line) { side($0).left }
            guard sides.count >= 2 else { continue }
            let parts = sides.sorted { $0.key < $1.key }.map { (size: $0.value[0].s, stance: stance($0.value)) }
            let end = parts[parts.count - 1].stance
            let head = line.contains { $0.v == highest || $0.v == lowest } && (end == .right || end == .none)
            let names = parts.allSatisfy { $0.stance != .flush } && parts.contains { $0.stance == .none || $0.stance == .middle && $0.size > 1.05 * body }
            // Two or three short ones around the middle of the page.
            let u0 = line.map(\.u0).min()!, u1 = line.map(\.u1).max()!
            let centered = u0 - lo > 0.1 * (hi - lo) && abs(u0 + u1 - lo - hi) < 3 * p.s && parts.allSatisfy { $0.stance != .middle }
            if head || names || centered {
                for q in line where left.contains(q) {
                    across.append(q)
                    left.remove(q)
                }
            }
        }
        rest.removeAll { !left.contains($0) }
    }
}

// MARK: - Lines

/// A line being put together: what stands on its baseline, and what belongs to it above and below.
private final class Line {
    var base: [Piece]
    var raised: [Piece] = []
    private(set) var lead: Piece
    private(set) var s = 0.0, u0 = 0.0, u1 = 0.0, weight = 0.0, width = 0.0
    private(set) var isMath = false

    init(_ piece: Piece) {
        base = [piece]
        lead = piece
    }

    func measure() {
        lead = base.dropFirst().reduce(base[0]) { $1.weight > $0.weight ? $1 : $0 }
        s = lead.s
        u0 = base.map(\.u0).min()!
        u1 = base.map(\.u1).max()!
        width = u1 - u0
        weight = base.reduce(0) { $0 + $1.weight } * (lead.hangs ? 0.01 : 1)
        isMath = base.contains { $0.glyphs.contains { $0.text.unicodeScalars.contains(where: mathSigns.contains) } }
    }

    /// How well a piece fits into the line, which it does not stand on: less is better, nil not at all.
    func score(of p: Piece) -> Double? {
        // Nothing further away than this fits by any of the rules below.
        guard p.u0 - u1 <= 1.2 * s, u0 - p.u1 <= 1.2 * s, abs(p.v - lead.v) <= 3 * s + abs(lead.slope) * 2000 else { return nil }
        var covered = 0.0, near = Double.infinity, at = lead
        for b in base {
            let d = b.distance(to: p)
            if d < near { (near, at) = (d, b) }
            if overlap(b.u0, b.u1, p.u0, p.u1) > 0 { for g in b.glyphs { covered += max(0, overlap(g.u0, g.u1, p.u0, p.u1)) } }
        }
        let over = covered / max(p.width, 0.1 * p.s), up = p.rise(over: at) / s
        let inside = p.u0 > u0 - s && p.u1 < u1 + s
        if p.hangs { return up >= -0.3 && up <= 2.4 && over <= 0.3 && near <= 0.8 * s ? over * 4 + abs(up - 0.85) + near / s : nil }
        let score = abs(up) + near / s * 0.5 + over * 0.5
        // A script: smaller, and right beside or over what it is set to.
        if p.s <= 0.85 * s, up >= -0.7, up <= 1, near <= 0.6 * s, p.width <= min(width, 12 * s) { return score }
        // An accent, half of a fraction: as large as the line, but short, and closer to it than any line of its own could be.
        let accent = p.glyphs.count == 1 && abs(up) <= 0.6 && near <= 0.2 * s
        if abs(up) <= 0.85, p.width <= 10 * s, p.s < 1.2 * s, near <= 1.2 * s, accent || over <= 0.25 { return score }
        // The bounds of a sum, over and under its sign.
        if abs(up) <= 1.7, isMath, inside, p.width <= 6 * s, over <= 0.25, p.s < s * 1.1 { return score + 1 }
        return nil
    }
}

private extension SelectionLayout {
    /// A line's box, in ems above and below its baseline.
    static let top = 0.86, bottom = 0.26

    /// The lines among some pieces: what stands on one baseline, with the scripts, accents, fractions and large signs beside it.
    static func rows(of pieces: [Piece]) -> [Row] {
        var lines: [Line] = []
        for p in pieces.ordered({ a, b in a.hangs != b.hangs ? (a.hangs ? 1 : -1) : a.weight != b.weight ? b.weight - a.weight : Double(a.order - b.order) }) {
            let home = p.hangs ? nil : lines.first { line in
                if line.base[0].hangs || abs(line.base[0].v - p.v) > 3 * p.s + abs(line.base[0].slope) * 2000 { return false }
                let near = line.base.dropFirst().reduce(line.base[0]) { $1.distance(to: p) < $0.distance(to: p) ? $1 : $0 }
                return abs(p.rise(over: near)) <= 0.22 * min(p.s, near.s)
                    && line.base.allSatisfy { overlap($0.u0, $0.u1, p.u0, p.u1) <= 0.3 * min($0.width, p.width) }
            }
            if let home { home.base.append(p) } else { lines.append(Line(p)) }
        }
        for line in lines { line.measure() }
        // The lesser ones first: a script of a numerator goes to the numerator, and with it to the line.
        for line in lines.ordered({ $0.weight - $1.weight }) {
            for p in line.base {
                var best: Line?, least = Double.infinity
                for other in lines where other !== line && !other.base.isEmpty && (other.weight > line.weight || p.hangs) {
                    if let score = other.score(of: p), score < least { (best, least) = (other, score) }
                }
                guard let best else { continue }
                best.raised.append(p)
                line.base.removeAll { $0 === p }
                // Its own scripts follow it.
                for q in line.raised where line.base.isEmpty || q.distance(to: p) <= p.s {
                    best.raised.append(q)
                    line.raised.removeAll { $0 === q }
                }
            }
        }
        return lines.filter { !$0.base.isEmpty }.map(finish)
    }

    /// The line's glyphs in the order they are read, its height, and how it leans.
    static func finish(_ line: Line) -> Row {
        var raised = line.raised.ordered { $0.u0 - $1.u0 }
        // What stands above each other (both halves of a fraction, both scripts of a letter) is read as it was drawn.
        for i in raised.indices.dropFirst() {
            var k = i
            while k > 0, overlap(raised[k - 1].u0, raised[k - 1].u1, raised[k].u0, raised[k].u1) > 0.15 * min(raised[k - 1].width, raised[k].width),
                  raised[k - 1].order > raised[k].order {
                raised.swapAt(k - 1, k)
                k -= 1
            }
        }
        let base = line.base.flatMap(\.glyphs).ordered { $0.u0 != $1.u0 ? $0.u0 - $1.u0 : Double($0.order - $1.order) }
        var glyphs: [Letter] = [], next = 0
        for g in base {
            while next < raised.count, raised[next].u0 + 0.01 < g.u0 {
                glyphs += raised[next].glyphs
                next += 1
            }
            glyphs.append(g)
        }
        for p in raised[next...] { glyphs += p.glyphs }
        let lead = line.lead, s = line.s
        var u0 = line.u0, u1 = line.u1, top = Self.top * s, bottom = -Self.bottom * s
        for p in raised {
            u0 = min(u0, p.u0)
            u1 = max(u1, p.u1)
            if p.hangs { continue }
            let middle = (p.u0 + p.u1) / 2, up = p.level(middle) - lead.lineLevel(middle)
            // Scripts stay within the line's own height; a fraction does not.
            if up + 0.8 * p.s > top + 0.25 * s { top = up + 0.8 * p.s }
            if up - 0.22 * p.s < bottom - 0.25 * s { bottom = up - 0.22 * p.s }
        }
        return Row(glyphs: readingOrder(glyphs), u0: u0, u1: u1, s: s, v: lead.lineLevel((u0 + u1) / 2), slope: lead.slope, top: top, bottom: bottom, above: top, below: bottom)
    }

    /// Lines read off a scan are each as high as their letters happened to be: a line without a "p" is lower than the next.
    /// What the letters take along the line says better which lines are set alike, and those get one height.
    static func evened(_ rows: [Row]) -> [Row] {
        struct Sort { var isChinese: Bool, step: Double, few: Bool }
        let sorts = rows.map { row -> Sort? in
            guard row.glyphs.allSatisfy(\.loose) else { return nil }
            let steps = zip(row.glyphs, row.glyphs.dropFirst()).filter { $0.text.isCJK && $1.text.isCJK }.map { abs($1.u0 - $0.u0) }
            // Chinese letters are as wide as they are high.
            if steps.count >= 2, steps.count * 2 >= row.glyphs.count { return Sort(isChinese: true, step: clamp(median(steps), 0.65 * row.s, 1.1 * row.s), few: false) }
            let count = row.glyphs.count + row.glyphs.dropFirst().count(where: \.space)
            return Sort(isChinese: false, step: (row.u1 - row.u0) / Double(count), few: count < 20)
        }
        func near(_ a: Double, _ b: Double, _ most: Double) -> Bool { max(a, b) <= most * min(a, b) }
        func alike(_ i: Int, _ k: Int) -> Bool {
            guard let a = sorts[i], let b = sorts[k], a.isChinese == b.isChinese else { return false }
            let few = a.few || b.few
            return near(rows[i].s, rows[k].s, few ? 1.25 : 1.4) && (few || near(a.step, b.step, 1.15))
        }
        var rows = rows, from = 0
        while from < rows.count {
            var to = from + 1
            while to < rows.count, alike(to - 1, to) { to += 1 }
            defer { from = to }
            guard let first = sorts[from] else { continue }
            let steps = zip(rows[from..<to], rows[from..<to].dropFirst()).map { $0.v - $1.v }.filter { $0 > 0 }
            let size = median((from..<to).map { first.isChinese ? sorts[$0]!.step : rows[$0].s }), set = rows[from].v
            for i in from..<to {
                if rows[i].top == top * rows[i].s { rows[i].top = top * size }
                if rows[i].bottom == -bottom * rows[i].s { rows[i].bottom = -bottom * size }
                (rows[i].above, rows[i].below) = (rows[i].top, rows[i].bottom)
                rows[i].v += (top - bottom) / 2 * (rows[i].s - size) // About its middle.
                rows[i].s = size
                rows[i].set = set
                rows[i].leading = steps.isEmpty ? 0 : median(steps)
            }
        }
        return rows
    }

    /// Lines set at an ordinary distance meet halfway, so a selection has neither holes nor darker seams between them.
    static func meet(_ rows: inout [Row]) {
        let down = rows.indices.map { $0 }.ordered { rows[$1].v - rows[$0].v }
        for (i, u) in down.enumerated() {
            let upper = rows[u]
            var nearest: Int?
            for k in down[(i + 1)...] {
                let lower = rows[k]
                if upper.v - lower.v > 6 * upper.s { break }
                if upper.v - lower.v < 0.3 * min(upper.s, lower.s) || upper.aside != lower.aside { continue }
                if overlap(upper.u0, upper.u1, lower.u0, lower.u1) < 0.3 * min(upper.u1 - upper.u0, lower.u1 - lower.u0) { continue }
                nearest = k
                break
            }
            guard let nearest else { continue }
            let lower = rows[nearest], from = upper.v + upper.bottom, to = lower.v + lower.top, step = upper.v - lower.v
            // All the lines set alike on a scan, or none.
            let isUsual = upper.set != nil && upper.set == lower.set && abs(step - upper.leading) < 0.25 * upper.leading
            if from - to + (isUsual ? upper.leading - step : 0) > 0.5 * min(upper.s, lower.s) { continue }
            // Never into the letters of either line.
            let seam = clamp((from + to) / 2, lower.v + 0.5 * lower.s, max(upper.v - 0.05 * upper.s, lower.v + 0.5 * lower.s))
            rows[u].below = seam - upper.v
            rows[nearest].above = seam - lower.v
        }
    }

    /// Glyphs from left to right, in the order they are read. What runs against the direction of its line (a number in
    /// Arabic, an Arabic name in English) is turned around.
    static func readingOrder(_ glyphs: [Letter]) -> [Letter] {
        let back = glyphs.count { $0.text.isRightToLeft }
        guard back > 0 else { return glyphs }
        let backwards = Double(back) > Double(glyphs.count { $0.text.hasLetter }) / 2
        func against(_ g: Letter) -> Bool { backwards ? !g.text.isRightToLeft && g.text.hasLetterOrNumber : g.text.isRightToLeft }
        func along(_ g: Letter) -> Bool { backwards ? g.text.isRightToLeft : g.text.hasLetterOrNumber && !g.text.isRightToLeft }
        var out = backwards ? glyphs.reversed() : glyphs
        for i in out.indices { out[i].back = backwards }
        var i = 0
        while i < out.count {
            defer { i += 1 }
            guard against(out[i]) else { continue }
            var end = i, k = i
            while k < out.count, !along(out[k]) {
                if against(out[k]) { end = k }
                k += 1
            }
            out[i...end].reverse()
            for k in i...end { out[k].back = !backwards }
            i = end
        }
        return out
    }
}

// MARK: - Where the pointer is

public extension SelectionLayout {
    /// The place in the text a point stands for. `anchor`: the place a drag began, whose direction and column it keeps to: a
    /// pointer in the space between two columns is still beside the first. `body`: only the page's main text.
    func spot(x: Double, y: Double, anchor: Place? = nil, body: Bool = false) -> Spot? {
        var best: (row: Int, u: Double, v: Double, off: Double, aside: Double, distance: Double, frame: Int)?
        let from = anchor.map { rows[$0.row] }
        for (number, frame) in frames.enumerated() {
            if let from { if from.frame != number { continue } } else if body, number > 0 { continue }
            let (u, v) = frame.turned(x, y)
            // The middle of each space between columns, or most of the way across it from the column the drag began in.
            let edges = frame.gutters.enumerated().map { i, g in g.a + (g.b - g.a) * (from?.right == i ? 0.85 : from?.left == i ? 0.15 : 0.5) }
            for (index, row) in rows.enumerated() where row.frame == number {
                if row.left >= 0, u <= edges[row.left] { continue }
                if row.right < edges.count, u > edges[row.right] { continue }
                let aside = max(row.u0 - u, u - row.u1, 0)
                if row.aside { if let from { if !from.aside { continue } } else if body || aside > row.s { continue } } else if from?.aside == true { continue }
                let height = v - row.height(at: clamp(u, row.u0, row.u1))
                let off = max(height - row.above, row.below - height, 0), far = hypot(aside, off)
                // By height first: beside a short line is that line, however long its neighbours are. (Lines of another direction by
                // how near they are.)
                if best == nil || (best!.frame == number ? off < best!.off || off == best!.off && aside < best!.aside : far < best!.distance) {
                    best = (index, u, v, off, aside, far, number)
                }
            }
        }
        return best.map { Spot(place: Place(row: $0.row, index: index(in: rows[$0.row], u: $0.u, v: $0.v)), aside: $0.aside, off: $0.off) }
    }

    private func index(in row: Row, u: Double, v: Double) -> Int {
        if u <= row.u0 { return row.glyphs[0].back ? row.glyphs.count : 0 }
        if u >= row.u1 { return row.glyphs[0].back ? 0 : row.glyphs.count }
        var best = 0, least = Double.infinity
        for (i, g) in row.glyphs.enumerated() {
            // Of glyphs above each other, the one at the pointer's height.
            let score = max(g.u0 - u, u - g.u1, 0) * 1000 + abs(v - g.v - 0.3 * g.s)
            if score < least { (best, least) = (i, score) }
        }
        let g = row.glyphs[best]
        return (u < (g.u0 + g.u1) / 2) != g.back ? best : best + 1
    }

    /// The letter a point is on, or the nearest one of its line.
    func letter(x: Double, y: Double) -> Range<Place>? {
        guard let spot = spot(x: x, y: y) else { return nil }
        let row = rows[spot.place.row], (u, v) = frames[row.frame].turned(x, y)
        guard let i = row.glyphs.indices.min(by: { a, b in
            func score(_ g: Letter) -> Double { max(g.u0 - u, u - g.u1, 0) * 1000 + abs(v - g.v - 0.3 * g.s) }
            return score(row.glyphs[a]) < score(row.glyphs[b])
        }) else { return nil }
        return Place(row: spot.place.row, index: i)..<Place(row: spot.place.row, index: i + 1)
    }

    /// The place one letter or one line further, or nil at the end of the page.
    func place(beside place: Place, _ direction: Direction) -> Place? {
        let row = rows[place.row]
        if direction == .left || direction == .right {
            let index = place.index + (direction == .right ? 1 : -1)
            if index >= 0, index <= row.glyphs.count { return Place(row: place.row, index: index) }
        }
        let other = place.row + (direction == .left || direction == .up ? -1 : 1)
        guard rows.indices.contains(other), rows[other].frame == row.frame, rows[other].aside == row.aside else { return nil }
        switch direction {
        case .left: return Place(row: other, index: rows[other].glyphs.count)
        case .right: return Place(row: other, index: 0)
        case .up, .down:
            let g = row.glyphs[min(place.index, row.glyphs.count - 1)]
            return Place(row: other, index: index(in: rows[other], u: (place.index < row.glyphs.count) != g.back ? g.u0 : g.u1, v: rows[other].v))
        }
    }
}

// MARK: - What is selected

public extension SelectionLayout {
    /// From one place to the other, whichever comes first; nil when nothing lies between them.
    func range(_ a: Place, _ b: Place) -> Range<Place>? { a == b ? nil : min(a, b)..<max(a, b) }

    var wholePage: Range<Place>? {
        rows.last.map { Place(row: 0, index: 0)..<Place(row: rows.count - 1, index: $0.glyphs.count) }
    }

    /// The glyphs of a range (their numbers in what was given to `init`).
    func glyphs(in range: Range<Place>) -> [Int] { parts(range).flatMap { part in part.letters.map { rows[part.row].glyphs[$0].id } } }

    private static func wordsOnly(_ text: String) -> String { text.filter { !$0.isWhitespace && $0.unicodeScalars.first?.properties.generalCategory != .decimalNumber } }

    private static func isPageNumber(_ text: String) -> Bool {
        text.range(of: #"^[\s\-–—|·.]*(\d{1,4}|[ivxlcIVXLC]{1,6})[\s\-–—|·.]*$"#, options: .regularExpression) != nil
    }

    /// The words at the top or bottom of a page's main text, without numbers, to know a running head by.
    private var edgeWords: [String] {
        let main = rows.filter { $0.frame == 0 && !$0.aside }
        return [main.first, main.last].compactMap { $0 }.map { Self.wordsOnly(lineText($0).text) }
    }

    /// All of the text a place is in (the page's main text without one): what a drag to another page takes from this one. Its
    /// page number is left out, and so is a running head or foot: a line that `others`, further pages, have there too.
    func wholeText(around place: Place? = nil, others: [SelectionLayout] = []) -> Range<Place>? {
        guard !rows.isEmpty else { return nil }
        let own = rows[place?.row ?? 0]
        var kept = rows.indices.filter { rows[$0].frame == own.frame && rows[$0].aside == own.aside }[...]
        let edges = Set(others.flatMap(\.edgeWords))
        func isRunning(_ row: Int) -> Bool {
            let text = lineText(rows[row]).text, words = Self.wordsOnly(text)
            return Self.isPageNumber(text) || words.count > 3 && edges.contains(words)
        }
        for _ in 0..<2 where kept.count > 1 && kept.first! != place?.row && isRunning(kept.first!) { kept.removeFirst() }
        for _ in 0..<2 where kept.count > 1 && kept.last! != place?.row && isRunning(kept.last!) { kept.removeLast() }
        let first = min(kept.first!, place?.row ?? kept.first!), last = max(kept.last!, place?.row ?? 0)
        return Place(row: first, index: 0)..<Place(row: last, index: rows[last].glyphs.count)
    }

    private struct Part { var row: Int; var letters: Range<Int> }

    private func parts(_ range: Range<Place>) -> [Part] {
        (range.lowerBound.row...range.upperBound.row).compactMap { r in
            // The numbers of the lines are not part of the text.
            if rows[r].aside, !rows[range.lowerBound.row].aside { return nil }
            let from = r == range.lowerBound.row ? range.lowerBound.index : 0, to = r == range.upperBound.row ? range.upperBound.index : rows[r].glyphs.count
            return to > from ? Part(row: r, letters: from..<to) : nil
        }
    }

    /// One box a line. `marked`: for a highlight that stays, each line at its own height, instead of one line meeting the next.
    func quads(_ range: Range<Place>, marked: Bool = false) -> [Quad] {
        parts(range).map { part in
            let row = rows[part.row], frame = frames[row.frame]
            let u0 = row.glyphs[part.letters].map(\.u0).min()!
            var u1 = row.glyphs[part.letters].map(\.u1).max()!
            if u1 - u0 < 0.05 * row.s { u1 = u0 + 0.1 * row.s }
            let top = marked ? min(row.top, row.above) : row.above, bottom = marked ? max(row.bottom, row.below) : row.below
            func corner(_ u: Double, _ up: Double) -> CGPoint { frame.back(u, row.height(at: u) + up) }
            return Quad(topLeft: corner(u0, top), topRight: corner(u1, top), bottomLeft: corner(u0, bottom), bottomRight: corner(u1, bottom))
        }
    }

    /// A line's words, and which glyph each UTF-16 unit came from.
    private func lineText(_ row: Row, _ letters: Range<Int>? = nil) -> (text: String, origin: [Int]) {
        var text = "", origin: [Int] = []
        let range = letters ?? row.glyphs.indices
        for i in range {
            let g = row.glyphs[i]
            if i > range.lowerBound {
                let last = row.glyphs[i - 1], gap = max(g.u0 - last.u1, last.u0 - g.u1), size = max(g.s, last.s)
                let words = !(last.text.isCJK && g.text.isCJK)
                if g.space && gap > 0.05 * size && words || gap > (words ? 0.25 : 0.9) * size {
                    text += " "
                    origin.append(i)
                }
            }
            let shown = ligatures[g.text] ?? g.text
            text += shown
            origin.append(contentsOf: repeatElement(i, count: shown.utf16.count))
        }
        return (text, origin)
    }

    /// The words of a range, a line of the page a line.
    func text(_ range: Range<Place>) -> String { parts(range).map { lineText(rows[$0.row], $0.letters).text }.joined(separator: "\n") }

    /// Copied or quoted text as one paragraph: a word broken at a line's end is joined again, and so are lines of Chinese.
    static func flowing(_ text: String) -> String {
        var out = ""
        for line in text.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard let first = words.first else { continue }
            if out.last == "-" { out.removeLast() } else if let last = out.last, !(String(last).isCJK && String(first).isCJK) { out += " " }
            out += words
        }
        return out
    }

    /// The page's text in reading order, a line a line.
    var pageText: String { rows.filter { !$0.aside }.map { lineText($0).text + "\n" }.joined() }

    /// The range between two UTF-16 offsets in `pageText`.
    func range(ofPageText offsets: Range<Int>) -> Range<Place>? {
        guard !offsets.isEmpty else { return nil }
        var start = 0, first: Place?
        for (r, row) in rows.enumerated() where !row.aside {
            let origin = lineText(row).origin
            func place(_ offset: Int) -> Place { Place(row: r, index: offset < origin.count ? origin[offset] : row.glyphs.count) }
            if first == nil, offsets.lowerBound <= start + origin.count { first = place(offsets.lowerBound - start) }
            if let first, offsets.upperBound - 1 <= start + origin.count {
                let last = place(offsets.upperBound - 1 - start)
                return range(first, Place(row: r, index: min(last.index + 1, row.glyphs.count)))
            }
            start += origin.count + 1
        }
        return nil
    }

    /// The word around a place, or its line: what a double and a triple click select.
    func unit(_ unit: Unit, around place: Place) -> Range<Place> {
        let row = rows[place.row]
        func whole(_ from: Int, _ to: Int) -> Range<Place> { Place(row: place.row, index: from)..<Place(row: place.row, index: to) }
        switch unit {
        case .letter: return place..<place
        case .line: return whole(0, row.glyphs.count)
        case .word:
            let (text, origin) = lineText(row), glyph = min(max(place.index, 0), row.glyphs.count - 1)
            let string = text as NSString
            let tokenizer = CFStringTokenizerCreate(nil, string, CFRange(location: 0, length: string.length), kCFStringTokenizerUnitWordBoundary, nil)
            while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
                let word = CFStringTokenizerGetCurrentTokenRange(tokenizer)
                guard word.length > 0 else { continue }
                let first = origin[word.location], last = origin[word.location + word.length - 1]
                if glyph >= first, glyph <= last, !string.substring(with: NSRange(location: word.location, length: word.length)).allSatisfy(\.isWhitespace) {
                    return whole(first, last + 1)
                }
            }
            return whole(glyph, glyph + 1)
        }
    }

    /// The words under a highlight: the glyphs whose middle is in one of its boxes.
    func text(under quads: [Quad]) -> String {
        let areas = quads.map { quad -> [CGPoint] in [quad.topLeft, quad.topRight, quad.bottomRight, quad.bottomLeft] }
        func covers(_ area: [CGPoint], _ p: CGPoint) -> Bool {
            var side = 0.0
            for (a, b) in zip(area, area[1...] + area[..<1]) {
                let cross = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
                if cross * side < 0 { return false }
                if cross != 0 { side = cross }
            }
            return true
        }
        return rows.compactMap { row -> String? in
            let frame = frames[row.frame]
            // The middle of the letter along the line, and of the line's small letters across it: a script goes with its line.
            let hit = row.glyphs.indices.filter { i in
                let u = (row.glyphs[i].u0 + row.glyphs[i].u1) / 2, p = frame.back(u, row.height(at: u) + 0.25 * row.s)
                return areas.contains { covers($0, p) }
            }
            guard !hit.isEmpty else { return nil }
            // Each stretch of the line by itself: what lies between two highlights is not part of either.
            var stretches: [Range<Int>] = []
            for i in hit {
                if let last = stretches.last, last.upperBound == i { stretches[stretches.count - 1] = last.lowerBound..<i + 1 } else { stretches.append(i..<i + 1) }
            }
            return stretches.map { lineText(row, $0).text }.joined(separator: " ")
        }.joined(separator: "\n")
    }
}
