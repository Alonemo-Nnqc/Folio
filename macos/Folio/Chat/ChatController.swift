import FolioAgent
import AppKit
import FolioChat
import FolioCore
import FolioTranslate
import Observation

/// A page citation the user clicked in an answer.
struct ChatCitationTarget {
    var itemId: String?
    var label: String?
    var page: Int
    var quote: String?
}

/// The chat of one reader window (CHAT-01, CHAT-05, CHAT-06), or of the library window (CHAT-17): which conversation
/// it shows, the draft, and the selections waiting to go with the next message.
@MainActor @Observable
final class ChatController {
    let model: AppModel
    /// The paper the reader shows; nil in the library window, whose chat belongs to no paper.
    private(set) var itemId: String?
    var inLibrary: Bool { itemId == nil }
    private(set) var session: ChatSession?
    var draft = ""
    /// Reader selections to send with the next message ("问智能体").
    var quotes: [ChatContextItem] = []
    /// Bumped to focus the composer.
    var focusRequest = 0
    /// Chats about this paper, latest first, for 历史.
    private(set) var history: [ChatConversationSummary] = []

    @ObservationIgnored var onCite: (ChatCitationTarget) -> Void = { _ in }
    /// Figures cut out of the papers for figure tours (CHAT-20), by the transcript's id.
    var figures: [String: JSONValue] = [:]
    @ObservationIgnored private var cutting: Set<String> = []
    /// A library drag is over the panel (CHAT-18).
    var dropTargeted = false
    @ObservationIgnored lazy var drop = ChatDrop(controller: self)
    /// Puts an answer into a note; false when it went nowhere (the user closed the menu asking where).
    @ObservationIgnored var onInsertNote: (String) -> Bool = { _ in true }
    /// An answer whose 插入笔记 went nowhere: the transcript shows its button as before.
    private(set) var notInserted: (serial: Int, messageId: String)?

    init(model: AppModel, itemId: String?) {
        self.model = model
        self.itemId = itemId
        // A chat deleted in another window, while this one shows it: this one starts a new chat.
        deletion = NotificationCenter.default.addObserver(forName: Self.deleted, object: nil, queue: .main) { [weak self] note in
            let id = note.userInfo?["id"] as? String
            MainActor.assumeIsolated {
                guard let self, let id, self.session?.conversation.id == id else { return }
                self.reloadHistory()
                self.newChat()
            }
        }
    }

    static let deleted = Notification.Name("FolioChatDeleted")
    @ObservationIgnored private var deletion: NSObjectProtocol?

    isolated deinit {
        if let deletion { NotificationCenter.default.removeObserver(deletion) }
    }

    var hub: ChatHub { model.chats }
    var agents: [LocalAgent] { hub.offered ?? [] }

    /// The panel appeared: the latest chat about this paper, else a new one. The library starts a new chat; the
    /// earlier ones are in 历史.
    func prepare() {
        if hub.installed == nil { hub.refreshAgents() }
        guard session == nil else { return }
        reloadHistory()
        if !inLibrary, let latest = history.first { open(latest.conversation) } else { newChat() }
    }

    /// The reader moved to another paper (its file changed): an unsent chat follows it.
    func paperChanged(to itemId: String) {
        guard itemId != self.itemId else { return }
        self.itemId = itemId
        reloadHistory()
        if let session, !session.isStarted {
            if model.settings.chatAttachPaper, let paper = paperItem(itemId) { session.replaceDefaultPaper(with: paper) }
        } else if let latest = history.first {
            open(latest.conversation)
        } else {
            newChat()
        }
    }

    /// 添加论文: the library-style picker is open.
    var addingPaper = false
    /// The agent ▸ model ▸ level picker is open.
    var showsPicker = false
    /// The history popover is open.
    var showsHistory = false

    /// The 对话 tab is showing: the chat's agent starts ahead of the first message, so the pickers list its own models.
    var isVisible = false {
        didSet { if isVisible, !oldValue { connectAhead() } }
    }

    func connectAhead() {
        guard isVisible, let session else { return }
        Task { await session.connect() }
    }

