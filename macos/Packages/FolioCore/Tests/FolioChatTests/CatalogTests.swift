import Foundation
import Testing
import FolioAgent
import FolioTranslate
@testable import FolioChat

struct CatalogTests {
    func setup(_ agent: LocalAgent, access: ChatAccess = .readOnly, model: String? = nil, effort: String? = nil) -> ChatSetup {
        ChatSetup(agent: agent, executable: URL(filePath: "/usr/bin/true"), workingDirectory: URL(filePath: "/tmp/ws"),
                  model: model, effort: effort, access: access)
    }

    @Test func everyAgentHasAWayIn() {
        for agent in LocalAgent.allCases {
            let entry = ChatCatalog.entry(for: agent)
            #expect(entry.agent == agent)
            let arguments = entry.launchArguments(for: setup(agent))
            #expect(!arguments.isEmpty || entry.driver == .oneShot, "\(agent)")
        }
    }

    /// Read-only is the agent's own "ask first" (or its sandbox, plan mode, reading tools), whatever the user set globally.
    @Test func readOnlyOverridesTheAgentsOwnApprovals() {
        #expect(ChatCatalog.entry(for: .grok).launchArguments(for: setup(.grok)) == ["--permission-mode", "default", "agent", "stdio"])
        #expect(ChatCatalog.entry(for: .grok).launchArguments(for: setup(.grok, access: .followAgent)) == ["agent", "stdio"])
        #expect(ChatCatalog.entry(for: .codebuddy).launchArguments(for: setup(.codebuddy)) == ["--acp", "--permission-mode", "default"])
        let claude = ChatCatalog.entry(for: .claude).launchArguments(for: setup(.claude))
        #expect(claude.contains("--permission-prompt-tool"))
        #expect(claude.firstIndex(of: "--permission-mode").map { claude[$0 + 1] } == "default")
        #expect(!ChatCatalog.entry(for: .claude).launchArguments(for: setup(.claude, access: .followAgent)).contains("--permission-mode"))
        let pi = ChatCatalog.entry(for: .pi).launchArguments(for: setup(.pi))
        #expect(pi.firstIndex(of: "--tools").map { pi[$0 + 1] } == "read,grep,find,ls")
    }

    @Test func dshReadOnlyIsItsOwnSandbox() {
        #expect(ChatCatalog.entry(for: .deepseek).launchEnvironment(for: setup(.deepseek)) == ["DSH_PERMISSION_MODE": "read-only"])
        #expect(ChatCatalog.entry(for: .deepseek).launchEnvironment(for: setup(.deepseek, access: .followAgent)).isEmpty)
        #expect(ChatCatalog.entry(for: .codex).launchEnvironment(for: setup(.codex)).isEmpty)
    }

