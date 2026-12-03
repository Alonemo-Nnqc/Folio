import Foundation

// The reading chat's one vocabulary (CHAT-04). Every driver turns its agent's own protocol into these events, so the
// panel never knows which agent it talks to. The shapes follow the Agent Client Protocol's session updates.

/// What a tool call does, which decides whether a read-only chat lets it run without asking (CHAT-07).
public enum ChatToolKind: String, Codable, Sendable, Hashable {
    case read, edit, delete, move, search, execute, think, fetch, switchMode = "switch_mode", other

    /// Kinds that only look at things: allowed without asking in a read-only chat.
    public var onlyReads: Bool { [.read, .search, .think, .fetch].contains(self) }

    public init(acp value: String?) {
        self = value.flatMap(ChatToolKind.init(rawValue:)) ?? .other
    }
}

public enum ChatToolStatus: String, Codable, Sendable, Hashable {
    case pending, inProgress = "in_progress", completed, failed
}

/// One tool call as the panel shows it: an icon (kind), one line (title), and details when opened.
public struct ChatToolCall: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var kind: ChatToolKind
    public var status: ChatToolStatus
    /// What the tool was given, readable: the command, the path, the query.
    public var input: String?
    /// What it gave back, shortened.
    public var output: String?
    /// Files it touched.
    public var locations: [String]

    public init(id: String, title: String, kind: ChatToolKind = .other, status: ChatToolStatus = .pending,
                input: String? = nil, output: String? = nil, locations: [String] = []) {
        self.id = id
        self.title = title
        self.kind = kind
        self.status = status
        self.input = input
        self.output = output
        self.locations = locations
    }

    /// Longest output kept: the panel shows a summary, the agent has the full text.
    public static let outputLimit = 4000

    public static func shortened(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return text.count > outputLimit ? String(text.prefix(outputLimit)) + "\n…" : text
    }
}

/// A change to a tool call already shown: only the fields given change.
public struct ChatToolCallPatch: Sendable, Hashable {
    public var id: String
    public var title: String?
    public var kind: ChatToolKind?
    public var status: ChatToolStatus?
    public var input: String?
    public var output: String?
    public var locations: [String]?

    public init(id: String, title: String? = nil, kind: ChatToolKind? = nil, status: ChatToolStatus? = nil,
                input: String? = nil, output: String? = nil, locations: [String]? = nil) {
        self.id = id
        self.title = title
        self.kind = kind
        self.status = status
        self.input = input
        self.output = output
        self.locations = locations
    }

    public func applied(to call: ChatToolCall) -> ChatToolCall {
        var call = call
        if let title, !title.isEmpty { call.title = title }
        if let kind, kind != .other || call.kind == .other { call.kind = kind }
        if let status { call.status = status }
        if let input { call.input = input }
        if let output { call.output = ChatToolCall.shortened(output) }
        if let locations, !locations.isEmpty { call.locations = locations }
        return call
    }
}

public struct ChatPlanEntry: Codable, Sendable, Hashable {
    public enum Status: String, Codable, Sendable { case pending, inProgress = "in_progress", completed }
    public var content: String
    public var status: Status

    public init(content: String, status: Status) {
        self.content = content
        self.status = status
    }
}

/// A slash command the agent offers ("/compact", "/review").
public struct ChatCommand: Codable, Sendable, Hashable {
    public var name: String
    public var description: String
    /// What to type after the command, when it takes something.
    public var hint: String?

    public init(name: String, description: String, hint: String? = nil) {
        self.name = name
        self.description = description
        self.hint = hint
    }
}

/// A choice the agent lets the user make: the model, the thinking level, a mode.
public struct ChatConfigOption: Codable, Sendable, Hashable, Identifiable {
    public enum Category: String, Codable, Sendable { case model, effort, mode, other }

    public struct Choice: Codable, Sendable, Hashable {
        public var value: String
        public var name: String
        public var description: String?
        /// A model's thinking levels, as the agent states them for that model (nil: it does not say; empty: none).
        public var levels: [String]?

        public init(value: String, name: String? = nil, description: String? = nil, levels: [String]? = nil) {
            self.value = value
            self.name = name ?? value
            self.description = description
            self.levels = levels
        }
    }

    public var id: String
    public var name: String
    public var category: Category
    public var current: String?
    public var choices: [Choice]

    public init(id: String, name: String, category: Category, current: String?, choices: [Choice]) {
        self.id = id
        self.name = name
        self.category = category
        self.current = current
        self.choices = choices
    }
}

