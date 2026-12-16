import AlloyApp
import ChillItCore
import Foundation

/// What the Run/Debug Configurations dialog can offer for this project.
struct RunConfigurationContext {
    let root: URL
    /// Relative paths of .csproj files.
    let dotnetProjects: [String]
    /// Relative paths of package.json files (outside node_modules).
    let packageFiles: [String]
    let swiftProducts: [String]
    /// The active editor file, relative, when it is a Python script.
    let activePython: String?

    func profiles(for project: String) -> [DotnetLaunchProfile] {
        guard !project.isEmpty else { return [] }
        return DotnetLaunchSettings.profiles(forProject: root.appendingPathComponent(project)).filter(\.runsWithDotnetRun)
    }

    func scripts(for package: String) -> [String] {
        guard !package.isEmpty else { return [] }
        return NpmPackage.info(at: root.appendingPathComponent(package))?.scripts ?? []
    }

    /// A ready-to-run configuration of `kind`, filled from what the project has.
    func template(_ kind: CustomRunConfiguration.Kind) -> CustomRunConfiguration {
        var config = CustomRunConfiguration(name: kind.title, kind: kind)
        func stem(_ path: String) -> String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
        switch kind {
        case .dotnetLaunchProfile:
            let project = dotnetProjects.first { !profiles(for: $0).isEmpty } ?? dotnetProjects.first ?? ""
            config.target = project
            config.profile = profiles(for: project).first?.name ?? ""
            config.name = project.isEmpty ? L("Launch Profile") : "\(stem(project)): \(config.profile)"
        case .dotnetProject:
            config.target = dotnetProjects.first ?? ""
            config.name = config.target.isEmpty ? L(".NET Project") : stem(config.target)
        case .npm:
            config.target = packageFiles.first ?? ""
            let scripts = scripts(for: config.target)
            config.profile = ["dev", "start", "serve"].first(where: scripts.contains) ?? scripts.first ?? ""
            config.name = config.profile.isEmpty ? "npm" : "npm \(config.profile)"
        case .python:
            config.target = activePython ?? "main.py"
            config.name = stem(config.target)
        case .swift:
            config.target = swiftProducts.first ?? ""
            config.name = config.target.isEmpty ? L("Swift Package") : config.target
        case .gradle:
            config.target = "run"
            config.name = "Gradle run"
        case .shell:
            config.name = L("New Configuration")
        }
        return config
    }
}

/// Run/Debug Configurations, after JetBrains: the project's configurations grouped by type on the
/// left, the selected one's settings on the right, and Run / OK / Cancel / Apply below.
final class RunConfigurationOverlay: Widget {
    /// Saves the whole list (Apply / OK / Run).
    var onApply: ([CustomRunConfiguration]) -> Void = { _ in }
    /// Saves, closes and runs this configuration.
    var onRun: (CustomRunConfiguration) -> Void = { _ in }
    var onDismiss: () -> Void = {}
    /// Shows a dropdown (window coordinates) above the dialog.
    var presentMenu: (CGPoint, CGFloat, [DropdownMenuOverlay.Item]) -> Void = { _, _, _ in }

    private let renderer: TextRenderer
    private let context: RunConfigurationContext
    private var configs: [CustomRunConfiguration]
    private var saved: [CustomRunConfiguration]
    private var selectedID: UUID?

    private let scrim = RectangleWidget()
    private let shadow = ShadowWidget()
    private let border = RectangleWidget()
    private let card = RectangleWidget()
    private let sidebarFill = RectangleWidget()
    private let sidebarDivider = Surface(.divider)
    private let footerDivider = Surface(.divider)
    private let titleLabel: Label
    private let close = IconButton(.close, side: 26, iconSize: 14, accessibility: L("Close")) {}
    private let addButton = IconButton(.plus, side: 26, iconSize: 15, accessibility: L("Add New Configuration")) {}
    private let removeButton = IconButton(.minus, side: 26, iconSize: 15, accessibility: L("Remove Configuration")) {}
    private let copyButton = IconButton(.file, glyph: "copy", side: 26, iconSize: 15, accessibility: L("Copy Configuration")) {}
    private let list = VirtualListWidget(itemCount: 0, rowHeight: 26, rowSpacing: 0) { _ in Widget() }
    private let emptyList: Label
    private let problemLabel: Label
    private let runButton: PrimaryButton
    private let okButton: PrimaryButton
    private let cancelButton: PrimaryButton
    private let applyButton: PrimaryButton

