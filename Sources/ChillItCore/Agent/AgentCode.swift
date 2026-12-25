import Foundation

/// A name in a file, for a question to the language server.
public struct AgentPlace: Sendable, Equatable {
    public let file: URL
    /// The file's text on disk: the server answers for this text.
    public let text: String
    /// The project the file belongs to.
    public let root: URL
    /// 0-based, as the servers count.
    public let line: Int
    public let utf16: Int
}

/// What the IDE's language servers know and the agent cannot find by reading files.
/// Every function returns nil when no server handles the file or it did not answer in time.
public protocol AgentCodeService: Sendable {
    func definition(_ place: AgentPlace) async -> DefinitionTarget?
    func usages(_ place: AgentPlace) async -> [LSPLocation]?
    /// Errors and warnings of a file as it is on disk.
    func problems(in file: URL, text: String, root: URL, within seconds: Double) async -> [LSPDiagnostic]?
    /// The run ended: the files opened for it can be closed.
    func finishRun()
}

/// go_to_definition, find_usages and get_problems, which need the language servers, and run_tests, which does not.
extension AgentToolbox {
    static let maxUsages = 200
    static let maxProblems = 40
    static let snippetLines = 12
    static let testSeconds: Double = 600

    static let codeRule = "- go_to_definition and find_usages ask the project's language server, so they are exact where find_symbols and search_text guess: " +
        "look at find_usages before you rename something or change its signature. After changing code call get_problems and fix the errors you caused."
    static let testRule = "- When process permission is on, run_tests runs the project's own tests (pass filter to run only the ones that matter)."

    func codeSpecs(_ spec: (String, String, AgentToolEffect, [(String, JSONValue)], [String]) -> AgentToolSpec) -> [AgentToolSpec] {
        typealias S = AgentSchema
        let place: [(String, JSONValue)] = [
            ("path", S.string("A file where the name occurs, relative to the project")),
            ("line", S.integer("The line of the name in that file, 1-based")),
            ("symbol", S.string("The name on that line, e.g. total or Cart.total"))
        ]
        return [
            spec("go_to_definition", "Find where a name is declared, with its first lines. Exact: answered by the language server.", .read,
                 place, ["path", "line", "symbol"]),
            spec("find_usages", "Find every use of a name in the project, including its declaration. Exact: answered by the language server, not a text search.", .read,
                 place + [("limit", S.boundedInteger(1, Self.maxUsages))], ["path", "line", "symbol"]),
            spec("get_problems", "Errors and warnings the language server finds in a file as it is on disk now. Without path: in every file you changed in this request.", .read,
                 [("path", S.string())], [])
        ]
    }

    func testSpecs(_ spec: (String, String, AgentToolEffect, [(String, JSONValue)], [String]) -> AgentToolSpec) -> [AgentToolSpec] {
        typealias S = AgentSchema
        return [
            spec("run_tests", "Run the project's tests with its own test tool (swift test, pytest, dotnet test, Gradle or CTest) and get what failed and why, and for a test that passed before what changed since then. Prefer it to run_process for tests.", .process,
                 [("filter", S.string("Run only tests whose name matches; omit it to run all")),
                  ("target", S.string("Only when the project has several test tools: the one to use, as the error message lists them"))], [])
        ]
    }

    func runCodeTool(_ name: String, _ args: AgentArguments) async throws -> AgentToolResult {
        if name == "run_tests" { return try await runTests(filter: args.optionalString("filter"), target: args.optionalString("target")) }
        guard let code else { throw AgentToolError("UNSUPPORTED", "\(name) is not available here", recovery: "Use find_symbols and search_text") }
        switch name {
        case "go_to_definition":
            let place = try place(args)
            guard let target = await code.definition(place) else { throw Self.noAnswer }
            return try definition(target)
        case "find_usages":
            let place = try place(args)
            guard let found = await code.usages(place) else { throw Self.noAnswer }
            return usages(found, limit: min(max(args.int("limit", 60), 1), Self.maxUsages))
        default:
            return try await problems(code, path: args.optionalString("path"))
        }
    }

    private static let noAnswer = AgentToolError(
        "NO_LANGUAGE_SERVER", "No language server answered for this file: none is installed for the language, or it is still starting",
        recovery: "Use find_symbols and search_text instead")

    // MARK: - Names

