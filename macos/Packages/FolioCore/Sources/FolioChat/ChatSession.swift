import Foundation
import Observation
import FolioAgent
import FolioCore
import FolioTranslate

/// What the app provides to every chat.
public struct ChatEnvironment: Sendable {
    /// Where chats' working folders go (…/Application Support/Folio/Chats).
    public var chatsFolder: URL
    /// folio-cli, for Folio's MCP tools in the chat; nil leaves them out.
    public var folioCLI: URL?
    /// Extra environment for folio-cli (the reader channel's port and token).
    public var toolEnvironment: [String: String]
    public var access: ChatAccess
    /// "zh-Hans", "en", or "" for the user's own language.
    public var language: String
    /// The user's own skill folders, copied into each chat.
    /// The user's own skills that are on: folders with a SKILL.md (设置 ▸ AI ▸ 阅读对话 ▸ 技能).
    public var customSkills: [URL]
    /// Folio's skills that are turned off, by id.
    public var disabledSkills: Set<String>
    /// Commands the user pointed Folio at (设置 ▸ AI), by agent.
    public var customPaths: [LocalAgent: String]
    /// Where downloaded ACP adapters are (ChatAdapters).
    public var adaptersFolder: URL?
    /// The rules and the memory all agents share, and whether they may change them (设置 ▸ 智能体 ▸ 记忆与规则).
    public var memory: AgentMemory?
    public var memoryUpdates: Bool

    public init(chatsFolder: URL, folioCLI: URL? = nil, toolEnvironment: [String: String] = [:], access: ChatAccess = .readOnly,
                language: String = "", customSkills: [URL] = [], disabledSkills: Set<String> = [], customPaths: [LocalAgent: String] = [:], adaptersFolder: URL? = nil,
                memory: AgentMemory? = nil, memoryUpdates: Bool = true) {
        self.chatsFolder = chatsFolder
        self.folioCLI = folioCLI
        self.toolEnvironment = toolEnvironment
        self.access = access
        self.language = language
        self.customSkills = customSkills
        self.disabledSkills = disabledSkills
        self.customPaths = customPaths
        self.adaptersFolder = adaptersFolder
        self.memory = memory
        self.memoryUpdates = memoryUpdates
    }
}

public enum ChatDrivers {
    /// The driver for `setup.agent`, started as the catalog says.
    public static func make(_ setup: ChatSetup) async throws -> ChatDriver {
        if setup.viaAdapter { return try ACPDriver(setup: setup) }
        return switch ChatCatalog.entry(for: setup.agent).driver {
        case .acp: try ACPDriver(setup: setup)
        case .codex: try CodexDriver(setup: setup)
        case .claude: try ClaudeStreamDriver(setup: setup)
        case .pi: try PiRPCDriver(setup: setup)
        // One process for every chat and translation; a version without `agy acp` gets one of its own, as before.
        case .agy: await AgyServer.isSupported(setup.executable)
            ? ACPDriver(setup: setup, transport: AgyTransport(.shared(setup.executable))) : AgyStreamDriver(setup: setup)
        case .oneShot: OneShotDriver(setup: setup)
        }
    }
}

/// One reading chat as the panel shows it (CHAT-01…CHAT-07): its messages, the agent's options, and the agent
/// process behind it, started on the first message and resumed after a restart.
@MainActor @Observable
public final class ChatSession {
    public private(set) var conversation: ChatConversationRecord
    public private(set) var context: [ChatContextItem]
    public private(set) var messages: [ChatMessage] = []
    /// Options the agent reported (model, thinking level, mode).
    public private(set) var options: [ChatConfigOption] = []
    public private(set) var commands: [ChatCommand] = []
    public private(set) var isRunning = false
    /// A short status while the agent works ("正在压缩上下文").
    public private(set) var status = ""
    /// The agent is starting.
    public private(set) var isConnecting = false

    public var agent: LocalAgent { LocalAgent(rawValue: conversation.agent) ?? .claude }
    /// Saved: has at least one message.
    public var isStarted: Bool { !messages.isEmpty }
    public var papers: [ChatPaper] { preparedPapers }

