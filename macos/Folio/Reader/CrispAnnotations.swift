import AppKit
import PDFKit

/// The overlays over the pages of one reader view.
final class AnnotationOverlays: NSObject, PDFPageOverlayViewProvider {
    private var overlays: [ObjectIdentifier: AnnotationOverlayView] = [:]

    func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> NSView? {
        CrispDrawing.isActive = true
        let overlay = overlays[ObjectIdentifier(page)] ?? AnnotationOverlayView(page: page, pdfView: view)
        overlays[ObjectIdentifier(page)] = overlay
        return overlay
    }

    func pdfView(_ pdfView: PDFView, willDisplayOverlayView overlayView: NSView, for page: PDFPage) {
        (overlayView as? AnnotationOverlayView)?.sync()
    }

    func pdfView(_ pdfView: PDFView, willEndDisplayingOverlayView overlayView: NSView, for page: PDFPage) {
        overlays[ObjectIdentifier(page)] = nil
    }

    /// The page's annotations changed (added, moved, recoloured, rewritten, removed).
    func refresh(_ page: PDFPage) { overlays[ObjectIdentifier(page)]?.sync() }

    /// The zoom or the screen changed: everything is drawn again at the new resolution.
    func refreshAll() { overlays.values.forEach { $0.sync() } }

    /// Other words are selected.
    func refreshSelection() { overlays.values.forEach { $0.syncSelection() } }
}

/// The reader's own drawing of one page's selected words, notes, text boxes and ink. It takes no clicks: the page view answers
/// them.
final class AnnotationOverlayView: NSView {
    private weak var page: PDFPage?
    private weak var pdfView: PDFView?
    private var pictures: [ObjectIdentifier: AnnotationPictureLayer] = [:]
    /// The selected words, under the annotations: one shape, so that lines that meet do not get darker there.
    private let marked: CAShapeLayer = {
        let marked = CAShapeLayer()
        marked.compositingFilter = "multiplyBlendMode"
        marked.actions = ["path": NSNull(), "hidden": NSNull(), "fillColor": NSNull()]
        marked.zPosition = -1
        marked.isHidden = true
        return marked
    }()
    /// The dashed outline of the selected annotation, above the pictures.
    private let outline: CAShapeLayer = {
        let outline = CAShapeLayer()
        outline.fillColor = nil
        outline.lineWidth = 1.5
        outline.lineDashPattern = [4, 3]
        outline.actions = ["path": NSNull(), "hidden": NSNull(), "strokeColor": NSNull()]
        outline.zPosition = 1
        outline.isHidden = true
        return outline
    }()

    /// The dots a selected rectangle is sized by.
    private let handles: CAShapeLayer = {
        let handles = CAShapeLayer()
        handles.fillColor = .white
        handles.lineWidth = 1.5
        handles.actions = ["path": NSNull(), "hidden": NSNull(), "strokeColor": NSNull()]
        handles.zPosition = 2
        handles.isHidden = true
        return handles
    }()

    init(page: PDFPage, pdfView: PDFView) {
        self.page = page
        self.pdfView = pdfView
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.addSublayer(marked)
        layer?.addSublayer(outline)
        layer?.addSublayer(handles)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    override var isFlipped: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        sync()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        sync()
    }