    func reloadHistory() {
        history = (try? itemId.map { try model.library.chatConversations(aboutItem: $0) } ?? model.library.chatConversations()) ?? []
    }

    func paperItem(_ id: String?) -> ChatContextItem? {
        guard let id, let item = model.snapshot.items[id], !item.isTrashed else { return nil }
        return ChatContextItem(kind: .item, ref: id, label: item.title)
    }

    // MARK: Chats

    func newChat() {
        hub.release(session, by: self)
        guard let agent = hub.defaultAgent() ?? (hub.installed == nil ? LocalAgent(rawValue: model.settings.chatAgent) ?? .claude : nil) else {
            session = nil
            return
        }
        let context = model.settings.chatAttachPaper && !inLibrary ? [paperItem(itemId)].compactMap { $0 } : []
        let session = ChatSession(library: model.library, environment: hub.environment(), agent: agent,
                                  model: model.settings.chatModels[agent.rawValue], effort: model.settings.chatEfforts[agent.rawValue],
                                  context: context)
        hub.track(session)
        hub.hold(session, by: self)
        self.session = session
        quotes = []
        focusRequest += 1
        connectAhead()
    }

    /// The chat as it is in the library or another reader when it is open there (the same answer appears in both),
    /// else from its record.
    func open(_ conversation: ChatConversationRecord) {
        guard conversation.id != session?.conversation.id else { return }
        let live = hub.live(conversation.id)
        guard let session = live ?? (try? ChatSession(library: model.library, environment: hub.environment(), conversation: conversation)) else { return }
        hub.release(self.session, by: self)
        if live == nil { hub.track(session) }
        hub.hold(session, by: self)
        self.session = session
        quotes = []
        connectAhead()
    }

    /// The panel is going away (its reader closed): its chat ends unless another panel shows it.
    func leave() {
        hub.release(session, by: self)
        session = nil
    }

    func delete(_ conversation: ChatConversationRecord) {
        let live = hub.live(conversation.id)
        // Answering (here, elsewhere or in the background): it stops, and nothing more of it is written.
        if let live { Task { await live.discard() } }
        try? model.library.deleteChatConversation(conversation.id)
        try? FileManager.default.removeItem(at: hub.chatsFolder.appending(path: conversation.id))
        reloadHistory()
        if session?.conversation.id == conversation.id { newChat() }
        // Shown in another window too: that one lets it go as well, and its agent ends.
        if live != nil { NotificationCenter.default.post(name: Self.deleted, object: nil, userInfo: ["id": conversation.id]) }
    }

    func rename(_ conversation: ChatConversationRecord, to title: String) {
        if session?.conversation.id == conversation.id { session?.rename(title) } else { try? model.library.renameChatConversation(conversation.id, to: title) }
        reloadHistory()
    }

    // MARK: Agent, model, level

    func choose(agent: LocalAgent) {
        guard let session, agent != session.nextAgent else { return }
        model.settings.chatAgent = agent.rawValue
        Task {
            await session.switchAgent(agent, model: model.settings.chatModels[agent.rawValue], effort: model.settings.chatEfforts[agent.rawValue])
            connectAhead()
        }
    }

    func choose(_ category: ChatConfigOption.Category, value: String) {
        guard let session else { return }
        let agent = session.agent.rawValue
        switch category {
        case .model: model.settings.chatModels[agent] = value
        case .effort: model.settings.chatEfforts[agent] = value
        default: break
        }
        Task { await session.choose(category, value: value) }
    }

