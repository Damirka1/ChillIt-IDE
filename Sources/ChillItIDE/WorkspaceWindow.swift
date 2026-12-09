import AlloyApp
import ChillItCore
import Foundation

@MainActor
final class WorkspaceWindow {
    static let recentKey = "workspace.recent"

    let root = OverlayHost()

    private struct OpenDocument {
        var saved: WorkspaceDocument
        let editor: CodeEditorWidget
        var text: String
        var isDirty: Bool { !text.utf8.elementsEqual(saved.text.utf8) }
    }

    private let context: AlloyAppContext
    private let renderer: TextRenderer
    private let input: WidgetInputHandler
    private let io = WorkspaceIO()
    private let editorArea = ZStackWidget()
    private let topBar: TopBar
    private let projectWidget: ProjectWidget
    private let branchWidget: BranchWidget
    private let projectStripeButton: ToolStripeButton
    private let sidebarTitle: Label
    private let browser: TreeViewWidget
    private let tabs: EditorTabBar
    private let status: IDEStatusBar
    private let split: SplitViewWidget
    private let editorPane: EditorPane
    private let searchButton: IconButton
    private let themeButton: IconButton
    private let captionButtons: WindowCaptionButtons?
    private var searchOverlay: SearchEverywhereOverlay?
    private var welcome: WelcomeView!
    private var folder: URL?
    private var folderEntries: [URL: [WorkspaceEntry]] = [:]
    private var documents: [String: OpenDocument] = [:]
    private var displayedID: String?
    private var nextOpenRequest = 0
    private var opening = false
    private var saving: Set<String> = []
    var isBusy: Bool { opening || !saving.isEmpty }
    private var appearance: Appearance
    private var sidebarFraction: CGFloat = 0.24
    private var sidebarVisible = true