    /// Each annotation the reader draws gets a layer where it stands, drawn again when it or the zoom changed.
    func sync() {
        guard let page, let pdfView, let root = layer, bounds.width > 0 else { return }
        let resolution = (window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2) * pdfView.scaleFactor
        var seen = Set<ObjectIdentifier>()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if page.rotation == 0 {
            for annotation in page.annotations {
                guard let crisp = annotation as? any CrispAnnotation, crisp.isDrawnByReader, annotation.shouldDisplay else { continue }
                let id = ObjectIdentifier(annotation)
                seen.insert(id)
                let picture = pictures[id] ?? {
                    let new = AnnotationPictureLayer()
                    root.addSublayer(new)
                    pictures[id] = new
                    return new
                }()
                if let ink = annotation as? InkAnnotation, ink.opacity == nil {
                    ink.opacity = InkEraseSession.opacity(of: annotation, on: page) ?? 1
                }
                if let rectangle = annotation as? RectangleAnnotation, rectangle.opacity == nil {
                    rectangle.opacity = InkEraseSession.opacity(of: annotation, on: page) ?? 1
                }
                let pageRect = annotation.bounds.insetBy(dx: -crisp.drawingOutset, dy: -crisp.drawingOutset)
                let frame = convert(pdfView.convert(pageRect, from: page), from: pdfView)
                picture.show(crisp, pageRect: pageRect, frame: frame, resolution: resolution)
            }
        }
        for (id, picture) in pictures where !seen.contains(id) {
            picture.removeFromSuperlayer()
            pictures[id] = nil
        }
        // The selected annotation's outline, 3 pt outside it on the page (on a turned page too: the conversion turns it).
        if let selected = (page as? ReaderPage)?.selectedAnnotation, selected.page === page {
            let rect = convert(pdfView.convert(selected.bounds.insetBy(dx: -3, dy: -3), from: page), from: pdfView)
            outline.path = CGPath(rect: rect.integral.insetBy(dx: 0.75, dy: 0.75), transform: nil)
            effectiveAppearance.performAsCurrentDrawingAppearance { outline.strokeColor = NSColor.controlAccentColor.cgColor }
            outline.isHidden = false
            // A rectangle has handles to size it by.
            if RectangleHandle.types.contains(selected.type ?? "") {
                let path = CGMutablePath()
                for point in RectangleHandle.points(of: selected.bounds) {
                    let center = convert(pdfView.convert(point, from: page), from: pdfView)
                    path.addEllipse(in: CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8))
                }
                handles.path = path
                effectiveAppearance.performAsCurrentDrawingAppearance { handles.strokeColor = NSColor.controlAccentColor.cgColor }
                handles.isHidden = false
                // The handles show what is selected; the dashes would double the rectangle's own line.
                outline.isHidden = true
            } else {
                handles.isHidden = true
            }
        } else {
            outline.isHidden = true
            handles.isHidden = true
        }
        CATransaction.commit()
        syncSelection()
    }

    /// The words selected on the page.
    func syncSelection() {
        guard let page, let pdfView = pdfView as? SelectablePDFView, bounds.width > 0 else { return }
        let quads = pdfView.selection.quads(on: page)
        guard !quads.isEmpty else {
            marked.isHidden = true
            return
        }
        let path = CGMutablePath()
        for quad in quads {
            path.addLines(between: [quad.topLeft, quad.topRight, quad.bottomRight, quad.bottomLeft].map { convert(pdfView.convert($0, from: page), from: pdfView) })
            path.closeSubpath()
        }
        marked.path = path
        // The colour for text on white, whatever the window looks like: the page is paper.
        (NSAppearance(named: .aqua) ?? effectiveAppearance).performAsCurrentDrawingAppearance {
            marked.fillColor = (window?.isKeyWindow == false ? NSColor.unemphasizedSelectedTextBackgroundColor : .selectedTextBackgroundColor).cgColor
        }
        marked.isHidden = false
    }
}

