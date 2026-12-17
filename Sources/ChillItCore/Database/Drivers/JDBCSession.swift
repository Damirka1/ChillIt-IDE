import Foundation

/// A serial, isolated JDBC session. Requests use a count of UTF-8 fields, each
/// with a signed 32-bit byte length (-1 means SQL NULL). The reply is one
/// length-prefixed JSON envelope. Neither SQL nor credentials enter argv.
final class JDBCSession: DBSession {
    private struct Reply: Decodable {
        var transaction: Bool
        var error: String?
        var results: [DBResult]?
        var tables: [DBTable]?
    }

    private let process = Process()
    private let writer = Pipe()
    private let reader = Pipe()
    private let writeLock = NSLock()
    private var closed = false
    private(set) var inTransaction = false

    init(_ profile: DBProfile, password: String) throws {
        guard let driver = DBDriverPackage(engine: profile.engine), driver.installed else {
            throw DBDriverError(L("Install the JDBC driver first."))
        }
        try driver.verify(Data(contentsOf: driver.file))
        guard let bridge = Toolchain.bundled("jdbc"),
              let java = Toolchain.toolJava() else {
            throw DBDriverError(L("The JDBC bridge or Java runtime is missing."))
        }
        #if os(Windows)
        let separator = ";"
        #else
        let separator = ":"
        #endif
        let paths = [bridge, driver.file].map { WorkspacePaths.display($0) }
        guard paths.allSatisfy({ !$0.contains(separator) }) else {
            throw DBDriverError(L("Invalid JDBC class path."))
        }
        process.executableURL = URL(fileURLWithPath: java)
        process.arguments = ["-Xmx256m", "-cp", paths.joined(separator: separator), "DatabaseBridge"]
        process.currentDirectoryURL = bridge
        process.standardInput = writer
        process.standardOutput = reader
        process.standardError = FileHandle.nullDevice
        try FileIOGate.start(process)
        do {
            try request(["open", profile.engine.rawValue, profile.host, String(profile.port), profile.database,
                         profile.user, password, String(profile.tls), String(profile.readOnly),
                         String(min(3600, max(1, profile.timeout)))])
        } catch {
            close()
            throw error
        }
    }

    func tables() throws -> [DBTable] { try request(["tables"]).tables ?? [] }
    func execute(_ sql: String, limit: Int) throws -> [DBResult] {
        try request(["query", String(limit), sql]).results ?? []
    }
    func apply(_ statements: [DBWriteStatement]) throws {
        var fields: [String?] = ["apply"]
        for change in statements {
            fields.append(change.sql)
            fields.append(String(change.parameters.count))
            fields.append(contentsOf: change.parameters)
        }
        try request(fields)
    }
    func setManual(_ manual: Bool) throws { try request(["manual", String(manual)]) }
    func commit() throws { try request(["commit"]) }
    func rollback() throws { try request(["rollback"]) }
    func cancel() { try? send(["cancel"]) }
    func close() {
        writeLock.withLock {
            guard !closed else { return }
            closed = true
            try? writer.fileHandleForWriting.close()
            try? reader.fileHandleForReading.close()
        }
    }

    private func send(_ fields: [String?]) throws {
        var packet = Data()
        func integer(_ number: Int) {
            var big = Int32(number).bigEndian
            withUnsafeBytes(of: &big) { packet.append(contentsOf: $0) }
        }
        integer(fields.count)
        for field in fields {
            guard let field else { integer(-1); continue }
            integer(field.utf8.count)
            packet.append(contentsOf: field.utf8)
        }
        try writeLock.withLock {
            guard !closed else { throw DBDriverError(L("Connection closed.")) }
            try writer.fileHandleForWriting.write(contentsOf: packet)
        }
    }

    private func read(_ count: Int) throws -> Data {
        var data = Data()
        while data.count < count {
            guard let chunk = try reader.fileHandleForReading.read(upToCount: count - data.count),
                  !chunk.isEmpty else { throw DBDriverError(L("JDBC helper stopped. Check the transaction state.")) }
            data.append(chunk)
        }
        return data
    }

    @discardableResult private func request(_ fields: [String?]) throws -> Reply {
        let reply: Reply
        do {
            try send(fields)
            let count = try read(4).reduce(0) { ($0 << 8) | Int($1) }
            guard count > 0, count <= 64 * 1024 * 1024 else {
                throw DBDriverError(L("Invalid JDBC response."))
            }
            reply = try JSONDecoder().decode(Reply.self, from: read(count))
        } catch {
            close()
            throw error
        }
        inTransaction = reply.transaction
        if let error = reply.error { throw DBDriverError(error) }
        return reply
    }
}
