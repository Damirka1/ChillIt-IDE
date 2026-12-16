import ChillItCore
import Dispatch
import Foundation
import Synchronization

final class WorkspaceIO: Sendable {
    enum Completion: Sendable {
        case opened(Int, Result<WorkspaceItem, any Error>)
        /// A folder's entries for the project tree; `asRoot` makes it the workspace folder.
        case listed(URL, Result<[WorkspaceEntry], any Error>, asRoot: Bool)
        case saved(String, Result<WorkspaceDocument, any Error>)
        case indexed(WorkspaceFileIndex, testTargets: [TestTarget], tree: ProjectTreeIndex)
        case tests(UUID, Result<TestRunReport, any Error>)
        case runExecutable(UUID, Result<URL, any Error>)
        /// The IDE process, and the launched program with all of its child processes.
        case metrics(UUID, ProcessMetrics?, ProcessTreeMetrics?)
        case nuget(UUID, Result<NuGetResult, any Error>)
        case xcodeProjects(URL, configs: [RunConfiguration], errors: [String])
        case nestedProjects(URL, [NestedProject])
        case androidProjects(URL, configs: [RunConfiguration])
        /// Phones, emulators and virtual devices; nil without an Android SDK.
        case androidDevices([AndroidDevice]?)
        /// Executable products of the Swift package in `folder` (empty when none).
        case swiftProducts(folder: URL, [String])
        /// A file reopened from the saved session.
        case restored(URL, Result<WorkspaceItem, any Error>)
        /// Open documents compared with their files on disk.
        case diskChecked([(id: String, change: WorkspaceDocument.DiskChange)])
        /// Repository state for `folder`; nil when the folder is not in a repository.
        case gitState(folder: URL, Result<GitSnapshot?, any Error>)
        case gitDiff(path: String, Result<String, any Error>)
        case gitHistory(UUID, Result<GitHistory?, any Error>)
        case gitCommitFiles(UUID, Result<[GitCommitFile], any Error>)
        case gitCommitDiff(UUID, Result<String, any Error>)
        /// A git command finished; `action` names it for messages.
        case gitDone(action: String, Result<Void, any Error>)
        /// A git pull finished (may report `.diverged` when `--ff-only` cannot fast-forward).
        case gitPull(root: URL, Result<GitPullOutcome, any Error>)
        /// Find-in-files results for the query of request `generation`.
        case textSearched(generation: Int, query: String, hits: [TextSearchHit], isTruncated: Bool)
    }

    struct GitHistory: Sendable {
        let root: URL
        let branches: [String]
        let branch: String?
        let offset: Int
        let page: GitHistoryPage
    }

    enum NuGetAction: Sendable {
        case installed, search(String), add(String, String?), remove(String), restore

        var mutatesProject: Bool {
            switch self {
            case .add, .remove: true
            default: false
            }
        }
    }

    enum NuGetResult: Sendable {
        case installed(NuGetProjectState, message: String?)
        case search([NuGetPackage])
    }

    private let queue = DispatchQueue(label: "ChillItIDE.workspace")
    /// Indexing and searching run apart from file reads and saves so they never delay them.
    private let searchQueue = DispatchQueue(label: "ChillItIDE.search")
    private let testQueue = DispatchQueue(label: "ChillItIDE.tests")
    private let runPreparation = DispatchQueue(label: "ChillItIDE.runPreparation")
    private let metricsQueue = DispatchQueue(label: "ChillItIDE.metrics")
    private let metricsTimer = Mutex<DispatchSourceTimer?>(nil)
    private let packagesQueue = DispatchQueue(label: "ChillItIDE.packages")
    #if os(macOS)
    private let xcodeQueue = DispatchQueue(label: "ChillItIDE.xcodeProjects")
    #endif
    private let androidQueue = DispatchQueue(label: "ChillItIDE.android")
    private let historyQueue = DispatchQueue(label: "ChillItIDE.gitHistory")
    private let commitQueue = DispatchQueue(label: "ChillItIDE.gitCommit")
    private let gitRemoteQueue = DispatchQueue(label: "ChillItIDE.gitRemote")
    private let latestHistory = Mutex<UUID?>(nil)
    private let latestCommit = Mutex<UUID?>(nil)
    private let completions = Mutex<[Completion]>([])
    private let indexGeneration = Atomic<Int>(0)
    private let searchGeneration = Atomic<Int>(0)

