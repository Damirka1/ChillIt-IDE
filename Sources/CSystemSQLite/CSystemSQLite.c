#include "CSystemSQLite.h"

#ifndef SQLITE_CALLBACK
#define SQLITE_CALLBACK
#endif

int chill_bind_text(sqlite3_stmt *statement, int index, const char *text, int count) {
    return sqlite3_bind_text(statement, index, text, count, SQLITE_TRANSIENT);
}

// A read-only connection to the main file must not gain access to a writable file.
static int SQLITE_CALLBACK read_only(void *context, int op, const char *a, const char *b,
                                     const char *schema, const char *trigger) {
    return op == SQLITE_ATTACH || op == SQLITE_DETACH ? SQLITE_DENY : SQLITE_OK;
}

int chill_restrict_attachments(sqlite3 *db) {
    return sqlite3_set_authorizer(db, read_only, 0);
}
