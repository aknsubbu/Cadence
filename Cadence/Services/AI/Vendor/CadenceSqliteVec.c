//
//  CadenceSqliteVec.c
//  Cadence
//
//  Per-connection sqlite-vec registration shim.
//
//  This whole target is compiled with -DSQLITE_CORE (see build settings), which
//  makes sqlite-vec call the system libsqlite3 functions directly instead of
//  routing through the loadable-extension `sqlite3_api_routines` thunk. That lets
//  us invoke `sqlite3_vec_init` on an already-open connection and pass NULL for
//  the (now-ignored) api-routines argument.
//

#include <sqlite3.h>

#include "CadenceSqliteVec.h"
#include "sqlite-vec.h"

int cadence_register_sqlite_vec_on_connection(sqlite3 *db) {
    char *errMsg = 0;
    int rc = sqlite3_vec_init(db, &errMsg, 0);
    // sqlite3_vec_init allocates errMsg via sqlite3_mprintf on failure; free it
    // here so the Swift caller only has to inspect the result code.
    if (errMsg) {
        sqlite3_free(errMsg);
    }
    return rc;
}
