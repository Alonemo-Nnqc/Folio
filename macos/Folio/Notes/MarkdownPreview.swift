import AppKit
import FolioCore
import Quartz

/// A Markdown document or note as Quick Look shows it: set as in the editor, read-only. The system's own Quick Look has no
/// preview of Markdown.
final class MarkdownPreviewItem: NSObject, QLPreviewItem {
    let url: URL
    let title: String

    private init(url: URL, title: String) { self.url = url; self.title = title }

    nonisolated var previewItemURL: URL! { url }
    nonisolated var previewItemTitle: String! { title }

    private static let folder = FileManager.default.temporaryDirectory.appending(path: "FolioPreview", directoryHint: .isDirectory)
    private static var made: [String: (text: String, item: MarkdownPreviewItem, preferences: MarkdownPreferences)] = [:]
    private static var count = 0

    /// `key`: the file's or the item's id. `base`: where pictures named in the text are.
    static func item(key: String, title: String, text: String, base: URL?) -> MarkdownPreviewItem? {
        if let known = made[key], known.text == text, known.item.title == title, known.preferences == .current { return known.item }
        // Another address for another text: Quick Look remembers what it drew.
        let url = folder.appending(path: "\(key)-\(count).html")
        count += 1
        do {
            if made.isEmpty { try? FileManager.default.removeItem(at: folder) }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(MarkdownHTML.page(text, title: title, base: base).utf8).write(to: url)
        } catch { return nil }
        let item = MarkdownPreviewItem(url: url, title: title)
        made[key] = (text, item, .current)
        return item
    }
}

