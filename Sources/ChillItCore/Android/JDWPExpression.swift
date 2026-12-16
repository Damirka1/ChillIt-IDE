import Foundation

/// An expression of the debugger: names, members, indexes, calls, literals and operators, written
/// alike in Java and Kotlin. There are no assignments, lambdas or casts.
indirect enum JDWPExpression: Equatable {
    case null
    case bool(Bool)
    case integer(Int64)
    case double(Double)
    case text(String)
    case name(String)
    case member(JDWPExpression, String, safe: Bool)
    case call(JDWPExpression?, String, [JDWPExpression], safe: Bool)
    case index(JDWPExpression, JDWPExpression)
    case not(JDWPExpression)
    case negative(JDWPExpression)
    case binary(String, JDWPExpression, JDWPExpression)

    struct SyntaxError: LocalizedError {
        let errorDescription: String?
    }

    init(_ source: String) throws {
        var parser = Parser(tokens: try Self.tokens(source))
        self = try parser.binary(level: 0)
        if let extra = parser.peek { throw SyntaxError(errorDescription: "Unexpected “\(extra.text)”.") }
    }

    private struct Token { enum Kind { case name, number, text, character, symbol } ; let kind: Kind, text: String }

    private static func tokens(_ source: String) throws -> [Token] {
        var rest = source[...], found: [Token] = []
        while let first = rest.first {
            if first.isWhitespace { rest.removeFirst(); continue }
            if first.isLetter || first == "_" || first == "$" {
                let name = rest.prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" }
                found.append(Token(kind: .name, text: String(name)))
                rest = rest[name.endIndex...]
            } else if first.isNumber {
                let number = rest.prefixMatch(of: /0[xX][0-9a-fA-F_]+[lL]?|[0-9][0-9_]*(?:\.[0-9]+)?(?:[eE][+\-]?[0-9]+)?[lLfFdD]?/)!
                found.append(Token(kind: .number, text: String(number.0)))
                rest = rest[number.range.upperBound...]
            } else if first == "\"" || first == "'" {
                rest.removeFirst()
                var text = "", isClosed = false
                while let next = rest.popFirst() {
                    if next == first { isClosed = true; break }
                    guard next == "\\" else { text.append(next); continue }
                    guard let escaped = rest.popFirst() else { break }
                    text.append(["n": "\n", "t": "\t", "r": "\r"][escaped] ?? escaped)
                }
                guard isClosed else {
                    throw SyntaxError(errorDescription: L("The text has no closing quote."))
                }
                found.append(Token(kind: first == "'" ? .character : .text, text: text))
            } else {
                let symbol = ["===", "!==", "==", "!=", "<=", ">=", "&&", "||", "?.", "!!"].first { rest.hasPrefix($0) } ?? String(first)
                guard symbol.count > 1 || "+-*/%<>!.,()[]".contains(first) else {
                    throw SyntaxError(errorDescription: L("“\(first)” is not supported here."))
                }
                found.append(Token(kind: .symbol, text: symbol))
                rest.removeFirst(symbol.count)
            }
        }
        return found
    }

    private struct Parser {
        var tokens: [Token]
        var position = 0
        var depth = 0

        var peek: Token? { position < tokens.count ? tokens[position] : nil }
        mutating func take(_ symbol: String) -> Bool {
            guard let next = peek, next.kind == .symbol, next.text == symbol else { return false }
            position += 1
            return true
        }
        mutating func expect(_ symbol: String) throws {
            guard take(symbol) else { throw SyntaxError(errorDescription: L("“\(symbol)” is missing.")) }
        }

        static let levels: [[String]] = [["||"], ["&&"], ["==", "!=", "===", "!=="], ["<", ">", "<=", ">="], ["+", "-"], ["*", "/", "%"]]

        mutating func binary(level: Int) throws -> JDWPExpression {
            guard level < Self.levels.count else { return try unary() }
            var left = try binary(level: level + 1)
            while let next = peek, next.kind == .symbol, Self.levels[level].contains(next.text) {
                position += 1
                left = .binary(String(next.text.prefix(2)), left, try binary(level: level + 1))
            }
            return left
        }

        mutating func unary() throws -> JDWPExpression {
            depth += 1
            defer { depth -= 1 }
            guard depth < 100 else { throw SyntaxError(errorDescription: L("The expression is too long.")) }
            if take("!") { return .not(try unary()) }
            if take("!!") { return try unary() }
            if take("-") { return .negative(try unary()) }
            var value = try primary()
            while true {
                let safe = take("?.")
                if safe || take(".") {
                    guard let name = peek, name.kind == .name else { throw SyntaxError(errorDescription: L("A name is missing after the dot.")) }
                    position += 1
                    value = take("(") ? .call(value, name.text, try arguments(), safe: safe) : .member(value, name.text, safe: safe)
                } else if take("[") {
                    value = .index(value, try binary(level: 0))
                    try expect("]")
                } else if !take("!!") { return value }
            }
        }

        mutating func arguments() throws -> [JDWPExpression] {
            if take(")") { return [] }
            var found = [try binary(level: 0)]
            while take(",") { found.append(try binary(level: 0)) }
            try expect(")")
            return found
        }

        mutating func primary() throws -> JDWPExpression {
            guard let token = peek else { throw SyntaxError(errorDescription: L("The expression is not finished.")) }
            position += 1
            switch token.kind {
            case .text, .character: return .text(token.text)
            case .number:
                var text = token.text.replacingOccurrences(of: "_", with: "").lowercased()
                if text.hasPrefix("0x") {
                    if text.hasSuffix("l") { text.removeLast() }
                    guard let value = UInt64(text.dropFirst(2), radix: 16) else { break }
                    return .integer(Int64(bitPattern: value))
                }
                let isReal = text.contains { ".efd".contains($0) }
                if let last = text.last, last.isLetter { text.removeLast() }
                if !isReal, let value = Int64(text) { return .integer(value) }
                if let value = Double(text) { return .double(value) }
            case .name:
                switch token.text {
                case "null": return .null
                case "true": return .bool(true)
                case "false": return .bool(false)
                default: return take("(") ? .call(nil, token.text, try arguments(), safe: false) : .name(token.text)
                }
            case .symbol:
                if token.text == "(" {
                    let inner = try binary(level: 0)
                    try expect(")")
                    return inner
                }
            }
            throw SyntaxError(errorDescription: "Unexpected “\(token.text)”.")
        }
    }
}

