import Foundation

/// The user's own skills for the reading chat (设置 ▸ AI ▸ 阅读对话 ▸ 技能): folders in the open Agent Skills format
/// (a SKILL.md with `name` and `description`, and whatever files it uses), imported into a folder of Folio's own so
/// they keep working when the original moves. Each chat gets a copy of the ones that are on. What was added together
/// (a repository, a folder of skills) stays together as a pack (SkillPack). Port: Windows ChatSkillLibrary.cs.
public enum ChatSkillLibrary {
    public struct OwnSkill: Sendable, Hashable, Identifiable {
        /// The folder's name: what agents and the settings know it by.
        public var id: String { folder.lastPathComponent }
        public var name: String
        public var description: String
        public var folder: URL
    }

    public enum ImportError: LocalizedError {
        case noSkill
        public var errorDescription: String? { String(localized: "这里没有技能：技能是一个含有 SKILL.md 的文件夹", bundle: .module) }
    }

    /// `name` and `description` from a skill's SKILL.md front matter (the folder's name when it has none).
    public static func describe(_ folder: URL) -> (name: String, description: String)? {
        guard let text = try? String(contentsOf: folder.appending(path: "SKILL.md"), encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: .newlines)
        let fields = frontMatter(lines)
        let name = fields["name"].flatMap { $0.isEmpty ? nil : $0 } ?? folder.lastPathComponent
        var description = fields["description"] ?? ""
        if description.isEmpty {
            // No front matter: the first line of text that is not a heading.
            description = lines.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty && !$0.hasPrefix("#") && $0 != "---" } ?? ""
        }
        return (name, description)
    }

    /// The fields at the top of a SKILL.md. A value may run over several lines, as YAML allows ("description: >").
    private static func frontMatter(_ lines: [String]) -> [String: String] {
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return [:] }
        var fields: [String: String] = [:]
        var key: String?
        for line in lines.dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" { break }
            if line.first?.isWhitespace == true || !line.contains(":") {
                if let key, !trimmed.isEmpty { fields[key] = [fields[key] ?? "", trimmed].filter { !$0.isEmpty }.joined(separator: " ") }
                continue
            }
            let colon = line.firstIndex(of: ":")!
            key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            fields[key!] = value.wholeMatch(of: /[>|][+-]?\d?/) == nil ? value : ""
        }
        return fields.mapValues { value in
            guard value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" else { return value }
            return String(value.dropFirst().dropLast())
        }
    }

    /// The imported skills, by name.
    public static func list(in root: URL) -> [OwnSkill] {
        let entries = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return entries.compactMap { folder in
            describe(folder).map { OwnSkill(name: $0.name, description: $0.description, folder: folder) }
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Imports what `source` holds: one skill (a folder with SKILL.md, or the SKILL.md itself) or a folder of skills.
    /// A skill with the name of one already there replaces it; one named like Folio's own gets "my-" in front.
    @discardableResult
    public static func importSkills(from source: URL, into root: URL) throws -> [OwnSkill] {
        let manager = FileManager.default
        var folders: [URL] = []
        if source.lastPathComponent.caseInsensitiveCompare("SKILL.md") == .orderedSame {
            folders = [source.deletingLastPathComponent()]
        } else if manager.fileExists(atPath: source.appending(path: "SKILL.md").path) {
            folders = [source]
        } else {
            let entries = (try? manager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            folders = entries.filter { manager.fileExists(atPath: $0.appending(path: "SKILL.md").path) }
        }
        guard !folders.isEmpty else { throw ImportError.noSkill }
        // What was chosen may be a link to the skill: its own files are copied.
        return try install(folders.map { $0.resolvingSymlinksInPath() }, names: folders.map(\.lastPathComponent), into: root)
    }

    /// The folder name a skill gets in Folio.
    static func id(of folder: URL, named fallback: String? = nil) -> String {
        let described = describe(folder)?.name ?? folder.lastPathComponent
        let name = safeName(described == folder.lastPathComponent ? fallback ?? described : described)
        return ReadingSkills.all.contains { $0.id == name } ? "my-" + name : name
    }

    /// Copies skills into `root`. Links in them become what they point to, when that is inside `boundary` (nil: anywhere);
    /// the others are left out, so that a skill from the web cannot bring in the user's own files.
    @discardableResult
    static func install(_ folders: [URL], names: [String]? = nil, boundary: URL? = nil, into root: URL) throws -> [OwnSkill] {
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        var imported: [OwnSkill] = []
        for (index, folder) in folders.enumerated() {
            let target = root.appending(path: id(of: folder, named: names?[index]), directoryHint: .isDirectory)
            guard target.resolvingSymlinksInPath().path != folder.resolvingSymlinksInPath().path else { continue }
            // Whole before it takes the place of the one there.
            let draft = root.appending(path: ".new-\(UUID().uuidString)", directoryHint: .isDirectory)
            defer { try? manager.removeItem(at: draft) }
            try manager.copyItem(at: folder, to: draft)
            for name in [".git", ".DS_Store"] { try? manager.removeItem(at: draft.appending(path: name)) }
            replaceLinks(in: draft, from: folder, boundary: boundary)
            if manager.fileExists(atPath: target.path) { _ = try manager.replaceItemAt(target, withItemAt: draft) } else { try manager.moveItem(at: draft, to: target) }
            if let described = describe(target) { imported.append(OwnSkill(name: described.name, description: described.description, folder: target)) }
        }
        return imported
    }

    private static func links(in folder: URL) -> [String] {
        (manager.enumerator(atPath: folder.path)?.compactMap { $0 as? String } ?? []).filter { isLink(folder.appending(path: $0)) }
    }

    private static var manager: FileManager { .default }

    static func isLink(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false }

    private static func replaceLinks(in copy: URL, from folder: URL, boundary: URL?) {
        let inside = folder.resolvingSymlinksInPath().path
        for path in links(in: copy) {
            let place = copy.appending(path: path), source = folder.appending(path: path).resolvingSymlinksInPath()
            try? manager.removeItem(at: place)
            // Not one that leads to a folder it is in itself.
            guard manager.fileExists(atPath: source.path), !(inside + "/").hasPrefix(source.path + "/"),
                  boundary.map({ (source.path + "/").hasPrefix($0.resolvingSymlinksInPath().path + "/") }) ?? true else { continue }
            try? manager.copyItem(at: source, to: place)
        }
        // Those that came in with a folder a link led to.
        for path in links(in: copy) { try? manager.removeItem(at: copy.appending(path: path)) }
    }

    public static func remove(_ skill: OwnSkill) throws {
        try FileManager.default.removeItem(at: skill.folder)
    }

    /// A folder name agents accept: lowercase letters, digits and hyphens.
    static func safeName(_ name: String) -> String {
        let lowered = name.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
        let joined = String(lowered).split(separator: "-").joined(separator: "-")
        // A name in another script: a stable one from its letters.
        if joined.isEmpty { return "skill-" + String(name.unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) &+ $1.value }, radix: 36) }
        return String(joined.prefix(64))
    }
}
