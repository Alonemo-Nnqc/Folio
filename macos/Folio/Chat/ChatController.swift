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

/// The chat itself (CHAT-21): one for the whole app. The library window and every reader show this one, live, with the same
/// transcript, draft and selections waiting to be sent.
@MainActor @Observable
final class ChatDesk {
    fileprivate(set) var session: ChatSession?
    var draft = ""
    /// Reader selections to send with the next message ("问智能体").
    var quotes: [ChatContextItem] = []
    /// Every chat, latest first.
    fileprivate(set) var history: [ChatConversationSummary] = []
    /// Figures cut out of the papers for figure tours (CHAT-20), by the transcript's id.
    var figures: [String: JSONValue] = [:]
    /// Being cut out: each window's transcript asks for its figures.
    @ObservationIgnored fileprivate var cutting: Set<String> = []
    /// An answer whose 插入笔记 went nowhere: the transcript shows its button as before.
    fileprivate(set) var notInserted: (serial: Int, messageId: String)?
    /// Model lists read from each agent's own configuration (as for translation), before its session reports one.
    fileprivate(set) var staticModels: [LocalAgent: [String]] = [:]
    /// Agents whose model list is being read (some take seconds: they ask their service).
    fileprivate(set) var loadingModels: Set<LocalAgent> = []
}

/// One window's view of the chat: the reader's (CHAT-01, CHAT-05, CHAT-06) or the library's (CHAT-17). What is said and
/// written is the desk's; here is only what belongs to the window — the paper it offers, where its citations and notes go,
/// its popovers and its focus.
@MainActor @Observable
final class ChatController {
    let model: AppModel
    @ObservationIgnored private let desk: ChatDesk
    /// The paper the reader shows; nil in the library window.
    private(set) var itemId: String?
    var inLibrary: Bool { itemId == nil }
    var session: ChatSession? { desk.session }
    var draft: String { get { desk.draft } set { desk.draft = newValue } }
    var quotes: [ChatContextItem] { get { desk.quotes } set { desk.quotes = newValue } }
    var history: [ChatConversationSummary] { desk.history }
    var figures: [String: JSONValue] { get { desk.figures } set { desk.figures = newValue } }
    var notInserted: (serial: Int, messageId: String)? { desk.notInserted }
    var staticModels: [LocalAgent: [String]] { desk.staticModels }
    var loadingModels: Set<LocalAgent> { desk.loadingModels }
    /// Bumped to focus the composer.
    var focusRequest = 0
    /// Counts what the user asked for here and now: the transcript goes to its end for it (a message that waited its
    /// turn leaves them where they read).
    private(set) var asked = 0

    @ObservationIgnored var onCite: (ChatCitationTarget) -> Void = { _ in }
    /// A library drag is over the panel (CHAT-18).
    var dropTargeted = false
    @ObservationIgnored lazy var drop = ChatDrop(controller: self)
    /// Puts an answer into a note; false when it went nowhere (the user closed the menu asking where).
    @ObservationIgnored var onInsertNote: (String) -> Bool = { _ in true }

    init(model: AppModel, itemId: String?) {
        self.model = model
        self.itemId = itemId
        desk = model.chats.desk
    }

    var hub: ChatHub { model.chats }
    var agents: [LocalAgent] { hub.offered ?? [] }

    /// The panel appeared: the chat as it is, or a new one when there is none yet. Earlier ones are in 历史.
    func prepare() {
        if hub.installed == nil { hub.refreshAgents() }
        guard session == nil else { return }
        reloadHistory()
        newChat()
    }

