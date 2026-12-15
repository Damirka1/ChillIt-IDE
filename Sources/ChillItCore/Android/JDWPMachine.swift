import Foundation

/// A value in the debugged app: a primitive's bits or the id of an object.
struct JDWPValue: Equatable, Sendable {
    /// JNI type letter; `s` marks a string, `[` an array, `L` and the rest other objects.
    var tag: UInt8
    var bits: UInt64

    static let null = JDWPValue(tag: UInt8(ascii: "L"), bits: 0)
    static func bool(_ value: Bool) -> JDWPValue { .init(tag: UInt8(ascii: "Z"), bits: value ? 1 : 0) }
    static func int(_ value: Int64) -> JDWPValue {
        Int32(exactly: value) != nil ? .init(tag: UInt8(ascii: "I"), bits: UInt64(UInt32(truncatingIfNeeded: value)))
            : .init(tag: UInt8(ascii: "J"), bits: UInt64(bitPattern: value))
    }
    static func double(_ value: Double) -> JDWPValue { .init(tag: UInt8(ascii: "D"), bits: value.bitPattern) }

    var isObject: Bool { Self.primitiveSize(tag) == nil }
    var isNull: Bool { isObject && bits == 0 }

    static func primitiveSize(_ tag: UInt8) -> Int? {
        switch tag {
        case UInt8(ascii: "B"), UInt8(ascii: "Z"): 1
        case UInt8(ascii: "C"), UInt8(ascii: "S"): 2
        case UInt8(ascii: "I"), UInt8(ascii: "F"): 4
        case UInt8(ascii: "J"), UInt8(ascii: "D"): 8
        case UInt8(ascii: "V"): 0
        default: nil
        }
    }

    var integer: Int64? {
        switch tag {
        case UInt8(ascii: "B"): Int64(Int8(truncatingIfNeeded: bits))
        case UInt8(ascii: "S"): Int64(Int16(truncatingIfNeeded: bits))
        case UInt8(ascii: "C"): Int64(bits & 0xFFFF)
        case UInt8(ascii: "I"): Int64(Int32(truncatingIfNeeded: bits))
        case UInt8(ascii: "J"): Int64(bitPattern: bits)
        default: nil
        }
    }

    var number: Double? {
        switch tag {
        case UInt8(ascii: "F"): Double(Float(bitPattern: UInt32(truncatingIfNeeded: bits)))
        case UInt8(ascii: "D"): Double(bitPattern: bits)
        default: integer.map(Double.init)
        }
    }

    /// Text of a primitive value.
    var primitiveText: String? {
        switch tag {
        case UInt8(ascii: "Z"): bits & 0xFF != 0 ? "true" : "false"
        case UInt8(ascii: "C"): "'" + String(decoding: [UInt16(truncatingIfNeeded: bits)], as: UTF16.self) + "'"
        case UInt8(ascii: "F"): String(Float(bitPattern: UInt32(truncatingIfNeeded: bits)))
        case UInt8(ascii: "D"): String(Double(bitPattern: bits))
        case UInt8(ascii: "V"): "void"
        default: integer.map(String.init)
        }
    }
}

/// Typed access to a virtual machine through a `JDWPConnection`, with what never changes in a class kept.
/// Used from one queue only.
final class JDWPMachine {
    struct Location: Equatable {
        var typeTag: UInt8
        var type: UInt64
        var method: UInt64
        var index: UInt64
    }

    struct Variable {
        let start: UInt64, length: UInt64
        let name: String, signature: String
        let slot: Int
    }

    final class Method {
        let id: UInt64, name: String, signature: String, flags: Int
        fileprivate(set) var lines: [(index: UInt64, line: Int)]?
        fileprivate(set) var variables: [Variable]?
        init(id: UInt64, name: String, signature: String, flags: Int) {
            self.id = id
            self.name = name
            self.signature = signature
            self.flags = flags
        }
        var isStatic: Bool { flags & 8 != 0 }
        /// JNI signatures of the parameters.
        var parameters: [String] { JDWPMachine.parameters(of: signature) }
    }

    struct Field { let id: UInt64, name: String, signature: String, flags: Int }

    final class Class {
        let tag: UInt8, id: UInt64, signature: String
        fileprivate var methods: [Method]?
        fileprivate var fields: [Field]?
        fileprivate var superclass: UInt64??
        fileprivate var sourceFile: String??
        init(tag: UInt8, id: UInt64, signature: String) {
            self.tag = tag
            self.id = id
            self.signature = signature
        }
        /// `dev.chillit.hello.MainActivity$1`.
        var name: String { JDWPMachine.typeName(signature) }
        var package: String { name.lastIndex(of: ".").map { String(name[..<$0]) } ?? "" }
    }

