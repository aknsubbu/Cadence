//
//  NoteSearchIndex.swift
//  Cadence
//
//  Sprint 4. The GRDB/SQLite FTS5 full-text index over note title + body (spec §3.5).
//
//  WHERE IT LIVES (critical): the database is stored in Application Support, NEVER
//  inside the vault. A DB file in the vault would (a) pollute the "plain files are the
//  source of truth" philosophy and (b) trip Sprint 5's FSEvents→auto-commit loop. It
//  is namespaced per vault (a hash of the vault path) so switching vaults uses a
//  separate DB, and it is fully rebuildable from the notes on disk — losing it costs a
//  reindex, never user data.
//
//  SCHEMA CHOICE: a PLAIN FTS5 virtual table (`path` UNINDEXED as the row key, plus
//  indexed `title` and `body`). Rejected external-content/contentless variants: they
//  need a shadow content table + triggers + manual rowid bookkeeping, and contentless
//  can't return `snippet()` of stored text. Since this index is fully rebuildable and
//  personal note corpora are small, storing content inside FTS is the simplest correct
//  option and gives snippet/highlight for free.
//
//  ISOLATION: `nonisolated` + `@unchecked Sendable`. GRDB's `DatabaseQueue` is itself
//  thread-safe and serializes access, so this type is safe to call from off-main
//  indexing work; the app never touches it on the main actor for heavy passes.
//

import CryptoKit
import Foundation
import GRDB

final nonisolated class NoteSearchIndex: @unchecked Sendable {
    /// One search result: the matched note's key, its title, and a highlighted body
    /// snippet (empty when the match was title-only).
    struct SearchHit: Sendable, Equatable {
        let filePath: String
        let title: String
        let snippet: String
    }

    private let dbQueue: DatabaseQueue
    private static let tableName = "note_fts"
    /// Delimiters wrapping matched terms in `snippet()` output, for the UI to style.
    static let highlightOpen = "\u{2068}"
    static let highlightClose = "\u{2069}"

    /// Opens (creating if needed) a file-backed index at `databaseURL`.
    init(databaseURL: URL) throws {
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        dbQueue = try DatabaseQueue(path: databaseURL.path)
        try createSchema()
    }

    /// An in-memory index, for tests.
    init() throws {
        dbQueue = try DatabaseQueue()
        try createSchema()
    }

    private func createSchema() throws {
        try dbQueue.write { db in
            try db.create(virtualTable: Self.tableName, ifNotExists: true, using: FTS5()) { table in
                table.column("path").notIndexed()
                table.column("title")
                table.column("body")
            }
        }
    }

    // MARK: - Mutation

    /// Inserts or replaces the row for `path`. FTS5 has no natural UPDATE-by-key, so
    /// this is delete-then-insert keyed on the UNINDEXED `path` column.
    func upsert(filePath: String, title: String, body: String) throws {
        try dbQueue.write { db in
            try Self.deleteRow(path: filePath, db: db)
            try db.execute(
                sql: "INSERT INTO \(Self.tableName) (path, title, body) VALUES (?, ?, ?)",
                arguments: [filePath, title, body]
            )
        }
    }

    /// Batch upsert in a single transaction (used by the full reindex).
    func upsertBatch(_ rows: [(filePath: String, title: String, body: String)]) throws {
        try dbQueue.write { db in
            for row in rows {
                try Self.deleteRow(path: row.filePath, db: db)
                try db.execute(
                    sql: "INSERT INTO \(Self.tableName) (path, title, body) VALUES (?, ?, ?)",
                    arguments: [row.filePath, row.title, row.body]
                )
            }
        }
    }

    func delete(filePath: String) throws {
        try dbQueue.write { db in
            try Self.deleteRow(path: filePath, db: db)
        }
    }

    func deleteAll() throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM \(Self.tableName)")
        }
    }

    private static func deleteRow(path: String, db: Database) throws {
        try db.execute(sql: "DELETE FROM \(tableName) WHERE path = ?", arguments: [path])
    }

    // MARK: - Query

    /// Runs a search for free-text `text`. Returns `[]` for empty/whitespace input or
    /// input that reduces to no usable terms (never throws on those).
    func search(text: String, limit: Int = 100) throws -> [SearchHit] {
        guard let match = Self.matchExpression(from: text) else { return [] }
        return try search(matchExpression: match, limit: limit)
    }

    /// Runs a raw FTS5 MATCH expression (already-sanitized). Exposed for tests that
    /// exercise phrase/prefix forms directly.
    func search(matchExpression: String, limit: Int = 100) throws -> [SearchHit] {
        try dbQueue.read { db in
            // The snippet() marker/ellipsis args are inlined as SQL string literals
            // (FTS5 auxiliary-function args are safest as constants); they are fixed
            // app constants, never user input, so there is no injection surface. The
            // MATCH expression and LIMIT stay bound parameters.
            let sql = """
            SELECT path,
                   title,
                   snippet(\(Self.tableName), 2, '\(Self.highlightOpen)', '\(Self.highlightClose)', '…', 12) AS snip
            FROM \(Self.tableName)
            WHERE \(Self.tableName) MATCH ?
            ORDER BY rank
            LIMIT ?
            """
            let rows = try Row.fetchAll(db, sql: sql, arguments: [matchExpression, limit])
            return rows.map { row in
                SearchHit(
                    filePath: row["path"] ?? "",
                    title: row["title"] ?? "",
                    snippet: row["snip"] ?? ""
                )
            }
        }
    }

    /// Turns arbitrary user text into a safe FTS5 MATCH expression: each whitespace-
    /// separated term is quoted (so FTS5 operators in user input are neutralized) and
    /// given a trailing `*` for prefix matching — an AND of prefix terms, the natural
    /// "search as you type" behavior. Returns `nil` if no usable term remains.
    static func matchExpression(from text: String) -> String? {
        let terms = text
            .components(separatedBy: .whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: .punctuationCharacters.subtracting(CharacterSet(charactersIn: "*"))) }
            .filter { !$0.isEmpty }
        guard !terms.isEmpty else { return nil }
        return terms.map { term in
            let escaped = term.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(escaped)\"*"
        }.joined(separator: " ")
    }

    // MARK: - Location

    /// The per-vault database URL under Application Support. Namespaced by a stable
    /// hash of the vault path so distinct vaults never share an index.
    static func databaseURL(forVaultURL vaultURL: URL, fileManager: FileManager = .default) -> URL? {
        guard let appSupport = try? fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else { return nil }
        let namespace = namespaceHash(forVaultURL: vaultURL)
        return appSupport
            .appendingPathComponent("Cadence", isDirectory: true)
            .appendingPathComponent("NoteSearch", isDirectory: true)
            .appendingPathComponent("\(namespace).sqlite", isDirectory: false)
    }

    /// Stable (cross-launch) hash of the resolved vault path — SHA-256 hex prefix.
    static func namespaceHash(forVaultURL vaultURL: URL) -> String {
        let path = vaultURL.standardizedFileURL.resolvingSymlinksInPath().path
        let digest = SHA256.hash(data: Data(path.utf8))
        return digest.map { String(format: "%02x", $0) }.prefix(16).joined()
    }
}
