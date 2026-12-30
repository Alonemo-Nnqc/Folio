import AppKit
import FolioCore
import Observation

/// Search state behind the toolbar search field and the scope bar (SEARCH-01…05).
struct SearchState: Equatable {
    var text = ""
    var wholeLibrary = false
    var includeFulltext = false

    var isActive: Bool { !text.trimmingCharacters(in: .whitespaces).isEmpty }
}

/// Pages of the library inspector (INSP-02/03, NOTE-01).
enum InspectorTab: String, CaseIterable {
    /// 对话 (CHAT-17): the library's chat, about no paper in particular.
    case metadata, annotations, notes, chat

    var title: String {
        switch self {
        case .metadata: String(localized: "信息")
        case .annotations: String(localized: "标注")
        case .notes: String(localized: "笔记")
        case .chat: String(localized: "对话")
        }
    }

    /// Instead of the title, where the titles do not fit side by side.
    var symbol: String {
        switch self {
        case .metadata: "info.circle"
        case .annotations: "highlighter"
        case .notes: "note.text"
        case .chat: "bubble.left.and.bubble.right"
        }
    }
}

/// Root state of the main window. Views read from it; every mutation goes through `Library`.
@Observable
final class AppModel {
    let settings: AppSettings
    let toasts = ToastCenter()
    private(set) var library: Library
    private(set) var snapshot: LibrarySnapshot = .empty
    private(set) var rows: [String] = []
    private(set) var counts: [ViewScope: Int] = [:]
    private(set) var loadError: String?
    /// How far each paper has been read. Apart from the snapshot, so that scrolling a paper never reloads the list.
    private(set) var readingProgress: [String: ReadingProgress] = [:]

    var sidebarSelection: ViewScope = .all {
        didSet {
            guard sidebarSelection != oldValue else { return }
            selectedItemIDs = []
            selectedFileIDs = []
            selectedLinks = []
            selectedLinkGroup = nil
            recompute()
        }
    }
    var selectedItemIDs: Set<String> = []
    /// An item the list scrolls to once it shows it (在文献库中显示).
    var revealedItemId: String?
    var selectedFileIDs: Set<String> = []
    /// Rows under a paper's 参考文献 / 相关论文 that are selected: `selectedItemIDs` holds the papers they stand for.
    var selectedLinks: Set<PaperLink> = []
    /// The 参考文献 / 相关论文 row itself, selected: `selectedItemIDs` holds the paper it is under.
    var selectedLinkGroup: PaperLink.Group?
    /// A paper's 参考文献 or 相关论文 the list opens once it shows them (papers were just added there).
    var expandRequest: PaperLink.Group?
    var search = SearchState() {
        didSet {
            guard search != oldValue else { return }
            if search.includeFulltext && search.isActive {
                scheduleFulltextSearch()
            } else {
                fulltextMatches = nil
            }
            recompute()
        }
    }
    var inspectorTab = InspectorTab.metadata
    /// The inspector's tabs sit in the window's toolbar, level with its button (macOS 15+), instead of above the inspector.
    var inspectorTabsInToolbar = false
    /// Set by the sidebar to start inline renaming of a newly created group.
    var groupPendingRename: String?
    /// Bumped to ask the toolbar search field to take focus.
    var searchFocusRequest = 0
    /// Bumped to put the keyboard focus into the inspector's note editor.
    var noteFocusRequest = 0
    /// 多选: clicks in the list add or remove rows from the selection, rows show check circles (toolbar ▸ 多选).
    var multiSelectMode = false
    /// Bumped to slide the library's inspector open (a new Markdown document is written there).
    var showInspectorRequest = 0
    /// A Markdown file whose editor takes the keyboard focus when it appears.
    var markdownFocusFileId: String?
    var activeSheet: ActiveSheet?
    // Screenshot hooks (see PreviewHooks).
    var previewExpandRequest: String?
    /// Files currently dragged over the list from Finder; > 0 shows the drop overlay (DND-01).
    var externalDropCount = 0
    var externalDropHasFolders = false
    var previewExpandAllGroups = false

