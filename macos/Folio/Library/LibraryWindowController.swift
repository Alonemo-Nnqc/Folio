import AppKit
import FolioCore
import Quartz
import SwiftUI

/// The library window: sidebar, item list and inspector in a native split view, with a customizable
/// toolbar (UI-01/03). It is the first tab of the window's tab group; papers open as further tabs (UI-09).
final class LibraryWindowController: FolioWindowController, NSToolbarDelegate, NSSearchFieldDelegate {
    static let tabbingIdentifier = "Folio"

    let splitViewController: LibrarySplitViewController
    private var observers: [ObservationLoop] = []
    private weak var searchItem: NSSearchToolbarItem?
    private weak var inspectorTabsItem: NSToolbarItem?
    private weak var inspectorStyleItem: NSToolbarItem?
    private var inspectorCollapse: NSKeyValueObservation?
    private var lastSearchFocusRequest = 0
    private var presentedSheet: NSViewController?
    private var shownLoadError: String?

    init(model: AppModel) {
        splitViewController = LibrarySplitViewController(model: model)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.contentViewController = splitViewController
        window.title = String(localized: "所有文献")
        window.minSize = NSSize(width: 900, height: 560)
        window.tabbingIdentifier = Self.tabbingIdentifier
        window.tabbingMode = .preferred
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.setAccessibilityIdentifier("libraryWindow")
        super.init(model: model, window: window)
        _ = splitViewController.view
        updateCorner = UpdateCorner(in: window, librarySidebar: splitViewController.sidebarItem)

        // "2": the layout changed (sidebar button at the sidebar's edge); old saved layouts are not reused.
        let toolbar = NSToolbar(identifier: "LibraryToolbar2")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        // UI tests must not overwrite the user's toolbar layout.
        toolbar.autosavesConfiguration = !UserDefaults.standard.bool(forKey: "FolioUITesting")
        window.toolbar = toolbar
        addInspectorTabsToSavedToolbar(toolbar)
        addSelectToSavedToolbar(toolbar)
        addInspectorStyleToSavedToolbar(toolbar)

        if !window.setFrameUsingName("FolioLibraryWindow") {
            window.setContentSize(WindowFit.size(NSSize(width: 1320, height: 820)))
            window.center()
        }
        window.keepOnScreen()
        window.setFrameAutosaveName("FolioLibraryWindow")
        // Focus starts in the list: left to AppKit, the toolbar's search field took it and its caret kept blinking
        // in the title bar while nobody was searching.
        window.initialFirstResponder = splitViewController.itemList.controller.outline
        startObserving()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    private func startObserving() {
        splitViewController.onFloatingInspectorMade = { [weak self] panel in
            guard let self else { return }
            let tabs = FloatingInspector.toolbarTabs(InspectorTab.allCases.map(\.title), target: self, action: #selector(self.inspectorTabChosen(_:)))
            tabs.selectedSegment = InspectorTab.allCases.firstIndex(of: self.model.inspectorTab) ?? 0
            self.floatingTabs = tabs
            let style = FloatingInspector.iconButton("rectangle.split.2x1", String(localized: "与列表并排显示右侧栏"), target: self, action: #selector(self.toggleInspectorStyle(_:)))
            style.setAccessibilityIdentifier("inspectorStyle")
            panel.setCloseCompanion(style)
            panel.setHeader(center: FloatingInspector.toolbarItem(tabs))
            let fit = { [weak tabs, weak panel] (width: CGFloat) in
                guard let tabs, let panel else { return }
                FloatingInspector.fitTabs(tabs, symbols: InspectorTab.allCases.map(\.symbol), in: panel.roomForTabs(in: width))
            }
            panel.onWidthChange = fit
            fit(panel.currentWidth)
        }
        observers.append(ObservationLoop { [weak self] in
            guard let self, let window = self.window else { return }
            window.title = self.model.title
            window.subtitle = self.model.subtitle
            window.tab.title = String(localized: "文献库")
        })
        observers.append(ObservationLoop { [weak self] in
            guard let self else { return }
            let request = self.model.searchFocusRequest
            if request != self.lastSearchFocusRequest {
                self.lastSearchFocusRequest = request
                self.focusSearchField()
            }
            // Keep the field in step when search is changed elsewhere (scope bar, preview hooks).
            if let field = self.searchItem?.searchField, field.stringValue != self.model.search.text,
               field.currentEditor() == nil {
                field.stringValue = self.model.search.text
            }
        })
        observers.append(ObservationLoop { [weak self] in
            guard let self else { return }
            self.syncSheet(self.model.activeSheet)
        })
        observers.append(ObservationLoop { [weak self] in
            guard let self else { return }
            let on = self.model.multiSelectMode
            guard let item = self.window?.toolbar?.items.first(where: { $0.itemIdentifier == .folioSelect }) else { return }
            item.image = NSImage(systemSymbolName: on ? "checklist.checked" : "checklist", accessibilityDescription: String(localized: "多选"))
            item.label = on ? String(localized: "完成") : String(localized: "多选")
            if #available(macOS 26, *) { item.style = on ? .prominent : .plain }
        })
        // 多选 shows the right panel while it lasts: one that was closed closes again afterwards, however 多选 ends.
        var selecting = false
        var openedForSelecting = false
        observers.append(ObservationLoop { [weak self] in
            guard let self else { return }
            let on = self.model.multiSelectMode
            guard on != selecting else { return }
            selecting = on
            if on {
                openedForSelecting = !self.splitViewController.isInspectorOpen
                if openedForSelecting { self.splitViewController.setInspectorOpen(true) }
            } else if openedForSelecting {
                openedForSelecting = false
                self.splitViewController.setInspectorOpen(false)
            }
        })
        var lastInspectorRequest = model.showInspectorRequest
        observers.append(ObservationLoop { [weak self] in
            guard let self else { return }
            let request = self.model.showInspectorRequest
            guard request != lastInspectorRequest else { return }
            lastInspectorRequest = request
            self.splitViewController.showInspector()
        })
        observers.append(ObservationLoop { [weak self] in
            guard let self else { return }
            let index = InspectorTab.allCases.firstIndex(of: self.model.inspectorTab) ?? 0
            (self.inspectorTabsItem?.view as? NSSegmentedControl)?.selectedSegment = index
            self.floatingTabs?.selectedSegment = index
        })
        observers.append(ObservationLoop { [weak self] in
            guard let self, let message = self.model.loadError, message != self.shownLoadError else { return }
            self.shownLoadError = message
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = String(localized: "无法打开文献库")
            alert.informativeText = message + String(localized: "\n\n可以在 设置 ▸ 文献库 中查看或更改文献库位置。")
            alert.addButton(withTitle: String(localized: "好"))
            alert.addButton(withTitle: String(localized: "打开设置…"))
            DispatchQueue.main.async {
                guard let window = self.window else { return }
                alert.beginSheetModal(for: window) { response in
                    if response == .alertSecondButtonReturn {
                        AppDelegate.shared.showSettings(nil)
                        AppDelegate.shared.settingsWindow?.select(pane: String(localized: "文献库"))
                    }
                }
            }
        })
    }

    // MARK: Targets

    override var targetItemIds: [String] {
        let selected = model.selectedItemIDs
        guard !selected.isEmpty else { return [] }
        // Display order, so batch commands (copy citations) keep the list order.
        return model.rows.filter(selected.contains) + selected.subtracting(model.rows).sorted()
    }

    override var targetFileId: String? {
        model.selectedItemIDs.isEmpty && model.selectedFileIDs.count == 1 ? model.selectedFileIDs.first : nil
    }

    override func quickLook() {
        splitViewController.itemList.controller.toggleQuickLook()
    }

    override func editNote(itemId: String) {
        if !model.selectedItemIDs.contains(itemId) {
            model.selectedItemIDs = [itemId]
            model.selectedFileIDs = []
        }
        model.inspectorTab = .notes
        splitViewController.showInspector()
        model.noteFocusRequest += 1
    }

    // MARK: Sheets

    /// Presents `activeSheet` as a window sheet, and closes it when the model clears it.
    private func syncSheet(_ sheet: AppModel.ActiveSheet?) {
        if let presented = presentedSheet {
            guard sheet == nil else { return }
            presentedSheet = nil
            presented.presentingViewController?.dismiss(presented)
            return
        }
        guard let sheet else { return }
        let dismiss = SheetDismissAction { [weak self] in self?.model.activeSheet = nil }
        let content: AnyView = switch sheet {
        case .identifierAdd: AnyView(IdentifierAddSheet(model: model))
        case .manualMatch(let id): AnyView(ManualMatchSheet(model: model, itemId: id))
        case .zoteroImport: AnyView(ZoteroImportSheet(model: model))
        case .packageExport: AnyView(PackageExportSheet(model: model))
        case .packageImport(let url): AnyView(PackageImportSheet(model: model, url: url))
        case let .tagEditor(tagId, applyTo, initialName):
            AnyView(TagEditorSheet(model: model, tagId: tagId, applyTo: applyTo, initialName: initialName))
        case .translate(let fileIds): AnyView(TranslateSheet(model: model, fileIds: fileIds))
        case .linkExisting(let id): AnyView(LinkExistingSheet(model: model, itemId: id))
        case .findLinked(let id): AnyView(FindLinkedSheet(model: model, itemId: id))
        }
        // Sheets belong to the window the user is looking at: a reader tab or this window.
        let presenter = (NSApp.keyWindow?.windowController as? FolioWindowController)?.window ?? window
        // A sheet is as tall as what it holds, up to what the screen has room for: then its form scrolls.
        let host = NSHostingController(rootView: content.frame(maxHeight: WindowFit.sheetHeight(over: presenter))
            .background { SheetGround() }.environment(\.sheetDismiss, dismiss))
        host.sizingOptions = [.preferredContentSize]
        presentedSheet = host
        presenter?.contentViewController?.presentAsSheet(host)
    }

#if DEBUG
    /// For ScrollSelfTest.
    var listScrollViewForTest: NSScrollView? { splitViewController.itemList.controller.outline.enclosingScrollView }
#endif

    // MARK: NSWindowDelegate

    /// The library is the anchor tab: while papers are open next to it, it stays (UI-09).
    /// Alone, it closes like any main window and comes back from the Dock or 窗口 ▸ 文献库.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard (sender.tabGroup?.windows.count ?? 1) > 1 else { return true }
        NSSound.beep()
        model.toasts.show(String(localized: "文献库标签不能关闭，可以关闭论文标签"), systemImage: "books.vertical")
        return false
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // The search field holds the focus only while it is being used.
        if let field = searchItem?.searchField, window?.firstResponder === field.currentEditor(), field.stringValue.isEmpty,
           !model.search.isActive {
            window?.makeFirstResponder(splitViewController.itemList.controller.outline)
        }
    }

    func windowWillClose(_ notification: Notification) {
        // Quick Look follows the list; it should not outlive the window.
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().orderOut(nil)
        }
    }

    // MARK: Search (SEARCH-01)

    private func focusSearchField() {
        if let searchItem {
            searchItem.beginSearchInteraction()
        } else {
            window?.toolbar?.isVisible = true
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField else { return }
        model.search.text = field.stringValue
    }

    func searchFieldDidEndSearching(_ sender: NSSearchField) {
        model.search.text = ""
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // Return / ↓ moves into the results, like Mail.
        if selector == #selector(NSResponder.insertNewline(_:)) || selector == #selector(NSResponder.moveDown(_:)) {
            splitViewController.itemList.focusList()
            return true
        }
        return false
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // The flexible space before the sidebar button pins it to the sidebar's trailing edge; when the
        // sidebar collapses, AppKit moves it next to the window controls.
        [.flexibleSpace, .toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, .folioAdd, .space, .folioRead,
         .folioTranslate, .folioExport, .folioSelect, .space, .folioSearch, .inspectorTrackingSeparator, .flexibleSpace, .folioInspectorTabs,
         .flexibleSpace, .folioInspectorStyle, .toggleInspector]
    }

    /// Toolbars saved before the inspector's tabs moved up get them once, centred over the inspector.
    private func addInspectorTabsToSavedToolbar(_ toolbar: NSToolbar) {
        let defaults = UserDefaults.standard
        let key = "FolioInspectorTabsInToolbar"
        guard !defaults.bool(forKey: key) else { return }
        if !UserDefaults.standard.bool(forKey: "FolioUITesting") { defaults.set(true, forKey: key) }
        let ids = toolbar.items.map(\.itemIdentifier)
        guard !ids.contains(.folioInspectorTabs), let separator = ids.firstIndex(of: .inspectorTrackingSeparator) else { return }
        let next = separator + 1 < ids.count ? ids[separator + 1] : nil
        if next == .flexibleSpace {
            toolbar.insertItem(withItemIdentifier: .flexibleSpace, at: separator + 2)
            toolbar.insertItem(withItemIdentifier: .folioInspectorTabs, at: separator + 2)
        } else {
            toolbar.insertItem(withItemIdentifier: .folioInspectorTabs, at: separator + 1)
        }
    }

    /// Toolbars saved before 多选 existed get it once, after the export button (or before the search field).
    private func addSelectToSavedToolbar(_ toolbar: NSToolbar) {
        let defaults = UserDefaults.standard
        let key = "FolioSelectInToolbar"
        guard !defaults.bool(forKey: key) else { return }
        if !defaults.bool(forKey: "FolioUITesting") { defaults.set(true, forKey: key) }
        let ids = toolbar.items.map(\.itemIdentifier)
        guard !ids.contains(.folioSelect) else { return }
        if let export = ids.firstIndex(of: .folioExport) {
            toolbar.insertItem(withItemIdentifier: .folioSelect, at: export + 1)
        } else if let search = ids.firstIndex(of: .folioSearch) {
            toolbar.insertItem(withItemIdentifier: .folioSelect, at: search)
        }
    }

    /// Toolbars saved before the panel's style could be changed from here get its button once, before the panel's own.
    private func addInspectorStyleToSavedToolbar(_ toolbar: NSToolbar) {
        let defaults = UserDefaults.standard
        let key = "FolioInspectorStyleInToolbar"
        guard !defaults.bool(forKey: key) else { return }
        if !defaults.bool(forKey: "FolioUITesting") { defaults.set(true, forKey: key) }
        let ids = toolbar.items.map(\.itemIdentifier)
        guard !ids.contains(.folioInspectorStyle), let toggle = ids.firstIndex(of: .toggleInspector) else { return }
        toolbar.insertItem(withItemIdentifier: .folioInspectorStyle, at: toggle)
    }

    /// The right panel floating over the list, or beside it (设置 ▸ 外观 ▸ 右侧栏样式), from its own header or the toolbar.
    @objc private func toggleInspectorStyle(_ sender: Any?) { model.settings.inspectorFloating.toggle() }

    func toolbarWillAddItem(_ notification: Notification) {
        guard let item = notification.userInfo?["item"] as? NSToolbarItem else { return }
        if item.itemIdentifier == .folioInspectorStyle {
            inspectorStyleItem = item
            DispatchQueue.main.async { [weak self] in self?.followInspector() }
        }
        guard item.itemIdentifier == .folioInspectorTabs else { return }
        if #available(macOS 15, *) {
            model.inspectorTabsInToolbar = true
            DispatchQueue.main.async { [weak self] in self?.followInspector() }
        } else {
            // Without hidden toolbar items the tabs would stay when the inspector closes: they stay in the inspector.
            item.view?.isHidden = true
        }
    }

