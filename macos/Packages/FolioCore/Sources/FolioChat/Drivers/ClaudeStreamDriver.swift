import Foundation
import FolioAgent
import FolioTranslate

/// Claude Code's own streaming protocol (what its SDK uses): `claude -p --input-format stream-json --output-format
/// stream-json` reads one user message per line and runs a turn for each; control requests go both ways (initialize,
/// interrupt, set_model from Folio; can_use_tool from Claude, because of `--permission-prompt-tool stdio`).
public final class ClaudeStreamDriver: ChatDriver, @unchecked Sendable {
    public var events: AsyncStream<ChatEvent> { sink.stream }

    private let setup: ChatSetup
    private let transport: ChatTransport
    private let sink = ChatEventSink()
    private let gate: ChatPermissionGate
    private let state = State()
    private var reader: Task<Void, Never>?

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var controls: [String: CheckedContinuation<JSONValue, Error>] = [:]
        var turnEnded: CheckedContinuation<ChatStopReason, Error>?
        var cancelled = false
        var sessionID: String?
        var models: [JSONValue] = []
        var model: String?
        var effort: String?
        /// Text and thinking already shown from stream events: the full message that follows is not shown again.
        var streamed = false
        var tools: [String: ChatToolCall] = [:]
        /// What the last request to the model held (its context), and that model.
        var context: (tokens: Int, model: String)?
        var closing = false

