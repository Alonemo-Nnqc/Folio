import AppKit
import FolioCore
import Quartz

/// Row objects for the item outline, cached by id so NSOutlineView keeps expansion across reloads.
final class ItemNode: NSObject {
    let id: String
    init(id: String) { self.id = id }
}

/// An item's note, listed under the item like one of its documents (open it, export it).
final class NoteNode: NSObject {
    let itemId: String
    init(itemId: String) { self.itemId = itemId }
}

final class FileNode: NSObject {
    let id: String
    let itemId: String
    init(id: String, itemId: String) {
        self.id = id
        self.itemId = itemId
    }
}

/// 参考文献（N） or 相关论文（N） under a paper: opens to the papers (REF-03).
final class LinkGroupNode: NSObject {
    let group: PaperLink.Group
    init(group: PaperLink.Group) { self.group = group }
}

/// A paper listed under another one's 参考文献 or 相关论文.
final class LinkNode: NSObject {
    let link: PaperLink
    init(link: PaperLink) { self.link = link }
}

/// Outline subclass for keyboard shortcuts and Quick Look (LIST-08/09, TRASH-02).
final class ItemOutlineView: NSOutlineView {
    weak var controller: ItemListController?

    /// 多选: a plain click adds the row to the selection or takes it out (the disclosure triangle still opens the row).
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        if controller?.model?.multiSelectMode == true, event.clickCount == 1, row >= 0,
           event.modifierFlags.intersection([.command, .shift]).isEmpty, !frameOfOutlineCell(atRow: row).contains(point) {
            window?.makeFirstResponder(self)
            if selectedRowIndexes.contains(row) {
                deselectRow(row)
            } else {
                selectRowIndexes(IndexSet(integer: row), byExtendingSelection: true)
            }
            return
        }
        super.mouseDown(with: event)
    }

    /// The arrow of a row; that of a row under a paper is below the paper's icon. (AppKit centres the arrow in a frame it is
    /// given here; by itself it draws it a little below the title's middle.)
    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        var frame = super.frameOfOutlineCell(atRow: row)
        guard !frame.isEmpty else { return frame }
        let level = level(forRow: row)
        if level > 0, let controller {
            let cell = frameOfCell(atColumn: column(withIdentifier: ItemColumn.title.identifier), row: row)
            frame.origin.x = cell.minX - indentationPerLevel + ItemListMetrics.iconLeading(level: level - 1, room: controller.ringRoom)
                + (ItemListMetrics.iconSize - frame.width) / 2
        }
        return frame
    }

    override func keyDown(with event: NSEvent) {
        let command = event.modifierFlags.contains(.command)
        if event.keyCode == 53, controller?.model?.multiSelectMode == true {   // Esc leaves 多选
            controller?.model?.multiSelectMode = false
            return
        }
        switch event.keyCode {
        case 36, 76: controller?.openSelection()                           // Return / Enter
        case 49: controller?.toggleQuickLook()                             // Space
        case 51, 117: controller?.model?.deleteSelection(command: command) // ⌫ / ⌦
        default: super.keyDown(with: event)
        }
    }

    /// Three-finger tap or force click (系统设置 ▸ 触控板 ▸ 查询与数据检测器): Quick Look the row under the
    /// pointer, as in Finder. On another row while the panel is open, the panel follows the new selection.
    override func quickLook(with event: NSEvent) {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else { return super.quickLook(with: event) }
        window?.makeFirstResponder(self)
        if selectedRowIndexes.contains(row) {
            controller?.toggleQuickLook()
            return
        }
        selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        if !(QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible) {
            controller?.toggleQuickLook()
        }
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        super.draggingExited(sender)
        controller?.model?.externalDropCount = 0
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        // No super call: NSOutlineView does not implement draggingEnded:, so super raises an
        // "unrecognized selector" exception inside AppKit's drag completion, which breaks every
        // later drag into this window.
        controller?.model?.externalDropCount = 0
        draggingDestinationFeedbackStyle = .gap
    }

    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = controller
            panel.delegate = controller
        }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
        }
    }
}

