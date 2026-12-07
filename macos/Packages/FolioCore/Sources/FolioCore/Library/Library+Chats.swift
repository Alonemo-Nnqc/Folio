import Foundation
import GRDB

/// A reading chat (CHAT-06): which agent, model and level, and the agent's own session id to continue it.
public struct ChatConversationRecord: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "chatConversation"

    public var id: String
    public var title: String
    /// `LocalAgent.rawValue`.
    public var agent: String
    public var model: String?
    public var effort: String?
    public var sessionId: String?
    public var dateCreated: Date
    public var dateModified: Date

    public init(id: String = UUID().uuidString, title: String = "", agent: String, model: String? = nil, effort: String? = nil,
                sessionId: String? = nil, dateCreated: Date = Date(), dateModified: Date = Date()) {
        self.id = id
        self.title = title
        self.agent = agent
        self.model = model
        self.effort = effort
        self.sessionId = sessionId
        self.dateCreated = dateCreated
        self.dateModified = dateModified
    }
}

/// One thing a chat was given to read (CHAT-05), in the order the chips show.
public struct ChatContextRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "chatContext"

    /// item, group, tag, annotations, note, selection, file, url
    public enum Kind: String, Codable, Sendable {
        case item, group, tag, annotations, note, selection, file, url
    }

    public var conversationId: String
    public var position: Int
    public var kind: Kind
    /// The item / group / tag id, the file path or URL; for a selection, the JSON of its text and page.
    public var ref: String
    public var label: String

    public init(conversationId: String, position: Int, kind: Kind, ref: String, label: String) {
        self.conversationId = conversationId
        self.position = position
        self.kind = kind
        self.ref = ref
        self.label = label
    }
}

/// One message; `content` is the JSON of its blocks (text, thinking, tool calls, plan, permission, error), in the
/// same format on both platforms.
public struct ChatMessageRecord: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "chatMessage"

    public var id: String
    public var conversationId: String
    public var position: Int
    /// "user" or "assistant"
    public var role: String
    public var content: String
    public var dateCreated: Date
    /// Who wrote an answer (CHAT-16): `LocalAgent.rawValue`, and the model and level it used.
    public var agent: String?
    public var model: String?
    public var effort: String?

    public init(id: String = UUID().uuidString, conversationId: String, position: Int, role: String, content: String, dateCreated: Date = Date(),
                agent: String? = nil, model: String? = nil, effort: String? = nil) {
        self.id = id
        self.conversationId = conversationId
        self.position = position
        self.role = role
        self.content = content
        self.dateCreated = dateCreated
        self.agent = agent
        self.model = model
        self.effort = effort
    }
}

/// An agent that took part in a chat (CHAT-16): its own session, to continue it, and how many messages it has seen.
public struct ChatAgentSessionRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "chatAgentSession"

    public var conversationId: String
    public var agent: String
    public var sessionId: String?
    public var seenPosition: Int

    public init(conversationId: String, agent: String, sessionId: String?, seenPosition: Int) {
        self.conversationId = conversationId
        self.agent = agent
        self.sessionId = sessionId
        self.seenPosition = seenPosition
    }
}

public struct ChatConversationSummary: Sendable, Hashable, Identifiable {
    public var conversation: ChatConversationRecord
    public var context: [ChatContextRecord]
    /// The agents that answered, in the order they joined (the chat's own agent when none has yet).
    public var agents: [String]
    public var id: String { conversation.id }
}

extension Library {
    public func chatConversation(_ id: String) throws -> ChatConversationRecord? {
        try writer.read { try ChatConversationRecord.fetchOne($0, key: id) }
    }

    /// Chats about an item, latest first (a chat with several papers appears under each).
    public func chatConversations(aboutItem itemId: String) throws -> [ChatConversationSummary] {
        try writer.read { db in
            let conversations = try ChatConversationRecord.fetchAll(db, sql: """
                SELECT c.* FROM chatConversation c
                WHERE EXISTS (SELECT 1 FROM chatContext x WHERE x.conversationId = c.id AND x.kind = 'item' AND x.ref = ?)
                ORDER BY c.dateModified DESC
                """, arguments: [itemId])
            return try Self.summaries(conversations, db)
        }
    }

