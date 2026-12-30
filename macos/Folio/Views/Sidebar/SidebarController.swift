import AppKit
import FolioCore

/// The sidebar source list (SIDE-*): sections 文献库 / 分组 / 标签 as collapsible group rows, user
/// groups with the system disclosure triangle, and every drag-and-drop rule.
///
/// Like Finder's sidebar it never takes keyboard focus, so the selection is the quiet, translucent
/// sidebar highlight rather than the accent-coloured one of a focused list; keyboard commands go to
/// the item list. Groups are renamed by double-clicking or from the context menu.
final class SidebarController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, NSTextFieldDelegate {
    let outline = NSOutlineView()
    private let tree = SidebarTree()
    private weak var model: AppModel?
    private var isSyncingSelection = false
    private var isRestoringExpansion = false
    /// The model selection last shown, to tell a new selection (reveal it) from a hidden one (leave it).
    private var shownSelection: ViewScope?
    private var renamingGroupId: String?
    private let colorPanel = ColorPanelBridge()
    private static let expandedKey = "sidebarExpandedGroups"
    private static let collapsedSectionsKey = "sidebarCollapsedSections"
    /// Expanded groups at every level (SIDE-05/17). Kept here rather than read back from the outline: the subgroups of
    /// a collapsed group are not loaded, so the outline cannot tell whether they are expanded.
    private var expandedGroupIds: Set<String>

    init(model: AppModel) {
        self.model = model
        expandedGroupIds = Set(UserDefaults.standard.stringArray(forKey: Self.expandedKey) ?? [])
        super.init()
        configureOutline()
    }