    init(context: AlloyAppContext, renderer: TextRenderer, appearance: Appearance) {
        self.context = context
        self.renderer = renderer
        self.input = context.inputHandler
        self.appearance = appearance
        projectWidget = ProjectWidget(renderer, projectName: "ChillIt") {}
        branchWidget = BranchWidget(renderer)
        projectStripeButton = ToolStripeButton(.folder, accessibility: "Toggle Project Panel", isActive: true) {}
        sidebarTitle = Label(renderer, "Project", size: 13, role: .primary)
        browser = TreeViewWidget(textRenderer: renderer, rowHeight: 24)
        tabs = EditorTabBar(textRenderer: renderer)
        status = IDEStatusBar(textRenderer: renderer)
        status.branch = ""
        searchButton = IconButton(.search, side: 28, iconSize: 16, accessibility: "Open File or Folder (Ctrl+O)") {}
        themeButton = IconButton(.moon, side: 28, iconSize: 16, accessibility: "Toggle theme") {}

        tabs.style = .pill
        tabs.barHeight = 38
        browser.indentPerLevel = 20
        browser.fontSize = 13

        let up = IconButton(.arrowUp, side: 24, iconSize: 14, accessibility: "Open parent folder") {}
        #if os(Windows)
        let windowControls = WindowCaptionButtons(
            onMinimize: { [weak context] in context?.minimizeWindow() },
            onToggleMaximize: { [weak context] in context?.toggleMaximizeWindow() },
            onClose: { [weak context] in context?.closeWindow() }
        )
        windowControls.isMaximized = context.isWindowMaximized
        self.captionButtons = windowControls
        #else
        let windowControls: WindowCaptionButtons? = nil
        self.captionButtons = nil
        #endif
        let topBar = TopBar(
            leadingInset: context.titleBarLeadingInset,
            leading: [projectWidget, branchWidget],
            trailing: [searchButton, themeButton],
            captionButtons: windowControls
        )
        self.topBar = topBar

        let title = sidebarTitle
        let titleChevron = IconWidget(.chevronDown, size: 12)
        titleChevron.color = ChillPalette.of(appearance).textSecondary
        let sidebarHeader = HStackWidget(alignment: .center, spacing: 4) {
            title
            titleChevron
            SpacerWidget()
            up
        }
        let sidebarContent = Pane(header: sidebarHeader.padding(horizontal: 12, vertical: 0),
                                  headerHeight: 38, content: browser)
        let sidebarIsland = Island(sidebarContent, cornerRadius: 10)
        editorPane = EditorPane(tabs: tabs, content: editorArea)
        let editorIsland = Island(editorPane, cornerRadius: 10)
        split = SplitViewWidget(axis: .horizontal, fraction: sidebarFraction, first: sidebarIsland, second: editorIsland)
        split.minFirst = 180
        split.minSecond = 320
        split.dividerThickness = 6
        split.dividerLineThickness = 0
        split.dividerColor = .zero

        let stripe = ToolStripe(top: [projectStripeButton])
        let body = WorkspaceBody(stripe: stripe, content: split)

        root.addChild(Surface(.panel))
        root.addChild(VStackWidget {
            topBar.frame(maxWidth: .infinity)
            WorkspaceFill(body)
            status.frame(maxWidth: .infinity)
        }.frame(maxWidth: .infinity, maxHeight: .infinity))

        welcome = WelcomeView(
            renderer: renderer,
            onOpen: { [weak self] in self?.presentSearchEverywhere() },
            onRecent: { [weak self] in self?.open(path: $0) }
        )
        projectWidget.onPress = { [weak self] in self?.presentSearchEverywhere() }
        projectStripeButton.onPress = { [weak self] in self?.toggleSidebar() }
        searchButton.onPress = { [weak self] in self?.presentSearchEverywhere() }
        themeButton.onPress = { [weak self] in self?.toggleTheme() }
        up.onPress = { [weak self] in self?.openParent() }
        browser.onActivate = { [weak self] id in
            guard let self, let url = id.base as? URL else { return }
            self.browser.isPanelFocused = true
            if self.folderEntries.keys.contains(url) || self.isDirectory(url) {
                self.browser.toggleExpanded(id)
            } else {
                self.open(url)
            }
        }
        browser.onExpansionChange = { [weak self] id, expanded in
            guard let self, expanded, let url = id.base as? URL, self.folderEntries[url] == nil else { return }
            self.io.list(url, asRoot: false)
            self.root.requestAnimationTick()
        }
        tabs.onSelect = { [weak self] in self?.display($0) }
        tabs.onClose = { [weak self] id in
            guard let self else { return }
            self.documents.removeValue(forKey: id)
            if self.displayedID == id || self.tabs.tabs.isEmpty { self.display(self.tabs.selectedID) }
        }

        let shortcuts = ShortcutManager()
        shortcuts.register(id: "open", title: "Open Path", shortcut: KeyChord(.character("o"), modifiers: .primary)) {
            [weak self] in self?.presentSearchEverywhere()
        }
        shortcuts.register(id: "save", title: "Save", shortcut: KeyChord(.character("s"), modifiers: .primary)) {
            [weak self] in self?.saveSelected()
        }
        shortcuts.register(id: "sidebar", title: "Toggle Sidebar", shortcut: KeyChord(.character("b"), modifiers: .primary)) {
            [weak self] in self?.toggleSidebar()
        }
        input.globalKeyInterceptor = { [weak self] event in
            if event.phase == .down, event.key == .escape, self?.searchOverlay != nil {
                self?.dismissSearchEverywhere()
                return true
            }
            return shortcuts.handleKey(event)
        }

        applyTheme()
        context.onWindowMaximizedChange = { [weak self] maximized in
            self?.captionButtons?.isMaximized = maximized
        }
        context.titleBarHitTest = { [weak self, weak topBar] point in
            guard let self, let topBar else { return .client }
            if let buttons = self.captionButtons {
                if buttons.minimizeButton.absoluteFrame.contains(point) { return .minimize }
                if buttons.maximizeButton.absoluteFrame.contains(point) { return .maximize }
                if buttons.closeButton.absoluteFrame.contains(point) { return .close }
            }
            guard topBar.absoluteFrame.contains(point) else { return .client }
            return topBar.isInteractive(at: point) ? .client : .caption
        }
        welcome.setRecent(recentWorkspaces)
        display(nil)
    }

    func open(path: String) {
        let path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }
        open(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
    }

