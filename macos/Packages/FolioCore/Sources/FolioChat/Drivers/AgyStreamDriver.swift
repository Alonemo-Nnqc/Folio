import Foundation
import FolioAgent
import FolioTranslate

/// Starts an agent process; tests hand in scripted ones.
public typealias ChatTransportFactory = @Sendable (ChatLaunch) throws -> ChatTransport

/// Antigravity's print mode with stream-json (agy 1.5): input records `{"event":"user","message":{"content":…}}`,
/// output `init` / `step_update` / `result`. It has no interrupt and no permission callback: stopping ends the process
/// (the next message resumes the conversation), and read-only is plan mode.
public final class AgyStreamDriver: ChatDriver, @unchecked Sendable {
    public var events: AsyncStream<ChatEvent> { sink.stream }

    private let setup: ChatSetup
    private let makeTransport: ChatTransportFactory
    private let sink = ChatEventSink()
    private let state = State()

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var transport: ChatTransport?
        var reader: Task<Void, Never>?
        var conversationID: String?
        var started: CheckedContinuation<Void, Error>?
        var turnEnded: CheckedContinuation<ChatStopReason, Error>?
        /// Tool steps already shown, by step index.
        var steps: Set<Int> = []
        var stopping = false
        var closing = false

        func with<T>(_ body: (State) -> T) -> T { lock.withLock { body(self) } }
    }

    public init(setup: ChatSetup, makeTransport: @escaping ChatTransportFactory = { try ChatProcess($0) }) {
        self.setup = setup
        self.makeTransport = makeTransport
        state.conversationID = setup.resumeID
    }

    public func start() async throws {
        try launch()
        // agy says `init` only when the first message arrives; a resumed conversation is known already.
        if let id = state.with({ $0.conversationID }) { sink.send(.sessionStarted(id: id)) }
    }

    private func launch() throws {
        var setup = self.setup
        setup.resumeID = state.with { $0.conversationID }
        let launch = ChatLaunch(executable: setup.executable, arguments: ChatCatalog.entry(for: .antigravity).launchArguments(for: setup),
                                workingDirectory: setup.workingDirectory, environment: ChatCatalog.entry(for: setup.agent).launchEnvironment(for: setup))
        let transport: ChatTransport
        do { transport = try makeTransport(launch) } catch {
            throw ChatFailure(kind: .notInstalled, message: error.localizedDescription)
        }
        let lines = transport.lines
        let reader = Task { [weak self] in
            for await line in lines {
                guard let self, let message = try? JSONValue.decode(line) else { continue }
                self.receive(message)
            }
            self?.ended(transport)
        }
        state.with { state in
            state.transport = transport
            state.reader = reader
            state.stopping = false
        }
    }

    public func prompt(_ blocks: [ChatPromptBlock]) async throws -> ChatStopReason {
        if state.with({ $0.transport == nil }) { try launch() }
        let message: JSONValue = ["event": "user", "message": ["content": .string(blocks.plainText)]]
        return try await withCheckedThrowingContinuation { continuation in
            let transport = state.with { state -> ChatTransport? in
                state.turnEnded = continuation
                state.steps = []
                return state.transport
            }
            do {
                guard let transport else { throw ChatTransportError(message: "no agent") }
                try transport.send(message.wireLine)
            } catch {
                // Unless the agent's ending, cancel() or close() has already ended the turn.
                let waiting = state.with { state -> CheckedContinuation<ChatStopReason, Error>? in
                    defer { state.turnEnded = nil }
                    return state.turnEnded
                }
                waiting?.resume(throwing: ChatFailures.ended("", agent: .antigravity))
            }
        }
    }

    /// agy cannot stop a turn: the process ends, and the next message continues the conversation in a new one.
    public func cancel() async {
        let (transport, waiting) = state.with { state -> (ChatTransport?, CheckedContinuation<ChatStopReason, Error>?) in
            state.stopping = true
            defer { state.turnEnded = nil; state.transport = nil }
            return (state.transport, state.turnEnded)
        }
        transport?.terminate()
        sink.send(.turnEnded(.cancelled))
        waiting?.resume(returning: .cancelled)
    }

    public func answer(permission id: String, with answer: ChatPermissionAnswer) async {}

    public func setOption(_ id: String, value: String) async -> Bool { false }

    public func mark(_ id: String) { sink.send(.marker(id)) }

    public func close() async {
        let transport = state.with { state -> ChatTransport? in
            state.closing = true
            state.reader?.cancel()
            return state.transport
        }
        transport?.closeInput()
        transport?.terminate()
        let waiting = state.with { state in defer { state.turnEnded = nil }; return state.turnEnded }
        waiting?.resume(returning: .cancelled)
        sink.finish()
    }

    private func receive(_ message: JSONValue) {
        switch message["event"]?.stringValue {
        case "init":
            if let id = message["conversation_id"]?.stringValue, state.with({ $0.conversationID }) != id {
                state.with { $0.conversationID = id }
                sink.send(.sessionStarted(id: id))
            }
        case "step_update":
            let step = message["step_update"] ?? .null
            let index = step["step_index"]?.intValue ?? -1
            switch step["step_type"]?.stringValue {
            case "agent_response":
                if let text = step["thinking_delta"]?.stringValue, !text.isEmpty { sink.send(.thoughtChunk(text)) }
                if let text = step["text_delta"]?.stringValue, !text.isEmpty { sink.send(.messageChunk(text)) }
            case "tool":
                let name = step["tool_name"]?.stringValue ?? step["tool_info"]?["name"]?.stringValue ?? ""
                let id = "step-\(index)"
                let done = step["state"]?.stringValue == "DONE"
                let output = step["tool_info"]?["output"]?.stringValue
                if state.with({ $0.steps.insert(index).inserted }) {
                    let parameters = step["tool_info"]?["parameters"]
                    let detail = ToolInput.summary(parameters)
                    sink.send(.toolCall(ChatToolCall(id: id, title: Self.title(name, detail), kind: Self.kind(name),
                                                     status: done ? .completed : .inProgress, input: detail,
                                                     output: ChatToolCall.shortened(output))))
                } else if done {
                    sink.send(.toolCallUpdate(ChatToolCallPatch(id: id, status: step["error"] != nil ? .failed : .completed, output: output)))
                }
            default:
                break
            }
        case "result":
            let result = message["result"] ?? .null
            let waiting = state.with { state in defer { state.turnEnded = nil }; return state.turnEnded }
            if let usage = result["usage"] {
                sink.send(.usage(ChatUsage(inputTokens: usage["input_tokens"]?.intValue, outputTokens: usage["output_tokens"]?.intValue)))
            }
            if result["status"]?.stringValue == "ERROR" {
                waiting?.resume(throwing: ChatFailures.from(result["error"]?.stringValue ?? "", agent: .antigravity))
            } else {
                sink.send(.turnEnded(.endTurn))
                waiting?.resume(returning: .endTurn)
            }
        default:
            break
        }
    }

    private func ended(_ transport: ChatTransport) {
        let (current, stopping, closing, waiting) = state.with { state -> (Bool, Bool, Bool, CheckedContinuation<ChatStopReason, Error>?) in
            let current = state.transport === transport
            if current { state.transport = nil }
            defer { if current { state.turnEnded = nil } }
            return (current, state.stopping, state.closing, current ? state.turnEnded : nil)
        }
        guard current else { return }
        if stopping || closing {
            // close() or cancel() may find nothing left to answer: whoever takes the turn ends it.
            waiting?.resume(returning: .cancelled)
            return
        }
        let failure = ChatFailures.ended(transport.diagnostics, agent: .antigravity)
        if let waiting { waiting.resume(throwing: failure) }
        // Between turns an ended process is no failure: the next message starts it again.
    }

    static func kind(_ tool: String) -> ChatToolKind {
        let name = tool.lowercased()
        if name.contains("write") || name.contains("replace") || name.contains("edit") || name.contains("delete") { return .edit }
        if name.contains("command") || name.contains("terminal") || name.hasPrefix("run_") { return .execute }
        if name.contains("search") || name.contains("grep") || name.contains("find") { return .search }
        if name.contains("read") || name.contains("view") || name.contains("list") { return .read }
        if name.contains("url") || name.contains("web") || name.hasPrefix("browser") { return .fetch }
        return .other
    }

    static func title(_ tool: String, _ detail: String?) -> String {
        guard let detail, !detail.hasPrefix("{") else { return tool }
        let shown = detail.hasPrefix("/") ? URL(filePath: detail).lastPathComponent : String(detail.prefix(120))
        return "\(tool) \(shown)"
    }
}

