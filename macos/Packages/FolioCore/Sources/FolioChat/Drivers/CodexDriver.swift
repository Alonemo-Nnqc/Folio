import Foundation
import FolioAgent
import FolioTranslate

/// `codex app-server`, the JSON-RPC protocol Codex's own editor extensions use: initialize → thread/start (or
/// thread/resume) → turn/start, with item/* and turn/* notifications. Read-only is Codex's own sandbox: reading runs,
/// anything else comes back as an approval request.
public final class CodexDriver: ChatDriver, @unchecked Sendable {
    public var events: AsyncStream<ChatEvent> { sink.stream }

    private let setup: ChatSetup
    private let transport: ChatTransport
    private let peer: JSONRPCPeer
    private let sink = ChatEventSink()
    private let gate: ChatPermissionGate
    private let state = State()

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var threadID: String?
        var turnID: String?
        var turnEnded: CheckedContinuation<ChatStopReason, Error>?
        var models: [JSONValue] = []
        var model: String?
        var effort: String?
        /// Choices made since the last turn, sent with the next turn/start.
        var pendingModel: String?
        var pendingEffort: String?
        /// Reasoning items that stream a summary: their raw text is not shown twice.
        var summarized: Set<String> = []
        /// Paths each file change item touches, for its approval card.
        var changes: [String: [String]] = [:]
        var closing = false

