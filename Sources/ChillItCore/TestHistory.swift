import Foundation
import Synchronization

/// The code at every run of the tests, so a failed test can say what changed since it last passed.
/// It is kept in a Git repository of its own outside the project: it needs no commits, works in folders without Git and
/// changes nothing in the project.
public final class TestHistory: Sendable {
    /// What changed between the last run a test passed in and the first one it failed in.
    public struct Change: Sendable, Equatable {
        public let passed: Date
        public let failed: Date
        /// Empty: the test passed and failed with the same code.
        public let files: [File]
    }

    public struct File: Sendable, Equatable {
        public let path: String
        public let diff: String
        public let added: Int
        public let removed: Int
    }

    private struct Log: Codable {
        struct Run: Codable { var date: Date, tree: String }
        /// Runs by number. `failed` is the first failure after `passed`: later edits did not break the test.
        struct Marks: Codable { var passed: Int, failed: Int? = nil }
        var next = 1
        var runs: [Int: Run] = [:]
        var tests: [String: Marks] = [:]
        var packed: Date?
    }

    private final class Snapshot: @unchecked Sendable { var tree: String? }

    static let maxFiles = 20_000
    static let maxFileBytes = 2 * 1024 * 1024
    static let maxTotalBytes = 300 * 1024 * 1024
    static let maxAge: TimeInterval = 30 * 86_400

    private let project: URL
    private let folder: URL
    private var repository: URL { folder.appendingPathComponent("code.git", isDirectory: true) }
    private var logFile: URL { folder.appendingPathComponent("tests.json") }
    /// One thing at a time: a question after a run is answered with that run in it.
    let queue = DispatchQueue(label: "ChillIt.testHistory", qos: .utility)

