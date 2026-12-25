import Foundation
import Synchronization
#if os(macOS)
import Darwin
#elseif os(Windows)
import WinSDK
#endif

/// A line breakpoint, optionally conditional.
public struct SourceBreakpoint: Sendable, Equatable, Hashable, Codable {
    /// Zero-based line.
    public var line: Int
    public var condition: String?
    /// Stops on the matching hit only, e.g. `3` or `>= 10` (DAP `hitCondition`).
    public var hitCondition: String?
    /// A logpoint: prints this message (with `{expression}` parts) and does not stop.
    public var logMessage: String?
    /// A disabled breakpoint stays in the gutter but is not sent to the debugger.
    public var isEnabled: Bool

    public init(line: Int, condition: String? = nil, hitCondition: String? = nil,
                logMessage: String? = nil, isEnabled: Bool = true) {
        func clean(_ value: String?) -> String? {
            let trimmed = value?.trimmingCharacters(in: .whitespaces)
            return trimmed?.isEmpty == false ? trimmed : nil
        }
        self.line = line
        self.condition = clean(condition)
        self.hitCondition = clean(hitCondition)
        self.logMessage = clean(logMessage)
        self.isEnabled = isEnabled
    }

    /// Has a condition, hit count or log message: drawn with a mark in the gutter.
    public var hasSettings: Bool { condition != nil || hitCondition != nil || logMessage != nil }

    /// The breakpoints by line after an edit: each stays with its line of code. The ones on
    /// deleted lines go away; a line joined with others keeps its own.
    /// The same for plain line numbers.
    public static func moved(_ lines: [Int], from old: [String], to new: [String]) -> [(from: Int, to: Int)] {
        let marks = Dictionary(lines.map { ($0, SourceBreakpoint(line: $0, condition: "\($0)")) }) { first, _ in first }
        return moved(marks, from: old, to: new).compactMap { to, mark in mark.condition.flatMap(Int.init).map { ($0, to) } }
    }

    public static func moved(_ breakpoints: [Int: SourceBreakpoint], from old: [String], to new: [String]) -> [Int: SourceBreakpoint] {
        guard old.count != new.count else { return breakpoints }
        let shorter = min(old.count, new.count)
        var same = 0
        while same < shorter, old[same] == new[same] { same += 1 }
        var sameEnd = 0
        while sameEnd < shorter - same, old[old.count - 1 - sameEnd] == new[new.count - 1 - sameEnd] { sameEnd += 1 }
        let lastChanged = new.count - sameEnd - 1
        var result: [Int: SourceBreakpoint] = [:]
        for (line, breakpoint) in breakpoints.sorted(by: { $0.key < $1.key }) {
            let target: Int
            if line < same {
                target = line
            } else if line >= old.count - sameEnd {
                target = line + new.count - old.count
            } else {
                guard lastChanged >= same else { continue }
                target = min(line, lastChanged)
            }
            guard result[target] == nil else { continue }
            var moved = breakpoint
            moved.line = target
            result[target] = moved
        }
        return result
    }

    /// The `breakpoints` array of a DAP `setBreakpoints` request: enabled ones only.
    public static func dapItems(_ breakpoints: [SourceBreakpoint]) -> [JSONValue] {
        breakpoints.filter(\.isEnabled).sorted { $0.line < $1.line }.map { breakpoint in
            var item: [String: JSONValue] = ["line": .number(Double(breakpoint.line + 1))]
            if let condition = breakpoint.condition { item["condition"] = .string(condition) }
            if let hit = breakpoint.hitCondition { item["hitCondition"] = .string(hit) }
            if let message = breakpoint.logMessage { item["logMessage"] = .string(message) }
            return .object(item)
        }
    }
}

public struct DebugStackFrame: Sendable, Equatable {
    public let id: Int
    public let name: String
    public let url: URL?
    /// Zero-based line.
    public let line: Int
}

public struct DebugVariable: Sendable, Equatable {
    public let name: String
    public let value: String
    public let type: String?
    /// Non-zero when the variable has children to fetch.
    public let reference: Int
    /// Optional expression that evaluates to this variable in the current frame.
    public let evaluateName: String?
    /// Number of named child variables (for structured objects).
    public let namedVariables: Int?
    /// Number of indexed child variables (for arrays/lists/collections).
    public let indexedVariables: Int?

    public init(
        name: String,
        value: String,
        type: String? = nil,
        reference: Int = 0,
        evaluateName: String? = nil,
        namedVariables: Int? = nil,
        indexedVariables: Int? = nil
    ) {
        self.name = name
        self.value = value
        self.type = type
        self.reference = reference
        self.evaluateName = evaluateName
        self.namedVariables = namedVariables
        self.indexedVariables = indexedVariables
    }
}

/// Capabilities reported by the debug adapter in response to `initialize`.
/// Where the debugger stops by itself when the program throws.
public enum DebugExceptions: String, Sendable, CaseIterable {
    case never, uncaught, all