    /// Models count lines a little wrong, so the name may also be up to three lines away.
    static func find(_ symbol: String, in lines: [String], near line: Int) -> (line: Int, utf16: Int)? {
        let full = symbol.trimmingCharacters(in: .whitespaces).components(separatedBy: "(")[0]
        let name = full.components(separatedBy: CharacterSet(charactersIn: ".:#>")).last { !$0.isEmpty } ?? ""
        guard !name.isEmpty else { return nil }
        func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" || c == "$" }
        func position(in text: String) -> Int? {
            // `cart.total` on a line that also has another `total` means that one.
            if full != name, let range = text.range(of: full) {
                let start = text.index(range.upperBound, offsetBy: -name.count)
                return text[..<start].utf16.count
            }
            var from = text.startIndex
            while let range = text.range(of: name, range: from..<text.endIndex) {
                let isBefore = range.lowerBound > text.startIndex && isWord(text[text.index(before: range.lowerBound)])
                let isAfter = range.upperBound < text.endIndex && isWord(text[range.upperBound])
                if !isBefore && !isAfter { return text[..<range.lowerBound].utf16.count }
                from = range.upperBound
            }
            return nil
        }
        for index in [0, -1, 1, -2, 2, -3, 3].map({ line + $0 }) where lines.indices.contains(index) {
            if let utf16 = position(in: lines[index]) { return (index, utf16) }
        }
        return nil
    }

    private func place(_ args: AgentArguments) throws -> AgentPlace {
        let path = try args.string("path"), symbol = try args.string("symbol")
        let url = try workspace.resolve(path, mustExist: true)
        let (text, lines) = try read(url)
        let line = args.int("line", 1) - 1
        guard let found = Self.find(symbol, in: lines, near: line) else {
            throw AgentToolError("SYMBOL_NOT_FOUND", "\(symbol) is not on line \(line + 1) of \(workspace.relative(url))",
                                 recovery: "Take the line number from read_file, find_symbols or search_text and the name exactly as it is written there")
        }
        return AgentPlace(file: url, text: text, root: workspace.root, line: found.line, utf16: found.utf16)
    }

    /// The text without its byte order mark, and its lines as the file tools count them.
    private func read(_ url: URL) throws -> (text: String, lines: [String]) {
        var file = try AgentWorkspace.decode(try workspace.readBytes(url))
        file.bom = false
        return (String(decoding: AgentWorkspace.render(file), as: UTF8.self), file.lines)
    }

    /// The project's own files by their path in it, others by the full one.
    private func describe(_ location: LSPLocation, lines count: Int, _ cache: inout [URL: [String]]) -> [String: JSONValue] {
        var item: [String: JSONValue] = ["line": .number(Double(location.line + 1))]
        let inside = WorkspacePaths.relative(location.url.standardizedFileURL, to: workspace.root)
        item["path"] = .string(inside ?? WorkspacePaths.display(location.url))
        if inside == nil { item["outside_project"] = true }
        if cache[location.url] == nil {
            // A link inside the project may lead to a file the agent may not read.
            let url = inside.map { try? workspace.resolve($0, mustExist: true) } ?? location.url
            cache[location.url] = url.flatMap { try? read($0).lines } ?? []
        }
        let lines = cache[location.url] ?? []
        if lines.indices.contains(location.line) {
            let part = lines[location.line..<min(lines.count, location.line + count)].map { String($0.prefix(200)) }
            item["text"] = .string(count == 1 ? part[0].trimmingCharacters(in: .whitespaces) : part.joined(separator: "\n"))
        }
        return item
    }

    private func definition(_ target: DefinitionTarget) throws -> AgentToolResult {
        switch target {
        case .files(let locations):
            var cache: [URL: [String]] = [:]
            return .success(["definitions": .array(locations.prefix(10).map { .object(describe($0, lines: Self.snippetLines, &cache)) })])
        case .metadata(let source):
            return .success(["definitions": [["assembly": .string(source.assembly), "symbol": .string(source.symbol),
                                              "outside_project": true, "text": .string(String(source.text.prefix(4_000)))]]])
        case .unavailable(let reason):
            throw AgentToolError("NOT_FOUND", reason, recovery: "Check that line and symbol point at the name, or use find_symbols")
        }
    }

    private func usages(_ found: [LSPLocation], limit: Int) -> AgentToolResult {
        guard !found.isEmpty else {
            return .success(["usages": [], "total": 0,
                             "note": "The language server knows no usages. It may still be indexing the project: confirm with search_text before you rely on this."])
        }
        var cache: [URL: [String]] = [:]
        // One entry a line: a macro makes the server report the same place twice.
        let sorted = Array(Set(found.map { LSPLocation(url: $0.url, line: $0.line, character: 0) })).sorted { ($0.url.path, $0.line) < ($1.url.path, $1.line) }
        let items = sorted.prefix(limit).map { JSONValue.object(describe($0, lines: 1, &cache)) }
        return .success(["usages": .array(items), "total": .number(Double(sorted.count)),
                         "files": .number(Double(Set(sorted.map(\.url)).count))], truncated: sorted.count > limit)
    }