    private func configureOutline() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        // Row height, font and icon size follow 系统设置 ▸ 外观 ▸ 边栏图标大小.
        outline.rowSizeStyle = .default
        outline.floatsGroupRows = false
        outline.autoresizesOutlineColumn = false
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.refusesFirstResponder = true
        // Collapsing the section or parent group of the selected row hides it; with an empty selection
        // allowed, AppKit does not jump to the first row (所有文献). Clicks never empty it (see below).
        outline.allowsEmptySelection = true
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(doubleClicked)
        outline.registerForDraggedTypes([.folioItem, .folioGroup, .fileURL])
        outline.setDraggingSourceOperationMask(.move, forLocal: true)
        outline.draggingDestinationFeedbackStyle = .sourceList
        outline.setAccessibilityIdentifier("sidebar")
        outline.setAccessibilityLabel(String(localized: "边栏"))
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu
    }

    // MARK: Updates from the model

    func update() {
        // Reloading rows would reconfigure the cell being edited and end the rename.
        guard let model, renamingGroupId == nil else { return }
        if tree.rebuild(from: model.snapshot) {
            // Reloading drops the selection and AppKit selects the first row on its own; that must not
            // reach the model, or the view would jump to 所有文献. syncSelection() restores it below.
            isSyncingSelection = true
            outline.reloadData()
            restoreExpansion()
            isSyncingSelection = false
        } else {
            let visible = outline.rows(in: outline.visibleRect)
            outline.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<visible.location + visible.length),
                               columnIndexes: [0])
        }
        if model.previewExpandAllGroups {
            model.previewExpandAllGroups = false
            isSyncingSelection = true
            outline.expandItem(nil, expandChildren: true)
            isSyncingSelection = false
        }
        syncSelection()
        if let pending = model.groupPendingRename, let node = tree.node(for: .group(pending)) {
            model.groupPendingRename = nil
            expandAncestors(of: node)
            let row = outline.row(forItem: node)
            if row >= 0 {
                outline.scrollRowToVisible(row)
                DispatchQueue.main.async { self.beginRenaming(row: row) }
            }
        }
    }

    private func syncSelection() {
        guard let model else { return }
        let kind: SidebarNode.Kind = switch model.sidebarSelection {
        case .all, .recent, .unfiled, .trash, .status: .builtin(model.sidebarSelection)
        case .group(let id): .group(id)
        case .tag(let id): .tag(id)
        }
        guard let node = tree.node(for: kind) else { return }
        // A selection made elsewhere (a menu, a new group) is revealed; one the user hid by collapsing its
        // section or parent group stays hidden, without highlighting another row.
        if model.sidebarSelection != shownSelection { expandAncestors(of: node) }
        shownSelection = model.sidebarSelection
        let row = outline.row(forItem: node)
        let target = row >= 0 ? IndexSet(integer: row) : IndexSet()
        guard outline.selectedRowIndexes != target else { return }
        isSyncingSelection = true
        outline.selectRowIndexes(target, byExtendingSelection: false)
        isSyncingSelection = false
    }

    /// Expands the section and parent group of a node. `NSOutlineView.parent(forItem:)` is nil for
    /// children of collapsed items (they are not loaded yet), so parents come from the snapshot.
    private func expandAncestors(of node: SidebarNode) {
        var chain: [SidebarNode.Kind] = []
        switch node.kind {
        case .builtin(.status): chain = [.readingHeader]
        case .builtin: chain = [.libraryHeader]
        case .tag: chain = [.tagsHeader]
        case .group(let id):
            chain = [.groupsHeader] + (model?.snapshot.groupAncestors(id) ?? []).map { .group($0) }
        default: break
        }
        let wasSyncing = isSyncingSelection
        isSyncingSelection = true
        for kind in chain {
            if let parent = tree.node(for: kind), !outline.isItemExpanded(parent) { outline.expandItem(parent) }
        }
        isSyncingSelection = wasSyncing
    }

    private func restoreExpansion() {
        isRestoringExpansion = true
        defer { isRestoringExpansion = false }
        let collapsedSections = Set(UserDefaults.standard.stringArray(forKey: Self.collapsedSectionsKey) ?? [])
        for section in tree.roots where !collapsedSections.contains(Self.key(section.kind)) {
            outline.expandItem(section)
        }
        if let groups = tree.node(for: .groupsHeader) { restoreExpansion(of: groups.children) }
    }

    /// Expands the saved groups among `nodes`, then their saved subgroups, level by level.
    private func restoreExpansion(of nodes: [SidebarNode]) {
        let wasRestoring = isRestoringExpansion
        isRestoringExpansion = true
        defer { isRestoringExpansion = wasRestoring }
        for node in nodes where !node.children.isEmpty && expandedGroupIds.contains(node.groupId ?? "") {
            if !outline.isItemExpanded(node) { outline.expandItem(node) }
            restoreExpansion(of: node.children)
        }
    }

    /// Records an expanded or collapsed row; collapsing a group keeps its subgroups' state for when it opens again.
    private func noteExpansion(_ notification: Notification, expanded: Bool) {
        guard !isRestoringExpansion, let node = notification.userInfo?["NSObject"] as? SidebarNode else { return }
        if let id = node.groupId {
            if expanded { expandedGroupIds.insert(id) } else { expandedGroupIds.remove(id) }
        }
        persistExpansion()
    }

    private func persistExpansion() {
        guard !isRestoringExpansion, !UserDefaults.standard.bool(forKey: "FolioUITesting") else { return }
        let collapsed = tree.roots.filter { !outline.isItemExpanded($0) }.map { Self.key($0.kind) }
        UserDefaults.standard.set(collapsed, forKey: Self.collapsedSectionsKey)
        if let groups = model?.snapshot.groupsById { expandedGroupIds.formIntersection(groups.keys) }
        UserDefaults.standard.set(expandedGroupIds.sorted(), forKey: Self.expandedKey)
    }

    private static func key(_ kind: SidebarNode.Kind) -> String {
        switch kind {
        case .libraryHeader: "library"
        case .readingHeader: "reading"
        case .groupsHeader: "groups"
        case .tagsHeader: "tags"
        default: ""
        }
    }

    // MARK: Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? SidebarNode)?.children.count ?? tree.roots.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? SidebarNode)?.children[index] ?? tree.roots[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? SidebarNode else { return false }
        // Sections stay collapsible even when empty, so their + is always there.
        return node.isHeader || !node.children.isEmpty
    }

    // MARK: Delegate

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        (item as? SidebarNode)?.isHeader ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        (item as? SidebarNode)?.canSelect ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? SidebarNode, let model else { return nil }
        switch node.kind {
        case .libraryHeader:
            return header(title: String(localized: "文献库"), addTitle: nil, action: nil, identifier: nil)
        case .readingHeader:
            return header(title: String(localized: "阅读"), addTitle: nil, action: nil, identifier: nil)
        case .groupsHeader:
            return header(title: String(localized: "分组"), addTitle: String(localized: "新建分组"), action: #selector(LibraryWindowController.newGroup(_:)),
                          identifier: "sidebar.addGroup")
        case .tagsHeader:
            return header(title: String(localized: "标签"), addTitle: String(localized: "新建标签"), action: #selector(LibraryWindowController.newTag(_:)),
                          identifier: "sidebar.addTag")
        case .builtin(.status(let status)):
            let cell = makeCell()
            cell.configure(ring: status, title: status.displayName, count: model.counts[.status(status)])
            cell.setAccessibilityIdentifier("sidebar.status.\(status.rawValue)")
            return cell
        case .builtin(let scope):
            let cell = makeCell()
            let symbol = switch scope {
            case .all: "books.vertical"
            case .recent: "clock"
            case .unfiled: "tray"
            default: "trash"
            }
            cell.configure(symbol: symbol, tint: nil, title: model.title(for: scope), count: model.counts[scope])
            cell.setAccessibilityIdentifier("sidebar.\(scope.key)")
            return cell
        case .group(let id):
            let cell = makeCell()
            let group = model.snapshot.groupsById[id]
            let name = group?.name ?? ""
            cell.configure(symbol: "folder", tint: group?.colorHex.map(NSColor.init(hex:)), title: name,
                           count: model.counts[.group(id)])
            cell.name.delegate = self
            cell.setAccessibilityIdentifier("sidebar.group.\(name)")
            return cell
        case .tag(let id):
            let cell = makeCell()
            let tag = model.snapshot.tagsById[id]
            cell.configure(tag: NSColor(hex: tag?.colorHex ?? "#8E8E93"), title: tag?.name ?? "", count: model.counts[.tag(id)])
            cell.setAccessibilityIdentifier("sidebar.tag.\(tag?.name ?? id)")
            return cell
        }
    }

    private func header(title: String, addTitle: String?, action: Selector?, identifier: String?) -> NSView {
        let cell = outline.makeView(withIdentifier: SidebarHeaderCell.identifier, owner: nil) as? SidebarHeaderCell
            ?? SidebarHeaderCell()
        cell.configure(title: title, addTitle: addTitle, action: action, identifier: identifier)
        return cell
    }

    private func makeCell() -> SidebarCell {
        outline.makeView(withIdentifier: SidebarCell.identifier, owner: nil) as? SidebarCell ?? SidebarCell()
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isSyncingSelection, let node = outline.item(atRow: outline.selectedRow) as? SidebarNode,
              let scope = node.scope else { return }
        model?.sidebarSelection = scope
    }

    /// Clicking empty space or a section header keeps the current selection.
    func outlineView(_ outlineView: NSOutlineView, selectionIndexesForProposedSelection proposedSelectionIndexes: IndexSet) -> IndexSet {
        proposedSelectionIndexes.isEmpty && !isSyncingSelection ? outlineView.selectedRowIndexes : proposedSelectionIndexes
    }

    // Collapsing never changes what is shown in the list; expanding shows the selection again.
    func outlineViewItemWillCollapse(_ notification: Notification) { isSyncingSelection = true }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        isSyncingSelection = false
        noteExpansion(notification, expanded: false)
        syncSelection()
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        noteExpansion(notification, expanded: true)
        // Opening a section or group brings back the subgroups that were open inside it.
        if let node = notification.userInfo?["NSObject"] as? SidebarNode, !isRestoringExpansion {
            restoreExpansion(of: node.children)
        }
        if !isRestoringExpansion, !isSyncingSelection { syncSelection() }
    }

    // MARK: Renaming (SIDE-06/08)

    @objc private func doubleClicked() {
        let row = outline.clickedRow
        guard row >= 0, let node = outline.item(atRow: row) as? SidebarNode else { return }
        if node.groupId != nil {
            beginRenaming(row: row)
        } else if node.isHeader {
            outline.isItemExpanded(node) ? outline.animator().collapseItem(node) : outline.animator().expandItem(node)
        }
    }

    func beginRenaming(row: Int) {
        guard let node = outline.item(atRow: row) as? SidebarNode, let groupId = node.groupId,
              let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCell else { return }
        renamingGroupId = groupId
        cell.name.isEditable = true
        cell.name.delegate = self
        outline.window?.makeFirstResponder(cell.name)
        cell.name.currentEditor()?.selectAll(nil)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, let groupId = renamingGroupId, let model else { return }
        renamingGroupId = nil
        field.isEditable = false
        let original = model.snapshot.groupsById[groupId]?.name ?? ""
        if field.stringValue != original && !model.renameGroup(groupId, to: field.stringValue) {
            field.stringValue = original
        }
        update()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)), let groupId = renamingGroupId else { return false }
        (control as? NSTextField)?.stringValue = model?.snapshot.groupsById[groupId]?.name ?? ""
        control.window?.makeFirstResponder(nil)
        return true
    }

    // MARK: Context menus (SIDE-06/07/14, TRASH-06)

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let model else { return }
        let node = outline.clickedRow >= 0 ? outline.item(atRow: outline.clickedRow) as? SidebarNode : nil
        switch node?.kind {
        case .none, .libraryHeader, .readingHeader, .groupsHeader:
            menu.addItem(item(String(localized: "创建分组"), "folder.badge.plus") { model.createGroup() })
            menu.addItem(item(String(localized: "搜索文献"), "magnifyingglass") { model.showSearch() })
        case .builtin(.trash):
            let empty = item(String(localized: "清空回收站…"), "trash.slash") { model.confirmEmptyTrash() }
            empty.isEnabled = (model.counts[.trash] ?? 0) > 0
            menu.addItem(empty)
        case .builtin(.all):
            menu.addItem(item(String(localized: "显示关联图"), PaperGraphCoordinator.symbol) { model.graphs.show(.library) })
        case .builtin:
            break
        case .group(let id):
            let row = outline.clickedRow
            // Groups nest four levels deep: the last level has no 新建子分组 (SIDE-06/17).
            if model.snapshot.canAddSubgroup(to: id) {
                menu.addItem(item(String(localized: "新建子分组"), "folder.badge.plus") { model.createGroup(parentId: id) })
            }
            menu.addItem(item(String(localized: "重命名"), "pencil") { [weak self] in self?.beginRenaming(row: row) })
            menu.addItem(colorMenu(for: id))
            menu.addItem(item(String(localized: "显示关联图"), PaperGraphCoordinator.symbol) { model.graphs.show(.group(id)) })
            menu.addItem(.separator())
            menu.addItem(item(String(localized: "删除分组…"), "trash") { model.confirmDeleteGroup(id) })
        case .tagsHeader:
            menu.addItem(item(String(localized: "新建标签…"), "tag") { model.activeSheet = .tagEditor(tagId: nil, applyTo: []) })
        case .tag(let id):
            menu.addItem(item(String(localized: "编辑标签…"), "pencil") { model.activeSheet = .tagEditor(tagId: id, applyTo: []) })
            menu.addItem(item(String(localized: "删除标签…"), "trash") { model.confirmDeleteTag(id) })
        }
    }

    /// "颜色 ▸": the default (accent) colour and the tag palette as a row of colour circles, then any colour from the
    /// system colour panel.
    private func colorMenu(for groupId: String) -> NSMenuItem {
        let current = model?.snapshot.groupsById[groupId]?.colorHex
        let submenu = NSMenu(title: String(localized: "颜色"))
        let choices: [(name: String, hex: String?)] = [(String(localized: "默认"), nil)] + TagPalette.presets.map { ($0.name, Optional($0.hex)) }
        let selected = choices.firstIndex { choice in
            switch (choice.hex, current) {
            case (nil, nil): true
            case let (hex?, current?): hex.caseInsensitiveCompare(current) == .orderedSame
            default: false
            }
        }
        submenu.addItem(.colorSwatches(choices.map { .init(name: $0.name, color: $0.hex.map(NSColor.init(hex:)) ?? .controlAccentColor) },
                                       selected: selected) { [weak self] index in
            self?.model?.setGroupColor(groupId, colorHex: choices[index].hex)
        })
        submenu.addItem(.separator())
        let custom = NSMenuItem.closure(String(localized: "自定义颜色…")) { [weak self] in
            self?.colorPanel.show(initial: current.map(NSColor.init(hex:)) ?? .controlAccentColor) { color in
                self?.model?.setGroupColor(groupId, colorHex: color.hexString)
            }
        }
        if selected == nil, let current {
            custom.image = Self.dot(NSColor(hex: current))
            custom.state = .on
        }
        submenu.addItem(custom)
        let item = NSMenuItem(title: String(localized: "颜色"), action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "paintpalette", accessibilityDescription: nil)
        item.submenu = submenu
        return item
    }

    static func dot(_ color: NSColor) -> NSImage? { .colorDot(color) }

    private func item(_ title: String, _ symbol: String, action: @escaping () -> Void) -> NSMenuItem {
        let menuItem = NSMenuItem.closure(title, action)
        menuItem.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return menuItem
    }

    // MARK: Drag source (groups)

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard let id = (item as? SidebarNode)?.groupId else { return nil }
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(id, forType: .folioGroup)
        return pasteboardItem
    }

    /// Sidebar node for a group name (simulated-drop checks).
    func node(forGroupNamed name: String) -> SidebarNode? {
        guard let id = model?.snapshot.groupsById.values.first(where: { $0.name == name })?.id else { return nil }
        return tree.node(for: .group(id))
    }

    // MARK: Drop target

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        guard let source = dragSource(info) else { return [] }
        // Folders let go below everything, or on the section's name: a group after the last.
        if case .folders = source, let header = tree.roots.first(where: { $0.kind == .groupsHeader }),
           item == nil || (item as? SidebarNode) === header && index == NSOutlineViewDropOnItemIndex {
            outlineView.setDropItem(header, dropChildIndex: header.children.count)
            return .copy
        }
        switch SidebarDragRules.decide(source, dropTarget(item: item as? SidebarNode, childIndex: index)) {
        case .reject: return []
        case .moveGroup, .nestGroup: return .move
        case .trashItems: return .delete
        case .importFiles, .importFolders: return .copy
        case .addItems, .tagItems, .setStatus: return .link
        }
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard let model, let source = dragSource(info) else { return false }
        switch SidebarDragRules.decide(source, dropTarget(item: item as? SidebarNode, childIndex: index)) {
        case .reject:
            return false
        case let .nestGroup(id, parentId):
            model.moveGroup(id, toParent: parentId, index: model.snapshot.childGroups[parentId]?.count ?? 0)
        case let .moveGroup(id, parentId, index):
            model.moveGroup(id, toParent: parentId, index: adjustedIndex(for: id, parentId: parentId, proposed: index))
        case let .addItems(ids, groupId):
            model.addItems(ids, toGroup: groupId)
        case let .trashItems(ids):
            model.trashItems(ids)
        case let .tagItems(ids, tagId):
            model.setTag(tagId, on: ids, enabled: true)
            model.toasts.show(String(localized: "已添加标签「\(model.snapshot.tagsById[tagId]?.name ?? "")」"), systemImage: "tag")
        case let .setStatus(ids, status):
            model.setReadStatus(status, on: ids)
            model.toasts.show(String(localized: "已标为“\(status.displayName)”"), systemImage: "book")
        case let .importFiles(urls, groupId):
            model.importer.importFiles(urls, toGroup: groupId)
        case let .importFolders(urls, parentId, index):
            model.importer.importFiles(urls, toGroup: parentId, index: index)
        }
        return true
    }

    /// Moving down within the same parent: the proposed index counts the dragged group itself.
    private func adjustedIndex(for id: String, parentId: String?, proposed: Int) -> Int {
        guard let model, model.snapshot.groupsById[id]?.parentId == parentId else { return proposed }
        let siblings = parentId.map { model.snapshot.childGroups[$0] ?? [] } ?? model.snapshot.topLevelGroups
        if let current = siblings.firstIndex(of: id), current < proposed { return proposed - 1 }
        return proposed
    }

    /// Whether the drag going on has folders in it (asked of the disk once).
    private var lookedAt: (sequence: Int, folders: Bool)?

    private func dragSource(_ info: any NSDraggingInfo) -> SidebarDragSource? {
        let pasteboard = info.draggingPasteboard
        if let id = pasteboard.pasteboardItems?.first?.string(forType: .folioGroup) {
            return .group(id: id, height: model?.snapshot.groupSubtreeHeight(id) ?? 1)
        }
        let dragged = ItemPasteboard.draggedItems(pasteboard)
        if let first = dragged.first {
            return .items(ids: dragged.map(\.itemId), from: ViewScope(key: first.scopeKey) ?? .all)
        }
        let urls = ItemPasteboard.fileURLs(pasteboard)
        if urls.isEmpty { return nil }
        if lookedAt?.sequence != info.draggingSequenceNumber { lookedAt = (info.draggingSequenceNumber, urls.contains(where: ImportCoordinator.isFolder)) }
        return lookedAt?.folders == true ? .folders(urls) : .files(urls)
    }

    /// Maps the outline's proposal onto the sidebar's drop vocabulary. Top-level groups are the
    /// children of the 分组 section, so their gaps are child indexes of that header; the gaps between
    /// subgroups at any level are child indexes of their parent group, and the outline draws the
    /// insertion line at that level's indentation.
    private func dropTarget(item: SidebarNode?, childIndex index: Int) -> SidebarDropTarget {
        guard let item else { return .elsewhere }
        let onItem = index == NSOutlineViewDropOnItemIndex
        switch item.kind {
        case .groupsHeader:
            return .topLevelGap(index: onItem ? item.children.count : index)
        case .builtin(let scope):
            return onItem ? .builtin(scope) : .elsewhere
        case .group(let id):
            let ancestors = model?.snapshot.groupAncestors(id) ?? []
            if onItem { return .group(id: id, ancestors: ancestors) }
            return .childGap(parentId: id, ancestors: ancestors, index: index)
        case .tag(let id):
            return onItem ? .tag(id) : .elsewhere
        case .libraryHeader, .readingHeader, .tagsHeader:
            return .elsewhere
        }
    }
}
