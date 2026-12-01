import Foundation
import ObjectiveC
import PDFKit
import Testing

/// The reader's page class and saving a document of them (issue #27).
@Suite struct ReaderPageTests {
    /// A page class that draws for itself is drawn into the file, page by page, whenever its document is saved, instead
    /// of its page being copied: eleven seconds for a 400-page book, on the main thread, after every annotation. The
    /// selection outline is the page overlay's to draw.
    @Test func readerPagesDoNotDrawForThemselves() {
        let selector = #selector(PDFPage.draw(with:to:))
        let own = class_getInstanceMethod(ReaderPage.self, selector).map(method_getImplementation)
        let inherited = class_getInstanceMethod(PDFPage.self, selector).map(method_getImplementation)
        #expect(own != nil && own == inherited)
    }

    /// Saved with an annotation selected, the file has the annotation and the pages as they were: no outline is drawn
    /// into them.
    @Test func savingWithASelectionKeepsThePages() throws {
        let source = PDFDocument()
        for index in 0..<3 {
            let page = PDFPage()
            page.setBounds(CGRect(x: 0, y: 0, width: 612, height: 792), for: .mediaBox)
            source.insert(page, at: index)
        }
        let original = try #require(source.dataRepresentation())
        final class Pages: NSObject, PDFDocumentDelegate {
            func classForPage() -> AnyClass { ReaderPage.self }
        }
        let delegate = Pages()
        // Pages are made when first asked for, so the delegate is set before any is.
        let reread = try #require(PDFDocument(data: original))
        reread.delegate = delegate
        _ = reread.page(at: 0)
        let page = try #require(reread.page(at: 1))
        let highlight = PDFAnnotation(bounds: CGRect(x: 100, y: 100, width: 200, height: 20), forType: .highlight, withProperties: nil)
        page.addAnnotation(highlight)
        (page as? ReaderPage)?.selectedAnnotation = highlight

        let url = FileManager.default.temporaryDirectory.appending(path: "folio-readerpage-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(reread.write(to: url))
        let saved = try #require(PDFDocument(url: url))
        #expect(saved.pageCount == 3)
        #expect(saved.page(at: 1)?.annotations.contains { $0.type == "Highlight" } == true)
        // A page drawn into the file gets new content; a copied one keeps its own (empty here).
        let content = saved.page(at: 1)?.pageRef?.dictionary.flatMap { dictionary -> Int? in
            var stream: CGPDFStreamRef?
            guard CGPDFDictionaryGetStream(dictionary, "Contents", &stream), let stream else { return 0 }
            var format = CGPDFDataFormat.raw
            return CGPDFStreamCopyData(stream, &format).map { CFDataGetLength($0) }
        } ?? 0
        #expect(content < 40, "page 2 has \(content) bytes of content: it was drawn into the file")
    }
}