    // MARK: - Problems

    private func problems(_ code: any AgentCodeService, path: String?) async throws -> AgentToolResult {
        let paths = try path.map { [workspace.relative(try workspace.resolve($0, mustExist: true))] } ?? Array(changedPaths)
        guard !paths.isEmpty else {
            throw AgentToolError("INVALID_ARGUMENTS", "You have not changed any file in this request", recovery: "Pass the path of the file to check")
        }
        var files: [JSONValue] = [], errors = 0, warnings = 0
        for path in paths.sorted() {
            guard let found = await check(path, code, within: 30) else {
                files.append(["path": .string(path), "checked": false, "note": "No language server checks this file"])
                continue
            }
            errors += found.items.filter { $0.severity == .error }.count
            warnings += found.items.filter { $0.severity == .warning }.count
            files.append(["path": .string(path), "checked": true, "problems": .array(Self.list(found.items, in: found.lines))])
        }
        return .success(["files": .array(files), "errors": .number(Double(errors)), "warnings": .number(Double(warnings))])
    }

    private func check(_ path: String, _ code: any AgentCodeService, within seconds: Double) async -> (items: [LSPDiagnostic], lines: [String])? {
        guard let url = try? workspace.resolve(path, mustExist: true), let (text, lines) = try? read(url),
              let items = await code.problems(in: url, text: text, root: workspace.root, within: seconds) else { return nil }
        return (items.filter { $0.severity == .error || $0.severity == .warning }
            .sorted { ($0.severity.rawValue, $0.line) < ($1.severity.rawValue, $1.line) }, lines)
    }

    private static func list(_ items: [LSPDiagnostic], in lines: [String]) -> [JSONValue] {
        items.prefix(maxProblems).map { item in
            var value: [String: JSONValue] = ["line": .number(Double(item.line + 1)), "severity": item.severity == .error ? "error" : "warning",
                                              "message": .string(String(item.message.prefix(500)))]
            if lines.indices.contains(item.line) { value["text"] = .string(String(lines[item.line].trimmingCharacters(in: .whitespaces).prefix(200))) }
            return .object(value)
        }
    }

    /// Errors in the files this run changed, for the check before the final answer; nil when there are none.
    func errorsInChangedFiles() async -> String? {
        guard let code else { return nil }
        var lines: [String] = []
        for path in changedPaths.sorted().prefix(8) {
            for item in await check(path, code, within: 12)?.items ?? [] where item.severity == .error {
                lines.append("\(path):\(item.line + 1): \(item.message.prefix(300))")
            }
        }
        guard !lines.isEmpty else { return nil }
        return lines.prefix(20).joined(separator: "\n") + (lines.count > 20 ? "\nand \(lines.count - 20) more" : "")
    }

    // MARK: - Tests

    private static let testLanguages: [TestTarget.Kind: Set<String>] = [
        .swift: ["swift"], .pytest: ["py"], .dotnet: ["cs", "fs", "vb"], .gradle: ["java", "kt", "kts", "groovy"],
        .ctest: ["c", "cc", "cpp", "cxx", "h", "hh", "hpp"]
    ]

    func testTargets() -> [TestTarget] { TestRunner.detect(in: WorkspaceFileIndex.build(root: workspace.root)) }

    /// True when the run changed code that the project's tests may cover.
    func changedTestedCode() -> Bool {
        let changed = Set(changedPaths.map { ($0 as NSString).pathExtension.lowercased() })
        return testTargets().contains { !(Self.testLanguages[$0.kind] ?? []).isDisjoint(with: changed) }
    }

