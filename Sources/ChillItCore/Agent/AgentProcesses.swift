import Foundation

/// Programs the agent starts in the project (tests, builds, scripts). Each belongs to its run and is stopped when the
/// run ends. Output is kept in memory, bounded, and read page by page with a cursor. A working-directory check is not
/// an OS sandbox: the program can do whatever the user's account can.
public final class AgentProcesses: @unchecked Sendable {
    static let pageChars = 8_000
    static let maxOutputChars = 1_048_576
    static let headChars = 2_000
    static let tailChars = 6_000
    static let maxNotableLines = 20
    static let notable = try! NSRegularExpression(pattern: "fail|error|exception|traceback|assert|panic", options: [.caseInsensitive])

    private final class Running: @unchecked Sendable {
        let id: String
        let argv: [String]
        let process: Process
        let lock = NSLock()
        var output = ""
        var dropped = 0
        var exitCode: Int32?
        var timedOut = false
        var stopped = false
        let finished = DispatchSemaphore(value: 0)

        init(id: String, argv: [String], process: Process) {
            self.id = id
            self.argv = argv
            self.process = process
        }

        func append(_ data: Data) {
            let text = String(decoding: data, as: UTF8.self)
            lock.locked {
                output += text
                if output.count > AgentProcesses.maxOutputChars {
                    let extra = output.count - AgentProcesses.maxOutputChars
                    output.removeFirst(extra)
                    dropped += extra
                }
            }
        }
    }

    private let workspace: AgentWorkspace
    private let lock = NSLock()
    private var running: [String: Running] = [:]
    /// The run was stopped: a program that starts at the same moment stops too.
    private var isStopping = false

    public init(workspace: AgentWorkspace) {
        self.workspace = workspace
    }

    /// Starts `argv` in `cwd`. Without `background` it waits up to `timeoutMs` and returns the output; a timed-out
    /// program is stopped. A background program keeps running until the run ends; read it with `read`.
    public func start(argv: [String], cwd: String, timeoutMs: Int, background: Bool) throws -> JSONValue {
        guard let program = argv.first, !program.isEmpty else {
            throw AgentToolError("INVALID_ARGUMENTS", "argv needs the program name first", recovery: "For example [\"python\", \"checks.py\"]")
        }
        let directory = try workspace.resolve(cwd, mustExist: true)
        let executable: URL
        if program.contains("/") || program.contains("\\") {
            executable = try workspace.resolve(program, mustExist: true)
        } else if let found = ProcessRunner.locate(program) {
            executable = found
        } else {
            throw AgentToolError("PROGRAM_NOT_FOUND", "\(program) was not found on PATH",
                                 recovery: "Check the program name. Shell built-ins need an explicit shell, e.g. [\"cmd\", \"/c\", \"dir\"] or [\"sh\", \"-c\", \"ls\"]")
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = Array(argv.dropFirst())
        process.currentDirectoryURL = directory
        var environment = Toolchain.environment()
        // Tools that page or colour their output wait for a terminal or fill the output with escapes.
        environment["NO_COLOR"] = "1"
        environment["GIT_PAGER"] = "cat"
        environment["PAGER"] = "cat"
        environment["PYTHONUNBUFFERED"] = "1"
        environment["DOTNET_CLI_TELEMETRY_OPTOUT"] = "1"
        process.environment = environment
        let id = "p" + String(UUID().uuidString.prefix(6)).lowercased()
        let entry = Running(id: id, argv: argv, process: process)
        let pipes: FileIOGate.LaunchedPipes
        do {
            pipes = try FileIOGate.launch(process, input: false, captureError: true)
        } catch {
            throw AgentToolError("START_FAILED", "\(program) could not be started: \(error.localizedDescription)")
        }
        let readers = DispatchGroup()
        for handle in [pipes.output.fileHandleForReading, pipes.error?.fileHandleForReading].compactMap({ $0 }) {
            readers.enter()
            Thread {
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    entry.append(chunk)
                }
                readers.leave()
            }.start()
        }
        Thread {
            process.waitUntilExit()
            _ = readers.wait(timeout: .now() + 2)
            entry.lock.locked { entry.exitCode = process.terminationStatus }
            entry.finished.signal()
        }.start()
        if lock.locked({ running[id] = entry; return isStopping }) { stop(entry) }

        if background {
            return ["process_id": .string(id), "state": "running", "background": true,
                    "note": "Read its output with read_process; it stops when this request ends."]
        }
        let timeout = DispatchTime.now() + .milliseconds(min(max(timeoutMs, 1_000), 600_000))
        if entry.finished.wait(timeout: timeout) == .timedOut {
            entry.lock.locked { entry.timedOut = true }
            end(entry)
            _ = entry.finished.wait(timeout: .now() + 5)
        } else {
            entry.finished.signal()
        }
        return headAndTail(entry)
    }

