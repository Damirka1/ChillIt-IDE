import Foundation
import Synchronization

/// Debugs an Android app inside the IDE: answers the Debug Adapter Protocol requests of a
/// `DebugSession` by talking to the app's own debugger port. Java and Kotlin, Compose included,
/// look the same there, so nothing else has to be installed.
final class AndroidDebugAdapter: @unchecked Sendable {
    private struct Breakpoint {
        let item: SourceBreakpoint
        var hits = 0
        /// Places in loaded classes, with the app's ids of the requests.
        var requests: [Int] = []
    }

    private struct File {
        let url: URL
        let package: String
        let text: [Substring]
        var breakpoints: [Breakpoint]
    }

    private enum Reference {
        case frame(JDWPInspector)
        case children(JDWPInspector, JDWPValue, expression: String?)
    }

    /// Code that steps pass over.
    private static let libraries = ["java.", "javax.", "jdk.", "sun.", "kotlin.", "kotlinx.", "android.", "androidx.", "com.android.",
                                    "com.google.android.", "dalvik.", "libcore."]

    private let queue = DispatchQueue(label: "ChillIt Android debugger", qos: .userInitiated)
    private let send: @Sendable (JSONValue) -> Void
    private let sources: AndroidSources
    private let applicationID: String
    /// The app runs a method for the debugger; anything that stops it meanwhile goes on at once.
    private let isEvaluating = Atomic(false)
    private let connectionBox = Mutex<JDWPConnection?>(nil)

    // Everything below belongs to `queue`.
    private var machine: JDWPMachine?
    /// Events that came before `machine` was ready. The first one reports the paused start of the app, which must be resumed.
    private var early: [(event: JDWPReader, resuming: Bool)] = []
    private var files: [String: File] = [:]
    private var packages: Set<String> = []
    private var stepRequest: Int?
    private var exceptionRequest: Int?
    private var stepDepth = 1
    private var stepRetries = 0
    /// Where the step over began.
    private var stepStart: (method: UInt64, line: Int, depth: Int)?
    private var stoppedThread: UInt64?
    private var generation = 0
    private var threadNumbers: [UInt64: Int] = [:]
    private var inspectors: [JDWPInspector] = []
    private var references: [Reference] = []
    private var isOver = false

    init(root: URL, applicationID: String, send: @escaping @Sendable (JSONValue) -> Void) {
        sources = AndroidSources(root: root)
        self.applicationID = applicationID
        self.send = send
    }

