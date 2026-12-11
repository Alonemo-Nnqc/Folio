import Foundation
import Testing
@testable import FolioChat

/// The reading skills are the same on Windows: it embeds shared/agent-chat/reading-skills.json, which must equal the
/// skills here (run with FOLIO_WRITE_SKILLS=1 to write it after changing them).
struct ReadingSkillsTests {
    static let shared = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../../shared/agent-chat/reading-skills.json").standardized

    static func json() throws -> String {
        let list: [[String: Any]] = ReadingSkills.all.map { skill in
            var entry: [String: Any] = ["id": skill.id, "description": skill.description, "body": skill.body, "needsSeveralPapers": skill.needsSeveralPapers,
                                         "place": skill.place.rawValue]
            if let action = skill.action { entry["action"] = action }
            return entry
        }
        let object: [String: Any] = ["citationRule": ReadingSkills.citationRule, "generalRule": ReadingSkills.generalRule, "skills": list]
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    @Test func windowsHasTheSameSkills() throws {
        let text = try Self.json()
        if ProcessInfo.processInfo.environment["FOLIO_WRITE_SKILLS"] == "1" {
            try text.write(to: Self.shared, atomically: true, encoding: .utf8)
        }
        #expect(try String(contentsOf: Self.shared, encoding: .utf8) == text)
    }

    @Test func actionsDependOnPaperCount() {
        #expect(!ReadingSkills.actions(paperCount: 1).contains { $0.id == "compare-papers" })
        #expect(ReadingSkills.actions(paperCount: 2).contains { $0.id == "compare-papers" })
        #expect(ReadingSkills.all.first?.id == "explain-paper")
        // A skill turned off in the settings offers no quick action.
        #expect(!ReadingSkills.actions(paperCount: 1, disabled: ["figure-tour"]).contains { $0.id == "figure-tour" })
        #expect(ReadingSkills.actions(paperCount: 1).contains { $0.id == "code-walkthrough" })
        // The library's chat has its own set (CHAT-17); comparing is offered in both.
        let library = ReadingSkills.actions(paperCount: 2, inLibrary: true).map(\.id)
        #expect(library.contains("literature-review") && library.contains("compare-papers") && !library.contains("explain-paper"))
        #expect(!ReadingSkills.actions(paperCount: 0, inLibrary: true).contains { $0.id == "literature-review" })
        #expect(!ReadingSkills.actions(paperCount: 2).contains { $0.id == "find-related" })
    }

    /// One chat for the library and the readers (CHAT-21): the library's actions until it has a paper, then those that
    /// read papers first, none twice.
    @Test func oneChatOffersBothSets() throws {
        #expect(ReadingSkills.offered(paperCount: 0).map(\.id) == ReadingSkills.actions(paperCount: 0, inLibrary: true).map(\.id))
        let offered = ReadingSkills.offered(paperCount: 2).map(\.id)
        #expect(Set(offered).count == offered.count)
        #expect(try #require(offered.firstIndex(of: "explain-paper")) < #require(offered.firstIndex(of: "find-related")))
        #expect(!ReadingSkills.offered(paperCount: 1, disabled: ["explain-paper"]).contains { $0.id == "explain-paper" })
    }
}