    /// Every chat, latest first; with `query`, those whose title or messages contain it.
    public func chatConversations(matching query: String? = nil, limit: Int = 500) throws -> [ChatConversationSummary] {
        try writer.read { db in
            let conversations: [ChatConversationRecord]
            if let query = query?.trimmingCharacters(in: .whitespaces), !query.isEmpty {
                let pattern = "%" + query.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%")
                    .replacingOccurrences(of: "_", with: "\\_") + "%"
                conversations = try ChatConversationRecord.fetchAll(db, sql: """
                    SELECT c.* FROM chatConversation c
                    WHERE c.title LIKE ?1 ESCAPE '\\'
                       OR EXISTS (SELECT 1 FROM chatMessage m WHERE m.conversationId = c.id AND m.content LIKE ?1 ESCAPE '\\')
                    ORDER BY c.dateModified DESC LIMIT ?2
                    """, arguments: [pattern, limit])
            } else {
                conversations = try ChatConversationRecord.order(Column("dateModified").desc).limit(limit).fetchAll(db)
            }
            return try Self.summaries(conversations, db)
        }
    }

    private static func summaries(_ conversations: [ChatConversationRecord], _ db: Database) throws -> [ChatConversationSummary] {
        guard !conversations.isEmpty else { return [] }
        let contexts = try ChatContextRecord.filter(conversations.map(\.id).contains(Column("conversationId")))
            .order(Column("position")).fetchAll(db)
        let byConversation = Dictionary(grouping: contexts, by: \.conversationId)
        let ids = conversations.map(\.id)
        let rows = try Row.fetchAll(db, sql: """
            SELECT conversationId, agent FROM chatMessage
            WHERE role = 'assistant' AND agent IS NOT NULL AND conversationId IN (\(ids.map { _ in "?" }.joined(separator: ",")))
            GROUP BY conversationId, agent ORDER BY MIN(position)
            """, arguments: StatementArguments(ids))
        var agents: [String: [String]] = [:]
        for row in rows { agents[row["conversationId"], default: []].append(row["agent"]) }
        return conversations.map {
            ChatConversationSummary(conversation: $0, context: byConversation[$0.id] ?? [], agents: agents[$0.id] ?? [$0.agent])
        }
    }

    public func saveChatConversation(_ conversation: ChatConversationRecord) throws {
        try writer.write { try conversation.save($0) }
    }

    public func deleteChatConversation(_ id: String) throws {
        _ = try writer.write { try ChatConversationRecord.deleteOne($0, key: id) }
    }

    public func renameChatConversation(_ id: String, to title: String) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE chatConversation SET title = ? WHERE id = ?", arguments: [title, id])
        }
    }

    public func chatContext(of conversationId: String) throws -> [ChatContextRecord] {
        try writer.read { try ChatContextRecord.filter(Column("conversationId") == conversationId).order(Column("position")).fetchAll($0) }
    }

    /// Replaces the chat's context with `items`, in order.
    public func setChatContext(_ items: [(kind: ChatContextRecord.Kind, ref: String, label: String)], of conversationId: String) throws {
        try writer.write { db in
            try ChatContextRecord.filter(Column("conversationId") == conversationId).deleteAll(db)
            for (position, item) in items.enumerated() {
                try ChatContextRecord(conversationId: conversationId, position: position, kind: item.kind, ref: item.ref, label: item.label).insert(db)
            }
        }
    }

    public func chatMessages(of conversationId: String) throws -> [ChatMessageRecord] {
        try writer.read { try ChatMessageRecord.filter(Column("conversationId") == conversationId).order(Column("position")).fetchAll($0) }
    }

    public func chatAgentSessions(of conversationId: String) throws -> [ChatAgentSessionRecord] {
        try writer.read { try ChatAgentSessionRecord.filter(Column("conversationId") == conversationId).fetchAll($0) }
    }

    public func saveChatAgentSession(_ session: ChatAgentSessionRecord) throws {
        try writer.write { try session.save($0) }
    }

    /// Inserts or replaces a message and marks its chat as just used.
    public func saveChatMessage(_ message: ChatMessageRecord) throws {
        try writer.write { db in
            try message.save(db)
            try db.execute(sql: "UPDATE chatConversation SET dateModified = ? WHERE id = ?", arguments: [Date(), message.conversationId])
        }
    }

    /// Chats whose papers are all among `itemIds` (deleted for good with them, CHAT-15). A chat that also has other
    /// papers, or none, stays.
    static func chatsOnlyAbout(_ itemIds: [String], _ db: Database) throws -> [String] {
        let placeholders = itemIds.map { _ in "?" }.joined(separator: ",")
        return try String.fetchAll(db, sql: """
            SELECT DISTINCT x.conversationId FROM chatContext x
            WHERE x.kind = 'item' AND x.ref IN (\(placeholders))
              AND NOT EXISTS (SELECT 1 FROM chatContext y WHERE y.conversationId = x.conversationId AND y.kind = 'item'
                              AND y.ref NOT IN (\(placeholders)))
            """, arguments: StatementArguments(itemIds + itemIds))
    }
}