    /// The picker's three steps at once (agent ▸ model ▸ level). Another agent at any time (CHAT-16): it is told what
    /// was said before it joined; chosen while an answer is being written, it takes over when that answer ends. The
    /// choices are remembered for that agent.
    func select(agent: LocalAgent, model chosenModel: String?, effort: String?) {
        guard let session else { return }
        let key = agent.rawValue
        if let chosenModel { model.settings.chatModels[key] = chosenModel }
        if let effort { model.settings.chatEfforts[key] = effort }
        if agent != session.agent || session.pendingSwitch != nil {
            model.settings.chatAgent = key
            Task {
                await session.switchAgent(agent, model: chosenModel ?? model.settings.chatModels[key], effort: effort ?? model.settings.chatEfforts[key])
                if !session.isRunning { connectAhead() }
            }
            // Back to the agent that is answering: the waiting choice is gone, its model and level apply as usual.
            if agent != session.agent { return }
        }
        Task {
            if let chosenModel, chosenModel != session.conversation.model { await session.choose(.model, value: chosenModel) }
            if let effort, effort != session.conversation.effort { await session.choose(.effort, value: effort) }
        }
    }

    /// An agent's models, each with the thinking levels the agent states for it: what the chat's session reported, else
    /// what a probe of the agent reported (ChatProbe), else the list Folio read from its configuration.
    func models(of agent: LocalAgent) -> [ChatConfigOption.Choice] {
        if let session, agent == session.agent,
           let reported = session.options.first(where: { $0.category == .model }), !reported.choices.isEmpty { return reported.choices }
        if let probed = hub.probed[agent]?.first(where: { $0.category == .model }), !probed.choices.isEmpty { return probed.choices }
        if agent == .deepseek { return ChatCatalog.deepseekModels.map { .init(value: $0.model, levels: $0.levels) } }
        return (staticModels[agent] ?? []).map { .init(value: $0) }
    }

    /// The thinking levels of `model` (nil: the agent's default model), as official as Folio can know them: what the
    /// agent states for that model, else the level option its session reported, else the agent's own list.
    func efforts(of agent: LocalAgent, model chosen: String?) -> [ChatConfigOption.Choice] {
        if LocalAgent.effort(inModelName: chosen) != nil { return [] }
        // The agent's default model is a model too: its own levels, not the agent's whole list.
        let model = chosen ?? defaultModel(of: agent)
        if let model, let levels = models(of: agent).first(where: { $0.value == model || $0.value.hasSuffix("/" + model) })?.levels {
            return levels.map { .init(value: $0) }
        }
        if let session, agent == session.agent, model == nil || model == session.conversation.model,
           let reported = session.options.first(where: { $0.category == .effort }), !reported.choices.isEmpty { return reported.choices }
        if agent == .codex, let listed = AgentModels.codexLevels(model: model) { return listed.levels.map { .init(value: $0) } }
        if agent == .deepseek { return (ChatCatalog.deepseekModels.first { $0.model == model }?.levels ?? []).map { .init(value: $0) } }
        return agent.effortLevels.map { .init(value: $0) }
    }

    /// The model an agent uses when the chat leaves it to the agent: what its session or a probe reported as current.
    func defaultModel(of agent: LocalAgent) -> String? {
        if let session, agent == session.agent, let current = session.options.first(where: { $0.category == .model })?.current { return current }
        if let current = hub.probed[agent]?.first(where: { $0.category == .model })?.current { return current }
        if agent == .deepseek { return ChatCatalog.deepseekModels.first?.model }
        return nil
    }

    /// Every agent's model list, read once in the background, for the picker's submenus.
    func loadAllModels() {
        for agent in agents { loadModels(for: agent) }
        hub.probe(agents.filter { $0 != session?.agent })
    }

    /// The model choices: what the agent reported, else what Folio knows of it.
    func choices(_ category: ChatConfigOption.Category) -> ChatConfigOption? {
        guard let session else { return nil }
        if let reported = session.options.first(where: { $0.category == category }), !reported.choices.isEmpty { return reported }
        switch category {
        case .effort:
            let levels = efforts(of: session.agent, model: session.conversation.model)
            guard !levels.isEmpty else { return nil }
            // Nothing chosen: the agent's own default, which only the agent knows (it says so once it runs). Not
            // translation's default level, which the chat never sends.
            return ChatConfigOption(id: "folio.effort", name: "Effort", category: .effort,
                                    current: session.conversation.effort, choices: levels)
        case .model:
            let known = staticModels[session.agent] ?? []
            guard !known.isEmpty else { return nil }
            return ChatConfigOption(id: "folio.model", name: "Model", category: .model, current: session.conversation.model, choices: known.map { .init(value: $0) })
        default:
            return nil
        }
    }

