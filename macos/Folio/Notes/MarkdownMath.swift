import AppKit
import SwiftMath

extension NSAttributedString.Key {
    /// On the first character of a formula that is drawn typeset: a `MarkdownMathRun`.
    static let mdMath = NSAttributedString.Key("FolioMarkdownMath")
}

/// A typeset formula of a note: its picture (black on clear; drawn in the text's colour) and whether it stands on a
/// line of its own.
final class MarkdownMathRun: NSObject {
    let image: NSImage
    let display: Bool

    init(image: NSImage, display: Bool) {
        self.image = image
        self.display = display
    }
}

/// LaTeX in notes (`$…$` in a line, `$$…$$` on a line of its own or over several), typeset natively with SwiftMath —
/// the reading chat's answers keep their formulas when they go into a note. Formulas SwiftMath cannot read stay as
/// their source.
enum MarkdownMath {
    private static let cache = NSCache<NSString, MarkdownMathRun>()

    /// The typeset formula, or nil when SwiftMath cannot read it.
    static func run(_ tex: String, display: Bool, fontSize: CGFloat) -> MarkdownMathRun? {
        let tex = tex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tex.isEmpty else { return nil }
        let key = "\(display ? "D" : "T")\(fontSize)|\(tex)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let renderer = MTMathImage(latex: tex, fontSize: fontSize, textColor: .black, labelMode: display ? .display : .text, textAlignment: .left)
        // Room for italic letters that lean out of their box at the ends (the V of "…)V").
        renderer.contentInsets = NSEdgeInsets(top: 1, left: 1, bottom: 1, right: 4)
        let (error, image) = renderer.asImage()
        guard error == nil, let image, image.size.width > 0, image.size.height > 0 else { return nil }
        let run = MarkdownMathRun(image: image, display: display)
        cache.setObject(run, forKey: key)
        return run
    }

    private static let fences = [("$$", "$$"), ("\\[", "\\]")]

    /// The formula of a line that is one: `$$…$$` or `\[…\]` (not "\[3\]", a bracket kept from being a link).
    static func formula(ofLine line: String) -> String? {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let (open, close) = fences.first(where: { text.hasPrefix($0.0) }), text.count > 4, text.hasSuffix(close) else { return nil }
        let tex = String(text.dropFirst(2).dropLast(2))
        guard !tex.contains(open), !tex.contains(close), open == "$$" || tex.contains(where: { "\\^_=+".contains($0) }) else { return nil }
        return tex
    }

    /// Formulas over several lines, outside code blocks: from a line that begins with `$$` (or `\[`) to one that ends with it.
    /// With the fence alone on its line there may be empty lines in them.
    static func blocks(in string: NSString, outside codes: [MarkdownCode]) -> [NSRange] {
        guard fences.contains(where: { string.range(of: $0.0).location != NSNotFound }) else { return [] }
        var result: [NSRange] = []
        var open: (at: Int, close: String, isAlone: Bool, next: Int)?
        var location = 0
        while location < string.length {
            let line = string.paragraphRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(line)
            let text = string.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines)
            let isCode = codes.contains { NSLocationInRange(line.location, $0.range) }
            if let start = open {
                if !isCode, text.hasSuffix(start.close) {
                    result.append(NSRange(location: start.at, length: location - start.at))
                    open = nil
                } else if isCode || (text.isEmpty && !start.isAlone) {
                    // It was none: on with the line after the one it seemed to begin on.
                    open = nil
                    location = start.next
                }
                if location >= string.length, let start = open { open = nil; location = start.next }
            } else if !isCode, let (fence, close) = fences.first(where: { text.hasPrefix($0.0) }), !text.dropFirst(2).contains(close), location < string.length {
                open = (line.location, close, text == fence, location)
            }
        }
        return result
    }

    /// The formula between a block's fences.
    static func source(ofBlock range: NSRange, in string: NSString) -> String {
        String(string.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines).dropFirst(2).dropLast(2)).trimmingCharacters(in: .newlines)
    }

    /// Draws `run` into `rect` in the text's colour (the picture is a mask).
    static func draw(_ run: MarkdownMathRun, in rect: CGRect) {
        let color = NSColor.labelColor
        // The glyphs first, then the colour over them only (no fill beside them that a mask would have to take away).
        let tinted = NSImage(size: rect.size, flipped: false) { bounds in
            run.image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1)
            color.setFill()
            bounds.fill(using: .sourceAtop)
            return true
        }
        let placed = CGRect(x: rect.minX.rounded(), y: rect.minY.rounded(), width: rect.width, height: rect.height)
        tinted.draw(in: placed, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}
