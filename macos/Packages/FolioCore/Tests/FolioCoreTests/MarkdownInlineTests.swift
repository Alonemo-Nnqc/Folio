import Foundation
import Testing
@testable import FolioCore

/// The inside of a line of a note, by the same cases as the Windows app's (shared/markdown/inline-cases.json).
@Suite struct MarkdownInlineTests {
    @Test func linesReadAsOnWindows() throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../../shared/markdown/inline-cases.json").standardized
        let cases = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        #expect(cases.count > 30)
        for one in cases {
            let line = try #require(one["line"] as? String)
            let wanted: [String] = try #require(one["spans"] as? [[Any]]).map { span in span.map { "\($0)" }.joined(separator: " ") }
            let references = MarkdownInline.References(links: one["links"] as? [String: String] ?? [:], notes: Dictionary(uniqueKeysWithValues: (one["notes"] as? [String] ?? []).map { ($0, "") }))
            let found = MarkdownInline.spans(in: line, references: references, breaks: one["breaks"] as? Bool ?? false).map { span -> String in
                var parts = [span.kind.rawValue, "\(span.range.location)", "\(span.inner.location)", "\(NSMaxRange(span.inner))", "\(NSMaxRange(span.range))"]
                if let target = span.target { parts.append(target) }
                return parts.joined(separator: " ")
            }
            #expect(found == wanted, "\(line)")
            #expect(MarkdownInline.plain(line, references: references) == one["plain"] as? String)
        }
    }

    /// Headings underlined, code indented, notes and names defined (shared/markdown/passage-cases.json).
    @Test func passagesAreFoundAsOnWindows() throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../../shared/markdown/passage-cases.json").standardized
        let cases = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        #expect(cases.count > 10)
        for one in cases {
            let name = one["name"] as? String ?? "", lines = try #require(one["lines"] as? [String]), string = lines.joined(separator: "\n") as NSString
            let starts = lines.reduce(into: [0]) { $0.append($0.last! + ($1 as NSString).length + 1) }
            func number(_ location: Int) -> Int { starts.lastIndex { $0 <= location }! + 1 }
            let block = one["block"] as? [Int] ?? [], other = one["other"] as? [Int] ?? []
            let found = MarkdownPassages(string) { block.contains(number($0)) ? .block : other.contains(number($0)) ? .other : .text }
            #expect(found.headings.map { [number($0.text.location), number($0.underline.location), $0.level] } == one["headings"] as? [[Int]], "\(name)")
            #expect(found.indented.map { [number($0.location), number(NSMaxRange($0) - 1)] } == one["indented"] as? [[Int]], "\(name)")
            let wanted: [String] = try #require(one["definitions"] as? [[Any]]).map { $0.map { "\($0)" }.joined(separator: "|") }
            let definitions = found.definitions.map { d -> String in
                [number(d.line.location) as Any, d.isNote ? "note" : "link", d.name, d.said.location - d.line.location, NSMaxRange(d.said) - d.line.location, d.target].map { "\($0)" }.joined(separator: "|")
            }
            #expect(definitions == wanted, "\(name)")
            #expect(found.references.links == one["links"] as? [String: String], "\(name)")
            #expect(found.references.notes == one["notes"] as? [String: String], "\(name)")
        }
    }

    /// What is copied from a page (shared/markdown/html-cases.json).
    @Test func pagesBecomeMarkdownAsOnWindows() throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../../shared/markdown/html-cases.json").standardized
        let cases = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        #expect(cases.count > 20)
        for one in cases {
            let html = try #require(one["html"] as? String)
            #expect(HTMLMarkdown.markdown(of: html) == one["markdown"] as? String, "\(html)")
        }
    }

    @Test func picturesAreLinesOfTheirOwn() {
        #expect(MarkdownPicture(line: " ![图 1](../Images/a.png) ") == MarkdownPicture(target: "../Images/a.png", words: "图 1"))
        #expect(MarkdownPicture(line: "![](a.png)") == MarkdownPicture(target: "a.png", words: ""))
        #expect(MarkdownPicture(line: #"<img src="a b.png" width="320" alt='图'>"#) == MarkdownPicture(target: "a b.png", words: "图", width: 320))
        #expect(MarkdownPicture(line: "![a](b.png) 后文") == nil)
        #expect(MarkdownPicture(line: "![a][图]", references: .init(links: ["图": "c.png"], notes: [:])) == MarkdownPicture(target: "c.png", words: "a"))
    }

    @Test func bothChangesAreKept() throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../../shared/markdown/merge-cases.json").standardized
        let cases = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: String]])
        for one in cases { #expect(TextMerge.merged(base: one["base"]!, mine: one["mine"]!, theirs: one["theirs"]!) == one["merged"], "\(one)") }
    }

    @Test func filesOfOtherEncodingsAreRead() {
        let text = "# 笔记\n中文内容"
        let chinese = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        #expect(TextFile.decode(Data(text.utf8)) == text)
        #expect(TextFile.decode(Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)) == text)
        #expect(TextFile.decode(text.data(using: chinese)!) == text)
        #expect(TextFile.decode(Data([0xFF, 0xFE]) + text.data(using: .utf16LittleEndian)!) == text)
        #expect(TextFile.decode(Data()) == "")
    }
}
