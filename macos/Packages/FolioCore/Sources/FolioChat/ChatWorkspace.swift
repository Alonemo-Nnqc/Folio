import Foundation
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
    /// Paths relative to the chat's folder.
    public var textFile: String?
    public var annotationsFile: String?
    public var noteFile: String?
    public var metadataFile: String
    /// The paper's PDF in the library (absolute; to look at a figure, render its page from it — never to change it).
    public var pdfFile: String? = nil
    /// Characters of text, to decide whether it is short enough to send along.
    public var textLength: Int
}

/// The chat's working folder (the agent's cwd): the papers as text with page markers, their highlights, notes and
/// details, the instructions every agent reads (AGENTS.md, CLAUDE.md, GEMINI.md, QWEN.md) and the reading skills.
/// It can be rebuilt from the library at any time.
public struct ChatWorkspace: Sendable {
    public let folder: URL
    public let language: String
    /// Folio's skills that are on (设置 ▸ AI ▸ 阅读对话 ▸ 技能).
    public let skills: [ReadingSkills.Skill]
    /// The user's own skills: folders with a SKILL.md, imported into Folio.
    public let ownSkills: [URL]

    /// `language`: what to answer in ("zh-Hans", "en"; empty = the user's language).
    public init(folder: URL, language: String = "", skills: [ReadingSkills.Skill] = ReadingSkills.all, ownSkills: [URL] = []) {
        self.folder = folder
        self.language = language
        self.skills = skills
        self.ownSkills = ownSkills
    }

    public var contextFolder: URL { folder.appending(path: "context", directoryHint: .isDirectory) }

    /// Papers whose text together is shorter than this go along with the first message.
    public static let inlineLimit = 12_000

    /// A group or tag with more papers than this goes as a list, not as every paper's text.
    public static let wholeCollectionLimit = 12

    /// Writes everything for `items` and returns the papers in label order. Existing files are replaced.
    @discardableResult
    public func prepare(_ items: [ChatContextItem], library: Library) throws -> [ChatPaper] {
        let manager = FileManager.default
        try manager.createDirectory(at: contextFolder, withIntermediateDirectories: true)
        let snapshot = try library.snapshot()
        var papers: [ChatPaper] = []
        var seen: Set<String> = []
        var extras: [String] = []

        func addPaper(_ itemId: String) throws {
            guard seen.insert(itemId).inserted, let item = snapshot.items[itemId], !item.isTrashed else { return }
            papers.append(try writePaper(item, label: "P\(papers.count + 1)", snapshot: snapshot, library: library))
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
                extras.append("- Selection: context/\(name)")
            case .file:
                extras.append("- File the user added: \(entry.ref)")
            case .url:
                extras.append("- Web page the user added: \(entry.ref)")
            }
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
        var pages: [String] = []
        if let pdf { pages = PDFTextExtractor.pages(of: library.fileURL(for: pdf)) ?? [] }
        var body = "# \(item.title)\n\n"
        let authors = AuthorFormatter.listDisplay(item.authors)
        if !authors.isEmpty { body += "\(authors)" + (item.year.map { ", \($0)" } ?? "") + "\n\n" }
        if !pages.isEmpty {
            for (index, page) in pages.enumerated() { body += "<!-- page \(index + 1) -->\n\(page.trimmingCharacters(in: .whitespacesAndNewlines))\n\n" }
        } else if let markdown = originals.first(where: \.isMarkdown), let text = try? library.text(ofFile: markdown.id) {
            body += text
        } else if let abstract = item.abstract, !abstract.isEmpty {
            body += "(No full text in Folio; the abstract:)\n\n\(abstract)\n"
        }
        let hasText = !pages.joined().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !body.isEmpty
        let textName = "\(base).md"
        try body.write(to: contextFolder.appending(path: textName), atomically: true, encoding: .utf8)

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
        details["pageCount"] = pages.isEmpty ? nil : pages.count
        let metadataName = "\(base).json"
        let data = try JSONSerialization.data(withJSONObject: details, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: contextFolder.appending(path: metadataName))
        return ChatPaper(label: label, itemId: item.id, title: item.title, pageCount: pages.count,
                         textFile: hasText ? "context/\(textName)" : nil,
                         annotationsFile: annotationsName.map { "context/\($0)" }, noteFile: noteName.map { "context/\($0)" },
                         metadataFile: "context/\(metadataName)", pdfFile: pdf.map { library.fileURL(for: $0).path }, textLength: body.count)
    }

