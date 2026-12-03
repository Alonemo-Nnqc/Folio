import CoreGraphics
import Foundation

/// Where a figure is on its page, for a figure tour (CHAT-20): from the places of the words printed in it (its parts'
/// anchors) and of its caption. PDF coordinates: the origin at the bottom left, y going up. Port: the Windows
/// transcript host (chatFigure.ts).
public enum ChatFigureLayout {
    public struct Result: Equatable, Sendable {
        /// The part of the page to show.
        public var region: CGRect
        /// Each anchor's place on the page, or nil where it was not found.
        public var anchors: [CGRect?]
    }

    /// `candidates`: for each part, every place its anchor's words are on the page (labels may appear in the text too).
    /// `caption`: the caption's first line, when found. `page`: the page's box.
    public static func layout(candidates: [[CGRect]], caption: CGRect?, page: CGRect) -> Result {
        // Each label where the figure is: near the caption, or near the other labels when there is no caption.
        var chosen: [CGRect?] = candidates.map { $0.count == 1 ? $0[0] : nil }
        let settled = chosen.compactMap { $0 }
        let center: CGPoint? = caption.map { CGPoint(x: $0.midX, y: $0.maxY + page.height * 0.15) }
            ?? (settled.isEmpty ? nil : CGPoint(x: settled.map(\.midX).reduce(0, +) / CGFloat(settled.count),
                                                y: settled.map(\.midY).reduce(0, +) / CGFloat(settled.count)))
        for (index, places) in candidates.enumerated() where places.count > 1 {
            chosen[index] = center.map { c in places.min { hypot($0.midX - c.x, $0.midY - c.y) < hypot($1.midX - c.x, $1.midY - c.y) } ?? places[0] } ?? places[0]
        }
        // A label far from the others (the same words in the body text) is not the figure's.
        if let caption {
            for index in chosen.indices {
                if let rect = chosen[index], rect.maxY < caption.minY - 4 || rect.minY > caption.maxY + page.height * 0.6 { chosen[index] = nil }
            }
        }
        let found = chosen.compactMap { $0 }
        var region: CGRect
        if let first = found.first {
            region = found.dropFirst().reduce(first) { $0.union($1) }
            region = region.insetBy(dx: -page.width * 0.06, dy: -page.height * 0.045)
            if let caption, caption.maxY <= region.minY + page.height * 0.05, region.minY - caption.maxY < page.height * 0.3 {
                // Down to the caption, and as wide as it (a figure is usually as wide as its caption).
                region = CGRect(x: min(region.minX, caption.minX - 6), y: caption.maxY + 2,
                                width: max(region.maxX, caption.maxX + 6) - min(region.minX, caption.minX - 6), height: region.maxY - caption.maxY - 2)
            }
        } else if let caption {
            // No label found (a picture without text): the space above the caption.
            let wide = caption.width > page.width * 0.45
            let x = wide ? page.minX + page.width * 0.06 : caption.minX - 6
            let width = wide ? page.width * 0.88 : min(page.width * 0.48, page.maxX - x)
            region = CGRect(x: x, y: caption.maxY + 2, width: width, height: page.height * 0.38)
        } else {
            region = page
        }
        region = region.intersection(page)
        if region.isNull || region.width < 20 || region.height < 20 { region = page }
        return Result(region: region, anchors: chosen.map { rect in rect.flatMap { region.intersects($0) ? $0 : nil } })
    }

    /// Where an anchor's mark goes in the image of `region` (fractions, from the top left): just before the label, so
    /// that its words stay readable.
    public static func pin(_ anchor: CGRect, in region: CGRect) -> CGPoint {
        // The label's shorter side is its text size (vertical labels are tall and narrow).
        let x = max(anchor.minX - max(min(anchor.width, anchor.height), 7) * 0.9, region.minX + 4)
        return CGPoint(x: (x - region.minX) / region.width, y: 1 - (anchor.midY - region.minY) / region.height)
    }

    /// The words a caption starts with ("Figure 2", "Fig. 2") in the forms papers write them.
    public static func captionForms(_ figure: String) -> [String] {
        guard let number = figure.range(of: #"\d+[a-z]?"#, options: .regularExpression).map({ String(figure[$0]) }) else { return [figure] }
        return ["Figure \(number)", "Fig. \(number)", "Fig \(number)", "图 \(number)", "Figure\(number)"]
    }
}
