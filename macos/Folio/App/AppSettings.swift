import AppKit
import FolioAgent
import FolioTranslate
import Foundation
import Observation

/// Durable user preferences (requirement 4.16), persisted in UserDefaults.
@Observable
final class AppSettings {
    enum OpenWith: String, CaseIterable, Identifiable {
        case folio, system, preview, custom
        var id: String { rawValue }
        var title: String {
            switch self {
            case .folio: String(localized: "Folio 阅读器")
            case .system: String(localized: "系统默认应用")
            case .preview: String(localized: "预览")
            case .custom: String(localized: "指定应用…")
            }
        }
    }

    /// Zoom a paper opens with when it has no remembered position (设置 ▸ 阅读).
    enum ReaderZoom: String, CaseIterable, Identifiable {
        // "##option": the reader's menus have the same words, as titles (Fit Width).
        case fitWidth, actualSize
        var id: String { rawValue }
        var title: String {
            switch self {
            case .fitWidth: String(localized: "适合页宽##option", defaultValue: "适合页宽")
            case .actualSize: String(localized: "实际大小##option", defaultValue: "实际大小")
            }
        }
    }

    enum ReaderLayout: String, CaseIterable, Identifiable {
        case single, twoUp
        var id: String { rawValue }
        var title: String {
            switch self {
            case .single: String(localized: "单页连续##option", defaultValue: "单页连续")
            case .twoUp: String(localized: "双页连续##option", defaultValue: "双页连续")
            }
        }
    }

    /// 设置 ▸ 外观: follow the system, or force light / dark.
    enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: String { rawValue }
        var title: String {
            switch self {
            case .system: String(localized: "自动")
            case .light: String(localized: "浅色")
            case .dark: String(localized: "深色")
            }
        }

        var nsAppearance: NSAppearance? {
            switch self {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }
    }

    /// 划词翻译: when a selection in the reader is translated.
    enum SelectionTrigger: String, CaseIterable, Identifiable {
        /// A small button appears beside the selection; a click (or the shortcut) translates.
        case button
        /// Translated as soon as the mouse is released.
        case automatic
        /// Only with the shortcut or the context menu.
        case shortcut
        var id: String { rawValue }
        var title: String {
            switch self {
            case .button: String(localized: "选中后显示翻译按钮")
            case .automatic: String(localized: "选中后自动翻译")
            case .shortcut: String(localized: "仅使用快捷键")
            }
        }
    }

