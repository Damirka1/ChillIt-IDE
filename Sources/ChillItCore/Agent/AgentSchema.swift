import Foundation

/// JSON schema pieces for tool arguments, and validation that names the argument and what was expected so the
/// model can fix its call. Ported from Chiller's BuiltinTools; a description is added only where models were seen
/// to misread an argument, because each one costs prompt tokens every round.
enum AgentSchema {
    static func string(_ description: String? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["type": "string"]
        if let description { o["description"] = .string(description) }
        return .object(o)
    }

    static func boundedString(_ maxLength: Int) -> JSONValue { ["type": "string", "maxLength": .number(Double(maxLength))] }

    static func integer(_ description: String? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["type": "integer"]
        if let description { o["description"] = .string(description) }
        return .object(o)
    }

    static func boundedInteger(_ minimum: Int, _ maximum: Int, _ description: String? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["type": "integer", "minimum": .number(Double(minimum)), "maximum": .number(Double(maximum))]
        if let description { o["description"] = .string(description) }
        return .object(o)
    }

    static func boolean(_ description: String? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["type": "boolean"]
        if let description { o["description"] = .string(description) }
        return .object(o)
    }

    static func array(_ item: JSONValue, maxItems: Int = 64, _ description: String? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["type": "array", "items": item, "maxItems": .number(Double(maxItems))]
        if let description { o["description"] = .string(description) }
        return .object(o)
    }

    static func enumeration(_ values: [String]) -> JSONValue { ["type": "string", "enum": .array(values.map(JSONValue.string))] }

    static func object(_ properties: [(String, JSONValue)], required: [String]) -> JSONValue {
        ["type": "object", "additionalProperties": false,
         "properties": .object(Dictionary(properties, uniquingKeysWith: { $1 })),
         "required": .array(required.map(JSONValue.string))]
    }

    /// Rejects arguments that do not fit the schema.
    static func validate(_ value: [String: JSONValue], schema: JSONValue, prefix: String = "") throws {
        let properties = schema["properties"]?.objectValue ?? [:]
        let allowed = properties.keys.sorted()
        if let unknown = value.keys.sorted().first(where: { properties[$0] == nil }) {
            throw AgentToolError("INVALID_ARGUMENTS", "Unknown argument \(prefix)\(unknown)",
                                 recovery: "Allowed arguments: \(allowed.map { prefix + $0 }.joined(separator: ", "))")
        }
        let required = (schema["required"]?.arrayValue ?? []).compactMap(\.stringValue)
        if let missing = required.first(where: { value[$0] == nil }) {
            throw AgentToolError("INVALID_ARGUMENTS", "Missing required argument \(prefix)\(missing)",
                                 recovery: "Send all required arguments: \(required.map { prefix + $0 }.joined(separator: ", "))")
        }
        for key in value.keys.sorted() {
            if let item = value[key], let property = properties[key] {
                try validateValue(item, schema: property, name: prefix + key)
            }
        }
    }

    private static func validateValue(_ item: JSONValue, schema: JSONValue, name: String) throws {
        func expect(_ valid: Bool, _ what: String) throws {
            if !valid { throw AgentToolError("INVALID_ARGUMENTS", "\(name) must be \(what), got \(describe(item))") }
        }
        switch schema["type"]?.stringValue {
        case "string":
            try expect(item.stringValue != nil, "a string")
            if let max = schema["maxLength"]?.intValue, let text = item.stringValue {
                try expect(text.count <= max, "at most \(max) characters")
            }
        case "integer":
            let number = item.numberValue
            try expect(number != nil && number!.rounded() == number!, "an integer (a JSON number without quotes)")
            if let minimum = schema["minimum"]?.intValue, let n = number { try expect(n >= Double(minimum), "at least \(minimum)") }
            if let maximum = schema["maximum"]?.intValue, let n = number { try expect(n <= Double(maximum), "at most \(maximum)") }
        case "boolean":
            try expect(item.boolValue != nil, "true or false without quotes")
        case "array":
            guard let items = item.arrayValue else { try expect(false, "an array"); return }
            let maxItems = schema["maxItems"]?.intValue ?? 64
            try expect(items.count <= maxItems, "an array of at most \(maxItems) items")
            if let itemSchema = schema["items"] {
                for (index, element) in items.enumerated() { try validateValue(element, schema: itemSchema, name: "\(name)[\(index)]") }
            }
        case "object":
            guard let object = item.objectValue else {
                throw AgentToolError("INVALID_ARGUMENTS", "\(name) must be an object, got \(describe(item))", recovery: objectExample(schema, item))
            }
            try validate(object, schema: schema, prefix: name + ".")
        default:
            break
        }
        if let values = schema["enum"]?.arrayValue {
            try expect(values.contains(item), "one of \(values.compactMap(\.stringValue).joined(separator: ", "))")
        }
    }

    /// The object an item should have been. Live, Gemma sent update_plan steps as plain strings; the example reuses
    /// its own text and the first allowed status.
    private static func objectExample(_ schema: JSONValue, _ item: JSONValue) -> String? {
        guard let properties = schema["properties"]?.objectValue else { return nil }
        let text = item.stringValue
        var textUsed = false
        var example: [(String, JSONValue)] = []
        for key in (schema["required"]?.arrayValue ?? []).compactMap(\.stringValue) {
            guard let property = properties[key] else { continue }
            if let allowed = property["enum"]?.arrayValue?.first {
                example.append((key, allowed))
            } else if property["type"]?.stringValue == "string", let text, !textUsed {
                example.append((key, .string(String(text.prefix(80)))))
                textUsed = true
            } else {
                example.append((key, "..."))
            }
        }
        let json = String(decoding: JSONValue.object(Dictionary(example, uniquingKeysWith: { $1 })).encoded(), as: UTF8.self)
        return "Send each item as an object with \(properties.keys.sorted().joined(separator: ", ")), for example \(json)"
    }

    static func describe(_ item: JSONValue) -> String {
        switch item {
        case .null: return "null"
        case .string(let s): return "the string \"\(s.prefix(60))\""
        case .array: return "an array"
        case .object: return "an object"
        case .bool(let b): return String(b)
        case .number(let n): return n.rounded() == n ? String(Int(n)) : String(n)
        }
    }
}

/// Typed access to validated arguments.
struct AgentArguments {
    let values: [String: JSONValue]

    func string(_ key: String) throws -> String {
        guard let value = values[key]?.stringValue else { throw AgentToolError("INVALID_ARGUMENTS", "Missing \(key)") }
        return value
    }
    func string(_ key: String, default fallback: String) -> String { values[key]?.stringValue ?? fallback }
    func optionalString(_ key: String) -> String? { values[key]?.stringValue }
    func optionalInt(_ key: String) -> Int? { values[key]?.numberValue.map { Int($0) } }
    func int(_ key: String, _ fallback: Int) -> Int { optionalInt(key) ?? fallback }
    func bool(_ key: String) -> Bool { values[key]?.boolValue ?? false }
    func array(_ key: String) -> [JSONValue] { values[key]?.arrayValue ?? [] }
}