    let connection: JDWPConnection
    private var fieldSize = 8, methodSize = 8, objectSize = 8, typeSize = 8, frameSize = 8
    private var classes: [UInt64: Class] = [:]
    /// How many methods the debugger has run; each makes the ids of frames stale.
    private(set) var invocations = 0

    init(_ connection: JDWPConnection) throws {
        self.connection = connection
        var reply = try connection.command(1, 7)
        let sizes = (0..<5).map { _ in reply.i32() }
        guard sizes.allSatisfy({ (1...8).contains($0) }) else { throw DebugPreparation.Failure("The app's debugger port gave a wrong answer.") }
        (fieldSize, methodSize, objectSize, typeSize, frameSize) = (sizes[0], sizes[1], sizes[2], sizes[3], sizes[4])
    }

    // MARK: - Reading and writing

    func object(_ reader: inout JDWPReader) -> UInt64 { reader.integer(size: objectSize) }
    func type(_ reader: inout JDWPReader) -> UInt64 { reader.integer(size: typeSize) }
    func location(_ reader: inout JDWPReader) -> Location {
        Location(typeTag: reader.u8(), type: type(&reader), method: reader.integer(size: methodSize), index: reader.integer(size: 8))
    }
    func value(_ reader: inout JDWPReader) -> JDWPValue { untagged(reader.u8(), &reader) }
    private func untagged(_ tag: UInt8, _ reader: inout JDWPReader) -> JDWPValue {
        JDWPValue(tag: tag, bits: reader.integer(size: JDWPValue.primitiveSize(tag) ?? objectSize))
    }

    func write(object id: UInt64, to writer: inout JDWPWriter) { writer.integer(id, size: objectSize) }
    func write(type id: UInt64, to writer: inout JDWPWriter) { writer.integer(id, size: typeSize) }
    func write(_ location: Location, to writer: inout JDWPWriter) {
        writer.u8(location.typeTag)
        writer.integer(location.type, size: typeSize)
        writer.integer(location.method, size: methodSize)
        writer.integer(location.index, size: 8)
    }
    private func write(_ value: JDWPValue, tagged: Bool = true, to writer: inout JDWPWriter) {
        if tagged { writer.u8(value.tag) }
        writer.integer(value.bits, size: JDWPValue.primitiveSize(value.tag) ?? objectSize)
    }

    // MARK: - Classes

    /// Every loaded class whose signature passes `accept`.
    func loadedClasses(where accept: (String) -> Bool) throws -> [Class] {
        var reply = try connection.command(1, 20, timeout: 60), found: [Class] = []
        for _ in 0..<reply.count() {
            let tag = reply.u8(), id = type(&reply), signature = reply.string()
            _ = reply.string()
            _ = reply.i32()
            if accept(signature) { found.append(register(tag: tag, id: id, signature: signature)) }
        }
        return found
    }

    @discardableResult
    func register(tag: UInt8, id: UInt64, signature: String) -> Class {
        if let known = classes[id] { return known }
        let made = Class(tag: tag, id: id, signature: signature)
        classes[id] = made
        return made
    }

    func type(id: UInt64, tag: UInt8 = 1) throws -> Class {
        if let known = classes[id] { return known }
        var reply = try connection.command(2, 13) { write(type: id, to: &$0) }
        return register(tag: tag, id: id, signature: reply.string())
    }

    func type(of object: UInt64) throws -> Class {
        var reply = try connection.command(9, 1) { write(object: object, to: &$0) }
        let tag = reply.u8()
        return try type(id: type(&reply), tag: tag)
    }

    func methods(of type: Class) throws -> [Method] {
        if let known = type.methods { return known }
        var reply = try connection.command(2, 15) { write(type: type.id, to: &$0) }
        let found = (0..<reply.count()).map { _ -> Method in
            let id = reply.integer(size: methodSize), name = reply.string(), signature = reply.string()
            _ = reply.string()
            return Method(id: id, name: name, signature: signature, flags: reply.i32())
        }
        type.methods = found
        return found
    }

    func fields(of type: Class) throws -> [Field] {
        if let known = type.fields { return known }
        var reply = try connection.command(2, 14) { write(type: type.id, to: &$0) }
        let found = (0..<reply.count()).map { _ -> Field in
            let id = reply.integer(size: fieldSize), name = reply.string(), signature = reply.string()
            _ = reply.string()
            return Field(id: id, name: name, signature: signature, flags: reply.i32())
        }
        type.fields = found
        return found
    }

