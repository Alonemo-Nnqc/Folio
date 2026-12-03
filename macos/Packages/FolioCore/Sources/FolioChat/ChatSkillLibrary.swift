import Foundation

/// The user's own skills for the reading chat (设置 ▸ AI ▸ 阅读对话 ▸ 技能): folders in the open Agent Skills format
/// (a SKILL.md with `name` and `description`, and whatever files it uses), imported into a folder of Folio's own so
/// they keep working when the original moves. Each chat gets a copy of the ones that are on. Port: Windows
/// ChatSkillLibrary.cs.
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
        var name = folder.lastPathComponent
        var description = ""
        let lines = text.components(separatedBy: .newlines)
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---" {
            for line in lines.dropFirst() {
                if line.trimmingCharacters(in: .whitespaces) == "---" { break }
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces)
                var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" { value = String(value.dropFirst().dropLast()) }
                if key == "name", !value.isEmpty { name = value }
                if key == "description" { description = value }
            }
        }
        if description.isEmpty {
            // No front matter: the first line of text that is not a heading.
            description = lines.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty && !$0.hasPrefix("#") && $0 != "---" } ?? ""
        }
        return (name, description)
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
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let builtIn = Set(ReadingSkills.all.map(\.id))
        var imported: [OwnSkill] = []
        for folder in folders {
            var name = safeName(describe(folder)?.name ?? folder.lastPathComponent)
            if builtIn.contains(name) { name = "my-" + name }
            let target = root.appending(path: name, directoryHint: .isDirectory)
            guard target.standardizedFileURL != folder.standardizedFileURL else { continue }
            try? manager.removeItem(at: target)
            try manager.copyItem(at: folder, to: target)
            if let described = describe(target) { imported.append(OwnSkill(name: described.name, description: described.description, folder: target)) }
        }
        return imported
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
