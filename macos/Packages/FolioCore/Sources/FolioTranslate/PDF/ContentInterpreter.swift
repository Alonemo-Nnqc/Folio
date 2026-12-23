import CoreGraphics
import CoreText
import Foundation

/// Which content stream an operator belongs to: the page's own content (`[]`), or a form XObject reached through
/// `Do` operators at these indexes (`[12]` = the form drawn by op 12 of the page, `[12, 3]` = a form inside it).
/// Each invocation of a form is its own stream, so a form drawn twice can be edited differently each time.
typealias StreamPath = [Int]

struct OpLocation: Hashable, Sendable {
    var stream: StreamPath
    var index: Int
}

/// One text-showing operator (`Tj`, `TJ`, `'`, `"`) and where it draws, in page space.
struct TextRun: Sendable {
    var location: OpLocation
    var origin: CGPoint
    var end: CGPoint
    /// Em size in page space.
    var fontSize: Double
    /// Baseline direction in radians (0 = left to right).
    var angle: Double
    /// Text rendering mode in effect (`Tr`).
    var renderMode: Int
    /// Runs in the same chain are positioned relative to each other: removing one moves the later ones.
    var chain: Int
    var font: FontInfo
    /// Fill color as RGB 0…1.
    var color: RGBColor
    /// The glyphs it draws (indexes into the interpreter's glyphs).
    var glyphs: Range<Int> = 0..<0

    var isHorizontal: Bool { abs(angle) < 0.02 }
    /// The run's baseline box, one em high.
    var bounds: CGRect {
        let minX = min(origin.x, end.x), maxX = max(origin.x, end.x)
        return CGRect(x: minX, y: min(origin.y, end.y) - fontSize * 0.25, width: max(maxX - minX, 0.1), height: fontSize * 1.1)
    }
}

/// One glyph drawn by a text operator: its code, font and the exact matrix it was drawn with, so it can be
/// drawn again elsewhere (formulas) or taken out of its operator while the glyphs around it stay put.
struct Glyph: Sendable {
    /// The operator that drew it (index into the interpreter's runs).
    var run: Int
    var code: Int
    /// Bytes of the code in the string.
    var length: Int
    /// Index into the interpreter's fonts.
    var font: Int
    /// Glyph space (one unit = the font size) to page space: `1 Tf` and this as `Tm` draw the glyph again.
    var matrix: CGAffineTransform
    /// Advance width in glyph space units (without character and word spacing).
    var width: Double
    /// Em size in page space.
    var size: Double
    var text: String?
    /// The font states the text (ToUnicode, glyph names, an explicit encoding).
    var reliable: Bool
    var renderMode: Int
    var color: RGBColor
    /// Where the code sits in the operator: the operand (`TJ` array element) and byte offset.
    var element: Int
    var offset: Int
    /// How far drawing it moves the text position, as a `TJ` adjustment (nil when it cannot be one).
    var adjustment: Double?
    /// Glyphs of TeX's extension fonts hang from their origin: how far below it they reach, in ems.
    var depth: Double?
    /// Outside the clipping area where it is drawn: nothing of it shows (text of a page a figure was cropped from).
    var isClipped = false

    var origin: CGPoint { CGPoint.zero.applying(matrix) }
    var end: CGPoint { CGPoint(x: width, y: 0).applying(matrix) }
    var angle: Double { atan2(matrix.b, matrix.a) }
    var isHorizontal: Bool { abs(angle) < 0.02 && matrix.a > 0 }
    var isVisible: Bool { renderMode != 3 && renderMode != 7 && !isClipped }
    /// The em box on the baseline, from a fifth of an em below it to the cap height and above (hanging glyphs:
    /// from their depth to just above the origin).
    var box: CGRect {
        let bottom = depth.map { -$0 } ?? -0.22, top = depth == nil ? 0.98 : 0.04
        let corners = [CGPoint(x: 0, y: bottom), CGPoint(x: max(width, 0.02), y: bottom), CGPoint(x: 0, y: top), CGPoint(x: max(width, 0.02), y: top)]
        let em = size / max(hypot(matrix.c, matrix.d), 1e-9)
        return ContentInterpreter.bounds(of: corners.map { CGPoint(x: $0.x, y: $0.y * em).applying(matrix) })
    }
}

/// Something painted that is not text.
struct GraphicMark: Sendable {
    enum Kind: Sendable { case image, fill, stroke, shading }
    var kind: Kind
    var rect: CGRect
    /// Filled with white (a background or a mask, not content).
    var isWhite: Bool
    var location: OpLocation
    /// Bezier curves in the path (plots and drawings, unlike table rules and boxes).
    var hasCurves: Bool
    var segmentCount: Int
    /// The operators that built and painted it (path construction … paint), in `location.stream`.
    var opRange: ClosedRange<Int>
    /// Fill colour (fills) or stroke colour (strokes).
    var color: RGBColor = .black
    /// Stroke width in page space (0 for fills).
    var lineWidth: Double = 0
}