    func sourceFile(of type: Class) -> String? {
        if let known = type.sourceFile { return known }
        var reply = try? connection.command(2, 7) { write(type: type.id, to: &$0) }
        let found = reply?.string()
        type.sourceFile = .some(found)
        return found
    }

    /// The class and what it inherits from, nearest first.
    func hierarchy(of type: Class) throws -> [Class] {
        var chain = [type], current = type
        while current.tag == 1, chain.count < 64 {
            let parent: UInt64
            if let known = current.superclass { parent = known ?? 0 } else {
                var reply = try connection.command(3, 1) { write(type: current.id, to: &$0) }
                parent = self.type(&reply)
                current.superclass = .some(parent == 0 ? nil : parent)
            }
            guard parent != 0 else { break }
            current = try self.type(id: parent)
            chain.append(current)
        }
        return chain
    }

    func interfaces(of type: Class) throws -> [Class] {
        var reply = try connection.command(2, 10) { write(type: type.id, to: &$0) }
        return try (0..<reply.count()).map { _ in self.type(&reply) }.map { try self.type(id: $0, tag: 2) }
    }

    func lines(of method: Method, in type: Class) -> [(index: UInt64, line: Int)] {
        if let known = method.lines { return known }
        var found: [(UInt64, Int)] = []
        if var reply = try? connection.command(6, 1, { write(type: type.id, to: &$0); $0.integer(method.id, size: methodSize) }) {
            _ = reply.integer(size: 16)
            for _ in 0..<reply.count() { found.append((reply.integer(size: 8), reply.i32())) }
        }
        found.sort { $0.0 < $1.0 }
        method.lines = found
        return found
    }

    func variables(of method: Method, in type: Class) -> [Variable] {
        if let known = method.variables { return known }
        var found: [Variable] = []
        if var reply = try? connection.command(6, 5, { write(type: type.id, to: &$0); $0.integer(method.id, size: methodSize) }) {
            _ = reply.i32()
            for _ in 0..<reply.count() {
                let start = reply.integer(size: 8), name = reply.string(), signature = reply.string()
                _ = reply.string()
                let length = reply.integer(size: 4)
                found.append(Variable(start: start, length: length, name: name, signature: signature, slot: reply.i32()))
            }
        }
        method.variables = found
        return found
    }

    /// The class, method and one-based line of a location.
    func describe(_ location: Location) throws -> (type: Class, method: Method?, line: Int?) {
        let type = try type(id: location.type, tag: location.typeTag)
        guard let method = try methods(of: type).first(where: { $0.id == location.method }) else { return (type, nil, nil) }
        return (type, method, lines(of: method, in: type).last { $0.index <= location.index }?.line)
    }

    // MARK: - Threads

    func frames(of thread: UInt64, limit: Int) throws -> [(id: UInt64, location: Location)] {
        var count = try connection.command(11, 7) { write(object: thread, to: &$0) }
        let length = min(limit, count.i32())
        guard length > 0 else { return [] }
        var reply = try connection.command(11, 6) {
            write(object: thread, to: &$0)
            $0.u32(0)
            $0.u32(length)
        }
        return (0..<reply.count()).map { _ in (reply.integer(size: frameSize), location(&reply)) }
    }

    func threads() throws -> [(id: UInt64, name: String)] {
        var reply = try connection.command(1, 4)
        return (0..<reply.count()).map { _ in object(&reply) }.map { id in
            var name = try? connection.command(11, 1) { write(object: id, to: &$0) }
            return (id, name?.string() ?? "Thread \(id)")
        }
    }

    func this(thread: UInt64, frame: UInt64) throws -> JDWPValue {
        var reply = try connection.command(16, 3) {
            write(object: thread, to: &$0)
            $0.integer(frame, size: frameSize)
        }
        return value(&reply)
    }

    func local(_ variable: Variable, thread: UInt64, frame: UInt64) throws -> JDWPValue {
        var reply = try connection.command(16, 1) {
            write(object: thread, to: &$0)
            $0.integer(frame, size: frameSize)
            $0.u32(1)
            $0.u32(variable.slot)
            $0.u8(variable.signature.utf8.first ?? UInt8(ascii: "L"))
        }
        _ = reply.i32()
        return value(&reply)
    }