    private let library: Library
    private let environment: ChatEnvironment
    /// The user's own skills this chat has, to choose from.
    @ObservationIgnored public private(set) lazy var ownSkills: [ChatSkillLibrary.OwnSkill] = environment.customSkills.compactMap { folder in
        ChatSkillLibrary.describe(folder).map { .init(name: $0.name, description: $0.description, folder: folder) }
    }
    private var driver: ChatDriver?
    private var events: Task<Void, Never>?
    private var reducer = ChatReducer()
    private var preparedPapers: [ChatPaper] = []
    /// The agent has not yet been told about the context (new session, or context added since).
    private var contextPending = true
    private var addedContext: [ChatContextItem] = []
    private var idleTimer: Task<Void, Never>?
    /// The agent being started, which a message sent meanwhile waits for instead of starting another.
    private var starting: Task<ChatDriver, Error>?
    /// Counts agents stopped: one that finishes starting after it was stopped is closed again.
    private var generation = 0
    /// The context the running agent's working folder was prepared with.
    private var preparedContext: [ChatContextItem] = []
    /// The shared rules and memory as the running agent knows them (ChatWorkspace.memoryNow).
    private var toldMemory = ""
    /// The marker a finished turn waits for (see `drainEvents`).
    private var awaitedMarker: (id: String, continuation: CheckedContinuation<Void, Never>)?
    /// Each agent that took part (CHAT-16): its own session and how many messages it has seen.
    private var agentSessions: [String: ChatAgentSessionRecord] = [:]
    /// The agents that answered, in the order they joined.
    public var agents: [LocalAgent] {
        var seen: [LocalAgent] = []
        for message in messages {
            if let agent = message.author.flatMap({ LocalAgent(rawValue: $0.agent) }), !seen.contains(agent) { seen.append(agent) }
        }
        return seen
    }
    /// Messages the current agent has not seen (other agents answered them): told to it with the next message.
    var unseenStart: Int? {
        guard isStarted, !usesHistory else { return nil }
        let seen = agentSessions[conversation.agent]?.seenPosition ?? 0
        return seen < messages.count ? seen : nil
    }
    /// One-shot agents get the whole conversation with every message anyway.
    private var usesHistory: Bool {
        ChatCatalog.entry(for: agent).driver == .oneShot
            && !(environment.adaptersFolder.map { ChatAdapters.installed(agent, in: $0) != nil } ?? false)
    }

    /// Among what a session has been given: the instructions, for agents that may not read them in their folder.
    private static let instructionsMark = "AGENTS.md"

    /// Agents are ended after this long without use; the next message resumes the session.
    public static let idleTimeout: Duration = .seconds(600)

    /// A new chat (not saved until its first message).
    public init(library: Library, environment: ChatEnvironment, agent: LocalAgent, model: String?, effort: String?, context: [ChatContextItem]) {
        self.library = library
        self.environment = environment
        conversation = ChatConversationRecord(agent: agent.rawValue, model: model, effort: effort)
        self.context = context
    }

    /// A saved chat.
    public init(library: Library, environment: ChatEnvironment, conversation: ChatConversationRecord) throws {
        self.library = library
        self.environment = environment
        self.conversation = conversation
        context = try library.chatContext(of: conversation.id).map(ChatContextItem.init(record:))
        messages = try library.chatMessages(of: conversation.id).map {
            var message = ChatMessage(id: $0.id, role: ChatMessage.Role(rawValue: $0.role) ?? .assistant, storedContent: $0.content, date: $0.dateCreated)
            if let agent = $0.agent { message.author = ChatAuthor(agent: agent, model: $0.model, effort: $0.effort) }
            return message
        }
        for record in try library.chatAgentSessions(of: conversation.id) { agentSessions[record.agent] = record }
    }

    public var workspace: ChatWorkspace {
        ChatWorkspace(folder: environment.chatsFolder.appending(path: conversation.id, directoryHint: .isDirectory), language: environment.language,
                      skills: ReadingSkills.all.filter { !environment.disabledSkills.contains($0.id) }, ownSkills: environment.customSkills,
                      memory: environment.memory, memoryUpdates: environment.memoryUpdates)
    }

    // MARK: Context

    /// Before the first message the chips can be removed; afterwards the context only grows (CHAT-05).
    public func removeContext(_ item: ChatContextItem) {
        guard !isStarted else { return }
        context.removeAll { $0.id == item.id }
        contextChangedBeforeStart()
    }

    public func addContext(_ items: [ChatContextItem]) {
        let new = items.filter { item in !context.contains { $0.id == item.id } }
        guard !new.isEmpty else { return }
        context += new
        if isStarted {
            addedContext += new
            contextPending = true
            saveContext()
        } else {
            contextChangedBeforeStart()
        }
    }