    private func runTests(filter: String?, target name: String?) async throws -> AgentToolResult {
        let targets = testTargets()
        guard !targets.isEmpty else {
            throw AgentToolError("NO_TESTS", "No test tool was recognised in this project", recovery: "Run the project's own check with run_process, or say that there are no tests")
        }
        let titles = targets.map(\.title).joined(separator: ", ")
        let changed = Set(changedPaths.map { ($0 as NSString).pathExtension.lowercased() })
        let target: TestTarget
        if let name, !name.isEmpty {
            guard let named = targets.first(where: { $0.title.lowercased() == name.lowercased() }) else {
                throw AgentToolError("INVALID_ARGUMENTS", "There is no test target \(name)", recovery: "Use one of: \(titles)")
            }
            target = named
        } else if targets.count == 1 {
            target = targets[0]
        } else {
            let fitting = targets.filter { !(Self.testLanguages[$0.kind] ?? []).isDisjoint(with: changed) }
            guard fitting.count == 1 else {
                throw AgentToolError("INVALID_ARGUMENTS", "The project has several test targets", recovery: "Pass target, one of: \(titles)")
            }
            target = fitting[0]
        }
        // A program that stands in the debugger keeps its files from being built again.
        debugger.stop()
        let action: TestAction = filter.flatMap { $0.isEmpty ? nil : .runFilter($0) } ?? .runAll
        let run = TestRunStop()
        let timer = DispatchWorkItem { run.stop(timedOut: true) }
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.testSeconds, execute: timer)
        defer { timer.cancel() }
        let history = testHistory
        let (report, changes) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<(TestRunReport, [TestCaseResult.ID: TestHistory.Change]), any Error>) in
                // A thread of its own: a test run blocks for minutes.
                Thread {
                    done.resume(with: Result {
                        guard let history else { return (try TestRunner.perform(action, on: target, onStart: run.add), [:]) }
                        let report = try history.perform(action, on: target, onStart: run.add)
                        return (report, history.changes(of: report.tests, in: target))
                    })
                }.start()
            }
        } onCancel: { run.stop(timedOut: false) }
        try Task.checkCancellation()
        if !run.timedOut { onTests?(target, action, report) }
        return Self.describe(report, target: target, timedOut: run.timedOut, filter: filter, changes: changes)
    }

    static func describe(_ report: TestRunReport, target: TestTarget, timedOut: Bool, filter: String? = nil,
                         changes: [TestCaseResult.ID: TestHistory.Change] = [:]) -> AgentToolResult {
        func count(_ status: TestCaseResult.Status) -> JSONValue { .number(Double(report.tests.filter { $0.status == status }.count)) }
        let failed = report.tests.filter { $0.status == .failed }
        var data: [String: JSONValue] = ["target": .string(target.title), "passed": count(.passed), "failed": count(.failed), "skipped": count(.skipped)]
        if let filter, !filter.isEmpty { data["filter"] = .string(filter) }
        if !failed.isEmpty {
            data["failures"] = .array(failed.prefix(20).map { test in
                var item: [String: JSONValue] = ["test": .string(test.suite.isEmpty ? test.name : test.suite + "." + test.name),
                                                 "output": .string(String(test.output.suffix(1_500)))]
                if let place = test.location { item["path"] = .string(place.path); item["line"] = .number(Double(place.line)) }
                if let change = changes[test.id] {
                    item["changed_since_it_passed"] = change.files.isEmpty ? .string("nothing: it passed before with the same code")
                        : .array(change.files.prefix(20).map { .string("\($0.path) +\($0.added) -\($0.removed)") })
                }
                return .object(item)
            })
            // The changes that broke the first test; the others mostly broke with it.
            if let change = failed.lazy.compactMap({ changes[$0.id] }).first(where: { !$0.files.isEmpty }) {
                data["breaking_diff"] = .string(change.text(limit: 4_000))
            }
        }
        if timedOut { data["error"] = .string("The tests ran longer than \(Int(testSeconds / 60)) minutes and were stopped") } else if let error = report.error { data["error"] = .string(error) }
        // A build that failed has no tests to show, only its output.
        if data["error"] != nil || report.tests.isEmpty { data["output_end"] = .string(String(report.output.suffix(6_000))) }
        return .success(.object(data), truncated: failed.count > 20)
    }
}

/// Ends the programs of a test run with everything they started.
private final class TestRunStop: @unchecked Sendable {
    private let lock = NSLock()
    private var processes: [Process] = []
    private var isStopped = false
    private var isLate = false

    var timedOut: Bool { lock.withLock { isLate } }

    func add(_ process: Process) {
        if lock.withLock({ processes.append(process); return isStopped }) { end(process) }
    }

    func stop(timedOut: Bool) {
        let running = lock.withLock { isStopped = true; isLate = isLate || timedOut; return processes }
        for process in running where process.isRunning { end(process) }
    }

    private func end(_ process: Process) {
        let tree = ProcessTree(root: UInt32(process.processIdentifier))
        tree.terminate()
        #if !os(Windows)
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { tree.terminate(force: true) }
        #endif
    }
}
