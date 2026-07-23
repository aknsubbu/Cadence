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
//  VECTOR/CHUNK STORE (AI features, docs/ai-features-spec.md §3.1, §6): the same
//  database also carries the chunk-level tables that back hybrid retrieval — `chunk_meta`
//  (per-chunk metadata + tags), `chunk_fts` (FTS5 keyword index over chunk text), and
//  `chunk_vec` (sqlite-vec `vec0` embedding index). `chunk_meta.rowid` and
//  `chunk_vec.rowid` are kept in lockstep on every insert so a vector KNN hit joins back
//  to its metadata by rowid; `chunk_fts` shares that rowid too. This is still a fully
//  rebuildable cache (re-chunk + re-embed the vault), never a source of truth.
//
//  WHY THE SAME CONNECTION NEEDS `SqliteVecLoader.configuration()`: `vec0` is registered
//  per-connection (see SqliteVecLoader) and must be present on the one `DatabaseQueue`
//  connection this class owns. Registering it is backwards-compatible — the existing
//  FTS5 note index is unaffected by also having vec0 available.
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

    /// Provenance of a chunk's `tags`: derived from the author's frontmatter, or
    /// proposed by the model as a background fallback (docs/ai-features-spec.md §3.1).
    enum TagSource: String, Sendable {
        case userSet
        case inferred
    }

    /// One chunk row: its stable id, source note, position, text, embedding, and the
    /// deterministic (or inferred) tags/metadata used for filter-then-search retrieval.
    struct ChunkRow: Sendable, Equatable {
        let id: String
        let sourcePath: String
        let chunkIndex: Int
        let text: String
        let embedding: [Float]
        let courseCode: String
        let fileType: String
        let heading: String?
        let tags: [String]
        let tagSource: TagSource
        let lastModified: Date
    }

    private let dbQueue: DatabaseQueue
    /// The fixed embedding dimension the `chunk_vec` table is created with. Every vector
    /// inserted (and every query vector) MUST match this length or sqlite-vec rejects it.
    private let vectorDimension: Int
    private static let tableName = "note_fts"
    /// Standard small-embedding dimension (MiniLM-L6 / bge-micro / gte-tiny all emit 384).
    static let defaultVectorDimension = 384
    /// Delimiters wrapping matched terms in `snippet()` output, for the UI to style.
    static let highlightOpen = "\u{2068}"
    static let highlightClose = "\u{2069}"

    /// One shared, fixed-width UTC formatter for `lastModified`. Fixed width so the ISO
    /// strings sort lexicographically — the date-range `BETWEEN` filter depends on this.
    /// Both writes and range queries go through it; no stray fractional seconds.
    private static let iso8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    /// Opens (creating if needed) a file-backed index at `databaseURL`. `vectorDimension`
    /// fixes the `chunk_vec` table's embedding length and must match the embedder in use.
    init(databaseURL: URL, vectorDimension: Int = defaultVectorDimension) throws {
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        self.vectorDimension = vectorDimension
        // Opened with the sqlite-vec configuration so `vec0` is available on this
        // connection (bare `Configuration()` would get no vec0 — see SqliteVecLoader).
        dbQueue = try DatabaseQueue(path: databaseURL.path, configuration: SqliteVecLoader.configuration())
        try createSchema()
    }

    /// An in-memory index, for tests. A small `vectorDimension` keeps hand-built test
    /// vectors short.
    init(vectorDimension: Int = defaultVectorDimension) throws {
        self.vectorDimension = vectorDimension
        dbQueue = try DatabaseQueue(configuration: SqliteVecLoader.configuration())
        try createSchema()
    }

    private func createSchema() throws {
        try dbQueue.write { db in
            try db.create(virtualTable: Self.tableName, ifNotExists: true, using: FTS5()) { table in
                table.column("path").notIndexed()
                table.column("title")
                table.column("body")
            }

            // Chunk store (AI features). chunk_meta carries the joinable metadata;
            // chunk_fts / chunk_vec share its rowid for keyword + vector retrieval.
            try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS chunk_meta (
                id TEXT PRIMARY KEY,
                sourcePath TEXT NOT NULL,
                chunkIndex INTEGER NOT NULL,
                text TEXT NOT NULL,
                courseCode TEXT NOT NULL,
                fileType TEXT NOT NULL,
                heading TEXT,
                tags TEXT NOT NULL,
                tagSource TEXT NOT NULL,
                lastModified TEXT NOT NULL
            )
            """)
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_chunk_meta_source ON chunk_meta(sourcePath)")
            try db.execute(sql: "CREATE VIRTUAL TABLE IF NOT EXISTS chunk_fts USING fts5(sourcePath UNINDEXED, text)")
            try db.execute(sql: "CREATE VIRTUAL TABLE IF NOT EXISTS chunk_vec USING vec0(embedding FLOAT[\(vectorDimension)])")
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

    // MARK: - Chunk store: mutation

    /// Replaces all chunk rows for one note in a single transaction: deletes the note's
    /// existing rows across all three chunk tables, then inserts the new ones with
    /// `chunk_meta`/`chunk_vec`/`chunk_fts` rowids kept in lockstep (the rowid `chunk_meta`
    /// auto-assigns is reused verbatim for the other two, so a KNN/FTS hit joins back to
    /// metadata by rowid). Throws if any embedding length ≠ the table's fixed dimension.
    func upsertChunks(sourcePath: String, chunks: [ChunkRow]) throws {
        try dbQueue.write { db in
            try Self.deleteChunkRows(sourcePath: sourcePath, db: db)
            for chunk in chunks {
                let tagsJSON = Self.encodeTags(chunk.tags)
                let lastModified = Self.iso8601.string(from: chunk.lastModified)
                try db.execute(
                    sql: """
                    INSERT INTO chunk_meta
                        (id, sourcePath, chunkIndex, text, courseCode, fileType, heading, tags, tagSource, lastModified)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        chunk.id, chunk.sourcePath, chunk.chunkIndex, chunk.text,
                        chunk.courseCode, chunk.fileType, chunk.heading, tagsJSON,
                        chunk.tagSource.rawValue, lastModified,
                    ]
                )
                let rowid = db.lastInsertedRowID
                try db.execute(
                    sql: "INSERT INTO chunk_vec(rowid, embedding) VALUES (?, ?)",
                    arguments: [rowid, Self.vectorLiteral(chunk.embedding)]
                )
                try db.execute(
                    sql: "INSERT INTO chunk_fts(rowid, sourcePath, text) VALUES (?, ?, ?)",
                    arguments: [rowid, chunk.sourcePath, chunk.text]
                )
            }
        }
    }

    /// Removes all chunk rows for one note across the three chunk tables.
    func deleteChunks(sourcePath: String) throws {
        try dbQueue.write { db in
            try Self.deleteChunkRows(sourcePath: sourcePath, db: db)
        }
    }

    /// Clears every chunk row across the three chunk tables — used by the full reindex,
    /// which rebuilds the whole chunk store from disk.
    func deleteAllChunks() throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM chunk_vec")
            try db.execute(sql: "DELETE FROM chunk_fts")
            try db.execute(sql: "DELETE FROM chunk_meta")
        }
    }

    private static func deleteChunkRows(sourcePath: String, db: Database) throws {
        // chunk_vec has no sourcePath column, so delete it by the rowids chunk_meta holds.
        let rowids = try Int64.fetchAll(db, sql: "SELECT rowid FROM chunk_meta WHERE sourcePath = ?", arguments: [sourcePath])
        for rowid in rowids {
            try db.execute(sql: "DELETE FROM chunk_vec WHERE rowid = ?", arguments: [rowid])
        }
        try db.execute(sql: "DELETE FROM chunk_fts WHERE sourcePath = ?", arguments: [sourcePath])
        try db.execute(sql: "DELETE FROM chunk_meta WHERE sourcePath = ?", arguments: [sourcePath])
    }

    // MARK: - Chunk store: inferred-tag enrichment (background)

    /// Chunks whose deterministic tags are empty — the candidates for the LLM tag
    /// fallback (docs/ai-features-spec.md §3.1). Ordered oldest-first for stable batching.
    func chunksMissingTags(limit: Int) throws -> [ChunkRow] {
        try dbQueue.read { db in
            let rowids = try Int64.fetchAll(
                db,
                sql: "SELECT rowid FROM chunk_meta WHERE tags = '[]' ORDER BY rowid LIMIT ?",
                arguments: [limit]
            )
            return try Self.loadChunkRows(db: db, orderedRowids: rowids)
        }
    }

    /// Records model-proposed tags on one chunk, flipping its provenance to `.inferred`.
    /// A no-op if the id is gone (the note was re-indexed out from under the pass).
    func updateInferredTags(id: String, tags: [String]) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: "UPDATE chunk_meta SET tags = ?, tagSource = ? WHERE id = ?",
                arguments: [Self.encodeTags(tags), TagSource.inferred.rawValue, id]
            )
        }
    }

    // MARK: - Chunk store: query

    /// Vector KNN over `chunk_vec`, optionally pre-filtered to a candidate `sourcePath`
    /// set. `candidatePaths == nil` searches everything; a non-nil (even empty) set
    /// narrows to those notes. Pre-filters by resolving candidate rowids first and
    /// constraining the KNN to them, so a small filtered set doesn't lose recall to a
    /// global top-k. Results are ordered nearest-first.
    func vectorSearch(embedding: [Float], candidatePaths: Set<String>?, limit: Int) throws -> [ChunkRow] {
        guard !embedding.isEmpty, limit > 0 else { return [] }
        return try dbQueue.read { db in
            let queryVector = Self.vectorLiteral(embedding)
            let orderedRowids: [Int64]

            if let candidatePaths {
                guard !candidatePaths.isEmpty else { return [] }
                let candidateRowids = try Self.candidateRowids(sourcePaths: candidatePaths, db: db)
                guard !candidateRowids.isEmpty else { return [] }
                // The vendored sqlite-vec applies the KNN LIMIT *before* any extra
                // constraint and does not honor a `rowid IN (...)` pre-filter (confirmed
                // by NoteSearchIndexVectorTests.vectorSearchPreFiltersToCandidateSet). So
                // rank the FULL table (LIMIT = row count) and filter to the candidate
                // rowids in Swift — version-agnostic and lossless. The chunk store is
                // small (see file header), so ranking everything is cheap.
                let total = try Int64.fetchOne(db, sql: "SELECT count(*) FROM chunk_vec") ?? 0
                guard total > 0 else { return [] }
                let candidateSet = Set(candidateRowids)
                let ranked = try Int64.fetchAll(
                    db,
                    sql: "SELECT rowid FROM chunk_vec WHERE embedding MATCH ? ORDER BY distance LIMIT ?",
                    arguments: [queryVector, total]
                )
                orderedRowids = Array(ranked.filter { candidateSet.contains($0) }.prefix(limit))
            } else {
                orderedRowids = try Int64.fetchAll(
                    db,
                    sql: "SELECT rowid FROM chunk_vec WHERE embedding MATCH ? ORDER BY distance LIMIT ?",
                    arguments: [queryVector, limit]
                )
            }
            return try Self.loadChunkRows(db: db, orderedRowids: orderedRowids)
        }
    }

    /// FTS5 keyword search over `chunk_fts`, optionally pre-filtered to a candidate
    /// `sourcePath` set (same nil/empty semantics as `vectorSearch`). Ordered by rank.
    func chunkFTSSearch(matchExpression: String, candidatePaths: Set<String>?, limit: Int) throws -> [ChunkRow] {
        guard !matchExpression.isEmpty, limit > 0 else { return [] }
        return try dbQueue.read { db in
            var sql = "SELECT rowid FROM chunk_fts WHERE chunk_fts MATCH ?"
            var arguments: StatementArguments = [matchExpression]

            if let candidatePaths {
                guard !candidatePaths.isEmpty else { return [] }
                let placeholders = databaseQuestionMarks(count: candidatePaths.count)
                sql += " AND sourcePath IN (\(placeholders))"
                arguments += StatementArguments(Array(candidatePaths))
            }
            sql += " ORDER BY rank LIMIT ?"
            arguments += [limit]

            let rowids = try Int64.fetchAll(db, sql: sql, arguments: arguments)
            return try Self.loadChunkRows(db: db, orderedRowids: rowids)
        }
    }

    /// Every distinct tag across all chunks — for populating the Search tab's tag
    /// filter. Tags are stored per-chunk as JSON arrays, so this flattens + de-dups them.
    func distinctTags() throws -> [String] {
        try dbQueue.read { db in
            let encoded = try String.fetchAll(db, sql: "SELECT tags FROM chunk_meta")
            var seen = Set<String>()
            var result: [String] = []
            for json in encoded {
                for tag in Self.decodeTags(json) where seen.insert(tag).inserted {
                    result.append(tag)
                }
            }
            return result.sorted()
        }
    }

    /// The distinct source notes that have at least one chunk matching the given
    /// filters — the "filter-then-search" candidate set (docs/ai-features-spec.md §3.2).
    /// All arguments are ANDed; empty collections / `nil` impose no constraint on that
    /// dimension. `notesOnly` restricts to `fileType = "note"`. Takes plain values (not a
    /// higher-layer filter struct) so this GRDB layer stays free of service dependencies.
    func candidateSourcePaths(
        courseCodes: Set<String>,
        fileTypes: Set<String>,
        tags: Set<String>,
        dateRange: ClosedRange<Date>?,
        notesOnly: Bool
    ) throws -> Set<String> {
        try dbQueue.read { db in
            var clauses: [String] = []
            var arguments = StatementArguments()

            if !courseCodes.isEmpty {
                clauses.append("courseCode IN (\(databaseQuestionMarks(count: courseCodes.count)))")
                arguments += StatementArguments(Array(courseCodes))
            }
            if notesOnly {
                clauses.append("fileType = ?")
                arguments += ["note"]
            } else if !fileTypes.isEmpty {
                clauses.append("fileType IN (\(databaseQuestionMarks(count: fileTypes.count)))")
                arguments += StatementArguments(Array(fileTypes))
            }
            if let dateRange {
                clauses.append("lastModified BETWEEN ? AND ?")
                arguments += [Self.iso8601.string(from: dateRange.lowerBound), Self.iso8601.string(from: dateRange.upperBound)]
            }
            if !tags.isEmpty {
                // Tags are stored as a JSON array string (e.g. `["ml","gradients"]`), so a
                // membership test is a LIKE against the quoted tag token. An OR across the
                // filter tags = "has any of these tags". `%`/`_` in a tag are escaped so
                // they match literally (ESCAPE '\').
                let tagClauses = tags.map { _ in "tags LIKE ? ESCAPE '\\'" }
                clauses.append("(\(tagClauses.joined(separator: " OR ")))")
                for tag in tags {
                    arguments += ["%\"\(Self.escapeLike(tag))\"%"]
                }
            }

            let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
            let paths = try String.fetchAll(
                db,
                sql: "SELECT DISTINCT sourcePath FROM chunk_meta \(whereClause)",
                arguments: arguments
            )
            return Set(paths)
        }
    }

    /// Escapes `%`, `_`, and `\` in a value bound into a `LIKE ... ESCAPE '\'` pattern.
    private static func escapeLike(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    /// Resolves a `sourcePath` set to the chunk rowids under those notes.
    private static func candidateRowids(sourcePaths: Set<String>, db: Database) throws -> [Int64] {
        let placeholders = databaseQuestionMarks(count: sourcePaths.count)
        return try Int64.fetchAll(
            db,
            sql: "SELECT rowid FROM chunk_meta WHERE sourcePath IN (\(placeholders))",
            arguments: StatementArguments(Array(sourcePaths))
        )
    }

    /// Loads full `ChunkRow`s for the given rowids and returns them in that exact order
    /// (a KNN/FTS ranking), joining `chunk_meta` to `chunk_vec` for the embedding blob.
    private static func loadChunkRows(db: Database, orderedRowids: [Int64]) throws -> [ChunkRow] {
        guard !orderedRowids.isEmpty else { return [] }
        let placeholders = databaseQuestionMarks(count: orderedRowids.count)
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT m.rowid AS rowid, m.id AS id, m.sourcePath AS sourcePath, m.chunkIndex AS chunkIndex,
                   m.text AS text, m.courseCode AS courseCode, m.fileType AS fileType, m.heading AS heading,
                   m.tags AS tags, m.tagSource AS tagSource, m.lastModified AS lastModified,
                   v.embedding AS embedding
            FROM chunk_meta m
            JOIN chunk_vec v ON v.rowid = m.rowid
            WHERE m.rowid IN (\(placeholders))
            """,
            arguments: StatementArguments(orderedRowids)
        )
        var byRowid: [Int64: ChunkRow] = [:]
        for row in rows {
            let rowid: Int64 = row["rowid"] ?? 0
            byRowid[rowid] = ChunkRow(
                id: row["id"] ?? "",
                sourcePath: row["sourcePath"] ?? "",
                chunkIndex: row["chunkIndex"] ?? 0,
                text: row["text"] ?? "",
                embedding: decodeVector(row["embedding"]),
                courseCode: row["courseCode"] ?? "",
                fileType: row["fileType"] ?? "",
                heading: row["heading"],
                tags: decodeTags(row["tags"] ?? "[]"),
                tagSource: TagSource(rawValue: row["tagSource"] ?? "") ?? .userSet,
                lastModified: iso8601.date(from: row["lastModified"] ?? "") ?? .distantPast
            )
        }
        return orderedRowids.compactMap { byRowid[$0] }
    }

    // MARK: - Chunk store: encoding helpers

    /// Serializes a query/stored vector to sqlite-vec's JSON-text form (e.g. `"[1.0,2.0]"`).
    private static func vectorLiteral(_ embedding: [Float]) -> String {
        "[" + embedding.map { String($0) }.joined(separator: ",") + "]"
    }

    /// Decodes the raw `vec0` embedding blob (little-endian float32) back to `[Float]`.
    private static func decodeVector(_ value: DatabaseValue?) -> [Float] {
        guard let value, case let .blob(data) = value.storage else { return [] }
        let count = data.count / MemoryLayout<Float32>.size
        guard count > 0 else { return [] }
        return data.withUnsafeBytes { raw in
            let buffer = raw.bindMemory(to: Float32.self)
            return (0 ..< count).map { Float(buffer[$0]) }
        }
    }

    private static func encodeTags(_ tags: [String]) -> String {
        guard let data = try? JSONEncoder().encode(tags), let json = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return json
    }

    private static func decodeTags(_ json: String) -> [String] {
        guard let data = json.data(using: .utf8), let tags = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return tags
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