    /// Connects to the forwarded port; the app has no breakpoints and waits until `configurationDone`.
    func connect(port: Int) throws {
        // adb accepts the connection even when the app is not listening yet.
        for attempt in 0..<20 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.25) }
            let connection = JDWPConnection(port: port) { [weak self] event in self?.received(event) }
            guard let connection else { continue }
            connectionBox.withLock { $0 = connection }
            try queue.sync {
                let machine = try JDWPMachine(connection)
                try connection.command(1, 8)
                // Stops where the app is about to crash.
                try stopAtExceptions(caught: false, uncaught: true, machine)
                self.machine = machine
                let waiting = early
                early = []
                for item in waiting { happened(item.event, resuming: item.resuming) }
            }
            return
        }
        throw DebugPreparation.Failure(L("Could not connect to the app's debugger port. Close other debuggers, such as Android Studio, and try again."))
    }

    private func stopAtExceptions(caught: Bool, uncaught: Bool, _ machine: JDWPMachine) throws {
        if let request = exceptionRequest { clear(request, kind: 4, machine) }
        exceptionRequest = nil
        guard caught || uncaught else { return }
        var reply = try machine.connection.command(15, 1) {
            $0.u8(4)
            $0.u8(2)
            $0.u32(1)
            $0.u8(8)
            machine.write(type: 0, to: &$0)
            $0.u8(caught ? 1 : 0)
            $0.u8(uncaught ? 1 : 0)
        }
        exceptionRequest = reply.i32()
    }

    func close() { connectionBox.withLock { $0 }?.close() }

    // MARK: - Requests

    func receive(_ message: JSONValue) {
        queue.async { [self] in
            let command = message["command"]?.stringValue ?? "", seq = message["seq"] ?? 0
            var reply: [String: JSONValue] = ["type": "response", "seq": 0, "request_seq": seq, "command": .string(command)]
            do {
                let body = try answer(command, message["arguments"] ?? [:])
                reply["success"] = true
                if let body { reply["body"] = body }
            } catch {
                reply["success"] = false
                reply["message"] = .string(error.localizedDescription)
            }
            send(.object(reply))
            switch command {
            case "initialize": event("initialized")
            case "continue": event("continued", ["threadId": message["arguments"]?["threadId"] ?? 1])
            default: break
            }
        }
    }

    private func event(_ name: String, _ body: JSONValue = [:]) {
        send(["type": "event", "seq": 0, "event": .string(name), "body": body])
    }

    private func answer(_ command: String, _ arguments: JSONValue) throws -> JSONValue? {
        guard let machine else { throw DebugPreparation.Failure(L("The app is not connected.")) }
        switch command {
        case "initialize":
            return ["supportsConfigurationDoneRequest": true, "supportsConditionalBreakpoints": true, "supportsHitConditionalBreakpoints": true,
                    "exceptionBreakpointFilters": [["filter": "caught", "label": "Caught"], ["filter": "uncaught", "label": "Uncaught", "default": true]],
                    "supportsLogPoints": true, "supportsSetVariable": true, "supportsEvaluateForHovers": true]
        case "attach", "launch": return nil
        case "setExceptionBreakpoints":
            let filters = arguments["filters"]?.arrayValue?.compactMap(\.stringValue) ?? []
            try stopAtExceptions(caught: filters.contains("caught"), uncaught: filters.contains("uncaught"), machine)
            return nil
        case "setBreakpoints": return try setBreakpoints(arguments, machine)
        case "configurationDone":
            try machine.connection.command(1, 9)
            return nil
        case "threads":
            return ["threads": .array(try machine.threads().map { ["id": .number(Double(number($0.id))), "name": .string($0.name)] })]
        case "stackTrace": return try stackTrace(arguments, machine)
        case "scopes":
            let inspector = try inspector(arguments["frameId"])
            references.append(.frame(inspector))
            return ["scopes": [["name": "Local", "variablesReference": .number(Double(references.count)), "expensive": false]]]
        case "variables": return ["variables": .array(try items(arguments["variablesReference"]).map { json($0.0, $0.1) })]
        case "setVariable":
            let name = arguments["name"]?.stringValue
            guard let (item, inspector) = try items(arguments["variablesReference"]).first(where: { $0.0.name == name }) else {
                throw DebugPreparation.Failure(L("The variable was not found."))
            }
            let value = try evaluating { try inspector.assign(arguments["value"]?.stringValue ?? "", to: item) }
            return ["value": .string(evaluating { inspector.describe(value) })]
        case "evaluate":
            let inspector = try inspector(arguments["frameId"]), expression = arguments["expression"]?.stringValue ?? ""
            let value = try evaluating { try inspector.evaluate(expression) }
            let isPath = expression.wholeMatch(of: /[\w$.\[\]]+/) != nil
            var body = json(JDWPInspector.Item(name: expression, value: value, expression: isPath ? expression : nil), inspector)
            if case .object(var fields) = body {
                fields["result"] = fields["value"]
                body = .object(fields)
            }
            return body
        case "continue":
            try go(machine)
            return ["allThreadsContinued": true]
        case "next", "stepIn", "stepOut":
            guard let thread = stoppedThread else { throw DebugPreparation.Failure(L("The app is not paused.")) }
            stepDepth = command == "next" ? 1 : command == "stepIn" ? 0 : 2
            stepRetries = 0
            stepStart = command == "next" ? place(of: thread, machine) : nil
            try step(thread, machine)
            return nil
        case "pause":
            guard stoppedThread == nil else { return nil }
            try machine.connection.command(1, 8)
            let main = try machine.threads().first { $0.name == "main" }
            stop(main?.id ?? 0, reason: "pause", nil)
            return nil
        case "disconnect":
            isOver = true
            machine.connection.close()
            return nil
        default: throw DebugPreparation.Failure(L("“\(command)” is not supported for Android apps."))
        }
    }

    /// Runs `work`, during which breakpoints of the app's own code are passed over.
    private func evaluating<T>(_ work: () throws -> T) rethrows -> T {
        isEvaluating.store(true, ordering: .sequentiallyConsistent)
        defer { isEvaluating.store(false, ordering: .sequentiallyConsistent) }
        return try work()
    }

    // MARK: - Breakpoints

    private func setBreakpoints(_ arguments: JSONValue, _ machine: JDWPMachine) throws -> JSONValue {
        guard let path = arguments["source"]?["path"]?.stringValue else { return [:] }
        let url = URL(fileURLWithPath: path), key = path.lowercased()
        for request in files[key]?.breakpoints.flatMap(\.requests) ?? [] { clear(request, kind: 2, machine) }
        files[key] = nil
        let items = (arguments["breakpoints"]?.arrayValue ?? []).compactMap { item -> SourceBreakpoint? in
            guard let line = item["line"]?.intValue else { return nil }
            return SourceBreakpoint(line: line - 1, condition: item["condition"]?.stringValue, hitCondition: item["hitCondition"]?.stringValue,
                                    logMessage: item["logMessage"]?.stringValue)
        }
        guard !items.isEmpty, ["java", "kt"].contains(url.pathExtension.lowercased()),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return ["breakpoints": []] }
        let package = AndroidSources.package(in: text)
        files[key] = File(url: url, package: package, text: text.split(separator: "\n", omittingEmptySubsequences: false),
                          breakpoints: items.map { Breakpoint(item: $0) })
        if packages.insert(package).inserted {
            // Classes load when they are first used; each is checked as it appears.
            try machine.connection.command(15, 1) {
                $0.u8(8)
                $0.u8(1)
                $0.u32(1)
                $0.u8(5)
                $0.string(package.isEmpty ? "*" : package + ".*")
            }
        }
        let prefix = "L" + package.replacingOccurrences(of: ".", with: "/") + (package.isEmpty ? "" : "/")
        let loaded = try machine.loadedClasses { $0.hasPrefix(prefix) && !$0.dropFirst(prefix.count).contains("/") }
        for type in loaded { bind(type, only: key, machine) }
        return ["breakpoints": .array(items.map { ["verified": true, "line": .number(Double($0.line + 1))] })]
    }

    /// Puts the breakpoints of its source file into a loaded class.
    private func bind(_ type: JDWPMachine.Class, only wanted: String? = nil, _ machine: JDWPMachine) {
        for (key, file) in files where (wanted == nil || key == wanted) && file.package == type.package {
            guard machine.sourceFile(of: type) == file.url.lastPathComponent, let methods = try? machine.methods(of: type) else { continue }
            let code = methods.map { ($0, machine.lines(of: $0, in: type)) }
            for (index, breakpoint) in file.breakpoints.enumerated() {
                let line = Self.executableLine(breakpoint.item.line + 1, text: file.text, methods: code.map { $0.1.map(\.line) })
                for (method, lines) in code {
                    guard let place = lines.filter({ $0.line == line }).map(\.index).min() else { continue }
                    let location = JDWPMachine.Location(typeTag: type.tag, type: type.id, method: method.id, index: place)
                    var reply = try? machine.connection.command(15, 1) {
                        $0.u8(2)
                        $0.u8(2)
                        $0.u32(1)
                        $0.u8(7)
                        machine.write(location, to: &$0)
                    }
                    if let request = reply?.i32() { files[key]?.breakpoints[index].requests.append(request) }
                }
            }
        }
    }

    /// The line to stop at for a breakpoint on one-based `line`: a blank line, a comment or a lone
    /// brace has no code, so the next line of the same method that has some is used.
    static func executableLine(_ line: Int, text: [Substring], methods: [[Int]]) -> Int? {
        if methods.contains(where: { $0.contains(line) }) { return line }
        guard text.indices.contains(line - 1) else { return nil }
        let code = text[line - 1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.isEmpty || ["//", "/*", "*", "}", ")", "{"].contains(where: code.hasPrefix) else { return nil }
        // Kotlin numbers the lines of inlined functions past the end of the file.
        return methods.compactMap { lines in
            let own = lines.filter { $0 > 0 && $0 <= text.count }
            guard let first = own.min(), first < line else { return nil }
            return own.filter { $0 > line }.min()
        }.min()
    }

    private func clear(_ request: Int, kind: UInt8, _ machine: JDWPMachine) {
        _ = try? machine.connection.command(15, 2) {
            $0.u8(kind)
            $0.u32(request)
        }
    }

    // MARK: - Events

    private enum Happening {
        case breakpoint(Int, UInt64)
        case step(UInt64)
        case exception(UInt64, JDWPValue, isCaught: Bool)
        case prepared(UInt64, tag: UInt8, id: UInt64, signature: String)
        case ended
    }

    /// Called on the connection's thread.
    private func received(_ event: JDWPReader?) {
        let evaluating = isEvaluating.load(ordering: .sequentiallyConsistent)
        if evaluating, let event, let connection = connectionBox.withLock({ $0 }) {
            // The queue waits for the method that caused this, so let the app go on from here.
            var reader = event
            let policy = reader.u8()
            if policy == 2 {
                DispatchQueue.global(qos: .userInitiated).async { _ = try? connection.command(1, 9) }
                return
            }
            queue.async { [self] in happened(event, resuming: false) }
            if policy == 1 {
                _ = reader.i32()
                _ = reader.u8()
                _ = reader.i32()
                let thread = Array(reader.bytes.dropFirst(reader.position).prefix(8))
                DispatchQueue.global(qos: .userInitiated).async {
                    _ = try? connection.command(11, 3) { writer in thread.forEach { writer.u8($0) } }
                }
            }
            return
        }
        queue.async { [self] in
            if let event { happened(event, resuming: true) } else { ended() }
        }
    }

    private func ended() {
        guard !isOver else { return }
        isOver = true
        event("terminated")
    }

    private func happened(_ packet: JDWPReader, resuming: Bool) {
        guard !isOver else { return }
        guard let machine else {
            early.append((packet, resuming))
            return
        }
        var reader = packet
        let policy = reader.u8()
        var happenings: [Happening] = []
        for _ in 0..<reader.count() {
            let kind = reader.u8(), request = reader.i32()
            switch kind {
            case 1, 2:
                let thread = machine.object(&reader)
                _ = machine.location(&reader)
                happenings.append(kind == 1 ? .step(thread) : .breakpoint(request, thread))
            case 4:
                let thread = machine.object(&reader)
                _ = machine.location(&reader)
                let value = machine.value(&reader)
                happenings.append(.exception(thread, value, isCaught: machine.location(&reader).type != 0))
            case 8:
                let thread = machine.object(&reader), tag = reader.u8(), id = machine.type(&reader)
                happenings.append(.prepared(thread, tag: tag, id: id, signature: reader.string()))
                _ = reader.i32()
            case 6, 7, 90: _ = machine.object(&reader)
            case 99: happenings.append(.ended)
            default: return
            }
        }
        var stops: (thread: UInt64, reason: String, text: String?)?
        var waiting: UInt64?
        for happening in happenings {
            switch happening {
            case .ended: return ended()
            case .prepared(let thread, let tag, let id, let signature):
                bind(machine.register(tag: tag, id: id, signature: signature), machine)
                waiting = thread
            case .exception(let thread, let exception, let isCaught):
                // The system throws and catches all the time; only the app's own code is of interest then.
                if !isCaught || isOwnCode(thread, machine) {
                    stops = (thread, "exception", (isCaught ? "Caught " : "Uncaught ") + describe(exception, thread, machine))
                }
            case .breakpoint(let request, let thread):
                if stops == nil, shouldStop(request, thread, machine) { stops = (thread, "breakpoint", nil) }
            case .step(let thread):
                if stops == nil {
                    if (isOwnCode(thread, machine) && !isStillOnLine(thread, machine)) || stepRetries >= 50 { stops = (thread, "step", nil) } else {
                        stepRetries += 1
                        _ = try? step(thread, machine)
                        return
                    }
                }
            }
        }
        if let stops { return stop(stops.thread, reason: stops.reason, stops.text) }
        guard resuming else { return }
        if policy == 2 {
            _ = try? machine.connection.command(1, 9)
        } else if policy == 1, let waiting {
            _ = try? machine.connection.command(11, 3) { machine.write(object: waiting, to: &$0) }
        }
    }

    private func top(_ thread: UInt64, _ machine: JDWPMachine) -> JDWPInspector? {
        guard let frame = try? machine.frames(of: thread, limit: 1).first else { return nil }
        return JDWPInspector(machine: machine, thread: thread, depth: 0, frame: frame.id, location: frame.location)
    }

    private func describe(_ exception: JDWPValue, _ thread: UInt64, _ machine: JDWPMachine) -> String {
        let type = (try? machine.type(of: exception.bits).name) ?? "Exception"
        guard let inspector = top(thread, machine),
              let text = try? evaluating({ try inspector.message(of: exception) }) else { return type }
        return "\(type): \(text)"
    }

    private func shouldStop(_ request: Int, _ thread: UInt64, _ machine: JDWPMachine) -> Bool {
        for (key, file) in files {
            guard let index = file.breakpoints.firstIndex(where: { $0.requests.contains(request) }) else { continue }
            let item = file.breakpoints[index].item
            func report(_ text: String) { event("output", ["category": "console", "output": .string(text + "\n")]) }
            if let condition = item.condition, let inspector = top(thread, machine) {
                do {
                    guard try evaluating({ try inspector.isTrue(condition) }) else { return false }
                } catch {
                    report(L("\(file.url.lastPathComponent):\(item.line + 1): the condition “\(condition)” could not be checked. \(error.localizedDescription)"))
                }
            }
            files[key]?.breakpoints[index].hits += 1
            let hits = file.breakpoints[index].hits + 1
            if let wanted = item.hitCondition, !Self.isHit(hits, wanted) { return false }
            guard let message = item.logMessage else { return true }
            guard let inspector = top(thread, machine) else { return false }
            report(evaluating {
                message.replacing(/\{([^{}]+)\}/) { match in
                    do {
                        let value = try inspector.evaluate(String(match.1))
                        return value.tag == UInt8(ascii: "s") && !value.isNull ? try machine.string(value.bits) : inspector.describe(value)
                    } catch { return "{\(error.localizedDescription)}" }
                }
            })
            return false
        }
        // Removed while the event was on its way.
        return false
    }

    /// `3`, `== 3`, `>= 10`, `> 2` or `% 5`.
    static func isHit(_ hits: Int, _ condition: String) -> Bool {
        guard let match = condition.wholeMatch(of: /\s*(==|=|>=|>|<=|<|%)?\s*(\d+)\s*/), let number = Int(match.2) else { return true }
        return switch match.1 {
        case ">=": hits >= number
        case ">": hits > number
        case "<=": hits <= number
        case "<": hits < number
        case "%": number > 0 && hits % number == 0
        default: hits == number
        }
    }

    // MARK: - Stopping and going on

    private func number(_ thread: UInt64) -> Int {
        if let known = threadNumbers[thread] { return known }
        threadNumbers[thread] = threadNumbers.count + 1
        return threadNumbers.count
    }

    private func stop(_ thread: UInt64, reason: String, _ text: String?) {
        if let step = stepRequest, let machine { clear(step, kind: 1, machine) }
        stepRequest = nil
        generation += 1
        stoppedThread = thread
        inspectors = []
        references = []
        var body: [String: JSONValue] = ["reason": .string(reason), "threadId": .number(Double(number(thread))), "allThreadsStopped": true]
        if let text { body["description"] = .string(text) }
        event("stopped", .object(body))
        if reason == "exception", let text { event("output", ["category": "stderr", "output": .string(text + "\n")]) }
    }

    private func go(_ machine: JDWPMachine) throws {
        guard stoppedThread != nil else { return }
        stoppedThread = nil
        generation += 1
        inspectors = []
        references = []
        try machine.connection.command(1, 9)
    }

    private func step(_ thread: UInt64, _ machine: JDWPMachine) throws {
        if let old = stepRequest { clear(old, kind: 1, machine) }
        let excluded = Self.libraries.filter { !(applicationID + ".").hasPrefix($0) }
        var reply = try machine.connection.command(15, 1) {
            $0.u8(1)
            $0.u8(2)
            $0.u32(excluded.count + 1)
            for library in excluded {
                $0.u8(6)
                $0.string(library + "*")
            }
            $0.u8(10)
            machine.write(object: thread, to: &$0)
            $0.u32(1)
            $0.u32(stepDepth)
        }
        stepRequest = reply.i32()
        stoppedThread = thread
        try go(machine)
        // The code stepped into may run for long, or never return to the app's own.
        let current = generation
        queue.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, generation == current, !isOver else { return }
            event("continued", ["threadId": .number(Double(number(thread)))])
        }
    }

    /// False for code without a source in the project, such as what the compilers add.
    private func isOwnCode(_ thread: UInt64, _ machine: JDWPMachine) -> Bool {
        guard let frame = try? machine.frames(of: thread, limit: 1).first, let place = try? machine.describe(frame.location) else { return true }
        return source(of: place, machine) != nil
    }

    private func place(of thread: UInt64, _ machine: JDWPMachine) -> (method: UInt64, line: Int, depth: Int)? {
        guard let frames = try? machine.frames(of: thread, limit: 1000), let top = frames.first,
              let line = try? machine.describe(top.location).line else { return nil }
        return (top.location.method, line, frames.count)
    }

    /// Kotlin's inlined functions and default arguments leave a line and come back to it.
    private func isStillOnLine(_ thread: UInt64, _ machine: JDWPMachine) -> Bool {
        guard let start = stepStart, let now = place(of: thread, machine) else { return false }
        return now == start
    }

    private func source(of place: (type: JDWPMachine.Class, method: JDWPMachine.Method?, line: Int?), _ machine: JDWPMachine) -> (url: URL, line: Int)? {
        guard let line = place.line, line > 0, let name = machine.sourceFile(of: place.type),
              let found = sources.find(name, package: place.type.package), line <= found.lines else { return nil }
        return (found.url, line)
    }

    // MARK: - Looking inside

    private func stackTrace(_ arguments: JSONValue, _ machine: JDWPMachine) throws -> JSONValue {
        guard let thread = stoppedThread, thread != 0 else { throw DebugPreparation.Failure(L("The app is not paused.")) }
        let frames = try machine.frames(of: thread, limit: arguments["levels"]?.intValue ?? 50)
        inspectors = frames.enumerated().map { JDWPInspector(machine: machine, thread: thread, depth: $0, frame: $1.id, location: $1.location) }
        return ["stackFrames": .array(try frames.enumerated().map { index, frame in
            let place = try machine.describe(frame.location)
            var body: [String: JSONValue] = ["id": .number(Double(index + 1)), "column": 1, "line": .number(Double(place.line ?? 0)),
                "name": .string(JDWPInspector.short(place.type.name) + "." + (place.method?.name ?? "?"))]
            if let source = source(of: place, machine) {
                body["source"] = ["name": .string(source.url.lastPathComponent), "path": .string(WorkspacePaths.display(source.url))]
            }
            return .object(body)
        })]
    }

    private func inspector(_ frame: JSONValue?) throws -> JDWPInspector {
        guard let thread = stoppedThread, let machine else { throw DebugPreparation.Failure(L("The app is not paused.")) }
        if let index = frame?.intValue {
            guard inspectors.indices.contains(index - 1) else { throw DebugPreparation.Failure(L("The frame is gone.")) }
            return inspectors[index - 1]
        }
        guard let inspector = top(thread, machine) else { throw DebugPreparation.Failure(L("The thread runs no code.")) }
        return inspector
    }

    private func items(_ reference: JSONValue?) throws -> [(JDWPInspector.Item, JDWPInspector)] {
        guard let index = reference?.intValue, references.indices.contains(index - 1) else { throw DebugPreparation.Failure(L("The value is gone.")) }
        return try evaluating {
            switch references[index - 1] {
            case .frame(let inspector): try inspector.locals().map { ($0, inspector) }
            case .children(let inspector, let value, let expression): try inspector.children(of: value, expression: expression).map { ($0, inspector) }
            }
        }
    }

    private func json(_ item: JDWPInspector.Item, _ inspector: JDWPInspector) -> JSONValue {
        evaluating {
            var reference = 0
            if inspector.hasChildren(item.value) {
                references.append(.children(inspector, item.value, expression: item.expression))
                reference = references.count
            }
            var body: [String: JSONValue] = ["name": .string(item.name), "value": .string(inspector.describe(item.value)),
                                             "variablesReference": .number(Double(reference))]
            if let type = inspector.typeName(item.value) { body["type"] = .string(type) }
            if let expression = item.expression { body["evaluateName"] = .string(expression) }
            return .object(body)
        }
    }
}

