import PDFKit

/// Pages that know their selected annotation, which the page's overlay outlines (`AnnotationOverlayView`). PDFKit
/// creates them through `PDFDocumentDelegate.classForPage()` (the reader window controller).
///
/// The class must not override `draw(with:to:)`: a page class that draws for itself is drawn into the file when the
/// document is saved, page by page, instead of its page being copied — eleven seconds for a 400-page book, on the main
/// thread, after every annotation (issue #27); and an outline drawn there went into the file with the page.
/// PDFKit may touch pages off the main thread, so the class opts out of the app's MainActor default.
nonisolated final class ReaderPage: PDFPage {
    nonisolated(unsafe) weak var selectedAnnotation: PDFAnnotation?
}
