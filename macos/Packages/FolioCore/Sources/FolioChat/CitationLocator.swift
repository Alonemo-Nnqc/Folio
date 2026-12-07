import Foundation

/// Finds the words a citation quotes in a page's text (CHAT-08), however the PDF laid them out: line breaks,
/// hyphenation at the end of a line, ligatures (ﬁ), curly quotes and dashes, and the `[Table 2]` markers of Folio's
/// context files do not stop it. Letters and digits are compared, nothing else. When the whole quote is not there,
/// the longest stretch of its beginning or end that is (at least a few words) stands for it. Port: Windows
/// CitationLocator.cs.
public enum CitationLocator {
    /// The fewest letters and digits a partial match may have.
    static let shortest = 12

    /// The range of `quote` in `text` (UTF-16, as NSString and PDFKit count), or nil.
    public static func locate(_ quote: String, in text: String) -> NSRange? {
        let cleaned = quote.replacingOccurrences(of: #"^\s*\[(?:Table|Figure|Fig\.?|Equation|Eq\.?|Algorithm|Listing)[^\]]*\]\s*"#,
                                                 with: "", options: [.regularExpression, .caseInsensitive])
        let needle = normalized(cleaned).map(\.unit)
        guard needle.count >= 4 else { return nil }
        let haystack = normalized(text)
        let units = haystack.map(\.unit)
        func range(_ start: Int, _ length: Int) -> NSRange {
            let from = haystack[start].offset
            let last = haystack[start + length - 1]
            return NSRange(location: from, length: last.offset + last.length - from)
        }
        if let start = firstIndex(of: needle[...], in: units) { return range(start, needle.count) }
        guard needle.count > shortest else { return nil }
        // Shorter and shorter runs from the start, then from the end: a word the PDF spells differently (a symbol, a
        // footnote mark) breaks a quote in two.
        var length = needle.count - 1
        while length >= shortest {
            if let start = firstIndex(of: needle[..<length], in: units) { return range(start, length) }
            if let start = firstIndex(of: needle[(needle.count - length)...], in: units) { return range(start, length) }
            length = length > 40 ? length * 3 / 4 : length - 4
        }
        return nil
    }

    /// Every place where `words` stand in `text` exactly (letters and digits compared, as above) — for a figure's
    /// labels, which are short and may also appear in the body text.
    public static func ranges(of words: String, in text: String) -> [NSRange] {
        let needle = normalized(words).map(\.unit)
        guard !needle.isEmpty else { return [] }
        let haystack = normalized(text)
        let units = haystack.map(\.unit)
        var found: [NSRange] = []
        var index = 0
        while index + needle.count <= units.count {
            if units[index] == needle[0], units[index..<(index + needle.count)].elementsEqual(needle) {
                let from = haystack[index].offset
                let last = haystack[index + needle.count - 1]
                found.append(NSRange(location: from, length: last.offset + last.length - from))
                index += needle.count
            } else {
                index += 1
            }
        }
        return found
    }

    /// The text's letters and digits, lowercased and with compatibility forms unfolded (ﬁ → fi), each with the place
    /// in the original it came from.
    static func normalized(_ text: String) -> [(unit: Unicode.Scalar, offset: Int, length: Int)] {
        var result: [(unit: Unicode.Scalar, offset: Int, length: Int)] = []
        var offset = 0
        for character in text {
            let length = character.utf16.count
            defer { offset += length }
            let folded = String(character).decomposedStringWithCompatibilityMapping.lowercased()
            for scalar in folded.unicodeScalars where scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                // Combining accents fold away: "é" and "e" match.
                if scalar.properties.generalCategory == .nonspacingMark { continue }
                result.append((scalar, offset, length))
            }
        }
        return result
    }

    private static func firstIndex(of needle: ArraySlice<Unicode.Scalar>, in haystack: [Unicode.Scalar]) -> Int? {
        guard let first = needle.first, needle.count <= haystack.count else { return nil }
        var index = 0
        let last = haystack.count - needle.count
        while index <= last {
            if haystack[index] == first, haystack[index..<(index + needle.count)].elementsEqual(needle) { return index }
            index += 1
        }
        return nil
    }
}
