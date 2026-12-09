import AlloyApp
import ChillItCore
import Foundation

final class NuGetPane: Widget {
    var onCollapse: () -> Void = {}
    var onAction: (URL, WorkspaceIO.NuGetAction) -> Void = { _, _ in }

    private let renderer: TextRenderer
    private let title: Label
    private let status: Label
    private let selection: Label
    private let query: TextField
    private let version: TextField
    private let packages: TreeViewWidget
    private let output: CodeEditorWidget
    private let installedButton: PrimaryButton
    private let restore: PrimaryButton
    private let applyPackage: PrimaryButton
    private let remove: PrimaryButton
    private let searchButton = IconButton(.search, side: 26, iconSize: 14, accessibility: "Search NuGet") {}
    private let collapse = IconButton(.minus, side: 24, iconSize: 14, accessibility: "Hide NuGet") {}
    private let divider = Surface(.divider)
    private let columnDivider = Surface(.divider)
    private var projectPicker: Picker?
    private var projects: [URL] = []
    private var names: [String] = []
    private var project: URL?
    private var installed: NuGetProjectState?
    private var visiblePackages: [NuGetPackage] = []
    private var selectedPackage: NuGetPackage?
    private var isSearching = false
    private var waitingForIndex = false
    private var pending: (id: UUID, action: WorkspaceIO.NuGetAction)?
    private var lastOutput = ""

    init(renderer: TextRenderer) {
        self.renderer = renderer
        title = Label(renderer, "NuGet", size: 13)
        status = Label(renderer, "Open a .NET project", size: 12, role: .muted)
        selection = Label(renderer, "", size: 12)
        query = TextField(textRenderer: renderer, placeholder: "Search NuGet packages…")
        version = TextField(textRenderer: renderer, placeholder: "Latest stable or version")
        packages = TreeViewWidget(textRenderer: renderer, rowHeight: 24)
        output = CodeEditorWidget(textRenderer: renderer, text: "")
        installedButton = PrimaryButton(renderer, title: "Installed") {}
        restore = PrimaryButton(renderer, title: "Restore") {}
        applyPackage = PrimaryButton(renderer, title: "Install") {}
        remove = PrimaryButton(renderer, title: "Remove") {}
        super.init()
        clipsToBounds = true
        query.fontSize = 12
        version.fontSize = 12
        packages.fontSize = 12
        packages.isPanelFocused = true
        output.isEditable = false
        output.showIndentGuides = false
        output.wrapsLines = true
        output.rightMarginColumn = nil
        output.fontSize = 12
        output.lineHeight = 18
        output.backgroundCornerRadius = 0
        output.highlighter = { line, theme in [TextSpan(line, color: ChillPalette.of(theme).text)] }
        for widget in [title, status, selection, query, version, packages, output, installedButton, restore, applyPackage,
                       remove, searchButton, collapse, divider, columnDivider] as [Widget] { addChild(widget) }
        collapse.onPress = { [weak self] in self?.onCollapse() }
        searchButton.onPress = { [weak self] in self?.search() }
        query.onSubmit = { [weak self] _ in self?.search() }
        installedButton.onPress = { [weak self] in self?.showInstalled(refresh: true) }
        restore.onPress = { [weak self] in self?.request(.restore) }
        applyPackage.onPress = { [weak self] in
            guard let self, let package = self.selectedPackage else { return }
            self.request(.add(package.id, self.version.text))
        }
        remove.onPress = { [weak self] in
            guard let self, let package = self.selectedPackage else { return }
            self.request(.remove(package.id))
        }
        packages.onActivate = { [weak self] id in
            guard let self, let index = id.base as? Int, self.visiblePackages.indices.contains(index) else { return }
            self.select(self.visiblePackages[index])
        }
        updateControls()
    }

    func workspaceChanged() {
        waitingForIndex = true
        pending = nil
        projects = []
        names = []
        project = nil
        projectPicker?.removeFromParent()
        projectPicker = nil
        installed = nil
        lastOutput = ""
        query.text = ""
        replacePackages([])
        status.string = "Finding .NET projects…"
    }

    func setProjects(_ urls: [URL], relativeTo folder: URL, visible: Bool) {
        waitingForIndex = false
        guard urls != projects else {
            if urls.isEmpty { status.string = "No .csproj files found" }
            return
        }
        projects = urls
        names = urls.map { WorkspacePaths.relative($0, to: folder) ?? $0.lastPathComponent }
        projectPicker?.removeFromParent()
        projectPicker = nil
        project = urls.first
        if !urls.isEmpty {
            let picker = Picker(textRenderer: renderer, label: "", items: names)
            picker.accessibilityLabel = "NuGet project"
            picker.clipsToBounds = true
            picker.onChange = { [weak self, weak picker] index in
                guard let self, let picker, self.projectPicker === picker,
                      self.pending == nil, self.projects.indices.contains(index) else { return }
                self.project = self.projects[index]
                self.installed = nil
                self.lastOutput = ""
                self.replacePackages([])
                self.showInstalled(refresh: true)
            }
            projectPicker = picker
            addChild(picker)
        }
        status.string = project == nil ? "No .csproj files found" : "Browse installed packages or search"
        if visible { opened() }
        updateControls()
    }

    func opened() {
        if installed == nil && !waitingForIndex { showInstalled(refresh: true) }
    }

    private func search() {
        let text = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        request(.search(text))
    }

    private func request(_ action: WorkspaceIO.NuGetAction) {
        guard let project, pending == nil else { return }
        onAction(project, action)
    }

