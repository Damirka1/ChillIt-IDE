import Foundation

/// Spans use Character offsets, just like the editor. Delimiters inside strings,
/// quoted identifiers and comments never select a different statement.
public struct SQLScript {
    public enum Kind { case word, quoted, comment, number, symbol }
    public struct Token {
        public let kind: Kind
        public let text: String
        public let offset: Int
    }

    public static let keywords = Set("""
    SELECT DISTINCT FROM WHERE ORDER BY GROUP HAVING LIMIT OFFSET FETCH FIRST NEXT ROWS ONLY ASC DESC WITH RECURSIVE
    INSERT INTO VALUES RETURNING UPDATE SET DELETE MERGE REPLACE ON CONFLICT DO NOTHING AS JOIN USING INNER OUTER
    LEFT RIGHT FULL CROSS AND OR NOT IS NULL IN LIKE ILIKE BETWEEN EXISTS CASE WHEN THEN ELSE END TRUE FALSE
    CREATE TABLE VIEW INDEX DATABASE SCHEMA UNIQUE PRIMARY KEY FOREIGN REFERENCES DEFAULT CONSTRAINT ALTER ADD
    DROP TRUNCATE COLUMN BEGIN COMMIT ROLLBACK TRANSACTION SAVEPOINT RELEASE IF UNION ALL EXCEPT INTERSECT
    EXPLAIN ANALYZE SHOW DESCRIBE USE TOP EXEC EXECUTE PROCEDURE FUNCTION DECLARE GO PRAGMA INT INTEGER TEXT
    VARCHAR DATE BOOLEAN NUMERIC TIMESTAMP COUNT SUM MIN MAX AVG COALESCE CAST OVER PARTITION
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    public static func tokens(_ sql: String, engine: DBEngine) -> [Token] {
        let chars = Array(sql)
        var result: [Token] = []
        var i = 0
        let mysql = engine == .mysql || engine == .mariadb
        func at(_ n: Int) -> Character? { n < chars.count ? chars[n] : nil }
        while i < chars.count {
            let start = i, c = chars[i]
            i += 1
            let kind: Kind
            if (c == "-" && at(i) == "-") || (mysql && c == "#") {
                kind = .comment
                while i < chars.count && !chars[i].isNewline { i += 1 }
            } else if c == "/" && at(i) == "*" {
                kind = .comment
                i += 1
                var depth = 1
                while depth > 0 && i < chars.count {
                    if at(i) == "*" && at(i + 1) == "/" { depth -= 1; i += 2 }
                    else if (engine == .postgresql || engine == .sqlServer) && at(i) == "/" && at(i + 1) == "*" {
                        depth += 1; i += 2
                    } else { i += 1 }
                }
            } else if c == "'" || c == "\"" || c == "\u{60}" || (c == "[" && (engine == .sqlite || engine == .sqlServer)) {
                kind = .quoted
                let close: Character = c == "[" ? "]" : c
                let escapes = mysql || (engine == .postgresql && start > 0 && chars[start - 1].uppercased() == "E")
                while i < chars.count {
                    let value = chars[i]
                    i += 1
                    if value == close {
                        if at(i) == close { i += 1 } else { break }
                    } else if value == "\\" && escapes && i < chars.count { i += 1 }
                }
            } else if c == "$" && engine == .postgresql {
                var j = i
                while let x = at(j), x.isLetter || x.isNumber || x == "_" { j += 1 }
                if at(j) == "$" {
                    kind = .quoted
                    let tag = chars[start...j]
                    i = j + 1
                    while i < chars.count && !chars[i...].starts(with: tag) { i += 1 }
                    i = min(chars.count, i + tag.count)
                } else { kind = .symbol }
            } else if c.isLetter || c == "_" || c.isNumber {
                kind = c.isNumber ? .number : .word
                while let x = at(i), x.isLetter || x.isNumber || x == "_" { i += 1 }
            } else {
                kind = .symbol
                if c.isWhitespace { while let x = at(i), x.isWhitespace { i += 1 } }
            }
            result.append(Token(kind: kind, text: String(chars[start..<i]), offset: start))
        }
        return result
    }

    public struct Statement: Equatable {
        public let sql: String
        public let offset: Int
        public let warnings: [String]
    }
    public let statements: [Statement]

    public init(_ sql: String, engine: DBEngine) {
        let chars = Array(sql)
        let tokens = Self.tokens(sql, engine: engine)
        var items: [Statement] = []
        var start = 0, delimiter = ";", skipUntil = 0
        var words: [String] = []
        var hasCode = false, trigger = false, depth = 0
        func finish(_ end: Int) {
            if hasCode {
                var warnings = words.filter { ["DROP", "TRUNCATE"].contains($0) }
                if !words.contains("WHERE") { warnings += words.filter { $0 == "DELETE" || $0 == "UPDATE" } }
                items.append(Statement(sql: String(chars[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines),
                                       offset: start, warnings: warnings))
            }
            words = []
            hasCode = false
            trigger = false
            depth = 0
        }
        for token in tokens where token.offset >= skipUntil {
            let i = token.offset
            let word = token.text.uppercased()
            if token.kind == .comment || token.text.first?.isWhitespace == true { continue }
            if (engine == .sqlServer && word == "GO") ||
                ((engine == .mysql || engine == .mariadb) && word == "DELIMITER" && !hasCode) {
                let lineStart = (chars[..<i].lastIndex(where: \.isNewline) ?? -1) + 1
                let lineEnd = chars[i...].firstIndex(where: \.isNewline) ?? chars.count
                let parts = String(chars[lineStart..<lineEnd]).split(whereSeparator: \.isWhitespace)
                if parts.first?.uppercased() == word && ((word == "GO" && parts.count == 1) ||
                    (word == "DELIMITER" && parts.count == 2)) {
                    finish(lineStart)
                    if word == "DELIMITER" { delimiter = String(parts[1]) }
                    start = lineEnd
                    skipUntil = start
                    continue
                }
            }
            // T-SQL variables and procedures live for a batch, not an individual line.
            if engine != .sqlServer && depth == 0 && token.kind == .symbol && chars[i...].starts(with: delimiter) {
                finish(i)
                start = i + delimiter.count
                skipUntil = start
                continue
            }
            hasCode = true
            if token.kind == .word {
                words.append(word)
                if engine == .sqlite && word == "TRIGGER" && words.first == "CREATE" { trigger = true }
                if trigger && (word == "BEGIN" || word == "CASE") { depth += 1 }
                if trigger && word == "END" { depth = max(0, depth - 1) }
            }
        }
        finish(chars.count)
        statements = items
    }

    public func current(at offset: Int) -> Statement? {
        statements.last(where: { $0.offset <= offset }) ?? statements.first
    }
}

extension DBEngine {
    /// UI guard only. Server accounts must still have read-only grants.
    public func isReadQuery(_ sql: String) -> Bool {
        let tokens = SQLScript.tokens(sql, engine: self)
        guard !tokens.contains(where: { $0.text.hasPrefix("/*!") || $0.text.hasPrefix("/*M!") }) else { return false }
        let words = tokens.filter { $0.kind == .word }.map { $0.text.uppercased() }
        let writes: Set<String> = ["CREATE", "INSERT", "UPDATE", "DELETE", "DROP", "ALTER", "TRUNCATE",
                                   "INTO", "MERGE", "REPLACE", "EXEC", "EXECUTE", "GRANT", "REVOKE", "CALL", "COPY"]
        guard let first = words.first, ["SELECT", "WITH", "SHOW", "DESCRIBE", "EXPLAIN"].contains(first),
              writes.isDisjoint(with: words) else { return false }
        if self == .sqlServer, let last = tokens.lastIndex(where: { $0.text == ";" }),
           tokens[(last + 1)...].contains(where: { $0.kind == .word }) || tokens[..<last].contains(where: { $0.text == ";" }) { return false }
        return true
    }

    public func preview(_ table: DBTable, limit: Int = 200, offset: Int = 0) -> String {
        let target = qualified(table)
        let keys = table.columns.filter(\.primaryKey).map { quoted($0.name) }
        let order = keys.isEmpty ? "" : " ORDER BY " + keys.joined(separator: ", ")
        if self == .sqlServer {
            let sort = order.isEmpty ? " ORDER BY (SELECT NULL)" : order
            return "SELECT * FROM \(target)\(sort) OFFSET \(offset) ROWS FETCH NEXT \(limit) ROWS ONLY"
        }
        return "SELECT * FROM \(target)\(order) LIMIT \(limit) OFFSET \(offset)"
    }
}
