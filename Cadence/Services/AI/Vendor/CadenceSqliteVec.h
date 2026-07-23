//
//  CadenceSqliteVec.h
//  Cadence
//
//  Tiny C shim exposed to Swift (via the app's bridging header) that registers the
//  vendored sqlite-vec extension onto a SPECIFIC, already-open SQLite connection.
//
//  Why per-connection instead of the process-wide sqlite3_auto_extension list:
//  in this app a global registration does NOT survive to GRDB's connection-open
//  (demonstrated: even registering before main() via a C constructor, vec0 was
//  gone by the time a connection opened). Some other in-process SQLite client
//  resets the global auto-extension list during its own setup — SwiftData/CoreData
//  is the probable but unconfirmed culprit. Registering directly on GRDB's
//  connection (via `Configuration.prepareDatabase`) is deterministic and immune to
//  that regardless of the cause. It
//  still needs no `load_extension()`/dlopen and therefore no entitlement, because
//  sqlite-vec is compiled into the app (with -DSQLITE_CORE, so it calls libsqlite3
//  directly rather than through the loadable-extension api routines).
//
//  This header deliberately pulls in NO SQLite headers; `sqlite3` is an opaque
//  forward declaration so nothing it exports to Swift depends on sqlite3.h.
//

#ifndef CADENCE_SQLITE_VEC_H
#define CADENCE_SQLITE_VEC_H

typedef struct sqlite3 sqlite3; // opaque; matches SQLite's own declaration

/// Registers sqlite-vec's `vec0` virtual table and `vec_*()` functions on `db`.
/// Returns SQLITE_OK (0) on success, otherwise a SQLite result code. Intended to
/// be called from GRDB's `Configuration.prepareDatabase` with `db.sqliteConnection`.
int cadence_register_sqlite_vec_on_connection(sqlite3 *db);

#endif /* CADENCE_SQLITE_VEC_H */