/// One annotation's picture, drawn at the screen's resolution times the zoom. Core Animation calls layers from any
/// thread, so the class opts out of the app's MainActor default; the reader only touches it on the main thread.
nonisolated final class AnnotationPictureLayer: CALayer {
    nonisolated(unsafe) private weak var annotation: PDFAnnotation?
    nonisolated(unsafe) private var pageRect = CGRect.zero
    nonisolated(unsafe) private var signature = ""
    /// The most pixels one picture takes (a page-wide scribble at a high zoom draws at a lower resolution).
    private static let pixelBudget: CGFloat = 24_000_000

    override init() {
        super.init()
        needsDisplayOnBoundsChange = true
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    override func action(forKey event: String) -> (any CAAction)? { nil }

    func show(_ annotation: any CrispAnnotation, pageRect: CGRect, frame: CGRect, resolution: CGFloat) {
        let points = max(frame.width * frame.height, 1)
        let scale = min(resolution, max(1, (Self.pixelBudget / points).squareRoot()))
        let signature = Self.signature(of: annotation) + "|\(pageRect)|\(scale)"
        self.annotation = annotation
        self.pageRect = pageRect
        self.frame = frame
        if contentsScale != scale { contentsScale = scale }
        if signature != self.signature {
            self.signature = signature
            setNeedsDisplay()
        }
    }

    override func draw(in context: CGContext) {
        guard let annotation = annotation as? any CrispAnnotation, pageRect.width > 0, pageRect.height > 0 else { return }
        context.scaleBy(x: bounds.width / pageRect.width, y: bounds.height / pageRect.height)
        context.translateBy(x: -pageRect.minX, y: -pageRect.minY)
        annotation.drawContent(in: context)
    }

    /// What the picture shows: drawn again only when it changes.
    private static func signature(of annotation: PDFAnnotation) -> String {
        var parts = ["\(annotation.bounds)", annotation.contents ?? "", annotation.color.description]
        if annotation.type == "FreeText" {
            parts += [annotation.font?.description ?? "", annotation.fontColor?.description ?? "", "\(annotation.border?.lineWidth ?? 0)"]
        }
        if annotation.type == "Square" { parts += ["\(annotation.border?.lineWidth ?? 1)", annotation.interiorColor?.description ?? ""] }
        if let paths = annotation.paths {
            parts.append("\(annotation.border?.lineWidth ?? 1)")
            parts += paths.map { "\($0.elementCount):\($0.bounds)" }
        }
        return parts.joined(separator: "|")
    }
}

/// A pen stroke (PDF "Ink" annotation) as the reader draws it: its paths in its colour and width, round at the ends
/// and the corners, exactly as the stroke looked while it was drawn.
nonisolated final class InkAnnotation: PDFAnnotation, CrispAnnotation {
    /// The stroke's opacity as the file has it (/CA), read once on the main thread; nil until then.
    ///
    /// Kept beside the annotation, not in it: PDFKit makes the annotations a file has through an initializer of its
    /// own, which skips Swift's property defaults, and a stored `CGFloat?` then reads as 0 — every stroke a file had
    /// was drawn fully transparent.
    var opacity: CGFloat? {
        get { Self.lock.withLock { (Self.opacities.object(forKey: self) as? NSNumber).map { CGFloat($0.doubleValue) } } }
        set { Self.lock.withLock { Self.opacities.setObject(newValue.map { NSNumber(value: Double($0)) }, forKey: self) } }
    }

    nonisolated(unsafe) private static let opacities = NSMapTable<InkAnnotation, AnyObject>.weakToStrongObjects()
    private static let lock = NSLock()

    var drawingOutset: CGFloat { 1 }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        if CrispDrawing.isScreenPicture(context, of: self) { return }
        drawContent(in: context)
    }

    func drawContent(in context: CGContext) {
        let width = border.map { max(0, $0.lineWidth) } ?? 1
        guard width > 0, let paths, !paths.isEmpty else { return }
        let base = color.usingColorSpace(.sRGB) ?? color
        let alpha = base.alphaComponent * (opacity ?? 1)
        context.saveGState()
        context.translateBy(x: bounds.minX, y: bounds.minY)
        context.setLineWidth(width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        if alpha < 1 {
            // One transparency for the whole annotation: where its strokes cross, it does not get darker.
            context.setAlpha(alpha)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.setStrokeColor(base.withAlphaComponent(1).cgColor)
        } else {
            context.setStrokeColor(base.cgColor)
        }
        for path in paths {
            context.addPath(path.cgPath)
            context.strokePath()
        }
        if alpha < 1 { context.endTransparencyLayer() }
        context.restoreGState()
    }
}

/// A rectangle (PDF "Square" annotation, READER-31) as the reader draws it: its line inside its bounds, over its fill if it
/// has one. A cloudy one from another app is left to PDFKit, which keeps its edge.
nonisolated final class RectangleAnnotation: PDFAnnotation, CrispAnnotation {
    /// Read from the file once, kept beside the annotation: see `InkAnnotation.opacity`.
    var opacity: CGFloat? {
        get { Self.lock.withLock { (Self.opacities.object(forKey: self) as? NSNumber).map { CGFloat($0.doubleValue) } } }
        set { Self.lock.withLock { Self.opacities.setObject(newValue.map { NSNumber(value: Double($0)) }, forKey: self) } }
    }

    nonisolated(unsafe) private static let opacities = NSMapTable<RectangleAnnotation, AnyObject>.weakToStrongObjects()
    private static let lock = NSLock()

    var drawingOutset: CGFloat { 1 }
    var isDrawnByReader: Bool { value(forAnnotationKey: PDFAnnotationKey(rawValue: "/BE")) == nil }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard isDrawnByReader else { return super.draw(with: box, in: context) }
        if CrispDrawing.isScreenPicture(context, of: self) { return }
        drawContent(in: context)
    }

    func drawContent(in context: CGContext) {
        let width = border.map { max(0, $0.lineWidth) } ?? 1
        let rect = bounds.insetBy(dx: min(width, bounds.width) / 2, dy: min(width, bounds.height) / 2)
        context.saveGState()
        context.setAlpha(opacity ?? 1)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        if let fill = interiorColor?.usingColorSpace(.sRGB), fill.alphaComponent > 0.01 {
            context.setFillColor(fill.cgColor)
            context.fill(rect)
        }
        if width > 0 {
            context.setStrokeColor((color.usingColorSpace(.sRGB) ?? color).cgColor)
            context.setLineWidth(width)
            if border?.style == .dashed, let pattern = border?.dashPattern as? [NSNumber], !pattern.isEmpty {
                context.setLineDash(phase: 0, lengths: pattern.map { CGFloat($0.doubleValue) })
            }
            context.stroke(rect)
        }
        context.endTransparencyLayer()
        context.restoreGState()
    }
}

