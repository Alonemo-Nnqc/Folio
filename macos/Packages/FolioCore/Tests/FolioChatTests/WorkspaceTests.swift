import CoreGraphics
import AppKit
import Foundation
import Testing
import FolioAgent
@testable import FolioChat
@testable import FolioCore

/// A PDF with one line of text per page.
func makePDF(pages: [String]) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "folio-chat-\(UUID().uuidString).pdf")
    var box = CGRect(x: 0, y: 0, width: 400, height: 300)
    guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { throw CocoaError(.fileWriteUnknown) }
    for text in pages {
        context.beginPDFPage(nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 12)]))
        context.textPosition = CGPoint(x: 20, y: 150)
        CTLineDraw(line, context)
        context.endPDFPage()
    }
    context.closePDF()
    return url
}

@Suite struct WorkspaceTests {
    func paper(_ library: Library, title: String, pages: [String]) throws -> String {
        var metadata = Metadata(title: title)
        metadata.authors = [Author(family: "Vaswani", given: "Ashish")]
        metadata.year = 2017
        guard case .created(let id) = try library.createItem(metadata) else { throw CocoaError(.fileWriteUnknown) }
        _ = try library.addFiles([try makePDF(pages: pages)], toItem: id, autoRename: false)
        return id
    }

    @Test func writesPapersWithPageMarkersAndInstructions() throws {
        let library = try Library.temporary()
        let first = try paper(library, title: "Attention Is All You Need", pages: ["Self-attention replaces recurrence.", "It reaches 28.4 BLEU."])
        let second = try paper(library, title: "BERT: Pre-training / Transformers", pages: ["Masked language modelling."])
        try library.setNote("My note on BERT", for: second)
        let folder = FileManager.default.temporaryDirectory.appending(path: "chat-\(UUID().uuidString)")
        let workspace = ChatWorkspace(folder: folder, language: "zh-Hans")
        let papers = try workspace.prepare([ChatContextItem(kind: .item, ref: first, label: "Attention"),
                                            ChatContextItem(kind: .item, ref: second, label: "BERT"),
                                            ChatContextItem(kind: .selection, ref: "28.4 BLEU", label: "Attention", page: 2, itemId: first)],
                                           library: library)
        #expect(papers.map(\.label) == ["P1", "P2"])
        #expect(papers[0].pageCount == 2)
        // The document itself, not text taken out of it (CHAT-22); nothing in the folder is the extracted text.
        let original = try #require(library.snapshot().files(of: first).first)
        let copy = folder.appending(path: try #require(papers[0].documentFile))
        #expect(papers[0].documentFile == "context/P1 - Attention Is All You Need.pdf")
        #expect(try Data(contentsOf: copy) == Data(contentsOf: library.fileURL(for: original)))
        #expect(!FileManager.default.fileExists(atPath: copy.deletingPathExtension().appendingPathExtension("md").path))
        // Path separators in titles never make folders.
        #expect(papers[1].documentFile == "context/P2 - BERT Pre-training Transformers.pdf")
        #expect(papers[1].noteFile != nil)
        let instructions = try String(contentsOf: folder.appending(path: "AGENTS.md"), encoding: .utf8)
        #expect(instructions.contains("**P1**: Attention Is All You Need (2 pages)"))
        #expect(instructions.contains("Simplified Chinese"))
        #expect(instructions.contains("selection-3.md"))
        #expect(try String(contentsOf: folder.appending(path: "CLAUDE.md"), encoding: .utf8) == instructions)
        let skill = try String(contentsOf: folder.appending(path: ".agents/skills/explain-paper/SKILL.md"), encoding: .utf8)
        #expect(skill.hasPrefix("---\nname: explain-paper\n"))
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: ".claude/skills/figure-tour/SKILL.md").path))
        // What Folio needs from an answer is said once, in the instructions; how to write is not.
        #expect(instructions.contains("[p.5 \"attention weights are computed as\"]") && instructions.contains("folio-figure"))
        #expect(!instructions.contains("Keep answers focused"))

        let manifest = ChatWorkspace.manifest(papers: papers, extras: [ChatContextItem(kind: .selection, ref: "28.4 BLEU", label: "x", page: 2)])
        #expect(manifest.contains("P1: Attention Is All You Need — context/P1 - Attention Is All You Need.pdf"))
        #expect(!manifest.contains("Self-attention replaces recurrence"))
        #expect(manifest.contains("The user selected on page 2: \"28.4 BLEU\""))
    }

    @Test func documentsGoOncePerSessionAndWithinLimits() throws {
        let library = try Library.temporary()
        let ids = try ["A", "B"].map { try paper(library, title: $0, pages: ["one", "two"]) }
        let folder = FileManager.default.temporaryDirectory.appending(path: "chat-\(UUID().uuidString)")
        let workspace = ChatWorkspace(folder: folder)
        let context = folder.appending(path: "context")
        try FileManager.default.createDirectory(at: context, withIntermediateDirectories: true)
        // Text an earlier version extracted goes; what an agent wrote stays.
        try "old".write(to: context.appending(path: "P1 - A.md"), atomically: true, encoding: .utf8)
        try "mine".write(to: context.appending(path: "notes.md"), atomically: true, encoding: .utf8)
        let papers = try workspace.prepare(ids.map { ChatContextItem(kind: .item, ref: $0, label: "x") }, library: library)
        #expect(!FileManager.default.fileExists(atPath: context.appending(path: "P1 - A.md").path))
        #expect(FileManager.default.fileExists(atPath: context.appending(path: "notes.md").path))
        let files = workspace.attachments(papers: papers, extras: [])
        #expect(files.map(\.id) == ids && files.allSatisfy { $0.pageCount == 2 && $0.byteCount > 0 })
        #expect(workspace.given(to: "s1").isEmpty)
        workspace.remember(given: [ids[0]], to: "s1")
        #expect(workspace.given(to: "s1") == [ids[0]] && workspace.given(to: "s2").isEmpty && workspace.given(to: nil).isEmpty)

        func file(_ id: String, pages: Int, bytes: Int) -> ChatAttachment { ChatAttachment(id: id, url: context, pageCount: pages, byteCount: bytes) }
        let mixed = [file("a", pages: 60, bytes: 1), file("b", pages: 60, bytes: 1), file("c", pages: 40, bytes: 1), file("d", pages: 0, bytes: ChatAttachment.byteLimit)]
        #expect(ChatAttachment.fitting(mixed).map(\.id) == ["a", "c"])
    }

    @Test func groupBringsItsPapers() throws {
        let library = try Library.temporary()
        let group = try library.createGroup(name: "Transformers")
        let id = try paper(library, title: "A", pages: ["one"])
        _ = try library.addItems([id], toGroup: group.id, includeSubgroups: false)
        let folder = FileManager.default.temporaryDirectory.appending(path: "chat-\(UUID().uuidString)")
        let papers = try ChatWorkspace(folder: folder).prepare([ChatContextItem(kind: .group, ref: group.id, label: "Transformers")], library: library)
        #expect(papers.map(\.itemId) == [id])
    }

    /// A large group goes as a list of its papers (CHAT-17): the agent reads the ones it needs with the tools.
    @Test func largeGroupGoesAsAList() throws {
        let library = try Library.temporary()
        let group = try library.createGroup(name: "Big")
        var ids: [String] = []
        for index in 0...ChatWorkspace.wholeCollectionLimit {
            guard case .created(let id) = try library.createItem(Metadata(title: "Paper \(index)")) else { throw CocoaError(.fileWriteUnknown) }
            ids.append(id)
        }
        _ = try library.addItems(ids, toGroup: group.id, includeSubgroups: false)
        let folder = FileManager.default.temporaryDirectory.appending(path: "chat-\(UUID().uuidString)")
        let workspace = ChatWorkspace(folder: folder)
        let papers = try workspace.prepare([ChatContextItem(kind: .group, ref: group.id, label: "Big")], library: library)
        #expect(papers.isEmpty)
        let list = try String(contentsOf: folder.appending(path: "context/group-1 - Big.md"), encoding: .utf8)
        #expect(list.contains("13 papers") && list.contains("Paper 12") && list.contains(ids[0]))
        #expect(try String(contentsOf: folder.appending(path: "AGENTS.md"), encoding: .utf8).contains("context/group-1 - Big.md"))
    }

    @Test func selectionKeepsPageAndPaperWhenStored() {
        let item = ChatContextItem(kind: .selection, ref: "quoted \"text\"", label: "Attention", page: 4, itemId: "i1")
        let back = ChatContextItem(record: ChatContextRecord(conversationId: "c", position: 0, kind: .selection, ref: item.storedRef, label: item.label))
        #expect(back == item)
    }
}

