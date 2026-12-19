import AppKit
import FolioAgent
import FolioChat
import PDFKit

/// Cuts a figure out of a paper's PDF for a figure tour (CHAT-20): the part of the page the figure takes (found by
/// `ChatFigureFinder` from the words printed in it and its caption), as an image, with where each part's labels are. Off
/// the main thread: it opens its own copy of the PDF.
nonisolated enum ChatFigure {
    /// The answer for the transcript's `setFigure`: `src` (a JPEG data URL), `width`, `height`, `labels`, `page` (the one
    /// it was found on) and `crop` (the part of the page shown, in points: boxes adjusted by hand are kept with it); or
    /// `error`. `anchors`: for each part, the words printed in the figure that stand for it (one label or several).
    static func cut(pdf url: URL, page number: Int, figure: String?, anchors: [[String]]) -> JSONValue {
        guard let document = PDFDocument(url: url) else { return ["error": .string(String(localized: "打不开这篇论文的 PDF"))] }
        guard let found = ChatFigureFinder.find(in: document, page: number, figure: figure, anchors: anchors) else {
            return ["error": .string(String(localized: "PDF 没有第 \(number) 页"))]
        }
        let region = found.region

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
        // The page draws as it is shown (turned, if it is), with its box's corner at the origin.
        cg.translateBy(x: -region.minX, y: -region.minY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        found.page.draw(with: .cropBox, to: cg)
        NSGraphicsContext.restoreGraphicsState()
        guard let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.88]) else {
            return ["error": .string(String(localized: "没能取出这张图"))]
        }
        // Where each part's labels are in the picture (from its top left); the transcript finds the box around them.
        let labels: [JSONValue] = found.parts.map { rect in
            guard let rect else { return .null }
            return ["x": .number(Double((rect.minX - region.minX) / region.width)), "y": .number(Double(1 - (rect.maxY - region.minY) / region.height)),
                    "w": .number(Double(rect.width / region.width)), "h": .number(Double(rect.height / region.height))]
        }
        return ["src": .string("data:image/jpeg;base64," + data.base64EncodedString()), "width": .number(Double(width)),
                "height": .number(Double(height)), "labels": .array(labels), "page": .from(found.number),
                // From the page's top left, as the picture's own fractions are.
                "crop": .array([region.minX, found.size.height - region.maxY, region.width, region.height].map { .number(Double($0)) })]
    }
}
