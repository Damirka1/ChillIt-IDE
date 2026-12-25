import AlloyApp
import ChillItCore
import Foundation
import Synchronization

@MainActor
final class WorkspaceWindow {
    static let recentKey = "workspace.recent"
    static let settingsKey = "settings.editor"
    static let sdkSettingsKey = "settings.sdks"
    static let sessionKey = "workspace.session"
    /// Per-project tabs, run configuration, tree and bottom panel (ProjectStateStore).
    static let projectsKey = "workspace.projects"

    let root = OverlayHost()

    private struct OpenDocument {
        var saved: WorkspaceDocument
        let editor: CodeEditorWidget
        /// Built from the editor when needed: joining a large file on every keystroke is too slow.
        var text: String { editor.text }
        /// The editor revision whose text equals `saved`. Typing makes the document dirty at
        /// once; `checkCleanAfterTyping` clears it again if the edits were undone.
        var cleanRevision: UInt64
        var isDirty: Bool { editor.textRevision != cleanRevision }
    }

    private let context: AlloyAppContext
    private let renderer: TextRenderer
    private let input: WidgetInputHandler
    private let io = WorkspaceIO()
    let editorArea: EditorSplit
    private weak var lastFocused: Widget?
    /// The other half of a restored session, until its file is open.
    private var restoreSplit: (path: String, isVertical: Bool, isFirst: Bool, fraction: CGFloat)?
    private let topBar: TopBar
    private let menuButton: HamburgerMenuButton
    private let projectWidget: ProjectWidget
    private let branchWidget: BranchWidget
    private let leftStripe: ToolStripe
    private let rightStripe: ToolStripe
    private let projectStripeButton: ToolStripeButton
    private let runStripeButton: ToolStripeButton
    private let debugStripeButton: ToolStripeButton
    private let gitLogStripeButton: ToolStripeButton
    private let testsStripeButton: ToolStripeButton
    private let packagesStripeButton: ToolStripeButton
    private let problemsStripeButton: ToolStripeButton
    private let terminalStripeButton: ToolStripeButton
    private let notificationsStripeButton: ToolStripeButton
    private let structureStripeButton: ToolStripeButton
    private let monitoringStripeButton: ToolStripeButton
    private let androidStripeButton: ToolStripeButton
    private let logcatStripeButton: ToolStripeButton
    let logcatPane: LogcatPane
    let todoPane: TodoPane
    let hierarchyPane: HierarchyPane
    let pullsPane: PullRequestsPane
    let httpPane: HTTPPane
    private var httpTask: (id: UUID, task: Task<Void, Never>)?
    /// The `▶` icons of the shown `.http` file, by the state they were made for.
    private var httpIcons: (editor: ObjectIdentifier, revision: UInt64)?
    /// Which node of the hierarchy each request is for; nil for the root.
    private var hierarchyRequests: [Int: Int?] = [:]
    private let todoStripeButton: ToolStripeButton
    private var todoGeneration = 0
    private var bookmarksByPath: [String: (url: URL, marks: [Int: String])] = [:]
    /// The lines of open files with bookmarks, to follow edits.
    private var bookmarkLines: [String: [String]] = [:]
    private var snippetSession: SnippetSession?
    /// What the `.editorconfig` files say about each open file.
    private var fileStyles: [String: EditorConfig] = [:]
    /// A file waits for the servers before it gets its new name.
    private var fileRename: (request: Int, old: URL, name: String, deadline: Date)?
    private lazy var userTemplates = Self.readTemplates()
    private let aiStripeButton: ToolStripeButton
    private let chatsStripeButton: ToolStripeButton
    private let databaseStripeButton: ToolStripeButton
    private let openProjectButton = ToolStripeButton(.check, glyph: "check", accessibility: "OpenProject") {}
    private static let openProjectTabID = "openproject:workspace"
    let database: DatabaseWorkspace
    private var databaseTabTitles: [String: String] = [:]
    let openProject: OpenProjectOverlay
    private let accountButton: OpenProjectAccountButton
    let updates: UpdateController
    /// Started when the IDE has quit.
    private(set) var installerAfterQuit: URL?
    private let terminalPane: TerminalPane
    /// Each project's terminal tabs (keyed by `sessionPath`); the hidden ones keep running.
    private var projectTerminals: [String: TerminalGroup] = [:]
    private var allTerminals: [TerminalView] {
        var all = projectTerminals.values.flatMap(\.terminals)
        for terminal in terminalPane.group.terminals where !all.contains(where: { $0 === terminal }) { all.append(terminal) }
        return all
    }
    let runPane: RunPane
    private(set) var runConfigurations: [RunConfiguration] = []
    private var customRunConfigurations: [CustomRunConfiguration] = []
    private var runConfigOverlay: RunConfigurationOverlay?
    private var selectedRunName: String?
    private var swiftProducts: [String]?
    private var xcodeConfigurations: [RunConfiguration] = []
    /// A run waiting for pending saves to finish.
    private var runAfterSaving: RunConfiguration?
    /// A remembered configuration that background detection (Xcode, Android, Swift products) has not found yet.
    private var awaitedRunName: String?
    private var androidConfigurations: [RunConfiguration] = []
    private var nestedProjects: [NestedProject] = []
    private var androidProjectsRead = false
    /// nil until read, or without an Android SDK.
    private var androidDevices: [AndroidDevice]?
    private var androidDevicesRead = false
    /// `AndroidDevice.id` chosen for this project.
    private var androidDeviceID: String?
    private var androidRun: AndroidRun?
    private let androidEvents = AndroidRunInbox()
    private var showsDeviceMenu = false
    /// nil: under the toolbar's device button.
    private var deviceMenuAnchor: CGPoint?
    private var debugAfterSaving: (() -> Void)?
    private var preparingRun: (id: UUID, configuration: RunConfiguration)?
    let debugPane: DebugPane
    private var debugController: DebugController!
    /// Breakpoints per lowercased display path.
    private var breakpointsByPath: [String: (url: URL, lines: [Int: SourceBreakpoint])] = [:]
    /// Text of the open documents with breakpoints as of the last edit, to move them with their lines.
    private var breakpointLines: [String: [String]] = [:]
    /// A completion was inserted and its server is looking for the import.
    private var pendingImport: (request: Int, id: String, linesAbove: [String])?
    /// The text is being replaced with the version on disk; nobody typed it.
    private var isReloading = false
    /// Where the debugger stopped: lowercased display path and line.
    private var executionLocation: (key: String, line: Int)?
    private let gitLogPane: GitLogPane
    let testsPane: TestRunnerPane
    private let packagesPane: NuGetPane
    let rightPanel: RightToolPanel
    /// The launched program shown in Monitoring next to the IDE (nil: nothing runs).
    private struct MonitorTarget: Equatable {
        let app: UInt32?
        let label: String
    }
    private var monitorTarget: MonitorTarget?
    private var monitorRequest = UUID()
    private var bottomHost: BottomHost!
    private let treePicker: Picker
    private let treeMessage: Label
    private var treeView: ProjectTreeView = .workspace
    private var treeOptions: [ProjectTreeView] = []
    private var treeIndex: ProjectTreeIndex?
    private var treeDirectory: URL?
    private var creatingEntry: URL?
    private let browser: TreeViewWidget
    private let tabs: EditorTabBar
    private let status: ChillStatusBar
    private let split: SplitViewWidget
    private let rightSplit: SplitViewWidget
    private let verticalSplit: SplitViewWidget
    private let bottomPanel: BottomToolPanel
    private let editorPane: EditorPane
    private let findBar: FindReplaceBar
    private let conflictBar: ConflictBar
    /// A conflicted file on its way into a tab; its first conflict is shown then.
    private var pendingConflict: String?
    private var languageServices: LanguageServices!
    private lazy var agentQuestions = AgentQuestionQueue(wake: { [weak context] in context?.wakeFromBackground() })
    private let usageLenses = UsageLenses()
    private let inlayHints = InlayHintsController()
    private let aiCompletion = AIInlineCompletionController()
    private var aiInlineEditOverlay: AIInlineEditOverlay?
    private let stickyScroll = StickyScrollController()
    private let minimapController = MinimapController()
    private let testGutter = TestGutterController()
    private let gitEditor = GitEditorController()
    private let structuralSelection = StructuralSelectionController()
    private var gitHunkPopup: GitHunkPopup?
    private let editorHighlights = EditorHighlights()
    private let debugInline = DebugInlinePresenter()
    private lazy var debugValueInspector = DebugValueInspectorController(
        renderer: renderer, hostRoot: root, debugController: debugController
    )
    /// Latest diagnostics per lowercased display path.
    private var diagnosticsByPath: [String: (url: URL, items: [LSPDiagnostic])] = [:]
    private var completionPopup: CompletionPopup?
    private var completionRequest: Int?
    private var completionItems: [LSPCompletionItem] = []
    private var definitionRequest: Int?
    /// Documents a language server analyzes; only these show the inspection widget.
    private var analyzedDocuments: Set<String> = []
    let runToolbarGroup: RunToolbarGroup
    private let searchButton: IconButton
    private let captionButtons: WindowCaptionButtons?
    let notifications: NotificationStack
    private var searchOverlay: QuickSearchOverlay?
    /// Usages of a CodeLens declaration, opened under the link.
    private var usagesPopup: UsagesPopup?
    /// Settings of one breakpoint, opened next to its gutter dot.
    private var breakpointPopup: BreakpointPopup?
    /// Ctrl/Cmd+wheel travel not yet turned into a font size step (one wheel notch is 32 pt).
    private var zoomScroll: CGFloat = 0
    private var fileIndex: WorkspaceFileIndex?
    private var quickFileResults: [WorkspaceFileIndex.Entry] = []
    private var textResults: [TextSearchHit] = []
    private var textSearchGeneration = 0
    private var textSearchOptions = TextSearchOptions()
    /// Range to select once the document with this id finishes opening.
    private var pendingReveal: (id: String, line: Int, column: Int, length: Int)?
    /// Session state is written shortly after the last change.
    private var sessionDirtySince: Date?
    private var restoreRemaining = 0
    /// Tree folders to expand as their parents' listings arrive (lowercased display paths).
    private var pendingExpanded: Set<String> = []
    /// Restored files whose tabs were pinned (lowercased display paths).
    private var pendingPinned: Set<String> = []
    private var restoreActive: String?
    /// Caret positions from the saved session, keyed by lowercased display path.
    private var pendingCursor: [String: CodePosition] = [:]
    /// Disk changes already announced, so one external edit raises one balloon.
    private var announcedDiskChange: [String: String] = [:]
    private var dropdownOverlay: DropdownMenuOverlay?
    private weak var dropdownChevron: MenuChevron?
    var settingsOverlay: SettingsOverlay?
    private let localHistory = LocalHistoryStore()
    private let localHistoryQueue = DispatchQueue(label: "ChillItIDE.localHistory", qos: .utility)
    private var localHistoryOverlay: LocalHistoryOverlay?
    private var refactoringPreviewOverlay: RefactoringPreviewOverlay?
    private var inlineRenamePopup: InlineRenamePopup?
    /// Last Settings category, so reopening returns to it.
    var settingsCategory = 0
    private var keymap: [SettingsOverlay.Shortcut] = []
    private struct Usage {
        let url: URL
        let relativePath: String
        let line: Int
        let column: Int
        let preview: String
    }
    /// Find Usages results, and the ones the overlay's filter shows.
    private var usages: [Usage] = []
    private var shownUsages: [Usage] = []
    private var usageSymbol = ""
    private var referencesRequest: Int?
    private var formattingRequest: (request: Int, id: String, text: String)?
    private var renameRequest: (request: Int, oldName: String, newName: String)?
    private var signatureRequest: (request: Int, anchor: CGPoint)?
    private var signaturePopup: DocumentationPopup?
    private var signatureLine: Int?
    private var workspaceSymbolRequest: Int?
    private var workspaceSymbolQuery = ""
    private var workspaceSymbolResults: [LSPWorkspaceSymbol] = []
    /// Documents in the order they were last shown, most recent first.
    private var recentDocumentIDs: [String] = []
    private var shownRecent: [URL] = []
    /// Shortcuts that act on the editor and must not fire while a text field has focus.
    /// Commands that act only while the editor has the keyboard (elsewhere their keys go to the focused widget).
    private var editorOnlyIDs: Set<String> = []
    /// Every command's shortcut as registered, before the keymap's scheme and the user's changes.
    private var defaultShortcuts: [String: KeyChord?] = [:]
    private var keymapSettings = KeymapSettings.load()
    /// The chat is in the middle of the window and the editor is put away.
    private(set) var isChatMode = false
    private(set) lazy var chatMode = makeChatMode()
    private(set) var rebaseOverlay: RebaseOverlay?
    private(set) var pullRequestOverlay: PullRequestOverlay?
    private var stashMenu: (paths: [String], point: CGPoint)?
    /// The project of the opened chat while its folder is being read.
    private var followedProject: String?
    /// Set when a menu closes; the editor gets focus back unless an action focused a field.
    private var refocusEditor = false
    private lazy var quickDocumentation: QuickDocumentationController = {
        let controller = QuickDocumentationController(renderer: renderer, hostRoot: root, services: languageServices,
                                                      wake: { [weak context] in context?.wakeFromBackground() })
        controller.fileIndex = { [weak self] in self?.fileIndex }
        controller.openLines = { [weak self] url in self?.documents[url.path(percentEncoded: false)]?.editor.lines }
        controller.onNothingFound = { [weak self] in self?.status.setMessage(L("No documentation found")) }
        return controller
    }()
    private var symbolsRequest: (request: Int, id: String)?
    private var fileSymbols: [LSPSymbol] = []
    private var shownSymbols: [LSPSymbol] = []
    private var symbolsDocumentID: String?
    private var codeActionsRequest: (request: Int, id: String, anchor: CGPoint)?
    private var resolveRequest: (request: Int, id: String)?
    private var languageServersNeedRestart = false
    /// What the running commit reports when it is done.
    private var commitAction: String?
    private let aiKeys = AIKeyVault(store: SystemSecretStore.aiKeys)
    private var legacyAIKeys = false
    var settings = EditorSettings.load(from: UserDefaults.standard.data(forKey: WorkspaceWindow.settingsKey))
    /// Documents edited since their last save, with the time of the last edit (auto save after delay).
    private var pendingAutoSave: [String: Date] = [:]
    private var welcome: WelcomeView!
    private var folder: URL?
    private var folderEntries: [URL: [WorkspaceEntry]] = [:]
    private var pdfPanes: [String: PDFPane] = [:]
    private var largeFilePanes: [String: LargeFilePane] = [:]
    private var metadataPanes: [String: (editor: CodeEditorWidget, assembly: String, symbol: String)] = [:]
    private var markdownPanes: [String: MarkdownPane] = [:]
    private var documents: [String: OpenDocument] = [:]
    private var displayedID: String?
    /// The panels Ctrl+Shift+F12 hid, to bring them back on the next press.
    private var hiddenPanels: (sidebar: Bool, bottom: Bool, right: Bool)?
    /// A breakpoint Run to Cursor added, removed again at the next stop.
    private var runToCursorBreakpoint: (url: URL, line: Int)?
    /// Speed search in the project tree: what was typed and when.
    private var treeSearch = (text: "", time: TimeInterval(0))
    /// Text copied in the app, newest first, for Paste from History (Ctrl+Shift+V).
    private var clipboardHistory: [String] = []
    /// Every registered command, for Find Action (Ctrl+Shift+A).
    private var commandManager: ShortcutManager?
    private var shownActions: [CommandAction] = []
    /// When Shift was last tapped alone: a second tap soon after opens Search Everywhere.
    private var lastShiftTap: TimeInterval = 0
    /// Back and forward through jumps (Ctrl+Alt+Left/Right).
    private var navigation = NavigationHistory()
    /// The tab a back or forward step opens: showing it is not a jump of its own.
    private var navigatingToID: String?
    /// Ctrl+Tab steps through the tabs in the order they were used until Ctrl is released.
    private var tabSwitchOrder: [String]?
    private var tabSwitchIndex = 0
    /// Closed files and where their caret was, for Ctrl+Shift+T.
    private var closedTabs: [NavigationLocation] = []
    private var nextOpenRequest = 0
    private var opening = false
    private var saving: Set<String> = []
    /// Editor revision each in-flight save wrote; the document is clean if nothing changed since.
    private var savingRevision: [String: UInt64] = [:]
    /// When the user last edited, and the revisions already compared against the saved text.
    private var lastEditAt = Date.distantPast
    private var cleanCheckedRevision: [String: UInt64] = [:]
    var isBusy: Bool {
        #if DEBUG
        if openProject.previewInProgress { return true }
        #endif
        return opening || !saving.isEmpty || sessionDirtySince != nil || restoreRemaining > 0
    }
    private var appearance: Appearance
    private var sidebarFraction: CGFloat = 0.24
    private var sidebarVisible = true
    private var bottomFraction: CGFloat = 0.72
    private var bottomVisible = false
    private var rightFraction: CGFloat = 0.76
    private var rightVisible = false
    private let commitStripeButton: ToolStripeButton
    let commitPane: CommitPane
    private var sidebarHost: SidebarHost!
    private var projectEcosystem: ProjectEcosystem = []
    private(set) var gitSnapshot: GitSnapshot?
    /// Work on a task that starts when its branch is checked out.
    private var startingWork: (action: String, plan: OPWorkPlan)?
    /// Tasks given to the agent, by the chats whose copies are being made.
    private var assignedWork: [UUID: OPWorkPlan] = [:]
    private var messageWriter: CommitMessageWriter?
    /// Status per lowercased display path, for files and the folders that contain them.
    private var gitStatusByPath: [String: GitFileStatus.Kind] = [:]
    /// Visual diff tabs, keyed by tab id ("diff:<path>").
    private var diffViews: [String: (viewer: DiffViewerWidget, path: String)] = [:]
    private(set) var promptOverlay: TextPromptOverlay?
    private(set) var confirmOverlay: ConfirmOverlay?
    /// Runs when the documents with these ids are written, unless one of them could not be.
    /// `again`: edited while an earlier save of theirs was still running.
    private var afterSaving: (ids: [String], again: [String], action: () -> Void)?
    private var newProjectOverlay: NewProjectOverlay?

    init(context: AlloyAppContext, renderer: TextRenderer, appearance: Appearance) {
        openProject = OpenProjectOverlay(renderer)
        accountButton = OpenProjectAccountButton(renderer)
        updates = UpdateController(wake: { [weak context] in context?.wakeFromBackground() })
        Toolchain.configure(SDKSettings.load(from: UserDefaults.standard.data(forKey: WorkspaceWindow.sdkSettingsKey)))
        Toolchain.loadLoginShellPath()
        self.context = context
        self.renderer = renderer
        self.input = context.inputHandler
        self.appearance = appearance
        menuButton = HamburgerMenuButton {}
        projectWidget = ProjectWidget(renderer, projectName: "ChillIt") {}
        branchWidget = BranchWidget(renderer)
        projectStripeButton = ToolStripeButton(.folder, glyph: "tool-project", accessibility: L("Toggle Project Panel"), isActive: true) {}
        runStripeButton = ToolStripeButton(.play, glyph: "tool-run", accessibility: L("Run"), isActive: false) {}
        debugStripeButton = ToolStripeButton(.bug, glyph: "tool-debug", accessibility: L("Debug"), isActive: false) {}
        gitLogStripeButton = ToolStripeButton(.gitBranch, glyph: "tool-git-log", accessibility: L("Git Log"), isActive: false) {}
        testsStripeButton = ToolStripeButton(.check, glyph: "check", accessibility: L("Test Runner"), isActive: false) {}
        packagesStripeButton = ToolStripeButton(.code, accessibility: "NuGet", isActive: false) {}
        problemsStripeButton = ToolStripeButton(.warning, glyph: "tool-problems", accessibility: L("Toggle Problems Panel"), isActive: false) {}
        terminalStripeButton = ToolStripeButton(.terminal, glyph: "tool-terminal", accessibility: L("Terminal (Alt+F12)"), isActive: false) {}
        notificationsStripeButton = ToolStripeButton(.info, glyph: "tool-notifications", accessibility: L("Notifications"), isActive: false) {}
        structureStripeButton = ToolStripeButton(.code, glyph: "tool-structure", accessibility: L("Structure"), isActive: false) {}
        monitoringStripeButton = ToolStripeButton(.refresh, glyph: "history", accessibility: L("Monitoring"), isActive: false) {}
        logcatStripeButton = ToolStripeButton(.file, glyph: "tool-logcat", accessibility: "Logcat", isActive: false) {}
        logcatPane = LogcatPane(renderer: renderer)
        todoPane = TodoPane(renderer: renderer)
        hierarchyPane = HierarchyPane(renderer: renderer)
        pullsPane = PullRequestsPane(renderer: renderer)
        httpPane = HTTPPane(renderer: renderer)
        todoStripeButton = ToolStripeButton(.check, glyph: "tool-todo", accessibility: L("TODO and Bookmarks"), isActive: false) {}
        androidStripeButton = ToolStripeButton(.play, glyph: "tool-device", accessibility: "Android", isActive: false) {}
        aiStripeButton = ToolStripeButton(.code, glyph: "bulb", accessibility: L("AI Assistant"), isActive: false) {}
        chatsStripeButton = ToolStripeButton(.sidebar, glyph: "tool-chats", accessibility: L("Chats (\(KeyHint.toolWindow("3")))"), isActive: false) {}
        databaseStripeButton = ToolStripeButton(.sidebar, glyph: "tool-database", accessibility: L("Database"), isActive: false) {}
        terminalPane = TerminalPane(renderer: renderer)
        runPane = RunPane(renderer: renderer)
        debugPane = DebugPane(renderer: renderer)
        gitLogPane = GitLogPane(renderer: renderer)
        testsPane = TestRunnerPane(renderer: renderer)
        packagesPane = NuGetPane(renderer: renderer)
        rightPanel = RightToolPanel(renderer: renderer)
        database = DatabaseWorkspace(pane: rightPanel.databasePane, renderer: renderer,
                                     wake: { [weak context] in context?.wakeFromBackground() })
        commitStripeButton = ToolStripeButton(.gitBranch, glyph: "tool-commit", accessibility: L("Commit"), isActive: false) {}
        commitPane = CommitPane(renderer: renderer)
        treePicker = Picker(textRenderer: renderer, label: "", items: [L("Project")])
        treePicker.accessibilityLabel = L("Project view")
        treeMessage = Label(renderer, "", size: 12, role: .muted)
        treeMessage.isHitTestVisible = false
        browser = TreeViewWidget(textRenderer: renderer, rowHeight: 24)
        browser.animatesDisclosure = false
        tabs = EditorTabBar(textRenderer: renderer)
        status = ChillStatusBar(renderer: renderer)
        bottomPanel = BottomToolPanel(renderer: renderer) {}
        notifications = NotificationStack(renderer: renderer, wake: { [weak context] in context?.wakeFromBackground() })
        runToolbarGroup = RunToolbarGroup(renderer: renderer, targetName: "ChillIt")
        #if os(macOS)
        searchButton = IconButton(.search, glyph: "search", side: 28, iconSize: 16, accessibility: L("Search Everywhere (\(KeyHint.primary("o")))")) {}
        #else
        searchButton = IconButton(.search, glyph: "search", side: 28, iconSize: 16, accessibility: L("Search Everywhere (\(ShortcutLabel.text("Ctrl+O")))")) {}
        #endif

        tabs.style = .pill
        tabs.barHeight = 38
        tabs.closeIconTexture = ChillIcons.shared.uiGlyph("close")
        tabs.pinIconTexture = ChillIcons.shared.uiGlyph("pin")
        browser.indentPerLevel = 20
        browser.fontSize = 13
        ChillIcons.shared.style(browser)

        let up = IconButton(.arrowUp, side: 24, iconSize: 14, accessibility: L("Return to workspace or open parent folder")) {}
        #if os(Windows) || os(Linux)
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
        #if os(macOS)
        let topBarLeadingInset = max(context.titleBarLeadingInset, 70)
        #else
        let topBarLeadingInset = context.titleBarLeadingInset
        #endif
        let topBar = TopBar(
            leadingInset: topBarLeadingInset,
            leading: [menuButton, projectWidget, branchWidget],
            trailing: [runToolbarGroup, updates.button, searchButton, accountButton],
            captionButtons: windowControls
        )
        self.topBar = topBar

        let picker = treePicker
        let sidebarHeader = HStackWidget(alignment: .center, spacing: 4) {
            picker.frame(maxWidth: .infinity)
            up
        }
        let treeContent = ZStackWidget()
        treeContent.addChild(browser.frame(maxWidth: .infinity, maxHeight: .infinity))
        treeContent.addChild(treeMessage)
        let sidebarContent = Pane(header: sidebarHeader.padding(horizontal: 12, vertical: 0),
                                  headerHeight: 38, content: treeContent)
        let host = SidebarHost(project: sidebarContent, commit: commitPane)
        let sidebarIsland = Island(host, cornerRadius: 10)
        findBar = FindReplaceBar(renderer: renderer)
        conflictBar = ConflictBar(renderer: renderer)
        editorArea = EditorSplit(renderer: renderer)
        editorPane = EditorPane(renderer: renderer, tabs: tabs, findBar: findBar, conflictBar: conflictBar, content: editorArea)
        let editorIsland = Island(editorPane, cornerRadius: 10)
        split = SplitViewWidget(axis: .horizontal, fraction: sidebarFraction, first: sidebarIsland, second: editorIsland)
        split.minFirst = 180
        split.minSecond = 320
        split.dividerThickness = 6
        split.dividerLineThickness = 0
        split.dividerColor = .zero

        let rightIsland = Island(rightPanel, cornerRadius: 10)
        rightSplit = SplitViewWidget(axis: .horizontal, fraction: 1.0, first: split, second: rightIsland)
        rightSplit.minFirst = 360
        rightSplit.minSecond = 0
        rightSplit.dividerThickness = 0
        rightSplit.dividerLineThickness = 0
        rightSplit.dividerColor = .zero

        let bottom = BottomHost(panes: [
            .problems: bottomPanel,
            .terminal: terminalPane,
            .run: runPane,
            .debug: debugPane,
            .git: gitLogPane,
            .tests: testsPane,
            .packages: packagesPane,
            .logcat: logcatPane,
            .todo: todoPane,
            .hierarchy: hierarchyPane,
            .pulls: pullsPane,
            .http: httpPane
        ])
        let bottomIsland = Island(bottom, cornerRadius: 10)
        verticalSplit = SplitViewWidget(axis: .vertical, fraction: 1.0, first: rightSplit, second: bottomIsland)
        verticalSplit.minFirst = 220
        verticalSplit.minSecond = 0
        verticalSplit.dividerThickness = 0
        verticalSplit.dividerLineThickness = 0
        verticalSplit.dividerColor = .zero

        self.leftStripe = ToolStripe(
            top: [projectStripeButton, commitStripeButton, chatsStripeButton],
            bottom: [logcatStripeButton, runStripeButton, debugStripeButton, testsStripeButton, packagesStripeButton, gitLogStripeButton,
                     terminalStripeButton, todoStripeButton, problemsStripeButton]
        )
        self.rightStripe = ToolStripe(
            top: [aiStripeButton, databaseStripeButton, openProjectButton, notificationsStripeButton, structureStripeButton, monitoringStripeButton, androidStripeButton]
        )
        let body = WorkspaceBody(leftStripe: leftStripe, rightStripe: rightStripe, content: verticalSplit)

        root.hoverTooltip.style = { [weak self] in HoverHint.style(self?.root.theme) }
        root.addChild(Surface(.panel))
        root.addChild(VStackWidget {
            topBar.frame(maxWidth: .infinity)
            WorkspaceFill(body)
            status.frame(maxWidth: .infinity)
        }.frame(maxWidth: .infinity, maxHeight: .infinity))
        root.addChild(notifications)

        welcome = WelcomeView(
            renderer: renderer,
            onOpen: { [weak self] in self?.openFolderDialog() },
            onNewProject: { [weak self] in self?.presentNewProject() },
            onRecent: { [weak self] in self?.open(path: $0) }
        )
        menuButton.onPress = { [weak self] in self?.toggleMainMenu() }
        projectWidget.onPress = { [weak self] in self?.toggleProjectMenu() }
        sidebarHost = host
        projectStripeButton.onPress = { [weak self] in self?.showSidebarTool(.project) }
        commitStripeButton.onPress = { [weak self] in self?.showSidebarTool(.commit) }
        branchWidget.onPress = { [weak self] in self?.toggleBranchMenu() }
        commitPane.onRefresh = { [weak self] in self?.refreshGit() }
        commitPane.onOpenDiff = { [weak self] path in
            guard let self else { return }
            let isConflicted = self.gitSnapshot?.changes.contains { $0.path == path && $0.kind == .conflicted } == true
            if isConflicted { self.openConflict(path) } else { self.openDiff(path) }
        }
        commitPane.operationCard.onContinue = { [weak self] in self?.continueGitOperation(skipping: false) }
        commitPane.operationCard.onSkip = { [weak self] in self?.confirmSkippingCommit() }
        commitPane.operationCard.onAbort = { [weak self] in self?.confirmAbortingGitOperation() }
        conflictBar.onResolved = { [weak self] in self?.markShownFileResolved() }
        commitPane.onFileMenu = { [weak self] change, point in self?.presentCommitFileMenu(change, at: point) }
        commitPane.onCommit = { [weak self] message, paths in self?.commit(message: message, paths: paths, pushAfter: false) }
        commitPane.onCommitAndPush = { [weak self] message, paths in self?.commit(message: message, paths: paths, pushAfter: true) }
        commitPane.onWriteMessage = { [weak self] draft, paths in self?.writeCommitMessage(draft: draft, paths: paths) }
        commitPane.onStashMenu = { [weak self] paths, point in self?.showStashMenu(paths, at: point) }
        commitPane.onAmend = { [weak self] on in
            guard let self, let root = self.gitSnapshot?.root else { return }
            self.commitPane.setAmending(on)
            if on { self.io.gitRead(root) { .gitLastMessage(try $0.lastMessage()) } }
        }
        commitPane.onInitRepository = { [weak self] in self?.initializeGitRepository() }
        bottomHost = bottom
        todoStripeButton.onPress = { [weak self] in self?.showBottomTool(.todo) }
        httpPane.onCollapse = { [weak self] in self?.setBottomPanel(visible: false) }
        httpPane.onStop = { [weak self] in self?.httpTask?.task.cancel() }
        httpPane.onEnvironments = { [weak self] point in
            guard let self else { return }
            let names = (displayedID.flatMap { documents[$0]?.saved.url }).map { requestEnvironments(for: $0).keys.sorted() } ?? []
            var items: [DropdownMenuOverlay.Item] = [.action(icon: httpPane.environmentName == nil ? .check : nil, title: L("No environment")) { [weak self] in self?.httpPane.environmentName = nil }]
            items += names.map { name in
                .action(icon: httpPane.environmentName == name ? .check : nil, title: name) { [weak self] in self?.httpPane.environmentName = name }
            }
            if names.isEmpty { items.append(.action(icon: .info, title: L("Environments are in http-client.env.json"), enabled: false) {}) }
            presentDropdown(anchor: point, width: 300, items: items)
        }
        pullsPane.onCollapse = { [weak self] in self?.setBottomPanel(visible: false) }
        pullsPane.onRefresh = { [weak self] in self?.readPulls() }
        pullsPane.onBrowse = { [weak self] in if let url = URL(string: $0.url), url.scheme == "https" { self?.input.platform.openURL(url) } }
        pullsPane.onOpenFile = { [weak self] in self?.showDiff($2, for: $1, from: .pull($0.number)) }
        pullsPane.onLoadFiles = { [weak self] request in
            guard let self, let root = gitSnapshot?.root else { return }
            io.pulls(root) { gh in .pullFiles(request.number, Result { try gh.diff(request.number) }) }
        }
        pullsPane.onCheckOut = { [weak self] request in
            guard let self, let root = gitSnapshot?.root else { return }
            io.git(root, action: L("Checked out #\(request.number)")) { _ in try GitHubCLI(root: root).checkOut(request.number) }
        }
        pullsPane.onCreate = { [weak self] in
            guard let self, let root = gitSnapshot?.root else { return }
            io.pulls(root) { gh in let made = gh.suggestion(); return .pullSuggestion(title: made.title, body: made.body) }
        }
        hierarchyPane.onCollapse = { [weak self] in self?.setBottomPanel(visible: false) }
        hierarchyPane.onOpen = { [weak self] in self?.reveal($0.url, line: $0.line, column: $0.character, length: 0) }
        hierarchyPane.onChange = { [weak self] in self?.showHierarchy($0, again: true) }
        hierarchyPane.onExpand = { [weak self] node, item in
            guard let self, let request = languageServices.hierarchy(hierarchyPane.kind, of: item) else { return }
            hierarchyRequests[request] = node
        }
        todoPane.onCollapse = { [weak self] in self?.setBottomPanel(visible: false) }
        todoPane.onRefresh = { [weak self] in self?.findTodos() }
        todoPane.onOpen = { [weak self] in self?.reveal($0.url, line: $0.line, column: $0.column, length: 0) }
        todoPane.onMenu = { [weak self] mark, point in
            guard mark.isBookmark else { return }
            self?.presentDropdown(anchor: point, width: 220, items: [
                .action(icon: .trash, title: L("Remove Bookmark")) { [weak self] in self?.toggleBookmark(mark.url, line: mark.line, text: "") }
            ])
        }
        problemsStripeButton.onPress = { [weak self] in self?.showBottomTool(.problems) }
        terminalStripeButton.onPress = { [weak self] in self?.showBottomTool(.terminal) }
        runStripeButton.onPress = { [weak self] in self?.showBottomTool(.run) }
        debugStripeButton.onPress = { [weak self] in self?.showBottomTool(.debug) }
        gitLogStripeButton.onPress = { [weak self] in self?.showBottomTool(.git) }
        gitEditor.onOpenCommitInLog = { [weak self] hash in
            guard let self else { return }
            self.showBottomTool(.git)
            self.status.setMessage(L("Git commit \(String(hash.prefix(7)))"))
        }
        gitEditor.onStageHunk = { [weak self] hunk, relPath, root in
            guard let self else { return }
            let bufferText = self.displayedID.flatMap { self.documents[$0]?.editor.lines.joined(separator: "\n") }.map { $0 + "\n" } ?? ""
            let targetRange = hunk.newLineRange
            self.io.git(root, action: L("Staged hunk in \(relPath)")) { git in
                let indexText = (try? git.fileContent(at: "", path: relPath)) ?? ""
                guard let patch = GitInlineDiff.stagePatchAgainstIndex(
                    indexText: indexText,
                    bufferText: bufferText,
                    targetRange: targetRange,
                    path: relPath
                ) else { return }
                try git.stagePatch(patch)
            }
            self.dismissGitHunkPopup()
            self.gitEditor.invalidate()
        }
        gitEditor.onShowHunkPopup = { [weak self] hunk, point in
            self?.presentGitHunkPopup(hunk, at: point)
        }
        testsStripeButton.onPress = { [weak self] in self?.showBottomTool(.tests) }
        packagesStripeButton.onPress = { [weak self] in self?.showBottomTool(.packages) }
        notificationsStripeButton.onPress = { [weak self] in self?.showRightTool(.notifications) }
        structureStripeButton.onPress = { [weak self] in self?.showRightTool(.structure) }
        monitoringStripeButton.onPress = { [weak self] in self?.showRightTool(.monitoring) }
        logcatStripeButton.onPress = { [weak self] in self?.showBottomTool(.logcat) }
        androidStripeButton.onPress = { [weak self] in self?.showRightTool(.android) }
        connectAndroidPane()
        aiStripeButton.onPress = { [weak self] in self?.showRightTool(.ai) }
        chatsStripeButton.onPress = { [weak self] in self.map { $0.setChatMode(!$0.isChatMode) } }
        databaseStripeButton.onPress = { [weak self] in self?.showRightTool(.database) }
        connectDatabasePane()
        rightPanel.onCollapse = { [weak self] in self?.setRightPanel(visible: false) }
        configureAI(context: context)
        openProject.wake = { [weak context] in context?.wakeFromBackground() }
        openProject.imageStore = context.renderer.imageStore
        openProject.resetFocus = { [weak self] in
            if self?.openProject.parent != nil { self?.input.resignFirstResponder() }
        }
        openProject.open = { [weak self] in self?.input.platform.openURL($0) }
        openProject.onCopy = { [weak self] text in
            self?.input.platform.clipboardString = text
            self?.notifications.post(kind: .info, title: "OpenProject", message: L("Copied to clipboard"))
        }
        openProject.onShowMenu = { [weak self] anchor, top, width, items in
            self?.presentDropdown(anchor: anchor, width: width, items: items, anchorTop: top)
        }
        openProject.onAccountChange = { [weak self] in self?.accountButton.name = $0 }
        accountButton.onPress = { [weak self] in self?.showOpenProjectAccount() }
        connectUpdates()
        openProject.consent = { [weak self] in self?.rightPanel.aiPane.openProjectAgent = $0 }
        openProject.onDiscussWithAI = { [weak self] task in
            guard let self else { return }
            self.revealAI()
            let statusName = task.links["status"]?.name ?? L("Unknown")
            let prompt = L("Let's discuss OpenProject task #\(task.id) \"\(task.subject)\" (project: \(task.project.name), status: \(statusName)): ")
            self.rightPanel.aiPane.focusComposer(prefill: prompt)
            self.input.becomeFirstResponder(self.rightPanel.aiPane.promptField)
        }
        openProject.repository = { [weak self] in self?.gitSnapshot?.root }
        openProject.onStartWork = { [weak self] in self?.promptStartWork($0) }
        openProject.onAssign = { [weak self] in self?.promptAssignment($0) }
        openProject.agentChat = { [weak self] task in
            guard let self, let folder else { return nil }
            return rightPanel.aiPane.library.summaries(of: folder).first { $0.copy?.task == task }?.id
        }
        openProject.onShowChat = { [weak self] id in
            guard let self else { return }
            rightPanel.aiPane.openChat(id)
            revealAI()
        }
        openProject.onBreakDown = { [weak self] task in
            self?.revealAI()
            self?.rightPanel.aiPane.runAgent(OpenProjectOverlay.breakdownPrompt(task))
        }
        openProject.aiProfile = { [weak self] in
            guard let ai = self?.settings.ai, ai.enabled else { return nil }
            return ai.activeChatProfile
        }
        openProject.onNotice = { [weak self] title, message, isError in
            self?.notifications.post(kind: isError ? .warning : .info, title: title, message: message)
        }
        let hostActivity = input.onActivity
        input.onActivity = { [weak self] in
            hostActivity?()
            self?.openProject.noteActivity()
        }
        rightPanel.aiPane.onReviewOpenProjectDraft = { [weak self] in
            guard let self else { return }
            self.openOpenProjectTab()
            self.openProject.reviewAIDraft()
        }
        openProject.close = { [weak self] in
            guard let self else { return }
            self.input.resignFirstResponder()
            self.tabs.closeTab(id: Self.openProjectTabID)
        }
        openProjectButton.onPress = { [weak self] in
            guard let self else { return }
            if self.displayedID == Self.openProjectTabID {
                if let prev = self.recentDocumentIDs.first(where: { docID in docID != Self.openProjectTabID && self.tabs.tabs.contains(where: { $0.id == docID }) }) {
                    self.tabs.selectTab(id: prev)
                } else {
                    self.tabs.closeTab(id: Self.openProjectTabID)
                }
            } else {
                self.openOpenProjectTab()
            }
        }
        runPane.onCollapse = { [weak self] in self?.setBottomPanel(visible: false) }
        debugPane.onCollapse = { [weak self] in self?.setBottomPanel(visible: false) }
        gitLogPane.onCollapse = { [weak self] in self?.setBottomPanel(visible: false) }
        testsPane.onCoverage = { [weak self] in self?.showCoverage() }
        testsPane.onOpenFile = { [weak self] in self?.reveal($0, line: 0, column: 0, length: 0) }
        testsPane.onCollapse = { [weak self] in self?.setBottomPanel(visible: false) }
        testsPane.onAction = { [weak self] target, action in self?.runTests(action, on: target) }
        testGutter.onRunTest = { [weak self] symbol in self?.runGutterTest(symbol) }
        testsPane.onFindCause = { [weak self] target, test in self?.findCause(of: test, in: target) }
        testsPane.onShowChange = { [weak self] target, change, point in self?.showTestChange(change, in: target, at: point) }
        testGutter.onDebugTest = { [weak self] symbol in self?.debugGutterTest(symbol) }
        testGutter.onShowMenu = { [weak self] symbol, point in
            guard let self else { return }
            var items: [DropdownMenuOverlay.Item] = [
                .action(icon: .play, title: L("Run '\(symbol.name)'")) { [weak self] in self?.runGutterTest(symbol) },
                .action(icon: .bug, title: L("Debug Tests")) { [weak self] in self?.debugGutterTest(symbol) }
            ]
            if let target = testsPane.activeTarget,
               let failed = TestGutterDetector.matchingResults(for: symbol, in: testsPane.results).first(where: { $0.status == .failed }) {
                if let change = testsPane.change(of: failed), !change.files.isEmpty {
                    items.append(.action(icon: .gitBranch, title: L("What Changed")) { [weak self] in self?.showTestChange(change, in: target, at: point) })
                }
                if settings.ai.enabled {
                    items.append(.action(icon: .code, title: L("Find the Cause with AI")) { [weak self] in self?.findCause(of: failed, in: target) })
                }
            }
            let width = DropdownMenuOverlay.fittingWidth(renderer: renderer, items: items, minimum: 200, maximum: max(200, min(480, root.bounds.width - 16)))
            self.presentDropdown(anchor: point, width: width, items: items)
        }
        testsPane.onOpenSource = { [weak self] target, location in self?.openTestSource(location, in: target) }
        packagesPane.onCollapse = { [weak self] in self?.setBottomPanel(visible: false) }
        packagesPane.onAction = { [weak self] project, action in self?.runNuGet(action, project: project) }
        io.onDelivery.withLock { $0 = { [weak context] in context?.wakeFromBackground() } }
        gitLogPane.onHistory = { [weak self] id, branch, search, path, offset in
            guard let self, let folder = self.folder else { return }
            self.io.gitHistory(folder, id: id, branch: branch, search: search, path: path, offset: offset)
        }
        gitLogPane.onCommitMenu = { [weak self] commit, point in self?.showCommitMenu(commit, at: point) }
        gitLogPane.onFiles = { [weak self] root, id, commit in
            self?.io.gitCommitFiles(root, id: id, commit: commit)
        }
        gitLogPane.onDiff = { [weak self] root, id, commit, file in
            self?.io.gitCommitDiff(root, id: id, commit: commit, file: file)
        }
        runToolbarGroup.onSelectConfig = { [weak self] in self?.toggleRunMenu() }
        runToolbarGroup.onSelectDevice = { [weak self] in self?.toggleDeviceMenu() }
        runToolbarGroup.onRun = { [weak self] in self?.runSelected() }
        runToolbarGroup.onStop = { [weak self] in
            guard let self else { return }
            if self.debugController.isActive { self.stopDebugging() } else { self.stopRun() }
        }
        runPane.onRerun = { [weak self] in self?.runSelected() }
        runPane.onStop = { [weak self] in self?.stopRun() }
        runPane.terminal.onOutputQueued = { [weak context] in context?.wakeFromBackground() }
        connectLinks(of: runPane.terminal, plainClick: true)
        runPane.terminal.onExit = { [weak self] code in
            self?.runToolbarGroup.isRunning = false
            self?.runPane.isRunning = false
            self?.bottomPanel.recordLog(L("\(self?.runPane.title ?? "Run") finished with exit code \(code)"))
        }
        runToolbarGroup.onDebug = { [weak self] in self?.startDebugging() }
        debugController = DebugController(wake: { [weak context] in context?.wakeFromBackground() })
        // Adapters need not send a `continued` event for these requests (netcoredbg does not),
        // so the paused stack, variables and status are cleared here.
        debugPane.onResume = { [weak self] in self?.debugController.resume(); self?.handle(.continued) }
        debugPane.onStepOver = { [weak self] in self?.debugController.stepOver(); self?.handle(.continued) }
        debugPane.onStepInto = { [weak self] in self?.debugController.stepInto(); self?.handle(.continued) }
        debugPane.onStepOut = { [weak self] in self?.debugController.stepOut(); self?.handle(.continued) }
        debugPane.onExceptions = { [weak self] point in
            guard let self else { return }
            let now = debugController.exceptions
            let titles = [(DebugExceptions.never, L("Never Stop at Exceptions")), (.uncaught, L("Stop at Uncaught Exceptions")), (.all, L("Stop at Every Exception"))]
            presentDropdown(anchor: point, width: 280, items: titles.map { mode, title in
                .action(icon: mode == now ? .check : nil, title: title) { [weak self] in self?.debugController.exceptions = mode }
            })
        }
        debugPane.onStop = { [weak self] in self?.stopDebugging() }
        debugPane.onSelectFrame = { [weak self] frame in self?.showFrame(frame) }
        debugPane.onExpandVariable = { [weak self] reference in self?.debugController.loadChildren(of: reference) }
        debugPane.onWatchAdded = { [weak self] _ in
            guard let self else { return }
            self.debugPane.refreshWatches(using: self.debugController)
        }
        debugValueInspector.onAddWatch = { [weak self] expr in
            self?.debugPane.addWatch(expr)
            self?.showBottomTool(.debug)
        }
        debugValueInspector.onCopyToClipboard = { [weak self] text in
            self?.input.platform.clipboardString = text
        }
        debugValueInspector.onPresentContextMenu = { [weak self] items, point in
            self?.presentDropdown(anchor: point, width: 240, items: items)
        }
        debugValueInspector.onRefreshVariables = { [weak self] in
            guard let self, let frame = self.debugController.currentFrameID else { return }
            self.debugController.loadVariables(frame: frame)
            self.debugPane.refreshWatches(using: self.debugController)
        }
        debugInline.onClickVariable = { [weak self] name, line, editor in
            guard let self else { return }
            let col = editor.lines.indices.contains(line) ? editor.lines[line].count : 0
            let caret = editor.caretRect(for: editor.characterIndex(for: CodePosition(line: line, column: col)))
            let origin = editor.absoluteFrame.origin
            let pt = CGPoint(x: origin.x + caret.maxX + 12, y: origin.y + caret.maxY)
            self.debugValueInspector.inspectExpression(name, at: pt)
        }
        debugPane.console.onOutputQueued = { [weak context] in context?.wakeFromBackground() }
        connectLinks(of: debugPane.console, plainClick: true)
        terminalPane.onCollapse = { [weak self] in self?.setBottomPanel(visible: false) }
        terminalPane.onRestart = { [weak self] in
            guard let self else { return }
            self.terminalPane.terminal.stop()
            self.terminalPane.terminal.startIfNeeded(in: self.folder)
            self.input.becomeFirstResponder(self.terminalPane.terminal)
        }
        terminalPane.terminal.onOutputQueued = { [weak context] in context?.wakeFromBackground() }
        connectLinks(of: terminalPane.terminal, plainClick: false)
        terminalPane.onNewTerminal = { [weak self] in self?.newTerminalTab() }
        terminalPane.onSelectTerminal = { [weak self] index in self?.selectTerminalTab(index) }
        terminalPane.onCloseTerminal = { [weak self] index in self?.closeTerminalTab(index) }
        bottomPanel.onCollapse = { [weak self] in self?.setBottomPanel(visible: false) }
        searchButton.onPress = { [weak self] in self?.presentSearchEverywhere() }
        up.onPress = { [weak self] in
            guard let self else { return }
            if self.treeView != .workspace { self.selectTreeView(.workspace) }
            else { self.openParent() }
        }
        treePicker.onChange = { [weak self] index in
            guard let self, self.treeOptions.indices.contains(index) else { return }
            self.selectTreeView(self.treeOptions[index])
        }
        browser.onActivate = { [weak self] id in
            guard let self, let url = id.base as? URL else { return }
            self.browser.isPanelFocused = true
            if self.folderEntries.keys.contains(url) || self.isDirectory(url) {
                self.browser.toggleExpanded(id)
            } else {
                self.open(url)
            }
        }
        browser.onContextMenu = { [weak self] id, point in
            self?.browser.isPanelFocused = true
            self?.presentTreeMenu(for: id, at: point)
        }
        browser.onExpansionChange = { [weak self] id, expanded in
            guard let self, expanded, let url = id.base as? URL, self.folderEntries[url] == nil else { return }
            self.io.list(url, asRoot: false)
            self.root.requestAnimationTick()
        }
        tabs.onSelect = { [weak self] in self?.display($0) }
        editorArea.onSelect = { [weak self] in self?.goTo($0) }
        editorArea.onClose = { [weak self] id in
            guard let self else { return }
            if id == self.displayedID, let other = self.editorArea.otherID { self.goTo(other) }
            self.unsplitEditor()
        }
        tabs.onCloseRequest = { [weak self] in self?.closeTabs([$0]) }
        tabs.overflow = settings.tabOverflow == .wrap ? .wrap : .scroll
        tabs.onContextMenu = { [weak self] id, point in self?.presentTabMenu(for: id, at: point) }
        tabs.onUnpin = { [weak self] id in
            guard let self else { return }
            self.setPinned(!(self.tabs.tabs.first { $0.id == id }?.isPinned ?? false), id)
        }
        tabs.onClose = { [weak self] id in
            guard let self else { return }
            let isKept = self.database.consoles[id]?.protected == true
            if self.editorArea.otherID == id, !isKept { self.editorArea.unsplit() }
            if let console = self.database.consoles[id] {
                if console.protected {
                    let title = self.databaseTabTitles[id] ?? console.profile.name
                    let iconTex = ChillIcons.shared.uiGlyph("tool-terminal")
                    self.tabs.openTab(EditorTabItem(id: id, title: title, icon: .terminal, iconTexture: iconTex))
                    self.status.setMessage(L("Finish running queries, save SQL and resolve pending changes first."))
                    return
                }
                self.database.remove(id)
                self.databaseTabTitles[id] = nil
                self.markSessionDirty()
                if self.displayedID == id || self.tabs.tabs.isEmpty { self.goTo(self.editorArea.otherID ?? self.tabs.selectedID) }
                return
            }
            if let editor = self.documents[id]?.editor {
                self.closedTabs.removeAll { $0.id == id }
                self.closedTabs.append(NavigationLocation(id: id, line: editor.cursorLine, column: editor.cursorColumn))
                if self.closedTabs.count > 30 { self.closedTabs.removeFirst() }
            }
            self.pdfPanes[id] = nil
            self.largeFilePanes[id] = nil
            self.breakpointLines[id] = nil
            self.metadataPanes[id] = nil
            self.markdownPanes[id] = nil
            self.documents.removeValue(forKey: id)
            self.fileStyles[id] = nil
            self.bookmarkLines[id] = nil
            self.languageServices.close(id: id)
            self.analyzedDocuments.remove(id)
            self.dismissCompletion()
            self.announcedDiskChange[id] = nil
            self.diffViews[id] = nil
            self.markSessionDirty()
            self.refreshTabTitles()
            if self.displayedID == id || self.tabs.tabs.isEmpty { self.goTo(self.editorArea.otherID ?? self.tabs.selectedID) }
        }

        let shortcuts = ShortcutManager()
        commandManager = shortcuts
        shortcuts.register(id: "open", title: L("Open Path"), shortcut: KeyChord(.character("o"), modifiers: .primary)) {
            [weak self] in self?.presentSearchEverywhere()
        }
        shortcuts.register(id: "save", title: L("Save"), shortcut: KeyChord(.character("s"), modifiers: .primary)) {
            [weak self] in self?.saveSelected()
        }
        shortcuts.register(id: "settings", title: L("Settings"),
                           shortcut: KeyChord(.character("s"), modifiers: [.primary, .alt])) {
            [weak self] in self?.presentSettings()
        }
        shortcuts.register(id: "findInFiles", title: L("Find in Files"),
                           shortcut: KeyChord(.character("f"), modifiers: [.primary, .shift])) {
            [weak self] in self?.presentSearchEverywhere(.text)
        }
        shortcuts.register(id: "terminal", title: L("Terminal"), shortcut: KeyChord(.f12, modifiers: .alt)) {
            [weak self] in self?.showBottomTool(.terminal)
        }
        shortcuts.register(id: "stepOver", title: L("Step Over"), shortcut: KeyChord(.f8)) {
            [weak self] in self?.debugController.stepOver(); self?.handle(.continued)
        }
        shortcuts.register(id: "stepInto", title: L("Step Into"), shortcut: KeyChord(.f7)) {
            [weak self] in self?.debugController.stepInto(); self?.handle(.continued)
        }
        shortcuts.register(id: "stepOut", title: L("Step Out"), shortcut: KeyChord(.f8, modifiers: .shift)) {
            [weak self] in self?.debugController.stepOut(); self?.handle(.continued)
        }
        shortcuts.register(id: "resume", title: L("Resume Program"), shortcut: KeyChord(.f9)) {
            [weak self] in self?.debugController.resume(); self?.handle(.continued)
        }
        shortcuts.register(id: "complete", title: L("Code Completion"),
                           shortcut: KeyChord(.character(" "), modifiers: .primary)) {
            [weak self] in self?.requestCompletion()
        }
        shortcuts.register(id: "definition", title: L("Go to Declaration"),
                           shortcut: KeyChord(.character("b"), modifiers: .primary)) {
            [weak self] in self?.goToDefinition()
        }
        shortcuts.register(id: "implementation", title: L("Go to Implementation"),
                           shortcut: KeyChord(.character("b"), modifiers: [.primary, .alt])) {
            [weak self] in self?.goToDefinition(method: "textDocument/implementation")
        }
        shortcuts.register(id: "typeDeclaration", title: L("Go to Type Declaration"),
                           shortcut: KeyChord(.character("b"), modifiers: [.primary, .shift])) {
            [weak self] in self?.goToDefinition(method: "textDocument/typeDefinition")
        }
        shortcuts.register(id: "chooseRun", title: L("Choose and Run Configuration"),
                           shortcut: KeyChord(.f10, modifiers: [.alt, .shift])) {
            [weak self] in self?.toggleRunMenu()
        }
        shortcuts.register(id: "definitionF12", title: L("Go to Declaration"), shortcut: KeyChord(.f12)) {
            [weak self] in self?.goToDefinition()
        }
        shortcuts.register(id: "findUsages", title: L("Find Usages"), shortcut: KeyChord(.f7, modifiers: .alt)) {
            [weak self] in self?.findUsages()
        }
        shortcuts.register(id: "pullRequests", title: L("Pull Requests"), shortcut: nil) { [weak self] in
            guard let self, gitSnapshot != nil, !(bottomVisible && bottomHost.tool == .pulls) else { return }
            showBottomTool(.pulls)
        }
        shortcuts.register(id: "sendRequest", title: L("Send the HTTP Request"), shortcut: nil) { [weak self] in
            guard let self, let id = displayedID, let document = documents[id], HTTPRequestFile.isRequestFile(document.saved.url.lastPathComponent) else { return }
            sendRequest(at: document.editor.cursorLine, in: id)
        }
        shortcuts.register(id: "callHierarchy", title: L("Call Hierarchy"), shortcut: KeyChord(.character("h"), modifiers: [.control, .alt])) {
            [weak self] in self?.showHierarchy(.callers)
        }
        shortcuts.register(id: "typeHierarchy", title: L("Type Hierarchy"), shortcut: KeyChord(.character("h"), modifiers: [.control, .shift])) {
            [weak self] in self?.showHierarchy(.subtypes)
        }
        shortcuts.register(id: "findUsagesF12", title: L("Find Usages"), shortcut: KeyChord(.f12, modifiers: .shift)) {
            [weak self] in self?.findUsages()
        }
        shortcuts.register(id: "rename", title: L("Rename Symbol"), shortcut: KeyChord(.f6, modifiers: .shift)) {
            [weak self] in self?.promptRenameSymbol()
        }
        // F2 / Shift+F2 go through the file's problems, as in JetBrains IDEs; Rename is Shift+F6.
        shortcuts.register(id: "nextProblem", title: L("Next Problem"), shortcut: KeyChord(.f2)) {
            [weak self] in self?.goToProblem(forward: true)
        }
        shortcuts.register(id: "previousProblem", title: L("Previous Problem"), shortcut: KeyChord(.f2, modifiers: .shift)) {
            [weak self] in self?.goToProblem(forward: false)
        }
        shortcuts.register(id: "reformat", title: L("Reformat File"),
                           shortcut: KeyChord(.character("l"), modifiers: [.primary, .alt])) {
            [weak self] in self?.reformatFile()
        }
        shortcuts.register(id: "quickDoc", title: L("Quick Documentation"),
                           shortcut: KeyChord(.character("q"), modifiers: .control)) {
            [weak self] in self?.showQuickDocumentation()
        }
        shortcuts.register(id: "quickDocF1", title: L("Quick Documentation"), shortcut: KeyChord(.f1)) {
            [weak self] in self?.showQuickDocumentation()
        }
        let lineCommands: [(String, String, KeyChord, () -> Void)] = [
            ("commentLine", L("Comment with Line Comment"), KeyChord(.character("/"), modifiers: .primary),
             { [weak self] in self?.toggleLineComment() }),
            ("duplicateLine", L("Duplicate Line or Selection"), KeyChord(.character("d"), modifiers: .primary),
             { [weak self] in self?.applyLineEdit { LineEditing.duplicate($0, range: $1) } }),
            ("addNextOccurrence", L("Add Next Occurrence"), KeyChord(.character("j"), modifiers: .alt),
             { [weak self] in
                 guard let self, self.settings.multiCursorEnabled, let id = self.displayedID else { return }
                 self.documents[id]?.editor.addNextOccurrence()
             }),
            ("selectAllOccurrences", L("Select All Occurrences"), KeyChord(.character("l"), modifiers: [.primary, .shift]),
             { [weak self] in
                 guard let self, self.settings.multiCursorEnabled, let id = self.displayedID else { return }
                 self.documents[id]?.editor.selectAllOccurrences()
             }),
            ("addCursorAbove", L("Add Cursor Above"), KeyChord(.up, modifiers: [.control, .alt]),
             { [weak self] in
                 guard let self, self.settings.multiCursorEnabled, let id = self.displayedID else { return }
                 self.documents[id]?.editor.addCursorAbove()
             }),
            ("addCursorBelow", L("Add Cursor Below"), KeyChord(.down, modifiers: [.control, .alt]),
             { [weak self] in
                 guard let self, self.settings.multiCursorEnabled, let id = self.displayedID else { return }
                 self.documents[id]?.editor.addCursorBelow()
             }),
            ("moveStatementUp", L("Move Statement Up"), KeyChord(.up, modifiers: Self.statementModifiers),
             { [weak self] in self?.applyLineEdit { CodeEditing.moveStatement($0, range: $1, up: true) } }),
            ("moveStatementDown", L("Move Statement Down"), KeyChord(.down, modifiers: Self.statementModifiers),
             { [weak self] in self?.applyLineEdit { CodeEditing.moveStatement($0, range: $1, up: false) } }),
            ("joinLines", L("Join Lines"), KeyChord(.character("j"), modifiers: [.primary, .shift]),
             { [weak self] in self?.joinLines() }),
            ("blockComment", L("Comment with Block Comment"), KeyChord(.character("/"), modifiers: [.primary, .shift]),
             { [weak self] in self?.toggleBlockComment() }),
            ("toggleCase", L("Toggle Case"), KeyChord(.character("u"), modifiers: [.primary, .shift]),
             { [weak self] in self?.toggleCase() }),
            ("matchingBracket", L("Move Caret to Matching Bracket"), KeyChord(.character("m"), modifiers: [.primary, .shift]),
             { [weak self] in self?.moveToMatchingBracket() }),
            ("blockStart", L("Move Caret to Code Block Start"), KeyChord(.character("["), modifiers: Self.blockEdgeModifiers),
             { [weak self] in self?.moveToBlockEdge(end: false) }),
            ("blockEnd", L("Move Caret to Code Block End"), KeyChord(.character("]"), modifiers: Self.blockEdgeModifiers),
             { [weak self] in self?.moveToBlockEdge(end: true) }),
            ("newLineBelow", L("Start New Line"), KeyChord(.return, modifiers: .shift),
             { [weak self] in self?.startNewLine(above: false) }),
            ("newLineAbove", L("Start New Line Before Current"), KeyChord(.return, modifiers: [.primary, .alt]),
             { [weak self] in self?.startNewLine(above: true) }),
            ("unselectOccurrence", L("Unselect Occurrence"), KeyChord(.character("j"), modifiers: [.alt, .shift]),
             { [weak self] in self?.shownEditor?.removeLastOccurrence() }),
            ("caretsAtLineEnds", L("Add Carets to Ends of Selected Lines"), KeyChord(.character("i"), modifiers: [.alt, .shift]),
             { [weak self] in self?.shownEditor?.addCursorsAtLineEnds() }),
            ("fold", L("Fold Code Block"), KeyChord(.character("["), modifiers: Self.foldModifiers),
             { [weak self] in self?.shownEditor?.foldAtCaret() }),
            ("unfold", L("Unfold Code Block"), KeyChord(.character("]"), modifiers: Self.foldModifiers),
             { [weak self] in self?.shownEditor?.unfoldAtCaret() }),
            ("foldAll", L("Fold All"), KeyChord(.character("["), modifiers: Self.foldAllModifiers),
             { [weak self] in self?.shownEditor?.foldAll() }),
            ("unfoldAll", L("Unfold All"), KeyChord(.character("]"), modifiers: Self.foldAllModifiers),
             { [weak self] in self?.shownEditor?.unfoldAll() }),
            ("nextMethod", L("Next Method"), KeyChord(.down, modifiers: Self.methodModifiers),
             { [weak self] in self?.moveToMethod(forward: true) }),
            ("previousMethod", L("Previous Method"), KeyChord(.up, modifiers: Self.methodModifiers),
             { [weak self] in self?.moveToMethod(forward: false) }),
            ("pasteFromHistory", L("Paste from History"), KeyChord(.character("v"), modifiers: [.primary, .shift]),
             { [weak self] in self?.showClipboardHistory() }),
            // Ctrl+Backspace deletes a word in the editor itself.
            ("deleteLine", L("Delete Line"), KeyChord(.character("k"), modifiers: [.primary, .shift]),
             { [weak self] in self?.applyLineEdit { LineEditing.delete($0, range: $1) } }),
            ("moveLineUp", L("Move Line Up"), KeyChord(.up, modifiers: [.alt, .shift]),
             { [weak self] in self?.applyLineEdit { LineEditing.move($0, range: $1, up: true) } }),
            ("moveLineDown", L("Move Line Down"), KeyChord(.down, modifiers: [.alt, .shift]),
             { [weak self] in self?.applyLineEdit { LineEditing.move($0, range: $1, up: false) } }),
            ("expandSelection", L("Expand Selection"),
             {
                 #if os(macOS)
                 KeyChord(.up, modifiers: .alt)
                 #else
                 KeyChord(.character("w"), modifiers: .control)
                 #endif
             }(),
             { [weak self] in
                 guard let self, let id = self.displayedID, let doc = self.documents[id] else { return }
                 let lang = SourceLanguage(fileName: doc.saved.url.lastPathComponent)
                 self.structuralSelection.expand(editor: doc.editor, documentID: id, language: lang,
                                                 services: self.languageServices, enabled: self.settings.structuralSelectionEnabled)
             }),
            ("shrinkSelection", L("Shrink Selection"),
             {
                 #if os(macOS)
                 KeyChord(.down, modifiers: .alt)
                 #else
                 KeyChord(.character("w"), modifiers: [.control, .shift])
                 #endif
             }(),
             { [weak self] in
                 guard let self, let id = self.displayedID, let doc = self.documents[id] else { return }
                 self.structuralSelection.shrink(editor: doc.editor, enabled: self.settings.structuralSelectionEnabled)
             }),
        ]
        for (id, title, chord, handler) in lineCommands {
            shortcuts.register(id: id, title: title, shortcut: chord, handler: handler)
            editorOnlyIDs.insert(id)
        }
        shortcuts.register(id: "goToLine", title: L("Go to Line"),
                           shortcut: KeyChord(.character("l"), modifiers: .primary)) {
            [weak self] in self?.promptGoToLine()
        }
        shortcuts.register(id: "recentFiles", title: L("Recent Files"),
                           shortcut: KeyChord(.character("e"), modifiers: .primary)) {
            [weak self] in self?.presentSearchEverywhere(.recent)
        }
        shortcuts.register(id: "goToSymbol", title: L("Go to Symbol"),
                           shortcut: KeyChord(.character("o"), modifiers: [.primary, .alt])) {
            [weak self] in self?.presentSearchEverywhere(.symbols)
        }
        shortcuts.register(id: "goToSymbolJetBrains", title: L("Go to Symbol"),
                           shortcut: KeyChord(.character("n"), modifiers: [.primary, .alt, .shift])) {
            [weak self] in self?.presentSearchEverywhere(.symbols)
        }
        shortcuts.register(id: "goToClass", title: L("Go to Class"), shortcut: KeyChord(.character("n"), modifiers: .primary)) {
            [weak self] in self?.presentSearchEverywhere(.symbols)
        }
        shortcuts.register(id: "goToFile", title: L("Go to File"),
                           shortcut: KeyChord(.character("n"), modifiers: [.primary, .shift])) {
            [weak self] in self?.presentSearchEverywhere(.files)
        }
        shortcuts.register(id: "findAction", title: L("Find Action"),
                           shortcut: KeyChord(.character("a"), modifiers: [.primary, .shift])) {
            [weak self] in self?.presentSearchEverywhere(.actions)
        }
        // Ctrl+G as in most editors; Ctrl+L (Cmd+L) stays.
        shortcuts.register(id: "goToLineG", title: L("Go to Line"), shortcut: KeyChord(.character("g"), modifiers: .control)) {
            [weak self] in self?.promptGoToLine()
        }
        shortcuts.register(id: "parameterInfo", title: L("Parameter Info"),
                           shortcut: KeyChord(.character("p"), modifiers: .primary)) {
            [weak self] in self?.requestSignatureHelp()
        }
        shortcuts.register(id: "fileStructure", title: L("File Structure"),
                           shortcut: KeyChord(.f12, modifiers: .primary)) {
            [weak self] in self?.showFileStructure()
        }
        shortcuts.register(id: "contextActions", title: L("Show Context Actions"),
                           shortcut: KeyChord(.return, modifiers: .alt)) {
            [weak self] in self?.showContextActions()
        }
        shortcuts.register(id: "find", title: L("Find"), shortcut: KeyChord(.character("f"), modifiers: .primary)) {
            [weak self] in
            guard let self else { return }
            // In a terminal, Run or Debug console: search its output.
            if let terminal = self.input.focusedWidget as? TerminalView {
                terminal.showFind()
                return
            }
            if let field = self.input.focusedWidget as? TerminalFindField {
                field.selectAll()
                return
            }
            self.openFind(replace: false)
        }
        shortcuts.register(id: "replace", title: L("Replace"), shortcut: KeyChord(.character("h"), modifiers: .primary)) {
            [weak self] in self?.openFind(replace: true)
        }
        shortcuts.register(id: "findNext", title: L("Find Next"), shortcut: KeyChord(.f3)) {
            [weak self] in self?.findBar.findNext()
        }
        shortcuts.register(id: "findPrevious", title: L("Find Previous"), shortcut: KeyChord(.f3, modifiers: .shift)) {
            [weak self] in self?.findBar.findPrevious()
        }
        shortcuts.register(id: "nextGitChange", title: L("Next Git Change"), shortcut: KeyChord(.down, modifiers: [.control, .alt, .shift])) {
            [weak self] in self?.gitEditor.navigateChange(forward: true)
        }
        shortcuts.register(id: "prevGitChange", title: L("Previous Git Change"), shortcut: KeyChord(.up, modifiers: [.control, .alt, .shift])) {
            [weak self] in self?.gitEditor.navigateChange(forward: false)
        }
        // Ctrl+B is Go to Declaration; tool windows take Alt+digit (Cmd+digit on macOS), as in JetBrains IDEs.
        #if os(macOS)
        let toolModifier: KeyModifiers = .command
        #else
        let toolModifier: KeyModifiers = .alt
        #endif
        let toolWindows: [(String, String, Character, () -> Void)] = [
            ("sidebar", L("Project"), "1", { [weak self] in self?.showSidebarTool(.project) }),
            ("commitTool", L("Commit"), "0", { [weak self] in self?.showSidebarTool(.commit) }),
            ("chatMode", L("Chats"), "3", { [weak self] in self.map { $0.setChatMode(!$0.isChatMode) } }),
            ("runTool", L("Run"), "4", { [weak self] in self?.showBottomTool(.run) }),
            ("debugTool", L("Debug"), "5", { [weak self] in self?.showBottomTool(.debug) }),
            ("problemsTool", L("Problems"), "6", { [weak self] in self?.showBottomTool(.problems) }),
            ("gitTool", L("Git Log"), "9", { [weak self] in self?.showBottomTool(.git) }),
        ]
        for (id, title, digit, handler) in toolWindows {
            shortcuts.register(id: id, title: title, shortcut: KeyChord(.character(digit), modifiers: toolModifier), handler: handler)
        }
        shortcuts.register(id: "splitRight", title: L("Split Editor"), shortcut: KeyChord(.character("\\"), modifiers: .primary)) {
            [weak self] in
            guard let self else { return }
            if self.editorArea.isSplit { self.unsplitEditor() } else { self.splitEditor(.horizontal) }
        }
        shortcuts.register(id: "otherHalf", title: L("Go to the Other Half"), shortcut: KeyChord(.character("\\"), modifiers: [.primary, .alt])) {
            [weak self] in self?.goTo(self?.editorArea.otherID)
        }
        shortcuts.register(id: "commit", title: L("Commit"), shortcut: KeyChord(.character("k"), modifiers: .primary)) {
            [weak self] in
            guard let self else { return }
            if !(self.sidebarVisible && self.sidebarHost.tool == .commit) { self.showSidebarTool(.commit) }
        }
        shortcuts.register(id: "selectInTree", title: L("Select Opened File"), shortcut: KeyChord(.f1, modifiers: .alt)) {
            [weak self] in self?.revealShownFileInTree()
        }
        shortcuts.register(id: "hideAllPanels", title: L("Hide All Tool Windows"), shortcut: KeyChord(.f12, modifiers: [.primary, .shift])) {
            [weak self] in self?.toggleAllPanels()
        }
        shortcuts.register(id: "build", title: L("Build Project"), shortcut: KeyChord(.f9, modifiers: .primary)) {
            [weak self] in self?.buildProject()
        }
        shortcuts.register(id: "toggleBreakpoint", title: L("Toggle Breakpoint"), shortcut: KeyChord(.f8, modifiers: .primary)) {
            [weak self] in
            guard let self, let here = self.caretSourceLine else { return }
            self.toggleBreakpoint(url: here.url, line: here.line, askCondition: false)
        }
        shortcuts.register(id: "toggleBookmark", title: L("Toggle Bookmark"), shortcut: KeyChord(.f11)) { [weak self] in
            guard let self, let id = self.displayedID, let document = self.documents[id] else { return }
            let line = document.editor.cursorLine
            self.toggleBookmark(document.saved.url, line: line, text: document.editor.lines[line])
        }
        shortcuts.register(id: "showBookmarks", title: L("TODO and Bookmarks"), shortcut: KeyChord(.f11, modifiers: [.primary])) {
            [weak self] in self?.showBottomTool(.todo)
        }
        shortcuts.register(id: "editServers", title: L("Edit MCP Servers"), shortcut: nil) { [weak self] in self?.editUserFile(MCPServerConfig.file, example: MCPServerConfig.example) }
        shortcuts.register(id: "editTemplates", title: L("Edit Code Templates"), shortcut: nil) { [weak self] in self?.editTemplates() }
        shortcuts.register(id: "editBreakpoint", title: L("Edit Breakpoint"), shortcut: KeyChord(.f8, modifiers: [.primary, .shift])) {
            [weak self] in
            guard let self, let here = self.caretSourceLine else { return }
            self.toggleBreakpoint(url: here.url, line: here.line, askCondition: true)
        }
        shortcuts.register(id: "runToCursor", title: L("Run to Cursor"), shortcut: KeyChord(.f9, modifiers: .alt)) {
            [weak self] in self?.runToCursor()
        }
        shortcuts.register(id: "evaluate", title: L("Evaluate Expression"), shortcut: KeyChord(.f8, modifiers: .alt)) {
            [weak self] in self?.evaluateAtCaret()
        }
        shortcuts.register(id: "recentLocations", title: L("Recent Locations"), shortcut: KeyChord(.character("e"), modifiers: [.primary, .shift])) {
            [weak self] in self?.showRecentLocations()
        }
        // Git: Ctrl+K commits (above), Ctrl+Alt+K pushes, Ctrl+T updates the project, Ctrl+Alt+Z rolls back the file.
        shortcuts.register(id: "push", title: L("Push"), shortcut: KeyChord(.character("k"), modifiers: [.primary, .alt])) {
            [weak self] in
            guard let self, let root = self.gitSnapshot?.root else { return }
            self.gitPush(root: root)
        }
        shortcuts.register(id: "updateProject", title: L("Update Project"), shortcut: KeyChord(.character("t"), modifiers: .primary)) {
            [weak self] in
            guard let self, let root = self.gitSnapshot?.root else { return }
            self.gitPull(root: root, strategy: .fastForwardOnly)
        }
        shortcuts.register(id: "rollbackFile", title: L("Rollback File"), shortcut: KeyChord(.character("z"), modifiers: [.primary, .alt])) {
            [weak self] in self?.rollbackShownFile()
        }
        // Run, Debug and Stop: Shift+F10 / Shift+F9 / Ctrl+F2 (Ctrl+R / Ctrl+D / Cmd+F2 on macOS).
        #if os(macOS)
        let runChord = KeyChord(.character("r"), modifiers: .control), debugChord = KeyChord(.character("d"), modifiers: .control)
        #else
        let runChord = KeyChord(.f10, modifiers: .shift), debugChord = KeyChord(.f9, modifiers: .shift)
        #endif
        shortcuts.register(id: "run", title: L("Run"), shortcut: runChord) { [weak self] in self?.runSelected() }
        shortcuts.register(id: "debug", title: L("Debug"), shortcut: debugChord) {
            [weak self] in
            guard let self else { return }
            // While paused the same key continues, as F5 does in VS Code.
            if self.debugController.isActive && self.debugPane.isPaused {
                self.debugController.resume()
                self.handle(.continued)
            } else {
                self.startDebugging()
            }
        }
        shortcuts.register(id: "stop", title: L("Stop"), shortcut: KeyChord(.f2, modifiers: .primary)) { [weak self] in self?.stopRun() }
        shortcuts.register(id: "aiAssistant", title: L("AI Assistant"),
                           shortcut: KeyChord(.character("i"), modifiers: [.primary, .shift])) {
            [weak self] in self?.showRightTool(.ai)
        }
        // Ctrl+K is Commit; Ctrl+I opens inline AI editing, as in VS Code.
        shortcuts.register(id: "aiInlineEdit", title: L("Edit with AI"),
                           shortcut: KeyChord(.character("i"), modifiers: .primary)) {
            [weak self] in self?.presentAIInlineEdit()
        }
        // Tabs and back/forward. Ctrl+W stays Expand Selection on Windows, so closing a tab is Ctrl+F4.
        #if os(macOS)
        let closeTabChord = KeyChord(.character("w"), modifiers: .command)
        let nextTabChord = KeyChord(.character("]"), modifiers: [.command, .shift])
        let previousTabChord = KeyChord(.character("["), modifiers: [.command, .shift])
        let backChord = KeyChord(.character("["), modifiers: .command)
        let forwardChord = KeyChord(.character("]"), modifiers: .command)
        #else
        let closeTabChord = KeyChord(.f4, modifiers: .control)
        let nextTabChord = KeyChord(.right, modifiers: .alt)
        let previousTabChord = KeyChord(.left, modifiers: .alt)
        let backChord = KeyChord(.left, modifiers: [.control, .alt])
        let forwardChord = KeyChord(.right, modifiers: [.control, .alt])
        #endif
        shortcuts.register(id: "closeTab", title: L("Close Tab"), shortcut: closeTabChord) { [weak self] in
            guard let self else { return }
            if self.terminalHasFocus {
                self.closeTerminalTab(self.terminalPane.group.selected)
                return
            }
            guard let id = self.tabs.selectedID else { return }
            self.closeTabs([id])
        }
        shortcuts.register(id: "closeAllTabs", title: L("Close All Tabs"), shortcut: KeyChord(.f4, modifiers: [.primary, .shift])) {
            [weak self] in
            guard let self else { return }
            self.closeTabs(self.tabs.tabs.filter { !$0.isPinned }.map(\.id))
        }
        shortcuts.register(id: "reopenTab", title: L("Reopen Closed Tab"), shortcut: KeyChord(.character("t"), modifiers: [.primary, .shift])) {
            [weak self] in
            guard let self else { return }
            if self.terminalHasFocus { self.newTerminalTab() } else { self.reopenClosedTab() }
        }
        shortcuts.register(id: "nextTab", title: L("Next Tab"), shortcut: nextTabChord) { [weak self] in self?.selectAdjacentTab(1) }
        shortcuts.register(id: "previousTab", title: L("Previous Tab"), shortcut: previousTabChord) { [weak self] in self?.selectAdjacentTab(-1) }
        shortcuts.register(id: "newTerminal", title: L("New Terminal"), shortcut: KeyChord(.f12, modifiers: [.alt, .shift])) {
            [weak self] in self?.newTerminalTab()
        }
        shortcuts.register(id: "switchTab", title: L("Switch Tab"), shortcut: KeyChord(.tab, modifiers: .control)) {
            [weak self] in self?.switchTab(reverse: false)
        }
        shortcuts.register(id: "switchTabBack", title: L("Switch Tab"), shortcut: KeyChord(.tab, modifiers: [.control, .shift])) {
            [weak self] in self?.switchTab(reverse: true)
        }
        shortcuts.register(id: "back", title: L("Back"), shortcut: backChord) { [weak self] in self?.navigate(back: true) }
        shortcuts.register(id: "forward", title: L("Forward"), shortcut: forwardChord) { [weak self] in self?.navigate(back: false) }
        shortcuts.register(id: "aiComplete", title: L("Trigger AI Inline Completion"),
                           shortcut: KeyChord(.character("\\"), modifiers: .alt)) {
            [weak self] in self?.aiCompletion.triggerNow()
        }
        for command in shortcuts.commands { defaultShortcuts[command.id] = command.shortcut }
        applyKeymap()
        input.globalKeyInterceptor = { [weak self] event in
            if let question = self?.confirmOverlay {
                question.handleKey(event)
                return true
            }
            if let self, let rebase = self.rebaseOverlay, self.promptOverlay == nil, self.dropdownOverlay == nil {
                rebase.handleKey(event)
                return true
            }
            if let self, let request = self.pullRequestOverlay {
                // What is not for the dialog goes to its fields, never to commands of the window behind it.
                if request.handleKey(event, moveFocus: { self.input.becomeFirstResponder($0) }) { return true }
                return !(self.input.focusedWidget === request.titleField || self.input.focusedWidget === request.bodyField)
            }
            self?.keepFocusInChats()
            // Recording a new shortcut in Settings: the keys go to the recorder, not to commands.
            if self?.input.focusedWidget is KeyCaptureButton { return false }
            // Before a copy or cut replaces the clipboard, keep what it held for Paste from History.
            if let self, event.phase == .down, event.modifiers.contains(.primary), case .character(let c) = event.physicalKey,
               c == "c" || c == "x" || c == "C" || c == "X" {
                self.rememberClipboard()
            }
            // Shift pressed twice alone: Search Everywhere.
            if let self, event.phase == .down {
                if event.key == .shift, event.modifiers.subtracting(.shift).isEmpty, !event.isRepeat {
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - self.lastShiftTap < 0.4 {
                        self.lastShiftTap = 0
                        self.presentSearchEverywhere(.files)
                        return true
                    }
                    self.lastShiftTap = now
                } else {
                    self.lastShiftTap = 0
                }
            }
            // Releasing Ctrl (or pressing another key) ends a Ctrl+Tab round.
            if let self, self.tabSwitchOrder != nil,
               (event.phase == .up && event.key == .control) || (event.phase == .down && ![.tab, .control, .shift].contains(event.key)) {
                self.tabSwitchOrder = nil
            }
            if let self, self.displayedID == Self.openProjectTabID, self.openProject.parent != nil {
                let aiFocused = self.input.focusedWidget === self.rightPanel.aiPane.promptField
                let textFieldFocused = self.input.focusedWidget is TextField
                let allowInField = event.key == .escape || (event.key == .return && event.modifiers.contains(.primary))
                if !aiFocused && (!textFieldFocused || allowInField) && self.openProject.handleKey(event) { return true }
            }
            if event.phase == .down, let self, self.quickDocumentation.isVisible,
               ![.shift, .control, .option, .command].contains(event.key) {
                self.quickDocumentation.dismiss()
                if event.key == .escape { return true }
            }
            if event.phase == .down, let self, let overlay = self.aiInlineEditOverlay {
                if overlay.handleKey(event) { return true }
            }
            if event.phase == .down, let self, self.completionPopup != nil, self.handleCompletionKey(event) {
                return true
            }
            if event.phase == .down, let self,
               let id = self.displayedID, let console = self.database.consoles[id],
               self.input.focusedWidget === console.editor {
                if event.key == .return && event.modifiers.contains(.primary) {
                    console.execute(all: event.modifiers.contains(.shift))
                    return true
                }
                if event.key == .character(" ") && event.modifiers == .control {
                    console.complete()
                    return true
                }
            }
            if event.phase == .down, let self, self.completionPopup == nil,
               let focusedEditor = self.input.focusedWidget as? CodeEditorWidget,
               !(self.displayedID.flatMap({ self.database.consoles[$0]?.editor }) === focusedEditor),
               self.aiCompletion.handleKey(event, in: focusedEditor) {
                return true
            }
            if event.phase == .down, let self, self.handleSnippetKey(event) { return true }
            if event.phase == .down, let self, self.handleTreeKey(event) {
                return true
            }
            if event.phase == .down, event.key == .escape, let self, let popup = self.breakpointPopup {
                popup.finish()
                return true
            }
            if event.phase == .down, let self, let popup = self.usagesPopup {
                if event.key == .escape {
                    self.dismissUsagesPopup()
                    return true
                }
                if popup.handleKey(event) { return true }
            }
            if event.phase == .down, event.key == .escape, let self, self.debugValueInspector.hasActivePopup {
                self.debugValueInspector.dismissPopup()
                return true
            }
            if event.phase == .down, event.key == .escape, let self, self.signaturePopup != nil {
                self.dismissSignatureHelp()
                return true
            }
            if event.phase == .down, event.key == .escape, !(self?.input.focusedWidget is TreeRenameField) {
                if self?.promptOverlay != nil {
                    self?.dismissPrompt()
                    return true
                }
                if self?.runConfigOverlay != nil {
                    self?.dismissRunConfigurationEditor()
                    return true
                }
                if self?.newProjectOverlay != nil {
                    self?.dismissNewProject()
                    return true
                }
                if self?.inlineRenamePopup != nil {
                    self?.dismissInlineRename()
                    return true
                }
                if self?.refactoringPreviewOverlay != nil {
                    self?.dismissRefactoringPreview()
                    return true
                }
                if self?.gitHunkPopup != nil {
                    self?.dismissGitHunkPopup()
                    return true
                }
                if self?.localHistoryOverlay != nil {
                    self?.dismissLocalHistory()
                    return true
                }
                if self?.dropdownOverlay != nil {
                    self?.dismissDropdown()
                    return true
                }
                if self?.settingsOverlay != nil {
                    self?.dismissSettings()
                    return true
                }
                if self?.searchOverlay != nil {
                    self?.dismissSearchEverywhere()
                    return true
                }
                if self?.findBar.isOpen == true {
                    self?.closeFind()
                    return true
                }
            }
            if event.phase == .down, let overlay = self?.searchOverlay {
                if event.key == .up { overlay.moveSelection(-1); return true }
                if event.key == .down { overlay.moveSelection(1); return true }
            }
            if let self, let matched = shortcuts.commands.first(where: { $0.shortcut?.matches(event) == true }) {
                if self.editorOnlyIDs.contains(matched.id), !(self.input.focusedWidget is CodeEditorWidget) { return false }
                if self.isChatMode, event.phase == .down, self.handleInChatMode(matched.id) { return true }
            }
            return shortcuts.handleKey(event)
        }

        applyTheme()
        if UserDefaults.standard.string(forKey: "workspace.sidebar") == "commit" {
            showSidebarTool(.commit)
        }
        if UserDefaults.standard.string(forKey: "workspace.rightTool") == "openproject+ai" { openProjectButton.onPress(); showRightTool(.ai) }
        else if UserDefaults.standard.string(forKey: "workspace.rightTool") == "openproject" {
            openProjectButton.onPress()
        } else if let rightToolArg = UserDefaults.standard.string(forKey: "workspace.rightTool"),
           let tool = RightToolPanel.Tool(rawValue: rightToolArg) {
            showRightTool(tool)
        }
        context.onWindowActivated = { [weak self] in
            self?.checkOpenDocuments()
            self?.refreshGit()
        }
        split.onDragEnded = { [weak self] _ in self?.markSessionDirty() }
        verticalSplit.onDragEnded = { [weak self] _ in self?.markSessionDirty() }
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
        findBar.onClose = { [weak self] in self?.closeFind() }
        findBar.onBeforeReplaceAll = { [weak self] in
            guard let self, let id = self.displayedID, let doc = self.documents[id] else { return }
            self.recordLocalHistory(url: doc.saved.url, text: doc.text, label: L("Before Replace All"))
        }
        languageServices = LanguageServices(wake: { [weak context] in context?.wakeFromBackground() })
        languageServices.isEnabled = { [settings] in settings.languageServerEnabled($0) }
        languageServices.hasUnsavedText = { [weak self] id in self?.documents[id]?.isDirty == true }
        for terminal in [terminalPane.terminal, runPane.terminal] { apply(settings, to: terminal) }
        languageServices.onLog = { [weak self] in self?.bottomPanel.recordLog($0) }
        usageLenses.onSelect = { [weak self] name, locations, anchor in
            self?.referencesRequest = nil
            self?.usageSymbol = name
            self?.showReferences(locations, near: anchor)
        }
        usageLenses.authorProvider = { [weak self] lines in
            guard let self, let change = self.gitEditor.lastChange(in: lines) else { return nil }
            let others = change.otherAuthors > 0 ? " +\(change.otherAuthors)" : ""
            guard let author = change.author, let hash = change.hash else { return (L("You\(others), uncommitted"), nil) }
            return ("\(author)\(others), \(GitBlameLine.relativeDate(from: change.date))", hash)
        }
        usageLenses.onOpenCommit = { [weak self] hash in self?.gitEditor.onOpenCommitInLog?(hash) }
        gitEditor.onBlameChange = { [weak self] in self?.usageLenses.refreshRows() }
        input.onModifiedScroll = { [weak self] point, delta, modifiers in
            guard let self, modifiers == .primary, self.isEditor(at: point) else { return false }
            self.zoomEditor(by: delta.y)
            return true
        }
        languageServices.onMissingServer = { [weak self] entry in
            self?.notifications.post(kind: .info, title: L("\(entry.name) is not installed"),
                                     message: L("Code analysis and completion need it. \(entry.installHint)"),
                                     actions: [.init(title: L("Dismiss")) {}])
        }
        bottomPanel.onOpenLocation = { [weak self] url, line, column in
            self?.reveal(url, line: line, column: column, length: 0)
        }
        welcome.setRecent(recentWorkspaces)
        context.onOpenRecentItem = { [weak self] path in self?.open(path: path) }
        publishRecentProjects()
        pruneLocalHistory()
        updateToolPanelVisibility()
        if displayedID == nil { display(nil) }
        if UserDefaults.standard.bool(forKey: "workspace.demoNotification") {
            notifications.post(
                kind: .warning,
                title: L("File changed on disk"),
                message: L("The open document was modified outside ChillIt IDE. Reload to keep changes in sync."),
                actions: [
                    .init(title: L("Show Problems")) { [weak self] in self?.setBottomPanel(visible: true) },
                    .init(title: L("Dismiss")) {}
                ]
            )
        }
    }

    func open(path: String) {
        let path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }
        open(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
    }

    // MARK: - Benchmark hooks

    var isOpening: Bool { opening }
    var openFolder: URL? { folder }
    var isIndexing: Bool { folder != nil && fileIndex == nil }
    var displayedDocumentURL: URL? { displayedID.flatMap { documents[$0]?.saved.url ?? pdfPanes[$0]?.url ?? largeFilePanes[$0]?.url } }

    var activeLargeFilePane: LargeFilePane? { displayedID.flatMap { largeFilePanes[$0] } }

    /// Types `text` at the caret of the shown editor, as a key press would.
    func benchmarkType(_ text: String) {
        guard let id = displayedID, let editor = documents[id]?.editor else { return }
        let caret = editor.caretIndex
        editor.replaceCharacters(in: caret..<caret, with: text, recordUndo: true)
    }

    #if DEBUG
    /// Screenshot runs with an OpenProject preview flag open the OpenProject tab once the session is restored.
    private var capturePreviewPending: Bool = {
        let defaults = UserDefaults.standard
        return defaults.string(forKey: "capture.path") != nil
            && ["previewList", "previewTask", "previewConflict", "previewSignIn"].contains { defaults.bool(forKey: $0) }
    }()
    #endif

    func update() {
        #if DEBUG
        if capturePreviewPending, !opening, restoreRemaining == 0 {
            capturePreviewPending = false
            openOpenProjectTab()
        }
        #endif
        for pane in pdfPanes.values where pane.update() { root.requestAnimationTick() }
        for pane in largeFilePanes.values where pane.update() { root.requestAnimationTick() }
        newProjectOverlay?.update()
        updates.tick()
        for terminal in allTerminals { terminal.drain() }
        runPane.terminal.drain()
        drainAndroidRun()
        for event in debugController.drain() { handle(event) }
        drainAIKeys()
        if let pending = runAfterSaving, saving.isEmpty {
            runAfterSaving = nil
            start(pending)
        }
        if let pending = afterSaving, !pending.ids.contains(where: saving.contains) {
            afterSaving = nil
            if !pending.again.isEmpty {
                afterSaving = (pending.ids, [], pending.action)
                for id in pending.again { save(id) }
                root.requestAnimationTick()
            } else if !pending.ids.contains(where: { documents[$0]?.isDirty == true }) {
                pending.action()
            }
            // Otherwise a file could not be written: it stays open with its edits, and the notification says why.
        }
        if let pending = debugAfterSaving, saving.isEmpty {
            debugAfterSaving = nil
            pending()
        }
        agentQuestions.serve(languageServices)
        for event in languageServices.drain(activeID: displayedID) {
            root.requestAnimationTick()
            handle(event)
        }
        let source = displayedID.flatMap { documents[$0] }
        let activeEditor = source?.editor ?? displayedID.flatMap { metadataPanes[$0]?.editor }
        editorHighlights.update(editor: activeEditor,
                                language: source.map { SourceLanguage(fileName: $0.saved.url.lastPathComponent) } ?? .csharp,
                                settings: settings, conflicts: conflictBar.blocks, swapsSides: conflictBar.swapsSides, wake: { [weak context] in context?.wakeFromBackground() })
        if settings.showUsageCounts, let id = displayedID, let document = documents[id] {
            usageLenses.update(id: id, editor: document.editor, services: languageServices, renderer: renderer)
        }
        inlayHints.update(id: displayedID, editor: source?.editor, services: languageServices, settings: settings)
        aiCompletion.update(
            id: displayedID,
            fileName: source?.saved.url.lastPathComponent,
            language: source.map { SourceLanguage(fileName: $0.saved.url.lastPathComponent) } ?? .plainText,
            editor: source?.editor,
            settings: settings,
            baseLSPHints: inlayHints.currentHints,
            renderer: renderer
        )
        rightPanel.aiPane.tick()
        if isChatMode { updateChatMode() }
        rightPanel.androidPane.tick()
        database.events.drain()
        logcatPane.tick()
        tickCommitMessage()
        openProject.tick()
        aiInlineEditOverlay?.tick()
        stickyScroll.update(
            id: displayedID,
            editor: source?.editor,
            language: source.map { SourceLanguage(fileName: $0.saved.url.lastPathComponent) } ?? .plainText,
            services: languageServices,
            enabled: settings.stickyScroll,
            wake: { [weak context] in context?.wakeFromBackground() }
        )
        minimapController.update(
            editor: source?.editor,
            documentID: displayedID,
            language: source.map { SourceLanguage(fileName: $0.saved.url.lastPathComponent) } ?? .plainText,
            services: languageServices,
            enabled: settings.showMinimap,
            wake: { [weak context] in context?.wakeFromBackground() }
        )
        debugInline.apply(
            to: source?.editor,
            sourceKey: source.map { Self.debugSourceKey($0.saved.url) },
            language: source.map { SourceLanguage(fileName: $0.saved.url.lastPathComponent) } ?? .plainText,
            enabled: settings.showInlineDebugValues
        )
        debugValueInspector.tick()
        runToolbarGroup.showsRerun = runPane.isRunning && !debugController.isActive
        quickDocumentation.tick(displayedID: displayedID)
        for deadline in [debugValueInspector.deadline, quickDocumentation.deadline] { Widget.requestAnimationTick(at: deadline) }
        let shownFailures = testGutter.assertionMarkers
        testGutter.update(
            editor: source?.editor,
            fileName: source?.saved.url.lastPathComponent,
            language: source.map { SourceLanguage(fileName: $0.saved.url.lastPathComponent) } ?? .plainText,
            enabled: settings.showTestGutterIcons && source.map { !HTTPRequestFile.isRequestFile($0.saved.url.lastPathComponent) } != false,
            renderer: renderer,
            wake: { [weak context] in context?.wakeFromBackground() }
        )
        // The gutter knows the failed lines only now, after the results came.
        if testGutter.assertionMarkers != shownFailures, let displayedID { applyMarkers(to: displayedID) }
        followFocusInSplit()
        updateRequestIcons()
        updateBookmarks()
        if let pending = fileRename, pending.deadline <= Date() {
            fileRename = nil
            finishRename(pending.old, to: pending.name, edit: nil)
        }
        gitEditor.update(
            editor: source?.editor,
            url: source?.saved.url,
            repoRoot: gitSnapshot?.root,
            settings: settings,
            debugInlineActive: debugInline.isActive,
            wake: { [weak context] in context?.wakeFromBackground() }
        )
        checkCleanAfterTyping()
        if refocusEditor {
            refocusEditor = false
            if !(input.focusedWidget is TextField), !(input.focusedWidget is CodeEditorWidget), !(input.focusedWidget is TerminalView),
               promptOverlay == nil, searchOverlay == nil, settingsOverlay == nil, newProjectOverlay == nil,
               runConfigOverlay == nil, aiInlineEditOverlay == nil,
               let id = displayedID, let editor = documents[id]?.editor {
                input.becomeFirstResponder(editor)
            }
        }
        let completions = io.drain()
        // What they change is picked up by the checks above, on the next frame.
        if !completions.isEmpty { root.requestAnimationTick() }
        for completion in completions {
            switch completion {
            case .opened(let request, let result):
                guard request == nextOpenRequest else { continue }
                opening = false
                switch result {
                case .success(.directory(let url, let entries)):
                    bottomPanel.recordLog(L("Opened folder \(url.lastPathComponent) (\(entries.count) items)"))
                    showFolder(url, entries: entries)
                case .success(.pdf(let url)):
                    showPDF(url)
                case .success(.largeFile(let url, let size)):
                    showLargeFile(url, size: size)
                case .success(.document(let document)):
                    bottomPanel.recordLog(L("Opened \(document.url.lastPathComponent)"))
                    showDocument(document)
                case .failure(let error):
                    status.setMessage("")
                    bottomPanel.recordProblem(error.localizedDescription)
                    notifications.post(
                        kind: .error,
                        title: L("Unable to open file"),
                        message: error.localizedDescription,
                        actions: [
                            .init(title: L("Show Problems")) { [weak self] in self?.setBottomPanel(visible: true) },
                            .init(title: L("Dismiss")) {}
                        ]
                    )
                }
            case .listed(let url, let result, let asRoot):
                if !asRoot, let folder, url != folder, WorkspacePaths.relative(url, to: folder) == nil { continue }
                switch result {
                case .success(let entries):
                    if asRoot {
                        showFolder(url, entries: entries)
                    } else {
                        folderEntries[url] = entries
                        rebuildTree()
                    }
                    expandPendingFolders(in: entries)
                case .failure(let error):
                    if !asRoot && url == treeDirectory { selectTreeView(.workspace) }
                    if asRoot { followedProject = nil }
                    bottomPanel.recordProblem(error.localizedDescription)
                    notifications.post(
                        kind: .error,
                        title: L("Unable to read folder"),
                        message: error.localizedDescription,
                        actions: [
                            .init(title: L("Show Problems")) { [weak self] in self?.setBottomPanel(visible: true) }
                        ]
                    )
                }
            case .restored(let url, let result):
                restoreRemaining = max(0, restoreRemaining - 1)
                if case .success(.document(let document)) = result {
                    showDocument(document)
                    if pendingPinned.remove(Self.sessionPath(document.url)) != nil,
                       let id = documents.first(where: { $0.value.saved.url == document.url })?.key {
                        tabs.setPinned(true, for: id)
                    }
                } else if case .success(.pdf(let url)) = result {
                    showPDF(url)
                    if pendingPinned.remove(Self.sessionPath(url)) != nil { tabs.setPinned(true, for: url.path(percentEncoded: false)) }
                } else if case .success(.largeFile(let url, let size)) = result {
                    showLargeFile(url, size: size)
                    if pendingPinned.remove(Self.sessionPath(url)) != nil { tabs.setPinned(true, for: url.path(percentEncoded: false)) }
                } else if case .failure(let error) = result {
                    bottomPanel.recordProblem(L("Could not reopen \(url.lastPathComponent): \(error.localizedDescription)"))
                }
                if restoreRemaining == 0, let active = restoreActive {
                    restoreActive = nil
                    if let id = documents.first(where: { Self.sessionPath($0.value.saved.url) == active })?.key ?? pdfPanes.first(where: { Self.sessionPath($0.value.url) == active })?.key ?? largeFilePanes.first(where: { Self.sessionPath($0.value.url) == active })?.key {
                        tabs.selectTab(id: id)
                    }
                    if let split = restoreSplit, let other = tabs.tabs.first(where: { tab in
                        (documents[tab.id]?.saved.url ?? pdfPanes[tab.id]?.url).map(Self.sessionPath) == split.path
                    })?.id, other != displayedID, let view = tabView(other) {
                        editorArea.split(split.isVertical ? .vertical : .horizontal, otherID: other, title: tabTitle(other), view,
                                         otherFirst: split.isFirst, fraction: split.fraction)
                        applyMarkers(to: other)
                    }
                    restoreSplit = nil
                }
            case .diskChecked(let changes):
                handleDiskChanges(changes)
            case .filesChanged(let changedFolder, let change):
                guard changedFolder == folder else { continue }
                checkOpenDocuments()
                readFileStyles()
                if change.affectsList { refreshTree() } else { refreshGit() }
            case .swiftProducts(let productFolder, let products):
                guard productFolder == folder else { continue }
                swiftProducts = products
                refreshRunConfigurations()
            case .indexed(let index, let targets, let tree):
                guard index.root == folder else { continue }
                fileIndex = index
                if bottomVisible && bottomHost.tool == .todo { findTodos() }
                treeIndex = tree
                updateTreePicker()
                if treeView.usesIndex {
                    rebuildTree()
                    if index.isTruncated { status.setMessage(L("Project view limited to the first \(index.entries.count) indexed files")) }
                }
                testsPane.setTargets(targets)
                let projects = index.entries.filter { $0.name.hasSuffix(".csproj") }.map(\.url)
                packagesPane.setProjects(projects, relativeTo: index.root, visible: bottomVisible && bottomHost.tool == .packages)
                io.readXcodeProjects(index)
                io.readNestedProjects(index)
                io.readAndroidProjects(index)
                refreshRunConfigurations()
                if let overlay = searchOverlay { runQuickSearch(overlay.mode, overlay.field.text) }
            case .tests(let id, let result):
                testsPane.finish(id, result)
                showTestResults()
            case .agentTests(let root, let target, let action, let report):
                guard ChatLibrary.key(root) == ChatLibrary.key(folder) else { continue }
                testsPane.adopt(report, of: action, on: target)
                showTestResults()
            case .testChanges(let target, let changes):
                testsPane.showChanges(changes, in: target)
            case .metrics(let id, let ide, let app):
                guard id == monitorRequest else { continue }
                rightPanel.updateMetrics(ide: ide, app: app)
            case .nuget(let id, let result):
                if packagesPane.finish(id, result) {
                    reloadCSharpAnalysis()
                    refreshGit()
                    checkOpenDocuments()
                }
            case .xcodeProjects(let projectFolder, let configs, let errors):
                guard projectFolder == folder else { continue }
                xcodeConfigurations = configs
                refreshRunConfigurations()
                for error in errors { bottomPanel.recordProblem(error) }
            case .nestedProjects(let projectFolder, let projects):
                guard projectFolder == folder else { continue }
                nestedProjects = projects
                refreshRunConfigurations()
            case .androidProjects(let projectFolder, let configs):
                guard projectFolder == folder else { continue }
                androidConfigurations = configs
                androidProjectsRead = true
                refreshRunConfigurations()
                updateToolPanelVisibility()
                if !configs.isEmpty { readAndroidDevices() }
            case .androidDevices(let devices):
                androidDevices = devices
                androidDevicesRead = true
                updateDevicePicker()
                if showsDeviceMenu, dropdownOverlay != nil { presentDeviceMenu() }
            case .runExecutable(let id, let result):
                guard let pending = preparingRun, pending.id == id else { continue }
                preparingRun = nil
                switch result {
                case .success(let program):
                    let launch = RunConfiguration(name: program.lastPathComponent, kind: pending.configuration.kind,
                                                  command: [WorkspacePaths.display(program)], directory: pending.configuration.directory)
                    runPane.terminal.run(launch.terminalCommandLine, in: launch.directory)
                case .failure(let error):
                    runPane.terminal.appendOutput(error.localizedDescription + "\n")
                    runPane.isRunning = false
                    runToolbarGroup.isRunning = false
                }
            case .todosFound(let generation, let hits, let isTruncated):
                guard generation == todoGeneration else { continue }
                todoPane.show(todos: hits.map { .init(url: $0.url, path: $0.relativePath, line: $0.line, column: $0.column, text: $0.preview) },
                              isTruncated: isTruncated)
            case .textSearched(let generation, let hits, let isTruncated):
                guard generation == textSearchGeneration else { continue }
                showTextResults(hits, isTruncated: isTruncated)
            case .replacementPlanned(let generation, let edit, let plan, let isTruncated):
                guard generation == textSearchGeneration, let overlay = searchOverlay else { continue }
                if isTruncated {
                    overlay.setStatus(L("Too many matches to replace at once. Narrow the search."))
                } else if edit.changes.isEmpty {
                    overlay.setStatus(L("Nothing to replace"))
                } else {
                    dismissSearchEverywhere()
                    showEditPreview(plan, title: L("Replace in files"))
                }
            case .gitState(let gitFolder, let result):
                guard gitFolder == folder else { continue }
                applyGit(result)
            case .gitHistory(let id, let result):
                gitLogPane.applyHistory(id, result)
            case .gitCommitFiles(let id, let result):
                gitLogPane.applyFiles(id, result)
            case .gitCommitDiff(let id, let result):
                gitLogPane.applyDiff(id, result)
            case .gitDiff(let path, let result):
                switch result {
                case .success(let diff): showDiff(diff, for: path)
                case .failure(let error):
                    notifications.post(kind: .error, title: L("Unable to show diff"), message: error.localizedDescription,
                                       actions: [.init(title: L("Dismiss")) {}])
                }
            case .gitDone(let action, let result):
                switch result {
                case .success:
                    bottomPanel.recordLog(action)
                    status.setMessage(action)
                    if let (started, plan) = startingWork, started == action { workStarted(plan) }
                    if action == commitAction { commitPane.clearMessage() }
                    if action == L("Initialized Git repository"), let folder {
                        projectEcosystem = ProjectEcosystem.detect(in: folder)
                        updateToolPanelVisibility()
                        showSidebarTool(.commit)
                    }
                    if bottomVisible && bottomHost.tool == .git { gitLogPane.reload() }
                    if bottomVisible && bottomHost.tool == .pulls { readPulls() }
                case .failure(let error):
                    status.setMessage("")
                    bottomPanel.recordProblem(L("\(action) failed: \(error.localizedDescription)"))
                    notifications.post(kind: .error, title: L("\(action) failed"), message: error.localizedDescription,
                                       actions: [.init(title: L("Dismiss")) {}])
                }
                if startingWork?.action == action { startingWork = nil }
                refreshGit()
                // Checkout and commit can rewrite files that are open in tabs.
                checkOpenDocuments()
            case .gitPull(let root, let result):
                switch result {
                case .success(.updated):
                    bottomPanel.recordLog(L("Pulled latest changes"))
                    status.setMessage(L("Pulled latest changes"))
                    if bottomVisible && bottomHost.tool == .git { gitLogPane.reload() }
                case .success(.conflicts):
                    bottomPanel.recordProblem(L("Pull stopped at conflicts"))
                    status.setMessage(L("Pull stopped at conflicts"))
                    announceConflicts(title: L("Pull stopped at conflicts"))
                case .success(.diverged(let details)):
                    status.setMessage("")
                    bottomPanel.recordProblem(L("Pull diverged: \(details)"))
                    notifications.post(
                        kind: .warning,
                        title: L("Branch has diverged"),
                        message: L("Fast-forward pull is not possible. Choose Merge or Rebase to reconcile with upstream."),
                        actions: [
                            .init(title: "Merge") { [weak self] in self?.gitPull(root: root, strategy: .merge) },
                            .init(title: "Rebase") { [weak self] in self?.gitPull(root: root, strategy: .rebase) },
                            .init(title: L("Cancel")) {}
                        ]
                    )
                case .failure(let error):
                    status.setMessage("")
                    bottomPanel.recordProblem(L("Pull failed: \(error.localizedDescription)"))
                    notifications.post(kind: .error, title: L("Pull failed"), message: error.localizedDescription,
                                       actions: [.init(title: L("Dismiss")) {}])
                }
                refreshGit()
                checkOpenDocuments()
            case .gitLastMessage(let message):
                if commitPane.isAmending { commitPane.setAmending(true, message: message) }
            case .copyMade(let id, let result):
                let pane = rightPanel.aiPane
                guard let chat = pane.library.session(id) else {
                    if case .success(let copy) = result { io.dropCopy(copy, after: nil) }
                    continue
                }
                chat.isCopyBusy = false
                switch result {
                case .success(let copy):
                    chat.summary.copy = copy
                    pane.copyChanged(chat, status: L("The agent works in a copy made from the last commit, on the branch \(copy.branch)."))
                    pane.begin(chat)
                    if let plan = assignedWork.removeValue(forKey: id) {
                        openProject.applyWork(plan)
                        // The task offers the chat now.
                        if openProject.parent != nil { openProject.render() }
                    }
                case .failure(let error):
                    pane.copyChanged(chat, status: error.localizedDescription)
                    guard let plan = assignedWork.removeValue(forKey: id) else { continue }
                    pane.deleteChat(id)
                    notifications.post(kind: .error, title: L("The agent did not start on #\(plan.task.id)"), message: error.localizedDescription, actions: [])
                }
                refreshGit()
            case .copyChanges(let id, let point, let result):
                guard let copy = rightPanel.aiPane.library.session(id)?.summary.copy else { continue }
                switch result {
                case .success(let files) where files.isEmpty: status.setMessage(L("The copy has nothing new."))
                case .success(let files): showFiles(files, from: .copy(copy), at: point)
                case .failure(let error): reportGit(L("Reading the changes of the copy"), error)
                }
            case .copyProposal(let id, let result):
                guard let chat = rightPanel.aiPane.library.session(id), let copy = chat.summary.copy, !chat.isStreaming, !chat.isCopyBusy else { continue }
                switch result {
                case .success(let proposal) where proposal.isPublished:
                    rightPanel.aiPane.copyChanged(chat, status: L("The pull request has all changes already."))
                case .success(let proposal): presentPullRequest(proposal, of: copy, in: chat)
                case .failure(let error): reportGit(L("New Pull Request"), error)
                }
            case .copyPublished(let id, let copy, let result):
                let pane = rightPanel.aiPane, isUpdate = pane.library.session(id)?.summary.copy?.request != nil
                if let chat = pane.library.session(id) {
                    chat.isCopyBusy = false
                    chat.summary.copy = copy
                    pane.copyChanged(chat, status: "")
                }
                let overlay = pullRequestOverlay?.chat == id ? pullRequestOverlay : nil
                switch result {
                case .success(let address):
                    if overlay != nil { dismissPullRequest() }
                    announceRequest(address, title: isUpdate ? L("The pull request is updated") : L("The pull request is open"))
                case .failure(let error):
                    if let overlay { overlay.fail(error.localizedDescription) } else { reportGit(L("New Pull Request"), error) }
                }
            case .copyTaken(let id, let copy, let result):
                let pane = rightPanel.aiPane
                if let chat = pane.library.session(id) {
                    chat.isCopyBusy = false
                    chat.summary.copy = copy
                    let status = switch result {
                    case .success(let files): files.isEmpty ? L("The copy has nothing new.") : L("Files changed in the project: \(files.count)")
                    case .failure(let error): error.localizedDescription
                    }
                    pane.copyChanged(chat, status: status)
                }
                checkOpenDocuments()
                refreshGit()
            case .copyDropped(let copy, let result):
                switch result {
                case .success(true):
                    notifications.post(kind: .info, title: L("The chat’s changes are kept"),
                                       message: L("They were not taken into the project and stay on the branch \(copy.branch)."), actions: [])
                case .success(false): break
                case .failure(let error):
                    notifications.post(kind: .warning, title: L("Could not remove the copy of the project"), message: error.localizedDescription, actions: [])
                }
                refreshGit()
            case .pulls(let root, let result):
                guard let snapshot = gitSnapshot, snapshot.root == root else { continue }
                pullsPane.show(result, branch: snapshot.branch)
            case .pullFiles(let number, let result):
                switch result {
                case .success(let files): pullsPane.show(files: files, of: number)
                case .failure(let error): reportGit(L("Reading the changes of #\(number)"), error)
                }
            case .pullSuggestion(let title, let body):
                guard let snapshot = gitSnapshot else { continue }
                promptText(title: L("New Pull Request"), initial: title, hint: L("Enter pushes the branch \(snapshot.branch) and opens the pull request")) { [weak self] title in
                    self?.status.setMessage(L("Opening the pull request…"))
                    self?.io.pulls(snapshot.root) { gh in .pullCreated(Result { try gh.create(title: title, body: body, isDraft: false) }) }
                }
            case .pullCreated(let result):
                switch result {
                case .success(let address):
                    status.setMessage("")
                    announceRequest(address, title: L("The pull request is open"))
                case .failure(let error): reportGit(L("New Pull Request"), error)
                }
            case .http(let id, let result):
                guard httpTask?.id == id else { continue }
                httpTask = nil
                httpPane.finish(result)
            case .gitStashes(let stashes):
                if let (paths, point) = stashMenu { stashMenu = nil; presentStashes(stashes, paths: paths, at: point) }
            case .gitStashApplied(let result):
                switch result {
                case .success(false): status.setMessage(L("Stash applied"))
                case .success(true): announceConflicts(title: L("The stash has conflicts; it was kept"))
                case .failure(let error): reportGit(L("Apply stash"), error)
                }
                refreshGit()
                checkOpenDocuments()
            case .gitRebase(let first, let isPushed, let result):
                switch result {
                case .success(let steps): presentRebase(steps, from: first, isPushed: isPushed)
                case .failure(let error): reportGit(L("Rebase"), error)
                }
            case .gitContinued(let result, let action?):
                switch result {
                case .success(let operation?): announceConflicts(title: GitOperationCard.title(operation))
                case .success(.none):
                    bottomPanel.recordLog(action)
                    status.setMessage(action)
                case .failure(let error): reportGit(action, error)
                }
                if bottomVisible && bottomHost.tool == .git { gitLogPane.reload() }
                refreshGit()
                checkOpenDocuments()
            case .gitContinued(let result, .none):
                switch result {
                case .success(let operation?):
                    let title = GitOperationCard.title(operation)
                    bottomPanel.recordLog(title)
                    status.setMessage(title)
                    announceConflicts(title: title)
                case .success(.none):
                    bottomPanel.recordLog(L("Finished; no conflicts left"))
                    status.setMessage(L("Finished; no conflicts left"))
                case .failure(let error):
                    bottomPanel.recordProblem("Git: \(error.localizedDescription)")
                    status.setMessage(L("Cannot continue"))
                    notifications.post(kind: .error, title: L("Cannot continue"), message: error.localizedDescription,
                                       actions: [.init(title: L("Dismiss")) {}])
                }
                if bottomVisible && bottomHost.tool == .git { gitLogPane.reload() }
                refreshGit()
                checkOpenDocuments()
            case .saved(let id, let result):
                saving.remove(id)
                let savedRevision = savingRevision.removeValue(forKey: id)
                switch result {
                case .success(let document):
                    refreshGit()
                    languageServices.save(id: id)
                    documents[id]?.saved = document
                    if document.url.lastPathComponent == EditorConfig.fileName { readFileStyles() }
                    if document.url.lastPathComponent == CodeTemplate.file { userTemplates = Self.readTemplates() }
                    if document.url == Self.userFile(MCPServerConfig.file) { readServers() }
                    if bottomVisible && bottomHost.tool == .todo { findTodos() }
                    // Edits made while the file was being written keep it dirty.
                    if let savedRevision, documents[id]?.editor.textRevision == savedRevision {
                        documents[id]?.cleanRevision = savedRevision
                    }
                    updateTab(id)
                    bottomPanel.recordLog(L("Saved \(document.url.lastPathComponent)"))
                    // A file saved in the background says nothing about the one on the screen.
                    if id == displayedID { showStatus(for: document) } else { status.setMessage("") }
                case .failure(let error):
                    status.setMessage("")
                    // Running the old version of the file would only mislead.
                    debugAfterSaving = nil
                    runAfterSaving = nil
                    bottomPanel.recordProblem(L("Save failed: \(error.localizedDescription)"))
                    notifications.post(
                        kind: .error,
                        title: L("Unable to save file"),
                        message: error.localizedDescription,
                        actions: [
                            .init(title: L("Show Problems")) { [weak self] in self?.setBottomPanel(visible: true) }
                        ]
                    )
                }
            }
        }
        updateMonitoring()
        flushDelayedAutoSaves()
        if let since = sessionDirtySince, Date().timeIntervalSince(since) >= Self.sessionSaveDelay {
            saveSession()
        }
        Widget.requestAnimationTick(at: languageServices.deadline)
        if settings.showUsageCounts { Widget.requestAnimationTick(at: usageLenses.deadline) }
    }

    // MARK: - Opening

    private func open(_ url: URL, leavingChats: Bool = true) {
        if leavingChats, isChatMode, (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true { setChatMode(false) }
        nextOpenRequest += 1
        opening = true
        status.setMessage(L("Opening \(url.lastPathComponent)…"))
        io.open(url, request: nextOpenRequest, largeFileThresholdBytes: largeFileThresholdBytes)
    }

    private func openParent() {
        guard let folder else { return }
        let parent = folder.deletingLastPathComponent()
        guard parent.standardizedFileURL.path != folder.standardizedFileURL.path else { return }
        io.list(parent, asRoot: true)
        root.requestAnimationTick()
    }

    private func openFolderDialog() {
        if let path = context.pickFolder() {
            open(path: path)
        } else if context.onPickFolder == nil {
            presentSearchEverywhere()
        }
    }

    private func openFileDialog() {
        if let path = context.pickFile() {
            open(path: path)
        } else if context.onPickFile == nil {
            presentSearchEverywhere()
        }
    }

    func dismissDropdown() {
        guard let overlay = dropdownOverlay else { return }
        overlay.removeFromParent()
        dropdownOverlay = nil
        dropdownChevron?.setOpen(false)
        dropdownChevron = nil
        showsDeviceMenu = false
        root.setNeedsLayout()
        // Give the keyboard back to the editor on the next frame, after the tap ends.
        refocusEditor = true
        root.requestAnimationTick()
    }

    func toggleMainMenu() {
        if dropdownOverlay != nil {
            dismissDropdown()
            return
        }
        let shownID = isChatMode ? nil : displayedID
        let hasDirty = shownID.flatMap { documents[$0]?.isDirty } ?? false
        let hasLanguageServer = shownID.map { analyzedDocuments.contains($0) } ?? false
        var items: [DropdownMenuOverlay.Item] = [
            .action(icon: .folder, title: L("Open Folder…")) { [weak self] in self?.openFolderDialog() },
            .action(icon: .file, title: L("Open File…")) { [weak self] in self?.openFileDialog() },
            .action(icon: .search, title: L("Go to File…"), shortcut: ShortcutLabel.text("Ctrl+O")) { [weak self] in self?.presentSearchEverywhere(.files) },
            .action(icon: .search, title: L("Find in Files…"), shortcut: ShortcutLabel.text("Ctrl+Shift+F")) { [weak self] in
                self?.presentSearchEverywhere(.text)
            },
            .action(icon: .check, title: L("Save"), shortcut: ShortcutLabel.text("Ctrl+S"), enabled: hasDirty) { [weak self] in self?.saveSelected() },
            .separator,
            .action(icon: .search, title: L("Find…"), shortcut: ShortcutLabel.text("Ctrl+F"), enabled: shownID != nil) { [weak self] in
                self?.openFind(replace: false)
            },
            .action(icon: .pencil, title: L("Replace…"), shortcut: ShortcutLabel.text("Ctrl+H"), enabled: shownID != nil) { [weak self] in
                self?.openFind(replace: true)
            },
            .separator,
            .action(icon: .search, title: L("Find Usages"), shortcut: ShortcutLabel.text("Alt+F7"), enabled: hasLanguageServer) {
                [weak self] in self?.findUsages()
            },
            .action(icon: .pencil, title: L("Rename Symbol…"), shortcut: ShortcutLabel.text("Shift+F6"), enabled: hasLanguageServer) {
                [weak self] in self?.promptRenameSymbol()
            },
            .action(icon: .search, title: L("Call Hierarchy"), shortcut: ShortcutLabel.text("Ctrl+Alt+H"), enabled: hasLanguageServer) {
                [weak self] in self?.showHierarchy(.callers)
            },
            .action(icon: .search, title: L("Type Hierarchy"), shortcut: ShortcutLabel.text("Ctrl+Shift+H"), enabled: hasLanguageServer) {
                [weak self] in self?.showHierarchy(.subtypes)
            },
            .action(icon: .code, title: L("Reformat File"), shortcut: ShortcutLabel.text("Ctrl+Alt+L"), enabled: hasLanguageServer) {
                [weak self] in self?.reformatFile()
            },
            .action(icon: .warning, title: L("Show Context Actions"), shortcut: ShortcutLabel.text("Alt+Enter"), enabled: hasLanguageServer) {
                [weak self] in self?.showContextActions()
            },
            .action(icon: .info, title: L("Quick Documentation"), shortcut: "F1", enabled: hasLanguageServer) {
                [weak self] in self?.showQuickDocumentation()
            },
            .action(icon: .file, title: L("Recent Files…"), shortcut: ShortcutLabel.text("Ctrl+E")) {
                [weak self] in self?.presentSearchEverywhere(.recent)
            },
            .action(icon: .chevronRight, title: L("Go to Line…"), shortcut: ShortcutLabel.text("Ctrl+L"), enabled: shownID != nil) {
                [weak self] in self?.promptGoToLine()
            },
            .action(icon: .code, title: L("Comment Line"), shortcut: ShortcutLabel.text("Ctrl+/"), enabled: shownID != nil) {
                [weak self] in self?.toggleLineComment()
            },
            .action(icon: .search, title: L("Go to Symbol…"), shortcut: ShortcutLabel.text("Ctrl+Alt+O")) {
                [weak self] in self?.presentSearchEverywhere(.symbols)
            },
            .action(icon: .sidebar, title: L("File Structure"), shortcut: ShortcutLabel.text("Ctrl+F12"), enabled: hasLanguageServer) {
                [weak self] in self?.showFileStructure()
            },
            .separator,
            .action(icon: .sidebar, title: sidebarVisible ? L("Hide Project Panel") : L("Show Project Panel"), shortcut: KeyHint.toolWindow("1")) { [weak self] in
                self?.toggleSidebar()
            },
            .action(icon: isChatMode ? .check : nil, title: L("Chat Mode"), shortcut: KeyHint.toolWindow("3")) { [weak self] in
                self.map { $0.setChatMode(!$0.isChatMode) }
            },
            .action(icon: .warning, title: bottomVisible ? L("Hide Problems Panel") : L("Show Problems Panel")) { [weak self] in
                self?.toggleBottomPanel()
            },
            .action(icon: .refresh, title: L("Restart Language Servers"), enabled: !documents.isEmpty) { [weak self] in
                self?.reattachLanguageServers(restart: true)
            },
            .action(icon: .settings, title: L("Settings…"), shortcut: ShortcutLabel.text("Ctrl+Alt+S")) { [weak self] in
                self?.presentSettings()
            },
            .separator,
            .action(icon: .close, title: L("Exit")) { [weak self] in self?.context.closeWindow() }
        ]
        if updates.isRelease {
            items.insert(.action(icon: .refresh, title: L("Check for Updates…")) { [weak self] in self?.updates.check(isAsked: true) }, at: items.count - 2)
        }
        if folder != nil && gitSnapshot == nil {
            items.insert(.action(icon: .gitBranch, title: L("Initialize Git Repository (master)")) { [weak self] in
                self?.initializeGitRepository()
            }, at: max(0, items.count - 3))
        }
        let anchor = CGPoint(x: menuButton.absoluteFrame.minX, y: topBar.absoluteFrame.maxY + 2)
        presentDropdown(anchor: anchor, width: 256, items: items)
    }

    func toggleProjectMenu() {
        if dropdownOverlay != nil {
            dismissDropdown()
            return
        }
        var items: [DropdownMenuOverlay.Item] = []
        let recent = recentWorkspaces
        for path in recent {
            let name = (path as NSString).lastPathComponent
            items.append(.action(badgeProject: name.isEmpty ? path : name, title: name.isEmpty ? path : name) { [weak self] in
                self?.open(path: path)
            })
        }
        if !items.isEmpty { items.append(.separator) }
        items.append(.action(icon: .folder, title: L("Open Folder…")) { [weak self] in self?.openFolderDialog() })
        items.append(.action(icon: .file, title: L("Open File…")) { [weak self] in self?.openFileDialog() })
        items.append(.action(icon: .plus, title: L("New Project…")) { [weak self] in self?.presentNewProject() })
        if folder != nil && gitSnapshot == nil {
            items.append(.separator)
            items.append(.action(icon: .gitBranch, title: L("Initialize Git Repository (master)")) { [weak self] in
                self?.initializeGitRepository()
            })
        }
        let anchor = CGPoint(x: projectWidget.absoluteFrame.minX, y: topBar.absoluteFrame.maxY + 2)
        presentDropdown(anchor: anchor, width: 264, items: items, chevron: projectWidget.chevron)
    }

    /// Links in a terminal's output open in the browser or the editor; its context menu is a dropdown.
    private func connectLinks(of terminal: TerminalView, plainClick: Bool) {
        terminal.opensLinksOnPlainClick = plainClick
        terminal.onOpenURL = { [weak self] in self?.input.platform.openURL($0) }
        terminal.onOpenFile = { [weak self] url, line, column in
            guard let self else { return }
            if let line {
                reveal(url, line: line, column: column ?? 0, length: 0)
            } else {
                open(url)
            }
        }
        terminal.onShowMenu = { [weak self] anchor, items in
            self?.presentDropdown(anchor: anchor, width: 240, items: items)
        }
    }

    private func presentDropdown(anchor: CGPoint, width: CGFloat, items: [DropdownMenuOverlay.Item],
                                 anchorTop: CGFloat? = nil, chevron: MenuChevron? = nil) {
        dismissDropdown()
        dismissSearchEverywhere()
        let menu = DropdownMenuOverlay(renderer: renderer, anchor: anchor, width: width, items: items) { [weak self] in
            self?.dismissDropdown()
        }
        menu.anchorTop = anchorTop
        dropdownOverlay = menu
        dropdownChevron = chevron
        chevron?.setOpen(true)
        root.addChild(menu)
        root.setNeedsLayout()
    }

    func openOpenProjectTab() {
        setChatMode(false)
        let id = Self.openProjectTabID
        if tabs.tabs.contains(where: { $0.id == id }) {
            tabs.selectTab(id: id)
        } else {
            let iconTex = ChillIcons.shared.uiGlyph("check")
            tabs.openTab(EditorTabItem(id: id, title: "OpenProject", icon: .check, iconTexture: iconTex))
        }
    }

    /// Reads what the system's secret store holds: the OpenProject sign-in and the AI keys.
    func restoreSecrets() {
        guard !Preferences.isReadOnly else { return }
        openProject.restoreSession()
        let profiles = settings.ai.profiles
        legacyAIKeys = profiles.contains(where: \.hasLiteralKey)
        aiKeys.load(profiles.filter(\.apiKey.isEmpty).map(\.id),
                    legacy: Dictionary(profiles.filter(\.hasLiteralKey).map { ($0.id, $0.apiKey) }) { $1 },
                    done: openProject.wake)
    }

    private func drainAIKeys() {
        if let loaded = aiKeys.takeLoaded() {
            for i in settings.ai.profiles.indices where settings.ai.profiles[i].apiKey.isEmpty {
                settings.ai.profiles[i].apiKey = loaded.keys[settings.ai.profiles[i].id] ?? ""
            }
            // Saving again drops the keys an earlier version left in the settings file.
            if legacyAIKeys, loaded.migrated { Preferences.set(settings.encoded(), forKey: Self.settingsKey) }
            rightPanel.aiPane.syncSettings(settings.ai)
            testsPane.findsCauses = settings.ai.enabled
            rebuildSettings(scrollToEnd: false)
        }
        if aiKeys.takeFailure() {
            notifications.post(kind: .warning, title: L("AI key not saved"),
                               message: L("\(SystemSecretStore.name) refused it. The key works until ChillIt closes."))
        }
    }

    private func storeAIKeys(_ old: AISettings, _ new: AISettings) {
        guard !Preferences.isReadOnly else { return }
        func keys(_ ai: AISettings) -> [String: String] {
            Dictionary(ai.profiles.filter(\.hasLiteralKey).map { ($0.id, $0.apiKey) }) { $1 }
        }
        let before = keys(old), after = keys(new)
        for id in Set(before.keys).union(after.keys) where before[id] != after[id] {
            aiKeys.set(after[id] ?? "", for: id, done: openProject.wake)
        }
    }

    private func showOpenProjectAccount() {
        guard !openProject.account.isEmpty else { openProjectButton.onPress(); return }
        let frame = accountButton.absoluteFrame
        let width: CGFloat = 295
        var items: [DropdownMenuOverlay.Item] = [
            .action(badgeProject: openProject.account, title: openProject.account, shortcut: L("Profile ↗"), enabled: openProject.profileURL != nil) { [weak self] in
                if let url = self?.openProject.profileURL { self?.input.platform.openURL(url) }
            },
            .action(title: openProject.serverName, enabled: false) {},
            .separator,
            .action(icon: .check, title: L("My tasks"), enabled: openProject.canShowMine) { [weak self] in
                self?.openProject.showMine()
                self?.openProjectButton.onPress()
            },
            .action(icon: .folder, title: "OpenProject") { [weak self] in self?.openProjectButton.onPress() }
        ]
        if let project = openProject.aiProject {
            items.append(.action(icon: .code, title: L("Disable AI · ") + project) { [weak self] in self?.openProject.revokeAI() })
        }
        items.append(.separator)
        items.append(.action(title: L("Connection settings…")) { [weak self] in
            self?.presentSettings()
            if let panel = self?.settingsOverlay { panel.select(panel.openProjectCategoryIndex) }
        })
        items.append(.action(title: L("Sign out of OpenProject")) { [weak self] in self?.openProject.disconnect() })
        presentDropdown(anchor: CGPoint(x: frame.maxX - width, y: frame.maxY + 5), width: width, items: items)
    }

    func presentSearchEverywhere(_ mode: QuickSearchOverlay.Mode = .files) {
        dismissDropdown()
        if let existing = searchOverlay {
            existing.setMode(mode)
            input.becomeFirstResponder(existing.field)
            existing.field.selectAll()
            return
        }
        let overlay = QuickSearchOverlay(renderer: renderer, mode: mode, options: textSearchOptions)
        overlay.onQueryChange = { [weak self] mode, query in self?.runQuickSearch(mode, query) }
        overlay.onActivate = { [weak self] mode, index in self?.activateQuickSearch(mode, index) }
        overlay.onOptionsChange = { [weak self] options in self?.textSearchOptions = options }
        overlay.onReplace = { [weak self] query, replacement in self?.planReplacement(query, with: replacement) }
        overlay.onDismiss = { [weak self] in self?.dismissSearchEverywhere() }
        if mode == .text, let selected = displayedID.flatMap({ documents[$0]?.editor.selectedText }),
           !selected.isEmpty, !selected.contains("\n") {
            overlay.field.text = selected
        }
        searchOverlay = overlay
        root.addChild(overlay)
        root.setNeedsLayout()
        input.becomeFirstResponder(overlay.field)
        overlay.field.selectAll()
        runQuickSearch(mode, overlay.field.text)
    }

    private func runQuickSearch(_ mode: QuickSearchOverlay.Mode, _ query: String) {
        guard let overlay = searchOverlay else { return }
        quickFileResults = []
        textResults = []
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        switch mode {
        case .files:
            guard let index = fileIndex else {
                overlay.setItems([], status: folder == nil ? L("Type a file or folder path and press Enter")
                                                         : L("Indexing project files…"))
                return
            }
            let results = index.search(trimmed, limit: 60)
            quickFileResults = results.map(\.entry)
            let palette = ChillPalette.of(appearance)
            overlay.setItems(results.map { result in
                let name = String(result.entry.name)
                let folderPath = String(result.entry.relativePath.dropLast(name.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let offset = result.entry.relativePath.count - name.count
                let matched = Set(result.match.positions.filter { $0 >= offset }.map { $0 - offset })
                let spans = name.enumerated().map { i, ch in
                    TextSpan(String(ch), color: matched.contains(i) ? palette.accent : nil)
                }
                let badge = ChillPalette.fileBadge(for: name)
                return .init(title: spans, detail: folderPath, badge: (badge.badge, badge.icon, badge.color))
            }, status: results.isEmpty
                ? (trimmed.isEmpty ? "" : L("No matching files · Enter opens it as a path"))
                : index.isTruncated ? L("First \(index.entries.count) files") : L("\(index.entries.count) file\(index.entries.count == 1 ? "" : "s")"))
        case .usages:
            showUsages(filter: trimmed)
        case .recent:
            showRecentFiles(filter: trimmed)
        case .symbols:
            searchWorkspaceSymbols(trimmed)
        case .structure:
            showSymbols(filter: trimmed)
        case .actions:
            showActions(filter: trimmed)
        case .text:
            guard trimmed.count >= 2 else {
                overlay.setItems([], status: L("Type at least 2 characters"))
                return
            }
            guard let index = fileIndex else {
                overlay.setItems([], status: folder == nil ? L("Open a folder to search its files") : L("Indexing project files…"))
                return
            }
            guard let matcher = try? TextMatcher(query, overlay.options) else {
                overlay.setItems([], status: L("This is not a valid regular expression"))
                return
            }
            textSearchGeneration = io.searchText(matcher, in: index, openTexts: unsavedTexts)
            overlay.setItems([], status: L("Searching…"))
            root.requestAnimationTick()
        }
    }

    /// Text of the open files whose edits are not on disk, for searches.
    private var unsavedTexts: [String: String] {
        Dictionary(documents.values.filter(\.isDirty).map { (WorkspaceTextSearch.key($0.saved.url), $0.text) }) { first, _ in first }
    }

    /// Finds what a replacement in files changes; its preview opens when that is ready.
    private func planReplacement(_ query: String, with replacement: String) {
        guard let overlay = searchOverlay, let index = fileIndex, !query.isEmpty else { return }
        guard let matcher = try? TextMatcher(query, overlay.options) else {
            return overlay.setStatus(L("This is not a valid regular expression"))
        }
        textSearchGeneration = io.planReplacement(matcher, with: replacement, in: index, openTexts: unsavedTexts)
        overlay.setStatus(L("Preparing the preview…"))
        root.requestAnimationTick()
    }

    private func showTextResults(_ hits: [TextSearchHit], isTruncated: Bool) {
        guard let overlay = searchOverlay, overlay.mode == .text else { return }
        textResults = hits
        let palette = ChillPalette.of(appearance)
        overlay.setItems(hits.map { hit in
            let rest = hit.preview.dropFirst(hit.previewColumn), before = hit.preview.prefix(hit.previewColumn)
            // A match far to the right would be cut off.
            let spans = [TextSpan(before.count > 44 ? "…" + before.suffix(24) : String(before)),
                         TextSpan(String(rest.prefix(hit.length)), color: palette.accent),
                         TextSpan(String(rest.dropFirst(hit.length)))]
            let name = hit.url.lastPathComponent
            let badge = ChillPalette.fileBadge(for: name)
            return .init(title: spans, detail: "\(hit.relativePath):\(hit.line + 1)", badge: (badge.badge, badge.icon, badge.color))
        }, status: hits.isEmpty ? L("No results") : L("\(hits.count)\(isTruncated ? "+" : "") match\(hits.count == 1 ? "" : "es")"))
    }

    private func activateQuickSearch(_ mode: QuickSearchOverlay.Mode, _ index: Int?) {
        guard let overlay = searchOverlay else { return }
        let query = overlay.field.text
        switch mode {
        case .actions:
            guard let index, shownActions.indices.contains(index) else { return }
            let action = shownActions[index]
            dismissSearchEverywhere()
            action.handler()
        case .files:
            if let index, quickFileResults.indices.contains(index) {
                let url = quickFileResults[index].url
                dismissSearchEverywhere()
                open(url)
            } else if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                dismissSearchEverywhere()
                open(path: query)
            }
        case .text:
            guard let index, textResults.indices.contains(index) else { return }
            let hit = textResults[index]
            dismissSearchEverywhere()
            reveal(hit.url, line: hit.line, column: hit.column, length: hit.length)
        case .usages:
            guard let index, shownUsages.indices.contains(index) else { return }
            let usage = shownUsages[index]
            dismissSearchEverywhere()
            reveal(usage.url, line: usage.line, column: usage.column, length: usageSymbol.count)
        case .recent:
            guard let index, shownRecent.indices.contains(index) else { return }
            let url = shownRecent[index]
            dismissSearchEverywhere()
            open(url)
        case .symbols:
            guard let index, workspaceSymbolResults.indices.contains(index) else { return }
            let found = workspaceSymbolResults[index]
            dismissSearchEverywhere()
            let text = lineText(of: found.url, line: found.symbol.line)
            reveal(found.url, line: found.symbol.line,
                   column: LSPText.column(ofUTF16Offset: found.symbol.character, in: text),
                   length: text.isEmpty ? 0 : found.symbol.name.count)
        case .structure:
            guard let index, shownSymbols.indices.contains(index), let id = symbolsDocumentID,
                  let document = documents[id] else { return }
            let symbol = shownSymbols[index]
            dismissSearchEverywhere()
            let lines = document.editor.lines
            let text = lines.indices.contains(symbol.line) ? lines[symbol.line] : ""
            reveal(document.saved.url, line: symbol.line,
                   column: LSPText.column(ofUTF16Offset: symbol.character, in: text), length: symbol.name.count)
        }
    }

    // MARK: - Editing commands

    #if os(macOS)
    private static let statementModifiers: KeyModifiers = [.command, .shift, .option]
    private static let blockEdgeModifiers: KeyModifiers = [.command, .option]
    private static let foldModifiers: KeyModifiers = [.command, .option, .shift]
    private static let foldAllModifiers: KeyModifiers = [.command, .option, .shift, .control]
    // Option+Up/Down expand and shrink the selection on macOS.
    private static let methodModifiers: KeyModifiers = .control
    #else
    private static let methodModifiers: KeyModifiers = .alt
    private static let statementModifiers: KeyModifiers = [.control, .shift]
    private static let blockEdgeModifiers: KeyModifiers = .control
    // Ctrl+Minus / Ctrl+Plus change the interface's scale, so folding takes VS Code's keys.
    private static let foldModifiers: KeyModifiers = [.control, .shift]
    private static let foldAllModifiers: KeyModifiers = [.control, .alt, .shift]
    #endif

    private var shownEditor: CodeEditorWidget? {
        isChatMode ? nil : displayedID.flatMap { documents[$0]?.editor }
    }

    /// The lines the caret or selection covers; a selection ending at a line's start leaves that line out.
    private func coveredLines(_ editor: CodeEditorWidget) -> ClosedRange<Int> {
        guard let selection = editor.selectionRange else { return editor.cursorLine...editor.cursorLine }
        let end = selection.end.column == 0 && selection.end.line > selection.start.line ? selection.end.line - 1 : selection.end.line
        return selection.start.line...end
    }

    private func place(_ editor: CodeEditorWidget, _ line: Int, _ column: Int) {
        let line = min(max(0, line), editor.lines.count - 1)
        editor.moveCursorTo(editor.characterIndex(for: CodePosition(line: line, column: min(max(0, column), editor.lines[line].count))),
                            extendSelection: false)
    }

    private func joinLines() {
        guard let editor = shownEditor, editor.isEditable,
              let joined = CodeEditing.joinLines(editor.lines, range: coveredLines(editor)) else { return }
        let range = joined.edit.range
        let start = editor.characterIndex(for: CodePosition(line: range.lowerBound, column: 0))
        let end = editor.characterIndex(for: CodePosition(line: range.upperBound, column: editor.lines[range.upperBound].count))
        editor.replaceCharacters(in: start..<end, with: joined.edit.replacement.joined(separator: "\n"), recordUndo: true)
        place(editor, range.lowerBound, joined.caretColumn)
    }

    /// Replaces the selection, or `fallback` (a range on the caret's line), with `transform` of its text.
    private func transformText(fallback: (CodeEditorWidget) -> Range<Int>?, _ transform: (String) -> String) {
        guard let editor = shownEditor, editor.isEditable else { return }
        let line = editor.cursorLine
        let columns: Range<Int>
        let keepsSelection: Bool
        if let selection = editor.selectionRange {
            let start = editor.characterIndex(for: selection.start), end = editor.characterIndex(for: selection.end)
            let text = editor.selectedText, replaced = transform(text)
            editor.replaceCharacters(in: start..<end, with: replaced, recordUndo: true)
            editor.select(from: selection.start, to: editor.position(forCharacterIndex: start + replaced.count))
            return
        } else if let range = fallback(editor) {
            columns = range
            keepsSelection = false
        } else {
            return
        }
        let characters = Array(editor.lines[line])
        let text = String(characters[columns]), replaced = transform(text)
        let start = editor.characterIndex(for: CodePosition(line: line, column: columns.lowerBound))
        let caret = editor.cursorColumn
        editor.replaceCharacters(in: start..<(start + text.count), with: replaced, recordUndo: true)
        if !keepsSelection { place(editor, line, caret + (caret >= columns.upperBound ? replaced.count - text.count : 0)) }
    }

    private func toggleCase() {
        transformText(fallback: { editor in
            let range = TextField.wordRange(in: editor.lines[editor.cursorLine], at: editor.cursorColumn)
            return range.isEmpty ? nil : range
        }, CodeEditing.toggledCase)
    }

    private func toggleBlockComment() {
        guard let id = displayedID, let document = documents[id] else { return }
        guard let comment = CodeEditing.blockComment(fileName: document.saved.url.lastPathComponent) else {
            status.setMessage(L("This file type has no block comments"))
            return
        }
        transformText(fallback: { editor in
            let count = editor.lines[editor.cursorLine].count
            return count > 0 ? 0..<count : nil
        }) { CodeEditing.toggleBlockComment($0, open: comment.open, close: comment.close) }
    }

    /// Alt+Down / Alt+Up: to the next or previous function or type declaration in the file.
    private func moveToMethod(forward: Bool) {
        guard let id = displayedID, let document = documents[id] else { return }
        let editor = document.editor
        let byIndentation = CodeEditing.foldsByIndentation(fileName: document.saved.url.lastPathComponent)
        let lines = CodeEditing.declarationLines(editor.lines, byIndentation: byIndentation)
        let here = editor.cursorLine
        guard let target = forward ? lines.first(where: { $0 > here }) : lines.last(where: { $0 < here }) else { return }
        let column = editor.lines[target].prefix { $0 == " " || $0 == "\t" }.count
        place(editor, target, column)
    }

    private func moveToMatchingBracket() {
        guard let editor = shownEditor,
              let match = CodeEditing.matchingBracket(editor.lines, at: (editor.cursorLine, editor.cursorColumn)) else { return }
        place(editor, match.line, match.column)
    }

    /// Ctrl+[ / Ctrl+]: before the block's `{`, or after its `}`, so pressing again goes outwards.
    private func moveToBlockEdge(end: Bool) {
        guard let editor = shownEditor,
              let brace = CodeEditing.enclosingBrace(editor.lines, at: (editor.cursorLine, editor.cursorColumn), end: end) else { return }
        place(editor, brace.line, end ? brace.column + 1 : brace.column)
    }

    /// Shift+Enter: a new line below the caret's line; Ctrl+Alt+Enter: above it, with the line's indentation.
    private func startNewLine(above: Bool) {
        guard let editor = shownEditor, editor.isEditable else { return }
        editor.clearSecondaryCursors()
        let line = editor.cursorLine
        if above {
            let indent = String(editor.lines[line].prefix { $0 == " " || $0 == "\t" })
            let start = editor.characterIndex(for: CodePosition(line: line, column: 0))
            editor.replaceCharacters(in: start..<start, with: indent + "\n", recordUndo: true)
            place(editor, line, indent.count)
        } else {
            place(editor, line, editor.lines[line].count)
            _ = editor.handleKey(KeyEvent(key: .return))
        }
    }

    /// Keeps the clipboard's text before it is replaced, newest first.
    private func rememberClipboard() {
        guard let text = input.platform.clipboardString, !text.isEmpty else { return }
        clipboardHistory.removeAll { $0 == text }
        clipboardHistory.insert(text, at: 0)
        if clipboardHistory.count > 30 { clipboardHistory.removeLast() }
    }

    /// Ctrl+Shift+V: the texts copied before, newest first; the one chosen is pasted and goes back on the clipboard.
    private func showClipboardHistory() {
        guard let editor = shownEditor, editor.isEditable else { return }
        rememberClipboard()
        guard !clipboardHistory.isEmpty else {
            status.setMessage(L("Nothing was copied yet"))
            return
        }
        let caret = editor.caretRect(for: editor.characterIndex(for: CodePosition(line: editor.cursorLine, column: editor.cursorColumn)))
        let origin = editor.absoluteFrame.origin
        let anchor = CGPoint(x: origin.x + caret.minX, y: origin.y + caret.maxY + 2)
        let items: [DropdownMenuOverlay.Item] = clipboardHistory.map { text in
            var preview = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ⏎ ")
            if preview.count > 60 { preview = String(preview.prefix(60)) + "…" }
            return .action(title: preview) { [weak self, weak editor] in
                guard let self, let editor else { return }
                self.input.platform.clipboardString = text
                self.input.becomeFirstResponder(editor)
                _ = editor.handleKey(KeyEvent(key: .character("v"), modifiers: .primary))
            }
        }
        presentDropdown(anchor: anchor, width: 420, items: items)
    }

    // MARK: - Find Action and problems

    /// Commands whose title contains every word typed, one row per title with all its keys.
    private func showActions(filter: String) {
        guard let overlay = searchOverlay else { return }
        // In the chat mode there is no editor to act on.
        let all = (commandManager?.commands ?? []).filter { !isChatMode || !(editorOnlyIDs.contains($0.id) || Self.editorCommands.contains($0.id)) }
        var keys: [String: [String]] = [:]
        var unique: [CommandAction] = []
        for command in all {
            if keys[command.title] == nil { unique.append(command) }
            keys[command.title, default: []] += command.shortcut.map { [$0.displayString] } ?? []
        }
        let words = filter.lowercased().split(separator: " ").map(String.init)
        shownActions = unique
            .filter { command in words.allSatisfy { command.title.lowercased().contains($0) } }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        overlay.setItems(shownActions.map { command in
            .init(title: [TextSpan(command.title, color: nil)], detail: (keys[command.title] ?? []).joined(separator: ", "),
                  badge: (nil, .play, nil))
        }, status: shownActions.isEmpty ? L("No matching actions") : "")
    }

    /// F2 / Shift+F2: the next or previous error in the file (other problems when there are no errors).
    private func goToProblem(forward: Bool) {
        guard let id = displayedID, let document = documents[id],
              let items = diagnosticsByPath[WorkspacePaths.display(document.saved.url).lowercased()]?.items,
              !items.isEmpty else {
            status.setMessage(L("No problems in this file"))
            return
        }
        let lines = document.editor.lines
        let errors = items.filter { $0.severity == .error }
        let places = (errors.isEmpty ? items : errors).map { problem in
            CodePosition(line: problem.line, column: LSPText.column(ofUTF16Offset: problem.startCharacter,
                                                                    in: lines.indices.contains(problem.line) ? lines[problem.line] : ""))
        }.sorted()
        let here = CodePosition(line: document.editor.cursorLine, column: document.editor.cursorColumn)
        guard let target = forward ? (places.first { $0 > here } ?? places.first)
                                   : (places.last { $0 < here } ?? places.last) else { return }
        document.editor.select(from: target, to: target)
        input.becomeFirstResponder(document.editor)
    }

    // MARK: - Tabs and back/forward

    /// The tab shown and its caret.
    private var currentLocation: NavigationLocation? {
        guard let id = displayedID else { return nil }
        guard let editor = documents[id]?.editor else { return NavigationLocation(id: id, line: 0, column: 0) }
        return NavigationLocation(id: id, line: editor.cursorLine, column: editor.cursorColumn)
    }

    func navigate(back: Bool) {
        let here = currentLocation
        guard let target = back ? navigation.goBack(from: here) : navigation.goForward(from: here) else { return }
        go(to: target)
    }

    /// Shows a place without recording it as a jump: its tab, or the file opened again.
    private func go(to target: NavigationLocation) {
        if let document = documents[target.id] {
            if displayedID != target.id {
                navigatingToID = target.id
                tabs.selectTab(id: target.id)
            }
            let line = min(max(0, target.line), max(0, document.editor.lines.count - 1))
            let position = CodePosition(line: line, column: target.column)
            document.editor.select(from: position, to: position)
            input.becomeFirstResponder(document.editor)
        } else if tabs.tabs.contains(where: { $0.id == target.id }) {
            if displayedID != target.id {
                navigatingToID = target.id
                tabs.selectTab(id: target.id)
            }
        } else if FileManager.default.fileExists(atPath: target.id) {
            navigatingToID = target.id
            pendingReveal = (target.id, target.line, target.column, 0)
            open(URL(fileURLWithPath: target.id))
        }
    }

    /// Opens the file closed last, at the place its caret was.
    private func reopenClosedTab() {
        while let last = closedTabs.popLast() {
            if documents[last.id] != nil {
                setChatMode(false)
                tabs.selectTab(id: last.id)
                return
            }
            guard FileManager.default.fileExists(atPath: last.id) else { continue }
            reveal(URL(fileURLWithPath: last.id), line: last.line, column: last.column, length: 0)
            return
        }
    }

    /// The tab to the right (1) or left (-1) of the shown one, wrapping around.
    private func selectAdjacentTab(_ delta: Int) {
        if terminalHasFocus {
            let group = terminalPane.group
            guard group.terminals.count > 1 else { return }
            selectTerminalTab((group.selected + delta + group.terminals.count) % group.terminals.count)
            return
        }
        let ids = tabs.tabs.map(\.id)
        guard ids.count > 1, let current = tabs.selectedID, let index = ids.firstIndex(of: current) else { return }
        tabs.selectTab(id: ids[(index + delta + ids.count) % ids.count])
    }

    /// Ctrl+Tab: the tab used before this one; pressed again with Ctrl held, the one before that.
    private func switchTab(reverse: Bool) {
        let open = tabs.tabs.map(\.id)
        guard open.count > 1 else { return }
        if tabSwitchOrder == nil {
            let recent = recentDocumentIDs.filter { open.contains($0) }
            var order = recent + open.filter { !recent.contains($0) }
            if let shown = tabs.selectedID, let index = order.firstIndex(of: shown), index != 0 {
                order.remove(at: index)
                order.insert(shown, at: 0)
            }
            tabSwitchOrder = order
            tabSwitchIndex = 0
        }
        guard let order = tabSwitchOrder else { return }
        tabSwitchIndex = (tabSwitchIndex + (reverse ? order.count - 1 : 1)) % order.count
        tabs.selectTab(id: order[tabSwitchIndex])
    }

    /// Opens `url` (or switches to its tab) and selects the given range.
    private func reveal(_ url: URL, line: Int, column: Int, length: Int) {
        setChatMode(false)
        if navigatingToID == nil, let here = currentLocation { navigation.record(here) }
        let url = url.standardizedFileURL.resolvingSymlinksInPath()
        let id = url.path(percentEncoded: false)
        if let document = documents[id] {
            tabs.selectTab(id: id)
            document.editor.select(from: CodePosition(line: line, column: column),
                                   to: CodePosition(line: line, column: column + length))
            browser.isPanelFocused = false
            input.becomeFirstResponder(document.editor)
        } else {
            pendingReveal = (id, line, column, length)
            open(url)
        }
    }

    func dismissSearchEverywhere() {
        guard let overlay = searchOverlay else { return }
        overlay.removeFromParent()
        searchOverlay = nil
        root.setNeedsLayout()
        input.resignFirstResponder()
        if let id = displayedID { documents[id].map { input.becomeFirstResponder($0.editor) } }
    }

    private func showFolder(_ url: URL, entries: [WorkspaceEntry]) {
        if folder != url { openProject.revokeAI() }
        let workspaceChanged = folder != url
        let previous = workspaceChanged ? folder : nil
        if let previous {
            // Leave the old project as it was, to come back to it later.
            saveProjectState(for: previous)
            breakpointsByPath.removeAll()
            bookmarksByPath.removeAll()
            todoPane.show(todos: [], isTruncated: false)
            closeCleanDocuments()
            for id in documents.keys { showBreakpoints(in: id) }
        }
        if workspaceChanged {
            fileIndex = nil
            treeIndex = nil
            treeView = .workspace
            treeDirectory = nil
            pendingExpanded.removeAll()
            browser.selectedIDs = []
            testsPane.workspaceChanged()
            packagesPane.workspaceChanged()
            reindex(url)
            swiftProducts = nil
            xcodeConfigurations = []
            androidConfigurations = []
            nestedProjects = []
            androidProjectsRead = false
            androidDeviceID = nil
            awaitedRunName = nil
            io.readSwiftProducts(url)
            root.requestAnimationTick()
        }
        folder = url
        projectEcosystem = ProjectEcosystem.detect(in: url)
        updateToolPanelVisibility()
        if workspaceChanged {
            gitLogPane.setWorkspaceAvailable(true)
            if bottomVisible && bottomHost.tool == .git { gitLogPane.reload() }
        }
        folderEntries = [url: entries]
        refreshRunConfigurations()
        browser.expandedIDs = []
        rebuildTree()
        let name = url.lastPathComponent
        projectWidget.projectName = name
        if workspaceChanged {
            let saved = ProjectStateStore.load(from: UserDefaults.standard.data(forKey: Self.projectsKey)).state(for: WorkspacePaths.display(url))
            // A folder opened for a chat keeps that chat; one that comes too late changes nothing.
            if followedProject == nil {
                rightPanel.aiPane.projectChanged(to: url, chat: saved?.chat)
            } else if followedProject == ChatLibrary.key(url) {
                rightPanel.aiPane.projectChanged(to: url, chat: nil)
            }
            if isChatMode { chatMode.sidebar.changed() }
        }
        if followedProject == ChatLibrary.key(url) { followedProject = nil }
        // Foundation on Windows cannot abbreviate the home folder.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        projectWidget.hoverHint = url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
        topBar.projectName = name
        runToolbarGroup.targetName = name
        updateTreePicker()
        if !workspaceChanged { selectTreeView(treeView) }
        let branch = WorkspaceGit.branch(containing: url) ?? ""
        branchWidget.branch = branch
        gitSnapshot = nil
        openProject.branchTask = nil
        rightPanel.aiPane.attachedTask = nil
        gitStatusByPath = [:]
        io.gitRefresh(url)
        if let id = displayedID, let document = documents[id] {
            showStatus(for: document.saved)
        } else {
            status.setBreadcrumbs([name])
        }
        addRecent(WorkspacePaths.display(url))
        updateTitle()
        input.resignFirstResponder()
        if let id = displayedID { documents[id].map { input.becomeFirstResponder($0.editor) } }
        if workspaceChanged { switchTerminal(to: url) }
        if workspaceChanged {
            // At launch the session restore already reopens this project's files.
            restoreProjectState(for: url, reopeningFiles: restoreRemaining == 0)
        }
    }

    // MARK: - Per-project state

    /// Shows `project`'s own terminals, creating the first one (in the project folder) the first time.
    private func switchTerminal(to project: URL) {
        let key = Self.sessionPath(project)
        let wasFocused = input.focusedWidget === terminalPane.terminal
        let group: TerminalGroup
        if let existing = projectTerminals[key] {
            group = existing
        } else if projectTerminals.isEmpty {
            // The first project takes the terminal the pane was created with.
            group = terminalPane.group
        } else {
            group = TerminalGroup(makeTerminal())
        }
        projectTerminals[key] = group
        terminalPane.show(group, project: project.lastPathComponent)
        if bottomVisible && bottomHost.tool == .terminal {
            group.current.startIfNeeded(in: project)
            if wasFocused { input.becomeFirstResponder(group.current) }
        }
    }

    /// A terminal set up like the others: settings, links, waking the window on output.
    private func makeTerminal() -> TerminalView {
        let terminal = TerminalView(renderer: renderer)
        apply(settings, to: terminal)
        terminal.onOutputQueued = { [weak context] in context?.wakeFromBackground() }
        connectLinks(of: terminal, plainClick: false)
        return terminal
    }

    /// The + button, or Ctrl+Shift+T in the terminal: another shell in a new tab.
    private func newTerminalTab() {
        let terminal = makeTerminal()
        terminalPane.group.add(terminal)
        terminalPane.refresh()
        if !(bottomVisible && bottomHost.tool == .terminal) { showBottomTool(.terminal) }
        terminal.startIfNeeded(in: folder)
        input.becomeFirstResponder(terminal)
    }

    private func selectTerminalTab(_ index: Int) {
        let group = terminalPane.group
        guard group.terminals.indices.contains(index) else { return }
        group.selected = index
        terminalPane.refresh()
        group.current.startIfNeeded(in: folder)
        input.becomeFirstResponder(group.current)
    }

    /// Stops the tab's shell; closing the last one hides the panel and leaves a fresh terminal.
    private func closeTerminalTab(_ index: Int) {
        let group = terminalPane.group
        guard group.terminals.indices.contains(index) else { return }
        let closing = group.terminals[index]
        closing.stop()
        if group.terminals.count == 1 {
            group.add(makeTerminal())
            group.remove(at: 0)
            terminalPane.refresh()
            setBottomPanel(visible: false)
            return
        }
        group.remove(at: index)
        terminalPane.refresh()
        group.current.startIfNeeded(in: folder)
        input.becomeFirstResponder(group.current)
    }

    /// True while a terminal tab of the Terminal tool window has the keyboard.
    private var terminalHasFocus: Bool {
        input.focusedWidget === terminalPane.terminal
    }

    private static func bottomToolName(_ tool: BottomHost.Tool) -> String {
        switch tool {
        case .problems: "problems"
        case .terminal: "terminal"
        case .run: "run"
        case .debug: "debug"
        case .git: "git"
        case .tests: "tests"
        case .packages: "packages"
        case .logcat: "logcat"
        case .todo: "todo"
        case .hierarchy: "hierarchy"
        case .pulls: "pulls"
        case .http: "http"
        }
    }

    private static func bottomTool(named name: String) -> BottomHost.Tool? {
        let all: [BottomHost.Tool] = [.problems, .terminal, .run, .debug, .git, .tests, .packages, .logcat, .todo]
        return all.first { bottomToolName($0) == name }
    }

    /// Language servers write interfaces of libraries to a temporary folder; they are not part of a project's state.
    private static func isWorthReopening(_ path: String, in project: URL?) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        let url = URL(fileURLWithPath: path)
        return !WorkspacePaths.isTemporary(url) || project.map { WorkspacePaths.relative(url, to: $0) != nil } == true
    }

    private func openFilesForSession() -> [WorkspaceSession.OpenFile] {
        tabs.tabs.compactMap { tab -> WorkspaceSession.OpenFile? in
            if let pdf = pdfPanes[tab.id] { return .init(path: WorkspacePaths.display(pdf.url), line: 0, column: 0, pinned: tab.isPinned) }
            if let large = largeFilePanes[tab.id] { return .init(path: WorkspacePaths.display(large.url), line: 0, column: 0, pinned: tab.isPinned) }
            guard let document = documents[tab.id] else { return nil }
            return .init(path: WorkspacePaths.display(document.saved.url),
                         line: document.editor.cursorLine, column: document.editor.cursorColumn, pinned: tab.isPinned)
        }
    }

    private func saveProjectState(for project: URL) {
        let expanded = browser.expandedIDs.compactMap { ($0.base as? URL).map(WorkspacePaths.display) }.sorted()
        let state = ProjectState(
            openFiles: openFilesForSession(),
            activeFile: displayedID.flatMap { documents[$0]?.saved.url ?? pdfPanes[$0]?.url }.map(WorkspacePaths.display),
            runConfiguration: awaitedRunName ?? selectedRunName,
            expandedFolders: expanded,
            treeView: treeView,
            bottomPanelVisible: bottomVisible,
            bottomTool: Self.bottomToolName(bottomHost.tool),
            androidDevice: androidDeviceID,
            breakpoints: Dictionary(breakpointsByPath.values.map { entry in
                (WorkspacePaths.display(entry.url), entry.lines.values.sorted { $0.line < $1.line })
            }) { first, _ in first },
            bookmarks: Dictionary(bookmarksByPath.values.map { entry in
                (WorkspacePaths.display(entry.url), entry.marks.sorted { $0.key < $1.key }.map { ProjectState.Bookmark(line: $0.key, text: $0.value) })
            }) { first, _ in first },
            chat: rightPanel.aiPane.chat.isBlank || ChatLibrary.key(rightPanel.aiPane.chat.root) != ChatLibrary.key(project)
                ? nil : rightPanel.aiPane.chat.id)
        var store = ProjectStateStore.load(from: UserDefaults.standard.data(forKey: Self.projectsKey))
        store.set(state, for: WorkspacePaths.display(project))
        Preferences.set(store.encoded(), forKey: Self.projectsKey)
    }

    // MARK: - Tab menu

    private func setPinned(_ pinned: Bool, _ id: String) {
        tabs.setPinned(pinned, for: id)
        markSessionDirty()
        editorPane.setNeedsLayout()
    }

    /// Closes tabs; ones with unsaved edits close once the edits are saved or given up.
    private func closeTabs(_ ids: [String]) {
        let unsaved = ids.filter(hasUnwrittenEdits)
        for id in ids where !unsaved.contains(id) { tabs.closeTab(id: id) }
        resolveEdits(in: unsaved) { [weak self] in
            for id in unsaved { self?.tabs.closeTab(id: id) }
            self?.editorPane.setNeedsLayout()
        }
        editorPane.setNeedsLayout()
        root.requestAnimationTick()
    }

    private func presentTabMenu(for id: String, at point: CGPoint) {
        dismissDropdown()
        let all = tabs.tabs
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        let tab = all[index]
        let unpinned = { (items: ArraySlice<EditorTabItem>) in items.filter { !$0.isPinned }.map(\.id) }
        let others = all.filter { $0.id != id && !$0.isPinned }.map(\.id)
        let left = unpinned(all[..<index])
        let right = unpinned(all[(index + 1)...])
        let url = documents[id]?.saved.url ?? pdfPanes[id]?.url
        var items: [DropdownMenuOverlay.Item] = [
            .action(icon: .close, title: L("Close"), enabled: !tab.isPinned) { [weak self] in self?.closeTabs([id]) },
            .action(icon: .close, title: L("Close Other Tabs"), enabled: !others.isEmpty) { [weak self] in self?.closeTabs(others) },
            .action(icon: .close, title: L("Close Tabs to the Left"), enabled: !left.isEmpty) { [weak self] in self?.closeTabs(left) },
            .action(icon: .close, title: L("Close Tabs to the Right"), enabled: !right.isEmpty) { [weak self] in self?.closeTabs(right) },
            .action(icon: .close, title: L("Close All Tabs")) { [weak self] in self?.closeTabs(all.map(\.id)) }
        ]
        if all.contains(where: \.isPinned) {
            let unpinnedAll = all.filter { !$0.isPinned }.map(\.id)
            items.append(.action(icon: .close, title: L("Close Unpinned Tabs"), enabled: !unpinnedAll.isEmpty) { [weak self] in
                self?.closeTabs(unpinnedAll)
            })
        }
        items += [
            .separator,
            .action(icon: .check, title: tab.isPinned ? L("Unpin Tab") : L("Pin Tab")) { [weak self] in
                self?.setPinned(!tab.isPinned, id)
            },
            .separator,
            .action(icon: .splitVertical, title: L("Split Right"), enabled: all.count > 1) { [weak self] in self?.splitEditor(.horizontal, with: id) },
            .action(icon: .splitHorizontal, title: L("Split Down"), enabled: all.count > 1) { [weak self] in self?.splitEditor(.vertical, with: id) }
        ]
        if editorArea.isSplit {
            items.append(.action(icon: .refresh, title: L("Turn the Split")) { [weak self] in self?.editorArea.turn(); self?.markSessionDirty() })
            items.append(.action(icon: .close, title: L("Unsplit")) { [weak self] in self?.unsplitEditor() })
        }
        if let url {
            items += [
                .separator,
                .action(icon: .refresh, title: L("Local History…")) { [weak self] in
                    self?.presentLocalHistory(for: url, isFolder: false)
                },
                .action(icon: .file, title: L("Copy Path")) { [weak self] in
                    self?.input.platform.clipboardString = WorkspacePaths.display(url)
                    self?.status.setMessage(L("Copied path"))
                },
                .action(icon: .folderOpen, title: Self.revealTitle) { [weak self] in self?.revealInFileManager(url) }
            ]
            if url.pathExtension.lowercased() == "sql", let doc = documents[id] {
                let active = database.connections()
                if !active.isEmpty {
                    items.append(.separator)
                    for profile in active {
                        items.append(.action(icon: .terminal, title: L("Open in SQL Console") + " · " + profile.name) { [weak self] in
                            self?.database.open(profile, sql: doc.text)
                        })
                    }
                }
            }
        }
        presentDropdown(anchor: point, width: 240, items: items)
    }

    /// Closes the tabs of the project being left; ones with unsaved edits stay open.
    private func closeCleanDocuments() {
        for tab in tabs.tabs where documents[tab.id]?.isDirty != true && database.consoles[tab.id] == nil {
            tabs.closeTab(id: tab.id)
        }
    }

    private func restoreProjectState(for project: URL, reopeningFiles: Bool) {
        guard let state = ProjectStateStore.load(from: UserDefaults.standard.data(forKey: Self.projectsKey))
            .state(for: WorkspacePaths.display(project))?.existingOnly(fileExists: { Self.isWorthReopening($0, in: project) }) else { return }
        androidDeviceID = state.androidDevice
        for (path, items) in state.breakpoints {
            let url = URL(fileURLWithPath: path)
            breakpointsByPath[Self.debugSourceKey(url)] = (url, Dictionary(items.map { ($0.line, $0) }) { first, _ in first })
        }
        for (path, items) in state.bookmarks {
            let url = URL(fileURLWithPath: path)
            bookmarksByPath[Self.debugSourceKey(url)] = (url, Dictionary(items.map { ($0.line, $0.text) }) { first, _ in first })
        }
        for id in documents.keys { showBreakpoints(in: id) }
        if let run = state.runConfiguration {
            awaitedRunName = run
            refreshRunConfigurations()
        }
        pendingExpanded = Set(state.expandedFolders.map { Self.sessionPath(URL(fileURLWithPath: $0)) })
        selectTreeView(state.treeView)
        if let entries = folderEntries[project] { expandPendingFolders(in: entries) }
        if let name = state.bottomTool, let tool = Self.bottomTool(named: name) {
            bottomHost.tool = tool
            updateBottomStripe()
            startTerminalIfShown()
        }
        setBottomPanel(visible: state.bottomPanelVisible)
        guard reopeningFiles, !state.openFiles.isEmpty else { return }
        restoreRemaining = state.openFiles.count
        restoreActive = state.activeFile?.lowercased()
        restoreSplit = nil
        for file in state.openFiles {
            pendingCursor[file.path.lowercased()] = CodePosition(line: file.line, column: file.column)
            if file.pinned { pendingPinned.insert(Self.sessionPath(URL(fileURLWithPath: file.path))) }
            io.openForRestore(URL(fileURLWithPath: file.path), largeFileThresholdBytes: largeFileThresholdBytes)
        }
        root.requestAnimationTick()
    }

    /// Expands restored tree folders once their parent's listing is known.
    private func expandPendingFolders(in entries: [WorkspaceEntry]) {
        guard !pendingExpanded.isEmpty else { return }
        for entry in entries where entry.isDirectory {
            guard pendingExpanded.remove(Self.sessionPath(entry.url)) != nil else { continue }
            browser.expandedIDs.insert(AnyHashable(entry.url))
            if folderEntries[entry.url] == nil { io.list(entry.url, asRoot: false) }
        }
        rebuildTree()
    }

    private func updateTreePicker() {
        guard let folder else { return }
        let built = ProjectTreePickerPresenter.build(
            workspaceName: folder.lastPathComponent,
            selectedView: treeView,
            index: treeIndex,
            appearance: appearance
        )
        treeOptions = built.options
        treePicker.replaceRichItems(built.items, selectedIndex: built.selectedOptionIndex)
    }

    private func selectTreeView(_ view: ProjectTreeView) {
        guard let folder else { return }
        let directory = view.directory(in: folder)
        treeView = directory == nil ? .workspace : view
        treeDirectory = directory == folder ? nil : directory
        browser.selectedIDs = []
        updateTreePicker()
        if let treeDirectory, folderEntries[treeDirectory] == nil {
            io.list(treeDirectory, asRoot: false)
            root.requestAnimationTick()
        }
        rebuildTree()
        markSessionDirty()
    }

    private func rebuildTree() {
        guard let directory = treeDirectory ?? folder, let entries = folderEntries[directory] else {
            browser.nodes = []
            treeMessage.string = folder == nil ? "" : L("Loading…")
            return
        }
        browser.nodes = nodes(for: entries)
        treeMessage.string = ""
        if browser.nodes.isEmpty {
            if treeView.usesIndex && treeIndex == nil { treeMessage.string = L("Indexing…") }
            else if treeView == .tests { treeMessage.string = L("No tests in the index") }
            else if treeView == .sources { treeMessage.string = L("No sources in the index") }
            else { treeMessage.string = L("Empty folder") }
        }
    }

    private func nodes(for entries: [WorkspaceEntry]) -> [TreeViewWidget.Node] {
        guard let folder else { return [] }
        let isDark = appearance == .dark
        return entries.filter { entry in
            entry.url == creatingEntry || treeView.shows(entry, root: folder, index: treeIndex, excluded: settings.excludedFolders)
        }.map { entry in
            let name = entry.url.lastPathComponent
            guard entry.isDirectory else {
                let badge = ChillPalette.fileBadge(for: name)
                let tex = ChillIcons.shared.fileIcon(forFileName: name, dark: isDark)
                return .init(id: entry.url, title: name, icon: badge.icon,
                             iconColor: badge.color, badgeText: badge.badge,
                             titleColor: gitTitleColor(entry.url),
                             iconTexture: tex)
            }
            let closedTex = ChillIcons.shared.folderIcon(forFolderName: name, isOpen: false, dark: isDark)
            let openTex = ChillIcons.shared.folderIcon(forFolderName: name, isOpen: true, dark: isDark)
            return .init(
                id: entry.url, title: name, icon: .folder, expandedIcon: .folderOpen,
                titleColor: gitTitleColor(entry.url),
                iconTexture: closedTex,
                expandedIconTexture: openTex,
                isExpandable: true, isExpandedByDefault: false,
                children: folderEntries[entry.url].map(nodes(for:)) ?? []
            )
        }
    }

    private func isDirectory(_ url: URL) -> Bool {
        folderEntries.values.contains { $0.contains { $0.url == url && $0.isDirectory } }
    }

    private func showMetadata(_ source: MetadataSource) {
        let id = source.uri
        if let displayedID { languageServices.attachMetadata(id, from: displayedID) }
        let editor: CodeEditorWidget
        if let pane = metadataPanes[id] {
            editor = pane.editor
            if editor.text != source.text { editor.text = source.text }
            tabs.selectTab(id: id)
        } else {
            editor = CodeEditorWidget(textRenderer: renderer, text: source.text)
            editor.isEditable = false
            editor.separatesGutter = false
            editor.showGutterDivider = true
            editor.backgroundCornerRadius = 0
            editor.gutterWidth = 64
            editor.lineNumberRightPadding = 20
            editor.highlighter = ChillHighlighter.make(for: .csharp)
            editor.onCursorChange = { [weak self] line, column in
                guard let self, self.displayedID == id else { return }
                self.updatePosition(line: line, column: column)
            }
            apply(settings, to: editor, id: nil, fileName: "Metadata.cs")
            metadataPanes[id] = (editor, source.assembly, source.symbol)
            tabs.openTab(EditorTabItem(id: id, title: "\(source.symbol) [metadata]"))
        }
        let range = source.range
        guard editor.lines.indices.contains(range.startLine) else { return }
        let line = editor.lines[range.startLine]
        let start = LSPText.column(ofUTF16Offset: range.startCharacter, in: line)
        let end = range.startLine == range.endLine ? LSPText.column(ofUTF16Offset: range.endCharacter, in: line) : start
        editor.select(from: CodePosition(line: range.startLine, column: start),
                      to: CodePosition(line: range.startLine, column: end))
        input.becomeFirstResponder(editor)
    }

    private var largeFileThresholdBytes: Int64? {
        settings.largeFileModeEnabled ? Int64(max(1, settings.largeFileThresholdMB)) * 1024 * 1024 : nil
    }

    private func showLargeFile(_ url: URL, size: Int64) {
        let id = url.path(percentEncoded: false)
        if largeFilePanes[id] == nil {
            largeFilePanes[id] = LargeFilePane(renderer: renderer, url: url, fileSizeBytes: size) { [weak context] in
                context?.wakeFromBackground()
            }
            let fileName = url.lastPathComponent
            let badge = ChillPalette.fileBadge(for: fileName)
            let iconTex = ChillIcons.shared.fileIcon(forFileName: fileName, dark: appearance == .dark)
            tabs.openTab(EditorTabItem(id: id, title: fileName, icon: badge.icon,
                                       iconColor: badge.color, badgeText: badge.badge, iconTexture: iconTex))
            root.requestAnimationTick()
        } else {
            tabs.selectTab(id: id)
        }
        if folder == nil { io.list(url.deletingLastPathComponent(), asRoot: true) }
    }

    private func showPDF(_ url: URL) {
        let id = url.path(percentEncoded: false)
        if pdfPanes[id] == nil {
            pdfPanes[id] = PDFPane(renderer: renderer, url: url, images: context.renderer.imageStore)
            tabs.openTab(EditorTabItem(id: id, title: url.lastPathComponent))
            root.requestAnimationTick()
        } else { tabs.selectTab(id: id) }
        if folder == nil { io.list(url.deletingLastPathComponent(), asRoot: true) }
    }

    private func showDocument(_ document: WorkspaceDocument) {
        let id = document.url.path(percentEncoded: false)
        if documents[id] == nil {
            let fileName = document.url.lastPathComponent
            let language = SourceLanguage(fileName: fileName)
            let palette = ChillPalette.of(appearance)
            let editor = CodeEditorWidget(textRenderer: renderer, text: document.text)
            editor.separatesGutter = false
            editor.showGutterDivider = true
            editor.backgroundCornerRadius = 0
            editor.gutterWidth = 64
            editor.lineNumberRightPadding = 20
            fileStyles[id] = EditorConfig.of(document.url)
            apply(settings, to: editor, id: id, fileName: fileName)
            // What the file is like counts when nothing says otherwise.
            if fileStyles[id]?.usesTabs == nil { editor.insertsTabs = EditorConfig.isIndentedWithTabs(editor.lines) }
            editor.lineNumberColor = palette.lineNumber
            editor.indentGuideColor = palette.indentGuide
            editor.rightMarginColor = palette.rightMargin
            editor.highlighter = HTTPRequestFile.isRequestFile(fileName) ? HTTPHighlighter.make() : ChillHighlighter.make(for: language)
            let byIndentation = CodeEditing.foldsByIndentation(fileName: fileName)
            editor.foldRangesProvider = { CodeEditing.foldRanges($0, byIndentation: byIndentation) }
            // The same thin chevrons as the project tree.
            if let collapsed = ChillIcons.shared.uiGlyph("chevron-right"), let expanded = ChillIcons.shared.uiGlyph("chevron-down") {
                editor.foldChevronTextures = (collapsed, expanded)
            }
            editor.onCodeHover = { [weak self, weak editor] info in
                guard let self, let editor else { return }
                self.debugValueInspector.handleCodeHover(info: info, lines: editor.lines, language: language)
                let target = info.flatMap { self.documentationTarget(id: id, editor: editor, line: $0.line, column: $0.column, language: language) }
                self.quickDocumentation.hover(target, at: info?.rootPoint)
            }
            editor.onEdit = { [weak self, weak editor] in
                guard let self, let editor else { return }
                self.lastEditAt = Date()
                if let pane = self.markdownPanes[id] { pane.update(editor.text) }
                self.moveBreakpoints(in: id)
                if !editor.lineNumberColors.isEmpty { editor.lineNumberColors = [:] }
                self.updateTab(id)
                self.languageServices.change(id: id) { [weak editor] in editor?.text ?? "" }
                if self.displayedID == id {
                    self.usageLenses.reset()
                    if self.conflictBar.isOpen { self.conflictBar.refresh() }
                }
                guard !self.isReloading else { return }
                self.completionAfterEdit(in: id)
                self.signatureHelpAfterEdit(in: id)
                if self.settings.autoSave == .afterDelay {
                    self.pendingAutoSave[id] = Date()
                    self.root.requestAnimationTick()
                }
            }
            editor.onGutterClick = { [weak self] line, alternate in
                self?.toggleBreakpoint(url: document.url, line: line, askCondition: alternate)
            }
            editor.onContextMenu = { [weak self, weak editor] point in
                guard let self, let editor else { return }
                self.presentEditorMenu(editor, at: point)
            }
            editor.conditionalBreakpointGlyph = ChillIcons.shared.uiGlyph("breakpoint-conditional")
            editor.breakpoints = editorBreakpoints(for: document.url)
            breakpointLines[id] = editor.breakpoints.isEmpty ? nil : editor.lines
            if let location = executionLocation, location.key == Self.debugSourceKey(document.url) {
                editor.executionLine = location.line
            }
            editor.onCursorChange = { [weak self] line, column in
                self?.structuralSelection.handleCursorOrEdit()
                self?.quickDocumentation.dismiss()
                self?.debugValueInspector.dismissPopup()
                if let self, self.signaturePopup != nil, self.signatureLine != line { self.dismissSignatureHelp() }
                self?.updatePosition(line: line, column: column)
                self?.markSessionDirty()
                if let self, self.displayedID == id, self.conflictBar.isOpen { self.conflictBar.updateLabel() }
            }
            documents[id] = OpenDocument(saved: document, editor: editor, cleanRevision: editor.textRevision)
            if testsPane.coverage != nil, let opened = documents[id] { showCoverage(in: opened) }
            if document.url.pathExtension.lowercased() == "md" {
                let pane = MarkdownPane(renderer: renderer, editor: editor, url: document.url, images: context.renderer.imageStore) { [weak self] url in
                    self?.input.platform.openURL(url)
                }
                pane.update(document.text)
                markdownPanes[id] = pane
            }
            editor.warningColor = palette.warning
            if languageServices.open(id: id, url: document.url, text: document.text,
                                     root: folder ?? document.url.deletingLastPathComponent()) {
                analyzedDocuments.insert(id)
            }
            applyMarkers(to: id)
            if let caret = pendingCursor.removeValue(forKey: Self.sessionPath(document.url)) {
                editor.select(from: caret, to: caret)
            }
            if let reveal = pendingReveal, reveal.id == id {
                pendingReveal = nil
                editor.select(from: CodePosition(line: reveal.line, column: reveal.column),
                              to: CodePosition(line: reveal.line, column: reveal.column + reveal.length))
            }
            let badge = ChillPalette.fileBadge(for: fileName)
            let iconTex = ChillIcons.shared.fileIcon(forFileName: fileName, dark: appearance == .dark)
            tabs.openTab(EditorTabItem(id: id, title: fileName, icon: badge.icon,
                                       iconColor: badge.color, badgeText: badge.badge, iconTexture: iconTex))
        } else {
            tabs.selectTab(id: id)
        }
        // A file opened on its own brings its folder into the sidebar. With a project open it is only a tab:
        // a jump into a library or a generated interface must not replace the project.
        if folder == nil, !WorkspacePaths.isTemporary(document.url) {
            io.list(document.url.deletingLastPathComponent(), asRoot: true)
            root.requestAnimationTick()
        }
        browser.isPanelFocused = false
        browser.selectedID = AnyHashable(document.url)
    }

    // MARK: - Display

    private func display(_ id: String?) {
        guard displayedID != id || id == nil else { return }
        if settings.autoSave == .onSwitch, let previous = displayedID, previous != id {
            save(previous, automatic: true)
        }
        usageLenses.reset()
        definitionRequest = nil
        if let id, navigatingToID == id {
            navigatingToID = nil
        } else if id != nil, let here = currentLocation {
            navigation.record(here)
        }
        let previousID = displayedID
        displayedID = id
        if let id, id == editorArea.otherID {
            // Its tab was closed: the split has nothing on that side any more.
            let isOver = previousID.map { previous in !tabs.tabs.contains { $0.id == previous } } ?? true
            _ = editorArea.activate(id)
            if isOver { editorArea.unsplit() }
        } else if id == nil { editorArea.unsplit() }
        if let id {
            recentDocumentIDs.removeAll { $0 == id }
            recentDocumentIDs.insert(id, at: 0)
            if recentDocumentIDs.count > 50 { recentDocumentIDs.removeLast() }
        }
        markSessionDirty()
        refreshTabTitles()
        if let id, let document = documents[id] {
            io.checkDisk([(id: id, document: document.saved)])
        }
        editorPane.documentToolbar = id.flatMap { markdownPanes[$0]?.modeControl }
        editorPane.setNeedsLayout()
        editorArea.setActive(id: id, title: tabTitle(id), id.flatMap(tabView) ?? welcome.frame(maxWidth: .infinity, maxHeight: .infinity))
        editorPane.contentFillsBottom = id == Self.openProjectTabID
        openProjectButton.isActive = (id == Self.openProjectTabID)
        if id == Self.openProjectTabID {
            openProject.refreshView()
            findBar.attach(nil)
            findBar.dismiss()
            editorPane.showInspectionCheck = false
            status.setBreadcrumbs(["OpenProject", openProject.serverName.isEmpty ? L("Connect") : openProject.serverName])
            status.setDocumentMeta(lineEnding: "", encoding: "", indent: "", language: "OpenProject")
            status.setMessage("")
        } else if let id, let console = database.consoles[id] {
            findBar.attach(console.editor)
            editorPane.showInspectionCheck = false
            dismissCompletion()
            browser.isPanelFocused = false
            input.becomeFirstResponder(console.editor)
            let lang = console.profile.engine.rawValue + (console.profile.readOnly ? " · RO" : "")
            status.setBreadcrumbs([L("Database"), console.profile.name])
            status.setDocumentMeta(lineEnding: "", encoding: "UTF-8", indent: "", language: lang)
            status.setMessage("")
            updatePosition(line: console.editor.cursorLine, column: console.editor.cursorColumn)
        } else if let id, let pane = metadataPanes[id] {
            findBar.dismiss()
            findBar.attach(pane.editor)
            editorPane.showInspectionCheck = false
            dismissCompletion()
            browser.isPanelFocused = false
            input.becomeFirstResponder(pane.editor)
            status.setBreadcrumbs([L("External Libraries"), pane.assembly, pane.symbol])
            status.setDocumentMeta(lineEnding: "", encoding: "", indent: "", language: L("C# · Read-only"))
            status.setMessage(L("Decompiled from \(pane.assembly)"))
            updatePosition(line: pane.editor.cursorLine, column: pane.editor.cursorColumn)
        } else if let id, let large = largeFilePanes[id] {
            findBar.attach(nil)
            findBar.dismiss()
            editorPane.showInspectionCheck = false
            input.resignFirstResponder()
            status.setBreadcrumbs([large.url.lastPathComponent])
            status.setDocumentMeta(lineEnding: "", encoding: "UTF-8", indent: "", language: L("Large File · Read-Only"))
            status.setMessage("")
        } else if let id, let pdf = pdfPanes[id] {
            findBar.attach(nil)
            findBar.dismiss()
            editorPane.showInspectionCheck = false
            input.resignFirstResponder()
            status.setBreadcrumbs([pdf.url.lastPathComponent])
            status.setDocumentMeta(lineEnding: "", encoding: "", indent: "", language: "PDF")
            status.setMessage("")
        } else if let id, let diff = diffViews[id] {
            findBar.attach(nil)
            editorPane.showInspectionCheck = false
            status.setBreadcrumbs([L("Diff"), diff.path])
            status.setDocumentMeta(lineEnding: "", encoding: "", indent: "", language: L("Diff"))
        } else if let id, let document = documents[id] {
            findBar.attach(document.editor)
            editorPane.showInspectionCheck = analyzedDocuments.contains(id)
            applyMarkers(to: id)
            dismissCompletion()
            refreshRunConfigurations()
            browser.isPanelFocused = false
            input.becomeFirstResponder(document.editor)
            updatePosition(line: document.editor.cursorLine, column: document.editor.cursorColumn)
            showStatus(for: document.saved)
        } else {
            welcome.setRecent(recentWorkspaces)
            findBar.attach(nil)
            findBar.dismiss()
            editorPane.showInspectionCheck = false
            input.resignFirstResponder()
            status.setBreadcrumbs(folder.map { [$0.lastPathComponent] } ?? [L("Ready")])
            status.setDocumentMeta(lineEnding: "", encoding: "", indent: "", language: "")
            status.setPosition(line: 0, column: 0)
        }
        updateConflictBar()
        updateTitle()
    }

    /// Shows the tab and marks it in the bar.
    private func goTo(_ id: String?) {
        if let id, tabs.selectedID != id { tabs.selectTab(id: id) }
        display(id)
    }

    private func tabTitle(_ id: String?) -> String { id.flatMap { id in tabs.tabs.first { $0.id == id }?.title } ?? "" }

    /// What the tab shows.
    private func tabView(_ id: String) -> Widget? {
        let view: Widget? = id == Self.openProjectTabID ? openProject : database.consoles[id] ?? metadataPanes[id]?.editor
            ?? largeFilePanes[id] ?? pdfPanes[id] ?? diffViews[id]?.viewer ?? markdownPanes[id] ?? documents[id]?.editor
        return view?.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Split

    /// Shows this tab next to the other file: to its right, or under it.
    func splitEditor(_ axis: WidgetAxis, with id: String? = nil) {
        guard let id = id ?? displayedID else { return }
        let isOpen = { (id: String) in self.tabs.tabs.contains { $0.id == id } }
        let partner = id == displayedID
            ? editorArea.otherID ?? recentDocumentIDs.first { $0 != id && isOpen($0) } ?? tabs.tabs.first { $0.id != id }?.id
            : displayedID
        guard let partner, let view = tabView(partner) else {
            status.setMessage(L("Open another file to split the editor"))
            return
        }
        editorArea.unsplit()
        goTo(id)
        // The view may have been in the half that just closed.
        editorArea.split(axis, otherID: partner, title: tabTitle(partner), view, otherFirst: true)
        applyMarkers(to: partner)
        if let editor = shownEditor { input.becomeFirstResponder(editor) }
        markSessionDirty()
    }

    private func unsplitEditor() {
        editorArea.unsplit()
        if let editor = shownEditor { input.becomeFirstResponder(editor) }
        markSessionDirty()
    }

    /// Typing or clicking in the other half makes it the active one.
    private func followFocusInSplit() {
        let focused = input.focusedWidget
        guard focused !== lastFocused else { return }
        lastFocused = focused
        if let focused, let other = editorArea.otherID, editorArea.id(holding: focused) == other { goTo(other) }
    }

    private func showStatus(for document: WorkspaceDocument) {
        guard !isChatMode else { return }
        let url = document.url
        let fileName = url.lastPathComponent
        let language = SourceLanguage(fileName: fileName)
        let badge = ChillPalette.fileBadge(for: fileName)
        var crumbs: [String] = []
        if let folder, let rel = WorkspacePaths.relative(url, to: folder) {
            crumbs.append(folder.lastPathComponent)
            crumbs.append(contentsOf: rel.split(separator: "/").map(String.init))
        } else {
            crumbs = [fileName]
        }
        status.setBreadcrumbs(crumbs, fileBadge: (badge.badge, badge.color))
        let id = document.url.path(percentEncoded: false)
        let indent = documents[id]?.editor.insertsTabs == true ? L("Tabs") : L("\(settings(for: id).tabWidth) spaces")
        status.setDocumentMeta(
            lineEnding: document.lineEndingName,
            encoding: document.encodingName,
            indent: indent,
            language: language.displayName
        )
    }

    private func updatePosition(line: Int, column: Int) {
        guard !isChatMode else { return }
        status.setPosition(line: line + 1, column: column + 1)
    }

    private func updateTitle() {
        var parts: [String] = []
        if let id = displayedID, let pane = metadataPanes[id] { parts.append("\(pane.symbol) [metadata]") }
        if let id = displayedID, let url = documents[id]?.saved.url ?? pdfPanes[id]?.url ?? largeFilePanes[id]?.url { parts.append(url.lastPathComponent) }
        if let folder, folder.lastPathComponent != "ChillIt IDE" { parts.append(folder.lastPathComponent) }
        parts.append("ChillIt IDE")
        context.setTitle(parts.joined(separator: " — "))
    }

    /// Tabs of files with the same name also show the folder.
    private func refreshTabTitles() {
        var items = tabs.tabs
        let files = items.indices.compactMap { index -> (index: Int, url: URL)? in
            let id = items[index].id
            return (documents[id]?.saved.url ?? pdfPanes[id]?.url ?? largeFilePanes[id]?.url).map { (index, $0) }
        }
        for (file, title) in zip(files, TabTitles.titles(for: files.map(\.url), in: folder)) { items[file.index].title = title }
        if items != tabs.tabs { tabs.setTabs(items, selectedID: tabs.selectedID) }
    }

    private func updateTab(_ id: String) {
        guard let document = documents[id],
              let index = tabs.tabs.firstIndex(where: { $0.id == id }) else { return }
        let dirty = document.isDirty
        var items = tabs.tabs
        guard items[index].isDirty != dirty else { return }
        items[index].isDirty = dirty
        tabs.setTabs(items, selectedID: tabs.selectedID)
    }

    private func saveSelected() {
        guard let id = displayedID else { return }
        if let console = database.consoles[id] {
            console.save()
            return
        }
        save(id)
    }

    /// `automatic`: not asked for by the user, so a file deleted on disk is not brought back.
    private func save(_ id: String, automatic: Bool = false) {
        if automatic, announcedDiskChange[id] == "deleted" {
            pendingAutoSave[id] = nil
            return
        }
        if let document = documents[id], document.isDirty, !saving.contains(id) {
            // An undoable edit, so the clean-up shows in the editor and the saved text matches it.
            document.editor.replaceText(settings(for: id).preparedForSave(document.text))
        }
        pendingAutoSave[id] = nil
        guard let document = documents[id], document.isDirty, saving.insert(id).inserted else { return }
        let text = document.text
        savingRevision[id] = document.editor.textRevision
        io.save(document.saved, id: id, text: text, recreating: !automatic, lineEnding: fileStyles[id]?.lineEnding)
        recordLocalHistory(url: document.saved.url, text: text, label: L("Saved"))
        status.setMessage(L("Saving \(document.saved.url.lastPathComponent)…"))
    }

    private func flushDelayedAutoSaves() {
        guard settings.autoSave == .afterDelay else {
            pendingAutoSave.removeAll()
            return
        }
        let now = Date()
        for (id, edited) in pendingAutoSave where now.timeIntervalSince(edited) >= settings.autoSaveDelay {
            // A save already running for this file picks the edit up on the next pass.
            guard !saving.contains(id) else { continue }
            save(id, automatic: true)
        }
        // A save that is running wakes the window when it ends.
        let next = pendingAutoSave.filter { !saving.contains($0.key) }.values.min()
        Widget.requestAnimationTick(at: next?.addingTimeInterval(settings.autoSaveDelay))
    }

    // MARK: - Find

    func openFind(replace: Bool) {
        guard let id = displayedID, documents[id] != nil || metadataPanes[id] != nil else { return }
        let replace = replace && metadataPanes[id] == nil
        findBar.open(replace: replace)
        editorPane.setNeedsLayout()
        input.becomeFirstResponder(replace && !findBar.findField.text.isEmpty ? findBar.replaceField : findBar.findField)
        findBar.findField.selectAll()
    }

    func closeFind() {
        findBar.dismiss()
        editorPane.setNeedsLayout()
        if let id = displayedID, let editor = documents[id]?.editor ?? metadataPanes[id]?.editor {
            input.becomeFirstResponder(editor)
        }
    }

    // MARK: - Settings

    private func settings(for id: String?) -> EditorSettings { settings.following(id.flatMap { fileStyles[$0] } ?? EditorConfig()) }

    /// An `.editorconfig` was changed: every open file may have another style.
    private func readFileStyles() {
        for (id, document) in documents {
            let style = EditorConfig.of(document.saved.url)
            guard style != fileStyles[id] else { continue }
            fileStyles[id] = style
            apply(settings, to: document.editor, id: id, fileName: document.saved.url.lastPathComponent)
            if id == displayedID { showStatus(for: document.saved) }
        }
    }

    private func apply(_ settings: EditorSettings, to editor: CodeEditorWidget, id: String?, fileName: String) {
        let style = id.flatMap { fileStyles[$0] } ?? EditorConfig()
        let settings = settings.following(style)
        if let usesTabs = style.usesTabs { editor.insertsTabs = usesTabs }
        let rules = LineEditing.typingRules(fileName: fileName)
        editor.autoClosingPairs = settings.autoCloseBrackets ? rules.pairs : [:]
        editor.indentAfter = settings.smartIndent ? rules.indentAfter : []
        editor.smartHome = settings.smartHome
        editor.multiCursorEnabled = settings.multiCursorEnabled
        editor.showsMinimap = settings.showMinimap
        editor.fontSize = Float(settings.fontSize)
        editor.lineHeight = CGFloat(settings.lineHeight)
        editor.tabSpaces = settings.tabWidth
        editor.indentGuideWidth = settings.tabWidth
        editor.showIndentGuides = settings.showIndentGuides
        editor.wrapsLines = settings.wrapLines
        editor.rightMarginColumn = settings.rightMargin
        editor.showsLineNumbers = settings.showLineNumbers
        editor.highlightsCurrentLine = settings.highlightCurrentLine
    }

    private func apply(_ settings: EditorSettings, to terminal: TerminalView) {
        terminal.fontSize = Float(settings.terminalFontSize)
        terminal.shellCommandLine = settings.terminalShell.isEmpty ? nil : settings.terminalShell
    }

    private func reindex(_ url: URL) {
        io.index(url, excluding: Set(settings.excludedFolders))
        io.watch(url, ignoring: Set(settings.excludedFolders))
    }

    /// Opens or closes language servers after the per-language switches change; with
    /// `restart`, stops every server first so they start again with the current SDKs.
    private func reattachLanguageServers(restart: Bool = false) {
        usageLenses.reset()
        languageServices.isEnabled = { [settings] in settings.languageServerEnabled($0) }
        if restart {
            languageServices.stopAll()
            analyzedDocuments.removeAll()
            diagnosticsByPath.removeAll()
            bottomPanel.recordLog(L("Restarted language servers"))
        }
        for (id, document) in documents {
            languageServices.close(id: id)
            document.editor.highlighter = ChillHighlighter.make(for: SourceLanguage(fileName: document.saved.url.lastPathComponent))
            analyzedDocuments.remove(id)
            if languageServices.open(id: id, url: document.saved.url, text: document.text,
                                     root: folder ?? document.saved.url.deletingLastPathComponent()) {
                analyzedDocuments.insert(id)
            } else {
                diagnosticsByPath[WorkspacePaths.display(document.saved.url).lowercased()] = nil
            }
            applyMarkers(to: id)
        }
        languageServices.stopUnused()
        refreshProblems()
    }

    /// Once typing pauses, compares the displayed document with its saved text, so undoing all
    /// edits makes it clean again. One full comparison per pause, never per keystroke.
    private func checkCleanAfterTyping() {
        guard let id = displayedID, let document = documents[id], document.isDirty else { return }
        let revision = document.editor.textRevision
        guard cleanCheckedRevision[id] != revision else { return }
        let due = lastEditAt.addingTimeInterval(0.4)
        guard Date() >= due else { return Widget.requestAnimationTick(at: due) }
        cleanCheckedRevision[id] = revision
        if document.text.utf8.elementsEqual(document.saved.text.utf8) {
            documents[id]?.cleanRevision = revision
            updateTab(id)
        }
    }

    private func isEditor(at rootPoint: CGPoint) -> Bool {
        var widget = root.hitTest(rootPoint)
        while let current = widget {
            if current is CodeEditorWidget { return true }
            widget = current.parent
        }
        return false
    }

    /// Ctrl/Cmd+wheel: one notch makes the editor font 1 pt larger (away from you) or smaller.
    private func zoomEditor(by deltaY: CGFloat) {
        let notch: CGFloat = 32
        if (zoomScroll > 0) != (-deltaY > 0) { zoomScroll = 0 }
        zoomScroll -= deltaY
        let steps = Int(zoomScroll / notch)
        guard steps != 0 else { return }
        zoomScroll -= CGFloat(steps) * notch
        let range = EditorSettings.fontSizes
        let size = min(range.upperBound, max(range.lowerBound, settings.fontSize + steps))
        guard size != settings.fontSize else { return }
        var new = settings
        new.fontSize = size
        updateSettings(new)
        status.setMessage(L("Editor font size: \(size) pt"))
    }

    private func updateSettings(_ new: EditorSettings) {
        guard new != settings else { return }
        let old = settings
        settings = new
        if old.syntaxColors != new.syntaxColors {
            ChillHighlighter.configure(new.syntaxColors)
            root.themeOverride = ChillPalette.of(appearance).widgetTheme
            var remaining = old
            remaining.syntaxColors = new.syntaxColors
            if remaining == new {
                Preferences.set(new.encoded(), forKey: Self.settingsKey)
                return
            }
        }
        for pane in metadataPanes.values { apply(new, to: pane.editor, id: nil, fileName: "Metadata.cs") }
        if old.ai != new.ai {
            storeAIKeys(old.ai, new.ai)
            rightPanel.aiPane.syncSettings(new.ai)
            testsPane.findsCauses = new.ai.enabled
            if !new.ai.enabled || !new.ai.inlineCompletionEnabled {
                aiCompletion.dismiss()
            }
        }
        if old.proxy != new.proxy {
            NetworkProxy.apply(new.proxy)
        }
        Preferences.set(new.encoded(), forKey: Self.settingsKey)
        for (id, document) in documents { apply(new, to: document.editor, id: id, fileName: document.saved.url.lastPathComponent) }
        for terminal in allTerminals + [runPane.terminal] { apply(new, to: terminal) }
        if old.tabOverflow != new.tabOverflow {
            tabs.overflow = new.tabOverflow == .wrap ? .wrap : .scroll
            editorPane.setNeedsLayout()
        }
        if old.showInlineProblems != new.showInlineProblems { for id in documents.keys { applyMarkers(to: id) } }
        if old.showUsageCounts != new.showUsageCounts || old.showCodeAuthor != new.showCodeAuthor { usageLenses.reset() }
        if old.disabledLanguageServers != new.disabledLanguageServers { reattachLanguageServers() }
        if old.localHistoryRetentionDays != new.localHistoryRetentionDays || old.localHistoryMaxFileMB != new.localHistoryMaxFileMB {
            pruneLocalHistory()
        }
        if old.excludedFolders != new.excludedFolders, let folder {
            reindex(folder)
            if case .project = treeView { rebuildTree() }
        }
        updateToolPanelVisibility()
        if let id = displayedID, let document = documents[id] { showStatus(for: document.saved) }
    }

    private func updateToolPanelVisibility() {
        let showNuGet = settings.isNuGetVisible(in: projectEcosystem)
        let showGit = settings.isGitVisible(in: projectEcosystem)

        packagesStripeButton.isHidden = !showNuGet
        commitStripeButton.isHidden = !showGit
        gitLogStripeButton.isHidden = !showGit
        runStripeButton.isHidden = !settings.showRunPanelButton
        debugStripeButton.isHidden = !settings.showDebugPanelButton
        testsStripeButton.isHidden = !settings.showTestsPanelButton
        terminalStripeButton.isHidden = !settings.showTerminalPanelButton
        problemsStripeButton.isHidden = !settings.showProblemsPanelButton
        notificationsStripeButton.isHidden = !settings.showNotificationsPanelButton
        structureStripeButton.isHidden = !settings.showStructurePanelButton
        monitoringStripeButton.isHidden = !settings.showMonitoringPanelButton
        let showAndroid = androidSDK != nil && settings.isAndroidVisible(hasAndroidModule: !androidConfigurations.isEmpty)
        // A panel restored with the session stays until the project has been read.
        let closesAndroid = !showAndroid && (androidProjectsRead || folder == nil || settings.androidPanels == .hide)
        androidStripeButton.isHidden = !showAndroid
        logcatStripeButton.isHidden = !showAndroid
        rightPanel.androidPane.hidesEmulator = settings.showAndroidInIDE
        aiStripeButton.isHidden = !settings.showAIPanelButton
        chatsStripeButton.isHidden = !settings.showAIPanelButton
        if isChatMode && !settings.showAIPanelButton { setChatMode(false) }
        databaseStripeButton.isHidden = !settings.showDatabasePanelButton

        if sidebarVisible && sidebarHost.tool == .commit && !showGit {
            showSidebarTool(.project)
        }
        if bottomVisible {
            let currentHidden = switch bottomHost.tool {
            case .packages: !showNuGet
            case .git, .pulls: !showGit
            case .run: !settings.showRunPanelButton
            case .debug: !settings.showDebugPanelButton
            case .tests: !settings.showTestsPanelButton
            case .terminal: !settings.showTerminalPanelButton
            case .problems: !settings.showProblemsPanelButton
            case .logcat: closesAndroid
            case .todo, .hierarchy, .http: false
            }
            if currentHidden { setBottomPanel(visible: false) }
        }
        if rightVisible {
            let currentHidden = switch rightPanel.tool {
            case .ai: !settings.showAIPanelButton
            case .database: !settings.showDatabasePanelButton
            case .notifications: !settings.showNotificationsPanelButton
            case .structure: !settings.showStructurePanelButton
            case .monitoring: !settings.showMonitoringPanelButton
            case .android: closesAndroid
            }
            if currentHidden { setRightPanel(visible: false) }
        }
        leftStripe.setNeedsLayout()
        rightStripe.setNeedsLayout()
    }

    /// New processes pick the SDKs up; language servers restart with them when Settings closes.
    private func updateSDKs(_ sdks: SDKSettings) {
        guard sdks != Toolchain.sdks else { return }
        Toolchain.configure(sdks)
        Preferences.set(sdks.encoded(), forKey: Self.sdkSettingsKey)
        refreshRunConfigurations()
        updateToolPanelVisibility()
        readAndroidDevices()
        // Fields report every keystroke, so servers restart once Settings closes.
        languageServersNeedRestart = true
    }

    func presentSettings() {
        dismissDropdown()
        dismissSearchEverywhere()
        guard settingsOverlay == nil else { return }
        let overlay = SettingsOverlay(
            renderer: renderer, appearance: appearance, settings: settings,
            onAppearance: { [weak self] in self?.setAppearance($0) },
            onSettings: { [weak self] in self?.updateSettings($0) },
            sdks: Toolchain.sdks,
            onSDKs: { [weak self] in self?.updateSDKs($0) },
            onOpenProjectChange: { [weak self] in self?.openProject.configure($0) },
            shortcuts: keymap, keymapActions: keymapActions, category: settingsCategory,
            onRebuild: { [weak self] scrollToEnd in self?.rebuildSettings(scrollToEnd: scrollToEnd) },
            onShowMenu: { [weak self] anchor, top, width, items in
                self?.presentDropdown(anchor: anchor, width: width, items: items, anchorTop: top)
            },
            onRestart: { [weak self] in self?.restart() },
            onDismiss: { [weak self] in self?.dismissSettings() }
        )
        settingsOverlay = overlay
        root.addChild(overlay)
        root.setNeedsLayout()
        input.resignFirstResponder()
    }

    // MARK: - Keymap

    /// Gives every command the shortcut the keymap asks for, keeping the order they were registered in.
    private func applyKeymap() {
        guard let manager = commandManager else { return }
        let commands = manager.commands
        for command in commands { manager.unregister(id: command.id) }
        for command in commands {
            let chord = keymapSettings.shortcut(for: command.id, default: defaultShortcuts[command.id] ?? nil)
            manager.register(CommandAction(id: command.id, title: command.title, subtitle: command.subtitle,
                                           icon: command.icon, shortcut: chord, handler: command.handler))
        }
        let all = manager.commands
        keymap = all.map { command in
            let conflict = command.shortcut.flatMap { chord in all.first { $0.id != command.id && $0.shortcut == chord }?.title }
            return SettingsOverlay.Shortcut(id: command.id, title: command.title, keys: command.shortcut?.displayString ?? "",
                                            conflict: conflict, isCustom: keymapSettings.overrides[command.id] != nil)
        }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private var keymapActions: SettingsOverlay.KeymapActions {
        SettingsOverlay.KeymapActions(
            preset: keymapSettings.preset,
            onPreset: { [weak self] preset in self?.changeKeymap { $0.preset = preset } },
            onChange: { [weak self] id, chord in self?.changeKeymap { $0.overrides[id] = chord?.storageName ?? "" } },
            onReset: { [weak self] id in self?.changeKeymap { $0.overrides[id] = nil } },
            onResetAll: { [weak self] in self?.changeKeymap { $0.overrides.removeAll() } })
    }

    private func changeKeymap(_ change: (inout KeymapSettings) -> Void) {
        change(&keymapSettings)
        keymapSettings.save()
        applyKeymap()
        rebuildSettings(scrollToEnd: false)
    }

    /// Builds the Settings window again on the same page, e.g. after a model was added or removed.
    private func rebuildSettings(scrollToEnd: Bool) {
        guard let old = settingsOverlay else { return }
        settingsCategory = old.selectedCategory
        old.removeFromParent()
        settingsOverlay = nil
        presentSettings()
        settingsOverlay?.showImmediately()
        if scrollToEnd { settingsOverlay?.scrollToEnd() }
    }

    func dismissSettings() {
        dismissDropdown()
        guard let overlay = settingsOverlay else { return }
        overlay.commitPendingColors()
        settingsCategory = overlay.selectedCategory
        overlay.removeFromParent()
        if languageServersNeedRestart {
            languageServersNeedRestart = false
            reattachLanguageServers(restart: true)
        }
        settingsOverlay = nil
        root.setNeedsLayout()
        if let id = displayedID { documents[id].map { input.becomeFirstResponder($0.editor) } }
    }

    // MARK: - AI Assistant & Inline Edit

    private func configureAI(context: AlloyAppContext) {
        let wake: @Sendable () -> Void = { [weak context] in context?.wakeFromBackground() }
        let pane = rightPanel.aiPane
        pane.wake = wake
        pane.contextProvider = { [weak self] in self?.currentAIEditorContext() }
        pane.fileSearchProvider = { [weak self] query in
            guard let self else { return [] }
            if let index = self.fileIndex {
                return index.search(query, limit: 10).map {
                    AIFileCandidate(name: String($0.entry.name), relativePath: $0.entry.relativePath, url: $0.entry.url)
                }
            }
            return self.documents.values.compactMap { doc -> AIFileCandidate? in
                let url = doc.saved.url
                let rel = self.folder.flatMap { WorkspacePaths.relative(url, to: $0) } ?? url.lastPathComponent
                if !query.isEmpty && !rel.localizedCaseInsensitiveContains(query) { return nil }
                return AIFileCandidate(name: url.lastPathComponent, relativePath: rel, url: url)
            }.prefix(10).map { $0 }
        }
        pane.fileContentProvider = { [weak self] url in
            if let self, let doc = self.documents.values.first(where: { $0.saved.url.standardizedFileURL == url.standardizedFileURL }) {
                return doc.editor.text
            }
            return try? String(contentsOf: url, encoding: .utf8)
        }
        pane.onFocusComposer = { [weak self] in
            guard let self else { return }
            self.input.becomeFirstResponder(self.rightPanel.aiPane.promptField)
        }
        pane.onSelectProfile = { [weak self] profileID in
            guard let self else { return }
            var updated = self.settings
            updated.ai.activeChatProfileID = profileID
            updated.ai.activeCompletionProfileID = profileID
            self.updateSettings(updated)
        }
        pane.onToggleFileContext = { [weak self] include in
            guard let self else { return }
            var updated = self.settings
            updated.ai.includeActiveFileContext = include
            self.updateSettings(updated)
        }
        pane.onOpenSettings = { [weak self] in self?.presentAISettings() }
        pane.onToggleThinking = { [weak self] thinking in
            guard let self else { return }
            var updated = self.settings
            updated.ai.chatThinking = thinking
            self.updateSettings(updated)
        }
        pane.onAgentSettingsChange = { [weak self] agentMode, permissions in
            guard let self else { return }
            var updated = self.settings
            updated.ai.agentMode = agentMode
            updated.ai.agentPlanOnly = permissions.mode == .plan
            updated.ai.agentAllowProcesses = permissions.allowProcesses
            updated.ai.agentAllowNetwork = permissions.allowNetwork
            self.updateSettings(updated)
        }
        pane.onShowMenu = { [weak self] anchor, top, width, items in
            self?.presentDropdown(anchor: anchor, width: width, items: items, anchorTop: top)
        }
        pane.onOpenInlineEdit = { [weak self] in self?.presentAIInlineEdit() }
        pane.onCopyCode = { [weak self] code in
            self?.input.platform.clipboardString = code
            self?.notifications.post(kind: .info, title: L("AI Assistant"), message: L("Copied to clipboard"))
        }
        pane.onInsertCode = { [weak self] code in
            self?.insertCodeFromAI(code, replaceSelection: false)
        }
        pane.onReplaceSelection = { [weak self] code in
            self?.insertCodeFromAI(code, replaceSelection: true)
        }
        pane.workspaceRootProvider = { [weak self] in self?.folder }
        pane.imageStore = context.renderer.imageStore
        pane.makeCodeService = { [agentQuestions] in AgentCodeBridge(agentQuestions) }
        pane.testHistory = { [weak self] in self?.testHistory(of: $0) }
        pane.onAgentTests = { [io] in io.showAgentTests($3, of: $2, on: $1, in: $0, history: $4) }
        pane.onEditServers = { [weak self] in self?.editUserFile(MCPServerConfig.file, example: MCPServerConfig.example) }
        pane.onMakeCopy = { [weak self] chat in
            guard let self, let root = chat.root, !chat.isCopyBusy, chat.summary.copy == nil else { return }
            chat.isCopyBusy = true
            pane.copyChanged(chat, status: L("Making a copy of the project…"))
            io.makeCopy(of: root, for: chat.id, in: GitCopy.folder(of: chat.id, in: copiesFolder), branch: chat.assignment?.branch, task: chat.assignment?.task.id)
        }
        pane.onReviewCopy = { [weak self] chat, point in
            if let copy = chat.summary.copy { self?.io.readChanges(of: copy, in: chat.id, at: point) }
        }
        pane.onRequestCopy = { [weak self] chat in
            guard let self, let copy = chat.summary.copy, !chat.isStreaming, !chat.isCopyBusy, pullRequestOverlay == nil else { return }
            io.readProposal(of: copy, in: chat.id)
        }
        pane.onBrowse = { [weak self] in self?.input.platform.openURL($0) }
        pane.onTakeCopy = { [weak self] chat in
            guard let self, let copy = chat.summary.copy, !chat.isStreaming, !chat.isCopyBusy, let root = chat.root else { return }
            if ChatLibrary.key(root) == ChatLibrary.key(folder), !saveBeforeGit(documents.values.filter(\.isDirty).compactMap { WorkspacePaths.relative($0.saved.url, to: root) }, root: root) { return }
            chat.isCopyBusy = true
            io.takeCopy(copy, of: chat.id)
        }
        pane.onOpenCopy = { [weak self] chat in
            if let copy = chat.summary.copy { self?.open(copy.url) }
        }
        pane.library.onDropCopy = { [weak self] in self?.io.dropCopy($0, after: $1) }
        pane.onRenameChat = { [weak self] chat in self?.promptChatName(chat) }
        pane.onShowChat = { [weak self] in
            guard let self else { return }
            self.markSessionDirty()
            if self.isChatMode { self.chatMode.sidebar.changed() }
        }
        pane.onChatNeedsAttention = { [weak self] chat, asks in self?.announce(chat, asks: asks) }
        if !Preferences.isReadOnly {
            pane.library.store = ChatStore()
            pane.library.load(wake: wake)
            readServers()
        }
        pane.onAgentFilesChanged = { [weak self] changes, root, recordHistory in
            self?.agentChangedFiles(changes, in: root, recordHistory: recordHistory)
        }
        pane.onAgentWillUndo = { [weak self] changes, root in
            guard let self else { return }
            for change in changes {
                let url = root.appendingPathComponent(change.path)
                if FileManager.default.fileExists(atPath: url.path) { self.recordLocalHistoryFile(url: url, label: L("Before undoing AI agent changes")) }
            }
        }
        pane.onOpenAgentFile = { [weak self] url in
            guard let self else { return }
            let ext = url.pathExtension.lowercased()
            if ["png", "jpg", "jpeg", "webp", "gif", "bmp"].contains(ext) {
                self.input.platform.openURL(url)
            } else {
                // The agent shows a file: it waits in the editor, the chat stays where it is.
                self.open(url, leavingChats: false)
            }
        }
        pane.library.onChange = { [weak self] in
            guard let self, self.isChatMode else { return }
            self.chatMode.sidebar.changed()
        }
        pane.onToggleMode = { [weak self] in self.map { $0.setChatMode(!$0.isChatMode) } }
        pane.syncSettings(settings.ai)

        aiCompletion.wake = wake
    }

    /// QA hook (CHILLIT_QA_DIR only): shows the AI panel in agent mode with programs allowed and sends `prompt`.
    func qaRunAgent(_ prompt: String) {
        if !(rightVisible && rightPanel.tool == .ai) { showRightTool(.ai) }
        let pane = rightPanel.aiPane
        pane.setAgentMode(true)
        pane.qaAllowPrograms()
        pane.sendPrompt(prompt)
        root.requestAnimationTick()
    }

    /// After the agent wrote files: their earlier versions go to Local History, open editors reload what changed on
    /// disk (unsaved edits are asked about), and the tree shows new and removed files.
    private func agentChangedFiles(_ changes: [AgentFileChange], in root: URL, recordHistory: Bool) {
        var folders = Set<URL>()
        for change in changes {
            let url = root.appendingPathComponent(change.path)
            if recordHistory, let before = change.before, let text = String(data: before, encoding: .utf8) {
                recordLocalHistory(url: url, text: text, label: L("Before AI agent"))
            }
            folders.insert(url.deletingLastPathComponent().standardizedFileURL)
            if let moved = change.movedFrom { folders.insert(root.appendingPathComponent(moved).deletingLastPathComponent().standardizedFileURL) }
        }
        checkOpenDocuments()
        // A chat may work in a project that is not open here.
        guard ChatLibrary.key(root) == ChatLibrary.key(folder) else { return }
        for directory in folders { reloadListing(directory) }
        refreshGit()
    }

    /// A chat in the background finished or cannot go on without an answer.
    private func announce(_ chat: ChatSession, asks: Bool) {
        let failed = !asks && chat.entries.last?.error != nil
        notifications.post(kind: asks ? .warning : failed ? .error : .info, title: String(chat.summary.title.prefix(60)),
                           message: asks ? L("The agent is waiting for your answer.")
                               : failed ? chat.entries.last?.error ?? "" : L("The answer is ready."),
                           actions: [.init(title: L("Open Chat")) { [weak self] in
                               guard let self else { return }
                               if self.isChatMode { return self.openChat(chat.id) }
                               self.rightPanel.aiPane.openChat(chat.id)
                               self.revealAI()
                           }])
    }

    /// Copies of projects for agents, next to the chats.
    private var copiesFolder: URL {
        rightPanel.aiPane.library.store?.root.deletingLastPathComponent()
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("chillit-copies", isDirectory: true)
    }

    private func promptChatName(_ chat: ChatSummary) {
        promptText(title: L("Rename Chat"), initial: chat.title, hint: L("Enter to rename")) { [weak self] name in
            self?.rightPanel.aiPane.renameChat(chat.id, to: name)
        }
    }

    private func currentAIEditorContext() -> AIEditorContext? {
        guard let id = displayedID, let doc = documents[id] else { return nil }
        let editor = doc.editor
        let url = doc.saved.url
        let rel = folder.flatMap { WorkspacePaths.relative(url, to: $0) } ?? url.lastPathComponent
        let lang = SourceLanguage(fileName: url.lastPathComponent).rawValue
        let sel = editor.selectedText
        let selRange = editor.selectionRange
        return AIEditorContext(
            fileName: url.lastPathComponent,
            relativePath: rel,
            language: lang,
            fullText: editor.text,
            cursorLine: editor.cursorLine,
            cursorColumn: editor.cursorColumn,
            selectedText: sel.isEmpty ? nil : sel,
            selectionStartLine: selRange?.start.line,
            selectionEndLine: selRange?.end.line
        )
    }

    /// Insert puts the code at the caret right away; Apply replaces the selection (or inserts at
    /// the caret) after showing the diff. Both line the code up with the target's indentation.
    private func insertCodeFromAI(_ code: String, replaceSelection: Bool) {
        guard let id = displayedID, let doc = documents[id] else {
            notifications.post(kind: .warning, title: L("AI Assistant"), message: L("Open a file in the editor first"))
            return
        }
        let editor = doc.editor
        guard editor.isEditable, !editor.lines.isEmpty else { return }
        let caret = CodePosition(line: editor.cursorLine, column: editor.cursorColumn)
        var start = caret, end = caret
        if replaceSelection, let selection = editor.selectionRange {
            start = selection.start
            end = selection.end
        }
        let firstLine = editor.lines[start.line]
        let midLine = !firstLine.prefix(start.column).allSatisfy { $0 == " " || $0 == "\t" }
        var text = AIContextBuilder.reindent(code.trimmingCharacters(in: .newlines),
                                             baseIndent: AIContextBuilder.indentation(of: firstLine),
                                             startsMidLine: midLine)
        // From the line's indentation on, the code brings its own indent.
        if !midLine { start.column = 0 }
        let lastLine = editor.lines[end.line]
        let restOfLine = String(lastLine.dropFirst(end.column))
        // Keep the line break after the code: before the rest of the caret's line, or the one a
        // whole-line selection (ending at the start of the next line) replaces.
        if (!restOfLine.trimmingCharacters(in: .whitespaces).isEmpty && start == end)
            || (end.column == 0 && end.line > start.line) {
            text += "\n"
        }

        guard replaceSelection else {
            let lower = editor.characterIndex(for: start), upper = editor.characterIndex(for: end)
            editor.replaceCharacters(in: lower..<upper, with: text, recordUndo: true)
            input.becomeFirstResponder(editor)
            return
        }
        let range = LSPRange(
            startLine: start.line, startCharacter: LSPText.utf16Offset(ofColumn: start.column, in: firstLine),
            endLine: end.line, endCharacter: LSPText.utf16Offset(ofColumn: end.column, in: lastLine))
        presentEditPreview(LSPWorkspaceEdit(changes: [doc.saved.url: [LSPTextEdit(range: range, newText: text)]]),
                           title: L("Apply AI Code"))
    }

    private func presentAISettings() {
        presentSettings()
        if let overlay = settingsOverlay, let aiIdx = overlay.aiCategoryIndex {
            overlay.select(aiIdx)
        }
    }

    private func presentAIInlineEdit() {
        guard settings.ai.enabled else {
            notifications.post(kind: .warning, title: L("AI Assistant"), message: L("AI Assistant is disabled in Settings"))
            return
        }
        guard aiInlineEditOverlay == nil else { return }
        guard let id = displayedID, let doc = documents[id], doc.editor.isEditable else {
            notifications.post(kind: .info, title: L("AI Inline Edit"), message: L("Open an editable file to use \(KeyHint.primary("i"))"))
            return
        }
        dismissDropdown()
        dismissSearchEverywhere()
        aiCompletion.dismiss()

        let editor = doc.editor
        let url = doc.saved.url
        let lang = SourceLanguage(fileName: url.lastPathComponent).rawValue

        let targetRange: Range<Int>
        let lineDesc: String
        let selectedCode: String
        if let sel = editor.selectedRange, let posRange = editor.selectionRange {
            targetRange = sel
            selectedCode = editor.selectedText
            lineDesc = posRange.start.line == posRange.end.line
                ? L("line \(posRange.start.line + 1)")
                : L("lines \(posRange.start.line + 1)-\(posRange.end.line + 1)")
        } else {
            let lineRange = editor.lineRange(containing: editor.caretIndex)
            targetRange = lineRange
            selectedCode = editor.lines.indices.contains(editor.cursorLine) ? editor.lines[editor.cursorLine] : ""
            lineDesc = L("line \(editor.cursorLine + 1)")
        }

        let fullText = editor.text
        let startIdx = fullText.index(fullText.startIndex, offsetBy: min(targetRange.lowerBound, fullText.count))
        let endIdx = fullText.index(fullText.startIndex, offsetBy: min(targetRange.upperBound, fullText.count))
        let before = String(fullText[..<startIdx])
        let after = String(fullText[endIdx...])

        let overlay = AIInlineEditOverlay(
            renderer: renderer,
            profile: settings.ai.activeChatProfile,
            fileName: url.lastPathComponent,
            language: lang,
            lineRangeDescription: lineDesc,
            selectedCode: selectedCode,
            surroundingBefore: before,
            surroundingAfter: after,
            wake: { [weak context] in context?.wakeFromBackground() }
        )
        overlay.onAccept = { [weak self, weak editor] newCode in
            guard let self else { return }
            self.dismissAIInlineEdit()
            if let editor, editor.isEditable {
                let count = editor.text.count
                var lower = min(targetRange.lowerBound, count)
                let upper = min(max(lower, targetRange.upperBound), count)
                // Line the generated code up with the edited lines.
                let start = editor.position(forCharacterIndex: lower)
                let line = editor.lines[start.line]
                let midLine = !line.prefix(start.column).allSatisfy { $0 == " " || $0 == "\t" }
                if !midLine { lower -= start.column }
                var code = AIContextBuilder.reindent(newCode, baseIndent: AIContextBuilder.indentation(of: line),
                                                     startsMidLine: midLine)
                // A whole-line selection includes its line break; keep it so the next line stays separate.
                if selectedCode.hasSuffix("\n") && !code.hasSuffix("\n") { code += "\n" }
                editor.replaceCharacters(in: lower..<upper, with: code, recordUndo: true)
                self.input.becomeFirstResponder(editor)
            }
        }
        overlay.onDismiss = { [weak self] in
            self?.dismissAIInlineEdit()
        }

        aiInlineEditOverlay = overlay
        root.addChild(overlay)
        root.setNeedsLayout()
        input.becomeFirstResponder(overlay.field)
    }

    private func dismissAIInlineEdit() {
        guard let overlay = aiInlineEditOverlay else { return }
        overlay.removeFromParent()
        aiInlineEditOverlay = nil
        root.setNeedsLayout()
        if let id = displayedID { documents[id].map { input.becomeFirstResponder($0.editor) } }
    }

    // MARK: - Local History

    /// Tests, captures and benchmarks work next to the user's own history and must not add to it or clean it up.
    private var keepsLocalHistory: Bool { settings.localHistoryEnabled && !Preferences.isReadOnly }

    func recordLocalHistory(url: URL, text: String, label: String, wasDeleted: Bool = false) {
        guard keepsLocalHistory else { return }
        let store = localHistory
        let policy = LocalHistoryPolicy(
            maxAgeDays: settings.localHistoryRetentionDays,
            maxFileBytes: max(1, settings.localHistoryMaxFileMB) * 1024 * 1024
        )
        let data = Data(text.utf8)
        localHistoryQueue.async {
            store.policy = policy
            store.record(url: url, content: data, label: label, wasDeleted: wasDeleted)
        }
    }

    func recordLocalHistoryFile(url: URL, label: String, wasDeleted: Bool = false) {
        guard keepsLocalHistory else { return }
        let policy = LocalHistoryPolicy(
            maxAgeDays: settings.localHistoryRetentionDays,
            maxFileBytes: max(1, settings.localHistoryMaxFileMB) * 1024 * 1024
        )
        // Read bytes synchronously BEFORE the caller mutates, renames, or trashes the file.
        guard let data = LocalHistoryStore.readSnapshotData(at: url, maxFileBytes: policy.maxFileBytes) else {
            return
        }
        let store = localHistory
        localHistoryQueue.async {
            store.policy = policy
            store.record(url: url, content: data, label: label, wasDeleted: wasDeleted)
        }
    }

    func pruneLocalHistory() {
        guard keepsLocalHistory else { return }
        let store = localHistory
        let policy = LocalHistoryPolicy(
            maxAgeDays: settings.localHistoryRetentionDays,
            maxFileBytes: max(1, settings.localHistoryMaxFileMB) * 1024 * 1024
        )
        localHistoryQueue.async {
            store.policy = policy
            store.prune()
        }
    }

    private func presentLocalHistory(for url: URL, isFolder: Bool) {
        dismissDropdown()
        dismissSearchEverywhere()
        dismissLocalHistory()
        localHistory.policy = LocalHistoryPolicy(
            maxAgeDays: settings.localHistoryRetentionDays,
            maxFileBytes: max(1, settings.localHistoryMaxFileMB) * 1024 * 1024
        )
        let entries = isFolder ? localHistory.entries(inFolder: url) : localHistory.entries(for: url)
        let overlay = LocalHistoryOverlay(
            renderer: renderer,
            store: localHistory,
            title: url.lastPathComponent,
            isFolder: isFolder,
            entries: entries,
            currentTextProvider: { [weak self] entry in
                let targetURL = URL(fileURLWithPath: entry.path)
                if let open = self?.documents.values.first(where: {
                    LocalHistoryStore.canonicalPath($0.saved.url).lowercased() == entry.path.lowercased()
                }) {
                    return open.text
                }
                guard let data = try? FileIOGate.read(targetURL) else { return nil }
                return String(data: data, encoding: .utf8)
            }
        )
        overlay.onClose = { [weak self] in self?.dismissLocalHistory() }
        overlay.onRevert = { [weak self] entry, restoredText in
            self?.restoreFromLocalHistory(entry: entry, text: restoredText)
        }
        localHistoryOverlay = overlay
        root.addChild(overlay)
        root.setNeedsLayout()
        input.resignFirstResponder()
    }

    private func dismissLocalHistory() {
        guard let overlay = localHistoryOverlay else { return }
        overlay.removeFromParent()
        localHistoryOverlay = nil
        root.setNeedsLayout()
        if let id = displayedID { documents[id].map { input.becomeFirstResponder($0.editor) } }
    }

    private func restoreFromLocalHistory(entry: LocalHistoryEntry, text: String) {
        let targetURL = URL(fileURLWithPath: entry.path)
        let existed = FileManager.default.fileExists(atPath: targetURL.path)
        if let open = documents.values.first(where: {
            LocalHistoryStore.canonicalPath($0.saved.url).lowercased() == entry.path.lowercased()
        }) {
            recordLocalHistory(url: open.saved.url, text: open.text, label: L("Before revert"))
            open.editor.replaceText(text)
            dismissLocalHistory()
            status.setMessage(L("Reverted \(entry.fileName) in editor"))
            return
        }
        do {
            if existed { recordLocalHistoryFile(url: targetURL, label: L("Before revert")) }
            try FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileIOGate.write(Data(text.utf8), to: targetURL, options: .atomic)
            dismissLocalHistory()
            if let folder { reindex(folder) }
            reloadListing(targetURL.deletingLastPathComponent())
            open(targetURL)
            status.setMessage(existed ? L("Reverted \(entry.fileName)") : L("Restored \(entry.fileName)"))
        } catch {
            reportFileError(L("Could not restore \(entry.fileName)"), error)
        }
    }

    private func presentGitHunkPopup(_ hunk: GitHunkChange, at point: CGPoint) {
        dismissGitHunkPopup()
        let popup = GitHunkPopup(renderer: renderer, hunk: hunk, anchor: point)
        popup.onRollback = { [weak self] in
            self?.gitEditor.rollback(hunk)
            self?.dismissGitHunkPopup()
        }
        popup.onStage = { [weak self] in
            self?.gitEditor.stage(hunk)
        }
        popup.onPrev = { [weak self] in
            self?.dismissGitHunkPopup()
            self?.gitEditor.navigateChange(forward: false)
        }
        popup.onNext = { [weak self] in
            self?.dismissGitHunkPopup()
            self?.gitEditor.navigateChange(forward: true)
        }
        popup.onDismiss = { [weak self] in self?.dismissGitHunkPopup() }
        gitHunkPopup = popup
        root.addChild(popup)
        root.setNeedsLayout()
    }

    private func dismissGitHunkPopup() {
        guard let popup = gitHunkPopup else { return }
        popup.removeFromParent()
        gitHunkPopup = nil
        root.setNeedsLayout()
    }

    // MARK: - Chrome

    private func toggleBottomPanel() {
        setBottomPanel(visible: !bottomVisible)
    }

    /// Starts the shell when the terminal is what the bottom panel shows, e.g. restored at launch:
    /// only clicking its button used to start it.
    private func startTerminalIfShown() {
        guard bottomVisible, bottomHost.tool == .terminal, folder != nil else { return }
        terminalPane.terminal.startIfNeeded(in: folder)
    }

    private func setBottomPanel(visible: Bool) {
        guard bottomVisible != visible else { return }
        bottomVisible = visible
        if visible {
            verticalSplit.minSecond = 120
            verticalSplit.dividerThickness = 6
            verticalSplit.fraction = bottomFraction
            if bottomHost.tool == .git { gitLogPane.reload() }
            if bottomHost.tool == .packages { packagesPane.opened() }
            startTerminalIfShown()
        } else {
            bottomFraction = verticalSplit.fraction
            verticalSplit.minSecond = 0
            verticalSplit.dividerThickness = 0
            verticalSplit.fraction = 1.0
            restoreFocusFromBottomViewer()
        }
        updateBottomStripe()
        markSessionDirty()
    }

    private func updateBottomStripe() {
        todoStripeButton.isActive = bottomVisible && bottomHost.tool == .todo
        problemsStripeButton.isActive = bottomVisible && bottomHost.tool == .problems
        terminalStripeButton.isActive = bottomVisible && bottomHost.tool == .terminal
        runStripeButton.isActive = bottomVisible && bottomHost.tool == .run
        debugStripeButton.isActive = bottomVisible && bottomHost.tool == .debug
        gitLogStripeButton.isActive = bottomVisible && bottomHost.tool == .git
        testsStripeButton.isActive = bottomVisible && bottomHost.tool == .tests
        packagesStripeButton.isActive = bottomVisible && bottomHost.tool == .packages
        logcatStripeButton.isActive = bottomVisible && bottomHost.tool == .logcat
        showLogcat()
    }

    private func setRightPanel(visible: Bool) {
        guard rightVisible != visible else { return }
        rightVisible = visible
        if visible {
            rightSplit.minSecond = 220
            rightSplit.dividerThickness = 6
            rightSplit.fraction = rightFraction
        } else {
            rightFraction = rightSplit.fraction
            rightSplit.minSecond = 0
            rightSplit.dividerThickness = 0
            rightSplit.fraction = 1.0
        }
        updateRightStripe()
        updateMonitoring()
    }

    private func updateRightStripe() {
        let rightVisible = rightVisible && !isChatMode
        aiStripeButton.isActive = rightVisible && rightPanel.tool == .ai
        databaseStripeButton.isActive = rightVisible && rightPanel.tool == .database
        notificationsStripeButton.isActive = rightVisible && rightPanel.tool == .notifications
        structureStripeButton.isActive = rightVisible && rightPanel.tool == .structure
        monitoringStripeButton.isActive = rightVisible && rightPanel.tool == .monitoring
        androidStripeButton.isActive = rightVisible && rightPanel.tool == .android
        showAndroidPane()
    }

    /// Shows a right tool window; clicking the active one hides the panel.
    func showRightTool(_ tool: RightToolPanel.Tool) {
        if isChatMode {
            setChatMode(false)
            if rightVisible && rightPanel.tool == tool { return }
        }
        if rightVisible && rightPanel.tool == tool {
            setRightPanel(visible: false)
            return
        }
        rightPanel.tool = tool
        setRightPanel(visible: true)
        updateRightStripe()
        updateMonitoring()
    }

    // MARK: Stash, cherry-pick, revert and rebase

    private func reportGit(_ action: String, _ error: any Error) {
        status.setMessage("")
        bottomPanel.recordProblem(L("\(action) failed: \(error.localizedDescription)"))
        notifications.post(kind: .error, title: L("\(action) failed"), message: error.localizedDescription, actions: [.init(title: L("Dismiss")) {}])
    }

    private func showStashMenu(_ paths: [String], at point: CGPoint) {
        guard let root = gitSnapshot?.root else { return }
        stashMenu = (paths, point)
        io.gitRead(root) { .gitStashes(try $0.stashes()) }
    }

    /// Edits in tabs are not on disk yet, and these commands rewrite the files.
    private func hasUnsavedEdits() -> Bool {
        guard documents.values.contains(where: \.isDirty) else { return false }
        notifications.post(kind: .warning, title: L("Save the open files first"), message: L("This command rewrites files on disk."),
                           actions: [.init(title: L("Dismiss")) {}])
        return true
    }

    private func presentStashes(_ stashes: [GitStash], paths: [String], at point: CGPoint) {
        guard let root = gitSnapshot?.root else { return }
        var items: [DropdownMenuOverlay.Item] = [
            .action(icon: .plus, title: paths.isEmpty ? L("Stash Changes…") : L("Stash \(paths.count) selected…"), enabled: !paths.isEmpty) { [weak self] in
                guard let self, !self.hasUnsavedEdits() else { return }
                self.promptText(title: L("Stash Changes"), initial: "", hint: L("A name to find them by, or nothing · Enter to stash"), allowsEmpty: true) { [weak self] name in
                    self?.io.git(root, action: L("Changes stashed")) { try $0.stash(message: name, paths: paths) }
                }
            }
        ]
        if !stashes.isEmpty { items.append(.separator) }
        for stash in stashes.prefix(12) {
            items.append(.action(title: String(stash.title.prefix(44)), shortcut: GitBlameLine.relativeDate(from: stash.date)) { [weak self] in
                guard let self else { return }
                @MainActor func apply(_ dropping: Bool) {
                    guard !self.hasUnsavedEdits() else { return }
                    self.io.gitRead(root) { client in .gitStashApplied(Result { try client.apply(stash, dropping: dropping) }) }
                }
                self.presentDropdown(anchor: point, width: 240, items: [
                    .action(icon: .check, title: L("Apply and Remove")) { apply(true) },
                    .action(title: L("Apply, Keep the Stash")) { apply(false) },
                    .separator,
                    .action(icon: .trash, title: L("Delete Stash")) { [weak self] in
                        self?.ask(L("Delete this stash?"), items: [String(stash.title.prefix(60))], confirm: nil, discard: (L("Delete"), {
                            self?.io.git(root, action: L("Stash deleted")) { try $0.drop(stash) }
                        }))
                    }
                ])
            })
        }
        presentDropdown(anchor: point, width: 340, items: items)
    }

    private func showCommitMenu(_ commit: GitCommit, at point: CGPoint) {
        guard let root = gitSnapshot?.root else { return }
        let subject = String(commit.subject.prefix(40)), isIdle = gitSnapshot?.operation == nil
        presentDropdown(anchor: point, width: 300, items: [
            .action(icon: .file, title: L("Copy Hash")) { [weak self] in self?.input.platform.clipboardString = commit.hash },
            .action(icon: .plus, title: L("New Branch from Here…")) { [weak self] in
                self?.promptText(title: L("New Branch"), initial: "", hint: L("Created from \(String(commit.hash.prefix(7))) and checked out · Enter to create")) { [weak self] name in
                    self?.io.git(root, action: L("Created branch \(name)")) { try $0.createBranch(name, from: commit.hash) }
                }
            },
            .separator,
            .action(icon: .arrowDown, title: L("Cherry-Pick"), enabled: isIdle) { [weak self] in
                guard let self, !self.hasUnsavedEdits() else { return }
                self.io.gitRewrite(root, action: L("Cherry-pick “\(subject)”")) { try $0.cherryPick(commit) }
            },
            .action(icon: .refresh, title: L("Revert Commit"), enabled: isIdle) { [weak self] in
                guard let self, !self.hasUnsavedEdits() else { return }
                self.io.gitRewrite(root, action: L("Revert “\(subject)”")) { try $0.revert(commit) }
            },
            .action(icon: .pencil, title: L("Interactive Rebase from Here…"), enabled: isIdle) { [weak self] in
                guard let self, !self.hasUnsavedEdits() else { return }
                self.io.gitRead(root) { client in
                    .gitRebase(first: commit, isPushed: client.isPushed(commit.hash), Result { try client.rebaseSteps(from: commit) })
                }
            }
        ])
    }

    private func presentRebase(_ steps: [GitRebaseStep], from first: GitCommit, isPushed: Bool) {
        guard rebaseOverlay == nil, let snapshot = gitSnapshot else { return }
        let overlay = RebaseOverlay(renderer: renderer, steps: steps, branch: snapshot.branch, isPushed: isPushed, start: { [weak self] steps in
            self?.dismissRebase()
            self?.io.gitRewrite(snapshot.root, action: L("Rebase of \(snapshot.branch)")) { try $0.rebase(steps, from: first) }
        }, onCancel: { [weak self] in self?.dismissRebase() })
        overlay.onShowMenu = { [weak self] in self?.presentDropdown(anchor: $0, width: 240, items: $1) }
        overlay.onRename = { [weak self] subject, done in
            self?.promptText(title: L("Rename Commit"), initial: subject, hint: L("Enter to rename"), onSubmit: done)
        }
        rebaseOverlay = overlay
        input.resignFirstResponder()
        root.addChild(overlay)
        root.setNeedsLayout()
    }

    private func dismissRebase() {
        rebaseOverlay?.removeFromParent()
        rebaseOverlay = nil
        root.setNeedsLayout()
    }

    // MARK: Chat mode

    /// The chat in the middle and the chats by project in place of the editor and its panels. The editor keeps
    /// everything as it is and comes back with the first file that is opened.
    func setChatMode(_ on: Bool) {
        guard on != isChatMode else { return }
        isChatMode = on
        let pane = rightPanel.aiPane
        if on {
            dismissCompletion()
            quickDocumentation.dismiss()
            chatMode.attach(pane)
            verticalSplit.setFirst(chatMode)
            chatMode.sidebar.changed()
        } else {
            rightPanel.takeBack(pane)
            verticalSplit.setFirst(rightSplit)
        }
        pane.isWide = on
        if !on { pane.hiddenChanges = nil }
        updateLeftStripe()
        updateRightStripe()
        updateMonitoring()
        updateChatStatus()
        markSessionDirty()
        if on {
            input.becomeFirstResponder(pane.promptField)
        } else if let id = displayedID, let document = documents[id] {
            showStatus(for: document.saved)
            updatePosition(line: document.editor.cursorLine, column: document.editor.cursorColumn)
            input.becomeFirstResponder(document.editor)
        } else {
            input.resignFirstResponder()
        }
        root.requestAnimationTick()
    }

    private func makeChatMode() -> ChatModeView {
        let pane = rightPanel.aiPane
        let view = ChatModeView(renderer: renderer, library: pane.library)
        view.sidebar.wake = pane.wake
        view.sidebar.openPath = { [weak self] in self?.folder.map(WorkspacePaths.display) }
        view.sidebar.shownChat = { [weak self] in self?.rightPanel.aiPane.chat.id }
        view.sidebar.onOpen = { [weak self] in self?.openChat($0) }
        view.sidebar.onNewChat = { [weak self] in self?.newChat(in: $0) }
        view.sidebar.onChooseProject = { [weak self] in self?.showNewChatMenu(anchor: $0, anchorTop: $1) }
        view.sidebar.onChatMenu = { [weak self] in self?.showChatMenu($0, at: $1) }
        view.sidebar.onLeave = { [weak self] in self?.setChatMode(false) }
        view.sidebar.onEscape = { [weak self] in
            guard let self else { return }
            self.input.becomeFirstResponder(self.rightPanel.aiPane.promptField)
        }
        view.changes.onOpenFile = { [weak self] path, line in
            guard let self, let root = self.rightPanel.aiPane.chat.workRoot else { return }
            self.followProject(of: self.rightPanel.aiPane.chat)
            let url = root.appendingPathComponent(path)
            if let line { self.reveal(url, line: max(0, line - 1), column: 0, length: 0) } else { self.open(url) }
        }
        view.changes.onUndo = { [weak self] in self?.rightPanel.aiPane.undo($0) }
        view.changes.onFileMenu = { [weak self] file, point in
            guard let self else { return }
            var items: [DropdownMenuOverlay.Item] = []
            if file.kind != .deleted {
                items.append(.action(icon: .file, title: L("Open File")) { [weak view] in view?.changes.onOpenFile(file.path, nil) })
            }
            items += [
                .action(icon: .refresh, title: L("Undo the changes in this file"), enabled: !self.rightPanel.aiPane.isStreaming) { [weak self] in
                    self?.rightPanel.aiPane.undo(file)
                },
                .action(title: L("Copy Path")) { [weak self] in self?.input.platform.clipboardString = file.path }
            ]
            self.presentDropdown(anchor: point, width: 260, items: items)
        }
        pane.onToggleMode = { [weak self] in self.map { $0.setChatMode(!$0.isChatMode) } }
        pane.onShowChanges = { [weak view] in view?.showChanges(true) }
        return view
    }

    private func updateChatMode() {
        let pane = rightPanel.aiPane
        chatMode.update(pane.chat)
        pane.hiddenChanges = chatMode.hidesChanges && !chatMode.changes.files.isEmpty ? chatMode.changes.files.count : nil
        keepFocusInChats()
    }

    /// Keys must not go to an editor nobody sees: opening a project or closing a menu gives it the focus.
    private func keepFocusInChats() {
        guard isChatMode, let focused = input.focusedWidget else { return }
        var next: Widget? = focused
        while let widget = next {
            if widget === root { return }
            next = widget.parent
        }
        input.becomeFirstResponder(rightPanel.aiPane.promptField)
    }

    /// Shows a chat and opens the project it is about.
    private func openChat(_ id: UUID) {
        let pane = rightPanel.aiPane
        guard pane.openChat(id) else { return }
        followProject(of: pane.chat)
        if !(input.focusedWidget === chatMode.sidebar.field) { input.becomeFirstResponder(pane.promptField) }
    }

    private func newChat(in path: String?) {
        let pane = rightPanel.aiPane
        pane.newChat(in: path.map { URL(fileURLWithPath: $0, isDirectory: true) }, withoutProject: path == nil)
        followProject(of: pane.chat)
        input.becomeFirstResponder(pane.promptField)
    }

    /// The branch, the tree and the files offered with @ are those of the chat's project.
    private func followProject(of chat: ChatSession) {
        guard let project = chat.root, followedProject != nil || ChatLibrary.key(project) != ChatLibrary.key(folder),
              FileManager.default.fileExists(atPath: project.path) else { return }
        followedProject = ChatLibrary.key(project)
        io.list(URL(fileURLWithPath: WorkspacePaths.display(project)), asRoot: true)
        root.requestAnimationTick()
    }

    private func showNewChatMenu(anchor: CGPoint, anchorTop: CGFloat) {
        var items: [DropdownMenuOverlay.Item] = recentWorkspaces.prefix(12).map { path in
            let name = ChatListRow.name(of: path)
            return .action(badgeProject: name, title: name) { [weak self] in
                self?.newChat(in: (path as NSString).expandingTildeInPath)
            }
        }
        if !items.isEmpty { items.append(.separator) }
        items += [
            .action(icon: .folder, title: L("Choose Folder…")) { [weak self] in
                guard let self, let path = self.context.pickFolder() else { return }
                self.newChat(in: path)
            },
            .action(icon: .minus, title: L("Without a project")) { [weak self] in self?.newChat(in: nil) }
        ]
        presentDropdown(anchor: anchor, width: 264, items: items, anchorTop: anchorTop)
    }

    private func showChatMenu(_ id: UUID, at point: CGPoint) {
        let pane = rightPanel.aiPane, library = pane.library
        guard let summary = library.summaries.first(where: { $0.id == id }) else { return }
        var items: [DropdownMenuOverlay.Item] = []
        if let session = library.opened(id), session.isStreaming {
            items = [.action(icon: .stop, title: L("Stop")) { [weak pane] in
                if session === pane?.chat { pane?.stopStreaming() } else { session.stop() }
                library.onChange()
            }, .separator]
        }
        items += [
            .action(title: summary.isPinned ? L("Unpin") : L("Pin")) { library.setPinned(!summary.isPinned, id) },
            .action(icon: .pencil, title: L("Rename chat…")) { [weak self] in self?.promptChatName(summary) },
            .action(icon: .trash, title: L("Delete chat")) { [weak self] in self?.confirmDeletingChat(summary) }
        ]
        presentDropdown(anchor: point, width: 220, items: items)
    }

    private func confirmDeletingChat(_ chat: ChatSummary) {
        ask(L("Delete this chat?"),
            items: [String(chat.title.prefix(60)), L("The files it changed stay as they are.")], confirm: nil,
            discard: (L("Delete"), { [weak self] in
                guard let self else { return }
                self.rightPanel.aiPane.deleteChat(chat.id)
                self.followProject(of: self.rightPanel.aiPane.chat)
            }))
    }

    /// Commands that act on the file in the editor, which the chat mode does not show.
    private static let editorCommands: Set<String> = [
        "save", "complete", "definition", "definitionF12", "implementation", "typeDeclaration", "findUsages", "findUsagesF12", "rename",
        "nextProblem", "previousProblem", "reformat", "quickDoc", "quickDocF1", "goToLine", "goToLineG", "parameterInfo", "fileStructure",
        "contextActions", "find", "replace", "findNext", "findPrevious", "nextGitChange", "prevGitChange", "toggleBreakpoint",
        "editBreakpoint", "runToCursor", "rollbackFile", "closeTab", "closeAllTabs", "nextTab", "previousTab", "back", "forward",
        "aiInlineEdit", "aiComplete", "hideAllPanels", "selectInTree", "splitRight", "otherHalf", "toggleBookmark",
        "callHierarchy", "typeHierarchy"
    ]

    /// True when the command has its own meaning in the chat mode, or none.
    private func handleInChatMode(_ id: String) -> Bool {
        guard Self.editorCommands.contains(id) else { return false }
        if terminalHasFocus || input.focusedWidget is TerminalView || input.focusedWidget is TerminalFindField { return false }
        switch id {
        case "find":
            input.becomeFirstResponder(chatMode.sidebar.field)
            chatMode.sidebar.field.selectAll()
        case "nextTab": chatMode.sidebar.step(1)
        case "previousTab": chatMode.sidebar.step(-1)
        case "closeTab": setChatMode(false)
        default: break
        }
        return true
    }

    private func updateChatStatus() {
        guard isChatMode else { return }
        status.setBreadcrumbs([L("Chats")] + (folder.map { [$0.lastPathComponent] } ?? []))
        status.setDocumentMeta(lineEnding: "", encoding: "", indent: "", language: "")
        status.setPosition(line: 0, column: 0)
        status.setMessage("")
    }

    // MARK: Commit message by AI

    private func writeCommitMessage(draft: String, paths: [String]) {
        if let writer = messageWriter {
            writer.task?.cancel()
            finishCommitMessage(writer.draft)
            return
        }
        guard let root = gitSnapshot?.root, !paths.isEmpty else { return }
        guard settings.ai.enabled else {
            notifications.post(kind: .warning, title: L("AI Assistant"), message: L("AI Assistant is disabled in Settings"))
            return
        }
        let profile = settings.ai.activeChatProfile
        let buffer = AIStreamBuffer(), run = buffer.reset()
        let writer = CommitMessageWriter(draft: draft, buffer: buffer)
        let wake: @Sendable () -> Void = { [weak context] in context?.wakeFromBackground() }
        messageWriter = writer
        commitPane.isWriting = true
        writer.task = Task.detached {
            let messages = CommitMessagePrompt.messages(git: GitClient(root: root), paths: paths, draft: draft)
            guard !Task.isCancelled else { return }
            let stream = AIClient.shared.streamChat(profile: profile, messages: messages, thinking: false) { event in
                buffer.append(event, generation: run)
                wake()
            }
            await withTaskCancellationHandler { await stream.value } onCancel: { stream.cancel() }
        }
    }

    private func tickCommitMessage() {
        guard let writer = messageWriter, let part = writer.buffer.drainIfReady(forceIntervalReached: true) else { return }
        writer.text += part.content
        let text = CommitMessagePrompt.clean(writer.text)
        if !text.isEmpty { commitPane.messageField.text = text }
        guard part.finished else { return }
        if part.error != nil || text.isEmpty {
            notifications.post(kind: .warning, title: L("The commit message was not written"), message: part.error ?? L("The AI returned no text."))
            finishCommitMessage(writer.draft)
        } else {
            finishCommitMessage(text)
        }
    }

    private func finishCommitMessage(_ text: String) {
        messageWriter = nil
        commitPane.isWriting = false
        commitPane.messageField.text = text
    }

    /// Shows the AI chat; unlike its button, never hides it.
    private func revealAI() {
        if isChatMode { return }
        if !rightVisible || rightPanel.tool != .ai { showRightTool(.ai) }
    }

    private func updateMonitoring() {
        let target: MonitorTarget?
        if !rightVisible || rightPanel.tool != .monitoring {
            target = nil
        } else if let pid = debugController.processID {
            target = MonitorTarget(app: pid, label: debugPane.title)
        } else if let pid = runPane.terminal.processID {
            target = MonitorTarget(app: pid, label: runPane.title)
        } else {
            target = MonitorTarget(app: nil, label: "")
        }
        guard target != monitorTarget else { return }
        monitorTarget = target
        monitorRequest = UUID()
        let ide = UInt32(bitPattern: ProcessInfo.processInfo.processIdentifier)
        if let target { rightPanel.monitor(ide: ide, app: target.app.map { ($0, target.label) }) }
        io.monitor(ide: target == nil ? nil : ide, app: target?.app, id: monitorRequest)
    }

    /// Shows a bottom tool; clicking the active one hides the panel.
    func showBottomTool(_ tool: BottomHost.Tool) {
        if bottomVisible && bottomHost.tool == tool {
            setBottomPanel(visible: false)
            if let id = displayedID { documents[id].map { input.becomeFirstResponder($0.editor) } }
            return
        }
        if bottomVisible {
            restoreFocusFromBottomViewer()
            if tool == .git { gitLogPane.reload() }
            if tool == .packages { packagesPane.opened() }
        }
        bottomHost.tool = tool
        setBottomPanel(visible: true)
        updateBottomStripe()
        if tool == .todo { findTodos() }
        if tool == .pulls { readPulls() }
        if tool == .terminal {
            terminalPane.terminal.startIfNeeded(in: folder)
            input.becomeFirstResponder(terminalPane.terminal)
        }
    }

    private func restoreFocusFromBottomViewer() {
        guard bottomHost.tool == .git || bottomHost.tool == .tests || bottomHost.tool == .packages else { return }
        input.resignFirstResponder()
        if let id = displayedID, let document = documents[id] { input.becomeFirstResponder(document.editor) }
    }

    private func toggleSidebar() {
        if isChatMode, sidebarVisible { return setChatMode(false) }
        setChatMode(false)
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
        projectStripeButton.isActive = sidebarVisible && sidebarHost.tool == .project
        commitStripeButton.isActive = sidebarVisible && sidebarHost.tool == .commit
        markSessionDirty()
    }

    // MARK: - Git

    private func refreshGit() {
        guard let folder else { return }
        io.gitRefresh(folder)
        root.requestAnimationTick()
    }

    private func applyGit(_ result: Result<GitSnapshot?, any Error>) {
        switch result {
        case .success(let snapshot):
            let wasElsewhere = gitSnapshot?.root != snapshot?.root || gitSnapshot?.branch != snapshot?.branch
            gitSnapshot = snapshot
            if wasElsewhere, bottomVisible, bottomHost.tool == .pulls { readPulls() }
            gitEditor.invalidate()
            var statuses: [String: GitFileStatus.Kind] = [:]
            if let snapshot {
                branchWidget.branch = snapshot.branch
                branchWidget.ahead = snapshot.tracking.ahead
                branchWidget.behind = snapshot.tracking.behind
                let rootPath = WorkspacePaths.display(snapshot.root).lowercased()
                for change in snapshot.changes {
                    let full = rootPath + "/" + change.path.lowercased()
                    statuses[full] = change.kind
                    // Folders holding changes take the modified color, like JetBrains.
                    var parent = (full as NSString).deletingLastPathComponent
                    while parent.count > rootPath.count, statuses[parent] == nil {
                        statuses[parent] = .modified
                        parent = (parent as NSString).deletingLastPathComponent
                    }
                }
            } else {
                branchWidget.branch = ""
                branchWidget.ahead = 0
                branchWidget.behind = 0
            }
            gitStatusByPath = statuses
            let task = snapshot.flatMap { OPTaskBranch.taskID(in: $0.branch) }
            openProject.branchTask = task
            commitPane.taskID = OpenProjectConnection.saved == nil ? nil : task
            commitPane.update(snapshot?.changes, operation: snapshot?.operation)
            updateConflictBar()
            rebuildTree()
        case .failure(let error):
            bottomPanel.recordProblem("Git: \(error.localizedDescription)")
        }
    }

    // MARK: - Conflicts

    /// The conflicted path of the repository that `id` shows, if it is one.
    private func conflictedPath(_ id: String?) -> String? {
        guard let id, let snapshot = gitSnapshot, let url = documents[id]?.saved.url else { return nil }
        let shown = WorkspacePaths.display(url).lowercased()
        return snapshot.changes.first {
            $0.kind == .conflicted && WorkspacePaths.display(snapshot.root.appendingPathComponent($0.path)).lowercased() == shown
        }?.path
    }

    private func updateConflictBar() {
        let path = conflictedPath(displayedID)
        conflictBar.attach(path == nil ? nil : displayedID.flatMap { documents[$0]?.editor },
                           swapsSides: gitSnapshot?.operation?.swapsSides ?? false)
        editorPane.setNeedsLayout()
        if let path, path == pendingConflict {
            pendingConflict = nil
            conflictBar.showFirst()
        }
    }

    private func openConflict(_ path: String) {
        guard let root = gitSnapshot?.root else { return }
        let url = root.appendingPathComponent(path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            status.setMessage(L("One side deleted this file: right-click it to choose a version"))
            return
        }
        pendingConflict = path
        open(url)
        // Nothing is switched when the file is shown already.
        if conflictedPath(displayedID) == path { updateConflictBar() }
    }

    private func announceConflicts(title: String) {
        notifications.post(kind: .warning, title: title,
                           message: L("Resolve the conflicts in the Commit window, then press Continue."),
                           actions: [.init(title: L("Show Conflicts")) { [weak self] in self?.showSidebarTool(.commit) },
                                     .init(title: L("Dismiss")) {}])
    }

    /// Writes open edits of `paths` before Git reads them. False while an older save is still running.
    private func saveBeforeGit(_ paths: [String], root: URL) -> Bool {
        let ids = documents.filter { $0.value.isDirty && WorkspacePaths.relative($0.value.saved.url, to: root).map(paths.contains) == true }.keys
        guard !ids.contains(where: saving.contains) else {
            status.setMessage(L("Still saving, try again"))
            return false
        }
        for id in ids { save(id) }
        return true
    }

    private var conflictedPaths: [String] { gitSnapshot?.changes.filter { $0.kind == .conflicted }.map(\.path) ?? [] }

    private func markShownFileResolved() {
        guard let path = conflictedPath(displayedID) else { return }
        markResolved(path)
    }

    private func markResolved(_ path: String) {
        guard let root = gitSnapshot?.root, saveBeforeGit([path], root: root) else { return }
        io.git(root, action: L("Resolved \((path as NSString).lastPathComponent)")) { try $0.markResolved(path) }
    }

    private func resolveConflict(_ path: String, keeping side: GitConflictSide) {
        guard let root = gitSnapshot?.root, saveBeforeGit([path], root: root) else { return }
        recordLocalHistoryFile(url: root.appendingPathComponent(path), label: L("Before resolving the conflict"))
        io.git(root, action: L("Resolved \((path as NSString).lastPathComponent)")) { try $0.resolveConflict(path, keeping: side) }
    }

    private func continueGitOperation(skipping: Bool) {
        guard let root = gitSnapshot?.root, saveBeforeGit(conflictedPaths, root: root) else { return }
        status.setMessage(L("Git is working…"))
        io.gitContinue(root, skipping: skipping)
        self.root.requestAnimationTick()
    }

    private func confirmSkippingCommit() {
        notifications.post(kind: .warning, title: L("Skip this commit?"),
                           message: L("Its changes will not be in the branch."),
                           actions: [.init(title: L("Skip Commit")) { [weak self] in self?.continueGitOperation(skipping: true) },
                                     .init(title: L("Cancel")) {}])
    }

    private func confirmAbortingGitOperation() {
        guard let snapshot = gitSnapshot, snapshot.operation != nil else { return }
        notifications.post(
            kind: .warning, title: L("Abort and go back?"),
            message: L("The branch and the files return to how they were before. Conflicts resolved so far are lost."),
            actions: [
                .init(title: L("Abort")) { [weak self] in
                    guard let self else { return }
                    for path in self.conflictedPaths {
                        self.recordLocalHistoryFile(url: snapshot.root.appendingPathComponent(path), label: L("Before git abort"))
                    }
                    self.io.git(snapshot.root, action: L("Aborted; the branch is as before")) { try $0.abortOperation() }
                },
                .init(title: L("Cancel")) {}
            ])
    }

    private func gitTitleColor(_ url: URL) -> SIMD4<Float>? {
        guard let kind = gitStatusByPath[WorkspacePaths.display(url).lowercased()] else { return nil }
        return ChillPalette.of(appearance).gitColor(kind)
    }

    func showSidebarTool(_ tool: SidebarHost.Tool) {
        if isChatMode {
            setChatMode(false)
            if sidebarVisible && sidebarHost.tool == tool { return }
        }
        if sidebarVisible && sidebarHost.tool == tool {
            toggleSidebar()
        } else {
            sidebarHost.tool = tool
            if !sidebarVisible { toggleSidebar() }
            if tool == .commit { refreshGit() }
        }
        updateLeftStripe()
    }

    private func updateLeftStripe() {
        projectStripeButton.isActive = !isChatMode && sidebarVisible && sidebarHost.tool == .project
        commitStripeButton.isActive = !isChatMode && sidebarVisible && sidebarHost.tool == .commit
        chatsStripeButton.isActive = isChatMode
    }

    private func toggleBranchMenu() {
        if dropdownOverlay != nil {
            dismissDropdown()
            return
        }
        guard let snapshot = gitSnapshot else { return }
        let pullTitle = snapshot.tracking.behind > 0 ? "Pull (↓\(snapshot.tracking.behind))" : "Pull"
        let pushTitle: String
        if snapshot.tracking.upstream == nil {
            pushTitle = L("Push (set upstream)")
        } else if snapshot.tracking.ahead > 0 {
            pushTitle = "Push (↑\(snapshot.tracking.ahead))"
        } else {
            pushTitle = "Push"
        }
        var items: [DropdownMenuOverlay.Item] = [
            .action(icon: .gitBranch, title: L("Pull Requests")) { [weak self] in
                guard let self, !(bottomVisible && bottomHost.tool == .pulls) else { return }
                showBottomTool(.pulls)
            },
            .action(icon: .refresh, title: "Fetch") { [weak self] in self?.gitFetch(root: snapshot.root) },
            .action(icon: .arrowDown, title: pullTitle) { [weak self] in self?.gitPull(root: snapshot.root, strategy: .fastForwardOnly) },
            .action(icon: .arrowUp, title: pushTitle) { [weak self] in self?.gitPush(root: snapshot.root) },
            .separator,
            .action(icon: .plus, title: L("New Branch…")) { [weak self] in self?.promptNewBranch() },
            .separator
        ]
        for branch in snapshot.branches {
            let isCurrent = branch == snapshot.branch
            items.append(.action(icon: isCurrent ? .check : .gitBranch, title: branch, enabled: !isCurrent) { [weak self] in
                self?.io.git(snapshot.root, action: L("Checked out \(branch)")) { try $0.checkout(branch) }
            })
        }
        let anchor = CGPoint(x: branchWidget.absoluteFrame.minX, y: topBar.absoluteFrame.maxY + 2)
        presentDropdown(anchor: anchor, width: 260, items: items, chevron: branchWidget.chevron)
    }

    private func promptNewBranch() {
        guard let snapshot = gitSnapshot else { return }
        let overlay = TextPromptOverlay(
            renderer: renderer, title: L("New Branch"), placeholder: "feature/name",
            hint: L("Created from \(snapshot.branch) and checked out · Enter to create"),
            onSubmit: { [weak self] name in
                self?.dismissPrompt()
                self?.io.git(snapshot.root, action: L("Created branch \(name)")) { try $0.createBranch(name) }
            },
            onDismiss: { [weak self] in self?.dismissPrompt() })
        promptOverlay = overlay
        root.addChild(overlay)
        root.setNeedsLayout()
        input.becomeFirstResponder(overlay.field)
    }

    /// Shows what starting the task will do, with the branch name to edit.
    private func promptStartWork(_ plan: OPWorkPlan) {
        guard let snapshot = gitSnapshot, promptOverlay == nil else { return }
        let existing = snapshot.branches.first { OPTaskBranch.taskID(in: $0) == plan.task.id }
        var steps = [existing == nil ? L("Creates the branch from \(snapshot.branch)") : L("Switches to the task's existing branch")]
        if let status = plan.status {
            steps.append(L("Moves the task: \(plan.task.links["status"]?.name ?? "—") → \(status.name)"))
        }
        if plan.assignsMe { steps.append(L("Assigns the task to you")) }
        steps.append(L("Attaches the task's text to the AI chat"))
        let overlay = TextPromptOverlay(
            renderer: renderer, title: L("Start work on #\(plan.task.id)"), placeholder: "feature/name",
            hint: steps.map { "•  " + $0 }.joined(separator: "\n") + L("\nEnter to start · Esc to cancel"),
            submitIcon: .play,
            onSubmit: { [weak self] name in
                guard let self else { return }
                self.dismissPrompt()
                let action = L("Started work on #\(plan.task.id) in \(name)")
                self.startingWork = (action, plan)
                self.io.git(snapshot.root, action: action) { git in
                    if try git.localBranches().contains(name) {
                        if try git.currentBranch() != name { try git.checkout(name) }
                    } else {
                        try git.createBranch(name)
                    }
                }
            },
            onDismiss: { [weak self] in self?.dismissPrompt() })
        overlay.field.text = existing ?? plan.branch
        overlay.field.moveCursor(by: Int.max)
        promptOverlay = overlay
        root.addChild(overlay)
        root.setNeedsLayout()
        input.becomeFirstResponder(overlay.field)
    }

    /// Shows what giving the task to the agent will do, with the branch name to edit.
    private func promptAssignment(_ plan: OPWorkPlan) {
        guard let snapshot = gitSnapshot, promptOverlay == nil else { return }
        let id = plan.task.id
        guard settings.ai.enabled else {
            return notifications.post(kind: .warning, title: L("The agent did not start on #\(id)"), message: L("AI is disabled in Settings."), actions: [])
        }
        var name = plan.branch, number = 2
        while snapshot.branches.contains(name) { name = plan.branch + "-\(number)"; number += 1 }
        var steps = [L("Works in a copy of \(snapshot.branch), your files stay as they are")]
        if !snapshot.changes.isEmpty { steps.append(L("Does not see your changes without a commit: \(snapshot.changes.count)")) }
        if let status = plan.status { steps.append(L("Moves the task: \(plan.task.links["status"]?.name ?? "—") → \(status.name)")) }
        if plan.assignsMe { steps.append(L("Assigns the task to you")) }
        steps.append(L("Nothing is pushed until you open the pull request"))
        let overlay = TextPromptOverlay(
            renderer: renderer, title: L("Give #\(id) to the agent"), placeholder: "feature/name",
            hint: steps.map { "•  " + $0 }.joined(separator: "\n") + L("\nEnter to start · Esc to cancel"),
            submitIcon: .play,
            onSubmit: { [weak self] name in
                self?.dismissPrompt()
                self?.letAgentRunPrograms([L("It runs the tests of its changes.")], otherwise: L("Without Programs")) { [weak self] in
                    self?.assign(plan, branch: name)
                }
            },
            onDismiss: { [weak self] in self?.dismissPrompt() })
        overlay.field.text = name
        overlay.field.moveCursor(by: Int.max)
        promptOverlay = overlay
        root.addChild(overlay)
        root.setNeedsLayout()
        input.becomeFirstResponder(overlay.field)
    }

    private func assign(_ plan: OPWorkPlan, branch: String) {
        revealAI()
        guard let chat = rightPanel.aiPane.assign(AIAttachedTask(plan.task), title: TaskAssignment.title(plan.task),
                                                  prompt: TaskAssignment.prompt(for: plan.task), branch: branch) else { return }
        assignedWork[chat.id] = plan
    }

    private func presentPullRequest(_ proposal: GitCopyProposal, of copy: GitCopy, in chat: ChatSession) {
        guard pullRequestOverlay == nil else { return }
        let number = copy.task.map { "#\($0) " } ?? "", name = chat.summary.title
        let title = copy.request == nil ? (name.hasPrefix(number) ? String(name.dropFirst(number.count)) : name)
            : AIPane.conversationTitle(chat.entries.last(where: \.isUser)?.content ?? "")
        let id = chat.id
        let overlay = PullRequestOverlay(
            renderer: renderer, chat: id, copy: copy, proposal: proposal, title: String(title.prefix(72)),
            body: TaskAssignment.requestBody(chat.report, task: copy.task), check: chat.check,
            submit: { [weak self] title, body, isDraft, target in
                guard let self, let chat = rightPanel.aiPane.library.session(id), let copy = chat.summary.copy else { return }
                chat.isCopyBusy = true
                io.publish(copy, in: id, title: title, body: body, isDraft: isDraft, into: target)
            }, onCancel: { [weak self] in self?.dismissPullRequest() })
        pullRequestOverlay = overlay
        dismissDropdown()
        root.addChild(overlay)
        root.setNeedsLayout()
        input.becomeFirstResponder(overlay.titleField)
    }

    private func dismissPullRequest() {
        pullRequestOverlay?.removeFromParent()
        pullRequestOverlay = nil
        root.setNeedsLayout()
        input.becomeFirstResponder(rightPanel.aiPane.promptField)
    }

    private func announceRequest(_ address: String, title: String) {
        let link = URL(string: address).flatMap { $0.scheme == "https" ? $0 : nil }
        notifications.post(kind: .info, title: title, message: address, actions: link.map { url in
            [.init(title: L("Open on GitHub")) { [weak self] in self?.input.platform.openURL(url) }]
        } ?? [])
        readPulls()
        refreshGit()
    }

    private func workStarted(_ plan: OPWorkPlan) {
        openProject.applyWork(plan)
        rightPanel.aiPane.attachedTask = AIAttachedTask(plan.task)
    }

    private func dismissPrompt() {
        promptOverlay?.removeFromParent()
        promptOverlay = nil
        root.setNeedsLayout()
        if let id = displayedID { documents[id].map { input.becomeFirstResponder($0.editor) } }
    }

    private func initializeGitRepository() {
        guard let folder else { return }
        status.setMessage(L("Initializing Git repository…"))
        io.git(folder, action: L("Initialized Git repository")) { _ in
            try GitClient.initializeRepository(at: folder, defaultBranch: "master")
        }
    }

    private func gitFetch(root: URL) {
        status.setMessage(L("Fetching…"))
        io.gitRemote(root, action: L("Fetched from remote")) {
            try $0.fetch()
        }
    }

    private func gitPull(root: URL, strategy: GitPullStrategy) {
        let label = switch strategy {
        case .fastForwardOnly: L("Pulling…")
        case .merge: L("Pulling (merge)…")
        case .rebase: L("Pulling (rebase)…")
        }
        status.setMessage(label)
        io.gitPull(root, strategy: strategy)
    }

    private func gitPush(root: URL) {
        status.setMessage(L("Pushing…"))
        io.gitRemote(root, action: L("Pushed to remote")) {
            try $0.push()
        }
    }

    private func commit(message: String, paths: [String], pushAfter: Bool) {
        guard let snapshot = gitSnapshot else { return }
        // Commit what is on disk: save open edits to the selected files first.
        let unsaved = documents.values.filter { document in
            document.isDirty && paths.contains { WorkspacePaths.relative(document.saved.url, to: snapshot.root) == $0 }
        }
        if !unsaved.isEmpty {
            notifications.post(kind: .warning, title: L("Save files before committing"),
                               message: L("\(unsaved.count) selected file\(unsaved.count == 1 ? " has" : "s have") unsaved changes."),
                               actions: [.init(title: L("Dismiss")) {}])
            return
        }
        let message = commitPane.taskID.map { OPTaskBranch.commitMessage(message, task: $0) } ?? message
        let count = paths.count
        if commitPane.isAmending {
            let action = L("Changed the last commit")
            commitAction = action
            io.git(snapshot.root, action: action) { try $0.amend(message: message, paths: paths) }
            return
        }
        if pushAfter {
            status.setMessage(L("Committing and pushing…"))
            let action = L("Committed & pushed \(count) file\(count == 1 ? "" : "s")")
            commitAction = action
            io.gitRemote(snapshot.root, action: action) {
                try $0.commitAndPush(message: message, paths: paths)
            }
        } else {
            let action = L("Committed \(count) file\(count == 1 ? "" : "s")")
            commitAction = action
            io.git(snapshot.root, action: action) {
                try $0.commit(message: message, paths: paths)
            }
        }
    }

    /// Git actions for one changed file in the Commit tool window.
    private func presentCommitFileMenu(_ change: GitFileStatus, at point: CGPoint) {
        dismissDropdown()
        guard let snapshot = gitSnapshot else { return }
        let root = snapshot.root
        let url = root.appendingPathComponent(change.path)
        let name = url.lastPathComponent
        let untracked = change.kind == .untracked
        var items: [DropdownMenuOverlay.Item] = [
            .action(icon: .splitHorizontal, title: L("Show Diff")) { [weak self] in self?.openDiff(change.path) }
        ]
        if change.kind != .deleted {
            items.append(.action(icon: .code, title: L("Open in Editor")) { [weak self] in self?.open(url) })
        }
        if change.kind == .conflicted {
            items = [
                .action(icon: .code, title: L("Resolve in Editor")) { [weak self] in self?.openConflict(change.path) },
                .separator,
                .action(icon: .check, title: L("Take My Version")) { [weak self] in self?.resolveConflict(change.path, keeping: .mine) },
                .action(icon: .check, title: L("Take Their Version")) { [weak self] in self?.resolveConflict(change.path, keeping: .theirs) },
                .action(icon: .check, title: L("Mark as Resolved")) { [weak self] in self?.markResolved(change.path) }
            ]
        } else {
            items += [
                .separator,
                .action(icon: .refresh, title: untracked ? L("Delete…") : L("Rollback…")) { [weak self] in
                    self?.confirmRollback(change, root: root)
                }
            ]
        }
        if change.kind == .conflicted {
            // Staging would mean "resolved" without a look at the markers.
        } else if untracked {
            items.append(.action(icon: .plus, title: L("Add to VCS")) { [weak self] in
                self?.io.git(root, action: L("Added \(name) to Git")) { try $0.stage([change.path]) }
            })
        } else if change.isStaged {
            items.append(.action(icon: .minus, title: L("Unstage")) { [weak self] in
                self?.io.git(root, action: L("Unstaged \(name)")) { try $0.unstage([change.path]) }
            })
        } else {
            items.append(.action(icon: .plus, title: L("Stage")) { [weak self] in
                self?.io.git(root, action: L("Staged \(name)")) { try $0.stage([change.path]) }
            })
        }
        if untracked {
            // Like JetBrains: ignore the file itself, its extension, or its folder.
            var patterns = ["/" + change.path]
            if !url.pathExtension.isEmpty { patterns.append("*." + url.pathExtension) }
            if let slash = change.path.lastIndex(of: "/") { patterns.append("/" + change.path[..<slash] + "/") }
            items.append(.separator)
            for pattern in patterns {
                items.append(.action(icon: .close, title: L("Add \(pattern) to .gitignore")) { [weak self] in
                    self?.io.git(root, action: L("Added \(pattern) to .gitignore")) { try $0.addToGitignore(pattern) }
                })
            }
        } else {
            items += [
                .separator,
                .action(icon: .gitBranch, title: L("Show History")) { [weak self] in
                    guard let self else { return }
                    if !(self.bottomVisible && self.bottomHost.tool == .git) { self.showBottomTool(.git) }
                    self.gitLogPane.showHistory(of: change.path)
                }
            ]
        }
        items += [
            .separator,
            .action(icon: .file, title: L("Copy Path")) { [weak self] in
                self?.input.platform.clipboardString = WorkspacePaths.display(url)
                self?.status.setMessage(L("Copied path"))
            },
            .action(icon: .file, title: L("Copy Relative Path")) { [weak self] in
                self?.input.platform.clipboardString = change.path
                self?.status.setMessage(L("Copied relative path"))
            }
        ]
        if change.kind != .deleted {
            items.append(.action(icon: .folderOpen, title: Self.revealTitle) { [weak self] in self?.revealInFileManager(url) })
        }
        let width = DropdownMenuOverlay.fittingWidth(renderer: renderer, items: items, minimum: 220,
                                                     maximum: max(220, min(480, self.root.bounds.width - 16)))
        presentDropdown(anchor: point, width: width, items: items)
    }

    /// Discards a file's changes: tracked files go back to HEAD, new and untracked files move to
    /// the Recycle Bin (a renamed file also gets its original back).
    /// Ctrl+Alt+Z: asks to discard the shown file's local changes.
    private func rollbackShownFile() {
        guard let snapshot = gitSnapshot, let id = displayedID, let url = documents[id]?.saved.url else { return }
        let shown = WorkspacePaths.display(url).lowercased()
        guard let change = snapshot.changes.first(where: {
            WorkspacePaths.display(snapshot.root.appendingPathComponent($0.path)).lowercased() == shown
        }) else {
            status.setMessage(L("No changes to roll back"))
            return
        }
        confirmRollback(change, root: snapshot.root)
    }

    private func confirmRollback(_ change: GitFileStatus, root: URL) {
        let name = (change.path as NSString).lastPathComponent
        let url = root.appendingPathComponent(change.path)
        let dirty = documents.values.contains { $0.isDirty && WorkspacePaths.display($0.saved.url).lowercased() == WorkspacePaths.display(url).lowercased() }
        let removesFile = [.untracked, .added, .renamed].contains(change.kind)
        let message = (removesFile ? L("\(name) moves to the \(Self.trashName).") : L("Local changes to \(name) are discarded."))
            + (dirty ? L(" Unsaved edits in the editor are lost.") : "")
        notifications.post(
            kind: .warning, title: change.kind == .untracked ? L("Delete \(name)?") : L("Roll back \(name)?"), message: message,
            actions: [
                .init(title: change.kind == .untracked ? L("Delete") : L("Rollback")) { [weak self] in
                    self?.recordLocalHistoryFile(url: root.appendingPathComponent(change.path), label: L("Before git rollback"))
                    self?.io.git(root, action: L("Rolled back \(name)")) { git in
                        switch change.kind {
                        case .untracked:
                            try WorkspaceFileOperations.moveToTrash(url)
                        case .added:
                            try git.unstage([change.path])
                            try WorkspaceFileOperations.moveToTrash(url)
                        case .renamed:
                            try git.unstage([change.path])
                            try WorkspaceFileOperations.moveToTrash(url)
                            if let original = change.originalPath { try git.rollback([original]) }
                        case .modified, .deleted, .conflicted:
                            try git.rollback([change.path])
                        }
                    }
                },
                .init(title: L("Cancel")) {}
            ])
    }

    // MARK: - HTTP requests

    private func updateRequestIcons() {
        guard let id = displayedID, let document = documents[id], HTTPRequestFile.isRequestFile(document.saved.url.lastPathComponent) else { return httpIcons = nil }
        let editor = document.editor, state = (ObjectIdentifier(editor), editor.textRevision)
        guard httpIcons.map({ $0 == state }) != true else { return }
        httpIcons = state
        var icons = editor.gutterIcons.filter { $0.value.tag == "bookmark" }
        for request in HTTPRequestFile(editor.lines).requests {
            icons[request.line] = EditorGutterIcon(symbol: .play, color: ChillPalette.of(appearance).success, tag: "http")
        }
        editor.gutterIcons = icons
        editor.onGutterIconClick = { [weak self] line, tag, _, _ in if tag == "http" { self?.sendRequest(at: line, in: id) } }
    }

    /// The environments in the folders from the file up to the project.
    private func requestEnvironments(for file: URL) -> [String: [String: String]] {
        var place = file.deletingLastPathComponent(), found: [Data] = []
        while true {
            found += HTTPRequestFile.environmentFiles.compactMap { try? FileIOGate.read(place.appendingPathComponent($0)) }
            let parent = place.deletingLastPathComponent()
            guard found.isEmpty, let folder, WorkspacePaths.relative(place, to: folder) != nil, parent.path.count < place.path.count else { break }
            place = parent
        }
        return HTTPRequestFile.environments(found)
    }

    private func sendRequest(at line: Int, in id: String) {
        guard let document = documents[id] else { return }
        let file = HTTPRequestFile(document.editor.lines), url = document.saved.url
        guard let request = file.request(at: line) else { return status.setMessage(L("There is no request here")) }
        httpTask?.task.cancel()
        let run = UUID(), environments = requestEnvironments(for: url)
        if let name = httpPane.environmentName, environments[name] == nil { httpPane.environmentName = nil }
        let environment = httpPane.environmentName.flatMap { environments[$0] } ?? [:]
        httpPane.begin(request.name.isEmpty ? "\(request.method) \(request.address)" : request.name)
        if !(bottomVisible && bottomHost.tool == .http) { showBottomTool(.http) }
        httpTask = (run, io.sendRequest(run) { try await file.send(request, environment: environment, folder: url.deletingLastPathComponent()) })
    }

    private func readPulls() {
        pullsPane.startLoading()
        guard let root = gitSnapshot?.root else { return }
        io.pulls(root) { gh in .pulls(root, Result { try gh.open() }) }
    }

    private func openDiff(_ path: String) {
        guard let snapshot = gitSnapshot else { return }
        setChatMode(false)
        let id = "diff:" + path
        if diffViews[id] != nil {
            tabs.selectTab(id: id)
        }
        io.gitDiff(snapshot.root, path: path)
    }

    /// The uncommitted changes, those of a pull request, or those that broke a test since it passed at a date.
    private enum DiffSource { case workingTree, pull(Int), testRun(Date, URL), copy(GitCopy) }

    private func showDiff(_ diff: String, for path: String, from source: DiffSource = .workingTree) {
        let id: String, title: String, comparison: DiffViewerWidget.Comparison
        // Nil: the paths are those of the repository.
        let directory: URL?
        switch source {
        case .workingTree: (id, title, comparison, directory) = ("diff:" + path, L("Diff: "), .workingTree, nil)
        case .pull(let number):
            (id, title, comparison, directory) = ("diff#\(number):" + path, "#\(number): ", .pullRequest, nil)
            setChatMode(false)
        case .testRun(let date, let root):
            (id, title, comparison, directory) = ("diff@\(date.timeIntervalSince1970):" + path, L("Changed: "), .testRun, root)
        case .copy(let copy):
            (id, title, comparison, directory) = ("diff@\(copy.branch):" + path, L("Agent: "), .copy, copy.url)
        }
        if let existing = diffViews[id] {
            existing.viewer.update(rawDiff: diff)
            tabs.selectTab(id: id)
            return
        }
        let viewer = DiffViewerWidget(renderer: renderer, path: path, rawDiff: diff, comparison: comparison)
        viewer.apply(settings: settings)
        viewer.onOpenFile = { [weak self] line in
            guard let self, let root = directory ?? self.gitSnapshot?.root else { return }
            let url = root.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            if let line, line > 0 {
                self.reveal(url, line: line - 1, column: 0, length: 0)
            } else {
                self.open(url)
            }
        }
        if comparison == .workingTree { viewer.onRefresh = { [weak self] in self?.openDiff(path) } }
        diffViews[id] = (viewer, path)
        let name = path.split(separator: "/").last.map(String.init) ?? path
        let iconTex = ChillIcons.shared.fileIcon(forFileName: name, dark: appearance == .dark)
        tabs.openTab(EditorTabItem(id: id, title: title + name, icon: .gitBranch, iconTexture: iconTex))
    }

    // MARK: - Project tree actions

    private func isFolderURL(_ url: URL) -> Bool {
        url == folder || folderEntries.keys.contains(url) || isDirectory(url)
    }

    /// The listed folder that holds `url` (tree ids are the listing's own URLs).
    private func listedParent(of url: URL) -> URL? {
        folderEntries.first { $0.value.contains { $0.url == url } }?.key
    }

    /// Where New File/Folder go: the clicked folder, the clicked file's folder, or the project root.
    private func creationFolder(for id: AnyHashable?) -> URL? {
        guard let folder = treeDirectory ?? folder else { return nil }
        guard let url = id?.base as? URL else { return folder }
        return isFolderURL(url) ? url : (listedParent(of: url) ?? folder)
    }

    private func reloadListing(_ directory: URL) {
        if case .directory(_, let entries)? = try? WorkspaceFiles.open(directory, includeHidden: true) {
            if directory == folder || directory == treeDirectory || folderEntries[directory] != nil || browser.isExpanded(AnyHashable(directory)) {
                folderEntries[directory] = entries
            }
        }
        rebuildTree()
    }

    private func openAIPane(agentMode: Bool) -> AIPane {
        if !(rightVisible && rightPanel.tool == .ai) { showRightTool(.ai) }
        let pane = rightPanel.aiPane
        pane.setAgentMode(agentMode)
        return pane
    }

    private func ensureAIContextEnabled() {
        guard !settings.ai.includeActiveFileContext else { return }
        var updated = settings
        updated.ai.includeActiveFileContext = true
        updateSettings(updated)
    }

    private func presentAgentPrompt(prefill: String, location: String, at point: CGPoint) {
        dismissDropdown()
        dismissPrompt()
        let title = location.isEmpty ? L("Ask agent") : L("Agent · \(location)")
        let overlay = TextPromptOverlay(
            renderer: renderer,
            title: title,
            placeholder: L("What should the agent change?"),
            hint: "Enter · Esc",
            anchor: point,
            submitIcon: .play,
            onSubmit: { [weak self] prompt in
                guard let self else { return }
                self.dismissPrompt()
                let pane = self.openAIPane(agentMode: true)
                pane.sendPrompt(prefill + prompt)
            },
            onDismiss: { [weak self] in self?.dismissPrompt() }
        )
        promptOverlay = overlay
        root.addChild(overlay)
        root.setNeedsLayout()
        input.becomeFirstResponder(overlay.field)
    }

    private func presentEditorMenu(_ editor: CodeEditorWidget, at point: CGPoint) {
        let hasSelection = editor.selectionRange != nil
        let editable = editor.isEditable
        func edit(_ key: Character) {
            input.becomeFirstResponder(editor)
            _ = editor.handleKey(KeyEvent(key: .character(key), modifiers: .primary))
        }
        var items: [DropdownMenuOverlay.Item] = [
            .action(icon: .file, title: L("Cut"), shortcut: ShortcutLabel.text("Ctrl+X"), enabled: hasSelection && editable) { edit("x") },
            .action(icon: .file, title: L("Copy"), shortcut: ShortcutLabel.text("Ctrl+C"), enabled: hasSelection) { edit("c") },
            .action(icon: .file, title: L("Paste"), shortcut: ShortcutLabel.text("Ctrl+V"), enabled: editable) { edit("v") },
            .action(icon: .check, title: L("Select All"), shortcut: ShortcutLabel.text("Ctrl+A"), enabled: !editor.text.isEmpty) { edit("a") },
            .separator,
            .action(icon: .search, title: L("Find…"), shortcut: ShortcutLabel.text("Ctrl+F")) { [weak self] in self?.openFind(replace: false) },
            .action(icon: .code, title: L("Comment Line"), shortcut: ShortcutLabel.text("Ctrl+/"), enabled: editable) { [weak self] in
                self?.toggleLineComment()
            }
        ]
        if settings.ai.enabled {
            let relPath = displayedID.flatMap { documents[$0]?.saved.url }.map { url in
                folder.flatMap { WorkspacePaths.relative(url, to: $0) } ?? url.lastPathComponent
            }
            let fileName = displayedID.flatMap { documents[$0]?.saved.url.lastPathComponent }
            let agentPrefill: String
            let agentLocation: String
            if let relPath {
                if let sel = editor.selectionRange {
                    let startLine = sel.start.line + 1
                    let endLine = (sel.end.column == 0 && sel.end.line > sel.start.line) ? sel.end.line : sel.end.line + 1
                    let linesDesc = startLine == endLine ? L("line \(startLine)") : L("lines \(startLine)–\(endLine)")
                    agentPrefill = "In \(relPath) \(startLine == endLine ? "line \(startLine)" : "lines \(startLine)–\(endLine)"): "
                    agentLocation = "\(fileName ?? relPath) (\(linesDesc))"
                } else {
                    let lineDesc = L("line \(editor.cursorLine + 1)")
                    agentPrefill = "In \(relPath) line \(editor.cursorLine + 1): "
                    agentLocation = "\(fileName ?? relPath) (\(lineDesc))"
                }
            } else {
                agentPrefill = ""
                agentLocation = ""
            }
            items += [
                .separator,
                .action(icon: .code, title: L("Ask AI about this")) { [weak self] in
                    guard let self else { return }
                    self.ensureAIContextEnabled()
                    let pane = self.openAIPane(agentMode: false)
                    pane.focusComposer()
                    self.input.becomeFirstResponder(pane.promptField)
                },
                .action(icon: .info, title: L("Explain")) { [weak self] in
                    guard let self else { return }
                    self.ensureAIContextEnabled()
                    let pane = self.openAIPane(agentMode: false)
                    pane.sendPrompt(hasSelection
                        ? L("Explain the selected code clearly and concisely.")
                        : L("Explain what this file does clearly and concisely."))
                },
                .action(icon: .bug, title: L("Find bugs and fix")) { [weak self] in
                    guard let self else { return }
                    self.ensureAIContextEnabled()
                    let pane = self.openAIPane(agentMode: false)
                    pane.sendPrompt(hasSelection
                        ? L("Find potential bugs or edge cases in the selected code and show how to fix them.")
                        : L("Find potential bugs or edge cases in this code and show how to fix them."))
                },
                .action(icon: .pencil, title: L("Edit with AI…"), shortcut: ShortcutLabel.text("Ctrl+K"), enabled: editable) { [weak self] in
                    self?.presentAIInlineEdit()
                },
                .action(icon: .play, title: L("Ask the agent to change this…"), enabled: folder != nil) { [weak self] in
                    guard let self else { return }
                    self.presentAgentPrompt(prefill: agentPrefill, location: agentLocation, at: point)
                }
            ]
        }
        items += [
            .separator,
            .action(icon: .refresh, title: L("Local History…"), enabled: displayedID.flatMap { documents[$0] } != nil) { [weak self] in
                if let self, let id = self.displayedID, let url = self.documents[id]?.saved.url {
                    self.presentLocalHistory(for: url, isFolder: false)
                }
            },
            .action(icon: .gitBranch, title: gitEditor.isAnnotating ? L("Hide Git Blame") : L("Annotate with Git Blame"),
                    enabled: gitSnapshot != nil && displayedID.flatMap { documents[$0] } != nil) { [weak self] in
                self?.gitEditor.toggleAnnotate()
            }
        ]
        let width = DropdownMenuOverlay.fittingWidth(renderer: renderer, items: items, minimum: 212, maximum: 300)
        presentDropdown(anchor: point, width: width, items: items)
    }

    private func presentTreeMenu(for id: AnyHashable?, at point: CGPoint) {
        dismissDropdown()
        guard folder != nil else { return }
        let url = id?.base as? URL
        var items: [DropdownMenuOverlay.Item] = [
            .action(icon: .file, title: L("New File")) { [weak self] in self?.createInTree(isFolder: false, near: id) },
            .action(icon: .folder, title: L("New Folder")) { [weak self] in self?.createInTree(isFolder: true, near: id) }
        ]
        if let url {
            if !isFolderURL(url) {
                items.insert(.action(icon: .code, title: L("Open")) { [weak self] in self?.open(url) }, at: 0)
                items.insert(.separator, at: 1)
            } else if let folder, let relative = WorkspacePaths.relative(url, to: folder) {
                items.insert(.action(icon: .folderOpen, title: L("Focus on Folder")) { [weak self] in
                    self?.selectTreeView(.project(relative))
                }, at: 0)
                items.insert(.separator, at: 1)
            }
            items += [
                .separator,
                .action(icon: .pencil, title: L("Rename…"), shortcut: "F2") { [weak self] in self?.renameInTree(url) },
                .action(icon: .trash, title: L("Delete…"), shortcut: L("Delete")) { [weak self] in self?.confirmDelete(url) },
                .action(icon: .refresh, title: L("Local History…")) { [weak self] in
                    self?.presentLocalHistory(for: url, isFolder: self?.isFolderURL(url) ?? false)
                },
                .separator,
                .action(icon: .file, title: L("Copy Path")) { [weak self] in
                    self?.input.platform.clipboardString = WorkspacePaths.display(url)
                    self?.status.setMessage(L("Copied path"))
                },
                .action(icon: .file, title: L("Copy Relative Path")) { [weak self] in
                    guard let self, let folder = self.folder else { return }
                    self.input.platform.clipboardString = WorkspacePaths.relative(url, to: folder) ?? WorkspacePaths.display(url)
                    self.status.setMessage(L("Copied relative path"))
                }
            ]
        }
        let revealTarget = url ?? treeDirectory ?? folder
        items += [
            .separator,
            .action(icon: .folderOpen, title: Self.revealTitle) { [weak self] in
                if let revealTarget { self?.revealInFileManager(revealTarget) }
            },
            .action(icon: .refresh, title: L("Refresh")) { [weak self] in self?.refreshTree() },
            .separator,
            .action(icon: .plus, title: L("New Project…")) { [weak self] in self?.presentNewProject() }
        ]
        presentDropdown(anchor: point, width: 240, items: items)
    }

    #if os(Windows)
    private static let revealTitle = L("Show in Explorer")
    #else
    private static let revealTitle = L("Reveal in Finder")
    #endif

    private func refreshTree() {
        if let folder, treeView.directory(in: folder) == nil { selectTreeView(.workspace) }
        for directory in Array(folderEntries.keys) { reloadListing(directory) }
        if let folder { io.gitRefresh(folder); reindex(folder) }
    }

    /// F2 renames and Delete deletes the selected tree item while the Project panel has focus.
    private func handleTreeKey(_ event: KeyEvent) -> Bool {
        guard browser.isPanelFocused, input.focusedWidget == nil, sidebarVisible else { return false }
        // Alt+Insert: a new file next to the selection.
        if event.key == .insert, event.modifiers == .alt {
            createInTree(isFolder: false, near: browser.selectedID)
            return true
        }
        // Typing selects the next item whose name starts with (or contains) the text.
        if event.modifiers.subtracting(.shift).isEmpty, case .character = event.key,
           let typed = event.characters.first, !typed.isWhitespace || !treeSearch.text.isEmpty,
           typed.unicodeScalars.allSatisfy({ $0.properties.generalCategory != .control }) {
            let now = ProcessInfo.processInfo.systemUptime
            treeSearch.text = now - treeSearch.time > 1.2 ? String(typed) : treeSearch.text + String(typed)
            treeSearch.time = now
            if !browser.selectMatching(treeSearch.text) {
                status.setMessage(L("No item matches \(treeSearch.text)"))
            }
            return true
        }
        guard let url = browser.selectedID?.base as? URL else { return false }
        switch (event.key, event.modifiers) {
        case (.f2, []), (.f6, .shift): renameInTree(url)
        case (.delete, []): confirmDelete(url)
        default: return false
        }
        return true
    }

    /// Alt+F1: shows the open file in the project tree, opening the folders above it.
    private func revealShownFileInTree() {
        guard let id = displayedID, let url = documents[id]?.saved.url ?? pdfPanes[id]?.url else { return }
        if !(sidebarVisible && sidebarHost.tool == .project) { showSidebarTool(.project) }
        if let folder, let relative = WorkspacePaths.relative(url, to: folder) {
            var directory = folder
            for part in relative.split(separator: "/").dropLast() {
                directory = directory.appendingPathComponent(String(part), isDirectory: true)
                if folderEntries[directory] == nil { io.list(directory, asRoot: false) }
                browser.setExpanded(true, for: AnyHashable(directory))
            }
        }
        browser.isPanelFocused = true
        input.resignFirstResponder()
        browser.reveal(AnyHashable(url))
        root.requestAnimationTick()
    }

    /// Ctrl+Shift+F12: hides every panel around the editor, and brings them back on the next press.
    private func toggleAllPanels() {
        if let hidden = hiddenPanels {
            hiddenPanels = nil
            if hidden.sidebar && !sidebarVisible { toggleSidebar() }
            if hidden.bottom { setBottomPanel(visible: true) }
            if hidden.right { setRightPanel(visible: true) }
            return
        }
        let shown = (sidebar: sidebarVisible, bottom: bottomVisible, right: rightVisible)
        guard shown.sidebar || shown.bottom || shown.right else { return }
        hiddenPanels = shown
        if sidebarVisible { toggleSidebar() }
        if bottomVisible { setBottomPanel(visible: false) }
        if rightVisible { setRightPanel(visible: false) }
        if let editor = shownEditor { input.becomeFirstResponder(editor) }
    }

    /// Ctrl+F9: runs the project's build configuration (dotnet build, swift build, a Gradle build…).
    private func buildProject() {
        refreshRunConfigurations()
        let builds = runConfigurations.filter { config in
            config.command.contains("build") || config.command.contains("assembleDebug") || config.name.lowercased().contains("build")
        }
        let selectedKind = selectedRunConfiguration?.kind
        guard let build = builds.first(where: { $0.kind == selectedKind }) ?? builds.first else {
            status.setMessage(L("This project has no build configuration"))
            return
        }
        if settings.saveBeforeRun { for (id, document) in documents where document.isDirty { save(id, automatic: true) } }
        if saving.isEmpty { start(build) } else { runAfterSaving = build }
    }

    /// The open file and the caret's line, for debugger commands.
    private var caretSourceLine: (url: URL, line: Int, editor: CodeEditorWidget)? {
        guard let id = displayedID, let document = documents[id] else { return nil }
        return (document.saved.url, document.editor.cursorLine, document.editor)
    }

    /// Alt+F9: continues to the caret's line through a breakpoint that goes away at the next stop.
    private func runToCursor() {
        guard debugController.isActive, debugPane.isPaused, let here = caretSourceLine else { return }
        let key = Self.debugSourceKey(here.url)
        if breakpointsByPath[key]?.lines[here.line] == nil {
            setBreakpoint(url: here.url, line: here.line, breakpoint: SourceBreakpoint(line: here.line))
            runToCursorBreakpoint = (here.url, here.line)
        }
        debugController.resume()
        handle(.continued)
    }

    /// Alt+F8: shows the value of the selection, or of the word at the caret, while paused.
    private func evaluateAtCaret() {
        guard debugController.isActive, debugPane.isPaused, let here = caretSourceLine else { return }
        let editor = here.editor
        var expression = editor.selectedText
        if expression.isEmpty {
            let range = TextField.wordRange(in: editor.lines[editor.cursorLine], at: editor.cursorColumn)
            expression = String(Array(editor.lines[editor.cursorLine])[range])
        }
        guard !expression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let caret = editor.caretRect(for: editor.characterIndex(for: CodePosition(line: editor.cursorLine, column: editor.cursorColumn)))
        let origin = editor.absoluteFrame.origin
        debugValueInspector.inspectExpression(expression, at: CGPoint(x: origin.x + caret.maxX + 12, y: origin.y + caret.maxY))
    }

    /// Ctrl+Shift+E: the places jumped from, newest first.
    private func showRecentLocations() {
        let places = Array(navigation.backStack.reversed().prefix(20))
        guard !places.isEmpty else {
            status.setMessage(L("No recent locations yet"))
            return
        }
        let items: [DropdownMenuOverlay.Item] = places.map { place in
            let name = (place.id as NSString).lastPathComponent
            var text = ""
            if let lines = documents[place.id]?.editor.lines, lines.indices.contains(place.line) {
                text = lines[place.line].trimmingCharacters(in: .whitespaces)
                if text.count > 50 { text = String(text.prefix(50)) + "…" }
            }
            return .action(icon: .file, title: "\(name):\(place.line + 1)  \(text)") { [weak self] in
                guard let self else { return }
                if let here = self.currentLocation { self.navigation.record(here) }
                self.go(to: place)
            }
        }
        let anchor = CGPoint(x: editorPane.absoluteFrame.minX + 40, y: editorPane.absoluteFrame.minY + 40)
        presentDropdown(anchor: anchor, width: 520, items: items)
    }

    private func createInTree(isFolder: Bool, near id: AnyHashable?) {
        guard let directory = creationFolder(for: id) else { return }
        if directory != (treeDirectory ?? folder) {
            folderEntries[directory] = folderEntries[directory] ?? []
            browser.setExpanded(true, for: AnyHashable(directory))
        }
        let name = WorkspaceFileOperations.uniqueName(isFolder ? "folder" : "untitled",
                                                      extension: isFolder ? "" : "txt", in: directory)
        do {
            _ = isFolder
                ? try WorkspaceFileOperations.createFolder(named: name, in: directory)
                : try WorkspaceFileOperations.createFile(named: name, in: directory)
        } catch {
            reportFileError(L("Could not create \(name)"), error)
            return
        }
        creatingEntry = directory.appendingPathComponent(name, isDirectory: isFolder)
        reloadListing(directory)
        guard let placed = folderEntries[directory]?.first(where: { $0.url.lastPathComponent == name })?.url else { return }
        browser.selectedID = AnyHashable(placed)
        browser.beginEditing(
            AnyHashable(placed), text: name,
            selection: isFolder ? nil : WorkspaceFileOperations.stemRange(of: name),
            onCommit: { [weak self] newName in self?.finishCreate(placed, in: directory, newName: newName, isFolder: isFolder) },
            onCancel: { [weak self] in
                // Escape abandons the new item.
                self?.creatingEntry = nil
                try? FileManager.default.removeItem(at: placed)
                self?.reloadListing(directory)
            })
    }

    private func finishCreate(_ url: URL, in directory: URL, newName: String, isFolder: Bool) {
        creatingEntry = nil
        let trimmed = newName.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            try? FileManager.default.removeItem(at: url)
            reloadListing(directory)
            return
        }
        var final = url
        do {
            final = try WorkspaceFileOperations.rename(url, to: trimmed)
        } catch {
            reportFileError(L("Could not name it \(trimmed)"), error)
        }
        reloadListing(directory)
        let placed = folderEntries[directory]?.first { $0.url.lastPathComponent == final.lastPathComponent }?.url ?? final
        browser.selectedID = AnyHashable(placed)
        io.gitRefresh(folder ?? directory)
        if let folder { reindex(folder) }
        if !isFolder { open(placed) }
    }

    /// Open documents at `url` or inside it (when it is a folder).
    private func openDocuments(under url: URL) -> [String] {
        let path = WorkspacePaths.display(url).lowercased()
        return documents.compactMap { id, document in
            let documentPath = WorkspacePaths.display(document.saved.url).lowercased()
            return documentPath == path || documentPath.hasPrefix(path + "/") ? id : nil
        }
    }

    private func renameInTree(_ url: URL) {
        let affected = openDocuments(under: url)
        if affected.contains(where: { documents[$0]?.isDirty == true }) {
            notifications.post(kind: .warning, title: L("Save before renaming"),
                               message: L("\(url.lastPathComponent) has unsaved changes."),
                               actions: [.init(title: L("Dismiss")) {}])
            return
        }
        let name = url.lastPathComponent
        let isFolder = isFolderURL(url)
        browser.selectedID = AnyHashable(url)
        browser.beginEditing(
            AnyHashable(url), text: name,
            selection: isFolder ? nil : WorkspaceFileOperations.stemRange(of: name),
            onCommit: { [weak self] newName in
                guard let self else { return }
                let trimmed = newName.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, trimmed != name else { return }
                let new = url.deletingLastPathComponent().appendingPathComponent(trimmed)
                if self.fileRename == nil, let request = self.languageServices.willRename(url, to: new, isFolder: isFolder) {
                    // The name does not wait long for a busy server.
                    let deadline = Date().addingTimeInterval(4)
                    self.fileRename = (request, url, trimmed, deadline)
                    Widget.requestAnimationTick(at: deadline)
                    self.status.setMessage(L("Looking for imports of \(name)…"))
                } else { self.finishRename(url, to: trimmed, edit: nil) }
            })
    }

    private func finishRename(_ url: URL, to name: String, edit: LSPWorkspaceEdit?) {
        let isFolder = isFolderURL(url), affected = openDocuments(under: url)
        let parent = listedParent(of: url) ?? url.deletingLastPathComponent()
        do {
            if !isFolder { recordLocalHistoryFile(url: url, label: L("Before rename")) }
            let renamed = try WorkspaceFileOperations.rename(url, to: name)
            for id in affected { tabs.closeTab(id: id) }
            if isFolder { folderEntries = folderEntries.filter { !$0.key.path.hasPrefix(url.path) } }
            reloadListing(parent)
            if let folder { reindex(folder) }
            let placed = folderEntries[parent]?.first { $0.url.lastPathComponent == name }?.url ?? renamed
            browser.selectedID = AnyHashable(placed)
            if !isFolder, !affected.isEmpty { open(placed) }
            if let folder { io.gitRefresh(folder) }
            languageServices.didRename(url, to: renamed, isFolder: isFolder)
            status.setMessage("")
            if let edit = edit?.moved(url, to: renamed), !edit.changes.isEmpty {
                apply(edit, title: L("Update imports of \(name)")) { [weak self] applied in
                    self?.status.setMessage(L("Imports updated in \(applied.changes.count) file\(applied.changes.count == 1 ? "" : "s")"))
                }
            }
        } catch {
            reportFileError(L("Could not rename \(url.lastPathComponent)"), error)
        }
    }

    #if os(Windows)
    private static let trashName = L("Recycle Bin")
    #else
    private static let trashName = L("Trash")
    #endif

    private func confirmDelete(_ url: URL) {
        let name = url.lastPathComponent
        let affected = openDocuments(under: url)
        let unsaved = affected.contains { documents[$0]?.isDirty == true }
        notifications.post(
            kind: .warning, title: L("Delete \(name)?"),
            message: unsaved ? L("Unsaved changes will be lost. It moves to the \(Self.trashName).")
                             : L("It moves to the \(Self.trashName)."),
            actions: [
                .init(title: L("Delete")) { [weak self] in self?.delete(url, closing: affected) },
                .init(title: L("Cancel")) {}
            ])
    }

    private func delete(_ url: URL, closing affected: [String]) {
        let parent = listedParent(of: url) ?? url.deletingLastPathComponent()
        do {
            if !isFolderURL(url) { recordLocalHistoryFile(url: url, label: L("Before delete"), wasDeleted: true) }
            try WorkspaceFileOperations.moveToTrash(url)
        } catch {
            reportFileError(L("Could not delete \(url.lastPathComponent)"), error)
            return
        }
        for id in affected { tabs.closeTab(id: id) }
        folderEntries = folderEntries.filter { $0.key != url && !$0.key.path.hasPrefix(url.path + "/") }
        reloadListing(parent)
        if let folder { io.gitRefresh(folder); reindex(folder) }
        bottomPanel.recordLog(L("Moved \(url.lastPathComponent) to the \(Self.trashName)"))
    }

    private func revealInFileManager(_ url: URL) {
        #if os(Linux)
        // File managers select the file when asked over D-Bus; the plain way is to open its folder.
        let selects = url != folder
        let opened = selects ? url.deletingLastPathComponent() : url
        DispatchQueue.global().async {
            // dbus-send separates the items of an array with commas.
            let uri = url.absoluteString.replacingOccurrences(of: ",", with: "%2C")
            let shown = selects ? try? ProcessRunner.run("dbus-send", [
                "--session", "--print-reply", "--reply-timeout=3000", "--dest=org.freedesktop.FileManager1",
                "/org/freedesktop/FileManager1", "org.freedesktop.FileManager1.ShowItems", "array:string:" + uri, "string:"
            ]) : nil
            if shown?.succeeded != true { _ = try? ProcessRunner.run("xdg-open", [opened.path]) }
        }
        #else
        let process = Process()
        #if os(Windows)
        process.executableURL = URL(fileURLWithPath: "C:\\Windows\\explorer.exe")
        let path = url.withUnsafeFileSystemRepresentation { String(cString: $0!) }.replacingOccurrences(of: "/", with: "\\")
        process.arguments = [url == folder ? path : "/select," + path]
        #else
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-R", url.path]
        #endif
        try? FileIOGate.start(process)
        #endif
    }

    private func reportFileError(_ title: String, _ error: Error) {
        notifications.post(kind: .error, title: title, message: error.localizedDescription,
                           actions: [.init(title: L("Dismiss")) {}])
    }

    // MARK: - New Project

    func presentNewProject() {
        dismissDropdown()
        guard newProjectOverlay == nil else { return }
        let fallback = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Projects")
        let location = folder?.deletingLastPathComponent() ?? fallback
        let overlay = NewProjectOverlay(renderer: renderer, defaultLocation: location, wake: { [weak context] in context?.wakeFromBackground() })
        overlay.onBrowse = { [weak self] in self?.context.pickFolder() }
        overlay.onDismiss = { [weak self] in self?.dismissNewProject() }
        overlay.onCreate = { [weak self] url in
            self?.dismissNewProject()
            self?.bottomPanel.recordLog(L("Created project \(url.lastPathComponent)"))
            self?.open(url)
        }
        newProjectOverlay = overlay
        root.addChild(overlay)
        root.setNeedsLayout()
        input.becomeFirstResponder(overlay.nameField)
        overlay.nameField.selectAll()
    }

    func dismissNewProject() {
        newProjectOverlay?.removeFromParent()
        newProjectOverlay = nil
        root.setNeedsLayout()
    }

    /// Ends every child process the IDE started.
    /// Set by `restart()`: the app starts itself again when it has shut down.
    private(set) var restartsAfterQuit = false

    private func connectUpdates() {
        updates.isEnabled = { [weak self] in self?.settings.checksForUpdates == true }
        updates.onMessage = { [weak self] message in
            self?.notifications.post(kind: message.kind, title: message.title, message: message.text, actions: message.actions, staysOpen: message.staysOpen)
        }
        updates.onOpenPage = { [weak self] in self?.input.platform.openURL($0) }
        updates.onReveal = { [weak self] in self?.revealInFileManager($0) }
        updates.onInstall = { [weak self] file in self?.quit { [weak self] in self?.installerAfterQuit = file } }
        updates.onDownloadMenu = { [weak self] in
            guard let self else { return }
            let frame = updates.button.absoluteFrame
            presentDropdown(anchor: CGPoint(x: frame.maxX - 220, y: frame.maxY + 4), width: 220, items: [
                .action(icon: .close, title: L("Cancel Download")) { [weak self] in self?.updates.cancelDownload() },
                .action(icon: .info, title: L("What’s New")) { [weak self] in self?.updates.openPage() }
            ])
        }
    }

    private func restart() {
        quit { [weak self] in self?.restartsAfterQuit = true }
    }

    /// The user closes the window. False keeps it open: a question is on screen or files are being
    /// written, and the window closes by itself afterwards.
    func canClose() -> Bool {
        guard confirmOverlay == nil else { return false }
        if !documents.keys.contains(where: hasUnwrittenEdits), unsavedWork.isEmpty { return true }
        quit()
        return false
    }

    private func quit(_ before: @escaping () -> Void = {}) {
        resolveEdits(in: Array(documents.keys)) { [weak self] in
            guard let self else { return }
            let finish = { [weak self] in
                before()
                self?.context.requestQuit()
            }
            let work = self.unsavedWork
            guard !work.isEmpty else { return finish() }
            self.ask(L("Quit and lose this work?"), items: work, confirm: nil, discard: (L("Quit anyway"), finish))
        }
    }

    /// What ends with the window and cannot be saved for the user in one step.
    private var unsavedWork: [String] {
        let consoles = database.consoles.filter(\.value.protected).map { id, console in
            L("SQL console: \(databaseTabTitles[id] ?? console.profile.name)")
        }
        let chats = rightPanel.aiPane.library.running.map { L("AI Assistant is working: \(String($0.summary.title.prefix(60)))") }
        return consoles.sorted() + chats + (openProject.draft?.hasChanges == true ? [L("OpenProject: edits of the open task")] : [])
    }

    private func hasUnwrittenEdits(_ id: String) -> Bool { documents[id]?.isDirty == true || saving.contains(id) }

    /// Runs `action` once the documents have no unwritten edits. Auto-save writes them; otherwise the
    /// user decides, and may cancel.
    private func resolveEdits(in ids: [String], then action: @escaping () -> Void) {
        guard ids.contains(where: hasUnwrittenEdits) else { return action() }
        let dirty = ids.filter { documents[$0]?.isDirty == true }
        let save = { [weak self] in
            guard let self else { return }
            self.afterSaving = (ids, dirty.filter(self.saving.contains), action)
            for id in dirty { self.save(id) }
            self.root.requestAnimationTick()
        }
        // Auto-save does not decide about a file that was deleted on disk.
        guard !dirty.isEmpty, settings.autoSave == .off || dirty.contains(where: { announcedDiskChange[$0] == "deleted" }) else { return save() }
        let names = dirty.compactMap { documents[$0]?.saved.url.lastPathComponent }.sorted()
        ask(L("Save changes before closing?"), items: names, confirm: (dirty.count == 1 ? L("Save") : L("Save All"), save),
            discard: (L("Don't Save"), action))
    }

    private func ask(_ title: String, items: [String], confirm: (title: String, action: () -> Void)?,
                     discard: (title: String, action: () -> Void)) {
        guard confirmOverlay == nil else { return }
        dismissDropdown()
        dismissSearchEverywhere()
        let close = { [weak self] (action: () -> Void) in
            self?.dismissConfirm()
            action()
        }
        let shown = items.count > 8 ? items.prefix(7) + [L("and \(items.count - 7) more")] : items[...]
        let overlay = ConfirmOverlay(renderer: renderer, title: title, message: shown.joined(separator: "\n"),
                                     confirm: confirm.map { confirm in (confirm.title, { close(confirm.action) }) },
                                     discard: (discard.title, { close(discard.action) }), onCancel: { close({}) })
        confirmOverlay = overlay
        // Typed text must not reach the editor behind the question.
        input.resignFirstResponder()
        root.addChild(overlay)
        root.setNeedsLayout()
    }

    private func dismissConfirm() {
        confirmOverlay?.removeFromParent()
        confirmOverlay = nil
        root.setNeedsLayout()
        if let id = displayedID, let document = documents[id] { input.becomeFirstResponder(document.editor) }
    }

    /// Starts a new copy of the app, which opens the saved session.
    static func launchAgain() {
        guard let executable = Bundle.main.executableURL else { return }
        let process = Process()
        if Bundle.main.bundleURL.pathExtension == "app" {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-n", Bundle.main.bundlePath]
        } else {
            process.executableURL = executable
        }
        try? FileIOGate.start(process)
    }

    func shutdown() {
        updates.shutdown()
        io.monitor(ide: nil, app: nil, id: UUID())
        if sessionDirtySince != nil { saveSession() }
        openProject.saveFocus()
        rightPanel.aiPane.shutdown()
        aiKeys.flush()
        debugController.stop()
        runPane.terminal.stop()
        androidRun?.stop(closingApp: false)
        rightPanel.androidPane.shutdown()
        database.shutdown()
        logcatPane.shutdown()
        AndroidEmulator.stopHidden()
        for terminal in allTerminals { terminal.stop() }
        languageServices.stopAll()
    }

    // MARK: - Debug

    private static func debugSourceKey(_ url: URL) -> String {
        WorkspacePaths.display(url.resolvingSymlinksInPath()).lowercased()
    }

    private func editorBreakpoints(for url: URL) -> [Int: EditorBreakpoint] {
        let lines = breakpointsByPath[Self.debugSourceKey(url)]?.lines ?? [:]
        return lines.mapValues { EditorBreakpoint(isConditional: $0.hasSettings, isEnabled: $0.isEnabled) }
    }

    private func showBreakpoints(in id: String) {
        guard let document = documents[id] else { return }
        document.editor.breakpoints = editorBreakpoints(for: document.saved.url)
        breakpointLines[id] = document.editor.breakpoints.isEmpty ? nil : document.editor.lines
    }

    /// After an edit. A running program keeps its own lines, so the debugger is not told.
    private func moveBreakpoints(in id: String) {
        guard let document = documents[id], let before = breakpointLines[id] else { return }
        let lines = document.editor.lines
        breakpointLines[id] = lines
        let key = Self.debugSourceKey(document.saved.url)
        guard lines.count != before.count, var entry = breakpointsByPath[key] else { return }
        let moved = SourceBreakpoint.moved(entry.lines, from: before, to: lines)
        guard moved != entry.lines else { return }
        entry.lines = moved
        breakpointsByPath[key] = moved.isEmpty ? nil : entry
        showBreakpoints(in: id)
        markSessionDirty()
    }

    func toggleBreakpoint(url: URL, line: Int, askCondition: Bool) {
        let key = Self.debugSourceKey(url)
        if askCondition {
            presentBreakpointPopup(url: url, line: line)
            return
        }
        let exists = breakpointsByPath[key]?.lines[line] != nil
        setBreakpoint(url: url, line: line, breakpoint: exists ? nil : SourceBreakpoint(line: line))
    }

    private func presentBreakpointPopup(url: URL, line: Int) {
        dismissBreakpointPopup()
        let key = Self.debugSourceKey(url)
        let existing = breakpointsByPath[key]?.lines[line]
        // Right-clicking an empty line creates the breakpoint being configured.
        if existing == nil { setBreakpoint(url: url, line: line, breakpoint: SourceBreakpoint(line: line)) }
        let breakpoint = existing ?? SourceBreakpoint(line: line)
        var anchor = CGPoint(x: 40, y: 120)
        if let editor = documents.values.first(where: { Self.debugSourceKey($0.saved.url) == key })?.editor {
            let row = editor.caretRect(for: editor.characterIndex(for: CodePosition(line: line, column: 0)))
            let origin = editor.absoluteFrame.origin
            anchor = CGPoint(x: origin.x + 4, y: origin.y + row.maxY + 2)
        }
        let popup = BreakpointPopup(renderer: renderer, fileName: url.lastPathComponent, breakpoint: breakpoint,
                                    anchor: anchor, palette: ChillPalette.of(appearance))
        popup.onApply = { [weak self] edited in self?.setBreakpoint(url: url, line: line, breakpoint: edited) }
        popup.onRemove = { [weak self] in
            self?.setBreakpoint(url: url, line: line, breakpoint: nil)
            self?.dismissBreakpointPopup()
        }
        popup.onDismiss = { [weak self] in self?.dismissBreakpointPopup() }
        breakpointPopup = popup
        root.addChild(popup)
        root.setNeedsLayout()
        input.becomeFirstResponder(popup.conditionField)
    }

    private func dismissBreakpointPopup() {
        guard let popup = breakpointPopup else { return }
        breakpointPopup = nil
        popup.removeFromParent()
        root.setNeedsLayout()
        if let id = displayedID { documents[id].map { input.becomeFirstResponder($0.editor) } }
    }

    private func setBreakpoint(url: URL, line: Int, breakpoint: SourceBreakpoint?) {
        let key = Self.debugSourceKey(url)
        var entry = breakpointsByPath[key] ?? (url, [:])
        entry.lines[line] = breakpoint
        breakpointsByPath[key] = entry.lines.isEmpty ? nil : entry
        for (id, document) in documents where Self.debugSourceKey(document.saved.url) == key { showBreakpoints(in: id) }
        markSessionDirty()
        debugController.setBreakpoints(url, Array(entry.lines.values))
    }

    func startDebugging() {
        refreshRunConfigurations()
        guard let config = selectedRunConfiguration, DebugPreparation.supports(config) else {
            notifications.post(kind: .info, title: L("Select a runnable configuration"),
                               message: L("Select a Python, Swift, CMake, .NET, Gradle, Android or macOS Xcode application."),
                               actions: [.init(title: L("Dismiss")) {}])
            return
        }
        debugOnceSaved { [weak self] in self?.beginDebugging(config) }
    }

    private func debugOnceSaved(_ start: @escaping () -> Void) {
        if settings.saveBeforeRun { for (id, document) in documents where document.isDirty { save(id, automatic: true) } }
        if saving.isEmpty { start() } else { debugAfterSaving = start }
    }

    /// Debugs the test itself where its test tool allows that, else the selected run configuration.
    private func debugGutterTest(_ symbol: DetectedTestSymbol) {
        let isPython = displayedID.flatMap { documents[$0] }?.saved.url.pathExtension.lowercased() == "py"
        guard isPython, let target = testsPane.availableTargets.first(where: DebugPreparation.supports) else { return startDebugging() }
        debugOnceSaved { [weak self] in
            guard let self else { return }
            showDebugging(symbol.name)
            debugController.start(breakpoints: breakpoints) { try DebugPreparation.prepareTest(symbol.filter, in: target) }
        }
    }

    private var breakpoints: [(URL, [SourceBreakpoint])] { breakpointsByPath.values.map { ($0.url, Array($0.lines.values)) } }

    /// Makes the Debug window ready for a new program.
    private func showDebugging(_ name: String) {
        if runPane.isRunning { stopRun() }
        debugPane.title = L("Debug: \(name)")
        debugPane.console.clear()
        debugPane.clearState()
        debugPane.isActive = true
        debugPane.isPaused = false
        runToolbarGroup.isRunning = true
        if settings.showDebugPanelOnStart && (!bottomVisible || bottomHost.tool != .debug) { showBottomTool(.debug) }
    }

    private func beginDebugging(_ config: RunConfiguration) {
        showDebugging(config.name)
        if config.kind != .python { debugPane.console.appendOutput(L("Preparing \(config.name)…\n")) }
        if config.kind == .android {
            let deviceID = selectedAndroidDevice?.id ?? androidDeviceID, hidden = settings.showAndroidInIDE
            showAndroidScreenForRun()
            debugController.start(breakpoints: breakpoints) { DebugLaunch(android: config, deviceID: deviceID, hidesEmulator: hidden) }
        } else {
            debugController.start(breakpoints: breakpoints) { try DebugPreparation.prepare(config) }
        }
    }

    private func stopDebugging() {
        debugAfterSaving = nil
        debugController.stop()
        handle(.ended(L("Debug session stopped")))
    }

    private func handle(_ event: DebugController.Event) {
        switch event {
        case .started:
            debugPane.console.appendOutput(L("Debugger attached.\n"))
        case .stopped(_, let reason):
            if let temporary = runToCursorBreakpoint {
                runToCursorBreakpoint = nil
                setBreakpoint(url: temporary.url, line: temporary.line, breakpoint: nil)
            }
            debugPane.isPaused = true
            status.setMessage(L("Paused: \(reason)"))
            debugController.loadFrames()
        case .frames(let frames):
            debugPane.setFrames(frames)
            if let top = frames.first(where: { $0.url != nil }) { showFrame(top) }
        case .variables(let parent, let items):
            debugPane.setVariables(items, parent: parent)
            if parent == nil {
                debugInline.receiveVariables(items)
                debugValueInspector.onStopped()
                debugPane.refreshWatches(using: debugController)
            }
        case .continued:
            guard debugPane.isPaused else { return }
            debugPane.isPaused = false
            debugPane.clearState()
            debugInline.clear(preserveHistory: true)
            debugValueInspector.onContinued()
            setExecutionLocation(nil)
            status.setMessage(L("Running"))
        case .launched(let app, let device):
            status.setMessage(L("\(app) is running on \(device)"))
            logcatPane.appLaunched(app)
            readAndroidDevices()
        case .output(let text):
            debugPane.console.appendOutput(text)
        case .ended(let message):
            debugPane.isActive = false
            debugPane.isPaused = false
            runToolbarGroup.isRunning = false
            debugInline.clear(preserveHistory: false)
            debugValueInspector.onEnded()
            setExecutionLocation(nil)
            debugPane.clearState()
            status.setMessage(message)
            debugPane.console.appendOutput("\n\(message)\n")
            bottomPanel.recordLog(message)
        }
    }

    private func showFrame(_ frame: DebugStackFrame) {
        guard let url = frame.url else { return }
        let key = Self.debugSourceKey(url)
        debugInline.selectFrame(sourceKey: key, frameName: frame.name)
        setExecutionLocation((key, frame.line))
        reveal(url, line: frame.line, column: 0, length: 0)
        debugController.loadVariables(frame: frame.id)
    }

    private func setExecutionLocation(_ location: (key: String, line: Int)?) {
        executionLocation = location
        for document in documents.values {
            let key = Self.debugSourceKey(document.saved.url)
            document.editor.executionLine = key == location?.key ? location?.line : nil
        }
    }

    // MARK: - Run

    private func refreshRunConfigurations() {
        guard let folder else {
            customRunConfigurations = []
            runConfigurations = []
            runToolbarGroup.targetName = L("Run")
            updateDevicePicker()
            return
        }
        let active = displayedID.flatMap { documents[$0]?.saved.url ?? pdfPanes[$0]?.url }
        let dotnetProjects = fileIndex?.entries.filter { $0.name.hasSuffix(".csproj") }.map(\.relativePath)
        customRunConfigurations = CustomRunConfigurations.load(in: folder)
        let detected = RunConfigurations.detect(in: folder, activeFile: active, swiftExecutables: swiftProducts,
                                                dotnetProjects: dotnetProjects,
                                                packageManifests: fileIndex?.entries.filter { $0.name == "package.json" }.map(\.relativePath)) + xcodeConfigurations
        let all = RunConfigurations.merge(android: androidConfigurations, detected: detected, in: folder)
            + nestedProjects.flatMap { $0.runConfigurations(activeFile: active) }
        runConfigurations = CustomRunConfigurations.merge(custom: customRunConfigurations, detected: all, in: folder)
        if let awaited = awaitedRunName, runConfigurations.contains(where: { $0.name == awaited }) { selectRun(awaited) }
        if selectedRunName == nil || !runConfigurations.contains(where: { $0.name == selectedRunName }) {
            selectedRunName = runConfigurations.first?.name
        }
        runToolbarGroup.targetName = selectedRunName ?? L("No configuration")
        updateDevicePicker()
    }

    private func selectRun(_ name: String) {
        awaitedRunName = nil
        selectedRunName = name
        runToolbarGroup.targetName = name
        updateDevicePicker()
    }

    private var selectedRunConfiguration: RunConfiguration? {
        runConfigurations.first { $0.name == selectedRunName } ?? runConfigurations.first
    }

    func toggleRunMenu() {
        if dropdownOverlay != nil {
            dismissDropdown()
            return
        }
        refreshRunConfigurations()
        var items: [DropdownMenuOverlay.Item] = runConfigurations.map { config in
            .action(icon: config.name == selectedRunName ? .check : .play, title: config.name) { [weak self] in
                self?.selectRun(config.name)
            }
        }
        if items.isEmpty {
            items.append(.action(icon: .info, title: L("No run configurations for this folder"), enabled: false) {})
        }
        if folder != nil {
            items.append(.separator)
            items.append(.action(icon: .pencil, title: L("Edit Configurations…")) { [weak self] in
                self?.presentRunConfigurations(adding: false)
            })
            items.append(.action(icon: .plus, title: L("Add Configuration…")) { [weak self] in
                self?.presentRunConfigurations(adding: true)
            })
        }
        // Wide enough for the longest configuration name, within the window.
        let width = DropdownMenuOverlay.fittingWidth(renderer: renderer, items: items, minimum: 280,
                                                     maximum: max(280, min(640, root.bounds.width - 16)))
        let anchor = CGPoint(x: min(runToolbarGroup.absoluteFrame.minX, root.bounds.width - width - 8),
                             y: topBar.absoluteFrame.maxY + 2)
        presentDropdown(anchor: anchor, width: width, items: items, chevron: runToolbarGroup.configChevron)
    }

    /// Opens Run/Debug Configurations on the selected configuration; `adding` also opens the
    /// list of configuration types.
    func presentRunConfigurations(adding: Bool) {
        dismissDropdown()
        guard runConfigOverlay == nil, let folder else { return }
        let entries = fileIndex?.entries ?? []
        let active = displayedID.flatMap { documents[$0]?.saved.url ?? pdfPanes[$0]?.url }
        let context = RunConfigurationContext(
            root: folder,
            dotnetProjects: entries.filter { $0.name.hasSuffix(".csproj") }.map(\.relativePath).sorted(),
            packageFiles: entries.filter { $0.name == "package.json" && !$0.relativePath.contains("node_modules/") }
                .map(\.relativePath).sorted { $0.count < $1.count },
            swiftProducts: swiftProducts ?? [],
            activePython: active.flatMap { $0.pathExtension == "py" ? WorkspacePaths.relative($0, to: folder) : nil })
        let stored = CustomRunConfigurations.load(in: folder)
        let overlay = RunConfigurationOverlay(renderer: renderer, context: context, configurations: stored,
                                              selected: selectedRunConfiguration?.customID)
        overlay.onApply = { [weak self] configs in self?.saveCustomRunConfigurations(configs) }
        overlay.onRun = { [weak self] config in
            guard let self else { return }
            self.dismissRunConfigurationEditor()
            self.selectRun(config.name)
            self.runSelected()
        }
        overlay.onDismiss = { [weak self] in self?.dismissRunConfigurationEditor() }
        overlay.presentMenu = { [weak self] point, width, items in self?.presentDropdown(anchor: point, width: width, items: items) }
        runConfigOverlay = overlay
        root.addChild(overlay)
        root.setNeedsLayout()
        if let field = overlay.firstField { input.becomeFirstResponder(field) }
        if adding {
            // The + button needs its place before the type menu can open below it.
            overlay.frame = root.bounds
            overlay.layout()
            overlay.beginAdding()
        }
    }

    func dismissRunConfigurationEditor() {
        runConfigOverlay?.removeFromParent()
        runConfigOverlay = nil
        root.setNeedsLayout()
        if let id = displayedID { documents[id].map { input.becomeFirstResponder($0.editor) } }
    }

    private func saveCustomRunConfigurations(_ configs: [CustomRunConfiguration]) {
        guard let folder else { return }
        do {
            try CustomRunConfigurations.save(configs, in: folder)
            refreshRunConfigurations()
            bottomPanel.recordLog(L("Saved \(configs.count) run configuration\(configs.count == 1 ? "" : "s")"))
        } catch {
            notifications.post(kind: .error, title: L("Could not save run configurations"),
                               message: error.localizedDescription, actions: [.init(title: L("Dismiss")) {}])
        }
    }

    /// Saves edited files, then runs the selected configuration.
    func runSelected() {
        refreshRunConfigurations()
        guard let config = selectedRunConfiguration else {
            notifications.post(kind: .info, title: L("Nothing to run"),
                               message: L("Open a Swift package, .NET, Gradle or CMake project, or a Python script."),
                               actions: [.init(title: L("Dismiss")) {}])
            return
        }
        if settings.saveBeforeRun { for (id, document) in documents where document.isDirty { save(id, automatic: true) } }
        if saving.isEmpty { start(config) } else { runAfterSaving = config }
        root.requestAnimationTick()
    }

    private func start(_ config: RunConfiguration) {
        if debugController.isActive { stopDebugging() }
        if !bottomVisible || bottomHost.tool != .run { showBottomTool(.run) }
        preparingRun = nil
        // The app itself stays open: installing the new build replaces it.
        androidRun?.stop(closingApp: config.kind != .android)
        androidRun = nil
        runPane.title = L("Run: \(config.name)")
        runPane.isRunning = true
        runToolbarGroup.isRunning = true
        if config.kind == .android {
            startAndroid(config)
        } else if (config.kind == .cmake && DebugPreparation.supports(config)) || config.kind == .xcodeRun {
            runPane.terminal.clear()
            runPane.terminal.appendOutput(L("Building \(config.directory.lastPathComponent)…\n"))
            let id = UUID()
            preparingRun = (id, config)
            io.prepareRun(config, id: id)
        } else {
            runPane.terminal.run(config.terminalCommandLine, in: config.directory, clearing: settings.clearRunConsole)
        }
        input.becomeFirstResponder(runPane.terminal)
        bottomPanel.recordLog(L("Started \(config.commandLine)"))
    }

    func stopRun() {
        preparingRun = nil
        if let run = androidRun {
            run.stop()
            androidRun = nil
            runPane.terminal.appendOutput(L("\n\u{1B}[90mStopped by user\u{1B}[0m\n"))
        }
        runPane.terminal.stop()
        runPane.isRunning = false
        runToolbarGroup.isRunning = false
    }

    // MARK: - Android

    /// The Gradle project whose `local.properties` may name an SDK.
    private var androidProject: URL? {
        selectedRunConfiguration.flatMap { $0.kind == .android ? $0.directory : nil } ?? androidConfigurations.first?.directory
    }

    private var androidSDK: AndroidSDK? { AndroidSDK.locate(project: androidProject) }

    private func connectDatabasePane() {
        let pane = rightPanel.databasePane
        pane.onChooseFile = { [weak self] create, done in
            guard let self else { return }
            if !create {
                if let path = self.context.pickFile() { done(path) }
            } else {
                let base = self.folder ?? FileManager.default.homeDirectoryForCurrentUser
                let suggested = WorkspacePaths.display(base.appendingPathComponent("database.sqlite"))
                self.promptText(title: L("Create SQLite file"), initial: suggested, hint: L("Enter to choose")) { path in
                    done(path)
                }
            }
        }
        database.openTab = { [weak self] id, title, _ in
            guard let self else { return }
            self.setChatMode(false)
            self.databaseTabTitles[id] = title
            let iconTex = ChillIcons.shared.uiGlyph("tool-terminal")
            self.tabs.openTab(EditorTabItem(id: id, title: title, icon: .terminal, iconTexture: iconTex))
        }
        database.closeTab = { [weak self] id in
            self?.tabs.closeTab(id: id)
        }
        database.notify = { [weak self] in self?.status.setMessage($0) }
        database.pickFile = { [weak self] in self?.context.pickFile() }
        database.showMenu = { [weak self] point, width, items in
            guard let self else { return }
            let clamped = CGPoint(x: max(8, min(point.x, self.root.bounds.width - width - 8)), y: point.y)
            self.presentDropdown(anchor: clamped, width: width, items: items)
        }
        database.askAI = { [weak self] draft in
            guard let self else { return }
            self.revealAI()
            if self.rightPanel.aiPane.prepareDatabasePrompt(draft) {
                self.input.becomeFirstResponder(self.rightPanel.aiPane.promptField)
            } else {
                self.status.setMessage(L("Finish the current AI response first."))
            }
        }
        database.copy = { [weak self] text in
            self?.input.platform.clipboardString = text
            self?.status.setMessage(L("Copied"))
        }
        database.export = { [weak self] name, data, done in
            guard let self else { return }
            let base = self.folder ?? FileManager.default.homeDirectoryForCurrentUser
            let suggested = WorkspacePaths.display(base.appendingPathComponent(name))
            self.promptText(title: L("Save file"), initial: suggested, hint: L("Enter to save")) { [weak self] path in
                guard let self else { return }
                let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                let url = URL(fileURLWithPath: trimmed, relativeTo: base).standardizedFileURL
                do {
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: url, options: .atomic)
                    self.status.setMessage(L("Saved \(url.lastPathComponent)"))
                    done()
                } catch {
                    self.status.setMessage(error.localizedDescription)
                }
            }
        }
        database.focus = { [weak self] editor in
            self?.input.becomeFirstResponder(editor)
        }
    }

    private func promptText(title: String, initial: String, hint: String, allowsEmpty: Bool = false, onSubmit: @escaping (String) -> Void) {
        let overlay = TextPromptOverlay(renderer: renderer, title: title, placeholder: initial, hint: hint, allowsEmpty: allowsEmpty,
                                        onSubmit: { [weak self] value in
                                            self?.dismissPrompt()
                                            onSubmit(value)
                                        }, onDismiss: { [weak self] in self?.dismissPrompt() })
        overlay.field.text = initial
        promptOverlay = overlay
        root.addChild(overlay)
        root.setNeedsLayout()
        input.becomeFirstResponder(overlay.field)
    }

    private func connectAndroidPane() {
        let pane = rightPanel.androidPane
        pane.graphics = context.renderer.device
        pane.wake = { [weak context] in context?.wakeFromBackground() }
        pane.onSelectDevice = { [weak self] x, y in self?.toggleDeviceMenu(at: CGPoint(x: x, y: y)) }
        pane.onDevicesChanged = { [weak self] in self?.readAndroidDevices() }
        pane.onMessage = { [weak self] in self?.status.setMessage($0) }
        pane.pickFile = { [weak self] in self?.context.pickFile() }
        pane.pickFolder = { [weak self] in self?.context.pickFolder() }
        if context.canOpenWindows { pane.openWindow = { [weak self] in self?.context.openWindow($0, $1) } }
        logcatPane.wake = { [weak context] in context?.wakeFromBackground() }
        logcatPane.onCollapse = { [weak self] in self?.setBottomPanel(visible: false) }
        logcatPane.onMenu = { [weak self] in self?.presentPaneMenu(at: $0, $1) }
        pane.onMenu = { [weak self] in self?.presentPaneMenu(at: $0, $1) }
        pane.onConfirm = { [weak self] title, message, action, handler in
            self?.notifications.post(kind: .warning, title: title, message: message,
                                     actions: [.init(title: action, handler: handler), .init(title: L("Cancel")) {}])
        }
        pane.onAskName = { [weak self] title, handler in
            guard let self else { return }
            let overlay = TextPromptOverlay(renderer: self.renderer, title: title, placeholder: L("Folder name"), hint: L("Enter to create"),
                                            onSubmit: { [weak self] name in
                                                self?.dismissPrompt()
                                                handler(name)
                                            }, onDismiss: { [weak self] in self?.dismissPrompt() })
            self.promptOverlay = overlay
            self.root.addChild(overlay)
            self.root.setNeedsLayout()
            self.input.becomeFirstResponder(overlay.field)
        }
    }

    private func presentPaneMenu(at point: CGPoint, _ items: [DropdownMenuOverlay.Item]) {
        let width = DropdownMenuOverlay.fittingWidth(renderer: renderer, items: items, minimum: 200, maximum: 420)
        presentDropdown(anchor: CGPoint(x: max(8, min(point.x, root.bounds.width - width - 8)), y: point.y), width: width, items: items)
    }

    /// Tells Logcat whether it is visible: it wakes the window only then.
    private func showLogcat() {
        let isShown = bottomVisible && bottomHost.tool == .logcat
        guard isShown != logcatPane.isShown else { return }
        if isShown {
            logcatPane.sdk = androidSDK
            updateLogcat()
            if !androidDevicesRead { readAndroidDevices() }
        }
        logcatPane.isShown = isShown
    }

    private func updateLogcat() {
        let config = selectedRunConfiguration.flatMap { $0.kind == .android ? $0 : nil } ?? androidConfigurations.first
        logcatPane.setConfiguration(config)
        logcatPane.setDevice(selectedAndroidDevice)
    }

    /// Tells the Android panel whether it is visible: it reads the device's screen only then.
    private func showAndroidPane() {
        let pane = rightPanel.androidPane
        let isShown = rightVisible && rightPanel.tool == .android
        guard isShown != pane.isShown else { return }
        if isShown {
            pane.sdk = androidSDK
            pane.setDevice(selectedAndroidDevice, isKnown: androidDevicesRead)
            if !androidDevicesRead { readAndroidDevices() }
        }
        pane.isShown = isShown
    }

    private func readAndroidDevices() {
        io.readAndroidDevices(project: androidProject)
    }

    private var selectedAndroidDevice: AndroidDevice? {
        AndroidDevice.choose(androidDeviceID, from: androidDevices ?? [])
    }

    private func updateDevicePicker() {
        rightPanel.androidPane.setDevice(selectedAndroidDevice, isKnown: androidDevicesRead)
        updateLogcat()
        guard selectedRunConfiguration?.kind == .android else {
            runToolbarGroup.device = nil
            return
        }
        if let device = selectedAndroidDevice {
            runToolbarGroup.device = (device.title, device.state == .ready)
        } else {
            runToolbarGroup.device = (androidDevicesRead ? L("No devices") : L("Devices…"), false)
        }
    }

    func toggleDeviceMenu(at anchor: CGPoint? = nil) {
        if dropdownOverlay != nil {
            dismissDropdown()
            return
        }
        deviceMenuAnchor = anchor
        presentDeviceMenu()
        // Phones come and go: the open menu is filled again when the fresh list arrives.
        readAndroidDevices()
    }

    private func presentDeviceMenu() {
        let chosen = selectedAndroidDevice?.id
        var items: [DropdownMenuOverlay.Item] = (androidDevices ?? []).map { device in
            let note = switch device.state {
            case .ready: L("Connected")
            case .off: L("Starts with the app")
            case .unauthorized: L("Allow USB debugging")
            case .offline: L("Offline")
            }
            return .action(icon: device.id == chosen ? .check : .play, title: device.title, shortcut: note,
                           enabled: device.isUsable || device.avd != nil) { [weak self] in
                self?.androidDeviceID = device.id
                self?.updateDevicePicker()
                self?.markSessionDirty()
            }
        }
        if !androidDevicesRead {
            items.append(.action(icon: .info, title: L("Looking for devices…"), enabled: false) {})
        } else if androidDevices == nil {
            items.append(.action(icon: .warning, title: L("Android SDK not found: open Settings → SDKs")) { [weak self] in self?.presentSettings() })
        } else if items.isEmpty {
            items.append(.action(icon: .info, title: L("Connect a phone or create a virtual device"), enabled: false) {})
        }
        if androidSDK != nil {
            items.append(.separator)
            items.append(.action(title: L("Show Logcat")) { [weak self] in
                guard let self, !(self.bottomVisible && self.bottomHost.tool == .logcat) else { return }
                self.showBottomTool(.logcat)
            })
        }
        if let device = selectedAndroidDevice, device.avd != nil, device.state == .ready, let sdk = androidSDK {
            items.append(.action(icon: .stop, title: L("Turn Off \(device.title)")) { [weak self] in
                self?.rightPanel.androidPane.disconnect()
                DispatchQueue.global(qos: .userInitiated).async { AndroidEmulator.stop(device, sdk: sdk) }
            })
        }
        let width = DropdownMenuOverlay.fittingWidth(renderer: renderer, items: items, minimum: 260,
                                                     maximum: max(260, min(560, root.bounds.width - 16)))
        let anchor = deviceMenuAnchor ?? CGPoint(x: runToolbarGroup.deviceMenuAnchor, y: topBar.absoluteFrame.maxY + 2)
        presentDropdown(anchor: CGPoint(x: min(anchor.x, root.bounds.width - width - 8), y: anchor.y), width: width, items: items)
        showsDeviceMenu = true
    }

    private func showAndroidScreenForRun() {
        guard settings.showAndroidInIDE else { return }
        // A screen in its own window is there already.
        if !rightPanel.androidPane.isDetached {
            if !(rightVisible && rightPanel.tool == .android) { showRightTool(.android) }
            rightPanel.androidPane.show(.screen)
        }
        rightPanel.androidPane.connect()
    }

    private func startAndroid(_ config: RunConfiguration) {
        if settings.clearRunConsole { runPane.terminal.clear() } else { runPane.terminal.stop() }
        let id = androidEvents.begin()
        let inIDE = settings.showAndroidInIDE
        showAndroidScreenForRun()
        let run = AndroidRun(config, deviceID: selectedAndroidDevice?.id ?? androidDeviceID, hidesEmulator: inIDE) { [androidEvents, weak context] event in
            androidEvents.post(event, from: id)
            context?.wakeFromBackground()
        }
        androidRun = run
        run.start()
    }

    private func drainAndroidRun() {
        let events = androidEvents.take()
        guard !events.isEmpty, androidRun != nil else { return }
        var text = ""
        for event in events {
            switch event {
            case .output(let part): text += part
            case .launched(let app, let device):
                status.setMessage(L("\(app) is running on \(device)"))
                logcatPane.appLaunched(app)
                readAndroidDevices()
            case .debuggable: break
            case .ended(let failure):
                if let failure {
                    text += "\n\u{1B}[31m\(failure)\u{1B}[0m\n"
                    status.setMessage(L("Android run failed"))
                }
                androidRun = nil
                runPane.isRunning = false
                runToolbarGroup.isRunning = false
                bottomPanel.recordLog("\(runPane.title) \(failure == nil ? "ended" : "failed")")
                readAndroidDevices()
            }
        }
        if !text.isEmpty { runPane.terminal.appendOutput(text) }
    }

    // MARK: - NuGet

    private func reloadCSharpAnalysis() {
        usageLenses.reset()
        let files = documents.filter { $0.value.saved.url.pathExtension.lowercased() == "cs" }
        guard !files.isEmpty else { return }
        for id in files.keys {
            languageServices.close(id: id)
            analyzedDocuments.remove(id)
        }
        languageServices.stopUnused()
        for (id, document) in files {
            let url = document.saved.url
            diagnosticsByPath[WorkspacePaths.display(url).lowercased()] = nil
            if languageServices.open(id: id, url: url, text: document.text,
                                     root: folder ?? url.deletingLastPathComponent()) {
                analyzedDocuments.insert(id)
            }
            applyMarkers(to: id)
        }
        refreshProblems()
    }

    private func runNuGet(_ action: WorkspaceIO.NuGetAction, project: URL) {
        guard let folder,
              WorkspacePaths.relative(project.resolvingSymlinksInPath(), to: folder.resolvingSymlinksInPath()) != nil else { return }
        if action.mutatesProject && documents.values.contains(where: { document in
            document.isDirty && (document.saved.url == project || document.saved.url.lastPathComponent == "Directory.Packages.props")
        }) {
            notifications.post(kind: .warning, title: L("Save package files first"),
                               message: L("Save the project or central versions file before editing package references."),
                               actions: [.init(title: L("Dismiss")) {}])
            return
        }
        let id = packagesPane.begin(action)
        io.nuget(action, in: project, id: id)
    }

    // MARK: - Tests

    private func runGutterTest(_ symbol: DetectedTestSymbol) {
        guard let target = testsPane.activeTarget ?? testsPane.availableTargets.first else {
            status.setMessage(L("No test target detected in this workspace"))
            return
        }
        if !bottomVisible || bottomHost.tool != .tests { showBottomTool(.tests) }
        runTests(.runFilter(symbol.filter), on: target)
    }

    private func runTests(_ action: TestAction, on target: TestTarget) {
        guard target.directory == folder, isSaved(for: target) else { return }
        let id = testsPane.begin(action, target: target)
        io.runTests(action, on: target, id: id, history: testHistory(of: target.directory))
    }

    private func showTestResults() {
        testGutter.updateResults(testsPane.allResults)
        showCoverage()
        for shown in [displayedID, editorArea.otherID].compactMap(\.self) { applyMarkers(to: shown) }
    }

    /// It keeps copies of the code like the local history, so one setting turns both off. A demo run leaves the user's own alone.
    private func testHistory(of project: URL) -> TestHistory? {
        guard settings.localHistoryEnabled else { return nil }
        guard Preferences.isReadOnly else { return .of(project) }
        return .of(project, in: FileManager.default.temporaryDirectory.appendingPathComponent("ChillItTestHistory", isDirectory: true))
    }

    /// The files that changed between the last good run of a test and its first failure; one file opens right away.
    private func showTestChange(_ change: TestHistory.Change, in target: TestTarget, at point: CGPoint) {
        showFiles(change.files, from: .testRun(change.passed, target.directory), at: point)
    }

    /// A list of changed files that opens their diffs; one file opens right away.
    private func showFiles(_ files: [FileDiff], from source: DiffSource, at point: CGPoint) {
        let open = { [weak self] (file: FileDiff) in
            guard let self else { return }
            setChatMode(false)
            showDiff(file.diff, for: file.path, from: source)
        }
        if files.count == 1 { return open(files[0]) }
        let items = files.map { file in
            DropdownMenuOverlay.Item.action(icon: .file, title: file.path, shortcut: "+\(file.added) −\(file.removed)") { open(file) }
        }
        let width = DropdownMenuOverlay.fittingWidth(renderer: renderer, items: items, minimum: 240, maximum: max(240, min(560, root.bounds.width - 16)))
        presentDropdown(anchor: point, width: width, items: items)
    }

    /// False, with a notification, when tests would read other files than the editor shows.
    private func isSaved(for target: TestTarget) -> Bool {
        guard documents.values.contains(where: {
            $0.isDirty && WorkspacePaths.relative($0.saved.url, to: target.directory) != nil
        }) else { return true }
        notifications.post(kind: .warning, title: L("Save files before testing"),
                           message: L("The test runner reads files from disk."),
                           actions: [.init(title: L("Dismiss")) {}])
        return false
    }

    /// Gives a failed test to the agent. Without leave to run programs it can only read the code, so that is asked first.
    private func findCause(of test: TestCaseResult, in target: TestTarget) {
        guard target.directory == folder, isSaved(for: target) else { return }
        let start = { [weak self] in
            guard let self else { return }
            revealAI()
            rightPanel.aiPane.runAgent(TestInvestigation.prompt(for: test, in: target, change: testsPane.change(of: test)), inNewChat: true)
        }
        letAgentRunPrograms([L("It runs the test and looks at its values in the debugger.")], otherwise: L("Only Read the Code"), then: start)
    }

    /// Asks once for the leave to run programs; `then` goes on with it or without.
    private func letAgentRunPrograms(_ reasons: [String], otherwise: String, then start: @escaping () -> Void) {
        guard !settings.ai.agentAllowProcesses else { return start() }
        ask(L("Let the agent run programs?"),
            items: reasons + [L("The Programs button below the prompt turns this off again.")],
            confirm: (L("Allow"), { [weak self] in
                guard let self else { return }
                var updated = settings
                updated.ai.agentAllowProcesses = true
                updateSettings(updated)
                start()
            }), discard: (otherwise, start))
    }

    private func openTestSource(_ location: TestSourceLocation, in target: TestTarget) {
        let path = location.path.replacingOccurrences(of: "\\", with: "/")
        let isAbsolute = path.hasPrefix("/") || path.dropFirst().first == ":"
        let url = (isAbsolute ? URL(fileURLWithPath: path) : target.directory.appendingPathComponent(path))
            .standardizedFileURL
        let files = FileManager.default
        if files.fileExists(atPath: url.path) {
            reveal(url, line: max(0, location.line - 1), column: 0, length: 0)
            return
        }
        let matches = fileIndex?.entries.filter { $0.relativePath == path || $0.relativePath.hasSuffix("/" + path) }
        if let matches, matches.count == 1, let match = matches.first, files.fileExists(atPath: match.url.path) {
            reveal(match.url, line: max(0, location.line - 1), column: 0, length: 0)
        } else {
            status.setMessage(L("Could not locate \(location.path)"))
        }
    }

    // MARK: - Language services

    private func handle(_ event: LanguageServices.Event) {
        switch event {
        case .refreshCounts(let id):
            if id == displayedID {
                usageLenses.reset()
                inlayHints.invalidate()
            }
        case .usageCount(let request, let locations):
            usageLenses.receive(request, locations: locations)
        case .semantic(let id, let tokens):
            guard let doc = documents[id] else { return }
            doc.editor.highlighter = ChillHighlighter.make(for: SourceLanguage(fileName: doc.saved.url.lastPathComponent),
                                                           semantic: tokens)
        case .diagnostics(let url, let items):
            let key = WorkspacePaths.display(url).lowercased()
            if items.isEmpty { diagnosticsByPath[key] = nil } else { diagnosticsByPath[key] = (url, items) }
            for (id, document) in documents where WorkspacePaths.display(document.saved.url).lowercased() == key {
                applyMarkers(to: id)
            }
            refreshProblems()
        case .completion(let request, let items):
            guard request == completionRequest else { return }
            completionItems = items
            refilterCompletion()
        case .completionEdits(let request, let edits):
            guard let pending = pendingImport, pending.request == request else { return }
            pendingImport = nil
            // The edits are for the text above the completed line; it must still be the same.
            guard let editor = documents[pending.id]?.editor, editor.lines.starts(with: pending.linesAbove) else { return }
            applyCompletionEdits(edits, in: editor)
        case .definition(let request, let target):
            if quickDocumentation.receiveDefinition(request, target) { return }
            guard request == definitionRequest else { return }
            definitionRequest = nil
            let location: LSPLocation
            switch target {
            case .metadata(let source): return showMetadata(source)
            case .unavailable(let message): return status.setMessage(message)
            case .files(let locations):
                guard let first = locations.first else { return status.setMessage(L("No declaration found")) }
                location = first
            }
            // LSP columns are UTF-16: convert with the line when the file is open.
            var column = location.character
            let key = WorkspacePaths.display(location.url).lowercased()
            if let document = documents.values.first(where: { WorkspacePaths.display($0.saved.url).lowercased() == key }),
               document.editor.lines.indices.contains(location.line) {
                column = LSPText.column(ofUTF16Offset: location.character, in: document.editor.lines[location.line])
            }
            reveal(location.url, line: location.line, column: column, length: 0)
        case .references(let request, let locations):
            guard request == referencesRequest else { return }
            referencesRequest = nil
            showReferences(locations)
        case .formatting(let request, let edits):
            guard request == formattingRequest?.request else { return }
            applyFormatting(edits)
        case .hierarchy(let request, let items):
            guard let node = hierarchyRequests.removeValue(forKey: request) else { return }
            if node == nil, items.isEmpty {
                status.setMessage(L("Nothing has a hierarchy here"))
            } else if node == nil {
                hierarchyPane.start(items)
                if !(bottomVisible && bottomHost.tool == .hierarchy) { showBottomTool(.hierarchy) }
            } else if let node { hierarchyPane.add(items, under: node) }
        case .fileRename(let request, let edit):
            guard let pending = fileRename, pending.request == request else { return }
            fileRename = nil
            finishRename(pending.old, to: pending.name, edit: edit)
        case .rename(let request, let result):
            guard let pending = renameRequest, pending.request == request else { return }
            renameRequest = nil
            applyRename(result, oldName: pending.oldName, newName: pending.newName)
        case .signatureHelp(let request, let help):
            guard let pending = signatureRequest, pending.request == request else { return }
            showSignatureHelp(help, anchor: pending.anchor)
        case .workspaceSymbols(let request, let symbols):
            guard request == workspaceSymbolRequest else { return }
            addWorkspaceSymbols(symbols)
        case .hover(let request, let text):
            _ = quickDocumentation.receiveHover(request, text)
        case .symbols(let request, let symbols):
            if usageLenses.receive(request, symbols: symbols) { return }
            if stickyScroll.receive(request, symbols: symbols) { return }
            if minimapController.receive(request, symbols: symbols) { return }
            guard let pending = symbolsRequest, pending.request == request else { return }
            symbolsRequest = nil
            guard !symbols.isEmpty else {
                status.setMessage(L("No symbols in this file"))
                return
            }
            fileSymbols = symbols
            symbolsDocumentID = pending.id
            presentSearchEverywhere(.structure)
            searchOverlay?.field.text = ""
            showSymbols(filter: "")
        case .inlayHints(let request, let hints):
            inlayHints.receive(request, hints: hints)
        case .selectionRanges(let request, let ranges):
            structuralSelection.receive(request, ranges: ranges)
        case .codeActions(let request, let actions):
            guard let pending = codeActionsRequest, pending.request == request else { return }
            codeActionsRequest = nil
            presentCodeActions(actions, id: pending.id, anchor: pending.anchor)
        case .resolvedAction(let request, let action):
            guard let pending = resolveRequest, pending.request == request else { return }
            resolveRequest = nil
            if action.needsResolve {
                status.setMessage(L("The language server did not provide this action"))
            } else {
                perform(action, id: pending.id)
            }
        case .commandFailed(let error):
            notifications.post(kind: .error, title: L("Action failed"), message: error.message,
                               actions: [.init(title: L("Dismiss")) {}])
        case .applyEdit(let edit):
            apply(edit, title: L("Edit"))
        case .serverLog(let message):
            bottomPanel.recordLog(message)
        }
    }

    private func markers(for id: String) -> [EditorMarker] {
        guard let document = documents[id],
              let entry = diagnosticsByPath[WorkspacePaths.display(document.saved.url).lowercased()] else { return [] }
        let lines = document.editor.lines
        return entry.items.compactMap { item in
            guard lines.indices.contains(item.line) else { return nil }
            let text = lines[item.line]
            let start = LSPText.column(ofUTF16Offset: item.startCharacter, in: text)
            let end = item.endLine == item.line ? LSPText.column(ofUTF16Offset: item.endCharacter, in: text) : text.count
            let severity: EditorMarker.Severity = switch item.severity {
            case .error: .error
            case .warning: .warning
            case .information, .hint: .info
            }
            return EditorMarker(line: item.line, startColumn: start, endColumn: max(end, start + 1),
                                severity: severity, message: item.message)
        }
    }

    /// Colors the line numbers by what the tests ran. An edited file loses the colors: its lines have moved.
    private func showCoverage() {
        for document in documents.values { showCoverage(in: document) }
    }

    private func showCoverage(in document: OpenDocument) {
        let lines = document.isDirty ? nil : testsPane.coverage?.files[WorkspacePaths.display(document.saved.url)]
        let palette = ChillPalette.of(root.theme)
        document.editor.lineNumberColors = (lines ?? [:]).reduce(into: [:]) { $0[$1.key - 1] = $1.value > 0 ? palette.success : palette.danger }
    }

    private func applyMarkers(to id: String) {
        guard let document = documents[id] else { return }
        let list = markers(for: id) + (id == displayedID ? testGutter.assertionMarkers : [])
        document.editor.markers = settings.showInlineProblems ? list : []
        if id == displayedID {
            editorPane.problemCounts = (list.filter { $0.severity == .error }.count,
                                        list.filter { $0.severity == .warning }.count)
        }
    }

    /// Problems panel: every file's diagnostics, errors first, then by file and line.
    private func refreshProblems() {
        func rank(_ severity: LSPDiagnostic.Severity) -> Int { severity.rawValue }
        var all: [(url: URL, item: LSPDiagnostic)] = []
        for value in diagnosticsByPath.values {
            for item in value.items { all.append((value.url, item)) }
        }
        all.sort {
            (rank($0.item.severity), $0.url.lastPathComponent, $0.item.line)
                < (rank($1.item.severity), $1.url.lastPathComponent, $1.item.line)
        }
        bottomPanel.setDiagnostics(all.map { url, item in
            let severity: BottomToolPanel.Entry.Severity = switch item.severity {
            case .error: .error
            case .warning: .warning
            case .information, .hint: .info
            }
            return .init(severity: severity, message: item.message, timestamp: "\(url.lastPathComponent):\(item.line + 1)",
                         location: (url, item.line, item.startCharacter))
        })
    }

    private func requestCompletion() {
        guard let id = displayedID, let editor = documents[id]?.editor else { return }
        let line = editor.cursorLine
        // The templates do not wait for the server.
        completionItems = []
        let hasTemplates = refilterCompletion()
        completionRequest = languageServices.completion(id: id, line: line, column: editor.cursorColumn,
                                                        lineText: editor.lines[line])
        if completionRequest == nil, !hasTemplates { status.setMessage(L("No language server for this file")) }
        root.requestAnimationTick()
    }

    /// Opens completion after "." and keeps an open popup filtered while typing.
    private func completionAfterEdit(in id: String) {
        guard id == displayedID, let editor = documents[id]?.editor else { return }
        let before = editor.lines[editor.cursorLine].prefix(editor.cursorColumn)
        let language = SourceLanguage(fileName: documents[id]?.saved.url.lastPathComponent ?? "")
        let webTrigger = (language == .html && before.last.map { "<\"' -".contains($0) } == true)
            || ([.css, .scss].contains(language) && before.last.map { ":;- ".contains($0) } == true)
        if before.last == "." || webTrigger {
            requestCompletion()
        } else if completionPopup != nil || completionRequest != nil {
            if let last = before.last, last.isLetter || last.isNumber || last == "_" {
                refilterCompletion()
            } else {
                dismissCompletion()
            }
        }
    }

    /// The identifier being typed before the caret.
    private func completionPrefix() -> (text: String, start: Int)? {
        guard let id = displayedID, let editor = documents[id]?.editor else { return nil }
        let line = Array(editor.lines[editor.cursorLine])
        let end = min(editor.cursorColumn, line.count)
        var start = end
        let language = documents[id].map { SourceLanguage(fileName: $0.saved.url.lastPathComponent) }
        let hyphenated = language == .html || language == .css || language == .scss
        while start > 0, line[start - 1].isLetter || line[start - 1].isNumber || line[start - 1] == "_" || (hyphenated && line[start - 1] == "-") { start -= 1 }
        return (String(line[start..<end]), start)
    }

    @discardableResult private func refilterCompletion() -> Bool {
        guard let prefix = completionPrefix() else { return false }
        let templates = self.templates(startingWith: prefix)
        guard !completionItems.isEmpty || !templates.isEmpty else { return false }
        let needle = prefix.text.lowercased()
        let starts = completionItems.filter { needle.isEmpty || $0.label.lowercased().hasPrefix(needle) }
        let fuzzy = needle.isEmpty ? [] : completionItems.filter {
            !$0.label.lowercased().hasPrefix(needle) && FuzzyMatcher.match(needle, in: $0.label) != nil
        }
        let exact = templates.filter { $0.label == prefix.text }
        let filtered = exact + starts + templates.filter { $0.label != prefix.text } + fuzzy
        guard !filtered.isEmpty else {
            dismissCompletion()
            return false
        }
        if completionPopup == nil, let id = displayedID, let editor = documents[id]?.editor {
            let index = editor.characterIndex(for: CodePosition(line: editor.cursorLine, column: prefix.start))
            let caret = editor.caretRect(for: index)
            let anchor = CGPoint(x: editor.absoluteFrame.minX + caret.minX, y: editor.absoluteFrame.minY + caret.maxY)
            let popup = CompletionPopup(renderer: renderer, anchor: anchor)
            popup.onChoose = { [weak self] item in self?.insertCompletion(item) }
            completionPopup = popup
            root.addChild(popup)
            root.setNeedsLayout()
        }
        completionPopup?.setItems(Array(filtered.prefix(200)))
        return true
    }

    // MARK: - Code templates

    private static func userFile(_ name: String) -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ChillItIDE", isDirectory: true).appendingPathComponent(name)
    }

    private static func readTemplates() -> [CodeTemplate] {
        guard !Preferences.isReadOnly, let url = userFile(CodeTemplate.file), let data = try? FileIOGate.read(url) else { return [] }
        return (try? JSONDecoder().decode([CodeTemplate].self, from: data)) ?? []
    }

    private func editTemplates() { editUserFile(CodeTemplate.file, example: CodeTemplate.example) }

    /// Reads the user's MCP servers. A project's own file is not read: opening a folder must not start programs from it.
    private func readServers() {
        guard !Preferences.isReadOnly, let url = Self.userFile(MCPServerConfig.file), FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            rightPanel.aiPane.mcp.configure(try MCPServerConfig.read(FileIOGate.read(url)))
        } catch {
            notifications.post(kind: .warning, title: L("Could not read \(MCPServerConfig.file)"), message: error.localizedDescription, actions: [])
        }
    }

    private func editUserFile(_ name: String, example: String) {
        guard !Preferences.isReadOnly, let url = Self.userFile(name) else { return }
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileIOGate.write(Data(example.utf8), to: url)
        }
        open(url)
    }

    /// Templates for a word that starts here; a name after a dot is a member, never a template.
    private func templates(startingWith prefix: (text: String, start: Int)) -> [LSPCompletionItem] {
        guard !prefix.text.isEmpty, let id = displayedID, let document = documents[id] else { return [] }
        let line = Array(document.editor.lines[document.editor.cursorLine])
        if prefix.start > 0, [".", "$", "@", "#"].contains(line[prefix.start - 1]) { return [] }
        return CodeTemplate.all(for: SourceLanguage(fileName: document.saved.url.lastPathComponent), user: userTemplates)
            .filter { $0.abbreviation.hasPrefix(prefix.text) }.compactMap(\.completionItem)
    }

    /// Tab in a template goes to its next place; after an abbreviation it brings the template.
    private func handleSnippetKey(_ event: KeyEvent) -> Bool {
        guard let editor = shownEditor, editor.isEditable, input.focusedWidget === editor else { return false }
        if let session = snippetSession {
            if session.editor !== editor || event.key == .escape { snippetSession = nil }
            else if event.key == .tab, event.modifiers.subtracting(.shift).isEmpty {
                let goesOn = session.move(event.modifiers.contains(.shift) ? -1 : 1)
                if !goesOn || session.isLast { snippetSession = nil }
                if goesOn { return true }
            }
        }
        guard event.key == .tab, event.modifiers.isEmpty, editor.selectionRange == nil, completionPopup == nil, let prefix = completionPrefix(),
              let item = templates(startingWith: prefix).first(where: { $0.label == prefix.text }) else { return false }
        insertCompletion(item)
        return true
    }

    // MARK: - Bookmarks and TODO

    private func toggleBookmark(_ url: URL, line: Int, text: String) {
        let key = Self.debugSourceKey(url)
        var entry = bookmarksByPath[key] ?? (url, [:])
        if entry.marks.removeValue(forKey: line) == nil { entry.marks[line] = text.trimmingCharacters(in: .whitespaces) }
        bookmarksByPath[key] = entry.marks.isEmpty ? nil : entry
        for (id, document) in documents where Self.debugSourceKey(document.saved.url) == key { bookmarkLines[id] = document.editor.lines }
        markSessionDirty()
        root.requestAnimationTick()
    }

    /// Bookmarks stay with their lines; the icons share the gutter with those of the tests.
    private func updateBookmarks() {
        for id in [displayedID, editorArea.otherID].compactMap(\.self) {
            guard let document = documents[id] else { continue }
            let editor = document.editor, key = Self.debugSourceKey(document.saved.url)
            if var entry = bookmarksByPath[key] {
                let lines = editor.lines
                if let before = bookmarkLines[id], before.count != lines.count {
                    var marks: [Int: String] = [:]
                    for (from, to) in SourceBreakpoint.moved(Array(entry.marks.keys), from: before, to: lines) { marks[to] = entry.marks[from] }
                    entry.marks = marks
                    bookmarksByPath[key] = marks.isEmpty ? nil : entry
                    markSessionDirty()
                }
                bookmarkLines[id] = lines
            }
            let marks = bookmarksByPath[key]?.marks ?? [:]
            let shown = Set(editor.gutterIcons.filter { $0.value.tag == "bookmark" }.keys)
            let wanted = Set(marks.keys.filter { editor.gutterIcons[$0].map { $0.tag == "bookmark" } ?? true })
            guard shown != wanted else { continue }
            var icons = editor.gutterIcons.filter { $0.value.tag != "bookmark" }
            for line in wanted { icons[line] = EditorGutterIcon(symbol: .bookmark, color: ChillPalette.of(appearance).accent, tag: "bookmark") }
            editor.gutterIcons = icons
        }
        guard bottomVisible, bottomHost.tool == .todo else { return }
        todoPane.show(bookmarks: bookmarksByPath.values.flatMap { entry in
            entry.marks.map { TodoPane.Mark(url: entry.url, path: entry.url.lastPathComponent, line: $0.key, column: 0, text: $0.value, isBookmark: true) }
        }.sorted { ($0.path, $0.line) < ($1.path, $1.line) })
    }

    private func findTodos() {
        guard let index = fileIndex else { return }
        todoGeneration = io.findTodos(in: index, openTexts: unsavedTexts)
        root.requestAnimationTick()
    }

    private func insertCompletion(_ item: LSPCompletionItem) {
        guard let id = displayedID, let editor = documents[id]?.editor, let prefix = completionPrefix() else { return }
        dismissCompletion()
        let line = editor.cursorLine
        var start = prefix.start
        // The server knows best what the item replaces: `#inc`, `$name` or a path are not identifiers.
        if let from = item.start, from.line == line {
            start = min(LSPText.column(ofUTF16Offset: from.character, in: editor.lines[line]), editor.cursorColumn)
        }
        let above = Array(editor.lines[..<line])
        if let source = item.snippet {
            let leading = String(editor.lines[line].prefix { $0 == " " || $0 == "\t" })
            let from = editor.characterIndex(for: CodePosition(line: line, column: start))
            snippetSession = SnippetSession.insert(.indented(source, by: leading, unit: editor.insertsTabs ? "\t" : String(repeating: " ", count: settings(for: id).tabWidth)),
                                                   in: from..<editor.caretIndex, of: editor)
        } else {
            editor.select(from: CodePosition(line: line, column: start), to: CodePosition(line: line, column: editor.cursorColumn))
            editor.insertString(item.insertText)
        }
        input.becomeFirstResponder(editor)
        applyCompletionEdits(item.additionalEdits.filter { $0.range.endLine < line }, in: editor)
        pendingImport = languageServices.completionEdits(id: id, of: item).map { ($0, id, above) }
    }

    /// Adds the import that a completed name needs; the caret stays with its text.
    private func applyCompletionEdits(_ edits: [LSPTextEdit], in editor: CodeEditorWidget) {
        guard let result = LSPTextEdit.apply(edits, to: editor.lines, keeping: (editor.cursorLine, editor.cursorColumn)) else { return }
        editor.replaceText(result.text)
        let caret = CodePosition(line: result.line, column: result.column)
        editor.select(from: caret, to: caret)
    }

    private func dismissCompletion() {
        completionRequest = nil
        completionItems = []
        completionPopup?.removeFromParent()
        completionPopup = nil
        root.setNeedsLayout()
    }

    /// Keys for an open completion popup; returns true when consumed.
    private func handleCompletionKey(_ event: KeyEvent) -> Bool {
        guard let popup = completionPopup, event.modifiers.intersection([.command, .control]).isEmpty else { return false }
        switch event.key {
        case .up: popup.move(-1)
        case .down: popup.move(1)
        case .return, .tab:
            if let item = popup.selectedItem { insertCompletion(item) }
        case .escape: dismissCompletion()
        default: return false
        }
        return true
    }

    // MARK: - Code actions

    private func symbolAtCaret() -> (id: String, editor: CodeEditorWidget, line: Int, column: Int, name: String)? {
        guard let id = displayedID, let editor = documents[id]?.editor, editor.lines.indices.contains(editor.cursorLine),
              let symbol = LSPText.identifier(in: editor.lines[editor.cursorLine], at: editor.cursorColumn) else {
            status.setMessage(L("Place the caret on a symbol"))
            return nil
        }
        return (id, editor, editor.cursorLine, symbol.column, symbol.name)
    }

    /// `again`: the same symbol in another direction.
    private func showHierarchy(_ kind: LSPHierarchy, again: Bool = false) {
        hierarchyRequests.removeAll()
        if again, let roots = hierarchyPane.roots, hierarchyPane.kind.isCalls == kind.isCalls {
            hierarchyPane.kind = kind
            return hierarchyPane.start(roots)
        }
        guard let symbol = symbolAtCaret() else { return }
        guard let request = languageServices.hierarchyRoots(kind, id: symbol.id, line: symbol.line, column: symbol.column,
                                                            lineText: symbol.editor.lines[symbol.line]) else {
            status.setMessage(kind.isCalls ? L("The language server has no call hierarchy") : L("The language server has no type hierarchy"))
            return
        }
        hierarchyPane.kind = kind
        hierarchyRequests[request] = .some(nil)
        root.requestAnimationTick()
    }

    private func findUsages() {
        guard let symbol = symbolAtCaret() else { return }
        usageSymbol = symbol.name
        referencesRequest = languageServices.references(id: symbol.id, line: symbol.line, column: symbol.column,
                                                        lineText: symbol.editor.lines[symbol.line])
        status.setMessage(referencesRequest == nil ? L("No language server for this file") : L("Finding usages of \(symbol.name)…"))
        root.requestAnimationTick()
    }

    private func showReferences(_ locations: [LSPLocation], near anchor: CGPoint? = nil) {
        var fileLines: [URL: [String]] = [:]
        func lines(of url: URL) -> [String] {
            if let cached = fileLines[url] { return cached }
            let key = WorkspacePaths.display(url).lowercased()
            let lines = documents.values.first { WorkspacePaths.display($0.saved.url).lowercased() == key }?.editor.lines
                ?? (try? FileIOGate.read(url)).flatMap { String(data: $0, encoding: .utf8) }?
                    .replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") ?? []
            fileLines[url] = lines
            return lines
        }
        usages = locations.map { location in
            let fileLines = lines(of: location.url)
            let text = fileLines.indices.contains(location.line) ? fileLines[location.line] : ""
            let relative = folder.flatMap { WorkspacePaths.relative(location.url, to: $0) } ?? location.url.lastPathComponent
            return Usage(url: location.url, relativePath: relative, line: location.line,
                         column: LSPText.column(ofUTF16Offset: location.character, in: text),
                         preview: text.trimmingCharacters(in: .whitespaces))
        }.sorted { ($0.relativePath, $0.line, $0.column) < ($1.relativePath, $1.line, $1.column) }
        guard !usages.isEmpty else {
            status.setMessage(L("No usages of \(usageSymbol) found"))
            return
        }
        status.setMessage(L("\(usages.count) usage\(usages.count == 1 ? "" : "s") of \(usageSymbol)"))
        if let anchor {
            presentUsagesPopup(near: anchor)
            return
        }
        presentUsagesWindow()
    }

    private func presentUsagesWindow() {
        presentSearchEverywhere(.usages)
        searchOverlay?.field.text = ""
        showUsages(filter: "")
    }

    private func presentUsagesPopup(near anchor: CGPoint) {
        dismissUsagesPopup()
        dismissDropdown()
        let items = usages.map {
            UsagesPopup.Item(url: $0.url, line: $0.line, column: $0.column, preview: $0.preview,
                             location: "\($0.url.lastPathComponent):\($0.line + 1)")
        }
        let popup = UsagesPopup(renderer: renderer, symbol: usageSymbol, items: items, anchor: anchor,
                                dark: appearance == .dark, palette: ChillPalette.of(appearance))
        let symbolLength = usageSymbol.count
        popup.onOpen = { [weak self] item in
            self?.dismissUsagesPopup()
            self?.reveal(item.url, line: item.line, column: item.column, length: symbolLength)
        }
        popup.onShowAll = { [weak self] in
            self?.dismissUsagesPopup()
            self?.presentUsagesWindow()
        }
        popup.onDismiss = { [weak self] in self?.dismissUsagesPopup() }
        usagesPopup = popup
        root.addChild(popup)
        root.setNeedsLayout()
    }

    private func dismissUsagesPopup() {
        guard let popup = usagesPopup else { return }
        popup.removeFromParent()
        usagesPopup = nil
        root.setNeedsLayout()
    }

    private func showUsages(filter: String) {
        guard let overlay = searchOverlay, overlay.mode == .usages else { return }
        shownUsages = filter.isEmpty ? usages : usages.filter {
            $0.preview.localizedCaseInsensitiveContains(filter) || $0.relativePath.localizedCaseInsensitiveContains(filter)
        }
        let palette = ChillPalette.of(appearance)
        overlay.setItems(shownUsages.map { usage in
            var spans = [TextSpan(usage.preview)]
            if let range = usage.preview.range(of: usageSymbol) {
                spans = [TextSpan(String(usage.preview[..<range.lowerBound])),
                         TextSpan(String(usage.preview[range]), color: palette.accent),
                         TextSpan(String(usage.preview[range.upperBound...]))]
            }
            let badge = ChillPalette.fileBadge(for: usage.url.lastPathComponent)
            return .init(title: spans, detail: "\(usage.relativePath):\(usage.line + 1)", badge: (badge.badge, badge.icon, badge.color))
        }, status: L("\(shownUsages.count) of \(usages.count) usages of \(usageSymbol)"))
    }

    private func reformatFile() {
        guard let id = displayedID, let document = documents[id] else { return }
        guard let request = languageServices.formatting(id: id, tabSize: settings(for: id).tabWidth,
                                                                insertSpaces: documents[id]?.editor.insertsTabs != true) else {
            status.setMessage(L("No language server for this file"))
            return
        }
        formattingRequest = (request, id, document.text)
        status.setMessage(L("Reformatting…"))
        root.requestAnimationTick()
    }

    private func applyFormatting(_ edits: [LSPTextEdit]?) {
        guard let pending = formattingRequest else { return }
        formattingRequest = nil
        guard let document = documents[pending.id] else { return }
        guard document.text == pending.text else {
            status.setMessage(L("The file changed while it was being formatted; try again"))
            return
        }
        guard let edits else {
            status.setMessage(L("The language server cannot format this file"))
            return
        }
        let formatted = LSPTextEdit.apply(edits, to: pending.text)
        guard formatted != pending.text else {
            status.setMessage(L("The file is already formatted"))
            return
        }
        document.editor.replaceText(formatted)
        status.setMessage(L("Reformatted \(document.saved.url.lastPathComponent)"))
    }

    private func promptRenameSymbol() {
        guard let symbol = symbolAtCaret() else { return }
        dismissInlineRename()
        dismissDropdown()
        symbol.editor.select(
            from: CodePosition(line: symbol.line, column: symbol.column),
            to: CodePosition(line: symbol.line, column: symbol.column + symbol.name.count)
        )
        let caretIdx = symbol.editor.characterIndex(for: CodePosition(line: symbol.line, column: symbol.column))
        let localRect = symbol.editor.caretRect(for: caretIdx)
        let editorOrigin = symbol.editor.absoluteFrame.origin
        let anchor = CGPoint(x: editorOrigin.x + localRect.minX, y: editorOrigin.y + localRect.minY)

        let popup = InlineRenamePopup(
            renderer: renderer,
            symbolName: symbol.name,
            anchor: anchor,
            onSubmit: { [weak self] newName in
                guard let self else { return }
                self.dismissInlineRename()
                guard newName != symbol.name else { return }
                guard let request = self.languageServices.rename(id: symbol.id, line: symbol.line, column: symbol.column,
                                                                 lineText: symbol.editor.lines[symbol.line], newName: newName) else {
                    self.status.setMessage(L("No language server for this file"))
                    return
                }
                self.renameRequest = (request, symbol.name, newName)
                self.status.setMessage(L("Renaming \(symbol.name)…"))
                self.root.requestAnimationTick()
            },
            onDismiss: { [weak self] in self?.dismissInlineRename() }
        )
        inlineRenamePopup = popup
        root.addChild(popup)
        root.setNeedsLayout()
        input.becomeFirstResponder(popup.field)
        popup.field.selectAll()
    }

    private func dismissInlineRename() {
        guard let popup = inlineRenamePopup else { return }
        popup.removeFromParent()
        inlineRenamePopup = nil
        root.setNeedsLayout()
        if let id = displayedID { documents[id].map { input.becomeFirstResponder($0.editor) } }
    }

    private func dismissRefactoringPreview() {
        guard let overlay = refactoringPreviewOverlay else { return }
        overlay.removeFromParent()
        refactoringPreviewOverlay = nil
        root.setNeedsLayout()
        if let id = displayedID { documents[id].map { input.becomeFirstResponder($0.editor) } }
    }

    private func applyRename(_ result: Result<LSPWorkspaceEdit, LSPRequestError>, oldName: String, newName: String) {
        switch result {
        case .failure(let error):
            notifications.post(kind: .error, title: L("Cannot rename \(oldName)"), message: error.message,
                               actions: [.init(title: L("Dismiss")) {}])
            status.setMessage(L("Rename failed"))
        case .success(let edit):
            status.setMessage("")
            apply(edit, title: L("Rename")) { [weak self] applied in
                let files = applied.changes.count
                self?.status.setMessage(L("Renamed \(oldName) to \(newName) in \(files) file\(files == 1 ? "" : "s")"))
                self?.bottomPanel.recordLog(L("Renamed \(oldName) to \(newName): \(applied.editCount) edits in \(files) files"))
            }
        }
    }

    /// Applies a workspace edit: open files change in their editors (undoable, unsaved);
    /// other files are rewritten on disk, keeping their encoding and line endings.
    /// `onApplied` gets what the user left checked in the preview; it is not called on Cancel.
    private func apply(_ edit: LSPWorkspaceEdit, title: String, onApplied: @escaping (LSPWorkspaceEdit) -> Void = { _ in }) {
        let currentURL = displayedID.flatMap { documents[$0]?.saved.url }
        let skip = RefactoringPlan.shouldSkipPreview(
            edit: edit,
            currentFileURL: currentURL,
            previewEnabled: settings.previewRefactorings,
            skipSingleFile: settings.skipPreviewForSingleFileRefactoring
        )
        if skip {
            commitWorkspaceEdit(edit, title: title)
            onApplied(edit)
            return
        }
        presentEditPreview(edit, title: title, onApplied: onApplied)
    }

    /// Shows the diff of `edit` and applies it on confirmation.
    private func presentEditPreview(_ edit: LSPWorkspaceEdit, title: String, onApplied: @escaping (LSPWorkspaceEdit) -> Void = { _ in }) {
        var openTexts: [String: String] = [:]
        for doc in documents.values {
            openTexts[WorkspacePaths.display(doc.saved.url).lowercased()] = doc.text
        }
        showEditPreview(RefactoringPlan.build(edit: edit, openTexts: openTexts), title: title, onApplied: onApplied)
    }

    private func showEditPreview(_ plan: [RefactoringFileChange], title: String, onApplied: @escaping (LSPWorkspaceEdit) -> Void = { _ in }) {
        guard !plan.isEmpty else { return }

        dismissRefactoringPreview()
        let overlay = RefactoringPreviewOverlay(renderer: renderer, title: title, changes: plan)
        overlay.onCancel = { [weak self] in self?.dismissRefactoringPreview() }
        overlay.onApply = { [weak self] filtered in
            self?.dismissRefactoringPreview()
            let previewed = plan.filter { $0.kind == .textEdit }.map { ($0.url, $0.oldText) }
            self?.commitWorkspaceEdit(filtered, title: title, previewed: Dictionary(previewed) { first, _ in first })
            onApplied(filtered)
        }
        refactoringPreviewOverlay = overlay
        root.addChild(overlay)
        root.setNeedsLayout()
        input.resignFirstResponder()
    }

    /// `previewed` has the texts the edits were made for: a file that changed since then is left alone,
    /// because the positions of its edits no longer fit.
    private func commitWorkspaceEdit(_ edit: LSPWorkspaceEdit, title: String, previewed: [URL: String] = [:]) {
        var failures: [String] = []
        func hasChanged(_ url: URL, _ text: String) -> Bool {
            guard let old = previewed[url], old != text else { return false }
            failures.append(L("\(url.lastPathComponent) changed on disk"))
            return true
        }
        let label = L("Before \(title.lowercased())")
        for (url, edits) in edit.changes {
            let key = WorkspacePaths.display(url).lowercased()
            if let document = documents.values.first(where: { WorkspacePaths.display($0.saved.url).lowercased() == key }) {
                if hasChanged(url, document.text) { continue }
                recordLocalHistory(url: document.saved.url, text: document.text, label: label)
                document.editor.replaceText(LSPTextEdit.apply(edits, to: document.text))
                continue
            }
            do {
                guard case .document(let document) = try WorkspaceFiles.open(url, includeHidden: true), !hasChanged(url, document.text) else { continue }
                recordLocalHistoryFile(url: url, label: label)
                _ = try document.save(LSPTextEdit.apply(edits, to: document.text))
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        var touchedFS = false
        for op in edit.resourceOperations {
            switch op {
            case .rename(let old, _, _, _):
                recordLocalHistoryFile(url: old, label: label)
            case .delete(let url, _, _):
                recordLocalHistoryFile(url: url, label: label, wasDeleted: true)
            case .create:
                break
            }
            do {
                try RefactoringPlan.executeResourceOperation(op)
                touchedFS = true
            } catch {
                failures.append("\(op.targetURL.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if touchedFS {
            if let folder { reindex(folder) }
            refreshTree()
        }
        if !failures.isEmpty || edit.unsupportedOperations > 0 {
            var lines = failures
            if edit.unsupportedOperations > 0 {
                lines.append(L("\(edit.unsupportedOperations) unsupported file operations were skipped."))
            }
            notifications.post(kind: .warning, title: L("\(title) was not applied everywhere"),
                               message: lines.joined(separator: "\n"), actions: [.init(title: L("Dismiss")) {}])
        }
        refreshGit()
    }

    // MARK: - Line editing, Go to Line and Recent Files

    /// Applies a line command to the caret's line or the lines of the selection,
    /// as one undoable edit, then selects the affected lines (or keeps the caret).
    private func applyLineEdit(_ make: ([String], ClosedRange<Int>) -> LineEditing.Edit?) {
        guard let id = displayedID, let editor = documents[id]?.editor, editor.isEditable else { return }
        let lines = editor.lines
        let selection = editor.selectionRange
        var range = editor.cursorLine...editor.cursorLine
        if let selection {
            // A selection ending at column 0 does not include that line.
            let end = selection.end.column == 0 && selection.end.line > selection.start.line
                ? selection.end.line - 1 : selection.end.line
            range = selection.start.line...end
        }
        let caretColumn = editor.cursorColumn
        guard let edit = make(lines, range) else { return }
        let start = editor.characterIndex(for: CodePosition(line: edit.range.lowerBound, column: 0))
        let last = edit.range.upperBound
        let end = editor.characterIndex(for: CodePosition(line: last, column: lines[last].count))
        editor.replaceCharacters(in: start..<end, with: edit.replacement.joined(separator: "\n"), recordUndo: true)
        let newLines = editor.lines
        let target = edit.selection
        guard newLines.indices.contains(target.lowerBound), newLines.indices.contains(target.upperBound) else { return }
        if selection != nil {
            editor.select(from: CodePosition(line: target.lowerBound, column: 0),
                          to: CodePosition(line: target.upperBound, column: newLines[target.upperBound].count))
        } else {
            let column = min(max(0, caretColumn + edit.caretShift), newLines[target.lowerBound].count)
            editor.moveCursorTo(editor.characterIndex(for: CodePosition(line: target.lowerBound, column: column)),
                                extendSelection: false)
        }
    }

    private func toggleLineComment() {
        guard let id = displayedID, let document = documents[id] else { return }
        guard let prefix = LineEditing.commentPrefix(fileName: document.saved.url.lastPathComponent) else {
            status.setMessage(L("This file type has no line comments"))
            return
        }
        applyLineEdit { LineEditing.toggleComment($0, range: $1, prefix: prefix) }
    }

    private func promptGoToLine() {
        guard let id = displayedID, let editor = documents[id]?.editor else { return }
        let current = "\(editor.cursorLine + 1):\(editor.cursorColumn + 1)"
        let overlay = TextPromptOverlay(
            renderer: renderer, title: L("Go to Line"), placeholder: "line[:column]",
            hint: L("\(editor.lines.count) lines · now at \(current) · Enter to go"),
            onSubmit: { [weak self] text in
                guard let self else { return }
                guard let location = LineEditing.parseLocation(text) else {
                    self.status.setMessage(L("Type a line number, optionally with :column"))
                    return
                }
                self.dismissPrompt()
                guard let document = self.documents[id] else { return }
                let lines = document.editor.lines
                let line = min(location.line, max(0, lines.count - 1))
                let column = lines.indices.contains(line) ? min(location.column, lines[line].count) : 0
                self.reveal(document.saved.url, line: line, column: column, length: 0)
            },
            onDismiss: { [weak self] in self?.dismissPrompt() })
        overlay.field.text = current
        promptOverlay = overlay
        root.addChild(overlay)
        root.setNeedsLayout()
        input.becomeFirstResponder(overlay.field)
        overlay.field.selectAll()
    }

    private func showRecentFiles(filter: String) {
        guard let overlay = searchOverlay, overlay.mode == .recent else { return }
        // The current file is last so Enter switches to the previous one.
        var ids = recentDocumentIDs.filter { documents[$0] != nil }
        if let first = ids.first, first == displayedID { ids.append(ids.removeFirst()) }
        let urls = ids.compactMap { documents[$0]?.saved.url }
        shownRecent = filter.isEmpty ? urls : urls.filter { $0.lastPathComponent.localizedCaseInsensitiveContains(filter) }
        overlay.setItems(shownRecent.map { url in
            let badge = ChillPalette.fileBadge(for: url.lastPathComponent)
            // Folder inside the project ("" at its root), or the full folder for outside files.
            let path = folder.flatMap { WorkspacePaths.relative(url, to: $0) }
                .map { ($0 as NSString).deletingLastPathComponent }
                ?? url.deletingLastPathComponent().path
            let dirty = documents.values.first { $0.saved.url == url }?.isDirty == true
            return .init(title: [TextSpan(url.lastPathComponent + (dirty ? " •" : ""))], detail: path,
                         badge: (badge.badge, badge.icon, badge.color))
        }, status: shownRecent.isEmpty ? L("No open files") : L("\(shownRecent.count) recent file\(shownRecent.count == 1 ? "" : "s")"))
    }

    // MARK: - Parameter info and workspace symbols

    /// A line of a file: from its open editor, else read from disk.
    private func lineText(of url: URL, line: Int) -> String {
        let key = WorkspacePaths.display(url).lowercased()
        let lines = documents.values.first { WorkspacePaths.display($0.saved.url).lowercased() == key }?.editor.lines
            ?? (try? FileIOGate.read(url)).flatMap { String(data: $0, encoding: .utf8) }?
                .replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") ?? []
        return lines.indices.contains(line) ? lines[line] : ""
    }

    private func requestSignatureHelp() {
        guard let id = displayedID, let editor = documents[id]?.editor, editor.lines.indices.contains(editor.cursorLine) else { return }
        let line = editor.cursorLine
        guard let request = languageServices.signatureHelp(id: id, line: line, column: editor.cursorColumn,
                                                           lineText: editor.lines[line]) else { return }
        // Keep the popup where it is while it updates.
        let anchor = signaturePopup != nil ? (signatureRequest?.anchor ?? caretAnchor(editor)) : caretAnchor(editor)
        signatureRequest = (request, anchor)
        signatureLine = line
        root.requestAnimationTick()
    }

    /// Opens parameter info after "(" or "," and keeps an open one up to date.
    private func signatureHelpAfterEdit(in id: String) {
        guard id == displayedID, let editor = documents[id]?.editor, editor.lines.indices.contains(editor.cursorLine) else { return }
        let before = editor.lines[editor.cursorLine].prefix(editor.cursorColumn)
        if before.last == "(" || before.last == "," || signaturePopup != nil { requestSignatureHelp() }
    }

    private func showSignatureHelp(_ help: LSPSignatureHelp?, anchor: CGPoint) {
        signaturePopup?.removeFromParent()
        signaturePopup = nil
        guard let help else {
            root.setNeedsLayout()
            return
        }
        let popup = DocumentationPopup(renderer: renderer, anchor: anchor, signature: help,
                                       highlight: ChillPalette.of(appearance).accent)
        signaturePopup = popup
        root.addChild(popup)
        root.setNeedsLayout()
    }

    private func dismissSignatureHelp() {
        signatureRequest = nil
        signatureLine = nil
        signaturePopup?.removeFromParent()
        signaturePopup = nil
        root.setNeedsLayout()
    }

    private func searchWorkspaceSymbols(_ query: String) {
        guard let overlay = searchOverlay else { return }
        workspaceSymbolResults = []
        workspaceSymbolQuery = query
        guard !query.isEmpty else {
            workspaceSymbolRequest = nil
            overlay.setItems([], status: L("Type the name of a class, function or other symbol"))
            return
        }
        workspaceSymbolRequest = languageServices.workspaceSymbols(query)
        overlay.setItems([], status: workspaceSymbolRequest == nil
            ? L("Open a source file to start its language server") : L("Searching…"))
        root.requestAnimationTick()
    }

    private func addWorkspaceSymbols(_ symbols: [LSPWorkspaceSymbol]) {
        guard let overlay = searchOverlay, overlay.mode == .symbols else { return }
        let root = folder.map { WorkspacePaths.display($0).lowercased() }
        // Symbols of the project first (not the SDK's), then by how well the name matches.
        let query = workspaceSymbolQuery.lowercased()
        func rank(_ found: LSPWorkspaceSymbol) -> (Int, Int, Int, String) {
            let name = found.symbol.name.lowercased()
            let inProject = root.map { WorkspacePaths.display(found.url).lowercased().hasPrefix($0) } ?? true
            let match = name == query ? 0 : name.hasPrefix(query) ? 1 : name.contains(query) ? 2 : 3
            return (inProject ? 0 : 1, match, name.count, name)
        }
        var seen = Set(workspaceSymbolResults.map { "\($0.url.path)|\($0.symbol.line)|\($0.symbol.name)" })
        for found in symbols where seen.insert("\(found.url.path)|\(found.symbol.line)|\(found.symbol.name)").inserted {
            workspaceSymbolResults.append(found)
        }
        workspaceSymbolResults.sort { rank($0) < rank($1) }
        workspaceSymbolResults = Array(workspaceSymbolResults.prefix(200))
        let palette = ChillPalette.of(appearance)
        overlay.setItems(workspaceSymbolResults.map { found in
            var spans = [TextSpan(found.symbol.name)]
            if let container = found.symbol.detail, !container.isEmpty {
                spans.append(TextSpan("  " + container, color: palette.textSecondary))
            }
            let path = folder.flatMap { WorkspacePaths.relative(found.url, to: $0) } ?? found.url.path
            let kind = found.symbol.kind
            return .init(title: spans, detail: "\(Localization.text(found.symbol.kindName)) · \(path):\(found.symbol.line + 1)",
                         badge: (nil, kind == 12 || kind == 6 || kind == 9 ? .code : .file, palette.accent))
        }, status: workspaceSymbolResults.isEmpty ? L("No matching symbols") : L("\(workspaceSymbolResults.count) symbols"))
    }

    // MARK: - Documentation, structure and context actions

    private func caretAnchor(_ editor: CodeEditorWidget, column: Int? = nil) -> CGPoint {
        let index = editor.characterIndex(for: CodePosition(line: editor.cursorLine, column: column ?? editor.cursorColumn))
        let caret = editor.caretRect(for: index)
        return CGPoint(x: editor.absoluteFrame.minX + caret.minX, y: editor.absoluteFrame.minY + caret.maxY)
    }

    private func showQuickDocumentation() {
        guard let id = displayedID, let document = documents[id] else { return }
        let editor = document.editor, language = SourceLanguage(fileName: document.saved.url.lastPathComponent)
        guard editor.lines.indices.contains(editor.cursorLine),
              let symbol = DocComment.symbol(in: editor.lines[editor.cursorLine], at: editor.cursorColumn, language: language) else {
            status.setMessage(L("Place the caret on a symbol"))
            return
        }
        quickDocumentation.show(.init(id: id, url: document.saved.url, language: language, lines: editor.lines, line: editor.cursorLine,
                                      column: symbol.column, name: symbol.name, anchor: caretAnchor(editor, column: symbol.column)))
    }

    /// The name under the pointer, unless something more important is said there.
    private func documentationTarget(id: String, editor: CodeEditorWidget, line: Int, column: Int,
                                     language: SourceLanguage) -> QuickDocumentationController.Target? {
        guard settings.showHoverDocumentation, debugController.stoppedThread == nil, completionPopup == nil, signaturePopup == nil,
              id == displayedID, let url = documents[id]?.saved.url, editor.lines.indices.contains(line),
              column < editor.lines[line].count,
              !editor.markers.contains(where: { $0.line == line && column >= $0.startColumn && column <= max($0.endColumn, $0.startColumn + 1) }),
              DocComment.isName(in: editor.lines[line], at: column, language: language),
              let symbol = DocComment.symbol(in: editor.lines[line], at: column, language: language) else { return nil }
        let caret = editor.caretRect(for: editor.characterIndex(for: CodePosition(line: line, column: symbol.column)))
        let anchor = CGPoint(x: editor.absoluteFrame.minX + caret.minX, y: editor.absoluteFrame.minY + caret.maxY)
        return .init(id: id, url: url, language: language, lines: editor.lines, line: line, column: symbol.column, name: symbol.name, anchor: anchor)
    }

    private func showFileStructure() {
        guard let id = displayedID else { return }
        guard let request = languageServices.symbols(id: id) else {
            status.setMessage(L("No language server for this file"))
            return
        }
        symbolsRequest = (request, id)
        root.requestAnimationTick()
    }

    private func showSymbols(filter: String) {
        guard let overlay = searchOverlay, overlay.mode == .structure else { return }
        shownSymbols = filter.isEmpty ? fileSymbols : fileSymbols.filter { $0.name.localizedCaseInsensitiveContains(filter) }
        let palette = ChillPalette.of(appearance)
        overlay.setItems(shownSymbols.map { symbol in
            let indent = String(repeating: "  ", count: min(symbol.depth, 6))
            var spans = [TextSpan(indent + symbol.name)]
            if let detail = symbol.detail, !detail.isEmpty, detail.count < 80 {
                spans.append(TextSpan("  " + detail, color: palette.textSecondary))
            }
            return .init(title: spans, detail: L("\(Localization.text(symbol.kindName)) · line \(symbol.line + 1)"),
                         badge: (nil, symbol.kind == 12 || symbol.kind == 6 || symbol.kind == 9 ? .code : .file, palette.accent))
        }, status: L("\(shownSymbols.count) of \(fileSymbols.count) symbols"))
    }

    private func showContextActions() {
        guard let id = displayedID, let document = documents[id] else { return }
        let editor = document.editor
        let line = editor.cursorLine
        guard editor.lines.indices.contains(line) else { return }
        let onLine = (diagnosticsByPath[WorkspacePaths.display(document.saved.url).lowercased()]?.items ?? [])
            .filter { $0.line <= line + 1 && line - 1 <= $0.endLine }
        guard let request = languageServices.codeActions(id: id, line: line, column: editor.cursorColumn,
                                                         lineText: editor.lines[line], diagnostics: onLine) else {
            status.setMessage(L("No language server for this file"))
            return
        }
        codeActionsRequest = (request, id, caretAnchor(editor))
        root.requestAnimationTick()
    }

    private func presentCodeActions(_ actions: [LSPCodeAction], id: String, anchor: CGPoint) {
        guard !actions.isEmpty else {
            status.setMessage(L("No actions available here"))
            return
        }
        let sorted = actions.enumerated().sorted { lhs, rhs in
            func rank(_ action: LSPCodeAction) -> Int {
                action.isPreferred ? 0 : action.kind?.hasPrefix("quickfix") == true ? 1 : 2
            }
            return (rank(lhs.element), lhs.offset) < (rank(rhs.element), rhs.offset)
        }.map(\.element)
        let items: [DropdownMenuOverlay.Item] = sorted.prefix(30).map { action in
            let icon: IconSymbol = action.kind?.hasPrefix("quickfix") == true ? .warning : .code
            let title = action.disabledReason.map { "\(action.title) (\($0))" } ?? action.title
            return .action(icon: icon, title: title, enabled: action.disabledReason == nil) { [weak self] in
                self?.perform(action, id: id)
            }
        }
        presentDropdown(anchor: anchor, width: 380, items: items)
    }

    private func perform(_ action: LSPCodeAction, id: String) {
        if action.needsResolve {
            resolveRequest = languageServices.resolve(id: id, action).map { ($0, id) }
            root.requestAnimationTick()
            return
        }
        if let edit = action.edit { apply(edit, title: action.title) }
        if let command = action.command { languageServices.execute(id: id, command: command) }
        status.setMessage(action.title)
    }

    private func goToDefinition(method: String = "textDocument/definition") {
        guard let id = displayedID, let editor = documents[id]?.editor ?? metadataPanes[id]?.editor else { return }
        let line = editor.cursorLine
        definitionRequest = languageServices.definition(id: id, line: line, column: editor.cursorColumn,
                                                        lineText: editor.lines[line], method: method)
        if definitionRequest == nil { status.setMessage(L("No language server for this file")) }
        root.requestAnimationTick()
    }

    // MARK: - Session

    private static func sessionPath(_ url: URL) -> String {
        WorkspacePaths.display(url).lowercased()
    }

    private func markSessionDirty() {
        guard restoreRemaining == 0 else { return }
        guard sessionDirtySince == nil else { return }
        sessionDirtySince = Date()
        wake(after: Self.sessionSaveDelay)
    }

    private static let sessionSaveDelay = 1.0

    /// One frame after `seconds`, so a delay costs nothing while the window sleeps.
    private func wake(after seconds: Double) {
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds + 0.02) { [weak context] in
            context?.wakeFromBackground()
        }
    }

    private func saveSession() {
        sessionDirtySince = nil
        let files = openFilesForSession()
        // The current project's state survives a restart, not only a switch.
        if let folder { saveProjectState(for: folder) }
        let session = WorkspaceSession(
            folder: folder.map(WorkspacePaths.display),
            openFiles: files,
            activeFile: displayedID.flatMap { documents[$0]?.saved.url ?? pdfPanes[$0]?.url }.map(WorkspacePaths.display),
            sidebarVisible: sidebarVisible,
            sidebarFraction: Double(sidebarVisible ? split.fraction : sidebarFraction),
            bottomPanelVisible: bottomVisible,
            bottomPanelFraction: Double(bottomVisible ? verticalSplit.fraction : bottomFraction),
            chatMode: isChatMode,
            splitFile: editorArea.otherID.flatMap { documents[$0]?.saved.url ?? pdfPanes[$0]?.url }.map(WorkspacePaths.display),
            splitIsVertical: editorArea.axis == .vertical,
            splitIsFirst: editorArea.isActiveSecond,
            splitFraction: Double(editorArea.fraction))
        Preferences.set(session.encoded(), forKey: Self.sessionKey)
    }

    /// Reopens the folder, tabs and layout of the previous launch.
    func restoreSession() {
        guard var saved = WorkspaceSession.load(from: UserDefaults.standard.data(forKey: Self.sessionKey)) else { return }
        // Earlier versions could leave a server's temporary folder as the project: return to the last real one.
        if let folder = saved.folder, WorkspacePaths.isTemporary(URL(fileURLWithPath: folder)) { saved.folder = recentWorkspaces.first }
        let project = saved.folder.map { URL(fileURLWithPath: $0) }
        saved = saved.existingOnly(fileExists: { Self.isWorthReopening($0, in: project) })
        if saved.sidebarVisible != sidebarVisible { toggleSidebar() }
        sidebarFraction = CGFloat(saved.sidebarFraction)
        if sidebarVisible { split.fraction = sidebarFraction }
        bottomFraction = CGFloat(saved.bottomPanelFraction)
        setBottomPanel(visible: saved.bottomPanelVisible)
        if saved.chatMode { setChatMode(true) }
        if let folder = saved.folder {
            io.list(URL(fileURLWithPath: folder), asRoot: true)
        }
        // Reads finish in order on the IO queue, so the folder arrives before the files.
        restoreRemaining = saved.openFiles.count
        restoreActive = saved.activeFile?.lowercased()
        restoreSplit = saved.splitFile.map { ($0.lowercased(), saved.splitIsVertical, saved.splitIsFirst, CGFloat(saved.splitFraction)) }
        for file in saved.openFiles {
            pendingCursor[file.path.lowercased()] = CodePosition(line: file.line, column: file.column)
            if file.pinned { pendingPinned.insert(Self.sessionPath(URL(fileURLWithPath: file.path))) }
            io.openForRestore(URL(fileURLWithPath: file.path), largeFileThresholdBytes: largeFileThresholdBytes)
        }
        sessionDirtySince = nil
        root.requestAnimationTick()
    }

    // MARK: - External changes

    /// Compares every open document with its file (window activation).
    private func checkOpenDocuments() {
        io.checkDisk(documents.map { (id: $0.key, document: $0.value.saved) })
        root.requestAnimationTick()
    }

    private func handleDiskChanges(_ changes: [(id: String, change: WorkspaceDocument.DiskChange)]) {
        for (id, change) in changes {
            guard let document = documents[id] else { continue }
            let name = document.saved.url.lastPathComponent
            switch change {
            case .unchanged:
                announcedDiskChange[id] = nil
            case .modified(let updated):
                recordLocalHistory(url: document.saved.url, text: document.saved.text, label: L("Before external change"))
                if !document.isDirty {
                    reload(id, from: updated)
                    bottomPanel.recordLog(L("Reloaded \(name): changed on disk"))
                    continue
                }
                guard announcedDiskChange[id] != updated.text else { continue }
                announcedDiskChange[id] = updated.text
                notifications.post(
                    kind: .warning, title: L("\(name) changed on disk"),
                    message: L("Another program modified this file while you have unsaved edits."),
                    actions: [
                        .init(title: L("Reload from Disk")) { [weak self] in self?.reload(id, from: updated) },
                        .init(title: L("Keep My Changes")) { [weak self] in self?.keepLocalChanges(id, over: updated) }
                    ])
            case .deleted:
                guard announcedDiskChange[id] != "deleted" else { continue }
                announcedDiskChange[id] = "deleted"
                notifications.post(
                    kind: .warning, title: L("\(name) was deleted"),
                    message: L("The file no longer exists on disk. Its text stays open until you close the tab."),
                    actions: [.init(title: L("Dismiss")) {}])
            case .unreadable(let reason):
                guard announcedDiskChange[id] != "unreadable" else { continue }
                announcedDiskChange[id] = "unreadable"
                notifications.post(kind: .error, title: L("\(name) changed on disk"), message: reason,
                                   actions: [.init(title: L("Dismiss")) {}])
            }
        }
    }

    /// Replaces the editor text with the disk version, keeping the caret where it was. Undo brings the old text back.
    private func reload(_ id: String, from updated: WorkspaceDocument) {
        guard let document = documents[id] else { return }
        let caret = CodePosition(line: document.editor.cursorLine, column: document.editor.cursorColumn)
        documents[id]?.saved = updated
        isReloading = true
        document.editor.replaceText(updated.text)
        isReloading = false
        pendingAutoSave[id] = nil
        documents[id]?.cleanRevision = document.editor.textRevision
        announcedDiskChange[id] = nil
        let line = min(caret.line, document.editor.lines.count - 1)
        let column = min(caret.column, document.editor.lines[line].count)
        document.editor.select(from: CodePosition(line: line, column: column), to: CodePosition(line: line, column: column))
        updateTab(id)
        if id == displayedID { showStatus(for: updated) }
    }

    /// Keeps the editor text and treats the disk version as the new base, so the next save overwrites it.
    private func keepLocalChanges(_ id: String, over updated: WorkspaceDocument) {
        documents[id]?.saved = updated
        // The editor still holds local edits: dirty until a comparison says otherwise.
        documents[id]?.cleanRevision = .max
        cleanCheckedRevision[id] = nil
        updateTab(id)
    }

    func setAppearance(_ new: Appearance) {
        guard new != appearance else { return }
        appearance = new
        appearance.save()
        applyTheme()
    }

    private func applyTheme() {
        ChillHighlighter.configure(settings.syntaxColors)
        let palette = ChillPalette.of(appearance)
        root.themeOverride = palette.widgetTheme
        context.renderer.clearColor = palette.clearColor
        context.setDarkTitleBar(appearance == .dark)
        rightPanel.androidPane.updateTheme(palette, isDark: appearance == .dark)
        updateTreePicker()
        tabs.pillBorderColor = palette.tabSelectedBorder
        browser.inactiveSelectionColor = palette.selectionInactive
        for doc in documents.values {
            doc.editor.lineNumberColor = palette.lineNumber
            doc.editor.indentGuideColor = palette.indentGuide
            doc.editor.rightMarginColor = palette.rightMargin
        }
        rebuildTree()
        refreshTabIcons()
    }

    private func refreshTabIcons() {
        let isDark = appearance == .dark
        var items = tabs.tabs
        guard !items.isEmpty else { return }
        for i in items.indices {
            let fileName: String
            if let doc = documents[items[i].id] {
                fileName = doc.saved.url.lastPathComponent
            } else if let diff = diffViews[items[i].id] {
                fileName = diff.path.split(separator: "/").last.map(String.init) ?? diff.path
            } else if metadataPanes[items[i].id] != nil {
                fileName = "Metadata.cs"
            } else {
                fileName = items[i].title
            }
            items[i].iconTexture = ChillIcons.shared.fileIcon(forFileName: fileName, dark: isDark)
        }
        tabs.setTabs(items, selectedID: tabs.selectedID)
    }

    /// Recent folders that still exist; moved or deleted ones drop out of the list.
    private static let maxRecentProjects = 10

    private var recentWorkspaces: [String] {
        (UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []).filter {
            let path = ($0 as NSString).expandingTildeInPath
            return !WorkspacePaths.isTemporary(URL(fileURLWithPath: path)) && FileManager.default.fileExists(atPath: path)
        }
    }

    private func addRecent(_ path: String) {
        guard !WorkspacePaths.isTemporary(URL(fileURLWithPath: path)) else { return }
        var recent = recentWorkspaces.filter { $0.caseInsensitiveCompare(path) != .orderedSame }
        recent.insert(path, at: 0)
        Preferences.set(Array(recent.prefix(Self.maxRecentProjects)), forKey: Self.recentKey)
        publishRecentProjects()
        pruneLocalHistory()
    }

    private func publishRecentProjects() {
        let items = recentWorkspaces.prefix(Self.maxRecentProjects).map { path -> AlloyRecentItem in
            let name = (path as NSString).lastPathComponent
            return AlloyRecentItem(title: name.isEmpty ? path : name, path: path)
        }
        context.setRecentItems(items)
    }
}

/// The left island: the Project tree or the Commit tool, one at a time.
final class SidebarHost: Widget {
    enum Tool { case project, commit }

    var tool: Tool = .project { didSet { if tool != oldValue { setNeedsLayout() } } }
    private let project: Widget
    private let commit: Widget

    init(project: Widget, commit: Widget) {
        self.project = project
        self.commit = commit
        super.init()
        clipsToBounds = true
        addChild(project)
        addChild(commit)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func layoutSubviews() {
        let shown = tool == .project ? project : commit
        let hidden = tool == .project ? commit : project
        hidden.frame = .zero
        hidden.isHitTestVisible = false
        shown.isHitTestVisible = true
        shown.frame = bounds
        shown.layout()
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
        // The project and the branch share what is left; the longer name gives way first.
        var x: CGFloat = 10 + leadingInset
        var sizes = leading.map { $0.layoutSize(CGSize(width: 2000, height: bounds.height)) }
        var excess = sizes.reduce(x) { $0 + ($1.width > 0 ? $1.width + 6 : 0) } - right
        while excess > 0, let widest = sizes.indices.max(by: { sizes[$0].width < sizes[$1].width }), sizes[widest].width > 80 {
            let second = sizes.indices.filter { $0 != widest }.map { sizes[$0].width }.max() ?? 0
            let cut = min(excess, sizes[widest].width - 80, max(1, sizes[widest].width - second))
            sizes[widest].width -= cut
            excess -= cut
        }
        for (child, size) in zip(leading, sizes) {
            if size.width <= 0 {
                child.frame = .zero
                continue
            }
            child.frame = CGRect(x: x, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
            child.layout()
            x += size.width + 6
        }
    }
}

/// 40 px left tool window stripe resting directly on the window frame.
private final class ToolStripe: Widget {
    private let topButtons: [Widget]
    private let bottomButtons: [Widget]

    init(top: [Widget], bottom: [Widget] = []) {
        self.topButtons = top
        self.bottomButtons = bottom
        super.init()
        for button in top + bottom { addChild(button) }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: 40, height: proposed.height.isFinite ? proposed.height : 400)
    }

    override func layoutSubviews() {
        var y: CGFloat = 4
        for button in topButtons {
            if let stripeBtn = button as? ToolStripeButton, stripeBtn.isHidden {
                button.frame = .zero
                continue
            }
            let size = button.sizeThatFits(CGSize(width: 30, height: 30))
            button.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: y, width: size.width, height: size.height)
            button.layout()
            y += size.height + 6
        }
        var bottomY = bounds.height - 8
        for button in bottomButtons.reversed() {
            if let stripeBtn = button as? ToolStripeButton, stripeBtn.isHidden {
                button.frame = .zero
                continue
            }
            let size = button.sizeThatFits(CGSize(width: 30, height: 30))
            bottomY -= size.height
            button.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: bottomY, width: size.width, height: size.height)
            button.layout()
            bottomY -= 6
        }
    }
}

/// Horizontal layout: 40 px left stripe + main island area + 40 px right stripe, with 4 px bottom frame gap.
private final class WorkspaceBody: Widget {
    private let leftStripe: ToolStripe
    private let rightStripe: ToolStripe
    private let content: Widget

    init(leftStripe: ToolStripe, rightStripe: ToolStripe, content: Widget) {
        self.leftStripe = leftStripe
        self.rightStripe = rightStripe
        self.content = content
        super.init()
        addChild(leftStripe)
        addChild(content)
        addChild(rightStripe)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func layoutSubviews() {
        let stripeW: CGFloat = 40
        let bottomGap: CGFloat = 4
        leftStripe.frame = CGRect(x: 0, y: 0, width: stripeW, height: bounds.height)
        leftStripe.layout()
        rightStripe.frame = CGRect(x: max(0, bounds.width - stripeW), y: 0, width: stripeW, height: bounds.height)
        rightStripe.layout()
        content.frame = CGRect(
            x: stripeW,
            y: 0,
            width: max(0, bounds.width - stripeW * 2),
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
    var documentToolbar: Widget? {
        didSet {
            oldValue?.removeFromParent()
            if let documentToolbar { addChild(documentToolbar) }
            setNeedsLayout()
        }
    }
    var showInspectionCheck = false { didSet { if showInspectionCheck != oldValue { setNeedsLayout() } } }
    /// Full-bleed views (OpenProject) reach the island's bottom edge and round their own corners;
    /// editors keep a small gap above the rounded corners.
    var contentFillsBottom = false { didSet { if contentFillsBottom != oldValue { setNeedsLayout() } } }
    /// Problems in the shown file; zero shows the green check.
    var problemCounts = (errors: 0, warnings: 0) {
        didSet { if problemCounts != oldValue { updateCounts(); setNeedsLayout() } }
    }
    private let tabs: EditorTabBar
    private let findBar: FindReplaceBar
    private let conflictBar: ConflictBar
    private let content: Widget
    private let inspectionCheck = AssetIcon(.status("inspection-ok"), size: 16, fallbackSymbol: .check)
    private let errorIcon = AssetIcon(.status("error"), size: 14, fallbackSymbol: .error)
    private let warningIcon = AssetIcon(.status("warning"), size: 14, fallbackSymbol: .warning)
    private let errorCount: Label
    private let warningCount: Label
    /// The numbers stand on the minimap.
    private let countsBackground = RectangleWidget()

    init(renderer: TextRenderer, tabs: EditorTabBar, findBar: FindReplaceBar, conflictBar: ConflictBar, content: Widget) {
        self.tabs = tabs
        self.findBar = findBar
        self.conflictBar = conflictBar
        self.content = content
        errorCount = Label(renderer, "", size: 12, role: .secondary)
        warningCount = Label(renderer, "", size: 12, role: .secondary)
        super.init()
        clipsToBounds = true
        countsBackground.isHitTestVisible = false
        for w in [inspectionCheck, errorIcon, warningIcon, errorCount, warningCount] as [Widget] { w.isHitTestVisible = false }
        addChild(tabs)
        addChild(content)
        addChild(findBar)
        addChild(conflictBar)
        addChild(countsBackground)
        for w in [inspectionCheck, errorIcon, warningIcon, errorCount, warningCount] as [Widget] { addChild(w) }
    }

    private func updateCounts() {
        errorCount.string = "\(problemCounts.errors)"
        warningCount.string = "\(problemCounts.warnings)"
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let toolbarWidth: CGFloat = documentToolbar == nil ? 0 : 184
        let tabsWidth = max(0, bounds.width - toolbarWidth)
        let tabHeight = tabs.tabs.isEmpty ? 0 : tabs.preferredHeight(forWidth: tabsWidth)
        tabs.frame = CGRect(x: -3, y: 2, width: tabsWidth + 3, height: tabHeight)
        documentToolbar?.frame = CGRect(x: tabsWidth + 4, y: max(0, (min(26, tabHeight) - 26) / 2), width: 176, height: 26)
        documentToolbar?.layout()
        tabs.layout()
        let findHeight = findBar.preferredHeight
        let tabsBottom = tabHeight > 0 ? tabHeight + 2 : 0
        findBar.frame = CGRect(x: 0, y: tabsBottom, width: bounds.width, height: findHeight)
        findBar.layout()
        let conflictHeight = conflictBar.preferredHeight
        conflictBar.frame = CGRect(x: 0, y: tabsBottom + findHeight, width: bounds.width, height: conflictHeight)
        conflictBar.layout()
        let top = tabsBottom + findHeight + conflictHeight
        content.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top - (contentFillsBottom ? 0 : 4)))
        content.layout()
        for w in [countsBackground, inspectionCheck, errorIcon, warningIcon, errorCount, warningCount] as [Widget] { w.frame = .zero }
        guard showInspectionCheck && bounds.width > 40 else { return }
        // Right-aligned before the scrollbar: "⛔ 2  ⚠ 1", or a check when clean.
        let half = (content as? EditorSplit)?.activeContent ?? CGRect(origin: .zero, size: content.frame.size)
        let y = top + half.minY
        var x = half.maxX - 26
        if problemCounts.errors == 0 && problemCounts.warnings == 0 {
            inspectionCheck.color = palette.success
            inspectionCheck.frame = CGRect(x: x, y: y + 6, width: 16, height: 16)
            inspectionCheck.layout()
            return
        }
        for (count, icon, label, color) in [(problemCounts.warnings, warningIcon, warningCount, palette.warning),
                                            (problemCounts.errors, errorIcon, errorCount, palette.danger)] where count > 0 {
            let size = label.layoutSize(CGSize(width: 60, height: 18))
            x -= size.width
            label.frame = CGRect(x: x, y: y + 5, width: size.width, height: 18)
            label.layout()
            x -= 17
            icon.color = color
            icon.frame = CGRect(x: x, y: y + 7, width: 14, height: 14)
            icon.layout()
            x -= 10
        }
        countsBackground.frame = CGRect(x: x + 4, y: y + 3, width: half.maxX - 20 - x - 4, height: 22)
        countsBackground.cornerRadius = 5
        countsBackground.color = palette.island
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

/// Events of the current Android run, handed from its thread to the main thread.
private final class AndroidRunInbox: Sendable {
    private let state = Mutex<(run: UUID, events: [AndroidRun.Event])>((UUID(), []))

    /// Starts a new run: events of earlier ones are dropped.
    func begin() -> UUID {
        let id = UUID()
        state.withLock { $0 = (id, []) }
        return id
    }

    func post(_ event: AndroidRun.Event, from run: UUID) {
        state.withLock { if $0.run == run { $0.events.append(event) } }
    }

    func take() -> [AndroidRun.Event] {
        state.withLock { state in
            defer { state.events = [] }
            return state.events
        }
    }
}

/// A commit message being written: what stood in the field before, and the text so far.
private final class CommitMessageWriter {
    let draft: String
    let buffer: AIStreamBuffer
    var text = ""
    var task: Task<Void, Never>?
    init(draft: String, buffer: AIStreamBuffer) {
        self.draft = draft
        self.buffer = buffer
    }
}
