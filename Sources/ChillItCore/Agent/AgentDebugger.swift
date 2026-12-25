import Foundation

/// The program the agent looks into with the debugger: one at a time, stopped when the run ends. Every function that
/// waits blocks its thread. It is apart from the user's own debugging: other breakpoints, another program.
final class AgentDebugger: @unchecked Sendable {
    enum Step: String, CaseIterable { case go = "continue", over, into, out, pause }

    enum Phase: Equatable {
        case starting, running
        case stopped(thread: Int, reason: String)
        case ended(failure: String?)
    }

    static let maxOutputChars = 1_048_576
    static let outputChars = 4_000
    static let valueChars = 300
    static let maxLocals = 40
    static let maxFrames = 12
    static let maxChildren = 12
    /// How long the agent waits for the program to stop before it is told that it still runs.
    var patience: Double = 60
    /// How long an adapter may take to answer about a program that stands still.
    static let answerSeconds: Double = 15

    private let workspace: AgentWorkspace
    private let condition = NSCondition()
    // Everything below is read and changed under the condition.
    private var id = UUID()
    private var session: DebugSession?
    private var preparing: [Process] = []
    private var phase = Phase.ended(failure: nil)
    private var exitCode: Int?
    private var output = ""
    private var readOutput = 0
    private var frames: [DebugStackFrame] = []
    /// The frame the last answer described.
    private var shownFrame = 0

    init(workspace: AgentWorkspace) { self.workspace = workspace }

    // MARK: - Running

    /// Starts a program and waits until it stops or ends. What ran before is stopped. `prepare` may build first and
    /// gives every program it starts to its argument.
    func start(breakpoints: [URL: [SourceBreakpoint]], exceptions: DebugExceptions,
               prepare: (@escaping (Process) -> Void) throws -> DebugLaunch) throws -> JSONValue {
        stop()
        let current = UUID()
        condition.withLock {
            id = current
            phase = .starting
            (exitCode, output, readOutput, frames) = (nil, "", 0, [])
        }
        let launch: DebugLaunch
        do {
            launch = try prepare { [weak self] process in self?.add(process, of: current) }
        } catch {
            guard isCurrent(current) else { throw CancellationError() }
            condition.withLock { phase = .ended(failure: nil) }
            throw AgentToolError("START_FAILED", error.localizedDescription, recovery: "Fix what the message says, or read the code instead")
        }
        let session = DebugSession(launch: launch)
        session.onEvent = { [weak self] in self?.receive($0, of: current) }
        session.stopAtExceptions(exceptions, send: false)
        for (url, items) in breakpoints { session.setBreakpoints(url, items, send: false) }
        let isWanted = condition.withLock {
            guard id == current else { return false }
            preparing = []
            self.session = session
            phase = .running
            return true
        }
        guard isWanted else { throw CancellationError() }
        do {
            try session.start()
        } catch {
            guard isCurrent(current) else { throw CancellationError() }
            stop()
            throw AgentToolError("START_FAILED", "The debugger could not be started: \(error.localizedDescription)",
                                 recovery: "Read the code and run the test with run_tests instead")
        }
        return try wait(for: current)
    }

    /// Lets the program go on and waits until it stops again or ends.
    func step(_ step: Step, breakpoints: [URL: [SourceBreakpoint]]?) throws -> JSONValue {
        let (current, session, phase) = condition.withLock { (id, self.session, self.phase) }
        guard let session else { throw Self.nothingRuns }
        if let breakpoints { for (url, items) in breakpoints { session.setBreakpoints(url, items) } }
        switch (phase, step) {
        case (.ended, _), (.starting, _): throw Self.nothingRuns
        case (.stopped, .pause): return describe(current)
        case (.stopped(let thread, _), _):
            condition.withLock { if id == current { (self.phase, frames) = (.running, []) } }
            switch step {
            case .go, .pause: session.resume(thread: thread)
            case .over: session.stepOver(thread: thread)
            case .into: session.stepInto(thread: thread)
            case .out: session.stepOut(thread: thread)
            }
        case (.running, .pause):
            let threads = answer { session.threads(completion: $0) } ?? []
            session.pause(thread: threads.first ?? 1)
        case (.running, _): break // It is on its way already: only wait for it.
        }
        return try wait(for: current)
    }

