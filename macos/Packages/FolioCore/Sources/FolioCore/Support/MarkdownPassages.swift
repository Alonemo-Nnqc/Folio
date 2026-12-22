import Foundation

/// What more than one line of a document makes, beside code blocks, tables and formulas: a heading underlined with === or ---,
/// code that is indented instead of fenced, and what [words][name] and [^name] stand for. The same as on Windows
/// (passages.ts); both run shared/markdown/passage-cases.json.
public struct MarkdownPassages: Equatable, Sendable {
    /// Ranges are of whole lines, with their line breaks.
    public struct Underlined: Equatable, Sendable {
        public var text: NSRange, underline: NSRange, level: Int
        public var range: NSRange { NSUnionRange(text, underline) }
    }
    /// `[name]: address` or `[^name]: the note`. `said`: where the address or the note is.
    public struct Definition: Equatable, Sendable {
        public var line: NSRange, isNote: Bool, name: String, said: NSRange, target: String
    }
    public enum Kind: Sendable {
        /// Part of a code block, a table or a formula.
        case block
        /// A plain paragraph's.
        case text
        /// A list's, a quote's, a heading, a rule.
        case other
    }

    public var headings: [Underlined] = []
    public var indented: [NSRange] = []
    public var definitions: [Definition] = []
    public var references = MarkdownInline.References()

    public init() {}

