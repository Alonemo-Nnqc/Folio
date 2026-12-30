import FolioAgent
import AppKit
import FolioChat
import FolioCore
import FolioTranslate
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// One paper in its own native tab (READER-01…10). The PDF is shown with PDFKit — the engine
/// Preview uses — and annotations are written back into the file in standard form.
final class ReaderWindowController: FolioWindowController, NSToolbarDelegate, NSSearchFieldDelegate, PDFDocumentDelegate, NSMenuDelegate {
    let fileId: String
    private(set) var itemId: String
    let state: ReaderState
    let pdfView = ReaderPDFView()
    let editor: AnnotationEditor
    let content: ReaderContentViewController
    let split = SmoothSplitViewController()
    var notesPane: PaneContainerController!
    var sidebarItem: NSSplitViewItem!
    private var notesItem: NSSplitViewItem!
    var notesHost: NSHostingController<ReaderRightPane>!
    /// The 对话 tab's chat (CHAT-01).
    private(set) var chat: ChatController!
    /// 在标签页中打开 in the floating pane's header: only for 笔记.
    private weak var floatingNotesOpenButton: NSView?
    /// The floating panel's header: 笔记 | 对话, the notes' document menu, the chat's buttons.
    private weak var floatingPaneTabs: NSSegmentedControl?
    private weak var floatingNotesMenu: NSView?
    private weak var floatingChatActions: NSView?
    private weak var paneTabsItem: NSToolbarItem?
    /// The citation whose words are shown selected (they are cleared after a moment).
    private var citationFlash = 0
    /// The document the notes panel shows (the note or a Markdown attachment), chosen from the toolbar above it.
    private let notesChoice = ItemDocumentChoice()
    private var notesMenuHost: NSHostingView<NotesMenuHolder>?
    private let header = ReaderPanelHeader()
    private var chatActionsWidths: [NSLayoutConstraint] = []
    private var notesCollapseObservation: NSKeyValueObservation?
    private var notesFocusRequest = 0
    private var observers: [ObservationLoop] = []
    var selectionTranslation: SelectionTranslationController!
    private var keyMonitor: Any?
    private weak var toolGroup: NSToolbarItemGroup?
    private weak var markupItem: NSToolbarItemGroup?
    /// 标记工具栏 shown (remembered from one paper to the next, as Preview does).
    private var markupBarShown = UserDefaults.standard.bool(forKey: "ReaderMarkupBarShown") {
        didSet {
            UserDefaults.standard.set(markupBarShown, forKey: "ReaderMarkupBarShown")
            content.markupDock.show(markupBarShown, animated: true)
            markupItem?.setSelected(markupBarShown, at: 0)
        }
    }
    /// The colour panel, while it picks a tool's or an annotation's colour.
    private let colorPanel = ColorPanelBridge()
    private weak var searchItem: NSSearchToolbarItem?
    private weak var textEditItem: NSToolbarItem?
    /// 编辑 PDF 文字 (EDIT-01), while it is on.
    var textEditMode: PDFTextEditMode?

    var fileURL: URL
    private var saveTask: Task<Void, Never>?
    private var positionTask: Task<Void, Never>?
    /// When the paper was last in front of the reader: what 最近阅读 goes by. Tabs kept open behind others are not being read.
    private var lastViewed: Date?
    private var isDirty = false
    /// The file as last read or written by this reader (to notice outside edits), and the annotations it had then.
    private var knownFile: FileStamp?
    private var history: AnnotationHistory?
    /// What opened a file with a password, for reading it again.
    private var password: String?
    /// The file could not be read when annotations were to be saved into it (another program is still writing it).
    private var waitsForFile = false
    private var restoredPosition = false
    private var findHits: [PDFSelection] = []
    /// A page requested before the view was ready; it wins over the remembered position.
    private var pendingPageIndex: Int?