@Suite struct TranscriptTests {
    @Test func reducerBuildsTheAnswer() {
        var reducer = ChatReducer()
        var message = ChatMessage(role: .assistant, isStreaming: true)
        let start = Date()
        reducer.apply(.thoughtChunk("Let me "), to: &message, now: start)
        reducer.apply(.thoughtChunk("read it."), to: &message, now: start)
        reducer.apply(.toolCall(ChatToolCall(id: "t1", title: "Read paper.md", kind: .read, status: .inProgress)), to: &message, now: start.addingTimeInterval(2))
        reducer.apply(.toolCallUpdate(ChatToolCallPatch(id: "t1", status: .completed, output: "28.4 BLEU")), to: &message)
        reducer.apply(.messageChunk("It reaches "), to: &message)
        reducer.apply(.messageChunk("28.4 BLEU [p.2]."), to: &message)
        reducer.apply(.permission(ChatPermissionRequest(id: "p1", toolCall: ChatToolCall(id: "t2", title: "rm x", kind: .execute), options: [])), to: &message)
        reducer.apply(.turnEnded(.endTurn), to: &message)

        #expect(message.blocks.count == 4)
        #expect(message.blocks[0] == .thought("Let me read it.", seconds: 2))
        if case .tool(let call) = message.blocks[1] { #expect(call.status == .completed && call.output == "28.4 BLEU") } else { Issue.record("no tool") }
        #expect(message.blocks[2] == .text("It reaches 28.4 BLEU [p.2]."))
        // Never answered before the turn ended.
        if case .permission(_, _, let answer) = message.blocks[3] { #expect(answer == .cancelled) } else { Issue.record("no card") }
        #expect(!message.isStreaming)
    }

    @Test func storedContentRoundTrips() {
        var message = ChatMessage(role: .assistant, blocks: [
            .quote("selected", page: 3, label: "P1"),
            .thought("hmm", seconds: 1.5),
            .tool(ChatToolCall(id: "t", title: "Read", kind: .read, status: .completed, input: "a.md", output: "x", locations: ["/a.md"])),
            .plan([ChatPlanEntry(content: "Read", status: .completed)]),
            .permission(id: "p", call: ChatToolCall(id: "c", title: "rm", kind: .execute, status: .pending), answer: .reject),
            .context(["BERT"]),
            .text("Answer [p.2]"),
            .error(.needsSetup, "Please log in"),
        ])
        message.usage = ChatUsage(inputTokens: 10, outputTokens: 2)
        let restored = ChatMessage(id: message.id, role: .assistant, storedContent: message.storedContent, date: message.date)
        #expect(restored.blocks == message.blocks)
        #expect(restored.usage == message.usage)
    }

    @Test func citationsAreFound() {
        let text = #"Scores reach 28.4 [p.2 "It reaches 28.4 BLEU"], see also [P2 p.5] and [p. 7] but not [1] or [p.x]."#
        let found = ChatCitation.all(in: text)
        #expect(found == [ChatCitation(paper: nil, page: 2, quote: "It reaches 28.4 BLEU"), ChatCitation(paper: "P2", page: 5, quote: nil),
                          ChatCitation(paper: nil, page: 7, quote: nil)])
    }