/// A content stream the interpreter visited.
struct InterpretedStream {
    /// The decoded stream; `ops` ranges index into it.
    var source: Data
    var ops: [ContentOp]
    /// The form's stream (nil for the page).
    var form: CGPDFStreamRef?
    var resources: CGPDFDictionaryRef?
}

/// Runs a page's content streams through the graphics and text state machine (PDF 32000-1 §8–9) without
/// rendering, collecting where each text operator draws and the bounds of images and paths.
final class ContentInterpreter {
    private(set) var runs: [TextRun] = []
    private(set) var glyphs: [Glyph] = []
    private(set) var marks: [GraphicMark] = []
    private(set) var streams: [StreamPath: InterpretedStream] = [:]
    /// Fonts used, in order of first use (`Glyph.font`).
    private(set) var fonts: [FontMetrics] = []
    /// The image XObject of each image mark drawn with `Do`, and the matrix it was drawn with: to draw it again.
    private(set) var images: [Int: (stream: CGPDFStreamRef, matrix: CGAffineTransform)] = [:]
    /// The same for small filled shapes: the matrix their path was drawn with.
    private(set) var paths: [Int: CGAffineTransform] = [:]

    /// The page is a picture of text with a hidden text layer over it (a scan whose text was recognised, here or by another
    /// program): the hidden text stands for the words in the picture. Set by `run(page:)`.
    private(set) var isRecognizedScan = false

    /// The page was found to be one in its own space.
    func markRecognizedScan() { isRecognizedScan = true }

    private func findScanLayer(_ page: CGPDFPage) {
        let hidden = glyphs.filter { $0.renderMode == 3 && !$0.isClipped && (ScannedPDF.readableCharacters($0) ?? 0) > 0 }.count
        guard hidden >= ScannedPDF.minimumCharacters else { return }
        let drawn = glyphs.filter { $0.isVisible && (ScannedPDF.readableCharacters($0) ?? 0) > 0 }.count
        let facts = ScannedPDF.facts(self, crop: ScannedPDF.effectiveCrop(page))
        isRecognizedScan = hidden > drawn * 2 && (facts.imageCoverage >= ScannedPDF.minimumCoverageWithoutText || facts.outlines >= ScannedPDF.minimumOutlines)
    }

    private var fontCache: [Int: Int] = [:]
    private var chainCounter = 0

    private struct GState {
        var ctm: CGAffineTransform
        var clip: CGRect?
        var fillWhite = false
        /// Fills with a pattern that draws a picture.
        var fillPicture = false
        var charSpacing = 0.0
        var wordSpacing = 0.0
        var hScale = 1.0
        var leading = 0.0
        var font: Int?
        var fontSize = 0.0
        var fillColor = RGBColor.black
        var strokeColor = RGBColor.black
        var fillSpace = PDFColorSpace.gray
        var strokeSpace = PDFColorSpace.gray
        var lineWidth = 1.0
        var rise = 0.0
        var render = 0
    }

    /// Interprets the page. `pageTransform` maps the page's user space to the space positions are reported in
    /// (identity for the page's own coordinates).
    func run(page: CGPDFPage, pageTransform: CGAffineTransform = .identity) {
        guard let dict = page.dictionary else { return }
        let source = PDFDictionary.contents(of: dict)
        let ops = ContentLexer.parse(source)
        let resources = PDFDictionary.resources(of: dict)
        streams[[]] = InterpretedStream(source: source, ops: ops, form: nil, resources: resources)
        var state = GState(ctm: pageTransform)
        interpret(ops, path: [], resources: resources, state: &state, depth: 0)
        if pageTransform == .identity { findScanLayer(page) }
    }

