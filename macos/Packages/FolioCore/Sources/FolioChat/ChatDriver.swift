import Foundation
import FolioAgent
import FolioTranslate

/// How much the agent may do without asking (CHAT-07).
public enum ChatAccess: String, Codable, Sendable, CaseIterable {
    /// Everything runs without asking (the default): Folio answers every request itself, Codex runs without its sandbox.
    case full
    /// Reading, searching and fetching run; everything else asks first. Folio launches the agent so that it asks.
    case readOnly
    /// The agent's own settings decide.
    case followAgent
}

/// An MCP server the agent connects to for this session only (Folio's library and reader tools).
public struct ChatMCPServer: Sendable, Hashable {
    public var name: String
    public var command: String
    public var arguments: [String]
    public var environment: [String: String]

    public init(name: String, command: String, arguments: [String], environment: [String: String] = [:]) {
        self.name = name
        self.command = command
        self.arguments = arguments
        self.environment = environment
    }
}

/// One earlier exchange, for agents that cannot resume a session (the conversation is replayed as text).
public struct ChatHistoryTurn: Sendable, Hashable, Codable {
    public var user: String
    public var assistant: String

    public init(user: String, assistant: String) {
        self.user = user
        self.assistant = assistant
    }
}

/// Everything a driver needs to start or resume a session.
public struct ChatSetup: Sendable {
    public var agent: LocalAgent
    public var executable: URL
    public var workingDirectory: URL
    public var model: String?
    public var effort: String?
    public var access: ChatAccess
    /// The agent's own session id from an earlier run, to continue it.
    public var resumeID: String?
    /// Folio's instructions (role, citation format, context list), for agents that take them on the command line;
    /// the same text is in the working folder's AGENTS.md / CLAUDE.md.
    public var instructions: String
    public var mcpServers: [ChatMCPServer]
    /// Earlier exchanges, for agents that cannot resume.
    public var history: [ChatHistoryTurn]
    /// Extra launch options from the catalog or a test.
    public var extraArguments: [String]
    /// `executable` is the agent's ACP adapter (ChatAdapters): spoken to over ACP with no options of the catalog's.
    public var viaAdapter = false
    /// Started only to read what the agent offers (models, levels): no session where it can be avoided.
    public var probing = false

    public init(agent: LocalAgent, executable: URL, workingDirectory: URL, model: String? = nil, effort: String? = nil,
                access: ChatAccess = .readOnly, resumeID: String? = nil, instructions: String = "",
                mcpServers: [ChatMCPServer] = [], history: [ChatHistoryTurn] = [], extraArguments: [String] = []) {
        self.agent = agent
        self.executable = executable
        self.workingDirectory = workingDirectory
        self.model = model
        self.effort = effort
        self.access = access
        self.resumeID = resumeID
        self.instructions = instructions
        self.mcpServers = mcpServers
        self.history = history
        self.extraArguments = extraArguments
    }
}

/// One conversation with one agent process, in the agent's own protocol.
public protocol ChatDriver: AnyObject, Sendable {
    var events: AsyncStream<ChatEvent> { get }
    /// Starts the agent and its session; `.sessionStarted` follows. Throws a `ChatFailure`.
    func start() async throws
    /// Sends one message and returns when the agent's turn is over. Throws a `ChatFailure`.
    func prompt(_ blocks: [ChatPromptBlock]) async throws -> ChatStopReason
    /// Stops the current turn; `prompt` then returns `.cancelled`.
    func cancel() async
    func answer(permission id: String, with answer: ChatPermissionAnswer) async
    /// Changes the model, thinking level or mode. False: this agent takes it only when it starts, so the session has
    /// to be resumed with the new value.
    func setOption(_ id: String, value: String) async -> Bool
    /// The session's name in the agent's own history. False: this agent has none, or did not take it.
    func setTitle(_ title: String) async -> Bool
    /// Ends the agent.
    func close() async
    /// Puts `.marker(id)` into `events` after everything sent so far. A turn's end comes back from `prompt` directly,
    /// while its last words may still be on their way through `events`: the session waits for the marker.
    func mark(_ id: String)
}

extension ChatDriver {
    public func setTitle(_ title: String) async -> Bool { false }
}

/// Where a driver sends its events.
final class ChatEventSink: @unchecked Sendable {
    let stream: AsyncStream<ChatEvent>
    private let continuation: AsyncStream<ChatEvent>.Continuation

    init() {
        var continuation: AsyncStream<ChatEvent>.Continuation!
        stream = AsyncStream(bufferingPolicy: .unbounded) { continuation = $0 }
        self.continuation = continuation
    }

