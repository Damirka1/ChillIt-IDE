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
        /// Tests that the agent ran in the project.
        case agentTests(root: URL, TestTarget, TestAction, TestRunReport)
        /// What changed since these failed tests passed.
        case testChanges(TestTarget, [TestCaseResult.ID: TestHistory.Change])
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
        /// A rebase or the like went on; it holds where it stopped again, nil when it is finished.
        case gitContinued(Result<GitOperation?, any Error>, action: String?)
        case gitLastMessage(String)
        case todosFound(generation: Int, hits: [TextSearchHit], isTruncated: Bool)
        case gitStashes([GitStash])
        case http(UUID, Result<HTTPResponse, any Error>)
        case pulls(URL, Result<[PullRequest], any Error>)
        case pullFiles(Int, Result<[(path: String, diff: String)], any Error>)
        case pullSuggestion(title: String, body: String)
        case pullCreated(Result<String, any Error>)
        case copyMade(UUID, Result<GitCopy, any Error>)
        case copyTaken(UUID, GitCopy, Result<[String], any Error>)
        case copyDropped(GitCopy, Result<Bool, any Error>)
        case copyChanges(UUID, CGPoint, Result<[FileDiff], any Error>)
        case copyProposal(UUID, Result<GitCopyProposal, any Error>)
        /// The copy as it is now and the address of its pull request.
        case copyPublished(UUID, GitCopy, Result<String, any Error>)
        case gitStashApplied(Result<Bool, any Error>)
        case gitRebase(first: GitCommit, isPushed: Bool, Result<[GitRebaseStep], any Error>)
        /// Find-in-files results for the query of request `generation`.
        case filesChanged(folder: URL, FolderWatcher.Change)
        case textSearched(generation: Int, hits: [TextSearchHit], isTruncated: Bool)
        /// The edits of a replacement in files with their preview.
        case replacementPlanned(generation: Int, edit: LSPWorkspaceEdit, plan: [RefactoringFileChange], isTruncated: Bool)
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

    /// Used on the main thread only.
    nonisolated(unsafe) private var watched: (folder: URL, ignored: Set<String>, watcher: FolderWatcher?)?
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
    private let todoGeneration = Atomic<Int>(0)

    /// Runs after every completion, on any thread: the window sleeps until something wakes it.
    let onDelivery = Mutex<(@Sendable () -> Void)?>(nil)

    private func deliver(_ completion: Completion) {
        completions.withLock { $0.append(completion) }
        onDelivery.withLock { $0 }?()
    }

    func readSwiftProducts(_ folder: URL) {
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("Package.swift").path) else { return }
        searchQueue.async {
            let products = RunConfigurations.swiftExecutables(in: folder)
            self.deliver(.swiftProducts(folder: folder, products))
        }
    }

    /// Watches the project folder, the only one at a time, and reports changes as `.filesChanged`.
    func watch(_ root: URL, ignoring ignored: Set<String>) {
        guard watched?.folder != root || watched?.ignored != ignored else { return }
        watched = (root, ignored, FolderWatcher(root, ignoring: ignored) { [weak self] change in
            self?.deliver(.filesChanged(folder: root, change))
        })
    }

    func index(_ root: URL, excluding excluded: Set<String>) {
        let generation = indexGeneration.add(1, ordering: .relaxed).newValue
        searchQueue.async {
            let index = WorkspaceFileIndex.build(root: root, excluding: excluded, includesDotFiles: true) {
                self.indexGeneration.load(ordering: .relaxed) != generation
            }
            guard self.indexGeneration.load(ordering: .relaxed) == generation else { return }
            let targets = TestRunner.detect(in: index)
            let tree = ProjectTreeIndex(index)
            guard self.indexGeneration.load(ordering: .relaxed) == generation else { return }
            self.deliver(.indexed(index, testTargets: targets, tree: tree))
        }
    }

    func runTests(_ action: TestAction, on target: TestTarget, id: UUID, history: TestHistory?) {
        testQueue.async {
            let result = Result { try history?.perform(action, on: target) ?? TestRunner.perform(action, on: target) }
            self.deliver(.tests(id, result))
            guard let history, case .success(let report) = result else { return }
            self.findChanges(of: report.tests, in: target, history: history)
        }
    }

    /// The agent ran tests: its results are shown like those of the user's own runs.
    func showAgentTests(_ report: TestRunReport, of action: TestAction, on target: TestTarget, in root: URL, history: TestHistory?) {
        deliver(.agentTests(root: root, target, action, report))
        guard let history else { return }
        DispatchQueue.global(qos: .utility).async { self.findChanges(of: report.tests, in: target, history: history) }
    }

    private func findChanges(of tests: [TestCaseResult], in target: TestTarget, history: TestHistory) {
        let changes = history.changes(of: tests, in: target)
        if !changes.isEmpty { deliver(.testChanges(target, changes)) }
    }

    func prepareRun(_ config: RunConfiguration, id: UUID) {
        runPreparation.async {
            let result = Result { try DebugPreparation.prepare(config).program }
            self.deliver(.runExecutable(id, result))
        }
    }

    /// Samples the IDE and, when something runs, the launched program's process tree once a second.
    /// Pass nil for `ide` to stop.
    func monitor(ide: UInt32?, app: UInt32?, id: UUID) {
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
                self.deliver(.metrics(id, ideSample, appSample))
            }
            timer = source
            source.resume()
        }
    }

    func nuget(_ action: NuGetAction, in project: URL, id: UUID) {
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
            self.deliver(.nuget(id, result))
        }
    }

    func readXcodeProjects(_ index: WorkspaceFileIndex) {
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
            self.deliver(.xcodeProjects(index.root, configs: configs, errors: errors))
        }
        #endif
    }

    func readNestedProjects(_ index: WorkspaceFileIndex) {
        searchQueue.async {
            let projects = NestedProject.find(in: index)
            self.deliver(.nestedProjects(index.root, projects))
        }
    }

    func readAndroidProjects(_ index: WorkspaceFileIndex) {
        androidQueue.async {
            let configs = AndroidModule.runConfigurations(for: AndroidModule.find(in: index), in: index.root)
            self.deliver(.androidProjects(index.root, configs: configs))
        }
    }

    func readAndroidDevices(project: URL?) {
        androidQueue.async {
            let devices = AndroidSDK.locate(project: project).map(AndroidDevice.list)
            self.deliver(.androidDevices(devices))
        }
    }

    /// Finds TODO and FIXME comments; a newer call cancels this one. Returns its generation.
    func findTodos(in index: WorkspaceFileIndex, openTexts: [String: String]) -> Int {
        let generation = todoGeneration.add(1, ordering: .relaxed).newValue
        searchQueue.async {
            let isStale = { self.todoGeneration.load(ordering: .relaxed) != generation }
            guard !isStale(), let matcher = try? TextMatcher(#"\b(TODO|FIXME)\b"#, TextSearchOptions(caseSensitive: true, isRegex: true)) else { return }
            let result = WorkspaceTextSearch.search(matcher, in: index, openTexts: openTexts, isCancelled: isStale)
            if !isStale() { self.deliver(.todosFound(generation: generation, hits: result.hits, isTruncated: result.isTruncated)) }
        }
        return generation
    }

    /// Starts a text search; a newer call cancels this one. Returns its generation.
    @discardableResult
    func searchText(_ matcher: TextMatcher, in index: WorkspaceFileIndex, openTexts: [String: String]) -> Int {
        let generation = searchGeneration.add(1, ordering: .relaxed).newValue
        searchQueue.async {
            let isStale = { self.searchGeneration.load(ordering: .relaxed) != generation }
            guard !isStale() else { return }
            let result = WorkspaceTextSearch.search(matcher, in: index, openTexts: openTexts, isCancelled: isStale)
            guard !isStale() else { return }
            self.deliver(.textSearched(generation: generation, hits: result.hits, isTruncated: result.isTruncated))
        }
        return generation
    }

    /// Prepares a replacement in files; cancelled like a search. Nothing is written yet.
    func planReplacement(_ matcher: TextMatcher, with replacement: String, in index: WorkspaceFileIndex,
                         openTexts: [String: String]) -> Int {
        let generation = searchGeneration.add(1, ordering: .relaxed).newValue
        searchQueue.async {
            let isStale = { self.searchGeneration.load(ordering: .relaxed) != generation }
            guard !isStale() else { return }
            let result = WorkspaceTextSearch.replace(matcher, with: replacement, in: index, openTexts: openTexts, isCancelled: isStale)
            guard !isStale() else { return }
            let plan = result.isTruncated ? [] : RefactoringPlan.build(edit: result.edit, openTexts: openTexts)
            self.deliver(.replacementPlanned(generation: generation, edit: result.edit, plan: plan, isTruncated: result.isTruncated))
        }
        return generation
    }

    func open(_ url: URL, request: Int, largeFileThresholdBytes: Int64? = nil) {
        queue.async {
            let result = Result {
                try WorkspaceFiles.open(url, includeHidden: true, largeFileThresholdBytes: largeFileThresholdBytes)
            }
            self.deliver(.opened(request, result))
        }
    }

    func openForRestore(_ url: URL, largeFileThresholdBytes: Int64? = nil) {
        queue.async {
            let result = Result {
                try WorkspaceFiles.open(url, largeFileThresholdBytes: largeFileThresholdBytes)
            }
            self.deliver(.restored(url, result))
        }
    }

    func checkDisk(_ documents: [(id: String, document: WorkspaceDocument)]) {
        guard !documents.isEmpty else { return }
        queue.async {
            let changes = documents.map { (id: $0.id, change: $0.document.diskChange()) }
            self.deliver(.diskChecked(changes))
        }
    }

    // Git runs on the file queue so its processes never start while a file is open.

    func gitRefresh(_ folder: URL) {
        queue.async {
            let result = Result { () throws -> GitSnapshot? in
                guard let client = GitClient.repository(containing: folder) else { return nil }
                return try client.snapshot()
            }
            self.deliver(.gitState(folder: folder, result))
        }
    }

    func gitDiff(_ root: URL, path: String) {
        queue.async {
            let result = Result { try GitClient(root: root).diff(path) }
            self.deliver(.gitDiff(path: path, result))
        }
    }

    func gitHistory(_ folder: URL, id: UUID, branch: String?, search: String, path: String? = nil, offset: Int) {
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
            self.deliver(.gitHistory(id, result))
        }
    }

    func gitCommitFiles(_ root: URL, id: UUID, commit: GitCommit) {
        readCommit(in: root, id: id) { client in
            .gitCommitFiles(id, Result { try client.commitFiles(commit) })
        }
    }

    func gitCommitDiff(_ root: URL, id: UUID, commit: GitCommit, file: GitCommitFile?) {
        readCommit(in: root, id: id) { client in
            .gitCommitDiff(id, Result { try client.commitDiff(commit, file: file) })
        }
    }

    private func readCommit(in root: URL, id: UUID,
                            _ read: @escaping @Sendable (GitClient) -> Completion) {
        latestCommit.withLock { $0 = id }
        commitQueue.async {
            guard self.latestCommit.withLock({ $0 == id }) else { return }
            let result = read(GitClient(root: root))
            guard self.latestCommit.withLock({ $0 == id }) else { return }
            self.deliver(result)
        }
    }

    func git(_ root: URL, action: String, _ body: @escaping @Sendable (GitClient) throws -> Void) {
        queue.async {
            let result = Result { try body(GitClient(root: root)) }
            self.deliver(.gitDone(action: action, result))
        }
    }

    /// A cherry-pick, revert or rebase, which may stop at conflicts.
    func gitRewrite(_ root: URL, action: String, _ body: @escaping @Sendable (GitClient) throws -> GitOperation?) {
        queue.async { self.deliver(.gitContinued(Result { try body(GitClient(root: root)) }, action: action)) }
    }

    func makeCopy(of root: URL, for chat: UUID, in folder: URL, branch: String?, task: Int?) {
        queue.async { self.deliver(.copyMade(chat, Result { try GitClient(root: root).makeCopy(for: chat, in: folder, branch: branch, task: task) })) }
    }

    func readChanges(of copy: GitCopy, in chat: UUID, at point: CGPoint) {
        DispatchQueue.global(qos: .userInitiated).async { self.deliver(.copyChanges(chat, point, Result { try GitClient.changes(of: copy) })) }
    }

    func readProposal(of copy: GitCopy, in chat: UUID) {
        DispatchQueue.global(qos: .userInitiated).async { self.deliver(.copyProposal(chat, Result { try GitClient.proposal(of: copy) })) }
    }

    /// Runs the project's commit hooks and talks to GitHub, so it must not hold the queue of files.
    func publish(_ copy: GitCopy, in chat: UUID, title: String, body: String, isDraft: Bool, into target: String?) {
        DispatchQueue.global(qos: .userInitiated).async {
            var copy = copy
            let result = Result { try GitClient.publish(&copy, title: title, body: body, isDraft: isDraft, into: target) }
            self.deliver(.copyPublished(chat, copy, result))
        }
    }

    /// Talks to GitHub, so it must not hold the queue of files.
    func pulls(_ root: URL, _ body: @escaping @Sendable (GitHubCLI) -> Completion) {
        DispatchQueue.global(qos: .userInitiated).async { self.deliver(body(GitHubCLI(root: root))) }
    }

    func sendRequest(_ id: UUID, _ send: @escaping @Sendable () async throws -> HTTPResponse) -> Task<Void, Never> {
        Task.detached {
            do { self.deliver(.http(id, .success(try await send()))) } catch { self.deliver(.http(id, .failure(error))) }
        }
    }

    func takeCopy(_ copy: GitCopy, of chat: UUID) {
        queue.async {
            var copy = copy
            let result = Result { try GitClient.bring(&copy) }
            self.deliver(.copyTaken(chat, copy, result))
        }
    }

    func dropCopy(_ copy: GitCopy, after running: Task<Void, Never>?) {
        Task.detached {
            await running?.value
            self.queue.async { self.deliver(.copyDropped(copy, Result { try GitClient.remove(copy) })) }
        }
    }

    /// Reads something for the interface; an error shows nothing.
    func gitRead(_ root: URL, _ body: @escaping @Sendable (GitClient) throws -> Completion) {
        queue.async { if let result = try? body(GitClient(root: root)) { self.deliver(result) } }
    }

    /// On the file queue like `git`, so files saved just before are on disk.
    func gitContinue(_ root: URL, skipping: Bool) {
        queue.async {
            let client = GitClient(root: root)
            self.deliver(.gitContinued(Result { try skipping ? client.skipCommit() : client.continueOperation() }, action: nil))
        }
    }

    func gitRemote(_ root: URL, action: String,
                   _ body: @escaping @Sendable (GitClient) throws -> Void) {
        gitRemoteQueue.async {
            let result = Result { try body(GitClient(root: root)) }
            self.deliver(.gitDone(action: action, result))
        }
    }

    func gitPull(_ root: URL, strategy: GitPullStrategy) {
        gitRemoteQueue.async {
            let result = Result { try GitClient(root: root).pull(strategy: strategy) }
            self.deliver(.gitPull(root: root, result))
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
            self.deliver(.listed(url, result, asRoot: asRoot))
        }
    }

    func save(_ document: WorkspaceDocument, id: String, text: String, recreating: Bool, lineEnding: String? = nil) {
        queue.async {
            let result = Result { try document.save(text, recreating: recreating, lineEnding: lineEnding) }
            self.deliver(.saved(id, result))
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
