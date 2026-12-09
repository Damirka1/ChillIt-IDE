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

    public struct LaunchedPipes {
        public let input: Pipe?
        public let output: Pipe
        public let error: Pipe?
    }

    /// Creates the pipes and launches `process` inside the gate. Foundation's pipe
    /// handles are inheritable from creation, so pipes made outside the gate could be
    /// inherited by another child launched in between, which then keeps them open.
    public static func launch(_ process: Process, input: Bool, captureError: Bool) throws -> LaunchedPipes {
        try withLock {
            let pipes = LaunchedPipes(input: input ? Pipe() : nil, output: Pipe(), error: captureError ? Pipe() : nil)
            process.standardInput = pipes.input ?? FileHandle.nullDevice
            process.standardOutput = pipes.output
            process.standardError = pipes.error ?? FileHandle.nullDevice
            // Every tool the IDE starts sees the SDKs chosen in Settings.
            if process.environment == nil { process.environment = Toolchain.environment() }
            try process.run()
            return pipes
        }
    }

    public static func read(_ url: URL) throws -> Data {
        try withLock { try Data(contentsOf: url) }
    }

    public static func write(_ data: Data, to url: URL, options: Data.WritingOptions = []) throws {
        try withLock { try data.write(to: url, options: options) }
    }
}