    /// Model lists read from each agent's own configuration (as for translation), before its session reports one.
    private(set) var staticModels: [LocalAgent: [String]] = [:]
    /// Agents whose model list is being read (some take seconds: they ask their service).
    private(set) var loadingModels: Set<LocalAgent> = []

    func loadModels(for agent: LocalAgent) {
        guard staticModels[agent] == nil else { return }
        staticModels[agent] = []
        loadingModels.insert(agent)
        Task {
            let executable = await Task.detached { agent.locate() }.value
            var models = await AgentModels.models(for: agent, executable: executable)
            // Agents that ask their service for the list sometimes answer nothing at first.
            if models.isEmpty, executable != nil {
                try? await Task.sleep(for: .seconds(2))
                models = await AgentModels.models(for: agent, executable: executable)
            }
            staticModels[agent] = models
            loadingModels.remove(agent)
        }
    }

    // MARK: Sending

    func send() {
        guard let session, !session.isRunning else { return }
        let text = draft
        let quotes = self.quotes
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !quotes.isEmpty else { return }
        draft = ""
        self.quotes = []
        Task {
            await session.send(text.isEmpty ? String(localized: "请解释这段内容。") : text, quotes: quotes)
            reloadHistory()
        }
    }

    func run(_ skill: ReadingSkills.Skill) {
        guard let session, !session.isRunning else { return }
        Task {
            await session.run(skill)
            reloadHistory()
        }
    }

    /// "问智能体": the selection waits in the composer for the user's question.
    func ask(about text: String, page: Int) {
        let label = itemId.flatMap { model.snapshot.items[$0]?.title } ?? ""
        quotes.append(ChatContextItem(kind: .selection, ref: text, label: label, page: page, itemId: itemId))
        focusRequest += 1
    }

    /// "解释": the selection goes at once with a request to explain it.
    func explain(_ text: String, page: Int) {
        ask(about: text, page: page)
        // While an answer is being written it waits in the composer with the others; else it goes now, alone — what
        // the user was typing and the selections waiting with it stay where they are.
        guard let session, !session.isRunning, let quote = quotes.popLast() else { return }
        Task {
            await session.send(String(localized: "请解释这段内容：它在说什么，为什么重要，与上下文有什么关系。"), quotes: [quote])
            reloadHistory()
        }
    }

    func focusComposer() { focusRequest += 1 }

    /// What the library offers to add (CHAT-17), never added on its own: the selected papers, else the group or tag
    /// shown. Nil when there is nothing new to add.
    var suggestion: (label: String, symbol: String, items: [ChatContextItem])? {
        guard let session else { return nil }
        let present = Set(session.context.map(\.id))
        // In the reader: the paper being read, when it is not in the chat (removed by mistake, or a chat about others).
        if !inLibrary {
            guard let paper = paperItem(itemId), !present.contains(paper.id) else { return nil }
            return (String(localized: "本篇论文"), "doc.text", [paper])
        }
        if !model.selectedItemIDs.isEmpty {
            let papers = model.rows.filter(model.selectedItemIDs.contains).compactMap(paperItem).filter { !present.contains($0.id) }
            guard !papers.isEmpty else { return nil }
            let label = papers.count == 1 ? ChatLabels.short(papers[0].label, 28) : String(localized: "已选 \(papers.count) 篇")
            return (label, "doc.text", papers)
        }
        switch model.sidebarSelection {
        case .group(let id):
            guard let group = model.snapshot.groupsById[id] else { return nil }
            let item = ChatContextItem(kind: .group, ref: id, label: group.name)
            return present.contains(item.id) ? nil : (String(localized: "分组：\(group.name)"), "folder", [item])
        case .tag(let id):
            guard let tag = model.snapshot.tagsById[id] else { return nil }
            let item = ChatContextItem(kind: .tag, ref: id, label: tag.name)
            return present.contains(item.id) ? nil : (String(localized: "标签：\(tag.name)"), "tag", [item])
        default:
            return nil
        }
    }

