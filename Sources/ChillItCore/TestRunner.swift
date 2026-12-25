import Foundation

public struct TestTarget: Hashable, Sendable {
    public enum Kind: String, Sendable {
        case swift = "Swift"
        case pytest = "pytest"
        case dotnet = ".NET"
        case gradle = "Gradle"
        case ctest = "CTest"
    }

    public let kind: Kind
    public let directory: URL
    /// A solution or project path relative to the workspace for .NET targets.
    public let project: String?

    public var title: String {
        project.map { "\(kind.rawValue) · \($0)" } ?? kind.rawValue
    }
}

public struct TestSourceLocation: Equatable, Sendable {
    public let path: String
    public let line: Int
}

public struct TestCaseResult: Equatable, Sendable, Identifiable {
    public enum Status: String, Sendable {
        case notRun = "Not run"
        case passed = "Passed"
        case failed = "Failed"
        case skipped = "Skipped"
    }

    public struct ID: Hashable, Sendable {
        public let scope: String
        public let suite: String
        public let name: String
    }

    public let id: ID
    public let selector: String?
    public let status: Status
    public let duration: TimeInterval?
    public let output: String
    public let location: TestSourceLocation?

    public var suite: String { id.suite }
    public var name: String { id.name }

    init(scope: String = "", suite: String, name: String, selector: String?, status: Status = .notRun,
         duration: TimeInterval? = nil, output: String = "", location: TestSourceLocation? = nil) {
        id = ID(scope: scope, suite: suite, name: name)
        self.selector = selector
        self.status = status
        self.duration = duration
        self.output = output
        self.location = location
    }
}

public enum TestAction: Sendable {
    case discover
    case runAll
    case runAllWithCoverage
    case rerun([TestCaseResult])
    case runFilter(String)

    var isDiscovery: Bool {
        if case .discover = self { return true }
        return false
    }

    var measuresCoverage: Bool {
        if case .runAllWithCoverage = self { return true }
        return false
    }
}

public struct TestRunReport: Sendable {
    public let tests: [TestCaseResult]
    public let output: String
    /// Tool or report errors. Assertion failures are represented by the individual test results.
    public let error: String?
    public var coverage: TestCoverage?

    /// Keeps prior results for tests excluded by a selective rerun.
    public func mergingRerun(into previous: [TestCaseResult]) -> [TestCaseResult] {
        let updated = Set(tests.map(\.id))
        return TestRunner.sorted(previous.filter { !updated.contains($0.id) } + tests)
    }
}