    func update() {
        for completion in io.drain() {
            switch completion {
            case .opened(let request, let result):
                guard request == nextOpenRequest else { continue }
                opening = false
                switch result {
                case .success(.directory(let url, let entries)):
                    showFolder(url, entries: entries)
                case .success(.document(let document)):
                    showDocument(document)
                case .failure(let error):
                    status.statusText = error.localizedDescription
                }
            case .listed(let url, let result, let asRoot):
                switch result {
                case .success(let entries):
                    if asRoot {
                        showFolder(url, entries: entries)
                    } else {
                        folderEntries[url] = entries
                        rebuildTree()
                    }
                case .failure(let error):
                    status.statusText = error.localizedDescription
                }
            case .saved(let id, let result):
                saving.remove(id)
                switch result {
                case .success(let document):
                    documents[id]?.saved = document
                    updateTab(id)
                    status.statusText = "Saved \(document.url.lastPathComponent)"
                case .failure(let error):
                    status.statusText = error.localizedDescription
                }
            }
        }
        if opening || !saving.isEmpty { root.requestAnimationTick() }
    }

    // MARK: - Opening

    private func open(_ url: URL) {
        nextOpenRequest += 1
        opening = true
        status.statusText = "Opening \(url.lastPathComponent)…"
        io.open(url, request: nextOpenRequest)
    }

    private func openParent() {
        guard let folder else { return }
        let parent = folder.deletingLastPathComponent()
        guard parent.standardizedFileURL.path != folder.standardizedFileURL.path else { return }
        io.list(parent, asRoot: true)
        root.requestAnimationTick()
    }

    private func presentSearchEverywhere() {
        if let existing = searchOverlay {
            input.becomeFirstResponder(existing.field)
            existing.field.selectAll()
            return
        }
        let overlay = SearchEverywhereOverlay(
            renderer: renderer,
            onSubmit: { [weak self] path in
                self?.dismissSearchEverywhere()
                self?.open(path: path)
            },
            onDismiss: { [weak self] in
                self?.dismissSearchEverywhere()
            }
        )
        if let folder {
            overlay.field.text = WorkspacePaths.display(folder) + "/"
        }
        searchOverlay = overlay
        root.addChild(overlay.frame(maxWidth: .infinity, maxHeight: .infinity))
        root.setNeedsLayout()
        input.becomeFirstResponder(overlay.field)
        overlay.field.selectAll()
    }

    private func dismissSearchEverywhere() {
        guard let overlay = searchOverlay else { return }
        overlay.removeFromParent()
        searchOverlay = nil
        root.setNeedsLayout()
        input.resignFirstResponder()
        if let id = displayedID { documents[id].map { input.becomeFirstResponder($0.editor) } }
    }

    private func showFolder(_ url: URL, entries: [WorkspaceEntry]) {
        folder = url
        folderEntries = [url: entries]
        browser.expandedIDs = []
        rebuildTree()
        let name = url.lastPathComponent
        projectWidget.projectName = name
        topBar.projectName = name
        sidebarTitle.string = name
        let branch = WorkspaceGit.branch(containing: url) ?? ""
        branchWidget.branch = branch
        status.branch = branch
        if let id = displayedID, let document = documents[id] {
            showStatus(for: document.saved)
        } else {
            status.statusText = "\(entries.count) items"
        }
        addRecent(WorkspacePaths.display(url))
        updateTitle()
        input.resignFirstResponder()
        if let id = displayedID { documents[id].map { input.becomeFirstResponder($0.editor) } }
    }

    private func rebuildTree() {
        guard let folder, let entries = folderEntries[folder] else {
            browser.nodes = []
            return
        }
        browser.nodes = nodes(for: entries)
    }

    /// Tool and VCS folders that only add noise to the project tree.
    private static let hiddenFolders: Set<String> = [
        ".git", ".build", ".swiftpm", ".vs", ".idea", ".gradle", "node_modules", "DerivedData", "__pycache__"
    ]

    private func nodes(for entries: [WorkspaceEntry]) -> [TreeViewWidget.Node] {
        entries.filter { !($0.isDirectory && Self.hiddenFolders.contains($0.url.lastPathComponent)) }.map { entry in
            let name = entry.url.lastPathComponent
            guard entry.isDirectory else {
                let badge = ChillPalette.fileBadge(for: name)
                return .init(id: entry.url, title: name, icon: badge.icon,
                             iconColor: badge.color, badgeText: badge.badge)
            }
            return .init(
                id: entry.url, title: name, icon: .folder, expandedIcon: .folderOpen,
                isExpandable: true, isExpandedByDefault: false,
                children: folderEntries[entry.url].map(nodes(for:)) ?? []
            )
        }
    }

