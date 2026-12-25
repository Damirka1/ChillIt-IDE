@testable import ChillItCore
import Foundation
import Testing

/// Answers like a language server that knows one definition, its usages and one error.
private struct FakeCode: AgentCodeService {
    var target: DefinitionTarget?
    var found: [LSPLocation]?
    var items: [String: [LSPDiagnostic]] = [:]
    func definition(_ place: AgentPlace) async -> DefinitionTarget? { target }
    func usages(_ place: AgentPlace) async -> [LSPLocation]? { found }
    func problems(in file: URL, text: String, root: URL, within seconds: Double) async -> [LSPDiagnostic]? { items[file.lastPathComponent] }
    func finishRun() {}
}

@Suite struct AgentCodeTests {
    private func withProject(_ files: [String: String], _ body: (AgentToolbox) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agent-code-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for (path, content) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
        }
        try await body(AgentToolbox(root: root))
    }

    private func call(_ tools: AgentToolbox, _ name: String, _ arguments: JSONValue, processes: Bool = true) async -> AgentToolResult {
        await tools.execute(AgentToolCall(id: "1", name: name, arguments: String(decoding: arguments.encoded(), as: UTF8.self)),
                            permissions: AgentPermissions(mode: .changes, allowProcesses: processes), offered: nil)
    }

    private func error(_ line: Int, _ message: String, _ severity: LSPDiagnostic.Severity = .error) -> LSPDiagnostic {
        LSPDiagnostic(line: line, startCharacter: 0, endLine: line, endCharacter: 1, severity: severity, message: message, source: nil)
    }

    @Test func findsTheNameNearTheLine() {
        let lines = ["let subtotal = 1", "let total = cart.total + total", "", "func total() {}"]
        func at(_ symbol: String, _ line: Int) -> [Int]? { AgentToolbox.find(symbol, in: lines, near: line).map { [$0.line, $0.utf16] } }
        #expect(at("total", 1) == [1, 4])
        #expect(at("cart.total", 1) == [1, 17])
        // `subtotal` is another name, and the line may be off by a few.
        #expect(at("total", 0) == [1, 4])
        #expect(at("total()", 3) == [3, 5])
        #expect(at("missing", 1) == nil)
        #expect(AgentToolbox.find("имя", in: ["let 😀 = имя"], near: 0)?.utf16 == 9)
    }

    @Test func offersThemOnlyWithLanguageServers() async throws {
        try await withProject(["a.swift": "let a = 1\n"]) { tools in
            #expect(!tools.specs.contains { $0.name == "find_usages" })
            #expect(tools.specs.contains { $0.name == "run_tests" }, "a copy of the project has tests, but no language server")
            #expect(await call(tools, "get_problems", ["path": "a.swift"]).errorCode == "UNKNOWN_TOOL")
            tools.code = FakeCode()
            #expect(await call(tools, "find_usages", ["path": "a.swift", "line": 1, "symbol": "a"]).errorCode == "NO_LANGUAGE_SERVER")
            #expect(await call(tools, "find_usages", ["path": "a.swift", "line": 1, "symbol": "b"]).errorCode == "SYMBOL_NOT_FOUND")
            #expect(await call(tools, "find_usages", ["path": "../a.swift", "line": 1, "symbol": "a"]).errorCode == "OUTSIDE_WORKSPACE")
            #expect(await call(tools, "run_tests", [:], processes: false).errorCode == "PERMISSION_DENIED")
            #expect(await call(tools, "run_tests", [:]).errorCode == "NO_TESTS")
        }
    }

    @Test func showsDeclarationsAndUsagesWithTheirText() async throws {
        try await withProject(["src/a.swift": "struct Cart {\n    var total = 1\n}\n", "src/b.swift": "print(cart.total)\n"]) { tools in
            let root = tools.workspace.root
            let declaration = LSPLocation(url: root.appendingPathComponent("src/a.swift"), line: 1, character: 8)
            let use = LSPLocation(url: root.appendingPathComponent("src/b.swift"), line: 0, character: 11)
            tools.code = FakeCode(target: .files([declaration]), found: [use, declaration, use])
            let definition = await call(tools, "go_to_definition", ["path": "src/b.swift", "line": 1, "symbol": "total"])
            #expect(definition.data["definitions"]?.arrayValue?.first == ["path": "src/a.swift", "line": 2, "text": "    var total = 1\n}"])
            let usages = await call(tools, "find_usages", ["path": "src/b.swift", "line": 1, "symbol": "cart.total"])
            #expect(usages.data["total"] == 2 && usages.data["files"] == 2)
            #expect(usages.data["usages"]?.arrayValue?.last == ["path": "src/b.swift", "line": 1, "text": "print(cart.total)"])
            let first = await call(tools, "find_usages", ["path": "src/b.swift", "line": 1, "symbol": "total", "limit": 1])
            #expect(first.truncated && first.data["usages"]?.arrayValue?.count == 1 && first.data["total"] == 2)
        }
    }

    @Test func checksTheFilesOfTheRun() async throws {
        try await withProject(["old.swift": "let a = 1\n"]) { tools in
            tools.code = FakeCode(items: ["new.swift": [error(0, "unused", .warning), error(1, "no such name"), error(0, "style", .hint)], "old.swift": []])
            tools.startRun()
            #expect(await call(tools, "get_problems", [:]).errorCode == "INVALID_ARGUMENTS")
            #expect(await tools.errorsInChangedFiles() == nil)
            _ = await call(tools, "create_file", ["path": "new.swift", "content": "let b = 1\nlet c = d\n"])
            _ = await call(tools, "create_file", ["path": "notes.txt", "content": "hi\n"])
            let result = await call(tools, "get_problems", [:])
            #expect(result.data["errors"] == 1 && result.data["warnings"] == 1)
            let files = result.data["files"]?.arrayValue ?? []
            #expect(files.first?["problems"]?.arrayValue?.first == ["line": 2, "severity": "error", "message": "no such name", "text": "let c = d"])
            #expect(files.last?["checked"] == false)
            #expect(await tools.errorsInChangedFiles() == "new.swift:2: no such name")
            // The next request starts with nothing changed.
            tools.startRun()
            #expect(tools.changedPaths.isEmpty)
        }
    }

    @Test func tellsWhichTestsFailed() {
        let target = TestTarget(kind: .swift, directory: URL(fileURLWithPath: "/p"), project: nil)
        let tests = [TestCaseResult(suite: "Cart", name: "adds", selector: nil, status: .passed),
                     TestCaseResult(suite: "Cart", name: "discounts", selector: nil, status: .failed, output: "expected 90, got 100",
                                    location: TestSourceLocation(path: "Tests/CartTests.swift", line: 12))]
        let result = AgentToolbox.describe(TestRunReport(tests: tests, output: "long", error: nil), target: target, timedOut: false)
        #expect(result.data["passed"] == 1 && result.data["failed"] == 1 && result.data["output_end"] == nil)
        #expect(result.data["failures"]?.arrayValue?.first == ["test": "Cart.discounts", "output": "expected 90, got 100", "path": "Tests/CartTests.swift", "line": 12])
        let broken = AgentToolbox.describe(TestRunReport(tests: [], output: "error: no", error: "failed"), target: target, timedOut: false)
        #expect(broken.data["error"] == "failed" && broken.data["output_end"] == "error: no")
    }

    #if !os(Windows)
    /// Stop ends the tests at once, with what they started.
    @Test(.timeLimit(.minutes(2)), .enabled(if: ProcessRunner.locate("python3") != nil)) func stopsRunningTests() async throws {
        // `python3 -m pytest` finds this file first: a test tool that leaves the work to a child and waits for it.
        let tool = "import subprocess, sys\nopen('started', 'w').close()\nsubprocess.run([sys.executable, '-c', 'import time; time.sleep(60)'])\n"
        try await withProject(["pytest.ini": "[pytest]\n", "pytest.py": tool]) { tools in
            tools.code = FakeCode()
            let run = Task { await call(tools, "run_tests", [:]) }
            let mark = tools.workspace.root.appendingPathComponent("started").path
            for _ in 0..<200 where !FileManager.default.fileExists(atPath: mark) { try await Task.sleep(for: .milliseconds(50)) }
            #expect(FileManager.default.fileExists(atPath: mark))
            try await Task.sleep(for: .milliseconds(300))
            let stopped = Date()
            run.cancel()
            let result = await run.value
            #expect(result.errorCode == "CANCELLED")
            #expect(Date().timeIntervalSince(stopped) < 10)
        }
    }
    #endif
}
