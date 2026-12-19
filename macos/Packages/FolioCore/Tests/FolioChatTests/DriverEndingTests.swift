import Foundation
import Testing
import FolioAgent
import FolioTranslate
@testable import FolioChat

/// The agent ends, or the chat closes, while a message to it is being written: whoever notices first answers what
/// waits for the agent, and the failed write must not answer it again (a continuation resumed twice ends Folio; seen
/// as crashes in PiRPCDriver.command and close).
@Suite(.serialized) struct DriverEndingTests {
    /// A transport whose writes fail, after `meanwhile` has run and had a moment to take effect (the reader seeing the
    /// agent's output end, or close()).
    final class FailingTransport: ChatTransport, @unchecked Sendable {
        let lines: AsyncStream<Data>
        private let continuation: AsyncStream<Data>.Continuation
        var meanwhile: () -> Void = {}
        var diagnostics: String { "" }

        init() {
            var continuation: AsyncStream<Data>.Continuation!
            lines = AsyncStream(bufferingPolicy: .unbounded) { continuation = $0 }
            self.continuation = continuation
        }

        /// The agent's output ends, as when it exits.
        func end() { continuation.finish() }

        func send(_ line: String) throws {
            meanwhile()
            Thread.sleep(forTimeInterval: 0.3)
            throw ChatTransportError(message: "Broken pipe")
        }

        func closeInput() {}
        func terminate() { end() }
    }

    func setup(_ agent: LocalAgent) -> ChatSetup {
        ChatSetup(agent: agent, executable: URL(filePath: "/usr/bin/true"), workingDirectory: DriverReplayTests.folder, access: .readOnly)
    }

    @Test func piEndingAsItStartsFailsTheStartOnce() async throws {
        let transport = FailingTransport()
        transport.meanwhile = { transport.end() }
        let driver = PiRPCDriver(setup: setup(.pi), transport: transport)
        await #expect(throws: (any Error).self) { try await driver.start() }
        await driver.close()
    }

    @Test func piClosedAsItStartsFailsTheStartOnce() async throws {
        let transport = FailingTransport()
        let driver = PiRPCDriver(setup: setup(.pi), transport: transport)
        transport.meanwhile = { Task { await driver.close() } }
        await #expect(throws: (any Error).self) { try await driver.start() }
    }

    @Test func claudeEndingAsItStartsFailsTheStartOnce() async throws {
        let transport = FailingTransport()
        transport.meanwhile = { transport.end() }
        let driver = ClaudeStreamDriver(setup: setup(.claude), transport: transport)
        await #expect(throws: (any Error).self) { try await driver.start() }
        await driver.close()
    }

    @Test func claudeClosedWhileSendingEndsTheTurnOnce() async throws {
        let transport = FailingTransport()
        let driver = ClaudeStreamDriver(setup: setup(.claude), transport: transport)
        transport.meanwhile = { Task { await driver.close() } }
        #expect(try await driver.prompt([ChatPromptBlock.text("Hello")]) == .cancelled)
    }

    @Test func agyClosedWhileSendingEndsTheTurnOnce() async throws {
        let transport = FailingTransport()
        let driver = AgyStreamDriver(setup: setup(.antigravity), makeTransport: { _ in transport })
        transport.meanwhile = { Task { await driver.close() } }
        #expect(try await driver.prompt([ChatPromptBlock.text("Hello")]) == .cancelled)
    }

    /// The chat closes while something waits for the agent, and the agent's output has ended by the time close() looks:
    /// what waits is answered all the same, not left waiting for ever.
    final class EndingTransport: ChatTransport, @unchecked Sendable {
        let lines: AsyncStream<Data>
        private let continuation: AsyncStream<Data>.Continuation
        var sent: () -> Void = {}
        var diagnostics: String { "" }

        init() { (lines, continuation) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .unbounded) }

        func send(_ line: String) throws { sent() }
        /// The output ends, and the reader has time to see it before close() goes on.
        func closeInput() {
            continuation.finish()
            Thread.sleep(forTimeInterval: 0.3)
        }
        func terminate() { continuation.finish() }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [LocalAgent.pi, .claude])
    func closingAnswersTheStartAfterTheOutputEnded(_ agent: LocalAgent) async throws {
        let transport = EndingTransport()
        let driver: any ChatDriver = agent == .pi ? PiRPCDriver(setup: setup(agent), transport: transport)
                                                  : ClaudeStreamDriver(setup: setup(agent), transport: transport)
        transport.sent = { [unowned transport] in transport.sent = {}; Task { await driver.close() } }
        await #expect(throws: (any Error).self) { try await driver.start() }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [LocalAgent.pi, .claude, .antigravity])
    func closingEndsTheTurnAfterTheOutputEnded(_ agent: LocalAgent) async throws {
        let transport = EndingTransport()
        let driver: any ChatDriver = switch agent {
        case .pi: PiRPCDriver(setup: setup(agent), transport: transport)
        case .claude: ClaudeStreamDriver(setup: setup(agent), transport: transport)
        default: AgyStreamDriver(setup: setup(agent), makeTransport: { _ in transport })
        }
        // The reader starts with the driver, whose start then waits for the agent's first answer.
        let starting = Task { try? await driver.start() }
        try await Task.sleep(for: .milliseconds(100))
        transport.sent = { [unowned transport] in transport.sent = {}; Task { await driver.close() } }
        let reason = try? await driver.prompt([ChatPromptBlock.text("Hello")])
        // pi's message is itself a command, which the closing may answer first.
        #expect(reason == .cancelled || (agent == .pi && reason == nil))
        await starting.value
    }
}
