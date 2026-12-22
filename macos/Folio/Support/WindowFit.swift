import AppKit
import SwiftUI

/// Windows and sheets stay within the screen: what is below its edge cannot be clicked, and a sheet has no title bar to
/// drag it back by.
enum WindowFit {
    /// The gap left between a sheet and the screen's edge.
    nonisolated static let margin: CGFloat = 12
    /// A sheet is no taller than this, however long its form: the form scrolls.
    nonisolated static let tallestSheet: CGFloat = 720

    /// `size` as far as the screen has room for it.
    nonisolated static func size(_ size: NSSize, in visible: NSRect) -> NSSize {
        NSSize(width: min(size.width, visible.width), height: min(size.height, visible.height))
    }

    /// `frame` on the screen: no larger than it, and all of it to be seen.
    nonisolated static func frame(_ frame: NSRect, in visible: NSRect) -> NSRect {
        let size = size(frame.size, in: visible)
        // From the top: a window made lower keeps its title bar where it was.
        let x = min(max(frame.minX, visible.minX), visible.maxX - size.width)
        let y = min(max(frame.maxY - size.height, visible.minY), visible.maxY - size.height)
        return NSRect(origin: NSPoint(x: x, y: y), size: size)
    }

    /// How tall a sheet that hangs in a window may be, with `top` its upper edge.
    nonisolated static func sheetHeight(top: CGFloat, in visible: NSRect) -> CGFloat {
        // In a window low on the screen the sheet is not squeezed: the window goes up (`lift`).
        min(tallestSheet, max(top - visible.minY - margin, min(480, visible.height - 100)))
    }

    /// How far a window goes up for its sheet to end above the screen's lower edge.
    nonisolated static func lift(window: NSRect, sheet: NSRect, in visible: NSRect) -> CGFloat {
        min(max(0, visible.minY + margin - sheet.minY), max(0, visible.maxY - window.maxY))
    }
}

@MainActor
extension WindowFit {
    static func size(_ wanted: NSSize) -> NSSize { size(wanted, in: visible(of: nil)) }

    /// How tall a sheet over `window` may be.
    static func sheetHeight(over window: NSWindow?) -> CGFloat {
        guard let window else { return tallestSheet }
        return sheetHeight(top: window.convertToScreen(window.contentLayoutRect).maxY, in: visible(of: window))
    }

    static func visible(of window: NSWindow?) -> NSRect {
        (window?.screen ?? .main ?? .screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 720)
    }

    /// Every sheet, whoever shows it: when it opens, and when it grows.
    static func watchSheets() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.willBeginSheetNotification, object: nil, queue: .main) { note in
            nonisolated(unsafe) let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let window else { return }
                // Its size is known once it is there, its place when it has come to rest.
                for delay in [0, 0.35] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { if let sheet = window.attachedSheet { keepOnScreen(sheet) } }
                }
            }
        }
        center.addObserver(forName: NSWindow.didResizeNotification, object: nil, queue: .main) { note in
            nonisolated(unsafe) let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                if let window, window.sheetParent != nil { keepOnScreen(window) }
            }
        }
    }

    private static func keepOnScreen(_ sheet: NSWindow) {
        guard let window = base(of: sheet), !window.styleMask.contains(.fullScreen) else { return }
        let up = lift(window: window.frame, sheet: sheet.frame, in: visible(of: window))
        if up > 0 { window.setFrameOrigin(NSPoint(x: window.frame.minX, y: window.frame.minY + up)) }
    }

    /// The window under a sheet (and under the sheet that one is on).
    static func base(of sheet: NSWindow) -> NSWindow? {
        var window = sheet
        while let parent = window.sheetParent { window = parent }
        return window === sheet ? nil : window
    }
}

extension NSWindow {
    /// A frame kept from another day may be for a larger screen, or one that is gone.
    func keepOnScreen() {
        guard !styleMask.contains(.fullScreen) else { return }
        let fitted = WindowFit.frame(frame, in: WindowFit.visible(of: self))
        if fitted != frame { setFrame(fitted, display: false) }
    }
}

/// The ground of a sheet: dragged, the window goes along with it, title bar or not.
struct SheetGround: NSViewRepresentable {
    func makeNSView(context: Context) -> SheetGroundView { SheetGroundView() }
    func updateNSView(_ view: SheetGroundView, context: Context) {}
}

final class SheetGroundView: NSView {
    /// Where the pointer is. (The self test has one of its own.)
    static var pointer: () -> NSPoint = { NSEvent.mouseLocation }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let sheet = window, let moved = WindowFit.base(of: sheet), !moved.styleMask.contains(.fullScreen) else { return super.mouseDown(with: event) }
        sheet.makeFirstResponder(nil)
        let start = Self.pointer(), origin = moved.frame.origin
        while let next = sheet.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
            let now = Self.pointer()
            let visible = (NSScreen.screens.first { $0.frame.contains(now) } ?? moved.screen)?.visibleFrame ?? moved.frame
            // The window's own title bar stays under the menu bar.
            moved.setFrameOrigin(NSPoint(x: origin.x + now.x - start.x, y: min(origin.y + now.y - start.y, visible.maxY - moved.frame.height)))
        }
    }
}
