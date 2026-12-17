import Testing
@testable import ChillItCore

struct DatabaseAITests {
    @Test func draftsIncludeOnlyReviewedMetadata() {
        let table = DBTable(schema: "app", name: "items", columns: [
            DBColumn(name: "id", type: "INTEGER", primaryKey: true, nullable: false)
        ], ddl: "CREATE TABLE items (id INTEGER, private TEXT DEFAULT 'hidden-value')")
        for action in DatabaseAIAction.allCases {
            let draft = action.draft(engine: .postgresql, table: table, sql: "", error: nil)
            #expect(draft.contains("PostgreSQL"))
            #expect(draft.contains("\"app\".\"items\""))
            #expect(draft.contains("\"id\" INTEGER PRIMARY KEY NOT NULL"))
            #expect(!draft.contains("hidden-value"))
        }
    }

    @Test func SQLRedactsLiteralsAndDropsDriverDetails() {
        let sql = "SELECT id FROM items WHERE note = $q$private value$q$ AND cost = 472 /* hidden */ -- also hidden"
        let draft = DatabaseAIAction.fix.draft(engine: .postgresql, table: nil, sql: sql,
                                             error: "duplicate key (secret-value) on host example.org")
        #expect(draft.contains("SELECT id FROM items WHERE note = ? AND cost = ?"))
        for text in ["private value", "472", "hidden", "secret-value", "example.org"] {
            #expect(!draft.contains(text))
        }
    }

    @Test func SQLWithPasswordsIsOmitted() {
        let draft = DatabaseAIAction.explain.draft(engine: .mysql, table: nil,
                                                  sql: "ALTER USER someone IDENTIFIED BY privateValue;", error: nil)
        #expect(!draft.contains("privateValue"))
    }

    @Test func largeDraftsAreBounded() {
        let table = DBTable(name: "items", columns: (0..<1000).map {
            DBColumn(name: "name_\($0)", type: String(repeating: "TEXT", count: 90))
        })
        let draft = DatabaseAIAction.generate.draft(engine: .sqlite, table: table,
                                                    sql: String(repeating: "SELECT id; ", count: 4_000), error: nil)
        #expect(draft.utf8.count < 16_000)
        #expect(!draft.contains("name_999"))
    }
}
