#if DEBUG
import AppKit
import FolioCore

/// `-FolioReaderPanelSelfTest <log>`, in a demo library with four papers: the right panel beside the pages, with several
/// papers open. Each reader's toolbar is its own business, the panel's button stays at the window's edge, and a paper
/// opens with the panel closed. (`-FolioLayoutTesting YES` keeps the layout as the app does; in a copy of the
/// app with its own bundle ID, so that the user's is left alone.)
enum ReaderPanelSelfTest {
    static func run(model: AppModel, log: String) {
        Task { @MainActor in
            var lines: [String] = []
            @MainActor func check(_ ok: Bool, _ what: String) { lines.append((ok ? "ok   " : "FAIL ") + what) }
            func pause(_ seconds: Double = 0.8) async { try? await Task.sleep(for: .seconds(seconds)) }
            defer { try? lines.joined(separator: "\n").write(toFile: log, atomically: true, encoding: .utf8) }
            await pause(1)
            let files = model.rows.compactMap { model.snapshot.items[$0] }.filter { $0.kind == .regular }
                .compactMap { model.defaultFile(of: $0.id) }.filter(\.isPDF).prefix(4).map(\.id)
            guard files.count == 4 else { return check(false, "a demo library with four papers") }

            @MainActor func open(_ id: String) async -> ReaderWindowController? {
                model.open(fileId: id, mode: .reader)
                await pause(1.2)
                return model.readers.reader(for: id)
            }
            @MainActor func ids(_ reader: ReaderWindowController) -> [String] {
                (reader.window?.toolbar?.items ?? []).filter { !isHidden($0) }.map { $0.itemIdentifier.rawValue }
            }
            @MainActor func isHidden(_ item: NSToolbarItem) -> Bool { if #available(macOS 15, *) { item.isHidden } else { false } }
            @MainActor func shown(_ reader: ReaderWindowController) -> Set<String> {
                Set((reader.window?.toolbar?.visibleItems ?? []).filter { !isHidden($0) }.map { $0.itemIdentifier.rawValue })
            }
            /// How far the panel's button is from the window's right edge.
            @MainActor func gap(_ reader: ReaderWindowController) -> CGFloat? {
                guard let window = reader.window, let frame = window.contentView?.superview else { return nil }
                func find(_ view: NSView) -> NSView? {
                    if String(describing: type(of: view)).contains("ToolbarItemViewer"), view.responds(to: Selector(("item"))),
                       (view.value(forKey: "item") as? NSToolbarItem)?.itemIdentifier == .toggleInspector { return view }
                    for child in view.subviews { if let found = find(child) { return found } }
                    return nil
                }
                return find(frame).map { frame.bounds.maxX - $0.convert($0.bounds, to: frame).maxX }
            }
            @MainActor func state(_ reader: ReaderWindowController) -> String {
                "\(reader.panelIsOpen ? "open" : "closed") gap \(gap(reader).map { "\(Int($0))" } ?? "none") \(ids(reader).joined(separator: ",")) | overflow \(Set(ids(reader)).subtracting(shown(reader)).subtracting(["NSToolbarFlexibleSpaceItem", "NSToolbarSpaceItem"]).sorted())"
            }

            // The library's own panel open and narrow: that is the library's.
            let library = AppDelegate.shared.libraryWindowController!, list = library.splitViewController
            let floating = UserDefaults.standard.bool(forKey: "FolioPanelFloating")
            model.settings.inspectorFloating = floating
            await pause(0.3)
            lines.append("     the library's panel at launch: \(list.isInspectorOpen ? "open" : "closed"), \(Int(list.inspector.view.frame.width)) wide")
            list.setInspectorOpen(true)
            await pause()
            if !floating { list.panes.place(list.panes.bounds.width - 270, ofDividerAt: list.splitViewItems.count - 2) }
            await pause(0.3)
            let listWidth = list.inspector.view.frame.width
            check(list.isInspectorOpen, "the library's panel is open, \(Int(listWidth)) wide")
            if floating { return await runFloating(model: model, files: Array(files), library: library, open: open, check: check) }

            guard let first = await open(files[0]) else { return check(false, "a paper opens") }
            check(!first.panelIsOpen, "a paper opens without the panel: \(state(first))")
            guard let second = await open(files[1]) else { return check(false, "a second paper opens") }
            check(!second.panelIsOpen, "so does a second one: \(state(second))")
            let before = ids(first)

            // What changes in the toolbars while the panel opens and closes.
            var changes = 0
            let observers = [NSToolbar.willAddItemNotification, NSToolbar.didRemoveItemNotification].map {
                NotificationCenter.default.addObserver(forName: $0, object: nil, queue: nil) { _ in MainActor.assumeIsolated { changes += 1 } }
            }
            second.setPanelOpen(true)
            await pause()
            check(second.panelIsOpen, "the second one's panel opens: \(state(second))")
            check(changes == 0, "without items put in or taken out of any toolbar (\(changes))")
            check(ids(first) == before && !first.panelIsOpen, "and the first one is as it was: \(state(first))")
            changes = 0
            second.setPanelOpen(false)
            await pause()
            check(!second.panelIsOpen && changes == 0, "it closes the same way (\(changes)): \(state(second))")
            observers.forEach(NotificationCenter.default.removeObserver)

            second.setPanelOpen(true)
            await pause()
            for tab in ["notes", "chat"] {
                model.settings.readerRightTab = tab
                for width in [480, 340, 300, 260] as [CGFloat] {
                    second.setPanelWidthForTest(width)
                    await pause(0.5)
                    let visible = shown(second)
                    check((gap(second) ?? 999) < 30 && visible.contains(NSToolbarItem.Identifier.toggleInspector.rawValue)
                          && visible.contains(NSToolbarItem.Identifier.readerInspectorStyle.rawValue)
                          && visible.contains(NSToolbarItem.Identifier.readerPaneTabs.rawValue), "\(tab), \(Int(width)) wide: \(state(second))")
                }
            }
            // The other way: another paper's, then back.
            first.window?.makeKeyAndOrderFront(nil)
            await pause()
            check(!first.panelIsOpen && (gap(first) ?? 999) < 30, "back at the first: \(state(first))")
            second.window?.makeKeyAndOrderFront(nil)
            await pause()
            check(second.panelIsOpen && (gap(second) ?? 999) < 30, "and at the second: \(state(second))")

            // What is read stays where it is while the panel comes and goes, in the middle of a page and beside a second PDF.
            @MainActor func holds(_ what: String) async {
                let before = second.readingPlaceForTest
                for open in [false, true, false, true] {
                    second.setPanelOpen(open)
                    await pause(0.7)
                }
                let after = second.readingPlaceForTest
                check(zip(before, after).allSatisfy { $0.page == $1.page && abs($0.y - $1.y) < 3 } && !before.isEmpty, "\(what): the place read stays: \(before) → \(after)")
            }
            second.show(pageIndex: 3)
            second.scrollForTest(260)
            await pause()
            await holds("mid-page")
            second.showParallelForTest(second.fileURLForTest)
            await pause(1)
            check(second.readingPlaceForTest.count == 2, "two PDFs are side by side")
            await holds("side by side")
            second.closeParallelForTest()
            await pause()

            // Both open and narrow, what the panel shows changed from the other tab.
            first.window?.makeKeyAndOrderFront(nil)
            await pause()
            first.setPanelOpen(true)
            await pause()
            first.setPanelWidthForTest(260)
            for tab in ["notes", "chat"] {
                second.window?.makeKeyAndOrderFront(nil)
                await pause(0.5)
                model.settings.readerRightTab = tab
                await pause(0.5)
                first.window?.makeKeyAndOrderFront(nil)
                await pause()
                let wanted: NSToolbarItem.Identifier = tab == "chat" ? .readerChatActions : .readerNotesDocument
                check(first.panelIsOpen && (gap(first) ?? 999) < 30 && shown(first).contains(wanted.rawValue), "\(tab), chosen in another tab: \(state(first))")
            }

            library.window?.makeKeyAndOrderFront(nil)
            await pause()
            check(list.isInspectorOpen && abs(list.inspector.view.frame.width - listWidth) < 1, "the library's panel is as it was: \(Int(list.inspector.view.frame.width))")
            list.setInspectorOpen(false)
            await pause()
            second.window?.makeKeyAndOrderFront(nil)
            await pause()
            check(second.panelIsOpen, "closed in the library, it stays open in the paper")
            library.window?.makeKeyAndOrderFront(nil)
            await pause()
            check(!list.isInspectorOpen, "and closed in the library")
            first.window?.makeKeyAndOrderFront(nil)
            await pause()

            // Another paper opens with its panel closed, whatever the others have, and as wide as it was left.
            guard UserDefaults.standard.bool(forKey: "FolioLayoutTesting") else { return }
            first.setPanelOpen(false)
            await pause()
            guard let third = await open(files[2]) else { return check(false, "a third paper opens") }
            check(!third.panelIsOpen, "closed in the last one, a new paper opens without it: \(state(third))")
            third.setPanelOpen(true)
            await pause()
            guard let fourth = await open(files[3]) else { return check(false, "a fourth paper opens") }
            check(!fourth.panelIsOpen, "open in the last one, a new paper opens without it all the same: \(state(fourth))")
            third.setPanelWidthForTest(372)
            await pause()
            fourth.window?.close()
            await pause()
            guard let again = await open(files[3]) else { return check(false, "it opens again") }
            again.setPanelOpen(true)
            await pause()
            check(again.panelWidthForTest == 372, "as wide as it was left: \(again.panelWidthForTest)")
        }
    }

    /// `-FolioPanelFloating YES`: the same of the panel that floats.
    @MainActor private static func runFloating(model: AppModel, files: [String], library: LibraryWindowController,
                                               open: (String) async -> ReaderWindowController?, check: (Bool, String) -> Void) async {
        func pause(_ seconds: Double = 0.8) async { try? await Task.sleep(for: .seconds(seconds)) }
        guard let first = await open(files[0]) else { return check(false, "a paper opens") }
        check(!first.panelIsOpen && first.panelFloats, "floating: a paper opens without the panel")
        first.setPanelOpen(true)
        await pause()
        check(first.panelIsOpen, "floating: it opens")
        guard let second = await open(files[1]) else { return check(false, "a second paper opens") }
        check(!second.panelIsOpen, "floating: open there, the next paper opens without it")
        guard let third = await open(files[2]) else { return check(false, "a third paper opens") }
        check(!third.panelIsOpen, "floating: and so does a third")
        first.window?.makeKeyAndOrderFront(nil)
        await pause()
        check(first.panelIsOpen, "floating: the first one's is still open")
        library.window?.makeKeyAndOrderFront(nil)
        await pause()
        check(library.splitViewController.isInspectorOpen, "floating: and the library's")
        // Beside the pages and back.
        model.settings.inspectorFloating = false
        await pause()
        first.window?.makeKeyAndOrderFront(nil)
        await pause()
        check(first.panelIsOpen && !first.panelFloats, "changed to beside, it stays open")
        third.window?.makeKeyAndOrderFront(nil)
        await pause()
        check(!third.panelIsOpen && !third.panelFloats, "and a closed one closed")
    }
}
#endif
