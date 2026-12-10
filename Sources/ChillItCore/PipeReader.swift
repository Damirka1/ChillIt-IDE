import Foundation

/// Reads a child process's pipe chunk by chunk until the process is gone.
///
/// On Windows `FileHandle.availableData` returns empty data whenever the pipe is momentarily
/// empty, and read loops took that for end of stream: a debug adapter that went quiet while it
/// launched the program (netcoredbg) or a slow language server was dropped as "terminated".
/// Here an empty read only ends the stream once the process has exited and nothing is left.
/// Used from one reader thread at a time.
public struct PipeReader: @unchecked Sendable {
    private let handle: FileHandle
    private let isAlive: () -> Bool

    public init(_ handle: FileHandle, isAlive: @escaping () -> Bool) {
        self.handle = handle
        self.isAlive = isAlive
    }

    /// The next chunk, or nil once the process has exited and its output is drained.
    public func next() -> Data? {
        while true {
            let data = handle.availableData
            if !data.isEmpty { return data }
            #if os(Windows)
            guard isAlive() else {
                // The last bytes may have landed between the read and the check.
                let rest = handle.availableData
                return rest.isEmpty ? nil : rest
            }
            Thread.sleep(forTimeInterval: 0.01)
            #else
            // POSIX reads block until data arrives; empty really is end of file.
            return nil
            #endif
        }
    }
}