    func readSwiftProducts(_ folder: URL) {
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("Package.swift").path) else { return }
        searchQueue.async {
            let products = RunConfigurations.swiftExecutables(in: folder)
            self.completions.withLock { $0.append(.swiftProducts(folder: folder, products)) }
        }
    }

    func index(_ root: URL, excluding excluded: Set<String>, wake: @escaping @Sendable () -> Void) {
        let generation = indexGeneration.add(1, ordering: .relaxed).newValue
        searchQueue.async {
            let index = WorkspaceFileIndex.build(root: root, excluding: excluded) {
                self.indexGeneration.load(ordering: .relaxed) != generation
            }
            guard self.indexGeneration.load(ordering: .relaxed) == generation else { return }
            let targets = TestRunner.detect(in: index)
            let tree = ProjectTreeIndex(index)
            guard self.indexGeneration.load(ordering: .relaxed) == generation else { return }
            self.completions.withLock { $0.append(.indexed(index, testTargets: targets, tree: tree)) }
            wake()
        }
    }

    func runTests(_ action: TestAction, on target: TestTarget, id: UUID, wake: @escaping @Sendable () -> Void) {
        testQueue.async {
            let result = Result { try TestRunner.perform(action, on: target) }
            self.completions.withLock { $0.append(.tests(id, result)) }
            wake()
        }
    }

    func prepareRun(_ config: RunConfiguration, id: UUID, wake: @escaping @Sendable () -> Void) {
        runPreparation.async {
            let result = Result { try DebugPreparation.prepare(config).program }
            self.completions.withLock { $0.append(.runExecutable(id, result)) }
            wake()
        }
    }

    /// Samples the IDE and, when something runs, the launched program's process tree once a second.
    /// Pass nil for `ide` to stop.
    func monitor(ide: UInt32?, app: UInt32?, id: UUID, wake: @escaping @Sendable () -> Void) {
        metricsTimer.withLock { timer in
            timer?.cancel()
            timer = nil
            guard let ide else { return }
            let samplers = Mutex((ide: ProcessSampler(pid: ide), app: app.map(ProcessTreeSampler.init(root:))))
            let source = DispatchSource.makeTimerSource(queue: metricsQueue)
            source.schedule(deadline: .now(), repeating: .seconds(1), leeway: .milliseconds(160))
            source.setEventHandler { [weak self] in
                guard let self else { return }
                let (ideSample, appSample) = samplers.withLock { value in
                    (value.ide.sample(), value.app?.sample())
                }
                self.completions.withLock { $0.append(.metrics(id, ideSample, appSample)) }
                wake()
            }
            timer = source
            source.resume()
        }
    }

    func nuget(_ action: NuGetAction, in project: URL, id: UUID, wake: @escaping @Sendable () -> Void) {
        packagesQueue.async {
            let client = NuGetClient(project: project)
            let result = Result { () throws -> NuGetResult in
                let output: String?
                switch action {
                case .installed: output = nil
                case .search(let query): return .search(try client.search(query))
                case .add(let name, let version): output = try client.addOrUpdate(name, version: version)
                case .remove(let name): output = try client.remove(name)
                case .restore: output = try client.restore()
                }
                return .installed(try client.installed(), message: output)
            }
            self.completions.withLock { $0.append(.nuget(id, result)) }
            wake()
        }
    }

    func readXcodeProjects(_ index: WorkspaceFileIndex, wake: @escaping @Sendable () -> Void) {
        #if os(macOS)
        let projects = XcodeProject.locations(in: index)
        guard !projects.isEmpty else { return }
        xcodeQueue.async {
            var configs: [RunConfiguration] = []
            var errors: [String] = []
            for project in projects {
                do { configs += try XcodeProject.read(project).runConfigurations }
                catch { errors.append(error.localizedDescription) }
            }
            self.completions.withLock { $0.append(.xcodeProjects(index.root, configs: configs, errors: errors)) }
            wake()
        }
        #endif
    }

    func readNestedProjects(_ index: WorkspaceFileIndex, wake: @escaping @Sendable () -> Void) {
        searchQueue.async {
            let projects = NestedProject.find(in: index)
            self.completions.withLock { $0.append(.nestedProjects(index.root, projects)) }
            wake()
        }
    }

    func readAndroidProjects(_ index: WorkspaceFileIndex, wake: @escaping @Sendable () -> Void) {
        androidQueue.async {
            let configs = AndroidModule.runConfigurations(for: AndroidModule.find(in: index), in: index.root)
            self.completions.withLock { $0.append(.androidProjects(index.root, configs: configs)) }
            wake()
        }
    }

    func readAndroidDevices(project: URL?, wake: @escaping @Sendable () -> Void) {
        androidQueue.async {
            let devices = AndroidSDK.locate(project: project).map(AndroidDevice.list)
            self.completions.withLock { $0.append(.androidDevices(devices)) }
            wake()
        }
    }

    /// Starts a text search; a newer call cancels this one. Returns its generation.
    @discardableResult
    func searchText(_ query: String, caseSensitive: Bool, in index: WorkspaceFileIndex) -> Int {
        let generation = searchGeneration.add(1, ordering: .relaxed).newValue
        searchQueue.async {
            let isStale = { self.searchGeneration.load(ordering: .relaxed) != generation }
            guard !isStale() else { return }
            let result = WorkspaceTextSearch.search(query, in: index, caseSensitive: caseSensitive, isCancelled: isStale)
            guard !isStale() else { return }
            self.completions.withLock {
                $0.append(.textSearched(generation: generation, query: query, hits: result.hits,
                                        isTruncated: result.isTruncated))
            }
        }
        return generation
    }

    func open(_ url: URL, request: Int, largeFileThresholdBytes: Int64? = nil) {
        queue.async {
            let result = Result {
                try WorkspaceFiles.open(url, includeHidden: true, largeFileThresholdBytes: largeFileThresholdBytes)
            }
            self.completions.withLock { $0.append(.opened(request, result)) }
        }
    }

    func openForRestore(_ url: URL, largeFileThresholdBytes: Int64? = nil) {
        queue.async {
            let result = Result {
                try WorkspaceFiles.open(url, largeFileThresholdBytes: largeFileThresholdBytes)
            }
            self.completions.withLock { $0.append(.restored(url, result)) }
        }
    }

    func checkDisk(_ documents: [(id: String, document: WorkspaceDocument)]) {
        guard !documents.isEmpty else { return }
        queue.async {
            let changes = documents.map { (id: $0.id, change: $0.document.diskChange()) }
            self.completions.withLock { $0.append(.diskChecked(changes)) }
        }
    }

    // Git runs on the file queue so its processes never start while a file is open.

    func gitRefresh(_ folder: URL) {
        queue.async {
            let result = Result { () throws -> GitSnapshot? in
                guard let client = GitClient.repository(containing: folder) else { return nil }
                return try client.snapshot()
            }
            self.completions.withLock { $0.append(.gitState(folder: folder, result)) }
        }
    }

    func gitDiff(_ root: URL, path: String) {
        queue.async {
            let result = Result { try GitClient(root: root).diff(path) }
            self.completions.withLock { $0.append(.gitDiff(path: path, result)) }
        }
    }

    func gitHistory(_ folder: URL, id: UUID, branch: String?, search: String, path: String? = nil, offset: Int,
                    wake: @escaping @Sendable () -> Void) {
        latestHistory.withLock { $0 = id }
        historyQueue.async {
            guard self.latestHistory.withLock({ $0 == id }) else { return }
            let result = Result { () throws -> GitHistory? in
                guard let client = GitClient.repository(containing: folder) else { return nil }
                let branches = try client.historyBranches()
                let selected = branch.flatMap { branches.contains($0) ? $0 : nil }
                let pageOffset = selected == branch ? offset : 0
                let page = try client.history(branch: selected, search: search, path: path, offset: pageOffset)
                return GitHistory(root: client.root, branches: branches, branch: selected, offset: pageOffset, page: page)
            }
            guard self.latestHistory.withLock({ $0 == id }) else { return }
            self.completions.withLock { $0.append(.gitHistory(id, result)) }
            wake()
        }
    }

    func gitCommitFiles(_ root: URL, id: UUID, commit: GitCommit, wake: @escaping @Sendable () -> Void) {
        readCommit(in: root, id: id, wake: wake) { client in
            .gitCommitFiles(id, Result { try client.commitFiles(commit) })
        }
    }

    func gitCommitDiff(_ root: URL, id: UUID, commit: GitCommit, file: GitCommitFile?,
                       wake: @escaping @Sendable () -> Void) {
        readCommit(in: root, id: id, wake: wake) { client in
            .gitCommitDiff(id, Result { try client.commitDiff(commit, file: file) })
        }
    }

    private func readCommit(in root: URL, id: UUID, wake: @escaping @Sendable () -> Void,
                            _ read: @escaping @Sendable (GitClient) -> Completion) {
        latestCommit.withLock { $0 = id }
        commitQueue.async {
            guard self.latestCommit.withLock({ $0 == id }) else { return }
            let result = read(GitClient(root: root))
            guard self.latestCommit.withLock({ $0 == id }) else { return }
            self.completions.withLock { $0.append(result) }
            wake()
        }
    }

    func git(_ root: URL, action: String, _ body: @escaping @Sendable (GitClient) throws -> Void) {
        queue.async {
            let result = Result { try body(GitClient(root: root)) }
            self.completions.withLock { $0.append(.gitDone(action: action, result)) }
        }
    }

    func gitRemote(_ root: URL, action: String, wake: @escaping @Sendable () -> Void,
                   _ body: @escaping @Sendable (GitClient) throws -> Void) {
        gitRemoteQueue.async {
            let result = Result { try body(GitClient(root: root)) }
            self.completions.withLock { $0.append(.gitDone(action: action, result)) }
            wake()
        }
    }

    func gitPull(_ root: URL, strategy: GitPullStrategy, wake: @escaping @Sendable () -> Void) {
        gitRemoteQueue.async {
            let result = Result { try GitClient(root: root).pull(strategy: strategy) }
            self.completions.withLock { $0.append(.gitPull(root: root, result)) }
            wake()
        }
    }

    func list(_ url: URL, asRoot: Bool) {
        queue.async {
            let result = Result { () throws -> [WorkspaceEntry] in
                guard case .directory(_, let entries) = try WorkspaceFiles.open(url, includeHidden: true) else {
                    throw WorkspaceFileError.unsupportedItem
                }
                return entries
            }
            self.completions.withLock { $0.append(.listed(url, result, asRoot: asRoot)) }
        }
    }

    func save(_ document: WorkspaceDocument, id: String, text: String) {
        queue.async {
            let result = Result { try document.save(text) }
            self.completions.withLock { $0.append(.saved(id, result)) }
        }
    }

    func drain() -> [Completion] {
        completions.withLock {
            let results = $0
            $0 = []
            return results
        }
    }
}