    @Test func modelAndLevelGoWhereEachAgentTakesThem() {
        #expect(ChatCatalog.entry(for: .grok).launchArguments(for: setup(.grok, model: "grok-4.7", effort: "low"))
                == ["--permission-mode", "default", "-m", "grok-4.7", "--reasoning-effort", "low", "agent", "stdio"])
        #expect(ChatCatalog.entry(for: .codebuddy).launchArguments(for: setup(.codebuddy, model: "glm-5.4", effort: "high"))
                == ["--acp", "--permission-mode", "default", "--model", "glm-5.4", "--effort", "high"])
        let pi = ChatCatalog.entry(for: .pi).launchArguments(for: setup(.pi, model: "deepseek/deepseek-flash", effort: "low"))
        #expect(pi.contains("deepseek/deepseek-flash") && pi.contains("--thinking"))
        // agy refuses --effort with a named model.
        let agy = ChatCatalog.entry(for: .antigravity).launchArguments(for: setup(.antigravity, model: "claude-sonnet-4-6", effort: "high"))
        #expect(!agy.contains("--effort"))
        #expect(ChatCatalog.entry(for: .antigravity).launchArguments(for: setup(.antigravity, effort: "high")).contains("--effort"))
    }

    @Test func continuingInTerminal() {
        let folder = URL(filePath: "/tmp/ws")
        #expect(ChatCatalog.entry(for: .claude).continueCommand(sessionID: "s1", workingDirectory: folder) == ["claude", "--resume", "s1"])
        #expect(ChatCatalog.entry(for: .codex).continueCommand(sessionID: "t1", workingDirectory: folder) == ["codex", "resume", "t1"])
        #expect(ChatCatalog.entry(for: .grok).continueCommand(sessionID: "g1", workingDirectory: folder) == ["grok", "--resume", "g1"])
        #expect(ChatCatalog.entry(for: .pi).continueCommand(sessionID: "p1", workingDirectory: folder)
                == ["pi", "--session-dir", "/tmp/ws/.pi-sessions", "--session", "p1"])
        #expect(ChatCatalog.entry(for: .deepseek).continueCommand(sessionID: "x", workingDirectory: folder) == nil)
    }

    @Test func mcpConfigForClaude() throws {
        let text = ClaudeStreamDriver.mcpConfig([ChatMCPServer(name: "folio", command: "/Applications/Folio.app/Contents/MacOS/folio-cli",
                                                               arguments: ["mcp"], environment: ["FOLIO_CHAT_SESSION": "c1"])])
        let value = try JSONValue.decode(text)
        #expect(value["mcpServers"]?["folio"]?["command"]?.stringValue == "/Applications/Folio.app/Contents/MacOS/folio-cli")
        #expect(value["mcpServers"]?["folio"]?["env"]?["FOLIO_CHAT_SESSION"]?.stringValue == "c1")
    }

    @Test func toolKinds() {
        #expect(ClaudeStreamDriver.kind("Read") == .read)
        #expect(ClaudeStreamDriver.kind("Bash") == .execute)
        #expect(ClaudeStreamDriver.kind("mcp__folio__read_fulltext") == .read)
        #expect(ClaudeStreamDriver.kind("mcp__folio__set_note") == .other)
        #expect(AgyStreamDriver.kind("write_file") == .edit)
        #expect(AgyStreamDriver.kind("run_command") == .execute)
        #expect(AgyStreamDriver.kind("read_url_content") == .read)
        #expect(PiRPCDriver.kind("bash") == .execute)
        #expect(CodexDriver.command(.string("/bin/zsh -lc 'cat paper.md'")) == "cat paper.md")
        #expect(CodexDriver.command(.string("/bin/zsh -lc \"cat 'context/P1 - a.md'\"")) == "cat 'context/P1 - a.md'")
    }

    @Test func readingKindsPassAndOthersAsk() async {
        let sink = ChatEventSink()
        let gate = ChatPermissionGate(access: .readOnly, sink: sink)
        let read = ChatPermissionRequest(id: "1", toolCall: ChatToolCall(id: "a", title: "Read", kind: .read), options: [])
        #expect(await gate.decide(read) == .allowOnce)

        let write = ChatPermissionRequest(id: "2", toolCall: ChatToolCall(id: "b", title: "Write", kind: .edit), options: [])
        async let answer = gate.decide(write)
        try? await Task.sleep(for: .milliseconds(50))
        await gate.answer("2", with: .allowForChat)
        #expect(await answer == .allowForChat)
        // Allowed for the chat: the next edit runs without a card.
        let again = ChatPermissionRequest(id: "3", toolCall: ChatToolCall(id: "c", title: "Edit", kind: .edit), options: [])
        #expect(await gate.decide(again) == .allowOnce)

        let run = ChatPermissionRequest(id: "4", toolCall: ChatToolCall(id: "d", title: "rm", kind: .execute), options: [])
        async let stopped = gate.decide(run)
        try? await Task.sleep(for: .milliseconds(50))
        await gate.cancelAll()
        #expect(await stopped == .cancelled)
    }
}

/// One process per message: the conversation so far travels with the message.
struct OneShotTests {
    final class Echo: ChatTransport, @unchecked Sendable {
        let lines: AsyncStream<Data>
        let launch: ChatLaunch
        var diagnostics = ""

        init(_ launch: ChatLaunch, reply: [String]) {
            self.launch = launch
            lines = AsyncStream { continuation in
                for line in reply { continuation.yield(Data(line.utf8)) }
                continuation.finish()
            }
        }

        func send(_ line: String) throws {}
        func closeInput() {}
        func terminate() {}
    }

    @Test func historyTravelsWithEachMessage() async throws {
        let launches = LockedList<ChatLaunch>()
        let setup = ChatSetup(agent: .deepseek, executable: URL(filePath: "/usr/bin/true"), workingDirectory: URL(filePath: "/tmp"),
                              history: [ChatHistoryTurn(user: "Who wrote it?", assistant: "Vaswani et al.")])
        let driver = OneShotDriver(setup: setup) { launch in
            launches.append(launch)
            return Echo(launch, reply: ["28.4 BLEU", "(page 2)"])
        }
        let log = EventLog(driver.events)
        try await driver.start()
        #expect(try await driver.prompt([.text("What is the BLEU score?")]) == .endTurn)
        #expect(await log.wait { _ in log.text.contains("(page 2)") })
        let first = try #require(launches.items.first)
        #expect(first.arguments.prefix(2) == ["--profile", "headless"])
        #expect(first.arguments.last?.contains("User: Who wrote it?") == true)
        #expect(first.arguments.last?.hasSuffix("What is the BLEU score?") == true)

        _ = try await driver.prompt([.text("And on which dataset?")])
        #expect(launches.items.last?.arguments.last?.contains("Assistant: 28.4 BLEU\n(page 2)") == true)
    }

    @Test func emptyReplyIsAFailure() async throws {
        let setup = ChatSetup(agent: .deepseek, executable: URL(filePath: "/usr/bin/true"), workingDirectory: URL(filePath: "/tmp"))
        let driver = OneShotDriver(setup: setup) { launch in
            let echo = Echo(launch, reply: [])
            echo.diagnostics = "Error: DEEPSEEK_API_KEY is not set"
            return echo
        }
        try await driver.start()
        await #expect(throws: ChatFailure.self) { _ = try await driver.prompt([.text("hi")]) }
    }