/// The eight handles of a selected rectangle: its corners and the middles of its sides.
nonisolated struct RectangleHandle: Equatable {
    /// Kinds of annotations with handles to size them by.
    static let types: Set<String> = ["Square"]

    /// Which sides it moves: -1 the left (bottom), 1 the right (top), 0 neither.
    var x: Int
    var y: Int

    static let all: [RectangleHandle] = [(-1, -1), (0, -1), (1, -1), (1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0)].map { RectangleHandle(x: $0.0, y: $0.1) }

    func point(of rect: CGRect) -> CGPoint {
        CGPoint(x: x < 0 ? rect.minX : x > 0 ? rect.maxX : rect.midX, y: y < 0 ? rect.minY : y > 0 ? rect.maxY : rect.midY)
    }

    static func points(of rect: CGRect) -> [CGPoint] { all.map { $0.point(of: rect) } }

    /// The handle within `reach` of a point; a corner before a side.
    static func at(_ point: CGPoint, of rect: CGRect, reach: CGFloat) -> RectangleHandle? {
        all.map { ($0, hypot($0.point(of: rect).x - point.x, $0.point(of: rect).y - point.y)) }
            .filter { $0.1 <= reach }
            .min { ($0.1, $0.0.x == 0 || $0.0.y == 0 ? 1 : 0) < ($1.1, $1.0.x == 0 || $1.0.y == 0 ? 1 : 0) }?.0
    }

    /// `rect` with this handle moved by `dx`, `dy`, kept at least `least` wide and high and inside `box`.
    func resize(_ rect: CGRect, dx: CGFloat, dy: CGFloat, least: CGFloat, inside box: CGRect) -> CGRect {
        var minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
        if x < 0 { minX = min(max(minX + dx, min(box.minX, rect.minX)), maxX - least) }
        if x > 0 { maxX = max(min(maxX + dx, max(box.maxX, rect.maxX)), minX + least) }
        if y < 0 { minY = min(max(minY + dy, min(box.minY, rect.minY)), maxY - least) }
        if y > 0 { maxY = max(min(maxY + dy, max(box.maxY, rect.maxY)), minY + least) }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}
