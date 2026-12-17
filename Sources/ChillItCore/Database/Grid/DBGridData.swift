import Foundation

/// A local view of the current result. Identifiers never change when filtering,
/// paginating or sorting, so staged changes stay attached to their source rows.
public struct DBGridData: Sendable {
    public static let pageSize = 200
    public static let maximumRows = 1_000
    private static let maximumBytes = 8 * 1_024 * 1_024

    public let columns: [String]
    private let rows: [[String?]]
    public let truncated: Bool
    public let lossy: Bool
    public private(set) var visible: [Int] = []
    public private(set) var sortIndex: Int?
    public private(set) var descending = false
    public private(set) var filter = ""
    public private(set) var pending: [Int: DBRowChange] = [:]
    private var nextID: Int
    private var usedBytes: Int

    public init(_ result: DBResult = DBResult()) {
        columns = result.columns
        var accepted: [[String?]] = []
        var used = 0
        for row in result.rows.prefix(Self.maximumRows) {
            guard row.count == columns.count else { break }
            let cost = Self.byteCount(row)
            guard cost <= Self.maximumBytes - used else { break }
            used += cost
            accepted.append(row)
        }
        rows = accepted
        usedBytes = used
        nextID = rows.count
        truncated = result.truncated || rows.count < result.rows.count
        lossy = result.lossy
        visible = Array(rows.indices)
    }

    public func row(_ id: Int) -> [String?] {
        if let change = pending[id], change.kind != .delete { return change.values }
        return rows.indices.contains(id) ? rows[id] : []
    }

    public var changes: [DBRowChange] {
        pending.keys.sorted().compactMap { pending[$0] }
    }

    private static func byteCount(_ row: [String?]) -> Int {
        row.reduce(row.count * MemoryLayout<String?>.stride) { $0 + ($1?.utf8.count ?? 0) }
    }

    public mutating func setFilter(_ text: String) {
        filter = text
        projectRows()
    }

    public mutating func toggleSort(_ index: Int) {
        guard columns.indices.contains(index) else { return }
        if sortIndex != index { sortIndex = index; descending = false }
        else if !descending { descending = true }
        else { sortIndex = nil; descending = false }
        projectRows()
    }

    private mutating func projectRows() {
        var ids = Array(rows.indices) + pending.keys.filter { $0 >= rows.count }.sorted()
        if !filter.isEmpty {
            ids = ids.filter { index in
                row(index).contains { ($0 ?? "NULL").localizedCaseInsensitiveContains(filter) }
            }
        }
        if let col = sortIndex {
            // Compare numerically only when the whole non-null column is numeric.
            // Per-pair type guessing would make the comparison non-transitive.
            var numbers = [Int: Decimal]()
            var numeric = true
            for index in ids {
                guard let field = row(index)[col] else { continue }
                guard field.utf8.count <= 40, Double(field)?.isFinite == true,
                      let number = Decimal(string: field, locale: Locale(identifier: "en_US_POSIX")) else {
                    numeric = false
                    break
                }
                numbers[index] = number
            }
            ids.sort { a, b in
                guard let left = row(a)[col] else { return false }
                guard let right = row(b)[col] else { return true }
                if numeric, let x = numbers[a], let y = numbers[b] { return descending ? x > y : x < y }
                let order = left.localizedStandardCompare(right)
                return order == (descending ? .orderedDescending : .orderedAscending)
            }
        }
        visible = ids
    }

    // Keep a row in place while it is being edited. A new filter or sort reprojects the list.
    @discardableResult
    public mutating func stage(_ value: String?, row id: Int, column: Int) -> Bool {
        let current = row(id)
        guard current.indices.contains(column), pending[id]?.kind != .delete, !lossy else { return false }
        let delta = (value?.utf8.count ?? 0) - (current[column]?.utf8.count ?? 0)
        guard usedBytes + delta <= Self.maximumBytes else { return false }
        usedBytes += delta
        var values = current
        values[column] = value
        if rows.indices.contains(id) {
            let same = values.indices.allSatisfy { DBGridEdits.sameValue(rows[id][$0], values[$0]) }
            pending[id] = same ? nil : DBRowChange(kind: .update, original: rows[id], values: values)
        } else {
            var supplied = pending[id]?.supplied ?? []
            supplied.insert(column)
            pending[id] = DBRowChange(kind: .insert, values: values, supplied: supplied)
        }
        return true
    }