    /// The filters of an adapter that mean this; every adapter has its own names.
    func filters(among names: [String]) -> [String] {
        func isUncaught(_ name: String) -> Bool { name.lowercased().contains("uncaught") || name.lowercased().contains("unhandled") }
        switch self {
        case .never: return []
        case .uncaught: return names.filter(isUncaught)
        case .all:
            // "raised" and "all" have the uncaught ones in them; an adapter of a language may only know the moment of throwing.
            return names.filter { name in
                isUncaught(name) || ["all", "raised", "caught", "thrown"].contains(name) || name.hasSuffix("_throw")
            }
        }
    }
}

public struct DebugCapabilities: Sendable, Equatable {
    public var supportsSetVariable: Bool
    public var supportsSetExpression: Bool
    public var supportsEvaluateForHovers: Bool

    public init(
        supportsSetVariable: Bool = false,
        supportsSetExpression: Bool = false,
        supportsEvaluateForHovers: Bool = false
    ) {
        self.supportsSetVariable = supportsSetVariable
        self.supportsSetExpression = supportsSetExpression
        self.supportsEvaluateForHovers = supportsEvaluateForHovers
    }
}

/// Detailed result of a DAP `evaluate` request, including `variablesReference` for lazy expansion.
public struct DebugEvaluation: Sendable, Equatable {
    public let expression: String
    public let result: String
    public let type: String?
    public let reference: Int
    public let namedVariables: Int?
    public let indexedVariables: Int?

    public init(
        expression: String,
        result: String,
        type: String? = nil,
        reference: Int = 0,
        namedVariables: Int? = nil,
        indexedVariables: Int? = nil
    ) {
        self.expression = expression
        self.result = result
        self.type = type
        self.reference = reference
        self.namedVariables = namedVariables
        self.indexedVariables = indexedVariables
    }

    public var asVariable: DebugVariable {
        DebugVariable(
            name: expression,
            value: result,
            type: type,
            reference: reference,
            evaluateName: expression,
            namedVariables: namedVariables,
            indexedVariables: indexedVariables
        )
    }
}

/// What a debug adapter reports while a session runs.
public enum DebugEvent: Sendable {
    case initialized
    case process(id: UInt32)
    /// An Android app is open on the device.
    case launched(applicationID: String, device: String)
    case stopped(threadID: Int, reason: String, description: String?)
    case continued
    case output(category: String, text: String)
    case terminated
    case exited(code: Int)
    case breakpointsVerified([Int])
    case failed(String)
}

/// How to start a program under a debug adapter.
public struct DebugLaunch: Sendable {
    public enum Adapter: String, Sendable { case debugpy, lldb = "lldb-dap", netcoredbg, java, kotlin, node, android }
    public let adapter: Adapter
    public let program: URL
    public let arguments: [String]
    public let directory: URL
    /// Variables added to the debuggee's environment.
    public let environment: [String: String]

    let runtimeLaunch: Bool
    let android: Android?
    /// A Python module to run instead of `program`, such as `pytest`, and the interpreter of the project.
    let module: String?
    let interpreter: String?

    struct Android: Sendable {
        let config: RunConfiguration
        let deviceID: String?
        let hidesEmulator: Bool
    }

    /// Builds an Android app and debugs it on a device. See `AndroidRun` for the parameters.
    public init(android config: RunConfiguration, deviceID: String?, hidesEmulator: Bool) {
        adapter = .android
        program = config.file ?? config.directory
        arguments = []
        directory = config.directory
        environment = [:]
        runtimeLaunch = false
        module = nil
        interpreter = nil
        android = Android(config: config, deviceID: deviceID, hidesEmulator: hidesEmulator)
    }

    public init(adapter: Adapter, program: URL, arguments: [String] = [], directory: URL,
                environment: [String: String] = [:], runtimeLaunch: Bool = false) {
        self.runtimeLaunch = runtimeLaunch
        android = nil
        module = nil
        interpreter = nil
        self.adapter = adapter
        self.program = program
        self.arguments = arguments
        self.directory = directory
        self.environment = environment
    }

    /// Runs a Python module (`python -m module`) with the project's own interpreter.
    init(pythonModule module: String, arguments: [String], directory: URL, interpreter: String) {
        adapter = .debugpy
        program = directory
        self.arguments = arguments
        self.directory = directory
        environment = [:]
        runtimeLaunch = false
        android = nil
        self.module = module
        self.interpreter = interpreter
    }

