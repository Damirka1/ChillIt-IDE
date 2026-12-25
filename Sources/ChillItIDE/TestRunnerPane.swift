import AlloyApp
import ChillItCore
import Foundation

final class TestRunnerPane: Widget {
    var onCollapse: () -> Void = {}
    var onAction: (TestTarget, TestAction) -> Void = { _, _ in }
    var onOpenSource: (TestTarget, TestSourceLocation) -> Void = { _, _ in }
    var onFindCause: (TestTarget, TestCaseResult) -> Void = { _, _ in }
    /// Asks for the changes that broke a test; the point is below the button.
    var onShowChange: (TestTarget, TestHistory.Change, CGPoint) -> Void = { _, _, _ in }
    /// The AI Assistant is on, so a failed test can be given to the agent.
    var findsCauses = true { didSet { if findsCauses != oldValue { setNeedsLayout() } } }

    private struct State {
        var tests: [TestCaseResult] = []
        var output = ""
        var error: String?
        var collected = false
        var coverage: TestCoverage?
        /// What changed since a failed test passed.
        var changes: [TestCaseResult.ID: TestHistory.Change] = [:]
    }

    private struct SuiteID: Hashable {
        let scope: String
        let name: String
    }

    private let renderer: TextRenderer
    private let title: Label
    private let status: Label
    private let summary: Label
    private let singleTarget: Label
    private let tree: TreeViewWidget
    private let details: CodeEditorWidget
    private let discover: PrimaryButton
    private let runAll: PrimaryButton
    private let cover: PrimaryButton
    /// Coverage came or went: the editor shows it.
    var onCoverage: () -> Void = {}
    var onOpenFile: (URL) -> Void = { _ in }
    var coverage: TestCoverage? { state.coverage }
    private struct CoverageID: Hashable { let path: String }
    private let rerunFailed: PrimaryButton
    private let runOutput: PrimaryButton
    private let openSource: PrimaryButton
    /// Above the output of a failed test.
    private let findCause: PrimaryButton
    private let whatChanged: PrimaryButton
    private let changeNote: Label
    private let collapse = IconButton(.minus, side: 24, iconSize: 14, accessibility: L("Hide Test Runner")) {}
    private let headerDivider = Surface(.divider)
    private let detailsDivider = Surface(.divider)
    private let detailsPlaceholder: Label
    private var picker: Picker?
    private var targets: [TestTarget] = []
    private var target: TestTarget?
    private var states: [TestTarget: State] = [:]
    private var pending: (id: UUID, target: TestTarget, action: TestAction)?
    private var selectedTest: TestCaseResult?
    private var workspaceAvailable = false
    private var isIndexing = false

