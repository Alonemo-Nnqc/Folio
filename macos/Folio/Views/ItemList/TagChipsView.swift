import AppKit
import FolioCore

/// Draws the tags of a list row as Finder does: a dot in the tag's colour, then its name in grey. Each name is capped at
/// ~6 CJK characters and truncated with "…"; tags that do not fit collapse into "+N" (TAG-05).
final class TagChipsView: NSView {
    static let maxChipWidth: CGFloat = 90
    private static let font = NSFont.systemFont(ofSize: 12)
    private static let spacing: CGFloat = 10
    private static let dot: CGFloat = 8
    private static let dotGap: CGFloat = 5

    var tags: [Tag] = [] {
        didSet {
            needsDisplay = true
            toolTip = tags.isEmpty ? nil : tags.map(\.name).joined(separator: String(localized: "、"))
            setAccessibilityValue(tags.map(\.name).joined(separator: ","))
        }
    }

    override var isFlipped: Bool { true }

    // Redrawn when its content changes, or when a new width cuts it differently, not at every resize: a pane sliding
    // beside the list resizes every cell of the list at every frame.
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layerContentsPlacement = .topLeft
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    override func setFrameSize(_ newSize: NSSize) {
        let old = frame.size
        super.setFrameSize(newSize)
        let natural = naturalWidth
        if newSize.height != old.height || !(old.width >= natural && newSize.width >= natural) { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let scale = window?.backingScaleFactor ?? 2
        let snap = { (value: CGFloat) in (value * scale).rounded() / scale }
        var x: CGFloat = 2
        let limit = bounds.width - 2
        for (index, tag) in tags.enumerated() {
            var width = Self.chipWidth(tag.name)
            let remaining = tags.count - index - 1
            let reserve: CGFloat = remaining > 0 ? Self.countWidth(remaining) + Self.spacing : 0
            if x + width + reserve > limit {
                guard index == 0 else {
                    drawCount("+\(tags.count - index)", x: x, scale: scale)
                    return
                }
                // Always show the first tag, truncated to the space left.
                width = max(limit - x - reserve, Self.dot + Self.dotGap + 16)
            }
            let dot = NSRect(x: snap(x), y: snap((bounds.height - Self.dot) / 2), width: Self.dot, height: Self.dot)
            NSColor(hex: tag.colorHex).setFill()
            NSBezierPath(ovalIn: dot).fill()
            let text = NSRect(x: x + Self.dot + Self.dotGap, y: 0, width: width - Self.dot - Self.dotGap, height: bounds.height)
            CapsuleLabel.drawText(tag.name, in: text, color: .secondaryLabelColor, font: Self.font, flipped: true, scale: scale, centered: false)
            x += width + Self.spacing
        }
    }

    /// The width that shows every tag.
    private var naturalWidth: CGFloat {
        tags.reduce(4) { $0 + Self.chipWidth($1.name) + Self.spacing }
    }

    static func chipWidth(_ name: String) -> CGFloat {
        min(dot + dotGap + CapsuleLabel.textWidth(name, font: font), maxChipWidth)
    }

    private static func countWidth(_ count: Int) -> CGFloat {
        CapsuleLabel.textWidth("+\(count)", font: font)
    }

    /// "+N": the tags that did not fit.
    private func drawCount(_ text: String, x: CGFloat, scale: CGFloat) {
        let rect = NSRect(x: x, y: 0, width: Self.countWidth(Int(text.dropFirst()) ?? 0), height: bounds.height)
        CapsuleLabel.drawText(text, in: rect, color: .tertiaryLabelColor, font: Self.font, flipped: true, scale: scale, centered: false)
    }
}
