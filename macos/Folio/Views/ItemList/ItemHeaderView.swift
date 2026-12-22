import AppKit

/// The item list's column headers: titles and the sort arrow, with a short rule between two columns and none at the
/// list's edges (before the first column, after the last), so the header reads as one strip across the list.
final class ItemHeaderView: NSTableHeaderView {
    /// The columns' edges that can be dragged.
    var dividers: () -> [(column: Int, x: CGFloat)] = { [] }
    /// An edge dragged: its column, how far from where the drag began, and whether it ended.
    var onResize: (Int, CGFloat, Bool) -> Void = { _, _, _ in }
    /// An edge double-clicked.
    var onFit: (Int) -> Void = { _ in }

    /// Where a press takes an edge.
    var dividerStrips: [NSRect] {
        dividers().map { NSRect(x: $0.x - EdgePointer.reach, y: bounds.minY, width: EdgePointer.reach * 2 + 1, height: bounds.height) }
    }

    override func mouseDown(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        guard let edge = dividers().min(by: { abs($0.x - x) < abs($1.x - x) }), abs(edge.x - x) <= EdgePointer.reach + 1 else {
            return super.mouseDown(with: event)
        }
        guard event.clickCount < 2 else { return onFit(edge.column) }
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            EdgePointer.cursor.set()
            onResize(edge.column, next.locationInWindow.x - event.locationInWindow.x, next.type == .leftMouseUp)
            if next.type == .leftMouseUp { return }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        // While a column is dragged to a new place, AppKit draws the moving column itself.
        guard let table = tableView, draggedColumn < 0 else { return super.draw(dirtyRect) }
        let sort = table.sortDescriptors.first
        for (index, column) in table.tableColumns.enumerated() where !column.isHidden {
            let rect = headerRect(ofColumn: index)
            guard rect.intersects(dirtyRect), let cell = column.headerCell as? ItemHeaderCell else { continue }
            cell.sortAscending = sort?.key == column.identifier.rawValue ? sort?.ascending : nil
            cell.isPressed = index == resizedColumn ? false : cell.isHighlighted
            cell.draw(withFrame: rect, in: self)
        }
        // The rule under the headers, across the whole list.
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.minX, y: isFlipped ? bounds.maxY - 1 : bounds.minY, width: bounds.width, height: 1).fill()
    }
}

final class ItemHeaderCell: NSTableHeaderCell {
    /// The last visible column: no rule after it.
    var isLast = false
    var sortAscending: Bool?
    var isPressed = false

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        var title = cellFrame.insetBy(dx: 0, dy: 0)
        if let ascending = sortAscending {
            drawSortIndicator(withFrame: cellFrame, in: controlView, ascending: ascending, priority: 0)
            title.size.width -= 16
        }
        // The title, set once as a Core Text line and drawn at the optical centre (AppKit's header cell lays its
        // text out again, font lookup and all, at every redraw).
        let font = self.font ?? .systemFont(ofSize: NSFont.smallSystemFontSize)
        let color = textColor ?? .headerTextColor
        let textArea = title.insetBy(dx: 5, dy: 0)
        controlView.effectiveAppearance.performAsCurrentDrawingAppearance {
            CapsuleLabel.drawText(stringValue, in: NSRect(x: textArea.minX, y: title.minY, width: textArea.width, height: title.height),
                                  color: color, font: font, flipped: controlView.isFlipped, scale: controlView.window?.backingScaleFactor ?? 2,
                                  centered: false)
        }
        guard !isLast else { return }
        NSColor.separatorColor.setFill()
        let inset = round(cellFrame.height * 0.25)
        NSRect(x: cellFrame.maxX - 1, y: cellFrame.minY + inset, width: 1, height: cellFrame.height - inset * 2).fill()
    }
}