    /// A finished program's output: all of it when it fits a page, else its beginning, the lines of the omitted middle
    /// that mention failures or errors, and its end, where test runners put the summary. Live Gemma runs given only
    /// the first page started the same command again.
    private func headAndTail(_ entry: Running) -> JSONValue {
        let (output, exitCode, timedOut, stopped) = entry.lock.locked { (entry.output, entry.exitCode, entry.timedOut, entry.stopped) }
        var text = output
        var note: String?
        if output.count > Self.pageChars {
            let head = String(output.prefix(Self.headChars))
            let tail = String(output.suffix(Self.tailChars))
            let middle = String(output.dropFirst(Self.headChars).dropLast(Self.tailChars))
            let notable = middle.split(separator: "\n").filter {
                let line = String($0)
                return Self.notable.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
            }
            var marker = "[ChillIt: \(middle.count) characters omitted here; read_process with cursor=\(Self.headChars) reads them"
            if notable.isEmpty {
                marker += "]"
            } else {
                marker += ". The \(notable.count) omitted line(s) that mention failures or errors" +
                    (notable.count > Self.maxNotableLines ? ", first \(Self.maxNotableLines)" : "") + ":]\n" +
                    notable.prefix(Self.maxNotableLines).map { String($0.trimmingCharacters(in: .whitespaces).prefix(200)) }.joined(separator: "\n") +
                    "\n[ChillIt: end of the omitted part]"
            }
            text = head + "\n" + marker + "\n" + tail
            note = "Long output shortened in the middle"
        }
        var result: [String: JSONValue] = [
            "process_id": .string(entry.id), "argv": .array(entry.argv.map(JSONValue.string)),
            "state": .string(timedOut ? "timed_out" : stopped ? "stopped" : (exitCode == nil ? "running" : "exited")),
            "output": .string(text), "cursor": .number(Double(output.count))
        ]
        if let exitCode, !timedOut { result["exit_code"] = .number(Double(exitCode)) }
        if timedOut { result["note"] = "The program exceeded timeout_ms and was stopped; its exit code is unknown." }
        else if let note { result["note"] = .string(note) }
        return .object(result)
    }

    /// New output from `cursor` on, one page at a time; inspect `exit_code` before claiming a check passed.
    public func read(id: String, cursor: Int) throws -> AgentToolResult {
        guard let entry = lock.locked({ running[id] }) else {
            throw AgentToolError("UNKNOWN_PROCESS", "No process \(id) in this request", recovery: "Use the process_id that run_process returned")
        }
        let (output, dropped, exitCode, timedOut) = entry.lock.locked { (entry.output, entry.dropped, entry.exitCode, entry.timedOut) }
        let start = min(max(cursor - dropped, 0), output.count)
        let chunk = String(output.dropFirst(start).prefix(Self.pageChars))
        let next = dropped + start + chunk.count
        let more = next < dropped + output.count
        var data: [String: JSONValue] = [
            "process_id": .string(id), "output": .string(chunk), "cursor": .number(Double(next)),
            "state": .string(timedOut ? "timed_out" : (exitCode == nil ? "running" : "exited"))
        ]
        if let exitCode, !timedOut { data["exit_code"] = .number(Double(exitCode)) }
        if more { data["note"] = "More output follows; call read_process with this cursor." }
        return .success(.object(data), truncated: more)
    }

    public func stop(id: String) throws -> JSONValue {
        guard let entry = lock.locked({ running[id] }) else {
            throw AgentToolError("UNKNOWN_PROCESS", "No process \(id) in this request")
        }
        stop(entry)
        return ["process_id": .string(id), "state": "stopped"]
    }

    /// A new run may start programs again.
    func begin() { lock.locked { isStopping = false } }

    /// Stops everything still running; called when the run ends or the user stops it.
    public func stopAll() {
        let all = lock.locked { isStopping = true; return Array(running.values) }
        for entry in all { stop(entry) }
    }

    private func stop(_ entry: Running) {
        guard entry.process.isRunning else { return }
        entry.lock.locked { entry.stopped = true }
        end(entry)
    }

    /// Ends a program with everything it started: `npm test` or `dotnet test` only wait for the
    /// process that does the work, and that one would go on.
    private func end(_ entry: Running) {
        let tree = ProcessTree(root: UInt32(entry.process.processIdentifier))
        tree.terminate()
        #if !os(Windows)
        // Windows ends them at once; elsewhere a program may ignore the request.
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { tree.terminate(force: true) }
        #endif
    }

    /// For tests.
    var processIDs: [UInt32] { lock.locked { running.values.map { UInt32($0.process.processIdentifier) } } }

    /// Programs started in this run, with their exit codes, for the turn result.
    public var summary: [(argv: [String], exitCode: Int32?, timedOut: Bool)] {
        lock.locked { running.values.map { entry in entry.lock.locked { (entry.argv, entry.exitCode, entry.timedOut) } } }
    }
}

/// Read-only Git inspection of the project.
enum AgentGit {
    static func run(_ arguments: [String], in root: URL, limit: Int = 20_000) throws -> AgentToolResult {
        let output: ProcessRunner.Output
        do {
            output = try ProcessRunner.run("git", ["-c", "core.quotepath=off", "--no-pager"] + arguments, in: root)
        } catch {
            throw AgentToolError("GIT_UNAVAILABLE", "git could not be started", recovery: "Git is not installed or not on PATH")
        }
        guard output.succeeded else {
            let message = output.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            throw AgentToolError("GIT_FAILED", message.isEmpty ? "git \(arguments.first ?? "") failed" : String(message.prefix(1_000)))
        }
        let text = output.stdoutText
        let truncated = text.count > limit
        return .success(["output": .string(truncated ? String(text.prefix(limit)) + "\n[truncated]" : text)], truncated: truncated)
    }

    static let revision = try! NSRegularExpression(pattern: "^[A-Za-z0-9_./~^@{}-]{1,100}$")

    static func checkedRevision(_ value: String) throws -> String {
        guard !value.hasPrefix("-"), revision.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil else {
            throw AgentToolError("INVALID_ARGUMENTS", "revision must be a simple name such as HEAD, main or a commit hash")
        }
        return value
    }
}
