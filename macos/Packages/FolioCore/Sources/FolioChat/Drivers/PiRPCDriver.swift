import Foundation
import FolioAgent
import FolioTranslate

/// `pi --mode rpc`: JSON commands on stdin (each with an id, answered by a `response` record) and session events on
/// stdout; a turn is over at `agent_settled`. pi never asks before a tool runs, so read-only is the launch option that
/// leaves it only its reading tools.
public final class PiRPCDriver: ChatDriver, @unchecked Sendable {
    public var events: AsyncStream<ChatEvent> { sink.stream }

    private let setup: ChatSetup
    private let transport: ChatTransport
    private let sink = ChatEventSink()
    private let gate: ChatPermissionGate
    private let state = State()
    private var reader: Task<Void, Never>?

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var responses: [String: CheckedContinuation<JSONValue, Error>] = [:]
        var turnEnded: CheckedContinuation<ChatStopReason, Error>?
        var lastError: String?
        var models: [JSONValue] = []
        var model: String?
        var levels: [String] = []
        var level: String?
        var closing = false

        func with<T>(_ body: (State) -> T) -> T { lock.withLock { body(self) } }
    }

    /// Where pi keeps this chat's sessions: inside the chat's own folder, so they go when the chat goes.
    public static func sessionFolder(_ workingDirectory: URL) -> URL {
        workingDirectory.appending(path: ".pi-sessions", directoryHint: .isDirectory)
    }

    public init(setup: ChatSetup, transport: ChatTransport) {
        self.setup = setup
        self.transport = transport
        gate = ChatPermissionGate(access: setup.access, sink: sink)
    }

    public convenience init(setup: ChatSetup) throws {
        try? FileManager.default.createDirectory(at: Self.sessionFolder(setup.workingDirectory), withIntermediateDirectories: true)
        let launch = ChatLaunch(executable: setup.executable, arguments: ChatCatalog.entry(for: .pi).launchArguments(for: setup),
                                workingDirectory: setup.workingDirectory, environment: ChatCatalog.entry(for: setup.agent).launchEnvironment(for: setup))
        try self.init(setup: setup, transport: ChatProcess(launch))
    }

    public func start() async throws {
        let lines = transport.lines
        reader = Task { [weak self] in
            for await line in lines {
                guard let self, let message = try? JSONValue.decode(line) else { continue }
                await self.receive(message)
            }
            self?.ended()
        }
        let info: JSONValue
        do {
            info = try await command("get_state")
        } catch {
            throw failure(error)
        }
        let models = (try? await command("get_available_models"))?["models"]?.arrayValue ?? []
        let levels = (try? await command("get_available_thinking_levels"))?["levels"]?.stringList ?? []
        state.with { state in
            state.models = models
            state.model = Self.reference(info["model"])
            state.levels = levels
            state.level = info["thinkingLevel"]?.stringValue
        }
        if let commands = try? await command("get_commands") {
            sink.send(.commands((commands["commands"]?.arrayValue ?? []).compactMap { command in
                command["name"]?.stringValue.map { ChatCommand(name: $0, description: command["description"]?.stringValue ?? "") }
            }))
        }
        publishOptions()
        if info["model"] == nil || info["model"] == .null {
            throw ChatFailure(kind: .needsSetup, message: String(localized: "pi 还没有选择模型", bundle: .module),
                              action: .terminal(command: ["pi"], title: String(localized: "在终端中设置", bundle: .module)))
        }
        sink.send(.sessionStarted(id: info["sessionId"]?.stringValue ?? setup.resumeID ?? UUID().uuidString))
    }

    /// "provider/id", as `--model` and Folio's options name a model.
    static func reference(_ model: JSONValue?) -> String? {
        guard let id = model?["id"]?.stringValue else { return nil }
        return model?["provider"]?.stringValue.map { "\($0)/\(id)" } ?? id
    }

    public func prompt(_ blocks: [ChatPromptBlock]) async throws -> ChatStopReason {
        var params: [String: JSONValue] = ["message": .string(blocks.plainText)]
        let images = blocks.compactMap { block -> JSONValue? in
            guard case .image(let data, let mimeType) = block else { return nil }
            return ["type": "image", "data": .string(data.base64EncodedString()), "mimeType": .string(mimeType)]
        }
        if !images.isEmpty { params["images"] = .array(images) }
        let request = JSONValue.object(params)
        return try await withCheckedThrowingContinuation { continuation in
            state.with { state in
                state.turnEnded = continuation
                state.lastError = nil
            }
            Task {
                do {
                    let result = try await command("prompt", request)
                    if result["disposition"]?.stringValue == "handled" { finishTurn(.endTurn) }
                } catch {
                    let waiting = state.with { state -> CheckedContinuation<ChatStopReason, Error>? in
                        defer { state.turnEnded = nil }
                        return state.turnEnded
                    }
                    waiting?.resume(throwing: failure(error))
                }
            }
        }
    }

    public func cancel() async {
        await gate.cancelAll()
        _ = try? await command("abort")
    }

    public func answer(permission id: String, with answer: ChatPermissionAnswer) async {
        await gate.answer(id, with: answer)
    }

    /// The thinking levels pi offers for a model, by pi's own rule (pi-ai getSupportedThinkingLevels): none but off
    /// without reasoning; a level its thinkingLevelMap sets to null is not offered; xhigh and max only when it maps them.
    static func thinkingLevels(of model: JSONValue) -> [String] {
        guard model["reasoning"]?.boolValue == true else { return [] }
        let map = model["thinkingLevelMap"]
        return ["off", "minimal", "low", "medium", "high", "xhigh", "max"].filter { level in
            let mapped = map?[level]
            if mapped == .null { return false }
            if level == "xhigh" || level == "max" { return mapped != nil }
            return true
        }
    }

    public func setOption(_ id: String, value: String) async -> Bool {
        if id == ACPDriver.legacyModelID {
            let parts = value.split(separator: "/", maxSplits: 1).map(String.init)
            let params: JSONValue = parts.count == 2 ? ["provider": .string(parts[0]), "modelId": .string(parts[1])] : ["modelId": .string(value)]
            guard (try? await command("set_model", params)) != nil else { return false }
            state.with { $0.model = value }
        } else {
            guard (try? await command("set_thinking_level", ["level": .string(value)])) != nil else { return false }
            state.with { $0.level = value }
        }
        publishOptions()
        return true
    }

    public func mark(_ id: String) { sink.send(.marker(id)) }

    public func close() async {
        state.with { $0.closing = true }
        await gate.cancelAll()
        reader?.cancel()
        // pi ends in order when its stdin closes.
        transport.closeInput()
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [transport] in transport.terminate() }
        let (responses, turn) = state.with { state in
            defer { state.responses = [:]; state.turnEnded = nil }
            return (state.responses, state.turnEnded)
        }
        responses.values.forEach { $0.resume(throwing: RPCError.closed) }
        turn?.resume(returning: .cancelled)
        sink.finish()
    }

    // MARK: Commands

    private func command(_ type: String, _ params: JSONValue = .object([:])) async throws -> JSONValue {
        let id = UUID().uuidString
        var object: [String: JSONValue] = ["id": .string(id), "type": .string(type)]
        if case .object(let extra) = params { object.merge(extra) { _, new in new } }
        return try await withCheckedThrowingContinuation { continuation in
            state.with { $0.responses[id] = continuation }
            do { try transport.send(JSONValue.object(object).wireLine) } catch {
                // pi may have ended, or the chat closed, meanwhile: they answer every waiting command, this one
                // included, and a second answer would crash Folio. Only one nobody has taken is answered here.
                state.with { $0.responses.removeValue(forKey: id) }?.resume(throwing: RPCError.closed)
            }
        }
    }

    private func finishTurn(_ reason: ChatStopReason) {
        let waiting = state.with { state -> CheckedContinuation<ChatStopReason, Error>? in
            defer { state.turnEnded = nil }
            return state.turnEnded
        }
        sink.send(.turnEnded(reason))
        waiting?.resume(returning: reason)
    }

    // MARK: pi → Folio

    private func receive(_ message: JSONValue) async {
        switch message["type"]?.stringValue {
        case "response":
            guard let id = message["id"]?.stringValue, let waiting = state.with({ $0.responses.removeValue(forKey: id) }) else { return }
            if message["success"]?.boolValue == false {
                waiting.resume(throwing: RPCError(code: -32603, message: message["error"]?.stringValue ?? "error"))
            } else {
                waiting.resume(returning: message["data"] ?? .null)
            }
        case "message_update":
            let event = message["assistantMessageEvent"] ?? .null
            switch event["type"]?.stringValue {
            case "text_delta": if let delta = event["delta"]?.stringValue { sink.send(.messageChunk(delta)) }
            case "thinking_delta": if let delta = event["delta"]?.stringValue { sink.send(.thoughtChunk(delta)) }
            default: break
            }
        case "message_end":
            let message = message["message"] ?? .null
            if message["role"]?.stringValue == "assistant", message["stopReason"]?.stringValue == "error" {
                state.with { $0.lastError = message["errorMessage"]?.stringValue ?? "error" }
            }
        case "tool_execution_start":
            guard let id = message["toolCallId"]?.stringValue else { return }
            let name = message["toolName"]?.stringValue ?? ""
            let input = message["args"]
            let detail = ToolInput.summary(input)
            sink.send(.toolCall(ChatToolCall(id: id, title: detail.map { "\(name) \($0.prefix(120))" } ?? name, kind: Self.kind(name),
                                             status: .inProgress, input: detail)))
        case "tool_execution_end":
            guard let id = message["toolCallId"]?.stringValue else { return }
            let text = message["result"]?["content"]?.arrayValue?.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
            sink.send(.toolCallUpdate(ChatToolCallPatch(id: id, status: message["isError"]?.boolValue == true ? .failed : .completed, output: text)))
        case "auto_retry_start":
            if let text = message["errorMessage"]?.stringValue { sink.send(.status(text)) }
        case "compaction_start":
            sink.send(.status(String(localized: "正在压缩上下文", bundle: .module)))
        case "agent_settled":
            if let error = state.with({ $0.lastError }), message["aborted"]?.boolValue != true {
                let waiting = state.with { state -> CheckedContinuation<ChatStopReason, Error>? in
                    defer { state.turnEnded = nil }
                    return state.turnEnded
                }
                waiting?.resume(throwing: ChatFailures.from(error, agent: .pi))
            } else {
                finishTurn(message["aborted"]?.boolValue == true ? .cancelled : .endTurn)
            }
        case "extension_ui_request":
            await extensionRequest(message)
        default:
            break
        }
    }

    /// An extension's dialog: a confirmation becomes a permission card; other dialogs are declined (the panel has no
    /// place for an extension's own forms).
    private func extensionRequest(_ message: JSONValue) async {
        guard let id = message["id"]?.stringValue else { return }
        switch message["method"]?.stringValue {
        case "confirm":
            let title = [message["title"]?.stringValue, message["message"]?.stringValue].compactMap { $0 }.joined(separator: " — ")
            let call = ChatToolCall(id: id, title: title, kind: .other)
            let answer = await gate.decide(ChatPermissionRequest(id: id, toolCall: call, options: ChatPermissionRequest.standardOptions()))
            let allowed = answer == .allowOnce || answer == .allowForChat
            try? transport.send(JSONValue.object(["type": "extension_ui_response", "id": .string(id), "confirmed": .bool(allowed)]).wireLine)
        case "select", "input", "editor":
            try? transport.send(JSONValue.object(["type": "extension_ui_response", "id": .string(id), "cancelled": true]).wireLine)
        case "notify":
            if let text = message["message"]?.stringValue { sink.send(.status(AgentRuntime.stripANSI(text))) }
        default:
            break
        }
    }

    static func kind(_ tool: String) -> ChatToolKind {
        switch tool {
        case "read", "ls": .read
        case "grep", "find": .search
        case "edit", "write": .edit
        case "bash": .execute
        default: tool.hasPrefix("web") ? .fetch : .other
        }
    }

    private func publishOptions() {
        let options = state.with { state -> [ChatConfigOption] in
            var options: [ChatConfigOption] = []
            if !state.models.isEmpty {
                options.append(ChatConfigOption(id: ACPDriver.legacyModelID, name: "Model", category: .model, current: state.model,
                                                choices: state.models.compactMap { model in
                                                    Self.reference(model).map { .init(value: $0, name: model["name"]?.stringValue, levels: Self.thinkingLevels(of: model)) }
                                                }))
            }
            if !state.levels.isEmpty {
                options.append(ChatConfigOption(id: ACPDriver.legacyEffortID, name: "Effort", category: .effort, current: state.level,
                                                choices: state.levels.map { .init(value: $0) }))
            }
            return options
        }
        sink.send(.configOptions(options))
    }

    private func ended() {
        let (closing, responses, turn) = state.with { state in
            defer { state.responses = [:]; state.turnEnded = nil }
            return (state.closing, state.responses, state.turnEnded)
        }
        if closing {
            // close() may find nothing left to answer: whoever takes what waits answers it, or it would wait forever.
            responses.values.forEach { $0.resume(throwing: RPCError.closed) }
            turn?.resume(returning: .cancelled)
            return
        }
        let failure = ChatFailures.ended(transport.diagnostics, agent: .pi)
        responses.values.forEach { $0.resume(throwing: failure) }
        if let turn { turn.resume(throwing: failure) } else { sink.send(.failed(failure)) }
    }

    private func failure(_ error: Error) -> ChatFailure {
        if let failure = error as? ChatFailure { return failure }
        if (error as? RPCError) == RPCError.closed { return ChatFailures.ended(transport.diagnostics, agent: .pi) }
        return ChatFailures.from(error.localizedDescription, agent: .pi)
    }
}