    func toolbarDidRemoveItem(_ notification: Notification) {
        guard let item = notification.userInfo?["item"] as? NSToolbarItem, item.itemIdentifier == .folioInspectorTabs else { return }
        model.inspectorTabsInToolbar = false
    }

    /// The tabs and the style's button show only while the inspector is open.
    private func followInspector() {
        guard #available(macOS 15, *), let inspector = splitViewController.splitViewItems.last else { return }
        inspectorCollapse = inspector.observe(\.isCollapsed, options: [.initial, .new]) { [weak self] _, change in
            let collapsed = change.newValue ?? false
            MainActor.assumeIsolated {
                self?.inspectorTabsItem?.isHidden = collapsed
                self?.inspectorStyleItem?.isHidden = collapsed
            }
        }
        let view = inspector.viewController.view
        view.postsFrameChangedNotifications = true
        if let inspectorResize { NotificationCenter.default.removeObserver(inspectorResize) }
        inspectorResize = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.fitInspectorTabs() }
        }
        fitInspectorTabs()
    }

    /// The tabs' words while they fit over the inspector beside its toggle, else their symbols (no "An…", and no »).
    private func fitInspectorTabs() {
        guard let control = inspectorTabsItem?.view as? NSSegmentedControl, let inspector = splitViewController.splitViewItems.last, !inspector.isCollapsed else { return }
        let font = control.font ?? .systemFont(ofSize: NSFont.systemFontSize)
        let words = InspectorTab.allCases.map { max(Self.tabWidth, ceil(($0.title as NSString).size(withAttributes: [.font: font]).width) + 16) }
        // Around them: the capsule's ends, the two buttons and the space between.
        let width = inspector.viewController.view.frame.width, around: CGFloat = 142, compact = width < words.reduce(around, +)
        let symbol = min(Self.tabWidth, floor((width - around) / CGFloat(words.count)))
        FloatingInspector.fitToolbarTabs(control, titles: InspectorTab.allCases.map(\.title), symbols: InspectorTab.allCases.map(\.symbol),
                                         wordWidths: words, symbolWidth: symbol, compact: compact)
    }
    private static let tabWidth: CGFloat = 44
    private var inspectorResize: NSObjectProtocol?

    private func makeInspectorTabs() -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: InspectorTab.allCases.map(\.title), trackingMode: .selectOne,
                                         target: self, action: #selector(inspectorTabChosen(_:)))
        control.selectedSegment = InspectorTab.allCases.firstIndex(of: model.inspectorTab) ?? 0
        control.setAccessibilityIdentifier("inspectorTabs")
        // Narrow enough that the inspector toggle still fits beside them over a narrow inspector (no » overflow).
        for index in InspectorTab.allCases.indices { control.setWidth(Self.tabWidth, forSegment: index) }
        return control
    }

    /// The same tabs in the floating panel's header.
    private weak var floatingTabs: NSSegmentedControl?

    @objc private func inspectorTabChosen(_ sender: NSSegmentedControl) {
        guard InspectorTab.allCases.indices.contains(sender.selectedSegment) else { return }
        model.inspectorTab = InspectorTab.allCases[sender.selectedSegment]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.folioNote, .folioReveal, .folioRetrieve, .space, .flexibleSpace]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case .folioAdd:
            let menu = NSMenu()
            menu.addItem(withTitle: String(localized: "添加文件…"), action: #selector(addFiles(_:)), keyEquivalent: "")
            menu.addItem(withTitle: String(localized: "通过标识符添加…"), action: #selector(addByIdentifier(_:)), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: String(localized: "新建 Markdown 文档"), action: #selector(newMarkdownDocument(_:)), keyEquivalent: "")
            menu.items[0].image = NSImage(systemSymbolName: "doc.badge.plus", accessibilityDescription: nil)
            menu.items[1].image = NSImage(systemSymbolName: "number", accessibilityDescription: nil)
            menu.items[3].image = NSImage(systemSymbolName: "doc.richtext", accessibilityDescription: nil)
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.menu = menu
            item.showsIndicator = false
            item.action = #selector(addFiles(_:))
            return configure(item, label: String(localized: "添加"), symbol: "plus", tip: String(localized: "添加文献（按住可选择添加方式）"))
        case .folioSelect:
            let item = NSToolbarItem(itemIdentifier: id)
            item.action = #selector(toggleMultiSelect(_:))
            return configure(item, label: String(localized: "多选"), symbol: "checklist",
                             tip: String(localized: "多选模式：点按条目即可选中或取消，再在右侧批量处理（Esc 退出）"))
        case .folioRead:
            let item = NSToolbarItem(itemIdentifier: id)
            item.action = #selector(openInReader(_:))
            return configure(item, label: String(localized: "阅读"), symbol: "book.pages", tip: String(localized: "在 Folio 中阅读所选文献"))
        case .folioTranslate:
            let item = NSToolbarItem(itemIdentifier: id)
            item.action = #selector(translateDocument(_:))
            let configured = configure(item, label: String(localized: "翻译"), symbol: "character.book.closed", tip: String(localized: "保留排版翻译全文"))
            configured.image = TranslationIcon.fullText(accessibilityDescription: String(localized: "翻译"))
            return configured
        case .folioExport:
            let menu = NSMenu()
            let export = menu.addItem(withTitle: String(localized: "导出参考文献…"), action: #selector(exportBibTeX(_:)), keyEquivalent: "")
            export.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
            menu.addItem(.separator())
            for (index, style) in CitationStyleOption.allCases.enumerated() {
                let item = menu.addItem(withTitle: String(localized: "拷贝 \(style.title) 引用"), action: #selector(copyCitation(_:)), keyEquivalent: "")
                item.tag = index
            }
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.menu = menu
            item.showsIndicator = false
            return configure(item, label: String(localized: "导出"), symbol: "square.and.arrow.up", tip: String(localized: "导出 BibTeX 或拷贝引用"))
        case .folioSearch:
            let item = NSSearchToolbarItem(itemIdentifier: id)
            item.label = String(localized: "搜索")
            item.paletteLabel = String(localized: "搜索")
            item.searchField.placeholderString = String(localized: "搜索文献")
            item.searchField.delegate = self
            item.searchField.sendsSearchStringImmediately = true
            item.searchField.setAccessibilityIdentifier("searchField")
            item.preferredWidthForSearchField = 180
            // The field would otherwise stretch over all free toolbar space.
            item.searchField.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
            searchItem = item
            return item
        case .folioInspectorTabs:
            let control = makeInspectorTabs()
            let item = NSToolbarItem(itemIdentifier: id)
            item.view = control
            item.label = String(localized: "检查器")
            item.paletteLabel = String(localized: "检查器标签")
            item.visibilityPriority = .high
            inspectorTabsItem = item
            return item
        case .folioInspectorStyle:
            let item = NSToolbarItem(itemIdentifier: id)
            item.action = #selector(toggleInspectorStyle(_:))
            _ = configure(item, label: String(localized: "浮空显示右侧栏"), symbol: "rectangle.on.rectangle", tip: String(localized: "浮空显示右侧栏"))
            item.target = self
            item.visibilityPriority = .high
            return item
        case .folioNote:
            let item = NSToolbarItem(itemIdentifier: id)
            item.action = #selector(editNote(_:))
            return configure(item, label: String(localized: "笔记"), symbol: "note.text", tip: String(localized: "编辑所选条目的笔记"))
        case .folioReveal:
            let item = NSToolbarItem(itemIdentifier: id)
            item.action = #selector(revealInFinder(_:))
            return configure(item, label: String(localized: "在 Finder 中显示"), symbol: "folder", tip: String(localized: "在 Finder 中显示"))
        case .folioRetrieve:
            let item = NSToolbarItem(itemIdentifier: id)
            item.action = #selector(retrieveMetadata(_:))
            return configure(item, label: String(localized: "检索元数据"), symbol: "arrow.clockwise", tip: String(localized: "重新检索元数据"))
        default:
            return nil
        }
    }

    private func configure(_ item: NSToolbarItem, label: String, symbol: String, tip: String) -> NSToolbarItem {
        item.label = label
        item.paletteLabel = label
        item.toolTip = tip
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.isBordered = true
        item.target = nil
        return item
    }

    // MARK: Library actions

    @objc func addFiles(_ sender: Any?) { model.chooseFilesToImport() }
    @objc func addByIdentifier(_ sender: Any?) { model.activeSheet = .identifierAdd }
    @objc func newGroup(_ sender: Any?) { model.createGroup() }
    @objc func toggleMultiSelect(_ sender: Any?) {
        model.multiSelectMode.toggle()
        if model.multiSelectMode {
            window?.makeFirstResponder(splitViewController.itemList.controller.outline)
        }
    }
    @objc func newMarkdownDocument(_ sender: Any?) {
        window?.makeKeyAndOrderFront(nil)
        model.newMarkdownDocument()
    }
    @objc func newSubgroup(_ sender: Any?) {
        // Inside the selected group; from a group on the last level, next to it.
        if case .group(let id) = model.sidebarSelection {
            model.createGroup(parentId: model.snapshot.canAddSubgroup(to: id) ? id : model.snapshot.groupsById[id]?.parentId)
        }
    }
    @objc func newTag(_ sender: Any?) { model.activeSheet = .tagEditor(tagId: nil, applyTo: targetItemIds) }
    @objc func importFromZotero(_ sender: Any?) { model.activeSheet = .zoteroImport }
    @objc func exportPackage(_ sender: Any?) { model.activeSheet = .packageExport }
    @objc func importPackage(_ sender: Any?) { model.choosePackageToImport() }
    @objc func importReferences(_ sender: Any?) { model.chooseReferencesToImport() }
    @objc func focusSearch(_ sender: Any?) { model.showSearch() }
    @objc func moveToTrash(_ sender: Any?) { model.deleteSelection(command: true) }
    @objc func removeFromGroup(_ sender: Any?) { model.removeFromCurrentGroup(targetItemIds) }
    @objc func restoreFromTrash(_ sender: Any?) { model.restoreItems(targetItemIds) }
    @objc func deletePermanently(_ sender: Any?) { model.confirmPurge(targetItemIds) }
    @objc func emptyTrash(_ sender: Any?) { model.confirmEmptyTrash() }
    @objc func sortManually(_ sender: Any?) { model.setSort(.manual) }

    /// Standard Edit ▸ Delete: same as ⌫ in the list (TRASH-02).
    @objc func delete(_ sender: Any?) { model.deleteSelection(command: false) }

    @objc func showInspectorTab(_ sender: Any?) {
        guard let item = sender as? NSMenuItem, InspectorTab.allCases.indices.contains(item.tag) else { return }
        model.inspectorTab = InspectorTab.allCases[item.tag]
        splitViewController.showInspector()
    }

    @objc func setReadStatusFromMenu(_ sender: Any?) {
        guard let item = sender as? NSMenuItem, let status = ReadStatus(rawValue: item.tag) else { return }
        model.setReadStatus(status, on: targetItemIds)
    }

    @objc func setRatingFromMenu(_ sender: Any?) {
        guard let item = sender as? NSMenuItem else { return }
        model.setRating(item.tag, on: targetItemIds)
    }

    @objc func toggleSearchScope(_ sender: Any?) { model.search.wholeLibrary.toggle() }
    @objc func toggleFulltextSearch(_ sender: Any?) { model.search.includeFulltext.toggle() }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let ids = targetItemIds
        let items = ids.compactMap { model.snapshot.items[$0] }
        let inTrash = model.sidebarSelection == .trash
        switch menuItem.action {
        case #selector(moveToTrash(_:)):
            return (!ids.isEmpty || !model.selectedFileIDs.isEmpty) && !isEditingText
        case #selector(delete(_:)):
            return !ids.isEmpty || !model.selectedFileIDs.isEmpty
        case #selector(removeFromGroup(_:)):
            return model.isUserGroupSelected && !ids.isEmpty
        case #selector(restoreFromTrash(_:)), #selector(deletePermanently(_:)):
            return inTrash && !ids.isEmpty
        case #selector(emptyTrash(_:)):
            return (model.counts[.trash] ?? 0) > 0
        case #selector(newSubgroup(_:)):
            return model.isUserGroupSelected
        case #selector(sortManually(_:)):
            // 最近阅读 has no order of its own making: without a column it is in the order of reading.
            menuItem.title = model.sidebarSelection == .recent ? String(localized: "按最近阅读时间排列") : String(localized: "按自定义顺序排列")
            menuItem.state = model.currentSort == .manual ? .on : .off
            return model.currentSort != .manual && !model.search.isActive
        case #selector(showInspectorTab(_:)):
            menuItem.state = InspectorTab.allCases.firstIndex(of: model.inspectorTab) == menuItem.tag
                && !splitViewController.isInspectorCollapsed ? .on : .off
            return true
        case #selector(setReadStatusFromMenu(_:)):
            let regular = items.filter(model.snapshot.tracksReading)
            menuItem.state = !regular.isEmpty && regular.allSatisfy { $0.readStatus.rawValue == menuItem.tag } ? .on : .off
            return !regular.isEmpty && !inTrash
        case #selector(setRatingFromMenu(_:)):
            menuItem.state = !items.isEmpty && items.allSatisfy { $0.rating == menuItem.tag } ? .on : .off
            return !items.isEmpty && !inTrash
        case #selector(toggleSearchScope(_:)):
            menuItem.state = model.search.wholeLibrary ? .on : .off
            return true
        case #selector(toggleFulltextSearch(_:)):
            menuItem.state = model.search.includeFulltext ? .on : .off
            return true
        default:
            return super.validateMenuItem(menuItem)
        }
    }
}

