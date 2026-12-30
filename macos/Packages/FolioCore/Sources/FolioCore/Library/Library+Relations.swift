import Foundation
import GRDB

/// How one paper of the library stands to another (REF-01).
public enum RelationKind: String, Codable, Sendable, CaseIterable {
    /// The paper cites the other one.
    case reference
    /// About the same things; says nothing of who cites whom, so it holds both ways.
    case related
}

struct ItemRelation: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "itemRelation"
    var itemId: String
    var relatedId: String
    /// A `RelationKind`, as text: one a later version adds is passed over, not an error.
    var kind: String
    var dateAdded: Date
}

/// What OpenAlex knows a paper as, and what that work cites: who cites whom in the library follows from these.
public struct CitationRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "citationRecord"
    public var itemId: String
    /// "W2194775991"; empty when OpenAlex does not have the paper.
    public var workId: String
    /// Work ids, separated by spaces.
    public var cited: String
    public var fetchedAt: Date

    public init(itemId: String, workId: String, cited: [String], fetchedAt: Date = Date()) {
        self.itemId = itemId
        self.workId = workId
        self.cited = cited.joined(separator: " ")
        self.fetchedAt = fetchedAt
    }

    public var citedIds: [String] { cited.split(separator: " ").map(String.init) }
}

extension Library {
    // MARK: References and related papers (REF-01…08)

    /// Notes that `itemId` cites (or is related to) each of `others`. Returns those that were not noted yet.
    @discardableResult
    public func link(_ itemId: String, to others: [String], as kind: RelationKind) throws -> [String] {
        try writer.write { db in
            guard try Item.exists(db, key: itemId) else { throw LibraryError.notFound }
            var added: [String] = []
            for other in others where other != itemId {
                guard try Item.exists(db, key: other), try !Self.isLinked(itemId, other, kind, db) else { continue }
                try ItemRelation(itemId: itemId, relatedId: other, kind: kind.rawValue, dateAdded: Date()).insert(db)
                added.append(other)
            }
            return added
        }
    }

    /// Takes the link away; both papers stay in the library.
    public func unlink(_ itemId: String, from others: [String], as kind: RelationKind) throws {
        try writer.write { db in
            for other in others {
                try db.execute(sql: "DELETE FROM itemRelation WHERE itemId = ? AND relatedId = ? AND kind = ?", arguments: [itemId, other, kind.rawValue])
                if kind == .related {
                    try db.execute(sql: "DELETE FROM itemRelation WHERE itemId = ? AND relatedId = ? AND kind = ?", arguments: [other, itemId, kind.rawValue])
                }
            }
        }
    }

    static func isLinked(_ itemId: String, _ other: String, _ kind: RelationKind, _ db: Database) throws -> Bool {
        if try ItemRelation.exists(db, key: ["itemId": itemId, "relatedId": other, "kind": kind.rawValue]) { return true }
        return try kind == .related && ItemRelation.exists(db, key: ["itemId": other, "relatedId": itemId, "kind": kind.rawValue])
    }

    /// The links of an item that turned out to be another one already in the library go over to that one.
    static func moveRelations(from itemId: String, to targetId: String, _ db: Database) throws {
        try db.execute(sql: """
            INSERT OR IGNORE INTO itemRelation (itemId, relatedId, kind, dateAdded)
              SELECT ?, relatedId, kind, dateAdded FROM itemRelation WHERE itemId = ? AND relatedId <> ?;
            """, arguments: [targetId, itemId, targetId])
        try db.execute(sql: """
            INSERT OR IGNORE INTO itemRelation (itemId, relatedId, kind, dateAdded)
              SELECT itemId, ?, kind, dateAdded FROM itemRelation WHERE relatedId = ? AND itemId <> ?;
            """, arguments: [targetId, itemId, targetId])
        try db.execute(sql: "DELETE FROM itemRelation WHERE itemId = ? OR relatedId = ?", arguments: [itemId, itemId])
    }

    /// The group for papers added many at a time (REF-08): `name` inside `parentId`, made when there is none. The parent
    /// itself where groups nest no deeper; nil without a parent.
    public func groupForReferences(named name: String, in parentId: String?) throws -> String? {
        guard let parentId else { return nil }
        let (parent, siblings, depth) = try writer.read { db in
            (try LibraryGroup.fetchOne(db, key: parentId), try Self.siblings(of: parentId, db), try Self.depth(of: parentId, db))
        }
        guard let parent else { return nil }
        // Saving a reference's own references from the group they are in: they stay together.
        if parent.name.compare(name, options: .caseInsensitive) == .orderedSame { return parentId }
        if let same = siblings.first(where: { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) { return same.id }
        guard depth < LibraryGroup.maximumDepth else { return parentId }
        return try createGroup(name: name, parentId: parentId).id
    }

    /// The paper the library already has for a work, by its identifiers or its title, year and first author.
    public func existingItem(for metadata: Metadata) throws -> String? {
        try writer.read { try Self.findSameWork(metadata, excluding: nil, $0) }
    }

    // MARK: Who cites whom (REF-09)

    public func citationRecords() throws -> [CitationRecord] {
        try writer.read { try CitationRecord.fetchAll($0) }
    }

    public func saveCitationRecords(_ records: [CitationRecord]) throws {
        try writer.write { db in
            for record in records where try Item.exists(db, key: record.itemId) { try record.save(db) }
        }
    }
}