    /// A file name from a title: no path separators or control characters, at most 60 characters.
    static func safeName(_ title: String) -> String {
        let cleaned = title.unicodeScalars.map { CharacterSet(charactersIn: "/\\:*?\"<>|").contains($0) || CharacterSet.controlCharacters.contains($0) ? " " : Character($0) }
        let text = String(cleaned).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.isEmpty ? "Untitled" : String(text.prefix(60)).trimmingCharacters(in: .whitespaces)
    }

    /// The instructions every agent reads from its working folder: where the papers are, and what Folio needs from an
    /// answer to show it (citations, math, figures). How to explain is left to the agent and the skills.
    public static func instructions(papers: [ChatPaper], extras: [String], language: String,
                                    skills: [ReadingSkills.Skill] = ReadingSkills.all, ownSkills: [(name: String, description: String)] = []) -> String {
        var text = """
        # Folio reading chat

        The user is reading research papers in Folio, their reference manager, and talks with you about them. The
        papers of this chat are in `context/` as plain text, with a `<!-- page N -->` marker before each page.

        ## What Folio needs from your answers

        """
        // Citations and figures only mean something with papers to cite.
        text += (papers.isEmpty ? ReadingSkills.generalRule : ReadingSkills.citationRule) + "\n"
        switch language {
        case "zh-Hans": text += "- Answer in Simplified Chinese; keep technical terms in English where that is usual.\n"
        case "en": text += "- Answer in English.\n"
        default: break
        }
        text += "\n## Context\n\n"
        if papers.isEmpty && extras.isEmpty {
            text += "No paper is attached to this chat. The user's Folio library is available through the `folio` tools (search_library, read_fulltext…).\n\n"
        }
        for paper in papers {
            text += "- **\(paper.label)**: \(paper.title)"
            if paper.pageCount > 0 { text += " (\(paper.pageCount) pages)" }
            text += "\n"
            if let file = paper.textFile { text += "  - text: `\(file)`\n" }
            if let file = paper.annotationsFile { text += "  - the user's highlights and comments: `\(file)`\n" }
            if let file = paper.noteFile { text += "  - the user's note: `\(file)`\n" }
            text += "  - details (authors, venue, DOI, Folio item id): `\(paper.metadataFile)`\n"
            if let file = paper.pdfFile { text += "  - the PDF, to look at a figure or a page (read it, do not change it): `\(file)`\n" }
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
        return text
    }

    private func writeInstructions(papers: [ChatPaper], extras: [String]) throws {
        let own = ownSkills.compactMap { url in ChatSkillLibrary.describe(url).map { (name: $0.name, description: $0.description) } }
        let text = Self.instructions(papers: papers, extras: extras, language: language, skills: skills, ownSkills: own)
        for name in Self.instructionFiles {
            try text.write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
        }
    }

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

    /// What goes with the first message (and with a message after context was added): the list of papers, and the
    /// full text of short ones.
    public static func manifest(papers: [ChatPaper], extras: [ChatContextItem], workspace: URL) -> String {
        guard !papers.isEmpty || !extras.isEmpty else { return "" }
        var text = "[Context for this chat — see AGENTS.md]\n"
        for paper in papers {
            text += "- \(paper.label): \(paper.title)"
            if let file = paper.textFile { text += " — \(file)" }
            text += "\n"
        }
        for extra in extras where extra.kind == .selection {
            text += "- The user selected" + (extra.page.map { " on page \($0)" } ?? "") + ": \"\(extra.ref)\"\n"
        }
        for extra in extras where extra.kind == .file || extra.kind == .url {
            text += "- \(extra.label): \(extra.ref)\n"
        }
        let total = papers.reduce(0) { $0 + $1.textLength }
        if total > 0, total <= inlineLimit {
            for paper in papers {
                guard let file = paper.textFile,
                      let body = try? String(contentsOf: workspace.appending(path: file), encoding: .utf8) else { continue }
                text += "\n[\(paper.label) full text]\n\(body)\n"
            }
        }
        return text
    }
}
