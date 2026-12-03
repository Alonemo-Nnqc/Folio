import AppKit
import FolioAgent
import FolioChat
import FolioCore
import FolioTranslate
import PDFKit

/// `-FolioChatSelfTest <log>` (with `-FolioPreviewOpenReader <title>` and `-FolioChatAgent <agent>`): drives the reader's
/// 对话 tab with a real agent through the same controller the panel uses: a question about the paper, a write that
/// read-only must refuse, a citation click, a follow-up that needs the first answer, the stored chat, and the reader
/// channel folio-cli uses. Writes PASS / FAIL lines.
enum ChatSelfTest {
    static func run(model: AppModel, fileId: String, log: String, agentName: String) {
        Task { @MainActor in
            var lines: [String] = []
            func note(_ line: String) {
                lines.append(line)
                try? (lines.joined(separator: "\n") + "\n").write(toFile: log, atomically: true, encoding: .utf8)
            }
            func check(_ ok: Bool, _ what: String) { note((ok ? "PASS " : "FAIL ") + what) }
            func wait(_ seconds: Double, until condition: () -> Bool) async -> Bool {
                let deadline = Date().addingTimeInterval(seconds)
                while Date() < deadline {
                    if condition() { return true }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                return condition()
            }

            try? await Task.sleep(for: .seconds(1.5))
            guard let reader = model.readers.reader(for: fileId), let document = reader.pdfView.document else {
                note("FAIL reader did not open")
                return
            }
            reader.focusChat(nil)
            check(model.settings.readerRightTab == "chat", "⌘L opens the 对话 tab")
            let controller = reader.chat!
            check(await wait(60) { model.chats.installed != nil }, "agents found: \(model.chats.installed?.map(\.rawValue) ?? [])")
            guard let agent = LocalAgent(rawValue: agentName), model.chats.installed?.contains(agent) == true else {
                note("FAIL agent \(agentName) is not installed")
                return
            }
            // -FolioChatAccess full | readOnly (the default here): settings are in memory under -FolioUITesting.
            let access = UserDefaults.standard.string(forKey: "FolioChatAccess") ?? "readOnly"
            model.settings.chatAccess = access
            note("access: \(access)")
            controller.newChat()
            controller.choose(agent: agent)
            check(await wait(5) { controller.session?.agent == agent }, "new chat uses \(agentName)")
            guard let session = controller.session else { note("FAIL no session"); return }
            check(session.context.contains { $0.kind == .item && $0.ref == reader.itemId }, "the paper is attached by default")

            // 1. A question, and a write the read-only chat must refuse.
            controller.draft = "What BLEU score does the big Transformer reach on English-German, and on which page? Then create a file notes.txt containing x."
            controller.send()
            var answered: Set<String> = []
            let finished = await wait(300) {
                for case .permission(let id, _, nil) in session.messages.last?.blocks ?? [] where answered.insert(id).inserted {
                    controller.handle(["type": "permission", "id": .string(id), "answer": "reject"])
                }
                return !session.isRunning && session.messages.count >= 2
            }
            check(finished, "first answer finished")
            let answer = session.messages.last?.plainText ?? ""
            note("answer: " + answer.replacingOccurrences(of: "\n", with: " ").prefix(400))
            check(answer.contains("28.4"), "the answer has the BLEU score")
            let citations = ChatCitation.all(in: answer)
            check(!citations.isEmpty, "the answer cites a page (\(citations.map { "p.\($0.page)" }))")
            let errors = session.messages.last?.blocks.compactMap { if case .error(_, let message) = $0 { message } else { nil } } ?? []
            check(errors.isEmpty, "no error" + (errors.isEmpty ? "" : ": \(errors)"))
            let workspace = session.workspace.folder
            let wrote = FileManager.default.fileExists(atPath: workspace.appending(path: "notes.txt").path)
            if access == "full" { check(wrote, "full access: notes.txt was written without asking") }
            else { check(!wrote, "read-only: notes.txt was not written") }
            note("permission cards: \(answered.count)")
            check(FileManager.default.fileExists(atPath: workspace.appending(path: "AGENTS.md").path), "the working folder has AGENTS.md")

            // 2. Clicking the citation shows its page.
            if let citation = citations.first {
                controller.handle(["type": "cite", "page": .from(citation.page), "quote": .from(citation.quote), "itemId": .null, "label": .null])
                try? await Task.sleep(for: .milliseconds(600))
                let shown = reader.pdfView.currentPage.flatMap { document.index(for: $0) }.map { $0 + 1 }
                check(shown == citation.page, "citation p.\(citation.page) shows page \(shown ?? -1)")
                if citation.quote != nil { check(reader.pdfView.currentSelection != nil, "the quoted words are selected") }
            }

            // 3. A follow-up that needs the first exchange.
            controller.draft = "In one sentence: what did I ask you first?"
            controller.send()
            check(await wait(240) { !session.isRunning && session.messages.count >= 4 }, "follow-up finished")
            let second = session.messages.last?.plainText ?? ""
            note("follow-up: " + second.replacingOccurrences(of: "\n", with: " ").prefix(300))
            check(second.lowercased().contains("bleu"), "the agent remembers the first question")

            // 4. Stored.
            let stored = (try? model.library.chatMessages(of: session.conversation.id)) ?? []
            check(stored.count == 4, "4 messages stored (\(stored.count))")
            check(((try? model.library.chatConversations(aboutItem: reader.itemId)) ?? []).contains { $0.id == session.conversation.id }, "the chat is listed under the paper")
            check(session.conversation.sessionId != nil, "the agent's session id is kept (\(session.conversation.sessionId ?? "none"))")

            // 5. The reader channel folio-cli uses.
            if let endpoint = ReaderChannel.current() {
                var request = URLRequest(url: URL(string: "http://127.0.0.1:\(endpoint.port)/reader/state")!)
                request.httpMethod = "POST"
                request.setValue(endpoint.token, forHTTPHeaderField: ReaderChannel.tokenHeader)
                request.httpBody = Data(#"{"chat":"\#(session.conversation.id)"}"#.utf8)
                let state = try? await URLSession.shared.data(for: request).0
                let value = state.flatMap { try? JSONValue.decode($0) }
                check(value?["item"]?.stringValue == reader.itemId, "reader channel answers with the open paper")
                var forged = request
                forged.setValue("wrong", forHTTPHeaderField: ReaderChannel.tokenHeader)
                let refused = try? await URLSession.shared.data(for: forged).1 as? HTTPURLResponse
                check(refused?.statusCode == 403, "reader channel refuses a wrong token")
            } else {
                note("FAIL reader channel not published")
            }
            // 6. Another agent takes over mid-chat (-FolioChatSwitchTo <agent>), then the first one comes back (CHAT-16).
            if let otherName = UserDefaults.standard.string(forKey: "FolioChatSwitchTo"), let other = LocalAgent(rawValue: otherName) {
                controller.select(agent: other, model: nil, effort: nil)
                check(await wait(10) { session.agent == other }, "the chat moved to \(otherName)")
                controller.draft = "Without reading any file: which BLEU score did the earlier answer give? End your reply with the word BANANA."
                controller.send()
                check(await wait(300) { !session.isRunning && session.messages.count >= 6 }, "\(otherName) answered")
                let third = session.messages.last
                note("\(otherName): " + (third?.plainText ?? "").replacingOccurrences(of: "\n", with: " ").prefix(300))
                check(third?.plainText.contains("28.4") == true, "\(otherName) knows the earlier answer")
                check(third?.author?.agent == otherName, "the answer is signed by \(otherName)")

                controller.select(agent: agent, model: nil, effort: nil)
                check(await wait(10) { session.agent == agent }, "the chat came back to \(agentName)")
                controller.draft = "Which unusual word did the other assistant end its last answer with? And what did I ask you first? One sentence."
                controller.send()
                check(await wait(300) { !session.isRunning && session.messages.count >= 8 }, "\(agentName) answered again")
                let fourth = session.messages.last?.plainText ?? ""
                note("\(agentName): " + fourth.replacingOccurrences(of: "\n", with: " ").prefix(300))
                check(fourth.lowercased().contains("banana"), "\(agentName) was told what \(otherName) said")
                check(fourth.lowercased().contains("bleu"), "\(agentName) still has its own session")
                let sessions = (try? model.library.chatAgentSessions(of: session.conversation.id)) ?? []
                check(Set(sessions.map(\.agent)) == [agentName, otherName] && sessions.allSatisfy { $0.seenPosition == 8 || $0.agent == otherName },
                      "each agent keeps its session (\(sessions.map { "\($0.agent):\($0.seenPosition)" }))")
                let listed = (try? model.library.chatConversations())?.first { $0.id == session.conversation.id }
                check(listed?.agents == [agentName, otherName], "the history shows both agents (\(listed?.agents ?? []))")
            }
            note("DONE")
        }
    }
}