    private func isDirectory(_ url: URL) -> Bool {
        folderEntries.values.contains { $0.contains { $0.url == url && $0.isDirectory } }
    }

    private func showDocument(_ document: WorkspaceDocument) {
        let id = document.url.path(percentEncoded: false)
        if documents[id] == nil {
            let fileName = document.url.lastPathComponent
            let language = SourceLanguage(fileName: fileName)
            let palette = ChillPalette.of(appearance)
            let editor = CodeEditorWidget(textRenderer: renderer, text: document.text)
            editor.lineHeight = 22
            editor.separatesGutter = false
            editor.showGutterDivider = true
            editor.backgroundCornerRadius = 0
            editor.gutterWidth = 64
            editor.lineNumberRightPadding = 20
            editor.showIndentGuides = true
            editor.indentGuideWidth = language == .json ? 2 : 4
            editor.rightMarginColumn = 120
            editor.lineNumberColor = palette.lineNumber
            editor.indentGuideColor = palette.indentGuide
            editor.rightMarginColor = palette.rightMargin
            editor.highlighter = ChillHighlighter.make(for: language)
            editor.onChange = { [weak self] text in
                guard let self else { return }
                self.documents[id]?.text = text
                self.updateTab(id)
            }
            editor.onCursorChange = { [weak self] line, column in
                self?.updatePosition(line: line, column: column)
            }
            documents[id] = OpenDocument(saved: document, editor: editor, text: document.text)
            let badge = ChillPalette.fileBadge(for: fileName)
            tabs.openTab(EditorTabItem(id: id, title: fileName, icon: badge.icon,
                                       iconColor: badge.color, badgeText: badge.badge))
        } else {
            tabs.selectTab(id: id)
        }
        // A file opened on its own brings its folder into the sidebar.
        let parent = document.url.deletingLastPathComponent()
        if folder.flatMap({ WorkspacePaths.relative(document.url, to: $0) }) == nil {
            io.list(parent, asRoot: true)
            root.requestAnimationTick()
        }
        browser.isPanelFocused = false
        browser.selectedID = AnyHashable(document.url)
    }

    // MARK: - Display

    private func display(_ id: String?) {
        guard displayedID != id || id == nil else { return }
        displayedID = id
        editorPane.setNeedsLayout()
        editorArea.removeAllChildren()
        if let id, let document = documents[id] {
            editorArea.addChild(document.editor.frame(maxWidth: .infinity, maxHeight: .infinity))
            editorPane.showInspectionCheck = true
            browser.isPanelFocused = false
            input.becomeFirstResponder(document.editor)
            updatePosition(line: document.editor.cursorLine, column: document.editor.cursorColumn)
            showStatus(for: document.saved)
        } else {
            welcome.setRecent(recentWorkspaces)
            editorArea.addChild(welcome.frame(maxWidth: .infinity, maxHeight: .infinity))
            editorPane.showInspectionCheck = false
            input.resignFirstResponder()
            status.statusText = folder == nil ? "Ready" : "No open file"
            status.language = ""
            status.encoding = ""
            status.cursorLine = 0
        }
        updateTitle()
    }

    private func showStatus(for document: WorkspaceDocument) {
        let url = document.url
        status.statusText = folder.flatMap { WorkspacePaths.relative(url, to: $0) } ?? WorkspacePaths.display(url)
        status.language = SourceLanguage(fileName: url.lastPathComponent).displayName
        status.encoding = "\(document.encodingName)  ·  \(document.lineEndingName)"
    }

    private func updatePosition(line: Int, column: Int) {
        status.cursorLine = line + 1
        status.cursorColumn = column + 1
    }

    private func updateTitle() {
        var parts: [String] = []
        if let id = displayedID, let document = documents[id] { parts.append(document.saved.url.lastPathComponent) }
        if let folder, folder.lastPathComponent != "ChillIt IDE" { parts.append(folder.lastPathComponent) }
        parts.append("ChillIt IDE")
        context.setTitle(parts.joined(separator: " — "))
    }

