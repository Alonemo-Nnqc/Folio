import AppKit
import FolioAgent
import FolioChat
import FolioCore
import FolioTranslate
import Network
import Observation

/// A reader that the chat's tools can reach (CHAT-12): what it shows, and showing or highlighting a passage.
@MainActor
protocol ReaderChatTarget: AnyObject {
    /// The chat shown next to this reader.
    var chatConversationID: String? { get }
    var readerItemId: String { get }
    func readerState() -> JSONValue
    func showPage(itemId: String?, page: Int, quote: String?) throws -> JSONValue
    func addHighlight(itemId: String?, page: Int, quote: String, color: String?, comment: String?) throws -> JSONValue
}

struct ReaderChatError: Error, LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// Everything the reading chats share: the agents on this Mac, the environment chats run in, and the local channel
/// folio-cli uses to reach the readers.
@MainActor @Observable
final class ChatHub {
    /// Agents found on this Mac, in catalog order (nil until the first search ends).
    private(set) var installed: [LocalAgent]?
    private(set) var isSearching = false

    /// The chat every window shows.
    @ObservationIgnored let desk = ChatDesk()
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private let channel = ReaderChannelServer()
    @ObservationIgnored private var targets: [WeakTarget] = []
    @ObservationIgnored private var sessions: [ObjectIdentifier: WeakSession] = [:]

    private struct WeakTarget { weak var target: (any ReaderChatTarget)? }
    private struct WeakSession { weak var session: ChatSession? }

    init(model: AppModel) {
        self.model = model
        channel.hub = self
        // Agents run under folio-cli's guard, so they end with Folio however it ends; what an earlier Folio left
        // running anyway (its guard killed too) is ended now.
        let cli = URL(filePath: AIIntegration.cliPath)
        if FileManager.default.isExecutableFile(atPath: cli.path) { ChatProcess.guardExecutable = cli }
        let folder = chatsFolder
        Task.detached(priority: .utility) { ChatProcess.endOrphans(in: folder) }
    }

    /// Finds the agents (again: 设置 ▸ AI ▸ 重新检测, or a chat that cannot find its agent).
    func refreshAgents() {
        guard !isSearching else { return }
        isSearching = true
        Task {
            let found = await Task.detached(priority: .userInitiated) { LocalAgent.installed() }.value
            installed = found
            isSearching = false
        }
    }

    /// What agents the chat is not using yet offer (ChatProbe): read once per run, in the background.
    private(set) var probed: [LocalAgent: [ChatConfigOption]] = [:]
    @ObservationIgnored private var probing: Set<LocalAgent> = []

    func probe(_ agents: [LocalAgent]) {
        let environment = environment()
        for agent in agents where ChatProbe.probed.contains(agent) && probed[agent] == nil && !probing.contains(agent) {
            probing.insert(agent)
            Task {
                if let options = await ChatProbe.options(for: agent, environment: environment) { probed[agent] = options }
                probing.remove(agent)
            }
        }
    }

    /// The agent a new chat starts with: the one set in settings, else the last used, else the first installed.
    func defaultAgent() -> LocalAgent? {
        guard let model, let offered else { return nil }
        if let chosen = LocalAgent(rawValue: model.settings.chatAgent), offered.contains(chosen) { return chosen }
        return offered.first
    }

    /// The agents the chat offers: those found, less the ones turned off in 设置 ▸ AI ▸ 阅读对话 (all of them if every
    /// one is off).
    var offered: [LocalAgent]? {
        guard let installed else { return nil }
        let hidden = Set((model?.settings.chatHiddenAgents ?? "").split(separator: ",").map(String.init))
        let shown = installed.filter { !hidden.contains($0.rawValue) }
        return shown.isEmpty ? installed : shown
    }