    /// Values of expressions where the program stands: in the frame of this number or the one described last.
    func evaluate(_ expressions: [String], frame number: Int?) throws -> JSONValue {
        let (session, phase, frames, shown) = condition.withLock { (self.session, self.phase, self.frames, self.shownFrame) }
        let index = number ?? shown
        guard let session else { throw Self.nothingRuns }
        guard case .stopped = phase else {
            throw AgentToolError("NOT_STOPPED", "The program is running, so it has no values to read", recovery: "Stop it first: debug_step with pause, or with a breakpoint")
        }
        guard frames.indices.contains(index) else {
            throw AgentToolError("INVALID_ARGUMENTS", "There is no frame \(index)", recovery: "Use a frame number from the last debug_start or debug_step result")
        }
        let frame = frames[index]
        let values = expressions.map { expression -> JSONValue in
            let result = answer { (done: @escaping @Sendable (Result<DebugEvaluation, any Error>) -> Void) in
                session.evaluateDetailed(expression, frame: frame.id, context: "watch", completion: done)
            }
            switch result {
            case .success(let value): return .object(self.value(value.asVariable, in: session, expands: true))
            case .failure(let error): return ["name": .string(expression), "error": .string(String(error.localizedDescription.suffix(Self.valueChars)))]
            case nil: return ["name": .string(expression), "error": "The debugger did not answer in time"]
            }
        }
        var data: [String: JSONValue] = ["values": .array(values)]
        if let path = path(of: frame) { data["path"] = .string(path); data["line"] = .number(Double(frame.line + 1)) }
        return .object(data)
    }

    /// Ends the program, also one that is still being built. True when there was one.
    @discardableResult func stop() -> Bool {
        let (session, building, wasActive) = condition.withLock { () -> (DebugSession?, [Process], Bool) in
            defer {
                (self.session, preparing, frames) = (nil, [], [])
                phase = .ended(failure: nil)
                id = UUID()
                condition.broadcast()
            }
            if case .ended = phase { return (self.session, preparing, false) }
            return (self.session, preparing, true)
        }
        for process in building where process.isRunning { ProcessTree(root: UInt32(process.processIdentifier)).terminate() }
        session?.stop()
        return wasActive
    }

    private static let nothingRuns = AgentToolError("NOT_DEBUGGING", "No program is being debugged: none was started, or it has ended",
                                                    recovery: "Start one with debug_start")

    private func isCurrent(_ run: UUID) -> Bool { condition.withLock { id == run } }

    private func add(_ process: Process, of run: UUID) {
        let isLate = condition.withLock {
            if id == run { preparing.append(process) }
            return id != run
        }
        if isLate { ProcessTree(root: UInt32(process.processIdentifier)).terminate() }
    }

    private func receive(_ event: DebugEvent, of run: UUID) {
        condition.withLock {
            guard id == run else { return }
            switch event {
            case .stopped(let thread, let reason, _): phase = .stopped(thread: thread, reason: reason)
            case .exited(let code): exitCode = code
            case .failed(let message): phase = .ended(failure: message)
            // A failed launch reports its reason first.
            case .terminated: if case .ended = phase {} else { phase = .ended(failure: nil) }
            case .output(_, let text):
                output += text
                let extra = output.count - Self.maxOutputChars
                if extra > 0 {
                    output.removeFirst(extra)
                    readOutput = max(0, readOutput - extra)
                }
            // An adapter need not tell that the program goes on, so `step` notes it by itself.
            case .continued, .initialized, .process, .launched, .breakpointsVerified: break
            }
            condition.broadcast()
        }
    }

