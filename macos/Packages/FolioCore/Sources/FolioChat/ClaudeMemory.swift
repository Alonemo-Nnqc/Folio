import Foundation
import FolioAgent
import FolioTranslate

/// Claude Code keeps what it learns about the user (its auto memory) by working folder, and each chat has its own: what
/// one chat learned, the next did not know (issue 41). In Folio all agents share one memory instead (AgentMemory), so
/// Claude Code's own is turned off for Folio's chats, and what it kept in earlier ones is brought into the shared one.
/// Claude Code is told with a settings file on the command line: the user's own settings and projects stay as they are.
public enum ClaudeMemory {
    /// Beside the chats' folders (those are named by UUID).
    static func settingsFile(in chats: URL) -> URL { chats.appending(path: "claude-settings.json") }

    /// Claude Code's own folder, for the environment it runs in.
    static func configFolder(_ environment: [String: String] = AgentRuntime.environment()) -> URL {
        if let path = environment["CLAUDE_CONFIG_DIR"], !path.isEmpty { return URL(filePath: (path as NSString).expandingTildeInPath, directoryHint: .isDirectory) }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude", directoryHint: .isDirectory)
    }

    /// The options for a chat whose folder is `chat`, once `prepare` has written the file; none for another folder.
    static func arguments(chat: URL) -> [String] {
        let file = settingsFile(in: chat.deletingLastPathComponent())
        return FileManager.default.fileExists(atPath: file.path) ? ["--settings", file.path] : []
    }

    private static let lock = NSLock()

    /// Brings what earlier chats kept in folders of their own into the shared memory (copied; nothing of Claude Code's is
    /// changed), and writes the settings file. A user who has chosen a memory folder in Claude Code keeps it.
    static func prepare(chats: URL, memory: AgentMemory?, config: URL = configFolder()) {
        lock.withLock {
            let files = FileManager.default, settings = settingsFile(in: chats)
            let own = (try? Data(contentsOf: config.appending(path: "settings.json"))).flatMap { try? JSONValue.decode($0) }
            guard let memory, own?["autoMemoryDirectory"]?.stringValue?.isEmpty ?? true else {
                try? files.removeItem(at: settings)
                return
            }
            try? files.createDirectory(at: chats, withIntermediateDirectories: true)
            // Not brought in: Claude Code goes on with its own, and the next start tries again.
            guard (try? gather(chats: chats, config: config, into: memory)) != nil else { return }
            let wanted = Data(JSONValue.object(["autoMemoryEnabled": .bool(false)]).encoded().utf8)
            if (try? Data(contentsOf: settings)) != wanted { try? wanted.write(to: settings, options: .atomic) }
        }
    }

    /// Claude Code's name for a project's folder under `projects`.
    static func projectName(_ folder: URL) -> String {
        String(folder.path.utf16.map { unit in
            let ascii = (48...57).contains(unit) || (65...90).contains(unit) || (97...122).contains(unit)
            return ascii ? Character(UnicodeScalar(UInt8(unit))) : "-"
        })
    }

    /// Takes each chat's own memory in, once: an entry for each of its notes, and the lines of its index that are not
    /// about a note.
    private static func gather(chats: URL, config: URL, into memory: AgentMemory) throws {
        let files = FileManager.default, record = memory.folder.appending(path: ".claude-chats.json")
        var done = Set((try? Data(contentsOf: record)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? [])
        let before = done
        var entries: [String] = []
        for chat in ((try? files.contentsOfDirectory(atPath: chats.path)) ?? []).sorted() where UUID(uuidString: chat) != nil && !done.contains(chat) {
            let place = chats.appending(path: chat, directoryHint: .isDirectory)
            let sources = Set([place.standardizedFileURL, place.resolvingSymlinksInPath()].map { config.appending(path: "projects/\(projectName($0))/memory").path })
            guard let source = sources.map({ URL(filePath: $0, directoryHint: .isDirectory) }).first(where: { files.fileExists(atPath: $0.path) }) else { continue }
            let names = ((try? files.contentsOfDirectory(atPath: source.path)) ?? []).filter { $0.hasSuffix(".md") && $0 != "MEMORY.md" }.sorted()
            for name in names {
                if let text = try? String(contentsOf: source.appending(path: name), encoding: .utf8), let entry = entry(of: text) { entries.append(entry) }
            }
            for line in ((try? String(contentsOf: source.appending(path: "MEMORY.md"), encoding: .utf8)) ?? "").components(separatedBy: .newlines) {
                let text = line.trimmingCharacters(in: .whitespaces)
                if !text.isEmpty, !text.hasPrefix("#"), !names.contains(where: { text.contains("(\($0))") }) { entries.append(AgentMemory.asEntry(text)) }
            }
            done.insert(chat)
        }
        guard done != before else { return }
        try memory.add(entries, to: .memory)
        try JSONEncoder().encode(done.sorted()).write(to: record, options: .atomic)
    }

    /// A note's words as one entry of the shared memory, without the fields at its start.
    static func entry(of note: String) -> String? {
        var lines = note.components(separatedBy: .newlines)
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") { lines.removeFirst(end + 1) }
        lines = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let first = lines.first else { return nil }
        let title = first.drop { "#-* ".contains($0) }
        return ([ "- " + title ] + lines.dropFirst().map { "  " + $0 }).joined(separator: "\n")
    }
}
