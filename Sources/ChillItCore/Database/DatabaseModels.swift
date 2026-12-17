import Foundation

public enum DBEngine: String, Codable, CaseIterable, Sendable {
    case sqlite = "SQLite", postgresql = "PostgreSQL", sqlServer = "SQL Server", mysql = "MySQL", mariadb = "MariaDB"

    public var defaultPort: Int {
        switch self {
        case .sqlite: 0
        case .postgresql: 5432
        case .sqlServer: 1433
        case .mysql, .mariadb: 3306
        }
    }
}

public struct DBProfile: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID().uuidString
    public var name = ""
    public var engine: DBEngine
    public var path = ""
    public var host = "localhost"
    public var port: Int
    public var database = ""
    public var user = ""
    public var tls = true
    public var readOnly = false
    public var rememberPassword = false
    public var timeout = 30

    public init(engine: DBEngine = .sqlite) {
        self.engine = engine
        port = engine.defaultPort
    }
}

public struct DBColumn: Codable, Sendable, Equatable {
    public var name: String
    public var type: String
    public var primaryKey: Bool
    public var nullable: Bool
    public init(name: String, type: String = "", primaryKey: Bool = false, nullable: Bool = true) {
        self.name = name
        self.type = type
        self.primaryKey = primaryKey
        self.nullable = nullable
    }
}

public struct DBTable: Codable, Sendable, Equatable {
    public var schema: String
    public var name: String
    public var isView: Bool
    public var columns: [DBColumn]
    public var ddl: String?
    public init(schema: String = "", name: String, isView: Bool = false, columns: [DBColumn] = [], ddl: String? = nil) {
        self.schema = schema
        self.name = name
        self.isView = isView
        self.columns = columns
        self.ddl = ddl
    }
}

public struct DBResult: Codable, Sendable, Equatable {
    public var columns: [String]
    public var rows: [[String?]]
    public var affected: Int?
    public var truncated: Bool
    public var lossy: Bool
    public init(columns: [String] = [], rows: [[String?]] = [], affected: Int? = nil, truncated: Bool = false, lossy: Bool = false) {
        self.columns = columns
        self.rows = rows
        self.affected = affected
        self.truncated = truncated
        self.lossy = lossy
    }
}

extension DBEngine {
    public func quoted(_ identifier: String) -> String {
        let left = self == .sqlServer ? "[" : (self == .mysql || self == .mariadb ? "`" : "\"")
        let right = self == .sqlServer ? "]" : left
        return left + identifier.replacingOccurrences(of: right, with: right + right) + right
    }

    public func qualified(_ table: DBTable) -> String {
        table.schema.isEmpty ? quoted(table.name) : quoted(table.schema) + "." + quoted(table.name)
    }
}