extension JDWPInspector {
    func message(of exception: JDWPValue) throws -> String {
        for type in try machine.hierarchy(of: machine.type(of: exception.bits)) {
            guard let field = try machine.fields(of: type).first(where: { $0.name == "detailMessage" }) else { continue }
            let value = try machine.field(field, of: exception.bits)
            return value.isNull ? "no message" : try machine.string(value.bits)
        }
        return "no message"
    }
}

/// The Java and Kotlin files of a project, found by name and package. Kotlin does not require
/// folders to follow packages.
final class AndroidSources {
    private let root: URL
    private lazy var files: [String: [URL]] = {
        var found: [String: [URL]] = [:]
        let list = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        while let url = list?.nextObject() as? URL {
            if ["java", "kt"].contains(url.pathExtension) {
                found[url.lastPathComponent, default: []].append(url)
            } else if ["build", "node_modules"].contains(url.lastPathComponent), (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                list?.skipDescendants()
            }
        }
        return found
    }()
    private var known: [String: (url: URL, lines: Int)?] = [:]

    init(root: URL) { self.root = root }

    func find(_ name: String, package: String) -> (url: URL, lines: Int)? {
        let key = package + "/" + name
        if let found = known[key] { return found }
        let found = files[name]?.lazy.compactMap { url -> (URL, Int)? in
            guard let text = try? String(contentsOf: url, encoding: .utf8), Self.package(in: text) == package else { return nil }
            return (url, text.split(separator: "\n", omittingEmptySubsequences: false).count)
        }.first
        known[key] = .some(found)
        return found
    }

    static func package(in text: String) -> String {
        text.firstMatch(of: /(?m)^\s*package\s+([\w.`]+)/).map { $0.1.replacingOccurrences(of: "`", with: "") } ?? ""
    }
}
