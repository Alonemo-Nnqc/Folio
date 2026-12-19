import CryptoKit
import Foundation
import FolioAgent
import FolioCore

/// One thing a chat reads (CHAT-05): a paper, a group or tag (its papers), a paper's highlights or note, the user's
/// selection, a local file, a web page.
public struct ChatContextItem: Sendable, Hashable, Codable, Identifiable {
    public typealias Kind = ChatContextRecord.Kind

    public var kind: Kind
    /// The item / group / tag id, the path or URL; for a selection, its text.
    public var ref: String
    public var label: String
    /// A selection's page (1-based) and the paper it is from.
    public var page: Int?
    public var itemId: String?

    public init(kind: Kind, ref: String, label: String, page: Int? = nil, itemId: String? = nil) {
        self.kind = kind
        self.ref = ref
        self.label = label
        self.page = page
        self.itemId = itemId
    }

    public var id: String { "\(kind.rawValue):\(ref)" }

    /// How it is stored (chatContext.ref): a selection keeps its page and paper as JSON.
    public var storedRef: String {
        guard kind == .selection else { return ref }
        let object: [String: Any] = ["text": ref, "page": page as Any, "item": itemId as Any].compactMapValues { $0 is NSNull ? nil : $0 }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? ref
    }

    public init(record: ChatContextRecord) {
        kind = record.kind
        label = record.label
        ref = record.ref
        if record.kind == .selection, let data = record.ref.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            ref = object["text"] as? String ?? record.ref
            page = object["page"] as? Int
            itemId = object["item"] as? String
        }
    }
}

/// A paper as the agent sees it: its label in citations (P1, P2…) and its files in the chat's folder.
public struct ChatPaper: Sendable, Hashable {
    public var label: String
    public var itemId: String
    public var title: String
    public var pageCount: Int
    /// Paths relative to the chat's folder. The paper's own file, as it is in the library: its PDF (or a Markdown document).
    public var documentFile: String?
    public var annotationsFile: String?
    public var noteFile: String?
    public var metadataFile: String
}

/// A document that goes to the agent with a message: the file itself, not text taken out of it (CHAT-22).
public struct ChatAttachment: Sendable, Hashable {
    /// The paper's item id, or the path of a file the user added: what a session is remembered to have.
    public var id: String
    public var url: URL
    public var pageCount: Int
    public var byteCount: Int

    /// What one message carries at most (agents' services refuse larger requests); the rest the agent opens itself.
    public static let byteLimit = 15_000_000
    public static let pageLimit = 100

    /// Those that fit in one message, in order.
    static func fitting(_ all: [ChatAttachment]) -> [ChatAttachment] {
        var bytes = 0, pages = 0
        return all.filter { file in
            guard file.byteCount > 0, bytes + file.byteCount <= byteLimit, pages + file.pageCount <= pageLimit else { return false }
            bytes += file.byteCount
            pages += file.pageCount
            return true
        }
    }
}

/// The chat's working folder (the agent's cwd): the papers' own files (copies of their PDFs), their highlights, notes and
/// details, the instructions every agent reads (AGENTS.md, CLAUDE.md, GEMINI.md, QWEN.md) and the reading skills.
/// It can be rebuilt from the library at any time.
public struct ChatWorkspace: Sendable {
    public let folder: URL
    public let language: String
    /// Folio's skills that are on (设置 ▸ AI ▸ 阅读对话 ▸ 技能).
    public let skills: [ReadingSkills.Skill]
    /// The user's own skills: folders with a SKILL.md, imported into Folio.
    public let ownSkills: [URL]
    /// The rules and the memory all agents share, and whether they may change them; nil leaves them out.
    public let memory: AgentMemory?
    public let memoryUpdates: Bool