    /// The reader moved to another paper (its file changed): that one is offered now.
    func paperChanged(to itemId: String) { self.itemId = itemId }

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
        desk.history = (try? model.library.chatConversations()) ?? []
    }

    func paperItem(_ id: String?) -> ChatContextItem? {
        guard let id, let item = model.snapshot.items[id], !item.isTrashed else { return nil }
        return ChatContextItem(kind: .item, ref: id, label: item.title)
    }

    // MARK: Chats

    /// Starts with no paper, wherever it is opened: the one being read is offered (`suggestion`), never added by itself.
    func newChat() {
        let waiting = takeWaiting()
        hub.release(session, by: desk)
        guard let agent = hub.defaultAgent() ?? (hub.installed == nil ? LocalAgent(rawValue: model.settings.chatAgent) ?? .claude : nil) else {
            desk.session = nil
            return
        }
        let session = ChatSession(library: model.library, environment: hub.environment(), agent: agent,
                                  model: model.settings.chatModels[agent.rawValue], effort: model.settings.chatEfforts[agent.rawValue],
                                  context: [])
        hub.track(session)
        hub.hold(session, by: desk)
        desk.session = session
        quotes = waiting
        focusRequest += 1
        connectAhead()
    }

    /// Another chat, in every window: as it is when it is still answering, else from its record.
    func open(_ conversation: ChatConversationRecord) {
        guard conversation.id != session?.conversation.id else { return }
        let live = hub.live(conversation.id)
        guard let session = live ?? (try? ChatSession(library: model.library, environment: hub.environment(), conversation: conversation)) else { return }
        let waiting = takeWaiting()
        hub.release(self.session, by: desk)
        if live == nil { hub.track(session) }
        hub.hold(session, by: desk)
        desk.session = session
        quotes = waiting
        connectAhead()
    }

    /// Messages that still wait in a chat being left, with no answer under way to send them after: back into the message
    /// box, their selections with them.
    private func takeWaiting() -> [ChatContextItem] {
        guard let session, !session.isRunning else { return [] }
        let waiting = session.queue.filter { $0.display == nil }
        for request in waiting where !request.text.isEmpty { draft = ChatDraft.adding(request.text, to: draft) }
        return waiting.flatMap(\.quotes)
    }

    func delete(_ conversation: ChatConversationRecord) {
        let live = hub.live(conversation.id)
        // Answering (here, elsewhere or in the background): it stops, and nothing more of it is written.
        if let live { Task { await live.discard() } }
        try? model.library.deleteChatConversation(conversation.id)
        try? FileManager.default.removeItem(at: hub.chatsFolder.appending(path: conversation.id))
        reloadHistory()
        if session?.conversation.id == conversation.id { newChat() }
    }

    func rename(_ conversation: ChatConversationRecord, to title: String) {
        // One still answering in the background too: it would save its old title over the new one.
        if let live = hub.live(conversation.id) { live.rename(title) } else { try? model.library.renameChatConversation(conversation.id, to: title) }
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

    func loadModels(for agent: LocalAgent) {
        guard staticModels[agent] == nil else { return }
        desk.staticModels[agent] = []
        desk.loadingModels.insert(agent)
        Task {
            let executable = await Task.detached { agent.locate() }.value
            var models = await AgentModels.models(for: agent, executable: executable)
            // Agents that ask their service for the list sometimes answer nothing at first.
            if models.isEmpty, executable != nil {
                try? await Task.sleep(for: .seconds(2))
                models = await AgentModels.models(for: agent, executable: executable)
            }
            desk.staticModels[agent] = models
            desk.loadingModels.remove(agent)
        }
    }

    // MARK: Sending

    /// (While an answer is being written, what is sent waits for it: ChatSession.queue.)
    func send() {
        guard let session else { return }
        let text = draft
        let quotes = self.quotes
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !quotes.isEmpty else { return }
        draft = ""
        self.quotes = []
        follow(session)
        Task {
            await session.send(text.isEmpty ? String(localized: "请解释这段内容。") : text, quotes: quotes)
            reloadHistory()
        }
    }

    private func follow(_ session: ChatSession) {
        if !session.isRunning { asked += 1 }
    }

    func run(_ skill: ReadingSkills.Skill) {
        guard let session else { return }
        follow(session)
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

    /// A message that waits, at once: the answer being written stops for it.
    func sendNow(_ id: String) {
        guard let session else { return }
        asked += 1
        Task { await session.sendNow(id) }
    }

    /// A message that waits, back into the message box to be changed.
    func editQueued(_ id: String) {
        guard let request = session?.unqueue(id) else { return }
        draft = ChatDraft.adding(request.text, to: draft)
        quotes += request.quotes
        focusRequest += 1
    }

    /// "解释": the selection goes at once (after the answer being written) with a request to explain it, alone — what the
    /// user was typing and the selections waiting with it stay where they are.
    func explain(_ text: String, page: Int) {
        ask(about: text, page: page)
        guard let session, let quote = quotes.popLast() else { return }
        follow(session)
        Task {
            await session.send(String(localized: "请解释这段内容：它在说什么，为什么重要，与上下文有什么关系。"), quotes: [quote])
            reloadHistory()
        }
    }

    func focusComposer() { focusRequest += 1 }

    /// What this window offers to add, never added on its own: the paper being read; in the library the selected papers, else
    /// the group or tag shown (CHAT-17). Nil when there is nothing new to add.
    var suggestion: (label: String, symbol: String, items: [ChatContextItem])? {
        guard let session else { return nil }
        let present = Set(session.context.map(\.id))
        if !inLibrary {
            guard let paper = paperItem(itemId), !present.contains(paper.id) else { return nil }
            return (paper.label, "doc.text", [paper])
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
        guard let id = request["id"]?.stringValue, figures[id] == nil, !desk.cutting.contains(id), let page = request["page"]?.intValue else { return }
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
        desk.cutting.insert(id)
        Task {
            var result = await Task.detached(priority: .userInitiated) { ChatFigure.cut(pdf: url, page: page, figure: figure, anchors: anchors) }.value
            // Boxes the user adjusted on the canvas before, kept with the chat.
            if let manual = figureEdits()[id], case .object(var object) = result {
                object["manual"] = manual
                result = .object(object)
            }
            figures[id] = result
            desk.cutting.remove(id)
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
            // (The button of a block of code says so itself.)
            if outgoing["code"]?.boolValue != true { model.toasts.show(String(localized: "已拷贝"), systemImage: "doc.on.doc") }
        case "insertNote":
            guard let text = outgoing["text"]?.stringValue, !text.isEmpty else { return }
            if !onInsertNote(text), let id = outgoing["messageId"]?.stringValue {
                desk.notInserted = ((notInserted?.serial ?? 0) + 1, id)
            }
        case "askAbout":
            guard let text = outgoing["text"]?.stringValue else { return }
            // After what is already written there.
            draft = ChatDraft.adding(String(localized: "关于「\(text)」："), to: draft)
            focusRequest += 1
        case "openLink":
            guard let url = outgoing["url"]?.stringValue.flatMap(URL.init(string:)) else { return }
            switch url.scheme?.lowercased() {
            // A paper, as Folio's tools link it.
            case "folio": AppDelegate.shared.open(folioLink: url.absoluteString)
            case "http", "https", "mailto": NSWorkspace.shared.open(url)
            default: break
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

    /// Asks the last question again (after an error, a stop, or an answer without a word).
    func retry() {
        guard let session else { return }
        Task { await session.retry() }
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
        case .rateLimited, .crashed, .empty, .other: "retry"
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
