import Foundation

struct DBDriverError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

protocol DBSession: AnyObject {
    func tables() throws -> [DBTable]
    func execute(_ sql: String, limit: Int) throws -> [DBResult]
    func apply(_ statements: [DBWriteStatement]) throws
    func setManual(_ manual: Bool) throws
    var inTransaction: Bool { get }
    func commit() throws
    func rollback() throws
    func cancel()
    func close()
}

/// One session per console. Call all methods on its serial worker except cancel,
/// which can be requested while the worker is blocked in an engine.
public final class DBConnection: @unchecked Sendable {
    private let session: any DBSession

    public init(profile: DBProfile, password: String, create: Bool = false) throws {
        if profile.engine == .sqlite {
            session = try SQLiteSession(profile, create: create)
        } else {
            session = try JDBCSession(profile, password: password)
        }
    }

    public func tables() throws -> [DBTable] { try session.tables() }
    public func execute(_ sql: String, limit: Int) throws -> [DBResult] {
        guard !sql.utf8.contains(0) else { throw DBDriverError(L("SQL contains a NUL character.")) }
        return try session.execute(sql, limit: max(1, min(10_000, limit)))
    }
    public func apply(_ statements: [DBWriteStatement]) throws {
        if !statements.isEmpty { try session.apply(statements) }
    }
    public func setManual(_ manual: Bool) throws { try session.setManual(manual) }
    public var inTransaction: Bool { session.inTransaction }
    public func commit() throws { try session.commit() }
    public func rollback() throws { try session.rollback() }
    public func cancel() { session.cancel() }
    public func close() { session.close() }
    deinit { close() }
}