        func with<T>(_ body: (State) -> T) -> T { lock.withLock { body(self) } }
    }

    public init(setup: ChatSetup, transport: ChatTransport) {
        self.setup = setup
        self.transport = transport
        peer = JSONRPCPeer(transport: transport)
        gate = ChatPermissionGate(access: setup.access, sink: sink)
    }

    public convenience init(setup: ChatSetup) throws {
        let launch = ChatLaunch(executable: setup.executable, arguments: ChatCatalog.entry(for: .codex).launchArguments(for: setup),
                                workingDirectory: setup.workingDirectory, environment: ChatCatalog.entry(for: setup.agent).launchEnvironment(for: setup))
        try self.init(setup: setup, transport: ChatProcess(launch))
    }

    public func start() async throws {
        await peer.start(onRequest: { [weak self] method, params in
            guard let self else { throw RPCError.closed }
            return try await self.handleRequest(method, params)
        }, onNotification: { [weak self] method, params in
            self?.handleNotification(method, params)
        }, onEnd: { [weak self] in
            guard let self else { return }
            let (closing, waiting) = self.state.with { state -> (Bool, CheckedContinuation<ChatStopReason, Error>?) in
                defer { state.turnEnded = nil }
                return (state.closing, state.turnEnded)
            }
            if closing {
                waiting?.resume(returning: .cancelled)
                return
            }
            let failure = ChatFailures.ended(self.transport.diagnostics, agent: .codex)
            if let waiting { waiting.resume(throwing: failure) } else { self.sink.send(.failed(failure)) }
        })

        do {
            _ = try await peer.request("initialize", ["clientInfo": ["name": "folio", "title": "Folio", "version": .string(ACPDriver.folioVersion)]])
            await peer.notify("initialized")
        } catch {
            throw failure(error)
        }
        if let list = try? await peer.request("model/list", [:]) {
            state.with { $0.models = list["data"]?.arrayValue?.filter { $0["hidden"]?.boolValue != true } ?? [] }
        }
        // Probing: the models are all that was wanted, and starting a thread would leave it in Codex's history.
        if setup.probing {
            publishOptions()
            return
        }

        var params: [String: JSONValue] = [
            "cwd": .string(setup.workingDirectory.path),
            "sandbox": setup.access == .readOnly ? "read-only" : setup.access == .full ? "danger-full-access" : .null,
            "approvalPolicy": setup.access == .readOnly ? "on-request" : setup.access == .full ? "never" : .null,
        ]
        if !setup.instructions.isEmpty { params["developerInstructions"] = .string(setup.instructions) }
        if let model = setup.model, !model.isEmpty { params["model"] = .string(model) }
        if !setup.mcpServers.isEmpty {
            var servers: [String: JSONValue] = [:]
            for server in setup.mcpServers {
                servers[server.name] = ["command": .string(server.command), "args": .array(server.arguments.map(JSONValue.string)),
                                        "env": .object(server.environment.mapValues(JSONValue.string))]
            }
            params["config"] = ["mcp_servers": .object(servers)]
        }
        var result: JSONValue?
        if let resumeID = setup.resumeID {
            var resume = params
            resume["threadId"] = .string(resumeID)
            resume["excludeTurns"] = true
            result = try? await peer.request("thread/resume", .object(resume))
        }
        if result == nil {
            do { result = try await peer.request("thread/start", .object(params)) } catch { throw failure(error) }
        }
        guard let result, let id = result["thread"]?["id"]?.stringValue else {
            throw ChatFailure(kind: .crashed, message: String(localized: "智能体没有创建会话", bundle: .module), action: .retry)
        }
        state.with { state in
            state.threadID = id
            state.model = result["model"]?.stringValue ?? result["thread"]?["model"]?.stringValue
            state.effort = setup.effort ?? result["reasoningEffort"]?.stringValue
            if let effort = setup.effort, !effort.isEmpty { state.pendingEffort = effort }
        }
        sink.send(.sessionStarted(id: id))
        publishOptions()
    }

    public func prompt(_ blocks: [ChatPromptBlock]) async throws -> ChatStopReason {
        guard let threadID = state.with({ $0.threadID }) else {
            throw ChatFailure(kind: .crashed, message: String(localized: "会话尚未建立", bundle: .module))
        }
        var input: [JSONValue] = []
        let text = blocks.plainText
        if !text.isEmpty { input.append(["type": "text", "text": .string(text)]) }
        for case .image(let data, let mimeType) in blocks {
            let url = FileManager.default.temporaryDirectory.appending(path: "folio-chat-\(UUID().uuidString).\(mimeType.hasSuffix("png") ? "png" : "jpg")")
            if (try? data.write(to: url)) != nil { input.append(["type": "localImage", "path": .string(url.path)]) }
        }
        var params: [String: JSONValue] = ["threadId": .string(threadID), "input": .array(input)]
        let (model, effort) = state.with { state -> (String?, String?) in
            defer { state.pendingModel = nil; state.pendingEffort = nil }
            return (state.pendingModel, state.pendingEffort)
        }
        if let model { params["model"] = .string(model) }
        if let effort { params["effort"] = .string(effort) }
        let request = JSONValue.object(params)
        return try await withCheckedThrowingContinuation { continuation in
            state.with { $0.turnEnded = continuation }
            Task {
                do {
                    let started = try await peer.request("turn/start", request)
                    state.with { $0.turnID = started["turn"]?["id"]?.stringValue }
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
        let (thread, turn) = state.with { ($0.threadID, $0.turnID) }
        guard let thread, let turn else { return }
        _ = try? await peer.request("turn/interrupt", ["threadId": .string(thread), "turnId": .string(turn)])
    }

    public func answer(permission id: String, with answer: ChatPermissionAnswer) async {
        await gate.answer(id, with: answer)
    }

    /// Codex takes the model and level with each turn: the choice applies from the next message.
    public func setOption(_ id: String, value: String) async -> Bool {
        state.with { state in
            if id == ACPDriver.legacyModelID {
                state.model = value
                state.pendingModel = value
                // A level the new model lacks would be refused: its own default applies.
                let levels = Self.levels(of: value, in: state.models)
                if let effort = state.effort, !levels.isEmpty, !levels.contains(effort) {
                    state.effort = Self.defaultLevel(of: value, in: state.models)
                    state.pendingEffort = state.effort
                }
            } else {
                state.effort = value
                state.pendingEffort = value
            }
        }
        publishOptions()
        return true
    }

    public func mark(_ id: String) { sink.send(.marker(id)) }

    public func close() async {
        state.with { $0.closing = true }
        await gate.cancelAll()
        await peer.close()
        transport.closeInput()
        transport.terminate()
        sink.finish()
    }

    // MARK: Options

    static func levels(of model: String?, in models: [JSONValue]) -> [String] {
        let entry = models.first { $0["id"]?.stringValue == model || $0["model"]?.stringValue == model }
        return entry?["supportedReasoningEfforts"]?.arrayValue?.compactMap { $0["reasoningEffort"]?.stringValue } ?? []
    }

    static func defaultLevel(of model: String?, in models: [JSONValue]) -> String? {
        models.first { $0["id"]?.stringValue == model || $0["model"]?.stringValue == model }?["defaultReasoningEffort"]?.stringValue
    }

    private func publishOptions() {
        let options = state.with { state -> [ChatConfigOption] in
            var options: [ChatConfigOption] = []
            if !state.models.isEmpty {
                options.append(ChatConfigOption(id: ACPDriver.legacyModelID, name: "Model", category: .model, current: state.model,
                                                choices: state.models.compactMap { model in
                                                    model["id"]?.stringValue.map {
                                                        .init(value: $0, name: model["displayName"]?.stringValue, description: model["description"]?.stringValue,
                                                              levels: model["supportedReasoningEfforts"]?.arrayValue?.compactMap { $0["reasoningEffort"]?.stringValue })
                                                    }
                                                }))
            }
            let entry = state.models.first { $0["id"]?.stringValue == state.model }
            let levels = entry?["supportedReasoningEfforts"]?.arrayValue ?? []
            if !levels.isEmpty {
                options.append(ChatConfigOption(id: ACPDriver.legacyEffortID, name: "Effort", category: .effort,
                                                current: state.effort ?? entry?["defaultReasoningEffort"]?.stringValue,
                                                choices: levels.compactMap { level in
                                                    level["reasoningEffort"]?.stringValue.map { .init(value: $0, description: level["description"]?.stringValue) }
                                                }))
            }
            return options
        }
        sink.send(.configOptions(options))
    }

    // MARK: Codex → Folio

    private func handleRequest(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        switch method {
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval", "item/permissions/requestApproval":
            let itemID = params["itemId"]?.stringValue ?? UUID().uuidString
            let call: ChatToolCall
            if method == "item/commandExecution/requestApproval" {
                let command = Self.command(params["command"])
                call = ChatToolCall(id: itemID, title: command, kind: .execute, status: .pending,
                                    input: params["reason"]?.stringValue, locations: [])
            } else if method == "item/fileChange/requestApproval" {
                let paths = state.with { $0.changes[itemID] } ?? []
                call = ChatToolCall(id: itemID, title: paths.first.map { URL(filePath: $0).lastPathComponent } ?? String(localized: "修改文件", bundle: .module),
                                    kind: .edit, input: params["reason"]?.stringValue, locations: paths)
            } else {
                call = ChatToolCall(id: itemID, title: params["reason"]?.stringValue ?? String(localized: "更多权限", bundle: .module), kind: .other)
            }
            let request = ChatPermissionRequest(id: UUID().uuidString, toolCall: call, options: ChatPermissionRequest.standardOptions())
            let decision: String = switch await gate.decide(request) {
            case .allowOnce: "accept"
            case .allowForChat: "acceptForSession"
            case .reject: "decline"
            case .cancelled: "cancel"
            }
            return ["decision": .string(decision)]
        case "execCommandApproval", "applyPatchApproval":
            // The older approval requests: read-only refuses them; Codex then continues without.
            return ["decision": "denied"]
        case "mcpServer/elicitation/request":
            return ["action": "decline"]
        default:
            throw RPCError.methodNotFound
        }
    }

    private func handleNotification(_ method: String, _ params: JSONValue) {
        switch method {
        case "item/agentMessage/delta":
            if let delta = params["delta"]?.stringValue { sink.send(.messageChunk(delta)) }
        case "item/reasoning/summaryTextDelta":
            if let id = params["itemId"]?.stringValue { _ = state.with { $0.summarized.insert(id) } }
            if let delta = params["delta"]?.stringValue { sink.send(.thoughtChunk(delta)) }
        case "item/reasoning/summaryPartAdded":
            sink.send(.thoughtChunk("\n\n"))
        case "item/reasoning/textDelta":
            let id = params["itemId"]?.stringValue ?? ""
            if !state.with({ $0.summarized.contains(id) }), let delta = params["delta"]?.stringValue { sink.send(.thoughtChunk(delta)) }
        case "item/started":
            if let item = params["item"], let call = toolCall(item) { sink.send(.toolCall(call)) }
        case "item/completed":
            if let item = params["item"], let call = toolCall(item) {
                sink.send(.toolCallUpdate(ChatToolCallPatch(id: call.id, status: call.status, output: call.output, locations: call.locations)))
            }
        case "turn/plan/updated":
            let entries = (params["plan"]?.arrayValue ?? []).compactMap { step -> ChatPlanEntry? in
                guard let text = step["step"]?.stringValue else { return nil }
                let status: ChatPlanEntry.Status = switch step["status"]?.stringValue {
                case "completed": .completed
                case "inProgress", "in_progress": .inProgress
                default: .pending
                }
                return ChatPlanEntry(content: text, status: status)
            }
            sink.send(.plan(entries))
        case "thread/tokenUsage/updated":
            let usage = params["tokenUsage"]
            sink.send(.usage(ChatUsage(inputTokens: usage?["total"]?["inputTokens"]?.intValue,
                                       outputTokens: usage?["total"]?["outputTokens"]?.intValue,
                                       contextUsed: usage?["last"]?["totalTokens"]?.intValue,
                                       contextSize: usage?["modelContextWindow"]?.intValue)))
        case "turn/completed":
            let turn = params["turn"]
            let waiting = state.with { state -> CheckedContinuation<ChatStopReason, Error>? in
                defer { state.turnEnded = nil; state.turnID = nil }
                return state.turnEnded
            }
            switch turn?["status"]?.stringValue {
            case "failed":
                let message = turn?["error"]?["message"]?.stringValue ?? String(localized: "智能体没有说明原因", bundle: .module)
                waiting?.resume(throwing: ChatFailures.from(message, agent: .codex))
            case "interrupted":
                sink.send(.turnEnded(.cancelled))
                waiting?.resume(returning: .cancelled)
            default:
                sink.send(.turnEnded(.endTurn))
                waiting?.resume(returning: .endTurn)
            }
        case "error":
            // Retried errors come with willRetry; only a final one is shown, as the turn's failure.
            if params["willRetry"]?.boolValue == true, let message = params["error"]?["message"]?.stringValue {
                sink.send(.status(message))
            }
        default:
            break
        }
    }

    /// A tool call for the items that are tools; nil for messages and reasoning.
    private func toolCall(_ item: JSONValue) -> ChatToolCall? {
        guard let id = item["id"]?.stringValue else { return nil }
        let status: ChatToolStatus = switch item["status"]?.stringValue {
        case "completed": .completed
        case "failed", "declined": .failed
        case "inProgress": .inProgress
        default: .inProgress
        }
        switch item["type"]?.stringValue {
        case "commandExecution":
            let actions = item["commandActions"]?.arrayValue?.compactMap { $0["type"]?.stringValue } ?? []
            let kind: ChatToolKind = !actions.isEmpty && actions.allSatisfy({ ["read", "listFiles"].contains($0) }) ? .read
                : !actions.isEmpty && actions.allSatisfy({ ["read", "listFiles", "search"].contains($0) }) ? .search : .execute
            return ChatToolCall(id: id, title: Self.command(item["command"]), kind: kind, status: status,
                                output: ChatToolCall.shortened(item["aggregatedOutput"]?.stringValue))
        case "fileChange":
            let paths = item["changes"]?.arrayValue?.compactMap { $0["path"]?.stringValue } ?? []
            state.with { $0.changes[id] = paths }
            return ChatToolCall(id: id, title: paths.map { URL(filePath: $0).lastPathComponent }.joined(separator: ", "),
                                kind: .edit, status: status, locations: paths)
        case "mcpToolCall":
            let server = item["server"]?.stringValue ?? "", tool = item["tool"]?.stringValue ?? ""
            let result = item["result"]?["content"]?.arrayValue?.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
            return ChatToolCall(id: id, title: server.isEmpty ? tool : "\(server) · \(tool)",
                                kind: item["readOnlyHint"]?.boolValue == true ? .read : .other, status: item["error"].map { $0 == .null ? status : .failed } ?? status,
                                input: ToolInput.summary(item["arguments"]), output: ChatToolCall.shortened(result ?? item["error"]?["message"]?.stringValue))
        case "webSearch":
            return ChatToolCall(id: id, title: item["query"]?.stringValue ?? "", kind: .fetch, status: item["results"] == nil ? .inProgress : .completed)
        case "imageView":
            return ChatToolCall(id: id, title: URL(filePath: item["path"]?.stringValue ?? "").lastPathComponent, kind: .read, status: .completed)
        default:
            return nil
        }
    }

    /// `/bin/zsh -lc 'cat paper.md'` → `cat paper.md`.
    static func command(_ value: JSONValue?) -> String {
        var text = value?.stringValue ?? value?.stringList.joined(separator: " ") ?? ""
        if let match = text.firstMatch(of: /^\/bin\/(?:ba|z)?sh -l?c (?:'(.*)'|"(.*)")$/) {
            text = String(match.output.1 ?? match.output.2 ?? "")
        }
        return text
    }

    private func failure(_ error: Error) -> ChatFailure {
        if let failure = error as? ChatFailure { return failure }
        if (error as? RPCError) == RPCError.closed { return ChatFailures.ended(transport.diagnostics, agent: .codex) }
        return ChatFailures.from((error as? RPCError)?.errorDescription ?? error.localizedDescription, agent: .codex)
    }
}