    public static var defaultFolder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("ChillItIDE/TestHistory", isDirectory: true)
    }

    init(project: URL, in store: URL) {
        self.project = project.standardizedFileURL.resolvingSymlinksInPath()
        folder = store.appendingPathComponent(Self.name(of: self.project), isDirectory: true)
    }

    private static let shared = Mutex<[String: TestHistory]>([:])

    /// The history of a project, the same one for everybody who asks.
    public static func of(_ project: URL, in store: URL = defaultFolder) -> TestHistory {
        let made = TestHistory(project: project, in: store)
        return shared.withLock { all in
            if all.isEmpty { made.queue.async { removeOldProjects(in: store) } }
            if let known = all[made.folder.path] { return known }
            all[made.folder.path] = made
            return made
        }
    }

    private static func name(of project: URL) -> String {
        var path = WorkspacePaths.display(project)
        #if os(Windows)
        path = path.lowercased()
        #endif
        var hash = SHA256Hash()
        hash.update(path.utf8)
        return project.lastPathComponent.filter { $0.isLetter || $0.isNumber } + "-" + hash.hex().prefix(16)
    }

    static func removeOldProjects(in store: URL, now: Date = Date()) {
        let folders = (try? FileManager.default.contentsOfDirectory(at: store, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            let log = folder.appendingPathComponent("tests.json")
            guard let used = (try? log.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  now.timeIntervalSince(used) > maxAge else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: - Runs

    /// Runs the tests and remembers the code they ran with. It is read while they start, so they do not wait for it.
    public func perform(_ action: TestAction, on target: TestTarget, onStart: ((Process) -> Void)? = nil) throws -> TestRunReport {
        guard !action.isDiscovery else { return try TestRunner.perform(action, on: target, onStart: onStart) }
        let date = Date(), code = Snapshot()
        queue.async { code.tree = self.snapshot() }
        let report = try TestRunner.perform(action, on: target, onStart: onStart)
        queue.async { if let tree = code.tree { self.record(report.tests, of: target, tree: tree, at: date) } }
        return report
    }

    private static func key(_ test: TestCaseResult, _ target: TestTarget) -> String {
        [target.title, test.id.scope, test.suite, test.name].joined(separator: "\u{1F}")
    }

    func record(_ tests: [TestCaseResult], of target: TestTarget, tree: String, at date: Date) {
        var log = readLog()
        let run = log.next
        var isUsed = false
        for test in tests {
            let key = Self.key(test, target)
            switch test.status {
            case .passed:
                log.tests[key] = Log.Marks(passed: run)
                isUsed = true
            case .failed where log.tests[key] != nil && log.tests[key]?.failed == nil:
                log.tests[key]?.failed = run
                isUsed = true
            default: break
            }
        }
        guard isUsed else { return }
        log.next += 1
        log.runs[run] = Log.Run(date: date, tree: tree)
        let oldest = date.addingTimeInterval(-Self.maxAge)
        log.tests = log.tests.filter { log.runs[$0.value.passed].map { $0.date > oldest } == true }
        let kept = Set(log.tests.values.flatMap { [$0.passed, $0.failed].compactMap(\.self) })
        log.runs = log.runs.filter { kept.contains($0.key) }
        let isDue = log.packed.map { date.timeIntervalSince($0) > 86_400 } ?? true
        if isDue { log.packed = date }
        // Written before packing: that may take a while, and the IDE can close meanwhile.
        guard let data = try? JSONEncoder().encode(log), (try? FileIOGate.write(data, to: logFile, options: .atomic)) != nil else { return }
        if isDue { pack(log) }
    }

    private func readLog() -> Log {
        (try? FileIOGate.read(logFile)).flatMap { try? JSONDecoder().decode(Log.self, from: $0) } ?? Log()
    }

    // MARK: - Changes

    /// What broke the failed ones of these tests, for those that passed before. Waits for the last run to be recorded.
    public func changes(of tests: [TestCaseResult], in target: TestTarget) -> [TestCaseResult.ID: Change] {
        queue.sync {
            let log = readLog()
            var found: [TestCaseResult.ID: Change] = [:]
            // Tests that broke together have the same changes.
            var known: [[Int]: Change] = [:]
            for test in tests where test.status == .failed {
                guard let marks = log.tests[Self.key(test, target)], let failed = marks.failed,
                      let before = log.runs[marks.passed], let after = log.runs[failed] else { continue }
                let pair = [marks.passed, failed]
                if known[pair] == nil {
                    guard known.count < 20, let files = files(from: before.tree, to: after.tree) else { continue }
                    known[pair] = Change(passed: before.date, failed: after.date, files: files)
                }
                found[test.id] = known[pair]
            }
            return found
        }
    }

    private func files(from old: String, to new: String) -> [File]? {
        guard old != new else { return [] }
        guard let output = git(["diff", "--no-color", "--no-ext-diff", "--no-textconv", "-M", "--src-prefix=a/", "--dst-prefix=b/", old, new, "--"]) else { return nil }
        return GitHubCLI.split(String(decoding: output, as: UTF8.self)).map { file in
            let parsed = ParsedDiff.parse(file.diff)
            return File(path: file.path, diff: file.diff, added: parsed.addedCount, removed: parsed.removedCount)
        }
    }

    // MARK: - Code

    /// Stores the project's files; returns the id of the tree. Nil when Git is missing or the project is too large.
    func snapshot() -> String? {
        guard prepare(), let listed = git(["ls-files", "-z", "--modified", "--deleted", "--others", "--exclude-standard"]) else { return nil }
        // A repository inside the project is listed as a folder.
        let paths = Set(String(decoding: listed, as: UTF8.self).split(separator: "\0").map(String.init)).filter { !$0.hasSuffix("/") }
        guard paths.count <= Self.maxFiles else { return nil }
        var total = 0
        let kept = paths.sorted().filter { path in
            let size = (try? project.appendingPathComponent(path).resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size <= Self.maxFileBytes else { return false }
            total += size
            return true
        }
        guard total <= Self.maxTotalBytes else { return nil }
        var attempts = 60
        add(kept[...], attempts: &attempts)
        return git(["write-tree"]).map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// One file that cannot be read, such as an open database, makes Git refuse all of them: it is looked for and left out.
    private func add(_ paths: ArraySlice<String>, attempts: inout Int) {
        guard !paths.isEmpty, attempts > 0 else { return }
        attempts -= 1
        if git(["update-index", "--add", "--remove", "-z", "--stdin"], input: Data(paths.map { $0 + "\0" }.joined().utf8)) != nil || paths.count == 1 { return }
        let middle = paths.startIndex + paths.count / 2
        add(paths[..<middle], attempts: &attempts)
        add(paths[middle...], attempts: &attempts)
    }

    private func prepare() -> Bool {
        let info = repository.appendingPathComponent("info", isDirectory: true)
        if !FileManager.default.fileExists(atPath: repository.appendingPathComponent("HEAD").path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard (try? ProcessRunner.run("git", ["init", "-q", "--bare", WorkspacePaths.display(repository)], in: folder))?.succeeded == true else { return false }
            try? FileManager.default.createDirectory(at: info, withIntermediateDirectories: true)
            // The bytes as they are: no line ends changed and no filter programs of the project started.
            try? FileIOGate.write(Data("* -text -filter -ident -working-tree-encoding\n".utf8), to: info.appendingPathComponent("attributes"))
        }
        // Caches and keys. A project that has its own list knows better whether `build` holds results or scripts.
        let names = WorkspaceFileIndex.skippedFolders
            .subtracting(FileManager.default.fileExists(atPath: project.appendingPathComponent(".gitignore").path) ? ["bin", "obj", "build"] : [])
        let ignored = (names.sorted().map { $0 + "/" } + [".pytest_cache/", ".mypy_cache/", ".env", ".env.*", "*.pem", "*.key", "*.pfx"]).joined(separator: "\n") + "\n"
        let list = info.appendingPathComponent("exclude")
        if (try? FileIOGate.read(list)) != Data(ignored.utf8) { try? FileIOGate.write(Data(ignored.utf8), to: list) }
        return true
    }

    private static let settings = ["core.quotepath=off", "core.autocrlf=false", "core.safecrlf=false", "core.fsmonitor=false", "core.filemode=false",
                                   "core.longpaths=true", "core.looseCompression=1", "core.hooksPath=/dev/null", "gc.auto=0", "advice.addEmbeddedRepo=false"]

    private func git(_ arguments: [String], input: Data? = nil) -> Data? {
        let output = try? ProcessRunner.run("git", Self.settings.flatMap { ["-c", $0] } + arguments, in: project, input: input, environment: [
            "GIT_DIR": WorkspacePaths.display(repository), "GIT_WORK_TREE": WorkspacePaths.display(project), "GIT_LITERAL_PATHSPECS": "1"
        ])
        return output?.succeeded == true ? output?.stdout : nil
    }

    /// Drops the code no test needs any more and packs the rest.
    private func pack(_ log: Log) {
        let prefix = "refs/runs/"
        guard let known = git(["for-each-ref", "--format=%(refname)", prefix]) else { return }
        let old = Set(String(decoding: known, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init))
        let new = Dictionary(uniqueKeysWithValues: log.runs.map { (prefix + String($0.key), $0.value.tree) })
        let commands = old.subtracting(new.keys).sorted().map { "delete \($0)\n" } + new.map { "update \($0.key) \($0.value)\n" }
        if !commands.isEmpty, git(["update-ref", "--stdin"], input: Data(commands.joined().utf8)) == nil { return }
        // Another window may be storing a run right now.
        _ = git(["gc", "--quiet", "--prune=1.hour.ago"])
    }
}

extension TestHistory.Change {
    /// One line about it for the user.
    public var summary: String {
        let when = Localization.moment(passed)
        guard !files.isEmpty else { return L("Passed \(when) with the same code: it is unstable or depends on more than the code.") }
        return L("Passed \(when). Then \(files.count) file\(files.count == 1 ? "" : "s") changed and it failed.")
    }

    /// The diffs one after another, cut to `limit` characters.
    public func text(limit: Int) -> String {
        var text = ""
        for file in files {
            guard text.count + file.diff.count <= limit else {
                text += text.isEmpty ? String(file.diff.prefix(limit)) + "\n…\n" : "… " + file.path + " +\(file.added) -\(file.removed)\n"
                continue
            }
            text += file.diff
        }
        return text
    }
}
