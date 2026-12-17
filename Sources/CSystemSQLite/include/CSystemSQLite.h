#pragma once
#ifdef _WIN32
#include <winsqlite/winsqlite3.h>
#else
#include <sqlite3.h>
#endif

int chill_bind_text(sqlite3_stmt *statement, int index, const char *text, int count);
int chill_restrict_attachments(sqlite3 *db);