    private func interpret(_ ops: [ContentOp], path: StreamPath, resources: CGPDFDictionaryRef?, state initial: inout GState, depth: Int) {
        var gs = initial
        var stack: [GState] = []
        var tm = CGAffineTransform.identity
        var tlm = CGAffineTransform.identity
        var pathPoints: [CGPoint] = []
        var pathCurves = false
        var pathSegments = 0
        var pathStart: Int?
        var pendingClip = false
        var currentPoint = CGPoint.zero

        func newChain() { chainCounter += 1 }

        func addPoint(_ x: Double, _ y: Double) {
            let p = CGPoint(x: x, y: y).applying(gs.ctm)
            pathPoints.append(p)
        }

        func paint(_ kind: GraphicMark.Kind?, index: Int) {
            let start = pathStart ?? index
            defer {
                pathPoints = []
                pathCurves = false
                pathSegments = 0
                pathStart = nil
                pendingClip = false
            }
            guard !pathPoints.isEmpty else { return }
            var rect = Self.bounds(of: pathPoints)
            if pendingClip {
                gs.clip = gs.clip.map { $0.intersection(rect) } ?? rect
            }
            guard let kind else { return }
            if let clip = gs.clip {
                // Hairlines have zero height or width; keep them unless clipped away entirely.
                let clipped = rect.insetBy(dx: -0.01, dy: -0.01).intersection(clip)
                if clipped.isNull { return }
                rect = clipped
            }
            let scale = sqrt(abs(gs.ctm.a * gs.ctm.d - gs.ctm.b * gs.ctm.c))
            if kind == .fill || kind == .stroke, rect.width < 40, rect.height < 40 { paths[marks.count] = gs.ctm }
            marks.append(GraphicMark(kind: kind == .fill && gs.fillPicture ? .image : kind, rect: rect, isWhite: kind == .fill && gs.fillWhite,
                                     location: OpLocation(stream: path, index: index),
                                     hasCurves: pathCurves, segmentCount: pathSegments, opRange: start...index,
                                     color: kind == .stroke ? gs.strokeColor : gs.fillColor,
                                     lineWidth: kind == .stroke ? max(gs.lineWidth, 0) * scale : 0))
        }

        func setFillColor(_ n: [Double], in space: PDFColorSpace) {
            gs.fillPicture = false
            gs.fillSpace = space
            gs.fillColor = space.rgb(n)
            gs.fillWhite = !n.isEmpty && gs.fillColor.r >= 0.99 && gs.fillColor.g >= 0.99 && gs.fillColor.b >= 0.99
        }

        func show(_ index: Int, _ elements: [ContentOperand]) {
            let trm = tm.concatenating(gs.ctm)
            let origin = CGPoint(x: 0, y: gs.rise).applying(trm)
            let metrics = gs.font.map { fonts[$0] }
            let fs = gs.fontSize, th = gs.hScale
            let runIndex = runs.count
            let first = glyphs.count
            // Glyph space → text space for this operator: [Tfs·Th 0 0 Tfs 0 Trise].
            let glyphToText = CGAffineTransform(a: fs * th, b: 0, c: 0, d: fs, tx: 0, ty: gs.rise)
            let emScale = metrics?.emScale ?? 1
            var tx = 0.0
            for (e, element) in elements.enumerated() {
                switch element {
                case .string(let data):
                    var offset = 0
                    for (code, length) in metrics?.encoding.codes(data) ?? data.map({ (Int($0), 1) }) {
                        let w0 = metrics?.width(code) ?? 0.5
                        let space = length == 1 && code == 32 ? gs.wordSpacing : 0
                        let displacement = (w0 * fs + gs.charSpacing + space) * th
                        let matrix = glyphToText.concatenating(CGAffineTransform(translationX: tx, y: 0)).concatenating(trm)
                        let up = hypot(matrix.c, matrix.d) * emScale
                        let decoded = metrics?.encoding.text(code)
                        var glyph = Glyph(run: runIndex, code: code, length: length, font: gs.font ?? -1, matrix: matrix, width: w0,
                                          size: up, text: decoded?.text, reliable: decoded?.reliable ?? false, renderMode: gs.render,
                                          color: gs.render == 1 ? gs.strokeColor : gs.fillColor, element: e, offset: offset,
                                          adjustment: fs * th != 0 ? -displacement / (fs * th) * 1000 : nil,
                                          depth: metrics?.hangingDepth(code))
                        if let clip = gs.clip {
                            let middle = CGPoint(x: w0 / 2, y: 0.3).applying(matrix)
                            glyph.isClipped = !clip.insetBy(dx: -1, dy: -1).contains(middle)
                        }
                        glyphs.append(glyph)
                        tx += displacement
                        offset += length
                    }
                case .number(let adjust):
                    tx -= adjust / 1000 * fs * th
                default: break
                }
            }
            let end = CGPoint(x: tx, y: gs.rise).applying(trm)
            let up = CGPoint(x: 0, y: fs * emScale).applying(CGAffineTransform(a: trm.a, b: trm.b, c: trm.c, d: trm.d, tx: 0, ty: 0))
            let right = CGPoint(x: 1, y: 0).applying(CGAffineTransform(a: trm.a, b: trm.b, c: trm.c, d: trm.d, tx: 0, ty: 0))
            runs.append(TextRun(location: OpLocation(stream: path, index: index), origin: origin, end: end,
                                fontSize: hypot(up.x, up.y), angle: atan2(right.y, right.x),
                                renderMode: gs.render, chain: chainCounter, font: metrics?.info ?? .unknown, color: gs.fillColor,
                                glyphs: first..<glyphs.count))
            tm = CGAffineTransform(translationX: tx, y: 0).concatenating(tm)
        }

        func nextLine() {
            tlm = CGAffineTransform(translationX: 0, y: -gs.leading).concatenating(tlm)
            tm = tlm
            newChain()
        }

        for (index, op) in ops.enumerated() {
            let o = op.operands
            func num(_ i: Int) -> Double { i < o.count ? (o[i].number ?? 0) : 0 }
            if pathStart == nil, Self.pathConstruction.contains(op.name) { pathStart = index }
            switch op.name {
            // Graphics state
            case "q": stack.append(gs)
            case "Q": if let last = stack.popLast() { gs = last }
            case "cm":
                let m = CGAffineTransform(a: num(0), b: num(1), c: num(2), d: num(3), tx: num(4), ty: num(5))
                gs.ctm = m.concatenating(gs.ctm)
            // Colours, read in the space they are given in (`1 scn` is full ink in a Separation space, not white).
            case "g": setFillColor(o.compactMap(\.number), in: .gray)
            case "rg": setFillColor(o.compactMap(\.number), in: .rgb)
            case "k": setFillColor(o.compactMap(\.number), in: .cmyk)
            case "sc", "scn":
                setFillColor(o.compactMap(\.number), in: gs.fillSpace)
                gs.fillPicture = o.last?.name.map { Self.drawsPicture(pattern: $0, resources) } ?? false
            case "G": gs.strokeSpace = .gray; gs.strokeColor = PDFColorSpace.gray.rgb(o.compactMap(\.number))
            case "RG": gs.strokeSpace = .rgb; gs.strokeColor = PDFColorSpace.rgb.rgb(o.compactMap(\.number))
            case "K": gs.strokeSpace = .cmyk; gs.strokeColor = PDFColorSpace.cmyk.rgb(o.compactMap(\.number))
            case "SC", "SCN": gs.strokeColor = gs.strokeSpace.rgb(o.compactMap(\.number))
            case "cs":
                let space = colorSpace(o.first?.name, resources: resources)
                setFillColor(space.initial, in: space)
                gs.fillWhite = false
            case "CS":
                let space = colorSpace(o.first?.name, resources: resources)
                gs.strokeSpace = space
                gs.strokeColor = space.rgb(space.initial)
            case "w": gs.lineWidth = num(0)
            // Paths
            case "m":
                addPoint(num(0), num(1))
                currentPoint = CGPoint(x: num(0), y: num(1))
            case "l":
                addPoint(num(0), num(1))
                currentPoint = CGPoint(x: num(0), y: num(1))
                pathSegments += 1
            case "c":
                addPoint(num(0), num(1)); addPoint(num(2), num(3)); addPoint(num(4), num(5))
                currentPoint = CGPoint(x: num(4), y: num(5))
                pathCurves = true
                pathSegments += 1
            case "v", "y":
                addPoint(num(0), num(1)); addPoint(num(2), num(3))
                currentPoint = CGPoint(x: num(2), y: num(3))
                pathCurves = true
                pathSegments += 1
            case "re":
                let x = num(0), y = num(1), w = num(2), h = num(3)
                addPoint(x, y); addPoint(x + w, y); addPoint(x + w, y + h); addPoint(x, y + h)
                currentPoint = CGPoint(x: x, y: y)
                pathSegments += 4
            case "h": break
            case "W", "W*": pendingClip = true
            case "S", "s": paint(.stroke, index: index)
            case "f", "F", "f*": paint(.fill, index: index)
            case "B", "B*", "b", "b*": paint(.fill, index: index)
            case "n": paint(nil, index: index)
            case "sh":
                if let clip = gs.clip {
                    marks.append(GraphicMark(kind: .shading, rect: clip, isWhite: false, location: OpLocation(stream: path, index: index),
                                             hasCurves: false, segmentCount: 0, opRange: index...index))
                }
            // XObjects and inline images
            case "Do":
                guard let name = o.first?.name, let resources,
                      let xobjects = PDFDictionary.dict(resources, "XObject"),
                      let stream = PDFDictionary.stream(xobjects, name),
                      let dict = CGPDFStreamGetDictionary(stream) else { break }
                let subtype = PDFDictionary.name(dict, "Subtype")
                if subtype == "Image" {
                    addImageMark(ctm: gs.ctm, clip: gs.clip, location: OpLocation(stream: path, index: index), stream: stream)
                } else if subtype == "Form", depth < 12 {
                    let formPath = path + [index]
                    let formSource = Self.data(of: stream)
                    let formOps = ContentLexer.parse(formSource)
                    let formResources = PDFDictionary.dict(dict, "Resources") ?? resources
                    streams[formPath] = InterpretedStream(source: formSource, ops: formOps, form: stream, resources: formResources)
                    var inner = gs
                    if let matrix = PDFDictionary.matrix(dict, "Matrix") { inner.ctm = matrix.concatenating(gs.ctm) }
                    if let bbox = PDFDictionary.rect(dict, "BBox") {
                        let box = bbox.applying(inner.ctm)
                        inner.clip = inner.clip.map { $0.intersection(box) } ?? box
                    }
                    newChain()
                    interpret(formOps, path: formPath, resources: formResources, state: &inner, depth: depth + 1)
                    newChain()
                }
            case "BI":
                addImageMark(ctm: gs.ctm, clip: gs.clip, location: OpLocation(stream: path, index: index))
            // Text objects and state
            case "BT":
                tm = .identity
                tlm = .identity
                newChain()
            case "ET": newChain()
            case "Tc": gs.charSpacing = num(0)
            case "Tw": gs.wordSpacing = num(0)
            case "Tz": gs.hScale = num(0) / 100
            case "TL": gs.leading = num(0)
            case "Ts": gs.rise = num(0)
            case "Tr": gs.render = Int(num(0))
            case "Tf":
                gs.fontSize = num(1)
                gs.font = o.first?.name.flatMap { font(named: $0, resources: resources) }
            case "Td":
                tlm = CGAffineTransform(translationX: num(0), y: num(1)).concatenating(tlm)
                tm = tlm
                newChain()
            case "TD":
                gs.leading = -num(1)
                tlm = CGAffineTransform(translationX: num(0), y: num(1)).concatenating(tlm)
                tm = tlm
                newChain()
            case "Tm":
                tlm = CGAffineTransform(a: num(0), b: num(1), c: num(2), d: num(3), tx: num(4), ty: num(5))
                tm = tlm
                newChain()
            case "T*": nextLine()
            case "Tj":
                if let s = o.first { show(index, [s]) }
            case "'":
                nextLine()
                if let s = o.last { show(index, [s]) }
            case "\"":
                gs.wordSpacing = num(0)
                gs.charSpacing = num(1)
                nextLine()
                if let s = o.last { show(index, [s]) }
            case "TJ":
                if case .array(let elements)? = o.first { show(index, elements) }
            default:
                break
            }
        }
        _ = currentPoint
    }

