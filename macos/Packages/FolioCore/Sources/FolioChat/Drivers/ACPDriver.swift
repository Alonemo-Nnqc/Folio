import Foundation
import FolioAgent
import FolioTranslate

/// Agent Client Protocol (agentclientprotocol.com, protocol version 1): initialize → session/new (or resume / load)
/// → session/prompt with session/update notifications; the agent asks Folio for permission and to read files.
public final class ACPDriver: ChatDriver, @unchecked Sendable {
    public var events: AsyncStream<ChatEvent> { sink.stream }

    private let setup: ChatSetup
    private let transport: ChatTransport
    private let peer: JSONRPCPeer
    private let sink = ChatEventSink()
    private let gate: ChatPermissionGate
    private let state = State()

    /// What the agent told Folio, kept across calls.
    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var _sessionID: String?
        private var _options: [ChatConfigOption] = []
        /// Models from the older `models` field (agents without config options), with their thinking levels.
        private var _models: JSONValue?
        private var _replaying = false
        private var _embedsFiles = false
        private var _authMethods: [JSONValue] = []
        private var _closing = false
        private var _userCancelled = false
        /// Tool calls seen in updates: a permission request may name only the id (CodeBuddy).
        private var _tools: [String: ChatToolCall] = [:]

        var sessionID: String? { get { lock.withLock { _sessionID } } set { lock.withLock { _sessionID = newValue } } }
        var options: [ChatConfigOption] { get { lock.withLock { _options } } set { lock.withLock { _options = newValue } } }
        var models: JSONValue? { get { lock.withLock { _models } } set { lock.withLock { _models = newValue } } }
        var replaying: Bool { get { lock.withLock { _replaying } } set { lock.withLock { _replaying = newValue } } }
        /// The agent takes documents inside a message (`embeddedContext`).
        var embedsFiles: Bool { get { lock.withLock { _embedsFiles } } set { lock.withLock { _embedsFiles = newValue } } }
        var authMethods: [JSONValue] { get { lock.withLock { _authMethods } } set { lock.withLock { _authMethods = newValue } } }
        var closing: Bool { get { lock.withLock { _closing } } set { lock.withLock { _closing = newValue } } }
        var userCancelled: Bool { get { lock.withLock { _userCancelled } } set { lock.withLock { _userCancelled = newValue } } }
        func tool(_ id: String) -> ChatToolCall? { lock.withLock { _tools[id] } }
        func remember(_ call: ChatToolCall) { lock.withLock { _tools[call.id] = call } }
        func patch(_ patch: ChatToolCallPatch) { lock.withLock { if let call = _tools[patch.id] { _tools[patch.id] = patch.applied(to: call) } } }
    }

    public init(setup: ChatSetup, transport: ChatTransport) {
        self.setup = setup
        self.transport = transport
        peer = JSONRPCPeer(transport: transport)
        gate = ChatPermissionGate(access: setup.access, sink: sink)
    }

    /// Starts the agent's command as the catalog says.
    public convenience init(setup: ChatSetup) throws {
        let launch = ChatLaunch(executable: setup.executable, arguments: ChatCatalog.entry(for: setup.agent).launchArguments(for: setup),
                                workingDirectory: setup.workingDirectory, environment: ChatCatalog.entry(for: setup.agent).launchEnvironment(for: setup))
        try self.init(setup: setup, transport: ChatProcess(launch))
    }

    public func start() async throws {
        await peer.start(onRequest: { [weak self] method, params in
            guard let self else { throw RPCError.closed }
            return try await self.handleRequest(method, params)
        }, onNotification: { [weak self] method, params in
            await self?.handleNotification(method, params)
        }, onEnd: { [weak self] in
            guard let self, !self.state.closing else { return }
            self.sink.send(.failed(ChatFailures.ended(self.transport.diagnostics, agent: self.setup.agent)))
        })

        let initialized: JSONValue
        do {
            initialized = try await peer.request("initialize", [
                "protocolVersion": 1,
                "clientCapabilities": ["fs": ["readTextFile": true, "writeTextFile": false], "terminal": false],
                "clientInfo": ["name": "folio", "title": "Folio", "version": .string(Self.folioVersion)],
            ])
        } catch {
            throw failure(error)
        }
        state.authMethods = initialized["authMethods"]?.arrayValue ?? []
        let capabilities = initialized["agentCapabilities"] ?? .null
        state.embedsFiles = capabilities["promptCapabilities"]?["embeddedContext"]?.boolValue == true

        let servers = JSONValue.array(setup.mcpServers.map { server in
            ["name": .string(server.name), "command": .string(server.command), "args": .array(server.arguments.map(JSONValue.string)),
             "env": .array(server.environment.sorted { $0.key < $1.key }.map { ["name": .string($0.key), "value": .string($0.value)] })]
        })
        let cwd = JSONValue.string(setup.workingDirectory.path)
        var session: JSONValue?
        if let resumeID = setup.resumeID {
            // `session/resume` continues without replaying; `session/load` replays the history, which Folio already shows.
            if capabilities["sessionCapabilities"]?["resume"] != nil {
                session = try? await peer.request("session/resume", ["sessionId": .string(resumeID), "cwd": cwd, "mcpServers": servers])
            } else if capabilities["loadSession"]?.boolValue == true {
                state.replaying = true
                session = try? await peer.request("session/load", ["sessionId": .string(resumeID), "cwd": cwd, "mcpServers": servers])
                await peer.drainNotifications()
                state.replaying = false
            }
            if session != nil, session?["sessionId"] == nil { session = session.map(Self.with(sessionID: resumeID)) }
        }
        if session == nil {
            do {
                session = try await peer.request("session/new", ["cwd": cwd, "mcpServers": servers])
            } catch {
                throw failure(error)
            }
        }
        guard let session, let id = session["sessionId"]?.stringValue else {
            throw ChatFailure(kind: .crashed, message: String(localized: "智能体没有创建会话", bundle: .module), action: .retry)
        }
        state.sessionID = id
        absorbOptions(from: session)
        sink.send(.sessionStarted(id: id))
        await applyRequestedOptions()
    }

    private static func with(sessionID: String) -> (JSONValue) -> JSONValue {
        { value in
            guard case .object(var object) = value else { return ["sessionId": .string(sessionID)] }
            object["sessionId"] = .string(sessionID)
            return .object(object)
        }
    }

    /// The model and level the user chose, for agents that take them only through the protocol.
    private func applyRequestedOptions() async {
        for (category, wanted) in [(ChatConfigOption.Category.model, setup.model), (.effort, setup.effort)] {
            guard let wanted, !wanted.isEmpty, let option = state.options.first(where: { $0.category == category }),
                  option.current != wanted, option.choices.contains(where: { $0.value == wanted }) || Self.modelAndLevel(wanted, in: option) != nil else { continue }
            _ = await setOption(option.id, value: wanted)
        }
    }

    /// Documents: whole where the agent takes them in a message, else as links to their files.
    static func content(_ blocks: [ChatPromptBlock], embedding: Bool) -> JSONValue {
        .array(blocks.map { block -> JSONValue in
            switch block {
            case .text(let text): return ["type": "text", "text": .string(text)]
            case .file(let path, let name):
                let url = URL(filePath: path)
                if embedding, let data = try? Data(contentsOf: url) {
                    return ["type": "resource", "resource": ["uri": .string(url.absoluteString), "mimeType": "application/pdf",
                                                             "blob": .string(data.base64EncodedString())]]
                }
                return ["type": "resource_link", "uri": .string(url.absoluteString), "name": .string(name), "mimeType": "application/pdf"]
            case .image(let data, let mimeType): return ["type": "image", "data": .string(data.base64EncodedString()), "mimeType": .string(mimeType)]
            }
        })
    }

    public func prompt(_ blocks: [ChatPromptBlock]) async throws -> ChatStopReason {
        guard let id = state.sessionID else { throw ChatFailure(kind: .crashed, message: String(localized: "会话尚未建立", bundle: .module)) }
        let embeds = state.embedsFiles && blocks.contains { if case .file = $0 { true } else { false } }
        state.userCancelled = false
        do {
            let result: JSONValue
            do {
                result = try await peer.request("session/prompt", ["sessionId": .string(id), "prompt": Self.content(blocks, embedding: embeds)])
            } catch where embeds && !state.userCancelled && failure(error).kind == .other {
                // Its model refuses documents in a message: from its file then.
                state.embedsFiles = false
                result = try await peer.request("session/prompt", ["sessionId": .string(id), "prompt": Self.content(blocks, embedding: false)])
            }
            await peer.drainNotifications()
            var reason = ChatStopReason(rawValue: result["stopReason"]?.stringValue ?? "") ?? .endTurn
            // CodeBuddy ends every turn after a refused permission as "cancelled", answer and all.
            if reason == .cancelled, !state.userCancelled { reason = .endTurn }
            sink.send(.turnEnded(reason))
            return reason
        } catch {
            await peer.drainNotifications()
            throw failure(error)
        }
    }

    public func cancel() async {
        state.userCancelled = true
        await gate.cancelAll()
        guard let id = state.sessionID else { return }
        await peer.notify("session/cancel", ["sessionId": .string(id)])
    }

    public func answer(permission id: String, with answer: ChatPermissionAnswer) async {
        await gate.answer(id, with: answer)
    }

    /// A model chosen by a name that says its level ("gemini-4-neon-high", as `agy models` lists them), for an agent whose
    /// options list the model and the level apart.
    static func modelAndLevel(_ name: String, in option: ChatConfigOption) -> (model: String, level: String)? {
        guard option.category == .model, !option.choices.contains(where: { $0.value == name }),
              let level = LocalAgent.effort(inModelName: name) else { return nil }
        let model = String(name.dropLast(level.count + 1))
        return option.choices.contains { $0.value == model } ? (model, level) : nil
    }

    public func setOption(_ id: String, value: String) async -> Bool {
        guard let session = state.sessionID else { return false }
        if let option = state.options.first(where: { $0.id == id }), let (model, level) = Self.modelAndLevel(value, in: option) {
            guard await setOption(id, value: model) else { return false }
            if let effort = state.options.first(where: { $0.category == .effort }) { _ = await setOption(effort.id, value: level) }
            return true
        }
        if state.options.contains(where: { $0.id == id && $0.id != Self.legacyModelID && $0.id != Self.legacyEffortID }) {
            guard let result = try? await peer.request("session/set_config_option",
                                                       ["sessionId": .string(session), "configId": .string(id), "value": .string(value)]) else { return false }
            if let options = result["configOptions"]?.arrayValue { publish(Self.options(from: options)) }
            else { update(option: id, to: value) }
            return true
        }
        if id == Self.legacyModelID {
            guard (try? await peer.request("session/set_model", ["sessionId": .string(session), "modelId": .string(value)])) != nil else { return false }
            update(option: id, to: value)
            if let models = state.models { publish(Self.legacyOptions(models: models, current: value, keeping: state.options)) }
            return true
        }
        return false
    }

    public func mark(_ id: String) { sink.send(.marker(id)) }

    public func close() async {
        state.closing = true
        await gate.cancelAll()
        await peer.close()
        transport.closeInput()
        transport.terminate()
        sink.finish()
    }

    // MARK: Agent → Folio

    private func handleRequest(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        switch method {
        case "session/request_permission":
            // The tool call's own updates (its kind and title) may still be on their way.
            await peer.drainNotifications()
            var call = Self.toolCall(params["toolCall"] ?? .null)
            if let known = state.tool(call.id) {
                // Fields the request leaves out come from the tool call shown before.
                let raw = params["toolCall"] ?? .null
                if raw["title"] == nil || raw["title"] == .null { call.title = known.title }
                if raw["kind"] == nil || raw["kind"] == .null { call.kind = known.kind }
                if call.input == nil { call.input = known.input }
                if call.locations.isEmpty { call.locations = known.locations }
            }
            let options = (params["options"]?.arrayValue ?? []).compactMap { option -> ChatPermissionRequest.Option? in
                guard let id = option["optionId"]?.stringValue,
                      let kind = ChatPermissionRequest.Option.Kind(rawValue: option["kind"]?.stringValue ?? "") else { return nil }
                return ChatPermissionRequest.Option(id: id, name: option["name"]?.stringValue ?? id, kind: kind)
            }
            let request = ChatPermissionRequest(id: UUID().uuidString, toolCall: call, options: options)
            let answer = await gate.decide(request)
            guard let option = ChatPermissionRequest.Option.matching(answer, in: options) else {
                return ["outcome": ["outcome": "cancelled"]]
            }
            return ["outcome": ["outcome": "selected", "optionId": .string(option.id)]]
        case "fs/read_text_file":
            guard let path = params["path"]?.stringValue else { throw RPCError(code: -32602, message: "path is required") }
            do {
                var text = try String(contentsOf: URL(filePath: path), encoding: .utf8)
                if let line = params["line"]?.intValue {
                    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
                    let start = max(0, line - 1)
                    let end = params["limit"]?.intValue.map { min(lines.count, start + $0) } ?? lines.count
                    text = start < end ? lines[start..<end].joined(separator: "\n") : ""
                } else if let limit = params["limit"]?.intValue {
                    text = text.split(separator: "\n", omittingEmptySubsequences: false).prefix(limit).joined(separator: "\n")
                }
                return ["content": .string(text)]
            } catch {
                throw RPCError(code: -32002, message: "cannot read \(path): \(error.localizedDescription)")
            }
        default:
            throw RPCError.methodNotFound
        }
    }

    private func handleNotification(_ method: String, _ params: JSONValue) async {
        guard method == "session/update", !state.replaying, let update = params["update"] else { return }
        switch update["sessionUpdate"]?.stringValue {
        case "agent_message_chunk":
            if let text = Self.text(update["content"]) { sink.send(.messageChunk(text)) }
        case "agent_thought_chunk":
            if let text = Self.text(update["content"]) { sink.send(.thoughtChunk(text)) }
        case "tool_call":
            let call = Self.toolCall(update)
            state.remember(call)
            sink.send(.toolCall(call))
        case "tool_call_update":
            guard let id = update["toolCallId"]?.stringValue else { return }
            let patch = ChatToolCallPatch(
                id: id, title: update["title"]?.stringValue,
                kind: update["kind"]?.stringValue.map { ChatToolKind(acp: $0) },
                status: update["status"]?.stringValue.flatMap(ChatToolStatus.init(rawValue:)),
                input: ToolInput.summary(update["rawInput"]), output: Self.output(update),
                locations: update["locations"]?.arrayValue?.compactMap { $0["path"]?.stringValue })
            if state.tool(id) == nil { state.remember(ChatToolCall(id: id, title: patch.title ?? "")) }
            state.patch(patch)
            sink.send(.toolCallUpdate(patch))
        case "plan":
            let entries = (update["entries"]?.arrayValue ?? []).compactMap { entry -> ChatPlanEntry? in
                guard let content = entry["content"]?.stringValue else { return nil }
                return ChatPlanEntry(content: content, status: ChatPlanEntry.Status(rawValue: entry["status"]?.stringValue ?? "") ?? .pending)
            }
            sink.send(.plan(entries))
        case "available_commands_update":
            let commands = (update["availableCommands"]?.arrayValue ?? []).compactMap { command -> ChatCommand? in
                guard let name = command["name"]?.stringValue else { return nil }
                return ChatCommand(name: name, description: command["description"]?.stringValue ?? "",
                                   hint: command["input"]?["hint"]?.stringValue)
            }
            sink.send(.commands(commands))
        case "config_option_update":
            if let options = update["configOptions"]?.arrayValue { publish(Self.options(from: options) + legacyOnly()) }
        case "current_mode_update":
            if let mode = update["currentModeId"]?.stringValue, let option = state.options.first(where: { $0.category == .mode }) {
                self.update(option: option.id, to: mode)
            }
        case "usage_update":
            sink.send(.usage(ChatUsage(contextUsed: update["used"]?.intValue, contextSize: update["size"]?.intValue)))
        default:
            break
        }
    }

    // MARK: Options

    static let legacyModelID = "folio.model"
    static let legacyEffortID = "folio.effort"

    private func legacyOnly() -> [ChatConfigOption] {
        state.options.filter { $0.id == Self.legacyModelID || $0.id == Self.legacyEffortID }
    }

    private func absorbOptions(from session: JSONValue) {
        var options = Self.options(from: session["configOptions"]?.arrayValue ?? [])
        if let modes = session["modes"], !options.contains(where: { $0.category == .mode }),
           let available = modes["availableModes"]?.arrayValue, !available.isEmpty {
            options.append(ChatConfigOption(id: "mode", name: "Mode", category: .mode, current: modes["currentModeId"]?.stringValue,
                                            choices: available.compactMap { mode in
                                                mode["id"]?.stringValue.map { .init(value: $0, name: mode["name"]?.stringValue, description: mode["description"]?.stringValue) }
                                            }))
        }
        if let models = session["models"], !options.contains(where: { $0.category == .model }) {
            state.models = models
            options = Self.legacyOptions(models: models, current: models["currentModelId"]?.stringValue ?? setup.model, keeping: options)
        }
        publish(options)
    }

    /// Options from the older `models` field: the model list, and the chosen model's thinking levels (shown, but set
    /// when the agent starts: `effortAtLaunch`).
    static func legacyOptions(models: JSONValue, current: String?, keeping options: [ChatConfigOption]) -> [ChatConfigOption] {
        var result = options.filter { $0.id != legacyModelID && $0.id != legacyEffortID }
        let available = models["availableModels"]?.arrayValue ?? []
        guard !available.isEmpty else { return result }
        result.append(ChatConfigOption(id: legacyModelID, name: "Model", category: .model, current: current,
                                       choices: available.compactMap { model in
                                           model["modelId"]?.stringValue.map {
                                               let levels = (model["_meta"]?["effortOptions"]?.arrayValue ?? model["_meta"]?["reasoningEfforts"]?.arrayValue)?.compactMap { $0["value"]?.stringValue }
                                               return .init(value: $0, name: model["name"]?.stringValue, description: model["description"]?.stringValue, levels: levels)
                                           }
                                       }))
        let chosen = available.first { $0["modelId"]?.stringValue == current }
        let levels = chosen?["_meta"]?["effortOptions"]?.arrayValue ?? chosen?["_meta"]?["reasoningEfforts"]?.arrayValue ?? []
        if !levels.isEmpty {
            let defaultLevel = levels.first { $0["default"]?.boolValue == true }?["value"]?.stringValue ?? chosen?["_meta"]?["reasoningEffort"]?.stringValue
            result.append(ChatConfigOption(id: legacyEffortID, name: "Effort", category: .effort, current: defaultLevel,
                                           choices: levels.compactMap { level in
                                               level["value"]?.stringValue.map { .init(value: $0, name: level["name"]?.stringValue ?? level["label"]?.stringValue) }
                                           }))
        }
        return result
    }

    static func options(from list: [JSONValue]) -> [ChatConfigOption] {
        list.compactMap { option in
            guard let id = option["id"]?.stringValue, option["type"]?.stringValue ?? "select" == "select" else { return nil }
            let category: ChatConfigOption.Category = switch option["category"]?.stringValue {
            case "model": .model
            case "thought_level", "effort", "reasoning", "reasoning_effort": .effort
            case "mode": .mode
            default: .other
            }
            // Options may come grouped: [{group, options: [...]}].
            let raw = option["options"]?.arrayValue ?? []
            let flat = raw.flatMap { $0["options"]?.arrayValue ?? [$0] }
            return ChatConfigOption(id: id, name: option["name"]?.stringValue ?? id, category: category,
                                    current: option["currentValue"]?.stringValue,
                                    choices: flat.compactMap { choice in
                                        choice["value"]?.stringValue.map { .init(value: $0, name: choice["name"]?.stringValue, description: choice["description"]?.stringValue) }
                                    })
        }
    }

    private func publish(_ options: [ChatConfigOption]) {
        state.options = options
        sink.send(.configOptions(options))
    }

    private func update(option id: String, to value: String) {
        var options = state.options
        guard let index = options.firstIndex(where: { $0.id == id }) else { return }
        options[index].current = value
        publish(options)
    }

    // MARK: Reading updates

    static func text(_ content: JSONValue?) -> String? {
        guard let content else { return nil }
        if content["type"]?.stringValue == "text" { return content["text"]?.stringValue }
        if let array = content.arrayValue { return array.compactMap { text($0) }.joined() }
        return nil
    }

    static func toolCall(_ value: JSONValue) -> ChatToolCall {
        ChatToolCall(id: value["toolCallId"]?.stringValue ?? UUID().uuidString,
                     title: value["title"]?.stringValue ?? "",
                     kind: ChatToolKind(acp: value["kind"]?.stringValue),
                     status: ChatToolStatus(rawValue: value["status"]?.stringValue ?? "") ?? .pending,
                     input: ToolInput.summary(value["rawInput"]),
                     output: ChatToolCall.shortened(output(value)),
                     locations: value["locations"]?.arrayValue?.compactMap { $0["path"]?.stringValue } ?? [])
    }

    /// The text a tool call produced: its content blocks, or a diff's new text, or its raw output.
    static func output(_ value: JSONValue) -> String? {
        var parts: [String] = []
        for item in value["content"]?.arrayValue ?? [] {
            switch item["type"]?.stringValue {
            case "content": if let text = text(item["content"]) { parts.append(text) }
            case "diff": if let path = item["path"]?.stringValue { parts.append("± \(path)") }
            default: break
            }
        }
        if parts.isEmpty, let raw = value["rawOutput"] {
            parts.append(raw.stringValue ?? raw["output"]?.stringValue ?? raw.encoded())
        }
        let text = parts.joined(separator: "\n")
        return text.isEmpty ? nil : text
    }

    // MARK: Failures

    private func failure(_ error: Error) -> ChatFailure {
        if let failure = error as? ChatFailure { return failure }
        let text: String
        if let rpc = error as? RPCError {
            text = rpc == RPCError.closed ? transport.diagnostics : (rpc.errorDescription ?? rpc.message)
        } else {
            text = error.localizedDescription
        }
        if (error as? RPCError) == RPCError.closed { return ChatFailures.ended(text, agent: setup.agent) }
        // An agent that offers to set itself up in a terminal (hermes acp --setup) says how.
        let terminal = state.authMethods.first { $0["type"]?.stringValue == "terminal" }
        let login = terminal.map { [setup.agent.command] + ChatCatalog.entry(for: setup.agent).launchArguments(for: setup) + ($0["args"]?.stringList ?? []) }
        var failure = ChatFailures.from(text, agent: setup.agent, login: login)
        if (error as? RPCError)?.code == -32000, failure.kind == .other {
            // ACP's auth_required.
            failure = ChatFailures.from("authentication required: " + text, agent: setup.agent, login: login)
        }
        return failure
    }

    static var folioVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.7"
    }
}