    // The form is rebuilt for the selected configuration.
    private var formWidgets: [Widget] = []
    private var formRows: [(label: Label?, field: Widget, height: CGFloat)] = []
    private var nameField: TextField?

    init(renderer: TextRenderer, context: RunConfigurationContext, configurations: [CustomRunConfiguration], selected: UUID?) {
        self.renderer = renderer
        self.context = context
        self.configs = configurations
        self.saved = configurations
        self.selectedID = selected ?? configurations.first?.id
        let semibold = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        titleLabel = Label(semibold, L("Run/Debug Configurations"), size: 14)
        emptyList = Label(renderer, L("No configurations yet. Click + to add one."), size: 12, role: .muted)
        emptyList.wrapsContent = true
        problemLabel = Label(renderer, "", size: 12, role: .muted)
        runButton = PrimaryButton(renderer, title: L("Run"), style: .secondary) {}
        okButton = PrimaryButton(renderer, title: "OK") {}
        cancelButton = PrimaryButton(renderer, title: L("Cancel"), style: .secondary) {}
        applyButton = PrimaryButton(renderer, title: L("Apply"), style: .secondary) {}
        super.init()
        for widget in [scrim, border, card, sidebarFill, titleLabel, emptyList, problemLabel] as [Widget] {
            widget.isHitTestVisible = false
        }
        for widget in [scrim, shadow, border, card, sidebarFill, sidebarDivider, footerDivider, titleLabel, close,
                       addButton, removeButton, copyButton, list, emptyList, problemLabel,
                       runButton, okButton, cancelButton, applyButton] as [Widget] {
            addChild(widget)
        }
        close.onPress = { [weak self] in self?.onDismiss() }
        cancelButton.onPress = { [weak self] in self?.onDismiss() }
        addButton.onPress = { [weak self] in self?.showAddMenu() }
        removeButton.onPress = { [weak self] in self?.removeSelected() }
        copyButton.onPress = { [weak self] in self?.copySelected() }
        applyButton.onPress = { [weak self] in self?.apply() }
        okButton.onPress = { [weak self] in
            guard let self, self.apply() else { return }
            self.onDismiss()
        }
        runButton.onPress = { [weak self] in
            guard let self, let config = self.selected, self.apply() else { return }
            self.onRun(config)
        }
        reloadList()
        rebuildForm()
    }

    var firstField: TextField? { nameField }

    /// Opens the list of configuration types, as the + button does.
    func beginAdding() { showAddMenu() }

    private var selected: CustomRunConfiguration? { configs.first { $0.id == selectedID } }

    private func update(_ change: (inout CustomRunConfiguration) -> Void) {
        guard let index = configs.firstIndex(where: { $0.id == selectedID }) else { return }
        change(&configs[index])
        refreshState()
    }

    // MARK: List

    private enum Row { case header(CustomRunConfiguration.Kind), item(CustomRunConfiguration) }

    private var rows: [Row] {
        CustomRunConfiguration.Kind.allCases.flatMap { kind -> [Row] in
            let items = configs.filter { $0.kind == kind }
            return items.isEmpty ? [] : [.header(kind)] + items.map { .item($0) }
        }
    }

    private func reloadList() {
        let rows = self.rows
        let selectedID = self.selectedID
        list.reloadData(itemCount: rows.count) { [weak self] index in
            guard let self, rows.indices.contains(index) else { return Widget() }
            switch rows[index] {
            case .header(let kind):
                return ConfigurationListRow(renderer: self.renderer, title: kind.title, icon: Self.icon(for: kind),
                                            isHeader: true, isSelected: false, hasProblem: false)
            case .item(let config):
                let row = ConfigurationListRow(renderer: self.renderer, title: config.name, icon: nil, isHeader: false,
                                               isSelected: config.id == selectedID, hasProblem: config.problem != nil)
                row.onTap = { [weak self] in self?.select(config.id) }
                return row
            }
        }
        emptyList.opacity = configs.isEmpty ? 1 : 0
        setNeedsLayout()
    }

    /// A file name whose file-type icon stands for the configuration type.
    private static func icon(for kind: CustomRunConfiguration.Kind) -> String {
        switch kind {
        case .dotnetLaunchProfile, .dotnetProject: "Program.cs"
        case .npm: "package.json"
        case .python: "main.py"
        case .swift: "Package.swift"
        case .gradle: "build.gradle"
        case .shell: "run.sh"
        }
    }