    func add(_ items: [ChatContextItem]) {
        session?.addContext(items)
    }

    func remove(_ item: ChatContextItem) {
        session?.removeContext(item)
    }

    // MARK: Figures adjusted by hand

    /// Where a chat keeps the boxes adjusted on the canvas, by figure: a file in its working folder.
    private var figureEditsFile: URL? { session.map { $0.workspace.folder.appending(path: ".figure-boxes.json") } }

    private func figureEdits() -> [String: JSONValue] {
        guard let file = figureEditsFile, let data = try? Data(contentsOf: file), case .object(let object)? = try? JSONValue.decode(data) else { return [:] }
        return object
    }

    private func saveFigureEdits(_ edits: [String: JSONValue]) {
        guard let file = figureEditsFile else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(JSONValue.object(edits).encoded().utf8).write(to: file, options: .atomic)
    }

    // MARK: Transcript actions

    /// A figure tour's figure (CHAT-20): cut out of the paper's PDF in the background, then shown in the transcript.
    private func cutFigure(_ request: JSONValue) {
        guard let id = request["id"]?.stringValue, figures[id] == nil, !cutting.contains(id), let page = request["page"]?.intValue else { return }
        var itemId = request["itemId"]?.stringValue
        if itemId == nil, let label = request["label"]?.stringValue {
            itemId = session?.papers.first { $0.label.caseInsensitiveCompare(label) == .orderedSame }?.itemId
        }
        guard let itemId = itemId ?? session?.papers.first?.itemId, let file = model.defaultFile(of: itemId), file.isPDF else {
            figures[id] = ["error": .string(String(localized: "这篇论文没有 PDF，取不出图"))]
            return
        }
        let url = model.fileURL(file)
        let figure = request["figure"]?.stringValue
        // Each part's labels (earlier transcripts sent one label per part).
        let anchors: [[String]] = request["anchors"]?.arrayValue?.map { $0.stringValue.map { [$0] } ?? $0.stringList } ?? []
        // Once: the transcript asks again whenever it draws the block before the figure is there.
        cutting.insert(id)
        Task {
            var result = await Task.detached(priority: .userInitiated) { ChatFigure.cut(pdf: url, page: page, figure: figure, anchors: anchors) }.value
            // Boxes the user adjusted on the canvas before, kept with the chat.
            if let manual = figureEdits()[id], case .object(var object) = result {
                object["manual"] = manual
                result = .object(object)
            }
            figures[id] = result
            cutting.remove(id)
        }
    }