    /// Adapter command line, or nil when the adapter is not installed.
    public var adapterCommand: [String]? {
        switch adapter {
        case .node:
            guard let node = Toolchain.bundledNode() ?? ProcessRunner.locate("node"), let server = Toolchain.jsDebugServer else { return nil }
            return [WorkspacePaths.display(node), WorkspacePaths.display(server), "0", "127.0.0.1"]
        case .debugpy:
            let python = Toolchain.python()
            guard ProcessRunner.locate(python) != nil || FileManager.default.isExecutableFile(atPath: python) else { return nil }
            // The bundled debugpy runs from its folder; an installed one is a fallback.
            if let adapter = Toolchain.debugpyAdapter { return [python, WorkspacePaths.display(adapter)] }
            return [python, "-m", "debugpy.adapter"]
        case .lldb:
            #if os(macOS)
            if let out = try? ProcessRunner.run("/usr/bin/xcrun", ["--find", "lldb-dap"]), out.succeeded {
                let path = out.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !path.isEmpty { return [path] }
            }
            #endif
            return ProcessRunner.locate("lldb-dap") == nil ? nil : ["lldb-dap"]
        case .netcoredbg:
            if let bundled = Toolchain.netcoredbg { return [WorkspacePaths.display(bundled), "--interpreter=vscode"] }
            return ProcessRunner.locate("netcoredbg") == nil ? nil : ["netcoredbg", "--interpreter=vscode"]
        case .android:
            return nil // The IDE talks to the app itself.
        case .java, .kotlin:
            return nil // Gradle debugging attaches to a per-session JVM port.
        }
    }

    var launchArguments: JSONValue {
        let program = JSONValue.string(WorkspacePaths.display(self.program))
        let cwd = JSONValue.string(WorkspacePaths.display(directory))
        let args = JSONValue.array(arguments.map { .string($0) })
        switch adapter {
        case .node:
            var config: [String: JSONValue] = ["type": "pwa-node", "request": "launch", "cwd": .string(nodeDebugPath(directory)),
                "console": "internalConsole", "env": .object(environment.mapValues(JSONValue.string))]
            if runtimeLaunch {
                config["runtimeExecutable"] = program
                config["runtimeArgs"] = args
            } else {
                config["program"] = .string(nodeDebugPath(self.program))
                config["args"] = args
                if let node = ProcessRunner.locate("node") ?? Toolchain.bundledNode() {
                    config["runtimeExecutable"] = .string(WorkspacePaths.display(node))
                }
            }
            return .object(config)
        case .debugpy:
            // Programs the script starts are not debugged: nobody would attach to them, and they would wait for that.
            var config: [String: JSONValue] = ["type": "python", "request": "launch", "cwd": cwd, "args": args, "subProcess": false,
                                               "console": "internalConsole", "justMyCode": true, "redirectOutput": true]
            if let module { config["module"] = .string(module) } else { config["program"] = program }
            if let interpreter { config["python"] = [.string(interpreter)] }
            return .object(config)
        case .lldb:
            return ["program": program, "cwd": cwd, "args": args, "stopOnEntry": false]
        case .netcoredbg:
            var env: [String: JSONValue] = [:]
            for (key, value) in environment { env[key] = .string(value) }
            return ["type": "coreclr", "request": "launch", "program": program, "cwd": cwd, "args": args,
                    "env": .object(env), "console": "internalConsole", "stopAtEntry": false, "justMyCode": true]
        case .java, .kotlin, .android:
            return [:]
        }
    }

    func jvmAttachArguments(port: Int) -> JSONValue {
        if adapter == .kotlin {
            return ["type": "kotlin", "request": "attach", "hostName": "127.0.0.1", "port": .number(Double(port)),
                    "projectRoot": .string(WorkspacePaths.display(directory))]
        }
        let sources = ["src/main/java", "src/main/kotlin"].map {
            JSONValue.string(WorkspacePaths.display(directory.appendingPathComponent($0)))
        }
        return ["type": "java", "request": "attach", "hostName": "127.0.0.1", "port": .number(Double(port)),
                "sourcePaths": .array(sources)]
    }
}

private func nodeDebugPath(_ url: URL) -> String {
    let path = WorkspacePaths.display(url.resolvingSymlinksInPath())
    #if os(Windows)
    let native = Array(path.replacingOccurrences(of: "/", with: "\\").utf16) + [0]
    let size = GetLongPathNameW(native, nil, 0)
    if size > 0 {
        var buffer = [WCHAR](repeating: 0, count: Int(size))
        let length = GetLongPathNameW(native, &buffer, size)
        if length > 0, length < size {
            return String(decoding: buffer.prefix(Int(length)), as: UTF16.self).replacingOccurrences(of: "\\", with: "/")
        }
    }
    #elseif os(macOS)
    if let physical = realpath(path, nil) {
        defer { free(physical) }
        return String(cString: physical)
    }
    #endif
    return path
}

/// A Debug Adapter Protocol session over stdio. Events and replies arrive on
/// a background thread.
public final class DebugSession: @unchecked Sendable {
    public var onEvent: (@Sendable (DebugEvent) -> Void)?