    /// An agent started ahead of the first message read another context: it starts again with this one.
    private func contextChangedBeforeStart() {
        guard driver != nil || starting != nil else { return }
        Task {
            await stopAgent()
            await connect()
        }
    }

    private func saveContext() {
        try? store?.setChatContext(context.map { ($0.kind, $0.storedRef, $0.label) }, of: conversation.id)
    }

    // MARK: Agent and options

    /// An agent chosen while another was answering: it takes over when that answer ends.
    public struct PendingSwitch: Sendable, Equatable {
        public var agent: LocalAgent
        public var model: String?
        public var effort: String?
    }
    public private(set) var pendingSwitch: PendingSwitch?
    /// The agent the next message goes to.
    public var nextAgent: LocalAgent { pendingSwitch?.agent ?? agent }

    /// Choose another agent (CHAT-16). Mid-chat, the agent it moves to continues its own session if it took part
    /// before, and is told with the next message what was said since (`ChatHandoff`). While an answer is being
    /// written the choice waits for its end (the next message cannot be sent before anyway); choosing the agent that
    /// is answering takes the waiting choice back.
    public func switchAgent(_ agent: LocalAgent, model: String?, effort: String?) async {
        if isRunning {
            pendingSwitch = agent == self.agent ? nil : PendingSwitch(agent: agent, model: model, effort: effort)
            return
        }
        pendingSwitch = nil
        await performSwitch(agent, model: model, effort: effort)
    }

    private func performSwitch(_ agent: LocalAgent, model: String?, effort: String?) async {
        await stopAgent()
        if isStarted { rememberSession() }
        conversation.agent = agent.rawValue
        conversation.model = model
        conversation.effort = effort
        conversation.sessionId = isStarted ? agentSessions[agent.rawValue]?.sessionId : nil
        options = []
        commands = []
        restartAfterTurn = false
        if isStarted { try? store?.saveChatConversation(conversation) }
    }

    /// The current agent has seen every message so far, in its session.
    private func rememberSession() {
        let record = ChatAgentSessionRecord(conversationId: conversation.id, agent: conversation.agent,
                                            sessionId: conversation.sessionId, seenPosition: messages.count)
        agentSessions[conversation.agent] = record
        try? store?.saveChatAgentSession(record)
    }

    /// The model or thinking level (CHAT-03): at once when the agent can, else from the next message on.
    public func choose(_ category: ChatConfigOption.Category, value: String) async {
        switch category {
        case .model: conversation.model = value
        case .effort: conversation.effort = value
        default: break
        }
        if isStarted { try? store?.saveChatConversation(conversation) }
        if let option = options.first(where: { $0.category == category }), let index = options.firstIndex(of: option) {
            options[index].current = value
        }
        guard let driver else { return }
        let id = options.first { $0.category == category }?.id ?? (category == .model ? ACPDriver.legacyModelID : ACPDriver.legacyEffortID)
        if await driver.setOption(id, value: value) { return }
        // Only when it starts: the next message resumes the session with the new choice.
        if !isRunning { await stopAgent() } else { restartAfterTurn = true }
    }

    private var restartAfterTurn = false

    private func setup() throws -> ChatSetup {
        let agent = self.agent
        guard let executable = agent.locate(customPath: environment.customPaths[agent]) else {
            throw ChatFailure(kind: .notInstalled, message: String(localized: "找不到 \(agent.command) 命令", bundle: .module), action: .openSettings)
        }
        var servers: [ChatMCPServer] = []
        if let cli = environment.folioCLI {
            var env = environment.toolEnvironment
            env["FOLIO_CHAT_SESSION"] = conversation.id
            if let memory = environment.memory { env[AgentMemory.folderVariable] = memory.folder.path }
            servers.append(ChatMCPServer(name: "folio", command: cli.path, arguments: ["mcp"], environment: env))
        }
        let history = stride(from: 0, to: messages.count, by: 1).compactMap { index -> ChatHistoryTurn? in
            guard messages[index].role == .user, index + 1 < messages.count, messages[index + 1].role == .assistant else { return nil }
            return ChatHistoryTurn(user: messages[index].plainText, assistant: messages[index + 1].plainText)
        }
        var setup = ChatSetup(agent: agent, executable: executable, workingDirectory: workspace.folder,
                              model: conversation.model, effort: conversation.effort, access: environment.access,
                              resumeID: conversation.sessionId,
                              instructions: ChatWorkspace.instructions(papers: preparedPapers, extras: [], language: environment.language, skills: workspace.skills),
                              mcpServers: servers, history: history)
        if let folder = environment.adaptersFolder, let adapter = ChatAdapters.installed(agent, in: folder) {
            setup.executable = adapter
            setup.viaAdapter = true
        }
        return setup
    }

