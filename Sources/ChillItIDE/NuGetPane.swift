import AlloyApp
import ChillItCore
import Foundation

/// NuGet tool window: the project's installed packages or search results on the left, the
/// selected package with version and actions on the right.
final class NuGetPane: Widget {
    var onCollapse: () -> Void = {}
    var onAction: (URL, WorkspaceIO.NuGetAction) -> Void = { _, _ in }

    private enum Tab { case installed, browse }

    private let renderer: TextRenderer
    private let title: Label
    private let tabs: PaneTabs
    private let status: Label
    private let query: TextField
    private let searchButton = IconButton(.search, side: 26, iconSize: 14, accessibility: L("Search NuGet")) {}
    private let restore: PrimaryButton
    private let collapse = IconButton(.minus, side: 24, iconSize: 14, accessibility: L("Hide NuGet")) {}
    private let headerDivider = Surface(.divider)
    private let columnDivider = Surface(.divider)
    private let list: VirtualListWidget
    private let emptyList: Label

    // Details
    private let placeholder: Label
    private let packageName: Label
    private let packageSource: Label
    private let versionCaption: Label
    private let version: TextField
    private let applyPackage: PrimaryButton
    private let remove: PrimaryButton
    private let note: Label
    private let outputCaption: Label
    private let output: CodeEditorWidget

    private var projectPicker: Picker?
    private var projects: [URL] = []
    private var names: [String] = []
    private var project: URL?
    private var installed: NuGetProjectState?
    private var tab: Tab = .installed
    private var searchResults: [NuGetPackage] = []
    private var visiblePackages: [NuGetPackage] = []
    private var selectedPackage: NuGetPackage?
    private var waitingForIndex = false
    private var pending: (id: UUID, action: WorkspaceIO.NuGetAction)?
    private var lastOutput = ""

    init(renderer: TextRenderer) {
        self.renderer = renderer
        let semibold = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        title = Label(semibold, "NuGet", size: 13)
        tabs = PaneTabs(renderer: renderer, titles: [L("Installed"), L("Browse")])
        status = Label(renderer, L("Open a .NET project"), size: 12, role: .muted)
        query = TextField(textRenderer: renderer, placeholder: L("Search packages on nuget.org…"))
        restore = PrimaryButton(renderer, title: L("Restore"), style: .secondary) {}
        list = VirtualListWidget(itemCount: 0, rowHeight: 26, rowSpacing: 0) { _ in Widget() }
        emptyList = Label(renderer, "", size: 12, role: .muted)
        placeholder = Label(renderer, L("Select a package to see its versions and actions"), size: 12, role: .muted)
        packageName = Label(semibold, "", size: 15)
        packageSource = Label(renderer, "", size: 12, role: .secondary)
        versionCaption = Label(renderer, L("Version"), size: 12, role: .secondary)
        version = TextField(textRenderer: renderer, placeholder: L("Latest stable"))
        applyPackage = PrimaryButton(renderer, title: L("Install")) {}
        remove = PrimaryButton(renderer, title: L("Remove"), style: .secondary) {}
        note = Label(renderer, "", size: 11, role: .muted)
        outputCaption = Label(renderer, L("Output"), size: 11, role: .muted)
        output = CodeEditorWidget(textRenderer: renderer, text: "")
        super.init()
        clipsToBounds = true
        query.fontSize = 12
        version.fontSize = 12
        output.isEditable = false
        output.showsLineNumbers = false
        output.showIndentGuides = false
        output.wrapsLines = true
        output.rightMarginColumn = nil
        output.fontSize = 12
        output.lineHeight = 18
        output.backgroundCornerRadius = 6
        output.highlighter = { line, theme in [TextSpan(line, color: ChillPalette.of(theme).textSecondary)] }
        for widget in [title, tabs, status, query, searchButton, restore, collapse, headerDivider, columnDivider, list,
                       emptyList, placeholder, packageName, packageSource, versionCaption, version, applyPackage, remove,
                       note, outputCaption, output] as [Widget] { addChild(widget) }
        collapse.onPress = { [weak self] in self?.onCollapse() }
        searchButton.onPress = { [weak self] in self?.search() }
        query.onSubmit = { [weak self] _ in self?.search() }
        tabs.onSelect = { [weak self] index in self?.switchTo(index == 0 ? .installed : .browse) }
        restore.onPress = { [weak self] in self?.request(.restore) }
        applyPackage.onPress = { [weak self] in
            guard let self, let package = self.selectedPackage else { return }
            self.request(.add(package.id, self.version.text))
        }
        remove.onPress = { [weak self] in
            guard let self, let package = self.selectedPackage else { return }
            self.request(.remove(package.id))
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
        searchResults = []
        lastOutput = ""
        query.text = ""
        replacePackages([])
        status.string = L("Finding .NET projects…")
    }

    func setProjects(_ urls: [URL], relativeTo folder: URL, visible: Bool) {
        waitingForIndex = false
        guard urls != projects else {
            if urls.isEmpty { status.string = L("No .csproj files found") }
            return
        }
        projects = urls
        names = urls.map { WorkspacePaths.relative($0, to: folder) ?? $0.lastPathComponent }
        projectPicker?.removeFromParent()
        projectPicker = nil
        project = urls.first
        if !urls.isEmpty {
            let picker = Picker(textRenderer: renderer, label: "", items: names)
            picker.accessibilityLabel = L("NuGet project")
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
        status.string = project == nil ? L("No .csproj files found") : ""
        if visible { opened() }
        updateControls()
    }

    func opened() {
        if installed == nil && !waitingForIndex { showInstalled(refresh: true) }
    }

    private func switchTo(_ next: Tab) {
        tab = next
        tabs.selectedIndex = next == .installed ? 0 : 1
        if next == .installed {
            showInstalled(refresh: installed == nil)
        } else {
            replacePackages(searchResults)
            status.string = searchResults.isEmpty ? "" : L("\(searchResults.count) result\(searchResults.count == 1 ? "" : "s")")
            if searchResults.isEmpty { emptyList.string = L("Type a package name and press Enter") }
        }
    }

    private func search() {
        let text = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        tab = .browse
        tabs.selectedIndex = 1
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
        case .installed: status.string = L("Reading package references…")
        case .search: status.string = L("Searching nuget.org…")
        case .add: status.string = L("Applying package version…")
        case .remove: status.string = L("Removing package reference…")
        case .restore: status.string = L("Restoring packages…")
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
            if tab == .installed { showInstalled(refresh: false) } else { updateDetails() }
        case .success(.search(let results)):
            searchResults = results
            lastOutput = ""
            if tab == .browse {
                status.string = results.isEmpty ? L("No packages found") : L("\(results.count) result\(results.count == 1 ? "" : "s")")
                emptyList.string = L("No packages found")
                replacePackages(results)
            }
        case .failure(let error):
            status.string = L("NuGet command failed")
            lastOutput = error.localizedDescription
            updateDetails()
        }
        updateControls()
        if case .success(.installed(_, .some)) = result { return true }
        return false
    }

    private func showInstalled(refresh: Bool) {
        if let installed {
            let shared = installed.usesCentralVersions ? L(" · central versions") : ""
            status.string = L("\(installed.packages.count) installed") + shared
        }
        emptyList.string = installed == nil ? "" : L("No package references")
        replacePackages(installed?.packages ?? [])
        if refresh { request(.installed) }
    }

    private func installedVersion(of id: String) -> String? {
        installed?.packages.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }?.version
    }

