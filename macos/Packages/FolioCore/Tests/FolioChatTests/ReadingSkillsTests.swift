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
            var entry: [String: Any] = ["id": skill.id, "description": skill.description, "body": skill.body, "needsSeveralPapers": skill.needsSeveralPapers]
            if let action = skill.action { entry["action"] = action }
            return entry
        }
        let object: [String: Any] = ["citationRule": ReadingSkills.citationRule, "skills": list]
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
        #expect(ReadingSkills.all.first?.id == "folio-grounding")
    }
}
