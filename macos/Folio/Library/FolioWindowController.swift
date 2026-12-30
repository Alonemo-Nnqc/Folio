import AppKit
import FolioCore
import Quartz
import UniformTypeIdentifiers

/// Commands that act on "the current items": the list selection in the library window, the open
/// paper in a reader tab. Menu items reach them through the responder chain (target nil), so the
/// same "条目" menu works in both kinds of window.
class FolioWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation, NSToolbarItemValidation {
    let model: AppModel
    /// The 更新 button over the window's lower left corner, when no sidebar shows it.
    var updateCorner: UpdateCorner?

    init(model: AppModel, window: NSWindow) {
        self.model = model
        super.init(window: window)
        window.delegate = self
        // A tab dragged out of the window becomes a window of its own: it gets a way back (see `updateReturnButton`).
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didMoveNotification, NSWindow.didBecomeMainNotification] {
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { FolioWindowController.updateAllReturnButtons(); _ = self }
            }
        }
    }

    // MARK: Back into the library's tabs

    /// A paper or document shown in a window of its own (its tab dragged out of the library's window).
    var isDetachedFromLibrary: Bool {
        guard !(self is LibraryWindowController), let window, window.isVisible,
              let library = model.libraryWindow, library.isVisible else { return false }
        return !(window.tabGroup?.windows.contains(library) ?? false)
    }

    /// Puts this window back as a tab next to the library (窗口 ▸ 移回文献库窗口, the 放回标签页 button).
    @objc func moveBackToLibraryTabs(_ sender: Any?) {
        guard isDetachedFromLibrary, let window, let library = model.libraryWindow else { return }
        let anchor = library.tabGroup?.windows.last ?? library
        anchor.addTabbedWindow(window, ordered: .above)
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { FolioWindowController.updateAllReturnButtons() }
    }

    /// While the window stands apart from the library, its toolbar leads with a 放回标签页 button: an icon like the
    /// toolbar's others, at the leading edge beside the window controls, where tabs are dealt with.
    func updateReturnButton() {
        guard let toolbar = window?.toolbar else { return }
        let detached = isDetachedFromLibrary
        let index = toolbar.items.firstIndex { $0.itemIdentifier == .folioReturnToTabs }
        if detached, index == nil {
            toolbar.insertItem(withItemIdentifier: .folioReturnToTabs, at: 0)
        } else if !detached, let index {
            toolbar.removeItem(at: index)
        }
    }

    /// The 放回标签页 toolbar item, for the toolbars of windows that can stand apart (readers, documents).
    func makeReturnToTabsItem() -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: .folioReturnToTabs)
        item.image = NSImage(systemSymbolName: "rectangle.stack.badge.plus", accessibilityDescription: String(localized: "放回标签页"))
        item.label = String(localized: "放回标签页")
        item.paletteLabel = String(localized: "放回标签页")
        item.toolTip = String(localized: "放回文献库窗口的标签页")
        item.target = self
        item.action = #selector(moveBackToLibraryTabs(_:))
        item.isNavigational = true
        item.visibilityPriority = .high
        return item
    }

    static func updateAllReturnButtons() {
        for window in NSApp.windows {
            (window.windowController as? FolioWindowController)?.updateReturnButton()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    // MARK: Targets (overridden)

    /// Items (regular or standalone) the item commands act on.
    var targetItemIds: [String] { [] }
    /// A single file the file commands act on (a file row, or the paper open in a reader).
    var targetFileId: String? { nil }

    /// The context the item menus are built from. `withApps`: also the apps that can open the file, for the
    /// 打开方式 submenu — only when a menu is shown: menu and toolbar validation (after every event) must stay cheap.
    func menuContext(withApps: Bool = false) -> ItemMenuContext {
        var context = ItemMenuContext(scope: model.sidebarSelection, itemIds: targetItemIds, fileId: targetFileId)
        if withApps {
            let fileId = targetFileId ?? targetItemIds.first.flatMap { model.defaultFile(of: $0)?.id }
            if let fileId, let file = model.snapshot.files[fileId] {
                context.openWithApps = Self.apps(toOpen: model.fileURL(file))
            }
        }
        context.translatingItemIds = model.translations.activeItemIds
        return context
    }

    /// Apps that open files like this one: the default first, the rest by name, at most 12 (Folio left out).
    /// Asked of Launch Services once a minute per kind of file, and each app's name once, not at every comparison.
    static func apps(toOpen url: URL) -> [(name: String, url: URL)] {
        let key = url.pathExtension.lowercased()
        if let cached = appsCache[key], Date().timeIntervalSince(cached.date) < 60 { return cached.apps }
        let defaultApp = NSWorkspace.shared.urlForApplication(toOpen: url)
        let named = NSWorkspace.shared.urlsForApplications(toOpen: url)
            .filter { $0.lastPathComponent != "Folio.app" }
            .map { (name: (FileManager.default.displayName(atPath: $0.path) as NSString).deletingPathExtension, url: $0) }
        let sorted = named.sorted { lhs, rhs in
            if lhs.url == defaultApp { return true }
            if rhs.url == defaultApp { return false }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        let apps = Array(sorted.prefix(12))
        appsCache[key] = (Date(), apps)
        return apps
    }

    private static var appsCache: [String: (date: Date, apps: [(name: String, url: URL)])] = [:]

    // MARK: Command dispatch (context menus and dynamic submenus)

    func perform(_ command: ItemMenuCommand, context: ItemMenuContext) {
        let ids = context.itemIds
        let fileIds = context.fileId.map { [$0] } ?? []
        switch command {
        case .open:
            if let fileId = context.fileId { model.open(fileId: fileId) } else { ids.forEach { model.open(itemId: $0) } }
        case .openInReader: open(context, with: .reader)
        case .openWithPreview: open(context, with: .preview)
        case .openWithApp(let url): open(context, with: .app(url))
        case .openWithOtherApp: chooseAppAndOpen(context)
        case .quickLook: quickLook()
        case .revealInFinder: model.revealInFinder(itemIds: ids, fileIds: fileIds)
        case .revealInLibrary:
            if let id = ids.first ?? context.fileId.flatMap({ model.snapshot.files[$0]?.itemId }) { model.revealInLibrary(itemId: id) }
        case .addToGroup(let groupId): model.addItems(ids, toGroup: groupId)
        case .toggleTag(let tagId): model.toggleTag(tagId, on: ids)
        case .newTag: model.activeSheet = .tagEditor(tagId: nil, applyTo: ids)
        case .rename:
            if let fileId = context.fileId ?? ids.first.flatMap({ model.defaultFile(of: $0)?.id }) {
                if model.itemListController?.beginRenaming(fileId: fileId) != true { model.askMarkdownName(fileId: fileId) }
            }
        case .setReadStatus(let status): model.setReadStatus(status, on: ids)
        case .setRating(let value): model.setRating(value, on: ids)
        case .copyCitation(let style): model.copyCitations(style: style, itemIds: ids)
        case .addFiles: if let id = ids.first { model.chooseFilesToAttach(to: id) }
        case .addReferencePDFs: if let id = ids.first { model.chooseReferencePDFs(for: id) }
        case .linkExisting: if let id = ids.first { model.activeSheet = .linkExisting(itemId: id) }
        case .findLinked: if let id = ids.first { model.activeSheet = .findLinked(itemId: id) }
        case .showGraph: if let id = ids.first { model.graphs.show(.paper(id)) }
        case .retrieve: ids.forEach(model.importer.retrieve(itemId:))
        case .manualMatch: if let id = ids.first { model.activeSheet = .manualMatch(itemId: id) }
        case .refreshJournalMetrics: model.journalMetrics.refresh(itemIds: ids)
        case .recognizeText:
            if let fileId = context.fileId { model.ocr.recognize(fileId: fileId) }
            else {
                for id in ids {
                    let files = model.snapshot.files(of: id).filter(\.isPDF)
                    let item = model.snapshot.items[id]
                    if let file = files.first(where: { $0.id == item?.defaultFileId }) ?? files.first { model.ocr.recognize(fileId: file.id) }
                }
            }
        case .removeFromGroup: model.removeFromCurrentGroup(ids)
        case .trash: model.trashItems(ids)
        case .restore: model.restoreItems(ids)
        case .purge: model.confirmPurge(ids)
        case .setDefaultFile(let fileId): model.setDefaultFile(fileId)
        case .trashFile: model.trashFiles(fileIds)
        case .translate: model.translations.requestTranslation(fileIds: translatableFileIds(context))
        case .cancelTranslation:
            let itemId = context.fileId.flatMap { model.snapshot.files[$0]?.itemId } ?? ids.first
            if let itemId { model.translations.cancel(itemId: itemId) }
        case .editNote: if let id = ids.first ?? context.fileId.flatMap({ model.snapshot.files[$0]?.itemId }) { editNote(itemId: id) }
        case .exportNote: if let id = ids.first { model.exportNote(itemId: id) }
        case .openNoteTab: if let id = ids.first ?? context.fileId.flatMap({ model.snapshot.files[$0]?.itemId }) { model.openNote(itemId: id) }
        case .newMarkdownAttachment: if let id = ids.first { model.newMarkdownAttachment(itemId: id) }
        }
    }

    /// The PDFs 翻译全文 means: the clicked file, else each selected item's default PDF (a batch).
    private func translatableFileIds(_ context: ItemMenuContext) -> [String] {
        if let fileId = context.fileId { return [fileId] }
        return context.itemIds.compactMap { id in
            model.defaultFile(of: id).flatMap { $0.isPDF && $0.translationOf == nil ? $0.id : nil }
                ?? model.snapshot.files(of: id).first { $0.isPDF && $0.translationOf == nil }?.id
        }
    }

    /// The file a file-level command means: the clicked file, else the item's default file.
    private func sourceFileId(_ context: ItemMenuContext) -> String? {
        context.fileId ?? context.itemIds.first.flatMap { model.defaultFile(of: $0)?.id }
    }

    private func open(_ context: ItemMenuContext, with mode: AppModel.OpenMode) {
        if let fileId = context.fileId {
            model.open(fileId: fileId, mode: mode)
        } else {
            for id in context.itemIds { model.open(itemId: id, mode: mode) }
        }
    }

    private func chooseAppAndOpen(_ context: ItemMenuContext) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.prompt = String(localized: "打开")
        panel.message = String(localized: "选择用来打开文件的应用")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let app = panel.url else { return }
            self?.open(context, with: .app(app))
        }
    }

    /// Shows the note editor for an item (overridden: the library uses its inspector, a reader its side panel).
    func editNote(itemId: String) {}

    func quickLook() {}

    // MARK: Menu actions

    @objc func openSelection(_ sender: Any?) { perform(.open, context: menuContext()) }
    @objc func openInReader(_ sender: Any?) { perform(.openInReader, context: menuContext()) }
    @objc func openWithPreview(_ sender: Any?) { perform(.openWithPreview, context: menuContext()) }
    @objc func revealInFinder(_ sender: Any?) { perform(.revealInFinder, context: menuContext()) }
    @objc func revealInLibrary(_ sender: Any?) { perform(.revealInLibrary, context: menuContext()) }
    @objc func attachFiles(_ sender: Any?) { perform(.addFiles, context: menuContext()) }
    @objc func addReferencePDFs(_ sender: Any?) { perform(.addReferencePDFs, context: menuContext()) }
    @objc func linkExisting(_ sender: Any?) { perform(.linkExisting, context: menuContext()) }
    @objc func findLinked(_ sender: Any?) { perform(.findLinked, context: menuContext()) }
    @objc func showPaperGraph(_ sender: Any?) { perform(.showGraph, context: menuContext()) }
    /// The whole library's graph, or that of the group shown.
    @objc func showLibraryGraph(_ sender: Any?) { model.graphs.show(model.sidebarSelection.groupId.map(PaperGraphScope.group) ?? .library) }
    @objc func retrieveMetadata(_ sender: Any?) { perform(.retrieve, context: menuContext()) }
    @objc func manualMatch(_ sender: Any?) { perform(.manualMatch, context: menuContext()) }
    @objc func translateDocument(_ sender: Any?) { perform(.translate, context: menuContext()) }
    @objc func cancelTranslation(_ sender: Any?) { perform(.cancelTranslation, context: menuContext()) }
    @objc func editNote(_ sender: Any?) { perform(.editNote, context: menuContext()) }
    @objc func exportNote(_ sender: Any?) { perform(.exportNote, context: menuContext()) }
    @objc func quickLookSelection(_ sender: Any?) { quickLook() }

    @objc func copyCitation(_ sender: Any?) {
        guard let item = sender as? NSMenuItem, CitationStyleOption.allCases.indices.contains(item.tag) else { return }
        model.copyCitations(style: CitationStyleOption.allCases[item.tag], itemIds: citableIds)
    }

    @objc func exportBibTeX(_ sender: Any?) { model.exportBibTeX(itemIds: citableIds) }

    /// Citation commands with nothing selected act on the whole view (CITE-02).
    var citableIds: [String]? { targetItemIds.isEmpty ? nil : targetItemIds }

    /// Toolbar buttons share the menu rules.
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        guard let action = item.action else { return true }
        return validateMenuItem(NSMenuItem(title: "", action: action, keyEquivalent: ""))
    }

    /// True while the user types in a text field or the note editor. Menu shortcuts are matched before
    /// key events reach the field, so shortcuts that are also text-editing keys (⌘⌫, ⌘↓) must step aside.
    var isEditingText: Bool { window?.firstResponder is NSText }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let context = menuContext()
        let items = context.itemIds.compactMap { model.snapshot.items[$0] }
        let single = items.count == 1 ? items.first : nil
        let file = context.fileId.flatMap { model.snapshot.files[$0] } ?? single.flatMap { model.defaultFile(of: $0.id) }
        let inTrash = model.sidebarSelection == .trash && context.fileId == nil
        switch menuItem.action {
        case #selector(openSelection(_:)):
            return (!items.isEmpty || file != nil) && !isEditingText
        case #selector(revealInFinder(_:)):
            return !items.isEmpty || file != nil
        case #selector(revealInLibrary(_:)):
            return single != nil || (items.isEmpty && file != nil)
        case #selector(openInReader(_:)), #selector(openWithPreview(_:)):
            return file?.isPDF ?? false
        case #selector(quickLookSelection(_:)):
            return file != nil
        case #selector(attachFiles(_:)):
            return single?.kind == .regular && !inTrash
        case #selector(addReferencePDFs(_:)), #selector(linkExisting(_:)), #selector(showPaperGraph(_:)):
            return single.map(model.snapshot.tracksReading) == true && !inTrash
        case #selector(findLinked(_:)):
            return single?.kind == .regular && !inTrash
        case #selector(retrieveMetadata(_:)):
            return !items.isEmpty && !inTrash && items.allSatisfy { $0.metadataState != .pending }
        case #selector(manualMatch(_:)):
            return single?.kind == .standalone && !inTrash
        case #selector(translateDocument(_:)):
            guard !inTrash else { return false }
            let ids = translatableFileIds(context)
            return ids.contains { id in model.snapshot.files[id].map { !model.translations.activeItemIds.contains($0.itemId) } ?? false }
        case #selector(cancelTranslation(_:)):
            return file.map { model.translations.activeItemIds.contains($0.itemId) } ?? false
        case #selector(editNote(_:)):
            return (single != nil || file != nil) && !inTrash
        case #selector(exportNote(_:)):
            return single.map { model.snapshot.notedItems.contains($0.id) } ?? false
        case #selector(moveBackToLibraryTabs(_:)):
            return isDetachedFromLibrary
        case #selector(copyCitation(_:)), #selector(exportBibTeX(_:)):
            return model.hasCitationEntries(citableIds)
        default:
            return true
        }
    }
}
