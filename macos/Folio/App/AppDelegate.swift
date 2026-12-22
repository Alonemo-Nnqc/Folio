import AppKit
import FolioCore
import FolioTranslate

/// Owns the app-wide objects: the model, the library window, the reader tabs and the settings window.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private(set) var model: AppModel!
    private(set) var libraryWindowController: LibraryWindowController!
    private(set) var updater: SoftwareUpdater!
    private var settingsWindowController: SettingsWindowController?
    private var pendingOpens: [URL] = []
    private var pendingTranslationNotification: (itemId: String, fileId: String?)?
    private var didFinishLaunching = false

    static var shared: AppDelegate { NSApp.delegate as! AppDelegate }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // The translation engine reads PDF text with PDFKit too: take turns with the rest of the app.
        PDFKitAccess.serialize = { body in PDFKitSerial.run(body) }
        // Full Screen is in our own View menu; don't let AppKit add a second one.
        UserDefaults.standard.set(false, forKey: "NSFullScreenMenuItemEverywhere")
        model = AppModel()
        TranslationNotifications.shared.install()
        updater = SoftwareUpdater()
        NSApp.appearance = model.settings.appearance.nsAppearance
        MainMenu.install()
        WindowFit.watchSheets()
        SubwindowGround.install()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        libraryWindowController = LibraryWindowController(model: model)
        model.libraryWindow = libraryWindowController.window
        libraryWindowController.showWindow(nil)
        OnboardingWindowController.libraryWindowShown()
        didFinishLaunching = true
        TabMenu.install()
        flushPendingOpens()
        flushPendingTranslationNotification()
        AIIntegration.repairAfterLaunch()
        if model.settings.browserConnectorEnabled { model.connector.start() }
        BrowserExtensions.refreshInstalledCopy()
        // Reading-chat agents an earlier Folio left running are ended (see ChatHub.init).
        _ = model.chats
    }

    /// Unsaved annotations are written before quitting (READER-05).
    func applicationWillTerminate(_ notification: Notification) {
        model.translations.cancelAll()
        model.chats.shutDown()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        model.markdownTabs.saveAll()
        guard model.readers.saveAll() else {
            let alert = NSAlert()
            alert.messageText = String(localized: "部分批注无法保存")
            alert.informativeText = String(localized: "仍要退出吗？未保存的批注会丢失。")
            alert.addButton(withTitle: String(localized: "取消"))
            alert.addButton(withTitle: String(localized: "退出"))
            return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
        }
        return .terminateNow
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Clicking the Dock icon with no window open brings the library back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showLibrary(nil) }
        return true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// PDFs opened with Folio from Finder (or `open -a Folio x.pdf`) are imported; `folio://` links
    /// (from AI agents, notes …) open or select an item (AI-05).
    func application(_ application: NSApplication, open urls: [URL]) {
        pendingOpens += urls
        flushPendingOpens()
    }

    private func flushPendingOpens() {
        guard didFinishLaunching, !pendingOpens.isEmpty else { return }
        let urls = pendingOpens
        pendingOpens = []
        let files = urls.filter(\.isFileURL)
        if !files.isEmpty { model.importer.importFiles(files, toGroup: model.sidebarSelection.groupId) }
        for link in urls where link.scheme == "folio" { handle(link) }
    }

    func open(folioLink: String) {
        if let url = URL(string: folioLink) { handle(url) }
    }

    func openTranslationNotification(itemId: String, fileId: String?) {
        guard didFinishLaunching, model.didLoadLibrary || model.loadError != nil else {
            pendingTranslationNotification = (itemId, fileId)
            return
        }
        NSApp.activate()
        if let fileId, let file = model.snapshot.files[fileId], file.isPDF, file.translationKind != nil,
           model.snapshot.items[file.itemId]?.isTrashed == false,
           FileManager.default.fileExists(atPath: model.fileURL(file).path) {
            model.open(fileId: fileId, mode: .reader)
        } else if model.snapshot.items[itemId] != nil {
            model.revealInLibrary(itemId: itemId)
        } else {
            showLibrary(nil)
        }
    }

    func flushPendingTranslationNotification() {
        guard let target = pendingTranslationNotification else { return }
        pendingTranslationNotification = nil
        openTranslationNotification(itemId: target.itemId, fileId: target.fileId)
    }

    /// `folio://open?item=<id>&page=<n>[&quote=<words>]` and `folio://select?item=<id>`.
    private func handle(_ link: URL) {
        let query = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let itemId = query.first(where: { $0.name == "item" })?.value else { return }
        // A brand-new item written by folio-cli may not be in the snapshot yet.
        if model.snapshot.items[itemId] == nil { model.reloadFromDisk() }
        DispatchQueue.main.asyncAfter(deadline: .now() + (model.snapshot.items[itemId] == nil ? 0.5 : 0)) { [self] in
            guard let item = model.snapshot.items[itemId] else {
                model.toasts.show(String(localized: "Folio 中没有这个条目"), systemImage: "questionmark.circle")
                return
            }
            NSApp.activate()
            let page = query.first(where: { $0.name == "page" })?.value.flatMap(Int.init)
            if link.host == "open", let file = model.defaultFile(of: item.id), file.isPDF {
                let quote = query.first(where: { $0.name == "quote" })?.value
                if let page { model.readers.open(fileId: file.id, page: max(page - 1, 0), quote: quote) } else { model.open(fileId: file.id, mode: .reader) }
            } else {
                showLibrary(nil)
                if item.isTrashed { model.sidebarSelection = .trash }
                else if !model.rows.contains(item.id) { model.sidebarSelection = .all }
                model.search = SearchState()
                model.selectedItemIDs = [item.id]
                model.selectedFileIDs = []
            }
        }
    }

    // MARK: Actions

    @objc func showLibrary(_ sender: Any?) {
        guard let library = libraryWindowController.window else { return }
        // A closed library tab comes back into the tab group of the open papers, as the first tab.
        if !library.isVisible, let paper = NSApp.windows.first(where: {
            $0.isVisible && $0 !== library && $0.tabbingIdentifier == library.tabbingIdentifier
        }) {
            let first = paper.tabGroup?.windows.first ?? paper
            first.addTabbedWindow(library, ordered: .below)
        }
        libraryWindowController.showWindow(nil)
        library.makeKeyAndOrderFront(nil)
    }

    var settingsWindow: SettingsWindowController? { settingsWindowController }

    @objc func checkForUpdates(_ sender: Any?) { updater.checkForUpdates(sender) }

    @objc func showSettings(_ sender: Any?) {
        if settingsWindowController == nil { settingsWindowController = SettingsWindowController(model: model) }
        settingsWindowController?.showWindow(nil)
    }

    /// 工具条设置… on the markup bar: 设置 ▸ 阅读, at 工具条.
    func showToolbarSettings() {
        showSettings(nil)
        settingsWindowController?.select(pane: SettingsPane.reading.rawValue, section: SettingsNavigation.toolbarSection)
    }

    // Library commands that also work while a paper tab is in front: bring the library forward first.
    @objc func addFiles(_ sender: Any?) { showLibrary(nil); model.chooseFilesToImport() }
    @objc func addByIdentifier(_ sender: Any?) { showLibrary(nil); model.activeSheet = .identifierAdd }
    @objc func newGroup(_ sender: Any?) { showLibrary(nil); model.createGroup() }
    @objc func newTag(_ sender: Any?) { model.activeSheet = .tagEditor(tagId: nil, applyTo: []) }
    @objc func importFromZotero(_ sender: Any?) { showLibrary(nil); model.activeSheet = .zoteroImport }
    @objc func exportPackage(_ sender: Any?) { showLibrary(nil); model.activeSheet = .packageExport }
    @objc func importPackage(_ sender: Any?) { showLibrary(nil); model.choosePackageToImport() }
    @objc func importReferences(_ sender: Any?) { showLibrary(nil); model.chooseReferencesToImport() }

    @objc func showOnboarding(_ sender: Any?) { OnboardingWindowController.show(model: model) }

    static let projectURL = URL(string: "https://github.com/Alonemo-Nnqc/Folio")!

    static func relaunch() {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; open \"$0\"", Bundle.main.bundlePath]
        try? process.run()
        NSApp.terminate(nil)
    }

    @objc func openProjectPage(_ sender: Any?) { NSWorkspace.shared.open(Self.projectURL) }

    /// The user guide on the product site (every feature, step by step, with pictures).
    static let documentationURL = URL(string: "https://alonemo-nnqc.github.io/Folio/docs.html")!

    @objc func openDocumentation(_ sender: Any?) { NSWorkspace.shared.open(Self.documentationURL) }

    @objc func reportIssue(_ sender: Any?) {
        NSWorkspace.shared.open(Self.projectURL.appending(path: "issues/new/choose"))
    }

    @objc func revealLibraryInFinder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting([model.library.root])
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(showLibrary(_:)) {
            menuItem.state = libraryWindowController?.window?.isKeyWindow == true ? .on : .off
        }
        if menuItem.action == #selector(checkForUpdates(_:)) { return updater.canCheckForUpdates }
        return true
    }
}