        func with<T>(_ body: (State) -> T) -> T { lock.withLock { body(self) } }
    }

    public init(setup: ChatSetup, transport: ChatTransport) {
        self.setup = setup
        self.transport = transport
        gate = ChatPermissionGate(access: setup.access, sink: sink)
        state.model = setup.model
        state.effort = setup.effort
    }

    public convenience init(setup: ChatSetup) throws {
        let launch = ChatLaunch(executable: setup.executable, arguments: ChatCatalog.entry(for: .claude).launchArguments(for: setup),
                                workingDirectory: setup.workingDirectory, environment: ChatCatalog.entry(for: setup.agent).launchEnvironment(for: setup))
        try self.init(setup: setup, transport: ChatProcess(launch))
    }

    /// `--mcp-config` takes the servers as JSON text.
    static func mcpConfig(_ servers: [ChatMCPServer]) -> String {
        var object: [String: JSONValue] = [:]
        for server in servers {
            object[server.name] = ["type": "stdio", "command": .string(server.command), "args": .array(server.arguments.map(JSONValue.string)),
                                   "env": .object(server.environment.mapValues(JSONValue.string))]
        }
        return JSONValue.object(["mcpServers": .object(object)]).encoded()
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
            info = try await control(["subtype": "initialize"])
        } catch {
            throw failure(error)
        }
        let models = info["models"]?.arrayValue ?? []
        state.with { $0.models = models }
        sink.send(.commands((info["commands"]?.arrayValue ?? []).compactMap { command in
            command["name"]?.stringValue.map { ChatCommand(name: $0, description: command["description"]?.stringValue ?? "", hint: command["argumentHint"]?.stringValue) }
        }))
        publishOptions()
        // Signed in nowhere: say so now, not after the first question.
        if info["account"]?["tokenSource"]?.stringValue == "none", info["account"]?["apiKeySource"] == nil {
            throw ChatFailure(kind: .needsSetup, message: String(localized: "Claude Code 尚未登录", bundle: .module),
                              action: .terminal(command: ["claude"], title: String(localized: "在终端中登录", bundle: .module)))
        }
        // The session id arrives with the first turn's init message; a resumed session already has its own.
        if let resume = setup.resumeID {
            state.with { $0.sessionID = resume }
            sink.send(.sessionStarted(id: resume))
        }
    }

    static func content(_ blocks: [ChatPromptBlock]) -> [JSONValue] {
        var content: [JSONValue] = []
        // Documents first, as Anthropic advises.
        for case .file(let path, let name) in blocks {
            guard let data = try? Data(contentsOf: URL(filePath: path)) else { continue }
            content.append(["type": "document", "title": .string(name),
                            "source": ["type": "base64", "media_type": "application/pdf", "data": .string(data.base64EncodedString())]])
        }
        let text = blocks.plainText
        if !text.isEmpty { content.append(["type": "text", "text": .string(text)]) }
        for case .image(let data, let mimeType) in blocks {
            content.append(["type": "image", "source": ["type": "base64", "media_type": .string(mimeType), "data": .string(data.base64EncodedString())]])
        }
        return content
    }

    public func prompt(_ blocks: [ChatPromptBlock]) async throws -> ChatStopReason {
        let message: JSONValue = ["type": "user", "message": ["role": "user", "content": .array(Self.content(blocks))]]
        return try await withCheckedThrowingContinuation { continuation in
            state.with { state in
                state.turnEnded = continuation
                state.cancelled = false
                state.streamed = false
            }
            do {
                try transport.send(message.wireLine)
            } catch {
                // Unless the agent's ending or close() has already ended the turn.
                let waiting = state.with { state -> CheckedContinuation<ChatStopReason, Error>? in
                    defer { state.turnEnded = nil }
                    return state.turnEnded
                }
                waiting?.resume(throwing: ChatFailures.ended(transport.diagnostics, agent: .claude))
            }
        }
    }

    public func cancel() async {
        state.with { $0.cancelled = true }
        await gate.cancelAll()
        _ = try? await control(["subtype": "interrupt"])
    }

    public func answer(permission id: String, with answer: ChatPermissionAnswer) async {
        await gate.answer(id, with: answer)
    }

    public func setOption(_ id: String, value: String) async -> Bool {
        if id == ACPDriver.legacyModelID {
            guard (try? await control(["subtype": "set_model", "model": .string(value)])) != nil else { return false }
            state.with { $0.model = value }
            publishOptions()
            return true
        }
        // The thinking level is given when Claude starts: the session is resumed with the new one.
        return false
    }

    /// (A version without it answers with an error.)
    public func setTitle(_ title: String) async -> Bool {
        (try? await control(["subtype": "rename_session", "title": .string(title), "source": "host"])) != nil
    }

    public func mark(_ id: String) { sink.send(.marker(id)) }

    public func close() async {
        state.with { $0.closing = true }
        await gate.cancelAll()
        reader?.cancel()
        transport.closeInput()
        transport.terminate()
        let (controls, turn) = state.with { state in
            defer { state.controls = [:]; state.turnEnded = nil }
            return (state.controls, state.turnEnded)
        }
        controls.values.forEach { $0.resume(throwing: RPCError.closed) }
        turn?.resume(returning: .cancelled)
        sink.finish()
    }

    // MARK: Control requests

    private func control(_ request: JSONValue) async throws -> JSONValue {
        let id = UUID().uuidString
        let message: JSONValue = ["type": "control_request", "request_id": .string(id), "request": request]
        return try await withCheckedThrowingContinuation { continuation in
            state.with { $0.controls[id] = continuation }
            do { try transport.send(message.wireLine) } catch {
                // Claude Code may have ended, or the chat closed, meanwhile: they answer every waiting request, this
                // one included, and a second answer would crash Folio. Only one nobody has taken is answered here.
                state.with { $0.controls.removeValue(forKey: id) }?.resume(throwing: RPCError.closed)
            }
        }
    }

    private func reply(_ requestID: String, _ response: JSONValue) {
        let message: JSONValue = ["type": "control_response", "response": ["subtype": "success", "request_id": .string(requestID), "response": response]]
        try? transport.send(message.wireLine)
    }

    // MARK: Claude → Folio

    private func receive(_ message: JSONValue) async {
        switch message["type"]?.stringValue {
        case "control_response":
            let response = message["response"] ?? .null
            guard let id = response["request_id"]?.stringValue,
                  let waiting = state.with({ $0.controls.removeValue(forKey: id) }) else { return }
            if response["subtype"]?.stringValue == "error" {
                waiting.resume(throwing: RPCError(code: -32603, message: response["error"]?.stringValue ?? "error"))
            } else {
                waiting.resume(returning: response["response"] ?? .null)
            }
        case "control_request":
            guard let id = message["request_id"]?.stringValue else { return }
            let request = message["request"] ?? .null
            if request["subtype"]?.stringValue == "can_use_tool" {
                Task { await self.askPermission(id, request) }
            } else {
                let error: JSONValue = ["type": "control_response", "response": ["subtype": "error", "request_id": .string(id), "error": "unsupported"]]
                try? transport.send(error.wireLine)
            }
        case "control_cancel_request":
            if let id = message["request_id"]?.stringValue { await gate.answer(id, with: .cancelled) }
        case "system":
            switch message["subtype"]?.stringValue {
            case "init":
                if let id = message["session_id"]?.stringValue, state.with({ $0.sessionID }) != id {
                    state.with { $0.sessionID = id }
                    sink.send(.sessionStarted(id: id))
                }
            case "commands_changed":
                sink.send(.commands((message["commands"]?.arrayValue ?? []).compactMap { command in
                    command["name"]?.stringValue.map { ChatCommand(name: $0, description: command["description"]?.stringValue ?? "", hint: command["argumentHint"]?.stringValue) }
                }))
            case "compact_boundary":
                sink.send(.status(String(localized: "已压缩上下文", bundle: .module)))
            default:
                break
            }
        case "stream_event":
            let event = message["event"] ?? .null
            guard event["type"]?.stringValue == "content_block_delta", message["parent_tool_use_id"] == nil || message["parent_tool_use_id"] == .null else { return }
            let delta = event["delta"] ?? .null
            switch delta["type"]?.stringValue {
            case "text_delta":
                if let text = delta["text"]?.stringValue { state.with { $0.streamed = true }; sink.send(.messageChunk(text)) }
            case "thinking_delta":
                if let text = delta["thinking"]?.stringValue { state.with { $0.streamed = true }; sink.send(.thoughtChunk(text)) }
            default:
                break
            }
        case "assistant":
            // Messages of a subagent (Task) are its own business: only its tool call shows.
            if let parent = message["parent_tool_use_id"], parent != .null { return }
            let streamed = state.with { state -> Bool in defer { state.streamed = false }; return state.streamed }
            if let usage = message["message"]?["usage"], let model = message["message"]?["model"]?.stringValue {
                let tokens = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens", "output_tokens"].reduce(0) { $0 + (usage[$1]?.intValue ?? 0) }
                if tokens > 0 { state.with { $0.context = (tokens, model) } }
            }
            for block in message["message"]?["content"]?.arrayValue ?? [] {
                switch block["type"]?.stringValue {
                case "text" where !streamed:
                    if let text = block["text"]?.stringValue { sink.send(.messageChunk(text)) }
                case "thinking" where !streamed:
                    if let text = block["thinking"]?.stringValue { sink.send(.thoughtChunk(text)) }
                case "tool_use":
                    toolUse(block)
                default:
                    break
                }
            }
        case "user":
            for block in message["message"]?["content"]?.arrayValue ?? [] where block["type"]?.stringValue == "tool_result" {
                guard let id = block["tool_use_id"]?.stringValue else { continue }
                let content = block["content"]
                let text = content?.stringValue ?? content?.arrayValue?.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
                sink.send(.toolCallUpdate(ChatToolCallPatch(id: id, status: block["is_error"]?.boolValue == true ? .failed : .completed, output: text)))
            }
        case "result":
            let (waiting, cancelled) = state.with { state -> (CheckedContinuation<ChatStopReason, Error>?, Bool) in
                defer { state.turnEnded = nil }
                return (state.turnEnded, state.cancelled)
            }
            let usage = message["usage"]
            // The window's size comes with the turn's totals, by model ("claude-opus-…", or with "[1m]" after it).
            let context = state.with { $0.context }
            var size: Int?
            if let context, case .object(let models)? = message["modelUsage"] {
                size = models.first { $0.key == context.model || $0.key.hasPrefix(context.model + "[") }?.value["contextWindow"]?.intValue
            }
            sink.send(.usage(ChatUsage(inputTokens: usage?["input_tokens"]?.intValue, outputTokens: usage?["output_tokens"]?.intValue,
                                       contextUsed: size == nil ? nil : context?.tokens, contextSize: size)))
            if cancelled {
                sink.send(.turnEnded(.cancelled))
                waiting?.resume(returning: .cancelled)
            } else if message["is_error"]?.boolValue == true {
                let text = message["result"]?.stringValue ?? message["errors"]?.stringList.joined(separator: "\n") ?? message["subtype"]?.stringValue ?? ""
                waiting?.resume(throwing: ChatFailures.from(text, agent: .claude))
            } else {
                let reason: ChatStopReason = message["subtype"]?.stringValue == "error_max_turns" ? .maxTurns : .endTurn
                sink.send(.turnEnded(reason))
                waiting?.resume(returning: reason)
            }
        default:
            break
        }
    }

    private func toolUse(_ block: JSONValue) {
        guard let id = block["id"]?.stringValue, let name = block["name"]?.stringValue else { return }
        let input = block["input"]
        if name == "TodoWrite" {
            let entries = (input?["todos"]?.arrayValue ?? []).compactMap { todo -> ChatPlanEntry? in
                guard let content = todo["content"]?.stringValue else { return nil }
                return ChatPlanEntry(content: content, status: ChatPlanEntry.Status(rawValue: todo["status"]?.stringValue ?? "") ?? .pending)
            }
            sink.send(.plan(entries))
            return
        }
        let call = ChatToolCall(id: id, title: Self.title(name, input), kind: Self.kind(name), status: .inProgress,
                                input: ToolInput.summary(input), locations: [input?["file_path"]?.stringValue].compactMap { $0 })
        state.with { $0.tools[id] = call }
        sink.send(.toolCall(call))
    }

    private func askPermission(_ requestID: String, _ request: JSONValue) async {
        let name = request["tool_name"]?.stringValue ?? ""
        let input = request["input"] ?? .object([:])
        let toolID = request["tool_use_id"]?.stringValue
        let call = toolID.flatMap { id in state.with { $0.tools[id] } }
            ?? ChatToolCall(id: toolID ?? requestID, title: Self.title(name, input), kind: Self.kind(name), input: ToolInput.summary(input))
        let answer = await gate.decide(ChatPermissionRequest(id: requestID, toolCall: call, options: ChatPermissionRequest.standardOptions()))
        switch answer {
        case .allowOnce, .allowForChat:
            reply(requestID, ["behavior": "allow", "updatedInput": input])
        case .reject:
            reply(requestID, ["behavior": "deny", "message": "The user declined this in Folio (the reading chat is read-only)."])
        case .cancelled:
            reply(requestID, ["behavior": "deny", "message": "Cancelled by the user.", "interrupt": true])
        }
    }

    static func kind(_ tool: String) -> ChatToolKind {
        switch tool {
        case "Read", "LS", "NotebookRead": .read
        case "Glob", "Grep", "ToolSearch": .search
        case "WebFetch", "WebSearch": .fetch
        case "Edit", "Write", "MultiEdit", "NotebookEdit": .edit
        case "Bash", "BashOutput", "KillShell": .execute
        case "Task", "Skill": .think
        default:
            // Folio's own library tools only read, unless they change the library.
            tool.hasPrefix("mcp__folio__") && FolioTools.readOnly.contains(String(tool.dropFirst("mcp__folio__".count))) ? .read : .other
        }
    }

    static func title(_ tool: String, _ input: JSONValue?) -> String {
        let detail = ToolInput.summary(input)
        switch tool {
        case "Read", "Edit", "Write", "MultiEdit":
            return "\(tool) \(URL(filePath: input?["file_path"]?.stringValue ?? "").lastPathComponent)"
        default:
            let name = tool.hasPrefix("mcp__") ? tool.split(separator: "__").dropFirst().joined(separator: " · ") : tool
            guard let detail, !detail.hasPrefix("{") else { return name }
            return "\(name) \(detail.prefix(120))"
        }
    }

    private func publishOptions() {
        let options = state.with { state -> [ChatConfigOption] in
            guard !state.models.isEmpty else { return [] }
            var options = [ChatConfigOption(id: ACPDriver.legacyModelID, name: "Model", category: .model, current: state.model ?? "default",
                                            choices: state.models.compactMap { model in
                                                model["value"]?.stringValue.map {
                                                    .init(value: $0, name: model["displayName"]?.stringValue, description: model["description"]?.stringValue,
                                                          levels: model["supportsEffort"]?.boolValue == false ? [] : model["supportedEffortLevels"]?.stringList)
                                                }
                                            })]
            let chosen = state.models.first { $0["value"]?.stringValue == (state.model ?? "default") }
            let levels = chosen?["supportedEffortLevels"]?.stringList ?? []
            if !levels.isEmpty {
                options.append(ChatConfigOption(id: ACPDriver.legacyEffortID, name: "Effort", category: .effort, current: state.effort,
                                                choices: levels.map { .init(value: $0) }))
            }
            return options
        }
        sink.send(.configOptions(options))
    }

    private func ended() {
        let (closing, controls, turn) = state.with { state in
            defer { state.controls = [:]; state.turnEnded = nil }
            return (state.closing, state.controls, state.turnEnded)
        }
        if closing {
            // close() may find nothing left to answer: whoever takes what waits answers it, or it would wait forever.
            controls.values.forEach { $0.resume(throwing: RPCError.closed) }
            turn?.resume(returning: .cancelled)
            return
        }
        let failure = ChatFailures.ended(transport.diagnostics, agent: .claude)
        controls.values.forEach { $0.resume(throwing: failure) }
        if let turn { turn.resume(throwing: failure) } else { sink.send(.failed(failure)) }
    }

    private func failure(_ error: Error) -> ChatFailure {
        if let failure = error as? ChatFailure { return failure }
        if (error as? RPCError) == RPCError.closed { return ChatFailures.ended(transport.diagnostics, agent: .claude) }
        return ChatFailures.from(error.localizedDescription, agent: .claude)
    }
}

/// Folio's MCP tools that only read (the rest change the library, or the memory, and always ask).
enum FolioTools {
    static let readOnly: Set<String> = ["search_library", "list_items", "list_collections", "get_item", "read_fulltext", "view_page", "get_annotations",
                                        "get_note", "get_memory", "format_citations", "export_references", "find_pdf2zh_next", "get_reader_state", "go_to_page"]
}