    init(renderer: TextRenderer) {
        self.renderer = renderer
        title = Label(renderer, L("Test Runner"), size: 13)
        summary = Label(renderer, "", size: 12, role: .muted)
        singleTarget = Label(renderer, "", size: 12, role: .secondary)
        status = Label(renderer, L("Open a project to find tests"), size: 12, role: .muted)
        tree = TreeViewWidget(textRenderer: renderer, rowHeight: 24)
        ChillIcons.shared.style(tree)
        details = CodeEditorWidget(textRenderer: renderer, text: "")
        detailsPlaceholder = Label(renderer, L("Select a test to see its result and output"), size: 12, role: .muted)
        details.gutterWidth = 4
        discover = PrimaryButton(renderer, title: L("Discover"), style: .secondary) {}
        runAll = PrimaryButton(renderer, title: L("Run All")) {}
        cover = PrimaryButton(renderer, title: L("With Coverage"), style: .secondary) {}
        rerunFailed = PrimaryButton(renderer, title: L("Rerun Failed"), style: .secondary) {}
        runOutput = PrimaryButton(renderer, title: L("Run Output"), style: .secondary) {}
        openSource = PrimaryButton(renderer, title: L("Go to Source"), style: .secondary) {}
        findCause = PrimaryButton(renderer, title: L("Find the Cause with AI")) {}
        whatChanged = PrimaryButton(renderer, title: L("What Changed"), style: .secondary) {}
        changeNote = Label(renderer, "", size: 12, role: .secondary)
        changeNote.isHitTestVisible = false
        super.init()
        clipsToBounds = true
        tree.fontSize = 12
        tree.isPanelFocused = true
        details.isEditable = false
        details.showsLineNumbers = false
        details.showIndentGuides = false
        details.rightMarginColumn = nil
        details.wrapsLines = true
        details.fontSize = 12
        details.lineHeight = 18
        details.backgroundCornerRadius = 0
        details.highlighter = { line, theme in [TextSpan(line, color: ChillPalette.of(theme).text)] }
        for item in [title, summary, singleTarget, status, tree, details, discover, runAll, cover, rerunFailed, runOutput, openSource,
                     findCause, whatChanged, changeNote, collapse, headerDivider, detailsDivider, detailsPlaceholder] as [Widget] {
            addChild(item)
        }
        collapse.onPress = { [weak self] in self?.onCollapse() }
        discover.onPress = { [weak self] in self?.request(.discover) }
        runAll.onPress = { [weak self] in self?.request(.runAll) }
        cover.onPress = { [weak self] in
            guard let self, let target else { return }
            guard state.coverage != nil else { return request(.runAllWithCoverage) }
            states[target]?.coverage = nil
            updateView()
            onCoverage()
        }
        rerunFailed.onPress = { [weak self] in
            guard let self else { return }
            self.request(.rerun(self.state.tests))
        }
        runOutput.onPress = { [weak self] in self?.showRunOutput() }
        openSource.onPress = { [weak self] in
            guard let self, let target = self.target, let location = self.selectedTest?.location else { return }
            self.onOpenSource(target, location)
        }
        findCause.onPress = { [weak self] in
            guard let self, let target = self.target, let test = self.selectedTest else { return }
            self.onFindCause(target, test)
        }
        whatChanged.onPress = { [weak self] in
            guard let self, let target = self.target, let test = self.selectedTest, let change = self.change(of: test) else { return }
            let place = self.whatChanged.absoluteFrame
            self.onShowChange(target, change, CGPoint(x: place.minX, y: place.maxY + 4))
        }
        tree.onActivate = { [weak self] id in
            guard let self else { return }
            if let file = id.base as? CoverageID {
                if file.path.isEmpty { self.tree.toggleExpanded(id) } else { self.onOpenFile(URL(fileURLWithPath: file.path)) }
            } else if let suite = id.base as? SuiteID {
                self.tree.toggleExpanded(AnyHashable(suite))
            } else if let test = id.base as? TestCaseResult.ID {
                self.selectTest(self.state.tests.first { $0.id == test })
            }
        }
        updateView()
    }

    private var state: State { target.flatMap { states[$0] } ?? State() }

    var allResults: [TestCaseResult] { states.values.flatMap(\.tests) }
    var availableTargets: [TestTarget] { targets }
    var activeTarget: TestTarget? { target }
    /// The tests of the shown target.
    var results: [TestCaseResult] { state.tests }

    /// What changed since a failed test of the shown target passed.
    func change(of test: TestCaseResult) -> TestHistory.Change? { test.status == .failed ? state.changes[test.id] : nil }

    func showChanges(_ changes: [TestCaseResult.ID: TestHistory.Change], in target: TestTarget) {
        guard let own = ownTarget(for: target) else { return }
        states[own, default: State()].changes.merge(changes) { $1 }
        setNeedsLayout()
    }

    /// The agent knows the project by its real path, which can be written in another way.
    private func ownTarget(for target: TestTarget) -> TestTarget? { targets.first { $0.kind == target.kind && $0.project == target.project } }

    /// Tests somebody else ran, such as the agent.
    func adopt(_ report: TestRunReport, of action: TestAction, on target: TestTarget) {
        guard let own = ownTarget(for: target), pending?.target != own else { return }
        apply(.success(report), of: action, to: own)
    }

    func workspaceChanged() {
        workspaceAvailable = true
        isIndexing = true
        pending = nil
        targets = []
        states = [:]
        target = nil
        updatePicker()
        updateView()
    }