/// Markdown as HTML, line by line as the editor sets it (a line break is a line break, a quote ends where its symbol does).
enum MarkdownHTML {
    static func page(_ text: String, title: String, base: URL? = nil) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><meta name="color-scheme" content="light dark"><title>\(escape(title))</title>
        <style>\(css())</style></head><body><main>\(body(text, base: base))</main></body></html>
        """
    }

    // MARK: Lines

    static func body(_ source: String, base: URL? = nil) -> String {
        let text = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") as NSString
        let structure = MarkdownStructure(text), codes = structure.codes, tables = structure.tables, maths = structure.maths
        let passages = structure.passages, references = passages.references
        var html = "", quotes = 0, location = 0
        func quote(_ depth: Int) {
            if depth > quotes { html += String(repeating: "<blockquote>", count: depth - quotes) }
            if depth < quotes { html += String(repeating: "</blockquote>", count: quotes - depth) }
            quotes = depth
        }
        while location < text.length {
            if let code = codes.first(where: { $0.range.location == location }) {
                quote(0)
                html += self.code(code, in: text)
                location = NSMaxRange(code.range)
                continue
            }
            if let table = tables.first(where: { $0.range.location == location }) {
                quote(0)
                html += self.table(table.table, base, references)
                location = NSMaxRange(table.range)
                continue
            }
            if let range = maths.first(where: { $0.location == location }), let formula = formula(MarkdownMath.source(ofBlock: range, in: text), display: true) {
                quote(0)
                html += "<div class=\"formula\">\(formula)</div>"
                location = NSMaxRange(range)
                continue
            }
            if let heading = passages.headings.first(where: { $0.range.location == location }) {
                quote(0)
                html += "<h\(heading.level)>\(inline(text.substring(with: heading.text).trimmingCharacters(in: .newlines), base, references))</h\(heading.level)>"
                location = NSMaxRange(heading.range)
                continue
            }
            if let range = passages.indented.first(where: { $0.location == location }) {
                quote(0)
                let source = text.substring(with: range).trimmingCharacters(in: .newlines).replacingOccurrences(of: #"(?m)^(?: {4}| {0,3}\t)"#, with: "", options: .regularExpression)
                html += "<pre><code>\(escape(source))</code></pre>"
                location = NSMaxRange(range)
                continue
            }
            if let definition = passages.definitions.first(where: { $0.line.location == location }) {
                quote(0)
                if definition.isNote { html += "<p class=\"note\"><sup>\(escape(definition.name))</sup> \(inline(definition.target, base, references))</p>" }
                location = NSMaxRange(definition.line)
                continue
            }
            let line = MarkdownLine(in: text, at: location), whole = text.paragraphRange(for: NSRange(location: location, length: 0))
            let end = line.trail.length > 0 ? line.trail.location : NSMaxRange(line.content)
            let own = MarkdownMath.formula(ofLine: text.substring(with: whole)).flatMap { formula($0, display: true) }
            let source = text.substring(with: NSRange(location: line.textStart, length: max(end - line.textStart, 0)))
            let content = own ?? image(source, base, references) ?? inline(source, base, references, breaks: true)
            quote(line.kind == .rule ? 0 : line.quoteDepth)
            switch line.kind {
            case .rule: html += "<hr>"
            case .heading(let level): html += "<h\(level)>\(content)</h\(level)>"
            case .bullet, .numbered, .task, .continuation:
                let level = MarkdownLine.level(of: line, in: text)
                var mark = "", kind = ""
                switch line.kind {
                case .bullet: mark = ["•", "◦", "▪"][level % 3]
                case .numbered: mark = escape(text.substring(with: line.marker))
                case .task(let done): mark = done ? "☑" : "☐"; kind = done ? " done" : ""
                default: break
                }
                html += "<div class=\"item\(kind)\" style=\"--level:\(level)\"><span class=\"mark\">\(mark)</span><span>\(content)</span></div>"
            case .text where own != nil: html += "<div class=\"formula\">\(content)</div>"
            case .text: html += content.trimmingCharacters(in: .whitespaces).isEmpty ? "<div class=\"blank\"></div>" : "<p>\(content)</p>"
            }
            let next = NSMaxRange(whole)
            if next <= location { break }
            location = next
        }
        quote(0)
        return html
    }

    private static func code(_ code: MarkdownCode, in text: NSString) -> String {
        let source = code.isClosed ? text.substring(with: code.text) : text.substring(with: code.body)
        var html = ""
        if let language = code.language(in: text).id {
            let string = source as NSString
            var at = 0
            for token in CodeHighlighter.shared.tokens(source, language: language) where token.range.location >= at && NSMaxRange(token.range) <= string.length {
                html += escape(string.substring(with: NSRange(location: at, length: token.range.location - at)))
                html += "<span class=\"t-\(escape(token.kind))\">\(escape(string.substring(with: token.range)))</span>"
                at = NSMaxRange(token.range)
            }
            html += escape(string.substring(from: at))
        } else { html = escape(source) }
        return "<pre><code>\(html)</code></pre>"
    }

    /// A line that is a picture.
    private static func image(_ line: String, _ base: URL?, _ references: MarkdownInline.References) -> String? {
        guard let picture = MarkdownPicture(line: line, references: references), let source = self.picture(picture.target, base) else { return nil }
        return "<img src=\"\(source)\" alt=\"\(escape(picture.words))\"\(picture.width.map { " width=\"\(Int($0))\"" } ?? "")>"
    }

    private static func table(_ table: MarkdownTable, _ base: URL?, _ references: MarkdownInline.References) -> String {
        func row(_ cells: [String], _ tag: String) -> String {
            "<tr>" + zip(cells, table.alignments).map { cell, alignment in
                let style = switch alignment { case .none: ""; case .left: " style=\"text-align:left\""; case .center: " style=\"text-align:center\""; case .right: " style=\"text-align:right\"" }
                return "<\(tag)\(style)>\(cell.components(separatedBy: "\n").map { inline($0, base, references) }.joined(separator: "<br>"))</\(tag)>"
            }.joined() + "</tr>"
        }
        guard let head = table.rows.first else { return "" }
        return "<div class=\"table\"><table><thead>\(row(head, "th"))</thead><tbody>\(table.rows.dropFirst().map { row($0, "td") }.joined())</tbody></table></div>"
    }

    // MARK: In a line

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// The tags around what a span marks.
    private static func tags(_ span: MarkdownInline.Span) -> (open: String, close: String)? {
        switch span.kind {
        case .code: return ("<code>", "</code>")
        case .key: return ("<kbd>", "</kbd>")
        case .bold: return ("<strong>", "</strong>")
        case .italic: return ("<em>", "</em>")
        case .boldItalic: return ("<strong><em>", "</em></strong>")
        case .strike: return ("<del>", "</del>")
        case .mark: return ("<mark>", "</mark>")
        case .sub: return ("<sub>", "</sub>")
        case .sup: return ("<sup>", "</sup>")
        case .underline: return ("<u>", "</u>")
        case .link, .image, .url:
            guard let target = span.target, ["http", "https", "mailto", "folio"].contains(URL(string: target)?.scheme?.lowercased() ?? "") else { return nil }
            return ("<a href=\"\(escape(target))\">", "</a>")
        case .footnote: return ("<sup class=\"ref\">", "</sup>")
        case .math, .escape, .break: return nil
        }
    }

    /// The inside of a line, by the editor's own rules: each stretch between two edges with the tags of the spans around it.
    static func inline(_ source: String, _ base: URL? = nil, _ references: MarkdownInline.References? = nil, breaks: Bool = false) -> String {
        let string = source as NSString, spans = MarkdownInline.spans(in: source, references: references, breaks: breaks)
        func text(_ range: NSRange) -> String { escape(string.substring(with: range)).replacingOccurrences(of: #"(?i)&lt;br\s*/?&gt;"#, with: "<br>", options: .regularExpression) }
        guard !spans.isEmpty else { return text(NSRange(location: 0, length: string.length)) }
        let edges = Set([0, string.length] + spans.flatMap { [$0.range.location, $0.inner.location, NSMaxRange($0.inner), NSMaxRange($0.range)] }).sorted()
        var html = "", open: [MarkdownInline.Span] = []
        func close(to count: Int) { while open.count > count { html += tags(open.removeLast())?.close ?? "" } }
        func holds(_ outer: NSRange, _ part: NSRange) -> Bool { part.location >= outer.location && NSMaxRange(part) <= NSMaxRange(outer) }
        for (from, to) in zip(edges, edges.dropFirst()) {
            let part = NSRange(location: from, length: to - from)
            // A formula and a picture stand for their whole source, at its beginning.
            let whole = spans.first { ($0.kind == .math || $0.kind == .image) && holds($0.range, part) }
            var drawn: String?
            if let whole {
                if whole.kind == .math { drawn = formula(string.substring(with: whole.inner), display: false) ?? text(whole.range) }
                else if let image = picture(whole.target ?? "", base) { drawn = "<img src=\"\(image)\" alt=\"\(escape(string.substring(with: whole.inner)))\">" }
                if drawn != nil, from != whole.range.location { continue }
            }
            if drawn == nil, spans.contains(where: { holds($0.opening, part) || holds($0.closing, part) }) { continue }
            let around = spans.filter { $0 != whole && holds($0.inner, part) }
            close(to: zip(open, around).prefix { $0 == $1 }.count)
            for span in around.dropFirst(open.count) { html += tags(span)?.open ?? ""; open.append(span) }
            html += drawn ?? text(part)
        }
        close(to: 0)
        return html
    }

    /// A formula as a picture (Quick Look runs no script that could set it), black: turned light where the page is dark.
    private static func formula(_ tex: String, display: Bool) -> String? {
        let fontSize = MarkdownPreferences.current.fontSize
        guard let run = MarkdownMath.run(tex, display: display, fontSize: round(fontSize * (display ? 1.15 : 1.05))) else { return nil }
        let size = run.image.size, scale = 3.0
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width * scale)), pixelsHigh: Int(ceil(size.height * scale)), bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        run.image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return nil }
        return "<img class=\"math\" width=\"\(Int(ceil(size.width)))\" height=\"\(Int(ceil(size.height)))\" alt=\"\(escape(tex))\" src=\"data:image/png;base64,\(data.base64EncodedString())\">"
    }

    /// A picture beside the document, in the page itself (Quick Look loads nothing else).
    private static func picture(_ path: String, _ base: URL?) -> String? {
        let types = ["png": "png", "jpg": "jpeg", "jpeg": "jpeg", "gif": "gif", "webp": "webp", "svg": "svg+xml"]
        if path.range(of: "^data:image/[a-z+.-]+[;,]", options: [.regularExpression, .caseInsensitive]) != nil { return escape(path) }
        guard !path.contains("://"), let base, let type = types[(path as NSString).pathExtension.lowercased()] else { return nil }
        let url = URL(fileURLWithPath: path.removingPercentEncoding ?? path, relativeTo: base)
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 20_000_000, let data = try? Data(contentsOf: url) else { return nil }
        return "data:image/\(type);base64,\(data.base64EncodedString())"
    }

    // MARK: The look

    private static func hex(_ color: NSColor, dark: Bool) -> String {
        var result = ""
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            let c = color.usingColorSpace(.sRGB) ?? .gray
            result = String(format: "#%02X%02X%02X", Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
        }
        return result
    }

    private static func tokens(_ dark: Bool) -> String {
        let kinds = ["keyword", "doctag", "selector-tag", "template-tag", "name", "tag", "string", "regexp", "char", "addition", "quote", "number", "literal", "symbol",
                     "bullet", "link", "comment", "deletion", "title", "section", "function", "built_in", "type", "class", "selector-class", "selector-id", "attr",
                     "attribute", "variable", "template-variable", "property", "meta"]
        return kinds.compactMap { kind in CodeHighlighter.color(of: kind).map { ".t-\(kind){color:\(hex($0, dark: dark))}" } }.joined()
    }

    private static func css() -> String {
        let p = MarkdownPreferences.current, styler = MarkdownStyler(fontSize: p.fontSize, preferences: p)
        let face = switch p.typeface { case .system: "-apple-system"; case .serif: "ui-serif"; case .rounded: "ui-rounded"; case .mono: "ui-monospace" }
        let headings = (1...4).map { "h\($0){font-size:\(Int(styler.headingFont($0).pointSize))px}" }.joined()
        return """
        :root{--text:#1d1d1f;--soft:#6e6e73;--line:rgba(0,0,0,.12);--fill:rgba(0,0,0,.045);--back:#fff;--link:#0a66d8;--code:\(hex(MarkdownStyler.codeColor, dark: false));--mark:rgba(255,214,10,.4)}
        *{box-sizing:border-box}html{background:var(--back)}
        body{margin:0;color:var(--text);font:\(p.fontSize)px/\(p.lineHeight) \(face),-apple-system,"PingFang SC",sans-serif;-webkit-font-smoothing:antialiased;overflow-wrap:break-word}
        main{max-width:\(p.readableWidth > 0 ? "\(Int(p.readableWidth) + 80)px" : "none");margin:0 auto;padding:36px 40px 56px}
        p{margin:0 0 \(p.paragraphSpacing)em}.blank{height:.8em}
        h1,h2,h3,h4,h5,h6{margin:.9em 0 .4em;line-height:1.3;font-weight:600}h1:first-child,h2:first-child,h3:first-child{margin-top:0}
        \(headings)h5,h6{font-size:1em}h1,h2{font-weight:700}
        blockquote{margin:.35em 0;padding:.05em 0 .05em 14px;border-left:3px solid var(--line);color:var(--soft)}blockquote>:last-child{margin-bottom:0}
        .item{display:flex;margin:0 0 \(p.paragraphSpacing * 0.5)em;padding-left:calc(var(--level)*1.65em)}.item>.mark{flex:none;width:1.65em;padding-right:.55em;text-align:right;color:var(--soft);white-space:nowrap}.item>span:last-child{min-width:0}
        .done>span:last-child{color:var(--soft);text-decoration:\(p.strikesDone ? "line-through" : "none")}
        hr{border:0;border-top:1px solid var(--line);margin:1.4em 0}
        code{font:\(p.codeScale)em ui-monospace,"SF Mono",Menlo,monospace;color:var(--code);background:var(--fill);border-radius:4px;padding:.12em .35em}
        pre{margin:.7em 0;padding:12px 14px;background:var(--fill);border-radius:8px;overflow-x:auto;line-height:1.5}pre code{color:inherit;background:none;padding:0;white-space:pre}
        .table{margin:.7em 0;overflow-x:auto}table{border-collapse:collapse;font-size:.95em}th,td{border:1px solid var(--line);padding:6px 12px;text-align:left;vertical-align:top}th{background:var(--fill);font-weight:600}
        a{color:var(--link);text-decoration:none}mark{background:var(--mark);color:inherit;border-radius:3px;padding:.05em .15em}img{max-width:100%;border-radius:6px}
        .note{color:var(--soft);font-size:.92em}.note sup,.ref{color:var(--link);font-weight:500}
        img.math{vertical-align:middle;border-radius:0}.formula{text-align:center;margin:.6em 0}sub,sup{font-size:.72em;line-height:0}
        kbd{font:\(p.codeScale)em ui-monospace,"SF Mono",Menlo,monospace;background:var(--fill);border-radius:4px;padding:.12em .4em}
        \(tokens(false))
        @media (prefers-color-scheme:dark){:root{--text:#f2f2f4;--soft:#a1a1a6;--line:rgba(255,255,255,.16);--fill:rgba(255,255,255,.07);--back:#1e1e1e;--link:#5aa9ff;--code:\(hex(MarkdownStyler.codeColor, dark: true));--mark:rgba(255,214,10,.3)}img.math{filter:invert(1)}\(tokens(true))}
        """
    }
}
