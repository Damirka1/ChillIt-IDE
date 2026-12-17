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

    /// Starts `process` inside the gate.
    ///
    /// On Linux a child inherits the signal mask of the thread that starts it, and the threads
    /// of Dispatch and Swift concurrency block signals. A child with SIGCHLD blocked never
    /// learns that its own children exited (CMake waiting for make hangs), and one with
    /// SIGTERM blocked cannot be stopped, so the child starts with nothing blocked.
    public static func start(_ process: Process) throws {
        try withLock {
            #if os(Linux)
            var none = sigset_t(), previous = sigset_t()
            sigemptyset(&none)
            pthread_sigmask(SIG_SETMASK, &none, &previous)
            defer { pthread_sigmask(SIG_SETMASK, &previous, nil) }
            #endif
            try process.run()
        }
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
            // Uncaptured stderr goes to a pipe that is drained and dropped, not to NUL: with
            // Foundation's NUL handle as stderr, netcoredbg exits (code 1033) as soon as it
            // launches the program, and the debug session ends without stopping anywhere.
            let discarded = pipes.error == nil ? Pipe() : nil
            process.standardError = pipes.error ?? discarded
            // Every tool the IDE starts sees the SDKs chosen in Settings.
            if process.environment == nil { process.environment = Toolchain.environment() }
            try start(process)
            if let discarded {
                let reader = PipeReader(discarded.fileHandleForReading) { [process] in process.isRunning }
                let drain = Thread { while reader.next() != nil {} }
                drain.name = "ChillIt stderr drain"
                drain.start()
            }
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
