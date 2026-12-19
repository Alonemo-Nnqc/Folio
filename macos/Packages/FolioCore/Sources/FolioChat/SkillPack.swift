import Foundation

/// Skills that were added together: a repository's, or those of a folder on this computer. The settings show and switch
/// them as one. Which skills belong together is kept beside them, in `.packs.json`.
public struct SkillPack: Sendable, Hashable, Identifiable, Codable {
    public var id: String
    public var title: String
    /// The repository's address as it was given; nil for a folder.
    public var link: String?
    public var added: Date
    /// The skills' folder names.
    public var skills: [String]

    public init(id: String = UUID().uuidString, title: String, link: String? = nil, added: Date = Date(), skills: [String]) {
        self.id = id
        self.title = title
        self.link = link
        self.added = added
        self.skills = skills
    }
}

extension ChatSkillLibrary {
    private static func record(in root: URL) -> URL { root.appending(path: ".packs.json") }

    private static func recorded(in root: URL) -> [SkillPack] {
        (try? Data(contentsOf: record(in: root))).flatMap { try? JSONDecoder().decode([SkillPack].self, from: $0) } ?? []
    }

    private static func write(_ packs: [SkillPack], in root: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(packs).write(to: record(in: root), options: .atomic)
    }

    /// The packs in the order they were added, each with its skills. A skill no pack has (added before there were packs,
    /// or put into the folder by hand) is one of its own.
    public static func packs(in root: URL) -> [(pack: SkillPack, skills: [OwnSkill])] {
        let skills = list(in: root)
        var left = Dictionary(uniqueKeysWithValues: skills.map { ($0.id, $0) })
        var packs: [(SkillPack, [OwnSkill])] = []
        for pack in recorded(in: root) {
            let own = pack.skills.compactMap { left.removeValue(forKey: $0) }
            if !own.isEmpty { packs.append((pack, own.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })) }
        }
        for skill in skills where left[skill.id] != nil {
            packs.append((SkillPack(id: "skill:" + skill.id, title: skill.name, added: .distantPast, skills: [skill.id]), [skill]))
        }
        return packs
    }

    /// Adds a folder the user chose: a skill, or a folder of skills.
    @discardableResult
    public static func add(folder: URL, into root: URL) throws -> SkillPack {
        let skills = try importSkills(from: folder, into: root)
        guard let first = skills.first else { throw ImportError.noSkill }
        return try remember(SkillPack(title: skills.count == 1 ? first.name : folder.lastPathComponent, skills: skills.map(\.id)), in: root)
    }

    /// Adds skills found in a repository. Those of the same repository join the pack it already has.
    @discardableResult
    public static func add(_ found: [SkillRepository.Found], from checkout: SkillRepository.Checkout, into root: URL) throws -> SkillPack {
        let skills = try install(found.map(\.folder), boundary: checkout.folder, into: root)
        guard !skills.isEmpty else { throw ImportError.noSkill }
        let link = checkout.link
        if var pack = recorded(in: root).first(where: { $0.link.flatMap { try? SkillRepository.Link($0) }?.repository == link.repository }) {
            pack.skills = Array(Set(pack.skills).union(skills.map(\.id))).sorted()
            // Its skills may come from different folders of the repository from now on.
            if pack.link != link.address { pack.link = link.home }
            return try remember(pack, in: root)
        }
        return try remember(SkillPack(title: link.title, link: link.address, skills: skills.map(\.id)), in: root)
    }

    /// Gets a repository's skills again. Returns the names of those that changed.
    public static func update(_ pack: SkillPack, from checkout: SkillRepository.Checkout, in root: URL) throws -> [String] {
        let own = list(in: root).filter { pack.skills.contains($0.id) }
        var changed: [String] = []
        for found in checkout.skills {
            guard let skill = own.first(where: { $0.id == found.id }) else { continue }
            let before = contents(of: skill.folder)
            try install([found.folder], boundary: checkout.folder, into: root)
            if contents(of: skill.folder) != before { changed.append(found.name) }
        }
        return changed
    }

    private static func contents(of folder: URL) -> [String: Data] {
        let paths = FileManager.default.enumerator(atPath: folder.path)?.compactMap { $0 as? String } ?? []
        return Dictionary(uniqueKeysWithValues: paths.compactMap { path in (try? Data(contentsOf: folder.appending(path: path))).map { (path, $0) } })
    }

    public static func remove(_ pack: SkillPack, in root: URL) throws {
        for skill in list(in: root) where pack.skills.contains(skill.id) { try remove(skill) }
        try write(recorded(in: root).filter { $0.id != pack.id }, in: root)
    }

    /// Records the pack; a skill it took over from another is no longer the other's.
    private static func remember(_ pack: SkillPack, in root: URL) throws -> SkillPack {
        var packs = recorded(in: root)
        for index in packs.indices where packs[index].id != pack.id { packs[index].skills.removeAll(where: pack.skills.contains) }
        if let index = packs.firstIndex(where: { $0.id == pack.id }) { packs[index] = pack } else { packs.append(pack) }
        try write(packs.filter { !$0.skills.isEmpty }, in: root)
        return pack
    }
}
