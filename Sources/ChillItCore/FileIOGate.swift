import Foundation

/// Keeps file handles and process launches apart.
///
/// On Windows, Foundation opens files with inheritable handles and `Process`
/// launches children with handle inheritance on, so a child started while a
/// file is open keeps that file open until it exits, and saving it fails
/// with a sharing violation. File reads and writes hold this lock while
/// their handle is open; process launches hold it only for the launch itself.
public enum FileIOGate {
    private static let lock = NSRecursiveLock()

    public static func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    public static func read(_ url: URL) throws -> Data {
        try withLock { try Data(contentsOf: url) }
    }

    public static func write(_ data: Data, to url: URL, options: Data.WritingOptions = []) throws {
        try withLock { try data.write(to: url, options: options) }
    }
}