    private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }
    private static let underline = regex(#"^ {0,3}(={2,}|-{3,})[ \t]*$"#)
    private static let indent = regex(#"^(?: {4}| {0,3}\t)[ \t]*(?=[^ \t])"#)
    private static let link = regex(#"^( {0,3}\[([^\[\]^][^\[\]]*)\]:[ \t]*)(<[^<>]*>|\S+)(?:[ \t]+(?:"[^"]*"|'[^']*'|\([^()]*\)))?[ \t]*$"#)
    private static let note = regex(#"^ {0,3}\[\^([^\s\[\]^]+)\]:[ \t]*"#)
    /// "[注]: 见上文" is a sentence: an address has a scheme, a path, an anchor or a dot in it.
    private static let address = regex(#"(?i)^(?:<.+>|[a-z][a-z0-9+.-]*:\S+|[#/].+|[^\s\x{3000}-\x{303f}\x{ff00}-\x{ffef}]*[./][^\s./][^\s\x{3000}-\x{303f}\x{ff00}-\x{ffef}]*)$"#)
    private static let particulars = regex(#"^[\w-]+:"#)

    private static func first(_ regex: NSRegularExpression, _ text: String) -> NSTextCheckingResult? {
        regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    private static func isChinese(_ scalar: UnicodeScalar) -> Bool {
        (0x2E80...0x9FFF).contains(scalar.value) || (0xF900...0xFAFF).contains(scalar.value) || (0xFF00...0xFFEF).contains(scalar.value)
    }

    /// `kind`: what the line at a location is, without the lines around it.
    public init(_ string: NSString, kind: (Int) -> Kind) {
        // Most notes have none of it.
        guard string.range(of: "]:").location != NSNotFound || string.range(of: "---").location != NSNotFound || string.range(of: "==").location != NSNotFound
            || string.range(of: "    ").location != NSNotFound || string.range(of: "\t").location != NSNotFound else { return }
        var lines: [(range: NSRange, text: String)] = []
        var location = 0
        while location < string.length {
            let line = string.paragraphRange(for: NSRange(location: location, length: 0))
            lines.append((line, string.substring(with: line).trimmingCharacters(in: .newlines)))
            location = NSMaxRange(line)
        }
        func isBlank(_ n: Int) -> Bool { n < 0 || lines[n].text.allSatisfy(\.isWhitespace) }
        func kindOf(_ n: Int) -> Kind { kind(lines[n].range.location) }
        // The particulars some programs put at the top, between two ---.
        var n = 0
        if lines.count > 1, lines[0].text.trimmingCharacters(in: .whitespaces) == "---", Self.first(Self.particulars, lines[1].text) != nil {
            var end = 1
            while end < lines.count, !isBlank(end), !["---", "..."].contains(lines[end].text.trimmingCharacters(in: .whitespaces)) { end += 1 }
            if end < lines.count, !isBlank(end) { n = end + 1 }
        }
        let start = n
        var inNote = false
        // The last lines of what was found.
        var lastHeading = -1, lastIndented = -1, lastDefinition = -1
        while n < lines.count {
            defer { n += 1 }
            let (line, text) = lines[n]
            guard !isBlank(n) else { continue }
            if text.drop(while: { $0 == " " }).first == "[", text.prefix(while: { $0 == " " }).count <= 3, kindOf(n) == .text {
                let source = text as NSString
                if let match = Self.first(Self.note, text) {
                    let name = MarkdownInline.References.name(source.substring(with: match.range(at: 1))), target = source.substring(from: match.range.length).trimmingCharacters(in: .whitespaces)
                    definitions.append(Definition(line: line, isNote: true, name: name, said: NSRange(location: line.location + match.range.length, length: source.length - match.range.length), target: target))
                    if references.notes[name] == nil { references.notes[name] = target }
                    (inNote, lastDefinition) = (true, n)
                    continue
                }
                if let match = Self.first(Self.link, text), case let found = source.substring(with: match.range(at: 3)), Self.first(Self.address, found) != nil {
                    let name = MarkdownInline.References.name(source.substring(with: match.range(at: 2)))
                    let target = found.hasPrefix("<") && found.hasSuffix(">") ? String(found.dropFirst().dropLast()) : found
                    definitions.append(Definition(line: line, isNote: false, name: name, said: NSRange(location: line.location + match.range(at: 3).location, length: match.range(at: 3).length), target: target))
                    if references.links[name] == nil { references.links[name] = target }
                    (inNote, lastDefinition) = (false, n)
                    continue
                }
            }
            if let match = Self.first(Self.indent, text) {
                // Further paragraphs of a note are indented too; so is the first line of a Chinese paragraph.
                if inNote { continue }
                var above = n - 1
                while above >= start, isBlank(above) { above -= 1 }
                let goes = lastIndented >= 0 && lastIndented == above
                if goes || above < start || above < n - 1, let letter = (text as NSString).substring(from: match.range.length).unicodeScalars.first, !Self.isChinese(letter), kindOf(n) == .text {
                    if goes { indented[indented.count - 1] = NSUnionRange(indented[indented.count - 1], line) } else { indented.append(line) }
                    lastIndented = n
                }
                continue
            }
            inNote = false
            guard let match = Self.first(Self.underline, text), n - 1 >= start, !isBlank(n - 1), kindOf(n) != .block, kindOf(n - 1) == .text else { continue }
            // Under one line of text; below several, --- is a rule.
            func isTaken(_ k: Int) -> Bool { k == lastHeading || k == lastIndented || k == lastDefinition }
            guard !isTaken(n - 1) else { continue }
            if n - 2 < start || isBlank(n - 2) || isTaken(n - 2) || kindOf(n - 2) != .text {
                headings.append(Underlined(text: lines[n - 1].range, underline: line, level: (text as NSString).character(at: match.range(at: 1).location) == 61 ? 1 : 2))
                lastHeading = n
            }
        }
    }

    public func heading(at location: Int) -> Underlined? { headings.first { NSLocationInRange(location, $0.range) } }
    public func definition(at location: Int) -> Definition? { definitions.first { NSLocationInRange(location, $0.line) } }
}

/// A line that is a picture and nothing else: `![words](address)`, `![words][name]` or `<img src="…" width="…">`.
public struct MarkdownPicture: Equatable, Sendable {
    public var target: String
    public var words: String
    public var width: Double?

    private static let tag = try! NSRegularExpression(pattern: #"(?i)^<img\b((?:[^>"']|"[^"]*"|'[^']*')*)>$"#)

    /// `line`: without the symbols at its start.
    public init?(line: String, references: MarkdownInline.References? = nil) {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("![") {
            guard let span = MarkdownInline.spans(in: text, references: references).first, span.kind == .image, span.range == NSRange(location: 0, length: (text as NSString).length), let target = span.target else { return nil }
            let words = (text as NSString).substring(with: span.inner)
            self.init(target: target, words: words == target ? "" : words)
            return
        }
        guard text.lowercased().hasPrefix("<img"), let match = Self.tag.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) else { return nil }
        let attributes = (text as NSString).substring(with: match.range(at: 1))
        func value(_ name: String) -> String {
            let regex = try! NSRegularExpression(pattern: #"(?i)(?:^|\s)\#(name)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'/>]+))"#)
            guard let match = regex.firstMatch(in: attributes, range: NSRange(location: 0, length: (attributes as NSString).length)) else { return "" }
            return (1...3).map { match.range(at: $0) }.first { $0.location != NSNotFound }.map { (attributes as NSString).substring(with: $0) } ?? ""
        }
        let target = value("src"), width = Double(value("width").prefix { $0.isNumber }) ?? 0
        guard !target.isEmpty else { return nil }
        self.init(target: target, words: value("alt"), width: width > 0 ? width : nil)
    }

    init(target: String, words: String, width: Double? = nil) { self.target = target; self.words = words; self.width = width }
}