    private func replacePackages(_ rows: [NuGetPackage]) {
        visiblePackages = rows
        if let chosen = selectedPackage, !rows.contains(where: { $0.id == chosen.id }) { selectedPackage = nil }
        reloadRows()
        updateDetails()
        updateControls()
    }

    private func reloadRows() {
        let rows = visiblePackages
        let selectedID = selectedPackage?.id
        list.reloadData(itemCount: rows.count) { [weak self] index in
            guard let self, rows.indices.contains(index) else { return Widget() }
            let item = rows[index]
            let installedVersion = self.tab == .browse ? self.installedVersion(of: item.id) : nil
            let row = NuGetPackageRow(renderer: self.renderer, name: item.id, version: item.version,
                                      badge: installedVersion.map { L("installed \($0)") },
                                      isSelected: item.id == selectedID)
            row.onTap = { [weak self] in self?.select(item) }
            return row
        }
        setNeedsLayout()
    }

    private func select(_ package: NuGetPackage) {
        selectedPackage = package
        version.text = tab == .browse ? package.version : ""
        reloadRows()
        updateDetails()
        updateControls()
    }

    private func updateDetails() {
        if let package = selectedPackage {
            packageName.string = package.id
            var facts: [String] = []
            if let current = installedVersion(of: package.id) { facts.append(L("Installed ") + (current.isEmpty ? L("(version from props)") : current)) }
            if tab == .browse, !package.version.isEmpty { facts.append(L("Latest ") + package.version) }
            if let source = package.source { facts.append(source) }
            packageSource.string = facts.joined(separator: "  ·  ")
            note.string = installed?.usesCentralVersions == true ? L("Versions are shared via Directory.Packages.props") : ""
        }
        output.text = String(lastOutput.suffix(60_000)).replacingOccurrences(of: "\r\n", with: "\n")
        let start = CodePosition(line: 0, column: 0)
        output.select(from: start, to: start)
        setNeedsLayout()
    }

