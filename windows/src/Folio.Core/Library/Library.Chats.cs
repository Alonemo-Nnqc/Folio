using Microsoft.Data.Sqlite;
using static Folio.Core.AppDatabase;

namespace Folio.Core;

// Port of macos/.../FolioCore/Library/Library+Chats.swift: reading chats (CHAT-06, CHAT-15), in the tables of the
// v1.7-chat migration both apps register.

public sealed record ChatConversationRecord(string Id, string Title, string Agent, string? Model, string? Effort, string? SessionId,
                                            DateTime DateCreated, DateTime DateModified)
{
    public static ChatConversationRecord New(string agent, string? model = null, string? effort = null) =>
        new(Guid.NewGuid().ToString().ToUpperInvariant(), "", agent, model, effort, null, DateTime.UtcNow, DateTime.UtcNow);
}

/// <summary>item, group, tag, annotations, note, selection, file, url</summary>
public sealed record ChatContextRecord(string ConversationId, int Position, string Kind, string Ref, string Label);

/// <summary>One message; an answer records who wrote it (CHAT-16): the agent, model and level.</summary>
public sealed record ChatMessageRecord(string Id, string ConversationId, int Position, string Role, string Content, DateTime DateCreated,
                                       string? Agent = null, string? Model = null, string? Effort = null);

/// <summary>An agent that took part in a chat (CHAT-16): its own session, and how many messages it has seen.</summary>
public sealed record ChatAgentSessionRecord(string ConversationId, string Agent, string? SessionId, int SeenPosition);

/// <summary>A chat for the history; Agents: those that answered, in the order they joined (the chat's own when none has).</summary>
public sealed record ChatConversationSummary(ChatConversationRecord Conversation, List<ChatContextRecord> Context, List<string> Agents);

public sealed partial class Library
{
    static ChatConversationRecord ReadConversation(SqliteDataReader r) => new(
        Str(r, "id")!, Str(r, "title") ?? "", Str(r, "agent")!, Str(r, "model"), Str(r, "effort"), Str(r, "sessionId"),
        Date(r, "dateCreated") ?? DateTime.UtcNow, Date(r, "dateModified") ?? DateTime.UtcNow);

    static ChatContextRecord ReadContext(SqliteDataReader r) => new(
        Str(r, "conversationId")!, (int)(Long(r, "position") ?? 0), Str(r, "kind")!, Str(r, "ref")!, Str(r, "label") ?? "");

    public ChatConversationRecord? ChatConversation(string id) =>
        Database.Read(c => Query(c, null, "SELECT * FROM chatConversation WHERE id = ?", ReadConversation, id).FirstOrDefault());

    /// <summary>Chats about an item, latest first (a chat with several papers appears under each).</summary>
    public List<ChatConversationSummary> ChatConversationsAbout(string itemId) => Database.Read(c => Summaries(c, Query(c, null, """
        SELECT c.* FROM chatConversation c
        WHERE EXISTS (SELECT 1 FROM chatContext x WHERE x.conversationId = c.id AND x.kind = 'item' AND x.ref = ?)
        ORDER BY c.dateModified DESC
        """, ReadConversation, itemId)));

    /// <summary>Every chat, latest first; with a query, those whose title or messages contain it.</summary>
    public List<ChatConversationSummary> ChatConversations(string? query = null, int limit = 500) => Database.Read(c =>
    {
        var text = query?.Trim() ?? "";
        if (text.Length == 0)
            return Summaries(c, Query(c, null, "SELECT * FROM chatConversation ORDER BY dateModified DESC LIMIT ?", ReadConversation, limit));
        var pattern = "%" + text.Replace("\\", "\\\\").Replace("%", "\\%").Replace("_", "\\_") + "%";
        return Summaries(c, Query(c, null, """
            SELECT c.* FROM chatConversation c
            WHERE c.title LIKE ? ESCAPE '\'
               OR EXISTS (SELECT 1 FROM chatMessage m WHERE m.conversationId = c.id AND m.content LIKE ? ESCAPE '\')
            ORDER BY c.dateModified DESC LIMIT ?
            """, ReadConversation, pattern, pattern, limit));
    });

    static List<ChatConversationSummary> Summaries(SqliteConnection c, List<ChatConversationRecord> conversations)
    {
        if (conversations.Count == 0) return [];
        var ids = conversations.Select(x => x.Id).ToList();
        var contexts = Query(c, null, $"SELECT * FROM chatContext WHERE conversationId IN ({Placeholders(ids.Count)}) ORDER BY position", ReadContext, [.. ids]);
        var byConversation = contexts.GroupBy(x => x.ConversationId).ToDictionary(g => g.Key, g => g.ToList());
        var agents = Query(c, null, $"""
            SELECT conversationId, agent FROM chatMessage
            WHERE role = 'assistant' AND agent IS NOT NULL AND conversationId IN ({Placeholders(ids.Count)})
            GROUP BY conversationId, agent ORDER BY MIN(position)
            """, r => (Conversation: Str(r, "conversationId")!, Agent: Str(r, "agent")!), [.. ids])
            .GroupBy(x => x.Conversation).ToDictionary(g => g.Key, g => g.Select(x => x.Agent).ToList());
        return conversations.Select(x => new ChatConversationSummary(x, byConversation.GetValueOrDefault(x.Id) ?? [],
                                                                       agents.GetValueOrDefault(x.Id) ?? [x.Agent])).ToList();
    }

