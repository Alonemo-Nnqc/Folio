import Foundation

/// A note written in here while someone else (an agent, another window) wrote in it too: both changes are kept. The same
/// as on Windows (merge.ts); both run shared/markdown/merge-cases.json.
public enum TextMerge {
    /// `mine` and `theirs` both began as `base`. Where they changed the same words, `mine` stays.
    public static func merged(base: String, mine: String, theirs: String) -> String {
        if mine == base { return theirs }
        if theirs == base || theirs == mine { return mine }
        let from = Array(base.utf16)
        let (a, b) = (change(from, Array(mine.utf16)), change(from, Array(theirs.utf16)))
        func text(_ units: some Sequence<UInt16>) -> String { String(decoding: Array(units), as: UTF16.self) }
        let (first, second) = a.range.upperBound <= b.range.lowerBound ? (a, b) : (b, a)
        guard first.range.upperBound <= second.range.lowerBound else { return mine }
        var between = Array(from[first.range.upperBound..<second.range.lowerBound])
        // Both went on writing at the same place: on lines of their own.
        if first.range.isEmpty, first.range == second.range, let end = first.text.last, let start = second.text.first, end != 10, start != 10 { between = [10] }
        return text(from[..<first.range.lowerBound]) + text(first.text) + text(between) + text(second.text) + text(from[second.range.upperBound...])
    }

    /// The one stretch of `a` that is something else in `b`.
    public static func change(_ a: [UInt16], _ b: [UInt16]) -> (range: Range<Int>, text: ArraySlice<UInt16>) {
        let shorter = min(a.count, b.count)
        var head = 0, tail = 0
        while head < shorter, a[head] == b[head] { head += 1 }
        // Never between the two halves of one character.
        if head > 0, UTF16.isLeadSurrogate(a[head - 1]) { head -= 1 }
        while tail < shorter - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        if tail > 0, UTF16.isTrailSurrogate(a[a.count - tail]) { tail -= 1 }
        return (head..<(a.count - tail), b[head..<(b.count - tail)])
    }
}

/// The text of a file that may not be UTF-8: Chinese Windows editors save GBK, Notepad UTF-16. Read as UTF-8 regardless,
/// such a file would be saved back as question marks.
public enum TextFile {
    public static func decode(_ data: Data) -> String {
        func text(_ data: Data) -> String? {
            if data.starts(with: [0xFF, 0xFE]) { return String(data: data.dropFirst(2), encoding: .utf16LittleEndian) }
            if data.starts(with: [0xFE, 0xFF]) { return String(data: data.dropFirst(2), encoding: .utf16BigEndian) }
            if let text = String(data: data, encoding: .utf8) { return text }
            let chinese = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
            return String(data: data, encoding: String.Encoding(rawValue: chinese))
        }
        let found = text(data) ?? String(decoding: data, as: UTF8.self)
        return found.hasPrefix("\u{FEFF}") ? String(found.dropFirst()) : found
    }
}