    private func updateControls() {
        let enabled = pending == nil && project != nil
        let existing = selectedPackage.map { installedVersion(of: $0.id) != nil } ?? false
        applyPackage.title = existing ? L("Update") : L("Install")
        applyPackage.isEnabled = enabled && selectedPackage != nil
        remove.isEnabled = enabled && existing
        version.isEnabled = applyPackage.isEnabled
        restore.isEnabled = enabled
        tabs.isEnabled = enabled
        projectPicker?.isEnabled = enabled
        searchButton.isEnabled = enabled
        query.isEnabled = enabled
        setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func layoutSubviews() {
        let width = bounds.width
        let pad: CGFloat = 12

        // Row 1: title, project, Restore, collapse.
        let titleW = ceil(title.layoutSize(CGSize(width: 120, height: 36)).width)
        title.frame = CGRect(x: pad, y: 0, width: titleW, height: 36)
        collapse.frame = CGRect(x: width - 32, y: 6, width: 24, height: 24)
        let restoreW = restore.sizeThatFits(.zero).width
        restore.frame = CGRect(x: collapse.frame.minX - 8 - restoreW, y: 4, width: restoreW, height: 28)
        let pickerX = title.frame.maxX + 12
        let pickerW = min(320, max(0, restore.frame.minX - 12 - pickerX))
        projectPicker?.frame = CGRect(x: pickerX, y: 4, width: pickerW, height: 28)

        // Row 2: tabs, search, status.
        let rowY: CGFloat = 38
        let tabsW = tabs.sizeThatFits(.zero).width
        tabs.frame = CGRect(x: pad - 4, y: rowY, width: tabsW, height: 30)
        let queryX = tabs.frame.maxX + 12
        let queryW = min(320, max(0, width - queryX - 180))
        query.frame = CGRect(x: queryX, y: rowY + 1, width: queryW, height: 28)
        searchButton.frame = CGRect(x: query.frame.maxX + 4, y: rowY + 2, width: 26, height: 26)
        status.frame = CGRect(x: searchButton.frame.maxX + 10, y: rowY, width: max(0, width - searchButton.frame.maxX - 20), height: 30)
        let header = rowY + 36
        headerDivider.frame = CGRect(x: 0, y: header - 1, width: width, height: 1)

        // Body: list | details.
        let bodyH = max(0, bounds.height - header)
        let listW = max(0, min(floor(width * 0.42), 520))
        list.frame = CGRect(x: 0, y: header, width: listW, height: bodyH)
        emptyList.frame = visiblePackages.isEmpty ? CGRect(x: pad, y: header + 10, width: max(0, listW - 2 * pad), height: 20) : .zero
        columnDivider.frame = CGRect(x: listW, y: header, width: 1, height: bodyH)

        let x = listW + 16
        let w = max(0, width - x - 16)
        var y = header + 12
        if selectedPackage != nil {
            placeholder.frame = .zero
            packageName.frame = CGRect(x: x, y: y, width: w, height: 22); y += 24
            packageSource.frame = CGRect(x: x, y: y, width: w, height: 18); y += 26
            versionCaption.frame = CGRect(x: x, y: y, width: 60, height: 28)
            let applyW = max(84, applyPackage.sizeThatFits(.zero).width)
            let removeW = max(84, remove.sizeThatFits(.zero).width)
            let fieldW = max(80, min(220, w - 60 - applyW - removeW - 24))
            version.frame = CGRect(x: x + 60, y: y, width: fieldW, height: 28)
            applyPackage.frame = CGRect(x: version.frame.maxX + 12, y: y, width: applyW, height: 28)
            remove.frame = CGRect(x: applyPackage.frame.maxX + 8, y: y, width: removeW, height: 28)
            y += 36
            note.frame = note.string.isEmpty ? .zero : CGRect(x: x, y: y, width: w, height: 16)
            if !note.string.isEmpty { y += 22 }
        } else {
            for widget in [packageName, packageSource, versionCaption, version, applyPackage, remove, note] as [Widget] {
                widget.frame = .zero
            }
            placeholder.frame = CGRect(x: x, y: y, width: w, height: 20)
            y += 30
        }
        if output.text.isEmpty {
            outputCaption.frame = .zero
            output.frame = .zero
        } else {
            outputCaption.frame = CGRect(x: x, y: y, width: w, height: 16)
            y += 18
            output.frame = CGRect(x: x, y: y, width: w, height: max(0, bounds.height - y - 10))
        }
        for child in children { child.layout() }
    }
}

/// One package in the NuGet list: name on the left, version (and "installed" badge) on the right.
private final class NuGetPackageRow: Widget {
    var onTap: () -> Void = {}
    private let background = RectangleWidget()
    private let name: Label
    private let version: Label
    private let badge: Label?
    private let isSelected: Bool
    private var hovered = false { didSet { setNeedsLayout() } }