/// One process per message, for agents without a session protocol (dsh's headless profile, amp without its ACP
/// adapter). The conversation so far goes with each message.
public final class OneShotDriver: ChatDriver, @unchecked Sendable {
    public var events: AsyncStream<ChatEvent> { sink.stream }

    private let setup: ChatSetup
    private let makeTransport: ChatTransportFactory
    private let sink = ChatEventSink()
    private let lock = NSLock()
    private var history: [ChatHistoryTurn]
    private var running: ChatTransport?
    private var cancelled = false

    public init(setup: ChatSetup, makeTransport: @escaping ChatTransportFactory = { try ChatProcess($0) }) {
        self.setup = setup
        self.makeTransport = makeTransport
        history = setup.history
    }

    public func start() async throws {
        sink.send(.sessionStarted(id: setup.resumeID ?? UUID().uuidString))
    }

    /// Characters of earlier conversation sent along: the most recent turns that fit.
    static let historyLimit = 12_000

    static func message(_ text: String, after history: [ChatHistoryTurn]) -> String {
        guard !history.isEmpty else { return text }
        var kept: [String] = []
        var size = 0
        for turn in history.reversed() {
            let entry = "User: \(turn.user)\n\nAssistant: \(turn.assistant)"
            guard size + entry.count <= historyLimit || kept.isEmpty else { break }
            kept.insert(entry, at: 0)
            size += entry.count
        }
        return "Earlier in this conversation:\n\n" + kept.joined(separator: "\n\n---\n\n") + "\n\n---\n\nThe user now says:\n\n" + text
    }

