import Foundation

/// The full-text index and Chinese or Japanese. SQLite's tokenizer takes everything between two spaces or marks for one word:
/// of a sentence of Chinese only its first characters could be found. Its characters go into the index one by one, and what
/// is searched for is looked up as characters that follow each other. Windows does the same (FulltextTerms.cs): the two
/// share libraries.
enum FulltextTerms {
    /// Written without spaces between its words.
    static func isUnspaced(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3005, 0x3007, 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF: true
        default: false
        }
    }

    /// Text as it goes into the index: a space between a character of Chinese and the character or word beside it.
    static func indexed(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { isUnspaced($0) || isRadical($0) }) else { return text }
        var out = String.UnicodeScalarView(), last: Unicode.Scalar?
        for scalar in text.unicodeScalars {
            for scalar in isRadical(scalar) ? Array(String(scalar).precomposedStringWithCompatibilityMapping.unicodeScalars) : [scalar] {
                if let last, isUnspaced(last) || isUnspaced(scalar), isWordy(last), isWordy(scalar) { out.append(" ") }
                out.append(scalar)
                last = scalar
            }
        }
        return String(out)
    }

    /// What the index is asked for: words that begin as the words of `query` do, characters of Chinese in their order. Nil when
    /// it has only punctuation.
    static func expression(_ query: String, joinedBy joiner: String) -> String? {
        let terms = SearchMatcher.tokens(query).map(indexed).filter { $0.unicodeScalars.contains(where: isWordy) }
        return terms.isEmpty ? nil : terms.map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"*" }.joined(separator: joiner)
    }

    /// An excerpt from the index as it is read: no spaces inside Chinese.
    static func shown(_ excerpt: String) -> String {
        let unspaced = "\\u3000-\\u30FF\\u3400-\\u4DBF\\u4E00-\\u9FFF\\uF900-\\uFAFF\\uFF01-\\uFF65\\U00020000-\\U0003FFFF…"
        return excerpt.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?<=[\(unspaced)][«»]?)\\s(?=[«»]?[\(unspaced)])", with: "", options: .regularExpression)
    }

    /// A Kangxi radical, which some PDFs have for the character that looks the same.
    private static func isRadical(_ scalar: Unicode.Scalar) -> Bool { (0x2F00...0x2FD5).contains(scalar.value) }
    private static func isWordy(_ scalar: Unicode.Scalar) -> Bool { scalar.properties.isAlphabetic || scalar.properties.numericType != nil }
}