    init(renderer: TextRenderer, name: String, version: String, badge: String?, isSelected: Bool) {
        self.name = Label(renderer, name, size: 13)
        self.version = Label(renderer, version, size: 12, role: .secondary)
        self.badge = badge.map { Label(renderer, $0, size: 11, role: .accent) }
        self.isSelected = isSelected
        super.init()
        cursor = .pointingHand
        accessibilityLabel = version.isEmpty ? name : "\(name) \(version)"
        for widget in [background, self.name, self.version] as [Widget] {
            widget.isHitTestVisible = false
            addChild(widget)
        }
        if let label = self.badge {
            label.isHitTestVisible = false
            addChild(label)
        }
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        background.frame = CGRect(x: 4, y: 1, width: max(0, bounds.width - 8), height: max(0, bounds.height - 2))
        background.cornerRadius = 5
        background.color = isSelected ? palette.selectionActive : (hovered ? palette.hover : .zero)
        let versionW = ceil(version.layoutSize(CGSize(width: 200, height: bounds.height)).width)
        // Leave room for the overlay scrollbar on the right.
        version.frame = CGRect(x: bounds.width - 18 - versionW, y: 0, width: versionW, height: bounds.height)
        var right = version.frame.minX - 10
        if let badge {
            let badgeW = ceil(badge.layoutSize(CGSize(width: 200, height: bounds.height)).width)
            badge.frame = CGRect(x: right - badgeW, y: 0, width: badgeW, height: bounds.height)
            right = badge.frame.minX - 10
        }
        name.frame = CGRect(x: 14, y: 0, width: max(0, right - 14), height: bounds.height)
        for child in children { child.layout() }
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if bounds.contains(localPoint) { onTap() }
        return true
    }
}

/// Text tabs with an accent underline under the selected one (JetBrains tool window tabs).
final class PaneTabs: Widget {
    var onSelect: (Int) -> Void = { _ in }
    var selectedIndex = 0 { didSet { setNeedsLayout() } }
    private let labels: [Label]
    private let underline = RectangleWidget()
    private let hoverFill = RectangleWidget()
    private var hoveredIndex: Int? { didSet { setNeedsLayout() } }

    init(renderer: TextRenderer, titles: [String]) {
        labels = titles.map { Label(renderer, $0, size: 13) }
        super.init()
        cursor = .pointingHand
        hoverFill.isHitTestVisible = false
        underline.isHitTestVisible = false
        addChild(hoverFill)
        for label in labels {
            label.isHitTestVisible = false
            addChild(label)
        }
        addChild(underline)
    }

    private func widths() -> [CGFloat] {
        labels.map { ceil($0.layoutSize(CGSize(width: 200, height: 30)).width) + 20 }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: widths().reduce(0, +), height: 30)
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        opacity = isEnabled ? 1 : 0.5
        var x: CGFloat = 0
        let w = widths()
        for (index, label) in labels.enumerated() {
            label.frame = CGRect(x: x + 10, y: 0, width: w[index] - 20, height: bounds.height - 2)
            label.spans = [TextSpan(label.string, color: index == selectedIndex ? palette.text : palette.textSecondary)]
            if index == selectedIndex {
                underline.frame = CGRect(x: x + 6, y: bounds.height - 2, width: w[index] - 12, height: 2)
                underline.cornerRadius = 1
                underline.color = palette.accent
            }
            if index == hoveredIndex, index != selectedIndex {
                hoverFill.frame = CGRect(x: x + 2, y: 3, width: w[index] - 4, height: bounds.height - 8)
                hoverFill.cornerRadius = 5
                hoverFill.color = palette.hover
            }
            x += w[index]
        }
        if hoveredIndex == nil || hoveredIndex == selectedIndex { hoverFill.frame = .zero }
        for child in children { child.layout() }
    }

    private func index(at point: CGPoint) -> Int? {
        var x: CGFloat = 0
        for (index, width) in widths().enumerated() {
            if point.x >= x && point.x < x + width { return index }
            x += width
        }
        return nil
    }

    override var wantsHover: Bool { isEnabled }
    override func hoverMoved(to localPoint: CGPoint) { hoveredIndex = index(at: localPoint) }
    override func hoverEnded() { hoveredIndex = nil }
    override func touchBegan(at localPoint: CGPoint) -> Bool { isEnabled }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        guard isEnabled, let index = index(at: localPoint) else { return true }
        if index != selectedIndex {
            selectedIndex = index
            onSelect(index)
        }
        return true
    }
}
