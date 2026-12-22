import Foundation

/// What stands inside a line of a note: code, formulas, links, emphasis. One set of rules for the editor, the cells of
/// its tables, 快速预览 and the names of documents, the same as on Windows (inline.ts); both run
/// shared/markdown/inline-cases.json.
///
/// CommonMark, except where its rules read Chinese or papers wrongly: **注意：**后面 is bold though no space follows, [3]
/// is a citation and no link, an address ends at Chinese punctuation, 2**3 and x==1 are no emphasis.
public enum MarkdownInline {
    public enum Kind: String, Sendable { case footnote, `break`, code, math, escape, link, image, url, boldItalic, bold, italic, strike, mark, sub, sup, underline, key }

    /// `inner` is what the symbols around it (the rest of `range`) mark.
    public struct Span: Equatable, Sendable {
        public var kind: Kind
        public var range: NSRange
        public var inner: NSRange
        /// The address of a link, the name of a footnote.
        public var target: String?

        public var opening: NSRange { NSRange(location: range.location, length: inner.location - range.location) }
        public var closing: NSRange { NSRange(location: NSMaxRange(inner), length: NSMaxRange(range) - NSMaxRange(inner)) }
    }

    /// What a document says elsewhere that a line can name: the addresses of `[words][name]`, the notes of `[^name]`.
    public struct References: Equatable, Sendable {
        public var links: [String: String] = [:]
        public var notes: [String: String] = [:]
        public init() {}
        public init(links: [String: String], notes: [String: String]) { self.links = links; self.notes = notes }

