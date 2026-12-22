import Foundation

/// What is copied from a web page, Word or Excel, as Markdown: headings, lists, tables, links, emphasis, code and formulas
/// stay what they are. The same as on Windows (html.ts); both run shared/markdown/html-cases.json.
public enum HTMLMarkdown {
    /// nil when it is only text (its plain text is what to paste then).
    public static func markdown(of html: String) -> String? {
        // Code out of an editor is its text: the colours of it mean nothing.
        guard html.utf16.count <= 4_000_000, !(html.matches(#"(?i)<(?:div|span)\b[^>]*style="[^"]*white-space:\s*pre\b(?!-line)"#) && !html.matches(#"(?i)<(?:pre|table|h[1-6]|ul|ol)\b"#)) else { return nil }
        let writer = Writer(), text = Writer.joined(writer.blocks(Element.parse(html).children))
        return writer.structured && !text.isEmpty ? text : nil
    }
}

private extension String {
    func matches(_ pattern: String) -> Bool { range(of: pattern, options: .regularExpression) != nil }
    func replacing(_ pattern: String, _ with: String) -> String { replacingOccurrences(of: pattern, with: with, options: .regularExpression) }
    /// The groups of the first match.
    func groups(_ pattern: String) -> [String?]? {
        let string = self as NSString
        guard let match = regex(pattern).firstMatch(in: self, range: NSRange(location: 0, length: string.length)) else { return nil }
        return (0..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? nil : string.substring(with: match.range(at: $0)) }
    }
    var isBlank: Bool { allSatisfy(\.isWhitespace) }
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    /// The white space before, the text, the white space after.
    var parts: (String, String, String) {
        let lead = String(prefix { $0.isWhitespace }), rest = dropFirst(lead.count), tail = String(rest.reversed().prefix { $0.isWhitespace }.reversed())
        return (lead, String(rest.dropLast(tail.count)), tail)
    }
}

private func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }

private final class Element {
    enum Node { case text(String), element(Element) }
    let tag: String
    let attributes: [String: String]
    var children: [Node] = []

    init(_ tag: String, _ attributes: [String: String] = [:], _ children: [Node] = []) { self.tag = tag; self.attributes = attributes; self.children = children }

    static let void: Set = ["area", "base", "br", "col", "hr", "img", "input", "link", "meta", "source", "wbr"]
    static let skipped: Set = ["script", "style", "head", "title", "noscript", "svg", "template", "button", "select", "iframe", "object", "audio", "video"]
    static let blocks: Set = ["address", "article", "aside", "blockquote", "body", "center", "dd", "details", "dialog", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6",
                              "header", "hr", "html", "li", "main", "nav", "ol", "p", "pre", "section", "summary", "table", "tbody", "td", "tfoot", "th", "thead", "tr", "ul"]
    /// What a tag that begins ends, if it is open: `<li>` the `<li>` before it, up to the list.
    static let ends: [String: (ended: Set<String>, within: Set<String>)] = [
        "li": (["li"], ["ul", "ol"]), "tr": (["tr", "td", "th"], ["table"]), "td": (["td", "th"], ["tr", "table"]), "th": (["td", "th"], ["tr", "table"]), "dt": (["dt", "dd"], ["dl"]), "dd": (["dt", "dd"], ["dl"]),
    ]
    static let named: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{a0}", "copy": "©", "reg": "®", "mdash": "—", "ndash": "–", "hellip": "…", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
                                          "middot": "·", "times": "×", "bull": "•", "deg": "°", "plusmn": "±", "minus": "−", "le": "≤", "ge": "≥", "ne": "≠", "alpha": "α", "beta": "β", "gamma": "γ", "lambda": "λ", "mu": "μ", "sigma": "σ",
                                          "rarr": "→", "larr": "←", "ensp": " ", "emsp": " ", "thinsp": " ", "zwnj": "", "zwj": ""]