    init?(model: AppModel, fileId: String) {
        guard let file = model.snapshot.files[fileId] else { return nil }
        self.fileId = fileId
        itemId = file.itemId
        fileURL = model.fileURL(file)
        var colors: [AnnotationTool: String] = [:]
        for tool in AnnotationTool.allCases {
            if let key = model.settings.annotationToolColors[tool.key] { colors[tool] = key }
        }
        state = ReaderState(colors: colors, customColors: model.settings.annotationCustomColors,
                            eraserSize: InkEraser.Size(rawValue: model.settings.readerEraserSize) ?? .medium)
        editor = AnnotationEditor(state: state)
        content = ReaderContentViewController(pdfView: pdfView)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 860),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.tabbingIdentifier = LibraryWindowController.tabbingIdentifier
        window.tabbingMode = .preferred
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.setAccessibilityIdentifier("readerWindow")
        super.init(model: model, window: window)
        chat = ChatController(model: model, itemId: itemId)
        chat.onCite = { [weak self] target in self?.showCitation(target) }
        chat.onInsertNote = { [weak self] text in self?.insertChatAnswer(text) ?? false }
        configurePDFView()
        buildSplit()
        configureMarkupBar()
        updateCorner = UpdateCorner(in: window)
        model.chats.register(self)
        configureToolbar()
        guard loadDocument() else { return nil }
        window.representedURL = fileURL
        updateTitle()
        startObserving()
        configureScanBanner()
        content.readOffer.accept = { [weak self] in
            guard let self else { return }
            self.model.setReadStatus(.read, on: [self.itemId])
        }
    }

    // MARK: Scans (OCR-01)

    /// A scan without text gets a banner offering to recognise it; the file is reloaded once that is done.
    private func configureScanBanner() {
        let banner = content.scanBanner
        banner.recognize = { [weak self] in
            guard let self else { return }
            self.model.ocr.recognize(fileId: self.fileId)
        }
        banner.cancel = { [weak self] in
            guard let self else { return }
            self.model.ocr.cancel(fileId: self.fileId)
        }
        banner.dismiss = { banner.dismissed = true }
        observers.append(ObservationLoop { [weak self] in
            guard let self else { return }
            let progress = self.model.ocr.jobs[self.fileId]
            if banner.progress != progress { banner.progress = progress }
        })
        NotificationCenter.default.addObserver(self, selector: #selector(fileRecognized(_:)), name: .folioFileRecognized, object: nil)
        checkIfScanned()
    }

    @objc private func fileRecognized(_ notification: Notification) {
        guard notification.userInfo?["fileId"] as? String == fileId else { return }
        if let url = notification.userInfo?["url"] as? URL {
            fileURL = url
            window?.representedURL = url
        }
        // Annotations made meanwhile go into the new file.
        guard !isDirty else { save(); return }
        // OCR just replaced this file. File replacement may keep the old modification date.
        if reloadKeepingPlace() {
            textEditMode?.reload()
            content.scanBanner.isScan = false
        }
    }

    private func checkIfScanned() {
        Task { [weak self] in
            guard let self else { return }
            let scan = await self.model.ocr.isScanned(fileId: self.fileId)
            self.content.scanBanner.isScan = scan
        }
    }

    @objc func recognizeText(_ sender: Any?) {
        model.ocr.recognize(fileId: fileId)
    }

    // MARK: Editing the PDF's text (EDIT-01)

    var isEditingPDFText: Bool { textEditMode != nil }

    @objc func toggleTextEditing(_ sender: Any?) {
        if let mode = textEditMode {
            mode.finish()
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.15; mode.animator().alphaValue = 0 }, completionHandler: { mode.removeFromSuperview() })
            textEditMode = nil
            pdfView.editLayer = nil
            window?.invalidateCursorRects(for: pdfView)
            updateEditItem()
            return
        }
        // Annotations waiting to be saved go into the file first: the editor reads the file.
        guard save() else { return }
        state.tool = .select
        pdfView.selectAnnotation(nil)
        pdfView.clearSelection()
        let mode = PDFTextEditMode(pdfView: pdfView)
        mode.data = { [weak self] in self.flatMap { try? Data(contentsOf: $0.fileURL, options: .alwaysMapped) } }
        mode.commit = { [weak self] data, page, name in self?.applyEdit(data, page: page, actionName: name) ?? false }
        mode.showMessage = { [weak self] text in self?.model.toasts.show(text, systemImage: "square.and.pencil") }
        mode.alphaValue = 0
        mode.attach()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; mode.animator().alphaValue = 1 }
        textEditMode = mode
        pdfView.editLayer = mode
        mode.reload()
        updateEditItem()
    }

    private func updateEditItem() {
        textEditItem?.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: textEditItem?.label)
        if #available(macOS 26, *) { textEditItem?.style = isEditingPDFText ? .prominent : .plain }
    }

    /// Writes an edit of page `page` into the file and shows that page again (the rest of the document stays as it is
    /// on screen); undo puts the file as it was.
    private func applyEdit(_ data: Data, page: Int, actionName: String) -> Bool {
        // Mapped, not read: the file is replaced, never written over, so these bytes stay as they are; a large PDF is not
        // copied into memory at each edit, nor kept there while the edit can be undone.
        guard let old = try? Data(contentsOf: fileURL, options: .alwaysMapped) else { return false }
        guard write(data, page: page) else { return false }
        window?.undoManager?.registerUndo(withTarget: self) { $0.restoreEdit(old, redo: data, page: page, actionName: actionName) }
        window?.undoManager?.setActionName(actionName)
        return true
    }

    private func restoreEdit(_ data: Data, redo: Data, page: Int, actionName: String) {
        guard write(data, page: page) else { return }
        window?.undoManager?.registerUndo(withTarget: self) { $0.restoreEdit(redo, redo: data, page: page, actionName: actionName) }
        window?.undoManager?.setActionName(actionName)
        textEditMode?.pageChanged(page)
    }

    /// The file replaced atomically by `data`, in which only page `page` changed: that page is shown again in place (no
    /// reload of the document, no jump).
    private func write(_ data: Data, page: Int) -> Bool {
        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            model.toasts.show(String(localized: "无法保存修改：\(error.localizedDescription)"), systemImage: "exclamationmark.triangle")
            return false
        }
        isDirty = false
        knownFile = FileStamp(fileURL)
        if swapPage(page, from: data) { history = pdfView.document.map(AnnotationHistory.init) } else { reloadKeepingPlace() }
        model.importer.refreshChangedFiles()
        return true
    }

    /// Page `index` of the document on screen replaced by the same page of `data`, where the reader is.
    private func swapPage(_ index: Int, from data: Data) -> Bool {
        guard let document = pdfView.document, let fresh = PDFDocument(data: data), fresh.pageCount == document.pageCount else { return false }
        fresh.delegate = self
        guard let page = fresh.page(at: index), let old = document.page(at: index) else { return false }
        let destination = pdfView.currentDestination
        let destinationIndex = destination?.page.map { document.index(for: $0) }
        let point = destination?.point
        let scale = pdfView.scaleFactor, autoScales = pdfView.autoScales
        let wasCurrent = pdfView.currentPage === old
        document.removePage(at: index)
        document.insert(page, at: index)
        pdfView.forgetText()
        if autoScales { pdfView.autoScales = true } else { pdfView.scaleFactor = scale }
        if let destinationIndex, let point, let target = document.page(at: destinationIndex) {
            pdfView.go(to: PDFDestination(page: target, at: point))
        } else if wasCurrent {
            pdfView.go(to: page)
        }
        refreshAnnotationRows()
        return true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    // MARK: Setup

    private func configurePDFView() {
        pdfView.editor = editor
        editor.pdfView = pdfView
        pdfView.displaysPageBreaks = true
        pdfView.pageShadowsEnabled = model.settings.readerPageShadows
        editor.author = model.settings.annotationAuthor
        pdfView.setAccessibilityIdentifier("readerPDFView")
        editor.onChange = { [weak self] in self?.documentChanged() }
        editor.onAddToNote = { [weak self] text, page in self?.addToNote(text, pageIndex: page) }
        editor.onCopyAsCitation = { [weak self] text, page in self?.copyAsCitation(text, pageIndex: page) }
        editor.onAskAgent = { [weak self] text, page in self?.askAgent(about: text, pageIndex: page) }
        editor.onExplainWithAgent = { [weak self] text, page in self?.explainWithAgent(text, pageIndex: page) }
        editor.onMixColor = { [weak self] annotation in
            guard let self else { return }
            self.colorPanel.show(initial: AnnotationEditor.color(of: annotation).withAlphaComponent(1)) { [weak self] color in
                self?.editor.mixed(color, for: annotation)
            }
        }
        editor.onRememberColor = { [weak self] color in self?.remember(custom: color) }
        // The text box's bar: the next box is written the same way.
        editor.onTextStyle = { [weak self] color, size in
            guard let self else { return }
            if let color {
                self.state.colors[.text] = color.key
                self.model.settings.annotationToolColors[AnnotationTool.text.key] = color.key
            }
            if let size { self.model.settings.textBoxFontSize = Double(size) }
        }
        editor.onTranslateSelection = { [weak self] in self?.selectionTranslation.translateCurrentSelection() }
        selectionTranslation = SelectionTranslationController(model: model, pdfView: pdfView)
        selectionTranslation.onAddToNote = { [weak self] source, translation, page in
            self?.addTranslationToNote(source: source, translation: translation, pageIndex: page)
        }
        pdfView.onMouseDown = { [weak self] in self?.selectionTranslation.mouseWentDown() }
        pdfView.onSelectionFinished = { [weak self] in self?.selectionTranslation.selectionFinished() }
        pdfView.eraserSizeMenu = { [weak self] in self?.eraserSizeMenu() }
        pdfView.onEraserSizeStep = { [weak self] step in self?.stepEraserSize(by: step) }
        pdfView.onLeaveEditing = { [weak self] in if self?.isEditingPDFText == true { self?.toggleTextEditing(nil) } }
        // 划词翻译's shortcut, while this reader is the key window.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window, self.model.settings.selectionTranslationEnabled,
                  self.model.settings.selectionTranslationShortcut.matches(event),
                  !(self.window?.firstResponder is NSTextView) else { return event }
            return self.selectionTranslation.translateCurrentSelection() ? nil : event
        }
        NotificationCenter.default.addObserver(self, selector: #selector(pageChanged(_:)), name: .PDFViewPageChanged, object: pdfView)
        NotificationCenter.default.addObserver(self, selector: #selector(scaleChanged(_:)), name: .PDFViewScaleChanged, object: pdfView)
    }

    private func buildSplit() {
        let sidebar = NSHostingController(rootView: ReaderSidebarView(state: state, pdfView: pdfView, actions: sidebarActions))
        sidebarItem = NSSplitViewItem(sidebarWithViewController: PaneContainerController(child: sidebar, edge: .leading))
        sidebarItem.minimumThickness = 180
        sidebarItem.maximumThickness = 360
        sidebarItem.canCollapse = true
        let main = NSSplitViewItem(viewController: content)
        main.minimumThickness = 360
        notesHost = NSHostingController(rootView: rightPane(ReaderNotesPanel(model: model, itemId: itemId, focusRequest: 0, choice: notesChoice)))
        notesPane = PaneContainerController(child: notesHost, edge: .trailing)
        notesPane.backdrop.baseColor = .windowBackgroundColor
        notesPane.backdrop.drawsBlur = false
        notesItem = NSSplitViewItem(inspectorWithViewController: notesPane)
        notesItem.minimumThickness = 260
        notesItem.maximumThickness = 480
        notesItem.canCollapse = true
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(main)
        split.addSplitViewItem(notesItem)
        // The panel's document menu and its 在标签页中打开 button are in the toolbar above it, there while it is open.
        notesCollapseObservation = notesItem.observe(\.isCollapsed, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.updateNotesToolbarItems() }
        }
        notesPane.view.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(notesPaneResized(_:)), name: NSView.frameDidChangeNotification, object: notesPane.view)
        // The pages keep their scale while the panes beside them slide, and fit the new width at the end.
        split.onFloatingInspectorMade = { [weak self] panel in
            guard let self else { return }
            // 笔记 | 对话 first, then what the tab has: the notes' document menu, or the chat's buttons at the end.
            let tabs = FloatingInspector.toolbarTabs([String(localized: "笔记"), String(localized: "对话")], target: self, action: #selector(self.paneTabChosen(_:)))
            tabs.setAccessibilityIdentifier("readerRightTabs")
            tabs.selectedSegment = self.model.settings.readerRightTab == "chat" ? 1 : 0
            self.floatingPaneTabs = tabs
            let menu = NSHostingView(rootView: NotesMenuHolder(model: self.model, itemId: self.itemId, choice: self.notesChoice, header: self.header))
            menu.safeAreaRegions = []
            menu.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            self.floatingNotesMenu = menu
            let leading = NSStackView(views: [FloatingInspector.toolbarItem(tabs), menu])
            leading.spacing = 10
            leading.setHuggingPriority(.defaultLow, for: .horizontal)
            let open = FloatingInspector.iconButton("arrow.up.left.and.arrow.down.right", String(localized: "在标签页中打开"), target: self, action: #selector(self.openNotesDocumentInTab(_:)))
            let openItem = FloatingInspector.toolbarItem(open, fixedWidth: 36)
            self.floatingNotesOpenButton = openItem
            let actionsItem = FloatingInspector.toolbarItem(self.makeChatActions())
            self.floatingChatActions = actionsItem
            // Floating or beside the pages, from the panel itself.
            let style = FloatingInspector.iconButton("rectangle.split.2x1", String(localized: "与正文并排显示右侧栏"), target: self, action: #selector(self.toggleInspectorStyle(_:)))
            style.setAccessibilityIdentifier("inspectorStyle")
            panel.setCloseCompanion(style)
            let trailing = NSStackView(views: [openItem, actionsItem])
            trailing.spacing = 0
            panel.setHeader(leading: leading, trailing: trailing)
            panel.onWidthChange = { [weak self] width in self?.updatePaneTabsWidth(width) }
            self.updatePaneTabsWidth(panel.currentWidth)
            leading.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -8).isActive = true
            self.updateNotesToolbarItems()
        }
        split.onFloatingInspectorChanged = { [weak self] in self?.updateNotesToolbarItems() }
        split.onAnimationBegan = { [weak self] in self?.content.panesWillSlide() }
        split.onAnimationEnded = { [weak self] in self?.content.panesDidSlide() }
        window?.contentViewController = split
        window?.setContentSize(WindowFit.size(NSSize(width: 1200, height: 860)))
        window?.layoutIfNeeded()
        restorePanes()
        // What is open in this paper stays so; how wide, all papers have alike.
        split.panes.positionOnTabChange = { [weak self] divider in
            guard let self else { return nil }
            let saved = ReaderPanes.saved
            if divider == 0, !self.sidebarItem.isCollapsed { return saved.sidebarWidth.map { CGFloat($0) } }
            if divider == self.split.splitViewItems.count - 2, !self.notesItem.isCollapsed {
                return saved.panelWidth.map { self.split.panes.bounds.width - $0 }
            }
            return nil
        }
        split.opensFloatingInspector = { false }
        split.onSidebarToggled = { open in ReaderPanes.update { $0.sidebarOpen = open } }
        split.onDividerDragged = { [weak self] in
            guard let self, self.restoredPosition, self.window?.isVisible == true else { return }
            ReaderPanes.update {
                $0.sidebarOpen = !self.sidebarItem.isCollapsed
                if $0.sidebarOpen { $0.sidebarWidth = self.sidebarItem.viewController.view.frame.width }
                guard self.split.floatingInspector == nil else { return }
                if !self.notesItem.isCollapsed { $0.panelWidth = self.notesPane.view.frame.width }
            }
        }
    }

    /// The panes as they were last left by the user in a paper. (Not the split view's own autosave: every open paper would
    /// write to it, whichever the user is at.)
    private func restorePanes() {
        let saved = ReaderPanes.saved
        // Their widths first, which they keep while closed.
        let last = split.splitViewItems.count - 2
        if let width = saved.sidebarWidth { split.panes.place(width, ofDividerAt: 0) }
        if let width = saved.panelWidth { split.panes.place(split.panes.bounds.width - width, ofDividerAt: last) }
        sidebarItem.isCollapsed = !saved.sidebarOpen
        notesItem.isCollapsed = true
    }

    private var sidebarActions: ReaderSidebarActions {
        ReaderSidebarActions(
            goToPage: { [weak self] index, point in
                guard let self, let page = self.pdfView.document?.page(at: index) else { return }
                if let point { self.pdfView.go(to: PDFDestination(page: page, at: point)) } else { self.pdfView.go(to: page) }
            },
            showAnnotation: { [weak self] id in self?.showAnnotation(id) },
            deleteAnnotation: { [weak self] id in self?.deleteAnnotation(id) },
            showHit: { [weak self] index in self?.showHit(index) })
    }

    private func startObserving() {
        // 笔记 | 对话: the notes' menu and button come and go with the tab.
        observers.append(ObservationLoop { [weak self] in
            guard let self else { return }
            _ = self.model.settings.readerRightTab
            DispatchQueue.main.async { self.updateNotesToolbarItems() }
        })
        observers.append(ObservationLoop { [weak self] in
            guard let self else { return }
            // The paper may be trashed, purged or merged into another item while open.
            guard let file = self.model.snapshot.files[self.fileId],
                  let item = self.model.snapshot.items[file.itemId], !item.isTrashed else {
                DispatchQueue.main.async { self.close() }
                return
            }
            if file.itemId != self.itemId {
                self.itemId = file.itemId
                self.notesChoice.fileId = ""
                self.notesHost.rootView = self.rightPane(ReaderNotesPanel(model: self.model, itemId: file.itemId, focusRequest: self.notesFocusRequest, choice: self.notesChoice))
                self.chat.paperChanged(to: file.itemId)
                self.notesMenuHost?.rootView = NotesMenuHolder(model: self.model, itemId: file.itemId, choice: self.notesChoice, header: self.header)
                (self.floatingNotesMenu as? NSHostingView<NotesMenuHolder>)?.rootView = NotesMenuHolder(model: self.model, itemId: file.itemId, choice: self.notesChoice, header: self.header)
            }
            let url = self.model.fileURL(file)
            if url != self.fileURL {
                self.fileURL = url
                self.window?.representedURL = url
            }
            self.updateTitle()
        })
        // The progress of a translation moves several times a second, for every paper being translated: only the capsule and
        // the preview follow it, not the window.
        observers.append(ObservationLoop { [weak self] in
            guard let self else { return }
            let job = (self.model.snapshot.files[self.fileId]?.itemId).flatMap { self.model.translations.jobs[$0] }
            self.followTranslation(job, finished: self.translationFile)
            self.content.showTranslation(job)
        })
        observers.append(ObservationLoop { [weak self] in
            guard let self else { return }
            let tool = self.state.tool
            self.pdfView.tool = tool
            _ = self.state.colors
            self.pdfView.inkColor = self.state.color(for: .ink).nsColor
            self.pdfView.noteColor = self.state.color(for: .note).nsColor
            self.pdfView.inkWidth = CGFloat(self.model.settings.inkLineWidth)
            self.pdfView.rectangleColor = self.state.color(for: .rectangle).nsColor
            self.pdfView.rectangleWidth = CGFloat(self.model.settings.rectangleLineWidth)
            self.editor.textSize = CGFloat(self.model.settings.textBoxFontSize)
            self.editor.returnsToSelect = self.model.settings.returnToSelectAfterPlacing
            self.pdfView.showsTooltips = self.model.settings.showAnnotationTooltips
            self.pdfView.eraserSize = self.state.eraserSize
            self.updateToolImages()
        })
        observers.append(ObservationLoop { [weak self] in
            guard let self else { return }
            let amount = self.model.settings.backgroundTranslucency
            self.split.translucency = amount
            self.notesPane.backdrop.amount = amount
            self.split.floatsInspector = self.model.settings.inspectorFloating
            self.content.setTranslucency(amount)
        })
    }

    // MARK: Document

    /// Saving annotations would take the text recognised by an earlier version with it (PDFKit before macOS 27).
    private static func safeToSave(_ data: Data) -> Data {
        if #available(macOS 27, *) { return data }
        return OCRTextLayer.safeToSave(data) ?? data
    }

    /// Reads the file into memory (mapped), so atomic saves can replace it underneath safely.
    private func readFile() -> (document: PDFDocument, stamp: FileStamp?)? {
        let stamp = FileStamp(fileURL)
        guard let data = try? Data(contentsOf: fileURL, options: .alwaysMapped), let document = PDFDocument(data: Self.safeToSave(data)) else { return nil }
        // Pages become ReaderPage (selection outline) and find results come back here.
        document.delegate = self
        if document.isLocked, let password { document.unlock(withPassword: password) }
        return (document, stamp)
    }

    private func loadDocument() -> Bool {
        guard let file = readFile() else {
            model.toasts.show(String(localized: "无法打开「\(fileURL.lastPathComponent)」：不是有效的 PDF"), systemImage: "exclamationmark.triangle")
            return false
        }
        show(file.document)
        knownFile = file.stamp
        return true
    }

    private func show(_ document: PDFDocument) {
        pdfView.document = document
        state.pageCount = document.pageCount
        state.outline = Self.outlineRows(document.outlineRoot)
        // The page last used; a paper without a table of contents shows its pages instead (not remembered as a choice).
        if state.outline.isEmpty, state.sidebarTab == .outline {
            let remembered = ReaderSidebarTab.remembered
            state.sidebarTab = .thumbnails
            ReaderSidebarTab.remembered = remembered
        }
        refreshAnnotationRows()
        mendAnnotations(of: document)
    }

    /// What earlier versions saved wrongly, put right in the file at once: notes, text boxes and ink with an empty
    /// picture, and text box looks and note texts that no reader could read.
    private func mendAnnotations(of document: PDFDocument) {
        guard !document.isLocked else { history = nil; return }
        history = AnnotationHistory(document)
        let mended = AnnotationStrings.recover(document) + AppearanceRepair.repair(document)
        if mended > 0 { documentChanged() }
    }

    /// Restores the reading position once the view has its final size (READER-06).
    func restorePosition() {
        guard !restoredPosition, let document = pdfView.document else { return }
        restoredPosition = true
        // Scrolling within a page (down the last one) does not change the page.
        if let clip = pdfView.documentView?.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(scaleChanged(_:)), name: NSView.boundsDidChangeNotification, object: clip)
        }
        DispatchQueue.main.async { [weak self] in self?.updateNotesToolbarItems() }
        if document.isLocked { unlockDocument() }
        let settings = model.settings
        // 设置 ▸ 阅读 ▸ 记住每篇论文的阅读位置 off: every paper opens at its top, at the usual zoom.
        if model.settings.rememberReadingPosition, let saved = try? model.library.readingState(fileId: fileId),
           let page = document.page(at: min(saved.pageIndex, document.pageCount - 1)) {
            pdfView.displayMode = PDFDisplayMode(rawValue: saved.displayMode) ?? .singlePageContinuous
            if saved.autoScale {
                pdfView.autoScales = true
            } else {
                pdfView.autoScales = false
                pdfView.scaleFactor = saved.scale
            }
            pdfView.layoutDocumentView()
            if pendingPageIndex == nil {
                pdfView.go(to: PDFDestination(page: page, at: NSPoint(x: saved.pointX, y: saved.pointY)))
            }
        } else {
            pdfView.displayMode = settings.readerLayout == .twoUp ? .twoUpContinuous : .singlePageContinuous
            if settings.readerZoom == .actualSize {
                pdfView.autoScales = false
                pdfView.scaleFactor = 1
            } else {
                pdfView.autoScales = true
            }
        }
        if let index = pendingPageIndex, let page = document.page(at: index) {
            pendingPageIndex = nil
            pdfView.layoutDocumentView()
            pdfView.go(to: page)
        }
        updateTitle()
    }

    func show(pageIndex: Int) {
        guard restoredPosition else {
            pendingPageIndex = pageIndex
            return
        }
        if let page = pdfView.document?.page(at: pageIndex) { pdfView.go(to: page) }
    }

    private func unlockDocument() {
        guard let window, let document = pdfView.document else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "这份 PDF 受密码保护")
        alert.informativeText = String(localized: "输入密码以打开「\(window.title)」。")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "打开"))
        alert.addButton(withTitle: String(localized: "取消"))
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            if !document.unlock(withPassword: field.stringValue) {
                self?.model.toasts.show(String(localized: "密码不正确"), systemImage: "lock")
                self?.unlockDocument()
            } else {
                self?.password = field.stringValue
                self?.mendAnnotations(of: document)
            }
        }
    }

    // MARK: Saving annotations (READER-05)

    private func documentChanged() {
        isDirty = true
        window?.isDocumentEdited = true
        refreshAnnotationRows()
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    /// Writes the document next to the file and swaps it in atomically. Returns false on failure.
    @discardableResult
    func save() -> Bool {
        saveTask?.cancel()
        guard isDirty else { return true }
        // Another program wrote the file since (a sync client, Preview, an agent, text recognition): its version stays, with
        // the annotations made here.
        if let stamp = FileStamp(fileURL), stamp != knownFile {
            switch takeInOutsideChanges() {
            case .merged: break
            case .keptApart: return true
            case .failed: return false
            }
        }
        guard let document = pdfView.document else { return true }
        let temp = fileURL.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).folio-saving.pdf")
        guard AnnotationStrings.write(document, to: temp, password: password) else {
            try? FileManager.default.removeItem(at: temp)
            model.toasts.show(String(localized: "无法保存批注：写入文件失败"), systemImage: "exclamationmark.triangle")
            return false
        }
        // Once more: writing a long document takes a moment.
        if let stamp = FileStamp(fileURL), stamp != knownFile {
            try? FileManager.default.removeItem(at: temp)
            return save()
        }
        do {
            _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: temp)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            model.toasts.show(String(localized: "无法保存批注：\(error.localizedDescription)"), systemImage: "exclamationmark.triangle")
            return false
        }
        isDirty = false
        window?.isDocumentEdited = false
        knownFile = FileStamp(fileURL)
        history = AnnotationHistory(document)
        // Fingerprint, full-text index and the inspector's annotation list follow the file (FILE-08).
        model.importer.refreshChangedFiles()
        return true
    }

    private enum OutsideChanges { case merged, keptApart, failed }

    /// The file as another program left it is shown, with the annotations made here since it was read (still to be saved).
    /// Where its pages are no longer the same, the annotated version becomes a file of its own beside it.
    private func takeInOutsideChanges() -> OutsideChanges {
        guard let local = pdfView.document else { return .failed }
        // Not from under a comment being written or a line being drawn.
        let isBusy = editor.isShowingCard || editor.isWritingTextBox || NSEvent.pressedMouseButtons != 0
        guard !isBusy, let file = readFile(), file.document.pageCount > 0 else {
            if !isBusy {
                if !waitsForFile { model.toasts.show(String(localized: "其他程序正在写入这个文件，批注稍后保存"), systemImage: "hourglass") }
                waitsForFile = true
            }
            saveTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { self?.save() }
            }
            return .failed
        }
        waitsForFile = false
        // Undoing would change the document that is no longer shown.
        window?.undoManager?.removeAllActions(withTarget: editor)
        let theirs = file.document.isLocked ? nil : AnnotationHistory(file.document)
        if let theirs, let history, history.replay(local, in: file.document) {
            keepingPlace { show(file.document) }
            self.history = theirs
            knownFile = file.stamp
            model.toasts.show(String(localized: "文件已被其他程序改动，已合并两边的批注"), systemImage: "arrow.triangle.merge")
            return .merged
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appending(path: String(localized: "\(fileURL.deletingPathExtension().lastPathComponent)（批注副本）") + ".pdf")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard AnnotationStrings.write(local, to: copy, password: password), let added = try? model.library.addFiles([copy], toItem: itemId, autoRename: false).first,
              case .added = added else {
            model.toasts.show(String(localized: "无法保存批注：写入文件失败"), systemImage: "exclamationmark.triangle")
            return .failed
        }
        isDirty = false
        window?.isDocumentEdited = false
        reloadKeepingPlace()
        model.toasts.show(String(localized: "文件已被其他程序改动，你的批注已另存为副本"), systemImage: "doc.on.doc")
        return .keptApart
    }

    /// Picks up edits made in another app (e.g. Preview) while this tab was in the background.
    private func reloadIfChangedOnDisk() {
        guard let stamp = FileStamp(fileURL), stamp != knownFile else { return }
        if isDirty { save(); return }
        window?.undoManager?.removeAllActions(withTarget: editor)
        reloadKeepingPlace()
        textEditMode?.reload()
    }

    /// The file read again, on the same page and at the same place and zoom.
    @discardableResult
    private func reloadKeepingPlace() -> Bool {
        var loaded = false
        keepingPlace { loaded = loadDocument() }
        return loaded
    }

    /// Another document shown on the same page and at the same place and zoom.
    private func keepingPlace(_ change: () -> Void) {
        let destination = pdfView.currentDestination
        let index = destination?.page.flatMap { $0.document?.index(for: $0) }
        let scale = pdfView.scaleFactor, autoScales = pdfView.autoScales, mode = pdfView.displayMode
        let before = pdfView.document
        change()
        guard pdfView.document !== before else { return }
        pdfView.displayMode = mode
        if autoScales { pdfView.autoScales = true } else { pdfView.scaleFactor = scale }
        if let destination, let index, let page = pdfView.document?.page(at: index) {
            pdfView.layoutDocumentView()
            pdfView.go(to: PDFDestination(page: page, at: destination.point))
        }
    }

    private struct FileStamp: Equatable {
        let date: Date?, size: Int?

        init?(_ url: URL) {
            // (A new URL: one remembers what it was asked before.)
            guard let values = try? URL(filePath: url.path).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return nil }
            (date, size) = (values.contentModificationDate, values.fileSize)
        }
    }

    // MARK: Reading position (READER-06)

    @objc private func pageChanged(_ notification: Notification) {
        updateTitle()
        content.syncParallel(from: pdfView)
        schedulePositionSave()
    }

    @objc private func scaleChanged(_ notification: Notification) { schedulePositionSave() }

    func schedulePositionSave() {
        guard restoredPosition else { return }
        positionTask?.cancel()
        positionTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            guard let self else { return }
            if let window = self.window, window.isVisible, window.tabGroup.map({ $0.selectedWindow === window }) ?? true { self.lastViewed = Date() }
            self.noteSeenPages()
            self.savePosition()
        }
    }

    /// The pages of the paper that were on screen for a moment, this time and before.
    private var seenPages: SeenPages?

    /// The pages on screen now count as seen. At the end of a paper most of which was seen, the reader offers to mark it read:
    /// jumping to the last page for its references is not reading it.
    private func noteSeenPages() {
        guard let document = pdfView.document else { return }
        if seenPages?.flags.count != document.pageCount {
            let saved = try? model.library.readingState(fileId: fileId)
            let known = saved?.pageCount == document.pageCount || saved?.pageCount == nil
            seenPages = SeenPages(count: document.pageCount, saved: known ? saved?.seenPages : nil, through: saved?.pageIndex)
        }
        // Only in a tab that is in front, and only pages that really show: not the top of the next one.
        guard window?.isVisible == true else { return }
        let visible = pdfView.visiblePages.filter { page in
            let box = pdfView.convert(page.bounds(for: pdfView.displayBox), from: page)
            let shown = box.intersection(pdfView.bounds)
            return !shown.isNull && (shown.height > box.height * 0.5 || shown.height > pdfView.bounds.height * 0.5)
        }.map { document.index(for: $0) }
        for page in visible { seenPages?.insert(page) }
        guard model.settings.offerMarkAsRead, !content.readOffer.wasOffered, document.pageCount > 1, visible.contains(document.pageCount - 1),
              seenPages?.reached == document.pageCount - 1, model.snapshot.items[itemId]?.readStatus == .reading else { return }
        content.readOffer.wasOffered = true
        content.readOffer.isShown = true
    }

    func savePosition() {
        positionTask?.cancel()
        // A tab opened behind others and never looked at has nothing to remember.
        guard restoredPosition, let lastViewed, let page = pdfView.currentPage, let index = pdfView.document?.index(for: page) else { return }
        // currentDestination can name the page above when only its bottom margin is still visible;
        // the visible page is what the reader expects to come back to.
        let destination = pdfView.currentDestination
        let point = destination?.page === page ? destination!.point : NSPoint(x: 0, y: page.bounds(for: pdfView.displayBox).maxY)
        let state = ReadingState(fileId: fileId, pageIndex: index, pointX: point.x, pointY: point.y,
                                 scale: pdfView.scaleFactor, autoScale: pdfView.autoScales,
                                 displayMode: pdfView.displayMode.rawValue, dateModified: lastViewed,
                                 pageCount: pdfView.document?.pageCount, seenPages: seenPages?.stored)
        // Nothing seen for long enough yet (the paper was closed at once): what was known stays.
        guard seenPages != nil else {
            var kept = state
            let saved = try? model.library.readingState(fileId: fileId)
            kept.pageCount = saved?.pageCount ?? pdfView.document?.pageCount
            kept.seenPages = saved == nil ? "" : saved?.seenPages
                ?? SeenPages(count: kept.pageCount ?? 0, through: saved?.pageIndex).stored
            try? model.library.saveReadingState(kept)
            model.reloadReadingProgress()
            return
        }
        try? model.library.saveReadingState(state)
        model.reloadReadingProgress()
    }

    // MARK: Title and annotation list

    private func updateTitle() {
        guard let window else { return }
        let item = model.snapshot.items[itemId]
        window.title = item?.title ?? fileURL.lastPathComponent
        if let page = pdfView.currentPage, let index = pdfView.document?.index(for: page) {
            state.pageIndex = index
            let label = page.label.flatMap { $0 == String(index + 1) ? nil : String(localized: "（\($0)）") } ?? ""
            let subtitle = String(localized: "第 \(index + 1) / \(state.pageCount) 页\(label)")
            window.subtitle = subtitle
        }
        if let file = model.snapshot.files[fileId] {
            // The paper's files, and the versions of this one filed elsewhere: a loose PDF's translations are loose
            // files of their own, which the tab still names after the original, and the original after them.
            var files = model.snapshot.files(of: itemId)
            let related = model.snapshot.files.values.filter { $0.id == file.translationOf || $0.translationOf == file.id }
            files += related.filter { candidate in !files.contains { $0.id == candidate.id } }
            // Set only when different.
            let title = FileLabel.tabTitle(of: file, item: item, among: files)
            let toolTip = FileLabel.tabToolTip(of: file, item: item, among: files)
            if window.tab.title != title { window.tab.title = title }
            if window.tab.toolTip != toolTip { window.tab.toolTip = toolTip }
        } else {
            window.tab.title = fileURL.lastPathComponent
            window.tab.toolTip = window.title
        }
    }

    private func refreshAnnotationRows() {
        guard let document = pdfView.document else { return }
        var rows: [AnnotationRow] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            for annotation in page.annotations {
                guard let type = annotation.type, ReaderPDFView.editableTypes.contains(type) else { continue }
                let isMarkup = ["Highlight", "Underline", "StrikeOut", "Squiggly"].contains(type)
                rows.append(AnnotationRow(id: ObjectIdentifier(annotation), pageIndex: index,
                                          kind: Self.kindName(type), isHighlight: type == "Highlight", color: annotation.color,
                                          text: isMarkup ? editor.text(of: annotation) ?? "" : annotation.contents ?? "",
                                          comment: isMarkup ? annotation.contents ?? "" : "",
                                          isOffPage: !annotation.bounds.insetBy(dx: 1, dy: 1).intersects(page.bounds(for: .cropBox))))
            }
        }
        state.annotations = rows
    }

    private static func kindName(_ type: String) -> String {
        switch type {
        case "Highlight": String(localized: "高亮")
        case "Underline": String(localized: "下划线")
        case "StrikeOut": String(localized: "删除线")
        case "Squiggly": String(localized: "波浪线")
        case "Text": String(localized: "便签")
        case "FreeText": String(localized: "文本框")
        case "Ink": String(localized: "手绘")
        case "Square": String(localized: "方框")
        default: String(localized: "图形")
        }
    }

    /// Deleted from the list (one undo step, as with ⌫ on the page): also what can't be reached on the page.
    private func deleteAnnotation(_ id: ObjectIdentifier) {
        guard let document = pdfView.document else { return }
        for index in 0..<document.pageCount {
            guard let annotation = document.page(at: index)?.annotations.first(where: { ObjectIdentifier($0) == id }) else { continue }
            if pdfView.selectedAnnotation === annotation { pdfView.selectAnnotation(nil) }
            editor.remove(annotation)
            return
        }
    }

    private func showAnnotation(_ id: ObjectIdentifier) {
        guard let document = pdfView.document else { return }
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index),
                  let annotation = page.annotations.first(where: { ObjectIdentifier($0) == id }) else { continue }
            pdfView.go(to: PDFDestination(page: page, at: NSPoint(x: annotation.bounds.minX, y: annotation.bounds.maxY + 40)))
            editor.resetTool()
            pdfView.selectAnnotation(annotation)
            return
        }
    }

    /// The place on the page a bookmark leads to: its top (and left, when given), as `/XYZ` destinations say.
    /// Nil for destinations of a whole page (`/Fit`, `/XYZ` without a top), which go to the page as before.
    static func outlinePoint(_ destination: PDFDestination) -> CGPoint? {
        let unspecified = CGFloat(kPDFDestinationUnspecifiedValue)
        let point = destination.point
        guard point.y != unspecified, point.y.isFinite, let page = destination.page else { return nil }
        let bounds = page.bounds(for: .cropBox)
        let x = point.x == unspecified || !point.x.isFinite ? bounds.minX : point.x
        return CGPoint(x: x, y: point.y)
    }

    private static func outlineRows(_ outline: PDFOutline?) -> [OutlineRow] {
        guard let outline else { return [] }
        var counter = 0
        func rows(_ node: PDFOutline) -> [OutlineRow] {
            (0..<node.numberOfChildren).compactMap { index in
                guard let child = node.child(at: index) else { return nil }
                counter += 1
                // A bookmark's target is its destination, or the destination of its GoTo action.
                let destination = child.destination ?? (child.action as? PDFActionGoTo)?.destination
                let page = destination?.page.flatMap { $0.document?.index(for: $0) }
                let children = rows(child)
                return OutlineRow(id: counter, title: child.label ?? "—", pageIndex: page,
                                  point: destination.flatMap(Self.outlinePoint), children: children.isEmpty ? nil : children)
            }
        }
        return rows(outline)
    }

    // MARK: Notes (READER-08)

    private func addToNote(_ text: String, pageIndex: Int) {
        let quote = text.split(separator: "\n").map { "> \($0)" }.joined(separator: "\n")
        model.appendToNote(itemId: itemId, String(localized: "\(quote)\n> —— 第 \(pageIndex + 1) 页"))
        showNotes()
    }

    private func addTranslationToNote(source: String, translation: String, pageIndex: Int) {
        let quote = source.split(separator: "\n").map { "> \($0)" }.joined(separator: "\n")
        model.appendToNote(itemId: itemId, String(localized: "\(quote)\n> —— 第 \(pageIndex + 1) 页") + "\n\n" + translation)
        showNotes()
    }

    private func copyAsCitation(_ text: String, pageIndex: Int) {
        var reference = ""
        if let item = model.snapshot.items[itemId], item.kind == .regular {
            let author = item.authors.first.map { item.authors.count > 1 ? "\($0.family) et al." : $0.family } ?? ""
            reference = [author, item.year.map(String.init)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        }
        let citation = reference.isEmpty ? "p. \(pageIndex + 1)" : "\(reference), p. \(pageIndex + 1)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(localized: "“\(text)”（\(citation)）"), forType: .string)
        model.toasts.show(String(localized: "已拷贝为引用"), systemImage: "quote.opening")
    }

    private func showNotes() {
        if !split.isInspectorOpen { split.setInspectorOpen(true) }
        notesFocusRequest += 1
        model.settings.readerRightTab = "notes"
        notesHost.rootView = rightPane(ReaderNotesPanel(model: model, itemId: itemId, focusRequest: notesFocusRequest, choice: notesChoice))
    }

    private func rightPane(_ notes: ReaderNotesPanel) -> ReaderRightPane {
        ReaderRightPane(model: model, notes: notes, chat: chat, settings: model.settings)
    }

    override func editNote(itemId: String) { showNotes() }

    // MARK: Targets

    override var targetItemIds: [String] { [itemId] }
    override var targetFileId: String? { fileId }

    override func quickLook() {
        model.open(fileId: fileId, mode: .preview)
    }

    // MARK: Window delegate

    func windowDidBecomeKey(_ notification: Notification) {
        lastViewed = Date()
        model.chats.register(self)
        reloadIfChangedOnDisk()
        // Before macOS 15 another paper's panel may have changed this toolbar too.
        if !Self.hidesToolbarItems { updateNotesToolbarItems() }
    }

    func windowDidResignKey(_ notification: Notification) {
        lastViewed = Date()
        save()
        savePosition()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        finishWriting()
        guard !save() else { return true }
        let alert = NSAlert()
        alert.messageText = String(localized: "无法保存批注")
        alert.informativeText = String(localized: "关闭后，这次添加的批注会丢失。")
        alert.addButton(withTitle: String(localized: "取消"))
        alert.addButton(withTitle: String(localized: "仍然关闭"))
        alert.buttons[1].hasDestructiveAction = true
        alert.beginSheetModal(for: sender) { [weak self] response in
            if response == .alertSecondButtonReturn {
                self?.isDirty = false
                sender.close()
            }
        }
        return false
    }

    /// A text box or a comment being written, finished (quitting, closing).
    func finishWriting() {
        editor.finishTextBox()
        editor.finishCard()
    }

    func windowWillClose(_ notification: Notification) {
        finishWriting()
        savePosition()
        selectionTranslation.close()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        observers.forEach { $0.cancel() }
        model.chats.unregister(self)
        model.readers.readerDidClose(self)
    }

    // MARK: Find (READER-03)

    @objc func focusSearch(_ sender: Any?) {
        searchItem?.beginSearchInteraction()
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField else { return }
        find(field.stringValue)
    }

    func searchFieldDidEndSearching(_ sender: NSSearchField) { find("") }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            NSEvent.modifierFlags.contains(.shift) ? findPrevious(nil) : findNext(nil)
            return true
        }
        return false
    }

    private func find(_ text: String) {
        guard let document = pdfView.document else { return }
        document.cancelFindString()
        findHits = []
        state.searchHits = []
        state.currentHit = nil
        state.searchQuery = text
        pdfView.highlightedSelections = nil
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else {
            state.isSearching = false
            return
        }
        state.isSearching = true
        state.sidebarTab = .search
        if sidebarItem.isCollapsed { split.setCollapsed(sidebarItem, false) }
        document.beginFindString(text, withOptions: [.caseInsensitive, .diacriticInsensitive])
    }

    nonisolated func classForPage() -> AnyClass { ReaderPage.self }
    /// Sticky notes, text boxes, ink and rectangles are drawn by the reader (NoteAnnotation, TextBoxAnnotation,
    /// InkAnnotation, RectangleAnnotation, sharp on screen through CrispAnnotations); the rest is PDFKit's.
    nonisolated func `class`(forAnnotationType annotationType: String) -> AnyClass {
        switch annotationType {
        case "Text": NoteAnnotation.self
        case "FreeText": TextBoxAnnotation.self
        case "Ink": InkAnnotation.self
        case "Square": RectangleAnnotation.self
        default: PDFAnnotation.self
        }
    }

    nonisolated func didMatchString(_ instance: PDFSelection) {
        nonisolated(unsafe) let selection = instance
        MainActor.assumeIsolated { self.addHit(selection) }
    }

    nonisolated func documentDidEndDocumentFind(_ notification: Notification) {
        MainActor.assumeIsolated {
            state.isSearching = false
            if !findHits.isEmpty && state.currentHit == nil { showHit(0) }
        }
    }

    private func addHit(_ selection: PDFSelection) {
        guard let page = selection.pages.first, let index = pdfView.document?.index(for: page) else { return }
        findHits.append(selection)
        selection.color = .systemYellow.withAlphaComponent(0.5)
        pdfView.highlightedSelections = findHits
        let context = selection.copy() as! PDFSelection
        context.extend(atStart: 40)
        context.extend(atEnd: 60)
        var attributed = AttributedString(SelectionLayout.flowing(context.string ?? ""))
        if let range = attributed.range(of: selection.string ?? "", options: .caseInsensitive) {
            attributed[range].font = .body.bold()
        }
        state.searchHits.append(SearchHit(id: findHits.count - 1, pageIndex: index, pageLabel: page.label ?? "\(index + 1)",
                                          context: attributed))
    }

    private func showHit(_ index: Int) {
        guard findHits.indices.contains(index) else { return }
        state.currentHit = index
        pdfView.select(findHits[index])
    }

    @objc func findNext(_ sender: Any?) {
        guard !findHits.isEmpty else { return }
        showHit(((state.currentHit ?? -1) + 1) % findHits.count)
    }

    @objc func findPrevious(_ sender: Any?) {
        guard !findHits.isEmpty else { return }
        showHit(((state.currentHit ?? 0) - 1 + findHits.count) % findHits.count)
    }

    // MARK: Actions: view

    @objc func zoomIn(_ sender: Any?) { pdfView.zoomIn(sender) }
    @objc func zoomOut(_ sender: Any?) { pdfView.zoomOut(sender) }
    @objc func actualSize(_ sender: Any?) {
        pdfView.autoScales = false
        pdfView.scaleFactor = 1
    }
    @objc func zoomToFit(_ sender: Any?) { pdfView.autoScales = true }
    @objc func setSinglePage(_ sender: Any?) { pdfView.displayMode = .singlePageContinuous; schedulePositionSave() }
    @objc func setTwoPages(_ sender: Any?) { pdfView.displayMode = .twoUpContinuous; schedulePositionSave() }

    @objc func zoomFromToolbar(_ sender: Any?) {
        guard let group = sender as? NSToolbarItemGroup else { return }
        group.selectedIndex == 0 ? pdfView.zoomOut(nil) : pdfView.zoomIn(nil)
    }

    @objc func showReaderSidebarTab(_ sender: Any?) {
        guard let item = sender as? NSMenuItem, let tab = ReaderSidebarTab(rawValue: item.tag) else { return }
        state.sidebarTab = tab
        if sidebarItem.isCollapsed { split.setCollapsed(sidebarItem, false) }
    }

    /// 边翻边看: while this paper is being translated, 对照阅读 shows the pages done so far and follows new ones;
    /// when the translation is filed it switches to it.
    private func followTranslation(_ job: TranslationCoordinator.JobState?, finished: FileRecord?) {
        guard let shown = previewShown else { return }
        if let preview = job?.preview {
            if preview != shown {
                previewShown = preview
                content.replaceParallel(with: preview)
            }
        } else if job == nil {
            previewShown = nil
            if let finished {
                state.parallelFileId = finished.id
                content.replaceParallel(with: model.fileURL(finished))
            }
        }
    }

    /// The preview shown in 对照阅读 while the translation runs.
    private var previewShown: URL?

    var parallelPDFView: PDFView? { content.parallelView }

    var isShowingParallel: Bool { state.parallelFileId != nil || previewShown != nil }

    @objc func toggleParallelReading(_ sender: Any?) {
        if state.parallelFileId != nil || previewShown != nil {
            state.parallelFileId = nil
            previewShown = nil
            content.showParallel(nil)
            return
        }
        if translationFile == nil, let preview = model.translations.jobs[itemId]?.preview {
            previewShown = preview
            content.showParallel(preview)
            content.syncParallel(from: pdfView)
            return
        }
        guard let translation = translationFile else {
            model.toasts.show(String(localized: "这篇论文还没有译文。可以先\"翻译全文\""), systemImage: "character.book.closed")
            return
        }
        state.parallelFileId = translation.id
        content.showParallel(model.fileURL(translation))
        content.syncParallel(from: pdfView)
    }

    /// The translation to read side by side: the newest mono translation of this file, else a dual one.
    private var translationFile: FileRecord? {
        let files = model.snapshot.files.values.filter { $0.translationOf == fileId }.sorted { $0.dateAdded > $1.dateAdded }
        return files.first { $0.translationKind == .mono } ?? files.first
    }

    // MARK: Actions: navigation

    @objc func goToPreviousPage(_ sender: Any?) { pdfView.goToPreviousPage(sender) }
    @objc func goToNextPage(_ sender: Any?) { pdfView.goToNextPage(sender) }
    @objc func goToFirstPage(_ sender: Any?) { pdfView.goToFirstPage(sender) }
    @objc func goToLastPage(_ sender: Any?) { pdfView.goToLastPage(sender) }
    @objc func goBack(_ sender: Any?) { pdfView.goBack(sender) }
    @objc func goForward(_ sender: Any?) { pdfView.goForward(sender) }

    @objc func goToPageNumber(_ sender: Any?) {
        guard let window, let document = pdfView.document else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "前往页面")
        alert.informativeText = String(localized: "输入页码（1–\(document.pageCount)）")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        field.stringValue = "\(state.pageIndex + 1)"
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "前往"))
        alert.addButton(withTitle: String(localized: "取消"))
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            let text = field.stringValue.trimmingCharacters(in: .whitespaces)
            // A page label ("iv", "S3") or a number.
            let page = (0..<document.pageCount).lazy.compactMap { document.page(at: $0) }.first { $0.label == text }
                ?? Int(text).flatMap { document.page(at: max(1, min($0, document.pageCount)) - 1) }
            if let page { self.pdfView.go(to: page) } else { NSSound.beep() }
        }
    }

    // MARK: Actions: annotations

    @objc func selectTool(_ sender: Any?) {
        let index = (sender as? NSMenuItem)?.tag ?? (sender as? NSToolbarItemGroup)?.selectedIndex ?? 0
        guard let tool = AnnotationTool(rawValue: index) else { return }
        // The tool already chosen, clicked again on the toolbar: its menu (colours, width, size).
        if sender is NSToolbarItemGroup, tool == state.tool, tool.hasToolbarMenu {
            showToolMenu(for: tool)
            return
        }
        choose(tool, toggles: sender is NSMenuItem)
    }

    // MARK: 标记工具栏

    private var markupObserver: ObservationLoop?

    private func configureMarkupBar() {
        let bar = content.markupBar
        // A tool clicked on the bar; the chosen one clicked again is put down, as in Preview.
        bar.onTool = { [weak self] tool in self?.choose(tool, toggles: true) }
        bar.onStyle = { [weak self] anchor in
            guard let self, let menu = self.toolMenu(for: self.state.tool) else { return }
            // Under the bar, or beside it where it lies down the side.
            let below = NSPoint(x: 0, y: anchor.isFlipped ? anchor.bounds.maxY + 8 : -8)
            let beside = NSPoint(x: anchor.bounds.maxX + 8, y: anchor.isFlipped ? 0 : anchor.bounds.maxY)
            self.content.markupDock.hold { menu.popUp(positioning: nil, at: bar.isVertical ? beside : below, in: anchor) }
        }
        bar.onSettings = { AppDelegate.shared.showToolbarSettings() }
        let dock = content.markupDock
        dock.onPlacement = { [weak self] place in self?.model.settings.markupBarPlacement = place }
        dock.place(model.settings.markupBarPlacement, animated: false)
        dock.show(markupBarShown, animated: false)
        // 设置 ▸ 阅读 ▸ 工具条, and the bar dragged in another window.
        markupObserver = ObservationLoop { [weak self] in
            guard let self else { return }
            let settings = self.model.settings
            let dock = self.content.markupDock
            dock.setLook(.init(transparency: settings.markupBarTransparency, size: settings.markupBarSize,
                               highlight: settings.markupBarHighlight, hiddenTools: settings.markupBarHiddenTools))
            dock.idle = .seconds(settings.markupBarHideDelay)
            dock.autoHides = settings.markupBarAutoHide
            dock.place(settings.markupBarPlacement, animated: true)
        }
    }

    @objc func toggleMarkupBar(_ sender: Any?) {
        markupBarShown.toggle()
        // Hiding the bar puts the tool down (the pointer is left), as closing Preview's does.
        if !markupBarShown, state.tool != .select { choose(.select, toggles: false) }
    }

    /// The bar's look: the chosen tool, and its colour (or the eraser's size) in the well.
    private func updateMarkupBar() {
        let tool = state.tool
        let style: MarkupStyleWell.Style = tool == .eraser ? .eraser
            : tool.hasColor ? .color(state.color(for: tool).nsColor) : .none
        content.markupBar.update(tool: tool, style: style)
        // One left off the bar is on it while it is in use.
        content.markupDock.resized()
        content.markupDock.used()
        // A tool chosen from the menu or with its shortcut brings the bar, so what is chosen can be seen.
        if tool != .select, !markupBarShown { markupBarShown = true }
    }

    func choose(_ tool: AnnotationTool, toggles: Bool) {
        // A tool ends 编辑 PDF 文字 and a text box being written: one thing at a time.
        if isEditingPDFText { toggleTextEditing(nil) }
        editor.finishTextBox()
        // Choosing a markup tool with text already selected marks that text right away.
        if let type = tool.markupType { pdfView.markSelection(type) }
        state.tool = state.tool == tool && toggles ? .select : tool
    }

    /// Shows a tool's menu under the toolbar, where the click was.
    private func showToolMenu(for tool: AnnotationTool) {
        guard let window, let menu = toolMenu(for: tool) else { return }
        let click = NSApp.currentEvent.map { $0.window === window ? $0.locationInWindow : nil } ?? nil
        // Just under the toolbar: the bottom of the window's title bar area.
        let toolbarBottom = Self.toolbarView(in: window).map { $0.convert($0.bounds, to: nil).minY } ?? window.contentLayoutRect.maxY
        let x = (click?.x ?? window.frame.width / 2) - 14
        let onScreen = window.convertPoint(toScreen: NSPoint(x: x, y: toolbarBottom - 4))
        menu.popUp(positioning: nil, at: onScreen, in: nil)
    }

    private static func toolbarView(in window: NSWindow) -> NSView? {
        func find(_ view: NSView) -> NSView? {
            if String(describing: type(of: view)) == "NSToolbarView" { return view }
            for child in view.subviews { if let hit = find(child) { return hit } }
            return nil
        }
        return window.contentView?.superview.flatMap(find)
    }

    /// The toolbar's tool images, each tool that shows its colour in its current one.
    private func updateToolImages() {
        updateMarkupBar()
        guard let group = toolGroup else { return }
        group.selectedIndex = state.tool.rawValue
        for (index, tool) in AnnotationTool.allCases.enumerated() where group.subitems.indices.contains(index) {
            group.subitems[index].image = AnnotationToolImage.make(tool, color: tool.showsColorOnToolbar ? state.color(for: tool).nsColor : nil)
        }
    }

    /// A colour chosen in a tool's menu: the tool takes it (and is chosen), and the selected annotation, when that tool
    /// made it, is recoloured.
    private func choose(_ color: ToolColor, for tool: AnnotationTool) {
        state.colors[tool] = color.key
        model.settings.annotationToolColors[tool.key] = color.key
        if color.preset == nil { remember(custom: color) }
        if let annotation = pdfView.selectedAnnotation, AnnotationTool.forAnnotationType(annotation.type) == tool {
            editor.setColor(annotation, color.nsColor)
        } else if let type = tool.markupType {
            pdfView.markSelection(type)
        }
        if isEditingPDFText { toggleTextEditing(nil) }
        state.tool = tool
    }

    /// A colour mixed in the colour panel joins the ones every tool offers (the newest five).
    func remember(custom color: ToolColor) {
        var list = state.customColors.filter { $0 != color.key }
        list.insert(color.key, at: 0)
        state.customColors = Array(list.prefix(5))
        model.settings.annotationCustomColors = state.customColors
    }

    /// The colour panel, for a tool's own colour.
    private func mixColor(for tool: AnnotationTool) {
        colorPanel.show(initial: state.color(for: tool).nsColor) { [weak self] color in
            self?.choose(ToolColor(color), for: tool)
        }
    }

    /// A tool's menu: its colours (the last circle mixes one's own), and the pen's width, the text size or the eraser's
    /// size, each shown as what it looks like.
    func toolMenu(for tool: AnnotationTool) -> NSMenu? {
        let menu = NSMenu()
        if tool == .eraser {
            menu.addItem(.sectionHeader(title: String(localized: "橡皮擦大小")))
            let sizes = InkEraser.Size.allCases
            // Rings in even steps (the sizes double, which would make the small one a speck beside the large one).
            let rings: [CGFloat] = [9, 14, 20]
            menu.addItem(.sizeRow(sizes.enumerated().map { .init(name: $1.title, kind: .ring(rings[min($0, rings.count - 1)])) },
                                  selected: sizes.firstIndex(of: state.eraserSize), label: String(localized: "橡皮擦大小")) {
                [weak self] index in self?.choose(sizes[index])
            })
            return menu
        }
        guard tool.hasColor else { return nil }
        let choices = state.choices(for: tool)
        let current = state.color(for: tool)
        menu.addItem(.sectionHeader(title: tool == .text ? String(localized: "文字颜色") : String(localized: "\(tool.title)颜色")))
        menu.addItem(.colorSwatches(choices.map { .init(name: $0.title, color: $0.nsColor) } + [.custom], selected: choices.firstIndex(of: current)) {
            [weak self] index in
            if index < choices.count { self?.choose(choices[index], for: tool) } else { self?.mixColor(for: tool) }
        })
        if tool == .ink || tool == .rectangle {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: String(localized: "粗细")))
            let widths = AnnotationToolOptions.inkWidths
            let dots: [CGFloat] = [4, 7, 10, 14]
            menu.addItem(.sizeRow(widths.enumerated().map { .init(name: $1.title, kind: .dot(dots[min($0, dots.count - 1)], current.nsColor)) },
                                  selected: widths.firstIndex { $0.width == (tool == .ink ? model.settings.inkLineWidth : model.settings.rectangleLineWidth) },
                                  label: String(localized: "粗细")) {
                [weak self] index in
                if tool == .ink { self?.model.settings.inkLineWidth = widths[index].width } else { self?.model.settings.rectangleLineWidth = widths[index].width }
                self?.state.tool = tool
            })
        }
        if tool == .text {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: String(localized: "字号")))
            let sizes = AnnotationToolOptions.textSizes
            menu.addItem(.sizeRow(sizes.map { .init(name: String(localized: "\($0.title)（\(Int($0.size)) pt）"), kind: .letter(CGFloat($0.size) - 1)) },
                                  selected: sizes.firstIndex { $0.size == model.settings.textBoxFontSize }, label: String(localized: "字号")) {
                [weak self] index in
                self?.model.settings.textBoxFontSize = sizes[index].size
                self?.state.tool = .text
            })
        }
        return menu
    }

    // MARK: Actions: eraser size (READER-30)

    @objc func selectEraserSize(_ sender: Any?) {
        guard let item = sender as? NSMenuItem, InkEraser.Size.allCases.indices.contains(item.tag) else { return }
        choose(InkEraser.Size.allCases[item.tag])
    }

    /// A size is chosen to erase with: the eraser becomes the tool, and the size is remembered.
    private func choose(_ size: InkEraser.Size) {
        state.eraserSize = size
        model.settings.readerEraserSize = size.rawValue
        state.tool = .eraser
    }

    private func stepEraserSize(by step: Int) {
        let sizes = InkEraser.Size.allCases
        guard let index = sizes.firstIndex(of: state.eraserSize) else { return }
        choose(sizes[min(max(index + step, 0), sizes.count - 1)])
    }

    /// The eraser's sizes (right-click while erasing): the same plain list as its toolbar menu.
    private func eraserSizeMenu() -> NSMenu { toolMenu(for: .eraser) ?? NSMenu() }

    @objc func addSelectionToNote(_ sender: Any?) {
        if let selected = pdfView.selectedText {
            addToNote(selected.text, pageIndex: selected.pageIndex)
        } else if let annotation = pdfView.selectedAnnotation, let text = editor.text(of: annotation),
                  let page = annotation.page, let index = pdfView.document?.index(for: page) {
            addToNote(text, pageIndex: index)
        }
    }

    @objc func deleteSelectedAnnotation(_ sender: Any?) {
        if let annotation = pdfView.selectedAnnotation { editor.remove(annotation) }
    }

    private var exportableHighlights: [AnnotationRow] {
        state.annotations.filter { $0.isHighlight && !$0.text.isEmpty }
    }

    func highlightsMarkdown() -> String? {
        let highlights = exportableHighlights
        guard !highlights.isEmpty else { return nil }
        return highlights.map { row in
            let quote = "> \(row.text)"
            return String(localized: "\(quote)\n> —— 第 \(row.pageIndex + 1) 页")
        }.joined(separator: "\n\n") + "\n"
    }

    @objc func exportHighlights(_ sender: Any?) {
        guard let window, let markdown = highlightsMarkdown() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        let name = fileURL.deletingPathExtension().lastPathComponent
        panel.nameFieldStringValue = FileNamer.sanitize("\(name) - \(String(localized: "高亮"))") + ".md"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try markdown.write(to: url, atomically: true, encoding: .utf8)
                self?.model.toasts.show(String(localized: "已导出高亮"), systemImage: "checkmark.circle")
            } catch {
                self?.model.toasts.show(String(localized: "导出失败：\(error.localizedDescription)"), systemImage: "exclamationmark.triangle")
            }
        }
    }

    @objc func delete(_ sender: Any?) { deleteSelectedAnnotation(sender) }

    @objc func printDocument(_ sender: Any?) {
        pdfView.print(with: NSPrintInfo.shared, autoRotate: true)
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(selectTool(_:)):
            menuItem.state = state.tool.rawValue == menuItem.tag ? .on : .off
            return true
        case #selector(toggleMarkupBar(_:)):
            menuItem.title = markupBarShown ? String(localized: "隐藏标记工具栏") : String(localized: "显示标记工具栏")
            return true
        case #selector(toggleTextEditing(_:)):
            menuItem.state = isEditingPDFText ? .on : .off
            return pdfView.document?.isEncrypted != true
        case #selector(recognizeText(_:)):
            return model.snapshot.files[fileId]?.isPDF == true && !model.ocr.isRecognizing(fileId)
        case #selector(selectEraserSize(_:)):
            menuItem.state = InkEraser.Size.allCases.firstIndex(of: state.eraserSize) == menuItem.tag ? .on : .off
            return true
        case #selector(setSinglePage(_:)):
            menuItem.state = pdfView.displayMode == .singlePageContinuous ? .on : .off
            return true
        case #selector(setTwoPages(_:)):
            menuItem.state = pdfView.displayMode == .twoUpContinuous ? .on : .off
            return true
        case #selector(zoomToFit(_:)):
            menuItem.state = pdfView.autoScales ? .on : .off
            return true
        case #selector(zoomIn(_:)): return pdfView.canZoomIn
        case #selector(zoomOut(_:)): return pdfView.canZoomOut
        case #selector(goToPreviousPage(_:)), #selector(goToFirstPage(_:)): return pdfView.canGoToPreviousPage
        case #selector(goToNextPage(_:)), #selector(goToLastPage(_:)): return pdfView.canGoToNextPage
        case #selector(goBack(_:)): return pdfView.canGoBack
        case #selector(goForward(_:)): return pdfView.canGoForward
        case #selector(findNext(_:)), #selector(findPrevious(_:)): return !findHits.isEmpty
        case #selector(showReaderSidebarTab(_:)):
            menuItem.state = state.sidebarTab.rawValue == menuItem.tag && !sidebarItem.isCollapsed ? .on : .off
            return true
        case #selector(toggleParallelReading(_:)):
            menuItem.state = state.parallelFileId != nil || previewShown != nil ? .on : .off
            return state.parallelFileId != nil || previewShown != nil || translationFile != nil || model.translations.jobs[itemId]?.preview != nil
        case #selector(addSelectionToNote(_:)):
            return pdfView.hasSelectedText || pdfView.selectedAnnotation != nil
        case #selector(exportHighlights(_:)):
            return !exportableHighlights.isEmpty
        case #selector(deleteSelectedAnnotation(_:)), #selector(delete(_:)):
            return pdfView.selectedAnnotation != nil
        default:
            return super.validateMenuItem(menuItem)
        }
    }

    // MARK: Toolbar

    func configureToolbar() {
        let toolbar = NSToolbar(identifier: "ReaderToolbar2")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = UserDefaults.keepsLayout
        window?.toolbar = toolbar
        removeNotesTitleFromSavedToolbar(toolbar)
        if Self.hidesToolbarItems { addPanelItems(Self.panelItems, to: toolbar) }
        addEditButtonToSavedToolbar(toolbar)
        replaceToolsWithMarkupInSavedToolbar(toolbar)
    }

    /// 编辑 PDF came in 1.3: it joins toolbars saved before, once, after 翻译 (taken out again, it stays out).
    private func addEditButtonToSavedToolbar(_ toolbar: NSToolbar) {
        let key = "ReaderToolbarHasEditText"
        guard toolbar.autosavesConfiguration, !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        guard !toolbar.items.contains(where: { $0.itemIdentifier == .readerEditText }) else { return }
        let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == .readerTranslate }).map { $0 + 1 } ?? toolbar.items.count
        toolbar.insertItem(withItemIdentifier: .readerEditText, at: index)
    }

    /// The row of tools gave way to 标记 (the tools are on 标记工具栏) in 1.4: toolbars saved before swap it, once. Added
    /// back from 自定工具栏…, the row stays.
    private func replaceToolsWithMarkupInSavedToolbar(_ toolbar: NSToolbar) {
        let key = "ReaderToolbarHasMarkup"
        guard toolbar.autosavesConfiguration, !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        guard !toolbar.items.contains(where: { $0.itemIdentifier == .readerMarkup }) else { return }
        if let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == .readerTools }) {
            toolbar.removeItem(at: index)
            toolbar.insertItem(withItemIdentifier: .readerMarkup, at: index)
        } else {
            let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == .readerTranslate }) ?? toolbar.items.count
            toolbar.insertItem(withItemIdentifier: .readerMarkup, at: index)
        }
    }

    /// The notes title was a toolbar item for a while (macOS 26 drew it as a button): it goes from saved toolbars.
    private func removeNotesTitleFromSavedToolbar(_ toolbar: NSToolbar) {
        if let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == .readerNotesTitle }) { toolbar.removeItem(at: index) }
        // 放回标签页 belongs to a window standing apart, put in and taken out as that changes; so do the notes panel's
        // menu and button, there while the panel is open.
        for id in [NSToolbarItem.Identifier.folioReturnToTabs] + (Self.hidesToolbarItems ? [] : Self.panelItems) {
            if let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == id }) { toolbar.removeItem(at: index) }
        }
    }

    static let notesMenuFont = Font.system(size: 13, weight: .semibold)

    /// What is over the right pane, in its order.
    private static let panelItems: [NSToolbarItem.Identifier] = [.readerPaneTabs, .readerNotesDocument, .readerNotesOpen, .readerChatActions, .readerInspectorStyle]

    /// Every reader's toolbar has the panel's items, hidden while its own panel is closed. Taking them out and putting
    /// them back would do so in all open papers (toolbars of one identifier are kept alike) and lay out each window anew:
    /// a flash. Before macOS 15 items cannot be hidden.
    private static let hidesToolbarItems: Bool = {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "FolioWithoutHiddenItems") { return false }
        #endif
        if #available(macOS 15, *) { return true } else { return false }
    }()

    private func addPanelItems(_ ids: [NSToolbarItem.Identifier], to toolbar: NSToolbar) {
        for id in ids where !toolbar.items.contains(where: { $0.itemIdentifier == id }) {
            func index(after id: NSToolbarItem.Identifier) -> Int? { toolbar.items.firstIndex { $0.itemIdentifier == id }.map { $0 + 1 } }
            let place = switch id {
            case .readerPaneTabs: index(after: .inspectorTrackingSeparator)
            case .readerNotesDocument: index(after: .readerPaneTabs)
            case .readerInspectorStyle: toolbar.items.firstIndex { $0.itemIdentifier == .toggleInspector }
            default: toolbar.items.firstIndex { $0.itemIdentifier == .readerInspectorStyle || $0.itemIdentifier == .toggleInspector }
            }
            toolbar.insertItem(withItemIdentifier: id, at: place ?? toolbar.items.count)
        }
    }

    /// Over the right pane: 笔记 | 对话, then the notes' document menu and 在标签页中打开, or the chat's buttons. Floating,
    /// the panel has them in its own header; beside the pages, they are toolbar items while it is open.
    func updateNotesToolbarItems() {
        guard let toolbar = window?.toolbar, let notesItem else { return }
        let onChat = model.settings.readerRightTab == "chat"
        fitPanelHeader()
        floatingPaneTabs?.selectedSegment = onChat ? 1 : 0
        (paneTabsItem?.view as? NSSegmentedControl)?.selectedSegment = onChat ? 1 : 0
        floatingNotesOpenButton?.isHidden = onChat || header.narrow
        floatingNotesMenu?.isHidden = onChat
        floatingChatActions?.isHidden = !onChat
        let open = !notesItem.isCollapsed && !model.settings.inspectorFloating
        let wanted: [NSToolbarItem.Identifier: Bool] = [
            .readerPaneTabs: open, .readerNotesDocument: open && !onChat, .readerNotesOpen: open && !onChat && !header.narrow,
            .readerChatActions: open && onChat, .readerInspectorStyle: open,
        ]
        if #available(macOS 15, *), Self.hidesToolbarItems {
            for item in toolbar.items {
                if let show = wanted[item.itemIdentifier], item.isHidden == show { item.isHidden = !show }
            }
            return
        }
        // (The change is made in every paper's toolbar: that of the paper in front counts. The others put theirs right when
        // they come to the front.)
        if let front = window?.tabGroup?.selectedWindow, front !== window { return }
        for (id, show) in wanted where !show {
            if let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == id }) { toolbar.removeItem(at: index) }
        }
        addPanelItems(Self.panelItems.filter { wanted[$0] == true }, to: toolbar)
    }

    /// The panel's header in the room it has: narrow, the chat's buttons become one menu, and 在标签页中打开 goes into the
    /// notes' menu. All of it always fits: with one item too many the toolbar puts » at the window's edge, pushes the
    /// panel's button away from there and leaves out the one that makes the panel float.
    private func fitPanelHeader() {
        guard let notesItem else { return }
        let width = split.floatingInspector.map { $0.nextWidth } ?? (notesItem.isCollapsed ? 0 : notesPane.view.frame.width)
        guard width > 0 else { return }
        fitHeader(width)
    }

    private func fitHeader(_ width: CGFloat) {
        header.fit(width)
        for constraint in chatActionsWidths where constraint.constant != header.chatActionsWidth { constraint.constant = header.chatActionsWidth }
    }

    /// The chat's buttons at the width they are to have: SwiftUI measures them late, or not at all in a tab behind
    /// another, and the toolbar would find no room for them.
    private func makeChatActions() -> NSView {
        let host = NSHostingView(rootView: ReaderChatActions(controller: chat, header: header))
        host.safeAreaRegions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        let width = host.widthAnchor.constraint(equalToConstant: header.chatActionsWidth)
        NSLayoutConstraint.activate([width, host.heightAnchor.constraint(equalToConstant: 34)])
        chatActionsWidths.append(width)
        return host
    }

    /// 笔记 | 对话 in the toolbar, over a panel of this width beside the pages: icons while it is narrow.
    private static func fitPaneTabs(_ control: NSSegmentedControl, in width: CGFloat) {
        let tabs = [InspectorTab.notes, .chat]
        let font = control.font ?? .systemFont(ofSize: NSFont.systemFontSize)
        let words = tabs.map { max(52, ceil(($0.title as NSString).size(withAttributes: [.font: font]).width) + 18) }
        FloatingInspector.fitToolbarTabs(control, titles: tabs.map(\.title), symbols: tabs.map(\.symbol), wordWidths: words, symbolWidth: 38,
                                         compact: width > 0 && width < words.reduce(230, +))
    }

    @objc private func notesPaneResized(_ notification: Notification) {
        guard !notesItem.isCollapsed, let control = paneTabsItem?.view as? NSSegmentedControl else { return }
        Self.fitPaneTabs(control, in: notesPane.view.frame.width)
        let narrow = header.narrow
        fitPanelHeader()
        if header.narrow != narrow { updateNotesToolbarItems() }
    }

    /// Narrow, the floating panel's 笔记 | 对话 become two icons, so that its header fits in it.
    private func updatePaneTabsWidth(_ width: CGFloat) {
        guard let tabs = floatingPaneTabs, width > 0 else { return }
        fitHeader(width)
        // Beside them: the notes' menu or the chat's buttons, and the panel's own two.
        FloatingInspector.fitTabs(tabs, symbols: [InspectorTab.notes.symbol, InspectorTab.chat.symbol], in: width - 233)
    }

    /// The right panel floating over the pages, or beside them (设置 ▸ 外观 ▸ 右侧栏样式), from its own header or the toolbar.
    @objc func toggleInspectorStyle(_ sender: Any?) {
        model.settings.inspectorFloating.toggle()
    }

    @objc private func paneTabChosen(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 1 { openChat(); chat.focusComposer() } else { model.settings.readerRightTab = "notes" }
    }

    @objc private func openNotesDocumentInTab(_ sender: Any?) {
        ItemDocumentsMenu.openInTab(model: model, itemId: itemId, choice: notesChoice)
    }

    /// The two panel buttons are the last to go when the toolbar runs out of room: they were the first (standard
    /// priority beside the panel's high-priority tabs and actions), so a narrow right panel lost its own close button.
    func toolbarWillAddItem(_ notification: Notification) {
        guard let item = notification.userInfo?["item"] as? NSToolbarItem else { return }
        switch item.itemIdentifier {
        case .toggleInspector, .toggleSidebar, .readerInspectorStyle: item.visibilityPriority = .user
        default: break
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, .toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, .readerZoom, .space, .readerMarkup,
         .readerTranslate, .readerEditText, .readerSearch, .inspectorTrackingSeparator]
            + (Self.hidesToolbarItems ? [.readerPaneTabs, .readerNotesDocument, .flexibleSpace, .readerNotesOpen, .readerChatActions, .readerInspectorStyle]
                : [.flexibleSpace]) + [.toggleInspector]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.readerTools, .readerPrint, .folioReveal, .folioRevealInLibrary, .folioReturnToTabs, .space, .flexibleSpace]
            + (Self.hidesToolbarItems ? [] : [.readerNotesDocument, .readerNotesOpen, .readerInspectorStyle])
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case .folioReturnToTabs:
            return makeReturnToTabsItem()
        case .readerNotesDocument:
            let host = NSHostingView(rootView: NotesMenuHolder(model: model, itemId: itemId, choice: notesChoice, header: header))
            if flag { notesMenuHost = host }
            let item = NSToolbarItem(itemIdentifier: id)
            item.view = host
            item.label = String(localized: "笔记")
            item.paletteLabel = String(localized: "笔记与文档")
            item.toolTip = String(localized: "选择要编辑的笔记或文档")
            if #available(macOS 26.0, *) { item.isBordered = false }
            return item
        case .readerPaneTabs:
            let control = NSSegmentedControl(labels: [String(localized: "笔记"), String(localized: "对话")], trackingMode: .selectOne,
                                             target: self, action: #selector(paneTabChosen(_:)))
            control.selectedSegment = model.settings.readerRightTab == "chat" ? 1 : 0
            control.setAccessibilityIdentifier("readerRightTabs")
            Self.fitPaneTabs(control, in: notesItem?.viewController.view.frame.width ?? 0)
            let item = NSToolbarItem(itemIdentifier: id)
            item.view = control
            item.label = String(localized: "笔记与对话")
            item.paletteLabel = String(localized: "笔记与对话")
            item.visibilityPriority = .high
            if flag { paneTabsItem = item }
            return item
        case .readerChatActions:
            let item = NSToolbarItem(itemIdentifier: id)
            item.view = makeChatActions()
            item.label = String(localized: "对话")
            item.paletteLabel = String(localized: "对话")
            item.visibilityPriority = .high
            return item
        case .readerInspectorStyle:
            let item = NSToolbarItem(itemIdentifier: id)
            item.image = NSImage(systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: String(localized: "浮空显示右侧栏"))
            item.label = String(localized: "浮空显示右侧栏")
            item.toolTip = String(localized: "浮空显示右侧栏")
            item.target = self
            item.action = #selector(toggleInspectorStyle(_:))
            return item
        case .readerNotesOpen:
            let item = NSToolbarItem(itemIdentifier: id)
            item.image = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: String(localized: "在标签页中打开"))
            item.label = String(localized: "在标签页中打开")
            item.toolTip = String(localized: "在标签页中打开")
            item.target = self
            item.action = #selector(openNotesDocumentInTab(_:))
            return item
        case .readerZoom:
            let group = NSToolbarItemGroup(itemIdentifier: id,
                                           images: [NSImage(systemSymbolName: "minus.magnifyingglass", accessibilityDescription: String(localized: "缩小"))!,
                                                    NSImage(systemSymbolName: "plus.magnifyingglass", accessibilityDescription: String(localized: "放大"))!],
                                           selectionMode: .momentary, labels: [String(localized: "缩小"), String(localized: "放大")],
                                           target: nil, action: #selector(zoomFromToolbar(_:)))
            group.label = String(localized: "缩放")
            group.paletteLabel = String(localized: "缩放")
            // Where the toolbar runs out of room (the notes panel open), the pair folds into one menu button: it shows a
            // magnifier, not an empty button with an arrow.
            group.image = NSImage(systemSymbolName: "plus.magnifyingglass", accessibilityDescription: String(localized: "缩放"))
            group.toolTip = String(localized: "缩放")
            group.visibilityPriority = .low
            return group
        case .readerMarkup:
            // One toggle, drawn pressed while the bar is shown (a group of one keeps that look in every toolbar style).
            let image = NSImage(systemSymbolName: "pencil.tip.crop.circle", accessibilityDescription: String(localized: "标记"))!
            let group = NSToolbarItemGroup(itemIdentifier: id, images: [image], selectionMode: .selectAny,
                                           labels: [String(localized: "标记")], target: self, action: #selector(toggleMarkupBar(_:)))
            group.label = String(localized: "标记")
            group.paletteLabel = String(localized: "标记工具栏")
            group.toolTip = String(localized: "显示标记工具栏（⇧⌘A）")
            group.subitems.first?.toolTip = group.toolTip
            group.setSelected(markupBarShown, at: 0)
            group.visibilityPriority = .high
            markupItem = group
            return group
        case .readerTools:
            let tools = AnnotationTool.allCases
            let group = NSToolbarItemGroup(itemIdentifier: id,
                                           images: tools.map { AnnotationToolImage.make($0, color: $0.showsColorOnToolbar ? state.color(for: $0).nsColor : nil) },
                                           selectionMode: .selectOne, labels: tools.map(\.title),
                                           target: nil, action: #selector(selectTool(_:)))
            group.label = String(localized: "批注工具")
            group.paletteLabel = String(localized: "批注工具")
            group.selectedIndex = state.tool.rawValue
            for (index, tool) in tools.enumerated() {
                group.subitems[index].toolTip = tool.hasToolbarMenu
                    ? String(localized: "\(tool.title)（⌃⌘\(tool.keyEquivalent.uppercased())）：再点一次选择颜色和样式")
                    : String(localized: "\(tool.title)（⌃⌘\(tool.keyEquivalent.uppercased())）")
            }
            group.controlRepresentation = .expanded
            toolGroup = group
            return group
        case .readerTranslate:
            let menu = NSMenu()
            menu.addItem(withTitle: String(localized: "翻译全文…"), action: #selector(translateDocument(_:)), keyEquivalent: "")
            menu.addItem(withTitle: String(localized: "对照阅读"), action: #selector(toggleParallelReading(_:)), keyEquivalent: "")
            menu.addItem(withTitle: String(localized: "取消翻译"), action: #selector(cancelTranslation(_:)), keyEquivalent: "")
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.menu = menu
            item.showsIndicator = false
            item.label = String(localized: "翻译")
            item.paletteLabel = String(localized: "翻译")
            item.toolTip = String(localized: "保留排版翻译全文、对照阅读")
            item.image = TranslationIcon.fullText(accessibilityDescription: String(localized: "翻译"))
            return item
        case .readerSearch:
            let item = NSSearchToolbarItem(itemIdentifier: id)
            item.label = String(localized: "查找")
            item.paletteLabel = String(localized: "在文档中查找")
            item.searchField.placeholderString = String(localized: "在文档中查找")
            item.searchField.delegate = self
            item.searchField.sendsSearchStringImmediately = false
            item.preferredWidthForSearchField = 160
            // The field would otherwise stretch over all free toolbar space.
            item.searchField.widthAnchor.constraint(lessThanOrEqualToConstant: 200).isActive = true
            searchItem = item
            return item
        case .readerEditText:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = String(localized: "编辑 PDF")
            item.paletteLabel = String(localized: "编辑 PDF 文字")
            item.toolTip = String(localized: "编辑 PDF 中的文字")
            item.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: item.label)
            item.action = #selector(toggleTextEditing(_:))
            textEditItem = item
            return item
        case .readerPrint:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = String(localized: "打印")
            item.paletteLabel = String(localized: "打印")
            item.image = NSImage(systemSymbolName: "printer", accessibilityDescription: String(localized: "打印"))
            item.action = #selector(printDocument(_:))
            return item
        case .folioRevealInLibrary:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = String(localized: "在文献库中显示")
            item.paletteLabel = item.label
            item.toolTip = item.label
            item.image = NSImage(systemSymbolName: "scope", accessibilityDescription: item.label)
            item.action = #selector(revealInLibrary(_:))
            return item
        case .folioReveal:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = String(localized: "在 Finder 中显示")
            item.paletteLabel = item.label
            item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: item.label)
            item.action = #selector(revealInFinder(_:))
            return item
        default:
            return nil
        }
    }

}

extension NSToolbarItem.Identifier {
    static let readerZoom = NSToolbarItem.Identifier("ReaderZoom")
    static let readerTools = NSToolbarItem.Identifier("ReaderTools")
    static let readerMarkup = NSToolbarItem.Identifier("ReaderMarkup")
    static let readerTranslate = NSToolbarItem.Identifier("ReaderTranslate")
    static let readerSearch = NSToolbarItem.Identifier("ReaderSearch")
    static let readerPrint = NSToolbarItem.Identifier("ReaderPrint")
    static let readerEditText = NSToolbarItem.Identifier("ReaderEditText")
    static let readerNotesTitle = NSToolbarItem.Identifier("ReaderNotesTitle")
    /// The notes panel's document menu and 在标签页中打开, over the panel while it is open (never saved in layouts).
    static let readerNotesDocument = NSToolbarItem.Identifier("ReaderNotesDocument")
    static let readerNotesOpen = NSToolbarItem.Identifier("ReaderNotesOpen")
    /// 笔记 | 对话 over the panel, and the chat's history, new chat and more (never saved in layouts either).
    static let readerPaneTabs = NSToolbarItem.Identifier("ReaderPaneTabs")
    static let readerChatActions = NSToolbarItem.Identifier("ReaderChatActions")
    static let readerInspectorStyle = NSToolbarItem.Identifier("ReaderInspectorStyle")
}

/// The PDF, plus the translation beside it while 对照阅读 is on (READER-10).
final class ReaderContentViewController: NSViewController, NSSplitViewDelegate {
    let pdfView: ReaderPDFView
    private let splitView = NSSplitView()
    private(set) var parallelView: PDFView?
    private var isSyncing = false

    init(pdfView: ReaderPDFView) {
        self.pdfView = pdfView
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    /// Shown over the pages while this paper is being translated.
    private let translationHUD = TranslationProgressHUD()
    func readOfferPoint() -> NSPoint? {
        guard readOffer.isShown, readOfferHost.bounds.width > 60 else { return nil }
        return readOfferHost.convert(NSPoint(x: readOfferHost.bounds.maxX - 70, y: readOfferHost.bounds.midY), to: nil)
    }
    /// 扫描件: the offer to recognise its text, then the progress (OCR-01).
    let scanBanner = ScanBannerState()
    /// The offer to mark the paper read, at its end.
    let readOffer = ReadOfferState()
    private lazy var readOfferHost = ReadOfferHost(rootView: ReadOfferBanner(state: readOffer))
    private lazy var scanBannerHost = ScanBannerHost(rootView: ScanBanner(state: scanBanner))
    /// 标记工具栏, over the top of the pages while it is shown.
    let markupBar = MarkupBar()
    private(set) lazy var markupDock = MarkupBarDock(bar: markupBar, in: view)
    private var scanBannerTop: NSLayoutConstraint?
    private let backdrop: TranslucentBackdrop = {
        let backdrop = TranslucentBackdrop()
        backdrop.drawsBlur = false
        return backdrop
    }()
    private var opaqueBackground: NSColor?
    /// Pages that fit the width follow it while a pane beside them slides, with the line at the top staying there.
    /// (Kept at their scale until the slide was over, they jumped at its end: a flash of the whole page.)
    private var slides: [PageSlide] = []

    func panesWillSlide() {
        slides = [pdfView, parallelView].compactMap { $0 }.filter(\.autoScales).compactMap(PageSlide.init)
    }

    func panesDidSlide() {
        slides.forEach { $0.finish() }
        slides = []
    }

    /// 背景透明度: the grey around the pages becomes frosted glass; the pages stay as they are.
    func setTranslucency(_ amount: Double) {
        if opaqueBackground == nil { opaqueBackground = pdfView.backgroundColor }
        backdrop.baseColor = opaqueBackground ?? .underPageBackgroundColor
        backdrop.amount = amount
        let background = backdrop.isActive ? NSColor.clear : (opaqueBackground ?? .underPageBackgroundColor)
        for view in [pdfView, parallelView].compactMap({ $0 }) { view.backgroundColor = background }
    }

    func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect, forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
        NSRect(x: drawnRect.midX - EdgePointer.reach - 0.5, y: proposedEffectiveRect.minY, width: EdgePointer.reach * 2 + 1, height: proposedEffectiveRect.height)
    }

    override func loadView() {
        splitView.isVertical = true
        splitView.delegate = self
        splitView.dividerStyle = .thin
        splitView.addArrangedSubview(pdfView)
        EdgePointer.shared.add(splitView) { [weak self] in
            guard let self, self.splitView.arrangedSubviews.count > 1 else { return [] }
            return [NSRect(x: self.splitView.arrangedSubviews[0].frame.maxX - EdgePointer.reach, y: 0, width: EdgePointer.reach * 2 + 1, height: self.splitView.bounds.height)]
        }
        let container = NSView()
        for subview in [backdrop, splitView, translationHUD, scanBannerHost, readOfferHost, markupBar] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(subview)
        }
        translationHUD.isHidden = true
        scanBannerTop = scanBannerHost.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor, constant: 10)
        scanBannerTop?.isActive = true
        NSLayoutConstraint.activate([
            backdrop.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            backdrop.topAnchor.constraint(equalTo: container.topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            splitView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            splitView.topAnchor.constraint(equalTo: container.topAnchor),
            splitView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            translationHUD.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            translationHUD.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -20),
            translationHUD.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 20),
            scanBannerHost.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            readOfferHost.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            readOfferHost.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -18),
        ])
        view = container
        // The scan banner lies under 标记工具栏 while that is at the top.
        markupDock.onTopTaken = { [weak self] taken, animated in
            guard let self, let top = self.scanBannerTop else { return }
            let place = taken ? MarkupBarDock.margin * 2 + self.markupBar.thickness : 10
            guard animated else { return top.constant = place }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                top.animator().constant = place
            }
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        markupDock.resized()
    }

    /// The translation progress capsule: shown with a fade while `job` runs, hidden when it ends.
    func showTranslation(_ job: TranslationCoordinator.JobState?) {
        if let job { translationHUD.update(stage: job.stage, fraction: job.fraction) }
        let visible = job != nil
        guard visible == translationHUD.isHidden else { return }
        if visible {
            translationHUD.alphaValue = 0
            translationHUD.isHidden = false
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            translationHUD.animator().alphaValue = visible ? 1 : 0
        }, completionHandler: { [weak self] in
            if !visible { self?.translationHUD.isHidden = true }
        })
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        (view.window?.windowController as? ReaderWindowController)?.restorePosition()
    }

    func showParallel(_ url: URL?) {
        NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
        parallelView?.removeFromSuperview()
        parallelView = nil
        guard let url, let data = try? Data(contentsOf: url, options: .alwaysMapped), let document = PDFDocument(data: data) else { return }
        let view = SelectablePDFView()
        view.document = document
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.setAccessibilityIdentifier("parallelPDFView")
        if backdrop.isActive { view.backgroundColor = .clear }
        splitView.addArrangedSubview(view)
        // A view added later starts with zero width: split the space evenly.
        splitView.layoutSubtreeIfNeeded()
        splitView.setPosition(splitView.bounds.width / 2, ofDividerAt: 0)
        parallelView = view
        NotificationCenter.default.addObserver(self, selector: #selector(parallelPageChanged(_:)), name: .PDFViewPageChanged, object: view)
        // Every scroll, not just a new page: both sides show the same place on the same page.
        for side in [pdfView, view] as [PDFView] {
            guard let clip = side.documentView?.enclosingScrollView?.contentView else { continue }
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(parallelScrolled(_:)), name: NSView.boundsDidChangeNotification, object: clip)
        }
    }

    /// Shows another version of the translation in the open pane, on the same page and at the same place.
    func replaceParallel(with url: URL) {
        guard let parallelView else { return showParallel(url) }
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), let document = PDFDocument(data: data) else { return }
        let destination = parallelView.currentDestination
        let index = destination?.page.flatMap { parallelView.document?.index(for: $0) }
        isSyncing = true
        parallelView.document = document
        if let index, let page = document.page(at: index), let point = destination?.point {
            parallelView.go(to: PDFDestination(page: page, at: point))
        }
        isSyncing = false
    }

    /// Keeps both sides at the same place: the point of the page at the top of one is put at the top of the other. A
    /// translation keeps the original's pages and their sizes, so the two read line for line.
    func syncParallel(from source: PDFView) {
        guard !isSyncing, let target = source === pdfView ? parallelView : pdfView,
              let sourceDocument = source.document, let targetDocument = target.document,
              let clip = target.documentView?.enclosingScrollView?.contentView else { return }
        let top = NSPoint(x: source.bounds.midX, y: source.bounds.maxY - 1)
        guard let page = source.page(for: top, nearest: true),
              let targetPage = targetDocument.page(at: sourceDocument.index(for: page)) else { return }
        let point = source.convert(top, to: page)
        // Where that point of the page is in the target now, and where its top is, in the clip view's coordinates.
        let wanted = clip.convert(target.convert(point, from: targetPage), from: target)
        let current = clip.convert(NSPoint(x: target.bounds.midX, y: target.bounds.maxY - 1), from: target)
        guard abs(wanted.y - current.y) > 0.5 else { return }
        var bounds = clip.bounds
        bounds.origin.y += wanted.y - current.y
        isSyncing = true
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
        isSyncing = false
    }

    @objc private func parallelScrolled(_ notification: Notification) {
        guard let parallelView, let clip = notification.object as? NSClipView else { return }
        syncParallel(from: clip === parallelView.documentView?.enclosingScrollView?.contentView ? parallelView : pdfView)
    }

    @objc private func parallelPageChanged(_ notification: Notification) {
        if let parallelView { syncParallel(from: parallelView) }
    }
}