        /// Names are the same whatever their case and spaces.
        public static func name(_ text: String) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        }
    }

    private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }

    // Punctuation that ends something is never the start of emphasis right after a word (作者*，单位*), nor the other way round.
    private static let closing = #"，。、；：！？）》」』】〉…,.;:!?)\]}”’"#, opening = #"（《「『【〈(\[{“‘"#

    private static func emphasis(double: Bool) -> NSRegularExpression {
        // Next to two stars there may be one more: that of the italics it holds (**粗*斜***).
        let s = double ? #"\*\*"# : #"\*"#, inner = double ? "." : #"[^*\n]"#
        let next = double ? #"(?=\*?[^\s*])"# : #"(?=[^\s*])"#, last = double ? #"(?<=[^\s*]\*?)"# : #"(?<=[^\s*])"#
        return regex(#"(?<!\*)(?:(?<![\p{L}\p{N}])\#(s)|(?<!\p{N})\#(s)(?![\#(closing)])|\#(s)(?![\p{N}\#(closing)]))\#(next)(\#(inner)+?)\#(last)(?:\#(s)(?![\p{L}\p{N}*])|(?<![\#(opening)])\#(s)(?!\*))"#)
    }

    private static let code = regex(#"(?<!`)(`+)(?!`)(.+?)(?<!`)\1(?!`)"#)
    private static let math = regex(#"(?<![\\$])(\$\$?)(?=[^\s$])((?:\\.|[^$\\\n])+?)(?<=\S)\1(?![$\d])|\\\((?=\S)(.+?)\\\)"#)
    private static let escape = regex(#"\\([!-/:-@\[-`{-~])"#)
    private static let link = regex(#"(!?\[)((?:\[[^\[\]\n]*\]|[^\[\]\n])*)\]\([ \t]*(<[^<>\n]*>|(?:\([^\s()]*\)|[^\s()])*)(?:[ \t]+(?:"[^"\n]*"|'[^'\n]*'))?[ \t]*\)"#)
    private static let footnote = regex(#"\[\^([^\s\[\]^]+)\]"#)
    private static let reference = regex(#"(!?\[)((?:\[[^\[\]\n]*\]|[^\[\]\n])+)\](?:\[([^\[\]\n]*)\])?"#)
    private static let citation = regex(#"^[\d\s,，、–-]+$"#)
    private static let url = regex(#"(<)?(https?://[^\s<>"'`|“”‘’，。、；：！？（）《》「」『』【】…\x{FFFC}]+)(>)?"#)
    private static let html = regex(#"(?i)<(sub|sup|u|kbd|mark)>([^<>\n]+?)</\1>"#)
    private static let emphases: [(Kind, Int, NSRegularExpression)] = [
        (.boldItalic, 3, regex(#"(?<!\*)\*\*\*(?=[^\s*])(.+?)(?<=[^\s*])\*\*\*(?!\*)"#)),
        (.bold, 2, emphasis(double: true)),
        (.bold, 2, regex(#"(?<![\p{L}\p{N}_])__(?=[^\s_])(.+?)(?<=[^\s_])__(?![\p{L}\p{N}_])"#)),
        (.italic, 1, emphasis(double: false)),
        (.italic, 1, regex(#"(?<![\p{L}\p{N}_])_(?=[^\s_])(.+?)(?<=[^\s_])_(?![\p{L}\p{N}_])"#)),
        (.strike, 2, regex(#"(?<!~)~~(?=[^\s~])(.+?)(?<=[^\s~])~~(?!~)"#)),
        (.mark, 2, regex(#"(?<!=)(?:(?<![A-Za-z0-9_])==|==(?![A-Za-z0-9]))(?=[^\s=])(.+?)(?<=[^\s=])==(?!=)"#)),
    ]
    private static let tags: [String: Kind] = ["sub": .sub, "sup": .sup, "u": .underline, "kbd": .key, "mark": .mark]

    /// Nothing in the text can be a symbol (most lines of most notes).
    public static func isPlain(_ text: String) -> Bool {
        !text.utf8.contains { "*_~=`[<$\\".utf8.contains($0) } && !text.contains("://")
    }

    /// An address without the punctuation of the sentence it stands in.
    private static func trimmed(_ url: String) -> String {
        var url = url[...]
        func count(_ c: Character) -> Int { url.reduce(0) { $0 + ($1 == c ? 1 : 0) } }
        while let last = url.last {
            if url.hasSuffix("==") { url = url.dropLast(2) }
            else if ".,;:!?*_~".contains(last) || (last == ")" && count(")") > count("(")) || (last == "]" && count("]") > count("[")) { url = url.dropLast() }
            else { break }
        }
        return String(url)
    }

    /// The spans of a line (without its symbols at the start: "- ", "> "), or of several, each on its own. `references`: what
    /// the document defines; without a definition [3] and [^1] stay as they are. `breaks`: a line follows, so a "\" at the
    /// end is a line break.
    public static func spans(in source: String, references: References? = nil, breaks: Bool = false) -> [Span] {
        guard !isPlain(source) else { return [] }
        let line = source as NSString
        // What is settled is taken out of what the rules after it look at.
        let text = NSMutableString(string: source)
        var spans: [Span] = []
        func take(_ range: NSRange) { text.replaceCharacters(in: range, with: String(repeating: "\u{FFFC}", count: range.length)) }
        func add(_ kind: Kind, _ range: NSRange, _ before: Int, _ after: Int, _ target: String? = nil) {
            spans.append(Span(kind: kind, range: range, inner: NSRange(location: range.location + before, length: range.length - before - after), target: target))
        }
        func matches(_ regex: NSRegularExpression) -> [NSTextCheckingResult] { regex.matches(in: text as String, range: NSRange(location: 0, length: text.length)) }

        for match in matches(code) {
            let marks = match.range(at: 1).length
            add(.code, match.range, marks, marks)
            take(match.range)
        }
        var from = 0
        while let match = math.firstMatch(in: text as String, options: .withTransparentBounds, range: NSRange(location: from, length: text.length - from)) {
            let dollars = match.range(at: 1).location != NSNotFound, marks = dollars ? match.range(at: 1).length : 2
            let tex = text.substring(with: match.range(at: dollars ? 2 : 3))
            // 价格 $5，另外 $x$: Chinese between two dollars is a sentence, not a formula.
            if !tex.contains("\\"), tex.unicodeScalars.contains(where: { (0x3000...0x9FFF).contains($0.value) || (0xFF00...0xFFEF).contains($0.value) || $0.value == 0xFFFC }) {
                from = match.range.location + marks
                continue
            }
            add(.math, match.range, marks, marks)
            take(match.range)
            from = NSMaxRange(match.range)
        }
        for match in matches(escape) {
            add(.escape, match.range, 1, 0)
            take(match.range)
        }
        if breaks, text.hasSuffix("\\"), (text as String).trimmingCharacters(in: .whitespaces).count > 1 {
            let last = NSRange(location: text.length - 1, length: 1)
            add(.break, last, 1, 0)
            take(last)
        }
        if let notes = references?.notes, !notes.isEmpty {
            for match in matches(footnote) {
                let name = References.name(line.substring(with: match.range(at: 1)))
                guard notes[name] != nil else { continue }
                add(.footnote, match.range, 2, 1, name)
                take(match.range)
            }
        }
        var links: [NSRange] = []
        for match in matches(link) {
            let mark = match.range(at: 1), label = match.range(at: 2), address = match.range(at: 3), range = match.range
            let kind: Kind = mark.length == 2 ? .image : .link
            var target = line.substring(with: address)
            if target.hasPrefix("<"), target.hasSuffix(">") { target = String(target.dropFirst().dropLast()) }
            target = escape.stringByReplacingMatches(in: target, range: NSRange(location: 0, length: (target as NSString).length), withTemplate: "$1")
            // Without words there is nothing to show but the address.
            if line.substring(with: label).trimmingCharacters(in: .whitespaces).isEmpty {
                guard address.length > 0 else { continue }
                add(kind, range, address.location - range.location, NSMaxRange(range) - NSMaxRange(address), target)
                take(range)
            } else {
                add(kind, range, mark.length, NSMaxRange(range) - NSMaxRange(label), target)
                take(mark)
                take(NSRange(location: NSMaxRange(label), length: NSMaxRange(range) - NSMaxRange(label)))
            }
            links.append(range)
        }
        if let known = references?.links, !known.isEmpty {
            for match in matches(reference) {
                let mark = match.range(at: 1), label = match.range(at: 2), named = match.range(at: 3), range = match.range
                let words = line.substring(with: label), name = named.location == NSNotFound ? "" : References.name(line.substring(with: named))
                guard let target = known[name.isEmpty ? References.name(words) : name] else { continue }
                // [3] on its own is a citation, and keeps its brackets.
                if named.location == NSNotFound, mark.length == 1, citation.firstMatch(in: words, range: NSRange(location: 0, length: label.length)) != nil {
                    add(.link, range, 0, 0, target)
                } else {
                    add(mark.length == 2 ? .image : .link, range, mark.length, NSMaxRange(range) - NSMaxRange(label), target)
                    take(mark)
                    take(NSRange(location: NSMaxRange(label), length: NSMaxRange(range) - NSMaxRange(label)))
                }
                links.append(range)
            }
        }
        for match in matches(url) where !links.contains(where: { NSLocationInRange(match.range.location, $0) }) {
            let opens = match.range(at: 1).location != NSNotFound, angled = opens && match.range(at: 3).location != NSNotFound
            let found = text.substring(with: match.range(at: 2)), address = angled ? found : trimmed(found), length = (address as NSString).length
            let range = angled ? match.range : NSRange(location: match.range(at: 2).location, length: length)
            add(.url, range, angled ? 1 : 0, angled ? 1 : 0, address)
            take(range)
        }
        for match in matches(html) {
            let tag = text.substring(with: match.range(at: 1)).lowercased(), range = match.range
            add(tags[tag]!, range, tag.count + 2, tag.count + 3)
            take(NSRange(location: range.location, length: tag.count + 2))
            take(NSRange(location: NSMaxRange(range) - tag.count - 3, length: tag.count + 3))
        }
        for (kind, marks, regex) in emphases {
            for match in matches(regex) {
                add(kind, match.range, marks, marks)
                take(NSRange(location: match.range.location, length: marks))
                take(NSRange(location: NSMaxRange(match.range) - marks, length: marks))
            }
        }
        return spans.enumerated().sorted { a, b in
            if a.element.range.location != b.element.range.location { return a.element.range.location < b.element.range.location }
            return a.element.range.length != b.element.range.length ? a.element.range.length > b.element.range.length : a.offset < b.offset
        }.map(\.element)
    }

    /// The line as it reads, without its symbols (a heading in the outline, the name of a document).
    public static func plain(_ source: String, references: References? = nil) -> String {
        let line = source as NSString
        var out = "", at = 0
        for hidden in spans(in: source, references: references).flatMap({ $0.kind == .footnote ? [$0.range] : [$0.opening, $0.closing] }).sorted(by: { $0.location < $1.location }) {
            if hidden.location > at { out += line.substring(with: NSRange(location: at, length: hidden.location - at)) }
            at = max(at, NSMaxRange(hidden))
        }
        return (out + line.substring(from: at)).trimmingCharacters(in: .whitespaces)
    }
}