    private func wait(for run: UUID) throws -> JSONValue {
        let end = Date().addingTimeInterval(patience)
        condition.withLock {
            while id == run, phase == .running, condition.wait(until: end) {}
        }
        guard isCurrent(run) else { throw CancellationError() }
        return describe(run)
    }

    /// One answer of the adapter; nil when it takes too long.
    private func answer<Value: Sendable>(_ ask: (@escaping @Sendable (Value) -> Void) -> Void) -> Value? {
        let box = AnswerBox<Value>()
        ask { box.give($0) }
        return box.wait(Self.answerSeconds)
    }

    private final class AnswerBox<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private let given = DispatchSemaphore(value: 0)
        private var value: Value?
        func give(_ new: Value) { lock.withLock { value = new }; given.signal() }
        func wait(_ seconds: Double) -> Value? { _ = given.wait(timeout: .now() + seconds); return lock.withLock { value } }
    }

    // MARK: - What the model reads

    private func describe(_ run: UUID) -> JSONValue {
        let (session, phase, exitCode, text) = condition.withLock { () -> (DebugSession?, Phase, Int?, String) in
            let new = String(output.dropFirst(readOutput))
            readOutput = output.count
            return (self.session, self.phase, self.exitCode, new)
        }
        var data: [String: JSONValue] = [:]
        if !text.isEmpty { data["output"] = .string(text.count > Self.outputChars ? "…" + text.suffix(Self.outputChars) : text) }
        switch phase {
        case .starting, .running:
            data["state"] = "running"
            data["note"] = "It has not reached a breakpoint yet. debug_step with continue waits on, with pause shows where it is now."
        case .ended(let failure):
            data["state"] = "ended"
            if let exitCode { data["exit_code"] = .number(Double(exitCode)) }
            if let failure { data["error"] = .string(String(failure.suffix(Self.outputChars))) }
        case .stopped(let thread, let reason):
            data["state"] = "stopped"
            data["reason"] = .string(reason)
            guard let session else { break }
            if reason == "exception", let thrown = answer({ session.exception(thread: thread, completion: $0) }) ?? nil {
                // debugpy explains in the middle of the message how it stopped; that is nothing about the program.
                let message = thrown.replacingOccurrences(of: #"\s*\(note: full exception trace is shown but execution is paused at: .*?\)(?=:|$)"#, with: "",
                                                          options: .regularExpression)
                data["exception"] = .string(String(message.prefix(Self.valueChars * 4)))
            }
            let stack = Array((answer { session.stackTrace(thread: thread, completion: $0) } ?? []).prefix(Self.maxFrames))
            // The place in the project tells more than the library code it called.
            let top = stack.firstIndex { path(of: $0) != nil } ?? 0
            condition.withLock { if id == run { (frames, shownFrame) = (stack, top) } }
            data["frames"] = .array(stack.enumerated().map { index, frame in
                var item: [String: JSONValue] = ["frame": .number(Double(index)), "function": .string(frame.name), "line": .number(Double(frame.line + 1))]
                if let path = path(of: frame) { item["path"] = .string(path) } else {
                    item["path"] = .string(frame.url.map(WorkspacePaths.display) ?? "")
                    item["outside_project"] = true
                }
                return .object(item)
            })
            guard stack.indices.contains(top) else { break }
            let frame = stack[top]
            data["frame"] = .number(Double(top))
            data["line"] = .number(Double(frame.line + 1))
            if let path = path(of: frame) { data["path"] = .string(path) }
            if let code = code(around: frame) { data["code"] = .string(code) }
            data["locals"] = .array(locals(of: frame, in: session))
        }
        return .object(data)
    }

    /// A file of the project by its path in it; nil for library code.
    private func path(of frame: DebugStackFrame) -> String? {
        guard let url = frame.url, let path = WorkspacePaths.relative(url.standardizedFileURL, to: workspace.root) else { return nil }
        // Packages installed inside the project are not its code.
        let folders = path.split(separator: "/").dropLast()
        return folders.contains { ["node_modules", "site-packages", ".venv", "venv"].contains($0) } ? nil : path
    }

    private func code(around frame: DebugStackFrame) -> String? {
        guard let path = path(of: frame), let url = try? workspace.resolve(path, mustExist: true), let bytes = try? workspace.readBytes(url),
              let lines = try? AgentWorkspace.decode(bytes).lines, lines.indices.contains(frame.line) else { return nil }
        return (max(0, frame.line - 3)...min(lines.count - 1, frame.line + 3)).map { index in
            "\(index == frame.line ? ">" : " ") \(index + 1) | \(lines[index].prefix(200))"
        }.joined(separator: "\n")
    }

    private func locals(of frame: DebugStackFrame, in session: DebugSession) -> [JSONValue] {
        let all = answer { session.variables(frame: frame.id, completion: $0) } ?? []
        let own = all.filter { !Self.isNoise($0) }
        // The first ones show what is in them too: `<Cart object at 0x…>` alone says nothing.
        return own.prefix(Self.maxLocals).enumerated().map { index, variable in .object(value(variable, in: session, expands: index < 12)) }
            + (own.count > Self.maxLocals ? [["name": "…", "value": .string("\(own.count - Self.maxLocals) more")]] : [])
    }

    /// Groups the adapter adds to the real variables, and what pytest puts into a test to explain its assertions.
    static func isNoise(_ variable: DebugVariable) -> Bool {
        variable.name.hasPrefix("@py") || variable.value.isEmpty && variable.name.hasSuffix(" variables")
    }

    /// The text of a value that names only the type or the address of an object.
    static func isOpaque(_ value: String) -> Bool {
        value.isEmpty || value.contains("0x") || value.hasPrefix("{") && value.hasSuffix("}") && !value.contains(where: { ":=,".contains($0) }) && value != "{}"
    }

    private func value(_ variable: DebugVariable, in session: DebugSession, expands: Bool) -> [String: JSONValue] {
        var item: [String: JSONValue] = ["name": .string(variable.name), "value": .string(Self.clipped(variable.value))]
        if let type = variable.type, !type.isEmpty { item["type"] = .string(String(type.prefix(80))) }
        guard expands, variable.reference > 0, Self.isOpaque(variable.value) else { return item }
        let children = (answer { session.children(of: variable.reference, start: nil, count: nil, completion: $0) } ?? []).filter { !Self.isNoise($0) }
        guard !children.isEmpty else { return item }
        item["fields"] = .object(Dictionary(children.prefix(Self.maxChildren).map { ($0.name, .string(Self.clipped($0.value))) }) { first, _ in first })
        return item
    }

    private static func clipped(_ text: String) -> String { text.count > valueChars ? text.prefix(valueChars) + "…" : text }
}