    private enum Key {
        static let openWith = "openWithMode"
        static let openWithAppPath = "openWithAppPath"
        static let includeSubgroupItems = "includeSubgroupItems"
        static let autoRenameFiles = "autoRenameFiles"
        static let autoPurgeTrash = "autoPurgeTrash"
        static let crossrefMailto = "crossrefMailto"
        static let openAlexAPIKey = "openAlexAPIKey"
        static let libraryPath = "libraryPath"
        static let readerZoom = "readerZoom"
        static let readerLayout = "readerLayout"
        static let markupBarPlacement = "markupBarPlacement"
        static let markupBarAutoHide = "markupBarAutoHide"
        static let markupBarHideDelay = "markupBarHideDelay"
        static let markupBarTransparency = "markupBarTransparency"
        static let markupBarSize = "markupBarSize"
        static let markupBarHighlight = "markupBarHighlight"
        static let markupBarHiddenTools = "markupBarHiddenTools"
        static let reopenReaderTabs = "reopenReaderTabs"
        static let highlightColor = "highlightColor"
        static let annotationToolColors = "annotationToolColors"
        static let annotationCustomColors = "annotationCustomColors"
        static let inkLineWidth = "inkLineWidth"
        static let rectangleLineWidth = "rectangleLineWidth"
        static let textBoxFontSize = "textBoxFontSize"
        static let returnToSelectAfterPlacing = "returnToSelectAfterPlacing"
        static let rememberReadingPosition = "rememberReadingPosition"
        static let showAnnotationTooltips = "showAnnotationTooltips"
        static let readerEraserSize = "readerEraserSize"
        static let useZoteroRecognizer = "useZoteroRecognizer"
        static let translationService = "translationService"
        static let translationFields = "translationFields"
        static let translationOptions = "translationOptions"
        static let translationProfiles = "translationProfiles"
        static let selectedTranslationProfiles = "selectedTranslationProfiles"
        static let appearance = "appearance"
        static let markReadingOnOpen = "markReadingOnOpen"
        static let readerPageShadows = "readerPageShadows"
        static let annotationAuthor = "annotationAuthor"
        static let autoRetrieveOnImport = "autoRetrieveOnImport"
        static let aiAllowWrites = "aiAllowWrites"
        static let browserConnectorEnabled = "browserConnectorEnabled"
        static let selectionTranslationEnabled = "selectionTranslationEnabled"
        static let selectionTranslationTrigger = "selectionTranslationTrigger"
        static let selectionTranslationService = "selectionTranslationService"
        static let selectionTranslationShortcut = "selectionTranslationShortcut"
        static let backgroundTranslucency = "backgroundTranslucency"
        static let translationParallelJobs = "translationParallelJobs"
        static let translationParallelTotal = "translationParallelTotal"
        static let autoTranslateImports = "autoTranslateImports"
        static let translationCompletionNotifications = "translationCompletionNotifications"
        static let selectionTranslationFallback = "selectionTranslationFallback"
        static let journalMetricsAutoFetch = "journalMetricsAutoFetch"
        static let showTranslatedBadge = "showTranslatedBadge"
        static let inspectorFloating = "inspectorFloating"
        static let showReadingRings = "showReadingRings"
        static let offerMarkAsRead = "offerMarkAsRead"
        static let markdownToolbar = "markdownToolbar"
        static let readerRightTab = "readerRightTab"
        static let chatAgent = "chatAgent"
        static let chatModels = "chatModels"
        static let chatEfforts = "chatEfforts"
        static let chatAccess = "chatAccess"
        static let chatLanguage = "chatLanguage"
        static let agentMemoryUpdates = "agentMemoryUpdates"
        static let chatHiddenAgents = "chatHiddenAgents"
        static let chatSkillsFolder = "chatSkillsFolder"
        static let chatDisabledSkills = "chatDisabledSkills"
    }

    private let defaults: UserDefaults

    /// UI tests and screenshot runs (`-FolioUITesting YES`) change settings in memory only, so they
    /// never touch the user's real preferences.
    private func save(_ value: Any?, _ key: String) {
        guard !defaults.bool(forKey: "FolioUITesting") else { return }
        defaults.set(value, forKey: key)
    }