/// Reads values of one paused frame for the variables list, hovers, watches and conditions.
/// Lives until the app goes on.
final class JDWPInspector {
    let machine: JDWPMachine
    let thread: UInt64
    private let depth: Int
    private let location: JDWPMachine.Location
    private var known: (id: UInt64, invocations: Int)

    /// `depth` counts frames from the top.
    init(machine: JDWPMachine, thread: UInt64, depth: Int, frame: UInt64, location: JDWPMachine.Location) {
        self.machine = machine
        self.thread = thread
        self.depth = depth
        self.location = location
        known = (frame, machine.invocations)
    }

    /// The frame's id, which changes whenever the thread runs a method for the debugger.
    private var frame: UInt64 {
        if known.invocations != machine.invocations,
           let frames = try? machine.frames(of: thread, limit: depth + 1), frames.indices.contains(depth) {
            known = (frames[depth].id, machine.invocations)
        }
        return known.id
    }

    struct Item {
        var name: String
        var value: JDWPValue
        /// How to write it in an expression, when it can be.
        var expression: String?
        var assign: ((JDWPValue) throws -> Void)?
        /// What the value must be to be assigned.
        var signature = "Ljava/lang/Object;"
    }

    private func fail(_ message: String) -> DebugPreparation.Failure { DebugPreparation.Failure(message) }

    // MARK: - The frame

    func locals() throws -> [Item] {
        let (type, method, _) = try machine.describe(location)
        guard let method else { return [] }
        var items: [Item] = []
        let this = method.isStatic ? .null : ((try? machine.this(thread: thread, frame: frame)) ?? .null)
        if !this.isNull { items.append(Item(name: "this", value: this, expression: "this")) }
        var seen: Set<String> = ["this"]
        // Later slots shadow earlier ones with the same name.
        for variable in machine.variables(of: method, in: type).sorted(by: { ($0.start, $0.slot) > ($1.start, $1.slot) }) {
            let start = variable.start, index = location.index
            guard index >= start, index < start + variable.length, seen.insert(variable.name).inserted,
                  // What the Kotlin compiler keeps for inlined functions and Compose.
                  !variable.name.contains("\\"), !["$i$", "$this$", "$composer", "$changed", "$dirty", "$default"].contains(where: variable.name.hasPrefix),
                  let value = try? machine.local(variable, thread: thread, frame: frame) else { continue }
            if let state = composeState(variable.name, value) {
                items.append(state)
                continue
            }
            items.append(Item(name: variable.name, value: value, expression: variable.name,
                              assign: { [self] in try machine.setLocal(variable, to: $0, thread: thread, frame: frame) },
                              signature: variable.signature))
        }
        return [items.first { $0.name == "this" }].compactMap { $0 } + items.filter { $0.name != "this" }.reversed()
    }