    func handle(_ outgoing: JSONValue) {
        switch outgoing["type"]?.stringValue {
        case "cite":
            guard let page = outgoing["page"]?.intValue else { return }
            var itemId = outgoing["itemId"]?.stringValue
            if itemId == nil, let label = outgoing["label"]?.stringValue {
                itemId = session?.papers.first { $0.label.caseInsensitiveCompare(label) == .orderedSame }?.itemId
            }
            onCite(ChatCitationTarget(itemId: itemId ?? session?.papers.first?.itemId, label: outgoing["label"]?.stringValue,
                                      page: page, quote: outgoing["quote"]?.stringValue))
        case "figure":
            cutFigure(outgoing)
        case "figureBoxes":
            // Boxes adjusted by hand on the canvas: kept with the chat, and the transcript's figure follows.
            guard let id = outgoing["id"]?.stringValue, let manual = outgoing["manual"] else { return }
            var edits = figureEdits()
            edits[id] = manual
            saveFigureEdits(edits)
            if case .object(var object)? = figures[id] {
                object["manual"] = manual
                figures[id] = .object(object)
            }
        case "figureCanvas":
            // ⤢: the figure tour on a canvas of its own, in a window over this one.
            if let data = outgoing["data"] { FigureCanvasWindow.show(data, index: outgoing["index"]?.intValue ?? 0, papers: session?.papers ?? []) { [weak self] in self?.handle($0) } }
        case "permission":
            guard let id = outgoing["id"]?.stringValue, let session else { return }
            let answer: ChatPermissionAnswer = switch outgoing["answer"]?.stringValue {
            case "allow_once": .allowOnce
            case "allow_for_chat": .allowForChat
            default: .reject
            }
            Task { await session.answer(permission: id, with: answer) }
        case "copy":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(outgoing["text"]?.stringValue ?? "", forType: .string)
            model.toasts.show(String(localized: "已拷贝"), systemImage: "doc.on.doc")
        case "insertNote":
            guard let text = outgoing["text"]?.stringValue, !text.isEmpty else { return }
            if !onInsertNote(text), let id = outgoing["messageId"]?.stringValue {
                notInserted = ((notInserted?.serial ?? 0) + 1, id)
            }
        case "askAbout":
            guard let text = outgoing["text"]?.stringValue else { return }
            draft = String(localized: "关于「\(text)」：")
            focusRequest += 1
        case "openLink":
            if let url = outgoing["url"]?.stringValue.flatMap(URL.init(string:)), ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                NSWorkspace.shared.open(url)
            }
        case "errorAction":
            switch outgoing["action"]?.stringValue {
            case "login": signIn()
            case "settings": Self.openAISettings()
            case "retry": retry()
            default: break
            }
        default:
            break
        }
    }

    /// Sends the last message again (after an error), with the selections it carried.
    func retry() {
        guard let session, !session.isRunning, let last = session.messages.last(where: { $0.role == .user }) else { return }
        let text = last.blocks.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
        let quotes = last.blocks.compactMap { block -> ChatContextItem? in
            guard case .quote(let ref, let page, let label) = block else { return nil }
            return ChatContextItem(kind: .selection, ref: ref, label: label ?? "", page: page, itemId: itemId)
        }
        Task { await session.send(text, quotes: quotes) }
    }

    func stop() {
        guard let session else { return }
        Task { await session.cancel() }
    }

    // MARK: Terminal

    /// Opens the agent's own interface in Terminal to sign in.
    func signIn() {
        guard let session else { return }
        let agent = session.agent
        guard var command = ChatCatalog.entry(for: agent).loginCommand,
              let executable = agent.locate(customPath: hub.environment().customPaths[agent]) else { return }
        command[0] = executable.path
        Terminal.run(command, in: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// 更多 ▸ 在终端中继续: the same session in the agent's own interface.
    func continueInTerminal() {
        guard let (command, folder) = session?.terminalCommand() else { return }
        Terminal.run(command, in: folder)
    }

    var canContinueInTerminal: Bool { session?.terminalCommand() != nil }

    /// Other agents answered too (CHAT-16): the agent's own session has only its part.
    var terminalNote: String? {
        guard let session, session.agents.contains(where: { $0 != session.agent }) else { return nil }
        return String(localized: "终端里只有 \(AgentLook.name(session.agent)) 参与的部分")
    }

    func revealWorkspace() {
        guard let folder = session?.workspace.folder, FileManager.default.fileExists(atPath: folder.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    static func openAISettings() {
        guard let delegate = NSApp.delegate as? AppDelegate else { return }
        delegate.showSettings(nil)
        delegate.settingsWindow?.select(pane: "ai")
    }

    /// The error button for each kind of failure.
    static func errorAction(_ kind: ChatFailure.Kind) -> String? {
        switch kind {
        case .needsSetup: "login"
        case .notInstalled: "settings"
        case .rateLimited, .crashed, .other: "retry"
        case .outOfCredits, .modelUnavailable, .refused: nil
        }
    }
}

/// Opens a command in Terminal: a `.command` file Terminal runs (no Automation permission needed).
enum Terminal {
    static func run(_ command: [String], in folder: URL) {
        let quoted = command.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        let script = "#!/bin/zsh -l\ncd '\(folder.path.replacingOccurrences(of: "'", with: "'\\''"))' && \(quoted)\n"
        let url = FileManager.default.temporaryDirectory.appending(path: "folio-\(UUID().uuidString.prefix(8)).command")
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        } catch { return }
        let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
        if let terminal {
            NSWorkspace.shared.open([url], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }
}