    func setTargets(_ targets: [TestTarget]) {
        isIndexing = false
        self.targets = targets
        if target.map({ !targets.contains($0) }) ?? true { target = targets.first }
        updatePicker()
        updateView()
    }

    private func updatePicker() {
        picker?.removeFromParent()
        picker = nil
        singleTarget.string = targets.count == 1 ? (target?.title ?? "") : ""
        guard targets.count > 1 else { return }
        let selected = target.flatMap { targets.firstIndex(of: $0) } ?? 0
        let widget = Picker(textRenderer: renderer, label: "", items: targets.map(\.title), selectedIndex: selected)
        widget.accessibilityLabel = L("Test target")
        widget.clipsToBounds = true
        widget.onChange = { [weak self] index in
            guard let self, self.pending == nil, self.targets.indices.contains(index) else { return }
            self.target = self.targets[index]
            self.updateView()
        }
        picker = widget
        addChild(widget)
    }

    private func request(_ action: TestAction) {
        guard let target, pending == nil else { return }
        onAction(target, action)
    }

    func begin(_ action: TestAction, target: TestTarget) -> UUID {
        let id = UUID()
        pending = (id, target, action)
        updateView()
        return id
    }

    func finish(_ id: UUID, _ result: Result<TestRunReport, any Error>) {
        guard let pending, pending.id == id else { return }
        self.pending = nil
        apply(result, of: pending.action, to: pending.target)
    }

    private func apply(_ result: Result<TestRunReport, any Error>, of action: TestAction, to target: TestTarget) {
        var state = states[target] ?? State()
        switch result {
        case .success(let report):
            state.output = report.output
            state.error = report.error
            for test in report.tests { state.changes[test.id] = nil }
            switch action {
            case .discover:
                if report.error == nil {
                    state.collected = true
                    let prior = Dictionary(uniqueKeysWithValues: state.tests.map { ($0.id, $0) })
                    state.tests = report.tests.map { prior[$0.id] ?? $0 }
                }
            case .runAll, .runAllWithCoverage:
                state.coverage = report.coverage
                state.collected = true
                if report.error == nil || !report.tests.isEmpty { state.tests = report.tests }
            case .rerun, .runFilter:
                state.collected = true
                state.tests = report.mergingRerun(into: state.tests)
            }
        case .failure(let error):
            state.error = error.localizedDescription
        }
        states[target] = state
        updateView()
    }

    private func updateView() {
        let state = self.state
        let active = target != nil && pending == nil
        picker?.isEnabled = pending == nil && targets.count > 1
        discover.isEnabled = active
        runAll.isEnabled = active
        // CTest runs programs that are already built, without the counters.
        cover.isEnabled = active && target?.kind != .ctest
        cover.title = state.coverage == nil ? L("With Coverage") : L("Hide Coverage")
        rerunFailed.isEnabled = active && state.tests.contains { $0.status == .failed && $0.selector != nil }
        runOutput.isEnabled = !state.output.isEmpty || state.error != nil
        openSource.isEnabled = false
        selectedTest = nil
        tree.selectedID = nil
        rebuildTree()
        if let pending {
            switch pending.action {
            case .discover: status.string = L("Discovering tests…")
            case .runAll, .runAllWithCoverage, .rerun, .runFilter: status.string = L("Running tests…")
            }
        } else if let error = state.error {
            status.string = error
        } else if isIndexing {
            status.string = L("Finding test targets…")
        } else if !workspaceAvailable {
            status.string = L("Open a project to find tests")
        } else if target == nil {
            status.string = L("No supported test targets found")
        } else if state.tests.isEmpty {
            status.string = state.collected ? L("No tests found") : L("Discover tests or run the whole target")
        } else {
            status.string = ""
        }
        let grouped = Dictionary(grouping: state.tests, by: \.status)
        summary.string = [TestCaseResult.Status.passed, .failed, .skipped, .notRun].compactMap { value in
            grouped[value].map { Self.name(value) + ": \($0.count)" }
        }.joined(separator: " · ")
        if let firstFailure = state.tests.first(where: { $0.status == .failed }), state.error == nil {
            tree.selectedID = AnyHashable(firstFailure.id)
            selectTest(firstFailure)
        } else {
            showRunOutput()
        }
        setNeedsLayout()
    }