/// The agent asks before doing something: the panel shows a card with these choices.
public struct ChatPermissionRequest: Sendable, Hashable, Identifiable {
    public struct Option: Sendable, Hashable {
        public enum Kind: String, Sendable { case allowOnce = "allow_once", allowAlways = "allow_always", rejectOnce = "reject_once", rejectAlways = "reject_always" }
        public var id: String
        public var name: String
        public var kind: Kind

        public init(id: String, name: String, kind: Kind) {
            self.id = id
            self.name = name
            self.kind = kind
        }

        public var allows: Bool { kind == .allowOnce || kind == .allowAlways }
    }

    public var id: String
    public var toolCall: ChatToolCall
    public var options: [Option]

    public init(id: String, toolCall: ChatToolCall, options: [Option]) {
        self.id = id
        self.toolCall = toolCall
        self.options = options
    }

    /// The usual three choices, for agents whose protocol has only yes and no.
    public static func standardOptions() -> [Option] {
        [Option(id: "allow_once", name: "allow_once", kind: .allowOnce),
         Option(id: "allow_always", name: "allow_always", kind: .allowAlways),
         Option(id: "reject_once", name: "reject_once", kind: .rejectOnce)]
    }
}

/// The user's answer to a permission card.
public enum ChatPermissionAnswer: Sendable, Hashable {
    case allowOnce, allowForChat, reject
    /// The turn was stopped while the card was waiting.
    case cancelled
}

public struct ChatUsage: Codable, Sendable, Hashable {
    public var inputTokens: Int?
    public var outputTokens: Int?
    /// Tokens of context in use, and the window's size, when the agent says.
    public var contextUsed: Int?
    public var contextSize: Int?

    public init(inputTokens: Int? = nil, outputTokens: Int? = nil, contextUsed: Int? = nil, contextSize: Int? = nil) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.contextUsed = contextUsed
        self.contextSize = contextSize
    }
}

public enum ChatStopReason: String, Codable, Sendable {
    case endTurn = "end_turn", maxTokens = "max_tokens", maxTurns = "max_turn_requests", refusal, cancelled
}

/// Why the agent could not go on, and what the user can do about it.
public struct ChatFailure: Error, Sendable, Hashable {
    public enum Kind: String, Sendable {
        /// Sign in, choose a provider or model, start a service: `action` says how.
        case needsSetup
        case rateLimited, outOfCredits, modelUnavailable, refused
        /// The agent's command is missing or would not start.
        case notInstalled
        /// The agent ended or broke the protocol.
        case crashed
        case other
    }

    /// Something the panel offers as a button.
    public enum Action: Sendable, Hashable {
        /// Run this command in Terminal (sign in, set up).
        case terminal(command: [String], title: String)
        case openSettings
        case retry
    }

    public var kind: Kind
    public var message: String
    public var action: Action?

    public init(kind: Kind, message: String, action: Action? = nil) {
        self.kind = kind
        self.message = message
        self.action = action
    }
}

public enum ChatEvent: Sendable, Hashable {
    /// The agent's session is ready; `id` resumes it later.
    case sessionStarted(id: String)
    case messageChunk(String)
    case thoughtChunk(String)
    case toolCall(ChatToolCall)
    case toolCallUpdate(ChatToolCallPatch)
    case plan([ChatPlanEntry])
    case commands([ChatCommand])
    case configOptions([ChatConfigOption])
    case permission(ChatPermissionRequest)
    case usage(ChatUsage)
    /// A short status while nothing else shows progress ("正在连接 MCP").
    case status(String)
    case turnEnded(ChatStopReason)
    case failed(ChatFailure)
    /// Put in the stream by `ChatDriver.mark`: when it arrives, every event sent before it has been handled.
    case marker(String)
}

/// What the user sends: their words and the context Folio attaches.
public enum ChatPromptBlock: Sendable, Hashable {
    case text(String)
    /// A file the agent can read (context/P1 - ….md).
    case file(path: String, name: String)
    case image(data: Data, mimeType: String)
}

extension Array where Element == ChatPromptBlock {
    /// All of it as one text, for agents that take only text: files become a list of paths.
    var plainText: String {
        var text = compactMap { block -> String? in
            if case .text(let value) = block { return value }
            return nil
        }.joined(separator: "\n\n")
        let files = compactMap { block -> String? in
            if case .file(let path, let name) = block { return "- \(name): \(path)" }
            return nil
        }
        if !files.isEmpty { text += (text.isEmpty ? "" : "\n\n") + files.joined(separator: "\n") }
        return text
    }
}