    public void SaveChatConversation(ChatConversationRecord x) => Database.Write((c, tx) => Exec(c, tx, """
        INSERT INTO chatConversation (id, title, agent, model, effort, sessionId, dateCreated, dateModified) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET title = excluded.title, agent = excluded.agent, model = excluded.model, effort = excluded.effort,
          sessionId = excluded.sessionId, dateModified = excluded.dateModified
        """, x.Id, x.Title, x.Agent, x.Model, x.Effort, x.SessionId, x.DateCreated, x.DateModified));

    public void DeleteChatConversation(string id) => Database.Write((c, tx) => Exec(c, tx, "DELETE FROM chatConversation WHERE id = ?", id));

    public void RenameChatConversation(string id, string title) => Database.Write((c, tx) => Exec(c, tx, "UPDATE chatConversation SET title = ? WHERE id = ?", title, id));

    public List<ChatContextRecord> ChatContext(string conversationId) =>
        Database.Read(c => Query(c, null, "SELECT * FROM chatContext WHERE conversationId = ? ORDER BY position", ReadContext, conversationId));

    /// <summary>Replaces the chat's context with these items, in order.</summary>
    public void SetChatContext(IReadOnlyList<(string Kind, string Ref, string Label)> items, string conversationId) => Database.Write((c, tx) =>
    {
        Exec(c, tx, "DELETE FROM chatContext WHERE conversationId = ?", conversationId);
        for (int i = 0; i < items.Count; i++)
            Exec(c, tx, "INSERT INTO chatContext (conversationId, position, kind, ref, label) VALUES (?, ?, ?, ?, ?)", conversationId, i, items[i].Kind, items[i].Ref, items[i].Label);
    });

    public List<ChatMessageRecord> ChatMessages(string conversationId) => Database.Read(c => Query(c, null,
        "SELECT * FROM chatMessage WHERE conversationId = ? ORDER BY position",
        r => new ChatMessageRecord(Str(r, "id")!, Str(r, "conversationId")!, (int)(Long(r, "position") ?? 0), Str(r, "role")!, Str(r, "content") ?? "",
                                   Date(r, "dateCreated") ?? DateTime.UtcNow, Str(r, "agent"), Str(r, "model"), Str(r, "effort")), conversationId));

    public List<ChatAgentSessionRecord> ChatAgentSessions(string conversationId) => Database.Read(c => Query(c, null,
        "SELECT * FROM chatAgentSession WHERE conversationId = ?",
        r => new ChatAgentSessionRecord(Str(r, "conversationId")!, Str(r, "agent")!, Str(r, "sessionId"), (int)(Long(r, "seenPosition") ?? 0)), conversationId));

    public void SaveChatAgentSession(ChatAgentSessionRecord x) => Database.Write((c, tx) => Exec(c, tx, """
        INSERT INTO chatAgentSession (conversationId, agent, sessionId, seenPosition) VALUES (?, ?, ?, ?)
        ON CONFLICT(conversationId, agent) DO UPDATE SET sessionId = excluded.sessionId, seenPosition = excluded.seenPosition
        """, x.ConversationId, x.Agent, x.SessionId, x.SeenPosition));

    /// <summary>Inserts or replaces a message and marks its chat as just used.</summary>
    public void SaveChatMessage(ChatMessageRecord m) => Database.Write((c, tx) =>
    {
        Exec(c, tx, """
            INSERT INTO chatMessage (id, conversationId, position, role, content, dateCreated, agent, model, effort) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET position = excluded.position, role = excluded.role, content = excluded.content,
              agent = excluded.agent, model = excluded.model, effort = excluded.effort
            """, m.Id, m.ConversationId, m.Position, m.Role, m.Content, m.DateCreated, m.Agent, m.Model, m.Effort);
        Exec(c, tx, "UPDATE chatConversation SET dateModified = ? WHERE id = ?", DateTime.UtcNow, m.ConversationId);
    });

    /// <summary>Chats whose papers are all among these items (deleted for good with them, CHAT-15).</summary>
    internal static List<string> ChatsOnlyAbout(IReadOnlyList<string> itemIds, SqliteConnection c, SqliteTransaction tx)
    {
        var p = Placeholders(itemIds.Count);
        return Strings(c, tx, $"""
            SELECT DISTINCT x.conversationId FROM chatContext x
            WHERE x.kind = 'item' AND x.ref IN ({p})
              AND NOT EXISTS (SELECT 1 FROM chatContext y WHERE y.conversationId = x.conversationId AND y.kind = 'item' AND y.ref NOT IN ({p}))
            """, [.. itemIds, .. itemIds]);
    }
}