    func begin(_ action: WorkspaceIO.NuGetAction) -> UUID {
        let id = UUID()
        pending = (id, action)
        switch action {
        case .installed: status.string = "Reading package references…"
        case .search: status.string = "Searching NuGet…"
        case .add: status.string = "Applying package version…"
        case .remove: status.string = "Removing package reference…"
        case .restore: status.string = "Restoring packages…"
        }
        updateControls()
        return id
    }

    /// Returns true when an operation may have edited project files.
    func finish(_ id: UUID, _ result: Result<WorkspaceIO.NuGetResult, any Error>) -> Bool {
        guard let pending, pending.id == id else { return false }
        self.pending = nil
        switch result {
        case .success(.installed(let state, let message)):
            installed = state
            lastOutput = message ?? ""
            showInstalled(refresh: false)
        case .success(.search(let results)):
            isSearching = true
            lastOutput = ""
            status.string = results.isEmpty ? "No packages found" : "\(results.count) search results"
            replacePackages(results)
        case .failure(let error):
            status.string = "NuGet command failed"
            lastOutput = error.localizedDescription
            showOutput(lastOutput)
        }
        updateControls()
        return pending.action.mutatesProject
    }

    private func showInstalled(refresh: Bool) {
        isSearching = false
        if let installed {
            let shared = installed.usesCentralVersions ? " · Central versions" : ""
            status.string = "\(installed.packages.count) installed" + shared
        }
        replacePackages(installed?.packages ?? [])
        if refresh { request(.installed) }
    }

    private func replacePackages(_ rows: [NuGetPackage]) {
        visiblePackages = rows
        packages.nodes = rows.enumerated().map { index, item in
            let label = item.version.isEmpty ? item.id : item.id + "  ·  " + item.version
            return TreeViewWidget.Node(id: index, title: label)
        }
        packages.selectedID = nil
        selectedPackage = nil
        selection.string = ""
        version.text = ""
        showOutput(lastOutput)
        updateControls()
    }

    private func select(_ package: NuGetPackage) {
        selectedPackage = package
        selection.string = package.id
        version.text = isSearching ? package.version : ""
        var lines: [String] = []
        if let source = package.source { lines.append("Feed · " + source) }
        if !package.version.isEmpty { lines.append((isSearching ? "Available · " : "Requested · ") + package.version) }
        if installed?.usesCentralVersions == true { lines.append("Versions are shared via Directory.Packages.props") }
        showOutput(lines.joined(separator: "\n"))
        updateControls()
    }

    private func showOutput(_ text: String) {
        output.text = String(text.suffix(60_000)).replacingOccurrences(of: "\r\n", with: "\n")
        let start = CodePosition(line: 0, column: 0)
        output.select(from: start, to: start)
    }

    private func updateControls() {
        let enabled = pending == nil && project != nil
        let existing = selectedPackage.map { chosen in
            installed?.packages.contains { $0.id.caseInsensitiveCompare(chosen.id) == .orderedSame } == true
        } ?? false
        applyPackage.title = existing ? "Update" : "Install"
        applyPackage.isEnabled = enabled && selectedPackage != nil
        remove.isEnabled = enabled && existing
        version.isEnabled = applyPackage.isEnabled
        restore.isEnabled = enabled
        installedButton.isEnabled = enabled
        projectPicker?.isEnabled = enabled
        searchButton.isEnabled = enabled
        query.isEnabled = enabled
        setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func layoutSubviews() {
        let width = bounds.width
        let header: CGFloat = 72
        let bodyWidth = max(0, floor(width * 0.44))
        let available = max(0, width - 225)
        let pickerWidth = min(240, available)
        title.frame = CGRect(x: 10, y: 0, width: 55, height: 35)
        projectPicker?.frame = CGRect(x: 69, y: 4, width: pickerWidth, height: 28)
        restore.frame = CGRect(x: max(72, width - 140), y: 4, width: 100, height: 28)
        collapse.frame = CGRect(x: width - 32, y: 6, width: 24, height: 24)
        let fieldWidth = min(260, max(0, width - 160))
        query.frame = CGRect(x: 10, y: 36, width: fieldWidth, height: 29)
        searchButton.frame = CGRect(x: 14 + fieldWidth, y: 37, width: 26, height: 26)
        installedButton.frame = CGRect(x: 44 + fieldWidth, y: 36, width: 100, height: 28)
        status.frame = CGRect(x: 153 + fieldWidth, y: 37, width: max(0, width - 165 - fieldWidth), height: 28)
        divider.frame = CGRect(x: 0, y: header - 1, width: width, height: 1)
        packages.frame = CGRect(x: 0, y: header, width: bodyWidth, height: max(0, bounds.height - header))
        columnDivider.frame = CGRect(x: bodyWidth, y: header, width: 1, height: max(0, bounds.height - header))
        let contentX = bodyWidth + 10
        let contentWidth = max(0, width - contentX - 10)
        let actionWidth = min(92, floor(contentWidth / 3))
        if selectedPackage != nil {
            selection.frame = CGRect(x: contentX, y: header + 4, width: contentWidth, height: 21)
            version.frame = CGRect(x: contentX, y: header + 29, width: max(0, contentWidth - actionWidth * 2 - 10), height: 27)
            applyPackage.frame = CGRect(x: width - 15 - 2 * actionWidth, y: header + 29, width: actionWidth, height: 27)
            remove.frame = CGRect(x: width - 10 - actionWidth, y: header + 29, width: actionWidth, height: 27)
        } else {
            for widget in [selection, version, applyPackage, remove] as [Widget] { widget.frame = .zero }
        }
        let outputY = header + (selectedPackage == nil ? 0 : 60)
        output.frame = CGRect(x: bodyWidth + 1, y: outputY, width: max(0, width - bodyWidth - 1),
                              height: max(0, bounds.height - outputY))
        for child in children { child.layout() }
    }
}
