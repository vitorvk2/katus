import Foundation
import GRDB

/// Search index over the vaults: full text (FTS5) plus embeddings.
/// It is a cache: deleting the file only costs a re-index.
public final class MemoryIndex: Sendable {
    public struct Chunk: Sendable {
        public let id: Int64
        public let vault: String
        public let path: String
        public let title: String
        public let heading: String
        public let text: String
    }

    private let db: DatabasePool

    public init(path: URL) throws {
        db = try DatabasePool(path: path.path)
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(sql: """
                CREATE TABLE note (vault TEXT NOT NULL, path TEXT NOT NULL, mtime DOUBLE NOT NULL, PRIMARY KEY (vault, path));
                CREATE TABLE chunk (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    vault TEXT NOT NULL, path TEXT NOT NULL, title TEXT NOT NULL,
                    heading TEXT NOT NULL, text TEXT NOT NULL, embedding BLOB
                );
                CREATE INDEX chunk_note ON chunk (vault, path);
                CREATE VIRTUAL TABLE chunk_fts USING fts5(
                    title, heading, text, content='chunk', content_rowid='id',
                    tokenize='unicode61 remove_diacritics 2'
                );
                CREATE TRIGGER chunk_ai AFTER INSERT ON chunk BEGIN
                    INSERT INTO chunk_fts (rowid, title, heading, text) VALUES (new.id, new.title, new.heading, new.text);
                END;
                CREATE TRIGGER chunk_ad AFTER DELETE ON chunk BEGIN
                    INSERT INTO chunk_fts (chunk_fts, rowid, title, heading, text) VALUES ('delete', old.id, old.title, old.heading, old.text);
                END;
                """)
        }
        try migrator.migrate(db)
    }

    /// Indexed notes of a vault with their modification time.
    public func knownNotes(vault: String) throws -> [String: Double] {
        try db.read { db in
            var notes: [String: Double] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT path, mtime FROM note WHERE vault = ?", arguments: [vault]) {
                notes[row["path"]] = row["mtime"]
            }
            return notes
        }
    }

    public func replace(vault: String, path: String, title: String, mtime: Double, chunks: [NoteChunk]) throws {
        try db.write { db in
            try db.execute(sql: "DELETE FROM chunk WHERE vault = ? AND path = ?", arguments: [vault, path])
            for chunk in chunks {
                try db.execute(sql: "INSERT INTO chunk (vault, path, title, heading, text) VALUES (?, ?, ?, ?, ?)",
                               arguments: [vault, path, title, chunk.heading, chunk.text])
            }
            try db.execute(sql: "INSERT OR REPLACE INTO note (vault, path, mtime) VALUES (?, ?, ?)",
                           arguments: [vault, path, mtime])
        }
    }

    public func remove(vault: String, path: String) throws {
        try db.write { db in
            try db.execute(sql: "DELETE FROM chunk WHERE vault = ? AND path = ?", arguments: [vault, path])
            try db.execute(sql: "DELETE FROM note WHERE vault = ? AND path = ?", arguments: [vault, path])
        }
    }

    /// Drops everything indexed under sources that are no longer configured.
    public func keepOnly(vaults: [String]) throws {
        let placeholders = vaults.map { _ in "?" }.joined(separator: ",")
        try db.write { db in
            try db.execute(sql: "DELETE FROM chunk WHERE vault NOT IN (\(placeholders))", arguments: StatementArguments(vaults))
            try db.execute(sql: "DELETE FROM note WHERE vault NOT IN (\(placeholders))", arguments: StatementArguments(vaults))
        }
    }

    public func pendingEmbeddings(limit: Int) throws -> [Chunk] {
        try db.read { db in
            try Row.fetchAll(db, sql: "SELECT id, vault, path, title, heading, text FROM chunk WHERE embedding IS NULL ORDER BY id LIMIT ?",
                             arguments: [limit]).map(Self.chunk)
        }
    }

    public func setEmbeddings(_ vectors: [(id: Int64, vector: [Float])]) throws {
        try db.write { db in
            for (id, vector) in vectors {
                let data = vector.withUnsafeBufferPointer { Data(buffer: $0) }
                try db.execute(sql: "UPDATE chunk SET embedding = ? WHERE id = ?", arguments: [data, id])
            }
        }
    }

    public func embeddings() throws -> [(id: Int64, vault: String, vector: [Float])] {
        try db.read { db in
            try Row.fetchAll(db, sql: "SELECT id, vault, embedding FROM chunk WHERE embedding IS NOT NULL").map { row in
                let data: Data = row["embedding"]
                let vector = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                return (row["id"], row["vault"], vector)
            }
        }
    }

    /// Chunk ids ordered by BM25 relevance.
    public func textSearch(_ ftsQuery: String, vaults: [String], limit: Int) throws -> [Int64] {
        let placeholders = vaults.map { _ in "?" }.joined(separator: ",")
        var values: [(any DatabaseValueConvertible)?] = [ftsQuery]
        values += vaults.map { $0 as (any DatabaseValueConvertible)? }
        values.append(limit)
        let arguments = StatementArguments(values)
        return try db.read { db in
            try Int64.fetchAll(db, sql: """
                SELECT chunk.id FROM chunk_fts JOIN chunk ON chunk.id = chunk_fts.rowid
                WHERE chunk_fts MATCH ? AND chunk.vault IN (\(placeholders))
                ORDER BY bm25(chunk_fts, 4.0, 2.0, 1.0) LIMIT ?
                """, arguments: arguments)
        }
    }

    public func chunks(ids: [Int64]) throws -> [Int64: Chunk] {
        guard !ids.isEmpty else { return [:] }
        let placeholders = ids.map { _ in "?" }.joined(separator: ",")
        return try db.read { db in
            var found: [Int64: Chunk] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT id, vault, path, title, heading, text FROM chunk WHERE id IN (\(placeholders))",
                                        arguments: StatementArguments(ids)) {
                let chunk = Self.chunk(row)
                found[chunk.id] = chunk
            }
            return found
        }
    }

    public func stats() throws -> MemoryStats {
        try db.read { db in
            MemoryStats(notes: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note") ?? 0,
                        chunks: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM chunk") ?? 0,
                        embedded: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM chunk WHERE embedding IS NOT NULL") ?? 0)
        }
    }

    private static func chunk(_ row: Row) -> Chunk {
        Chunk(id: row["id"], vault: row["vault"], path: row["path"], title: row["title"], heading: row["heading"], text: row["text"])
    }
}