/// One line about a debugger call for the user.
public enum AgentDebugSummary {
    /// Where the debugger stands after a call and the values it gave: the way to the cause can be read in the chat.
    public static func outcome(of name: String, _ data: JSONValue) -> String? {
        let text: String
        switch name {
        case "debug_start", "debug_step":
            switch data["state"]?.stringValue {
            case "stopped":
                let file = (data["path"]?.stringValue as NSString?)?.lastPathComponent
                // debugpy lists what the call just stepped over returned among the local values.
                let returned = data["locals"]?.arrayValue?.first { $0["name"]?.stringValue?.hasPrefix("(return) ") == true }
                    .flatMap { item in item["value"]?.stringValue.map { "\(item["name"]?.stringValue?.dropFirst(9) ?? "") = \($0)" } }
                text = [file.map { "\($0):\(data["line"]?.intValue ?? 0)" }, data["exception"]?.stringValue?.split(whereSeparator: \.isNewline).first.map(String.init), returned]
                    .compactMap { $0 }.joined(separator: " · ")
            case "ended": text = data["exit_code"]?.intValue.map { L("exit code \($0)") } ?? L("ended")
            case "running": text = L("still running")
            default: return nil
            }
        case "debug_evaluate":
            text = (data["values"]?.arrayValue ?? []).compactMap { $0["value"]?.stringValue ?? $0["error"]?.stringValue }.joined(separator: ", ")
        default: return nil
        }
        let line = text.replacingOccurrences(of: "\n", with: " ")
        return line.isEmpty ? nil : line.count > 120 ? line.prefix(120) + "…" : line
    }
}