    private func updateTab(_ id: String) {
        guard let document = documents[id],
              let index = tabs.tabs.firstIndex(where: { $0.id == id }) else { return }
        let dirty = document.isDirty
        var items = tabs.tabs
        guard items[index].isDirty != dirty else { return }
        items[index].isDirty = dirty
        items[index].isClosable = !dirty
        tabs.setTabs(items, selectedID: tabs.selectedID)
    }

    private func saveSelected() {
        guard let id = displayedID, let document = documents[id], document.isDirty,
              saving.insert(id).inserted else { return }
        io.save(document.saved, id: id, text: document.text)
        status.statusText = "Saving \(document.saved.url.lastPathComponent)…"
    }

    // MARK: - Chrome

    private func toggleSidebar() {
        if sidebarVisible {
            sidebarVisible = false
            sidebarFraction = split.fraction
            split.minFirst = 0
            split.dividerThickness = 0
            split.fraction = 0
        } else {
            sidebarVisible = true
            split.minFirst = 180
            split.dividerThickness = 6
            split.fraction = sidebarFraction
        }
        projectStripeButton.isActive = sidebarVisible
    }

    private func toggleTheme() {
        appearance = appearance.toggled
        appearance.save()
        applyTheme()
    }

    private func applyTheme() {
        let palette = ChillPalette.of(appearance)
        root.themeOverride = palette.widgetTheme
        context.renderer.clearColor = palette.clearColor
        context.setDarkTitleBar(appearance == .dark)
        themeButton.symbol = appearance == .light ? .moon : .sun
        tabs.pillBorderColor = palette.tabSelectedBorder
        browser.inactiveSelectionColor = palette.selectionInactive
        for doc in documents.values {
            doc.editor.lineNumberColor = palette.lineNumber
            doc.editor.indentGuideColor = palette.indentGuide
            doc.editor.rightMarginColor = palette.rightMargin
        }
    }

    private var recentWorkspaces: [String] {
        UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
    }

    private func addRecent(_ path: String) {
        var recent = recentWorkspaces.filter { $0.caseInsensitiveCompare(path) != .orderedSame }
        recent.insert(path, at: 0)
        UserDefaults.standard.set(Array(recent.prefix(6)), forKey: Self.recentKey)
    }
}

/// Top bar (40 px): project-tinted gradient, project/branch widgets on the left,
/// search, theme toggle, and window controls on the right.
private final class TopBar: Widget {
    var projectName: String = "ChillIt" { didSet { setNeedsLayout() } }
    private let gradient = GradientRectangleWidget()
    private let leadingInset: CGFloat
    private let leading: [Widget]
    private let trailing: [Widget]
    private let captionButtons: WindowCaptionButtons?

    init(leadingInset: CGFloat = 0, leading: [Widget], trailing: [Widget],
         captionButtons: WindowCaptionButtons? = nil) {
        self.leadingInset = leadingInset
        self.leading = leading
        self.trailing = trailing
        self.captionButtons = captionButtons
        super.init()
        gradient.isHitTestVisible = false
        gradient.axis = .horizontal
        gradient.stopFraction = 0.52
        addChild(gradient)
        for child in leading + trailing { addChild(child) }
        if let captionButtons { addChild(captionButtons) }
    }

    func isInteractive(at windowPoint: CGPoint) -> Bool {
        for child in leading where child.wantsHover && !child.frame.isEmpty {
            if child.absoluteFrame.contains(windowPoint) { return true }
        }
        for child in trailing where child.wantsHover && !child.frame.isEmpty {
            if child.absoluteFrame.contains(windowPoint) { return true }
        }
        return false
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: proposed.width.isFinite ? proposed.width : 800, height: 40)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        gradient.startColor = palette.toolbarTint(for: projectName)
        gradient.endColor = palette.frame
        gradient.frame = bounds

