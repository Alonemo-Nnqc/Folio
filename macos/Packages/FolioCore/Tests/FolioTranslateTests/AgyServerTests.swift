import Foundation
import Testing
@testable import FolioTranslate

/// agy as a script: answers like `agy acp`, and counts how many of it run at once.
private final class FakeAgy: @unchecked Sendable {
    let lock = NSLock()
    var launches = 0, alive = 0, mostAlive = 0, prompting = 0, mostPrompting = 0
    var methods: [String] = []
    var cancelled: [String] = []
    var closedSessions: [String] = []
    var answers: [[String: Any]] = []
    /// How long it takes to leave after its input closes.
    var exitDelay = 0.0
    /// Asks before its first answer whether it may write.
    var asksPermission = false
    /// `session/new` is refused: not signed in.
    var signedOut = false
    var promptDelay = 0.03
    private var sessions = 0
    /// `methods`, read while the process is still being talked to.
    var heard: [String] { lock.withLock { methods } }

    func server(idle: Double = 0.05) -> AgyServer {
        AgyServer(idleSeconds: idle) { [self] line, end in
            lock.withLock { launches += 1; alive += 1; mostAlive = max(mostAlive, alive) }
            @Sendable func say(_ message: [String: Any]) { line(try! JSONSerialization.data(withJSONObject: message)) }
            return AgyServer.Link(send: { data in
                let message = try JSONSerialization.jsonObject(with: data) as! [String: Any]
                let params = message["params"] as? [String: Any] ?? [:], session = params["sessionId"] as? String
                guard let method = message["method"] as? String else { return self.lock.withLock { self.answers.append(message) } }
                self.lock.withLock { self.methods.append(method) }
                let id = message["id"]
                @Sendable func update(_ session: String, _ text: String) {
                    say(["jsonrpc": "2.0", "method": "session/update", "params": ["sessionId": session, "update": ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": text]]]])
                }
                switch method {
                case "initialize": say(["jsonrpc": "2.0", "id": id!, "result": ["protocolVersion": 1]])
                case "session/new":
                    if self.lock.withLock({ self.signedOut }) {
                        return say(["jsonrpc": "2.0", "id": id!, "error": ["code": -32000, "message": "Authentication required"]])
                    }
                    let new = self.lock.withLock { self.sessions += 1; return "s\(self.sessions)" }
                    // Said before the answer, as agy does with its commands.
                    say(["jsonrpc": "2.0", "method": "session/update", "params": ["sessionId": new, "update": ["sessionUpdate": "available_commands_update"]]])
                    say(["jsonrpc": "2.0", "id": id!, "result": ["sessionId": new, "models": ["availableModels": [["modelId": "m-low"], ["modelId": "m-high"]]],
                         "configOptions": [["id": "thought_level", "category": "thought_level", "options": [["value": "low"], ["value": "xhigh"]]]]] as [String: Any]])
                case "session/prompt":
                    let text = ((params["prompt"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
                    self.lock.withLock { self.prompting += 1; self.mostPrompting = max(self.mostPrompting, self.prompting) }
                    if self.asksPermission {
                        say(["jsonrpc": "2.0", "id": 900, "method": "session/request_permission", "params": ["sessionId": session!, "options": [["optionId": "yes", "kind": "allow_once"], ["optionId": "no", "kind": "reject_once"]]] as [String: Any]])
                    }
                    let answer = id as! Int
                    DispatchQueue.global().asyncAfter(deadline: .now() + self.promptDelay) {
                        for part in text.map(String.init) { update(session!, part) }
                        self.lock.withLock { self.prompting -= 1 }
                        say(["jsonrpc": "2.0", "id": answer, "result": ["stopReason": "end_turn"]])
                    }
                case "session/cancel": self.lock.withLock { self.cancelled.append(session!) }
                case "session/close":
                    self.lock.withLock { self.closedSessions.append(session!) }
                    say(["jsonrpc": "2.0", "id": id!, "result": [String: Any]()])
                default: say(["jsonrpc": "2.0", "id": id!, "result": [String: Any]()])
                }
            }, closeInput: {
                DispatchQueue.global().asyncAfter(deadline: .now() + self.exitDelay) {
                    self.lock.withLock { self.alive -= 1 }
                    end("")
                }
            })
        }
    }

    func wait(_ condition: @escaping () -> Bool) async -> Bool {
        for _ in 0..<300 {
            if lock.withLock(condition) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
}

@Suite(.serialized) struct AgyServerTests {
    private let folder = URL(filePath: "/tmp")

    @Test func manyQuestionsAtOnceShareOneProcess() async throws {
        let agy = FakeAgy()
        let question = AgyQuestion(server: agy.server(idle: 5))
        let replies = try await withThrowingTaskGroup(of: (Int, String).self) { group in
            for k in 0..<20 { group.addTask { (k, try await question.ask("question \(k)", model: nil, effort: "low", folder: self.folder, timeout: 10)) } }
            return try await group.reduce(into: [Int: String]()) { $0[$1.0] = $1.1 }
        }
        // Each got its own answer, in order, though all came through one pipe.
        for k in 0..<20 { #expect(replies[k] == "question \(k)") }
        #expect(agy.launches == 1)
        #expect(agy.heard.filter { $0 == "initialize" }.count == 1)
        #expect(agy.mostPrompting <= AgyQuestion.atOnce)
        #expect(await agy.wait { agy.closedSessions.count == 20 })
    }

    @Test func theNextProcessWaitsForTheLastOneToLeave() async throws {
        let agy = FakeAgy()
        agy.exitDelay = 0.3
        let question = AgyQuestion(server: agy.server(idle: 0))
        _ = try await question.ask("a", model: nil, effort: nil, folder: folder, timeout: 10)
        try await Task.sleep(for: .milliseconds(100))  // asked to leave, still there
        #expect(try await question.ask("b", model: nil, effort: nil, folder: folder, timeout: 10) == "b")
        #expect(agy.launches == 2)
        #expect(agy.mostAlive == 1)
        #expect(await agy.wait { agy.alive == 0 })
    }

    @Test func aCancelledQuestionEndsItsSessionNotTheProcess() async throws {
        let agy = FakeAgy()
        agy.promptDelay = 5
        let server = agy.server(idle: 5)
        let task = Task { try await AgyQuestion(server: server).ask("slow", model: nil, effort: nil, folder: self.folder, timeout: 10) }
        #expect(await agy.wait { agy.prompting == 1 })
        task.cancel()
        await #expect(throws: (any Error).self) { try await task.value }
        #expect(await agy.wait { agy.cancelled == ["s1"] && agy.closedSessions == ["s1"] })
        #expect(agy.alive == 1)
    }

    @Test func aTranslationMayNotTouchAnything() async throws {
        let agy = FakeAgy()
        agy.asksPermission = true
        _ = try await AgyQuestion(server: agy.server(idle: 5)).ask("t", model: nil, effort: nil, folder: folder, timeout: 10)
        let outcome = (agy.answers.first?["result"] as? [String: Any])?["outcome"] as? [String: Any]
        #expect(outcome?["optionId"] as? String == "no")
    }

    @Test func theModelOrTheLevelIsSet() async throws {
        let agy = FakeAgy()
        let question = AgyQuestion(server: agy.server(idle: 5))
        _ = try await question.ask("t", model: "m-high", effort: "low", folder: folder, timeout: 10)
        #expect(agy.heard.contains("session/set_model") && !agy.heard.contains("session/set_config_option"))
        _ = try await question.ask("t", model: nil, effort: "max", folder: folder, timeout: 10)
        #expect(agy.heard.contains("session/set_config_option"))
        #expect(try await question.models(folder: folder) == ["m-low", "m-high"])
    }

    @Test func aRefusedSignInIsReadAgainNextTime() async throws {
        let agy = FakeAgy()
        agy.signedOut = true
        let question = AgyQuestion(server: agy.server(idle: 60))
        await #expect(throws: ProviderError.self) { try await question.ask("t", model: nil, effort: nil, folder: self.folder, timeout: 10) }
        agy.lock.withLock { agy.signedOut = false }
        #expect(await agy.wait { agy.alive == 0 })
        #expect(try await question.ask("t", model: nil, effort: nil, folder: folder, timeout: 10) == "t")
        #expect(agy.launches == 2 && agy.mostAlive == 1)
    }
}