    private let launch: DebugLaunch
    private let process = Process()
    private let server = Process()
    private var port: Int?
    private var target: JSONValue?
    private var targetRequest = "attach"
    private let children = Mutex([DebugSession]())
    private let focused = Mutex<DebugSession?>(nil)
    private let jvm: GradleDebugRuntime?
    private let android = Mutex<(run: AndroidRun?, adapter: AndroidDebugAdapter?)>((nil, nil))
    /// Signalled when the app waits for the debugger, has failed to start, or is no longer wanted.
    private let androidReady = DispatchSemaphore(value: 0)
    /// Created with the process inside FileIOGate.
    private var input: Pipe?
    private let writeLock = NSLock()
    private let state = Mutex(State())

    private struct State {
        var seq = 1
        var pending: [Int: @Sendable (Bool, JSONValue?) -> Void] = [:]
        var decoder = LSPFrameDecoder()
        var breakpoints: [String: (url: URL, items: [SourceBreakpoint])] = [:]
        var capabilities = DebugCapabilities()
        var exceptions = DebugExceptions.uncaught
        var exceptionFilters: [String] = []
        var explainsExceptions = false
        var ended = false
    }

    public var capabilities: DebugCapabilities {
        if let child = focused.withLock({ $0 }) { return child.capabilities }
        return state.withLock { $0.capabilities }
    }

    public init(launch: DebugLaunch) {
        self.launch = launch
        jvm = launch.adapter == .java || launch.adapter == .kotlin
            ? GradleDebugRuntime(root: launch.directory, adapter: launch.adapter) : nil
    }

    /// Starts the adapter and the program; breakpoints set before this are sent
    /// when the adapter reports `initialized`.
    public func start() throws {
        if let target = launch.android { return try startAndroid(target) }
        var started = false
        defer {
            if !started && server.isRunning { server.terminate() }
        }
        let command: [String]
        let arguments: JSONValue
        let launchCommand: String
        if let jvm {
            let runtime = try jvm.start { [weak self] text in self?.onEvent?(.output(category: "stdout", text: text)) }
            command = runtime.command
            arguments = launch.jvmAttachArguments(port: runtime.jdwpPort)
            launchCommand = "attach"
        } else {
            guard let adapterCommand = launch.adapterCommand else {
                throw ProcessRunner.Failure.toolNotFound(launch.adapter == .debugpy ? "Python with debugpy" : launch.adapter.rawValue)
            }
            if launch.adapter == .node {
                if port == nil {
                    server.executableURL = URL(fileURLWithPath: adapterCommand[0])
                    server.arguments = Array(adapterCommand.dropFirst())
                    let pipes = try FileIOGate.launch(server, input: false, captureError: false)
                    var line = Data()
                    while line.count < 256 {
                        guard let byte = try pipes.output.fileHandleForReading.read(upToCount: 1), !byte.isEmpty else { break }
                        if byte.first == 10 { break }
                        line.append(byte)
                    }
                    port = Int(String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                        .split(separator: ":").last ?? "")
                }
                guard let port else { throw DebugPreparation.Failure(L("Node debug server did not announce a port.")) }
                // A byte-transparent TCP connection using the bundled Node runtime on both platforms.
                let relay = """
                const socket = require('net').connect(Number(process.argv[1]), '127.0.0.1');
                process.stdin.pipe(socket).pipe(process.stdout);
                socket.on('close', () => process.exit());
                socket.on('error', () => process.exit(1));
                """
                command = [adapterCommand[0], "-e", relay, String(port)]
            } else {
                command = adapterCommand
            }
            arguments = target ?? launch.launchArguments
            launchCommand = target == nil ? "launch" : targetRequest
        }
        let executable = command[0]
        let tool = executable.contains("/") || executable.contains("\\")
            ? URL(fileURLWithPath: executable) : ProcessRunner.locate(executable)
        guard let tool else { throw ProcessRunner.Failure.toolNotFound(executable) }
        process.executableURL = tool
        process.arguments = Array(command.dropFirst())
        process.currentDirectoryURL = launch.directory

        let pipes = try state.withLock { status in
            guard !status.ended else { throw DebugPreparation.Failure(L("Debug session stopped.")) }
            let pipes = try FileIOGate.launch(process, input: true, captureError: false)
            writeLock.lock()
            input = pipes.input
            writeLock.unlock()
            return pipes
        }
        let reading = pipes.output.fileHandleForReading
        let reader = Thread { [weak self] in self?.readLoop(reading) }
        reader.name = "ChillIt DAP reader"
        reader.start()
        started = true
        initialize(then: launchCommand, arguments)
    }

