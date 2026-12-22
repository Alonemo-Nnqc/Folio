import AppKit
import SwiftUI

/// Settings window (4.16), laid out like System Settings: panes listed in a sidebar on the left,
/// the selected pane's grouped form on the right. Changes apply immediately; there is no Save button.
final class SettingsWindowController: NSWindowController {
    private let navigation = SettingsNavigation()

    init(model: AppModel) {
        let host = NSHostingController(rootView: SettingsRootView(model: model, navigation: navigation))
        // The window keeps its own size; long panes scroll. (Sized to the content, the window grew as tall
        // as the longest form and that frame was saved.)
        host.sizingOptions = []
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        // An empty toolbar: the window's buttons stand further in, as over any sidebar.
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        // The pane's name is already selected in the sidebar: not repeated over the pane (it stays the window's
        // title, for the Window menu and VoiceOver).
        window.titleVisibility = .hidden
        window.setContentSize(Self.defaultSize())
        // Never a tab (合并所有窗口 gathers the library, papers and documents only).
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 720, height: 480)
        window.setFrameAutosaveName(Self.autosaveName)
        window.setAccessibilityIdentifier("settingsWindow")
        super.init(window: window)
        // The pane title is the window title, as in System Settings. Set from AppKit: SwiftUI's title
        // bridging sometimes leaves "未命名" when a pane updates itself while appearing.
        titleObserver = ObservationLoop { [weak self] in
            guard let self else { return }
            self.window?.title = self.navigation.pane.title
        }
    }

    private var titleObserver: ObservationLoop?
    /// Changed when the default size changes, so a frame saved by an earlier version is not restored.
    private static let autosaveName = "FolioSettingsWindow5"
    /// Tall enough for the most used pages as a whole, with the desktop still around it on a small screen.
    private static func defaultSize() -> NSSize {
        NSSize(width: 920, height: min(800, (WindowFit.visible(of: nil).height * 0.88).rounded()))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    override func showWindow(_ sender: Any?) {
        if window?.isVisible == false, !(window?.setFrameUsingName(Self.autosaveName) ?? false) { window?.center() }
        window?.keepOnScreen()
        super.showWindow(sender)
        // Opening the window does not put a caret in the search field (the first text field of the window).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            if let window = self?.window, window.firstResponder is NSTextView { window.makeFirstResponder(nil) }
        }
    }

    /// Opens a given pane by title (preview hooks, "打开设置" buttons). Old pane names map to where
    /// their settings live now.
    func select(pane title: String, section: String? = nil) {
        let moved = [String(localized: "外观"): String(localized: "通用"), String(localized: "导入"): String(localized: "文献库"),
                     String(localized: "检索"): String(localized: "文献库"), String(localized: "划词翻译"): String(localized: "阅读")]
        let target = moved[title] ?? title
        if let pane = SettingsPane.allCases.first(where: { $0.title == target || $0.rawValue == target }) ?? SettingsPane.moved(title) {
            navigation.pane = pane
            navigation.section = section
        }
    }
}

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, reading, markdown, library, translation, ai, mcp, browser

    var id: String { rawValue }

    /// Panes that were merged into others (1.4): 检索 into 文献库, 划词翻译 into 阅读.
    static func moved(_ name: String) -> SettingsPane? {
        switch name {
        case "retrieval": .library
        case "selectionTranslation": .reading
        default: nil
        }
    }

    var title: String {
        switch self {
        case .general: String(localized: "通用")
        case .reading: String(localized: "阅读")
        case .markdown: "Markdown"
        case .library: String(localized: "文献库")
        case .translation: String(localized: "翻译")
        case .browser: String(localized: "浏览器")
        case .ai: String(localized: "settings.pane.agents", defaultValue: "智能体")
        case .mcp: "MCP"
        }
    }

    /// In one colour with the pane's name. A symbol, or a picture of ours (MCP's own mark); `size`: against the others',
    /// so that all of them look equally large (a symbol's own size goes by its letter height, not by its width).
    var icon: (symbol: String?, size: CGFloat) {
        switch self {
        case .general: ("gearshape", 1)
        case .reading: ("book", 0.94)
        case .markdown: ("square.and.pencil", 1)
        case .library: ("books.vertical", 0.86)
        case .translation: ("character.bubble", 0.94)
        case .ai: ("sparkles", 1.02)
        case .mcp: (nil, 1)
        case .browser: ("globe", 1.04)
        }
    }

    /// One line under the pane's title: what is set here.
    var subtitle: String {
        switch self {
        case .general: String(localized: "外观、列表、界面语言与软件更新")
        case .reading: String(localized: "打开论文的方式、页面显示、批注与划词翻译")
        case .markdown: String(localized: "笔记与 Markdown 文档的字体、间距和输入习惯")
        case .library: String(localized: "文献库位置、文件命名、导入、元数据检索与期刊指标")
        case .translation: String(localized: "翻译服务、语言、译文版式与术语表")
        case .browser: String(localized: "用浏览器插件把网页上的论文保存到 Folio")
        case .ai: String(localized: "与论文对话的智能体，以及它们共用的记忆、规则和技能")
        case .mcp: String(localized: "让 Folio 之外的智能体读取和整理文献库")
        }
    }

    /// Words that find the pane in the sidebar's search, besides its title and subtitle.
    var keywords: [String] {
        switch self {
        case .general: ["深色", "浅色", "透明", "右侧栏", "浮空", "语言", "English", "更新", "版本", "阅读进度", "已翻译",
                         "dark", "light", "transparency", "inspector", "language", "update", "version", "progress", "translated"]
        case .reading: ["PDF", "打开", "页面", "阴影", "批注", "高亮", "文本框", "划词", "快捷键", "标签页", "已读", "工具条", "标记工具栏", "自动隐藏", "透明度", "液态玻璃",
                         "toolbar", "auto-hide", "transparency", "glass", "open", "page", "shadow", "annotation", "highlight", "text box", "selection", "shortcut", "tab", "read"]
        case .markdown: ["笔记", "字体", "字号", "行距", "代码块", "公式", "预览",
                          "notes", "font", "size", "line spacing", "code", "math", "formula", "preview"]
        case .library: ["位置", "文件夹", "同步", "重命名", "回收站", "Zotero", "导入", "检索", "元数据", "DOI", "分区", "影响因子", "easyScholar", "CCF",
                         "location", "folder", "sync", "rename", "trash", "import", "lookup", "metadata", "quartile", "impact factor"]
        case .translation: ["翻译服务", "API", "密钥", "模型", "术语", "语言", "对照", "双语", "表格", "图片", "费用", "Ollama", "DeepL",
                             "service", "key", "model", "glossary", "language", "parallel", "bilingual", "table", "image", "cost"]
        case .browser: ["插件", "扩展", "Safari", "Chrome", "Edge", "Firefox", "连接器",
                         "extension", "plug-in", "connector"]
        case .ai: ["AI", "Claude", "Codex", "Gemini", "技能", "对话", "权限", "记忆", "规则", "仓库", "GitHub",
                    "memory", "rules", "agent", "skill", "chat", "permission", "repository"]
        case .mcp: ["AI", "Claude", "Codex", "Gemini", "智能体", "技能", "接口", "服务器", "folio-cli", "agent", "skill", "server"]
        }
    }

    /// The sidebar's two groups: Folio itself, and the services it works with.
    var isService: Bool { [.translation, .ai, .mcp, .browser].contains(self) }

    func matches(_ query: String) -> Bool {
        let words = query.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return true }
        return ([title, subtitle] + keywords).contains { $0.localizedCaseInsensitiveContains(words) }
    }
}