    var openWith: OpenWith { didSet { save(openWith.rawValue, Key.openWith) } }
    var openWithAppPath: String { didSet { save(openWithAppPath, Key.openWithAppPath) } }
    var includeSubgroupItems: Bool { didSet { save(includeSubgroupItems, Key.includeSubgroupItems) } }
    var autoRenameFiles: Bool { didSet { save(autoRenameFiles, Key.autoRenameFiles) } }
    var autoPurgeTrash: Bool { didSet { save(autoPurgeTrash, Key.autoPurgeTrash) } }
    var crossrefMailto: String { didSet { save(crossrefMailto, Key.crossrefMailto) } }
    var openAlexAPIKey: String { didSet { save(openAlexAPIKey, Key.openAlexAPIKey) } }
    var libraryPath: String { didSet { save(libraryPath, Key.libraryPath) } }
    var readerZoom: ReaderZoom { didSet { save(readerZoom.rawValue, Key.readerZoom) } }
    var readerLayout: ReaderLayout { didSet { save(readerLayout.rawValue, Key.readerLayout) } }
    /// 工具条: along the top of the pages or down their left side, and whether it goes away while it is not used.
    var markupBarPlacement: MarkupBarPlacement { didSet { save(markupBarPlacement.rawValue, Key.markupBarPlacement) } }
    var markupBarAutoHide: Bool { didSet { save(markupBarAutoHide, Key.markupBarAutoHide) } }
    /// Seconds after its last use.
    var markupBarHideDelay: Double { didSet { save(markupBarHideDelay, Key.markupBarHideDelay) } }
    static let markupBarHideDelays: [Double] = [3, 5, 8, 15, 30]
    /// 0: frosted until nothing behind it can be made out; 1: clear Liquid Glass, the page under it can be read.
    var markupBarTransparency: Double { didSet { save(markupBarTransparency, Key.markupBarTransparency) } }
    var markupBarSize: MarkupBarSize { didSet { save(markupBarSize.rawValue, Key.markupBarSize) } }
    var markupBarHighlight: MarkupBarHighlight { didSet { save(markupBarHighlight.rawValue, Key.markupBarHighlight) } }
    /// Tools left off the bar (`AnnotationTool.key`); the menus and shortcuts still have them.
    var markupBarHiddenTools: [String] { didSet { save(markupBarHiddenTools, Key.markupBarHiddenTools) } }
    var reopenReaderTabs: Bool { didSet { save(reopenReaderTabs, Key.reopenReaderTabs) } }
    /// Each annotation tool's colour, chosen in its own menu on the toolbar: tool name → colour name (AnnotationColor).
    var annotationToolColors: [String: String] { didSet { save(annotationToolColors, Key.annotationToolColors) } }
    /// Colours mixed in the colour panel for annotations, newest first (at most five).
    var annotationCustomColors: [String] { didSet { save(annotationCustomColors, Key.annotationCustomColors) } }
    /// The pen's line width in points (手绘 ▸ 粗细).
    var inkLineWidth: Double { didSet { save(inkLineWidth, Key.inkLineWidth) } }
    /// The line width of new rectangles in points (方框 ▸ 粗细).
    var rectangleLineWidth: Double { didSet { save(rectangleLineWidth, Key.rectangleLineWidth) } }
    /// The font size of new text boxes (文本框 ▸ 字号; 设置 ▸ 阅读).
    var textBoxFontSize: Double { didSet { save(textBoxFontSize, Key.textBoxFontSize) } }
    /// After placing a sticky note or a text box the reader goes back to the select tool (off: the tool stays on).
    var returnToSelectAfterPlacing: Bool { didSet { save(returnToSelectAfterPlacing, Key.returnToSelectAfterPlacing) } }
    /// Each paper opens where it was left (page and zoom); off: always at the top, at the zoom chosen below.
    var rememberReadingPosition: Bool { didSet { save(rememberReadingPosition, Key.rememberReadingPosition) } }
    /// Resting the pointer on a note or a commented highlight shows what it says.
    var showAnnotationTooltips: Bool { didSet { save(showAnnotationTooltips, Key.showAnnotationTooltips) } }
    /// The reader's eraser size (READER-30): small, medium or large (see InkEraser.Size).
    var readerEraserSize: String { didSet { save(readerEraserSize, Key.readerEraserSize) } }
    var useZoteroRecognizer: Bool { didSet { save(useZoteroRecognizer, Key.useZoteroRecognizer) } }
    /// Translation service id from `TranslationServiceCatalog` (TRANS-03).
    var translationService: String { didSet { save(translationService, Key.translationService) } }
    /// Non-secret field values per service: service id → CLI option → value. Secrets live in the Keychain.
    var translationFields: [String: [String: String]] {
        didSet {
            save(translationFields, Key.translationFields)
            syncSelectedProfiles()
        }
    }
    /// Saved configurations of translation services (several OpenAI-compatible providers…); keys in the Keychain.
    var translationProfiles: [TranslationProfile] {
        didSet { save(try? JSONEncoder().encode(translationProfiles), Key.translationProfiles) }
    }
    /// The configuration in use per service: service id → profile id. None: the values are not saved as one.
    var selectedTranslationProfiles: [String: String] {
        didSet { save(selectedTranslationProfiles, Key.selectedTranslationProfiles) }
    }

