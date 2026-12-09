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
    private let pathField: TextField
    private let projectLabel: Label
    private let sidebarTitle: Label
    private let browser: TreeViewWidget
    private let tabs: EditorTabBar
    private let status: IDEStatusBar
    private let split: SplitViewWidget
    private let editorPane: Widget
    private let themeButton: IconButton
    private let captionButtons: WindowCaptionButtons?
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

    init(context: AlloyAppContext, renderer: TextRenderer, appearance: Appearance) {
        self.context = context
        self.renderer = renderer
        self.input = context.inputHandler
        self.appearance = appearance
        pathField = TextField(textRenderer: renderer, placeholder: "Open file or folder…   Ctrl+O")
        projectLabel = Label(renderer, "ChillIt", size: 13, role: .primary)
        sidebarTitle = Label(renderer, "PROJECT", size: 11, role: .muted)
        browser = TreeViewWidget(textRenderer: renderer, rowHeight: 26)
        tabs = EditorTabBar(textRenderer: renderer)
        status = IDEStatusBar(textRenderer: renderer)
        status.branch = ""
        themeButton = IconButton(.moon, accessibility: "Toggle theme") {}

        tabs.style = .attached
        tabs.barHeight = 36
        browser.indentPerLevel = 14

        let sidebarToggle = IconButton(.sidebar, accessibility: "Toggle sidebar") {}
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
            leading: [sidebarToggle, projectLabel],
            center: pathField,
            trailing: [themeButton],
            captionButtons: windowControls
        )
        let title = sidebarTitle
        let sidebarHeader = HStackWidget(alignment: .center, spacing: 4) {
            title
            SpacerWidget()
            up
        }
        let sidebar = Pane(background: .panel, header: sidebarHeader.padding(horizontal: 12, vertical: 0),
                           headerHeight: 34, content: browser)
        editorPane = EditorPane(tabs: tabs, content: editorArea)
        split = SplitViewWidget(axis: .horizontal, fraction: sidebarFraction, first: sidebar, second: editorPane)
        split.minFirst = 160
        split.minSecond = 320
        split.dividerLineThickness = 1

        root.addChild(Surface(.panel))
        root.addChild(VStackWidget {
            topBar.frame(maxWidth: .infinity)
            Surface(.divider).frame(height: 1).frame(maxWidth: .infinity)
            WorkspaceFill(split)
            status.frame(maxWidth: .infinity)
        }.frame(maxWidth: .infinity, maxHeight: .infinity))

        welcome = WelcomeView(
            renderer: renderer,
            onOpen: { [weak self] in self?.focusPathField() },
            onRecent: { [weak self] in self?.open(path: $0) }
        )
        sidebarToggle.onPress = { [weak self] in self?.toggleSidebar() }
        themeButton.onPress = { [weak self] in self?.toggleTheme() }
        up.onPress = { [weak self] in self?.openParent() }

        pathField.fontSize = 12
        pathField.onSubmit = { [weak self] in self?.open(path: $0) }
        browser.onActivate = { [weak self] id in
            guard let self, let url = id.base as? URL else { return }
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
            [weak self] in self?.focusPathField()
        }
        shortcuts.register(id: "save", title: "Save", shortcut: KeyChord(.character("s"), modifiers: .primary)) {
            [weak self] in self?.saveSelected()
        }
        shortcuts.register(id: "sidebar", title: "Toggle Sidebar", shortcut: KeyChord(.character("b"), modifiers: .primary)) {
            [weak self] in self?.toggleSidebar()
        }
        input.globalKeyInterceptor = { shortcuts.handleKey($0) }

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

    private func focusPathField() {
        if pathField.text.isEmpty, let folder {
            pathField.text = WorkspacePaths.display(folder) + "/"
        }
        input.becomeFirstResponder(pathField)
        pathField.selectAll()
    }

    private func showFolder(_ url: URL, entries: [WorkspaceEntry]) {
        folder = url
        folderEntries = [url: entries]
        browser.expandedIDs = []
        rebuildTree()
        pathField.text = ""
        projectLabel.string = url.lastPathComponent
        sidebarTitle.string = url.lastPathComponent.uppercased()
        status.branch = WorkspaceGit.branch(containing: url) ?? ""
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
                return .init(id: entry.url, title: name, icon: Self.fileIcon(for: name))
            }
            return .init(
                id: entry.url, title: name, icon: .folder,
                isExpandable: true, isExpandedByDefault: false,
                children: folderEntries[entry.url].map(nodes(for:)) ?? []
            )
        }
    }

    private func isDirectory(_ url: URL) -> Bool {
        folderEntries.values.contains { $0.contains { $0.url == url && $0.isDirectory } }
    }

    private static func fileIcon(for name: String) -> IconSymbol {
        switch SourceLanguage(fileName: name) {
        case .plainText, .markdown: .file
        default: .code
        }
    }

    private func showDocument(_ document: WorkspaceDocument) {
        let id = document.url.path(percentEncoded: false)
        if documents[id] == nil {
            let editor = CodeEditorWidget(textRenderer: renderer, text: document.text)
            editor.separatesGutter = false
            editor.backgroundCornerRadius = 0
            editor.gutterWidth = 56
            editor.highlighter = ChillHighlighter.make(for: SourceLanguage(fileName: document.url.lastPathComponent))
            editor.onChange = { [weak self] text in
                guard let self else { return }
                self.documents[id]?.text = text
                self.updateTab(id)
            }
            editor.onCursorChange = { [weak self] line, column in
                self?.updatePosition(line: line, column: column)
            }
            documents[id] = OpenDocument(saved: document, editor: editor, text: document.text)
            tabs.openTab(EditorTabItem(id: id, title: document.url.lastPathComponent,
                                       icon: Self.fileIcon(for: document.url.lastPathComponent)))
        } else {
            tabs.selectTab(id: id)
        }
        // A file opened on its own brings its folder into the sidebar.
        let parent = document.url.deletingLastPathComponent()
        if folder.flatMap({ WorkspacePaths.relative(document.url, to: $0) }) == nil {
            io.list(parent, asRoot: true)
            root.requestAnimationTick()
        }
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
            input.becomeFirstResponder(document.editor)
            updatePosition(line: document.editor.cursorLine, column: document.editor.cursorColumn)
            showStatus(for: document.saved)
        } else {
            welcome.setRecent(recentWorkspaces)
            editorArea.addChild(welcome.frame(maxWidth: .infinity, maxHeight: .infinity))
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
        if split.minFirst > 0 {
            sidebarFraction = split.fraction
            split.minFirst = 0
            split.dividerThickness = 0
            split.fraction = 0
        } else {
            split.minFirst = 160
            split.dividerThickness = 5
            split.fraction = sidebarFraction
        }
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

/// Top bar (40 px): leading and trailing groups, centered command field, and window controls.
private final class TopBar: Widget {
    private let leadingInset: CGFloat
    private let leading: [Widget]
    private let center: Widget
    private let trailing: [Widget]
    private let captionButtons: WindowCaptionButtons?

    init(leadingInset: CGFloat = 0, leading: [Widget], center: Widget, trailing: [Widget],
         captionButtons: WindowCaptionButtons? = nil) {
        self.leadingInset = leadingInset
        self.leading = leading
        self.center = center
        self.trailing = trailing
        self.captionButtons = captionButtons
        super.init()
        for child in leading + [center] + trailing { addChild(child) }
        if let captionButtons { addChild(captionButtons) }
    }

    func isInteractive(at windowPoint: CGPoint) -> Bool {
        if center.absoluteFrame.contains(windowPoint) { return true }
        for child in leading where child.wantsHover {
            if child.absoluteFrame.contains(windowPoint) { return true }
        }
        for child in trailing where child.wantsHover {
            if child.absoluteFrame.contains(windowPoint) { return true }
        }
        return false
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: proposed.width.isFinite ? proposed.width : 800, height: 40)
    }

    override func layoutSubviews() {
        var x: CGFloat = 8 + leadingInset
        for child in leading {
            let size = child.layoutSize(CGSize(width: 240, height: bounds.height))
            child.frame = CGRect(x: x, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
            child.layout()
            x += size.width + 8
        }
        var right = bounds.width
        if let captionButtons {
            let size = captionButtons.sizeThatFits(bounds.size)
            right -= size.width
            captionButtons.frame = CGRect(x: right, y: 0, width: size.width, height: bounds.height)
            captionButtons.layout()
            right -= 8
        } else {
            right -= 8
        }
        for child in trailing.reversed() {
            let size = child.layoutSize(CGSize(width: 240, height: bounds.height))
            right -= size.width
            child.frame = CGRect(x: right, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
            child.layout()
            right -= 4
        }
        let width = max(120, min(520, right - x - 24, bounds.width * 0.42))
        var centerX = ((bounds.width - width) / 2).rounded()
        centerX = min(max(centerX, x + 12), right - 12 - width)
        center.frame = CGRect(x: centerX, y: 6, width: width, height: bounds.height - 12)
        center.layout()
    }
}

/// A panel with a fixed-height header above stretching content.
private final class Pane: Widget {
    private let header: Widget
    private let headerHeight: CGFloat
    private let content: Widget

    init(background: Surface.Role, header: Widget, headerHeight: CGFloat, content: Widget) {
        self.header = header
        self.headerHeight = headerHeight
        self.content = content
        super.init()
        clipsToBounds = true
        addChild(Surface(background))
        addChild(header)
        addChild(content)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func layoutSubviews() {
        children.first?.frame = bounds
        children.first?.layout()
        header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: headerHeight)
        header.layout()
        content.frame = CGRect(x: 6, y: headerHeight, width: max(0, bounds.width - 12),
                               height: max(0, bounds.height - headerHeight))
        content.layout()
    }
}

/// Tabs above the editor; the tab strip disappears when nothing is open.
private final class EditorPane: Widget {
    private let tabs: EditorTabBar
    private let content: Widget

    init(tabs: EditorTabBar, content: Widget) {
        self.tabs = tabs
        self.content = content
        super.init()
        addChild(Surface(.editor))
        addChild(tabs)
        addChild(content)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func layoutSubviews() {
        children.first?.frame = bounds
        children.first?.layout()
        let tabHeight = tabs.tabs.isEmpty ? 0 : tabs.barHeight
        tabs.frame = CGRect(x: 0, y: 0, width: bounds.width, height: tabHeight)
        tabs.layout()
        content.frame = CGRect(x: 0, y: tabHeight, width: bounds.width, height: max(0, bounds.height - tabHeight))
        content.layout()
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