    /// Starts the agent before the first message (CHAT-03), so the pickers show the models, levels and commands it
    /// reports at once. A failure waits for the first message, which shows it.
    public func connect() async {
        guard driver == nil, !isRunning else { return }
        _ = try? await ensureAgent()
        if driver != nil, !isRunning { scheduleIdleStop() }
    }

    /// Starts the agent (and prepares the working folder) unless it is running or starting.
    private func ensureAgent() async throws -> ChatDriver {
        let result: ChatDriver
        // A driver still starting is already set: wait for its start, or the message would reach it before its session.
        if let starting {
            result = try await starting.value
        } else if let driver {
            return driver
        } else {
            let task = Task { try await startAgent() }
            starting = task
            defer { if starting == task { starting = nil } }
            result = try await task.value
        }
        // Another start took over meanwhile (another agent, other papers): the chat listens to that one only, so the
        // message goes there, and the one nobody listens to ends.
        if let current = driver, current !== result {
            await result.close()
            return try await ensureAgent()
        }
        return result
    }

    private func startAgent() async throws -> ChatDriver {
        let generation = self.generation
        isConnecting = true
        defer { if generation == self.generation { isConnecting = false } }
        let workspace = self.workspace
        let library = self.library
        let context = self.context
        let chats = agent == .claude ? environment.chatsFolder : nil
        let (papers, memory) = try await Task.detached(priority: .userInitiated) {
            if let chats { ClaudeMemory.prepare(chats: chats, memory: workspace.memory) }
            let memory = workspace.memoryNow()
            return (try workspace.prepare(context, library: library), memory)
        }.value
        // Stopped meanwhile (another agent, other papers): a newer start owns the session now.
        guard generation == self.generation else { throw CancellationError() }
        preparedPapers = papers
        preparedContext = context
        // A new session reads them with its instructions; one that goes on may know them as they were.
        toldMemory = conversation.sessionId.map(workspace.memory(of:)) ?? memory
        let driver = try await ChatDrivers.make(try setup())
        guard generation == self.generation else {
            await driver.close()
            throw CancellationError()
        }
        self.driver = driver
        listen(to: driver)
        do {
            try await driver.start()
        } catch {
            await driver.close()
            if self.driver === driver { self.driver = nil; events?.cancel() }
            throw error
        }
        guard generation == self.generation else {
            await driver.close()
            if self.driver === driver { self.driver = nil; events?.cancel() }
            throw CancellationError()
        }
        contextPending = true
        nameSession()
        return driver
    }

    /// The agent's own history lists the session under the chat's title (issue 41): told when the chat gets its title,
    /// when it is renamed, and, for one renamed while its agent was not running, when the agent is next started.
    private func nameSession() {
        let title = conversation.title
        guard isStarted, !title.isEmpty, let driver, conversation.sessionId.flatMap({ workspace.title(of: $0) }) != title else { return }
        Task {
            guard await driver.setTitle(title), self.driver === driver else { return }
            sessionTitle = title
            keepSessionTitle()
        }
    }

    /// The title the running agent took. (A new session's id may come only after it.)
    @ObservationIgnored private var sessionTitle: String?

    private func keepSessionTitle() {
        if !discarded, let sessionTitle, let id = conversation.sessionId { workspace.remember(title: sessionTitle, of: id) }
    }

    private func listen(to driver: ChatDriver) {
        events?.cancel()
        let stream = driver.events
        events = Task { [weak self] in
            for await event in stream {
                guard let self else { return }
                self.handle(event, from: driver)
            }
        }
    }