    /// A tiling pattern with an image in it: how browsers and some drivers print a picture (a rectangle filled with it).
    private static func drawsPicture(pattern name: String, _ resources: CGPDFDictionaryRef?) -> Bool {
        func hasImage(_ stream: CGPDFStreamRef?, _ depth: Int) -> Bool {
            guard depth < 4, let stream, let dict = CGPDFStreamGetDictionary(stream) else { return false }
            if PDFDictionary.name(dict, "Subtype") == "Image" { return true }
            guard let objects = PDFDictionary.dict(dict, "Resources").flatMap({ PDFDictionary.dict($0, "XObject") }) else { return false }
            return PDFDictionary.entries(objects).contains { hasImage(PDFDictionary.stream(objects, $0.0), depth + 1) }
        }
        return hasImage(resources.flatMap { PDFDictionary.dict($0, "Pattern") }.flatMap { PDFDictionary.stream($0, name) }, 0)
    }

    static let pathConstruction: Set<String> = ["m", "l", "c", "v", "y", "re", "h"]

    private func addImageMark(ctm: CGAffineTransform, clip: CGRect?, location: OpLocation, stream: CGPDFStreamRef? = nil) {
        var rect = CGRect(x: 0, y: 0, width: 1, height: 1).applying(ctm)
        if let clip { rect = rect.intersection(clip) }
        guard !rect.isNull, rect.width > 0.5, rect.height > 0.5 else { return }
        if let stream { images[marks.count] = (stream, ctm) }
        marks.append(GraphicMark(kind: .image, rect: rect, isWhite: false, location: location, hasCurves: false, segmentCount: 0,
                                 opRange: location.index...location.index))
    }

