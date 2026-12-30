import AppKit
import FolioAgent
import FolioCore
import WebKit

/// Which papers the graph shows at first (it can be changed in the graph).
enum PaperGraphScope: Equatable {
    case library, group(String), paper(String)

    var json: JSONValue {
        switch self {
        case .library: ["kind": "library"]
        case .group(let id): ["kind": "group", "id": .string(id)]
        case .paper(let id): ["kind": "paper", "id": .string(id)]
        }
    }
}

/// The 关联图 tab: one, whatever it is about (REF-09).
final class PaperGraphCoordinator {
    static let symbol = "point.3.connected.trianglepath.dotted"
    private weak var model: AppModel?
    private(set) var controller: PaperGraphWindowController?

    init(model: AppModel) { self.model = model }

    func show(_ scope: PaperGraphScope) {
        guard let model else { return }
        if let controller {
            controller.show(scope)
            controller.window?.makeKeyAndOrderFront(nil)
            return
        }
        let controller = PaperGraphWindowController(model: model, scope: scope)
        controller.onClose = { [weak self] in self?.controller = nil }
        self.controller = controller
        guard let window = controller.window else { return }
        let host = (NSApp.keyWindow?.windowController as? FolioWindowController)?.window ?? model.libraryWindow
        if let host, host.isVisible, host.tabbingIdentifier == window.tabbingIdentifier {
            host.addTabbedWindow(window, ordered: .above)
            window.makeKeyAndOrderFront(nil)
        } else {
            window.center()
            controller.showWindow(nil)
        }
    }
}

/// The library's papers and who cites whom, drawn by the page shared with Windows (shared/paper-graph). Citations among
/// the library's papers are looked up when it opens, and kept.
final class PaperGraphWindowController: FolioWindowController, WKScriptMessageHandler, NSToolbarDelegate, NSMenuDelegate, NSSearchFieldDelegate {
    var onClose: () -> Void = {}
    let webView: WKWebView
    private var scope: PaperGraphScope
    /// The scope still to be given to the page (nil: it keeps its own).
    private var pendingScope: PaperGraphScope?
    private var ready = false
    private var records: [CitationRecord] = []
    private var shown: PaperGraph?
    private var shownGroups: JSONValue?
    private var lookup: Task<Void, Never>?
    private var looked: Set<String> = []
    private var observers: [ObservationLoop] = []
    /// The paper chosen in the graph: what the menus act on.
    private var selected: String?
    /// How many papers are drawn, for the subtitle.
    private(set) var count: Int?
    /// What was looked at before, for the back button.
    private var history: [PaperGraphScope] = []
    private var levels = 1
    private var shows = (auto: true, related: true, unlinked: false)
    private weak var searchItem: NSSearchToolbarItem?
    /// OpenAlex learns of papers (and what they cite) after they appear.
    private static let freshFor: TimeInterval = 30 * 24 * 3600