    /// Builds and opens the app, then attaches to it. Blocks until then.
    private func startAndroid(_ target: DebugLaunch.Android) throws {
        let ready = androidReady
        let result = Mutex<(app: String, port: Int, failure: String?, isAttached: Bool)>(("", 0, nil, false))
        let run = AndroidRun(target.config, deviceID: target.deviceID, hidesEmulator: target.hidesEmulator, debugging: true) { [weak self] event in
            switch event {
            case .output(let text): self?.onEvent?(.output(category: "stdout", text: text))
            case .launched(let app, let device): self?.onEvent?(.launched(applicationID: app, device: device))
            case .debuggable(let app, let port):
                result.withLock { ($0.app, $0.port) = (app, port) }
                ready.signal()
            case .ended(let failure):
                if result.withLock({ $0.failure = failure ?? L("The app has ended."); return $0.isAttached }) { self?.finishAndroid() }
                ready.signal()
            }
        }
        try state.withLock { status in
            guard !status.ended else { throw DebugPreparation.Failure(L("Debug session stopped.")) }
            android.withLock { $0.run = run }
        }
        run.start()
        ready.wait()
        let (app, port, failure, _) = result.withLock { $0 }
        if let failure { throw DebugPreparation.Failure(failure) }
        guard state.withLock({ !$0.ended }) else { return }
        let adapter = AndroidDebugAdapter(root: launch.directory, applicationID: app) { [weak self] in self?.handle($0) }
        do {
            try adapter.connect(port: port)
        } catch {
            run.stop()
            throw error
        }
        let isCurrent = state.withLock { status in
            guard !status.ended else { return false }
            android.withLock { $0.adapter = adapter }
            return true
        }
        guard isCurrent else { return adapter.close() }
        initialize(then: "attach", [:])
        if result.withLock({ $0.isAttached = true; return $0.failure != nil }) { finishAndroid() }
    }

    /// The app is gone, or the user is done with it.
    private func finishAndroid(closingApp: Bool = false) {
        let (run, adapter) = android.withLock { value in
            defer { value = (nil, nil) }
            return value
        }
        adapter?.close()
        run?.stop(closingApp: closingApp)
        androidReady.signal()
        let wasEnded = state.withLock { state in
            defer { state.ended = true }
            return state.ended
        }
        if !wasEnded { onEvent?(.terminated) }
    }

    private func initialize(then launchCommand: String, _ arguments: JSONValue) {
        request("initialize", [
            "clientID": "chillit", "clientName": "ChillIt IDE", "adapterID": .string(launch.adapter.rawValue),
            "linesStartAt1": true, "columnsStartAt1": true, "pathFormat": "path",
            "supportsStartDebuggingRequest": true, "supportsVariableType": true, "supportsRunInTerminalRequest": false
        ]) { [weak self] ok, body in
            guard let self else { return }
            guard ok else {
                self.onEvent?(.failed(L("The debug adapter did not initialize.")))
                self.stop()
                return
            }
            if let body {
                let caps = DebugCapabilities(
                    supportsSetVariable: body["supportsSetVariable"]?.boolValue == true,
                    supportsSetExpression: body["supportsSetExpression"]?.boolValue == true,
                    supportsEvaluateForHovers: body["supportsEvaluateForHovers"]?.boolValue == true
                )
                let filters = body["exceptionBreakpointFilters"]?.arrayValue?.compactMap { $0["filter"]?.stringValue } ?? []
                self.state.withLock {
                    $0.capabilities = caps
                    $0.exceptionFilters = filters
                    $0.explainsExceptions = body["supportsExceptionInfoRequest"]?.boolValue == true
                }
            }
            self.request(launchCommand, arguments) { [weak self] ok, body in
                if !ok {
                    self?.onEvent?(.failed(body?["message"]?.stringValue ?? L("Debug launch failed.")))
                    self?.stop()
                }
            }
        }
    }

    /// Where to stop when the program throws (sent at once when the session is running).
    public func stopAtExceptions(_ exceptions: DebugExceptions, send: Bool = true) {
        state.withLock { $0.exceptions = exceptions }
        for child in children.withLock({ $0 }) { child.stopAtExceptions(exceptions, send: send) }
        if send { sendExceptions() }
    }

    private func sendExceptions() {
        let (exceptions, names) = state.withLock { ($0.exceptions, $0.exceptionFilters) }
        guard !names.isEmpty else { return }
        request("setExceptionBreakpoints", ["filters": .array(exceptions.filters(among: names).map { .string($0) })])
    }

    /// Writes to the console what was thrown.
    private func explainException(thread: Int) {
        exception(thread: thread) { [weak self] text in
            if let text { self?.onEvent?(.output(category: "stderr", text: text + "\n")) }
        }
    }

