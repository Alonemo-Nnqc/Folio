import AppKit

/// A tab's context menu: the system's, with 在文献库中显示 for a paper's tab. AppKit has no way to add to it, but the view
/// under the pointer hands out its menu, whose items act on the tab's own window.
@MainActor
enum TabMenu {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { event in
            guard event.type == .rightMouseDown || event.modifierFlags.contains(.control) else { return event }
            nonisolated(unsafe) let click = event
            let shown = MainActor.assumeIsolated {
                guard let (menu, view) = menu(for: click) else { return false }
                NSMenu.popUpContextMenu(menu, with: click, for: view)
                return true
            }
            return shown ? nil : event
        }
    }

    /// The tab's menu under a right click; nil when it is not on a paper's or document's tab.
    static func menu(for event: NSEvent) -> (NSMenu, NSView)? {
        // In a window that has tabs, outside its content (whose views have menus of their own).
        guard let window = event.window, (window.tabGroup?.windows.count ?? 0) > 1, let content = window.contentView, let frame = content.superview,
              var view = frame.hitTest(frame.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow) as NSView?,
              !view.isDescendant(of: content) else { return nil }
        let move = #selector(NSWindow.moveTabToNewWindow(_:))
        while true {
            let candidate = view
            // A copy: the view keeps its menu, and would have the entry twice at the next click.
            if let menu = candidate.menu(for: event)?.copy() as? NSMenu, let index = menu.items.firstIndex(where: { $0.action == move }) {
                guard let controller = (menu.items[index].target as? NSWindow)?.windowController as? FolioWindowController,
                      !(controller is LibraryWindowController) else { return nil }
                let item = NSMenuItem(title: String(localized: "在文献库中显示"), action: #selector(FolioWindowController.revealInLibrary(_:)), keyEquivalent: "")
                item.target = controller
                menu.insertItem(.separator(), at: index + 1)
                menu.insertItem(item, at: index + 2)
                return (menu, candidate)
            }
            guard let parent = candidate.superview else { return nil }
            view = parent
        }
    }
}
