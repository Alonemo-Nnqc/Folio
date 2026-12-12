import Foundation
import PDFKit

public enum PDFTextExtractor {
    /// All text of the document, or nil when it cannot be opened or has no text layer.
    public static func fullText(of url: URL) -> String? {
        PDFKitSerial.run {
            guard let document = PDFDocument(url: url) else { return nil }
            let text = document.string?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (text?.isEmpty ?? true) ? nil : text
        }
    }

    /// How many pages it has, or nil when it cannot be opened.
    public static func pageCount(of url: URL) -> Int? {
        PDFKitSerial.run { PDFDocument(url: url)?.pageCount }
    }

    /// The text of each page in order ("" for a page without text), or nil when the document cannot be opened.
    public static func pages(of url: URL) -> [String]? {
        PDFKitSerial.run {
            guard let document = PDFDocument(url: url) else { return nil }
            return (0..<document.pageCount).map { document.page(at: $0)?.string ?? "" }
        }
    }
}