    private func handle(_ event: ChatEvent, from source: ChatDriver) {
        guard source === driver else { return }
        lastEvent = .now
        switch event {
        case .sessionStarted(let id):
            if conversation.sessionId != id {
                conversation.sessionId = id
                if isStarted {
                    try? store?.saveChatConversation(conversation)
                    if var record = agentSessions[conversation.agent] {
                        record.sessionId = id
                        agentSessions[conversation.agent] = record
                        try? store?.saveChatAgentSession(record)
                    }
                }
            }
            keepSessionTitle()
        case .configOptions(let reported):
            options = reported
            // What the agent says is in use, for the pickers, unless the user chose otherwise.
            if conversation.model == nil, let model = reported.first(where: { $0.category == .model })?.current { conversation.model = model }
            if conversation.effort == nil, let effort = reported.first(where: { $0.category == .effort })?.current { conversation.effort = effort }
        case .commands(let list):
            commands = list
        case .marker(let id):
            resumeMarker(id)
        case .status(let text):
            // Progress while an answer is written; what an agent says between turns (start-up notes) is not shown.
            if isRunning { status = text }
        case .failed(let failure) where !isRunning:
            // Between turns: the process is gone; the next message starts it again and resumes.
            driver = nil
            status = failure.kind == .crashed ? "" : failure.message
        default:
            guard isRunning, let index = messages.indices.last, messages[index].role == .assistant else { return }
            if case .failed = event { return }  // The turn's own error comes from prompt().
            reducer.apply(event, to: &messages[index])
            // Kept as it is written (every few seconds and at each permission card): a long answer is not lost if
            // Folio quits or stops before its end.
            if case .permission = event { save(messages[index]); lastSaved = .now }
            else if ContinuousClock.now - lastSaved > .seconds(4) { save(messages[index]); lastSaved = .now }
        }
    }

