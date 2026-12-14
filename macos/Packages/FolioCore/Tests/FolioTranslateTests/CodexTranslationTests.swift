import Foundation
import Testing
@testable import FolioTranslate

@Suite(.serialized) struct CodexTranslationTests {
    private struct Stub {
        let folder: URL
        var script: URL { folder.appending(path: "codex") }
        var started: URL { folder.appending(path: "started") }
        var released: URL { folder.appending(path: "release") }
        var provider: AgentProvider { AgentProvider(agent: .codex, executable: script) }

        init(_ body: String = "") throws {
            folder = FileManager.default.temporaryDirectory.appending(path: "folio-codex-test-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let code = """
            #!/bin/sh
            while [ "$#" -gt 0 ]; do
                if [ "$1" = -o ]; then shift; result="$1"; fi
                shift
            done
            cat >/dev/null
            touch '\(started.path)'
            \(body.isEmpty ? "while [ ! -e '\(released.path)' ]; do sleep .02; done" : body)
            printf '%s\\n' '{"1":"translated"}' > "$result"
            """
            try code.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        }

        func remove() { try? FileManager.default.removeItem(at: folder) }
        func release() throws { try Data().write(to: released) }
        var hasStarted: Bool { FileManager.default.fileExists(atPath: started.path) }
        func waitUntilStarted() async throws {
            for _ in 0..<200 {
                if hasStarted { return }
                try await Task.sleep(for: .milliseconds(25))
            }
            try #require(hasStarted, "fake Codex process never started")
        }
    }

    @Test func fileReplyWinsOverProgressAndStderrWithoutStdout() async throws {
        for progress in ["", """
            printf '%s\\n' '{"type":"error","message":"Reconnecting... 1/5"}' '{"type":"turn.completed"}'
            """] {
            let stub = try Stub("echo 'warning: using default settings' >&2\n" + progress)
            defer { stub.remove() }
            let response = try await stub.provider.complete(system: "translate", user: "text")
            #expect(response.contains("translated"))
        }
    }

    @Test func realTerminalErrorWinsOverAnEchoedMessage() async throws {
        let stub = try Stub("""
        printf '%s\\n' '{"type":"notice","message":"do not confuse this with a provider error"}' '{"type":"turn.failed","error":{"message":"HTTP 429: usage_limit_reached"}}'
        exit 1
        """)
        defer { stub.remove() }
        do {
            _ = try await stub.provider.complete(system: "translate", user: "text")
            Issue.record("expected quota failure")
        } catch let error as ProviderError {
            #expect(error.kind == .http(402))
            #expect(!error.isRetryable)
            #expect(error.detail.contains("usage_limit_reached"))
        }
        let disconnect = AgentFailure.classify("prompt {\"message\":\"not the error\"}\nERROR: Reconnecting... 5/5\nERROR: stream closed before response.completed", agent: .codex)
        #expect(disconnect.kind == .agentSetup)
        #expect(!disconnect.isRetryable)
        let rate = AgentFailure.classify("Unexpected status 429: {\"error\":{\"message\":\"Please try again in 3800ms\"}}", agent: .codex)
        #expect(rate.kind == .http(429))
        #expect(rate.retryAfter == 3.8)
    }

    @Test func missingFinalReplyAndProcessTimeoutDoNotBecomeTranslations() async throws {
        let stub = try Stub("printf '%s\\n' '{\"type\":\"turn.completed\"}'; exit 0")
        defer { stub.remove() }
        do {
            _ = try await stub.provider.complete(system: "translate", user: "text")
            Issue.record("expected missing final reply")
        } catch let error as ProviderError {
            #expect(error.kind == .process)
            #expect(error.detail.contains("without a final reply"))
        }
        let start = ContinuousClock.now
        do {
            _ = try await LocalProcess.run(["/bin/sleep", "20"], input: "", timeout: 0.15, codexOutput: stub.folder.appending(path: "answer"))
            Issue.record("expected timeout")
        } catch let error as ProviderError {
            #expect(error.kind == .network)
            #expect(!error.isRetryable)
        }
        #expect(start.duration(to: .now) < .seconds(5))
    }

    @Test func multiplePapersShareProcessSlotsAndCancelOnlyTheirOwnRequest() async throws {
        let a = try Stub(), b = try Stub(), queued = try Stub()
        defer { a.remove(); b.remove(); queued.remove() }
        let t1 = Task { try await a.provider.complete(system: "translate", user: "a") }
        let t2 = Task { try await b.provider.complete(system: "translate", user: "b") }
        defer { t1.cancel(); t2.cancel() }
        try await a.waitUntilStarted()
        try await b.waitUntilStarted()
        let waiting = Task { try await queued.provider.complete(system: "translate", user: "queued") }
        defer { waiting.cancel() }
        try await Task.sleep(for: .milliseconds(150))
        #expect(!queued.hasStarted)
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        #expect(!queued.hasStarted)
        // Cancel of a different (e.g. still queued) document must not terminate either process.
        TranslationJob(request: .init(input: queued.script, outputDirectory: queued.folder, serviceID: "codex")).cancel()
        t1.cancel()
        await #expect(throws: CancellationError.self) { try await t1.value }
        try b.release()
        #expect(try await t2.value.contains("translated"))
        try queued.release()
        #expect(try await queued.provider.complete(system: "translate", user: "next").contains("translated"))
    }

    @Test func rateLimitPausesNextLaunchAndSupportsCancellation() async throws {
        let gate = CodexProcessGate(1)
        do {
            _ = try await gate.run { throw ProviderError(kind: .http(429), detail: "429", retryAfter: 0.1) }
            Issue.record("expected 429")
        } catch let error as ProviderError {
            #expect(error.retryAfter == 2)
        }
        let cancelled = Task { try await gate.run { Issue.record("launched during cooldown"); return "unexpected" } }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        let start = ContinuousClock.now
        #expect(try await gate.run { "resumed" } == "resumed")
        #expect(start.duration(to: .now) >= .seconds(1.5))
        #expect(CodexTranslation.cooldown(600) == 60)
    }

    @Test func settingsCannotRaiseCap() throws {
        let stub = try Stub()
        defer { stub.remove() }
        for (choice, effective) in [(12, 2), (1, 1), (0, 2)] {
            let provider = try ProviderFactory.make(serviceID: LocalAgent.codex.serviceID,
                                                    fields: ["--codex-path": stub.script.path], secrets: [:], concurrency: choice)
            #expect(provider.limits.concurrency == effective)
        }
    }
}
