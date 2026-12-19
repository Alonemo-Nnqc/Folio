import Foundation
import Testing
@testable import FolioChat

@Suite struct SkillRepositoryTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "repository-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var skills: URL { root.appending(path: "Skills", directoryHint: .isDirectory) }

    @discardableResult
    private func skill(_ path: String, name: String, text: String = "Do it.") throws -> URL {
        let folder = root.appending(path: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "---\nname: \(name)\ndescription: About \(name)\n---\n\(text)".write(to: folder.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
        return folder
    }

    private func checkout(_ link: String) throws -> SkillRepository.Checkout {
        let folder = root.appending(path: "repo", directoryHint: .isDirectory)
        return SkillRepository.Checkout(link: try .init(link), folder: folder, skills: SkillRepository.find(in: folder))
    }

    @Test(arguments: [
        ("https://github.com/anthropics/skills", "github.com/anthropics/skills", "", ""),
        ("anthropics/skills", "github.com/anthropics/skills", "", ""),
        ("github.com/anthropics/skills.git", "github.com/anthropics/skills", "", ""),
        ("https://github.com/Anthropics/Skills/tree/main/skills/pdf?tab=readme", "github.com/anthropics/skills", "main", "skills/pdf"),
        ("https://github.com/a/b/blob/main/x/SKILL.md", "github.com/a/b", "main", "x"),
        ("https://raw.githubusercontent.com/a/b/refs/heads/main/x/SKILL.md", "github.com/a/b", "main", "x"),
        ("https://github.com/a/b/issues", "github.com/a/b", "", ""),
        ("git@github.com:a/b.git", "github.com/a/b", "", ""),
        ("https://gitlab.com/group/sub/repo/-/tree/dev/skills", "gitlab.com/group/sub/repo", "dev", "skills"),
        ("https://gitee.com/a/b/tree/master/x", "gitee.com/a/b", "master", "x"),
        ("https://codeberg.org/a/b/src/branch/main/x", "codeberg.org/a/b", "main", "x"),
        ("npx skills add a/b --skill quiz", "github.com/a/b", "", ""),
        ("https://skills.sh/a/b/quiz", "github.com/a/b", "", ""),
    ]) func addressesAreUnderstood(text: String, repository: String, branch: String, path: String) throws {
        let link = try SkillRepository.Link(text)
        #expect(link.repository == repository)
        #expect(link.places[0].branch == branch && link.places[0].path == path)
        #expect((link.skill == "quiz") == text.contains("quiz"))
        // What is kept of it leads to the same place.
        let kept = try SkillRepository.Link(link.address)
        #expect(kept.repository == repository && kept.places[0].path == path && kept.skill == link.skill)
    }

    @Test(arguments: ["", "hello", "two words", "https://github.com", "https://github.com/a", "ftp://github.com/a/b", "file:///etc/a/b", "https://u:p@github.com/a/b",
                      "--upload-pack=x/y", "https://github.com/-x/../b", "https://github.com/a/b;rm", "ext::sh -c x"])
    func otherWordsAreRefused(text: String) {
        #expect(throws: SkillRepository.Failure.notALink) { try SkillRepository.Link(text) }
    }

    @Test func copiesForSeveralAgentsCountOnce() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try skill("repo/.claude/skills/pdf", name: "pdf")
        try skill("repo/skills/pdf", name: "pdf")
        try skill("repo/skills/pdf/examples/inner", name: "inner")
        try skill("repo/skills/quiz", name: "quiz")
        try "echo".write(to: root.appending(path: "repo/skills/quiz/run.sh"), atomically: true, encoding: .utf8)
        try skill("repo/node_modules/x", name: "x")
        let found = SkillRepository.find(in: root.appending(path: "repo"))
        #expect(found.map(\.id) == ["pdf", "quiz"] && found.map(\.hasPrograms) == [false, true])
        #expect(!found[0].folder.path.contains(".claude"))
    }

    /// What a repository links to outside itself does not come in; inside it, the files themselves do.
    @Test func linksBringNothingInFromOutside() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try skill("repo/skills/a", name: "a"), files = FileManager.default
        try "secret".write(to: root.appending(path: "secret.txt"), atomically: true, encoding: .utf8)
        try files.createDirectory(at: root.appending(path: "repo/shared"), withIntermediateDirectories: true)
        try "shared".write(to: root.appending(path: "repo/shared/s.md"), atomically: true, encoding: .utf8)
        try files.createSymbolicLink(atPath: folder.appending(path: "out.txt").path, withDestinationPath: "../../../secret.txt")
        try files.createSymbolicLink(atPath: folder.appending(path: "home").path, withDestinationPath: NSHomeDirectory())
        try files.createSymbolicLink(atPath: folder.appending(path: "shared").path, withDestinationPath: "../../shared")
        try files.createSymbolicLink(atPath: folder.appending(path: "loop").path, withDestinationPath: "..")
        let repository = try checkout("a/b")
        try ChatSkillLibrary.add(repository.skills, from: repository, into: skills)
        let copied = try files.subpathsOfDirectory(atPath: skills.appending(path: "a").path).sorted()
        #expect(copied == ["SKILL.md", "shared", "shared/s.md"])
    }

    @Test func whatWasAddedTogetherStaysTogether() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try skill("repo/skills/one", name: "one")
        try skill("repo/skills/two", name: "two")
        try skill("repo/skills/explain-paper", name: "explain-paper")
        try skill("Skills/older", name: "Older")
        let repository = try checkout("https://github.com/a/b/tree/main/skills")
        #expect(repository.skills.map(\.id) == ["my-explain-paper", "one", "two"], "never in the place of Folio's own")
        try ChatSkillLibrary.add(repository.skills.filter { $0.id == "one" }, from: repository, into: skills)
        try ChatSkillLibrary.add(repository.skills.filter { $0.id == "two" }, from: repository, into: skills)
        var packs = ChatSkillLibrary.packs(in: skills)
        #expect(packs.map(\.pack.title) == ["a/b", "Older"] && packs[0].skills.map(\.id) == ["one", "two"])
        // A newer version of one of them.
        try skill("repo/skills/two", name: "two", text: "Do it better.")
        #expect(try ChatSkillLibrary.update(packs[0].pack, from: repository, in: skills) == ["two"])
        #expect(try ChatSkillLibrary.update(packs[0].pack, from: repository, in: skills).isEmpty)
        // The same skill from a folder is that folder's now.
        let local = try skill("mine/one", name: "one")
        try ChatSkillLibrary.add(folder: local, into: skills)
        packs = ChatSkillLibrary.packs(in: skills)
        #expect(packs.map { $0.skills.map(\.id) } == [["two"], ["one"], ["older"]])
        try ChatSkillLibrary.remove(packs[0].pack, in: skills)
        try ChatSkillLibrary.remove(packs[2].pack, in: skills)
        #expect(ChatSkillLibrary.packs(in: skills).map(\.pack.title) == ["one"])
        #expect(ChatSkillLibrary.list(in: skills).map(\.id) == ["one"])
    }

    /// The folder the user chose may be a link, as skill managers make them.
    @Test func aLinkedFolderIsCopied() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let real = try skill("store/quiz-v2", name: "quiz")
        try FileManager.default.createDirectory(at: root.appending(path: "mine"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "mine/quiz"), withDestinationURL: real)
        try ChatSkillLibrary.add(folder: root.appending(path: "mine"), into: skills)
        try FileManager.default.removeItem(at: real)
        #expect(ChatSkillLibrary.list(in: skills).map(\.id) == ["quiz"])
    }

    /// Over the network: FOLIO_LIVE_SKILLS=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FOLIO_LIVE_SKILLS"] != nil))
    func repositoriesOnTheWeb() async throws {
        for (address, least) in [("anthropics/skills", 5), ("https://github.com/anthropics/skills/tree/main/skills/pdf", 1), ("https://github.com/anthropics/skills/blob/main/skills/pdf/SKILL.md", 1),
                                 ("npx skills add https://github.com/anthropics/skills --skill pdf", 1)] {
            let checkout = try await SkillRepository.fetch(address)
            print(address, checkout.skills.map(\.id))
            #expect(checkout.skills.count >= least && (least > 1 || checkout.skills.count == 1))
            checkout.discard()
        }
        for (address, failure) in [("https://github.com/anthropics/no-such-repository-x", SkillRepository.Failure.notFound), ("https://github.com/octocat/Hello-World", .noSkill)] {
            await #expect(throws: failure) { try await SkillRepository.fetch(address) }
        }
    }
}
