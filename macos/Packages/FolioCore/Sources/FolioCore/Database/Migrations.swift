import Foundation
import GRDB

enum Migrations {
    static func register(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v1") { db in
            try db.execute(sql: """
            CREATE TABLE item (
              id TEXT PRIMARY KEY, kind INTEGER NOT NULL,
              type TEXT NOT NULL, title TEXT NOT NULL, authors TEXT NOT NULL DEFAULT '[]',
              year INTEGER, date TEXT, source TEXT, volume TEXT, issue TEXT, pages TEXT, publisher TEXT,
              doi TEXT, arxivId TEXT, isbn TEXT, url TEXT, abstract TEXT, citationKey TEXT,
              rating INTEGER NOT NULL DEFAULT 0, readStatus INTEGER NOT NULL DEFAULT 0,
              defaultFileId TEXT, metadataState INTEGER NOT NULL DEFAULT 0,
              retryCount INTEGER NOT NULL DEFAULT 0, originItemId TEXT,
              dateAdded DATETIME NOT NULL, dateModified DATETIME NOT NULL, trashedAt DATETIME);
            CREATE INDEX item_doi ON item(doi);
            CREATE INDEX item_trashed ON item(trashedAt);
            CREATE TABLE file (
              id TEXT PRIMARY KEY, itemId TEXT NOT NULL REFERENCES item(id) ON DELETE CASCADE,
              relativePath TEXT NOT NULL UNIQUE, originalName TEXT NOT NULL, size INTEGER NOT NULL,
              sha256 TEXT NOT NULL, originalSha256 TEXT NOT NULL, modifiedAt DATETIME NOT NULL,
              dateAdded DATETIME NOT NULL, fulltextState INTEGER NOT NULL DEFAULT 0);
            CREATE INDEX file_item ON file(itemId);
            CREATE INDEX file_sha ON file(sha256);
            CREATE INDEX file_osha ON file(originalSha256);
            CREATE TABLE libraryGroup (
              id TEXT PRIMARY KEY, parentId TEXT REFERENCES libraryGroup(id) ON DELETE CASCADE,
              name TEXT NOT NULL, position DOUBLE NOT NULL, dateCreated DATETIME NOT NULL);
            CREATE TABLE itemGroup (
              itemId TEXT NOT NULL REFERENCES item(id) ON DELETE CASCADE,
              groupId TEXT NOT NULL REFERENCES libraryGroup(id) ON DELETE CASCADE,
              dateAdded DATETIME NOT NULL, PRIMARY KEY (itemId, groupId));
            CREATE INDEX itemGroup_group ON itemGroup(groupId);
            CREATE TABLE tag (
              id TEXT PRIMARY KEY, name TEXT NOT NULL UNIQUE COLLATE NOCASE,
              colorHex TEXT NOT NULL, position DOUBLE NOT NULL);
            CREATE TABLE itemTag (
              itemId TEXT NOT NULL REFERENCES item(id) ON DELETE CASCADE,
              tagId TEXT NOT NULL REFERENCES tag(id) ON DELETE CASCADE, PRIMARY KEY (itemId, tagId));
            CREATE TABLE itemOrder (
              scope TEXT NOT NULL, itemId TEXT NOT NULL REFERENCES item(id) ON DELETE CASCADE,
              position DOUBLE NOT NULL, PRIMARY KEY (scope, itemId));
            CREATE TABLE viewSort (scope TEXT PRIMARY KEY, sortColumn TEXT, ascending BOOLEAN NOT NULL);
            CREATE VIRTUAL TABLE fulltext USING fts5(fileId UNINDEXED, content, tokenize = 'unicode61 remove_diacritics 2');
            """)
        }
        // v2.0: item notes, per-file reading positions, translated files linked to their source.
        migrator.registerMigration("v2") { db in
            try db.execute(sql: """
            CREATE TABLE note (
              itemId TEXT PRIMARY KEY REFERENCES item(id) ON DELETE CASCADE,
              content TEXT NOT NULL, dateModified DATETIME NOT NULL);
            CREATE TABLE readingState (
              fileId TEXT PRIMARY KEY REFERENCES file(id) ON DELETE CASCADE,
              pageIndex INTEGER NOT NULL, pointX DOUBLE NOT NULL, pointY DOUBLE NOT NULL,
              scale DOUBLE NOT NULL, autoScale BOOLEAN NOT NULL, displayMode INTEGER NOT NULL,
              dateModified DATETIME NOT NULL);
            ALTER TABLE file ADD COLUMN translationOf TEXT;
            ALTER TABLE file ADD COLUMN translationKind INTEGER;
            """)
        }
        // v2.2: per-group icon colour.
        migrator.registerMigration("v3") { db in
            try db.execute(sql: "ALTER TABLE libraryGroup ADD COLUMN colorHex TEXT")
        }
        // v1.0.1: who translated a file, shown under its paper; Folio's earlier translations carry it in their names.
        migrator.registerMigration("v4") { db in
            try db.execute(sql: "ALTER TABLE file ADD COLUMN translatedBy TEXT")
            for row in try Row.fetchAll(db, sql: "SELECT id, relativePath FROM file WHERE translationKind IS NOT NULL") {
                let path: String = row["relativePath"]
                let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
                guard let by = FileNamer.translatedBy(inName: stem) else { continue }
                try db.execute(sql: "UPDATE file SET translatedBy = ? WHERE id = ?", arguments: [by, row["id"] as String])
            }
        }
        // v1.3 (META-30): easyScholar journal ranks per normalised journal name; "{}" caches "not listed". Identified by
        // name rather than number so it merges with other 1.3 migrations in any order.
        migrator.registerMigration("v1.3-journalMetrics") { db in
            try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS journalMetrics (
              name TEXT PRIMARY KEY, json TEXT NOT NULL, fetchedAt DATETIME NOT NULL);
            """)
        }
        // v1.5 (#19): fields of books, chapters, theses and reports. Older versions read and write libraries with them
        // (they leave the new columns alone). Windows registers the same migration.
        migrator.registerMigration("v1.5-itemFields") { db in
            try db.execute(sql: """
            ALTER TABLE item ADD COLUMN place TEXT;
            ALTER TABLE item ADD COLUMN edition TEXT;
            ALTER TABLE item ADD COLUMN editors TEXT NOT NULL DEFAULT '[]';
            ALTER TABLE item ADD COLUMN translators TEXT NOT NULL DEFAULT '[]';
            ALTER TABLE item ADD COLUMN series TEXT;
            ALTER TABLE item ADD COLUMN genre TEXT;
            """)
        }
        // v1.6: how far each file has been read. Windows registers the same migration.
        migrator.registerMigration("v1.6-readingProgress") { db in
            try db.execute(sql: """
            ALTER TABLE readingState ADD COLUMN pageCount INTEGER;
            ALTER TABLE readingState ADD COLUMN seenPages TEXT;
            """)
        }
        // 1.7 (CHAT-15): reading chats — conversations, the context each was given, and their messages (JSON blocks
        // in the same format on both platforms). Windows registers the same migration.
        migrator.registerMigration("v1.7-chat") { db in
            try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS chatConversation (
              id TEXT PRIMARY KEY, title TEXT NOT NULL, agent TEXT NOT NULL, model TEXT, effort TEXT, sessionId TEXT,
              dateCreated DATETIME NOT NULL, dateModified DATETIME NOT NULL);
            CREATE INDEX IF NOT EXISTS chatConversation_modified ON chatConversation(dateModified);
            CREATE TABLE IF NOT EXISTS chatContext (
              conversationId TEXT NOT NULL REFERENCES chatConversation(id) ON DELETE CASCADE,
              position INTEGER NOT NULL, kind TEXT NOT NULL, ref TEXT NOT NULL, label TEXT NOT NULL,
              PRIMARY KEY (conversationId, position));
            CREATE INDEX IF NOT EXISTS chatContext_ref ON chatContext(kind, ref);
            CREATE TABLE IF NOT EXISTS chatMessage (
              id TEXT PRIMARY KEY, conversationId TEXT NOT NULL REFERENCES chatConversation(id) ON DELETE CASCADE,
              position INTEGER NOT NULL, role TEXT NOT NULL, content TEXT NOT NULL, dateCreated DATETIME NOT NULL);
            CREATE INDEX IF NOT EXISTS chatMessage_conversation ON chatMessage(conversationId, position);
            """)
        }
        // 1.7 (CHAT-16): a chat can move between agents. Each answer records who wrote it; each agent that took part
        // keeps its own session and how many messages it has seen. Windows registers the same migration.
        migrator.registerMigration("v1.7-chat-agents") { db in
            try db.execute(sql: """
            ALTER TABLE chatMessage ADD COLUMN agent TEXT;
            ALTER TABLE chatMessage ADD COLUMN model TEXT;
            ALTER TABLE chatMessage ADD COLUMN effort TEXT;
            UPDATE chatMessage SET
              agent = (SELECT c.agent FROM chatConversation c WHERE c.id = chatMessage.conversationId),
              model = (SELECT c.model FROM chatConversation c WHERE c.id = chatMessage.conversationId),
              effort = (SELECT c.effort FROM chatConversation c WHERE c.id = chatMessage.conversationId)
            WHERE role = 'assistant';
            CREATE TABLE IF NOT EXISTS chatAgentSession (
              conversationId TEXT NOT NULL REFERENCES chatConversation(id) ON DELETE CASCADE,
              agent TEXT NOT NULL, sessionId TEXT, seenPosition INTEGER NOT NULL DEFAULT 0,
              PRIMARY KEY (conversationId, agent));
            INSERT OR IGNORE INTO chatAgentSession (conversationId, agent, sessionId, seenPosition)
              SELECT c.id, c.agent, c.sessionId, (SELECT COUNT(*) FROM chatMessage m WHERE m.conversationId = c.id)
              FROM chatConversation c;
            """)
        }
        // 2.3: Chinese goes into the full-text index character by character (FulltextTerms). PDFs that have any are read again
        // in the background; the text of Markdown documents is here already. Windows registers the same migration.
        migrator.registerMigration("v2.3-fulltextChinese") { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT file.id AS id, file.relativePath AS path FROM fulltext JOIN file ON file.id = fulltext.fileId
                WHERE fulltext.content GLOB '*[ぁ-ヿ㐀-鿿豈-﫿⼀-⿕]*'
                """)
            for row in rows {
                let id: String = row["id"], path: String = row["path"]
                if path.lowercased().hasSuffix(".pdf") {
                    try db.execute(sql: "UPDATE file SET fulltextState = 0 WHERE id = ?", arguments: [id])
                } else if let text = try String.fetchOne(db, sql: "SELECT content FROM fulltext WHERE fileId = ?", arguments: [id]) {
                    try db.execute(sql: "DELETE FROM fulltext WHERE fileId = ?", arguments: [id])
                    try db.execute(sql: "INSERT INTO fulltext (fileId, content) VALUES (?, ?)", arguments: [id, FulltextTerms.indexed(text)])
                }
            }
        }
        // 2.4 (REF-01, REF-09): references and related papers among the library's own, and what OpenAlex knows each paper as.
        // Windows registers the same migration.
        migrator.registerMigration("v2.4-relations") { db in
            try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS itemRelation (
              itemId TEXT NOT NULL REFERENCES item(id) ON DELETE CASCADE,
              relatedId TEXT NOT NULL REFERENCES item(id) ON DELETE CASCADE,
              kind TEXT NOT NULL, dateAdded DATETIME NOT NULL,
              PRIMARY KEY (itemId, relatedId, kind));
            CREATE INDEX IF NOT EXISTS itemRelation_related ON itemRelation(relatedId);
            CREATE TABLE IF NOT EXISTS citationRecord (
              itemId TEXT PRIMARY KEY REFERENCES item(id) ON DELETE CASCADE,
              workId TEXT NOT NULL, cited TEXT NOT NULL, fetchedAt DATETIME NOT NULL);
            """)
        }
    }
}