    /// `language`: what to answer in ("zh-Hans", "en"; empty = the user's language).
    public init(folder: URL, language: String = "", skills: [ReadingSkills.Skill] = ReadingSkills.all, ownSkills: [URL] = [],
                memory: AgentMemory? = nil, memoryUpdates: Bool = true) {
        self.folder = folder
        self.language = language
        self.skills = skills
        self.ownSkills = ownSkills
        self.memory = memory
        self.memoryUpdates = memoryUpdates
    }

    public var contextFolder: URL { folder.appending(path: "context", directoryHint: .isDirectory) }

    /// A group or tag with more papers than this goes as a list, not as every paper.
    public static let wholeCollectionLimit = 12

    /// Writes everything for `items` and returns the papers in label order. Files of an earlier time that are not needed
    /// any more are taken away.
    @discardableResult
    public func prepare(_ items: [ChatContextItem], library: Library) throws -> [ChatPaper] {
        let manager = FileManager.default
        try manager.createDirectory(at: contextFolder, withIntermediateDirectories: true)
        let snapshot = try library.snapshot()
        var papers: [ChatPaper] = []
        var seen: Set<String> = []
        var extras: [String] = []
        var written: Set<String> = []

        func addPaper(_ itemId: String) throws {
            guard seen.insert(itemId).inserted, let item = snapshot.items[itemId], !item.isTrashed else { return }
            let paper = try writePaper(item, label: "P\(papers.count + 1)", snapshot: snapshot, library: library)
            for file in [paper.documentFile, paper.annotationsFile, paper.noteFile, paper.metadataFile] { if let file { written.insert((file as NSString).lastPathComponent) } }
            papers.append(paper)
        }

        for (index, entry) in items.enumerated() {
            switch entry.kind {
            case .item: try addPaper(entry.ref)
            case .group, .tag:
                let ids = entry.kind == .group
                    ? Array(Set(snapshot.groupAndDescendants(entry.ref).flatMap { snapshot.groupItems[$0] ?? [] })).sorted()
                    : (snapshot.tagItems[entry.ref] ?? []).sorted()
                let live = ids.filter { snapshot.items[$0].map { !$0.isTrashed } ?? false }
                if live.count <= Self.wholeCollectionLimit {
                    for id in live { try addPaper(id) }
                } else {
                    // A large group or tag (CHAT-17): its list only; the agent reads the papers it needs with the tools.
                    let kind = entry.kind == .group ? "Group" : "Tag"
                    let name = "\(kind.lowercased())-\(index + 1) - \(Self.safeName(entry.label)).md"
                    var text = "# \(kind) “\(entry.label)”: \(live.count) papers\n\n"
                    for id in live {
                        guard let item = snapshot.items[id] else { continue }
                        text += "- \(item.title)" + (item.year.map { " (\($0))" } ?? "") + " — item id `\(id)`\n"
                    }
                    try text.write(to: contextFolder.appending(path: name), atomically: true, encoding: .utf8)
                    written.insert(name)
                    extras.append("- \(kind) “\(entry.label)” (\(live.count) papers), listed in context/\(name); read a paper with the folio tools (`read_fulltext` with its item id)")
                }
            case .annotations, .note:
                // A paper's highlights or note alone: the paper comes with them (its files hold both).
                try addPaper(entry.ref)
            case .selection:
                let name = "selection-\(index + 1).md"
                var text = "# Selected by the user"
                if let page = entry.page { text += " (page \(page))" }
                text += "\n\n> " + entry.ref.replacingOccurrences(of: "\n", with: "\n> ") + "\n"
                try text.write(to: contextFolder.appending(path: name), atomically: true, encoding: .utf8)
                written.insert(name)
                extras.append("- Selection: context/\(name)")
            case .file:
                extras.append("- File the user added: \(entry.ref)")
            case .url:
                extras.append("- Web page the user added: \(entry.ref)")
            }
        }
        for old in (try? manager.contentsOfDirectory(atPath: contextFolder.path)) ?? [] where Self.isOurs(old) && !written.contains(where: { Self.sameName($0, old) }) {
            try? manager.removeItem(at: contextFolder.appending(path: old))
        }
        try writeInstructions(papers: papers, extras: extras)
        try writeSkills(hasPapers: !papers.isEmpty || !extras.isEmpty)
        return papers
    }

