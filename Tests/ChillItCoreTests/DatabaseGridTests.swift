import Foundation
import Testing
@testable import ChillItCore

struct DatabaseGridTests {
    private let table = DBTable(schema: "main", name: "orders", columns: [
        .init(name: "id", primaryKey: true), .init(name: "tenant", primaryKey: true), .init(name: "description")
    ])

    @Test func sortedFilteredRowsKeepOriginalIdentities() {
        var view = DBGridData(DBResult(columns: ["id", "name"], rows: [
            ["10", "Tea"], [nil, "Tea"], ["2", "coffee"], ["-1", "TEA"], ["2", "Water"]
        ]))
        view.toggleSort(0)
        #expect(view.visible == [3, 2, 4, 0, 1])
        view.toggleSort(0)
        #expect(view.visible == [0, 2, 4, 3, 1])
        view.setFilter("tea")
        #expect(view.visible == [0, 3, 1])
        view.toggleSort(0)
        #expect(view.visible == [0, 1, 3])
        view.stage("Chamomile", row: view.visible[2], column: 1)
        view.setFilter("chamomile")
        #expect(view.visible == [3])
        #expect(view.changes == [DBRowChange(kind: .update, original: ["-1", "TEA"], values: ["-1", "Chamomile"])])
        view.discard()
        #expect(view.visible.isEmpty)
    }

    @Test func editingTracksNetChangesAndRoundTripsNulls() throws {
        var view = DBGridData(DBResult(columns: ["id", "text"], rows: [["1", ""]]))
        view.stage(nil, row: 0, column: 1)
        #expect(view.changes.first?.values == ["1", nil])
        view.stage("", row: 0, column: 1)
        #expect(view.changes.isEmpty)
        let insertedID = view.insert()
        let newID = try #require(insertedID)
        view.stage("2", row: newID, column: 0)
        #expect(view.changes == [DBRowChange(kind: .insert, values: ["2", nil], supplied: [0])])
        view.delete(newID)
        #expect(view.visible == [0])
        #expect(view.changes.isEmpty)
        view.delete(0)
        #expect(view.changes == [DBRowChange(kind: .delete, original: ["1", ""])])
    }

    @Test func boundedRowsAndTruncatedValues() {
        var view = DBGridData(DBResult(columns: ["x"], rows: Array(repeating: ["foo"], count: 1_010)))
        #expect(view.visible.count == DBGridData.maximumRows)
        #expect(view.truncated)
        let inserted = view.insert()
        #expect(inserted == nil)
        view = DBGridData(DBResult(columns: ["x"], rows: [["ok"], [String(repeating: "x", count: 8_388_608)]]))
        #expect(view.truncated)
        #expect(view.visible == [0])
        view = DBGridData(DBResult(columns: ["x"], rows: [["abc…"]], lossy: true))
        let changed = view.stage("abc", row: 0, column: 0)
        #expect(!changed)
        #expect(view.changes.isEmpty)
    }

    @Test func exportKeepsNullsDuplicateNamesAndSpecialCharacters() throws {
        let view = DBGridData(DBResult(columns: ["a", "a", "a_2", "q"],
                                       rows: [[nil, "", "3.140000000000000001", "a,\"b\"\r\nc"]]))
        let csv = try view.export(.csv, ids: view.visible, fields: view.columns.indices)
        #expect(String(decoding: csv, as: UTF8.self) == "a,a,a_2,q\r\n,\"\",3.140000000000000001,\"a,\"\"b\"\"\r\nc\"")
        let json = try view.export(.json, ids: view.visible, fields: view.columns.indices)
        let objects = try JSONDecoder().decode([[String: String?]].self, from: json)
        #expect(objects == [["a": nil, "a_2": "", "a_2_2": "3.140000000000000001", "q": "a,\"b\"\r\nc"]])
        let selection = try view.export(.tsv, ids: [0], fields: 1..<3, headers: false)
        #expect(String(decoding: selection, as: UTF8.self) == "\"\"\t3.140000000000000001")
    }

    @Test func batchUsesOriginalValuesAndBoundParameters() throws {
        let update = DBRowChange(kind: .update, original: ["1", "2", nil], values: ["1", "2", "O'Brien"])
        let insert = DBRowChange(kind: .insert, values: ["3", "2", nil])
        let delete = DBRowChange(kind: .delete, original: ["4", "2", "secret"])
        let batch = try DBGridEdits.statements(for: [update, insert, delete], table: table, engine: .sqlServer)
        #expect(batch[0].sql == "UPDATE [main].[orders] SET [description] = ? WHERE [id] = ? AND [tenant] = ? AND [description] IS NULL")
        #expect(batch[0].parameters == ["O'Brien", "1", "2"])
        #expect(batch[1].parameters == insert.values)
        #expect(batch[2].parameters == delete.original)
        #expect(batch[2].sql == "DELETE FROM [main].[orders] WHERE [id] = ? AND [tenant] = ? AND [description] = ?")
    }

    @Test func preventsAmbiguousOrIncompleteWrites() {
        var metadata = table
        metadata.isView = true
        #expect(!DBGridEdits.supports(metadata))
        metadata.isView = false
        metadata.columns[2].type = "varbinary(128)"
        #expect(!DBGridEdits.supports(metadata))
        #expect(!DBGridEdits.supports(DBTable(name: "t", columns: [.init(name: "id")])))
        #expect(throws: DBGridEdits.Failure.self) {
            try DBGridEdits.statements(for: [.init(kind: .delete, original: ["1", nil, "text"])],
                                       table: table, engine: .sqlite)
        }
    }

    @Test func sqliteUsesDefaultsAndRollsBackBatchOnStaleRow() throws {
        var profile = DBProfile()
        profile.path = ":memory:"
        let connection = try DBConnection(profile: profile, password: "", create: true)
        defer { connection.close() }
        _ = try connection.execute("""
            CREATE TABLE things(id INTEGER PRIMARY KEY, value TEXT COLLATE NOCASE, n INTEGER DEFAULT 10);
            INSERT INTO things(value) VALUES ('apple'), ('orange');
            """, limit: 10)
        let meta = try #require(try connection.tables().first { $0.name == "things" })
        func snapshot() throws -> DBResult {
            try #require(try connection.execute("SELECT * FROM things ORDER BY id", limit: 10).first)
        }
        var grid = DBGridData(try snapshot())
        let insertedID = grid.insert()
        let id = try #require(insertedID)
        grid.stage("pear", row: id, column: 1)
        try connection.apply(DBGridEdits.statements(for: grid.changes, table: meta, engine: .sqlite))
        let inserted = try snapshot()
        #expect(inserted.rows.last == ["3", "pear", "10"])

        grid = DBGridData(inserted)
        grid.delete(0)
        grid.stage("new", row: 1, column: 1)
        _ = try connection.execute("UPDATE things SET value = 'Orange' WHERE id = 2", limit: 10)
        let batch = try DBGridEdits.statements(for: grid.changes, table: meta, engine: .sqlite)
        #expect(throws: (any Error).self) { try connection.apply(batch) }
        let current = try snapshot()
        #expect(current.rows.count == 3)
        #expect(current.rows[0][1] == "apple")
        #expect(current.rows[1][1] == "Orange")
    }
}
