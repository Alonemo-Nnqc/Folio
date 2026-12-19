import Foundation
import FolioAgent
import FolioCore
import FolioTranslate
import Testing
@testable import FolioChat

/// Whatever the agent, it gets the user's rules, memory and skills.
@Suite struct SharedInstructionsTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "shared-\(UUID().uuidString)", directoryHint: .isDirectory)

    /// Stands in for any agent that speaks ACP and reads no files; writes down the prompts it gets.
    private func standIn(_ log: URL) throws -> URL {
        let script = root.appending(path: "agent")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try """
        #!/bin/sh
        while IFS= read -r line; do
          id=$(printf '%s' "$line" | sed -n 's/.*"id" *: *\\([0-9]*\\).*/\\1/p')
          case "$line" in
            *'initialize"'*) echo '{"jsonrpc":"2.0","id":'$id',"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true}}}';;
            *session*new*) echo '{"jsonrpc":"2.0","id":'$id',"result":{"sessionId":"s1"}}';;
            *session*load*) echo '{"jsonrpc":"2.0","id":'$id',"result":{}}';;
            *session*prompt*) printf '%s\\n' "$line" >> "\(log.path)"; echo '{"jsonrpc":"2.0","id":'$id',"result":{"stopReason":"end_turn"}}';;
            *) [ -n "$id" ] && echo '{"jsonrpc":"2.0","id":'$id',"result":{}}';;
          esac
        done
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    @MainActor @Test(arguments: LocalAgent.allCases.filter { !ChatCatalog.entry(for: $0).readsInstructions && ChatCatalog.entry(for: $0).driver == .acp })
    func agentsThatMayNotReadTheFolderAreToldOnce(agent: LocalAgent) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let log = root.appending(path: "log"), script = try standIn(log)
        let memory = AgentMemory(folder: root.appending(path: "memory"))
        try memory.update(.rules, with: "Answer briefly")
        try memory.update(.memory, with: "Works on segmentation")
        let source = root.appending(path: "quiz")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try "---\nname: paper-quiz\ndescription: >\n  Asks the reader\n  three questions.\n---\nAsk.".write(to: source.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
        let own = try ChatSkillLibrary.importSkills(from: source, into: root.appending(path: "skills")).map(\.folder)
        var environment = ChatEnvironment(chatsFolder: root.appending(path: "chats"), customSkills: own, customPaths: [agent: script.path])
        environment.memory = memory
        let library = try Library(root: root.appending(path: "library", directoryHint: .isDirectory))
        let session = ChatSession(library: library, environment: environment, agent: agent, model: nil, effort: nil, context: [])
        await session.send("One")
        await session.send("/paper-quiz about section 3")
        await session.close()
        let again = try ChatSession(library: library, environment: environment, conversation: session.conversation)
        await again.send("Three")
        await again.close()
        let prompts = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        try #require(prompts.count == 3)
        #expect(prompts.map { $0.contains("Answer briefly") && $0.contains("Works on segmentation") } == [true, false, false])
        #expect(prompts[0].contains("`paper-quiz`: Asks the reader three questions."))
        #expect(prompts[1].contains("\\nAsk.") && prompts[1].contains("about section 3"), "the skill itself goes along")
        #expect(session.messages[2].plainText == "/paper-quiz about section 3", "shown as it was typed")
    }

    @Test func aMessageCallsASkillByItsName() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        func skill(_ name: String, _ text: String) throws -> URL {
            let folder = root.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try text.write(to: folder.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
            return folder
        }
        let folders = [try skill("quiz", "Ask three questions."), try skill("long", String(repeating: "x", count: 50_000))]
        func prompt(_ text: String) -> String? { ReadingSkills.prompt(calling: text, folders: folders) }
        #expect(prompt("/quiz")?.contains("Ask three questions.") == true && prompt("/quiz\nthree")?.hasSuffix("\n\nthree") == true)
        #expect(prompt("/long") == "Use the long skill: read .agents/skills/long/SKILL.md and follow it.")
        #expect(prompt("/compact") == nil && prompt("quiz") == nil)
    }
}