    /// `var count by remember { mutableStateOf(0) }` is kept as `count$delegate`: shows `count` and its value.
    private func composeState(_ name: String, _ value: JDWPValue) -> Item? {
        guard name.hasSuffix("$delegate"), !value.isNull, let type = try? machine.type(of: value.bits),
              type.name.hasPrefix("androidx.compose.runtime."), let current = try? call("getValue", on: value, []) else { return nil }
        let short = String(name.dropLast("$delegate".count))
        return Item(name: short, value: current, expression: short)
    }

    private func this() throws -> JDWPValue {
        guard let this = try? machine.this(thread: thread, frame: frame), !this.isNull else { throw fail(L("There is no “this” here.")) }
        return this
    }

    private func resolve(_ name: String) throws -> Item {
        if name == "this" { return Item(name: "this", value: try this()) }
        if let local = try locals().first(where: { $0.name == name }) { return local }
        // Fields of the object, then of the objects around it.
        var owner = try? this()
        for _ in 0..<8 {
            guard let current = owner, !current.isNull else { break }
            if let found = try? member(name, of: current) { return found }
            owner = try? field({ $0.name.hasPrefix("this$") }, of: current)?.value
        }
        let type = try machine.describe(location).type
        for holder in try machine.hierarchy(of: type) {
            if let field = try machine.fields(of: holder).first(where: { $0.name == name && $0.flags & 8 != 0 }) {
                return Item(name: name, value: try machine.staticField(field, of: holder), signature: field.signature)
            }
        }
        throw fail(L("“\(name)” is not available here."))
    }

    // MARK: - Members

    private func field(_ matches: (JDWPMachine.Field) -> Bool, of object: JDWPValue) throws -> Item? {
        for type in try machine.hierarchy(of: machine.type(of: object.bits)) {
            guard let field = try machine.fields(of: type).first(where: matches) else { continue }
            if field.flags & 8 != 0 { return Item(name: field.name, value: try machine.staticField(field, of: type), signature: field.signature) }
            return Item(name: field.name, value: try machine.field(field, of: object.bits),
                        assign: { [machine] in try machine.setField(field, of: object.bits, to: $0) }, signature: field.signature)
        }
        return nil
    }

    private func member(_ name: String, of object: JDWPValue) throws -> Item {
        guard object.isObject else { throw fail("\(object.primitiveText ?? "The value") has no “\(name)”.") }
        guard !object.isNull else { throw fail(L("The value before “.\(name)” is null.")) }
        if object.tag == UInt8(ascii: "["), ["length", "size"].contains(name) {
            return Item(name: name, value: .int(Int64(try machine.length(ofArray: object.bits))))
        }
        if let field = try field({ $0.name == name }, of: object) { return field }
        if let delegate = try field({ $0.name == name + "$delegate" }, of: object), let state = composeState(delegate.name, delegate.value) { return state }
        let capital = name.prefix(1).uppercased() + name.dropFirst()
        for getter in ["get" + capital, name] where try find(getter, arguments: [], of: object) != nil {
            return Item(name: name, value: try call(getter, on: object, []))
        }
        throw fail(L("“\(name)” was not found in \(try machine.type(of: object.bits).name)."))
    }

