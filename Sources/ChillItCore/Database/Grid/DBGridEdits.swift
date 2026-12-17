import Foundation

/// Every statement must affect exactly one row, or the driver rolls the whole batch back.
public struct DBWriteStatement: Sendable, Equatable {
    public let sql: String
    public let parameters: [String?]

    public init(sql: String, parameters: [String?]) {
        self.sql = sql
        self.parameters = parameters
    }
}

public struct DBRowChange: Sendable, Equatable {
    public enum Kind: Sendable { case insert, update, delete }
    public let kind: Kind
    public let original: [String?]
    public var values: [String?]
    /// For inserted rows, omitted cells use the database default, including generated keys.
    public let supplied: Set<Int>?

    public init(kind: Kind, original: [String?] = [], values: [String?] = [], supplied: Set<Int>? = nil) {
        self.kind = kind
        self.original = original
        self.values = values
        self.supplied = supplied
    }
}

public enum DBGridEdits {
    public enum Failure: Error, LocalizedError {
        case unsupportedTable
        case invalidRow
        public var errorDescription: String? {
            switch self {
            case .unsupportedTable: L("Editing needs a single table with an unambiguous primary key.")
            case .invalidRow: L("The original row and table metadata no longer match.")
            }
        }
    }

    public static func supports(_ table: DBTable) -> Bool {
        let names = table.columns.map(\.name)
        return !table.isView && table.columns.contains(where: \.primaryKey)
            && !table.name.isEmpty && Set(names).count == names.count
            && !names.contains(where: \.isEmpty)
            && !(names + [table.schema, table.name]).contains { $0.utf8.contains(0) }
            && !table.columns.contains { col in
                let type = col.type.uppercased()
                return ["BLOB", "BINARY", "BYTEA", "IMAGE", "ROWVERSION"].contains { type.contains($0) }
            }
    }

    public static func statements(for changes: [DBRowChange], table: DBTable, engine: DBEngine) throws -> [DBWriteStatement] {
        guard supports(table) else { throw Failure.unsupportedTable }
        let target = engine.qualified(table)
        let names = table.columns.map { engine.quoted($0.name) }
        return try changes.compactMap { change in
            let before = change.original
            let after = change.values
            guard change.kind == .delete || after.count == names.count else { throw Failure.invalidRow }
            if change.kind == .insert {
                let fields = names.indices.filter { change.supplied?.contains($0) ?? true }
                guard !fields.isEmpty else { throw Failure.invalidRow }
                let placeholders = Array(repeating: "?", count: fields.count).joined(separator: ", ")
                let columns = fields.map { names[$0] }.joined(separator: ", ")
                return DBWriteStatement(
                    sql: "INSERT INTO \(target) (\(columns)) VALUES (\(placeholders))",
                    parameters: fields.map { after[$0] })
            }

            guard before.count == names.count,
                  table.columns.indices.allSatisfy({ !table.columns[$0].primaryKey || before[$0] != nil })
            else { throw Failure.invalidRow }

            // Match the entire original snapshot, including NULLs, so a concurrent
            // update cannot silently overwrite changes to an unrelated column.
            var parameters = [String?]()
            var command = "DELETE FROM \(target)"
            if change.kind == .update {
                let fields = names.indices.filter { !sameValue(before[$0], after[$0]) }
                guard !fields.isEmpty else { return nil }
                command = "UPDATE \(target) SET " + fields.map { "\(names[$0]) = ?" }.joined(separator: ", ")
                parameters = fields.map { after[$0] }
            }
            let predicate = names.indices.map { index -> String in
                guard let value = before[index] else { return "\(names[index]) IS NULL" }
                parameters.append(value)
                let exact = engine == .sqlite ? " COLLATE BINARY" : ""
                return "\(names[index]) = ?\(exact)"
            }.joined(separator: " AND ")
            return DBWriteStatement(sql: command + " WHERE " + predicate, parameters: parameters)
        }
    }

    /// Swift String equality considers NFC and NFD equal. Servers can distinguish them.
    static func sameValue(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case let (left?, right?): left.utf8.elementsEqual(right.utf8)
        default: false
        }
    }
}