    /// Edits of a service's values (fields, model list, reasoning effort) go into the configuration in use.
    private func syncSelectedProfiles() {
        for (serviceID, profileID) in selectedTranslationProfiles {
            guard let index = translationProfiles.firstIndex(where: { $0.id == profileID }) else { continue }
            let current = (translationFields[serviceID] ?? [:]).filter { !$0.value.isEmpty }
            if translationProfiles[index].fields != current { translationProfiles[index].fields = current }
        }
    }
    var translationOptions: TranslationOptions {
        didSet { save(try? JSONEncoder().encode(translationOptions), Key.translationOptions) }
    }
    var appearance: Appearance {
        didSet {
            save(appearance.rawValue, Key.appearance)
            NSApp.appearance = appearance.nsAppearance
        }
    }
    /// Opening an unread paper marks it as being read (OPEN-03).
    var markReadingOnOpen: Bool { didSet { save(markReadingOnOpen, Key.markReadingOnOpen) } }
    var readerPageShadows: Bool { didSet { save(readerPageShadows, Key.readerPageShadows) } }
    /// Author written into new annotations (Preview shows it in its annotation list).
    var annotationAuthor: String { didSet { save(annotationAuthor, Key.annotationAuthor) } }
    /// Look up metadata as soon as a PDF is added (META-01); off = only on request.
    var autoRetrieveOnImport: Bool { didSet { save(autoRetrieveOnImport, Key.autoRetrieveOnImport) } }
    /// 设置 ▸ AI: AI agents may change the library (folio-cli reads the same key).
    var aiAllowWrites: Bool { didSet { save(aiAllowWrites, Key.aiAllowWrites) } }
    /// 设置 ▸ 浏览器: the local service the browser extension saves through (WEB-01).
    var browserConnectorEnabled: Bool { didSet { save(browserConnectorEnabled, Key.browserConnectorEnabled) } }