    private var colorSpaceCache: [String: PDFColorSpace] = [:]

    /// Where the page has something coloured under its text (pictures, shadings, dark fills): pale words there are
    /// meant to be; pale words anywhere else are a colour misread, and are drawn in black.
    private(set) lazy var grounds: [CGRect] = marks.filter { mark in
        switch mark.kind {
        case .image, .shading: true
        case .fill: !mark.isWhite && (mark.color.r + mark.color.g + mark.color.b) / 3 < 0.8
        case .stroke: false
        }
    }.map(\.rect)

    /// A glyph's colour to draw it again in: its own, unless that would leave it invisible on the paper.
    func visibleColor(of glyph: Glyph) -> RGBColor {
        guard glyph.color.isPale else { return glyph.color }
        let center = CGPoint(x: glyph.width / 2, y: 0.3).applying(glyph.matrix)
        return grounds.contains { $0.insetBy(dx: -0.5, dy: -0.5).contains(center) } ? glyph.color : .black
    }

    /// The colour space a `cs`/`CS` operand names, from the resources of the stream it is in.
    private func colorSpace(_ name: String?, resources: CGPDFDictionaryRef?) -> PDFColorSpace {
        guard let name else { return .gray }
        let key = "\(resources.map { PDFCopier.key($0) } ?? 0)/\(name)"
        if let cached = colorSpaceCache[key] { return cached }
        let space = PDFColorSpace.named(name, resources: resources)
        colorSpaceCache[key] = space
        return space
    }