    @Test func skillsThatAreOffStayOutAndOwnSkillsGoIn() throws {
        let library = try Library.temporary()
        let first = try WorkspaceTests().paper(library, title: "Attention", pages: ["Self-attention."])
        let root = FileManager.default.temporaryDirectory.appending(path: "skills-\(UUID().uuidString)")
        // A skill of the user's own, imported into Folio's folder.
        let source = root.appending(path: "source/My Skill")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try "---\nname: Paper Quiz\ndescription: Asks the reader questions.\n---\n\nAsk three questions.".write(to: source.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
        let own = try ChatSkillLibrary.importSkills(from: source, into: root.appending(path: "Skills"))
        #expect(own.map(\.id) == ["paper-quiz"] && own.first?.description == "Asks the reader questions.")
        #expect(ChatSkillLibrary.list(in: root.appending(path: "Skills")).map(\.name) == ["Paper Quiz"])
        // A folder with nothing in the skill format is refused.
        let empty = root.appending(path: "nothing")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        #expect(throws: ChatSkillLibrary.ImportError.self) { try ChatSkillLibrary.importSkills(from: empty, into: root.appending(path: "Empty")) }

        let folder = root.appending(path: "chat")
        let skills = ReadingSkills.all.filter { $0.id != "critical-review" }
        try ChatWorkspace(folder: folder, skills: skills, ownSkills: own.map(\.folder)).prepare([ChatContextItem(kind: .item, ref: first, label: "A")], library: library)
        let instructions = try String(contentsOf: folder.appending(path: "AGENTS.md"), encoding: .utf8)
        // Skills are found where they are, not listed in every chat's instructions.
        #expect(!instructions.contains("critical-review") && !instructions.contains("Paper Quiz") && instructions.contains("Read one only when"))
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: ".agents/skills/critical-review").path))
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: ".claude/skills/paper-quiz/SKILL.md").path))
        // Turned off later: gone from the folder the next time it is prepared.
        try ChatWorkspace(folder: folder, skills: skills.filter { $0.id != "glossary" }, ownSkills: []).prepare([ChatContextItem(kind: .item, ref: first, label: "A")], library: library)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: ".agents/skills/glossary").path))
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: ".agents/skills/paper-quiz").path))
    }

    @Test func aChatWithoutPapersGetsOnlyTheLibrarySkills() throws {
        let library = try Library.temporary()
        let folder = FileManager.default.temporaryDirectory.appending(path: "chat-\(UUID().uuidString)")
        try ChatWorkspace(folder: folder).prepare([], library: library)
        let skills = try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: ".agents/skills").path)
        #expect(Set(skills) == Set(ReadingSkills.all.filter { $0.place == .library }.map(\.id)))
        let instructions = try String(contentsOf: folder.appending(path: "AGENTS.md"), encoding: .utf8)
        #expect(!instructions.contains("Page citations") && !instructions.contains("folio-figure") && instructions.contains("LaTeX"))
    }

    @Test func figureRegionFollowsItsLabelsAndCaption() {
        let page = CGRect(x: 0, y: 0, width: 600, height: 800)
        let caption = CGRect(x: 60, y: 420, width: 480, height: 10)
        // "Encoder" is printed in the figure and again in the body text below the caption.
        let encoder = [CGRect(x: 100, y: 600, width: 50, height: 10), CGRect(x: 300, y: 200, width: 50, height: 10)]
        let decoder = [CGRect(x: 400, y: 650, width: 50, height: 10)]
        let missing: [CGRect] = []
        let result = ChatFigureLayout.layout(candidates: [encoder, decoder, missing], caption: caption, page: page)
        #expect(result.anchors[0] == encoder[0] && result.anchors[1] == decoder[0] && result.anchors[2] == nil)
        // Down to the caption (not into it), as wide as it, around both labels.
        #expect(result.region.minY >= caption.maxY && result.region.minY < caption.maxY + 5)
        #expect(result.region.minX <= caption.minX && result.region.maxX >= caption.maxX)
        #expect(result.region.contains(CGPoint(x: 125, y: 605)) && result.region.contains(CGPoint(x: 425, y: 655)))
        // The mark sits just left of its label, on its line.
        let pin = ChatFigureLayout.pin(encoder[0], in: result.region)
        #expect(pin.x < (100 - result.region.minX) / result.region.width && abs(pin.y - (1 - (605 - result.region.minY) / result.region.height)) < 0.001)
        // A picture without text: the space above its caption.
        let bare = ChatFigureLayout.layout(candidates: [missing], caption: caption, page: page)
        #expect(bare.region.minY > caption.maxY && bare.region.height > 200)
        #expect(ChatFigureLayout.captionForms("Figure 3").contains("Fig. 3"))
    }

    @Test func figureIsCutToItsWholeDrawing() throws {
        // A page of 600 × 800 points: a figure in one column (its caption 60…280 wide), body text above it with a blank
        // band between, a legend left of its labels, and the other column's text beside it.
        let page = CGRect(x: 0, y: 0, width: 600, height: 800)
        let caption = CGRect(x: 60, y: 400, width: 220, height: 10)
        let labels = CGRect(x: 150, y: 480, width: 80, height: 40)
        let area = try #require(ChatFigureLayout.searchArea(labels: labels, caption: caption, page: page))
        #expect(area.minY > caption.maxY && area.maxY > labels.maxY && area.minX < 60 && area.maxX > 280)
        let width = Int(area.width.rounded(.up)), height = Int(area.height.rounded(.up))
        var mark = [Bool](repeating: false, count: width * height)
        // Points of the page as ink in the picture (rows from its top).
        func ink(_ rect: CGRect) {
            for y in Int(rect.minY)..<Int(rect.maxY) { for x in Int(rect.minX)..<Int(rect.maxX) {
                let column = x - Int(area.minX), row = Int(area.maxY) - 1 - y
                if column >= 0, column < width, row >= 0, row < height { mark[row * width + column] = true }
            } }
        }
        ink(CGRect(x: 140, y: 430, width: 120, height: 120))  // The drawing around the labels.
        ink(CGRect(x: 70, y: 440, width: 60, height: 20))     // Its legend, 10 points to the left.
        ink(CGRect(x: 60, y: 575, width: 220, height: 30))    // Body text, 25 points above the drawing.
        ink(CGRect(x: 320, y: 420, width: 200, height: 200))  // The other column, 60 points to the right.
        let fitted = ChatFigureLayout.fit(area: area, labels: labels, caption: caption, page: page,
                                          ink: ChatFigureLayout.Ink(width: width, height: height, mark: mark))
        #expect(fitted.minX < 75 && fitted.minX > 55, "the legend is in: \(fitted)")
        #expect(fitted.maxY > 545 && fitted.maxY < 565, "the text above is not: \(fitted)")
        #expect(fitted.maxX < 280, "nor the other column: \(fitted)")
        #expect(fitted.minY < 435 && fitted.contains(labels))
        // The same band read as a row of the figure (not a paragraph): the figure goes on above the blank band.
        let taller = ChatFigureLayout.fit(area: area, labels: labels, caption: caption, page: page,
                                          ink: ChatFigureLayout.Ink(width: width, height: height, mark: mark)) { _ in false }
        #expect(taller.maxY > 600, "a figure's upper row is in: \(taller)")
        #expect(ChatFigureLayout.readsAsParagraph(letters: 70, in: CGRect(x: 0, y: 0, width: 300, height: 12)))
        #expect(!ChatFigureLayout.readsAsParagraph(letters: 20, in: CGRect(x: 0, y: 0, width: 300, height: 12)))
        // Without a caption the region from the labels stands.
        #expect(ChatFigureLayout.searchArea(labels: labels, caption: nil, page: page) == nil)
    }

    @Test func citationListsAreSplit() {
        let text = #"框架 [p.1, p.5, p.6]。编码器 [P1 p.3; p.4 "frozen encoder"] 与 [pp. 2, 9] 以及 [P2 p.7, "a, b"]"#
        #expect(ChatCitation.all(in: text) == [
            ChatCitation(paper: nil, page: 1, quote: nil), ChatCitation(paper: nil, page: 5, quote: nil), ChatCitation(paper: nil, page: 6, quote: nil),
            ChatCitation(paper: "P1", page: 3, quote: nil), ChatCitation(paper: "P1", page: 4, quote: "frozen encoder"),
            ChatCitation(paper: nil, page: 2, quote: nil), ChatCitation(paper: nil, page: 9, quote: nil),
            ChatCitation(paper: "P2", page: 7, quote: "a, b"),
        ])
    }

    @Test func quotesAreFoundAcrossLineBreaksAndHyphens() throws {
        let page = "We pro-\npose a new simple network archi-\ntecture, the Trans­former, based solely on at-\ntention mechanisms. The ﬁnal model reaches 28.4 BLEU."
        let range = try #require(CitationLocator.locate("propose a new simple network architecture", in: page))
        #expect((page as NSString).substring(with: range).hasPrefix("pro-\npose"))
        let ligature = try #require(CitationLocator.locate("The final model reaches 28.4 BLEU", in: page))
        #expect((page as NSString).substring(with: ligature).hasSuffix("BLEU"))
        // Folio's context files mark tables; the PDF does not.
        #expect(CitationLocator.locate("[Table 2] The final model reaches", in: page) != nil)
        // Half of a quote is enough when the other half is spelled differently.
        #expect(CitationLocator.locate("based solely on attention mechanisms, dispensing with recurrence entirely", in: page) != nil)
        #expect(CitationLocator.locate("nothing like this appears anywhere", in: page) == nil)
    }

    @Test func titleFromFirstLine() {
        #expect(ChatSession.title(from: "What is the main idea?\nmore", quotes: []) == "What is the main idea?")
        #expect(ChatSession.title(from: String(repeating: "长", count: 50), quotes: []).count == 41)
    }
}