/// A setting's name with a line under it on what it does (as System Settings explains its settings).
/// The control beside it is centred on both lines (`RowLabel`).
struct SettingLabel: View {
    let title: Text
    let detail: Text?

    init(_ title: LocalizedStringKey, _ detail: LocalizedStringKey) {
        self.title = Text(title)
        self.detail = Text(detail)
    }

    init(_ title: Text, _ detail: Text?) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        RowLabel {
            title
            detail?.font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

@Observable
final class SettingsNavigation {
    var pane: SettingsPane = SettingsPane(rawValue: UserDefaults.standard.string(forKey: "settingsPane") ?? "")
        ?? SettingsPane.moved(UserDefaults.standard.string(forKey: "settingsPane") ?? "") ?? .general {
        didSet { UserDefaults.standard.set(pane.rawValue, forKey: "settingsPane") }
    }
    /// A section of the pane to bring into view (工具条设置 on the markup bar); the pane puts it back to nil.
    var section: String?
    static let toolbarSection = "toolbar"
}

struct SettingsRootView: View {
    let model: AppModel
    @Bindable var navigation: SettingsNavigation
    @State private var query = ""
    /// Dragged at the seam; double-click there puts it back. Kept for the next time, except in UI tests and screenshot
    /// runs, which leave the user's preferences alone.
    @State private var sidebarWidth = UserDefaults.standard.object(forKey: SettingsSidebarResizer.key) as? Double ?? SettingsSidebarResizer.standard

    private var found: [SettingsPane] { SettingsPane.allCases.filter { $0.matches(query) } }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                SettingsSearchField(query: $query) {
                    if let first = found.first { navigation.pane = first }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        rows(found.filter { !$0.isService })
                        let services = found.filter(\.isService)
                        if !services.isEmpty {
                            Text("服务与集成").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                                .padding(.leading, 10).padding(.top, 18).padding(.bottom, 4)
                                .accessibilityAddTraits(.isHeader)
                            rows(services)
                        }
                        if found.isEmpty {
                            Text("没有匹配的设置").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 20)
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .focusable().focusEffectDisabled()
                .onMoveCommand(perform: move)
            }
            .frame(width: SettingsSidebarResizer.clamp(sidebarWidth))
            .background { SettingsSidebarGround().ignoresSafeArea() }
            SettingsPalette.seam.frame(width: 1).ignoresSafeArea()
            // Margins inside the form, not a narrower form: it scrolls wherever the pointer is.
            GeometryReader { area in
                detail
                    .toggleStyle(SettingsToggleStyle())
                    .contentMargins(.horizontal, max(0, (area.size.width - 720) / 2), for: .scrollContent)
            }
            // What scrolls under the window's top fades out.
            .overlay(alignment: .top) {
                LinearGradient(stops: [.init(color: SettingsPalette.canvas, location: 0.5), .init(color: SettingsPalette.canvas.opacity(0), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 60).ignoresSafeArea().allowsHitTesting(false)
            }
            .background { SettingsPalette.canvas.ignoresSafeArea() }
        }
        .onChange(of: sidebarWidth) {
            guard !UserDefaults.standard.bool(forKey: "FolioUITesting") else { return }
            UserDefaults.standard.set(sidebarWidth, forKey: SettingsSidebarResizer.key)
        }
        .overlay(alignment: .topLeading) {
            SettingsSidebarResizer(width: $sidebarWidth)
                .accessibilityHidden(true)
                .offset(x: SettingsSidebarResizer.clamp(sidebarWidth) - SettingsSidebarResizer.grip / 2)
                .ignoresSafeArea()
        }
    }

    private func rows(_ panes: [SettingsPane]) -> some View {
        ForEach(panes) { pane in
            SettingsSidebarRow(pane: pane, isSelected: navigation.pane == pane) { navigation.pane = pane }
        }
    }

    /// The arrow keys.
    private func move(_ direction: MoveCommandDirection) {
        let panes = found.filter { !$0.isService } + found.filter(\.isService)
        guard let step = direction == .down ? 1 : direction == .up ? -1 : nil, let index = panes.firstIndex(of: navigation.pane) else { return }
        navigation.pane = panes[min(max(index + step, 0), panes.count - 1)]
    }

    @ViewBuilder
    private var detail: some View {
        switch navigation.pane {
        case .general: GeneralSettings(settings: model.settings, model: model)
        case .reading: ReadingSettings(model: model, navigation: navigation)
        case .markdown: MarkdownSettingsPane(settings: model.settings)
        case .library: LibrarySettings(model: model)
        case .translation: TranslationSettingsPane(model: model)
        case .browser: BrowserSettingsPane(model: model)
        case .ai: AISettingsPane(settings: model.settings)
        case .mcp: MCPSettingsPane(settings: model.settings)
        }
    }
}

/// The seam between the sidebar and the page, to drag: the sidebar is as wide as the user leaves it. Double-click puts
/// it back. An AppKit view, as a split view's divider is: it keeps the drag however fast the pointer goes.
struct SettingsSidebarResizer: NSViewRepresentable {
    @Binding var width: Double

    static let standard = 212.0
    static let grip = 10.0
    static let key = "settingsSidebarWidth"
    static func clamp(_ width: Double) -> Double { min(max(width, 170), 320) }

    func makeNSView(context: Context) -> Handle { Handle() }

    func updateNSView(_ handle: Handle, context: Context) {
        handle.width = Self.clamp(width)
        handle.setWidth = { width = Self.clamp($0) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Handle, context: Context) -> CGSize? {
        CGSize(width: Self.grip, height: proposal.height ?? 400)
    }

    final class Handle: NSView {
        var width = SettingsSidebarResizer.standard
        var setWidth: (Double) -> Void = { _ in }
        private var start: (x: CGFloat, width: Double)?
        private var hovering = false
        private var tracking: NSTrackingArea?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

        // Up in the title bar the window server moves the window before the app sees the click, whatever this view
        // says: while the pointer is on the seam the window does not move at all, so the drag only resizes the sidebar.
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) {
            hovering = true
            window?.isMovable = false
        }

        override func mouseExited(with event: NSEvent) {
            hovering = false
            if start == nil { window?.isMovable = true }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            window?.isMovable = true
            super.viewWillMove(toWindow: newWindow)
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { setWidth(SettingsSidebarResizer.standard); return }
            start = (event.locationInWindow.x, width)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            setWidth(start.width + event.locationInWindow.x - start.x)
        }

        override func mouseUp(with event: NSEvent) {
            start = nil
            // Let go past the end of the drag (the sidebar is at its narrowest or widest): the window moves again.
            if !hovering { window?.isMovable = true }
        }
    }
}

/// Frosted glass with a veil of the sidebar's colour over it.
private struct SettingsSidebarGround: View {
    var body: some View {
        Glass().overlay(SettingsPalette.sidebar.opacity(0.82))
    }

    private struct Glass: NSViewRepresentable {
        func makeNSView(context: Context) -> NSVisualEffectView {
            let view = NSVisualEffectView()
            view.material = .underWindowBackground
            view.blendingMode = .behindWindow
            return view
        }
        func updateNSView(_ view: NSVisualEffectView, context: Context) {}
    }
}

/// The sidebar's top: a search of the settings.
private struct SettingsSearchField: View {
    @Binding var query: String
    let submit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary)
            TextField("搜索设置", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($focused)
                .onSubmit(submit)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                    .buttonStyle(.plain)
                    .help("清除")
            }
        }
        .padding(.horizontal, 9).frame(height: 30)
        .background(shape.fill(SettingsPalette.well))
        .overlay(shape.strokeBorder(focused ? Color.accentColor.opacity(0.7) : SettingsPalette.wellEdge, lineWidth: focused ? 1.5 : 1))
        .padding(.horizontal, 12).padding(.bottom, 14)
    }
}