    private func select(_ id: UUID) {
        guard id != selectedID else { return }
        selectedID = id
        scheduleRebuild()
    }

    private func showAddMenu() {
        let items: [DropdownMenuOverlay.Item] = CustomRunConfiguration.Kind.allCases.map { kind in
            .action(icon: nil, title: kind.title) { [weak self] in self?.add(self?.context.template(kind)) }
        }
        let origin = addButton.absoluteFrame
        presentMenu(CGPoint(x: origin.minX, y: origin.maxY + 4), 260, items)
    }

    private func add(_ config: CustomRunConfiguration?) {
        guard var config else { return }
        config.name = uniqueName(config.name)
        configs.append(config)
        selectedID = config.id
        scheduleRebuild()
    }

    private func uniqueName(_ base: String) -> String {
        let names = Set(configs.map(\.name))
        guard names.contains(base) else { return base }
        var n = 2
        while names.contains("\(base) (\(n))") { n += 1 }
        return "\(base) (\(n))"
    }

    private func removeSelected() {
        guard let index = configs.firstIndex(where: { $0.id == selectedID }) else { return }
        configs.remove(at: index)
        selectedID = configs.indices.contains(index) ? configs[index].id : configs.last?.id
        scheduleRebuild()
    }

    private var rebuildPending = false

    /// Rebuilds the list and the form on the next frame: they change from clicks inside widgets
    /// (a list row, a picker's menu) that the rebuild removes.
    private func scheduleRebuild() {
        rebuildPending = true
        requestAnimationTick()
        setNeedsLayout()
    }

    override func updateAnimation(dt: Float) {
        super.updateAnimation(dt: dt)
        if rebuildPending {
            rebuildPending = false
            reloadList()
            rebuildForm()
        }
    }

    private func copySelected() {
        guard var copy = selected else { return }
        copy.id = UUID()
        copy.name = uniqueName(copy.name)
        add(copy)
    }

    @discardableResult
    private func apply() -> Bool {
        if let bad = configs.first(where: { $0.problem != nil }) {
            select(bad.id)
            refreshState()
            return false
        }
        onApply(configs)
        saved = configs
        refreshState()
        return true
    }

    private func refreshState() {
        let problem = selected?.problem
        problemLabel.string = problem ?? ""
        problemLabel.spans = [TextSpan(problemLabel.string, color: ChillPalette.of(theme).danger)]
        let valid = !configs.contains { $0.problem != nil }
        okButton.isEnabled = valid
        applyButton.isEnabled = valid && configs != saved
        runButton.isEnabled = valid && selected != nil
        removeButton.isEnabled = selected != nil
        copyButton.isEnabled = selected != nil
        setNeedsLayout()
    }

    // MARK: Form