    func setLocal(_ variable: Variable, to value: JDWPValue, thread: UInt64, frame: UInt64) throws {
        try connection.command(16, 2) {
            write(object: thread, to: &$0)
            $0.integer(frame, size: frameSize)
            $0.u32(1)
            $0.u32(variable.slot)
            write(value, to: &$0)
        }
    }

    // MARK: - Objects

    func field(_ field: Field, of object: UInt64) throws -> JDWPValue {
        var reply = try connection.command(9, 2) {
            write(object: object, to: &$0)
            $0.u32(1)
            $0.integer(field.id, size: fieldSize)
        }
        _ = reply.i32()
        return value(&reply)
    }

    func staticField(_ field: Field, of type: Class) throws -> JDWPValue {
        var reply = try connection.command(2, 6) {
            write(type: type.id, to: &$0)
            $0.u32(1)
            $0.integer(field.id, size: fieldSize)
        }
        _ = reply.i32()
        return value(&reply)
    }

    func setField(_ field: Field, of object: UInt64, to value: JDWPValue) throws {
        try connection.command(9, 3) {
            write(object: object, to: &$0)
            $0.u32(1)
            $0.integer(field.id, size: fieldSize)
            write(value, tagged: false, to: &$0)
        }
    }

    func string(_ object: UInt64) throws -> String {
        var reply = try connection.command(10, 1) { write(object: object, to: &$0) }
        return reply.string()
    }

    func makeString(_ text: String) throws -> JDWPValue {
        var reply = try connection.command(1, 11) { $0.string(text) }
        return JDWPValue(tag: UInt8(ascii: "s"), bits: object(&reply))
    }

    func length(ofArray array: UInt64) throws -> Int {
        var reply = try connection.command(13, 1) { write(object: array, to: &$0) }
        return reply.i32()
    }

    func elements(ofArray array: UInt64, from start: Int, count: Int) throws -> [JDWPValue] {
        guard count > 0 else { return [] }
        var reply = try connection.command(13, 2) {
            write(object: array, to: &$0)
            $0.u32(start)
            $0.u32(count)
        }
        let tag = reply.u8()
        return (0..<reply.count()).map { _ in
            JDWPValue.primitiveSize(tag) == nil ? value(&reply) : untagged(tag, &reply)
        }
    }

    func setElement(_ index: Int, ofArray array: UInt64, to value: JDWPValue) throws {
        try connection.command(13, 3) {
            write(object: array, to: &$0)
            $0.u32(index)
            $0.u32(1)
            write(value, tagged: false, to: &$0)
        }
    }

    /// Runs a method of the app on its paused thread, the other threads staying paused.
    func invoke(_ method: Method, of type: Class, on object: UInt64, arguments: [JDWPValue], thread: UInt64) throws -> JDWPValue {
        invocations += 1
        var reply = try connection.command(method.isStatic ? 3 : 9, method.isStatic ? 3 : 6, timeout: 5) {
            if method.isStatic {
                write(type: type.id, to: &$0)
                write(object: thread, to: &$0)
            } else {
                write(object: object, to: &$0)
                write(object: thread, to: &$0)
                write(type: type.id, to: &$0)
            }
            $0.integer(method.id, size: methodSize)
            $0.u32(arguments.count)
            for argument in arguments { write(argument, to: &$0) }
            $0.u32(1)
        }
        let result = value(&reply), exception = value(&reply)
        guard exception.bits == 0 else {
            throw DebugPreparation.Failure("\(method.name) threw \((try? self.type(of: exception.bits).name) ?? "an exception").")
        }
        return result
    }

    // MARK: - Signatures

    /// `[Ljava/lang/String;` becomes `java.lang.String[]`.
    static func typeName(_ signature: String) -> String {
        var rest = signature[...], suffix = ""
        while rest.first == "[" {
            rest.removeFirst()
            suffix += "[]"
        }
        let name = switch rest.first {
        case "B": "byte"
        case "Z": "boolean"
        case "C": "char"
        case "S": "short"
        case "I": "int"
        case "J": "long"
        case "F": "float"
        case "D": "double"
        case "V": "void"
        case "L": rest.dropFirst().prefix { $0 != ";" }.replacingOccurrences(of: "/", with: ".")
        default: String(rest)
        }
        return name + suffix
    }

    static func parameters(of signature: String) -> [String] {
        var found: [String] = [], current = "", inClass = false
        for character in signature.dropFirst() {
            if character == ")", !inClass { break }
            current.append(character)
            if inClass {
                if character != ";" { continue }
                inClass = false
            } else if character == "L" {
                inClass = true
                continue
            } else if character == "[" { continue }
            found.append(current)
            current = ""
        }
        return found
    }
}
