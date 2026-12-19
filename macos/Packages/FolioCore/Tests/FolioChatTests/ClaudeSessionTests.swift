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