    var chatsFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Folio/Chats", directoryHint: .isDirectory)
    }

    func environment() -> ChatEnvironment {
        channel.start()
        let settings = model?.settings
        var customPaths: [LocalAgent: String] = [:]
        for agent in LocalAgent.allCases {
            let values = settings?.translationFields[agent.serviceID] ?? [:]
            if let path = values.first(where: { $0.key.hasSuffix("-path") && !$0.value.isEmpty })?.value { customPaths[agent] = path }
        }
        let cli = URL(filePath: AIIntegration.cliPath)
        // The library this Folio has open, which may not be the one in its saved setting (-FolioLibraryPath).
        var tools: [String: String] = ["FOLIO_LIBRARY": model?.library.root.path ?? ""].filter { !$0.value.isEmpty }
        if let endpoint = channel.endpoint {
            tools[ReaderChannel.portVariable] = String(endpoint.port)
            tools[ReaderChannel.tokenVariable] = endpoint.token
        }
        // A folder of skills chosen before Folio kept its own (CHAT-19): its skills move in once.
        if let settings, !settings.chatSkillsFolder.isEmpty {
            _ = try? ChatSkillLibrary.importSkills(from: URL(filePath: (settings.chatSkillsFolder as NSString).expandingTildeInPath), into: ChatSettingsSection.skillsFolder)
            settings.chatSkillsFolder = ""
        }
        let disabled = settings?.disabledChatSkills ?? []
        let own = ChatSkillLibrary.list(in: ChatSettingsSection.skillsFolder).filter { !disabled.contains($0.id) }.map(\.folder)
        return ChatEnvironment(chatsFolder: chatsFolder,
                               folioCLI: FileManager.default.isExecutableFile(atPath: cli.path) ? cli : nil,
                               toolEnvironment: tools,
                               access: ChatAccess(rawValue: settings?.chatAccess ?? "") ?? .full,
                               language: settings?.chatLanguage ?? "",
                               customSkills: own, disabledSkills: disabled,
                               customPaths: customPaths,
                               adaptersFolder: ChatSettingsSection.adaptersFolder,
                               memory: .standard(), memoryUpdates: settings?.agentMemoryUpdates ?? true)
    }

    // MARK: Readers and sessions

    /// A reader opened, or came to the front: the last one is the one used last.
    func register(_ target: any ReaderChatTarget) {
        targets.removeAll { $0.target == nil || $0.target === target }
        targets.append(WeakTarget(target: target))
        channel.start()
    }

    func unregister(_ target: any ReaderChatTarget) {
        targets.removeAll { $0.target == nil || $0.target === target }
    }

    func track(_ session: ChatSession) {
        sessions = sessions.filter { $0.value.session != nil }
        sessions[ObjectIdentifier(session)] = WeakSession(session: session)
    }

    /// Who keeps each live chat, by its id; it ends when the last of them leaves it.
    @ObservationIgnored private var holders: [String: Set<ObjectIdentifier>] = [:]

    /// The chat shown, or one still finishing an answer after another was opened.
    func live(_ conversationID: String) -> ChatSession? {
        sessions.values.compactMap(\.session).first {
            $0.conversation.id == conversationID && (!(holders[conversationID] ?? []).isEmpty || $0.isRunning)
        }
    }

    func hold(_ session: ChatSession, by holder: AnyObject) {
        holders[session.conversation.id, default: []].insert(ObjectIdentifier(holder))
        session.keep()
        finishing.removeAll { $0 === session }
    }

    /// `holder` leaves the chat; the last one to leave ends its agent — after the answer being written, which is kept.
    func release(_ session: ChatSession?, by holder: AnyObject) {
        guard let session else { return }
        let id = session.conversation.id
        holders[id]?.remove(ObjectIdentifier(holder))
        if holders[id]?.isEmpty ?? true {
            holders[id] = nil
            // Nobody else keeps a chat that finishes in the background: held here until it has.
            if session.isRunning, !finishing.contains(where: { $0 === session }) { finishing.append(session) }
            Task {
                await session.release()
                // Done answering (or ended): no longer held, unless shown again meanwhile.
                while session.isRunning { try? await Task.sleep(for: .seconds(1)) }
                if self.holders[id] == nil { self.finishing.removeAll { $0 === session } }
            }
        }
    }

    /// Chats left while answering, kept until their answer is done.
    @ObservationIgnored private var finishing: [ChatSession] = []

    /// Whether a chat is answering in the background (left while it was): for the history list.
    func isAnswering(_ conversationID: String) -> Bool {
        live(conversationID)?.isRunning == true
    }

    /// The reader a tool call is for: the one in front, else the one used last. (Every reader shows the same chat.)
    func target(forChat chat: String?) -> (any ReaderChatTarget)? {
        let live = targets.compactMap(\.target)
        for window in NSApp.orderedWindows {
            if let match = live.first(where: { ($0 as? NSWindowController)?.window === window }) { return match }
        }
        return live.last
    }

    /// Folio is quitting: every agent ends and the channel closes.
    func shutDown() {
        for session in sessions.values.compactMap(\.session) {
            Task { await session.close() }
        }
        ChatProcess.terminateAll()
        channel.stop()
    }
}