    public mutating func insert() -> Int? {
        let values = [String?](repeating: nil, count: columns.count)
        guard !columns.isEmpty, !lossy, rows.count + pending.keys.filter({ $0 >= rows.count }).count < Self.maximumRows,
              usedBytes + Self.byteCount(values) <= Self.maximumBytes else { return nil }
        let id = nextID
        nextID += 1
        pending[id] = DBRowChange(kind: .insert, values: values, supplied: [])
        usedBytes += Self.byteCount(values)
        visible.append(id)
        return id
    }

    public mutating func delete(_ id: Int) {
        guard !lossy else { return }
        if rows.indices.contains(id) {
            usedBytes += Self.byteCount(rows[id]) - Self.byteCount(row(id))
            pending[id] = DBRowChange(kind: .delete, original: rows[id])
        } else if let inserted = pending.removeValue(forKey: id) {
            usedBytes -= Self.byteCount(inserted.values)
            visible.removeAll { $0 == id }
        }
    }

    public mutating func discard() {
        pending.removeAll()
        usedBytes = rows.reduce(0) { $0 + Self.byteCount($1) }
        projectRows()
    }

    public enum ExportFormat: Sendable { case csv, tsv, json }

    private struct ExportLimit: LocalizedError {
        var errorDescription: String? { L("Export is too large. Select fewer rows or columns.") }
    }

    public func export(_ format: ExportFormat, ids: [Int], fields: Range<Int>, headers: Bool = true) throws -> Data {
        var output = Data()
        try write(format, ids: ids, fields: fields, headers: headers) { part in
            guard part.count <= 32 * 1_024 * 1_024 - output.count else { throw ExportLimit() }
            output.append(part)
        }
        return output
    }

    /// Use unquoted empty fields for NULL and quoted empty fields for empty text.
    /// JSON uses strings for non-null values to avoid rounding high-precision numbers.
    public func write(_ format: ExportFormat, ids: [Int], fields: Range<Int>, headers: Bool = true,
                      emit: (Data) throws -> Void) throws {
        let fields = fields.clamped(to: columns.indices)
        let names = Array(columns[fields])
        guard Self.byteCount(names) <= Self.maximumBytes else { throw ExportLimit() }
        let ids = ids.filter { row($0).count == columns.count }
        if format == .json {
            var used = Set<String>()
            var nextSuffix = [String: Int]()
            let keys = names.map { name -> String in
                var key = name
                var suffix = nextSuffix[name] ?? 2
                while !used.insert(key).inserted {
                    key = "\(name)_\(suffix)"
                    suffix += 1
                }
                nextSuffix[name] = suffix
                return key
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try emit(Data("[".utf8))
            for (index, id) in ids.enumerated() {
                if index > 0 { try emit(Data(",".utf8)) }
                let object = Dictionary(uniqueKeysWithValues: zip(keys, row(id)[fields]))
                try emit(encoder.encode(object))
            }
            try emit(Data("]".utf8))
            return
        }
        let sep = format == .csv ? "," : "\t"
        func quote(_ value: String?) -> String {
            guard let value else { return "" }
            if value.isEmpty || value.contains(sep) || value.contains("\"") || value.contains(where: \.isNewline) {
                return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }
            return value
        }
        if headers { try emit(Data(names.map { quote($0) }.joined(separator: sep).utf8)) }
        let newline = Data((format == .csv ? "\r\n" : "\n").utf8)
        for (index, id) in ids.enumerated() {
            if headers || index > 0 { try emit(newline) }
            try emit(Data(row(id)[fields].map(quote).joined(separator: sep).utf8))
        }
    }
}