extension NSToolbarItem.Identifier {
    // Raw values are stored in users' saved toolbar layouts: never rename them.
    static let folioAdd = NSToolbarItem.Identifier("FolioAdd")
    static let folioRead = NSToolbarItem.Identifier("FolioRead")
    static let folioTranslate = NSToolbarItem.Identifier("FolioTranslate")
    static let folioExport = NSToolbarItem.Identifier("FolioExport")
    static let folioSearch = NSToolbarItem.Identifier("FolioSearch")
    static let folioNote = NSToolbarItem.Identifier("FolioNote")
    static let folioReveal = NSToolbarItem.Identifier("FolioReveal")
    static let folioRevealInLibrary = NSToolbarItem.Identifier("FolioRevealInLibrary")
    /// 放回标签页: only in a reader or document window that stands apart from the library (never saved in layouts).
    static let folioReturnToTabs = NSToolbarItem.Identifier("FolioReturnToTabs")
    static let folioRetrieve = NSToolbarItem.Identifier("FolioRetrieve")
    static let folioInspectorTabs = NSToolbarItem.Identifier("FolioInspectorTabs")
    static let folioSelect = NSToolbarItem.Identifier("FolioSelect")
    static let folioInspectorStyle = NSToolbarItem.Identifier("FolioInspectorStyle")
}
