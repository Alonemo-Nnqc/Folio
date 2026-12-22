import AppKit
import FolioCore
import UniformTypeIdentifiers

/// What comes into a document other than by typing: pictures (kept in the library's Images folder), footnotes, and what is
/// pasted from pages and other programs.
extension MarkdownTextView {
    private var text: NSString { string as NSString }

    /// Where a line ends, without its line break.
    func ending(_ line: NSRange) -> Int {
        let end = NSMaxRange(line)
        return line.length > 0 && text.character(at: end - 1) == 10 ? end - 1 : end
    }

    /// Text at the selection, on lines of its own when it is more than words in a line.
    func insertMarkdown(_ markdown: String, alone: Bool? = nil) {
        let alone = alone ?? (markdown.range(of: #"\n|^(?:#{1,6} |[-*+] |\d+\. |> |\||```|---$|\$\$|!\[)"#, options: .regularExpression) != nil)
        let range = selectedRange()
        var lead = "", tail = ""
        if alone {
            let line = MarkdownLine(in: text, at: range.location), whole = text.paragraphRange(for: range), end = ending(whole)
            func isBlank(_ at: Int) -> Bool { text.substring(with: text.paragraphRange(for: NSRange(location: at, length: 0))).allSatisfy(\.isWhitespace) }
            if range.location > line.textStart { lead = "\n\n" } else if whole.location > 0, line.isEmpty, line.textStart == line.content.location, !isBlank(whole.location - 1) { lead = "\n" }
            if NSMaxRange(range) < end { tail = "\n\n" } else if NSMaxRange(whole) < text.length, !isBlank(NSMaxRange(whole)) { tail = "\n" }
        }
        breakUndoCoalescing()
        replace(range, with: lead + markdown + tail)
        setSelectedRange(NSRange(location: range.location + ((lead + markdown) as NSString).length, length: 0))
        scrollRangeToVisible(selectedRange())
    }

    // MARK: Footnotes

    /// A footnote at the caret: its number, and its line at the end of the document, where the caret goes.
    func insertNote() {
        let at = NSMaxRange(selectedRange()), notes = structure.passages.definitions.filter(\.isNote)
        let marks = try! NSRegularExpression(pattern: #"\[\^(\d+)\]"#)
        let used = Set(marks.matches(in: string, range: NSRange(location: 0, length: text.length)).compactMap { Int(text.substring(with: $0.range(at: 1))) })
        let number = (1...).first { !used.contains($0) }!
        var end = text.length
        while end > at, let last = UnicodeScalar(text.character(at: end - 1)), CharacterSet.whitespacesAndNewlines.contains(last) { end -= 1 }
        // Next to the other footnotes, when they are the last thing in it.
        let lead = notes.contains { NSMaxRange($0.line) >= end } ? "\n" : "\n\n"
        let mark = "[^\(number)]", note = "\(lead)[^\(number)]: "
        breakUndoCoalescing()
        replace(NSRange(location: end, length: text.length - end), with: note)
        replace(NSRange(location: at, length: 0), with: mark)
        window?.makeFirstResponder(self)
        setSelectedRange(NSRange(location: text.length, length: 0))
        scrollRangeToVisible(selectedRange())
    }

    /// Where a footnote is explained, or first named (`MarkdownStyler.noteLink`).
    func goToNote(_ link: URL) {
        let parts = link.absoluteString.split(separator: ":", maxSplits: 1).last?.split(separator: "/", maxSplits: 1) ?? []
        guard parts.count == 2, let name = parts[1].removingPercentEncoding, let note = structure.passages.definitions.first(where: { $0.isNote && $0.name == name }) else { return }
        var at = NSMaxRange(note.said)
        if parts[0] == "back" {
            let marks = try! NSRegularExpression(pattern: #"\[\^([^\s\[\]^]+)\](?!:)"#)
            guard let mark = marks.matches(in: string, range: NSRange(location: 0, length: text.length))
                .first(where: { MarkdownInline.References.name(text.substring(with: $0.range(at: 1))) == name }) else { return }
            at = NSMaxRange(mark.range)
        }
        window?.makeFirstResponder(self)
        setSelectedRange(NSRange(location: min(at, text.length), length: 0))
        scrollRangeToVisible(selectedRange())
        showFindIndicator(for: text.paragraphRange(for: selectedRange()))
    }

    // MARK: Pictures

    func pickPictures() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { [weak self] answer in
            if answer == .OK { self?.insert(pictures: panel.urls.compactMap(MarkdownPictures.taken(from:))) }
        }
    }

    private func insert(pictures: [(data: Data, type: String)]) {
        guard let model = AppDelegate.shared.model else { return }
        var addresses: [String] = []
        for picture in pictures {
            model.perform(String(localized: "无法添加图片")) { addresses.append(try model.library.savePicture(picture.data, type: picture.type)) }
        }
        if !addresses.isEmpty { insertMarkdown(addresses.map { "![](\($0))" }.joined(separator: "\n\n"), alone: true) }
    }

    // MARK: Pasting

    /// What is copied from a page stays what it is, a picture comes in as one. False: it is pasted as text.
    func pasteRich(from pasteboard: NSPasteboard) -> Bool {
        let at = selectedRange().location
        guard isEditable, structure.code(at: at) == nil, structure.table(at: at) == nil else { return false }
        if styler.preferences.pastesFormats, let html = pasteboard.string(forType: .html), pasteboard.string(forType: .string)?.contains(where: { !$0.isWhitespace }) ?? false,
           let markdown = HTMLMarkdown.markdown(of: html) {
            insertMarkdown(markdown)
            return true
        }
        let pictures = MarkdownPictures.taken(from: pasteboard)
        insert(pictures: pictures)
        return !pictures.isEmpty
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        // A picture alone is nothing a text view would take.
        if item.action == #selector(paste(_:)), isEditable, NSPasteboard.general.availableType(from: [.png, .tiff, .fileURL, .init("public.jpeg")]) != nil { return true }
        return super.validateUserInterfaceItem(item)
    }
}
