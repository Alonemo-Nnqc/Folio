import Foundation

/// What is being written in the message box.
public enum ChatDraft {
    /// The part of a draft that asks for a list: all of "/…" (actions, skills, commands), or the "@…" (papers) before the
    /// caret (UTF-16; nil: at the end) that is not an address's (a@b.org). As `trigger` in windows/web/src/chat/draft.ts.
    public static func trigger(in draft: String, caret: Int? = nil) -> Range<String.Index>? {
        if let command = draft.range(of: #"^/\S*$"#, options: .regularExpression) { return command }
        let end = caret.flatMap { Range(NSRange(location: 0, length: min($0, draft.utf16.count)), in: draft)?.upperBound } ?? draft.endIndex
        return draft.range(of: #"(?<![A-Za-z0-9._%+-])@[^\s@]*$"#, options: .regularExpression, range: draft.startIndex..<end)
    }

    /// `text` after what is already written, on a line of its own.
    public static func adding(_ text: String, to draft: String) -> String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text : draft + (draft.hasSuffix("\n") ? "" : "\n") + text
    }
}
