import AppKit
import FolioCore
import UniformTypeIdentifiers

/// User-facing operations. Each one reports failures through a toast or alert instead of throwing.
extension AppModel {
    func perform(_ what: String = String(localized: "操作失败"), _ body: () throws -> Void) {
        do {
            try body()
        } catch {
            toasts.show(String(localized: "\(what)：\(error.localizedDescription)"), systemImage: "exclamationmark.triangle")
        }
    }

    // MARK: Groups

    func createGroup(parentId: String? = nil) {
        let siblings = parentId.map { snapshot.childGroups[$0] ?? [] } ?? snapshot.topLevelGroups
        let names = Set(siblings.compactMap { snapshot.groupsById[$0]?.name.lowercased() })
        var name = String(localized: "未命名分组")
        var index = 2
        while names.contains(name.lowercased()) {
            name = String(localized: "未命名分组 \(index)")
            index += 1
        }
        perform(String(localized: "无法创建分组")) {
            let group = try library.createGroup(name: name, parentId: parentId)
            groupPendingRename = group.id
            sidebarSelection = .group(group.id)
        }
    }

    /// Returns false (and explains why) when the name is rejected so the editor can stay open.
    @discardableResult
    func renameGroup(_ id: String, to name: String) -> Bool {
        do {
            try library.renameGroup(id, to: name)
            return true
        } catch {
            NSSound.beep()
            toasts.show(error.localizedDescription, systemImage: "exclamationmark.triangle")
            return false
        }
    }