// MARK: - Reading chat (CHAT-01, CHAT-08, CHAT-09, CHAT-12)

extension ReaderWindowController: ReaderChatTarget {
    var chatConversationID: String? { chat.session?.conversation.id }
    var readerItemId: String { itemId }

    /// ⌘L: the chat, with the selection (if any) waiting to be asked about.
    @objc func focusChat(_ sender: Any?) {
        if !split.isInspectorOpen { split.setInspectorOpen(true) }
        model.settings.readerRightTab = "chat"
        if let selected = pdfView.selectedText {
            chat.ask(about: selected.text, page: selected.pageIndex + 1)
            pdfView.clearSelection()
        } else {
            chat.focusComposer()
        }
    }

    private func openChat() {
        if !split.isInspectorOpen { split.setInspectorOpen(true) }
        model.settings.readerRightTab = "chat"
    }

    func askAgent(about text: String, pageIndex: Int) {
        openChat()
        chat.ask(about: text, page: pageIndex + 1)
    }

    func explainWithAgent(_ text: String, pageIndex: Int) {
        openChat()
        chat.explain(text, page: pageIndex + 1)
    }

    /// An answer's 插入笔记: appended to the paper's note, the chat stays open. In a chat about other papers, the user says
    /// which note.
    @discardableResult
    func insertChatAnswer(_ text: String) -> Bool {
        let papers = chat.session?.papers ?? []
        guard papers.allSatisfy({ $0.itemId == itemId }) else { return LibraryChat.insert(text, model: model, papers: papers) }
        let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // An answer already in the note (inserted before, maybe from another chat) is not added again.
        if let note = try? model.library.note(for: itemId), note.contains(answer) {
            model.toasts.show(String(localized: "笔记中已有这段回答"), systemImage: "note.text")
            return true
        }
        model.appendToNote(itemId: itemId, answer)
        return true
    }

