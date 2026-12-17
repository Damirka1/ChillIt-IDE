import Testing
@testable import ChillItCore

struct DatabaseScriptTests {
    @Test func postgresqlDollarQuotingAndNestedComments() {
        let sql = """
        /* outer /* inner ; */ still comment */
        CREATE FUNCTION f() RETURNS TEXT AS $body$
        BEGIN
            RETURN 'a;b';
        END;
        $body$ LANGUAGE plpgsql;
        SELECT E'it\\'s;ok', $$dollar;string$$;
        """
        let script = SQLScript(sql, engine: .postgresql)
        #expect(script.statements.count == 2)
        #expect(script.statements[0].sql.contains("$body$"))
        #expect(script.statements[1].sql.hasPrefix("SELECT"))
    }

    @Test func sqlServerSplitsOnlyOnGoBatches() {
        let sql = """
        DECLARE @x INT = 1;
        SELECT [my;col] FROM [dbo].[users] WHERE id = @x;
        GO
        SELECT 2;
        """
        let script = SQLScript(sql, engine: .sqlServer)
        #expect(script.statements.count == 2)
        #expect(script.statements[0].sql.contains("DECLARE @x"))
        #expect(script.statements[0].sql.contains("SELECT [my;col]"))
        #expect(script.statements[1].sql == "SELECT 2;")
    }

    @Test func mysqlDelimiterAndHashComments() {
        let sql = """
        # comment with ; inside
        DELIMITER //
        CREATE PROCEDURE p()
        BEGIN
            SELECT 'it\\';s';
        END//
        DELIMITER ;
        SELECT `col;name` FROM `items`;
        """
        let script = SQLScript(sql, engine: .mysql)
        #expect(script.statements.count == 2)
        #expect(script.statements[0].sql.contains("CREATE PROCEDURE"))
        #expect(script.statements[1].sql == "SELECT `col;name` FROM `items`")
    }

    @Test func sqliteTriggerAndCurrentStatement() {
        let sql = "SELECT 1;\nCREATE TRIGGER tr AFTER INSERT ON t BEGIN INSERT INTO log VALUES (1); END;\nSELECT 2;"
        let script = SQLScript(sql, engine: .sqlite)
        #expect(script.statements.count == 3)
        #expect(script.current(at: 0)?.sql == "SELECT 1")
        #expect(script.current(at: 20)?.sql.hasPrefix("CREATE TRIGGER") == true)
        #expect(script.current(at: sql.count)?.sql == "SELECT 2")
    }

    @Test func destructiveWarningsAndReadOnlyGuard() {
        let script = SQLScript("""
        DELETE FROM users;
        DELETE FROM users WHERE id = 1;
        UPDATE users SET active = 0;
        UPDATE users SET active = 1 WHERE id = 1;
        DROP TABLE tmp;
        TRUNCATE TABLE logs;
        """, engine: .postgresql)
        #expect(script.statements.count == 6)
        #expect(script.statements[0].warnings == ["DELETE"])
        #expect(script.statements[1].warnings.isEmpty)
        #expect(script.statements[2].warnings == ["UPDATE"])
        #expect(script.statements[3].warnings.isEmpty)
        #expect(script.statements[4].warnings == ["DROP"])
        #expect(script.statements[5].warnings == ["TRUNCATE"])

        #expect(DBEngine.postgresql.isReadQuery("SELECT * FROM users"))
        #expect(DBEngine.postgresql.isReadQuery("WITH c AS (SELECT 1) SELECT * FROM c"))
        #expect(!DBEngine.postgresql.isReadQuery("SELECT * INTO copy FROM users"))
        #expect(!DBEngine.mysql.isReadQuery("SELECT 1 /*! DROP TABLE x */"))
        #expect(!DBEngine.sqlServer.isReadQuery("SELECT 1; SELECT 2"))
        #expect(DBEngine.sqlServer.isReadQuery("SELECT 1;"))
    }

    @Test func previewAndQuotingAcrossDialects() {
        let table = DBTable(schema: "public", name: "order items", columns: [
            .init(name: "id", primaryKey: true), .init(name: "name")
        ])
        #expect(DBEngine.postgresql.preview(table, limit: 50, offset: 10)
            == #"SELECT * FROM "public"."order items" ORDER BY "id" LIMIT 50 OFFSET 10"#)
        #expect(DBEngine.mysql.preview(table, limit: 50, offset: 0)
            == "SELECT * FROM `public`.`order items` ORDER BY `id` LIMIT 50 OFFSET 0")
        #expect(DBEngine.sqlServer.preview(table, limit: 50, offset: 0)
            == "SELECT * FROM [public].[order items] ORDER BY [id] OFFSET 0 ROWS FETCH NEXT 50 ROWS ONLY")
        let noKey = DBTable(schema: "dbo", name: "logs", columns: [.init(name: "msg")])
        #expect(DBEngine.sqlServer.preview(noKey, limit: 20, offset: 0)
            == "SELECT * FROM [dbo].[logs] ORDER BY (SELECT NULL) OFFSET 0 ROWS FETCH NEXT 20 ROWS ONLY")
    }
}