    private func font(named name: String, resources: CGPDFDictionaryRef?) -> Int? {
        guard let resources, let fontDict = PDFDictionary.dict(resources, "Font"),
              let dict = PDFDictionary.dict(fontDict, name) else { return nil }
        let key = PDFCopier.key(dict)
        if let cached = fontCache[key] { return cached }
        fonts.append(FontMetrics(dict))
        fontCache[key] = fonts.count - 1
        return fonts.count - 1
    }

    static func bounds(of points: [CGPoint]) -> CGRect {
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        for p in points {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    static func data(of stream: CGPDFStreamRef) -> Data {
        var format = CGPDFDataFormat.raw
        return (CGPDFStreamCopyData(stream, &format) as Data?) ?? Data()
    }
}

/// What a font needs for following its glyphs: how strings split into codes, each code's advance width and text.
final class FontMetrics {
    let dict: CGPDFDictionaryRef
    let info: FontInfo
    let encoding: FontEncoding
    /// Type 3 fonts: the em of glyph space in text space units (from FontMatrix); 1 for others.
    let emScale: Double
    /// TeX's extension fonts (cmex and its clones): glyphs hang below the origin, by `descent` ems unless the
    /// glyph's name says more.
    let hanging: Bool
    private let hangingRadical: Bool
    private let descent: Double
    private var widths: [Int: Double] = [:]
    private let defaultWidth: Double

    init(_ dict: CGPDFDictionaryRef) {
        self.dict = dict
        let subtype = PDFDictionary.name(dict, "Subtype")
        encoding = FontEncoding(font: dict)
        var info = FontInfo(dict)
        info.isMathSymbols = encoding.isRenamedSymbol
        self.info = info
        let descriptor = PDFDictionary.dict(dict, "FontDescriptor")
        let ascent = descriptor.flatMap { PDFDictionary.number($0, "Ascent") }
        let fontDescent = descriptor.flatMap { PDFDictionary.number($0, "Descent") }
        let bboxBottom = descriptor.flatMap { PDFDictionary.rect($0, "FontBBox") }?.minY
        let simpleType1 = subtype == "Type1" || subtype == "MMType1"
        let fontName = FontInfo(dict).name.lowercased()
        let extensionFont = ["cmex", "lmex", "txex", "pxex", "blex", "mtex", "esint", "eurmex", "fourier-ex"].contains { fontName.contains($0) }
        if simpleType1, extensionFont || (ascent.map { $0 <= 150 } ?? false) && (bboxBottom.map { $0 <= -1000 } ?? false) {
            hanging = true
        } else {
            hanging = false
        }
        // TeX's symbol fonts draw the radical sign hanging from its top, like the extension fonts.
        hangingRadical = encoding.isRenamedSymbol || simpleType1 && ["cmsy", "cmbsy", "lmsy", "txsy", "pxsy", "mtsy", "rmsy", "bmsy"].contains { fontName.contains($0) }
        descent = min(max(-(fontDescent ?? -600) / 1000, 0.3), 1.5)
        var em = 1.0
        if subtype == "Type0" {
            var dw = 1000.0
            if let descendants = PDFDictionary.array(dict, "DescendantFonts") {
                var cid: CGPDFDictionaryRef?
                if CGPDFArrayGetDictionary(descendants, 0, &cid), let cid {
                    dw = PDFDictionary.number(cid, "DW") ?? 1000
                    if let w = PDFDictionary.array(cid, "W") { widths = Self.cidWidths(w) }
                }
            }
            defaultWidth = dw / 1000
        } else {
            var scale = 1.0 / 1000
            if subtype == "Type3", let matrix = PDFDictionary.array(dict, "FontMatrix") {
                scale = PDFDictionary.numbers(matrix).first ?? scale
            }
            let first = Int(PDFDictionary.number(dict, "FirstChar") ?? 0)
            if let w = PDFDictionary.array(dict, "Widths") {
                for (i, value) in PDFDictionary.numbers(w).enumerated() { widths[first + i] = value * scale }
            }
            if widths.isEmpty, subtype != "Type3" { widths = Self.systemWidths(dict, encoding: encoding) }
            var missing = 0.5
            if let descriptor = PDFDictionary.dict(dict, "FontDescriptor"),
               let value = PDFDictionary.number(descriptor, "MissingWidth"), value > 0 {
                missing = value * scale
            } else if !widths.isEmpty {
                let nonZero = widths.values.filter { $0 > 0 }
                if !nonZero.isEmpty { missing = nonZero.reduce(0, +) / Double(nonZero.count) }
            }
            defaultWidth = missing
            // Type 3 fonts have no em of their own. The font size normally is the em; generators that keep the size in
            // the font matrix show it in the widths, about half an em for most characters.
            if subtype == "Type3" {
                let advances = widths.values.filter { $0 > 0 }.sorted()
                if !advances.isEmpty {
                    let estimate = advances[advances.count / 2] * 2
                    if estimate < 0.5 || estimate > 2 { em = estimate }
                }
            }
        }
        emScale = em
    }

    /// Advance of a code in glyph space units (1 = the font size).
    func width(_ code: Int) -> Double {
        widths[encoding.cid(code)] ?? defaultWidth
    }

    /// How far below its origin a glyph of a hanging font reaches, in ems (TeX's sizes of its extension glyphs).
    func hangingDepth(_ code: Int) -> Double? {
        if hangingRadical, encoding.names[code] == "radical" || encoding.text(code)?.text == "√" { return 0.96 }
        guard hanging else { return nil }
        let name = encoding.names[code] ?? ""
        // Wide accents sit on their origin like any glyph.
        if name.hasPrefix("hatwide") || name.hasPrefix("tildewide") || name.hasPrefix("circumflex") || name.hasPrefix("tilde") { return nil }
        for (suffix, depth) in [("Bigg", 2.96), ("bigg", 2.36), ("Big", 1.76), ("big", 1.16)] where name.hasSuffix(suffix) { return depth }
        let integral = name.hasPrefix("integral") || name.hasPrefix("contintegral") || name.hasPrefix("contourintegral")
        if name.hasSuffix("display") { return integral ? 2.22 : 1.4 }
        if name.hasSuffix("text") { return integral ? 1.11 : 1.0 }
        return descent
    }

    /// `/W [c [w1 w2 …] cFirst cLast w …]` → widths in text space units.
    private static func cidWidths(_ array: CGPDFArrayRef) -> [Int: Double] {
        var result: [Int: Double] = [:]
        let count = CGPDFArrayGetCount(array)
        var i = 0
        func number(_ index: Int) -> Double? {
            var value: CGPDFReal = 0
            return CGPDFArrayGetNumber(array, index, &value) ? Double(value) : nil
        }
        while i < count {
            guard let first = number(i) else { break }
            var list: CGPDFArrayRef?
            if CGPDFArrayGetArray(array, i + 1, &list), let list {
                for (offset, w) in PDFDictionary.numbers(list).enumerated() { result[Int(first) + offset] = w / 1000 }
                i += 2
            } else if let last = number(i + 1), let w = number(i + 2) {
                if last - first <= 65535, last >= first {
                    for c in Int(first)...Int(last) { result[c] = w / 1000 }
                }
                i += 3
            } else {
                break
            }
        }
        return result
    }

    /// Fonts without Widths (the standard 14, not embedded): advances of the system font of that name.
    private static func systemWidths(_ dict: CGPDFDictionaryRef, encoding: FontEncoding) -> [Int: Double] {
        var name = PDFDictionary.name(dict, "BaseFont") ?? "Times-Roman"
        if let plus = name.firstIndex(of: "+") { name = String(name[name.index(after: plus)...]) }
        let substitutes = ["Times-Roman": "Times-Roman", "Times-Bold": "Times-Bold", "Times-Italic": "Times-Italic",
                           "Times-BoldItalic": "Times-BoldItalic", "Helvetica-Oblique": "Helvetica-Oblique",
                           "Helvetica-BoldOblique": "Helvetica-BoldOblique", "Symbol": "Symbol", "ZapfDingbats": "ZapfDingbatsITC"]
        let lower = name.lowercased()
        if lower.hasPrefix("courier") { return Dictionary(uniqueKeysWithValues: (0...255).map { ($0, 0.6) }) }
        let font = CTFontCreateWithName((substitutes[name] ?? name.replacingOccurrences(of: ",", with: "-")) as CFString, 1000, nil)
        var result: [Int: Double] = [:]
        for code in 32...255 {
            guard let text = encoding.text(code)?.text, text.utf16.count == 1 else { continue }
            var unit = Array(text.utf16)
            var glyph: CGGlyph = 0
            guard CTFontGetGlyphsForCharacters(font, &unit, &glyph, 1) else { continue }
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)
            result[code] = advance.width / 1000
        }
        return result
    }
}

struct RGBColor: Sendable, Hashable {
    var r: Double, g: Double, b: Double
    static let black = RGBColor(r: 0, g: 0, b: 0)
    /// White or nearly: invisible on the paper.
    var isPale: Bool { min(r, g, b) > 0.85 }
}

/// What the layout needs to know about a font: its name and style.
struct FontInfo: Sendable, Hashable {
    /// BaseFont without the subset prefix ("ABCDEF+Times-Bold" → "Times-Bold").
    var name: String
    var isBold: Bool
    var isItalic: Bool
    var isMonospace: Bool
    var isSerif: Bool
    var isSymbolic: Bool
    /// Holds the signs of formulas, whatever its glyphs are named (`FontEncoding.isRenamedSymbol`).
    var isMathSymbols = false

