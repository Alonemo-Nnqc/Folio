import AppKit
import PDFKit

/// Notes, text boxes, ink and rectangles drawn by the reader itself, sharp at every zoom.
///
/// PDFKit shows these annotations as pictures of their own: each is drawn once into a bitmap at one pixel per page
/// point (`PDFPageLayerAnnotationEffect`, contents scale 1) and that bitmap is stretched with the page, while the page
/// around it is rendered for the screen and the zoom. They come out soft on a Retina screen and blurred when zoomed.
/// The reader leaves those pictures empty and draws the annotations in a layer of its own over each page
/// (`PDFPageOverlayViewProvider`), at the screen's resolution times the zoom. Thumbnails, printing, exports and the
/// preview snapshots still get the annotations' ordinary vector drawing.
nonisolated protocol CrispAnnotation: PDFAnnotation {
    /// Draws the annotation in page space (what `draw(with:in:)` draws).
    func drawContent(in context: CGContext)
    /// Room the drawing takes around the bounds (a note's shadow).
    var drawingOutset: CGFloat { get }
    /// Whether the reader draws this one (a kind of it may be left to PDFKit).
    var isDrawnByReader: Bool { get }
}

extension CrispAnnotation {
    nonisolated var isDrawnByReader: Bool { true }
}

nonisolated enum CrispDrawing {
    /// Whether the reader's views draw these annotations themselves (set once a reader shows a document).
    nonisolated(unsafe) static var isActive = false

    /// Whether PDFKit is asking for its stretched picture of the annotation for the view on screen (on any thread): at
    /// one unit per point, moved to the annotation's corner (or where the corner was a moment ago, as a stroke is cut by
    /// the eraser), into a context of no pixels of its own or a bitmap just the annotation's size. Everything else
    /// (thumbnails, printing, page snapshots) draws a whole page, or at another scale.
    static func isScreenPicture(_ context: CGContext, of annotation: PDFAnnotation) -> Bool {
        guard isActive, (annotation.page?.rotation ?? 0) == 0 else { return false }
        let t = context.ctm, origin = annotation.bounds.origin
        guard abs(t.a - 1) < 0.0001, abs(t.d - 1) < 0.0001, abs(t.b) < 0.0001, abs(t.c) < 0.0001,
              abs(t.tx + origin.x) < 4, abs(t.ty + origin.y) < 4 else { return false }
        let looksLikeIt: Bool
        if context.width == 0 {
            looksLikeIt = true
        } else {
            let clip = context.boundingBoxOfClipPath
            looksLikeIt = abs(CGFloat(context.width) - clip.width) <= 2 && abs(CGFloat(context.height) - clip.height) <= 2
                && clip.width <= annotation.bounds.width + 10 && clip.height <= annotation.bounds.height + 10
        }
        // The same geometry is what PDFKit draws the annotation's appearance into when the file is written (a PDF
        // context, no pixels), and printing may look alike: an appearance left empty there makes the annotation invisible
        // in every other reader. So the picture is skipped only when it is surely the page layer's on screen.
        return looksLikeIt && drawnByPageLayer()
    }

    /// Whether PDFKit's page layer (its annotation pictures on screen) is the one drawing now.
    private static func drawnByPageLayer() -> Bool {
        Thread.callStackSymbols.contains { $0.contains("PDFPageLayer") }
    }
}