    init(model: AppModel, scope: PaperGraphScope) {
        self.scope = scope
        pendingScope = scope
        let configuration = WKWebViewConfiguration()
        webView = WKWebView(frame: .zero, configuration: configuration)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.tabbingIdentifier = LibraryWindowController.tabbingIdentifier
        window.tabbingMode = .preferred
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.setAccessibilityIdentifier("paperGraphWindow")
        window.titlebarSeparatorStyle = .none
        window.titlebarAppearsTransparent = true
        // One surface from the title bar down, that of the library's list.
        window.backgroundColor = .controlBackgroundColor
        let content = NSViewController(), ground = NSView(), backdrop = TranslucentBackdrop()
        for view in [backdrop, webView] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            ground.addSubview(view)
            NSLayoutConstraint.activate([
                // (The graph itself starts under the toolbar and the tabs.)
                view.topAnchor.constraint(equalTo: view === backdrop ? ground.topAnchor : ground.safeAreaLayoutGuide.topAnchor),
                view.bottomAnchor.constraint(equalTo: ground.bottomAnchor),
                view.leadingAnchor.constraint(equalTo: ground.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: ground.trailingAnchor),
            ])
        }
        content.view = ground
        window.contentViewController = content
        window.contentMinSize = NSSize(width: 560, height: 380)
        window.setContentSize(WindowFit.size(NSSize(width: 1100, height: 760)))
        super.init(model: model, window: window)
        let toolbar = NSToolbar(identifier: "PaperGraphToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        configuration.userContentController.add(WeakMessageHandler(self), name: "folio")
        webView.setValue(false, forKey: "drawsBackground")
        #if DEBUG
        webView.isInspectable = true
        #endif
        if let page = Bundle.main.url(forResource: "graph-host", withExtension: "html") {
            webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
        records = (try? model.library.citationRecords()) ?? []
        observers.append(ObservationLoop { [weak self] in
            guard let self else { return }
            _ = self.model.snapshot
            self.refresh()
            self.lookUp()
        })
        observers.append(ObservationLoop { [weak self] in
            guard let self else { return }
            backdrop.amount = self.model.settings.backgroundTranslucency
        })
        updateTitle()
        updateToolbar()
        window.initialFirstResponder = webView
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    func show(_ scope: PaperGraphScope) {
        guard scope != self.scope else { return }
        history.append(self.scope)
        turn(to: scope)
    }

    private func turn(to scope: PaperGraphScope) {
        self.scope = scope
        pendingScope = scope
        count = nil
        updateTitle()
        updateToolbar()
        refresh()
    }

    private func name(of scope: PaperGraphScope) -> String? {
        switch scope {
        case .library: String(localized: "整个文献库")
        case .group(let id): model.snapshot.groupsById[id]?.name
        case .paper(let id): model.snapshot.items[id]?.title
        }
    }

    private func updateTitle() {
        let name = name(of: scope) ?? ""
        window?.title = String(localized: "关联图")
        window?.subtitle = count.map { String(localized: "\(name) · \($0) 篇") } ?? name
        window?.tab.title = name.isEmpty ? String(localized: "关联图") : String(localized: "关联图 · \(name)")
    }

    // MARK: To the page

    private func refresh() {
        guard ready else { return }
        let graph = PaperGraph(model.snapshot, records: records)
        let groups: JSONValue = .array(model.snapshot.groupsInOrder.map { entry in
            var group: [String: JSONValue] = ["id": .string(entry.group.id), "name": .string(entry.group.name), "depth": .from(entry.depth)]
            if let parent = entry.group.parentId { group["parentId"] = .string(parent) }
            if let color = entry.group.colorHex { group["color"] = .string(color) }
            return .object(group)
        })
        guard graph != shown || groups != shownGroups || pendingScope != nil else { return }
        shown = graph
        shownGroups = groups
        guard let data = try? JSONEncoder().encode(graph), case .object(var object)? = try? JSONValue.decode(data) else { return }
        object["groups"] = groups
        let scope = pendingScope?.json ?? .null
        pendingScope = nil
        call("show", .object(object), scope, Self.labels)
    }

    private func call(_ function: String, _ arguments: JSONValue...) {
        guard ready else { return }
        webView.evaluateJavaScript("folio.\(function)(\(arguments.map { $0.encoded() }.joined(separator: ", ")))")
    }

    private func setStatus(_ text: String?, busy: Bool = true) { call("setStatus", text.map(JSONValue.string) ?? .null, .bool(busy)) }

    /// Citations of the papers that have not been looked up lately (REF-09). Once each while the graph is open.
    private func lookUp() {
        guard ready, lookup == nil else { return }
        let fresh = Set(records.filter { $0.fetchedAt.timeIntervalSinceNow > -Self.freshFor }.map(\.itemId)).union(looked)
        let papers = model.snapshot.items.values.filter { item in
            !item.isTrashed && item.kind == .regular && !fresh.contains(item.id) && !((item.doi ?? "").isEmpty && (item.arxivId ?? "").isEmpty)
        }
        guard !papers.isEmpty else { return }
        looked.formUnion(papers.map(\.id))
        setStatus(String(localized: "正在补全 \(papers.count) 篇论文的引用关系…"))
        let resolver = model.importer.resolver, library = model.library
        lookup = Task { [weak self] in
            let found = await Task.detached(priority: .utility) { await resolver.citationRecords(for: papers) }.value
            guard let self, !Task.isCancelled else { return }
            if let found {
                try? library.saveCitationRecords(found)
                self.records = (try? library.citationRecords()) ?? self.records
                self.refresh()
            }
            self.lookup = nil
            self.setStatus(found == nil ? String(localized: "网络不可用，暂未补全引用关系") : nil, busy: false)
            if found != nil { self.lookUp() }
        }
    }

    /// How far from the paper in the middle: the choices in the toolbar, and the names of the circles.
    private static let levelNames = [String(localized: "直接关联"), String(localized: "二级关联"), String(localized: "三级关联")]

    private static let labels: JSONValue = [
        "circles": .array(levelNames.map(JSONValue.string)),
        "open": .string(String(localized: "打开")), "center": .string(String(localized: "以它为中心")), "reveal": .string(String(localized: "在文献库中显示")),
        "close": .string(String(localized: "关闭")), "noFile": .string(String(localized: "没有 PDF")), "find": .string(String(localized: "查找参考文献与相关论文…")),
        "empty": .string(String(localized: "还没有相互关联的论文")), "emptyDetail": .string(String(localized: "互相引用或已关联的论文会显示在这里")),
        "emptyPaper": .string(String(localized: "这篇论文还没有关联其他论文")), "emptyPaperDetail": .string(String(localized: "添加参考文献或相关论文后，会围绕它显示")),
        "references": .string(String(localized: "参考文献")), "citedBy": .string(String(localized: "被引自")), "related": .string(String(localized: "相关论文")),
        "thisCites": .string(String(localized: "本文引用的论文")), "citesThis": .string(String(localized: "引用本文的论文")),
        "chosenCites": .string(String(localized: "所选论文引用的论文")), "citesChosen": .string(String(localized: "引用所选论文的论文")),
        "arrows": .string(String(localized: "箭头由引用方指向被引用的论文")),
        "count": .string(String(localized: "%d 篇论文")),
    ]

    // MARK: From the page

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        let id = body["id"] as? String
        switch body["type"] as? String {
        case "ready":
            ready = true
            refresh()
            lookUp()
        case "open":
            if let id { model.open(itemId: id) }
        case "reveal":
            if let id { model.revealInLibrary(itemId: id) }
        case "find":
            if let id { model.activeSheet = .findLinked(itemId: id) }
        case "select": selected = id
        case "shown":
            count = body["count"] as? Int
            updateTitle()
            #if DEBUG
            // `-FolioPreviewGraphFind <words>`: the first paper found, chosen.
            if let words = UserDefaults.standard.string(forKey: "FolioPreviewGraphFind"), selected == nil {
                call("search", .string(words))
                call("next")
                call("search", "")
            }
            #endif
        case "menu":
            if let id, let x = body["x"] as? Double, let y = body["y"] as? Double { showMenu(for: id, at: NSPoint(x: x, y: y)) }
        case "scope":
            guard let chosen = body["scope"] as? [String: Any] else { return }
            let id = chosen["id"] as? String
            let next: PaperGraphScope = switch (chosen["kind"] as? String, id) {
            case ("paper", let id?): .paper(id)
            case ("group", let id?): .group(id)
            default: .library
            }
            guard next != scope else { return }
            history.append(scope)
            scope = next
            updateTitle()
            updateToolbar()
        default: break
        }
    }

    func windowWillClose(_ notification: Notification) {
        lookup?.cancel()
        observers = []
        onClose()
    }

    // MARK: The paper chosen

    override var targetItemIds: [String] { selected.flatMap { model.snapshot.items[$0] }.map { [$0.id] } ?? [] }

    private func showMenu(for id: String, at point: NSPoint) {
        guard let item = model.snapshot.items[id] else { return }
        var entries: [ItemMenuEntry] = []
        if model.defaultFile(of: id) != nil { entries.append(.action(title: String(localized: "打开"), symbol: "arrow.up.forward.app", command: .open)) }
        if scope != .paper(id) { entries.append(.action(title: String(localized: "以它为中心"), symbol: PaperGraphCoordinator.symbol, command: .showGraph)) }
        entries.append(.action(title: String(localized: "在文献库中显示"), symbol: "scope", command: .revealInLibrary))
        entries.append(.separator)
        // (Without the last two: a line, and the graph.)
        entries += ItemMenuBuilder.linkEntries(canFind: item.kind == .regular)
        let menu = NSMenu()
        let context = ItemMenuContext(scope: .all, itemIds: [id], fileId: nil)
        ItemMenuBuilder.populate(menu, with: entries, snapshot: model.snapshot) { [weak self] in self?.perform($0, context: context) }
        menu.popUp(positioning: nil, at: point, in: webView)
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, .graphScope, .graphShows, .graphFit, .graphSearch]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.folioReturnToTabs, .graphBack, .graphLevels]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        func dressed(_ item: NSToolbarItem, _ label: String, _ symbol: String, tip: String? = nil) -> NSToolbarItem {
            item.label = label
            item.paletteLabel = label
            item.toolTip = tip ?? label
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            item.isBordered = true
            item.target = self
            return item
        }
        switch id {
        case .folioReturnToTabs: return makeReturnToTabsItem()
        case .graphBack:
            let item = NSToolbarItem(itemIdentifier: id)
            item.action = #selector(goBack(_:))
            item.isNavigational = true
            return dressed(item, String(localized: "返回"), "chevron.left", tip: String(localized: "返回上一个关联图"))
        case .graphScope:
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.menu = scopeMenu
            scopeMenu.delegate = self
            return dressed(item, String(localized: "范围"), "books.vertical", tip: String(localized: "选择显示哪些论文"))
        case .graphShows:
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.menu = showsMenu
            showsMenu.delegate = self
            return dressed(item, String(localized: "显示内容"), "line.3.horizontal.decrease")
        case .graphFit:
            let item = NSToolbarItem(itemIdentifier: id)
            item.action = #selector(zoomToFit(_:))
            return dressed(item, String(localized: "适合窗口"), "arrow.up.left.and.down.right.magnifyingglass")
        case .graphLevels:
            let control = NSSegmentedControl(labels: Self.levelNames, trackingMode: .selectOne,
                                             target: self, action: #selector(levelsChosen(_:)))
            control.selectedSegment = levels - 1
            for (index, tip) in [String(localized: "只显示与它直接关联的论文"), String(localized: "加上与直接关联的论文有关联的论文"),
                                 String(localized: "再加上与二级关联的论文有关联的论文")].enumerated() { control.setToolTip(tip, forSegment: index) }
            let item = NSToolbarItem(itemIdentifier: id)
            item.view = control
            item.label = String(localized: "层级")
            item.paletteLabel = item.label
            item.visibilityPriority = .high
            return item
        case .graphSearch:
            let item = NSSearchToolbarItem(itemIdentifier: id)
            item.label = String(localized: "搜索")
            item.paletteLabel = item.label
            item.searchField.placeholderString = String(localized: "查找论文")
            item.searchField.delegate = self
            item.searchField.sendsSearchStringImmediately = true
            item.preferredWidthForSearchField = 180
            item.searchField.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
            searchItem = item
            return item
        default: return nil
        }
    }