        var x: CGFloat = 10 + leadingInset
        for child in leading {
            let size = child.layoutSize(CGSize(width: 260, height: bounds.height))
            if size.width <= 0 {
                child.frame = .zero
                continue
            }
            child.frame = CGRect(x: x, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
            child.layout()
            x += size.width + 6
        }
        var right = bounds.width
        if let captionButtons {
            let size = captionButtons.sizeThatFits(bounds.size)
            right -= size.width
            captionButtons.frame = CGRect(x: right, y: 0, width: size.width, height: bounds.height)
            captionButtons.layout()
            right -= 6
        } else {
            right -= 8
        }
        for child in trailing.reversed() {
            let size = child.layoutSize(CGSize(width: 240, height: bounds.height))
            if size.width <= 0 {
                child.frame = .zero
                continue
            }
            right -= size.width
            child.frame = CGRect(x: right, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
            child.layout()
            right -= 4
        }
    }
}

/// 40 px left tool window stripe resting directly on the window frame.
private final class ToolStripe: Widget {
    private let topButtons: [Widget]

    init(top: [Widget]) {
        self.topButtons = top
        super.init()
        for button in top { addChild(button) }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: 40, height: proposed.height.isFinite ? proposed.height : 400)
    }

    override func layoutSubviews() {
        var y: CGFloat = 4
        for button in topButtons {
            let size = button.sizeThatFits(CGSize(width: 30, height: 30))
            button.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: y, width: size.width, height: size.height)
            button.layout()
            y += size.height + 6
        }
    }
}

/// Horizontal layout: 40 px left stripe + main island area with 6 px trailing and 4 px bottom frame gaps.
private final class WorkspaceBody: Widget {
    private let stripe: ToolStripe
    private let content: Widget

    init(stripe: ToolStripe, content: Widget) {
        self.stripe = stripe
        self.content = content
        super.init()
        addChild(stripe)
        addChild(content)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func layoutSubviews() {
        let stripeW: CGFloat = 40
        let trailingGap: CGFloat = 6
        let bottomGap: CGFloat = 4
        stripe.frame = CGRect(x: 0, y: 0, width: stripeW, height: bounds.height)
        stripe.layout()
        content.frame = CGRect(
            x: stripeW,
            y: 0,
            width: max(0, bounds.width - stripeW - trailingGap),
            height: max(0, bounds.height - bottomGap)
        )
        content.layout()
    }
}

/// A panel with a fixed-height header above stretching content (sits inside an `Island`).
private final class Pane: Widget {
    private let header: Widget
    private let headerHeight: CGFloat
    private let content: Widget

    init(header: Widget, headerHeight: CGFloat, content: Widget) {
        self.header = header
        self.headerHeight = headerHeight
        self.content = content
        super.init()
        clipsToBounds = true
        addChild(header)
        addChild(content)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func layoutSubviews() {
        header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: headerHeight)
        header.layout()
        content.frame = CGRect(x: 6, y: headerHeight, width: max(0, bounds.width - 12),
                               height: max(0, bounds.height - headerHeight - 6))
        content.layout()
    }
}

/// Tabs above the editor; the tab strip disappears when nothing is open (sits inside an `Island`).
private final class EditorPane: Widget {
    var showInspectionCheck = false { didSet { if showInspectionCheck != oldValue { setNeedsLayout() } } }
    private let tabs: EditorTabBar
    private let content: Widget
    private let inspectionCheck = IconWidget(.check, size: 14)

    init(tabs: EditorTabBar, content: Widget) {
        self.tabs = tabs
        self.content = content
        super.init()
        clipsToBounds = true
        inspectionCheck.isHitTestVisible = false
        addChild(tabs)
        addChild(content)
        addChild(inspectionCheck)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let tabHeight = tabs.tabs.isEmpty ? 0 : tabs.barHeight
        tabs.frame = CGRect(x: 0, y: 0, width: bounds.width, height: tabHeight)
        tabs.layout()
        content.frame = CGRect(x: 0, y: tabHeight, width: bounds.width, height: max(0, bounds.height - tabHeight - 4))
        content.layout()
        if showInspectionCheck && bounds.width > 40 {
            inspectionCheck.color = palette.success
            inspectionCheck.frame = CGRect(x: bounds.width - 24, y: tabHeight + 6, width: 14, height: 14)
            inspectionCheck.layout()
        } else {
            inspectionCheck.frame = .zero
        }
    }
}

private final class WorkspaceFill: Widget {
    private let content: Widget

    init(_ content: Widget) {
        self.content = content
        super.init()
        addChild(content)
    }

    override var flexibleSpace: Bool { true }
    override var fillsCrossAxis: Bool { true }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func layoutSubviews() {
        content.frame = bounds
        content.layout()
    }
}