    private func find(_ name: String, arguments: [JDWPValue], of object: JDWPValue) throws -> (JDWPMachine.Method, JDWPMachine.Class)? {
        func fits(_ method: JDWPMachine.Method) -> Bool {
            let parameters = method.parameters
            guard method.name == name, parameters.count == arguments.count else { return false }
            return zip(parameters, arguments).allSatisfy { parameter, argument in
                let wanted = parameter.utf8.first ?? 0
                if JDWPValue.primitiveSize(wanted) == nil { return argument.isObject }
                if argument.isObject { return false }
                return wanted == argument.tag || (argument.number != nil && ![UInt8(ascii: "Z"), UInt8(ascii: "C")].contains(wanted))
            }
        }
        let chain = try machine.hierarchy(of: machine.type(of: object.bits))
        for type in chain {
            // Abstract methods have nothing to run.
            if let method = try machine.methods(of: type).first(where: { fits($0) && $0.flags & 0x400 == 0 }) { return (method, type) }
        }
        var pending = try chain.flatMap { try machine.interfaces(of: $0) }, seen: Set<UInt64> = []
        while let type = pending.popLast() {
            guard seen.insert(type.id).inserted, seen.count < 100 else { continue }
            if let method = try machine.methods(of: type).first(where: { fits($0) && $0.flags & 0x408 == 0 }) { return (method, type) }
            pending += try machine.interfaces(of: type)
        }
        return nil
    }

    private func call(_ name: String, on object: JDWPValue, _ arguments: [JDWPValue]) throws -> JDWPValue {
        guard object.isObject, !object.isNull else { throw fail(L("The value before “.\(name)()” is null or has no methods.")) }
        guard let (method, type) = try find(name, arguments: arguments, of: object) else {
            throw fail(L("“\(name)” with \(arguments.count) such argument(s) was not found in \(try machine.type(of: object.bits).name)."))
        }
        let converted = try zip(method.parameters, arguments).map { try convert($1, to: $0) }
        return try machine.invoke(method, of: type, on: object.bits, arguments: converted, thread: thread)
    }

    /// Numbers take the type of where they go.
    private func convert(_ value: JDWPValue, to signature: String) throws -> JDWPValue {
        let wanted = signature.utf8.first ?? UInt8(ascii: "L")
        guard let size = JDWPValue.primitiveSize(wanted) else {
            guard value.isObject else { throw fail(L("An object is needed here.")) }
            return value
        }
        let value = value.isObject ? unboxed(value) : value
        if wanted == value.tag { return value }
        switch wanted {
        case UInt8(ascii: "F"): if let number = value.number { return .init(tag: wanted, bits: UInt64(Float(number).bitPattern)) }
        case UInt8(ascii: "D"): if let number = value.number { return .double(number) }
        case UInt8(ascii: "Z"), UInt8(ascii: "V"): break
        default:
            if let number = value.integer {
                let converted = JDWPValue(tag: wanted, bits: UInt64(bitPattern: number) & (size == 8 ? .max : (1 << UInt64(size * 8)) - 1))
                guard converted.integer == number else { throw fail(L("\(number) does not fit in \(JDWPMachine.typeName(signature)).")) }
                return converted
            }
        }
        throw fail(L("A value of type \(JDWPMachine.typeName(signature)) is needed."))
    }

    private static let boxes: Set<String> = ["Integer", "Long", "Short", "Byte", "Character", "Boolean", "Float", "Double"]

    private func unboxed(_ value: JDWPValue) -> JDWPValue {
        guard value.isObject, !value.isNull, let type = try? machine.type(of: value.bits), type.name.hasPrefix("java.lang."),
              Self.boxes.contains(String(type.name.dropFirst(10))),
              let field = try? machine.fields(of: type).first(where: { $0.name == "value" }) else { return value }
        return (try? machine.field(field, of: value.bits)) ?? value
    }

    // MARK: - Expressions

    func evaluate(_ source: String) throws -> JDWPValue { try evaluate(JDWPExpression(source)) }

    func isTrue(_ source: String) throws -> Bool {
        let value = unboxed(try evaluate(source))
        guard value.tag == UInt8(ascii: "Z") else { throw fail(L("The condition is not true or false.")) }
        return value.bits & 0xFF != 0
    }

