@testable import ChillItCore
import Foundation
import Testing

/// The agent's debugger with the real debugpy and pytest; only the model is missing.
@Suite(.serialized) struct AgentDebuggerTests {
    private static let hasPytest: Bool = {
        guard let output = try? ProcessRunner.run(Toolchain.python(), ["-c", "import pytest"]), output.succeeded else { return false }
        return Toolchain.debugpyAdapter != nil || (try? ProcessRunner.run(Toolchain.python(), ["-c", "import debugpy"]))?.succeeded == true
    }()

    private static let shop = [
        "pytest.ini": "[pytest]\n",
        "cart.py": """
        class Cart:
            def __init__(self, prices):
                self.prices = prices

            def total(self, discount):
                total = 0
                for price in self.prices:
                    total += price
                return total + discount

        """,
        "test_cart.py": """
        from cart import Cart


        def test_adds():
            assert Cart([40, 60]).total(0) == 100


        def test_discount():
            cart = Cart([40, 60])
            result = cart.total(10)
            assert result == 90

        """
    ]

    private func withProject(_ files: [String: String], _ body: (AgentToolbox) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agent-debug-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for (path, content) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
        }
        let tools = AgentToolbox(root: root)
        defer { tools.finishRun() }
        try await body(tools)
    }

    private func call(_ tools: AgentToolbox, _ name: String, _ arguments: JSONValue, processes: Bool = true) async -> AgentToolResult {
        await tools.execute(AgentToolCall(id: "1", name: name, arguments: String(decoding: arguments.encoded(), as: UTF8.self)),
                            permissions: AgentPermissions(mode: .changes, allowProcesses: processes), offered: nil)
    }

    /// The value of a local or an expression by its name.
    private func value(_ name: String, _ result: AgentToolResult, in key: String = "locals") -> String? {
        result.data[key]?.arrayValue?.first { $0["name"]?.stringValue == name }?["value"]?.stringValue
    }

    @Test func checksArgumentsBeforeItStarts() async throws {
        try await withProject(["main.py": "print('hi')\n", "notes.txt": "x\n"]) { tools in
            #expect(await call(tools, "debug_start", ["program": "main.py"], processes: false).errorCode == "PERMISSION_DENIED")
            #expect(await call(tools, "debug_start", [:]).errorCode == "INVALID_ARGUMENTS")
            #expect(await call(tools, "debug_start", ["test": "a", "program": "main.py"]).errorCode == "INVALID_ARGUMENTS")
            #expect(await call(tools, "debug_start", ["test": "a"]).errorCode == "NOT_SUPPORTED")
            #expect(await call(tools, "debug_start", ["program": "notes.txt"]).errorCode == "INVALID_ARGUMENTS")
            #expect(await call(tools, "debug_start", ["program": "main.py", "breakpoints": [["path": "main.py", "line": 7]]]).errorCode == "INVALID_ARGUMENTS")
            #expect(await call(tools, "debug_start", ["program": "main.py", "breakpoints": [["path": "../main.py", "line": 1]]]).errorCode == "OUTSIDE_WORKSPACE")
            #expect(await call(tools, "debug_step", ["action": "over"]).errorCode == "NOT_DEBUGGING")
            #expect(await call(tools, "debug_evaluate", ["expressions": ["1"]]).errorCode == "NOT_DEBUGGING")
            #expect(await call(tools, "debug_stop", [:]).data == ["stopped": false])
        }
    }

    @Test func tellsNoiseAndOpaqueValues() {
        #expect(AgentDebugger.isNoise(DebugVariable(name: "special variables", value: "")))
        #expect(AgentDebugger.isNoise(DebugVariable(name: "@py_assert1", value: "False")))
        #expect(!AgentDebugger.isNoise(DebugVariable(name: "variables", value: "")) && !AgentDebugger.isNoise(DebugVariable(name: "total", value: "1")))
        #expect(AgentDebugger.isOpaque("<cart.Cart object at 0x000001>") && AgentDebugger.isOpaque("") && AgentDebugger.isOpaque("{Shop.Cart}"))
        #expect(!AgentDebugger.isOpaque("[40, 60]") && !AgentDebugger.isOpaque("{}") && !AgentDebugger.isOpaque("{'a': 1}") && !AgentDebugger.isOpaque("110"))
    }

    @Test func saysInOneLineWhatTheDebuggerFound() {
        func line(_ name: String, _ data: JSONValue) -> String? { AgentDebugSummary.outcome(of: name, data) }
        let failed: JSONValue = ["state": "stopped", "path": "shop/cart.py", "line": 11, "exception": "AssertionError: assert 110 == 90\n + more", "locals": []]
        #expect(line("debug_start", failed) == "cart.py:11 · AssertionError: assert 110 == 90")
        let stepped: JSONValue = ["state": "stopped", "path": "cart.py", "line": 4, "locals": [["name": "a", "value": "1"], ["name": "(return) Cart.total", "value": "110"]]]
        #expect(line("debug_step", stepped) == "cart.py:4 · Cart.total = 110")
        #expect(line("debug_step", ["state": "ended", "exit_code": 1]) == "exit code 1")
        #expect(line("debug_evaluate", ["values": [["name": "a", "value": "1"], ["name": "b", "error": "NameError"]]]) == "1, NameError")
        #expect(line("read_file", ["state": "stopped"]) == nil)
    }

    @Test func asksForTheCauseOfAFailedTest() {
        let folder = URL(fileURLWithPath: "/p")
        let test = TestCaseResult(suite: "test_cart", name: "test_discount", selector: "test_cart.py::test_discount", status: .failed, output: "assert 110 == 90\n")
        let pytest = TestInvestigation.prompt(for: test, in: TestTarget(kind: .pytest, directory: folder, project: nil))
        #expect(pytest.hasPrefix("The test test_cart.py::test_discount fails.") && pytest.contains("debugger") && pytest.hasSuffix("```\nassert 110 == 90\n```"))
        let swift = TestInvestigation.prompt(for: TestCaseResult(suite: "Cart", name: "adds", selector: nil), in: TestTarget(kind: .swift, directory: folder, project: nil))
        #expect(swift.hasPrefix("The test Cart.adds fails.") && !swift.contains("debugger") && !swift.contains("```"))
    }

    /// The way an agent takes: see the failure, go where the value is made, follow it, let the test end.
    @Test(.timeLimit(.minutes(3)), .enabled(if: hasPytest)) func findsWhereAValueGoesWrong() async throws {
        try await withProject(Self.shop) { tools in
            let failed = await call(tools, "debug_start", ["test": "test_discount"])
            #expect(failed.data["state"] == "stopped" && failed.data["reason"] == "exception", "\(failed.modelText)")
            #expect(failed.data["path"] == "test_cart.py" && failed.data["line"] == 11, "\(failed.modelText)")
            #expect(failed.data["exception"]?.stringValue?.contains("110 == 90") == true, "\(failed.modelText)")
            #expect(value("result", failed) == "110", "\(failed.modelText)")
            #expect(failed.data["code"]?.stringValue?.contains("> 11 |     assert result == 90") == true)
            let cart = failed.data["locals"]?.arrayValue?.first { $0["name"] == "cart" }
            #expect(cart?["fields"]?["prices"] == "[40, 60]", "\(failed.modelText)")

            let inside = await call(tools, "debug_start", ["test": "test_cart.py::test_discount", "breakpoints": [["path": "cart.py", "line": 8, "condition": "price == 60"]]])
            #expect(inside.data["reason"] == "breakpoint" && inside.data["path"] == "cart.py" && inside.data["line"] == 8, "\(inside.modelText)")
            #expect(value("total", inside) == "40" && value("discount", inside) == "10")
            #expect(inside.data["frames"]?.arrayValue?.prefix(2).map { $0["path"]?.stringValue } == ["cart.py", "test_cart.py"], "\(inside.modelText)")

            let values = await call(tools, "debug_evaluate", ["expressions": ["total + price - discount", "nothing"]])
            #expect(value("total + price - discount", values, in: "values") == "90", "\(values.modelText)")
            #expect(values.data["values"]?.arrayValue?.last?["error"]?.stringValue?.contains("nothing") == true, "\(values.modelText)")
            let outside = await call(tools, "debug_evaluate", ["expressions": ["cart"], "frame": 1])
            #expect(outside.data["path"] == "test_cart.py" && outside.data["values"]?.arrayValue?.first?["fields"]?["prices"] == "[40, 60]", "\(outside.modelText)")
            #expect(await call(tools, "debug_evaluate", ["expressions": ["1"], "frame": 40]).errorCode == "INVALID_ARGUMENTS")

            let next = await call(tools, "debug_step", ["action": "over"])
            #expect(next.data["state"] == "stopped" && next.data["line"] == 7 && value("total", next) == "100", "\(next.modelText)")
            let back = await call(tools, "debug_step", ["action": "out"])
            #expect(back.data["path"] == "test_cart.py" && back.data["line"] == 10, "\(back.modelText)")
            let again = await call(tools, "debug_step", ["action": "continue"])
            #expect(again.data["reason"] == "exception", "\(again.modelText)")
            let ended = await call(tools, "debug_step", ["action": "continue"])
            #expect(ended.data["state"] == "ended" && ended.data["exit_code"] == 1, "\(ended.modelText)")
            #expect(ended.data["output"]?.stringValue?.contains("1 failed") == true, "\(ended.modelText)")
            #expect(await call(tools, "debug_step", ["action": "over"]).errorCode == "NOT_DEBUGGING")

            let passed = await call(tools, "debug_start", ["test": "test_adds"])
            #expect(passed.data["state"] == "ended" && passed.data["exit_code"] == 0, "\(passed.modelText)")
        }
    }

    /// A script that never ends: `pause` shows where it is. The script also starts a program that must not wait for a debugger.
    @Test(.timeLimit(.minutes(3)), .enabled(if: hasPytest)) func pausesAProgramThatHangs() async throws {
        let script = """
        import subprocess, sys, time
        subprocess.run([sys.executable, "-c", "print('child')"], check=True)
        ready = True
        rounds = 0
        while ready:
            rounds += 1
            time.sleep(0.01)

        """
        try await withProject(["loop.py": script]) { tools in
            tools.debugger.patience = 20
            let start = await call(tools, "debug_start", ["program": "loop.py", "breakpoints": [["path": "loop.py", "line": 3]]])
            #expect(start.data["state"] == "stopped" && start.data["line"] == 3, "\(start.modelText)")
            tools.debugger.patience = 2
            let running = await call(tools, "debug_step", ["action": "continue"])
            #expect(running.data["state"] == "running", "\(running.modelText)")
            #expect(await call(tools, "debug_evaluate", ["expressions": ["rounds"]]).errorCode == "NOT_STOPPED")
            tools.debugger.patience = 20
            let paused = await call(tools, "debug_step", ["action": "pause"])
            #expect(paused.data["state"] == "stopped" && paused.data["path"] == "loop.py", "\(paused.modelText)")
            #expect(value("rounds", paused).flatMap(Int.init) ?? 0 > 0, "\(paused.modelText)")
            let later = await call(tools, "debug_step", ["action": "continue", "breakpoints": [["path": "loop.py", "line": 6, "condition": "rounds % 50 == 0"]]])
            #expect(value("rounds", later).flatMap(Int.init).map { $0 % 50 } == 0, "\(later.modelText)")
            #expect(await call(tools, "debug_stop", [:]).data == ["stopped": true])
            #expect(await call(tools, "debug_step", ["action": "over"]).errorCode == "NOT_DEBUGGING")
        }
    }

    /// Stop of the user ends the wait at once.
    @Test(.timeLimit(.minutes(3)), .enabled(if: hasPytest)) func stopsWaitingWhenTheUserStops() async throws {
        try await withProject(["loop.py": "import time\nopen('started', 'w').close()\nwhile True:\n    time.sleep(0.05)\n"]) { tools in
            let run = Task { await call(tools, "debug_start", ["program": "loop.py"]) }
            let mark = tools.workspace.root.appendingPathComponent("started").path
            for _ in 0..<600 where !FileManager.default.fileExists(atPath: mark) { try await Task.sleep(for: .milliseconds(50)) }
            #expect(FileManager.default.fileExists(atPath: mark))
            let stopped = Date()
            run.cancel()
            #expect(await run.value.errorCode == "CANCELLED")
            #expect(Date().timeIntervalSince(stopped) < 10)
        }
    }
}
