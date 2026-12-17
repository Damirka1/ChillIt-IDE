import Foundation
import Dispatch
import CSystemSQLite

final class SQLiteSession: DBSession {
    private var handle: OpaquePointer?
    private let interruptLock = NSLock()
    private var cancelled = false
    private var deadline: UInt64 = 0
    private var manual = false
    private let timeout: Int
    private let readOnly: Bool
    private let maxBytes = 16 * 1024 * 1024

    init(_ profile: DBProfile, create: Bool) throws {
        timeout = min(3600, max(1, profile.timeout))
        readOnly = profile.readOnly
        guard !profile.path.isEmpty, !profile.path.utf8.contains(0) else {
            throw DBDriverError(L("Select a SQLite file."))
        }
        let flags = (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE) | SQLITE_OPEN_FULLMUTEX
        if create && profile.path != ":memory:" {
            guard !readOnly else { throw DBDriverError(L("Read-only connection.")) }
            // SQLITE_OPEN_CREATE would silently open a file that already exists.
            try Data().write(to: URL(fileURLWithPath: profile.path), options: .withoutOverwriting)
        }
        var db: OpaquePointer?
        let code = sqlite3_open_v2(profile.path, &db, flags, nil)
        guard code == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite \(code)"
            if let db { sqlite3_close_v2(db) }
            throw DBDriverError(message)
        }
        handle = db
        sqlite3_busy_timeout(db, Int32(min(5000, timeout * 1000)))
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, Int32(maxBytes))
        do {
            guard readOnly || sqlite3_db_readonly(db, "main") == 0 else {
                throw DBDriverError(L("This database requires a read-only connection."))
            }
            if readOnly, chill_restrict_attachments(db) != SQLITE_OK { throw failure(db) }
            try command("PRAGMA foreign_keys=ON")
            try command("PRAGMA trusted_schema=OFF")
            // Opening an existing file alone does not validate its header.
            try command("SELECT 1 FROM main.sqlite_master LIMIT 1")
        } catch {
            close()
            throw error
        }
    }

    private func failure(_ db: OpaquePointer) -> DBDriverError {
        DBDriverError(String(cString: sqlite3_errmsg(db)))
    }

    private func beginOperation() throws -> OpaquePointer {
        guard let db = handle else { throw DBDriverError(L("Connection closed.")) }
        deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeout) * 1_000_000_000
        interruptLock.withLock { cancelled = false }
        sqlite3_progress_handler(db, 2000, { context in
            let session = Unmanaged<SQLiteSession>.fromOpaque(context!).takeUnretainedValue()
            return session.shouldStop ? 1 : 0
        }, Unmanaged.passUnretained(self).toOpaque())
        return db
    }

    private var shouldStop: Bool {
        interruptLock.withLock { cancelled } || DispatchTime.now().uptimeNanoseconds > deadline
    }

    private func command(_ sql: String) throws {
        guard let db = handle else { throw DBDriverError(L("Connection closed.")) }
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure(db) }
    }

    var inTransaction: Bool { handle.map { sqlite3_get_autocommit($0) == 0 } ?? false }
    func setManual(_ manual: Bool) throws {
        guard !inTransaction || manual else { throw DBDriverError(L("Commit or roll back first.")) }
        self.manual = manual
    }
    func commit() throws { if inTransaction { try command("COMMIT") } }
    func rollback() throws { if inTransaction { try command("ROLLBACK") } }
    func cancel() {
        interruptLock.withLock {
            cancelled = true
            if let handle { sqlite3_interrupt(handle) }
        }
    }
    func close() {
        let db = interruptLock.withLock {
            let old = handle
            handle = nil
            return old
        }
        if let db { sqlite3_close_v2(db) }
    }

    func tables() throws -> [DBTable] {
        let sql = """
            SELECT m.name, m.type, m.sql, c.name, c.type, c.pk, c."notnull"
            FROM main.sqlite_master AS m LEFT JOIN pragma_table_info(m.name, 'main') AS c
            WHERE m.type IN ('table', 'view') AND m.name NOT LIKE 'sqlite\\_%' ESCAPE '\\'
            ORDER BY m.name COLLATE NOCASE, c.cid
            """
        let result = try run(sql, limit: 50000, startTransaction: false)
        guard let data = result.first, !data.truncated, !data.lossy else {
            throw DBDriverError(L("Schema exceeds the metadata limit."))
        }
        var tables = [DBTable]()
        for row in data.rows {
            guard let name = row[0] else { continue }
            if tables.last?.name != name {
                tables.append(DBTable(schema: "main", name: name, isView: row[1] == "view", ddl: row[2]))
            }
            guard let column = row[3] else { continue }
            let key = row[5] != "0"
            tables[tables.count - 1].columns.append(DBColumn(name: column, type: row[4] ?? "",
                primaryKey: key, nullable: !key && row[6] == "0"))
        }
        return tables
    }

    func execute(_ sql: String, limit: Int) throws -> [DBResult] {
        try run(sql, limit: limit, startTransaction: true)
    }

    private func run(_ sql: String, limit: Int, startTransaction: Bool) throws -> [DBResult] {
        let db = try beginOperation()
        defer { sqlite3_progress_handler(db, 0, nil, nil) }
        var bytesLeft = maxBytes
        var results = [DBResult]()
        try sql.withCString { start in
            var tail: UnsafePointer<CChar>? = start
            // The native parser advances over strings, comments and entire trigger bodies.
            while let cursor = tail, cursor.pointee != 0 {
                if shouldStop { throw DBDriverError(L("Query cancelled or timed out.")) }
                var prepared: OpaquePointer?
                guard sqlite3_prepare_v2(db, cursor, -1, &prepared, &tail) == SQLITE_OK else { throw failure(db) }
                guard let stmt = prepared else { continue }
                defer { sqlite3_finalize(stmt) }
                if readOnly, sqlite3_stmt_readonly(stmt) == 0 { throw DBDriverError(L("Read-only connection.")) }
                if startTransaction, manual, !inTransaction { try command("BEGIN") }
                let count = sqlite3_column_count(stmt)
                var result = DBResult(columns: (0..<count).map { String(cString: sqlite3_column_name(stmt, $0)) })
                let before = sqlite3_total_changes(db)
                while true {
                    let step = sqlite3_step(stmt)
                    if step == SQLITE_DONE { break }
                    guard step == SQLITE_ROW else { throw failure(db) }
                    if result.rows.count >= limit || bytesLeft < Int(count) * 32 {
                        result.truncated = true
                        break
                    }
                    bytesLeft -= Int(count) * 32
                    var row = [String?]()
                    for index in 0..<count {
                        switch sqlite3_column_type(stmt, index) {
                        case SQLITE_NULL: row.append(nil)
                        case SQLITE_BLOB:
                            row.append("<BLOB · \(sqlite3_column_bytes(stmt, index)) B>")
                            result.lossy = true
                        default:
                            guard let text = sqlite3_column_text(stmt, index) else { throw failure(db) }
                            let size = Int(sqlite3_column_bytes(stmt, index))
                            let length = min(size, bytesLeft, 256 * 1024)
                            let value = String(decoding: UnsafeBufferPointer(start: text, count: length), as: UTF8.self)
                            row.append(length < size ? value + "…" : value)
                            bytesLeft -= length
                            if length < size { result.lossy = true }
                        }
                    }
                    result.rows.append(row)
                }
                if count == 0 {
                    result.affected = before == sqlite3_total_changes(db) ? 0 : Int(sqlite3_changes(db))
                }
                // Avoid retaining a result object for every statement in a large import.
                if results.count == 128 { results.removeFirst() }
                results.append(result)
            }
        }
        return results
    }

    func apply(_ statements: [DBWriteStatement]) throws {
        guard !readOnly else { throw DBDriverError(L("Read-only connection.")) }
        let db = try beginOperation()
        defer { sqlite3_progress_handler(db, 0, nil, nil) }
        if manual, !inTransaction { try command("BEGIN") }
        try command("SAVEPOINT chillit_grid")
        do {
            for change in statements {
                if shouldStop { throw DBDriverError(L("Query cancelled or timed out.")) }
                var prepared: OpaquePointer?
                guard sqlite3_prepare_v2(db, change.sql, -1, &prepared, nil) == SQLITE_OK,
                      let stmt = prepared else { throw failure(db) }
                defer { sqlite3_finalize(stmt) }
                guard Int(sqlite3_bind_parameter_count(stmt)) == change.parameters.count else {
                    throw DBDriverError(L("Incorrect SQL parameter count."))
                }
                for (offset, value) in change.parameters.enumerated() {
                    let index = Int32(offset + 1)
                    let status = value.map { chill_bind_text(stmt, index, $0, Int32($0.utf8.count)) }
                        ?? sqlite3_bind_null(stmt, index)
                    if status != SQLITE_OK { throw failure(db) }
                }
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw failure(db) }
                guard sqlite3_changes(db) == 1 else { throw DBDriverError(L("Row changed. Refresh the table.")) }
            }
            try command("RELEASE chillit_grid")
        } catch {
            sqlite3_progress_handler(db, 0, nil, nil)
            if inTransaction {
                do {
                    try command("ROLLBACK TO chillit_grid")
                    try command("RELEASE chillit_grid")
                } catch { try rollback() }
            }
            throw error
        }
    }
}
