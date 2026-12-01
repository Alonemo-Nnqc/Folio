import AppKit

/// Item list rows selected with a flat, translucent grey like the sidebar's selection, instead of the solid accent
/// fill, which turned the row's text white and drowned the coloured tag chips. No gradient or outline: just the
/// rounded shape, a little stronger while the list has focus. Text, icons and tags keep their colours; consecutive
/// selected rows read as one shape: each row fills itself edge to edge and rounds only the corners on the outside of
/// the run (the first row's top, the last row's bottom).
final class SelectionRowView: NSTableRowView {
    private static let radius: CGFloat = 8
    private static let inset: CGFloat = 4

    // Keep text, icons and tag colours as they are on an unselected row.
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    /// `-FolioPreviewFocusedSelection YES` draws the focused look in background screenshots (PreviewHooks).
    private static let previewFocused = UserDefaults.standard.bool(forKey: "FolioPreviewFocusedSelection")

    override var isEmphasized: Bool {
        get { super.isEmphasized || Self.previewFocused }
        set { super.isEmphasized = newValue; if isSelected { needsDisplay = true } }
    }

    override var isPreviousRowSelected: Bool {
        didSet { if isSelected { needsDisplay = true } }
    }

    override var isNextRowSelected: Bool {
        didSet { if isSelected { needsDisplay = true } }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let alpha: CGFloat = isEmphasized ? (dark ? 0.16 : 0.11) : (dark ? 0.11 : 0.075)
        NSColor(white: dark ? 1 : 0, alpha: alpha).setFill()
        Self.shape(in: bounds.insetBy(dx: Self.inset, dy: 0), radius: Self.radius,
                   roundAbove: !isPreviousRowSelected, roundBelow: !isNextRowSelected, flipped: isFlipped).fill()
    }

    /// The row's part of the selection: within `rect` only (a translucent fill drawn past the row doubles where it
    /// meets the next row's), its corners rounded on the sides with no selected row beside it. The row above is the
    /// previous one; above is the low side of a flipped view (a table's rows are), the high side otherwise.
    static func shape(in rect: NSRect, radius: CGFloat, roundAbove: Bool, roundBelow: Bool, flipped: Bool) -> NSBezierPath {
        let r = min(radius, rect.height / 2, rect.width / 2)
        let roundLow = flipped ? roundAbove : roundBelow, roundHigh = flipped ? roundBelow : roundAbove
        let path = NSBezierPath()
        // Counter-clockwise from the low left corner (y up), whichever way the view is flipped: the fill is the same.
        let (minX, maxX, minY, maxY) = (rect.minX, rect.maxX, rect.minY, rect.maxY)
        let low = roundLow ? r : 0, high = roundHigh ? r : 0
        path.move(to: NSPoint(x: minX + low, y: minY))
        path.line(to: NSPoint(x: maxX - low, y: minY))
        if low > 0 { path.appendArc(withCenter: NSPoint(x: maxX - low, y: minY + low), radius: low, startAngle: 270, endAngle: 360) }
        path.line(to: NSPoint(x: maxX, y: maxY - high))
        if high > 0 { path.appendArc(withCenter: NSPoint(x: maxX - high, y: maxY - high), radius: high, startAngle: 0, endAngle: 90) }
        path.line(to: NSPoint(x: minX + high, y: maxY))
        if high > 0 { path.appendArc(withCenter: NSPoint(x: minX + high, y: maxY - high), radius: high, startAngle: 90, endAngle: 180) }
        path.line(to: NSPoint(x: minX, y: minY + low))
        if low > 0 { path.appendArc(withCenter: NSPoint(x: minX + low, y: minY + low), radius: low, startAngle: 180, endAngle: 270) }
        path.close()
        return path
    }
}