/// debug_start, debug_step, debug_evaluate and debug_stop.
extension AgentToolbox {
    static let debugRule = "- To find why a test fails or a value is wrong, look instead of guessing: debug_start runs the test under the debugger and, without " +
        "breakpoints, stops at the line that failed, with the values there. When a value is already wrong at that line, call debug_start again with a breakpoint " +
        "where it is made, follow it with debug_step and check expressions with debug_evaluate. Tell the user which values you saw; fix the cause and confirm it with run_tests."

    func debugSpecs(_ spec: (String, String, AgentToolEffect, [(String, JSONValue)], [String]) -> AgentToolSpec) -> [AgentToolSpec] {
        typealias S = AgentSchema
        let breakpoint = S.object([("path", S.string()), ("line", S.integer("1-based; a line with a statement")),
                                   ("condition", S.string("Stop only when this expression of the program's language is true, e.g. i == 3"))], required: ["path", "line"])
        return [
            spec("debug_start", "Run a test or a program under the debugger and wait until it stops at a breakpoint or an exception, or ends. Returns the place, the code around it, " +
                 "the call stack and the local values. Pass test or program. Tests: pytest only. One program at a time.", .process,
                 [("test", S.string("A test name to select by, or one test as path/test_file.py::test_name")),
                  ("program", S.string("A run configuration of the project or the path of a Python or JavaScript file; a wrong name lists what there is")),
                  ("breakpoints", S.array(breakpoint, maxItems: 20, "Without them it stops only where an exception leaves the project's code, such as a failed assertion")),
                  ("exceptions", S.enumeration(DebugExceptions.allCases.map(\.rawValue)))], []),
            spec("debug_step", "Let the stopped program go on: continue to the next breakpoint, over the current line, into the call on it, or out of the function. " +
                 "pause stops a program that runs without end. Returns the new place and values.", .process,
                 [("action", S.enumeration(AgentDebugger.Step.allCases.map(\.rawValue))),
                  ("breakpoints", S.array(breakpoint, maxItems: 20, "New breakpoints; they replace the old ones in the files they name"))], ["action"]),
            spec("debug_evaluate", "Values of expressions where the program is stopped. An expression that calls code runs that code.", .process,
                 [("expressions", S.array(S.string(), maxItems: 10, "In the program's language, e.g. [\"cart.total()\", \"len(items)\"]")),
                  ("frame", S.integer("A frame number from the last result; the one it described when omitted"))], ["expressions"]),
            spec("debug_stop", "End the debugged program, for example before a build that replaces its files.", .process, [], [])
        ]
    }

    func runDebugTool(_ name: String, _ args: AgentArguments) async throws -> AgentToolResult {
        switch name {
        case "debug_start":
            let breakpoints = try breakpoints(args) ?? [:]
            let exceptions = args.optionalString("exceptions").flatMap(DebugExceptions.init) ?? .uncaught
            let prepare = try launch(test: args.optionalString("test"), program: args.optionalString("program"))
            return try await debugging { try $0.start(breakpoints: breakpoints, exceptions: exceptions, prepare: prepare) }
        case "debug_step":
            guard let step = AgentDebugger.Step(rawValue: try args.string("action")) else { throw AgentToolError("INVALID_ARGUMENTS", "Unknown action") }
            let breakpoints = try breakpoints(args)
            return try await debugging { try $0.step(step, breakpoints: breakpoints) }
        case "debug_evaluate":
            let expressions = args.array("expressions").compactMap(\.stringValue).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            guard !expressions.isEmpty else { throw AgentToolError("INVALID_ARGUMENTS", "Provide at least one expression") }
            let frame = args.optionalInt("frame")
            return try await debugging { try $0.evaluate(expressions, frame: frame) }
        default:
            return .success(["stopped": .bool(debugger.stop())])
        }
    }

