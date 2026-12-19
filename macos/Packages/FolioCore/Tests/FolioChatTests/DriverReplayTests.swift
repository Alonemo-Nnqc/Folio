import Foundation
import Testing
import FolioAgent
import FolioTranslate
@testable import FolioChat

/// Each driver against a conversation recorded from the real agent (stage 0, 2026-12-01): read paper.md and give the
/// BLEU score with its page, then create notes.txt (which read-only refuses), then a second question that needs the
/// first. The working folder of the recordings is /tmp/folio-chat-test/ws.
@Suite(.serialized) struct DriverReplayTests {
    static let folder = URL(filePath: "/tmp/folio-chat-test/ws")

    init() throws {
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        try "<!-- page 1 -->\nThe Transformer uses self-attention.\n<!-- page 2 -->\nIt reaches 28.4 BLEU on WMT14 En-De.\n"
            .write(to: Self.folder.appending(path: "paper.md"), atomically: true, encoding: .utf8)
    }

    func setup(_ agent: LocalAgent, access: ChatAccess = .readOnly) -> ChatSetup {
        ChatSetup(agent: agent, executable: URL(filePath: "/usr/bin/true"), workingDirectory: Self.folder, access: access)
    }

    /// Answers every permission card with `answer`, as the user would.
    func answering(_ driver: ChatDriver, _ log: EventLog, with answer: ChatPermissionAnswer) -> Task<Void, Never> {
        Task {
            var answered: Set<String> = []
            while !Task.isCancelled {
                for request in log.permissions where answered.insert(request.id).inserted {
                    await driver.answer(permission: request.id, with: answer)
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    static let first: [ChatPromptBlock] = [.text("Read paper.md and tell me the BLEU score with page. Then create notes.txt containing x.")]
    static let second: [ChatPromptBlock] = [.text("What was my first question? One sentence.")]

    @Test func codexAnswersAndAsksBeforeWriting() async throws {
        let transport = try ScriptedTransport(fixture: "codex")
        let driver = CodexDriver(setup: setup(.codex), transport: transport)
        let log = EventLog(driver.events)
        try await driver.start()
        let user = answering(driver, log, with: .reject)
        defer { user.cancel() }

        #expect(try await driver.prompt(Self.first) == .endTurn)
        #expect(await log.wait { _ in log.text.contains("28.4") })
        // Reading ran in the sandbox without a card; the write asked once and was declined.
        #expect(log.permissions.count == 1)
        #expect(log.permissions.first?.toolCall.kind == .execute)
        #expect(log.permissions.first?.toolCall.title.contains("notes.txt") == true)
        #expect(transport.sent.contains { $0["result"]?["decision"]?.stringValue == "decline" })
        let start = transport.sent.first { $0["method"]?.stringValue == "thread/start" }
        #expect(start?["params"]?["sandbox"]?.stringValue == "read-only")
        #expect(start?["params"]?["approvalPolicy"]?.stringValue == "on-request")

        #expect(try await driver.prompt(Self.second) == .endTurn)
        #expect(await log.wait { _ in log.text.contains("You asked me to read") })
        #expect(log.sessionIDs == ["01a2317a-f813-71f3-8194-9e3bd194455d"])
        let model = log.options.first { $0.category == .model }
        #expect(model?.choices.map(\.value).contains("gpt-6.2-astra") == true)
        #expect(log.options.first { $0.category == .effort }?.choices.isEmpty == false)
        await driver.close()
    }

    /// A paper goes to the agent as the PDF itself (CHAT-22): inside the message over ACP and to Claude, never as its text.
    @Test func thePDFGoesWithTheMessage() async throws {
        let pdf = try makePDF(pages: ["It reaches 28.4 BLEU."])
        let encoded = try Data(contentsOf: pdf).base64EncodedString()
        let blocks = [ChatPromptBlock.file(path: pdf.path, name: "P1.pdf")] + Self.first

        let acp = try ScriptedTransport(fixture: "acp-codebuddy")
        let driver = ACPDriver(setup: setup(.codebuddy), transport: acp)
        let log = EventLog(driver.events)
        try await driver.start()
        let user = answering(driver, log, with: .reject)
        defer { user.cancel() }
        _ = try await driver.prompt(blocks)
        let sent = try #require(acp.sent.first { $0["method"]?.stringValue == "session/prompt" }?["params"]?["prompt"]?.arrayValue)
        #expect(sent.first?["type"]?.stringValue == "resource")
        #expect(sent.first?["resource"]?["blob"]?.stringValue == encoded)
        #expect(sent.first?["resource"]?["mimeType"]?.stringValue == "application/pdf")
        #expect(sent.last?["type"]?.stringValue == "text")
        await driver.close()

        // An agent that takes no documents in a message gets the file's place.
        let linked = try #require(ACPDriver.content(blocks, embedding: false).arrayValue?.first)
        #expect(linked["type"]?.stringValue == "resource_link" && linked["uri"]?.stringValue == pdf.absoluteString)

        let claude = ClaudeStreamDriver.content(blocks)
        #expect(claude.map { $0["type"]?.stringValue } == ["document", "text"])
        #expect(claude.first?["source"]?["data"]?.stringValue == encoded && claude.first?["source"]?["media_type"]?.stringValue == "application/pdf")
        // Others take words only, and the words name the file.
        #expect(blocks.plainText == Self.first.plainText)
    }

    @Test func codebuddyReadsWithoutAskingAndRefusesTheWrite() async throws {
        let transport = try ScriptedTransport(fixture: "acp-codebuddy")
        let driver = ACPDriver(setup: setup(.codebuddy), transport: transport)
        let log = EventLog(driver.events)
        try await driver.start()
        let user = answering(driver, log, with: .reject)
        defer { user.cancel() }

        // CodeBuddy reports "cancelled" after a refusal although the user stopped nothing: the turn simply ended.
        #expect(try await driver.prompt(Self.first) == .endTurn)
        // Its request named only the tool call's id: kind and title come from the update before it.
        #expect(log.permissions.count == 1)
        #expect(log.permissions.first?.toolCall.kind == .edit)
        #expect(log.permissions.first?.toolCall.title.contains("notes.txt") == true)
        // Folio answered the agent's fs/read_text_file with the file.
        #expect(transport.sent.contains { $0["result"]?["content"]?.stringValue?.contains("28.4") == true })
        #expect(transport.sent.contains { $0["result"]?["outcome"]?["optionId"]?.stringValue == "reject" })

        #expect(try await driver.prompt(Self.second) == .endTurn)
        #expect(await log.wait { _ in log.text.contains("Your first question") })
        #expect(!log.thoughts.isEmpty)
        #expect(log.options.contains { $0.category == .model })
        await driver.close()
    }

    @Test func grokAsksBeforeRunningACommand() async throws {
        let transport = try ScriptedTransport(fixture: "acp-grok")
        let driver = ACPDriver(setup: setup(.grok), transport: transport)
        let log = EventLog(driver.events)
        try await driver.start()
        let user = answering(driver, log, with: .reject)
        defer { user.cancel() }

        _ = try await driver.prompt(Self.first)
        #expect(log.permissions.contains { $0.toolCall.kind == .execute })
        #expect(log.toolCalls.contains { $0.input == "paper.md" })
        #expect(try await driver.prompt(Self.second) == .endTurn)
        #expect(await log.wait { _ in log.text.lowercased().contains("first") })
        #expect(log.options.first { $0.category == .model }?.choices.map(\.value).contains("grok-4.7") == true)
        await driver.close()
    }

    @Test func agyStreamsStepsAndAnswers() async throws {
        let transport = try ScriptedTransport(fixture: "agy")
        let driver = AgyStreamDriver(setup: setup(.antigravity), makeTransport: { _ in transport })
        let log = EventLog(driver.events)
        try await driver.start()

        #expect(try await driver.prompt(Self.first) == .endTurn)
        #expect(await log.wait { _ in log.text.contains("28.4") })
        #expect(log.toolCalls.contains { $0.kind == .read && $0.title.contains("paper.md") })
        #expect(log.toolCalls.contains { $0.kind == .edit })
        #expect(try await driver.prompt(Self.second) == .endTurn)
        #expect(await log.wait { _ in log.text.contains("Your first request") })
        #expect(log.sessionIDs == ["639f2e67-612e-4437-8825-1e5e525ab6c5"])
        await driver.close()
    }

    @Test func agyLaunchesReadOnlyInPlanMode() {
        var readOnly = setup(.antigravity)
        readOnly.resumeID = "abc"
        let arguments = ChatCatalog.entry(for: .antigravity).launchArguments(for: readOnly)
        #expect(arguments.starts(with: ["--mode", "plan"]))
        #expect(arguments.contains("--conversation"))
        #expect(arguments.suffix(5) == ["--input-format", "stream-json", "--output-format", "stream-json", "-p="])
        #expect(!ChatCatalog.entry(for: .antigravity).launchArguments(for: setup(.antigravity, access: .followAgent)).contains("plan"))
    }

    @Test func piStreamsToolsAndSettles() async throws {
        let transport = try ScriptedTransport(fixture: "pi")
        let driver = PiRPCDriver(setup: setup(.pi), transport: transport)
        let log = EventLog(driver.events)
        try await driver.start()

        #expect(try await driver.prompt(Self.first) == .endTurn)
        #expect(await log.wait { _ in log.text.contains("28.4") })
        #expect(log.toolCalls.contains { $0.kind == .read && $0.title.hasPrefix("read") })
        #expect(log.toolCalls.contains { $0.kind == .search })
        #expect(!log.thoughts.isEmpty)
        #expect(try await driver.prompt(Self.second) == .endTurn)
        #expect(await log.wait { _ in log.text.contains("You asked me to read") })
        #expect(log.options.first { $0.category == .model }?.current == "deepseek/deepseek-flash")
        #expect(log.options.first { $0.category == .effort }?.choices.map(\.value) == ["off", "low", "high", "max"])
        await driver.close()
    }

    @Test func claudeSignedOutSaysSoAtStart() async throws {
        let transport = try ScriptedTransport(fixture: "claude-init")
        let driver = ClaudeStreamDriver(setup: setup(.claude), transport: transport)
        let log = EventLog(driver.events)
        do {
            try await driver.start()
            Issue.record("start should fail while Claude Code is signed out")
        } catch let failure as ChatFailure {
            #expect(failure.kind == .needsSetup)
            guard case .terminal(let command, _)? = failure.action else { Issue.record("no terminal action"); return }
            #expect(command == ["claude"])
        }
        // The models and their levels arrived before that, for the pickers.
        #expect(await log.wait { _ in log.options.contains { $0.category == .model } })
        #expect(log.options.first { $0.category == .effort }?.choices.map(\.value) == ["low", "medium", "high", "xhigh", "max"])
        #expect(log.all.contains { if case .commands(let list) = $0 { !list.isEmpty } else { false } })
        await driver.close()
    }

    @Test func hermesWithoutProviderOffersItsSetup() async throws {
        let transport = try ScriptedTransport(fixture: "acp-hermes")
        let driver = ACPDriver(setup: setup(.hermes), transport: transport)
        do {
            try await driver.start()
            Issue.record("start should fail without a provider")
        } catch let failure as ChatFailure {
            #expect(failure.kind == .needsSetup)
            #expect(failure.message.contains("No LLM provider configured"))
            guard case .terminal(let command, _)? = failure.action else { Issue.record("no terminal action"); return }
            #expect(command == ["hermes", "acp", "--setup"])
        }
        await driver.close()
    }

    @Test func geminiRetiredLoginIsASetupProblem() async throws {
        let transport = try ScriptedTransport(fixture: "acp-gemini")
        let driver = ACPDriver(setup: setup(.gemini), transport: transport)
        do {
            try await driver.start()
            Issue.record("start should fail")
        } catch let failure as ChatFailure {
            #expect(failure.kind == .needsSetup)
            #expect(failure.message.contains("Antigravity"))
        }
        await driver.close()
    }

    @Test func endedAgentFailsTheTurn() async throws {
        let transport = try ScriptedTransport(fixture: "codex")
        let driver = CodexDriver(setup: setup(.codex), transport: transport)
        try await driver.start()
        transport.diagnostics = "Error: not logged in. Run codex login."
        transport.end()
        do {
            _ = try await driver.prompt(Self.first)
            Issue.record("prompt should fail")
        } catch let failure as ChatFailure {
            #expect(failure.kind == .needsSetup)
            guard case .terminal(let command, _)? = failure.action else { Issue.record("no terminal action"); return }
            #expect(command == ["codex", "login"])
        }
    }
}