final class ItemListController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate,
    QLPreviewPanelDataSource, QLPreviewPanelDelegate, NSTextFieldDelegate {
    let outline = ItemOutlineView()
    weak var model: AppModel?
    private var itemNodes: [String: ItemNode] = [:]
    private var fileNodes: [String: FileNode] = [:]
    private var noteNodes: [String: NoteNode] = [:]
    private var linkGroupNodes: [PaperLink.Group: LinkGroupNode] = [:]
    private var linkNodes: [PaperLink: LinkNode] = [:]
    /// The note row chosen: the item is the selection, its note row is the row shown selected.
    private var selectedNoteItemId: String?
    private var rows: [ItemNode] = []
    private var lastRowIds: [String] = []
    private var lastFileLists: [String: [String]] = [:]
    private var lastExpandable: Set<String> = []
    private var lastNoted: Set<String> = []
    private var lastLinks: [PaperLink.Group: [String]] = [:]
    private var lastRingRoom = false
    private var expandedIds: Set<String> = []
    private var expandedLinkGroups: Set<PaperLink.Group> = []
    private var isApplyingModel = false
    private var lastSort: SortState?
    private var didInitialFit = false

    init(model: AppModel) {
        self.model = model
        super.init()
        configure()
    }

    // MARK: Setup

    private func configure() {
        outline.controller = self
        outline.dataSource = self
        outline.delegate = self
        outline.style = .inset
        outline.rowHeight = ItemListMetrics.rowHeight
        outline.intercellSpacing = NSSize(width: ItemListMetrics.columnSpacing, height: 0)
        outline.allowsMultipleSelection = true
        outline.allowsColumnReordering = true
        outline.allowsColumnResizing = true
        outline.usesAlternatingRowBackgroundColors = false
        // The columns always span the list's width (`ColumnFit`): when the list changes width, in the same layout pass, and
        // while a column's edge is dragged. AppKit's own drag gave all that a column lost to the last one, a blank at the end.
        outline.columnAutoresizingStyle = .noColumnAutoresizing
        let header = ItemHeaderView()
        header.dividers = { [weak self] in self?.dividers ?? [] }
        header.onResize = { [weak self] in self?.resizeColumn(at: $0, by: $1, ended: $2) }
        header.onFit = { [weak self] in self?.fitColumnToContent(at: $0) }
        EdgePointer.shared.add(header) { [weak header] in header?.dividerStrips ?? [] }
        header.frame = outline.headerView?.frame ?? NSRect(x: 0, y: 0, width: 100, height: 28)
        outline.headerView = header
        outline.indentationPerLevel = ItemListMetrics.indentation
        outline.autoresizesOutlineColumn = false
        outline.setAccessibilityIdentifier("itemList")

        // 出版物 right after the title; the rest in their declared order.
        for column in [ItemColumn.title, .venue] + ItemColumn.allCases.filter({ $0 != .title && $0 != .venue }) {
            let tableColumn = NSTableColumn(identifier: column.identifier)
            tableColumn.title = column.header
            tableColumn.width = column.defaultWidth
            tableColumn.minWidth = column.minimumWidth
            tableColumn.headerCell = ItemHeaderCell(textCell: column.header)
            tableColumn.resizingMask = []
            tableColumn.isHidden = !column.visibleByDefault
            tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: true)
            outline.addTableColumn(tableColumn)
            if column == .title { outline.outlineTableColumn = tableColumn }
        }
        restoreColumns()
        if let title = outline.tableColumn(withIdentifier: ItemColumn.title.identifier) { title.isHidden = false }

        let headerMenu = NSMenu()
        headerMenu.delegate = self
        headerMenu.identifier = NSUserInterfaceItemIdentifier("header")
        outline.headerView?.menu = headerMenu
        let rowMenu = NSMenu()
        rowMenu.delegate = self
        rowMenu.autoenablesItems = false
        outline.menu = rowMenu

        outline.target = self
        outline.doubleAction = #selector(doubleClicked)
        // File URLs are accepted here directly (not via SwiftUI's onDrop): the outline sits on top of the
        // hosting view, so AppKit delivers Finder drags to it.
        outline.registerForDraggedTypes([.folioItem, .fileURL])
        outline.setDraggingSourceOperationMask([.copy, .link, .move, .delete], forLocal: true)
        outline.setDraggingSourceOperationMask(.copy, forLocal: false)
        outline.draggingDestinationFeedbackStyle = .gap
    }

    // MARK: Model → view

    func update() {
        // Reloading the rows would end the rename.
        guard let model, renaming == nil else { return }
        let snapshot = model.snapshot
        let ids = model.rows
        let fileLists = Dictionary(uniqueKeysWithValues: ids.map { ($0, snapshot.filesByItem[$0] ?? []) })
        // A standalone file turning into an item keeps its id and file but gains a disclosure arrow; a paper's first note
        // gives it one more row.
        let expandable = Set(ids.filter { !childFiles($0).isEmpty || hasNote($0) || !linkGroups($0).isEmpty }), noted = Set(ids.filter(hasNote))
        var links: [PaperLink.Group: [String]] = [:]
        for id in ids { for group in linkGroups(id) { links[group] = snapshot.linked(id, as: group.kind) } }
        isApplyingModel = true
        defer { isApplyingModel = false }

        if ids != lastRowIds || fileLists != lastFileLists || expandable != lastExpandable || noted != lastNoted || links != lastLinks || ringRoom != lastRingRoom {
            rows = ids.map(itemNode)
            lastRowIds = ids
            lastFileLists = fileLists
            lastExpandable = expandable
            lastNoted = noted
            lastLinks = links
            lastRingRoom = ringRoom
            outline.reloadData()
            for node in rows where expandedIds.contains(node.id) && expandable.contains(node.id) {
                outline.expandItem(node)
                for group in linkGroups(node.id) where expandedLinkGroups.contains(group) { outline.expandItem(linkGroupNode(group)) }
            }
        } else {
            reloadVisibleRows()
        }
        applySortIndicator(model.currentSort)
        if let id = model.previewExpandRequest, let node = itemNodes[id] {
            model.previewExpandRequest = nil
            outline.expandItem(node)
        }
        if let group = model.expandRequest, links[group] != nil, let node = itemNodes[group.itemId] {
            outline.expandItem(node)
            outline.expandItem(linkGroupNode(group))
            // (Observed: written once the update that reads it is over.)
            DispatchQueue.main.async { [weak model] in if model?.expandRequest == group { model?.expandRequest = nil } }
        }
        restoreSelection(items: model.selectedItemIDs, files: model.selectedFileIDs)
        fitColumnsOnce()
    }

    /// The progress of running translations, in the rows showing them.
    func updateTranslationProgress(_ jobs: [String: TranslationCoordinator.JobState]) {
        let column = outline.column(withIdentifier: ItemColumn.title.identifier)
        guard column >= 0 else { return }
        for (id, job) in jobs {
            guard let node = itemNodes[id] else { continue }
            let row = outline.row(forItem: node)
            guard row >= 0, let cell = outline.view(atColumn: column, row: row, makeIfNecessary: false) as? TitleCell else { continue }
            cell.updateTranslation(stage: job.stage, fraction: job.fraction)
        }
    }

    /// On first layout, make every visible column fit.
    private func fitColumnsOnce() {
        guard !didInitialFit else { return }
        if let clip = outline.enclosingScrollView?.contentView, !observesClip {
            observesClip = true
            clip.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.fitColumns() }
            }
            NotificationCenter.default.addObserver(forName: NSTableView.columnDidMoveNotification, object: outline, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.columnMoved() }
            }
        }
        fitColumns()
    }

    private var observesClip = false
    private var isFitting = false
    /// What the user made of the columns: their order, which are hidden, and their widths.
    private struct ColumnLayout: Codable {
        var order: [String]
        var hidden: [String]
        var choice: ColumnFit.Choice
    }

    private static let layoutKey = "itemColumnLayout"
    /// UI tests (`-FolioUITesting YES`) neither read nor overwrite the user's column layout, unless it is what they test.
    private var keepsLayout: Bool {
        !UserDefaults.standard.bool(forKey: "FolioUITesting") || UserDefaults.standard.bool(forKey: "FolioColumnLayoutTesting")
    }
    private var hiddenByUser: Set<String> = []
    private var columnChoice = ColumnFit.Choice()
    /// The column shown last from the header's menu: it is not the one left out where there is no room for all.
    private var pinnedColumn: String?
    /// What the columns were last fitted to. Nothing moves while it is the same (after a drag, too).
    private var fitted: (width: Int, ids: Set<String>)?
    private var dragStart: [Int]?

    private func restoreColumns() {
        hiddenByUser = Set(ItemColumn.allCases.filter { !$0.visibleByDefault }.map(\.rawValue))
        guard keepsLayout else { return }
        if let data = UserDefaults.standard.data(forKey: Self.layoutKey), let layout = try? JSONDecoder().decode(ColumnLayout.self, from: data) {
            order(layout.order)
            hiddenByUser = Set(layout.hidden)
            columnChoice = layout.choice
        } else if let earlier = Self.earlierColumns() {
            order(earlier.map(\.id))
            hiddenByUser = Set(earlier.filter(\.hidden).map(\.id))
            let widths = Dictionary(earlier.map { ($0.id, $0.width) }) { first, _ in first }
            columnChoice = ColumnFit.choice(fromEarlier: widths, of: outline.tableColumns.map(fitColumn))
        }
        hiddenByUser.remove(ItemColumn.title.rawValue)
        for column in outline.tableColumns { column.isHidden = hiddenByUser.contains(column.identifier.rawValue) }
    }

    private func order(_ ids: [String]) {
        for (index, id) in ids.filter({ ItemColumn(rawValue: $0) != nil }).enumerated() {
            let from = outline.column(withIdentifier: NSUserInterfaceItemIdentifier(id))
            if from >= 0, from != index { outline.moveColumn(from, toColumn: index) }
        }
    }

    /// The columns as AppKit kept them for the versions before this layout. (Read here: turning AppKit's own keeping on to
    /// have it read them, and off again, deletes them.)
    private static func earlierColumns() -> [(id: String, width: Double, hidden: Bool)]? {
        let classes = [NSArray.self, NSDictionary.self, NSString.self, NSNumber.self]
        guard let data = UserDefaults.standard.data(forKey: "NSTableView Columns v3 FolioItemColumns"),
              let list = try? NSKeyedUnarchiver(forReadingFrom: data).decodeObject(of: classes, forKey: "Array") as? [[String: Any]] else { return nil }
        let columns = list.compactMap { entry in
            (entry["Identifier"] as? String).map { ($0, entry["Width"] as? Double ?? 0, entry["Hidden"] as? Bool ?? false) }
        }
        return columns.isEmpty ? nil : columns
    }

    private func saveColumns() {
        guard keepsLayout else { return }
        let layout = ColumnLayout(order: outline.tableColumns.map(\.identifier.rawValue), hidden: hiddenByUser.sorted(), choice: columnChoice)
        UserDefaults.standard.set(try? JSONEncoder().encode(layout), forKey: Self.layoutKey)
    }

    private func fitColumn(_ column: NSTableColumn) -> ColumnFit.Column {
        let kind = ItemColumn(rawValue: column.identifier.rawValue)
        return ColumnFit.Column(id: column.identifier.rawValue, minimum: Int(kind?.minimumWidth ?? 44), natural: Int(kind?.defaultWidth ?? 80),
                                elastic: kind?.isElastic ?? false)
    }

    private var visibleColumns: [NSTableColumn] { outline.tableColumns.filter { !$0.isHidden } }

    /// Makes the columns span the list exactly. Those there is no room for are left out while the list is that narrow.
    func fitColumns() {
        guard !isFitting, let clip = outline.enclosingScrollView?.contentView, clip.bounds.width > 100,
              let first = outline.tableColumns.firstIndex(where: { !$0.isHidden }) else { return }
        didInitialFit = true
        // The inset style's padding on each side (where the first column starts).
        let width = Int(clip.bounds.width - max(outline.rect(ofColumn: first).minX, 0) * 2), gap = Int(outline.intercellSpacing.width)
        let wanted = outline.tableColumns.filter { !hiddenByUser.contains($0.identifier.rawValue) }
        let shown = ColumnFit.shown(wanted.map(fitColumn), width: width, gap: gap, pinned: pinnedColumn), ids = Set(shown.map(\.id))
        if let fitted, fitted.width == width, fitted.ids == ids { return }
        isFitting = true
        defer { isFitting = false; updateLastColumn() }
        for column in outline.tableColumns where column.isHidden == ids.contains(column.identifier.rawValue) { column.isHidden.toggle() }
        setWidths(ColumnFit.fit(shown, room: width - gap * shown.count, choice: columnChoice))
        fitted = (width, ids)
    }

    private func setWidths(_ widths: [Int]) {
        for (column, width) in zip(visibleColumns, widths) where Int(column.width) != width || column.width != column.width.rounded() {
            // (AppKit would refuse one under the minimum: a list narrower than all of them together.)
            column.minWidth = CGFloat(min(fitColumn(column).minimum, width))
            column.width = CGFloat(width)
        }
    }

    /// The edges that can be dragged: every column's right one, but the last's, which is the list's.
    private var dividers: [(column: Int, x: CGFloat)] {
        guard let header = outline.headerView else { return [] }
        let visible = outline.tableColumns.indices.filter { !outline.tableColumns[$0].isHidden }
        return visible.dropLast().map { ($0, header.headerRect(ofColumn: $0).maxX) }
    }

    private func resizeColumn(at index: Int, by distance: CGFloat, ended: Bool) {
        let visible = visibleColumns, columns = visible.map(fitColumn)
        guard let place = visible.firstIndex(where: { $0 === outline.tableColumns[index] }) else { return }
        let start = dragStart ?? visible.map { Int($0.width) }
        dragStart = ended ? nil : start
        let widths = ColumnFit.resize(columns, from: start, at: place, by: Int(distance.rounded()))
        setWidths(widths)
        guard ended, widths != start else { return }
        columnChoice = ColumnFit.choice(after: widths, from: start, of: columns, room: start.reduce(0, +), choice: columnChoice)
        saveColumns()
    }

    /// An edge double-clicked: the column as wide as what it shows.
    private func fitColumnToContent(at index: Int) {
        let column = outline.tableColumns[index], rows = outline.rows(in: outline.visibleRect)
        let title = (column.title as NSString).size(withAttributes: [.font: column.headerCell.font ?? .systemFont(ofSize: NSFont.smallSystemFontSize)])
        // Beside the header's title: its margins and the sort arrow.
        var widest = title.width + 26
        for row in rows.location..<rows.location + rows.length where outline.item(atRow: row) is ItemNode {
            guard let cell = outline.view(atColumn: index, row: row, makeIfNecessary: false) as? any ContentSized else { continue }
            // (The title's cell begins after the disclosure arrow.)
            widest = max(widest, outline.frameOfCell(atColumn: index, row: row).minX - outline.rect(ofColumn: index).minX + cell.contentWidth)
        }
        let all = visibleColumns.map(\.width).reduce(0, +)
        resizeColumn(at: index, by: min(ceil(widest) + 4, all * 0.6) - column.width, ended: true)
    }

    private func columnMoved() {
        updateLastColumn()
        saveColumns()
    }

    /// The last column's right edge is the list's edge: no rule is drawn there.
    private func updateLastColumn() {
        let last = visibleColumns.last
        for column in outline.tableColumns { (column.headerCell as? ItemHeaderCell)?.isLast = column === last }
        outline.headerView?.needsDisplay = true
    }

    // MARK: Renaming a Markdown document (MD-01)

    private var renaming: (fileId: String, field: NSTextField, name: String)?
    private var cancelsRename = false

    /// The document's name edited in its row. False when it has none on screen.
    func beginRenaming(fileId: String) -> Bool {
        guard let model, let file = model.snapshot.files[fileId], file.isMarkdown, outline.window?.isKeyWindow == true else { return false }
        let own = model.snapshot.items[file.itemId]?.kind == .standalone
        let row = own ? outline.row(forItem: itemNodes[file.itemId]) : outline.row(forItem: fileNodes[fileId])
        guard row >= 0 else { return false }
        outline.scrollRowToVisible(row)
        let column = outline.column(withIdentifier: ItemColumn.title.identifier)
        guard let cell = outline.view(atColumn: column, row: row, makeIfNecessary: true) as? TitleCell else { return false }
        let name = model.snapshot.documentName(file)
        renaming = (fileId, cell.label, name)
        cancelsRename = false
        cell.label.stringValue = name
        cell.label.isEditable = true
        cell.label.delegate = self
        guard outline.window?.makeFirstResponder(cell.label) == true else {
            endRenaming()
            return false
        }
        cell.label.currentEditor()?.selectAll(nil)
        return true
    }

    private func endRenaming() {
        guard let (_, field, _) = renaming else { return }
        renaming = nil
        field.isEditable = false
        field.delegate = nil
        lastRowIds = []
        update()
        outline.window?.makeFirstResponder(outline)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let (fileId, field, name) = renaming, obj.object as? NSTextField === field else { return }
        let typed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cancelsRename, !typed.isEmpty, typed != name { model?.renameMarkdownFile(fileId, to: typed) }
        DispatchQueue.main.async { [weak self] in self?.endRenaming() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard renaming != nil, selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        cancelsRename = true
        control.window?.makeFirstResponder(outline)
        return true
    }

    /// Papers have their reading ring before their icon, or its place.
    var ringRoom: Bool {
        guard let model else { return false }
        return model.settings.showReadingRings && !model.multiSelectMode && model.sidebarSelection != .trash
    }

    /// The ring of a paper in its row (设置 ▸ 通用 ▸ 在列表中显示阅读进度环). Choosing rows shows check circles instead.
    private func showRing(of item: Item, in cell: TitleCell) {
        guard let model else { return }
        let shown = model.settings.showReadingRings && !model.multiSelectMode && !item.isTrashed
        let status = shown && model.snapshot.tracksReading(item) ? item.readStatus : nil
        cell.showRing(status, fraction: model.readingProgress[item.id]?.fraction ?? 0, room: shown) { [weak model] in
            model?.setReadStatus($0, on: [item.id])
        }
    }

    /// The rings on screen, after a paper was read further (no row is reloaded).
    func updateReadingProgress() {
        guard let model else { return }
        let title = outline.column(withIdentifier: ItemColumn.title.identifier)
        let status = outline.column(withIdentifier: ItemColumn.readStatus.identifier)
        let visible = outline.rows(in: outline.visibleRect)
        guard visible.length > 0 else { return }
        for row in visible.location..<visible.location + visible.length {
            guard let node = outline.item(atRow: row) as? ItemNode, let item = model.snapshot.items[node.id], item.readStatus == .reading else { continue }
            if title >= 0, let cell = outline.view(atColumn: title, row: row, makeIfNecessary: false) as? TitleCell { showRing(of: item, in: cell) }
            if status >= 0, let cell = outline.view(atColumn: status, row: row, makeIfNecessary: false) as? TextCell {
                cell.configure(CellText.readStatus(.reading, fraction: model.readingProgress[item.id]?.fraction ?? 0))
            }
        }
    }

    /// The check circles of the rows on screen, after the selection changed (多选).
    func updateChecks() {
        guard let model else { return }
        let column = outline.column(withIdentifier: ItemColumn.title.identifier)
        let visible = outline.rows(in: outline.visibleRect)
        guard column >= 0, visible.length > 0 else { return }
        for row in visible.location..<visible.location + visible.length {
            guard let node = outline.item(atRow: row) as? ItemNode,
                  let cell = outline.view(atColumn: column, row: row, makeIfNecessary: false) as? TitleCell else { continue }
            cell.showCheck(model.selectedItemIDs.contains(node.id))
        }
    }

    private func reloadVisibleRows() {
        let visible = outline.rows(in: outline.visibleRect)
        guard visible.length > 0 else { return }
        outline.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<visible.location + visible.length),
                           columnIndexes: IndexSet(integersIn: 0..<outline.numberOfColumns))
    }

    private func applySortIndicator(_ sort: SortState) {
        guard sort != lastSort else { return }
        lastSort = sort
        defer { outline.headerView?.needsDisplay = true }
        if let column = sort.column,
           let itemColumn = ItemColumn.allCases.first(where: { $0.sortColumn == column }) {
            outline.sortDescriptors = [NSSortDescriptor(key: itemColumn.rawValue, ascending: sort.ascending)]
        } else {
            outline.sortDescriptors = []
        }
    }

    private func restoreSelection(items: Set<String>, files: Set<String>) {
        var indexes = IndexSet()
        for id in items { let row = outline.row(forItem: itemNodes[id]); if row >= 0 { indexes.insert(row) } }
        for id in files { let row = outline.row(forItem: fileNodes[id]); if row >= 0 { indexes.insert(row) } }
        if let noted = selectedNoteItemId, files.isEmpty, items == [noted], let node = noteNodes[noted] {
            let row = outline.row(forItem: node)
            if row >= 0 { indexes = [row] }
        }
        if let model, files.isEmpty {
            // (The papers themselves may be listed too: the rows chosen are the ones under the paper.)
            var linked = IndexSet()
            if let group = model.selectedLinkGroup, items == [group.itemId] {
                let row = outline.row(forItem: linkGroupNodes[group])
                if row >= 0 { linked = [row] }
            } else if !model.selectedLinks.isEmpty, items == Set(model.selectedLinks.map(\.relatedId)) {
                for link in model.selectedLinks { let row = outline.row(forItem: linkNodes[link]); if row >= 0 { linked.insert(row) } }
            }
            if !linked.isEmpty { indexes = linked }
        }
        if indexes != outline.selectedRowIndexes { outline.selectRowIndexes(indexes, byExtendingSelection: false) }
        if let model, let id = model.revealedItemId, items.contains(id) {
            let row = outline.row(forItem: itemNodes[id])
            if row >= 0 {
                outline.scrollRowToVisible(row)
                model.revealedItemId = nil
            }
        }
    }

    private func itemNode(_ id: String) -> ItemNode {
        if let node = itemNodes[id] { return node }
        let node = ItemNode(id: id)
        itemNodes[id] = node
        return node
    }

    private func fileNode(_ id: String, itemId: String) -> FileNode {
        if let node = fileNodes[id], node.itemId == itemId { return node }
        let node = FileNode(id: id, itemId: itemId)
        fileNodes[id] = node
        return node
    }

    private func noteNode(_ itemId: String) -> NoteNode {
        if let node = noteNodes[itemId] { return node }
        let node = NoteNode(itemId: itemId)
        noteNodes[itemId] = node
        return node
    }

    private func linkGroupNode(_ group: PaperLink.Group) -> LinkGroupNode {
        if let node = linkGroupNodes[group] { return node }
        let node = LinkGroupNode(group: group)
        linkGroupNodes[group] = node
        return node
    }

    private func linkNode(_ link: PaperLink) -> LinkNode {
        if let node = linkNodes[link] { return node }
        let node = LinkNode(link: link)
        linkNodes[link] = node
        return node
    }

    // MARK: Data source

    /// The rows a paper's references and related papers are listed under: only those that have any.
    private func linkGroups(_ itemId: String) -> [PaperLink.Group] {
        guard let snapshot = model?.snapshot else { return [] }
        return RelationKind.allCases.filter { !snapshot.linked(itemId, as: $0).isEmpty }.map { .init(itemId: itemId, kind: $0) }
    }

    /// The files listed under an item (a standalone file is the item itself).
    private func childFiles(_ itemId: String) -> [String] {
        guard let model, model.snapshot.items[itemId]?.kind == .regular else { return [] }
        return model.snapshot.filesByItem[itemId] ?? []
    }

    private func hasNote(_ itemId: String) -> Bool { model?.snapshot.notedItems.contains(itemId) ?? false }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if let node = item as? ItemNode { return childFiles(node.id).count + (hasNote(node.id) ? 1 : 0) + linkGroups(node.id).count }
        if let node = item as? LinkGroupNode { return model?.snapshot.linked(node.group.itemId, as: node.group.kind).count ?? 0 }
        return item == nil ? rows.count : 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let node = item as? ItemNode {
            let files = childFiles(node.id)
            if index < files.count { return fileNode(files[index], itemId: node.id) }
            let index = index - files.count
            if hasNote(node.id) { return index == 0 ? noteNode(node.id) : linkGroupNode(linkGroups(node.id)[index - 1]) }
            return linkGroupNode(linkGroups(node.id)[index])
        }
        if let node = item as? LinkGroupNode {
            let papers = model?.snapshot.linked(node.group.itemId, as: node.group.kind) ?? []
            return linkNode(PaperLink(itemId: node.group.itemId, kind: node.group.kind, relatedId: papers[index]))
        }
        return rows[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        if item is LinkGroupNode { return true }
        guard let node = item as? ItemNode else { return false }
        return lastExpandable.contains(node.id)
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        if let node = notification.userInfo?["NSObject"] as? ItemNode { expandedIds.insert(node.id) }
        if let node = notification.userInfo?["NSObject"] as? LinkGroupNode { expandedLinkGroups.insert(node.group) }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        if let node = notification.userInfo?["NSObject"] as? ItemNode { expandedIds.remove(node.id) }
        if let node = notification.userInfo?["NSObject"] as? LinkGroupNode { expandedLinkGroups.remove(node.group) }
    }

    // MARK: Cells

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let model, let identifier = tableColumn?.identifier, let column = ItemColumn(rawValue: identifier.rawValue) else {
            return nil
        }
        let snapshot = model.snapshot
        if let note = item as? NoteNode {
            guard column == .title else { return nil }
            let cell = make(TitleCell.self, TitleCell.identifier)
            cell.configureNote(preview: Self.notePreview(model, itemId: note.itemId))
            cell.indent(level: 1, room: ringRoom)
            return cell
        }
        if let fileNode = item as? FileNode {
            guard column == .title, let file = snapshot.files[fileNode.id] else { return nil }
            let cell = make(TitleCell.self, TitleCell.identifier)
            cell.configureFile(file, label: model.label(of: file), url: model.fileURL(file),
                               isDefault: snapshot.items[fileNode.itemId]?.defaultFileId == file.id)
            cell.indent(level: 1, room: ringRoom)
            return cell
        }
        if let node = item as? LinkGroupNode {
            guard column == .title else { return nil }
            let cell = make(TitleCell.self, TitleCell.identifier)
            cell.configureLinkGroup(node.group.kind, count: snapshot.linked(node.group.itemId, as: node.group.kind).count)
            cell.indent(level: 1, room: ringRoom)
            return cell
        }
        if let node = item as? LinkNode {
            guard column == .title, let paper = snapshot.items[node.link.relatedId] else { return nil }
            let cell = make(TitleCell.self, TitleCell.identifier)
            cell.configureLink(paper, hasFile: !(snapshot.filesByItem[paper.id] ?? []).isEmpty)
            cell.indent(level: 2, room: ringRoom)
            return cell
        }
        guard let node = item as? ItemNode, let entry = snapshot.items[node.id] else { return nil }
        switch column {
        case .title:
            let cell = make(TitleCell.self, TitleCell.identifier)
            let origin = entry.originItemId.flatMap { snapshot.items[$0]?.title }
            let job = model.translations.currentJob(of: entry.id)
            let translation = job.map { (stage: $0.stage, fraction: $0.fraction) }
            // 设置 ▸ 通用 ▸ 显示“已翻译”标签 off: no badge (the files are still listed under the paper).
            let translations = model.settings.showTranslatedBadge
                ? snapshot.files(of: entry.id).filter { $0.translationKind != nil }.map(model.label(of:)) : []
            cell.configureItem(entry, fileURL: model.defaultFile(of: entry.id).map(model.fileURL), origin: origin,
                               hasNote: snapshot.notedItems.contains(entry.id), translation: translation,
                               translations: translations)
            showRing(of: entry, in: cell)
            cell.showCheck(model.multiSelectMode ? model.selectedItemIDs.contains(entry.id) : nil)
            return cell
        case .tags:
            let cell = make(TagsCell.self, TagsCell.identifier)
            cell.chips.tags = snapshot.tags(of: entry.id)
            return cell
        case .readStatus:
            let cell = make(TextCell.self, TextCell.identifier)
            cell.configure(snapshot.tracksReading(entry)
                ? CellText.readStatus(entry.readStatus, fraction: model.readingProgress[entry.id]?.fraction ?? 0) : NSAttributedString(string: ""))
            return cell
        case .rating:
            let cell = make(TextCell.self, TextCell.identifier)
            cell.configure(CellText.rating(entry.rating))
            return cell
        case .journalRank:
            let cell = make(JournalRankCell.self, JournalRankCell.identifier)
            cell.configure(snapshot.journalMetrics(for: entry))
            return cell
        case .venue:
            let cell = make(VenueCell.self, VenueCell.identifier)
            cell.badges.configure(venue: VenueCatalog.venue(of: entry), metrics: snapshot.journalMetrics(for: entry))
            return cell
        case .impactFactor:
            let cell = make(TextCell.self, TextCell.identifier)
            cell.configure(CellText.impactFactor(snapshot.journalMetrics(for: entry)?.impactFactor))
            return cell
        case .dateAdded, .dateModified:
            let cell = make(TextCell.self, TextCell.identifier)
            let dates = ItemColumn.listDates(column == .dateAdded ? entry.dateAdded : entry.dateModified)
            cell.configure(choices: dates.choices, samples: dates.samples)
            return cell
        default:
            let cell = make(TextCell.self, TextCell.identifier)
            cell.configure(column.text(for: entry, snapshot: snapshot))
            return cell
        }
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        outlineView.makeView(withIdentifier: Self.rowViewIdentifier, owner: nil) as? SelectionRowView
            ?? { let row = SelectionRowView(); row.identifier = Self.rowViewIdentifier; return row }()
    }

    private static let rowViewIdentifier = NSUserInterfaceItemIdentifier("SelectionRow")

    private func make<T: NSTableCellView>(_ type: T.Type, _ identifier: NSUserInterfaceItemIdentifier) -> T {
        outline.makeView(withIdentifier: identifier, owner: nil) as? T ?? T(frame: .zero)
    }

    // MARK: Selection

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isApplyingModel, let model else { return }
        var items = Set<String>(), files = Set<String>()
        var note: String?
        var links = Set<PaperLink>(), linkGroup: PaperLink.Group?
        for row in outline.selectedRowIndexes {
            switch outline.item(atRow: row) {
            case let node as ItemNode: items.insert(node.id)
            case let node as FileNode: files.insert(node.id)
            case let node as NoteNode:
                items.insert(node.itemId)
                note = node.itemId
            case let node as LinkGroupNode: linkGroup = node.group
            case let node as LinkNode: links.insert(node.link)
            default: break
            }
        }
        // Papers under a paper are chosen by themselves: what is done with rows of both kinds is done with the list's own.
        if !items.isEmpty || !files.isEmpty { links = []; linkGroup = nil }
        if !links.isEmpty { items = Set(links.map(\.relatedId)); linkGroup = nil }
        if let linkGroup { items = [linkGroup.itemId] }
        model.selectedLinks = links
        model.selectedLinkGroup = linkGroup
        selectedNoteItemId = outline.selectedRowIndexes.count == 1 ? note : nil
        // The note row shows the note in the inspector.
        if selectedNoteItemId != nil { model.inspectorTab = .notes }
        model.selectedItemIDs = items
        model.selectedFileIDs = files
        if model.multiSelectMode { updateChecks() }
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().reloadData()
        }
    }

    // MARK: Sorting (LIST-06)

    func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !isApplyingModel, let model else { return }
        guard let descriptor = outlineView.sortDescriptors.first, let key = descriptor.key,
              let column = ItemColumn(rawValue: key) else {
            model.setSort(.manual)
            return
        }
        let sort = SortState(column: column.sortColumn, ascending: descriptor.ascending)
        lastSort = sort
        model.setSort(sort)
    }

    // MARK: Opening

    @objc private func doubleClicked() {
        guard outline.clickedRow >= 0 else { return }
        // ⌥ double-click opens the paper in a background tab (READER-01).
        open(row: outline.clickedRow, inBackground: NSEvent.modifierFlags.contains(.option))
    }

    func openSelection() {
        for row in outline.selectedRowIndexes { open(row: row, inBackground: false) }
    }

    private func open(row: Int, inBackground: Bool) {
        guard let model else { return }
        switch outline.item(atRow: row) {
        case let node as ItemNode:
            if let file = model.defaultFile(of: node.id) {
                model.open(fileId: file.id, inBackground: inBackground)
            } else {
                model.open(itemId: node.id)
            }
        case let node as FileNode: model.open(fileId: node.id, inBackground: inBackground)
        case let node as NoteNode: model.openNote(itemId: node.itemId)
        case let node as LinkGroupNode:
            if outline.isItemExpanded(node) { outline.animator().collapseItem(node) } else { outline.animator().expandItem(node) }
        case let node as LinkNode:
            if let file = model.defaultFile(of: node.link.relatedId) {
                model.open(fileId: file.id, inBackground: inBackground)
            } else {
                model.open(itemId: node.link.relatedId)
            }
        default: break
        }
    }

    /// The first words of a note, after 笔记 in its row.
    static func notePreview(_ model: AppModel, itemId: String) -> String {
        let text = (try? model.library.note(for: itemId)) ?? ""
        let line = text.split(separator: "\n").lazy.map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return String(line.replacingOccurrences(of: #"^(#+|[-*+>]|\d+[.)]|- \[[ xX]\])\s*"#, with: "", options: .regularExpression).prefix(60))
    }

    // MARK: Quick Look (LIST-09)

    func toggleQuickLook() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible { panel.orderOut(nil) } else { panel.makeKeyAndOrderFront(nil) }
    }

    /// Markdown (documents and notes) is set as in the editor: the system would show its bare text, if anything.
    private var previewItems: [any QLPreviewItem] {
        guard let model else { return [] }
        func note(_ itemId: String) -> (any QLPreviewItem)? {
            guard let text = try? model.library.note(for: itemId), !text.isEmpty else { return nil }
            let title = model.snapshot.items[itemId]?.title ?? ""
            return MarkdownPreviewItem.item(key: "note-\(itemId)", title: String(localized: "笔记：\(title)"), text: text, base: MarkdownPictures.folder)
        }
        func document(_ file: FileRecord) -> any QLPreviewItem {
            let url = model.fileURL(file)
            if file.isMarkdown, let text = try? String(contentsOf: url, encoding: .utf8),
               let item = MarkdownPreviewItem.item(key: file.id, title: file.fileName, text: text, base: url.deletingLastPathComponent()) { return item }
            return url as NSURL
        }
        return outline.selectedRowIndexes.compactMap { row in
            switch outline.item(atRow: row) {
            case let node as ItemNode: model.defaultFile(of: node.id).map(document) ?? note(node.id)
            case let node as FileNode: model.snapshot.files[node.id].map(document)
            case let node as NoteNode: note(node.itemId)
            case let node as LinkNode: model.defaultFile(of: node.link.relatedId).map(document)
            default: nil
            }
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewItems.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let items = previewItems
        return items.indices.contains(index) ? items[index] : nil
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        if event.type == .keyDown, event.keyCode == 49 {
            panel.orderOut(nil)
            return true
        }
        return false
    }

    // MARK: Menus

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let model else { return }
        if menu.identifier?.rawValue == "header" {
            buildHeaderMenu(menu)
            return
        }
        let clicked = outline.clickedRow
        guard clicked >= 0 else {
            buildBlankMenu(menu, trash: model.sidebarSelection == .trash)
            return
        }
        if let note = outline.item(atRow: clicked) as? NoteNode {
            outline.selectRowIndexes([clicked], byExtendingSelection: false)
            let itemId = note.itemId
            let open = NSMenuItem.closure(String(localized: "在标签页中打开")) { [weak model] in model?.openNote(itemId: itemId) }
            open.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
            let export = NSMenuItem.closure(String(localized: "导出笔记…")) { [weak model] in model?.exportNote(itemId: itemId) }
            export.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
            menu.addItem(open)
            menu.addItem(export)
            return
        }
        // Right-clicking outside the selection acts on the clicked row only.
        if !outline.selectedRowIndexes.contains(clicked) {
            outline.selectRowIndexes([clicked], byExtendingSelection: false)
        }
        if let node = outline.item(atRow: clicked) as? LinkGroupNode {
            outline.selectRowIndexes([clicked], byExtendingSelection: false)
            let context = ItemMenuContext(scope: model.sidebarSelection, itemIds: [node.group.itemId])
            ItemMenuBuilder.populate(menu, with: ItemMenuBuilder.linkEntries(canFind: model.snapshot.items[node.group.itemId]?.kind == .regular) + [.separator, ItemMenuBuilder.graphEntry],
                                     snapshot: model.snapshot) { [weak self] command in
                (self?.outline.window?.windowController as? FolioWindowController)?.perform(command, context: context)
            }
            return
        }
        if let node = outline.item(atRow: clicked) as? LinkNode {
            let chosen = outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? LinkNode)?.link }
            buildLinkMenu(menu, for: chosen.isEmpty ? [node.link] : chosen)
            return
        }
        var context = ItemMenuContext(scope: model.sidebarSelection, itemIds: [], fileId: nil)
        if let file = outline.item(atRow: clicked) as? FileNode {
            context.fileId = file.id
        } else {
            context.itemIds = outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? ItemNode)?.id }
        }
        let fileId = context.fileId ?? (context.itemIds.count == 1 ? model.defaultFile(of: context.itemIds[0])?.id : nil)
        if let fileId, let file = model.snapshot.files[fileId] {
            context.openWithApps = FolioWindowController.apps(toOpen: model.fileURL(file))
        }
        context.translatingItemIds = model.translations.activeItemIds
        let entries = ItemMenuBuilder.entries(for: context, snapshot: model.snapshot, groups: model.groupsForMenus)
        ItemMenuBuilder.populate(menu, with: entries, snapshot: model.snapshot) { [weak self] command in
            (self?.outline.window?.windowController as? FolioWindowController)?.perform(command, context: context)
        }
    }

    /// Papers under another one's 参考文献 or 相关论文: opening them, and taking the link away.
    private func buildLinkMenu(_ menu: NSMenu, for links: [PaperLink]) {
        guard let model else { return }
        func add(_ title: String, _ symbol: String, _ action: @escaping () -> Void) {
            let item = NSMenuItem.closure(title, action)
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        add(String(localized: "打开"), "arrow.up.forward.app") { links.forEach { model.open(itemId: $0.relatedId) } }
        if links.count == 1, let link = links.first {
            if model.defaultFile(of: link.relatedId) != nil { add(String(localized: "快速查看"), "eye") { [weak self] in self?.toggleQuickLook() } }
            add(String(localized: "在文献库中显示"), "scope") { model.revealInLibrary(itemId: link.relatedId) }
            add(String(localized: "显示关联图"), PaperGraphCoordinator.symbol) { model.graphs.show(.paper(link.relatedId)) }
        }
        menu.addItem(.separator())
        add(String(localized: "移除关联"), "minus.circle") { model.unlink(Set(links)) }
    }

    /// The list's empty space: what can be added here (as the 添加 button and the 文件 menu offer), and selecting.
    private func buildBlankMenu(_ menu: NSMenu, trash: Bool) {
        outline.deselectAll(nil)
        func add(_ title: String, _ action: Selector, _ symbol: String?) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            menu.addItem(item)
        }
        if trash {
            add(String(localized: "清空回收站…"), #selector(LibraryWindowController.emptyTrash(_:)), "trash")
            return
        }
        add(String(localized: "添加文件…"), #selector(LibraryWindowController.addFiles(_:)), "doc.badge.plus")
        add(String(localized: "通过标识符添加…"), #selector(LibraryWindowController.addByIdentifier(_:)), "number")
        add(String(localized: "新建 Markdown 文档"), #selector(LibraryWindowController.newMarkdownDocument(_:)), "doc.richtext")
        menu.addItem(.separator())
        add(String(localized: "新建分组"), #selector(LibraryWindowController.newGroup(_:)), "folder.badge.plus")
        add(String(localized: "新建标签…"), #selector(LibraryWindowController.newTag(_:)), "tag")
        menu.addItem(.separator())
        add(String(localized: "导入 BibTeX / RIS…"), #selector(LibraryWindowController.importReferences(_:)), "square.and.arrow.down")
        add(String(localized: "从 Zotero 导入…"), #selector(LibraryWindowController.importFromZotero(_:)), "books.vertical")
        menu.addItem(.separator())
        menu.addItem(NSMenuItem.closure(String(localized: "全选")) { [weak self] in self?.outline.selectAll(nil) })
        add(String(localized: "多选"), #selector(LibraryWindowController.toggleMultiSelect(_:)), "checklist")
    }

    private func buildHeaderMenu(_ menu: NSMenu) {
        for column in ItemColumn.allCases where column != .title {
            guard let tableColumn = outline.tableColumn(withIdentifier: column.identifier) else { continue }
            let id = column.rawValue
            let item = NSMenuItem.closure(column.header) { [weak self] in
                guard let self else { return }
                // A column shown makes room for itself from the others.
                if hiddenByUser.remove(id) != nil { pinnedColumn = id } else { hiddenByUser.insert(id) }
                refitColumns()
            }
            // (One left out for want of room is still one the user shows.)
            item.state = hiddenByUser.contains(tableColumn.identifier.rawValue) ? .off : .on
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem.closure(String(localized: "恢复默认列宽")) { [weak self] in
            self?.columnChoice = ColumnFit.Choice()
            self?.refitColumns()
        })
    }

    private func refitColumns() {
        fitted = nil
        fitColumns()
        saveColumns()
    }

    // MARK: Drag source (DND-03/06)

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard let model else { return nil }
        switch item {
        case let node as ItemNode:
            let url = model.defaultFile(of: node.id).map(model.fileURL)
            return ItemPasteboard.writer(itemId: node.id, scope: model.sidebarSelection, fileURL: url)
        case let node as FileNode:
            return model.snapshot.files[node.id].map { model.fileURL($0) as NSURL }
        case let node as LinkNode:
            return model.defaultFile(of: node.link.relatedId).map { model.fileURL($0) as NSURL }
        default:
            return nil
        }
    }

    // MARK: Drop target: reordering (DND-04) and files from Finder (DND-01)

    private func dropDecision(_ info: any NSDraggingInfo) -> ListDropDecision {
        guard let model else { return .reject }
        return ListDropRules.decide(hasFolioItems: !ItemPasteboard.draggedItems(info.draggingPasteboard).isEmpty,
                                    fromThisList: info.draggingSource as? NSOutlineView === outline,
                                    fileCount: ItemPasteboard.fileURLs(info.draggingPasteboard).count,
                                    isSearching: model.search.isActive, scope: model.sidebarSelection)
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        guard let model else { return [] }
        switch dropDecision(info) {
        case .reject:
            model.externalDropCount = 0
            return []
        case .importFiles:
            // The whole list is the target; the glass overlay replaces the table's own highlight.
            outlineView.draggingDestinationFeedbackStyle = .none
            outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
            let urls = ItemPasteboard.fileURLs(info.draggingPasteboard)
            if model.externalDropCount != urls.count {
                model.externalDropHasFolders = urls.contains(where: ImportCoordinator.isFolder)
                model.externalDropCount = urls.count
            }
            return .copy
        case .reorder:
            outlineView.draggingDestinationFeedbackStyle = .gap
        }
        var target = index
        if let node = item as? ItemNode {
            // Dropping on or inside an item: retarget to the gap above it.
            target = rows.firstIndex(of: node) ?? rows.count
        } else if item != nil {
            return []
        }
        if item != nil || index == NSOutlineViewDropOnItemIndex {
            outlineView.setDropItem(nil, dropChildIndex: max(target, 0))
        }
        return .move
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard let model else { return false }
        if dropDecision(info) == .importFiles {
            model.externalDropCount = 0
            model.importer.importFiles(ItemPasteboard.fileURLs(info.draggingPasteboard), toGroup: model.sidebarSelection.groupId)
            return true
        }
        let ids = ItemPasteboard.draggedItems(info.draggingPasteboard).map(\.itemId)
        guard !ids.isEmpty else { return false }
        model.moveItems(ids, toIndex: index < 0 ? rows.count : index)
        return true
    }
}