    private static let entity = regex(#"&(?:#(\d+)|#[xX]([0-9a-fA-F]+)|([a-zA-Z]+));"#)
    private static let token = regex(#"<!--[\s\S]*?-->|<![^>]*>|<\?[^>]*>|<(/?)([a-zA-Z][\w:-]*)((?:[^>"']|"[^"]*"|'[^']*')*)>|[^<]+|<"#)
    private static let attribute = regex(#"([^\s=/"'>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+)))?"#)

    static func decoded(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let source = text as NSString
        var out = "", at = 0
        for match in entity.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            func group(_ n: Int) -> String? { match.range(at: n).location == NSNotFound ? nil : source.substring(with: match.range(at: n)) }
            let found: String? = group(3).map { named[$0] } ?? (group(1).flatMap { UInt32($0) } ?? group(2).flatMap { UInt32($0, radix: 16) }).flatMap { $0 > 0 ? UnicodeScalar($0) : nil }.map { String(Character($0)) }
            guard let found else { continue }
            out += source.substring(with: NSRange(location: at, length: match.range.location - at)) + found
            at = NSMaxRange(match.range)
        }
        return out + source.substring(from: at)
    }

    static func parse(_ html: String) -> Element {
        let root = Element("body"), source = html as NSString
        var open = [root], skipping = ""
        for match in token.matches(in: html, range: NSRange(location: 0, length: source.length)) {
            func group(_ n: Int) -> String { match.range(at: n).location == NSNotFound ? "" : source.substring(with: match.range(at: n)) }
            let tag = group(2).lowercased(), closes = !group(1).isEmpty, rest = group(3)
            if !skipping.isEmpty { if tag == skipping, closes { skipping = "" }; continue }
            if tag.isEmpty {
                let text = source.substring(with: match.range)
                if !text.hasPrefix("<!"), !text.hasPrefix("<?") { open[open.count - 1].children.append(.text(decoded(text))) }
                continue
            }
            if closes {
                if let at = open.lastIndex(where: { $0.tag == tag }), at > 0 { open.removeSubrange(at...) }
                continue
            }
            if skipped.contains(tag) { if !rest.hasSuffix("/") { skipping = tag }; continue }
            if let (ended, within) = ends[tag] {
                let from = open.lastIndex { within.contains($0.tag) } ?? -1
                if let at = open.indices.first(where: { $0 > from && ended.contains(open[$0].tag) }), at > 0 { open.removeSubrange(at...) }
            } else if blocks.contains(tag), open[open.count - 1].tag == "p" { open.removeLast() }
            var attributes: [String: String] = [:]
            let text = rest as NSString
            for found in attribute.matches(in: rest, range: NSRange(location: 0, length: text.length)) {
                let value = (2...4).first { found.range(at: $0).location != NSNotFound }.map { text.substring(with: found.range(at: $0)) } ?? ""
                attributes[text.substring(with: found.range(at: 1)).lowercased()] = decoded(value)
            }
            let element = Element(tag, attributes)
            open[open.count - 1].children.append(.element(element))
            if !void.contains(tag), !rest.hasSuffix("/") { open.append(element) }
        }
        return root
    }

    var elements: [Element] { children.compactMap { if case .element(let e) = $0 { e } else { nil } } }
    var raw: String { children.map { node in switch node { case .text(let text): text; case .element(let e): e.tag == "br" ? "\n" : e.raw } }.joined() }
    var isBlock: Bool { Self.blocks.contains(tag) }
    func has(_ name: String) -> Bool { (attributes["class"] ?? "").split(whereSeparator: \.isWhitespace).contains { $0 == name } }
    func style(_ name: String) -> String { (attributes["style"] ?? "").groups(#"(?i)(?:^|;)\s*\#(name)\s*:\s*([^;]+)"#)?[1]?.trimmed.lowercased() ?? "" }
    var span: Int { max(Int((attributes["colspan"] ?? "").prefix { $0.isNumber }) ?? 1, 1) }
    var isHidden: Bool { style("display") == "none" || attributes["aria-hidden"] == "true" }
    func find(_ test: (Element) -> Bool) -> Element? {
        for child in elements { if test(child) { return child }; if let found = child.find(test) { return found } }
        return nil
    }
}

private final class Writer {
    struct Look { var bold = false, italic = false, strike = false }
    /// A piece of a document. `line`: one of several lines that follow each other, not a paragraph.
    struct Piece { var text: String; var line = false }

    /// Something in it is more than text.
    var structured = false
    private var look = Look()

    /// The formula an element is, however it was typeset.
    private func formula(_ e: Element) -> (tex: String, display: Bool)? {
        if e.has("katex") || e.has("katex-display") || e.tag == "math" || e.has("MathJax") {
            let note = e.find { $0.tag == "annotation" && ($0.attributes["encoding"] ?? "").contains("tex") }, math = e.tag == "math" ? e : e.find { $0.tag == "math" }
            let tex = (note?.raw ?? math?.attributes["alttext"] ?? "").trimmed
            return tex.isEmpty ? nil : (tex, e.has("katex-display") || math?.attributes["display"] == "block")
        }
        let kind = e.attributes["class"] ?? ""
        if e.tag == "img", kind.matches(#"\bmwe-math"#), let alt = e.attributes["alt"], !alt.isEmpty {
            return (alt.replacing(#"^\{\\displaystyle\s*([\s\S]*)\}$"#, "$1").trimmed, kind.matches(#"\bmwe-math-fallback-image-display\b"#))
        }
        return nil
    }

    /// Text that reads as symbols would is kept from being them.
    private func escaped(_ text: String) -> String {
        let marks = MarkdownInline.spans(in: text).filter { $0.kind != .url && $0.kind != .math }.flatMap { $0.closing.length > 0 ? [$0.range.location, $0.closing.location] : [$0.range.location] }
        guard !marks.isEmpty else { return text }
        let out = NSMutableString(string: text)
        for at in marks.sorted(by: >) { out.insert("\\", at: at) }
        return out as String
    }

    /// What is in a line. White space is as a browser shows it.
    func inline(_ nodes: [Element.Node]) -> String {
        nodes.map { node in
            switch node {
            case .text(let text): escaped(text.replacing(#"[\s\x{a0}]+"#, " "))
            case .element(let e): element(e)
            }
        }.joined()
    }

    private func element(_ e: Element) -> String {
        if let formula = formula(e) {
            structured = true
            let tex = formula.tex.replacing(#"\s*\n\s*"#, " ")
            return formula.display ? "\n$$\(tex)$$\n" : "$\(tex)$"
        }
        if e.isHidden { return "" }
        switch e.tag {
        case "br": return "\n"
        case "input": return ""
        case "img":
            let source = e.attributes["src"] ?? ""
            guard source.matches(#"(?i)^https?://"#) else { return "" }
            structured = true
            return "![\((e.attributes["alt"] ?? "").replacing(#"[\[\]\n]"#, " ").trimmed)](\(address(source)))"
        case "code", "tt", "samp":
            let code = e.raw.replacing(#"[\s\x{a0}]+"#, " ").trimmed
            guard !code.isEmpty else { return "" }
            structured = true
            let marks = String(repeating: "`", count: longestRun(of: code) + 1)
            return code.hasPrefix("`") || code.hasSuffix("`") ? "\(marks) \(code) \(marks)" : marks + code + marks
        case "a":
            let href = e.attributes["href"] ?? "", before = structured, words = inline(e.children)
            guard href.matches(#"(?i)^(?:https?://|mailto:|folio:)"#), !words.isBlank else { return words }
            if words.trimmed == href { structured = before; return words }
            structured = true
            let (lead, text, tail) = words.parts
            return "\(lead)[\(bracketed(text.replacing(#"\n+"#, " ")))](\(address(href)))\(tail)"
        case "sub", "sup", "u", "ins", "kbd", "mark":
            let inner = inline(e.children)
            guard !inner.isBlank, !inner.matches(#"[<>\n]"#) else { return inner }
            structured = true
            if e.tag == "mark" { return "==\(inner.trimmed)==" }
            let tag = e.tag == "ins" ? "u" : e.tag
            return "<\(tag)>\(inner)</\(tag)>"
        default: break
        }
        let weight = e.style("font-weight"), number = Int(weight.prefix { $0.isNumber }) ?? 0, light = weight == "normal" || (number > 0 && number < 600)
        let slant = e.style("font-style")
        let bold = (["b", "strong"].contains(e.tag) && !light) || weight == "bold" || number >= 600
        let italic = (["i", "em", "cite", "dfn", "var"].contains(e.tag) && slant != "normal") || slant == "italic" || slant == "oblique"
        let strike = ["s", "del", "strike"].contains(e.tag) || (e.style("text-decoration") + e.style("text-decoration-line")).contains("line-through")
        let old = look, stars = (bold && !old.bold ? "**" : "") + (italic && !old.italic ? "*" : ""), waves = strike && !old.strike ? "~~" : ""
        look = Look(bold: old.bold || bold, italic: old.italic || italic, strike: old.strike || strike)
        let inner = e.isBlock ? blocks(e.children).map(\.text).joined(separator: "\n") : inline(e.children)
        look = old
        guard !(waves + stars).isEmpty, !inner.isBlank else { return inner }
        structured = true
        // The symbols are next to what they mark, line by line.
        return inner.components(separatedBy: "\n").map { line in
            let (lead, text, tail) = line.parts
            return text.isEmpty ? line : lead + waves + stars + text + stars + waves + tail
        }.joined(separator: "\n")
    }

    private func longestRun(of code: String) -> Int {
        var longest = 0, run = 0
        for character in code { run = character == "`" ? run + 1 : 0; longest = max(longest, run) }
        return longest
    }

    /// Brackets that are not in pairs would end a link's words.
    private func bracketed(_ text: String) -> String {
        guard !text.matches(#"\[[^\[\]]*\]"#) else { return text }
        return text.replacing(#"([\[\]])"#, #"\\$1"#)
    }

    private func address(_ url: String) -> String { url.trimmed.replacing(#"\s"#, "%20").replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29") }

    /// The lines of what is in a line: trimmed, and without empty ones at the ends.
    private func lines(_ text: String) -> String { text.components(separatedBy: "\n").map { $0.replacing(" {2,}", " ").trimmed }.joined(separator: "\n").replacing(#"\n{2,}"#, "\n").trimmed }

    func blocks(_ nodes: [Element.Node]) -> [Piece] {
        var out: [Piece] = [], run: [Element.Node] = []
        func flush() {
            let text = lines(inline(run))
            run = []
            if !text.isEmpty { out.append(Piece(text: text)) }
        }
        for node in nodes {
            // An element of a line that holds blocks (an <a> or a <span> around paragraphs, Google Docs' <b>) is looked into.
            guard case .element(let e) = node, e.isBlock || (formula(e) == nil && e.find(\.isBlock) != nil) else { run.append(node); continue }
            flush()
            if !e.isHidden { out += block(e) }
        }
        flush()
        return out
    }

    private func block(_ e: Element) -> [Piece] {
        if let level = e.tag.groups("^h([1-6])$")?[1].flatMap({ Int($0) }) {
            let old = look
            look.bold = true
            let text = lines(inline(e.children)).replacingOccurrences(of: "\n", with: " ")
            look = old
            guard !text.isEmpty else { return [] }
            structured = true
            return [Piece(text: String(repeating: "#", count: level) + " " + text)]
        }
        switch e.tag {
        case "hr": structured = true; return [Piece(text: "---")]
        case "pre": return code(e)
        case "ul", "ol": return list(e, 0)
        case "li": return list(Element("ul", [:], [.element(e)]), 0)
        case "table": return table(e)
        case "blockquote":
            let inner = Self.joined(blocks(e.children))
            guard !inner.isEmpty else { return [] }
            structured = true
            return [Piece(text: inner.components(separatedBy: "\n").map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n"))]
        default: break
        }
        let pieces = blocks(e.children)
        if let level = (e.attributes["style"] ?? "").groups(#"(?i)mso-list:[^;]*?level(\d)"#)?[1].flatMap({ Int($0) }), pieces.count == 1,
           // A list as Word writes it: paragraphs that begin with their mark.
           let m = pieces[0].text.groups(#"^(?:([·•o§\x{f0b7}\x{f0a7}*-])|(\d{1,9})[.)、])\s+([\s\S]+)$"#), let text = m[3] {
            structured = true
            return [Piece(text: String(repeating: "  ", count: level - 1) + (m[2].map { $0 + ". " } ?? "- ") + text.replacingOccurrences(of: "\n", with: " "), line: true)]
        }
        if pieces.isEmpty { return e.tag == "div" && e.raw.contains("\n") && e.raw.isBlank ? [Piece(text: "", line: true)] : [] }
        // <div>one line</div><div>the next</div>
        return e.tag == "div" && pieces.count == 1 && e.find { $0.tag == "p" } == nil && !pieces[0].text.matches(#"^(?:[#>|`]|[-*\d])"#) ? [Piece(text: pieces[0].text, line: true)] : pieces
    }

    private func code(_ e: Element) -> [Piece] {
        let text = e.raw.replacing(#"\r\n?"#, "\n").replacingOccurrences(of: "\u{a0}", with: " ").replacing(#"^\n"#, "").replacing(#"\s+$"#, "")
        guard !text.isBlank else { return [] }
        structured = true
        let classes = (e.attributes["class"] ?? "") + " " + (e.find { $0.tag == "code" }?.attributes["class"] ?? "")
        let language = classes.groups(#"(?:^|\s)(?:language|lang|highlight-source)-([\w+#-]+)"#)?[1] ?? "", run = longestRun(of: text)
        let fence = String(repeating: "`", count: run >= 3 ? run + 1 : 3)
        return [Piece(text: "\(fence)\(language)\n\(text)\n\(fence)")]
    }

    private func list(_ e: Element, _ indent: Int) -> [Piece] {
        var number = Int(e.attributes["start"] ?? "") ?? 1, out: [String] = []
        if number == 0 { number = 1 }
        func isList(_ x: Element) -> Bool { x.tag == "ul" || x.tag == "ol" }
        for child in e.elements {
            // A list right inside a list, as some editors write them.
            if isList(child) { out += list(child, indent + 2).map(\.text); continue }
            guard child.tag == "li" else { continue }
            var mark = "- "
            if e.tag == "ol" { mark = "\(number). "; number += 1 }
            let inside = indent + mark.count, box = child.find { $0.tag == "input" && $0.attributes["type"] == "checkbox" }
            var own: [Element.Node] = [], below: [String] = []
            for node in child.elements.count == 1 && child.elements[0].tag == "div" ? child.elements[0].children : child.children {
                if case .element(let x) = node, isList(x) { below += list(x, inside).map(\.text) } else { own.append(node) }
            }
            let text = Self.joined(blocks(own)).components(separatedBy: "\n")
            out.append(String(repeating: " ", count: indent) + mark + (box.map { $0.attributes["checked"] != nil ? "[x] " : "[ ] " } ?? "") + text[0])
            out += text.dropFirst().map { $0.isEmpty ? "" : String(repeating: " ", count: inside) + $0 }
            out += below
        }
        guard !out.isEmpty else { return [] }
        structured = true
        return [Piece(text: out.joined(separator: "\n"))]
    }

    private func table(_ e: Element) -> [Piece] {
        var rows: [Element] = []
        func collect(_ x: Element) { for c in x.elements { if c.tag == "tr" { rows.append(c) } else if c.tag != "table" { collect(c) } } }
        collect(e)
        let cells = rows.map { $0.elements.filter { $0.tag == "td" || $0.tag == "th" } }, width = cells.map { $0.reduce(0) { $0 + $1.span } }.max() ?? 0
        // One that only lays a page out.
        if width < 2 || e.find({ $0.tag == "table" }) != nil { return cells.joined().flatMap { blocks($0.children) } }
        let written = cells.map { row -> String in
            let old = look
            var out: [String] = []
            for cell in row {
                look = old
                if cell.tag == "th" { look.bold = true }
                out.append(blocks(cell.children).map(\.text).joined(separator: "\n").replacing(#"\n+"#, "<br>").replacingOccurrences(of: "|", with: "\\|"))
                out += Array(repeating: "", count: cell.span - 1)
            }
            look = old
            out += Array(repeating: "", count: width - out.count)
            return "| " + out.joined(separator: " | ") + " |"
        }
        var marks: [String] = cells[0].flatMap { cell -> [String] in
            let align = cell.attributes["align"]?.lowercased() ?? "", side = align.isEmpty ? cell.style("text-align") : align
            return Array(repeating: side == "center" ? ":---:" : side == "right" ? "---:" : "---", count: cell.span)
        }
        marks += Array(repeating: "---", count: width - marks.count)
        structured = true
        return [Piece(text: ([written[0], "| " + marks.joined(separator: " | ") + " |"] + written.dropFirst()).joined(separator: "\n"))]
    }

    static func joined(_ pieces: [Piece]) -> String {
        var out = ""
        for (k, piece) in pieces.enumerated() { out += (k > 0 ? (piece.line && pieces[k - 1].line ? "\n" : "\n\n") : "") + piece.text }
        return out.replacing(#"\n{3,}"#, "\n\n").replacing(#"^\n+|\n+$"#, "")
    }
}