    func confirmDeleteGroup(_ id: String) {
        guard let group = snapshot.groupsById[id] else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "删除分组「\(group.name)」？")
        let hasChildren = !snapshot.groupDescendants(id).isEmpty
        alert.informativeText = (hasChildren ? String(localized: "其中的子分组也会一并删除。") : "")
            + String(localized: "分组中的条目会保留在文库中；如需同时删除条目，请选择「同时将条目移到回收站」。")
        alert.addButton(withTitle: String(localized: "删除分组"))
        alert.addButton(withTitle: String(localized: "同时将条目移到回收站"))
        alert.addButton(withTitle: String(localized: "取消"))
        alert.buttons[0].hasDestructiveAction = true
        runAlert(alert) { [weak self] response in
            guard let self else { return }
            switch response {
            case .alertFirstButtonReturn: self.perform { try self.library.deleteGroup(id, trashItems: false) }
            case .alertSecondButtonReturn: self.perform { try self.library.deleteGroup(id, trashItems: true) }
            default: break
            }
        }
    }

    /// Group icon colour (nil = accent colour).
    func setGroupColor(_ id: String, colorHex: String?) {
        perform(String(localized: "无法设置颜色")) { try library.setGroupColor(id, colorHex: colorHex) }
    }

    func moveGroup(_ id: String, toParent parentId: String?, index: Int) {
        perform(String(localized: "无法移动分组")) { try library.moveGroup(id, toParent: parentId, index: index) }
    }

    // MARK: Membership

    func addItems(_ ids: [String], toGroup groupId: String) {
        guard let group = snapshot.groupsById[groupId], !ids.isEmpty else { return }
        perform(String(localized: "无法添加到分组")) {
            let result = try library.addItems(ids, toGroup: groupId, includeSubgroups: settings.includeSubgroupItems)
            if result.added.isEmpty {
                toasts.show(String(localized: "「\(group.name)」中已有该条目"), systemImage: "checkmark.circle")
            } else if !result.alreadyPresent.isEmpty {
                toasts.show(String(localized: "已添加 \(result.added.count) 项到「\(group.name)」，\(result.alreadyPresent.count) 项已存在"),
                            systemImage: "folder.badge.plus")
            } else {
                toasts.show(String(localized: "已添加到「\(group.name)」"), systemImage: "folder.badge.plus")
            }
        }
    }

    func removeFromCurrentGroup(_ ids: [String]) {
        guard let groupId = sidebarSelection.groupId else { return }
        perform { try library.removeItems(ids, fromGroup: groupId, includeSubgroups: settings.includeSubgroupItems) }
    }

    // MARK: Trash

    func trashItems(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        perform(String(localized: "无法删除")) { try library.trashItems(ids) }
    }

    func trashFiles(_ fileIds: [String]) {
        guard !fileIds.isEmpty else { return }
        perform(String(localized: "无法删除文件")) { try library.trashFiles(fileIds) }
    }

    func restoreItems(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        perform(String(localized: "无法恢复")) {
            try library.restoreItems(ids)
            toasts.show(ids.count == 1 ? String(localized: "已恢复") : String(localized: "已恢复 \(ids.count) 项"), systemImage: "arrow.uturn.backward")
        }
    }

    func confirmPurge(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = ids.count == 1 ? String(localized: "彻底删除这一项？") : String(localized: "彻底删除这 \(ids.count) 项？")
        alert.informativeText = String(localized: "文件会从 Folio 文献库中彻底删除，此操作无法撤销。")
        alert.addButton(withTitle: String(localized: "彻底删除"))
        alert.addButton(withTitle: String(localized: "取消"))
        alert.buttons[0].hasDestructiveAction = true
        runAlert(alert) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            self.perform(String(localized: "无法删除")) { try self.library.purgeItems(ids) }
        }
    }

    func confirmEmptyTrash() {
        let count = counts[.trash] ?? 0
        guard count > 0 else {
            toasts.show(String(localized: "回收站是空的"), systemImage: "trash")
            return
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "清空回收站？")
        alert.informativeText = String(localized: "回收站中的 \(count) 项会被彻底删除，此操作无法撤销。")
        alert.addButton(withTitle: String(localized: "清空回收站"))
        alert.addButton(withTitle: String(localized: "取消"))
        alert.buttons[0].hasDestructiveAction = true
        runAlert(alert) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            self.perform(String(localized: "无法清空回收站")) { try self.library.emptyTrash() }
        }
    }

    /// Routes ⌫ / ⌘⌫ according to TRASH-02.
    func deleteSelection(command: Bool) {
        let items = Array(selectedItemIDs)
        let files = Array(selectedFileIDs)
        if sidebarSelection == .trash {
            confirmPurge(items)
            return
        }
        trashFiles(files)
        if isUserGroupSelected && !command {
            removeFromCurrentGroup(items)
        } else {
            trashItems(items)
        }
    }

    // MARK: Files

    func setDefaultFile(_ fileId: String) {
        perform { try library.setDefaultFile(fileId) }
    }

    /// How a file is opened: as chosen in Settings, or explicitly from "打开方式 ▸" (OPEN-01/04).
    enum OpenMode: Equatable {
        case setting, reader, preview, app(URL)
    }

    /// Opens the default file of an item (LIST-08, OPEN-03), or its web page when it has no file.
    func open(itemId: String, mode: OpenMode = .setting) {
        guard let item = snapshot.items[itemId] else { return }
        if let file = defaultFile(of: itemId) {
            open(fileId: file.id, mode: mode)
        } else if let url = webURL(for: item) {
            FileOpener.open(web: url)
        }
    }

    func open(fileId: String, mode: OpenMode = .setting, inBackground: Bool = false) {
        guard let file = snapshot.files[fileId] else { return }
        let url = fileURL(file)
        var resolved = mode
        if resolved == .setting {
            switch settings.openWith {
            case .folio: resolved = file.isPDF ? .reader : .setting
            case .preview: resolved = file.isPDF ? .preview : .setting
            case .custom where !settings.openWithAppPath.isEmpty: resolved = .app(URL(filePath: settings.openWithAppPath))
            case .system, .custom: break
            }
        }
        // Markdown documents open in a Folio tab, where they are edited (MD-01).
        if file.isMarkdown, mode == .reader || (mode == .setting && settings.openWith == .folio) {
            openMarkdown(fileId: fileId)
            return
        }
        switch resolved {
        case .reader: readers.open(fileId: fileId, inBackground: inBackground)
        case .preview: FileOpener.open(url, withApp: FileOpener.previewApp)
        case .app(let app): FileOpener.open(url, withApp: app)
        case .setting: FileOpener.open(url)
        }
        markReading(itemId: file.itemId)
    }

    /// Opening an unread item marks it as being read (OPEN-03).
    func markReading(itemId: String) {
        guard settings.markReadingOnOpen else { return }
        if let item = snapshot.items[itemId], snapshot.tracksReading(item), item.readStatus == .unread {
            perform { try library.updateItem(item.id) { $0.readStatus = .reading } }
        }
    }

    func webURL(for item: Item) -> URL? {
        if let doi = item.doi, !doi.isEmpty { return URL(string: "https://doi.org/\(doi)") }
        if let url = item.url, let parsed = URL(string: url), parsed.scheme != nil { return parsed }
        if let arxiv = item.arxivId, !arxiv.isEmpty { return URL(string: "https://arxiv.org/abs/\(arxiv)") }
        return nil
    }

    /// 在文献库中显示: the library's list shows the item where it is filed — the group now shown when the item is in it,
    /// else the item's first group in the sidebar's order, else 未分组 (the trash for a deleted item) — with no search
    /// narrowing the list, and the item selected and scrolled to. The library window comes to the front.
    /// Where an item is in the library, as 在文献库中显示 goes there: its group (the first in the sidebar's order, with
    /// the groups above it), else 未分组, or 回收站. For a reader's tab.
    func libraryLocation(of itemId: String) -> (name: String, path: String, symbol: String)? {
        guard let item = snapshot.items[itemId] else { return nil }
        if item.isTrashed { return (String(localized: "回收站"), String(localized: "回收站"), "trash") }
        let groups = snapshot.itemGroups[itemId] ?? []
        guard let first = snapshot.groupsInOrder.first(where: { groups.contains($0.group.id) })?.group else {
            return (String(localized: "未分组"), String(localized: "未分组"), "tray")
        }
        var path = snapshot.groupPath(first.id).joined(separator: " › ")
        if groups.count > 1 { path += String(localized: "（另在 \(groups.count - 1) 个分组中）") }
        return (first.name, path, "folder")
    }

    func revealInLibrary(itemId: String) {
        guard let item = snapshot.items[itemId] else { return }
        let groups = snapshot.itemGroups[itemId] ?? []
        search = SearchState()
        if item.isTrashed {
            sidebarSelection = .trash
        } else if !(sidebarSelection.groupId.map(groups.contains) ?? false) {
            sidebarSelection = snapshot.groupsInOrder.first { groups.contains($0.group.id) }.map { .group($0.group.id) } ?? .unfiled
        }
        selectedItemIDs = [itemId]
        selectedFileIDs = []
        revealedItemId = itemId
        AppDelegate.shared.showLibrary(nil)
    }

    func revealInFinder(itemIds: [String], fileIds: [String]) {
        var urls = fileIds.compactMap { snapshot.files[$0] }.map(fileURL)
        urls += itemIds.compactMap(defaultFile(of:)).map(fileURL)
        if urls.isEmpty { urls = [library.root] }
        FileOpener.reveal(urls)
    }

    func chooseFilesToImport() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.prompt = String(localized: "添加")
        panel.message = String(localized: "选择要添加到 Folio 的文献")
        let group = sidebarSelection.groupId
        present(panel) { [weak self] in self?.importer.importFiles(panel.urls, toGroup: group) }
    }

    func choosePackageToImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.folioPackage]
        panel.prompt = String(localized: "导入")
        panel.message = String(localized: "选择从另一台设备的 Folio 导出的 .foliolib 文件")
        present(panel) { [weak self] in
            guard let url = panel.url else { return }
            // The panel's own sheet goes first.
            DispatchQueue.main.async { self?.activeSheet = .packageImport(url) }
        }
    }

    func chooseFilesToAttach(to itemId: String) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "添加")
        panel.message = String(localized: "选择要添加到该条目的文件")
        present(panel) { [weak self] in self?.importer.attachFiles(panel.urls, to: itemId) }
    }

    // MARK: Tags, rating, read status

    func toggleTag(_ tagId: String, on ids: [String]) {
        let allTagged = ids.allSatisfy { snapshot.itemTags[$0]?.contains(tagId) ?? false }
        perform { try library.setTag(tagId, onItems: ids, enabled: !allTagged) }
    }

    func setTag(_ tagId: String, on ids: [String], enabled: Bool) {
        perform { try library.setTag(tagId, onItems: ids, enabled: enabled) }
    }

    func confirmDeleteTag(_ tagId: String) {
        guard let tag = snapshot.tagsById[tagId] else { return }
        let count = snapshot.tagItems[tagId]?.count ?? 0
        let alert = NSAlert()
        alert.messageText = String(localized: "删除标签「\(tag.name)」？")
        alert.informativeText = count > 0 ? String(localized: "该标签会从 \(count) 个条目中移除。") : String(localized: "目前没有条目使用该标签。")
        alert.addButton(withTitle: String(localized: "删除标签"))
        alert.addButton(withTitle: String(localized: "取消"))
        alert.buttons[0].hasDestructiveAction = true
        runAlert(alert) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            self.perform(String(localized: "无法删除标签")) { try self.library.deleteTag(tagId) }
        }
    }

    func setReadStatus(_ status: ReadStatus, on ids: [String]) {
        perform {
            for id in ids where snapshot.items[id].map(snapshot.tracksReading) ?? false {
                try library.updateItem(id) { $0.readStatus = status }
            }
        }
    }

    func setRating(_ rating: Int, on ids: [String]) {
        perform {
            for id in ids { try library.updateItem(id) { $0.rating = rating } }
        }
    }

    // MARK: Ordering

    func moveItems(_ ids: [String], toIndex index: Int) {
        guard !search.isActive else { return }
        perform { try library.moveItems(ids, inScope: sidebarSelection, displayedOrder: rows, toIndex: index) }
    }

    func setSort(_ sort: SortState) {
        perform { try library.setSort(sort, forScope: sidebarSelection) }
    }

    // MARK: Notes

    /// Saves an item's note as a Markdown file (NOTE-05).
    func exportNote(itemId: String) {
        guard let item = snapshot.items[itemId], let text = try? library.note(for: itemId), !text.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = FileNamer.sanitize(item.title) + ".md"
        panel.message = String(localized: "导出「\(item.title)」的笔记")
        let save = { [weak self] (response: NSApplication.ModalResponse) in
            guard response == .OK, let url = panel.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                self?.toasts.show(String(localized: "已导出笔记"), systemImage: "checkmark.circle")
            } catch {
                self?.toasts.show(String(localized: "导出失败：\(error.localizedDescription)"), systemImage: "exclamationmark.triangle")
            }
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: save) } else { save(panel.runModal()) }
    }

    // MARK: Search

    func showSearch() {
        searchFocusRequest += 1
    }

    // MARK: Alerts and panels

    /// Runs an open panel as a sheet on the front window; `onOK` runs when the user confirms.
    func present(_ panel: NSOpenPanel, onOK: @escaping () -> Void) {
        if let window = NSApp.keyWindow ?? libraryWindow {
            panel.beginSheetModal(for: window) { if $0 == .OK { onOK() } }
        } else if panel.runModal() == .OK {
            onOK()
        }
    }

    func runAlert(_ alert: NSAlert, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window = libraryWindow ?? NSApp.keyWindow ?? NSApp.mainWindow {
            alert.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(alert.runModal())
        }
    }
}
