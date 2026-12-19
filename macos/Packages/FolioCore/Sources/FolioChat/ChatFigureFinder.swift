import CoreGraphics
import Foundation
import PDFKit

/// Finds a figure in a paper's PDF for a figure tour (CHAT-20): the page it is on, the part of the page it takes and
/// where its parts' labels are (`ChatFigureLayout` has the rules). Off the main thread, with a document of its own.
public enum ChatFigureFinder {
    public struct Found {
        public var page: PDFPage
        /// 1-based: the page asked for, or the one that has the figure when the agent was wrong about it.
        public var number: Int
        /// The page as it is shown (turned, if it is), in points.
        public var size: CGSize
        /// The part of it to show, from its bottom left.
        public var region: CGRect
        /// Each part's labels together, or nil when none was found.
        public var parts: [CGRect?]
    }

    /// `anchors`: for each part, the words printed in the figure that stand for it. Nil: the PDF has no such page.
    public static func find(in document: PDFDocument, page number: Int, figure: String?, anchors: [[String]]) -> Found? {
        guard number >= 1, number <= document.pageCount, let asked = document.page(at: number - 1) else { return nil }
        let number = figure.flatMap { actualPage(of: $0, anchors: anchors, in: document, asked: number) } ?? number
        let page = document.page(at: number - 1) ?? asked
        let reader = PageReader(page)
        let flat = anchors.enumerated().flatMap { part, words in words.map { (part, $0) } }
        let captions = figure.map { ChatFigureLayout.captions(of: $0, in: reader.text) } ?? []
        let result = ChatFigureLayout.locate(
            labels: flat.map { reader.places(of: $0.1) },
            captions: captions.compactMap { caption in reader.rect(caption.line).map { ChatFigureLayout.Caption($0, score: reader.continuesParagraph(caption.line) ? 0 : caption.score) } }
                .filter { $0.score > 0 },
            page: reader.size, ink: reader.ink(), text: reader.text(in:))
        var parts = [CGRect?](repeating: nil, count: anchors.count)
        for (index, (part, _)) in flat.enumerated() {
            guard let label = result.labels[index] else { continue }
            parts[part] = parts[part].map { $0.union(label) } ?? label
        }
        return Found(page: page, number: number, size: reader.size, region: result.region, parts: parts)
    }

    /// Agents now and then give the page number printed on the paper, or a page that only mentions the figure: when the
    /// page has neither the caption nor half of the labels, the nearest one that has the caption and the most of them.
    private static func actualPage(of figure: String, anchors: [[String]], in document: PDFDocument, asked: Int) -> Int? {
        let words = anchors.filter { !$0.isEmpty }
        func look(_ number: Int) -> (caption: Int, labels: Int) {
            let text = document.page(at: number - 1)?.string ?? "", string = text as NSString
            let caption = ChatFigureLayout.captions(of: figure, in: text).map(\.score).max() ?? 0
            guard caption > 0 || number == asked else { return (0, 0) }
            return (caption, words.count { $0.contains { CitationLocator.ranges(of: $0, in: text).contains { !string.isInsideWord($0) } } })
        }
        let here = look(asked)
        guard here.caption < 2, here.labels * 2 < max(words.count, 1) else { return nil }
        var best: (page: Int, labels: Int)?
        for other in (1...document.pageCount).sorted(by: { abs($0 - asked) < abs($1 - asked) }) where other != asked {
            let there = look(other)
            if there.caption > here.caption, there.labels > max(here.labels, best?.labels ?? 0) { best = (other, there.labels) }
        }
        return best?.page
    }
}

private extension NSString {
    /// "Add" in "additional".
    func isInsideWord(_ range: NSRange) -> Bool {
        func isLatin(_ index: Int) -> Bool {
            guard index >= 0, index < length, let scalar = Unicode.Scalar(character(at: index)) else { return false }
            return scalar.properties.isAlphabetic && scalar.value < 0x250
        }
        return (isLatin(range.location - 1) && isLatin(range.location)) || (isLatin(NSMaxRange(range) - 1) && isLatin(NSMaxRange(range)))
    }
}

/// A page's text and ink, in points of the page as it is shown (a page may be turned a quarter).
private final class PageReader {
    let page: PDFPage
    let text: String
    let size: CGSize
    private let string: NSString
    private let toShown: CGAffineTransform

    init(_ page: PDFPage) {
        self.page = page
        text = page.string ?? ""
        string = text as NSString
        let box = page.bounds(for: .cropBox)
        toShown = page.transform(for: .cropBox)
        size = box.applying(toShown).size
    }

    func rect(_ range: NSRange) -> CGRect? {
        guard range.length > 0, let bounds = page.selection(for: range)?.bounds(for: page), !bounds.isEmpty else { return nil }
        return bounds.applying(toShown)
    }

    func text(in rect: CGRect) -> String { page.selection(for: rect.applying(toShown.inverted()))?.string ?? "" }

    func places(of words: String) -> [ChatFigureLayout.Place] {
        // (Words as short as a letter are all over a page.)
        CitationLocator.ranges(of: words, in: text).prefix(80).compactMap { range in
            rect(range).map { ChatFigureLayout.Place($0, isDoubtful: string.isInsideWord(range) || isInBodyText(range)) }
        }
    }

    /// A few words of a line that reads as a paragraph's, or of the line after one (a paragraph's last is short).
    private func isInBodyText(_ range: NSRange) -> Bool {
        let line = string.lineRange(for: range)
        guard let shown = rect(line) else { return false }
        let content = string.substring(with: line)
        if range.length * 10 < content.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count * 6, ChatFigureLayout.readsAsParagraph(content, in: shown) { return true }
        return continuesParagraph(line)
    }

    /// Whether the line right above (no more than a line's spacing away) is a paragraph's.
    func continuesParagraph(_ line: NSRange) -> Bool {
        guard line.location > 0, let shown = rect(line) else { return false }
        let before = string.lineRange(for: NSRange(location: line.location - 1, length: 0))
        guard let above = rect(before), above.minY >= shown.midY, above.minY - shown.maxY < shown.height * 0.6, above.minX < shown.maxX, above.maxX > shown.minX else { return false }
        return ChatFigureLayout.readsAsParagraph(string.substring(with: before), in: above)
    }

    func ink() -> ChatFigureLayout.Ink {
        let scale = ChatFigureLayout.Ink.scale(for: size)
        let width = max(1, Int((size.width * scale).rounded())), height = max(1, Int((size.height * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            return ChatFigureLayout.Ink(width: 1, height: 1, mark: [false])
        }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        // Drawn as it is shown: turned, its box's corner at the origin.
        page.draw(with: .cropBox, to: context)
        guard let data = context.data else { return ChatFigureLayout.Ink(width: 1, height: 1, mark: [false]) }
        let bytes = data.bindMemory(to: UInt8.self, capacity: width * height)
        return ChatFigureLayout.Ink(width: width, height: height, mark: (0..<(width * height)).map { bytes[$0] < 235 })
    }
}