    @ObservationIgnored private var fulltextMatches: Set<String>?
    /// Set once the first snapshot arrives. (Comparing with `.empty` misfires for an empty library.)
    @ObservationIgnored private(set) var didLoadLibrary = false
    @ObservationIgnored private var observationTask: Task<Void, Never>?
    @ObservationIgnored private var fulltextTask: Task<Void, Never>?
    @ObservationIgnored lazy var importer = ImportCoordinator(model: self)
    @ObservationIgnored let citations = CitationService()
    @ObservationIgnored lazy var readers = ReaderCoordinator(model: self)
    @ObservationIgnored lazy var markdownTabs = MarkdownTabCoordinator(model: self)
    @ObservationIgnored lazy var linkedPapers = LinkedPapers(model: self)
    @ObservationIgnored lazy var graphs = PaperGraphCoordinator(model: self)
    @ObservationIgnored lazy var translations = TranslationCoordinator(model: self)
    @ObservationIgnored lazy var connector = ConnectorServer(model: self)
    /// Reading chats (CHAT-01…15): agents on this Mac, the chats' environment and the reader channel.
    @ObservationIgnored lazy var chats = ChatHub(model: self)
    /// 期刊分区与影响因子 (META-30). Observable itself: the inspector and 设置 read its state.
    @ObservationIgnored lazy var journalMetrics = JournalMetricsCoordinator(model: self)
    /// 扫描件识别 (OCR-01). Observable itself: readers and the list show its progress.
    @ObservationIgnored lazy var ocr = OCRCoordinator(model: self)
    /// The live list controller, for the simulated-drop check (see SimulatedDrop).
    @ObservationIgnored weak var itemListController: ItemListController?
    @ObservationIgnored weak var sidebarController: SidebarController?
    /// The library window, for sheets and alerts that belong to it.
    @ObservationIgnored weak var libraryWindow: NSWindow?

    enum ActiveSheet: Identifiable {
        case identifierAdd
        case manualMatch(itemId: String)
        case zoteroImport
        case packageExport
        case packageImport(URL)
        case tagEditor(tagId: String?, applyTo: [String], initialName: String = "")
        case translate(fileIds: [String])
        case linkExisting(itemId: String)
        case findLinked(itemId: String)

        var id: String {
            switch self {
            case .identifierAdd: "identifier"
            case .manualMatch(let id): "match-\(id)"
            case .zoteroImport: "zotero"
            case .packageExport: "package-export"
            case .packageImport(let url): "package-import-\(url.path)"
            case .tagEditor(let id, _, _): "tag-\(id ?? "new")"
            case .translate(let id): "translate-\(id)"
            case .linkExisting(let id): "link-\(id)"
            case .findLinked(let id): "find-linked-\(id)"
            }
        }
    }

    init(settings: AppSettings = AppSettings()) {
        self.settings = settings
        do {
            library = try Library(root: settings.libraryURL)
        } catch {
            loadError = error.localizedDescription
            library = try! Library.temporary()
        }
        refreshResolver()
        startObserving()
        listenForExternalChanges()
        let citations = self.citations
        Task.detached(priority: .background) {
            try? await Task.sleep(for: .seconds(2))
            await citations.warmUp()
        }
    }

    /// Rebuilds the metadata engine after retrieval settings change.
    func refreshResolver() {
        importer.resolver = EngineResolver(mailto: settings.crossrefMailto, openAlexAPIKey: settings.openAlexAPIKey,
                                           useZoteroRecognizer: settings.useZoteroRecognizer)
    }