    public func prompt(_ blocks: [ChatPromptBlock]) async throws -> ChatStopReason {
        let text = blocks.plainText
        let message = lock.withLock { Self.message(text, after: history) }
        let launch = ChatLaunch(executable: setup.executable,
                                arguments: ChatCatalog.entry(for: setup.agent).launchArguments(for: setup) + [message],
                                workingDirectory: setup.workingDirectory, environment: ChatCatalog.entry(for: setup.agent).launchEnvironment(for: setup))
        let transport: ChatTransport
        do { transport = try makeTransport(launch) } catch {
            throw ChatFailure(kind: .notInstalled, message: error.localizedDescription)
        }
        lock.withLock {
            running = transport
            cancelled = false
        }
        transport.closeInput()
        sink.send(.status(String(localized: "正在思考…", bundle: .module)))
        var answer = ""
        for await line in transport.lines {
            let chunk = String(decoding: line, as: UTF8.self) + "\n"
            answer += chunk
            sink.send(.messageChunk(AgentRuntime.stripANSI(chunk)))
        }
        let wasCancelled = lock.withLock { () -> Bool in
            running = nil
            return cancelled
        }
        if wasCancelled {
            sink.send(.turnEnded(.cancelled))
            return .cancelled
        }
        let reply = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if reply.isEmpty {
            throw ChatFailures.ended(transport.diagnostics, agent: setup.agent)
        }
        lock.withLock { history.append(ChatHistoryTurn(user: text, assistant: reply)) }
        sink.send(.turnEnded(.endTurn))
        return .endTurn
    }

    public func cancel() async {
        let transport = lock.withLock { () -> ChatTransport? in
            cancelled = true
            return running
        }
        transport?.terminate()
    }

    public func answer(permission id: String, with answer: ChatPermissionAnswer) async {}

    public func setOption(_ id: String, value: String) async -> Bool { false }

    public func mark(_ id: String) { sink.send(.marker(id)) }

    public func close() async {
        await cancel()
        sink.finish()
    }
}