    /// The wait blocks a thread, not the cooperative pool. Stop ends the program right away.
    private func debugging(_ body: @escaping @Sendable (AgentDebugger) throws -> JSONValue) async throws -> AgentToolResult {
        let debugger = self.debugger
        let value = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<JSONValue, any Error>) in
                Thread { done.resume(with: Result { try body(debugger) }) }.start()
            }
        } onCancel: { debugger.stop() }
        try Task.checkCancellation()
        return .success(value)
    }

    /// The breakpoints by file; nil when the call has none.
    private func breakpoints(_ args: AgentArguments) throws -> [URL: [SourceBreakpoint]]? {
        guard args.values["breakpoints"] != nil else { return nil }
        var result: [URL: [SourceBreakpoint]] = [:]
        for item in args.array("breakpoints") {
            let item = AgentArguments(values: item.objectValue ?? [:])
            let path = try item.string("path"), line = item.int("line", 0)
            let url = try workspace.resolve(path, mustExist: true)
            let count = try AgentWorkspace.decode(try workspace.readBytes(url)).lines.count
            guard (1...max(1, count)).contains(line) else {
                throw AgentToolError("INVALID_ARGUMENTS", "\(path) has no line \(line), it has \(count) lines", recovery: "Take the line number from read_file")
            }
            result[url, default: []].append(SourceBreakpoint(line: line - 1, condition: item.optionalString("condition")))
        }
        return result
    }

    private func launch(test: String?, program: String?) throws -> @Sendable (@escaping (Process) -> Void) throws -> DebugLaunch {
        let test = test?.trimmingCharacters(in: .whitespaces) ?? "", program = program?.trimmingCharacters(in: .whitespaces) ?? ""
        guard test.isEmpty != program.isEmpty else {
            throw AgentToolError("INVALID_ARGUMENTS", "Pass either test or program", recovery: "test for a failing test, program for a run configuration or a script")
        }
        if !test.isEmpty {
            guard let target = testTargets().first(where: DebugPreparation.supports) else {
                throw AgentToolError("NOT_SUPPORTED", "Only pytest tests can be debugged, and this project has none",
                                     recovery: "Debug a program of the project instead (program), or read the code and use run_tests")
            }
            return { _ in try DebugPreparation.prepareTest(test, in: target) }
        }
        let root = workspace.root
        // Its device or emulator is the user's choice.
        let isSwift = FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path)
        let known = RunConfigurations.detect(in: root, swiftExecutables: isSwift ? RunConfigurations.swiftExecutables(in: root) : nil)
            .filter { DebugPreparation.supports($0) && $0.kind != .android }
        if let config = known.first(where: { $0.name.caseInsensitiveCompare(program) == .orderedSame }) {
            return { try DebugPreparation.prepare(config, onStart: $0) }
        }
        if let file = try? workspace.resolve(program, mustExist: true),
           let config = RunConfigurations.detect(in: root, activeFile: file).first(where: { $0.file == file && DebugPreparation.supports($0) }) {
            return { try DebugPreparation.prepare(config, onStart: $0) }
        }
        let names = known.map(\.name).joined(separator: ", ")
        throw AgentToolError("INVALID_ARGUMENTS", "There is no program \(program) to debug",
                             recovery: (names.isEmpty ? "" : "Run configurations: \(names). ") + "A Python or JavaScript file is started by its path")
    }
}
