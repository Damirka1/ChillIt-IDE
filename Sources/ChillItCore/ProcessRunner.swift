import Foundation

/// Runs a command-line tool to completion and captures its output.
public enum ProcessRunner {
    public struct Output: Sendable {
        public let status: Int32
        public let stdout: Data
        public let stderr: Data
        public var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
        public var stderrText: String { String(decoding: stderr, as: UTF8.self) }
        public var succeeded: Bool { status == 0 }
    }

    public enum Failure: LocalizedError, Equatable {
        case toolNotFound(String)

        public var errorDescription: String? {
            switch self {
            case .toolNotFound(let name): "\(name) was not found on PATH."
            }
        }
    }

    /// Finds `name` on PATH (adding `.exe`/`.cmd`/`.bat` on Windows).
    public static func locate(_ name: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        let pathValue = environment["PATH"] ?? environment["Path"] ?? ""
        #if os(Windows)
        let separator: Character = ";"
        let suffixes = name.contains(".") ? [""] : [".exe", ".cmd", ".bat", ""]
        #else
        let separator: Character = ":"
        let suffixes = [""]
        #endif
        let fm = FileManager.default
        for folder in pathValue.split(separator: separator) where !folder.isEmpty {
            for suffix in suffixes {
                let candidate = URL(fileURLWithPath: String(folder)).appendingPathComponent(name + suffix)
                var isDirectory: ObjCBool = false
                if fm.fileExists(atPath: candidate.path, isDirectory: &isDirectory), !isDirectory.boolValue {
                    return candidate
                }
            }
        }
        return nil
    }

    /// Runs `tool` (a PATH name or a full path) with `arguments` in `directory`.
    /// Blocks the calling thread; call it from a background queue.
    public static func run(_ tool: String, _ arguments: [String], in directory: URL? = nil,
                           input: Data? = nil) throws -> Output {
        let executable: URL
        if tool.contains("/") || tool.contains("\\") {
            executable = URL(fileURLWithPath: tool)
        } else if let found = locate(tool) {
            executable = found
        } else {
            throw Failure.toolNotFound(tool)
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let directory { process.currentDirectoryURL = directory }
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        let inPipe = input.map { _ in Pipe() }
        process.standardInput = inPipe ?? FileHandle.nullDevice
        try FileIOGate.withLock { try process.run() }
        if let input, let inPipe {
            inPipe.fileHandleForWriting.write(input)
            try? inPipe.fileHandleForWriting.close()
        }
        // Read both pipes concurrently so a full stderr buffer cannot block stdout.
        let errorData = LockedData()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            errorData.set(errPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }
        let out = outPipe.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()
        return Output(status: process.terminationStatus, stdout: out, stderr: errorData.value)
    }
}

private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func set(_ value: Data) { lock.lock(); data = value; lock.unlock() }
    var value: Data { lock.lock(); defer { lock.unlock() }; return data }
}