    private func rebuildForm() {
        for widget in formWidgets { widget.removeFromParent() }
        formWidgets = []
        formRows = []
        nameField = nil
        defer {
            for widget in formWidgets { addChild(widget) }
            refreshState()
        }
        guard let config = selected else { return }

        let name = textField(config.name, placeholder: L("Configuration name")) { value, c in c.name = value }
        nameField = name
        name.onChange = { [weak self] value in
            self?.update { $0.name = value }
            self?.reloadList()
        }
        row(L("Name:"), name)

        switch config.kind {
        case .dotnetLaunchProfile:
            projectPicker(config)
            let profiles = context.profiles(for: config.target)
            if profiles.isEmpty {
                note(L("This project has no Project launch profiles in Properties/launchSettings.json."))
            } else {
                let names = profiles.map(\.name)
                let picker = Picker(textRenderer: renderer, label: "", items: names,
                                    selectedIndex: names.firstIndex(of: config.profile) ?? 0)
                if !names.contains(config.profile) { update { $0.profile = names[0] } }
                picker.onChange = { [weak self] index in
                    self?.update { $0.profile = names[index] }
                    self?.scheduleRebuild()
                }
                row(L("Launch profile:"), picker)
                if let profile = profiles.first(where: { $0.name == (selected?.profile ?? "") }) {
                    let settings = (config.target as NSString).deletingLastPathComponent
                    let file = (settings.isEmpty ? "" : settings + "/") + "Properties/launchSettings.json"
                    note(L("Profile parameters are set by \(file)"))
                    var facts: [String] = []
                    if let urls = profile.applicationURL, !urls.isEmpty { facts.append(L("URLs: ") + urls) }
                    if !profile.environment.isEmpty {
                        facts.append(profile.environment.keys.sorted().map { "\($0)=\(profile.environment[$0] ?? "")" }.joined(separator: "  "))
                    }
                    if let args = profile.commandLineArgs, !args.isEmpty { facts.append(L("Arguments: ") + args) }
                    for fact in facts { note(fact, muted: true) }
                }
            }
            row(L("Target framework:"), textField(config.framework, placeholder: L("Project default, e.g. net10.0")) { v, c in c.framework = v })
            commonRows(config, argumentsTitle: L("Program arguments:"))
        case .dotnetProject:
            projectPicker(config)
            row(L("Target framework:"), textField(config.framework, placeholder: L("Project default, e.g. net10.0")) { v, c in c.framework = v })
            commonRows(config, argumentsTitle: L("Program arguments:"))
        case .npm:
            if context.packageFiles.isEmpty {
                note(L("No package.json in this project."))
                row("package.json:", textField(config.target, placeholder: "package.json") { v, c in c.target = v })
            } else {
                let files = context.packageFiles
                let picker = Picker(textRenderer: renderer, label: "", items: files,
                                    selectedIndex: files.firstIndex(of: config.target) ?? 0)
                if !files.contains(config.target) { update { $0.target = files[0] } }
                picker.onChange = { [weak self] index in
                    self?.update { $0.target = files[index] }
                    self?.scheduleRebuild()
                }
                row("package.json:", picker)
            }
            let scripts = context.scripts(for: selected?.target ?? "")
            if scripts.isEmpty {
                row(L("Script:"), textField(config.profile, placeholder: "dev") { v, c in c.profile = v })
            } else {
                let picker = Picker(textRenderer: renderer, label: "", items: scripts,
                                    selectedIndex: scripts.firstIndex(of: config.profile) ?? 0)
                if !scripts.contains(config.profile) { update { $0.profile = scripts[0] } }
                picker.onChange = { [weak self] index in self?.update { $0.profile = scripts[index] } }
                row(L("Script:"), picker)
            }
            let managers = [L("Automatic (lock file)"), "npm", "pnpm", "yarn", "bun"]
            let values = ["", "npm", "pnpm", "yarn", "bun"]
            let manager = Picker(textRenderer: renderer, label: "", items: managers,
                                 selectedIndex: values.firstIndex(of: config.packageManager) ?? 0)
            manager.onChange = { [weak self] index in self?.update { $0.packageManager = values[index] } }
            row(L("Package manager:"), manager)
            row(L("Arguments:"), textField(CustomRunConfiguration.formatArguments(config.arguments), placeholder: L("Passed after --")) { v, c in
                c.arguments = CustomRunConfiguration.parseArguments(v)
            })
            row(L("Environment:"), textField(CustomRunConfiguration.formatEnvironment(config.environment),
                                          placeholder: "KEY=VALUE; OTHER=1") { v, c in
                c.environment = CustomRunConfiguration.parseEnvironment(v)
            })
        case .python:
            row(L("Script:"), textField(config.target, placeholder: L("main.py (relative to the project)")) { v, c in c.target = v })
            commonRows(config, argumentsTitle: L("Script arguments:"))
        case .swift:
            if context.swiftProducts.isEmpty {
                row(L("Product:"), textField(config.target, placeholder: L("Executable product")) { v, c in c.target = v })
            } else {
                let products = context.swiftProducts
                let picker = Picker(textRenderer: renderer, label: "", items: products,
                                    selectedIndex: products.firstIndex(of: config.target) ?? 0)
                if !products.contains(config.target) { update { $0.target = products[0] } }
                picker.onChange = { [weak self] index in self?.update { $0.target = products[index] } }
                row(L("Product:"), picker)
            }
            commonRows(config, argumentsTitle: L("Arguments:"))
        case .gradle:
            row(L("Task:"), textField(config.target, placeholder: "run") { v, c in c.target = v })
            commonRows(config, argumentsTitle: L("Arguments:"))
        case .shell:
            row(L("Command:"), textField(config.command, placeholder: "swift, python3, ./script.sh") { v, c in c.command = v })
            commonRows(config, argumentsTitle: L("Arguments:"))
        }
        note(L("Saved to .chillit/run-configurations.json"), muted: true)
    }

