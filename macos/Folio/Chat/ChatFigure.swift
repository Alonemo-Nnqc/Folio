import AppKit
import FolioAgent
import FolioChat
import PDFKit

/// Cuts a figure out of a paper's PDF for a figure tour (CHAT-20): the part of the page the figure takes (found from the
/// words printed in it and its caption), as an image, with where each part's mark goes. Off the main thread: it opens
/// its own copy of the PDF.
nonisolated enum ChatFigure {
    /// The answer for the transcript's `setFigure`: `src` (a JPEG data URL), `width`, `height`, `pins`; or `error`.
    /// `anchors`: for each part, the words printed in the figure that stand for it (one label or several).
    static func cut(pdf url: URL, page number: Int, figure: String?, anchors: [[String]]) -> JSONValue {
        guard let document = PDFDocument(url: url) else { return ["error": .string(String(localized: "打不开这篇论文的 PDF"))] }
        guard number >= 1, number <= document.pageCount, let page = document.page(at: number - 1) else {
            return ["error": .string(String(localized: "PDF 没有第 \(number) 页"))]
        }
        let box = page.bounds(for: .cropBox)
        let text = page.string ?? ""
        func rect(_ range: NSRange) -> CGRect? {
            page.selection(for: range).map { $0.bounds(for: page) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        // Every label on its own, then each part as the union of its labels that were found.
        let flat = anchors.enumerated().flatMap { part, words in words.map { (part, $0) } }
        let candidates = flat.map { _, words in CitationLocator.ranges(of: words, in: text).compactMap(rect) }
        let caption = figure.flatMap { captionRect(of: $0, in: text, rect: rect) }
        let layout = ChatFigureLayout.layout(candidates: candidates, caption: caption, page: box)
        var region = layout.region
        var parts = [CGRect?](repeating: nil, count: anchors.count)
        for (index, (part, _)) in flat.enumerated() {
            guard let found = layout.anchors[index] else { continue }
            parts[part] = parts[part].map { $0.union(found) } ?? found
        }
        // The whole drawing, not just around its labels: its legend and titles at the sides, no text above it.
        let found = parts.compactMap { $0 }
        let core = found.first.map { found.dropFirst().reduce($0) { $0.union($1) } }
        if let core, let caption, let area = ChatFigureLayout.searchArea(labels: core, caption: caption, page: box),
           let ink = Self.ink(of: page, area: area, box: box) {
            region = ChatFigureLayout.fit(area: area, labels: core, caption: caption, page: box, ink: ink) { rect in
                let text = page.selection(for: rect)?.string ?? ""
                return ChatFigureLayout.readsAsParagraph(letters: text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.count, in: rect)
            }
        }

        // About 1400 pixels across at most, twice the page's own size at least for small figures.
        let scale = min(2.5, max(1, 1400 / region.width))
        let width = Int(region.width * scale), height = Int(region.height * scale)
        guard width > 0, height > 0,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return ["error": .string(String(localized: "没能取出这张图"))] }
        let cg = context.cgContext
        cg.setFillColor(NSColor.white.cgColor)
        cg.fill(CGRect(x: 0, y: 0, width: width, height: height))
        cg.scaleBy(x: scale, y: scale)
        // The page draws with its box's corner at the origin.
        cg.translateBy(x: -(region.minX - box.minX), y: -(region.minY - box.minY))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        page.draw(with: .cropBox, to: cg)
        NSGraphicsContext.restoreGraphicsState()
        guard let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.88]) else {
            return ["error": .string(String(localized: "没能取出这张图"))]
        }
        // Where each part's labels are in the picture (from its top left); the transcript finds the box around them.
        let labels: [JSONValue] = parts.map { rect in
            guard let rect else { return .null }
            return ["x": .number(Double((rect.minX - region.minX) / region.width)), "y": .number(Double(1 - (rect.maxY - region.minY) / region.height)),
                    "w": .number(Double(rect.width / region.width)), "h": .number(Double(rect.height / region.height))]
        }
        return ["src": .string("data:image/jpeg;base64," + data.base64EncodedString()), "width": .number(Double(width)),
                "height": .number(Double(height)), "labels": .array(labels)]
    }

    /// `area` of the page drawn at a pixel a point, as where there is ink (anything not nearly white).
    private static func ink(of page: PDFPage, area: CGRect, box: CGRect) -> ChatFigureLayout.Ink? {
        let width = Int(area.width.rounded(.up)), height = Int(area.height.rounded(.up))
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: -(area.minX - box.minX), y: -(area.minY - box.minY))
        page.draw(with: .cropBox, to: context)
        guard let data = context.data else { return nil }
        let bytes = data.bindMemory(to: UInt8.self, capacity: width * height)
        // The bitmap's first row is the picture's top.
        let mark = (0..<(width * height)).map { bytes[$0] < 235 }
        return ChatFigureLayout.Ink(width: width, height: height, mark: mark)
    }

    /// The caption's first words: the "Figure 2" followed by ":" or "." (not one in the text that refers to it).
    private static func captionRect(of figure: String, in text: String, rect: (NSRange) -> CGRect?) -> CGRect? {
        let string = text as NSString
        var fallback: CGRect?
        for form in ChatFigureLayout.captionForms(figure) {
            let found = string.range(of: form, options: [.caseInsensitive])
            var search = NSRange(location: 0, length: string.length)
            var range = found
            while range.location != NSNotFound {
                let after = string.substring(with: NSRange(location: NSMaxRange(range), length: min(3, string.length - NSMaxRange(range))))
                    .trimmingCharacters(in: .whitespaces)
                if after.hasPrefix(":") || after.hasPrefix(".") || after.hasPrefix("：") || after.hasPrefix("|") { return rect(range) }
                if fallback == nil { fallback = rect(range) }
                search = NSRange(location: NSMaxRange(range), length: string.length - NSMaxRange(range))
                range = string.range(of: form, options: [.caseInsensitive], range: search)
            }
        }
        return fallback
    }
}