    private func evaluate(_ expression: JDWPExpression) throws -> JDWPValue {
        switch expression {
        case .null: return .null
        case .bool(let value): return .bool(value)
        case .integer(let value): return .int(value)
        case .double(let value): return .double(value)
        case .text(let text): return try machine.makeString(text)
        case .name(let name): return try resolve(name).value
        case .member(let owner, let name, let safe):
            let object = try evaluate(owner)
            return safe && object.isNull ? .null : try member(name, of: object).value
        case .call(let owner, let name, let arguments, let safe):
            let object = try owner.map(evaluate) ?? this()
            return safe && object.isNull ? .null : try call(name, on: object, arguments.map(evaluate))
        case .index(let owner, let key):
            let object = try evaluate(owner), index = try evaluate(key)
            if object.tag == UInt8(ascii: "["), let position = unboxed(index).integer {
                let length = try machine.length(ofArray: object.bits)
                guard (0..<Int64(length)).contains(position) else { throw fail(L("Index \(position) is out of 0..<\(length).")) }
                return try machine.elements(ofArray: object.bits, from: Int(position), count: 1).first ?? .null
            }
            return try call("get", on: object, [index])
        case .not(let inner):
            let value = unboxed(try evaluate(inner))
            guard value.tag == UInt8(ascii: "Z") else { throw fail(L("“!” needs true or false.")) }
            return .bool(value.bits & 0xFF == 0)
        case .negative(let inner):
            let value = unboxed(try evaluate(inner))
            if let integer = value.integer { return .int(0 &- integer) }
            guard let number = value.number else { throw fail("“-” needs a number.") }
            return .double(-number)
        case .binary(let sign, let left, let right): return try binary(sign, left, right)
        }
    }

    private func binary(_ sign: String, _ left: JDWPExpression, _ right: JDWPExpression) throws -> JDWPValue {
        if sign == "&&" || sign == "||" {
            let first = unboxed(try evaluate(left))
            guard first.tag == UInt8(ascii: "Z") else { throw fail(L("“\(sign)” needs true or false.")) }
            if (first.bits & 0xFF != 0) == (sign == "||") { return first }
            let second = unboxed(try evaluate(right))
            guard second.tag == UInt8(ascii: "Z") else { throw fail(L("“\(sign)” needs true or false.")) }
            return second
        }
        let a = unboxed(try evaluate(left)), b = unboxed(try evaluate(right))
        if sign == "==" || sign == "!=" {
            let equal: Bool = if let x = a.integer, let y = b.integer { x == y }
                else if let x = a.number, let y = b.number { x == y }
                else if let x = try text(a), let y = try text(b) { x == y }
                else { a.bits == b.bits && a.isObject == b.isObject }
            return .bool(equal == (sign == "=="))
        }
        if sign == "+", a.tag == UInt8(ascii: "s") || b.tag == UInt8(ascii: "s") {
            return try machine.makeString((text(a) ?? describe(a)) + (text(b) ?? describe(b)))
        }
        guard let x = a.number, let y = b.number else { throw fail(L("“\(sign)” needs numbers.")) }
        switch sign {
        case "<": return .bool(x < y)
        case ">": return .bool(x > y)
        case "<=": return .bool(x <= y)
        case ">=": return .bool(x >= y)
        default: break
        }
        if let i = a.integer, let j = b.integer {
            if sign == "/" || sign == "%" {
                guard j != 0 else { throw fail(L("Division by zero.")) }
                // The smallest number divided by -1 wraps around, as in Java.
                return .int(sign == "/" ? i.dividedReportingOverflow(by: j).partialValue : j == -1 ? 0 : i % j)
            }
            return .int(sign == "+" ? i &+ j : sign == "-" ? i &- j : i &* j)
        }
        return .double(sign == "+" ? x + y : sign == "-" ? x - y : sign == "*" ? x * y : sign == "/" ? x / y : x.truncatingRemainder(dividingBy: y))
    }

    /// A string or a character as text to compare and join.
    private func text(_ value: JDWPValue) throws -> String? {
        if value.tag == UInt8(ascii: "s"), !value.isNull { return try machine.string(value.bits) }
        if value.tag == UInt8(ascii: "C") { return String(decoding: [UInt16(truncatingIfNeeded: value.bits)], as: UTF16.self) }
        return nil
    }

    // MARK: - Showing values

    func typeName(_ value: JDWPValue) -> String? {
        if value.isObject { return value.isNull ? nil : (try? machine.type(of: value.bits))?.name }
        return JDWPMachine.typeName(String(UnicodeScalar(value.tag)))
    }

