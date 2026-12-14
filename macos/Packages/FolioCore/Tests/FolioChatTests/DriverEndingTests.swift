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
}
