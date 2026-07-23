//
//  SqliteVecLoader.swift
//  Cadence
//
//  Swift-facing helper that wires the vendored sqlite-vec extension onto GRDB
//  connections, via the per-connection C shim exposed through the bridging header.
//
//  Use `SqliteVecLoader.configuration()` when opening the vector-store database so
//  that every connection GRDB opens (a `DatabaseQueue`'s single connection, or each
//  connection in a `DatabasePool`) gets sqlite-vec's `vec0` virtual table and
//  `vec_*()` functions. Registration is per-connection and deterministic — it does
//  NOT rely on the process-wide `sqlite3_auto_extension` list, which some other
//  in-process SQLite client (probably SwiftData/CoreData, unconfirmed) resets in
//  this app so that a global registration never reaches GRDB's connection.
//
//  No `load_extension()`/dlopen and no entitlement are involved: sqlite-vec is
//  compiled into the app and linked against the same system libsqlite3 as GRDB.
//

import Foundation
import GRDB

enum SqliteVecLoader {
    /// An error thrown from `prepareDatabase` if sqlite-vec fails to register on a
    /// freshly-opened connection (result code is the raw SQLite code).
    struct RegistrationError: Error {
        let resultCode: Int32
    }

    /// Returns a GRDB `Configuration` (derived from `base`) that registers
    /// sqlite-vec on every connection it opens. Pass this to `DatabaseQueue`/
    /// `DatabasePool` for the vector-store database.
    nonisolated static func configuration(base: Configuration = Configuration()) -> Configuration {
        var config = base
        config.prepareDatabase { db in
            let rc = cadence_register_sqlite_vec_on_connection(db.sqliteConnection)
            guard rc == 0 else { throw RegistrationError(resultCode: rc) }
        }
        return config
    }
}