    private func rebuildTree() {
        let palette = ChillPalette.of(theme)
        let groups = Dictionary(grouping: state.tests) { SuiteID(scope: $0.id.scope, name: $0.suite) }
        let repeated = Dictionary(grouping: groups.keys, by: \.name)
        tree.nodes = groups.keys.sorted {
            $0.name == $1.name ? $0.scope < $1.scope : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }.map { suite in
            let name = (repeated[suite.name]?.count ?? 0) > 1
                ? suite.name + " · " + URL(fileURLWithPath: suite.scope).lastPathComponent : suite.name
            let tests = groups[suite, default: []].map { test in
                let icon: IconSymbol
                let color: SIMD4<Float>
                switch test.status {
                case .passed: (icon, color) = (.check, palette.success)
                case .failed: (icon, color) = (.error, palette.danger)
                case .skipped: (icon, color) = (.minus, palette.warning)
                case .notRun: (icon, color) = (.file, palette.textMuted)
                }
                let suffix = test.duration.map { "  ·  " + Self.duration($0) } ?? ""
                return TreeViewWidget.Node(id: test.id, title: test.name + suffix, icon: icon, iconColor: color)
            }
            return TreeViewWidget.Node(id: suite, title: name, children: tests)
        }
        guard let coverage = state.coverage, let target else { return }
        var files: [(path: String, name: String, share: Double)] = []
        for (path, lines) in coverage.files {
            let name = WorkspacePaths.relative(URL(fileURLWithPath: path), to: target.directory) ?? path
            files.append((path, name, TestCoverage.share(lines)))
        }
        files.sort { $0.share == $1.share ? $0.name < $1.name : $0.share < $1.share }
        let nodes = files.map { file -> TreeViewWidget.Node in
            let color = file.share >= 0.8 ? palette.success : file.share >= 0.5 ? palette.warning : palette.danger
            return TreeViewWidget.Node(id: CoverageID(path: file.path), title: Self.percent(file.share) + "  " + file.name, icon: .file, iconColor: color)
        }
        tree.nodes.insert(TreeViewWidget.Node(id: CoverageID(path: ""), title: L("Coverage \(Self.percent(coverage.share))"), children: nodes), at: 0)
    }

    private func selectTest(_ test: TestCaseResult?) {
        guard let test else { return }
        selectedTest = test
        openSource.isEnabled = test.location != nil
        var lines = [test.suite + " / " + test.name, Self.name(test.status)]
        if let duration = test.duration { lines[1] += " · " + Self.duration(duration) }
        if let location = test.location { lines.append("\(location.path):\(location.line)") }
        if !test.output.isEmpty { lines += ["", test.output] }
        showDetails(lines.joined(separator: "\n"))
    }

    private func showRunOutput() {
        selectedTest = nil
        openSource.isEnabled = false
        showDetails([state.error, state.output.isEmpty ? nil : state.output].compactMap { $0 }.joined(separator: "\n\n"))
    }

    private func showDetails(_ text: String) {
        details.text = text.replacingOccurrences(of: "\r\n", with: "\n")
        let start = CodePosition(line: 0, column: 0)
        details.select(from: start, to: start)
        setNeedsLayout()
    }

    private static func name(_ status: TestCaseResult.Status) -> String {
        switch status {
        case .notRun: L("Not run")
        case .passed: L("Passed")
        case .failed: L("Failed")
        case .skipped: L("Skipped")
        }
    }

    private static func percent(_ share: Double) -> String { "\(Int((share * 100).rounded(.down)))%" }

