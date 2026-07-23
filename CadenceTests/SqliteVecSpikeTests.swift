//
//  SqliteVecSpikeTests.swift
//  CadenceTests
//
//  TEMPORARY spike test (see the sqlite-vec load-mechanism spike). Proves that
//  the vendored sqlite-vec extension — registered per-connection via
//  `SqliteVecLoader.configuration()` (GRDB `prepareDatabase` → the C shim) — is
//  available on a SQLite connection GRDB opens, including an in-memory
//  `DatabaseQueue`, mirroring NoteSearchIndex's in-memory constructor pattern.
//  Delete once the vector-store feature has its own real tests.
//
//  These tests assert the CAPABILITY (vec_version present, vec0 KNN works). The
//  per-connection registration is deterministic and unaffected by Swift Testing's
//  parallelism or by whatever resets the process-wide auto-extension list in this
//  app (a global registration does not survive to connection-open here).
//

@testable import Cadence
import Foundation
import GRDB
import Testing

struct SqliteVecSpikeTests {
    /// Pure load-bearing-mechanism proof, isolated from any vec0 SQL syntax: if
    /// `vec_version()` resolves on a fresh GRDB in-memory connection, the load-time
    /// auto_extension registration reached the same libsqlite3 GRDB opens.
    @Test func vecVersionAvailableOnInMemoryGRDBConnection() throws {
        let dbQueue = try DatabaseQueue(configuration: SqliteVecLoader.configuration()) // in-memory
        let version = try dbQueue.read { db in
            try String.fetchOne(db, sql: "SELECT vec_version()")
        }
        let unwrapped = try #require(version)
        #expect(unwrapped.hasPrefix("v"))
    }

    /// End-to-end vec0 virtual table on an in-memory GRDB connection: create,
    /// insert two 4-float rows, and run a KNN query. The exact-match row must come
    /// back first.
    @Test func vec0KnnQueryReturnsNearestRow() throws {
        let dbQueue = try DatabaseQueue(configuration: SqliteVecLoader.configuration()) // in-memory
        try dbQueue.write { db in
            try db.execute(sql: "CREATE VIRTUAL TABLE t USING vec0(embedding FLOAT[4])")
            try db.execute(
                sql: "INSERT INTO t(rowid, embedding) VALUES (?, ?)",
                arguments: [1, "[1.0, 2.0, 3.0, 4.0]"]
            )
            try db.execute(
                sql: "INSERT INTO t(rowid, embedding) VALUES (?, ?)",
                arguments: [2, "[9.0, 9.0, 9.0, 9.0]"]
            )
        }

        let nearestRowid = try dbQueue.read { db in
            try Int64.fetchOne(
                db,
                sql: """
                SELECT rowid FROM t
                WHERE embedding MATCH ?
                ORDER BY distance
                LIMIT 1
                """,
                arguments: ["[1.0, 2.0, 3.0, 4.0]"]
            )
        }
        #expect(nearestRowid == 1)
    }
}