    /// The type and message of the exception a thread stopped at; nil when the adapter does not tell.
    public func exception(thread: Int, completion: @escaping @Sendable (String?) -> Void) {
        if let child = focused.withLock({ $0 }) { return child.exception(thread: thread, completion: completion) }
        guard state.withLock({ $0.explainsExceptions }) else { return completion(nil) }
        request("exceptionInfo", ["threadId": .number(Double(thread))]) { ok, body in
            guard ok, let body else { return completion(nil) }
            let parts = [body["exceptionId"]?.stringValue, body["description"]?.stringValue ?? body["details"]?["message"]?.stringValue]
            let text = parts.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: ": ")
            completion(text.isEmpty ? nil : text)
        }
    }

    /// Replaces the breakpoints of one file (sent at once when the session is running).
    public func setBreakpoints(_ url: URL, _ breakpoints: [SourceBreakpoint], send: Bool = true) {
        let key = WorkspacePaths.display(url).lowercased()
        state.withLock { $0.breakpoints[key] = (url, breakpoints) }
        for child in children.withLock({ $0 }) { child.setBreakpoints(url, breakpoints, send: send) }
        if send { sendBreakpoints(url, breakpoints) }
    }

    private func sendBreakpoints(_ url: URL, _ breakpoints: [SourceBreakpoint]) {
        let items = SourceBreakpoint.dapItems(breakpoints)
        let enabled = breakpoints.filter(\.isEnabled).sorted { $0.line < $1.line }
        // PDB and other debug symbol paths are usually recorded with symlinks resolved.
        let path = breakpointPath(url)
        request("setBreakpoints", [
            "source": ["path": .string(path), "name": .string(url.lastPathComponent)],
            "breakpoints": .array(items),
            "lines": .array(enabled.map { .number(Double($0.line + 1)) })
        ]) { [weak self] ok, body in
            guard ok else { return }
            let verified = body?["breakpoints"]?.arrayValue?.compactMap { item -> Int? in
                item["verified"]?.boolValue == true ? item["line"]?.intValue.map { $0 - 1 } : nil
            } ?? []
            self?.onEvent?(.breakpointsVerified(verified))
        }
    }

    private func breakpointPath(_ url: URL) -> String {
        let path = WorkspacePaths.display(url.resolvingSymlinksInPath())
        #if os(macOS)
        // Foundation abbreviates /private/tmp even after resolving symlinks; MSBuild's PDB can record the physical path.
        if launch.adapter == .netcoredbg, let physical = realpath(path, nil) {
            defer { free(physical) }
            return String(cString: physical)
        }
        #endif
        #if os(Windows)
        // netcoredbg matches breakpoints against the PDB's document paths literally: with forward
        // slashes they stay pending forever and the program runs past them.
        if launch.adapter == .netcoredbg { return path.replacingOccurrences(of: "/", with: "\\") }
        #endif
        return launch.adapter == .node ? nodeDebugPath(url) : path
    }

    // MARK: Inspection

    public func stackTrace(thread: Int, completion: @escaping @Sendable ([DebugStackFrame]) -> Void) {
        request("stackTrace", ["threadId": .number(Double(thread)), "startFrame": 0, "levels": 50]) { _, body in
            let frames = body?["stackFrames"]?.arrayValue?.compactMap { frame -> DebugStackFrame? in
                guard let id = frame["id"]?.intValue, let name = frame["name"]?.stringValue else { return nil }
                let path = frame["source"]?["path"]?.stringValue
                let url = path.map { LSPText.url(forURI: $0) ?? URL(fileURLWithPath: $0) }
                return DebugStackFrame(id: id, name: name, url: url,
                                       line: max(0, (frame["line"]?.intValue ?? 1) - 1))
            } ?? []
            completion(frames)
        }
    }

    /// Variables of a frame's first non-empty scopes (locals first).
    public func variables(frame: Int, completion: @escaping @Sendable ([DebugVariable]) -> Void) {
        request("scopes", ["frameId": .number(Double(frame))]) { [weak self] _, body in
            let scopes = body?["scopes"]?.arrayValue ?? []
            guard let first = scopes.first(where: { $0["expensive"]?.boolValue != true }) ?? scopes.first,
                  let reference = first["variablesReference"]?.intValue else { return completion([]) }
            self?.children(of: reference, completion: completion)
        }
    }

    public func children(
        of reference: Int,
        filter: String? = nil,
        start: Int? = nil,
        count: Int? = nil,
        completion: @escaping @Sendable ([DebugVariable]) -> Void
    ) {
        var arguments: [String: JSONValue] = ["variablesReference": .number(Double(reference))]
        if let filter { arguments["filter"] = .string(filter) }
        if let start { arguments["start"] = .number(Double(start)) }
        if let count { arguments["count"] = .number(Double(count)) }
        request("variables", .object(arguments)) { _, body in
            let items = body?["variables"]?.arrayValue?.compactMap { item -> DebugVariable? in
                guard let name = item["name"]?.stringValue else { return nil }
                return DebugVariable(
                    name: name,
                    value: item["value"]?.stringValue ?? "",
                    type: item["type"]?.stringValue,
                    reference: item["variablesReference"]?.intValue ?? 0,
                    evaluateName: item["evaluateName"]?.stringValue,
                    namedVariables: item["namedVariables"]?.intValue,
                    indexedVariables: item["indexedVariables"]?.intValue
                )
            } ?? []
            completion(items)
        }
    }

    public func evaluate(_ expression: String, frame: Int?, completion: @escaping @Sendable (String) -> Void) {
        var arguments: [String: JSONValue] = ["expression": .string(expression), "context": "repl"]
        if let frame { arguments["frameId"] = .number(Double(frame)) }
        request("evaluate", .object(arguments)) { ok, body in
            completion(ok ? (body?["result"]?.stringValue ?? "") : (body?["message"]?.stringValue ?? "error"))
        }
    }

    /// Evaluates `expression` in `frame`, returning structured `DebugEvaluation` (including `variablesReference`).
    /// When `context == "hover"` fails, automatically falls back to `"watch"` and then `"repl"`.
    public func evaluateDetailed(
        _ expression: String,
        frame: Int?,
        context: String = "hover",
        completion: @escaping @Sendable (Result<DebugEvaluation, any Error>) -> Void
    ) {
        var arguments: [String: JSONValue] = ["expression": .string(expression), "context": .string(context)]
        if let frame { arguments["frameId"] = .number(Double(frame)) }
        request("evaluate", .object(arguments)) { [weak self] ok, body in
            if ok, let body {
                let eval = DebugEvaluation(
                    expression: expression,
                    result: body["result"]?.stringValue ?? "",
                    type: body["type"]?.stringValue,
                    reference: body["variablesReference"]?.intValue ?? 0,
                    namedVariables: body["namedVariables"]?.intValue,
                    indexedVariables: body["indexedVariables"]?.intValue
                )
                completion(.success(eval))
                return
            }
            if context == "hover", let self {
                self.evaluateDetailed(expression, frame: frame, context: "watch", completion: completion)
                return
            }
            if context == "watch", let self {
                self.evaluateDetailed(expression, frame: frame, context: "repl", completion: completion)
                return
            }
            let message = body?["message"]?.stringValue ?? L("Evaluation failed")
            completion(.failure(DebugPreparation.Failure(message)))
        }
    }

    /// Updates a child variable's value via DAP `setVariable`.
    public func setVariable(
        parentReference: Int,
        name: String,
        value: String,
        completion: @escaping @Sendable (Result<String, any Error>) -> Void
    ) {
        let arguments: [String: JSONValue] = [
            "variablesReference": .number(Double(parentReference)),
            "name": .string(name),
            "value": .string(value)
        ]
        request("setVariable", .object(arguments)) { ok, body in
            if ok {
                completion(.success(body?["value"]?.stringValue ?? value))
            } else {
                completion(.failure(DebugPreparation.Failure(body?["message"]?.stringValue ?? L("Failed to set variable"))))
            }
        }
    }

    /// Updates an expression's value via DAP `setExpression`.
    public func setExpression(
        _ expression: String,
        value: String,
        frame: Int?,
        completion: @escaping @Sendable (Result<String, any Error>) -> Void
    ) {
        var arguments: [String: JSONValue] = [
            "expression": .string(expression),
            "value": .string(value)
        ]
        if let frame { arguments["frameId"] = .number(Double(frame)) }
        request("setExpression", .object(arguments)) { ok, body in
            if ok {
                completion(.success(body?["value"]?.stringValue ?? value))
            } else {
                completion(.failure(DebugPreparation.Failure(body?["message"]?.stringValue ?? L("Failed to set expression"))))
            }
        }
    }

    // MARK: Execution

    public func resume(thread: Int) { request("continue", ["threadId": .number(Double(thread))]) }
    public func stepOver(thread: Int) { request("next", ["threadId": .number(Double(thread))]) }
    public func stepInto(thread: Int) { request("stepIn", ["threadId": .number(Double(thread))]) }
    public func stepOut(thread: Int) { request("stepOut", ["threadId": .number(Double(thread))]) }
    public func pause(thread: Int) { request("pause", ["threadId": .number(Double(thread))]) }

    /// The threads of the running program, the main one first.
    public func threads(completion: @escaping @Sendable ([Int]) -> Void) {
        request("threads") { _, body in completion(body?["threads"]?.arrayValue?.compactMap { $0["id"]?.intValue } ?? []) }
    }

    public func stop() {
        let alreadyEnded = state.withLock { state -> Bool in
            defer { state.ended = true }
            return state.ended
        }
        if launch.android != nil { return finishAndroid(closingApp: true) }
        for child in children.withLock({ $0 }) { child.stop() }
        guard !alreadyEnded else {
            if server.isRunning { server.terminate() }
            return
        }
        guard process.isRunning else {
            jvm?.stop()
            if server.isRunning { server.terminate() }
            return
        }
        disconnect()
    }

    private func disconnect() {
        request("disconnect", ["terminateDebuggee": true]) { [process, jvm, server] _, _ in
            jvm?.stop()
            if process.isRunning { process.terminate() }
            if server.isRunning { server.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [process, jvm, server] in
            jvm?.stop()
            if process.isRunning { process.terminate() }
            if server.isRunning { server.terminate() }
        }
    }

    // MARK: Transport

    private func request(_ command: String, _ arguments: JSONValue? = nil,
                         reply: (@Sendable (Bool, JSONValue?) -> Void)? = nil) {
        if ["stackTrace", "scopes", "variables", "evaluate", "setVariable", "setExpression", "continue", "next", "stepIn", "stepOut", "pause", "threads"].contains(command),
           let child = focused.withLock({ $0 }) {
            child.request(command, arguments, reply: reply)
            return
        }
        let seq = state.withLock { state -> Int in
            defer { state.seq += 1 }
            if let reply { state.pending[state.seq] = reply }
            return state.seq
        }
        var message: [String: JSONValue] = ["seq": .number(Double(seq)), "type": "request", "command": .string(command)]
        if let arguments { message["arguments"] = arguments }
        if let adapter = android.withLock({ $0.adapter }) { return adapter.receive(.object(message)) }
        write(JSONValue.object(message).encoded())
    }

    private func write(_ body: Data) {
        writeLock.lock()
        defer { writeLock.unlock() }
        try? input?.fileHandleForWriting.write(contentsOf: LSPFraming.frame(body))
    }

    private func readLoop(_ reader: FileHandle) {
        let pipe = PipeReader(reader) { [process] in process.isRunning }
        while let chunk = pipe.next() {
            let bodies = state.withLock { $0.decoder.append(chunk) }
            for body in bodies {
                if let message = JSONValue.decode(body) { handle(message) }
            }
        }
        jvm?.stop()
        if server.isRunning { server.terminate() }
        let wasEnded = state.withLock { state in
            defer { state.ended = true }
            return state.ended
        }
        if !wasEnded { onEvent?(.terminated) }
    }

    private func handle(_ message: JSONValue) {
        switch message["type"]?.stringValue {
        case "response":
            guard let seq = message["request_seq"]?.intValue else { return }
            let reply = state.withLock { $0.pending.removeValue(forKey: seq) }
            let success = message["success"]?.boolValue == true
            let body = message["body"]
            let error = body?["error"]?["format"] ?? message["message"]
            reply?(success, success ? body : (error.map { ["message": $0] } ?? body))
        case "event":
            let body = message["body"]
            switch message["event"]?.stringValue {
            case "process":
                if let id = body?["systemProcessId"]?.intValue.flatMap(UInt32.init(exactly:)), id > 0 {
                    onEvent?(.process(id: id))
                }
            case "initialized":
                // Send every known breakpoint, then let the program run.
                let all = state.withLock { Array($0.breakpoints.values) }
                for entry in all { sendBreakpoints(entry.url, entry.items) }
                sendExceptions()
                request("configurationDone")
                onEvent?(.initialized)
            case "stopped":
                onEvent?(.stopped(threadID: body?["threadId"]?.intValue ?? 1,
                                  reason: body?["reason"]?.stringValue ?? "pause",
                                  description: body?["description"]?.stringValue ?? body?["text"]?.stringValue))
                if body?["reason"]?.stringValue == "exception" { explainException(thread: body?["threadId"]?.intValue ?? 1) }
            case "continued":
                onEvent?(.continued)
            case "output":
                let category = body?["category"]?.stringValue ?? "console"
                if category != "telemetry", let text = body?["output"]?.stringValue {
                    onEvent?(.output(category: category, text: text))
                }
            case "exited":
                onEvent?(.exited(code: body?["exitCode"]?.intValue ?? 0))
            case "terminated":
                if launch.android != nil { return finishAndroid() }
                state.withLock { $0.ended = true }
                onEvent?(.terminated)
                if process.isRunning { disconnect() }
            default:
                break
            }
        case "request":
            if message["command"]?.stringValue == "startDebugging", let port,
               let config = message["arguments"]?["configuration"], let seq = message["seq"] {
                let child = DebugSession(launch: launch)
                child.port = port
                child.target = config
                child.targetRequest = message["arguments"]?["request"]?.stringValue ?? "attach"
                child.onEvent = { [weak self, weak child] event in
                    switch event {
                    case .exited, .terminated: break
                    case .stopped:
                        self?.focused.withLock { $0 = child }
                        self?.onEvent?(event)
                    default: self?.onEvent?(event)
                    }
                }
                children.withLock { $0.append(child) }
                for entry in state.withLock({ Array($0.breakpoints.values) }) {
                    child.setBreakpoints(entry.url, entry.items, send: false)
                }
                child.stopAtExceptions(state.withLock { $0.exceptions }, send: false)
                do {
                    try child.start()
                    write(JSONValue.object(["type": "response", "seq": 0, "request_seq": seq,
                                            "command": "startDebugging", "success": true]).encoded())
                } catch {
                    onEvent?(.failed(error.localizedDescription))
                    write(JSONValue.object(["type": "response", "seq": 0, "request_seq": seq,
                                            "command": "startDebugging", "success": false]).encoded())
                }
                return
            }
            // Reverse requests (runInTerminal…) are not supported; answer so the adapter does not wait.
            if let seq = message["seq"]?.intValue {
                write(JSONValue.object(["seq": 0, "type": "response", "request_seq": .number(Double(seq)),
                                        "success": false, "command": message["command"] ?? "",
                                        "message": "not supported"]).encoded())
            }
        default:
            break
        }
    }
}