    /// Waits until every event the agent sent before its turn ended has been handled (the marker comes after them).
    /// An answer streams faster than it can be shown at times: while events keep arriving it waits; only after a few
    /// seconds without any (the agent gone) it stops waiting.
    private func drainEvents(of driver: ChatDriver) async {
        let id = UUID().uuidString
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            awaitedMarker = (id, continuation)
            driver.mark(id)
            Task { [weak self] in
                while true {
                    try? await Task.sleep(for: .milliseconds(500))
                    guard let self, self.awaitedMarker?.id == id else { return }
                    if ContinuousClock.now - self.lastEvent > .seconds(3) { break }
                }
                self?.resumeMarker(id)
            }
        }
    }

    /// When the last event from the agent was handled, and when the answer being written was last saved.
    @ObservationIgnored private var lastEvent = ContinuousClock.now
    @ObservationIgnored private var lastSaved = ContinuousClock.now

    private func resumeMarker(_ id: String) {
        guard let awaited = awaitedMarker, awaited.id == id else { return }
        awaitedMarker = nil
        awaited.continuation.resume()
    }

    private func stopAgent() async {
        generation += 1
        starting = nil
        events?.cancel()
        events = nil
        isConnecting = false
        // Nobody will send the marker a turn may be waiting for.
        if let awaitedMarker { resumeMarker(awaitedMarker.id) }
        if let driver { await driver.close() }
        driver = nil
        sessionTitle = nil
    }

    // MARK: Sending

    /// What the user asks: `text` as typed, `quotes` the reader's selections that go with it, `display` what the chat shows
    /// of it when it says more than that (a quick action's instruction).
    public struct Request: Sendable, Hashable, Identifiable {
        public let id = UUID().uuidString
        public var text: String
        public var quotes: [ChatContextItem]
        public var display: String?

        public init(_ text: String, quotes: [ChatContextItem] = [], display: String? = nil) {
            self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            self.quotes = quotes
            self.display = display
        }

        /// As a stored message has it: a quick action by its name, for its instruction is not in the message.
        init(from message: ChatMessage) {
            let shown = message.blocks.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
            let action = ReadingSkills.all.first { skill in skill.action.map { $0 == shown || Request.name($0) == shown } ?? false }
            self.init(action.map { Request.text($0, named: shown) } ?? shown, quotes: message.blocks.compactMap { block in
                guard case .quote(let text, let page, let label) = block else { return nil }
                return ChatContextItem(kind: .selection, ref: text, label: label ?? "", page: page)
            }, display: action.map { _ in shown })
        }

        init?(_ skill: ReadingSkills.Skill) {
            guard let action = skill.action else { return nil }
            let name = Request.name(action)
            self.init(Request.text(skill, named: name), display: name)
        }

        private static func name(_ action: String) -> String { String(localized: String.LocalizationValue(action), bundle: .module) }
        private static func text(_ skill: ReadingSkills.Skill, named name: String) -> String { name + "\n\n" + ReadingSkills.prompt(for: skill) }
    }

    /// Asked while an answer was being written: each is sent when the one before it has been answered. After an answer
    /// that was stopped or failed they wait for the user.
    public private(set) var queue: [Request] = []

    /// Sends a message (CHAT-04), or lets it wait for the answer being written.
    public func send(_ text: String, quotes: [ChatContextItem] = [], display: String? = nil) async {
        await send(Request(text, quotes: quotes, display: display))
    }

    private func send(_ request: Request) async {
        guard !request.text.isEmpty || !request.quotes.isEmpty else { return }
        if isRunning { queue.append(request) } else { await run { await self.answer(request) } }
    }

    /// A turn, then those that waited for it.
    private func run(_ turn: () async -> Bool) async {
        var goesOn = await turn()
        // (Another message may have been sent just after the turn: it looks after the rest.)
        while goesOn, !isRunning, !queue.isEmpty {
            let next = queue.removeFirst()
            goesOn = await answer(next)
        }
        if closeWhenDone, !isRunning { await close() }
    }

    /// One that waits goes now: the answer being written is stopped for it.
    public func sendNow(_ id: String) async {
        guard let request = unqueue(id) else { return }
        guard isRunning else { return await send(request) }
        queue.insert(request, at: 0)
        interrupted = true
        await cancel()
    }

    /// Takes one that waits back.
    @discardableResult public func unqueue(_ id: String) -> Request? {
        queue.firstIndex { $0.id == id }.map { queue.remove(at: $0) }
    }

    /// Asks the last question again, after an answer that failed, was stopped or never came. The question is not repeated:
    /// the new answer takes the place of one without words, and follows one that has some.
    public func retry() async {
        guard !isRunning, let index = messages.lastIndex(where: { $0.role == .user }) else { return }
        let request = lastRequest?.message == messages[index].id ? lastRequest!.request : Request(from: messages[index])
        await run { await self.answer(request, again: index) }
    }

    /// The last question as it was asked, by its message.
    @ObservationIgnored private var lastRequest: (message: String, request: Request)?
    /// The answer was stopped for the next message, not to end there.
    @ObservationIgnored private var interrupted = false

    /// Asks the agent and writes down its answer; `again`: a question already in the chat, at this place. True when the
    /// messages that wait may follow.
    private func answer(_ request: Request, again: Int? = nil) async -> Bool {
        let trimmed = request.text, quotes = request.quotes
        idleTimer?.cancel()
        isRunning = true
        stopping = false
        interrupted = false
        status = ""

        // Turns other agents answered, which this one is told about first (CHAT-16).
        let unseen = unseenStart.map { Array(messages[min($0, again ?? messages.count)..<(again ?? messages.count)]) } ?? []
        let isFirst = !isStarted
        if isFirst {
            conversation.title = ChatSession.title(from: request.display ?? trimmed, quotes: quotes)
            conversation.dateCreated = Date()
            try? store?.saveChatConversation(conversation)
            saveContext()
        }

        var answer = ChatMessage(role: .assistant, isStreaming: true,
                                 author: ChatAuthor(agent: conversation.agent, model: conversation.model, effort: conversation.effort))
        if let again {
            // What was added to the chat since goes with it.
            let new = addedContext.map(\.label)
            if !new.isEmpty, !messages[again].blocks.contains(.context(new)) {
                messages[again].blocks.insert(.context(new), at: max(messages[again].blocks.count - 1, 0))
                save(messages[again])
            }
            if let last = messages.last, last.role == .assistant, !last.hasWords {
                answer.id = last.id
                messages.removeLast()
            }
            lastRequest = (messages[again].id, request)
        } else {
            var userBlocks: [ChatBlock] = quotes.map { .quote($0.ref, page: $0.page, label: $0.label) }
            if !addedContext.isEmpty { userBlocks.append(.context(addedContext.map(\.label))) }
            userBlocks.append(.text(request.display ?? trimmed))
            let user = ChatMessage(role: .user, blocks: userBlocks)
            messages.append(user)
            save(user)
            lastRequest = (user.id, request)
        }
        messages.append(answer)
        reducer = ChatReducer()
        lastSaved = .now

        // The agent got the message (and the turns it had not seen), whatever came of it.
        var reached = false
        /// Documents that went with it, and whether the turn came to its end.
        var given: [String] = [], arrived = false
        do {
            if isFirst, preparedContext != context, driver != nil || starting != nil { await stopAgent() }
            let started = self.driver != nil
            let driver = try await ensureAgent()
            // Started ahead of the first message, before the chat had a title.
            if started, isFirst { nameSession() }
            var prompt = ""
            var files: [ChatPromptBlock] = []
            if contextPending {
                // Added while the agent runs: into its folder before it is told.
                if preparedContext != context {
                    let (workspace, library, context) = (self.workspace, self.library, self.context)
                    preparedPapers = try await Task.detached(priority: .userInitiated) { try workspace.prepare(context, library: library) }.value
                    preparedContext = context
                }
                let extras = (addedContext.isEmpty ? context : addedContext).filter { [.selection, .file, .url].contains($0.kind) }
                prompt = ChatWorkspace.manifest(papers: preparedPapers, extras: extras)
                if !prompt.isEmpty { prompt += "\n" }
                // The documents this agent's session does not have yet (which session it is: known once its start is handled).
                await drainEvents(of: driver)
                let has = workspace.given(to: conversation.sessionId)
                let attached = ChatAttachment.fitting(workspace.attachments(papers: preparedPapers, extras: context).filter { !has.contains($0.id) })
                given = attached.map(\.id)
                files = attached.map { .file(path: $0.url.path, name: $0.url.lastPathComponent) }
            }
            // Changed since (in the settings, or by another chat's agent): how they are now.
            let memory = workspace.memoryNow()
            if memory != toldMemory { prompt = workspace.memoryNews() + prompt }
            if !ChatCatalog.entry(for: agent).readsInstructions {
                await drainEvents(of: driver)
                if !workspace.given(to: conversation.sessionId).contains(Self.instructionsMark) {
                    prompt = workspace.instructionsToSend() + prompt
                    given.append(Self.instructionsMark)
                }
            }
            prompt += ChatHandoff.preface(unseen) { ChatSession.authorName($0) }
            for quote in quotes {
                prompt += "The user selected this" + (quote.page.map { " on page \($0)" } ?? "") + (quote.label.isEmpty ? "" : " of \(quote.label)") + ":\n"
                prompt += "> " + quote.ref.replacingOccurrences(of: "\n", with: "\n> ") + "\n\n"
            }
            prompt += ReadingSkills.prompt(calling: trimmed, folders: environment.customSkills) ?? trimmed
            // Stopped while the agent started or its papers were made ready: it is not asked at all.
            if stopping { throw CancellationError() }
            contextPending = false
            addedContext = []
            reached = true
            asked = true
            defer { asked = false }
            _ = try await driver.prompt(files + [.text(prompt)])
            arrived = true
            toldMemory = memory
        } catch {
            // It may not have got them: said again with the next message.
            if reached { contextPending = true }
            // The user stopped it: what that broke is no failure of the agent's.
            if !stopping {
                let failure = error as? ChatFailure ?? ChatFailure(kind: .other, message: error.localizedDescription, action: .retry)
                if let index = messages.indices.last { reducer.apply(.failed(failure), to: &messages[index]) }
                if failure.kind == .crashed || failure.kind == .needsSetup || failure.kind == .notInstalled { await stopAgent() }
            }
        }
        if let driver { await drainEvents(of: driver) }
        if let index = messages.indices.last {
            reducer.apply(.turnEnded(stopping ? .cancelled : .endTurn), to: &messages[index])
            // (The agent's own commands, "/compact", need say nothing.)
            if arrived, !stopping, !messages[index].hasWords, !messages[index].blocks.contains(where: { if case .error = $0 { true } else { false } }),
               !trimmed.hasPrefix("/") || ReadingSkills.prompt(calling: trimmed, folders: environment.customSkills) != nil {
                messages[index].blocks.append(.error(.empty, String(localized: "智能体没有给出回答", bundle: .module)))
            }
            // The model the agent reported, when the chat had left it to the agent.
            if messages[index].author?.model == nil { messages[index].author?.model = conversation.model }
            if messages[index].author?.effort == nil { messages[index].author?.effort = conversation.effort }
            answer = messages[index]
            save(answer)
        }
        if reached { rememberSession() }
        if arrived, let session = conversation.sessionId { workspace.remember(memory: toldMemory, of: session) }
        if arrived, !given.isEmpty, let session = conversation.sessionId { workspace.remember(given: given, to: session) }
        // Another agent was chosen meanwhile: it takes over before the next message can be sent.
        if let next = pendingSwitch {
            pendingSwitch = nil
            await performSwitch(next.agent, model: next.model, effort: next.effort)
        }
        isRunning = false
        status = ""
        if restartAfterTurn {
            restartAfterTurn = false
            await stopAgent()
        }
        scheduleIdleStop()
        return interrupted || arrived && !stopping
    }

    /// A quick action (CHAT-10): shows its name, sends the skill's instruction with it.
    public func run(_ skill: ReadingSkills.Skill) async {
        if let request = Request(skill) { await send(request) }
    }

    /// How full the agent's context is, as it said with its last answer; nil when it does not say.
    public var contextUsage: (used: Int, size: Int)? {
        guard let last = messages.last(where: { $0.usage?.contextUsed != nil }), last.author?.agent == conversation.agent,
              let used = last.usage?.contextUsed, let size = last.usage?.contextSize, size > 0 else { return nil }
        return (used, size)
    }

    public func cancel() async {
        guard isRunning else { return }
        stopping = true
        // Not asked yet (the agent is starting, which can take many seconds): there is nothing to stop but the start.
        guard asked, let driver else { return await stopAgent() }
        await driver.cancel()
    }

    /// The user stopped the answer being written; and whether the agent has the question.
    @ObservationIgnored private var stopping = false
    @ObservationIgnored private var asked = false

    public func answer(permission id: String, with answer: ChatPermissionAnswer) async {
        guard let index = messages.indices.last else { return }
        reducer.answered(id, with: answer, in: &messages[index])
        await driver?.answer(permission: id, with: answer)
    }

    /// No panel shows the chat any more (another chat opened, its reader closed): its agent ends, but an answer being
    /// written is finished and kept first.
    public func release() async {
        if isRunning { closeWhenDone = true } else { await close() }
    }

    /// Shown again before it ended.
    public func keep() { closeWhenDone = false }

    /// The chat was deleted: its agent stops and nothing more of it is saved.
    public func discard() async {
        discarded = true
        await close()
    }

    private var discarded = false
    /// Where the chat is written: nowhere once it was deleted.
    private var store: Library? { discarded ? nil : library }

    /// The chat was left while answering: it ends after the answer.
    public private(set) var closeWhenDone = false

    /// Ends the agent process (the panel closed, or Folio is quitting); the chat can continue later.
    public func close() async {
        closeWhenDone = false
        queue = []
        idleTimer?.cancel()
        if isRunning { await cancel() }
        await stopAgent()
        // A chat that was never sent to leaves nothing behind (its agent may have started early).
        if !isStarted { try? FileManager.default.removeItem(at: workspace.folder) }
    }

    private func scheduleIdleStop() {
        idleTimer?.cancel()
        idleTimer = Task { [weak self] in
            try? await Task.sleep(for: ChatSession.idleTimeout)
            guard !Task.isCancelled, let self, !self.isRunning else { return }
            await self.stopAgent()
        }
    }

    private func save(_ message: ChatMessage) {
        guard let position = messages.firstIndex(where: { $0.id == message.id }) else { return }
        try? store?.saveChatMessage(ChatMessageRecord(id: message.id, conversationId: conversation.id, position: position,
                                                       role: message.role.rawValue, content: message.storedContent, dateCreated: message.date,
                                                       agent: message.author?.agent, model: message.author?.model, effort: message.author?.effort))
    }

    public func rename(_ title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        conversation.title = title
        try? store?.renameChatConversation(conversation.id, to: title)
        nameSession()
    }

    /// "Codex · gpt-5.2", for the handoff record.
    nonisolated static func authorName(_ author: ChatAuthor) -> String {
        let agent = LocalAgent(rawValue: author.agent).map { TranslationServiceCatalog.service(id: $0.serviceID)?.displayName ?? $0.command } ?? author.agent
        return [agent, author.model.map(ModelProviders.shortName)].compactMap { $0 }.joined(separator: " · ")
    }

    /// Where each agent's program is: found once (the panel asks on every update, and finding it reads folders).
    @ObservationIgnored private var executables: [LocalAgent: URL?] = [:]

    private func executable(of agent: LocalAgent) -> URL? {
        if let found = executables[agent] { return found }
        let found = agent.locate(customPath: environment.customPaths[agent])
        executables[agent] = found
        return found
    }

    /// The chat's title from its first message (CHAT-06): its first line, at most 40 characters.
    nonisolated static func title(from text: String, quotes: [ChatContextItem]) -> String {
        let source = text.isEmpty ? (quotes.first?.ref ?? "") : text
        let line = source.split(whereSeparator: \.isNewline).first.map(String.init) ?? source
        let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.count > 40 ? String(clean.prefix(40)) + "…" : clean
    }

    /// The command (with the executable's full path) that continues this chat in Terminal, when the agent can.
    public func terminalCommand() -> (command: [String], folder: URL)? {
        guard let id = conversation.sessionId,
              var command = ChatCatalog.entry(for: agent).continueCommand(sessionID: id, workingDirectory: workspace.folder),
              let executable = executable(of: agent) else { return nil }
        command[0] = executable.path
        return (command, workspace.folder)
    }
}
