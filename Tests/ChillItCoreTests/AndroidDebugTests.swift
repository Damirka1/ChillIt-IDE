import Foundation
import Synchronization
import Testing
@testable import ChillItCore

@Suite(.serialized)
struct AndroidDebugTests {
    @Test func parsesExpressions() throws {
        func parse(_ text: String) throws -> JDWPExpression { try JDWPExpression(text) }
        #expect(try parse("a.b[1].c(x, \"y\")") == .call(.index(.member(.name("a"), "b", safe: false), .integer(1)), "c", [.name("x"), .text("y")], safe: false))
        #expect(try parse("1 + 2 * 3 == 7 && !done") == .binary("&&", .binary("==", .binary("+", .integer(1), .binary("*", .integer(2), .integer(3))), .integer(7)), .not(.name("done"))))
        #expect(try parse("user?.name!!.length") == .member(.member(.name("user"), "name", safe: true), "length", safe: false))
        #expect(try parse("-0x1F") == .negative(.integer(31)))
        #expect(try parse("1_000L") == .integer(1000))
        #expect(try parse("2.5f") == .double(2.5))
        #expect(try parse("'a'") == .text("a"))
        #expect(try parse("\"a\\n\\\"\"") == .text("a\n\""))
        #expect(try parse("a === b") == .binary("==", .name("a"), .name("b")))
        for broken in ["", "a.", "a[1", "(a", "a b", "\"a", "f(1,", "a = 2", "{ it }", "'"] {
            #expect(throws: (any Error).self, "\(broken)") { try JDWPExpression(broken) }
        }
    }

    @Test func readsSignatures() {
        #expect(JDWPMachine.parameters(of: "(I[[Ljava/lang/String;JLa/B;)V") == ["I", "[[Ljava/lang/String;", "J", "La/B;"])
        #expect(JDWPMachine.parameters(of: "()V") == [])
        #expect(JDWPMachine.typeName("[[Ljava/lang/String;") == "java.lang.String[][]")
        #expect(JDWPMachine.typeName("I") == "int")
        #expect(AndroidSources.package(in: "// x\npackage a.`in`.b;\n") == "a.in.b")
        #expect(AndroidSources.package(in: "class A") == "")
    }

    @Test func choosesLinesAndHits() {
        let text = "fun a() {\n\n  // note\n  b()\n}\nval c = 1\n".split(separator: "\n", omittingEmptySubsequences: false)
        let methods = [[1, 4, 5, 900], [6]]
        #expect(AndroidDebugAdapter.executableLine(4, text: text, methods: methods) == 4)
        #expect(AndroidDebugAdapter.executableLine(2, text: text, methods: methods) == 4)
        #expect(AndroidDebugAdapter.executableLine(3, text: text, methods: methods) == 4)
        #expect(AndroidDebugAdapter.executableLine(40, text: text, methods: methods) == nil)
        // A line with code of its own belongs to a class that is not loaded yet.
        #expect(AndroidDebugAdapter.executableLine(4, text: text, methods: [[1, 5]]) == nil)
        #expect((1...6).filter { AndroidDebugAdapter.isHit($0, "3") } == [3])
        #expect((1...6).filter { AndroidDebugAdapter.isHit($0, ">= 5") } == [5, 6])
        #expect((1...6).filter { AndroidDebugAdapter.isHit($0, "% 2") } == [2, 4, 6])
    }