    func describe(_ value: JDWPValue) -> String {
        if let text = value.primitiveText { return text }
        guard !value.isNull else { return "null" }
        if value.tag == UInt8(ascii: "s") {
            let text = (try? machine.string(value.bits)) ?? ""
            let shown = text.prefix(2000).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "\\n")
            return "\"" + shown + (text.count > 2000 ? "…\"" : "\"")
        }
        let simple = unboxed(value)
        if let text = simple.primitiveText { return text }
        guard let type = try? machine.type(of: value.bits) else { return "object" }
        if value.tag == UInt8(ascii: "["), let length = try? machine.length(ofArray: value.bits) {
            return Self.short(type.name).replacingOccurrences(of: "[]", with: "[\(length)]")
        }
        if isCollection(type), let size = try? call("size", on: value, []).integer { return "\(Self.short(type.name)) size = \(size)" }
        if (try? machine.hierarchy(of: type).contains { $0.name == "java.lang.Enum" }) == true,
           let name = try? call("name", on: value, []), let text = try? machine.string(name.bits) { return text }
        return "\(Self.short(type.name))@\(value.bits)"
    }

    static func short(_ name: String) -> String { name.split(separator: ".").last.map(String.init) ?? name }

    /// Lists, sets and maps, whose own fields say little.
    private func isCollection(_ type: JDWPMachine.Class) -> Bool { kind(type) != nil }

    private func kind(_ type: JDWPMachine.Class) -> String? {
        guard let chain = try? machine.hierarchy(of: type) else { return nil }
        var pending = chain, seen: Set<UInt64> = []
        while let next = pending.popLast() {
            guard seen.insert(next.id).inserted, seen.count < 60 else { continue }
            if next.name == "java.util.Map" || next.name == "java.util.Collection" { return next.name }
            pending += (try? machine.interfaces(of: next)) ?? []
        }
        return nil
    }

    func hasChildren(_ value: JDWPValue) -> Bool {
        guard value.isObject, !value.isNull, value.tag != UInt8(ascii: "s") else { return false }
        return unboxed(value).isObject
    }

    static let pageSize = 200

    /// What an object holds: its elements or its fields, inherited ones last.
    func children(of value: JDWPValue, expression: String?) throws -> [Item] {
        func elements(of array: UInt64, _ path: String?) throws -> [Item] {
            let length = try machine.length(ofArray: array)
            let signature = String(try machine.type(of: array).signature.dropFirst())
            return try machine.elements(ofArray: array, from: 0, count: min(length, Self.pageSize)).enumerated().map { index, item in
                Item(name: "[\(index)]", value: item, expression: path.map { "\($0)[\(index)]" },
                     assign: path == nil ? nil : { [machine] in try machine.setElement(index, ofArray: array, to: $0) }, signature: signature)
            }
        }
        if value.tag == UInt8(ascii: "[") { return try elements(of: value.bits, expression) }
        let type = try machine.type(of: value.bits)
        switch kind(type) {
        case "java.util.Collection":
            let isList = try find("get", arguments: [.int(0)], of: value) != nil
            return try elements(of: call("toArray", on: value, []).bits, nil).map { item in
                var item = item
                item.expression = isList ? expression.map { $0 + item.name } : nil
                return item
            }
        case "java.util.Map":
            let entries = try call("toArray", on: call("entrySet", on: value, []), [])
            return try elements(of: entries.bits, nil).map { entry in
                let key = try call("getKey", on: entry.value, [])
                return Item(name: describe(key), value: try call("getValue", on: entry.value, []))
            }
        default: break
        }
        var items: [Item] = [], seen: Set<String> = []
        for holder in try machine.hierarchy(of: type) where holder.name != "java.lang.Object" {
            for field in try machine.fields(of: holder) where field.flags & 8 == 0 && !field.name.hasPrefix("shadow$_") && seen.insert(field.name).inserted {
                let current = try machine.field(field, of: value.bits)
                if var state = composeState(field.name, current) {
                    state.expression = expression.map { "\($0).\(state.name)" }
                    items.append(state)
                    continue
                }
                items.append(Item(name: field.name, value: current, expression: expression.map { "\($0).\(field.name)" },
                                  assign: { [machine] in try machine.setField(field, of: value.bits, to: $0) }, signature: field.signature))
            }
        }
        return items
    }

    func assign(_ source: String, to item: Item) throws -> JDWPValue {
        guard let assign = item.assign else { throw fail(L("\(item.name) cannot be changed.")) }
        let value = try convert(evaluate(source), to: item.signature)
        if value.isObject, !value.isNull, item.signature.hasPrefix("L"), item.signature != "Ljava/lang/Object;" {
            let wanted = JDWPMachine.typeName(item.signature), type = try machine.type(of: value.bits)
            guard try machine.hierarchy(of: type).contains(where: { $0.name == wanted }) else { throw fail(L("A value of type \(wanted) is needed.")) }
        }
        try assign(value)
        return value
    }
}
