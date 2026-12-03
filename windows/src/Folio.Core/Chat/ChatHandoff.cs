namespace Folio.Core.Chat;

/// <summary>Port of macos/.../FolioChat/ChatHandoff.swift (CHAT-16): what an agent is told when a chat moves to it —
/// the turns it has not seen, as plain text before the user's new message. Questions and answers only (no tool calls or
/// thinking); the papers are in the working folder. When long, the newest turns stay whole, older ones keep their start.</summary>
public static class ChatHandoff
{
    public const int Limit = 30_000;
    const int Excerpt = 300;

    public static string Preface(IReadOnlyList<ChatMessage> messages, Func<ChatAuthor, string> name, int limit = Limit)
    {
        var entries = new List<(string Whole, string Short)>();
        foreach (var message in messages)
        {
            var text = message.PlainText.Trim();
            if (text.Length == 0) continue;
            var speaker = message.Role == "user" ? "User" : "Assistant" + (message.Author is { } a ? $" ({name(a)})" : "");
            var shortText = text.Length > Excerpt ? text[..Excerpt] + " […]" : text;
            entries.Add(($"{speaker}: {text}", $"{speaker}: {shortText}"));
        }
        if (entries.Count == 0) return "";
        // Newest first: whole while they fit, then shortened, then (rarely) left out.
        var kept = new List<string>();
        int size = 0;
        bool shortening = false;
        for (int i = entries.Count - 1; i >= 0; i--)
        {
            var entry = entries[i];
            if (!shortening && size + entry.Whole.Length <= limit)
            {
                kept.Add(entry.Whole);
                size += entry.Whole.Length;
                continue;
            }
            shortening = true;
            if (size + entry.Short.Length > limit) break;
            kept.Add(entry.Short);
            size += entry.Short.Length;
        }
        var omitted = entries.Count - kept.Count;
        var result = new System.Text.StringBuilder("<earlier-conversation>\nThis chat began with other assistants. Below is the part you have not seen, for reference only: "
            + "you did not write those answers, and you need not repeat them. The papers and files are in the working folder as before.\n\n");
        if (omitted > 0) result.Append($"[{omitted} earlier messages left out]\n\n");
        kept.Reverse();
        result.Append(string.Join("\n\n---\n\n", kept));
        result.Append("\n</earlier-conversation>\n\nThe user now says:\n\n");
        return result.ToString();
    }
}