    /// Moves the whole library folder into `parent` and reopens it there (STORE-01). The database is
    /// closed first so nothing writes to the files while they move; on failure the old location is reopened.
    func relocateLibrary(into parent: URL) throws -> URL {
        let source = library.root
        let destination = parent.appending(path: source.lastPathComponent, directoryHint: .isDirectory)
        guard destination.standardizedFileURL != source.standardizedFileURL else { return source }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw LibraryError.invalidOperation(String(localized: "目标位置已存在同名文件夹"))
        }
        // Open papers hold paths inside the library: save and close them first.
        readers.saveAll()
        markdownTabs.saveAll()
        readers.closeAll()
        observationTask?.cancel()
        try library.close()
        do {
            try FileManager.default.moveItem(at: source, to: destination)
            try reopenLibrary(at: destination)
            settings.libraryPath = destination.path
            return destination
        } catch {
            try? reopenLibrary(at: source)
            throw error
        }
    }

    private func reopenLibrary(at url: URL) throws {
        library = try Library(root: url)
        didLoadLibrary = false
        snapshot = .empty
        sidebarSelection = .all
        startObserving()
    }

    /// folio-cli (AI agents) writes from another process; GRDB only observes this process's writes,
    /// so the helper's signal triggers a fresh observation (AI-01).
    private func listenForExternalChanges() {
        DistributedNotificationCenter.default().addObserver(forName: LibraryChangeSignal.name, object: nil, queue: .main) { [weak self] note in
            let path = note.object as? String
            MainActor.assumeIsolated {
                guard let self, path == self.library.root.standardizedFileURL.path else { return }
                self.reloadFromDisk()
            }
        }
    }

    func reloadFromDisk() {
        observationTask?.cancel()
        startObserving()
        importer.indexFulltext()
        NotificationCenter.default.post(name: .folioLibraryDidReload, object: nil)
    }

    private func startObserving() {
        let observation = library.observeSnapshots()
        observationTask = Task { [weak self] in
            do {
                for try await snapshot in observation {
                    self?.apply(snapshot)
                }
            } catch {
                self?.loadError = error.localizedDescription
                (NSApp.delegate as? AppDelegate)?.flushPendingTranslationNotification()
            }
        }
    }

    private func apply(_ newSnapshot: LibrarySnapshot) {
        let firstLoad = !didLoadLibrary
        didLoadLibrary = true
        snapshot = newSnapshot
        if firstLoad || newSnapshot.files.count != readingFileCount { reloadReadingProgress() }
        if case .group(let id) = sidebarSelection, snapshot.groupsById[id] == nil { sidebarSelection = .all }
        if case .tag(let id) = sidebarSelection, snapshot.tagsById[id] == nil { sidebarSelection = .all }
        recompute()
        if firstLoad {
            // Filling in journal ranks waits until the window is up and settled.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.journalMetrics.snapshotDidChange() }
        } else {
            journalMetrics.snapshotDidChange()
        }
        if firstLoad {
            importer.libraryDidLoad()
            fillInPageCounts()
            readers.restoreTabs()
            (NSApp.delegate as? AppDelegate)?.flushPendingTranslationNotification()
            #if DEBUG
            PreviewHooks.apply(to: self)
            #endif
            OnboardingWindowController.showIfNeeded(model: self)
            // Performance runs pass -FolioPerfLog <file> to record when the first data is on screen.
            if let log = UserDefaults.standard.string(forKey: "FolioPerfLog") {
                DispatchQueue.main.async {
                    try? "\(Date().timeIntervalSince1970) \(self.rows.count)\n".write(toFile: log, atomically: true, encoding: .utf8)
                }
            }
        }
    }

    // MARK: Derived state

    func recompute() {
        var query = ViewQuery(scope: sidebarSelection,
                              searchText: search.isActive ? search.text : "",
                              searchWholeLibrary: search.wholeLibrary,
                              fulltextItemIds: search.includeFulltext ? fulltextMatches : nil,
                              includeSubgroupItems: settings.includeSubgroupItems,
                              sort: snapshot.sort(for: sidebarSelection))
        let lastRead = readingProgress.mapValues(\.lastRead)
        query.lastRead = lastRead
        rows = ViewResolver.rows(query, in: snapshot)
        counts = SidebarCounts.compute(snapshot, includeSubgroupItems: settings.includeSubgroupItems, lastRead: lastRead)
        selectedItemIDs = selectedItemIDs.filter { snapshot.items[$0] != nil }
        selectedFileIDs = selectedFileIDs.filter { snapshot.files[$0] != nil }
    }

    @ObservationIgnored private var readingFileCount = -1

    /// How far the papers have been read, as saved by the readers.
    func reloadReadingProgress() {
        readingFileCount = snapshot.files.count
        let loaded = (try? library.readingProgress()) ?? [:]
        guard loaded != readingProgress else { return }
        func order(_ progress: [String: ReadingProgress]) -> [String] { progress.sorted { $0.value.lastRead > $1.value.lastRead }.map(\.key) }
        let reordered = order(loaded) != order(readingProgress)
        readingProgress = loaded
        // 最近阅读 and 在读 follow what is read; turning pages in the same paper changes neither.
        if reordered { recompute() }
    }

    /// Papers last read by a version that did not note how many pages they have: looked up once, in the background.
    func fillInPageCounts() {
        let library = self.library, records = snapshot.files
        Task.detached(priority: .utility) { [weak self] in
            let files = (try? library.filesWithoutPageCount()) ?? []
            for id in files {
                guard let file = records[id], let document = CGPDFDocument(library.fileURL(for: file) as CFURL), document.numberOfPages > 0 else { continue }
                try? library.setPageCount(document.numberOfPages, ofFileLastReadBefore16: id)
            }
            if !files.isEmpty { await self?.reloadReadingProgress() }
        }
    }

    private func scheduleFulltextSearch() {
        fulltextTask?.cancel()
        let text = search.text
        let library = self.library
        fulltextTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let matches = await Task.detached { (try? library.fulltextItemIds(matching: text)) ?? [] }.value
            guard !Task.isCancelled, let self, self.search.text == text else { return }
            self.fulltextMatches = matches
            self.recompute()
        }
    }

    var currentSort: SortState { snapshot.sort(for: sidebarSelection) }

    var title: String {
        if search.isActive { return String(localized: "「\(search.text.trimmingCharacters(in: .whitespaces))」的搜索结果") }
        return title(for: sidebarSelection)
    }

    /// Window subtitle: how many rows the list shows.
    var subtitle: String {
        rows.isEmpty ? "" : String(localized: "\(rows.count) 项")
    }

    func title(for scope: ViewScope) -> String {
        switch scope {
        case .all: String(localized: "所有文献")
        case .unfiled: String(localized: "未分组")
        case .trash: String(localized: "回收站")
        case .recent: String(localized: "最近阅读")
        case .group(let id): snapshot.groupsById[id]?.name ?? String(localized: "分组")
        case .status(let status): status.displayName
        case .tag(let id): String(localized: "标签：\(snapshot.tagsById[id]?.name ?? "")")
        }
    }

    /// The single item the inspector describes, if any.
    var inspectedItem: Item? {
        if selectedItemIDs.count == 1, let id = selectedItemIDs.first { return snapshot.items[id] }
        if selectedItemIDs.isEmpty, selectedFileIDs.count == 1, let fileId = selectedFileIDs.first,
           let file = snapshot.files[fileId] { return snapshot.items[file.itemId] }
        return nil
    }

    var selectionCount: Int { selectedItemIDs.count + selectedFileIDs.count }

    var isUserGroupSelected: Bool { sidebarSelection.groupId != nil }

    func fileURL(_ file: FileRecord) -> URL { library.fileURL(for: file) }

    /// What a file is called under its paper: 原文, 双语对照 · Google … (the file name for other files).
    func label(of file: FileRecord) -> String {
        FileLabel.title(of: file, among: snapshot.files(of: file.itemId), defaultFileId: snapshot.items[file.itemId]?.defaultFileId)
    }

    func defaultFile(of itemId: String) -> FileRecord? {
        guard let item = snapshot.items[itemId] else { return nil }
        if let id = item.defaultFileId, let file = snapshot.files[id] { return file }
        return snapshot.files(of: itemId).first
    }

    /// Groups ordered for menus: each group followed by its subgroups, `depth` 0 at the top level.
    var groupsForMenus: [(group: LibraryGroup, depth: Int)] {
        snapshot.groupsInOrder
    }
}