    /// Typewriter type by its name: the flag for it is set on many fonts that are not.
    static func isTypewriter(_ name: String) -> Bool {
        let lower = name.lowercased()
        return ["mono", "monl", "courier", "cmtt", "sftt", "ectt", "consol", "menlo", "inconsolata", "lmtt", "typewriter", "pcrr", "cousine"].contains { lower.contains($0) }
    }

    static let unknown = FontInfo(name: "", isBold: false, isItalic: false, isMonospace: false, isSerif: true, isSymbolic: false)

    init(name: String, isBold: Bool, isItalic: Bool, isMonospace: Bool, isSerif: Bool, isSymbolic: Bool) {
        self.name = name
        self.isBold = isBold
        self.isItalic = isItalic
        self.isMonospace = isMonospace
        self.isSerif = isSerif
        self.isSymbolic = isSymbolic
    }

    init(_ dict: CGPDFDictionaryRef) {
        var base = PDFDictionary.name(dict, "BaseFont") ?? ""
        var descriptor = PDFDictionary.dict(dict, "FontDescriptor")
        if PDFDictionary.name(dict, "Subtype") == "Type0", let descendants = PDFDictionary.array(dict, "DescendantFonts") {
            var cid: CGPDFDictionaryRef?
            if CGPDFArrayGetDictionary(descendants, 0, &cid), let cid {
                descriptor = PDFDictionary.dict(cid, "FontDescriptor") ?? descriptor
                if base.isEmpty { base = PDFDictionary.name(cid, "BaseFont") ?? "" }
            }
        }
        if let plus = base.firstIndex(of: "+"), base.distance(from: base.startIndex, to: plus) == 6 {
            base = String(base[base.index(after: plus)...])
        }
        let flags = descriptor.flatMap { PDFDictionary.number($0, "Flags") }.map { Int($0) } ?? 0
        let weight = descriptor.flatMap { PDFDictionary.number($0, "FontWeight") } ?? 0
        let lower = base.lowercased()
        name = base
        isMonospace = flags & 1 != 0 || Self.isTypewriter(base)
        // Papers are set in serif type unless the font says otherwise.
        let sans = ["sans", "helvetica", "arial", "gothic", "frutiger", "myriad", "calibri", "segoe", "roboto", "opensans",
                    "lato", "verdana", "tahoma", "futura", "avenir", "gill", "univers", "pingfang", "heiti", "hei", "cmss", "lmss"]
        isSerif = !sans.contains { lower.contains($0) } || flags & 2 != 0 && !lower.contains("sans")
        isSymbolic = flags & 4 != 0 && flags & 32 == 0
        isItalic = flags & 64 != 0 || ["italic", "ital", "oblique", "-it", "cmti", "cmmi", "slanted", "-sl", "kursiv"].contains { lower.contains($0) }
        let stem = descriptor.flatMap { PDFDictionary.number($0, "StemV") } ?? 0
        isBold = flags & 262144 != 0 || weight >= 600 || (stem >= 130 && !isMonospace)
            || ["bold", "black", "heavy", "semibold", "cmbx", "-bd", "demi", "medi", "sfbx", "sfsx", "cmssbx", "ptmb", "phvb", "pplb", "rtxb", "libertinetb", "biolinumtb", "e-bx"].contains { lower.contains($0) }
            || lower.hasSuffix("-b")
    }
}
