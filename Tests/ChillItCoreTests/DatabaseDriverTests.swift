import Foundation
import Testing
@testable import ChillItCore

struct DatabaseDriverTests {
    private func fixture(_ test: (DBConnection, DBProfile) throws -> Void) throws {
        var profile = DBProfile()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("база \(UUID()).sqlite")
        profile.path = WorkspacePaths.display(file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(throws: (any Error).self) { try DBConnection(profile: profile, password: "") }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let db = try DBConnection(profile: profile, password: "", create: true)
        defer { db.close() }
        try test(db, profile)
    }

    @Test func nativeScriptMetadataAndCells() throws {
        try fixture { db, _ in
            let results = try db.execute("""
            CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT NOT NULL);
            CREATE TABLE log (entry TEXT);
            CREATE TRIGGER add_user AFTER INSERT ON users BEGIN
                INSERT INTO log VALUES ('new;user');
                INSERT INTO log VALUES (new.name);
            END;
            INSERT INTO users VALUES (1, 'Дамир');
            CREATE VIEW names AS SELECT name FROM users;
            SELECT * FROM log ORDER BY rowid;
            SELECT NULL, '', X'0001', 9007199254740993;
            """, limit: 100)
            #expect(results.count == 7)
            #expect(results[5].rows == [["new;user"], ["Дамир"]])
            #expect(results[6].lossy)
            #expect(results[6].rows[0][0] == nil)
            #expect(results[6].rows[0][1] == "")
            #expect(results[6].rows[0][3] == "9007199254740993")
            let tables = try db.tables()
            #expect(tables.first { $0.name == "names" }?.isView == true)
            let users = try #require(tables.first { $0.name == "users" })
            #expect(users.columns[0].primaryKey)
            #expect(!users.columns[1].nullable)
            let page = try db.execute("SELECT * FROM log", limit: 1)
            #expect(page.first?.truncated == true)
            #expect(page.first?.rows.count == 1)
        }
    }

    @Test func readOnlyAndClose() throws {
        try fixture { db, profile in
            _ = try db.execute("CREATE TABLE t(x)", limit: 10)
            #expect(throws: (any Error).self) { try DBConnection(profile: profile, password: "", create: true) }
            var readProfile = profile
            readProfile.readOnly = true
            let other = try DBConnection(profile: readProfile, password: "")
            #expect(try other.tables().count == 1)
            #expect(throws: (any Error).self) { try other.execute("DELETE FROM t", limit: 10) }
            #expect(throws: (any Error).self) { try other.execute("ATTACH ':memory:' AS a", limit: 10) }
            other.close()
            other.close()
            #expect(throws: (any Error).self) { try other.tables() }
        }
    }

    @Test func transactionalEditsAndRollback() throws {
        try fixture { db, _ in
            _ = try db.execute("CREATE TABLE t(id INTEGER PRIMARY KEY, x TEXT)", limit: 10)
            let add = DBWriteStatement(sql: "INSERT INTO t VALUES (?, ?)", parameters: ["1", "O'Brien"])
            let stale = DBWriteStatement(sql: "DELETE FROM t WHERE id=?", parameters: ["2"])
            #expect(throws: (any Error).self) { try db.apply([add, stale]) }
            #expect(try db.execute("SELECT * FROM t", limit: 10)[0].rows.isEmpty)
            try db.setManual(true)
            try db.apply([add])
            #expect(db.inTransaction)
            try db.rollback()
            #expect(!db.inTransaction)
            try db.apply([add])
            try db.commit()
            try db.setManual(false)
            #expect(try db.execute("SELECT x FROM t", limit: 10)[0].rows == [["O'Brien"]])
        }
    }

    @Test func driversArePinned() throws {
        #expect(DBDriverPackage(engine: .sqlite) == nil)
        let mysql = try #require(DBDriverPackage(engine: .mysql))
        #expect(mysql.url == DBDriverPackage(engine: .mariadb)?.url)
        for engine in DBEngine.allCases where engine != .sqlite {
            let driver = try #require(DBDriverPackage(engine: engine))
            #expect(driver.url.scheme == "https")
            #expect(driver.digest.count == 64)
            #expect(throws: (any Error).self) { try driver.verify(Data(repeating: 0, count: driver.byteCount)) }
        }
    }
}