    /// 划词翻译 in the reader (TRANS-10).
    var selectionTranslationEnabled: Bool { didSet { save(selectionTranslationEnabled, Key.selectionTranslationEnabled) } }
    var selectionTranslationTrigger: SelectionTrigger { didSet { save(selectionTranslationTrigger.rawValue, Key.selectionTranslationTrigger) } }
    /// Service of 划词翻译; empty: the full-text translation's service.
    var selectionTranslationService: String { didSet { save(selectionTranslationService, Key.selectionTranslationService) } }
    var selectionTranslationShortcut: KeyShortcut { didSet { save(selectionTranslationShortcut.storage, Key.selectionTranslationShortcut) } }
    /// 划词翻译: a rate-limited free service hands over to another free one.
    var selectionTranslationFallback: Bool { didSet { save(selectionTranslationFallback, Key.selectionTranslationFallback) } }
    /// The service 划词翻译 uses now.
    var effectiveSelectionService: String {
        selectionTranslationService.isEmpty ? translationService : TranslationServiceCatalog.resolve(selectionTranslationService).id
    }
    /// 设置 ▸ 通用 ▸ 背景透明度: 0 opaque (the standard look), 1 the desktop shows through the list, inspector and reader.
    var backgroundTranslucency: Double { didSet { save(backgroundTranslucency, Key.backgroundTranslucency) } }
    /// Papers of one service translated at the same time (设置 ▸ 翻译 ▸ 同一服务); the rest wait their turn.
    var translationParallelJobs: Int { didSet { save(translationParallelJobs, Key.translationParallelJobs) } }
    /// Papers translated at the same time across all services (设置 ▸ 翻译 ▸ 总数).
    var translationParallelTotal: Int { didSet { save(translationParallelTotal, Key.translationParallelTotal) } }
    /// New PDFs that have no translation yet are translated as they are added (设置 ▸ 翻译 ▸ 自动翻译新论文).
    var autoTranslateImports: Bool { didSet { save(autoTranslateImports, Key.autoTranslateImports) } }
    var translationCompletionNotifications: Bool { didSet { save(translationCompletionNotifications, Key.translationCompletionNotifications) } }
    /// 设置 ▸ 检索 ▸ 期刊指标: look up the ranks of new and changed items' journals by itself (META-30).
    var journalMetricsAutoFetch: Bool { didSet { save(journalMetricsAutoFetch, Key.journalMetricsAutoFetch) } }
    /// 设置 ▸ 通用 ▸ 列表: the green "已翻译" badge after the title of papers that have a translation.
    /// 在列表中显示阅读进度环, and the reader's offer to mark a paper read at its end.
    /// The right panel floats over the content instead of taking room beside it.
    var inspectorFloating: Bool { didSet { save(inspectorFloating, Key.inspectorFloating) } }
    var showReadingRings: Bool { didSet { save(showReadingRings, Key.showReadingRings) } }
    var offerMarkAsRead: Bool { didSet { save(offerMarkAsRead, Key.offerMarkAsRead) } }
    var showTranslatedBadge: Bool { didSet { save(showTranslatedBadge, Key.showTranslatedBadge) } }
    /// Markdown 文档的格式工具栏 (标题、粗体、列表…) above a document in a tab of its own.
    var markdownToolbar: Bool { didSet { save(markdownToolbar, Key.markdownToolbar) } }
    /// The reader's right pane: "notes" or "chat" (CHAT-01).
    var readerRightTab: String { didSet { save(readerRightTab, Key.readerRightTab) } }
    /// Reading chat (CHAT-14): the agent new chats use ("" = the last one used, else the first installed).
    var chatAgent: String { didSet { save(chatAgent, Key.chatAgent) } }
    /// Model and thinking level last chosen, by agent.
    var chatModels: [String: String] { didSet { save(chatModels, Key.chatModels) } }
    var chatEfforts: [String: String] { didSet { save(chatEfforts, Key.chatEfforts) } }
    /// "readOnly" or "followAgent".
    var chatAccess: String { didSet { save(chatAccess, Key.chatAccess) } }
    /// "" (the user's language), "zh-Hans", "en".
    var chatLanguage: String { didSet { save(chatLanguage, Key.chatLanguage) } }
    /// 设置 ▸ 智能体 ▸ 记忆与规则: agents may change them (folio-cli reads the same key, AgentMemory.allowsUpdatesKey).
    var agentMemoryUpdates: Bool { didSet { save(agentMemoryUpdates, Key.agentMemoryUpdates) } }
    /// Agents the reading chat does not offer (设置 ▸ AI ▸ 阅读对话), comma-separated; empty: all it finds.
    var chatHiddenAgents: String { didSet { save(chatHiddenAgents, Key.chatHiddenAgents) } }
    var chatSkillsFolder: String { didSet { save(chatSkillsFolder, Key.chatSkillsFolder) } }
    /// The reading chat's skills that are off (Folio's and the user's own), by id, comma-separated.
    var chatDisabledSkills: String { didSet { save(chatDisabledSkills, Key.chatDisabledSkills) } }
    var disabledChatSkills: Set<String> { Set(chatDisabledSkills.split(separator: ",").map(String.init)) }
    /// 设置 ▸ Markdown.
    var markdown: MarkdownPreferences {
        didSet {
            guard markdown != oldValue else { return }
            for (key, value) in markdown.changes(from: oldValue) { save(value, key) }
            MarkdownPreferences.current = markdown
            NotificationCenter.default.post(name: .folioMarkdownPreferencesDidChange, object: nil)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.openWith: OpenWith.folio.rawValue,
            Key.includeSubgroupItems: true,
            Key.autoRenameFiles: true,
            Key.autoPurgeTrash: true,
            Key.libraryPath: FileManager.default.homeDirectoryForCurrentUser.appending(path: "Folio").path,
            Key.readerZoom: ReaderZoom.fitWidth.rawValue,
            Key.readerLayout: ReaderLayout.single.rawValue,
            Key.reopenReaderTabs: true,
            Key.inkLineWidth: 2.0,
            Key.rectangleLineWidth: 2.0,
            Key.textBoxFontSize: 13.0,
            Key.returnToSelectAfterPlacing: true,
            Key.rememberReadingPosition: true,
            Key.showAnnotationTooltips: true,
            Key.useZoteroRecognizer: true,
            Key.markReadingOnOpen: true,
            Key.readerPageShadows: true,
            Key.annotationAuthor: NSFullUserName(),
            Key.autoRetrieveOnImport: true,
            Key.aiAllowWrites: true,
            Key.agentMemoryUpdates: true,
            Key.browserConnectorEnabled: true,
            Key.selectionTranslationEnabled: true,
            Key.selectionTranslationTrigger: SelectionTrigger.button.rawValue,
            Key.backgroundTranslucency: 0.0,
            Key.translationParallelJobs: 2,
            Key.translationParallelTotal: 6,
            Key.autoTranslateImports: false,
            Key.translationCompletionNotifications: false,
            Key.selectionTranslationFallback: true,
            Key.journalMetricsAutoFetch: true,
            Key.showTranslatedBadge: true,
            Key.inspectorFloating: false,
            Key.showReadingRings: true,
            Key.offerMarkAsRead: true,
            Key.markdownToolbar: true,
            Key.readerRightTab: "notes",
            Key.chatAccess: "full",
        ])
        openWith = OpenWith(rawValue: defaults.string(forKey: Key.openWith) ?? "") ?? .folio
        openWithAppPath = defaults.string(forKey: Key.openWithAppPath) ?? ""
        includeSubgroupItems = defaults.bool(forKey: Key.includeSubgroupItems)
        autoRenameFiles = defaults.bool(forKey: Key.autoRenameFiles)
        autoPurgeTrash = defaults.bool(forKey: Key.autoPurgeTrash)
        crossrefMailto = defaults.string(forKey: Key.crossrefMailto) ?? ""
        openAlexAPIKey = defaults.string(forKey: Key.openAlexAPIKey) ?? ""
        readerZoom = ReaderZoom(rawValue: defaults.string(forKey: Key.readerZoom) ?? "") ?? .fitWidth
        readerLayout = ReaderLayout(rawValue: defaults.string(forKey: Key.readerLayout) ?? "") ?? .single
        markupBarPlacement = MarkupBarPlacement(rawValue: defaults.string(forKey: Key.markupBarPlacement) ?? "") ?? .top
        markupBarAutoHide = defaults.bool(forKey: Key.markupBarAutoHide)
        let hideDelay = defaults.double(forKey: Key.markupBarHideDelay)
        markupBarHideDelay = hideDelay > 0 ? min(max(hideDelay, 1), 120) : 8
        markupBarTransparency = defaults.object(forKey: Key.markupBarTransparency) == nil ? 0.4 : min(max(defaults.double(forKey: Key.markupBarTransparency), 0), 1)
        markupBarSize = MarkupBarSize(rawValue: defaults.string(forKey: Key.markupBarSize) ?? "") ?? .regular
        markupBarHighlight = MarkupBarHighlight(rawValue: defaults.string(forKey: Key.markupBarHighlight) ?? "") ?? .ink
        markupBarHiddenTools = defaults.stringArray(forKey: Key.markupBarHiddenTools) ?? []
        reopenReaderTabs = defaults.bool(forKey: Key.reopenReaderTabs)
        var toolColors = defaults.dictionary(forKey: Key.annotationToolColors) as? [String: String] ?? [:]
        // 设置 ▸ 阅读 ▸ 默认高亮颜色 (before 1.4) becomes the highlighter's colour.
        if toolColors["highlight"] == nil, let old = defaults.string(forKey: Key.highlightColor) { toolColors["highlight"] = old }
        // 删除线 is black by default since 1.3.1; a red one from before (the old default) becomes black once.
        if !defaults.bool(forKey: "annotationStrikeOutBlack") {
            if toolColors["strikeOut"] == "red" {
                toolColors["strikeOut"] = nil
                defaults.set(toolColors, forKey: Key.annotationToolColors)
            }
            defaults.set(true, forKey: "annotationStrikeOutBlack")
        }
        annotationToolColors = toolColors
        annotationCustomColors = defaults.stringArray(forKey: Key.annotationCustomColors) ?? []
        inkLineWidth = defaults.double(forKey: Key.inkLineWidth)
        rectangleLineWidth = defaults.double(forKey: Key.rectangleLineWidth)
        textBoxFontSize = defaults.double(forKey: Key.textBoxFontSize)
        returnToSelectAfterPlacing = defaults.bool(forKey: Key.returnToSelectAfterPlacing)
        rememberReadingPosition = defaults.bool(forKey: Key.rememberReadingPosition)
        showAnnotationTooltips = defaults.bool(forKey: Key.showAnnotationTooltips)
        readerEraserSize = defaults.string(forKey: Key.readerEraserSize) ?? "medium"
        useZoteroRecognizer = defaults.bool(forKey: Key.useZoteroRecognizer)
        // Services of the old pdf2zh_next engine that are gone map to their replacement.
        translationService = TranslationServiceCatalog.resolve(defaults.string(forKey: Key.translationService) ?? TranslationServiceCatalog.defaultServiceID).id
        translationFields = defaults.dictionary(forKey: Key.translationFields) as? [String: [String: String]] ?? [:]
        var savedOptions = defaults.data(forKey: Key.translationOptions)
            .flatMap { try? JSONDecoder().decode(TranslationOptions.self, from: $0) } ?? TranslationOptions()
        // Pages are chosen for each run in the 翻译全文 sheet; versions up to 1.4 kept them here, for every later paper.
        savedOptions.pages = nil
        translationOptions = savedOptions
        translationProfiles = defaults.data(forKey: Key.translationProfiles)
            .flatMap { try? JSONDecoder().decode([TranslationProfile].self, from: $0) } ?? []
        selectedTranslationProfiles = defaults.dictionary(forKey: Key.selectedTranslationProfiles) as? [String: String] ?? [:]
        markReadingOnOpen = defaults.bool(forKey: Key.markReadingOnOpen)
        readerPageShadows = defaults.bool(forKey: Key.readerPageShadows)
        annotationAuthor = defaults.string(forKey: Key.annotationAuthor) ?? NSFullUserName()
        autoRetrieveOnImport = defaults.bool(forKey: Key.autoRetrieveOnImport)
        aiAllowWrites = defaults.bool(forKey: Key.aiAllowWrites)
        browserConnectorEnabled = defaults.bool(forKey: Key.browserConnectorEnabled)
        selectionTranslationEnabled = defaults.bool(forKey: Key.selectionTranslationEnabled)
        selectionTranslationTrigger = SelectionTrigger(rawValue: defaults.string(forKey: Key.selectionTranslationTrigger) ?? "") ?? .button
        selectionTranslationService = defaults.string(forKey: Key.selectionTranslationService) ?? ""
        selectionTranslationShortcut = KeyShortcut(storage: defaults.dictionary(forKey: Key.selectionTranslationShortcut)) ?? .defaultSelectionTranslation
        selectionTranslationFallback = defaults.bool(forKey: Key.selectionTranslationFallback)
        translationParallelJobs = defaults.integer(forKey: Key.translationParallelJobs)
        translationParallelTotal = defaults.integer(forKey: Key.translationParallelTotal)
        autoTranslateImports = defaults.bool(forKey: Key.autoTranslateImports)
        translationCompletionNotifications = defaults.bool(forKey: Key.translationCompletionNotifications)
        journalMetricsAutoFetch = defaults.bool(forKey: Key.journalMetricsAutoFetch)
        inspectorFloating = defaults.bool(forKey: Key.inspectorFloating)
        showReadingRings = defaults.bool(forKey: Key.showReadingRings)
        offerMarkAsRead = defaults.bool(forKey: Key.offerMarkAsRead)
        showTranslatedBadge = defaults.bool(forKey: Key.showTranslatedBadge)
        markdownToolbar = defaults.bool(forKey: Key.markdownToolbar)
        readerRightTab = defaults.string(forKey: Key.readerRightTab) ?? "notes"
        chatAgent = defaults.string(forKey: Key.chatAgent) ?? ""
        chatModels = defaults.dictionary(forKey: Key.chatModels) as? [String: String] ?? [:]
        chatEfforts = defaults.dictionary(forKey: Key.chatEfforts) as? [String: String] ?? [:]
        chatAccess = defaults.string(forKey: Key.chatAccess) ?? "full"
        chatLanguage = defaults.string(forKey: Key.chatLanguage) ?? ""
        agentMemoryUpdates = defaults.bool(forKey: Key.agentMemoryUpdates)
        chatHiddenAgents = defaults.string(forKey: Key.chatHiddenAgents) ?? ""
        chatSkillsFolder = defaults.string(forKey: Key.chatSkillsFolder) ?? ""
        chatDisabledSkills = defaults.string(forKey: Key.chatDisabledSkills) ?? ""
        let markdownPreferences = MarkdownPreferences(defaults)
        markdown = markdownPreferences
        MarkdownPreferences.current = markdownPreferences
        backgroundTranslucency = min(1, max(0, defaults.double(forKey: Key.backgroundTranslucency)))
        appearance = Appearance(rawValue: defaults.string(forKey: Key.appearance) ?? "") ?? .system
        // A `-FolioLibraryPath <dir>` launch argument (UI tests) overrides the stored location.
        libraryPath = defaults.volatileDomain(forName: UserDefaults.argumentDomain)["FolioLibraryPath"] as? String
            ?? defaults.string(forKey: Key.libraryPath)!
    }

    var libraryURL: URL { URL(filePath: (libraryPath as NSString).expandingTildeInPath, directoryHint: .isDirectory) }
}