@Suite struct ChatStorageTests {
    @Test func chatsAreFoundByPaperAndGoWithThem() throws {
        let library = try Library.temporary()
        guard case .created(let a) = try library.createItem(Metadata(title: "A")),
              case .created(let b) = try library.createItem(Metadata(title: "B")) else { Issue.record("no items"); return }
        let onlyA = ChatConversationRecord(title: "about A", agent: "codex")
        let both = ChatConversationRecord(title: "A and B", agent: "claude")
        for chat in [onlyA, both] { try library.saveChatConversation(chat) }
        try library.setChatContext([(.item, a, "A")], of: onlyA.id)
        try library.setChatContext([(.item, a, "A"), (.item, b, "B")], of: both.id)
        try library.saveChatMessage(ChatMessageRecord(conversationId: onlyA.id, position: 0, role: "user", content: #"{"blocks":[{"type":"text","text":"BLEU?"}]}"#))

        #expect(Set(try library.chatConversations(aboutItem: a).map(\.id)) == [onlyA.id, both.id])
        #expect(try library.chatConversations(aboutItem: b).map(\.id) == [both.id])
        #expect(try library.chatConversations(matching: "BLEU").map(\.id) == [onlyA.id])
        #expect(try library.chatConversations(matching: "A and").map(\.id) == [both.id])

        try library.trashItems([a])
        try library.purgeItems([a])
        // The chat only about A went with it; the one that also has B stays.
        #expect(try library.chatConversation(onlyA.id) == nil)
        #expect(try library.chatMessages(of: onlyA.id).isEmpty)
        #expect(try library.chatConversation(both.id) != nil)
    }
}

@Suite struct ChatHandoffTests {
    func message(_ role: ChatMessage.Role, _ text: String, _ agent: String? = nil) -> ChatMessage {
        ChatMessage(role: role, blocks: [.thought("hidden", seconds: 1), .text(text)], author: agent.map { ChatAuthor(agent: $0, model: "gpt-5.2") })
    }

    @Test func turnsGoAlongWithTheirAuthorsButNotThinking() {
        let text = ChatHandoff.preface([message(.user, "What is BLEU?"), message(.assistant, "A metric.", "codex")]) { "\($0.agent) · \($0.model ?? "")" }
        #expect(text.contains("User: What is BLEU?"))
        #expect(text.contains("Assistant (codex · gpt-5.2): A metric."))
        #expect(!text.contains("hidden"))
        #expect(text.hasSuffix("The user now says:\n\n"))
        #expect(ChatHandoff.preface([]) { _ in "" } == "")
    }

    @Test func longConversationsKeepTheNewestTurnsWhole() {
        let old = String(repeating: "old ", count: 400)
        let new = String(repeating: "new ", count: 100) + "end"
        let messages = [message(.user, old), message(.assistant, old, "claude"), message(.user, "latest " + new), message(.assistant, new, "claude")]
        let text = ChatHandoff.preface(messages, name: { $0.agent }, limit: 1_400)
        #expect(text.contains("latest " + new))
        #expect(text.contains(" […]"))
        #expect(!text.contains(old))
    }
}

@Suite struct ChatAgentStorageTests {
    @Test func answersRememberTheirAgentsAndEachAgentItsSession() throws {
        let library = try Library.temporary()
        let chat = ChatConversationRecord(title: "switch", agent: "pi")
        try library.saveChatConversation(chat)
        try library.saveChatMessage(ChatMessageRecord(conversationId: chat.id, position: 0, role: "user", content: "{}"))
        try library.saveChatMessage(ChatMessageRecord(conversationId: chat.id, position: 1, role: "assistant", content: "{}", agent: "codex", model: "gpt-5.2"))
        try library.saveChatMessage(ChatMessageRecord(conversationId: chat.id, position: 2, role: "user", content: "{}"))
        try library.saveChatMessage(ChatMessageRecord(conversationId: chat.id, position: 3, role: "assistant", content: "{}", agent: "pi", effort: "high"))
        try library.saveChatAgentSession(ChatAgentSessionRecord(conversationId: chat.id, agent: "codex", sessionId: "t1", seenPosition: 2))
        try library.saveChatAgentSession(ChatAgentSessionRecord(conversationId: chat.id, agent: "codex", sessionId: "t1", seenPosition: 4))

        #expect(try library.chatConversations().first?.agents == ["codex", "pi"])
        #expect(try library.chatMessages(of: chat.id)[1].model == "gpt-5.2")
        #expect(try library.chatAgentSessions(of: chat.id) == [ChatAgentSessionRecord(conversationId: chat.id, agent: "codex", sessionId: "t1", seenPosition: 4)])
        try library.deleteChatConversation(chat.id)
        #expect(try library.chatAgentSessions(of: chat.id).isEmpty)
    }
}