/// Blocking test discovery and execution. Call from a background queue.
public enum TestRunner {
    public static func detect(in index: WorkspaceFileIndex) -> [TestTarget] {
        let root = index.root
        let entries = index.entries
        let rootFiles = Set(entries.filter { !$0.relativePath.contains("/") }.map { String($0.name) })
        var targets: [TestTarget] = []
        if rootFiles.contains("Package.swift") {
            targets.append(TestTarget(kind: .swift, directory: root, project: nil))
        }
        let hasPytestConfig = !rootFiles.isDisjoint(with: ["pytest.ini", ".pytest.ini", "pytest.toml", ".pytest.toml"])
            || ["pyproject.toml", "setup.cfg", "tox.ini"].contains { name in
                guard rootFiles.contains(name),
                      let data = try? FileIOGate.read(root.appendingPathComponent(name)) else { return false }
                let config = String(decoding: data, as: UTF8.self)
                return ["[pytest]", "[tool:pytest]", "[tool.pytest.ini_options]", "[tool.pytest]"].contains {
                    config.contains($0)
                }
            }
        if hasPytestConfig || entries.contains(where: {
            $0.name.hasSuffix(".py") && ($0.name.hasPrefix("test_") || $0.name.hasSuffix("_test.py"))
        }) {
            targets.append(TestTarget(kind: .pytest, directory: root, project: nil))
        }
        let solutions = rootFiles.filter { $0.hasSuffix(".sln") || $0.hasSuffix(".slnx") }.sorted()
        let projects = solutions.isEmpty
            ? dotnetProjects(entries)
            : solutions
        targets += projects.map { TestTarget(kind: .dotnet, directory: root, project: $0) }
        if !rootFiles.isDisjoint(with: ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts",
                                       "gradlew", "gradlew.bat"]) {
            targets.append(TestTarget(kind: .gradle, directory: root, project: nil))
        }
        if rootFiles.contains("CMakeLists.txt") || rootFiles.contains("CTestTestfile.cmake")
            || FileManager.default.fileExists(atPath: root.appendingPathComponent("build/CTestTestfile.cmake").path) {
            targets.append(TestTarget(kind: .ctest, directory: root, project: nil))
        }
        return targets
    }

    private static func dotnetProjects(_ entries: [WorkspaceFileIndex.Entry]) -> [String] {
        let projects = entries.filter { $0.name.hasSuffix(".csproj") }
        let testProjects = projects.filter { entry in
            if entry.name.lowercased().hasSuffix("tests.csproj") || entry.name.lowercased().hasSuffix("test.csproj") {
                return true
            }
            guard let data = try? FileIOGate.read(entry.url) else { return false }
            let text = String(decoding: data, as: UTF8.self)
            return text.contains("<IsTestProject>true</IsTestProject>") || text.contains("Microsoft.NET.Test.Sdk")
        }
        return (testProjects.isEmpty ? projects : testProjects).map(\.relativePath)
    }

    /// `onStart` gets every program the run starts, to end it from another thread.
    public static func perform(_ action: TestAction, on target: TestTarget,
                               onStart: ((Process) -> Void)? = nil) throws -> TestRunReport {
        if case .rerun(let tests) = action, !tests.contains(where: { $0.status == .failed && $0.selector != nil }) {
            return TestRunReport(tests: [], output: "", error: L("There are no failed tests with a rerun selector."))
        }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("chillit-tests-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        var session = TestRunSession(target: target, scratch: scratch, onStart: onStart)
        var report = try session.perform(action)
        report.coverage = session.coverage?.own(in: target.directory)
        return report
    }

    static func sorted(_ tests: [TestCaseResult]) -> [TestCaseResult] {
        var seen: Set<TestCaseResult.ID> = []
        return tests.filter { seen.insert($0.id).inserted }.sorted {
            if $0.suite != $1.suite { return $0.suite.localizedStandardCompare($1.suite) == .orderedAscending }
            if $0.name != $1.name { return $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return $0.id.scope < $1.id.scope
        }
    }
}

private struct TestRunSession {
    let target: TestTarget
    let scratch: URL
    let onStart: ((Process) -> Void)?
    private var transcript = ""
    private(set) var coverage: TestCoverage?

    init(target: TestTarget, scratch: URL, onStart: ((Process) -> Void)?) {
        self.target = target
        self.scratch = scratch
        self.onStart = onStart
    }

    mutating func perform(_ action: TestAction) throws -> TestRunReport {
        do {
            switch target.kind {
            case .swift: return try swift(action)
            case .pytest: return try pytest(action)
            case .dotnet: return try dotnet(action)
            case .gradle: return try gradle(action)
            case .ctest: return try ctest(action)
            }
        } catch {
            return report(error: error.localizedDescription)
        }
    }

    mutating func run(_ tool: String, _ arguments: [String], directory: URL? = nil) throws -> ProcessRunner.Output {
        transcript += transcript.isEmpty ? "" : "\n"
        transcript += "> " + ([URL(fileURLWithPath: tool).lastPathComponent] + arguments)
            .map { $0.count > 300 ? "<script>" : $0 }.joined(separator: " ") + "\n"
        let output = try ProcessRunner.run(tool, arguments, in: directory ?? target.directory, onStart: onStart)
        transcript += output.stdoutText
        if !output.stderr.isEmpty { transcript += "\n" + output.stderrText }
        return output
    }

    func report(_ tests: [TestCaseResult] = [], output: ProcessRunner.Output? = nil,
                error: String? = nil, allowsNoTests: Bool = false) -> TestRunReport {
        var issue = error
        if issue == nil, let output {
            if !output.succeeded && !allowsNoTests && !tests.contains(where: { $0.status == .failed }) {
                issue = L("\(target.title) exited with code \(output.status). See the run output.")
            }
        }
        return TestRunReport(tests: TestRunner.sorted(tests), output: String(transcript.suffix(150_000)), error: issue)
    }

    func selectors(_ action: TestAction) -> [TestCaseResult] {
        guard case .rerun(let results) = action else { return [] }
        return results.filter { $0.status == .failed && $0.selector != nil }
    }

    func exactRegex(_ names: [String], capturing: Bool = false) -> String? {
        let values = Set(names).sorted().map { NSRegularExpression.escapedPattern(for: $0) }
        guard !values.isEmpty else { return nil }
        return (capturing ? "^(" : "^(?:") + values.joined(separator: "|") + ")$"
    }

    mutating func swift(_ action: TestAction) throws -> TestRunReport {
        if action.isDiscovery {
            let result = try run("swift", ["test", "list"])
            let tests = result.succeeded ? TestReportParser.swiftList(result.stdoutText) : []
            return report(tests, output: result)
        }
        let junit = scratch.appendingPathComponent("swift.xml")
        var args = ["test", "--xunit-output", WorkspacePaths.display(junit)]
        if case .runFilter(let pattern) = action, !pattern.isEmpty {
            args += ["--filter", pattern]
        } else if let filter = exactRegex(selectors(action).compactMap(\.selector)) {
            args += ["--filter", filter]
        }
        if action.measuresCoverage { args.append("--enable-code-coverage") }
        let started = Date(timeIntervalSinceNow: -1)
        let result = try run("swift", args)
        if action.measuresCoverage {
            let path = try ProcessRunner.run("swift", ["test", "--show-codecov-path"], in: target.directory, onStart: onStart).stdoutText
                .split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
            // A run that did not build leaves the report of the one before.
            let place = URL(fileURLWithPath: path)
            let changed = (try? place.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let changed, changed >= started, let data = try? FileIOGate.read(place) { coverage = .llvm(data) }
        }
        let console = result.stdoutText + "\n" + result.stderrText
        let tests = try reports(in: scratch, extension: "xml").flatMap { url in
            try TestReportParser.junit(url, kind: .swift, console: console)
        }
        // XCTest's xUnit report can be missing or omit skips. Its per-case lines are authoritative.
        return report(TestReportParser.xctestConsole(console) + tests, output: result)
    }

    mutating func pytest(_ action: TestAction) throws -> TestRunReport {
        let junit = scratch.appendingPathComponent("pytest.xml")
        let collected = scratch.appendingPathComponent("pytest-collected.json")
        let covered = scratch.appendingPathComponent("coverage.json")
        // "-" and not "": Foundation drops empty arguments on Windows, and everything after it would move up.
        var args = ["-c", Self.pytestBridge, WorkspacePaths.display(collected), action.measuresCoverage ? WorkspacePaths.display(covered) : "-"]
        if action.isDiscovery {
            args += ["--collect-only", "-q"]
        } else {
            args += ["--junitxml", WorkspacePaths.display(junit)]
            if case .runFilter(let pattern) = action, !pattern.isEmpty {
                args += ["-k", pattern]
            } else {
                let names = selectors(action).compactMap(\.selector)
                if !names.isEmpty { args += ["--"] + Array(Set(names)).sorted() }
            }
        }
        let result = try run(python(), args)
        if action.measuresCoverage {
            guard let data = try? FileIOGate.read(covered) else {
                let tests = try TestReportParser.junit(junit, kind: .pytest, collection: TestReportParser.pytestCollection(collected))
                return report(tests, output: result, error: L("Coverage needs the Python package “coverage”: pip install coverage"))
            }
            coverage = .python(data, in: target.directory)
        }
        let discovery = try TestReportParser.pytestCollection(collected)
        let tests = action.isDiscovery
            ? discovery
            : try TestReportParser.junit(junit, kind: .pytest, collection: discovery)
        return report(tests, output: result, allowsNoTests: result.status == 5)
    }

    private func python() -> String {
        #if os(Windows)
        let candidates = [".venv/Scripts/python.exe", "venv/Scripts/python.exe"]
        #else
        let candidates = [".venv/bin/python", "venv/bin/python"]
        #endif
        let installed = Toolchain.python()
        return candidates.map { WorkspacePaths.display(target.directory.appendingPathComponent($0)) }
            .first(where: FileManager.default.isExecutableFile(atPath:)) ?? installed
    }

    private static let pytestBridge = """
    import json, sys, pytest

    collection_file = sys.argv[1]

    class ChillItReport:
        def pytest_collection_modifyitems(self, items):
            for item in items:
                item.user_properties.append(("chillit.nodeid", item.nodeid))

        def pytest_collection_finish(self, session):
            with open(collection_file, "w", encoding="utf-8") as output:
                json.dump([
                    {"id": item.nodeid, "path": item.location[0], "line": (item.location[1] or 0) + 1}
                    for item in session.items
                ], output)

    measured = None
    if sys.argv[2] != "-":
        try:
            import coverage
            measured = coverage.Coverage(data_file=None, source=["."])
            measured.start()
        except ImportError:
            pass
    status = pytest.main(sys.argv[3:], plugins=[ChillItReport()])
    if measured:
        measured.stop()
        try:
            measured.json_report(outfile=sys.argv[2])
        except coverage.CoverageException as error:
            print(error)
    raise SystemExit(status)
    """

    mutating func dotnet(_ action: TestAction) throws -> TestRunReport {
        var args = ["test"] + (target.project.map { [$0] } ?? [])
        if action.isDiscovery {
            let result = try run("dotnet", args + ["--list-tests"])
            return report(TestReportParser.dotnetList(result.stdoutText), output: result)
        }
        args += ["--logger", "trx;LogFilePrefix=chillit", "--results-directory", WorkspacePaths.display(scratch)]
        if case .runFilter(let pattern) = action, !pattern.isEmpty {
            args += ["--filter", "FullyQualifiedName~\(pattern)"]
        } else if let filter = Self.vstestFilter(selectors(action).compactMap(\.selector)) {
            args += ["--filter", filter]
        }
        if action.measuresCoverage { args += ["--collect", "XPlat Code Coverage"] }
        let result = try run("dotnet", args)
        if action.measuresCoverage {
            let found = try reports(in: scratch, extension: "xml").filter { $0.lastPathComponent == "coverage.cobertura.xml" }
            guard !found.isEmpty else {
                return report(try reports(in: scratch, extension: "trx").flatMap { try TestReportParser.trx($0) }, output: result,
                              error: L("Coverage needs the NuGet package “coverlet.collector” in the test project."))
            }
            coverage = try found.reduce(into: TestCoverage()) { try $0.merge(.cobertura($1, in: target.directory)) }
        }
        let files = try reports(in: scratch, extension: "trx")
        let tests = try files.flatMap { try TestReportParser.trx($0) }
        let missing = files.isEmpty && result.succeeded
            ? L("No TRX report was produced. Check the run output for the .NET test adapter and discovery results.")
            : nil
        return report(tests, output: result, error: missing)
    }

    private static func vstestFilter(_ names: [String]) -> String? {
        let allowed = CharacterSet(charactersIn: "%&|!=~(),").inverted
        let filters = Set(names).sorted().compactMap { name in
            name.addingPercentEncoding(withAllowedCharacters: allowed).map { "FullyQualifiedName=" + $0 }
        }
        return filters.isEmpty ? nil : filters.joined(separator: "|")
    }

    mutating func gradle(_ action: TestAction) throws -> TestRunReport {
        let initScript = scratch.appendingPathComponent("chillit.gradle")
        let results = scratch.appendingPathComponent("junit", isDirectory: true)
        let selection = scratch.appendingPathComponent("selection.json")
        let covered = scratch.appendingPathComponent("coverage", isDirectory: true)
        let byTask = Dictionary(grouping: selectors(action), by: \.id.scope)
            .mapValues { Array(Set($0.compactMap(\.selector))).sorted() }
        try FileIOGate.write(JSONEncoder().encode(byTask), to: selection)
        try FileIOGate.write(Data(Self.gradleInit.utf8), to: initScript)

        let command = RunConfigurations.gradleCommand(in: target.directory)
        let tool = command[0]
        let prefix = Array(command.dropFirst())
        var args = prefix + ["-I", WorkspacePaths.display(initScript), "--console=plain", "--no-configuration-cache", "--no-build-cache",
                             "-Dchillit.results=\(WorkspacePaths.display(results))", "-Dchillit.selection=\(WorkspacePaths.display(selection))",
                             "-Dchillit.coverage=\(action.measuresCoverage ? WorkspacePaths.display(covered) : "")", "test"]
        if action.isDiscovery { args.append("--test-dry-run") }
        else if case .runFilter(let pattern) = action, !pattern.isEmpty { args += ["--tests", "*\(pattern)*"] }
        let result = try run(tool, args)
        if action.measuresCoverage {
            let sources = WorkspaceFileIndex.build(root: target.directory).entries.map(\.url)
            coverage = try reports(in: covered, extension: "xml").reduce(into: TestCoverage()) { try $0.merge(.jacoco($1, files: sources)) }
        }
        var tests: [TestCaseResult] = []
        for folder in (try? FileManager.default.contentsOfDirectory(at: results, includingPropertiesForKeys: nil)) ?? [] {
            let scope = folder.lastPathComponent.removingPercentEncoding ?? folder.lastPathComponent
            for url in try reports(in: folder, extension: "xml") {
                tests += try TestReportParser.junit(url, kind: .gradle, scope: scope, discovery: action.isDiscovery)
            }
        }
        return report(tests, output: result)
    }

    private static let gradleInit = """
    import groovy.json.JsonSlurper
    import java.net.URLEncoder

    def resultRoot = new File(System.getProperty('chillit.results'))
    def selection = new JsonSlurper().parse(new File(System.getProperty('chillit.selection')))

    def coverageRoot = System.getProperty('chillit.coverage')
    if (coverageRoot) {
        allprojects { project ->
            project.plugins.withId('java') { project.pluginManager.apply('jacoco') }
        }
    }

    gradle.projectsEvaluated {
        if (coverageRoot) {
            gradle.rootProject.allprojects { project ->
                def report = project.tasks.findByName('jacocoTestReport')
                def tests = project.tasks.findByName('test')
                if (report && tests) {
                    report.reports.xml.required.set(true)
                    report.reports.xml.outputLocation.set(new File(coverageRoot, URLEncoder.encode(project.path, 'UTF-8') + '.xml'))
                    tests.finalizedBy(report)
                }
            }
        }
        gradle.rootProject.allprojects { project ->
            project.tasks.withType(org.gradle.api.tasks.testing.Test).configureEach { task ->
                def folder = URLEncoder.encode(task.path, 'UTF-8').replace('+', '%20')
                task.reports.junitXml.required.set(true)
                task.reports.junitXml.outputLocation.set(new File(resultRoot, folder))
                if (!selection.isEmpty()) {
                    def selected = selection[task.path]
                    if (selected == null) {
                        task.enabled = false
                    } else {
                        task.filter.setIncludePatterns(selected as String[])
                    }
                }
            }
        }
    }
    """

    mutating func ctest(_ action: TestAction) throws -> TestRunReport {
        let fm = FileManager.default
        let root = target.directory
        let rootIsBuild = fm.fileExists(atPath: root.appendingPathComponent("CTestTestfile.cmake").path)
        let build = rootIsBuild ? root : root.appendingPathComponent("build", isDirectory: true)
        let cache = build.appendingPathComponent("CMakeCache.txt")
        if !rootIsBuild && !fm.fileExists(atPath: cache.path) {
            let configure = try run("cmake", ["-S", WorkspacePaths.display(root), "-B", WorkspacePaths.display(build)])
            guard configure.succeeded else { return report(output: configure) }
        }
        if fm.fileExists(atPath: cache.path) {
            let compile = try run("cmake", ["--build", WorkspacePaths.display(build), "--config", "Debug"])
            guard compile.succeeded else { return report(output: compile) }
        }

        let prefix = ["--test-dir", WorkspacePaths.display(build), "-C", "Debug"]
        let listing = try run("ctest", prefix + ["--show-only=json-v1"])
        guard listing.succeeded else { return report(output: listing) }
        let source = (try? FileIOGate.read(cache)).flatMap { data in
            String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
                .first(where: { $0.hasPrefix("CMAKE_HOME_DIRECTORY:INTERNAL=") })
                .map { URL(fileURLWithPath: String($0.dropFirst("CMAKE_HOME_DIRECTORY:INTERNAL=".count))) }
        } ?? root
        let discovered = TestReportParser.ctestList(listing.stdoutText, source: source)
        if action.isDiscovery { return report(discovered, output: listing) }

        let junit = scratch.appendingPathComponent("ctest.xml")
        var args = prefix + ["--output-on-failure", "--output-junit", WorkspacePaths.display(junit)]
        if case .runFilter(let pattern) = action, !pattern.isEmpty {
            args += ["-R", NSRegularExpression.escapedPattern(for: pattern)]
        } else if let filter = exactRegex(selectors(action).compactMap(\.selector), capturing: true) {
            args += ["-R", filter]
        }
        let result = try run("ctest", args)
        let tests = try TestReportParser.junit(junit, kind: .ctest, collection: discovered)
        return report(tests, output: result)
    }

    private func reports(in folder: URL, extension suffix: String) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == suffix }.sorted { $0.path < $1.path }
    }
}