    private static func duration(_ seconds: TimeInterval) -> String {
        if seconds < 1 { return "\(Int((max(0, seconds) * 1000).rounded())) ms" }
        return String(format: "%.2f s", seconds)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        rebuildTree()
        setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func layoutSubviews() {
        let width = bounds.width
        let column = floor(width * 0.48)
        let header: CGFloat = 72
        let statusHeight: CGFloat = status.string.isEmpty ? 0 : 22
        let titleWidth = ceil(title.width(of: title.string)) + 2
        title.frame = CGRect(x: 10, y: 0, width: titleWidth, height: 35)
        let pickerX = 24 + titleWidth
        let pickerWidth = min(picker == nil ? ceil(singleTarget.width(of: singleTarget.string)) + 2 : 220, max(0, width - pickerX - 40))
        picker?.frame = CGRect(x: pickerX, y: 4, width: pickerWidth, height: 28)
        singleTarget.frame = CGRect(x: pickerX, y: 0, width: pickerWidth, height: 35)
        summary.frame = CGRect(x: pickerX + 14 + pickerWidth, y: 0, width: max(0, width - 54 - pickerX - pickerWidth), height: 35)
        collapse.frame = CGRect(x: width - 32, y: 6, width: 24, height: 24)
        let buttons = [discover, runAll, cover, rerunFailed, runOutput, openSource]
        let gap: CGFloat = 5
        let available = max(0, width - 20 - gap * CGFloat(buttons.count - 1))
        let wanted = buttons.map { ceil($0.sizeThatFits(.zero).width) }
        let scale = min(1, available / max(1, wanted.reduce(0, +)))
        var buttonX: CGFloat = 10
        for (button, wanted) in zip(buttons, wanted) {
            button.frame = CGRect(x: buttonX, y: 37, width: floor(wanted * scale), height: 28)
            buttonX += button.frame.width + gap
        }
        headerDivider.frame = CGRect(x: 0, y: header - 1, width: width, height: 1)
        status.frame = CGRect(x: 10, y: header, width: max(0, width - 20), height: statusHeight)
        let bodyY = header + statusHeight
        let bodyHeight = max(0, bounds.height - bodyY)
        tree.frame = CGRect(x: 0, y: bodyY, width: column, height: bodyHeight)
        detailsDivider.frame = CGRect(x: column, y: bodyY, width: 1, height: bodyHeight)
        let detailsFrame = CGRect(x: column + 1, y: bodyY, width: max(0, width - column - 1), height: bodyHeight)
        // An empty read-only editor showed a lone line number "1"; a hint reads better.
        let isEmpty = details.text.isEmpty
        let barHeight = min(layoutFailureBar(in: detailsFrame), bodyHeight)
        details.frame = isEmpty ? .zero : CGRect(x: detailsFrame.minX, y: detailsFrame.minY + barHeight,
                                                 width: detailsFrame.width, height: detailsFrame.height - barHeight)
        detailsPlaceholder.frame = isEmpty ? CGRect(x: detailsFrame.minX + 14, y: detailsFrame.minY + 10,
                                                    width: max(0, detailsFrame.width - 28), height: 20) : .zero
        for child in children { child.layout() }
    }

    /// The buttons for a failed test and what is known about its last good run. Returns the height it needs.
    private func layoutFailureBar(in area: CGRect) -> CGFloat {
        let failed = selectedTest.flatMap { $0.status == .failed ? $0 : nil }
        let change = failed.flatMap(change(of:))
        var x = area.minX + 8
        for (button, isShown) in [(findCause, findsCauses && failed != nil), (whatChanged, change?.files.isEmpty == false)] {
            let width = min(ceil(button.sizeThatFits(.zero).width), max(0, area.maxX - 8 - x))
            button.frame = isShown && width > 40 ? CGRect(x: x, y: area.minY + 6, width: width, height: 28) : .zero
            if button.frame.width > 0 { x += width + 6 }
        }
        let hasButtons = x > area.minX + 8
        guard let change else {
            changeNote.frame = .zero
            return hasButtons ? 38 : 0
        }
        let summary = change.summary, wanted = ceil(changeNote.width(of: summary)) + 2
        let isBeside = !hasButtons || wanted <= area.maxX - 12 - x - 4
        let left = isBeside && hasButtons ? x + 4 : area.minX + 12, room = max(0, area.maxX - 12 - left)
        changeNote.setString(summary, truncatingTo: room)
        changeNote.frame = CGRect(x: left, y: area.minY + (isBeside ? 6 : 36), width: room, height: isBeside ? 28 : 20)
        return isBeside ? 38 : 60
    }
}
