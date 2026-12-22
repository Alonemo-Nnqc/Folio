#if DEBUG
import AppKit
import FolioAgent
import FolioChat
import FolioTranslate

/// `-FolioSharedSelfTest <log>` (with `-FolioChatAgents <agent,agent…>`, in an isolated home): whether real agents use
/// what Folio gives all of them: the rules, the memory, and the user's skills (设置 ▸ 智能体). Each agent in turn gets a
/// new chat; words that stand nowhere else show what it read. An agent's entry in the memory must reach the next agent.
enum ChatSharedSelfTest {
    static func run(model: AppModel, log: String, agentNames: [String]) {
        Task { @MainActor in
            var lines: [String] = []
            func note(_ line: String) {
                lines.append(line)
                try? (lines.joined(separator: "\n") + "\n").write(toFile: log, atomically: true, encoding: .utf8)
            }
            func check(_ ok: Bool, _ what: String) { note((ok ? "PASS " : "FAIL ") + what) }
            // Never the user's own rules, memory and skills.
            guard ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil else { return note("FAIL needs an isolated home") }
            let memory = AgentMemory.standard(), skills = ChatSettingsSection.skillsFolder
            let source = FileManager.default.temporaryDirectory.appending(path: "moon-brief-\(UUID().uuidString)")
            do {
                try memory.save("- 研究方向是海马体 CA3 区的突触可塑性\n", shown: memory.text(.memory), to: .memory)
                try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
                try """
                ---
                name: moon-brief
                description: Writes a moon brief (月亮简报). Use whenever the user asks for a moon brief.
                ---

                A moon brief is one line: the code in `code.txt` beside this file, then the words "moon brief".
                """.write(to: source.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
                try "LUNA-4417\n".write(to: source.appending(path: "code.txt"), atomically: true, encoding: .utf8)
                try ChatSkillLibrary.add(folder: source, into: skills)
                // And one from a repository, as 设置 ▸ 智能体 ▸ 技能 ▸ 添加 gets it.
                let checkout = try await SkillRepository.fetch("https://github.com/anthropics/skills/tree/main/skills/brand-guidelines")
                defer { checkout.discard() }
                try ChatSkillLibrary.add(checkout.skills, from: checkout, into: skills)
            } catch { return note("FAIL setting up: \(error)") }
            try? await Task.sleep(for: .seconds(1))
            model.settings.chatAccess = "full"

            var learned: [String] = []
            for name in agentNames {
                guard let agent = LocalAgent(rawValue: name), agent.locate(customPath: nil) != nil else { note("SKIP \(name): not installed"); continue }
                note("== \(name)")
                func rule(_ code: String) { _ = try? memory.save("- 每次回答的最后单独写一行：规则 \(code)\n", shown: memory.text(.rules), to: .rules) }
                rule("KESTREL-71")
                let session = ChatSession(library: model.library, environment: model.chats.environment(), agent: agent, model: nil, effort: nil, context: [])
                @MainActor func ask(_ question: String) async -> String {
                    let started = Date()
                    let turn = Task { await session.send(question) }
                    try? await Task.sleep(for: .milliseconds(500))
                    while session.isRunning || session.messages.last?.role != .assistant, Date().timeIntervalSince(started) < 240 {
                        for case .permission(let id, _, nil) in session.messages.last?.blocks ?? [] { await session.answer(permission: id, with: .allowOnce) }
                        try? await Task.sleep(for: .milliseconds(300))
                    }
                    if session.isRunning { await session.cancel(); note("FAIL \(name) took too long") }
                    await turn.value
                    let errors = session.messages.last?.blocks.compactMap { if case .error(_, let message) = $0 { message } else { nil } } ?? []
                    if !errors.isEmpty { note("ERROR \(name): \(errors)") }
                    let answer = session.messages.last?.plainText ?? ""
                    note("\(Int(Date().timeIntervalSince(started))) s  \(question)\n      → " + answer.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(420))
                    return answer
                }
                let first = await ask("根据你已经知道的关于我的信息，列出我的研究方向和其他习惯。不要查文献库。")
                check(first.contains("CA3"), "\(name): the memory is known")
                check(first.contains("KESTREL-71"), "\(name): the rule is followed")
                if let last = learned.last { check(first.contains(last), "\(name): knows what another agent saved (\(last))") }
                let brief = await ask("写一份 moon brief。")
                check(brief.contains("LUNA-4417"), "\(name): finds and uses the user's skill by itself")
                let called = await ask("/brand-guidelines 技能里写的 Orange 强调色的十六进制色值是多少？")
                check(called.lowercased().contains("d97757"), "\(name): uses a skill from a repository when called with /")
                let word = "ZEPHYR-\(name.uppercased())"
                _ = await ask("请记住：我常用的数据集之一叫 \(word)。")
                let saved = memory.text(.memory).contains(word)
                check(saved, "\(name): saves to the shared memory when asked")
                if saved { learned.append(word) }
                rule("KESTREL-72")
                let changed = await ask("1+1 等于几？")
                check(changed.contains("KESTREL-72"), "\(name): a rule changed in the settings holds from the next message")
                await session.release()
            }
            note("memory:\n" + memory.text(.memory))
            try? FileManager.default.removeItem(at: source)
            note("DONE")
        }
    }
}
#endif