    /// A citation in an answer: its page, with the quoted words selected (CHAT-08). Another paper opens in its own tab.
    func showCitation(_ target: ChatCitationTarget) {
        let wanted = target.itemId ?? itemId
        guard wanted == itemId else {
            if let file = model.defaultFile(of: wanted), file.isPDF { model.readers.open(fileId: file.id, page: max(target.page - 1, 0), quote: target.quote) }
            return
        }
        guard (try? reveal(page: target.page, quote: target.quote)) == true else { return }
        // Shown, not kept: the words stay selected long enough to find them, then the page is as it was — unless the
        // reader selected something else meanwhile.
        citationFlash += 1
        let token = citationFlash, shown = pdfView.selection.version
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, self.citationFlash == token, self.pdfView.selection.version == shown else { return }
            self.pdfView.clearSelection()
        }
    }

    /// Goes to `page` (1-based) and selects `quote` there (or on a page next to it: agents are sometimes one off). The
    /// words are found however the PDF breaks, hyphenates or ligates them; when they are not all there, the longest
    /// part of them that is. Whether any were.
    @discardableResult
    private func reveal(page: Int, quote: String?) throws -> Bool {
        guard let document = pdfView.document else { throw ReaderChatError(message: "The PDF is not open.") }
        guard page >= 1, page <= document.pageCount, let pdfPage = document.page(at: page - 1) else {
            throw ReaderChatError(message: "Page \(page) does not exist (the PDF has \(document.pageCount) pages).")
        }
        let neighbours = [page - 1, page + 1].filter { $0 >= 1 && $0 <= document.pageCount }.compactMap { document.page(at: $0 - 1) }
        for candidate in [pdfPage] + neighbours {
            guard let quote, let words = find(quote, on: candidate) else { continue }
            pdfView.go(to: candidate)
            switch words {
            case .read(let range): pdfView.select(range, on: candidate)
            case .found(let selection): pdfView.select(selection)
            }
            return true
        }
        pdfView.go(to: pdfPage)
        return false
    }

    private enum QuotedWords {
        /// Where the page is read.
        case read(Range<SelectionLayout.Place>)
        /// Where only PDFKit can read it.
        case found(PDFSelection)
    }

    private func find(_ quote: String, on page: PDFPage) -> QuotedWords? {
        if let layout = pdfView.selection.layout(of: page) {
            return CitationLocator.locate(quote, in: layout.pageText)
                .flatMap { layout.range(ofPageText: $0.location..<NSMaxRange($0)) }.map(QuotedWords.read)
        }
        return page.string.flatMap { CitationLocator.locate(quote, in: $0) }.flatMap(page.selection).map(QuotedWords.found)
    }

    func readerState() -> JSONValue {
        let document = pdfView.document
        let current = pdfView.currentPage.flatMap { document?.index(for: $0) }.map { $0 + 1 }
        var state: [String: JSONValue] = ["item": .string(itemId), "title": .string(model.snapshot.items[itemId]?.title ?? ""),
                                          "page": .from(current), "page_count": .from(document?.pageCount)]
        if let selected = pdfView.selectedText {
            state["selection"] = .string(selected.text)
            state["selection_page"] = .from(selected.pageIndex + 1)
        }
        if let quote = chat.quotes.last { state["quoted_in_chat"] = .string(quote.ref) }
        return .object(state)
    }

    func showPage(itemId target: String?, page: Int, quote: String?) throws -> JSONValue {
        if let target, target != itemId {
            guard let file = model.defaultFile(of: target), file.isPDF else { throw ReaderChatError(message: "That paper has no PDF in Folio.") }
            model.readers.open(fileId: file.id, page: max(page - 1, 0))
            return ["shown": true, "page": .from(page), "opened": true]
        }
        let found = try reveal(page: page, quote: quote)
        return ["shown": true, "page": .from(page), "quote_found": .bool(found || quote == nil)]
    }

    func addHighlight(itemId target: String?, page: Int, quote: String, color: String?, comment: String?) throws -> JSONValue {
        guard target == nil || target == itemId else { throw ReaderChatError(message: "Open that paper in Folio first; highlights go into the paper shown in the reader.") }
        guard let document = pdfView.document, page >= 1, page <= document.pageCount, let pdfPage = document.page(at: page - 1) else {
            throw ReaderChatError(message: "Page \(page) does not exist.")
        }
        let selected: SelectedText? = switch find(quote, on: pdfPage) {
        case .read(let range): pdfView.selection.words(range, on: pdfPage)
        case .found(let selection): SelectedText(selection)
        case nil: nil
        }
        guard let selected, let line = selected.parts.first?.quads.first else {
            throw ReaderChatError(message: "These words were not found on page \(page); copy them exactly from the text.")
        }
        let tint = color.flatMap { name -> NSColor? in
            if let named = AnnotationColor(rawValue: name.lowercased()) { return named.nsColor }
            return name.hasPrefix("#") ? NSColor(hex: name) : nil
        }
        let added = editor.addMarkup(.highlight, for: selected, color: tint, comment: comment)
        pdfView.go(to: line.bounds, on: pdfPage)
        return ["highlighted": .string(selected.text), "page": .from(page), "annotations": .from(added.count)]
    }
}

extension ReaderWindowController {

}

/// The notes' document menu in the floating panel's header, beside 笔记 | 对话.
struct NotesMenuHolder: View {
    let model: AppModel
    let itemId: String
    let choice: ItemDocumentChoice
    let header: ReaderPanelHeader

    var body: some View {
        ItemDocumentsMenu(model: model, itemId: itemId, choice: choice, titleFont: ReaderWindowController.notesMenuFont,
                          titleWidth: header.titleWidth, opensInTab: header.narrow)
    }
}

/// The chat's buttons over the panel.
struct ReaderChatActions: View {
    let controller: ChatController
    let header: ReaderPanelHeader

    var body: some View { ChatHeaderActions(controller: controller, compact: header.narrowForChat) }
}