    /// Collects what a session says and waits for parts of it.
    private final class Recorder: Sendable {
        let state = Mutex<(output: String, stops: [(thread: Int, reason: String)], ended: String?)>(("", [], nil))
        func record(_ event: DebugEvent) {
            state.withLock {
                switch event {
                case .output(_, let text): $0.output += text
                case .stopped(let thread, let reason, let description): $0.stops.append((thread, description ?? reason))
                case .terminated: $0.ended = "ended"
                case .failed(let message): $0.ended = message
                default: break
                }
            }
        }
        func wait(_ seconds: Double = 60, _ done: (borrowing (output: String, stops: [(thread: Int, reason: String)], ended: String?)) -> Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                if state.withLock({ done($0) }) { return true }
                Thread.sleep(forTimeInterval: 0.05)
            }
            return false
        }
        var stopCount: Int { state.withLock { $0.stops.count } }
    }

    private static func ask<T: Sendable>(_ ask: (@escaping @Sendable (T) -> Void) -> Void) -> T? {
        let done = DispatchSemaphore(value: 0), box = Mutex<T?>(nil)
        ask { value in box.withLock { $0 = value }; done.signal() }
        _ = done.wait(timeout: .now() + 20)
        return box.withLock { $0 }
    }

    private static func evaluate(_ session: DebugSession, _ text: String) -> String {
        let result: Result<DebugEvaluation, any Error>? = ask { session.evaluateDetailed(text, frame: 1, context: "repl", completion: $0) }
        return switch result {
        case .success(let value): value.result
        case .failure(let error): "error: \(error.localizedDescription)"
        case nil: "no answer"
        }
    }

    /// Talks to an ordinary Java machine, whose debugger port is the same as Android's.
    private static let java: String? = {
        let studio = "/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin/java"
        if FileManager.default.isExecutableFile(atPath: studio) { return studio }
        return ProcessInfo.processInfo.environment["JAVA_HOME"].map { $0 + "/bin/java" }.flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil }
    }()

    @Test(.enabled(if: java != nil), .timeLimit(.minutes(2))) func inspectsARunningProgram() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chillit-jdwp-\(UUID())")
        let source = folder.appendingPathComponent("src/Main.java")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try """
        package demo.app;
        import java.util.*;
        public class Main {
            enum Kind { FIRST, SECOND }
            static int total = 7;
            String name = "outer";
            private final Map<String, Integer> ages = new LinkedHashMap<>();
            int[] numbers = { 1, 2, 3 };
            Kind kind = Kind.SECOND;
            public String getTitle() { return "T" + name; }
            int twice(int x) {
                return x * 2;
            }
            void run() {
                ages.put("ann", 30);
                List<String> words = new ArrayList<>(List.of("a", "b"));
                for (int i = 0; i < 5; i++) {
                    long big = 10_000_000_000L + i;
                    total += twice(i);
                    System.out.println("i=" + i + " " + name);
                }
                throw new IllegalStateException("boom");
            }
            public static void main(String[] args) { new Main().run(); }
        }
        """.write(to: source, atomically: true, encoding: .utf8)
        let java = try #require(Self.java)
        let compiled = try ProcessRunner.run(java + "c", ["-g", "-d", folder.path, source.path])
        #expect(compiled.succeeded, "\(compiled.stderrText)")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: java)
        process.arguments = ["-agentlib:jdwp=transport=dt_socket,server=y,suspend=y,address=127.0.0.1:0", "-cp", folder.path, "demo.app.Main"]
        let pipes = try FileIOGate.launch(process, input: false, captureError: false)
        defer { if process.isRunning { process.terminate() } }
        let first = String(decoding: pipes.output.fileHandleForReading.availableData, as: UTF8.self)
        let port = try #require(Int(first.split(separator: ":").last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""))

        let inbox = Mutex<[JSONValue]>([])
        let adapter = AndroidDebugAdapter(root: folder, applicationID: "demo.app") { message in inbox.withLock { $0.append(message) } }
        var next = 0
        func find(_ matches: (JSONValue) -> Bool) -> JSONValue? {
            let end = Date().addingTimeInterval(20)
            while Date() < end {
                let found = inbox.withLock { box -> JSONValue? in box.firstIndex(where: matches).map { box.remove(at: $0) } }
                if let found { return found }
                Thread.sleep(forTimeInterval: 0.01)
            }
            return nil
        }
        func ask(_ command: String, _ arguments: JSONValue = [:]) -> JSONValue? {
            next += 1
            let seq = next
            adapter.receive(["seq": .number(Double(seq)), "type": "request", "command": .string(command), "arguments": arguments])
            return find { $0["request_seq"]?.intValue == seq }
        }
        func stopped() -> String? { find { $0["event"]?.stringValue == "stopped" }?["body"]?["reason"]?.stringValue }
        func value(_ text: String) -> String {
            let reply = ask("evaluate", ["expression": .string(text), "frameId": 1])
            return reply?["body"]?["result"]?.stringValue ?? reply?["message"]?.stringValue ?? "none"
        }
        func lineOfTop() -> Int? { ask("stackTrace", ["threadId": 1])?["body"]?["stackFrames"]?[0]?["line"]?.intValue }

        try adapter.connect(port: port)
        _ = ask("initialize")
        let path = JSONValue.string(source.path)
        _ = ask("setBreakpoints", ["source": ["path": path], "breakpoints": [["line": 19, "condition": "i == 2 && name.equals(\"outer\")"],
                                                                                ["line": 20, "logMessage": "saw {i} of {words.size()}"]]])
        _ = ask("configurationDone")
        #expect(stopped() == "breakpoint")
        #expect(lineOfTop() == 19)
        #expect(value("i") == "2")
        #expect(value("big + 1") == "10000000003")
        #expect(value("name + i") == "\"outer2\"")
        #expect(value("title") == "\"Touter\"")
        #expect(value("this.numbers[i]") == "3")
        #expect(value("numbers[9]").contains("out of"))
        #expect(value("words.get(1)") == "\"b\"")
        #expect(value("words[0] == \"a\"") == "true")
        #expect(value("ages.get(\"ann\") > 29") == "true")
        #expect(value("kind") == "SECOND")
        #expect(value("twice(21)") == "42")
        #expect(value("total / 0").contains("zero"))
        #expect(value("missing").contains("missing"))
        #expect(value("words") == "ArrayList size = 2")

        let frame = ask("scopes", ["frameId": 1])?["body"]?["scopes"]?[0]?["variablesReference"]
        let locals = ask("variables", ["variablesReference": frame ?? 0])?["body"]?["variables"]?.arrayValue ?? []
        #expect(locals.compactMap { $0["name"]?.stringValue } == ["this", "words", "i", "big"])
        let fields = ask("variables", ["variablesReference": locals.first?["variablesReference"] ?? 0])?["body"]?["variables"]?.arrayValue ?? []
        let ages = fields.first { $0["name"]?.stringValue == "ages" }
        let entry = ask("variables", ["variablesReference": ages?["variablesReference"] ?? 0])?["body"]?["variables"]?[0]
        #expect(entry?["name"]?.stringValue == "\"ann\"" && entry?["value"]?.stringValue == "30")
        #expect(ask("setVariable", ["variablesReference": locals.first?["variablesReference"] ?? 0, "name": "name", "value": "\"changed\""])?["success"] == true)
        #expect(value("name") == "\"changed\"")
        #expect(ask("setVariable", ["variablesReference": locals.first?["variablesReference"] ?? 0, "name": "name", "value": "12"])?["success"] == false)

        // Into our own method, out of it, then over the next line.
        _ = ask("stepIn")
        #expect(stopped() == "step" && lineOfTop() == 12)
        _ = ask("stepOut")
        #expect(stopped() == "step" && lineOfTop() == 19)
        _ = ask("next")
        #expect(stopped() == "step" && lineOfTop() == 20)
        // Goes on to the crash.
        _ = ask("setBreakpoints", ["source": ["path": path], "breakpoints": []])
        _ = ask("continue")
        #expect(stopped() == "exception")
        let crash = find { $0["event"]?.stringValue == "output" && $0["body"]?["output"]?.stringValue?.contains("boom") == true }
        #expect(crash != nil)
        let logged = inbox.withLock { $0.compactMap { $0["body"]?["output"]?.stringValue }.filter { $0.hasPrefix("saw") } }
        #expect(logged == ["saw 0 of 2\n", "saw 1 of 2\n"])
        _ = ask("continue")
        let over = find { $0["event"]?.stringValue == "terminated" }
        #expect(over != nil)
    }

    private static let environment = ProcessInfo.processInfo.environment

    /// Debugs the project at CHILLIT_ANDROID_DEBUG, stopping at the line with CHILLIT_ANDROID_STOP.
    @Test(.enabled(if: environment["CHILLIT_ANDROID_DEBUG"] != nil), .timeLimit(.minutes(5))) func debugsAnApp() throws {
        let root = URL(fileURLWithPath: try #require(Self.environment["CHILLIT_ANDROID_DEBUG"]))
        let wanted = try #require(Self.environment["CHILLIT_ANDROID_STOP"])
        let module = try #require(AndroidModule.find(buildScripts: [root.appendingPathComponent("app/build.gradle.kts")], workspace: root).first)
        let files = FileManager.default.enumerator(at: root.appendingPathComponent("app/src"), includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        let source = try #require(files.first { $0.lastPathComponent.hasPrefix("MainActivity") })
        let lines = try String(contentsOf: source, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
        let line = try #require(lines.firstIndex { $0.contains(wanted) })
        let session = DebugSession(launch: DebugLaunch(android: module.runConfiguration(named: "app"), deviceID: Self.environment["CHILLIT_ANDROID_DEVICE"], hidesEmulator: true))
        let recorder = Recorder()
        session.onEvent = { recorder.record($0) }
        session.setBreakpoints(source, [SourceBreakpoint(line: line)], send: false)
        defer { session.stop() }
        try session.start()
        let stopped = recorder.wait { !$0.stops.isEmpty || $0.ended != nil }
        print(recorder.state.withLock { $0.output })
        try #require(stopped && recorder.stopCount == 1)
        let thread = recorder.state.withLock { $0.stops[0].thread }
        let frames = Self.ask { session.stackTrace(thread: thread, completion: $0) } ?? []
        #expect(frames.first?.line == line && frames.first?.url?.lastPathComponent == source.lastPathComponent)
        print(frames.prefix(4).map { "\($0.name):\($0.line + 1) \($0.url?.lastPathComponent ?? "-")" })
        let variables = Self.ask { session.variables(frame: 1, completion: $0) } ?? []
        print(variables.map { "\($0.name) = \($0.value) (\($0.type ?? ""))" })
        for text in (Self.environment["CHILLIT_ANDROID_EVAL"] ?? "").split(separator: ";") {
            print("\(text) → \(Self.evaluate(session, String(text)))")
        }
        for _ in 0..<2 {
            let count = recorder.stopCount
            session.stepOver(thread: thread)
            let moved = recorder.wait(10) { $0.stops.count > count }
            print("step:", moved, (Self.ask { session.stackTrace(thread: thread, completion: $0) } ?? []).first.map { "\($0.name):\($0.line + 1)" } ?? "running")
        }
        session.resume(thread: thread)
    }
}