    private func projectPicker(_ config: CustomRunConfiguration) {
        let projects = context.dotnetProjects
        guard !projects.isEmpty else {
            note(L("No .csproj files in this project."))
            row(L("Project:"), textField(config.target, placeholder: "App/App.csproj") { v, c in c.target = v })
            return
        }
        let picker = Picker(textRenderer: renderer, label: "", items: projects,
                            selectedIndex: projects.firstIndex(of: config.target) ?? 0)
        if !projects.contains(config.target) { update { $0.target = projects[0] } }
        picker.onChange = { [weak self] index in
            self?.update { $0.target = projects[index] }
            self?.scheduleRebuild()
        }
        row(L("Project:"), picker)
    }

    private func commonRows(_ config: CustomRunConfiguration, argumentsTitle: String) {
        row(argumentsTitle, textField(CustomRunConfiguration.formatArguments(config.arguments), placeholder: "") { v, c in
            c.arguments = CustomRunConfiguration.parseArguments(v)
        })
        row(L("Working directory:"), textField(config.workingDirectory, placeholder: L("Project root")) { v, c in
            c.workingDirectory = v
        })
        row(L("Environment:"), textField(CustomRunConfiguration.formatEnvironment(config.environment),
                                      placeholder: "KEY=VALUE; OTHER=1") { v, c in
            c.environment = CustomRunConfiguration.parseEnvironment(v)
        })
    }

    private func textField(_ value: String, placeholder: String,
                           _ apply: @escaping (String, inout CustomRunConfiguration) -> Void) -> TextField {
        let field = TextField(textRenderer: renderer, placeholder: placeholder)
        field.fontSize = 13
        field.text = value
        field.onChange = { [weak self] text in self?.update { apply(text, &$0) } }
        field.onSubmit = { [weak self] _ in self?.apply() }
        return field
    }

    private func row(_ title: String, _ field: Widget) {
        let label = Label(renderer, title, size: 13, role: .primary)
        label.isHitTestVisible = false
        formWidgets += [label, field]
        formRows.append((label, field, 28))
    }

    private func note(_ text: String, muted: Bool = false) {
        let label = Label(renderer, text, size: 12, role: muted ? .muted : .secondary)
        label.isHitTestVisible = false
        formWidgets.append(label)
        formRows.append((nil, label, 20))
    }

    // MARK: Layout