    private func writePaper(_ item: Item, label: String, snapshot: LibrarySnapshot, library: Library) throws -> ChatPaper {
        let base = "\(label) - \(Self.safeName(item.title))"
        let files = snapshot.files(of: item.id)
        // The original, not a translation: citations point at its pages.
        let originals = files.filter { $0.translationOf == nil }
        let pdf = (originals.first { $0.id == item.defaultFileId && $0.isPDF } ?? originals.first(where: \.isPDF))
        // Its own file, whole: figures, tables and equations are lost in extracted text. A copy (on APFS it takes no
        // room), so that nothing an agent does reaches the library's.
        let original = pdf ?? originals.first(where: \.isMarkdown) ?? originals.first
        var documentName: String?
        if let original {
            let source = library.fileURL(for: original)
            let name = source.pathExtension.isEmpty ? base : "\(base).\(source.pathExtension.lowercased())"
            if (try? Self.copy(source, to: contextFolder.appending(path: name))) != nil { documentName = name }
        }
        let pageCount = pdf.flatMap { PDFTextExtractor.pageCount(of: library.fileURL(for: $0)) } ?? 0

        var annotationsName: String?
        if let pdf {
            let annotations = AnnotationReader.annotations(in: library.fileURL(for: pdf))
            if !annotations.isEmpty {
                var text = "# Highlights and notes in \(item.title)\n\n"
                for annotation in annotations {
                    text += "- page \(annotation.page), \(annotation.kind.rawValue) (\(annotation.colorHex))"
                    if !annotation.quotedText.isEmpty { text += ": \"\(annotation.quotedText)\"" }
                    if !annotation.comment.isEmpty { text += " — comment: \(annotation.comment)" }
                    text += "\n"
                }
                annotationsName = "\(base).annotations.md"
                try text.write(to: contextFolder.appending(path: annotationsName!), atomically: true, encoding: .utf8)
            }
        }
        var noteName: String?
        if let note = try? library.note(for: item.id), !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            noteName = "\(base).note.md"
            try note.write(to: contextFolder.appending(path: noteName!), atomically: true, encoding: .utf8)
        }
        var details: [String: Any] = ["label": label, "folioItemId": item.id, "title": item.title, "type": item.type.rawValue,
                                      "authors": item.authors.map(AuthorFormatter.full)]
        details["year"] = item.year
        details["venue"] = item.source
        details["doi"] = item.doi
        details["arxiv"] = item.arxivId
        details["url"] = item.url
        details["citationKey"] = item.citationKey
        details["abstract"] = item.abstract
        details["pageCount"] = pageCount > 0 ? pageCount : nil
        let metadataName = "\(base).json"
        let data = try JSONSerialization.data(withJSONObject: details, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: contextFolder.appending(path: metadataName))
        return ChatPaper(label: label, itemId: item.id, title: item.title, pageCount: pageCount,
                         documentFile: documentName.map { "context/\($0)" },
                         annotationsFile: annotationsName.map { "context/\($0)" }, noteFile: noteName.map { "context/\($0)" },
                         metadataFile: "context/\(metadataName)")
    }

    /// `source` at `target`, unless it is there already as it is now.
    private static func copy(_ source: URL, to target: URL) throws {
        let manager = FileManager.default
        let now = try manager.attributesOfItem(atPath: source.path)
        if let there = try? manager.attributesOfItem(atPath: target.path), there[.size] as? Int == now[.size] as? Int,
           there[.modificationDate] as? Date == now[.modificationDate] as? Date { return }
        try? manager.removeItem(at: target)
        try manager.copyItem(at: source, to: target)
    }

    /// A name Folio gives in `context/`: what an agent or the user put there stays.
    static func isOurs(_ name: String) -> Bool {
        name.wholeMatch(of: /P\d+ - .*\.(md|json|pdf)|selection-\d+\.md|(group|tag)-\d+ - .*\.md/) != nil
    }

    /// Names read back from disk may be composed differently (é as one character or two).
    private static func sameName(_ a: String, _ b: String) -> Bool {
        a.precomposedStringWithCanonicalMapping == b.precomposedStringWithCanonicalMapping
    }

    // MARK: Attachments

    /// The documents of a chat: its papers' PDFs, and PDFs the user added from disk.
    public func attachments(papers: [ChatPaper], extras: [ChatContextItem]) -> [ChatAttachment] {
        let files = papers.compactMap { paper in paper.documentFile.map { (paper.itemId, folder.appending(path: $0), paper.pageCount) } }
            + extras.filter { $0.kind == .file }.map { ($0.ref, URL(filePath: $0.ref), 0) }
        return files.compactMap { id, url, pages in
            guard url.pathExtension.lowercased() == "pdf", let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
            return ChatAttachment(id: id, url: url, pageCount: pages > 0 ? pages : PDFTextExtractor.pageCount(of: url) ?? 0, byteCount: size)
        }
    }

    /// The documents each agent session has been given, so that a chat continued later does not send them again.
    private var givenFile: URL { folder.appending(path: "attached.json") }

    private func givenBySession() -> [String: [String]] {
        (try? Data(contentsOf: givenFile)).flatMap { try? JSONDecoder().decode([String: [String]].self, from: $0) } ?? [:]
    }

    public func given(to session: String?) -> Set<String> {
        Set(session.flatMap { givenBySession()[$0] } ?? [])
    }

    public func remember(given ids: [String], to session: String) {
        var all = givenBySession()
        all[session] = Array(Set(all[session] ?? []).union(ids)).sorted()
        try? JSONEncoder().encode(all).write(to: givenFile, options: .atomic)
    }

    /// The name each agent session was last given (the chat's title).
    private var titlesFile: URL { folder.appending(path: "session-titles.json") }

    private func titles() -> [String: String] {
        (try? Data(contentsOf: titlesFile)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    public func title(of session: String) -> String? { titles()[session] }

    public func remember(title: String, of session: String) {
        var all = titles()
        guard all[session] != title else { return }
        all[session] = title
        try? JSONEncoder().encode(all).write(to: titlesFile, options: .atomic)
    }

    /// The rules and memory each agent session last had, as a fingerprint.
    private var memoryFile: URL { folder.appending(path: "session-memory.json") }

    private func memories() -> [String: String] {
        (try? Data(contentsOf: memoryFile)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    /// The fingerprint of the shared rules and memory as they are now ("" when there are none).
    public func memoryNow() -> String {
        guard let contents = memory?.contents, contents != "\u{1}" else { return "" }
        return SHA256.hash(data: Data(contents.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public func memory(of session: String) -> String { memories()[session] ?? "" }

    public func remember(memory: String, of session: String) {
        var all = memories()
        guard (all[session] ?? "") != memory else { return }
        all[session] = memory
        try? JSONEncoder().encode(all).write(to: memoryFile, options: .atomic)
    }

    /// Said with the next message when the rules or the memory changed while the agent's session went on.
    func memoryNews() -> String { "[The user's rules or the shared memory changed. This is how they are now.]\n\n" + memoryInstructions + "\n" }

    /// A file name from a title: no path separators or control characters, at most 60 characters.
    static func safeName(_ title: String) -> String {
        let cleaned = title.unicodeScalars.map { CharacterSet(charactersIn: "/\\:*?\"<>|").contains($0) || CharacterSet.controlCharacters.contains($0) ? " " : Character($0) }
        let text = String(cleaned).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.isEmpty ? "Untitled" : String(text.prefix(60)).trimmingCharacters(in: .whitespaces)
    }

    /// The instructions every agent reads from its working folder: where the papers are, and what Folio needs from an
    /// answer to show it (citations, math, figures). How to explain is left to the agent and the skills.
    public static func instructions(papers: [ChatPaper], extras: [String], language: String,
                                    skills: [ReadingSkills.Skill] = ReadingSkills.all, ownSkills: [(id: String, description: String)] = [],
                                    memory: String = "") -> String {
        var text = """
        # Folio reading chat

        The user is reading research papers in Folio, their reference manager, and talks with you about them. The
        papers of this chat are in `context/`: the original documents, as the user has them.

        Read a paper from its PDF, with its figures, tables and equations. When it came attached to a message, you have it
        already; otherwise open the file with whatever you have for PDFs. To look at a page (a figure, a table, an
        equation), the `folio` tool `view_page` gives it as an image, also enlarged in part; do not render pages yourself when
        you have that tool. Read all of the paper before you explain it. Only when you cannot open PDFs at all, the `folio` tool `read_fulltext` gives its text by page:
        go on from `next_start_page` until the end.

        ## What Folio needs from your answers

        """
        // Citations and figures only mean something with papers to cite.
        var rule = papers.isEmpty ? ReadingSkills.generalRule : ReadingSkills.citationRule
        // How to write a figure is in its skill: nothing about it when that is off.
        if !skills.contains(where: { $0.id == "figure-tour" }), let start = rule.range(of: "- **Figures.**"),
           let end = rule.range(of: "\n- ", range: start.upperBound..<rule.endIndex) {
            rule.removeSubrange(start.lowerBound..<rule.index(after: end.lowerBound))
        }
        text += rule + "\n"
        switch language {
        case "zh-Hans": text += "- Answer in Simplified Chinese; keep technical terms in English where that is usual.\n"
        case "en": text += "- Answer in English.\n"
        default: break
        }
        if !memory.isEmpty { text += "\n" + memory }
        text += "\n## Context\n\n"
        if papers.isEmpty && extras.isEmpty {
            text += "No paper is attached to this chat. The user's Folio library is available through the `folio` tools (search_library, read_fulltext…).\n\n"
        }
        for paper in papers {
            text += "- **\(paper.label)**: \(paper.title)"
            if paper.pageCount > 0 { text += " (\(paper.pageCount) pages)" }
            text += "\n"
            if let file = paper.documentFile { text += "  - the document: `\(file)`\n" }
            else { text += "  - no file in Folio; its abstract is in the details\n" }
            if let file = paper.annotationsFile { text += "  - the user's highlights and comments: `\(file)`\n" }
            if let file = paper.noteFile { text += "  - the user's note: `\(file)`\n" }
            text += "  - details (authors, venue, DOI, Folio item id): `\(paper.metadataFile)`\n"
        }
        for extra in extras { text += extra + "\n" }
        text += """

        The `folio` tools (when connected) reach the whole library and the reader: `get_reader_state` tells which page the
        user is on and what they selected; `go_to_page` shows a page to the user. Tools that change the library need the
        user's permission.

        """
        // The skills are not listed here: agents that know skills see their names and descriptions themselves, and
        // the others read one when a request calls for it — nothing more goes into every answer's context.
        if !skills.isEmpty || !ownSkills.isEmpty {
            text += "\nGuides for reading tasks are in `.agents/skills/` (a folder each, with a SKILL.md that starts with what it is for). Read one only when the user's request calls for it.\n"
        }
        // The user's own are named: they know them by name, and not every agent looks for skills by itself.
        if !ownSkills.isEmpty {
            text += "\nThe user added these. When a request names or matches one, open `.agents/skills/<name>/SKILL.md` before you answer and follow it; do not guess what it says:\n"
            for skill in ownSkills {
                let about = skill.description.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                text += "- `\(skill.id)`" + (about.isEmpty ? "" : ": " + (about.count > 240 ? about.prefix(240) + "…" : about)) + "\n"
            }
        }
        return text
    }

    private func writeInstructions(papers: [ChatPaper], extras: [String]) throws {
        let own = ownSkills.compactMap { url in ChatSkillLibrary.describe(url).map { (id: url.lastPathComponent, description: $0.description) } }
        let text = Self.instructions(papers: papers, extras: extras, language: language, skills: skills, ownSkills: own, memory: memoryInstructions)
        for name in Self.instructionFiles {
            try text.write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
        }
    }

    /// The instructions as they are in the folder, for agents that may not read them there.
    func instructionsToSend() -> String {
        guard let text = try? String(contentsOf: folder.appending(path: Self.instructionFiles[0]), encoding: .utf8) else { return "" }
        return "[Folio's instructions for this chat (AGENTS.md in your working folder)]\n\n" + text + "\n[End of the instructions. The user's message follows.]\n\n"
    }

    /// What the chat's instructions say of the shared rules and memory.
    var memoryInstructions: String { memory?.instructions(canUpdate: memoryUpdates) ?? "" }

    /// The names agents read instructions from in their working folder.
    static let instructionFiles = ["AGENTS.md", "CLAUDE.md", "GEMINI.md", "QWEN.md"]

    /// Project skill folders: the open standard's, Claude's, and the agents that keep their own.
    static let skillFolders = [".agents/skills", ".claude/skills", ".qwen/skills", ".kiro/skills", ".cline/skills"]

    /// Folio's skills that are on, and the user's own, in every agent's skill folder. Skills turned off since the last
    /// time are taken away.
    private func writeSkills(hasPapers: Bool) throws {
        let manager = FileManager.default
        // Without a paper, only the library's skills: reading a paper needs one.
        let skills = hasPapers ? self.skills : self.skills.filter { $0.place == .library }
        let names = Set(skills.map(\.id) + ownSkills.map(\.lastPathComponent))
        for root in Self.skillFolders {
            let rootFolder = folder.appending(path: root, directoryHint: .isDirectory)
            for old in (try? manager.contentsOfDirectory(at: rootFolder, includingPropertiesForKeys: nil)) ?? [] where !names.contains(old.lastPathComponent) {
                try? manager.removeItem(at: old)
            }
            for skill in skills {
                let target = rootFolder.appending(path: skill.id, directoryHint: .isDirectory)
                try manager.createDirectory(at: target, withIntermediateDirectories: true)
                try skill.markdown.write(to: target.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
            }
            for own in ownSkills where manager.fileExists(atPath: own.appending(path: "SKILL.md").path) {
                let target = rootFolder.appending(path: own.lastPathComponent, directoryHint: .isDirectory)
                try? manager.removeItem(at: target)
                try manager.createDirectory(at: rootFolder, withIntermediateDirectories: true)
                try manager.copyItem(at: own, to: target)
            }
        }
    }

    /// What is said with the first message (and with a message after context was added): the list of papers. The documents
    /// themselves go along as attachments where the agent takes them.
    public static func manifest(papers: [ChatPaper], extras: [ChatContextItem]) -> String {
        guard !papers.isEmpty || !extras.isEmpty else { return "" }
        var text = "[Context for this chat — see AGENTS.md]\n"
        for paper in papers {
            text += "- \(paper.label): \(paper.title)"
            if let file = paper.documentFile { text += " — \(file)" }
            text += "\n"
        }
        if papers.contains(where: { $0.documentFile != nil }) {
            text += "These are the original documents. Any that you do not see attached to this message, open from its file.\n"
        }
        for extra in extras where extra.kind == .selection {
            text += "- The user selected" + (extra.page.map { " on page \($0)" } ?? "") + ": \"\(extra.ref)\"\n"
        }
        for extra in extras where extra.kind == .file || extra.kind == .url {
            text += "- \(extra.label): \(extra.ref)\n"
        }
        return text
    }
}