/// The reader channel (CHAT-12): HTTP on 127.0.0.1 at a port the system picks, with a token made at launch.
@MainActor
final class ReaderChannelServer {
    weak var hub: ChatHub?
    private(set) var endpoint: ReaderChannel.Endpoint?
    private var listener: NWListener?
    private let token = UUID().uuidString + UUID().uuidString

    func start() {
        guard listener == nil else { return }
        do {
            let parameters = NWParameters.tcp
            parameters.acceptLocalOnly = true
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            let listener = try NWListener(using: parameters)
            listener.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    switch state {
                    case .ready:
                        if let port = self.listener?.port?.rawValue {
                            let endpoint = ReaderChannel.Endpoint(port: port, token: self.token)
                            self.endpoint = endpoint
                            try? ReaderChannel.publish(endpoint)
                        }
                    case .failed:
                        self.stop()
                    default:
                        break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated { self?.accept(connection) }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            NSLog("Folio reader channel: \(error.localizedDescription)")
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        endpoint = nil
        ReaderChannel.withdraw()
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: .main)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self else { return connection.cancel() }
                var buffer = buffer
                if let data { buffer.append(data) }
                switch ConnectorProtocol.parse(buffer) {
                case .incomplete:
                    if isComplete || error != nil { connection.cancel() } else { self.receive(connection, buffer: buffer) }
                case .invalid(let reason):
                    self.send(.error(reason, status: 400), to: connection)
                case .complete(let request):
                    self.send(self.route(request), to: connection)
                }
            }
        }
    }

    private func send(_ response: ConnectorProtocol.Response, to connection: NWConnection) {
        connection.send(content: response.serialized(), completion: .contentProcessed { _ in connection.cancel() })
    }

    private func route(_ request: ConnectorProtocol.Request) -> ConnectorProtocol.Response {
        // Only folio-cli knows the token; a web page cannot set the header (no CORS is offered) and does not know it.
        guard ConnectorProtocol.isLocalHost(request.headers["host"]), request.headers[ReaderChannel.tokenHeader] == token,
              request.headers["origin"] == nil else {
            return .error("Forbidden", status: 403)
        }
        let body = (try? JSONValue.decode(request.body)) ?? .object([:])
        guard let target = hub?.target(forChat: body["chat"]?.stringValue) else {
            return .error("No paper is open in Folio's reader.", status: 404)
        }
        do {
            switch (request.method, request.path) {
            case ("POST", "/reader/state"):
                return .json(target.readerState())
            case ("POST", "/reader/goto"):
                guard let page = body["page"]?.intValue else { return .error("page is required", status: 400) }
                return .json(try target.showPage(itemId: body["item"]?.stringValue, page: page, quote: body["quote"]?.stringValue))
            case ("POST", "/reader/highlight"):
                guard let page = body["page"]?.intValue, let quote = body["quote"]?.stringValue, !quote.isEmpty else {
                    return .error("page and quote are required", status: 400)
                }
                return .json(try target.addHighlight(itemId: body["item"]?.stringValue, page: page, quote: quote,
                                                     color: body["color"]?.stringValue, comment: body["comment"]?.stringValue))
            default:
                return .error("Not found", status: 404)
            }
        } catch {
            return .error(error.localizedDescription, status: 422)
        }
    }
}