    private var cardFrame: CGRect {
        let width = min(960, max(560, bounds.width - 80))
        let height = min(620, max(420, bounds.height - 80))
        return CGRect(x: ((bounds.width - width) / 2).rounded(), y: ((bounds.height - height) / 2).rounded(),
                      width: width, height: height)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let isDark = palette.island == ChillPalette.dark.island
        scrim.frame = bounds
        scrim.color = palette.scrim
        let frame = cardFrame
        shadow.frame = frame
        shadow.cornerRadius = 12
        shadow.blurRadius = 24
        shadow.offsetY = 8
        shadow.color = SIMD4(0, 0, 0, isDark ? 0.45 : 0.18)
        border.frame = frame
        border.cornerRadius = 12
        border.color = palette.border
        card.frame = frame.insetBy(dx: 1, dy: 1)
        card.cornerRadius = 11
        card.color = palette.overlay

        let header: CGFloat = 46
        let footer: CGFloat = 56
        let sidebarW: CGFloat = min(300, floor(frame.width * 0.32))
        titleLabel.frame = CGRect(x: frame.minX + 18, y: frame.minY, width: 300, height: header)
        close.frame = CGRect(x: frame.maxX - 38, y: frame.minY + 10, width: 26, height: 26)

        // Sidebar: toolbar and grouped list.
        sidebarFill.frame = CGRect(x: frame.minX + 1, y: frame.minY + header, width: sidebarW - 1,
                                   height: frame.height - header - footer)
        sidebarFill.color = palette.islandAlt
        sidebarDivider.frame = CGRect(x: frame.minX + sidebarW, y: frame.minY + header, width: 1,
                                      height: frame.height - header - footer)
        footerDivider.frame = CGRect(x: frame.minX + 1, y: frame.maxY - footer, width: frame.width - 2, height: 1)
        var bx = frame.minX + 10
        for button in [addButton, removeButton, copyButton] {
            button.frame = CGRect(x: bx, y: frame.minY + header + 6, width: 26, height: 26)
            bx += 30
        }
        let listY = frame.minY + header + 38
        list.frame = CGRect(x: frame.minX + 4, y: listY, width: sidebarW - 8,
                            height: max(0, frame.maxY - footer - listY - 4))
        emptyList.frame = CGRect(x: frame.minX + 14, y: listY + 4, width: sidebarW - 28,
                                 height: emptyList.layoutSize(CGSize(width: sidebarW - 28, height: 60)).height)

        // Form.
        let formX = frame.minX + sidebarW + 20
        let formW = frame.maxX - 20 - formX
        let labelW: CGFloat = min(160, formW * 0.32)
        var y = frame.minY + header + 12
        for (label, field, height) in formRows {
            if let label {
                label.frame = CGRect(x: formX, y: y, width: labelW - 8, height: height)
                field.frame = CGRect(x: formX + labelW, y: y, width: formW - labelW, height: height)
                y += height + 10
            } else if let note = field as? Label {
                note.setString(note.string, truncatingTo: formW - labelW)
                field.frame = CGRect(x: formX + labelW, y: y - 4, width: formW - labelW, height: height)
                y += height + 4
            }
        }

        // Footer.
        let buttonY = frame.maxY - footer + 14
        var x = frame.maxX - 18
        for button in [applyButton, cancelButton, okButton] {
            let w = max(84, button.sizeThatFits(.zero).width)
            x -= w
            button.frame = CGRect(x: x, y: buttonY, width: w, height: 28)
            x -= 8
        }
        let runW = max(84, runButton.sizeThatFits(.zero).width)
        runButton.frame = CGRect(x: x - runW - 8, y: buttonY, width: runW, height: 28)
        problemLabel.frame = CGRect(x: frame.minX + 18, y: buttonY, width: max(0, runButton.frame.minX - frame.minX - 30), height: 28)
        for child in children { child.layout() }
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool {
        // A modal dialog: clicks outside do not close it (unsaved edits would be lost).
        true
    }
}

/// A group header or a configuration in the dialog's list.
private final class ConfigurationListRow: Widget {
    var onTap: () -> Void = {}
    private let background = RectangleWidget()
    private let icon: AssetIcon?
    private let label: Label
    private let warning: AssetIcon?
    private let isHeader: Bool
    private let isSelected: Bool
    private var hovered = false { didSet { setNeedsLayout() } }

    init(renderer: TextRenderer, title: String, icon: String?, isHeader: Bool, isSelected: Bool, hasProblem: Bool) {
        let semibold = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        self.label = Label(isHeader ? semibold : renderer, title, size: 13, role: .primary)
        self.icon = icon.map { AssetIcon(.file($0), size: 16, fallbackSymbol: .play) }
        self.warning = hasProblem ? AssetIcon(.status("warning"), size: 14, fallbackSymbol: .warning) : nil
        self.isHeader = isHeader
        self.isSelected = isSelected
        super.init()
        cursor = isHeader ? .arrow : .pointingHand
        accessibilityLabel = title
        for widget in [background, label] as [Widget] { widget.isHitTestVisible = false; addChild(widget) }
        if let iconWidget = self.icon { iconWidget.isHitTestVisible = false; addChild(iconWidget) }
        if let warning { warning.isHitTestVisible = false; addChild(warning) }
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        background.frame = bounds.insetBy(dx: 2, dy: 1)
        background.cornerRadius = 5
        background.color = isSelected ? palette.selectionActive : (hovered && !isHeader ? palette.hover : .zero)
        var x: CGFloat = isHeader ? 8 : 30
        if let icon {
            icon.frame = CGRect(x: x, y: ((bounds.height - 16) / 2).rounded(), width: 16, height: 16)
            x += 22
        }
        var right = bounds.width - 16
        if let warning {
            warning.frame = CGRect(x: right - 14, y: ((bounds.height - 14) / 2).rounded(), width: 14, height: 14)
            right -= 20
        }
        label.frame = CGRect(x: x, y: 0, width: max(0, right - x), height: bounds.height)
        for child in children { child.layout() }
    }

    override var wantsHover: Bool { !isHeader }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { !isHeader }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if !isHeader && bounds.contains(localPoint) { onTap() }
        return true
    }
}