/// A pane in the sidebar: its icon and its name in one colour. The one shown stands on a quiet plate, not the accent.
private struct SettingsSidebarRow: View {
    let pane: SettingsPane
    let isSelected: Bool
    let select: () -> Void
    @State private var hovering = false
    @Environment(\.sidebarRowSize) private var size

    /// 系统设置 ▸ 外观 ▸ 边栏图标大小.
    private var metrics: (icon: CGFloat, text: CGFloat, height: CGFloat) {
        switch size {
        case .small: (13, 12, 28)
        case .large: (17, 14, 38)
        default: (15, 13, 32)
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Button(action: select) {
            HStack(spacing: 9) {
                Group {
                    if let symbol = pane.icon.symbol {
                        Image(systemName: symbol).font(.system(size: metrics.icon * pane.icon.size, weight: pane.icon.size < 0.9 ? .medium : .regular))
                    } else {
                        Image("settings-mcp").resizable().frame(width: metrics.icon * 1.14, height: metrics.icon * 1.14)
                    }
                }
                .frame(width: metrics.icon + 7)
                Text(pane.title).font(.system(size: metrics.text, weight: isSelected ? .medium : .regular))
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color.primary.opacity(isSelected ? 1 : 0.78))
            .padding(.horizontal, 9).frame(height: metrics.height)
            .background(shape.fill(isSelected ? SettingsPalette.selection : Color.primary.opacity(hovering ? 0.045 : 0)))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// 外观: 自动 / 浅色 / 深色 with System Settings-style previews.
struct AppearancePicker: View {
    @Bindable var settings: AppSettings

    var body: some View {
        HStack(spacing: 22) {
            Spacer(minLength: 0)
            ForEach(AppSettings.Appearance.allCases) { option in
                Button {
                    settings.appearance = option
                } label: {
                    VStack(spacing: 6) {
                        AppearancePreview(option: option)
                            .overlay {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(settings.appearance == option ? Color.accentColor : .clear, lineWidth: 3)
                                    .padding(-3)
                            }
                        Text(option.title)
                            .font(.callout)
                            .foregroundStyle(settings.appearance == option ? .primary : .secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "外观：\(option.title)"))
                .accessibilityAddTraits(settings.appearance == option ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
    }
}

private struct AppearancePreview: View {
    let option: AppSettings.Appearance

    var body: some View {
        ZStack {
            switch option {
            case .light: window(dark: false)
            case .dark: window(dark: true)
            case .system:
                window(dark: false)
                    .overlay(alignment: .trailing) {
                        window(dark: true).mask(Rectangle().frame(width: 40).frame(maxWidth: .infinity, alignment: .trailing))
                    }
            }
        }
        .frame(width: 80, height: 54)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func window(dark: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: dark ? [Color(white: 0.25), Color(white: 0.12)] : [Color(red: 0.62, green: 0.78, blue: 0.95), Color(red: 0.85, green: 0.9, blue: 0.98)],
                           startPoint: .top, endPoint: .bottom)
            RoundedRectangle(cornerRadius: 3)
                .fill(dark ? Color(white: 0.18) : .white)
                .frame(width: 56, height: 34)
                .overlay(alignment: .leading) {
                    Rectangle().fill(dark ? Color(white: 0.28) : Color(white: 0.9)).frame(width: 16)
                }
                .padding(.leading, 12)
                .padding(.top, 10)
        }
    }
}

struct GeneralSettings: View {
    @Bindable var settings: AppSettings
    let model: AppModel

    var body: some View {
        Form {
            Section("外观") {
                AppearancePicker(settings: settings)
                LabeledContent {
                    Slider(value: $settings.backgroundTranslucency, in: 0...1) {
                        Text("背景透明度")
                    } minimumValueLabel: {
                        Image(systemName: "circle.fill").font(.caption2).foregroundStyle(.secondary)
                    } maximumValueLabel: {
                        Image(systemName: "circle.dotted").font(.caption2).foregroundStyle(.secondary)
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220)
                    .accessibilityIdentifier("backgroundTranslucency")
                } label: {
                    SettingLabel("背景透明度", "窗口背景透出桌面的程度")
                }
                Picker(selection: $settings.inspectorFloating) {
                    Text("并排").tag(false)
                    Text("浮空").tag(true)
                } label: {
                    SettingLabel("右侧栏样式", "浮空时悬在内容之上，并排时与内容分开；也可在右侧栏顶部切换")
                }
                .settingsPicker()
                LabeledContent {
                    Button("在系统设置中更改…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Appearance-Settings.extension")!)
                    }
                } label: {
                    SettingLabel("边栏图标大小", "跟随系统设置 ▸ 外观中的边栏图标大小")
                }
            }
            Section("列表") {
                Toggle(isOn: $settings.includeSubgroupItems) {
                    SettingLabel("父分组中显示子分组的条目", "选中一个分组时，一并列出它所有子分组中的文献")
                }
                .onChange(of: settings.includeSubgroupItems) { model.recompute() }
                Toggle(isOn: $settings.showTranslatedBadge) {
                    SettingLabel("显示“已翻译”标签", "有译文的论文在列表中带上“已翻译”标签")
                }
                Toggle(isOn: $settings.showReadingRings) {
                    SettingLabel("在列表中显示阅读进度环", "标题前的圆环显示读到了多少，读完变为对勾")
                }
            }
            LanguageSettingsSection()
            UpdateSettingsSection(updater: AppDelegate.shared.updater)
        }
        .settingsForm()
    }
}

/// 语言: follow the system, or always Chinese / English. Stored as this app's `AppleLanguages`, which
/// macOS reads at launch, so a change offers to restart.
private struct LanguageSettingsSection: View {
    enum Choice: String, CaseIterable, Identifiable {
        case system, chinese = "zh-Hans", english = "en"
        var id: String { rawValue }
    }

    @State private var choice: Choice = Self.stored
    private let launchedWith = Self.stored

    private static var stored: Choice {
        let override = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["AppleLanguages"] as? [String]
        return override?.first.flatMap(Choice.init(rawValue:)) ?? .system
    }

    var body: some View {
        Section {
            Picker("界面语言", selection: $choice) {
                Text("跟随系统").tag(Choice.system)
                Text(verbatim: "简体中文").tag(Choice.chinese)
                Text(verbatim: "English").tag(Choice.english)
            }
            .settingsPicker()
            .onChange(of: choice) { save(choice) }
            if choice != launchedWith {
                LabeledContent("重新启动 Folio 后生效") {
                    Button("立即重新启动", action: AppDelegate.relaunch)
                }
            }
        } header: {
            Text("语言")
        }
    }

    private func save(_ choice: Choice) {
        guard !UserDefaults.standard.bool(forKey: "FolioUITesting") else { return }
        if choice == .system {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([choice.rawValue], forKey: "AppleLanguages")
        }
    }
}

/// 软件更新: version, automatic checks / installs, and a manual check (Sparkle, from GitHub Releases).
private struct UpdateSettingsSection: View {
    @Bindable var updater: SoftwareUpdater

    var body: some View {
        Section {
            LabeledContent("当前版本") {
                HStack {
                    Text(SoftwareUpdater.versionDescription)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Button("检查更新…") { updater.checkForUpdates(nil) }
                        .disabled(!updater.canCheckForUpdates)
                }
            }
            Toggle("自动检查更新", isOn: $updater.automaticallyChecks)
            Toggle("自动下载并在退出时安装更新", isOn: $updater.automaticallyDownloads)
                .disabled(!updater.automaticallyChecks)
        } header: {
            Text("软件更新")
        }
    }
}

struct ReadingSettings: View {
    let model: AppModel
    let navigation: SettingsNavigation

    var body: some View {
        ScrollViewReader { proxy in
            form.onChange(of: navigation.section, initial: true) {
                guard let section = navigation.section else { return }
                navigation.section = nil
                // Once the pane has its size: it may have been opened only now.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { withAnimation(.smooth(duration: 0.35)) { proxy.scrollTo(section, anchor: .center) } }
            }
        }
    }

    private var form: some View {
        @Bindable var settings = model.settings
        return Form {
            Section("打开") {
                Picker("打开 PDF 时使用", selection: $settings.openWith) {
                    ForEach(AppSettings.OpenWith.allCases) { Text($0.title).tag($0) }
                }
                .settingsPicker()
                if settings.openWith == .custom {
                    LabeledContent("应用") {
                        HStack {
                            Text(settings.openWithAppPath.isEmpty ? String(localized: "未选择")
                                 : FileManager.default.displayName(atPath: settings.openWithAppPath))
                                .foregroundStyle(.secondary)
                            Button("选择…", action: chooseApp)
                        }
                    }
                }
                Toggle(isOn: $settings.markReadingOnOpen) {
                    SettingLabel("打开未读的论文时，标为\"在读\"", "阅读状态随打开自动更新")
                }
                Toggle(isOn: $settings.offerMarkAsRead) {
                    SettingLabel("读完时提示标为\"已读\"", "翻到最后一页时，在页面底部询问一次")
                }
                Toggle(isOn: $settings.reopenReaderTabs) {
                    SettingLabel("启动时重新打开上次的论文标签页", "Folio 下次启动时恢复关闭前打开的论文")
                }
                Toggle(isOn: $settings.rememberReadingPosition) {
                    SettingLabel("记住每篇论文的阅读位置", "再次打开时回到上次读到的页面和缩放")
                }
            }
            Section("页面") {
                Picker(settings.rememberReadingPosition ? "首次打开时的缩放" : "打开时的缩放", selection: $settings.readerZoom) {
                    ForEach(AppSettings.ReaderZoom.allCases) { Text($0.title).tag($0) }
                }
                .settingsPicker()
                Picker("显示方式", selection: $settings.readerLayout) {
                    ForEach(AppSettings.ReaderLayout.allCases) { Text($0.title).tag($0) }
                }
                .settingsPicker()
                Toggle("显示页面阴影", isOn: $settings.readerPageShadows)
            }
            Section("工具条") {
                Picker(selection: $settings.markupBarPlacement) {
                    ForEach(MarkupBarPlacement.allCases) { Text($0.title).tag($0) }
                } label: {
                    SettingLabel("位置", "也可以直接把工具条拖到页面上方或左侧，靠近时自动吸附")
                }
                .settingsPicker()
                .id(SettingsNavigation.toolbarSection)
                Picker("大小", selection: $settings.markupBarSize) {
                    ForEach(MarkupBarSize.allCases) { Text($0.title).tag($0) }
                }
                .settingsPicker()
                LabeledContent {
                    Slider(value: $settings.markupBarTransparency, in: 0...1) {
                        Text("透明度")
                    } minimumValueLabel: {
                        Image(systemName: "circle.fill").font(.caption2).foregroundStyle(.secondary)
                    } maximumValueLabel: {
                        Image(systemName: "circle.dotted").font(.caption2).foregroundStyle(.secondary)
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220)
                    .accessibilityIdentifier("markupBarTransparency")
                } label: {
                    SettingLabel("透明度", "最左为磨砂玻璃，最右为液态玻璃，能看清工具条后面的论文")
                }
                Picker("选中工具的颜色", selection: $settings.markupBarHighlight) {
                    ForEach(MarkupBarHighlight.allCases) { Text($0.title).tag($0) }
                }
                .settingsPicker()
                LabeledContent {
                    HStack(spacing: 4) {
                        ForEach(AnnotationTool.allCases.filter { $0 != .select }, id: \.self) { MarkupToolToggle(tool: $0, settings: settings) }
                    }
                } label: {
                    SettingLabel("显示的工具", "点按以显示或隐藏，隐藏的工具仍可用菜单和快捷键")
                }
                Toggle(isOn: $settings.markupBarAutoHide) {
                    SettingLabel("自动隐藏工具条", "一段时间不用时收起，把指针移到工具条所在的边缘即可重新显示")
                }
                if settings.markupBarAutoHide {
                    Picker("多久不用后隐藏", selection: $settings.markupBarHideDelay) {
                        ForEach(AppSettings.markupBarHideDelays.contains(settings.markupBarHideDelay) ? AppSettings.markupBarHideDelays
                                : (AppSettings.markupBarHideDelays + [settings.markupBarHideDelay]).sorted(), id: \.self) { Text("\(Int($0)) 秒").tag($0) }
                    }
                    .settingsPicker()
                }
            }
            Section {
                LabeledContent {
                    TextField("批注作者", text: $settings.annotationAuthor, prompt: Text(NSFullUserName())).settingsField(width: 200)
                } label: {
                    SettingLabel("批注作者", "写入 PDF 批注的作者名，其他阅读器中也能看到")
                }
                Picker("文本框字号", selection: $settings.textBoxFontSize) {
                    ForEach(AnnotationToolOptions.textSizes, id: \.size) { Text("\($0.title)（\(Int($0.size)) pt）").tag($0.size) }
                    // A size set by hand on a text box.
                    if !AnnotationToolOptions.textSizes.contains(where: { $0.size == settings.textBoxFontSize }) {
                        Text(verbatim: "\(settings.textBoxFontSize.formatted(.number.precision(.fractionLength(0...1)))) pt").tag(settings.textBoxFontSize)
                    }
                }
                .settingsPicker()
                Toggle(isOn: $settings.returnToSelectAfterPlacing) {
                    SettingLabel("添加便签或文本框后回到选择工具", "关闭后可以连续放置多个")
                }
                Toggle("指针停留时显示便签和评论的内容", isOn: $settings.showAnnotationTooltips)
            } header: {
                Text("批注")
            }
            SelectionTranslationSettingsSections(model: model)
        }
        .settingsForm()
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(filePath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url { model.settings.openWithAppPath = url.path }
    }
}

struct LibrarySettings: View {
    let model: AppModel
    @State private var moving = false
    @State private var error: String?

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                LabeledContent {
                    HStack(spacing: 8) {
                        Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([model.library.root]) }
                        Button("更改…", action: changeLocation).disabled(moving)
                    }
                } label: {
                    RowLabel(spacing: 3) {
                        Text("文献库位置")
                        Label((model.library.root.path as NSString).abbreviatingWithTildeInPath, systemImage: "folder.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(model.library.root.path)
                        Text("放进同步盘后，Mac 和 Windows 打开同一个文件夹即可共用文献库")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                if moving {
                    ProgressView("正在移动文献库…").controlSize(.small)
                }
                if let error {
                    Text(error).foregroundStyle(.red).font(.caption)
                }
            }
            Section("文件") {
                Toggle(isOn: $settings.autoRenameFiles) {
                    SettingLabel("检索到元数据后重命名文件", "按「作者_年份_标题」命名 PDF，便于在 Finder 中查找")
                }
                Toggle(isOn: $settings.autoPurgeTrash) {
                    SettingLabel("自动清空旧的回收站内容", "彻底删除放入回收站超过 30 天的条目和文件")
                }
            }
            RetrievalSettingsSections(settings: settings, model: model)
            Section {
                LabeledContent {
                    Button("从 Zotero 导入…") {
                        AppDelegate.shared.showLibrary(nil)
                        model.activeSheet = .zoteroImport
                    }
                } label: {
                    SettingLabel("Zotero", "导入文献、PDF、分组、标签、批注和笔记，不改动 Zotero 的数据")
                }
            } header: {
                Text("导入")
            }
            Section {
                LabeledContent {
                    HStack {
                        Button("打包导出…") {
                            AppDelegate.shared.showLibrary(nil)
                            model.activeSheet = .packageExport
                        }
                        Button("导入…") {
                            AppDelegate.shared.showLibrary(nil)
                            model.choosePackageToImport()
                        }
                    }
                } label: {
                    SettingLabel("文献库与设置", "打包成一个文件，在另一台 Mac 或 Windows 的 Folio 中导入")
                }
            } header: {
                Text("备份与迁移")
            }
        }
        .settingsForm()
    }

    /// Moves the whole library folder into the chosen directory and reopens it there (STORE-01).
    private func changeLocation() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "移到这里")
        panel.message = String(localized: "选择新的文献库位置，Folio 会把整个文献库移动过去")
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        moving = true
        error = nil
        // Moving a big library can take a while: let the progress indicator draw first.
        DispatchQueue.main.async {
            do {
                _ = try model.relocateLibrary(into: parent)
            } catch {
                self.error = String(localized: "无法移动文献库：\(error.localizedDescription)")
            }
            moving = false
        }
    }
}

/// 文献库 ▸ 元数据检索 and 期刊指标 (a pane of their own, 检索, before 1.4).
struct RetrievalSettingsSections: View {
    @Bindable var settings: AppSettings
    let model: AppModel

    var body: some View {
        Group {
            Section("元数据检索") {
                Toggle("添加 PDF 后自动检索元数据", isOn: $settings.autoRetrieveOnImport)
                Toggle(isOn: $settings.useZoteroRecognizer) {
                    SettingLabel("使用 Zotero 识别服务", "将发送 PDF 前 5 页文字，无需账号")
                }
            }
            Section {
                LabeledContent("联系邮箱（选填）") {
                    TextField("联系邮箱（选填）", text: $settings.crossrefMailto, prompt: Text(verbatim: "name@example.com")).settingsField()
                }
                    .help("Crossref 会更快地响应带联系邮箱的请求；邮箱只发送给 Crossref 和 OpenAlex")
                LabeledContent("OpenAlex API Key（选填）") {
                    SecureField("OpenAlex API Key（选填）", text: $settings.openAlexAPIKey, prompt: Text("未填写")).settingsField()
                }
                    .help("可在 openalex.org 免费申请，用于提高 OpenAlex 的访问额度")
            }
            JournalMetricsSettingsSection(settings: settings, coordinator: model.journalMetrics)
        }
        .onChange(of: settings.crossrefMailto) { model.refreshResolver() }
        .onChange(of: settings.openAlexAPIKey) { model.refreshResolver() }
        .onChange(of: settings.useZoteroRecognizer) { model.refreshResolver() }
    }
}

/// One tool in 设置 ▸ 阅读 ▸ 工具条 ▸ 显示的工具: lit while it is on the bar.
private struct MarkupToolToggle: View {
    let tool: AnnotationTool
    @Bindable var settings: AppSettings

    var body: some View {
        let isShown = !settings.markupBarHiddenTools.contains(tool.key)
        Button {
            if isShown { settings.markupBarHiddenTools.append(tool.key) } else { settings.markupBarHiddenTools.removeAll { $0 == tool.key } }
        } label: {
            Image(systemName: tool.symbol)
                .font(.system(size: 12))
                .foregroundStyle(isShown ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.primary.opacity(isShown ? 0.1 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(tool.title)
        .accessibilityLabel(tool.title)
        .accessibilityAddTraits(isShown ? .isSelected : [])
    }
}