    func send(_ event: ChatEvent) { continuation.yield(event) }
    func finish() { continuation.finish() }
}

/// Decides, for each thing the agent asks to do, whether it runs, is refused, or waits for the user's card.
actor ChatPermissionGate {
    private let access: ChatAccess
    private let sink: ChatEventSink
    private var waiting: [String: CheckedContinuation<ChatPermissionAnswer, Never>] = [:]
    /// Kinds the user allowed for the rest of this chat.
    private var allowedKinds: Set<ChatToolKind> = []

    init(access: ChatAccess, sink: ChatEventSink) {
        self.access = access
        self.sink = sink
    }

    /// The answer for `request`: at once when the policy decides, else after the user answers its card.
    func decide(_ request: ChatPermissionRequest) async -> ChatPermissionAnswer {
        let kind = request.toolCall.kind
        if access == .full { return .allowOnce }
        if access == .readOnly, kind.onlyReads { return .allowOnce }
        if allowedKinds.contains(kind) { return .allowOnce }
        sink.send(.permission(request))
        let answer = await withCheckedContinuation { continuation in
            waiting[request.id] = continuation
        }
        if answer == .allowForChat { allowedKinds.insert(kind) }
        return answer
    }

    func answer(_ id: String, with answer: ChatPermissionAnswer) {
        waiting.removeValue(forKey: id)?.resume(returning: answer)
    }

    /// The turn stopped: every open card is answered "cancelled".
    func cancelAll() {
        let all = waiting
        waiting = [:]
        for continuation in all.values { continuation.resume(returning: .cancelled) }
    }
}

extension ChatPermissionRequest.Option {
    /// The option among `options` that carries `answer`.
    static func matching(_ answer: ChatPermissionAnswer, in options: [ChatPermissionRequest.Option]) -> ChatPermissionRequest.Option? {
        switch answer {
        case .allowOnce: options.first { $0.kind == .allowOnce } ?? options.first { $0.kind == .allowAlways }
        case .allowForChat: options.first { $0.kind == .allowAlways } ?? options.first { $0.kind == .allowOnce }
        case .reject: options.first { $0.kind == .rejectOnce } ?? options.first { $0.kind == .rejectAlways }
        case .cancelled: nil
        }
    }
}

enum ChatFailures {
    /// A failure from an agent's error text: what it means, and how the user can fix it.
    static func from(_ text: String, agent: LocalAgent, login: [String]? = nil) -> ChatFailure {
        let (problem, message) = AgentRuntime.diagnose(text, agent: agent)
        let shown = message.isEmpty ? String(localized: "智能体没有说明原因", bundle: .module) : message
        switch problem {
        case .needsSetup:
            let command = login ?? ChatCatalog.entry(for: agent).loginCommand
            return ChatFailure(kind: .needsSetup, message: shown,
                               action: command.map { .terminal(command: $0, title: String(localized: "在终端中登录", bundle: .module)) })
        case .rateLimited: return ChatFailure(kind: .rateLimited, message: shown, action: .retry)
        case .outOfCredits: return ChatFailure(kind: .outOfCredits, message: shown)
        case .modelUnavailable: return ChatFailure(kind: .modelUnavailable, message: shown)
        case .refused: return ChatFailure(kind: .refused, message: shown)
        case .other: return ChatFailure(kind: .other, message: shown, action: .retry)
        }
    }

    static func ended(_ diagnostics: String, agent: LocalAgent) -> ChatFailure {
        let text = diagnostics.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return ChatFailure(kind: .crashed, message: String(localized: "智能体意外退出", bundle: .module), action: .retry)
        }
        var failure = from(text, agent: agent)
        if failure.kind == .other { failure.kind = .crashed }
        return failure
    }
}

/// A short, readable form of a tool's input: the command, the path, the query; else compact JSON.
enum ToolInput {
    static func summary(_ value: JSONValue?) -> String? {
        guard let value, value != .null else { return nil }
        if let text = value.stringValue { return text }
        for key in ["command", "cmd", "file_path", "path", "target_file", "Path", "AbsolutePath", "query", "pattern", "url", "Url", "target_directory"] {
            if let field = value[key] {
                if let text = field.stringValue, !text.isEmpty { return text }
                if case .array(let parts) = field { return parts.compactMap(\.stringValue).joined(separator: " ") }
            }
        }
        let text = value.encoded()
        return text == "{}" ? nil : String(text.prefix(600))
    }
}