    @Test func longHistoryKeepsTheLatestTurns() {
        let turns = (1...50).map { ChatHistoryTurn(user: "question \($0) " + String(repeating: "x", count: 400), assistant: "answer \($0)") }
        let message = OneShotDriver.message("now", after: turns)
        #expect(message.contains("question 50"))
        #expect(!message.contains("question 1 "))
        #expect(message.count < OneShotDriver.historyLimit + 500)
    }
}

final class LockedList<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [T] = []
    func append(_ item: T) { lock.withLock { storage.append(item) } }
    var items: [T] { lock.withLock { storage } }
}

@Suite struct ModelProviderTests {
    @Test func namesTheMaker() {
        #expect(ModelProviders.provider(of: "gpt-6.2-astra")?.name == "OpenAI")
        #expect(ModelProviders.provider(of: "o3-mini")?.name == "OpenAI")
        #expect(ModelProviders.provider(of: "sonnet")?.name == "Anthropic")
        #expect(ModelProviders.provider(of: "claude-sonnet-4-6")?.name == "Anthropic")
        #expect(ModelProviders.provider(of: "gemini-3.8-flash-high")?.icon == "gemini")
        #expect(ModelProviders.provider(of: "deepseek/deepseek-flash")?.icon == "deepseek")
        #expect(ModelProviders.provider(of: "openrouter/anthropic/claude-opus-5")?.name == "Anthropic")
        #expect(ModelProviders.provider(of: "openrouter/some-model")?.name == "OpenRouter")
        #expect(ModelProviders.provider(of: "glm-5")?.icon == "zhipu")
        #expect(ModelProviders.provider(of: "qwen3-coder-plus")?.icon == "aliyundashscope")
        #expect(ModelProviders.provider(of: "default") == nil)
        #expect(ModelProviders.shortName("deepseek/deepseek-flash") == "deepseek-flash")
    }
}

@Suite struct AccessTests {
    @Test func fullAccessNeverAsks() async {
        let sink = ChatEventSink()
        let gate = ChatPermissionGate(access: .full, sink: sink)
        for (id, kind) in [("1", ChatToolKind.execute), ("2", .edit), ("3", .delete)] {
            let answer = await gate.decide(ChatPermissionRequest(id: id, toolCall: ChatToolCall(id: id, title: "x", kind: kind), options: ChatPermissionRequest.standardOptions()))
            #expect(answer == .allowOnce)
        }
    }
}

/// FOLIO_PROBE_LIVE=1: what the agents on this Mac report (not run in CI).
@Suite struct ProbeLiveTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FOLIO_PROBE_LIVE"] != nil)) func probeLive() async {
        let environment = ChatEnvironment(chatsFolder: FileManager.default.temporaryDirectory)
        for agent in [LocalAgent.codex, .pi, .claude] {
            let started = Date()
            let options = await ChatProbe.options(for: agent, environment: environment)
            let models = options?.first { $0.category == .model }?.choices ?? []
            print("PROBE \(agent.rawValue) \(String(format: "%.1f", Date().timeIntervalSince(started)))s:", models.map { "\($0.value)=\($0.levels ?? ["?"])" }.joined(separator: "  "))
        }
    }
}

/// The thinking levels offered per model (CHAT-03): pi's own rule, and DeepSeek Harness's model patch.
@Suite struct LevelTests {
    @Test func piLevelsFollowTheModelsMap() throws {
        func model(_ json: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) }
        #expect(PiRPCDriver.thinkingLevels(of: try model(#"{"reasoning": false}"#)) == [])
        #expect(PiRPCDriver.thinkingLevels(of: try model(#"{"reasoning": true}"#)) == ["off", "minimal", "low", "medium", "high"])
        let deepseek = try model(#"{"reasoning": true, "thinkingLevelMap": {"minimal": null, "low": null, "medium": null, "high": "high", "xhigh": null, "max": "max"}}"#)
        #expect(PiRPCDriver.thinkingLevels(of: deepseek) == ["off", "high", "max"])
    }

    @Test func deepseekModelGoesInAPatch() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "folio-dsh-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var setup = ChatSetup(agent: .deepseek, executable: URL(filePath: "/usr/bin/true"), workingDirectory: folder)
        #expect(ChatCatalog.deepseekPatch(setup) == [])
        setup.model = "deepseek-v4-pro"
        setup.effort = "max"
        let arguments = ChatCatalog.deepseekPatch(setup)
        #expect(arguments.first == "--patch")
        let yaml = try String(contentsOfFile: arguments[1], encoding: .utf8)
        #expect(yaml.contains("model: deepseek-v4-pro") && yaml.contains("reasoningEffort: max") && yaml.contains("id: agent-default-model"))
    }
}
