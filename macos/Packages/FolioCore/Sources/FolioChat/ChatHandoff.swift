import Foundation

/// What an agent is told when a chat moves to it (CHAT-16): the part of the conversation it has not seen — other
/// agents' turns — as plain text before the user's new message. Each agent's own session cannot be read by another,
/// but Folio keeps the whole conversation, and the working folder (papers, notes, skills) is the same for every agent.
///
/// Only questions and answers go along, not tool calls or thinking; papers are not repeated (they are in `context/`).
/// When it is long, the newest turns stay whole and older ones keep only their beginning. Port: Windows ChatHandoff.
public enum ChatHandoff {
    /// Characters of earlier conversation at most.
    public static let limit = 30_000
    /// What an older turn keeps of each side when everything does not fit.
    static let excerpt = 300

    /// The preface for `messages` (the turns the agent has not seen), or "" when there are none. `name` gives an
    /// author's name for the record ("Codex · gpt-5.2").
    public static func preface(_ messages: [ChatMessage], name: (ChatAuthor) -> String, limit: Int = limit) -> String {
        let entries = messages.compactMap { message -> (whole: String, short: String)? in
            let text = message.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let speaker = message.role == .user ? "User" : "Assistant" + (message.author.map { " (\(name($0)))" } ?? "")
            let short = text.count > excerpt ? String(text.prefix(excerpt)) + " […]" : text
            return ("\(speaker): \(text)", "\(speaker): \(short)")
        }
        guard !entries.isEmpty else { return "" }
        // Newest first: whole while they fit, then shortened, then (rarely) left out.
        var kept: [String] = []
        var size = 0
        var shortening = false
        for entry in entries.reversed() {
            if !shortening, size + entry.whole.count <= limit {
                kept.append(entry.whole)
                size += entry.whole.count
                continue
            }
            shortening = true
            guard size + entry.short.count <= limit else { break }
            kept.append(entry.short)
            size += entry.short.count
        }
        let omitted = entries.count - kept.count
        var text = "<earlier-conversation>\nThis chat began with other assistants. Below is the part you have not seen, for reference only: "
            + "you did not write those answers, and you need not repeat them. The papers and files are in the working folder as before.\n\n"
        if omitted > 0 { text += "[\(omitted) earlier messages left out]\n\n" }
        text += kept.reversed().joined(separator: "\n\n---\n\n")
        text += "\n</earlier-conversation>\n\nThe user now says:\n\n"
        return text
    }
}