    private let scopeMenu = NSMenu(), showsMenu = NSMenu()

    /// The back button and the levels are there while they mean something.
    private func updateToolbar() {
        guard let toolbar = window?.toolbar else { return }
        func set(_ id: NSToolbarItem.Identifier, shown: Bool, at place: Int) {
            let index = toolbar.items.firstIndex { $0.itemIdentifier == id }
            if shown, index == nil { toolbar.insertItem(withItemIdentifier: id, at: place) } else if !shown, let index { toolbar.removeItem(at: index) }
        }
        set(.graphBack, shown: !history.isEmpty, at: toolbar.items.first?.itemIdentifier == .folioReturnToTabs ? 1 : 0)
        set(.graphLevels, shown: isPaperScope, at: toolbar.items.firstIndex { $0.itemIdentifier == .graphScope } ?? toolbar.items.count)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, symbol: String? = nil, on: Bool, indent: Int = 0, _ act: @escaping () -> Void) {
            let item = NSMenuItem.closure(title, act)
            if let symbol { item.image = TranslationIcon.menuImage(symbol) }
            item.state = on ? .on : .off
            item.indentationLevel = indent
            menu.addItem(item)
        }
        if menu === scopeMenu {
            add(String(localized: "整个文献库"), symbol: "books.vertical", on: scope == .library) { [weak self] in self?.show(.library) }
            if case .paper(let id) = scope, let title = model.snapshot.items[id]?.title {
                add(title.count > 48 ? title.prefix(47) + "…" : title, symbol: "doc.text", on: true) {}
            }
            let groups = model.snapshot.groupsInOrder
            if !groups.isEmpty { menu.addItem(.separator()) }
            for (group, depth) in groups {
                add(group.name, symbol: "folder", on: scope == .group(group.id), indent: depth) { [weak self] in self?.show(.group(group.id)) }
            }
        } else {
            add(String(localized: "自动补全的引用"), on: shows.auto) { [weak self] in self?.shows.auto.toggle(); self?.giveOptions() }
            add(String(localized: "相关论文"), on: shows.related) { [weak self] in self?.shows.related.toggle(); self?.giveOptions() }
            guard !isPaperScope else { return }
            add(String(localized: "没有关联的论文"), on: shows.unlinked) { [weak self] in self?.shows.unlinked.toggle(); self?.giveOptions() }
        }
    }

    private var isPaperScope: Bool { if case .paper = scope { true } else { false } }

    private func giveOptions() {
        call("setOptions", ["levels": .from(levels), "auto": .bool(shows.auto), "related": .bool(shows.related), "unlinked": .bool(shows.unlinked)])
    }

    @objc private func levelsChosen(_ sender: NSSegmentedControl) {
        levels = sender.selectedSegment + 1
        giveOptions()
    }

    @objc func goBack(_ sender: Any?) {
        // (A group or a paper deleted meanwhile is passed over.)
        while let last = history.popLast() {
            guard name(of: last) != nil, last != scope else { continue }
            return turn(to: last)
        }
        updateToolbar()
    }

    // The 显示 menu's zoom commands, as in the reader.
    @objc func zoomIn(_ sender: Any?) { call("zoom", .number(1.35)) }
    @objc func zoomOut(_ sender: Any?) { call("zoom", .number(1 / 1.35)) }
    @objc func zoomToFit(_ sender: Any?) { call("fit") }
    @objc func actualSize(_ sender: Any?) { call("fit") }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(goBack(_:)), #selector(zoomIn(_:)), #selector(zoomOut(_:)), #selector(zoomToFit(_:)), #selector(actualSize(_:)), #selector(focusSearch(_:)): true
        default: super.validateMenuItem(menuItem)
        }
    }

    // MARK: Search

    @objc func focusSearch(_ sender: Any?) { searchItem?.beginSearchInteraction() }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField else { return }
        call("search", .string(field.stringValue))
    }

    func searchFieldDidEndSearching(_ sender: NSSearchField) { call("search", "") }

    /// Return goes from one paper found to the next.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        call("next")
        return true
    }
}

extension NSToolbarItem.Identifier {
    static let graphBack = NSToolbarItem.Identifier("GraphBack")
    static let graphScope = NSToolbarItem.Identifier("GraphScope")
    static let graphLevels = NSToolbarItem.Identifier("GraphLevels")
    static let graphShows = NSToolbarItem.Identifier("GraphShows")
    static let graphFit = NSToolbarItem.Identifier("GraphFit")
    static let graphSearch = NSToolbarItem.Identifier("GraphSearch")
}

/// The page's content controller keeps its handlers alive; this one lets the window go.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: (any WKScriptMessageHandler)?
    init(_ target: any WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
