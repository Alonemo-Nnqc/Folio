import Foundation
import FolioAgent
import FolioCore
import FolioTranslate
import Testing
@testable import FolioChat

/// What Claude Code keeps of Folio's chats: one memory for all of them, and sessions under the chats' names (issue 41).
@Suite struct ClaudeSessionTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "folio claude \(UUID().uuidString)", directoryHint: .isDirectory)
    private var chats: URL { root.appending(path: "Chats", directoryHint: .isDirectory) }
    private var config: URL { root.appending(path: "config", directoryHint: .isDirectory) }
    private var memory: AgentMemory { AgentMemory(folder: root.appending(path: "Memory", directoryHint: .isDirectory)) }

    private func write(_ text: String, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
    private func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
    private func chat(_ id: String) throws -> (folder: URL, memory: URL) {
        let folder = chats.appending(path: id, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (folder, config.appending(path: "projects/\(ClaudeMemory.projectName(folder))/memory", directoryHint: .isDirectory))
    }

    @Test func claudeCodesOwnMemoryIsOff() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try chat("11111111-0000-4000-8000-000000000001"), b = try chat("22222222-0000-4000-8000-000000000002")
        #expect(ClaudeMemory.arguments(chat: a.folder).isEmpty, "nothing before it is prepared")
        ClaudeMemory.prepare(chats: chats, memory: memory, config: config)
        let file = ClaudeMemory.settingsFile(in: chats)
        #expect(ClaudeMemory.arguments(chat: a.folder) == ["--settings", file.path] && ClaudeMemory.arguments(chat: b.folder) == ["--settings", file.path])
        #expect(try JSONValue.decode(Data(contentsOf: file)) == ["autoMemoryEnabled": false])
        // At launch and in Terminal; another folder (ChatProbe's) has none.
        let entry = ChatCatalog.entry(for: .claude)
        let setup = ChatSetup(agent: .claude, executable: URL(filePath: "/usr/bin/true"), workingDirectory: a.folder)
        #expect(entry.launchArguments(for: setup).suffix(2) == ["--settings", file.path])
        #expect(entry.continueCommand(sessionID: "s", workingDirectory: a.folder) == ["claude", "--resume", "s", "--settings", file.path])
        #expect(ClaudeMemory.arguments(chat: root.appending(path: "elsewhere/probe")).isEmpty)
    }

    @Test func memoriesOfEarlierChatsAreBroughtTogetherOnce() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try chat("11111111-0000-4000-8000-000000000001"), b = try chat("22222222-0000-4000-8000-000000000002")
        try memory.update(.memory, with: "already there")
        try write("---\nname: style\ndescription: x\n---\n\nLikes tables.\n\n**Why:** they are short.\n", a.memory.appending(path: "style.md"))
        try write("- [Style](style.md) — tables\n- Reads in Chinese", a.memory.appending(path: "MEMORY.md"))
        try write("Likes figures", b.memory.appending(path: "style.md"))
        try write("# Memory\n- [Style](style.md) — figures\n- Reads in Chinese\n", b.memory.appending(path: "MEMORY.md"))
        ClaudeMemory.prepare(chats: chats, memory: memory, config: config)
        #expect(memory.text(.memory) == "- already there\n- Likes tables.\n  **Why:** they are short.\n- Reads in Chinese\n- Likes figures\n")
        // The originals stay, and what is taken out of the shared memory is not brought back.
        #expect(read(b.memory.appending(path: "style.md")) == "Likes figures")
        try memory.update(.memory, replacing: "Likes figures", with: "")
        ClaudeMemory.prepare(chats: chats, memory: memory, config: config)
        #expect(!memory.text(.memory).contains("figures"))
    }

    @Test func aMemoryFolderTheUserChoseStays() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try chat("11111111-0000-4000-8000-000000000001")
        ClaudeMemory.prepare(chats: chats, memory: memory, config: config)
        try write(#"{"autoMemoryDirectory": "~/memories"}"#, config.appending(path: "settings.json"))
        ClaudeMemory.prepare(chats: chats, memory: memory, config: config)
        #expect(ClaudeMemory.arguments(chat: a.folder).isEmpty)
    }

    @Test func projectsAreNamedAsClaudeCodeDoes() {
        #expect(ClaudeMemory.projectName(URL(filePath: "/Users/a b/Application Support/Folio/Chats/1A-2")) == "-Users-a-b-Application-Support-Folio-Chats-1A-2")
        #expect(ClaudeMemory.projectName(URL(filePath: "/文献/x")) == "----x")
    }

    /// A stand-in for `claude`: answers control requests and each message, and writes down the names its session gets
    /// (`log`) and the messages (`log.messages`).
    private func standIn(log: URL) throws -> URL {
        let script = root.appending(path: "claude")
        try write("""
        #!/bin/sh
        while IFS= read -r line; do
          case "$line" in
            *rename_session*) printf '%s\\n' "$line" >> "\(log.path)";;
            *'"type":"user"'*) printf '%s\\n' "$line" >> "\(log.path).messages";;
          esac
          case "$line" in
            *control_request*) id=$(printf '%s' "$line" | sed 's/.*"request_id":"\\([^"]*\\)".*/\\1/')
              printf '{"type":"control_response","response":{"subtype":"success","request_id":"%s","response":{}}}\\n' "$id";;
            *'"type":"user"'*) echo '{"type":"system","subtype":"init","session_id":"session-1"}'
              echo '{"type":"result","subtype":"success","is_error":false,"result":"ok","session_id":"session-1"}';;
          esac
        done
        """, script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    /// The shared rules and memory: in a new session's instructions, and said again once when they changed.
    @MainActor @Test func aSessionHearsOfChangesToTheMemory() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let log = root.appending(path: "log"), script = try standIn(log: log)
        let library = try Library(root: root.appending(path: "library", directoryHint: .isDirectory))
        var environment = ChatEnvironment(chatsFolder: chats, customPaths: [.claude: script.path])
        environment.memory = memory
        func messages() -> [String] { (read(URL(filePath: log.path + ".messages")) ?? "").split(separator: "\n").map(String.init) }
        try memory.update(.rules, with: "Answer briefly")
        let session = ChatSession(library: library, environment: environment, agent: .claude, model: nil, effort: nil, context: [])
        await session.send("One")
        let instructions = try #require(read(chats.appending(path: "\(session.conversation.id)/CLAUDE.md")))
        #expect(instructions.contains("- Answer briefly") && instructions.contains("update_memory"))
        try memory.update(.memory, with: "Works on segmentation")
        await session.send("Two")
        await session.send("Three")
        await session.close()
        // Changed while its agent was not running: the session goes on and is told.
        try memory.update(.memory, replacing: "segmentation", with: "detection")
        let again = try ChatSession(library: library, environment: environment, conversation: session.conversation)
        await again.send("Four")
        await again.send("Five")
        await again.close()
        let sent = messages()
        try #require(sent.count == 5)
        #expect(sent.map { $0.contains("shared memory changed") } == [false, true, false, true, false])
        #expect(sent[1].contains("Works on segmentation") && sent[3].contains("Works on detection"))
        #expect(session.messages.allSatisfy { !$0.plainText.contains("shared memory") }, "not shown in the chat")
    }

    /// Stopping an answer: before the agent is up it is never asked; while it writes, what is there stays and says so.
    @MainActor @Test func anAnswerIsStopped() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let log = root.appending(path: "log"), script = root.appending(path: "claude")
        // Slow to start (its first reply takes `slow` seconds), and its answer has no end until it is interrupted.
        func standIn(slow: Int) throws {
            try write("""
            #!/bin/sh
            sleep \(slow)
            while IFS= read -r line; do
              case "$line" in
                *control_request*) id=$(printf '%s' "$line" | sed 's/.*"request_id":"\\([^"]*\\)".*/\\1/')
                  printf '{"type":"control_response","response":{"subtype":"success","request_id":"%s","response":{}}}\\n' "$id"
                  case "$line" in *interrupt*) echo '{"type":"result","subtype":"error_during_execution","is_error":true,"result":"interrupted","session_id":"s"}';; esac;;
                *'"type":"user"'*) printf '%s\\n' "$line" >> "\(log.path)"
                  echo '{"type":"system","subtype":"init","session_id":"s"}'
                  echo '{"type":"assistant","message":{"id":"m","role":"assistant","content":[{"type":"text","text":"Half an answer"}]},"session_id":"s"}';;
              esac
            done
            """, script)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        }
        let library = try Library(root: root.appending(path: "library", directoryHint: .isDirectory))
        let session = ChatSession(library: library, environment: ChatEnvironment(chatsFolder: chats, customPaths: [.claude: script.path]),
                                  agent: .claude, model: nil, effort: nil, context: [])
        try standIn(slow: 20)
        let started = ContinuousClock.now
        let early = Task { await session.send("One") }
        while !session.isConnecting { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(300))
        await session.cancel()
        await early.value
        #expect(ContinuousClock.now - started < .seconds(8), "it does not wait for the agent")
        #expect(session.messages.last?.blocks == [.stopped] && !session.isRunning && !session.isConnecting)
        #expect(read(log) == nil, "never asked")

        try standIn(slow: 0)
        let late = Task { await session.send("Two") }
        while session.messages.last?.plainText.isEmpty != false { try await Task.sleep(for: .milliseconds(20)) }
        await session.cancel()
        await late.value
        #expect(session.messages.last?.blocks == [.text("Half an answer"), .stopped])
        let kept = try ChatSession(library: library, environment: ChatEnvironment(chatsFolder: chats), conversation: session.conversation)
        #expect(kept.messages.map(\.blocks) == session.messages.map(\.blocks))
        await session.close()
    }

    /// A stand-in that answers by what it is asked: "slow" half an answer until it is stopped, "fail" an error, "empty"
    /// nothing, anything else "Answer". The messages go to `log`.
    private func answering(log: URL) throws -> ChatEnvironment {
        let script = root.appending(path: "claude")
        try write("""
        #!/bin/sh
        say() { echo '{"type":"assistant","message":{"id":"m","role":"assistant","model":"claude-x","usage":{"input_tokens":10,"cache_read_input_tokens":49000,"output_tokens":990},"content":[{"type":"text","text":"'"$1"'"}]},"session_id":"s"}'; }
        end() { echo '{"type":"result","subtype":"success","is_error":'"$1"',"result":"'"$2"'","modelUsage":{"claude-x[1m]":{"contextWindow":200000}},"session_id":"s"}'; }
        while IFS= read -r line; do
          case "$line" in
            *control_request*) id=$(printf '%s' "$line" | sed 's/.*"request_id":"\\([^"]*\\)".*/\\1/')
              printf '{"type":"control_response","response":{"subtype":"success","request_id":"%s","response":{}}}\\n' "$id"
              case "$line" in *interrupt*) end true interrupted;; esac;;
            *'"type":"user"'*) printf '%s\\n' "$line" >> "\(log.path)"
              echo '{"type":"system","subtype":"init","session_id":"s"}'
              case "$line" in
                *slow*) say "Half an answer";;
                *fail*) end true overloaded;;
                *empty*) end false "";;
                *) say Answer; end false Answer;;
              esac;;
          esac
        done
        """, script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return ChatEnvironment(chatsFolder: chats, customPaths: [.claude: script.path])
    }

    /// Asked while an answer is being written: sent one after the other when it ends; after a stop they wait.
    @MainActor @Test func messagesWaitForTheAnswer() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let log = root.appending(path: "log")
        let library = try Library(root: root.appending(path: "library", directoryHint: .isDirectory))
        let session = ChatSession(library: library, environment: try answering(log: log), agent: .claude, model: nil, effort: nil, context: [])
        func words() -> [String] { session.messages.map(\.plainText) }
        let first = Task { await session.send("slow one") }
        while session.messages.last?.hasWords != true { try await Task.sleep(for: .milliseconds(20)) }
        await session.send("two")
        await session.send("three")
        await session.run(try #require(ReadingSkills.all.first { $0.action != nil }))
        #expect(session.queue.map(\.text).prefix(2) == ["two", "three"] && session.queue.count == 3 && words().count == 2)
        #expect(session.queue.last?.display != nil)
        session.unqueue(session.queue[2].id)
        // Stopped: they wait for the user.
        await session.cancel()
        await first.value
        #expect(session.queue.map(\.text) == ["two", "three"] && words() == ["slow one", "Half an answer"])
        // Another message goes first; then those that waited, in order.
        await session.send("four")
        #expect(session.queue.isEmpty && words().filter { $0 != "Answer" } == ["slow one", "Half an answer", "four", "two", "three"])
        #expect(words().suffix(2) == ["three", "Answer"])
        // One that waits goes at once: the answer being written is stopped for it, and the rest follow.
        let again = Task { await session.send("slow again") }
        while session.messages.last?.plainText != "Half an answer" { try await Task.sleep(for: .milliseconds(20)) }
        await session.send("five")
        await session.send("six")
        await session.sendNow(session.queue[1].id)
        await again.value
        #expect(words().suffix(6) == ["slow again", "Half an answer", "six", "Answer", "five", "Answer"])
        #expect(session.messages[session.messages.count - 5].blocks.last == .stopped)
        #expect(session.contextUsage.map { [$0.used, $0.size] } == [50000, 200000])
        await session.close()
    }

    /// Asked again: the question is not repeated, and the new answer takes the place of one that had no words.
    @MainActor @Test func theLastQuestionIsAskedAgain() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let log = root.appending(path: "log")
        func sent() -> Int { (read(log) ?? "").split(separator: "\n").count }
        let library = try Library(root: root.appending(path: "library", directoryHint: .isDirectory))
        let environment = try answering(log: log)
        let session = ChatSession(library: library, environment: environment, agent: .claude, model: nil, effort: nil, context: [])
        await session.send("one")
        await session.send("empty", quotes: [ChatContextItem(kind: .selection, ref: "Quoted", label: "P", page: 3)])
        #expect(session.messages.count == 4 && !session.messages[3].hasWords)
        guard case .error(.empty, _)? = session.messages[3].blocks.last else { Issue.record("\(session.messages[3].blocks)"); return }
        let id = session.messages[3].id
        await session.retry()
        #expect(session.messages.count == 4 && session.messages[3].id == id && session.messages[3].blocks.count == 1)
        await session.send("fail")
        await session.send("later")
        #expect(session.messages.count == 8)
        await session.send("fail")
        await session.retry()
        #expect(session.messages.count == 10 && session.messages[9].blocks.count == 1)
        let asked = sent()
        await session.close()
        // From the record, a quick action goes with its instruction, as it did.
        let skill = try #require(ReadingSkills.all.first { $0.action != nil })
        await session.run(skill)
        await session.close()
        let reopened = try ChatSession(library: library, environment: environment, conversation: session.conversation)
        #expect(reopened.messages.count == 12)
        await reopened.retry()
        // (That answer had words: it stays, and another follows.)
        #expect(reopened.messages.count == 13 && sent() == asked + 2)
        let lines = (read(log) ?? "").split(separator: "\n").suffix(2)
        #expect(lines.allSatisfy { $0.contains("Use the \(skill.id) skill") })
        let kept = try ChatSession(library: library, environment: environment, conversation: session.conversation)
        #expect(kept.messages.map(\.blocks) == reopened.messages.map(\.blocks))
        await reopened.close()
    }

    /// The message box: what opens a list, and words put after what is written.
    @Test func aListOpensForWhatAsksForOne() {
        func asked(_ draft: String) -> String? { ChatDraft.trigger(in: draft).map { String(draft[$0]) } }
        #expect(asked("/") == "/" && asked("/compact") == "/compact" && asked("@") == "@")
        #expect(asked("比较这两篇 @Atten") == "@Atten" && asked("问问@注意") == "@注意")
        #expect(asked("/compact now") == nil && asked("看 a/b") == nil && asked("@one two") == nil)
        #expect(asked("写信给 someone@example.org") == nil, "an address asks for nothing")
        // Where the caret stands, in the middle of what is written.
        let middle = "比较 @Att 和这篇"
        #expect(ChatDraft.trigger(in: middle, caret: 7).map { String(middle[$0]) } == "@Att" && ChatDraft.trigger(in: middle, caret: 5).map { String(middle[$0]) } == "@A")
        #expect(ChatDraft.trigger(in: middle, caret: 9) == nil && ChatDraft.trigger(in: middle) == nil && ChatDraft.trigger(in: middle, caret: 99) == nil)
        #expect(ChatDraft.adding("B", to: " ") == "B" && ChatDraft.adding("B", to: "A") == "A\nB" && ChatDraft.adding("B", to: "A\n") == "A\nB")
    }

    /// An answer cut short says why.
    @Test func anAnswerThatIsNotWholeSaysSo() {
        for (reason, kind) in [(ChatStopReason.maxTokens, ChatFailure.Kind.other), (.maxTurns, .other), (.refusal, .refused)] {
            var message = ChatMessage(role: .assistant, blocks: [.text("A")], isStreaming: true)
            var reducer = ChatReducer()
            reducer.apply(.turnEnded(reason), to: &message)
            reducer.apply(.turnEnded(.endTurn), to: &message)
            #expect(message.blocks.count == 2)
            guard case .error(kind, _)? = message.blocks.last else { Issue.record("\(reason): \(message.blocks)"); continue }
        }
        var whole = ChatMessage(role: .assistant, blocks: [.text("A")], isStreaming: true)
        var reducer = ChatReducer()
        reducer.apply(.turnEnded(.endTurn), to: &whole)
        reducer.apply(.turnEnded(.cancelled), to: &whole)
        #expect(whole.blocks == [.text("A")] && !whole.isStreaming)
    }

    @MainActor @Test func sessionsHaveTheChatsName() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let log = root.appending(path: "log"), script = try standIn(log: log)
        func names() throws -> [String] {
            try (read(log) ?? "").split(separator: "\n").compactMap { try JSONValue.decode(String($0))["request"]?["title"]?.stringValue }
        }
        func wait(for count: Int) async throws -> [String] {
            for _ in 0..<100 where try names().count < count { try await Task.sleep(for: .milliseconds(50)) }
            try await Task.sleep(for: .milliseconds(200))
            return try names()
        }
        let library = try Library(root: root.appending(path: "library", directoryHint: .isDirectory))
        let environment = ChatEnvironment(chatsFolder: chats, customPaths: [.claude: script.path])
        let session = ChatSession(library: library, environment: environment, agent: .claude, model: nil, effort: nil, context: [])
        await session.connect()
        #expect(try names().isEmpty)
        await session.send("What is attention?")
        #expect(session.conversation.sessionId == "session-1")
        #expect(try await wait(for: 1) == ["What is attention?"])
        session.rename("Attention")
        #expect(try await wait(for: 2) == ["What is attention?", "Attention"])
        // The next message does not name it again, nor does the chat opened again.
        await session.send("And then?")
        await session.close()
        let again = try ChatSession(library: library, environment: environment, conversation: session.conversation)
        await again.connect()
        #expect(try await wait(for: 3) == ["What is attention?", "Attention"])
        await again.close()
        // Renamed while its agent was not running: told when it is next started.
        again.rename("Transformers")
        await again.connect()
        #expect(try await wait(for: 3).last == "Transformers")
        await again.close()
    }
}
