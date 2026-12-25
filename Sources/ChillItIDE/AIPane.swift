import AlloyApp
import ChillItCore
import Foundation

/// Thread-safe lock-protected accumulator for high-throughput SSE streaming (70-90+ tok/s)
/// bridging background URLSession tasks to the UI frame loop without capturing non-Sendable widgets.
final class AIStreamBuffer: @unchecked Sendable {
    struct Snapshot {
        var content: String
        var reasoning: String
        var metrics: AIStreamMetrics?
        var finished: Bool
        var error: String?
    }

    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var content = ""
    private var reasoning = ""
    private var metrics: AIStreamMetrics?
    private var finished = false
    private var error: String?

    func reset() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        generation &+= 1
        content = ""
        reasoning = ""
        metrics = nil
        finished = false
        error = nil
        return generation
    }

    func append(_ event: AIStreamEvent, generation gen: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        guard generation == gen else { return }
        switch event {
        case .delta(let c, let r, let m):
            content += c
            reasoning += r
            metrics = m
        case .completed(let m):
            metrics = m
            finished = true
        case .failed(let e):
            error = e
            finished = true
        }
    }

    func drainIfReady(forceIntervalReached: Bool) -> Snapshot? {
        lock.lock()
        defer { lock.unlock() }
        let hasWork = !content.isEmpty || !reasoning.isEmpty || finished || error != nil
        guard finished || error != nil || (hasWork && forceIntervalReached) else { return nil }
        let snap = Snapshot(content: content, reasoning: reasoning, metrics: metrics, finished: finished, error: error)
        content.removeAll(keepingCapacity: true)
        reasoning.removeAll(keepingCapacity: true)
        finished = false
        error = nil
        return snap
    }
}

/// A workspace file shown in the `@` mention picker or attached to the prompt.
struct AIFileCandidate: Equatable {
    let name: String
    let relativePath: String
    let url: URL
}

/// Right-panel AI Assistant with model switching, context awareness, high-FPS streaming
/// (throttled for 70-90+ tok/s models), and one-click Copy / Insert / Replace code actions.
final class AIPane: Widget {
    var openProjectAgent: OpenProjectAgent? { didSet { if opDraftCard.update(agent: openProjectAgent) { setNeedsLayout() } } }
    var onReviewOpenProjectDraft: () -> Void = {}
    private let opDraftCard: OpenProjectDraftCard
    var onSelectProfile: (String) -> Void = { _ in }
    var onToggleFileContext: (Bool) -> Void = { _ in }
    var onOpenSettings: () -> Void = {}
    var onToggleThinking: (Bool) -> Void = { _ in }
    var onAgentSettingsChange: (_ agentMode: Bool, _ permissions: AgentPermissions) -> Void = { _, _ in }
    /// Shows a menu at `anchor` (window coordinates); `anchorTop` lets it open above the control.
    var onShowMenu: (_ anchor: CGPoint, _ anchorTop: CGFloat, _ width: CGFloat, _ items: [DropdownMenuOverlay.Item]) -> Void = { _, _, _, _ in }
    var onOpenInlineEdit: () -> Void = {}
    var onCopyCode: (String) -> Void = { _ in }
    var onInsertCode: (String) -> Void = { _ in }
    var onReplaceSelection: (String) -> Void = { _ in }
    var contextProvider: () -> AIEditorContext? = { nil }
    var fileSearchProvider: (_ query: String) -> [AIFileCandidate] = { _ in [] }
    var fileContentProvider: (_ url: URL) -> String? = { try? String(contentsOf: $0, encoding: .utf8) }
    var onFocusComposer: () -> Void = {}
    var wake: @Sendable () -> Void = {}
    private var nextWake: Date?
    /// The open project folder, where the agent works.
    var workspaceRootProvider: () -> URL? = { nil }
    var imageStore: UIImageStore? { didSet { transcript.imageStore = imageStore } }
    /// Files the agent changed in a project: with `true` their earlier versions go to Local History; editors and the tree reload.
    var onAgentFilesChanged: ([AgentFileChange], URL, Bool) -> Void = { _, _, _ in }
    /// About to undo these changes: keep the current versions in Local History.
    var onAgentWillUndo: ([AgentFileChange], URL) -> Void = { _, _ in }
    /// A file the agent wants the user to see.
    var onOpenAgentFile: (URL) -> Void = { _ in }

    private(set) var aiSettings = AISettings()
    /// The chat on the screen; others may be working at the same time.
    private(set) var chat: ChatSession
    let library: ChatLibrary
    var isStreaming: Bool { chat.isStreaming }

    private let renderer: TextRenderer
    private let boldRenderer: TextRenderer
    private let monoRenderer: TextRenderer

    // Top model & action bar
    private let modelPill: AIActionPill
    private let statusDot = RectangleWidget()
    private let newChatButton: IconButton
    private let historyButton: IconButton
    private let editButton: IconButton
    private let settingsButton: IconButton
    private let topDivider = Surface(.divider)
    private let modeButton: IconButton
    private let changesButton: IconButton
    private let projectLabel: Label
    /// In the middle of the window: the text keeps a readable width, and the list of chats is beside it.
    var isWide = false {
        didSet {
            guard isWide != oldValue else { return }
            transcript.maxWidth = isWide ? Self.wideWidth : .infinity
            modeButton.setGlyph(isWide ? "window-restore" : "tool-chats")
            modeButton.accessibilityLabel = isWide ? L("Back to the editor") : L("Open in the chat mode")
            for button in [newChatButton, historyButton, editButton] { button.isHitTestVisible = !isWide }
            promptField.fontSize = isWide ? 14 : 13
            updatePills()
            layoutTranscript(scrollToBottom: followsEnd)
            setNeedsLayout()
        }
    }
    fileprivate static let wideWidth: CGFloat = 760
    /// Changed files the button above the chat brings back; nil hides it.
    var hiddenChanges: Int? {
        didSet {
            guard hiddenChanges != oldValue else { return }
            changesButton.accessibilityLabel = L("Show changes")
            setNeedsLayout()
        }
    }
    var onToggleMode: () -> Void = {}
    var onShowChanges: () -> Void = {}

    // File context
    private let contextPill: AIActionPill
    private let previewPill: AIActionPill
    private let selectionPreview: Label
    private var hasSelection = false
    private var showingSelection = false
    private let statusBanner: Label

    // Chat transcript
    let scroll = ScrollViewWidget()
    /// The transcript stays at its end while an answer is written.
    private(set) var followsEnd = true
    private var isPlacing = false
    private var lastOffset: CGFloat = 0
    private let transcript: AITranscriptContent
    private var entries: [AIMessageEntry] {
        get { chat.entries }
        set { chat.entries = newValue }
    }

    // Bottom composer
    private let composerShadow = ShadowWidget()
    private let composerBg = RectangleWidget()
    private let composerBorder = RectangleWidget()
    private let composerField: ComposerTextField
    var promptField: TextField { composerField }
    private var promptFocused = false
    private let sendButton: IconButton
    private let addFilePill: AIActionPill
    private var attachedFiles: [AIFileCandidate] {
        get { chat.files }
        set { chat.files = newValue }
    }
    /// The OpenProject task being worked on: sent with every request until it is removed.
    var attachedTask: AIAttachedTask? {
        didSet {
            guard attachedTask != oldValue else { return }
            taskPill?.removeFromParent()
            taskPill = attachedTask.map { task in
                let pill = AIActionPill(renderer: renderer, title: L("Task #\(task.id)  ✕"), prominent: false)
                pill.isActiveTint = true
                pill.onPress = { [weak self] in self?.attachedTask = nil }
                addChild(pill)
                return pill
            }
            setNeedsLayout()
        }
    }
    private var taskPill: AIActionPill?
    private var attachedFilePills: [AIActionPill] = []
    private var mentionRange: Range<Int>?
    private var mentionCandidates: [AIFileCandidate] = []
    private var mentionSelectedIndex = 0
    private let mentionPopup: AIFileMentionPopup

    // Agent mode
    private(set) var agentMode: Bool {
        get { chat.agentMode }
        set { chat.agentMode = newValue }
    }
    private var databaseOnly: Bool { chat.databaseOnly }
    /// The open file belongs to the open project: a chat about another one does not send it.
    private var editorContext: AIEditorContext? {
        guard !databaseOnly, chat.root == nil || ChatLibrary.key(chat.root) == ChatLibrary.key(workspaceRootProvider()) else { return nil }
        return contextProvider()
    }
    private var agentPermissions = AgentPermissions(mode: .changes)
    private let modePill: AIActionPill
    private let planPill: AIActionPill
    private let processPill: AIActionPill
    private let webPill: AIActionPill
    private let thinkingPill: AIActionPill
    private let sendSurface = RectangleWidget()

    private var connectionStatusText = "" { didSet { setNeedsLayout() } }
    private let chatTitle: Label
    private var topic = L("New chat") { didSet { if topic != oldValue { setNeedsLayout() } } }

    static func conversationTitle(_ prompt: String) -> String {
        guard let line = prompt.split(whereSeparator: \.isNewline).first else { return L("New chat") }
        if line.hasPrefix("In "), let range = line.range(of: #" lines? [0-9]+(?:–[0-9]+)?:"#,
                                                        options: .regularExpression) {
            let file = (String(line[..<range.lowerBound].dropFirst(3)) as NSString).lastPathComponent
            let lines = line[range].dropLast().split(separator: " ").last ?? ""
            return "\(file) · \(lines)"
        }
        return String(line.prefix(96))
    }
    private var connectionOK: Bool?
    private var lastContextBadge = ""

    init(renderer: TextRenderer, library: ChatLibrary = ChatLibrary()) {
        self.library = library
        chat = ChatSession(root: nil)
        library.add(chat)
        self.renderer = renderer
        self.boldRenderer = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        self.monoRenderer = FontRegistry.shared.renderer(for: .mono) ?? renderer

        modelPill = AIActionPill(renderer: renderer, title: L("Model"), prominent: false)
        modelPill.showsChevron = true
        newChatButton = IconButton(.plus, glyph: "plus", side: 24, iconSize: 13, accessibility: L("New AI Chat")) {}
        historyButton = IconButton(.refresh, glyph: "history", side: 24, iconSize: 14, accessibility: L("Chat history")) {}
        editButton = IconButton(.pencil, glyph: "edit", side: 24, iconSize: 13, accessibility: L("Inline Edit with AI (\(KeyHint.primary("i")))")) {}
        settingsButton = IconButton(.settings, glyph: "settings", side: 24, iconSize: 13, accessibility: L("AI Settings")) {}
        modeButton = IconButton(.sidebar, glyph: "tool-chats", side: 24, iconSize: 16, accessibility: L("Open in the chat mode")) {}
        changesButton = IconButton(.code, glyph: "diff", side: 24, iconSize: 14, accessibility: L("Show changes")) {}
        projectLabel = Label(renderer, "", size: 13, role: .muted)

        previewPill = AIActionPill(renderer: renderer, title: L("Preview"), prominent: false)
        selectionPreview = Label(monoRenderer, "", size: 11, role: .secondary)
        selectionPreview.clipsToBounds = true
        contextPill = AIActionPill(renderer: renderer, title: L("No file"), prominent: false)
        modePill = AIActionPill(renderer: renderer, title: L("Ask"), prominent: false)
        modePill.showsChevron = true
        thinkingPill = AIActionPill(renderer: renderer, title: L("Thinking"), prominent: false)
        planPill = AIActionPill(renderer: renderer, title: L("Changes"), prominent: false)
        processPill = AIActionPill(renderer: renderer, title: L("Run programs"), prominent: false)
        webPill = AIActionPill(renderer: renderer, title: L("Web"), prominent: false)
        chatTitle = Label(boldRenderer, L("New chat"), size: 13)
        statusBanner = Label(renderer, "", size: 11, role: .muted)
        statusBanner.wrapsContent = true

        transcript = AITranscriptContent(renderer: renderer, boldRenderer: boldRenderer, monoRenderer: monoRenderer)
        composerField = ComposerTextField(textRenderer: renderer, placeholder: L("Ask about your code…"))
        sendButton = IconButton(.arrowUp, glyph: "arrow-up", side: 28, iconSize: 16, accessibility: L("Send prompt")) {}
        addFilePill = AIActionPill(renderer: renderer, title: L("@ File"), prominent: false)
        mentionPopup = AIFileMentionPopup(renderer: renderer)
        opDraftCard = OpenProjectDraftCard(renderer: renderer, boldRenderer: boldRenderer)

        super.init()
        clipsToBounds = true
        sendSurface.isHitTestVisible = false
        promptField.fontSize = 13
        promptField.showsBackground = false
        statusDot.isHitTestVisible = false
        statusBanner.isHitTestVisible = false
        composerBg.isHitTestVisible = false
        composerBorder.isHitTestVisible = false

        scroll.axes = .vertical
        scroll.showsHorizontalIndicator = false
        scroll.setContent(transcript)
        scroll.onContentOffsetChange = { [weak self] in self?.userScrolled(to: $0.y) }

        for w in [
            statusDot, projectLabel, chatTitle, statusBanner, newChatButton, historyButton, editButton, settingsButton,
            modeButton, changesButton, topDivider,
            scroll,
            composerShadow, composerBorder, composerBg, composerField, sendSurface, sendButton,
            contextPill, previewPill, selectionPreview, addFilePill, modePill, modelPill, thinkingPill, planPill, processPill, webPill
        ] as [Widget] {
            addChild(w)
        }
        addChild(opDraftCard)
        opDraftCard.onReview = { [weak self] in self?.onReviewOpenProjectDraft() }
        opDraftCard.onDiscard = { [weak self] in
            self?.openProjectAgent?.discard()
            _ = self?.opDraftCard.update(agent: self?.openProjectAgent)
            self?.setNeedsLayout()
        }
        addChild(mentionPopup)
        addFilePill.onPress = { [weak self] in self?.triggerFileMentionPicker() }
        mentionPopup.onSelect = { [weak self] idx in self?.acceptMention(at: idx) }
        contextPill.hoverHint = L("Send the open file with the question")
        addFilePill.hoverHint = L("Attach a file of the project")
        previewPill.hoverHint = L("Show the selected code that is sent")
        modePill.hoverHint = L("Ask answers questions, Agent works in the project")
        modelPill.hoverHint = L("Choose the model")
        thinkingPill.hoverHint = L("Let the model think before it answers")
        planPill.hoverHint = L("Whether the agent may change files or only plans")
        processPill.hoverHint = L("Whether the agent may run programs")
        webPill.hoverHint = L("Whether the agent may open web pages")
        modePill.onPress = { [weak self] in self?.showModeMenu() }
        thinkingPill.onPress = { [weak self] in
            guard let self else { return }
            self.onToggleThinking(!self.aiSettings.chatThinking)
        }
        planPill.onPress = { [weak self] in
            guard let self else { return }
            self.agentPermissions.mode = self.agentPermissions.mode == .plan ? .changes : .plan
            self.updateAgentPills()
            self.onAgentSettingsChange(self.agentMode, self.agentPermissions)
        }
        processPill.onPress = { [weak self] in
            guard let self else { return }
            self.agentPermissions.allowProcesses.toggle()
            self.updateAgentPills()
            self.onAgentSettingsChange(self.agentMode, self.agentPermissions)
        }
        webPill.onPress = { [weak self] in
            guard let self else { return }
            self.agentPermissions.allowNetwork.toggle()
            self.updateAgentPills()
            self.onAgentSettingsChange(self.agentMode, self.agentPermissions)
        }
        transcript.onTake = { [weak self] in self.map { $0.onTakeCopy($0.chat) } }
        transcript.onReview = { [weak self] point in self.map { $0.onReviewCopy($0.chat, point) } }
        transcript.onRequest = { [weak self] in self.map { $0.onRequestCopy($0.chat) } }
        transcript.onUndo = { [weak self] index in self?.undoAgentChanges(at: index) }
        transcript.onOpenImage = { [weak self] url in self?.onOpenAgentFile(url) }
        transcript.onCopyMessage = { [weak self] index in self?.copyMessage(at: index) }
        transcript.onEdit = { [weak self] index in self?.editMessage(at: index) }
        transcript.onAgain = { [weak self] index, button in
            guard let self else { return }
            let (anchor, top) = menuAnchor(button)
            answerAgain(at: index, anchor: anchor, anchorTop: top)
        }
        transcript.onDelete = { [weak self] index, button in
            guard let self else { return }
            let (anchor, top) = menuAnchor(button)
            showDeleteMenu(at: index, anchor: anchor, anchorTop: top)
        }
        transcript.onMenu = { [weak self] index, anchor, selected in self?.showMessageMenu(at: index, anchor: anchor, selected: selected) }
        transcript.onTyping = { [weak self] event in
            guard let self else { return false }
            onFocusComposer()
            return promptField.handleKey(event)
        }
        transcript.onDragPast = { [weak self] distance in
            guard let self else { return }
            _ = scroll.scroll(by: CGPoint(x: 0, y: distance))
        }
        transcript.viewport = { [weak self] in self?.scroll.absoluteFrame ?? .zero }

        modelPill.onPress = { [weak self] in self?.showModelMenu() }
        newChatButton.onPress = { [weak self] in self?.newChat() }
        historyButton.onPress = { [weak self] in self?.showChatHistory() }
        editButton.onPress = { [weak self] in self?.onOpenInlineEdit() }
        settingsButton.onPress = { [weak self] in self?.onOpenSettings() }
        modeButton.onPress = { [weak self] in self?.onToggleMode() }
        changesButton.onPress = { [weak self] in self?.onShowChanges() }
        previewPill.onPress = { [weak self] in
            guard let self else { return }
            showingSelection.toggle()
            refreshContextPill()
        if opDraftCard.update(agent: openProjectAgent) { setNeedsLayout() }
            setNeedsLayout()
        }
        contextPill.onPress = { [weak self] in
            guard let self else { return }
            self.onToggleFileContext(!self.aiSettings.includeActiveFileContext)
        }

        composerField.hasActivePopup = { [weak self] in
            !(self?.mentionCandidates.isEmpty ?? true)
        }
        composerField.onInterceptKey = { [weak self] event in
            self?.handleMentionKey(event) ?? false
        }
        promptField.onSubmit = { [weak self] text in
            self?.sendPrompt(text)
        }
        promptField.onFocusChange = { [weak self] focused in
            self?.promptFocused = focused
            if !focused { self?.keepDraft() }
            self?.setNeedsLayout()
        }
        promptField.onChange = { [weak self] _ in
            self?.updateFileMentions()
            self?.setNeedsLayout()
        }
        sendButton.onPress = { [weak self] in
            guard let self else { return }
            if self.isStreaming {
                self.stopStreaming()
            } else {
                self.sendPrompt(self.promptField.text)
            }
        }

        transcript.onCopy = { [weak self] code in self?.onCopyCode(code) }
        transcript.onInsert = { [weak self] code in self?.onInsertCode(code) }
        transcript.onReplace = { [weak self] code in self?.onReplaceSelection(code) }

        syncSettings(aiSettings)
        updateAgentPills()
    }

    private func updatePills() {
        let options: [(AIActionPill, AssetIcon.Source)] = [
            (addFilePill, .glyph("plus")), (thinkingPill, .glyph("bulb")), (contextPill, .file(editorContext?.fileName ?? "")),
            (planPill, .glyph("edit")), (processPill, .glyph("tool-terminal")), (webPill, .glyph("fetch"))
        ]
        for (pill, icon) in options { pill.icon = pill === contextPill && editorContext == nil ? nil : icon }
        addFilePill.title = ""
        addFilePill.accessibilityLabel = L("@ File")
        updateAgentPills()
    }

    // MARK: - Agent mode

    func setAgentMode(_ on: Bool) {
        if databaseOnly && on {
            guard !isStreaming else { return }
            newChat()
        }
        guard on != agentMode else { return }
        stopStreaming()
        agentMode = on
        updateAgentPills()
        promptField.placeholder = on ? L("Describe a task for the agent…") : L("Ask about your code…")
        onAgentSettingsChange(agentMode, agentPermissions)
        setNeedsLayout()
    }

    /// Gives the agent a task started from another panel. While an answer is being written the
    /// prompt waits in the composer instead. A task of its own gets a new chat; the shown one goes on working.
    func runAgent(_ prompt: String, inNewChat: Bool = false) {
        if inNewChat { newChat() }
        if databaseOnly {
            guard !isStreaming else { return }
            newChat()
        }
        if isStreaming { focusComposer(prefill: prompt); return }
        agentPermissions.mode = .changes
        if agentMode { updateAgentPills(); onAgentSettingsChange(true, agentPermissions) } else { setAgentMode(true) }
        sendPrompt(prompt)
    }

    /// Leave the draft editable. Only a later send action should contact the provider.
    func prepareDatabasePrompt(_ draft: String) -> Bool {
        guard !isStreaming, !chat.questions.isWaiting else { return false }
        newChat(database: true)
        promptField.text = draft
        promptField.moveCursor(by: Int.max)
        setNeedsLayout()
        return true
    }

    /// Prepares the prompt box for typing, optionally filling it with `prefill` and moving the caret to the end.
    func focusComposer(prefill: String? = nil) {
        if let prefill {
            if databaseOnly && editingTurn == nil {
                guard !isStreaming else { return }
                newChat()
            }
            promptField.text = prefill
            promptField.moveCursor(by: Int.max)
        }
        refreshContextPill()
        if opDraftCard.update(agent: openProjectAgent) { setNeedsLayout() }
        setNeedsLayout()
    }

    // MARK: - @ File Mentions

    private func triggerFileMentionPicker() {
        let text = promptField.text
        let needsSpace = !text.isEmpty && !(text.last?.isWhitespace ?? false)
        promptField.text = text + (needsSpace ? " @" : "@")
        promptField.moveCursor(by: Int.max)
        onFocusComposer()
        updateFileMentions()
    }

    private func updateFileMentions() {
        guard !databaseOnly else { return }
        guard let match = AIContextBuilder.activeFileMention(in: promptField.text, caret: promptField.caretIndex) else {
            dismissMentions()
            return
        }
        mentionRange = match.range
        mentionCandidates = fileSearchProvider(match.query)
        mentionSelectedIndex = min(mentionSelectedIndex, max(0, mentionCandidates.count - 1))
        mentionPopup.configure(candidates: mentionCandidates, selectedIndex: mentionSelectedIndex)
        setNeedsLayout()
    }

    private func dismissMentions() {
        guard !mentionCandidates.isEmpty || mentionRange != nil else { return }
        mentionRange = nil
        mentionCandidates = []
        mentionSelectedIndex = 0
        mentionPopup.configure(candidates: [], selectedIndex: 0)
        setNeedsLayout()
    }

    private func handleMentionKey(_ event: KeyEvent) -> Bool {
        guard event.phase == .down, !mentionCandidates.isEmpty else { return false }
        switch event.key {
        case .up:
            mentionSelectedIndex = (mentionSelectedIndex - 1 + mentionCandidates.count) % mentionCandidates.count
            mentionPopup.configure(candidates: mentionCandidates, selectedIndex: mentionSelectedIndex)
            return true
        case .down:
            mentionSelectedIndex = (mentionSelectedIndex + 1) % mentionCandidates.count
            mentionPopup.configure(candidates: mentionCandidates, selectedIndex: mentionSelectedIndex)
            return true
        case .return where !event.modifiers.contains(.shift), .tab:
            acceptMention(at: mentionSelectedIndex)
            return true
        case .escape:
            dismissMentions()
            return true
        default:
            return false
        }
    }

    private func acceptMention(at index: Int) {
        guard mentionCandidates.indices.contains(index) else { return }
        let candidate = mentionCandidates[index]
        if !attachedFiles.contains(where: { $0.relativePath == candidate.relativePath }) {
            attachedFiles.append(candidate)
            rebuildAttachedFilePills()
        }
        if let range = mentionRange {
            promptField.replaceCharacters(in: range, with: "@\(candidate.relativePath) ")
        }
        dismissMentions()
        onFocusComposer()
        setNeedsLayout()
    }

    private func removeAttachedFile(relativePath: String) {
        attachedFiles.removeAll { $0.relativePath == relativePath }
        rebuildAttachedFilePills()
        setNeedsLayout()
    }

    private func clearAttachedFiles() {
        guard !attachedFiles.isEmpty else { return }
        attachedFiles.removeAll()
        rebuildAttachedFilePills()
    }

    private func rebuildAttachedFilePills() {
        for pill in attachedFilePills { pill.removeFromParent() }
        attachedFilePills = attachedFiles.map { file in
            let pill = AIActionPill(renderer: renderer, title: "\(file.name) ×", prominent: false)
            pill.isActiveTint = true
            let path = file.relativePath
            pill.onPress = { [weak self] in self?.removeAttachedFile(relativePath: path) }
            addChild(pill)
            return pill
        }
        // Keep the mention popup above dynamically added pills.
        mentionPopup.removeFromParent()
        addChild(mentionPopup)
    }

    func qaAllowPrograms() {
        agentPermissions.allowProcesses = true
        updateAgentPills()
    }

    private typealias ToolLine = [(AIActionPill, x: CGFloat, width: CGFloat)]

    /// The options below the prompt, in as few lines as they need: one, two, two where some show only their icon, or three
    /// in a very narrow panel. The names of the file and the model are cut before that. The send button follows the last line.
    private func toolLines(width: CGFloat, sendSide: CGFloat) -> [ToolLine] {
        let permissions = agentMode ? [planPill, processPill, webPill] : []
        let first = (databaseOnly ? [] : [addFilePill]) + [contextPill], room = width - sendSide - 8
        func line(_ left: [AIActionPill], _ right: [AIActionPill], _ width: CGFloat, least: [(AIActionPill, CGFloat)], isForced: Bool = false) -> ToolLine? {
            let pills = left + right
            var widths = pills.map { min($0 === contextPill ? 240 : .infinity, $0.sizeThatFits(CGSize(width: 1000, height: 28)).width) }
            var excess = widths.reduce(0, +) + CGFloat(max(0, pills.count - 1)) * 4 - width
            for (pill, least) in least where excess > 0 {
                guard let index = pills.firstIndex(where: { $0 === pill }) else { continue }
                let cut = min(excess, max(0, widths[index] - least))
                widths[index] -= cut
                excess -= cut
            }
            guard excess <= 0 || isForced else { return nil }
            var x: CGFloat = 0, result: ToolLine = []
            for (index, pill) in pills.enumerated() {
                if index == left.count { x = max(x, width - widths[index...].reduce(0, +) - CGFloat(right.count - 1) * 4) }
                result.append((pill, x, widths[index]))
                x += widths[index] + 4
            }
            return result
        }
        func showIcons(_ only: Bool) { for pill in permissions + [thinkingPill] { pill.showsOnlyIcon = only } }
        showIcons(false)
        if let one = line(first + [modePill] + permissions, [thinkingPill, modelPill], room, least: []) { return [one] }
        let top = agentMode ? first + [modePill] : first, bottom = agentMode ? permissions : [modePill]
        for only in [false, true] {
            showIcons(only)
            if let one = line(top, [], width, least: [(contextPill, 80)]),
               let two = line(bottom, [thinkingPill, modelPill], room, least: only ? [(modelPill, 70)] : []) { return [one, two] }
        }
        return [line(first, [], width, least: [(contextPill, 40)], isForced: true) ?? [],
                line([modePill], [modelPill], width, least: [(modelPill, 40)], isForced: true) ?? [],
                line(permissions + [thinkingPill], [], room, least: [], isForced: true) ?? []]
    }

    private func updateAgentPills() {
        modePill.title = !agentMode ? L("Ask") : chat.summary.copy == nil && !chat.isCopyBusy ? L("Agent") : L("Agent in a copy")
        modePill.isActiveTint = agentMode
        // Next to each other in one line the options are short: their background tells whether they are on.
        planPill.title = agentPermissions.mode == .plan ? L("Plan only") : L("Edits")
        planPill.isActiveTint = agentPermissions.mode == .changes
        processPill.isActiveTint = agentPermissions.allowProcesses
        processPill.title = L("Programs")
        webPill.isActiveTint = agentPermissions.allowNetwork
        webPill.title = L("Web")
        setNeedsLayout()
    }

    /// Says why nothing was sent and puts the text back.
    private func refuse(_ reason: String, _ text: String, files: [AIFileCandidate]) {
        connectionStatusText = reason
        statusBanner.string = reason
        promptField.text = text
        promptField.moveCursor(by: Int.max)
        attachedFiles = files
        rebuildAttachedFilePills()
        setNeedsLayout()
    }

    /// Gives a task to an agent of its own: a new chat, which starts as soon as its copy of the project is made.
    /// Nil when that is not possible.
    func assign(_ task: AIAttachedTask, title: String, prompt: String, branch: String) -> ChatSession? {
        newChat()
        guard chat.root != nil, !chat.isCopyBusy, chat.summary.copy == nil else { return nil }
        agentPermissions.mode = .changes
        agentMode = true
        updateAgentPills()
        onAgentSettingsChange(true, agentPermissions)
        chat.summary.title = title
        chat.summary.isRenamed = true
        topic = title
        chat.assignment = (task, prompt, branch)
        onMakeCopy(chat)
        return chat
    }

    /// The copy is ready. The user may look at another chat by now.
    func begin(_ session: ChatSession) {
        guard let work = session.assignment else { return }
        session.assignment = nil
        sendAgentPrompt(work.prompt, files: [], task: work.task, in: session)
    }

    /// `session`: a chat that starts by itself, on the screen or not; without one the shown chat got the text from the user.
    private func sendAgentPrompt(_ text: String, files: [AIFileCandidate], task: AIAttachedTask?, in session: ChatSession? = nil) {
        let chat = session ?? self.chat, isShown = chat === self.chat
        func refuse(_ reason: String) {
            guard session != nil else { return self.refuse(reason, text, files: files) }
            // An answer that failed can be asked for again.
            let turn = UUID()
            var reply = AIMessageEntry(isUser: false, turn: turn, content: "")
            reply.isAgent = true
            reply.error = reason
            chat.entries += [AIMessageEntry(isUser: true, turn: turn, task: task, content: text), reply]
            chat.touch()
            if isShown { rebuildTranscript(scrollToBottom: true) } else { onChatNeedsAttention(chat, false) }
        }
        guard let root = chat.workRoot else { return refuse(L("Open a project folder to use the agent.")) }
        guard !chat.isCopyBusy else { return refuse(L("The copy of the project is not ready yet.")) }
        guard FileManager.default.fileExists(atPath: root.path) else {
            return refuse(L("The project folder was not found: \(WorkspacePaths.display(root))"))
        }
        if let reason = library.refusal(for: chat, writes: agentPermissions.mode == .changes) { return refuse(reason) }
        let profile = aiSettings.activeChatProfile
        guard let runner = chat.makeRunner(configuration: AgentConfiguration(profile: profile, thinking: aiSettings.chatThinking),
                                           limits: AgentReadLimits.forContextWindow(profile.contextWindow)) else { return }
        let discoverImages = runner.toolbox.images == nil
        // The language servers know the open project, not its copies.
        if runner.toolbox.code == nil, chat.summary.copy == nil { runner.toolbox.code = makeCodeService() }
        if chat.summary.copy == nil {
            let history = testHistory(root), report = onAgentTests
            runner.toolbox.testHistory = history
            runner.toolbox.onTests = { report(root, $0, $1, $2, history) }
        }
        runner.toolbox.openProject = openProjectAgent
        runner.toolbox.mcp = mcp
        let questions = chat.questions
        runner.toolbox.askUser = { _, _ in await questions.wait() }

        let turn = UUID()
        chat.entries.append(AIMessageEntry(isUser: true, turn: turn, files: files, task: task, content: text))
        var reply = AIMessageEntry(isUser: false, turn: turn, content: "")
        reply.isAgent = true
        chat.entries.append(reply)
        chat.writesFiles = agentPermissions.mode == .changes
        chat.beginAnswer()
        if isShown {
            connectionStatusText = ""
            updateSendButton()
            rebuildTranscript(scrollToBottom: true)
        }

        let missingRefs = files.map(\.relativePath).filter { !text.contains($0) }
        var agentInput = missingRefs.isEmpty ? text : "Referenced files: \(missingRefs.joined(separator: ", "))\n\n\(text)"
        // A task from elsewhere is not about the file that happens to be open.
        if session == nil, aiSettings.includeActiveFileContext, let ctx = editorContext {
            let budget = min(48_000, max(2048, min(aiSettings.fileContextKB * 1024, profile.contextWindow - profile.maxOutputTokens)))
            agentInput = ctx.agentContext(maxBytes: budget) + "\n\nUser request:\n" + agentInput
        }
        if let task { agentInput = task.text + "\n\n" + agentInput }
        let buffer = chat.agentBuffer
        let gen = buffer.reset()
        let wake = self.wake
        let permissions = agentPermissions
        let previous = chat.lastAgentTask
        let run = Task.detached(priority: .userInitiated) { [agentInput] in
            // A stopped run still writes to the same conversation until it ends.
            await previous?.value
            if discoverImages, runner.toolbox.images == nil {
                runner.toolbox.images = await AgentImageService.discover(profile: profile)
            }
            let result = await runner.run(agentInput, turn: turn, permissions: permissions) { event in
                buffer.append(event, generation: gen)
                wake()
            }
            buffer.finish(result, generation: gen)
            wake()
        }
        chat.agentTask = run
        chat.lastAgentTask = run
    }

    private func undoAgentChanges(at index: Int) {
        guard entries.indices.contains(index), !entries[index].undone, !entries[index].changes.isEmpty else { return }
        if isStreaming && index == entries.lastIndex(where: { $0.isAgent }) { return }
        let changes = entries[index].changes
        if let root = chat.workRoot { onAgentWillUndo(changes, root) }
        let failed = chat.undo(changes)
        entries[index].undone = true
        entries[index].steps.append(AgentStepRow(
            id: "undo", text: failed.isEmpty ? L("Changes undone") : L("Undone except: ") + failed.joined(separator: ", ") + L(" (changed since)"), state: .note))
        if let root = chat.workRoot { onAgentFilesChanged(changes, root, false) }
        chat.needsSave = true
        rebuildTranscript(scrollToBottom: false)
    }

    /// Takes back what the shown chat did to one file.
    func undo(_ file: ChatFileChange) {
        guard !isStreaming, let root = chat.workRoot else { return }
        let ids = Set(file.ids)
        let changes = entries.flatMap(\.changes).filter { ids.contains($0.id) }
        guard !changes.isEmpty, let last = entries.lastIndex(where: { $0.changes.contains { ids.contains($0.id) } }) else { return }
        onAgentWillUndo(changes, root)
        let failed = chat.undo(changes)
        if failed.isEmpty {
            for index in entries.indices { entries[index].changes.removeAll { ids.contains($0.id) } }
        }
        entries[last].steps.append(AgentStepRow(
            id: UUID().uuidString, text: failed.isEmpty ? L("Changes in \(file.path) undone") : L("\(file.path) was changed since, so it was not undone"), state: .note))
        onAgentFilesChanged(changes, root, false)
        chat.needsSave = true
        rebuildTranscript(scrollToBottom: false)
    }

    func syncSettings(_ settings: AISettings) {
        aiSettings = settings
        if !databaseOnly && agentMode != settings.agentMode {
            stopStreaming()
            agentMode = settings.agentMode
        }
        agentPermissions.mode = settings.agentPlanOnly ? .plan : .changes
        agentPermissions.allowProcesses = settings.agentAllowProcesses
        agentPermissions.allowNetwork = settings.agentAllowNetwork
        promptField.placeholder = agentMode ? L("Describe a task for the agent…") : L("Ask about your code…")
        updateAgentPills()
        let profile = settings.activeChatProfile
        modelPill.title = profile.name
        thinkingPill.isActiveTint = settings.chatThinking
        thinkingPill.title = L("Thinking")
        let hasKey = !profile.resolvedAPIKey().isEmpty || !profile.baseURL.contains("deepseek.com")
        if connectionOK == nil {
            connectionStatusText = hasKey ? "" : L("API key missing (set it in Settings)")

        }
        statusBanner.string = connectionStatusText
        refreshContextPill()
        if opDraftCard.update(agent: openProjectAgent) { setNeedsLayout() }
        setNeedsLayout()
    }

    func refreshContextPill() {
        let ctx = editorContext
        let enabled = !databaseOnly && aiSettings.includeActiveFileContext
        let selection = enabled ? ctx?.selectedText ?? "" : ""
        let nextTitle: String
        if databaseOnly {
            nextTitle = L("SQL · No files")
        } else if !enabled {
            nextTitle = ctx.map { L("\($0.fileName) · Off") } ?? L("Context: Off")
        } else if let ctx {
            nextTitle = ctx.fileName + (ctx.selectedLines.map { " · " + $0 } ?? "")
        } else {
            nextTitle = L("No file")
        }
        let selected = !selection.isEmpty
        if selected != hasSelection {
            hasSelection = selected
            setNeedsLayout()
        }
        if !selected { showingSelection = false }
        previewPill.title = showingSelection ? L("Hide") : L("Preview")
        let preview = showingSelection ? String(selection.prefix(1200)) : ""
        if selectionPreview.string != preview {
            selectionPreview.string = preview
            setNeedsLayout()
        }
        if nextTitle != lastContextBadge {
            lastContextBadge = nextTitle
            contextPill.title = nextTitle
            contextPill.isActiveTint = aiSettings.includeActiveFileContext && ctx != nil
            updatePills()
        }
    }

    // MARK: - Chats

    /// The language servers for a new agent; nil leaves it with text search.
    var makeCodeService: () -> (any AgentCodeService)? = { nil }
    /// Where the runs of a project's tests are remembered; nil when the user keeps no local history.
    var testHistory: (URL) -> TestHistory? = { _ in nil }
    /// The agent ran tests in the project itself. Called on any thread.
    var onAgentTests: @Sendable (URL, TestTarget, TestAction, TestRunReport, TestHistory?) -> Void = { _, _, _, _, _ in }
    /// The user asked for a chat's new name.
    var onRenameChat: (ChatSummary) -> Void = { _ in }
    /// A chat that is not on the screen finished or asks something.
    var onChatNeedsAttention: (ChatSession, _ asks: Bool) -> Void = { _, _ in }
    /// The user's MCP servers, for every chat.
    let mcp = MCPHub()
    var onMakeCopy: (ChatSession) -> Void = { _ in }
    var onEditServers: () -> Void = {}
    var onTakeCopy: (ChatSession) -> Void = { _ in }
    var onOpenCopy: (ChatSession) -> Void = { _ in }
    /// Show what the copy changed; a list of files opens at the point.
    var onReviewCopy: (ChatSession, CGPoint) -> Void = { _, _ in }
    /// Open a pull request with the changes of the copy, or add them to the open one.
    var onRequestCopy: (ChatSession) -> Void = { _ in }
    var onBrowse: (URL) -> Void = { _ in }

    /// The copy of a chat came, went or got a note.
    func copyChanged(_ session: ChatSession, status: String) {
        session.needsSave = true
        guard session === chat else { return }
        connectionStatusText = status
        statusBanner.string = status
        updateAgentPills()
        // The buttons below the answer depend on the copy.
        rebuildTranscript(scrollToBottom: false)
        setNeedsLayout()
    }

    /// The shown chat is another one now.
    var onShowChat: () -> Void = {}

    private func showChatHistory() {
        let (anchor, top) = menuAnchor(historyButton)
        var items: [DropdownMenuOverlay.Item] = [
            .action(icon: .plus, title: L("New chat")) { [weak self] in self?.newChat() },
            .separator
        ]
        let root = chat.root ?? workspaceRootProvider()
        for summary in library.summaries(of: root).prefix(20) {
            let session = library.opened(summary.id)
            let mark = session?.isWaiting == true ? L("asks") : session?.isStreaming == true ? L("working") : summary.age()
            items.append(.action(icon: summary.id == chat.id ? .check : nil,
                                 dot: summary.id != chat.id && (summary.isUnread || session?.isStreaming == true) ? ChillPalette.of(theme).accent : nil,
                                 title: String(summary.title.prefix(40)), shortcut: mark) { [weak self] in self?.openChat(summary.id) })
        }
        if !chat.isBlank {
            items += [.separator,
                      .action(icon: .pencil, title: L("Rename chat…")) { [weak self] in self.map { $0.onRenameChat($0.chat.summary) } },
                      .action(icon: .trash, title: L("Delete chat")) { [weak self] in self.map { $0.deleteChat($0.chat.id) } }]
        }
        items += [.separator, .action(icon: .refresh, title: L("Test AI connection")) { [weak self] in self?.testConnection() }]
        onShowMenu(anchor, top, 340, items)
    }

    /// An empty chat in the open project. The one on the screen goes on working.
    func newChat(in root: URL? = nil, withoutProject: Bool = false, database: Bool = false) {
        let root = withoutProject ? nil : root ?? workspaceRootProvider()
        if chat.isBlank, !chat.isStreaming, chat.databaseOnly == database {
            chat.root = root
            chat.summary.project = root.map(WorkspacePaths.display)
            rebuildTranscript(scrollToBottom: true)
            onShowChat()
            return
        }
        let next = ChatSession(root: root)
        next.databaseOnly = database
        next.agentMode = !database && aiSettings.agentMode
        library.add(next)
        show(next)
    }

    @discardableResult func openChat(_ id: UUID) -> Bool {
        guard let next = library.session(id) else { return false }
        show(next)
        return true
    }

    /// Deletes a chat; an agent working in it is stopped, the files it changed stay as they are.
    func deleteChat(_ id: UUID) {
        if id == chat.id {
            // The next chat of the project takes its place.
            let next = library.summaries(of: chat.root).first { $0.id != id }.flatMap { library.session($0.id) } ?? {
                let blank = ChatSession(root: chat.root)
                blank.agentMode = aiSettings.agentMode
                library.add(blank)
                return blank
            }()
            show(next)
        }
        library.delete(id)
    }

    func renameChat(_ id: UUID, to title: String) {
        library.rename(id, to: title)
        topic = chat.summary.title
    }

    /// The window opened another folder: back to the chat that was used there.
    func projectChanged(to root: URL?, chat id: UUID?) {
        if chat.entries.isEmpty {
            chat.root = root
            chat.summary.project = root.map(WorkspacePaths.display)
        }
        guard ChatLibrary.key(chat.root) != ChatLibrary.key(root) || chat.isBlank else { return }
        if let id, id != chat.id, openChat(id) { return }
        if ChatLibrary.key(chat.root) != ChatLibrary.key(root) { newChat(in: root) }
    }

    private func show(_ next: ChatSession) {
        guard next !== chat else { return }
        cancelEditing()
        chat.draft = promptField.text
        library.save(chat)
        library.dropIfBlank(chat)
        dismissMentions()
        showingSelection = false
        transcript.clearSelection()
        transcript.setMessages([])
        chat = next
        library.markRead(next.id)
        contextPill.isEnabled = !databaseOnly
        modePill.isEnabled = !databaseOnly
        rebuildAttachedFilePills()
        promptField.text = next.draft
        promptField.moveCursor(by: Int.max)
        promptField.placeholder = agentMode ? L("Describe a task for the agent…") : L("Ask about your code…")
        connectionStatusText = ""
        updateAgentPills()
        // The mode is remembered for the next chat; settings that agree with the chat never stop it.
        if !databaseOnly, agentMode != aiSettings.agentMode { onAgentSettingsChange(agentMode, agentPermissions) }
        updateSendButton()
        refreshContextPill()
        if opDraftCard.update(agent: openProjectAgent) { setNeedsLayout() }
        rebuildTranscript(scrollToBottom: true)
        setNeedsLayout()
        onShowChat()
    }

    func stopStreaming() {
        guard isStreaming else { return }
        chat.stop()
        rebuildTranscript(scrollToBottom: followsEnd)
        updateSendButton()
    }
    func testConnection() {
        let profile = aiSettings.activeChatProfile
        connectionStatusText = L("Testing \(profile.name)…")
        statusBanner.string = connectionStatusText
        setNeedsLayout()

        let wake = self.wake
        let box = AIStreamBuffer()
        let gen = box.reset()
        pendingTestBox = box
        Task.detached(priority: .userInitiated) {
            do {
                let result = try await AIClient.shared.fetchModels(profile: profile)
                let names = result.models.prefix(3).map(\.id).joined(separator: ", ")
                let summary = result.models.isEmpty
                    ? L("Connected (\(result.latencyMs) ms)")
                    : L("Connected · \(result.models.count) models (\(result.latencyMs) ms): \(names)")
                box.append(.delta(content: summary, reasoning: "", metrics: AIStreamMetrics()), generation: gen)
                box.append(.completed(AIStreamMetrics()), generation: gen)
            } catch {
                box.append(.failed(L("Connection failed: \(error.localizedDescription)")), generation: gen)
            }
            wake()
        }
    }

    private var pendingTestBox: AIStreamBuffer?

    func sendPrompt(_ rawText: String) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard aiSettings.enabled else {
            connectionStatusText = L("AI is disabled in Settings.")
            statusBanner.string = connectionStatusText
            setNeedsLayout()
            return
        }

        if !databaseOnly && chat.questions.isWaiting {
            promptField.text = ""
            entries.insert(AIMessageEntry(isUser: true, turn: entries.last?.turn ?? UUID(), content: text),
                           at: max(0, entries.count - 1))
            chat.questions.answer(text)
            rebuildTranscript(scrollToBottom: true)
            return
        }
        dismissMentions()
        stopStreaming()
        let files = databaseOnly ? [] : attachedFiles
        clearAttachedFiles()
        promptField.text = ""
        if let turn = editingTurn {
            editingTurn = nil
            draftBeforeEditing = ""
            forget(from: turn)
        }
        send(text, files: files, task: databaseOnly ? nil : attachedTask)
    }

    private func send(_ text: String, files: [AIFileCandidate], task: AIAttachedTask?) {
        if agentMode && !databaseOnly {
            sendAgentPrompt(text, files: files, task: task)
            return
        }

        let profile = aiSettings.activeChatProfile
        let ctx = editorContext
        let taskPayload = task.map { [AIAttachedFile(relativePath: "OpenProject task #\($0.id)", language: "text", content: $0.text)] } ?? []
        let attachedPayloads: [AIAttachedFile] = taskPayload + files.compactMap { file in
            guard let content = fileContentProvider(file.url) else { return nil }
            let lang = SourceLanguage(fileName: file.name).rawValue
            return AIAttachedFile(relativePath: file.relativePath, language: lang, content: content)
        }

        if let reason = library.refusal(for: chat, writes: false) { return refuse(reason, text, files: files) }
        connectionStatusText = ""
        let turn = UUID()
        entries.append(AIMessageEntry(isUser: true, turn: turn, files: files, task: task, content: text))
        entries.append(AIMessageEntry(isUser: false, turn: turn, content: ""))

        // A question whose answer was deleted or failed is left out together with it.
        let answered = Set(entries.filter { !$0.isUser && !$0.content.isEmpty }.map(\.turn))
        let history: [AIChatMessage] = entries.dropLast().compactMap { entry in
            guard entry.turn == turn || (answered.contains(entry.turn) && !entry.content.isEmpty) else { return nil }
            return AIChatMessage(role: entry.isUser ? .user : .assistant, content: entry.content)
        }
        let messages = AIContextBuilder.buildChatMessages(
            profile: profile,
            history: history,
            editorContext: ctx,
            includeFileContext: !databaseOnly && aiSettings.includeActiveFileContext,
            fileContextBytes: aiSettings.fileContextKB * 1024,
            attachedFiles: attachedPayloads
        )

        chat.writesFiles = false
        chat.beginAnswer()
        updateSendButton()
        rebuildTranscript(scrollToBottom: true)

        let buffer = chat.streamBuffer
        let gen = buffer.reset()
        let wake = self.wake
        chat.streamTask = AIClient.shared.streamChat(profile: profile, messages: messages,
                                                thinking: aiSettings.chatThinking) { event in
            buffer.append(event, generation: gen)
            wake()
        }
    }

    // MARK: - Messages

    /// The question being edited: sending replaces it and everything after it.
    private(set) var editingTurn: UUID? {
        didSet {
            guard editingTurn != oldValue else { return }
            editingPill?.removeFromParent()
            editingPill = editingTurn.map { _ in
                let pill = AIActionPill(renderer: renderer, title: L("Editing a message  ✕"), prominent: false)
                pill.isActiveTint = true
                pill.onPress = { [weak self] in self?.cancelEditing() }
                addChild(pill)
                return pill
            }
            setNeedsLayout()
        }
    }
    private var editingPill: AIActionPill?
    private var draftBeforeEditing = ""

    private func cancelEditing() {
        guard editingTurn != nil else { return }
        editingTurn = nil
        promptField.text = draftBeforeEditing
        promptField.moveCursor(by: Int.max)
        draftBeforeEditing = ""
        clearAttachedFiles()
    }

    private func isQuestion(_ index: Int) -> Bool {
        entries[index].isUser && entries.firstIndex { $0.turn == entries[index].turn } == index
    }

    func copyMessage(at index: Int) {
        guard entries.indices.contains(index) else { return }
        onCopyCode(entries[index].content.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func editMessage(at index: Int) {
        guard !isStreaming, entries.indices.contains(index), isQuestion(index) else { return }
        if editingTurn == nil { draftBeforeEditing = promptField.text }
        editingTurn = entries[index].turn
        attachedFiles = entries[index].files
        rebuildAttachedFilePills()
        focusComposer(prefill: entries[index].content)
        dismissMentions()
        onFocusComposer()
    }

    /// Deletes an answer, or a question together with its answer.
    func deleteMessage(at index: Int) {
        guard !isStreaming, entries.indices.contains(index) else { return }
        let turn = entries[index].turn
        if isQuestion(index) { entries.removeAll { $0.turn == turn } } else { entries.remove(at: index) }
        chat.forget(turn)
        chat.needsSave = true
        if editingTurn == turn { cancelEditing() }
        transcript.clearSelection()
        rebuildTranscript(scrollToBottom: false)
    }

    /// Removes a question and everything after it, also from what the agent remembers.
    private func forget(from turn: UUID) {
        guard let first = entries.firstIndex(where: { $0.turn == turn }) else { return }
        for turn in Set(entries[first...].map(\.turn)) { chat.forget(turn) }
        entries.removeSubrange(first...)
        transcript.clearSelection()
    }

    /// Asks the question of a message again. `anchor` is where a choice opens when more than the
    /// answer is at stake: later messages, or files that the agent changed.
    func answerAgain(at index: Int, anchor: CGPoint, anchorTop: CGFloat) {
        guard !isStreaming, entries.indices.contains(index) else { return }
        let turn = entries[index].turn
        guard let first = entries.firstIndex(where: { $0.turn == turn }), entries[first].isUser else { return }
        let question = entries[first]
        let later = entries[first...].filter { $0.turn != turn }.count
        let changed = entries.indices.filter { $0 >= first && !entries[$0].undone && !entries[$0].changes.isEmpty }
        let again: (Bool) -> Void = { [weak self] undo in
            guard let self, !isStreaming, entries.contains(where: { $0.turn == turn }) else { return }
            if undo { for index in changed.reversed() { undoAgentChanges(at: index) } }
            if let editingTurn, entries.drop(while: { $0.turn != turn }).contains(where: { $0.turn == editingTurn }) { cancelEditing() }
            forget(from: turn)
            send(question.content, files: question.files, task: question.task)
        }
        if later == 0, changed.isEmpty { again(false); return }
        let rest = later == 0 ? "" : L(" · removes \(later) later \(later == 1 ? "message" : "messages")")
        let items: [DropdownMenuOverlay.Item] = changed.isEmpty
            ? [.action(icon: .refresh, title: L("Answer again") + rest) { again(false) }]
            : [.action(icon: .refresh, title: L("Undo file changes and answer again") + rest) { again(true) },
               .action(icon: nil, title: L("Keep file changes and answer again") + rest) { again(false) }]
        onShowMenu(anchor, anchorTop, later == 0 ? 300 : 460, items)
    }

    private func showDeleteMenu(at index: Int, anchor: CGPoint, anchorTop: CGFloat) {
        guard !isStreaming, entries.indices.contains(index) else { return }
        onShowMenu(anchor, anchorTop, 260, [
            .action(icon: .trash, title: isQuestion(index) ? L("Delete question and answer") : L("Delete this answer")) { [weak self] in
                self?.deleteMessage(at: index)
            }
        ])
    }

    private func showMessageMenu(at index: Int, anchor: CGPoint, selected: String) {
        guard entries.indices.contains(index) else { return }
        let entry = entries[index], question = isQuestion(index)
        var items: [DropdownMenuOverlay.Item] = []
        if !selected.isEmpty {
            items.append(.action(icon: .file, title: L("Copy selection"), shortcut: KeyHint.primary("c")) { [weak self] in self?.onCopyCode(selected) })
        }
        if !entry.content.isEmpty {
            items.append(.action(icon: .file, title: L("Copy message")) { [weak self] in self?.copyMessage(at: index) })
        }
        if !isStreaming, question || !entry.isUser {
            if !items.isEmpty { items.append(.separator) }
            if question {
                items.append(.action(icon: .pencil, title: L("Edit and send again")) { [weak self] in self?.editMessage(at: index) })
            }
            items.append(.action(icon: .refresh, title: L("Answer again")) { [weak self] in
                self?.answerAgain(at: index, anchor: anchor, anchorTop: anchor.y)
            })
            items.append(.separator)
            items.append(.action(icon: .trash, title: question ? L("Delete question and answer") : L("Delete this answer")) { [weak self] in
                self?.deleteMessage(at: index)
            })
        }
        guard !items.isEmpty else { return }
        onShowMenu(anchor, anchor.y, 260, items)
    }

    /// Called from the IDE's frame loop. Flushes buffered streaming deltas at <=30 Hz so
    /// 70-90+ tok/s models render smoothly without layout thrashing.
    func tick() {
        refreshContextPill()
        if opDraftCard.update(agent: openProjectAgent) { setNeedsLayout() }
        if let box = pendingTestBox, let snap = box.drainIfReady(forceIntervalReached: true), snap.finished {
            pendingTestBox = nil
            if let err = snap.error {
                connectionOK = false
                connectionStatusText = err
            } else {
                connectionOK = true
                connectionStatusText = snap.content
            }
            statusBanner.string = connectionStatusText
            setNeedsLayout()
        }
        library.take()
        for session in library.active { advance(session) }
        library.saveChanged()
    }

    private func advance(_ session: ChatSession) {
        let isShown = session === chat
        let effects = session.drain()
        if !effects.changed.isEmpty, let root = session.workRoot { onAgentFilesChanged(effects.changed, root, true) }
        if isShown { for url in effects.opened { onOpenAgentFile(url) } }
        if session.isWaiting != session.askedAttention {
            session.askedAttention = session.isWaiting
            if session.isWaiting, !isShown { onChatNeedsAttention(session, true) }
            library.onChange()
        }
        if effects.isFinished {
            if isShown {
                if !session.isAgentAnswer { connectionOK = session.entries.last?.error == nil }
                connectionStatusText = ""
                updateSendButton()
            } else {
                session.summary.isUnread = true
                onChatNeedsAttention(session, false)
            }
        }
        if effects.isUpdated, isShown { rebuildTranscript(scrollToBottom: followsEnd) }
        // A chat nobody looks at needs no smooth timer.
        if let next = effects.next { wakeSoon(within: isShown ? next : 1) }
    }

    private func keepDraft() {
        guard chat.draft != promptField.text, editingTurn == nil else { return }
        chat.draft = promptField.text
        chat.needsSave = true
    }

    /// The IDE closes.
    func shutdown() {
        mcp.close()
        keepDraft()
        library.shutdown()
        mcp.close()
    }

    /// Runs a frame a little later. Answers take minutes, so the window must not draw all the time
    /// in between: new text wakes it by itself, and the timer has to move once a second.
    private func wakeSoon(within seconds: Double = 0.05) {
        let due = Date().addingTimeInterval(seconds)
        if let nextWake, nextWake > Date(), nextWake <= due { return }
        nextWake = due
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [wake] in wake() }
    }

    private func menuAnchor(_ widget: Widget) -> (CGPoint, CGFloat) {
        let frame = widget.absoluteFrame
        return (CGPoint(x: frame.minX, y: frame.maxY + 4), frame.minY)
    }

    private func showModeMenu() {
        let (anchor, top) = menuAnchor(modePill)
        let copy = chat.summary.copy, isFree = !chat.isStreaming && !chat.isCopyBusy
        var extra: [DropdownMenuOverlay.Item] = []
        if copy != nil {
            let address = copy?.request.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
            extra = [.separator,
                     .action(icon: .file, title: L("Review the changes"), enabled: isFree) { [weak self] in self.map { $0.onReviewCopy($0.chat, anchor) } },
                     .action(icon: .gitBranch, title: Self.requestTitle(copy), enabled: isFree) { [weak self] in self.map { $0.onRequestCopy($0.chat) } }]
            if let address { extra.append(.action(title: L("Open the pull request on GitHub")) { [weak self] in self?.onBrowse(address) }) }
            extra += [
                     .action(icon: .arrowDown, title: L("Take the changes into the project"), enabled: isFree) { [weak self] in self.map { $0.onTakeCopy($0.chat) } },
                     .action(icon: .folder, title: L("Open the copy as a project")) { [weak self] in self.map { $0.onOpenCopy($0.chat) } }]
        } else if chat.root != nil, !databaseOnly {
            // What the agent has read and changed so far is in the project.
            extra = [.separator, .action(icon: nil, title: L("Agent in its own copy (git worktree)"), enabled: isFree && chat.entries.isEmpty) { [weak self] in
                guard let self else { return }
                setAgentMode(true)
                onMakeCopy(chat)
            }]
        }
        onShowMenu(anchor, top, 340, [
            .action(icon: agentMode ? nil : .check, title: L("Ask — answers about your code")) { [weak self] in self?.setAgentMode(false) },
            .action(icon: agentMode ? .check : nil, title: L("Agent — reads, edits and runs in the project")) { [weak self] in
                self?.setAgentMode(true)
            }
        ] + extra)
    }

    private static func requestTitle(_ copy: GitCopy?) -> String {
        copy?.request == nil ? L("Open a pull request…") : L("Update the pull request…")
    }

    private func showModelMenu() {
        let (anchor, top) = menuAnchor(modelPill)
        var items: [DropdownMenuOverlay.Item] = aiSettings.profiles.map { profile in
            let active = profile.id == aiSettings.activeChatProfileID
            return .action(icon: active ? .check : nil, title: "\(profile.name) · \(profile.contextBadge)") { [weak self] in
                self?.connectionOK = nil
                self?.onSelectProfile(profile.id)
            }
        }
        items.append(.separator)
        items.append(.action(icon: .pencil, title: L("MCP servers for the agent…")) { [weak self] in self?.onEditServers() })
        items.append(.action(icon: .settings, title: L("Add or edit models…")) { [weak self] in self?.onOpenSettings() })
        onShowMenu(anchor, top, 280, items)
    }

    private func updateSendButton() {
        if isStreaming {
            sendButton.accessibilityLabel = L("Stop generation")
            sendButton.symbol = .stop
        } else {
            sendButton.accessibilityLabel = L("Send prompt")
            sendButton.symbol = .arrowUp
            sendButton.setGlyph("arrow-up")
        }
        setNeedsLayout()
    }

    private func rebuildTranscript(scrollToBottom: Bool) {
        let lastAgent = entries.lastIndex { $0.isAgent }
        let items = entries.enumerated().map { index, entry in
            let live = isStreaming && (entry.isAgent ? index == lastAgent : index == entries.count - 1)
            var model = AITranscriptContent.MessageModel(
                isUser: entry.isUser,
                content: entry.content,
                reasoning: entry.reasoning,
                metrics: entry.isAgent ? nil : entry.metrics,
                error: entry.error,
                isStreaming: live && !entry.isUser && entry.error == nil,
                waitingSeconds: !entry.isAgent && live && entry.content.isEmpty && entry.reasoning.isEmpty && !entry.isUser
                    && entry.error == nil ? max(0, chat.lastWaitSecond) : nil
            )
            model.isLast = index == entries.count - 1
            if !live, !entry.content.isEmpty { model.actions.insert(.copy) }
            if !isStreaming {
                let question = isQuestion(index)
                if question { model.actions.insert(.edit) }
                if question || !entry.isUser { model.actions.insert(.delete) }
                // A question that lost its answer can be asked again.
                if !entry.isUser || (question && !entries.contains { $0.turn == entry.turn && !$0.isUser }) { model.actions.insert(.again) }
            }
            if entry.isAgent {
                model.agent = AITranscriptContent.AgentModel(
                    steps: entry.steps.map(\.line) + (live && !entry.draft.isEmpty ? [L("… writing ") + entry.draft] : []),
                    plan: entry.plan.map { step in
                        switch step.status {
                        case .done: return "✓ " + step.step
                        case .skipped: return "– " + step.step
                        case .inProgress: return "→ " + step.step
                        case .pending: return "• " + step.step
                        }
                    },
                    changes: Self.changeSummary(entry.changes),
                    images: entry.images,
                    canUndo: !entry.changes.isEmpty && !entry.undone && !live,
                    requestTitle: chat.summary.copy != nil && chat.hasWork && !isStreaming && index == entries.count - 1 ? Self.requestTitle(chat.summary.copy) : nil,
                    question: entry.question,
                    status: live ? (entry.round > 0 ? L("Step \(entry.round) · \(max(0, chat.lastWaitSecond)) s") : L("Starting…")) : nil
                )
            }
            return model
        }
        chat.updateTitle()
        topic = chat.summary.title
        transcript.onResize = { [weak self] in self?.layoutTranscript(scrollToBottom: false) }
        transcript.setMessages(items)
        layoutTranscript(scrollToBottom: scrollToBottom)
    }

    private func layoutTranscript(scrollToBottom: Bool) {
        isPlacing = true
        defer { isPlacing = false; lastOffset = scroll.contentOffset.y }
        // Keep what is being read in place, whatever grows or folds above it.
        let offset = scroll.contentOffset.y
        let anchor = scrollToBottom ? nil : transcript.anchor(at: offset)
        scroll.setNeedsLayout()
        scroll.layout()
        if scrollToBottom {
            followsEnd = true
            scroll.contentOffset = CGPoint(x: 0, y: endOffset)
        } else if let anchor, let now = transcript.position(of: anchor) {
            scroll.contentOffset = CGPoint(x: 0, y: offset + now - anchor.position)
        }
        scroll.setNeedsLayout()
        scroll.layout()
    }

    private var endOffset: CGFloat { max(0, scroll.effectiveContentHeight - scroll.bounds.height) }

    /// The chat follows new text only until the user scrolls up, by however little, and again
    /// once they are back at the end.
    private func userScrolled(to y: CGFloat) {
        guard !isPlacing else { return }
        defer { lastOffset = y }
        if y >= endOffset - 1 { followsEnd = true }
        else if y < lastOffset { followsEnd = false }
        else if y > lastOffset, y >= endOffset - 24 { followsEnd = true }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    /// Changed files with what happened to each, once per file in order.
    static func changeSummary(_ changes: [AgentFileChange]) -> [String] {
        var order: [String] = []
        var kinds: [String: String] = [:]
        for change in changes {
            if kinds[change.path] == nil { order.append(change.path); kinds[change.path] = change.kind }
            else if change.kind == "deleted" { kinds[change.path] = "deleted" }
        }
        return order.map { "\($0) (\(Localization.text(kinds[$0] ?? "edited")))" }
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let pad: CGFloat = isWide ? max(10, ((bounds.width - Self.wideWidth) / 2).rounded()) : 10
        let edge: CGFloat = isWide ? 14 : 10
        let w = max(0, bounds.width)

        var banner = connectionStatusText
        if databaseOnly && banner.isEmpty {
            let profile = aiSettings.activeChatProfile
            banner = [URL(string: profile.baseURL)?.host, profile.modelID].compactMap { $0 }.joined(separator: " · ")
        }
        // A short state fits on a line; a reason has to be read to its end.
        statusBanner.wrapsContent = false
        statusBanner.string = banner
        let bannerSize = CGSize(width: max(40, w - 2 * pad), height: 60)
        let wraps = statusBanner.layoutSize(CGSize(width: 4000, height: 20)).width > bannerSize.width
        statusBanner.wrapsContent = wraps
        let row1H: CGFloat = banner.isEmpty ? 40 : wraps ? 46 + min(48, ceil(statusBanner.layoutSize(bannerSize).height)) : 60

        let dotSize: CGFloat = 7
        statusDot.frame = CGRect(x: edge, y: ((40 - dotSize) / 2).rounded(), width: dotSize, height: dotSize)
        statusDot.cornerRadius = 3.5
        statusDot.color = switch connectionOK {
        case true?: palette.success
        case false?: palette.danger
        case nil: palette.accent
        }
        var ax = w - 34
        let buttons = isWide ? [modeButton, settingsButton] + (hiddenChanges == nil ? [] : [changesButton])
            : [modeButton, settingsButton, editButton, historyButton, newChatButton]
        for btn in [modeButton, settingsButton, changesButton, editButton, historyButton, newChatButton] {
            let isUsed = buttons.contains { $0 === btn }
            btn.frame = isUsed ? CGRect(x: ax, y: 8, width: 24, height: 24) : .zero
            btn.layout()
            if isUsed { ax -= 28 }
        }
        var statusX = edge + dotSize + 7
        if isWide {
            projectLabel.setString(ChatListRow.name(of: chat.summary.project), truncatingTo: max(0, (w / 3).rounded()))
            projectLabel.string += "  /  "
            let width = ceil(projectLabel.layoutSize(CGSize(width: 1000, height: 40)).width)
            projectLabel.frame = CGRect(x: statusX, y: 0, width: width, height: 40)
            statusX += width
        } else {
            projectLabel.frame = .zero
        }
        projectLabel.layout()
        let titleW = max(0, ax + 18 - statusX)
        chatTitle.setString(topic, truncatingTo: titleW)
        chatTitle.frame = CGRect(x: statusX, y: 0, width: titleW, height: 40)
        chatTitle.layout()
        statusBanner.frame = CGRect(x: isWide ? edge : pad, y: 37, width: max(40, w - 2 * pad), height: row1H - 40)

        statusBanner.layout()
        topDivider.frame = CGRect(x: 0, y: row1H, width: w, height: 1)
        topDivider.layout()

        // Composer card at the bottom: what is attached, the prompt, then mode, model and options.
        let column = isWide ? min(w - 2 * edge, Self.wideWidth + 32) : w - 20
        let card: CGRect, gap: CGFloat = isWide ? 10 : 8
        let inner = max(40, column - 2 * gap)
        func flow(_ pills: [AIActionPill], width: CGFloat) -> [(AIActionPill, CGRect)] {
            var placed: [(AIActionPill, CGRect)] = []
            var x: CGFloat = 0, y: CGFloat = 0
            for pill in pills {
                let s = pill.sizeThatFits(CGSize(width: width, height: 28))
                if x > 0 && x + s.width > width { x = 0; y += s.height + 4 }
                placed.append((pill, CGRect(x: x, y: y, width: min(s.width, width), height: s.height)))
                x += min(s.width, width) + 4
            }
            return placed
        }
        let all = [contextPill, previewPill, addFilePill, modePill, modelPill, thinkingPill, planPill, processPill, webPill]
            + [editingPill, taskPill].compactMap { $0 } + attachedFilePills
        for pill in all { pill.isLarge = isWide }
        let attachPills = (hasSelection && !databaseOnly ? [previewPill] : []) + [editingPill, databaseOnly ? nil : taskPill].compactMap { $0 }
            + (databaseOnly ? [] : attachedFilePills)
        let sendSide: CGFloat = isWide ? 32 : 28
        let tools = toolLines(width: inner + 4, sendSide: sendSide)
        let previewH: CGFloat = showingSelection ? min(136, selectionPreview.layoutSize(CGSize(width: inner, height: 136)).height + 8) : 0
        let attached = flow(attachPills, width: inner)
        let attachH = attached.map(\.1.maxY).max() ?? 0
        let lineH: CGFloat = isWide ? 32 : 26
        let toolsH = CGFloat(tools.count - 1) * lineH + sendSide
        let fieldW = max(40, column - 12)
        let fieldH = min(isWide ? 220 : 120, max(isWide ? 40 : 32, ceil(promptField.sizeThatFits(CGSize(width: fieldW, height: isWide ? 220 : 120)).height)))
        let cardH = attachH + fieldH + toolsH + previewH + 2 * gap + 4
        // `pad` is the space at the sides, which grows with the window in the chat mode.
        let cardTop = max(row1H + 60, bounds.height - (isWide ? 18 : 10) - cardH)
        card = CGRect(x: ((w - column) / 2).rounded(), y: cardTop, width: column, height: cardH)

        composerShadow.frame = isWide ? card : .zero
        composerShadow.cornerRadius = 16
        composerShadow.blurRadius = 18
        composerShadow.offsetY = 3
        composerShadow.color = SIMD4(0, 0, 0, palette.isDark ? 0.3 : 0.08)
        composerBorder.frame = card
        composerBorder.cornerRadius = isWide ? 16 : 14
        composerBorder.color = promptFocused ? palette.tabSelectedBorder : palette.border
        composerBg.frame = card.insetBy(dx: 1, dy: 1)
        composerBg.cornerRadius = composerBorder.cornerRadius - 1
        composerBg.color = palette.island

        let shown = attachPills + tools.flatMap { $0.map(\.0) }
        for pill in all where !shown.contains(where: { $0 === pill }) { pill.frame = .zero }
        var y = card.minY + gap
        // The icon of the first option stands below the text of the prompt.
        let optionsX = card.minX + (isWide ? 5 : 4)
        func place(_ pills: [(AIActionPill, CGRect)], _ dy: CGFloat = 0) {
            for (pill, frame) in pills {
                pill.frame = frame.offsetBy(dx: optionsX, dy: y + dy)
                pill.layout()
            }
        }
        place(attached)
        y += attachH + 2
        selectionPreview.frame = CGRect(x: card.minX + gap + 2, y: y, width: inner - 4, height: previewH)
        selectionPreview.layout()
        y += previewH
        promptField.frame = CGRect(x: card.minX + 6, y: y, width: fieldW, height: fieldH)
        promptField.layout()
        y += fieldH + 2
        // The last line of options is level with the send button.
        let sendY = card.maxY - gap - sendSide
        for (index, line) in tools.enumerated() {
            let middle = sendY + sendSide / 2 - CGFloat(tools.count - 1 - index) * lineH
            for (pill, x, width) in line {
                let height = pill.sizeThatFits(CGSize(width: inner, height: 28)).height
                pill.frame = CGRect(x: optionsX + x, y: (middle - height / 2).rounded(), width: width, height: height)
                pill.layout()
            }
        }
        sendButton.frame = CGRect(x: card.maxX - gap - sendSide, y: sendY, width: sendSide, height: sendSide)
        sendSurface.frame = sendButton.frame
        sendSurface.cornerRadius = Float(sendSide / 2)
        sendSurface.color = palette.accent
        sendButton.iconTint = palette.onAccent
        sendButton.layout()

        let listTop = row1H + 1
        let opCardH: CGFloat = opDraftCard.isVisible ? OpenProjectDraftCard.preferredHeight + 6 : 0
        if opDraftCard.isVisible {
            opDraftCard.frame = CGRect(x: card.minX, y: max(listTop + 2, cardTop - opCardH), width: card.width, height: OpenProjectDraftCard.preferredHeight)
            opDraftCard.layout()
        } else {
            opDraftCard.frame = .zero
        }
        scroll.frame = CGRect(x: 0, y: listTop, width: w, height: max(0, cardTop - opCardH - listTop - 4))
        scroll.layout()

        if mentionCandidates.isEmpty {
            mentionPopup.opacity = 0
            mentionPopup.isHitTestVisible = false
            mentionPopup.frame = .zero
        } else {
            let popupW = max(120, card.width)
            let popupH = min(196, mentionPopup.sizeThatFits(CGSize(width: popupW, height: 196)).height)
            let popupY = max(row1H + 4, cardTop - popupH - 4)
            mentionPopup.opacity = 1
            mentionPopup.isHitTestVisible = true
            mentionPopup.frame = CGRect(x: card.minX, y: popupY, width: popupW, height: popupH)
            mentionPopup.layout()
        }
    }
}

// MARK: - Supporting Widgets

/// Multi-line prompt input: Enter sends the prompt, Shift+Enter inserts a line break.
private final class ComposerTextField: TextField {
    var onInterceptKey: ((KeyEvent) -> Bool)?
    var hasActivePopup: () -> Bool = { false }
    override var consumesEscapeKey: Bool { hasActivePopup() }

    override init(textRenderer: TextRenderer, placeholder: String = "") {
        super.init(textRenderer: textRenderer, placeholder: placeholder)
        isMultiline = true
    }

    override func handleKey(_ event: KeyEvent) -> Bool {
        if onInterceptKey?(event) == true { return true }
        if event.phase == .down, event.key == .return,
           event.modifiers.intersection([.command, .control, .option]).isEmpty {
            if event.modifiers.contains(.shift) {
                insertCharacter("\n")
            } else {
                onSubmit?(text)
            }
            return true
        }
        return super.handleKey(event)
    }
}

/// Floating file picker shown above the composer while typing `@query`.
private final class AIFileMentionPopup: Widget {
    var onSelect: (Int) -> Void = { _ in }

    private let renderer: TextRenderer
    private let boldRenderer: TextRenderer
    private let shadow = ShadowWidget()
    private let borderRect = RectangleWidget()
    private let bg = RectangleWidget()
    private var rows: [MentionRow] = []
    private var candidates: [AIFileCandidate] = []
    private var selectedIndex = 0
    private static let rowHeight: CGFloat = 26

    init(renderer: TextRenderer) {
        self.renderer = renderer
        self.boldRenderer = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        super.init()
        clipsToBounds = false
        opacity = 0
        isHitTestVisible = false
        borderRect.isHitTestVisible = false
        bg.isHitTestVisible = false
        addChild(shadow)
        addChild(borderRect)
        addChild(bg)
    }

    func configure(candidates: [AIFileCandidate], selectedIndex: Int) {
        self.candidates = Array(candidates.prefix(7))
        self.selectedIndex = min(max(0, selectedIndex), max(0, self.candidates.count - 1))
        while rows.count > self.candidates.count {
            rows.removeLast().removeFromParent()
        }
        while rows.count < self.candidates.count {
            let idx = rows.count
            let row = MentionRow(renderer: renderer, boldRenderer: boldRenderer)
            row.onPress = { [weak self] in self?.onSelect(idx) }
            rows.append(row)
            addChild(row)
        }
        for (idx, candidate) in self.candidates.enumerated() {
            let folder = candidate.relativePath.hasSuffix(candidate.name)
                ? String(candidate.relativePath.dropLast(candidate.name.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                : ""
            rows[idx].configure(name: candidate.name, folder: folder, selected: idx == self.selectedIndex)
        }
        setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        guard !candidates.isEmpty else { return .zero }
        return CGSize(width: proposed.width, height: CGFloat(candidates.count) * Self.rowHeight + 10)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let isDark = palette.island == ChillPalette.dark.island
        shadow.frame = bounds
        shadow.cornerRadius = 8
        shadow.blurRadius = 16
        shadow.offsetY = 4
        shadow.color = SIMD4(0, 0, 0, isDark ? 0.42 : 0.16)

        borderRect.frame = bounds
        borderRect.cornerRadius = 8
        borderRect.color = palette.border

        bg.frame = bounds.insetBy(dx: 1, dy: 1)
        bg.cornerRadius = 7
        bg.color = palette.overlay

        var y: CGFloat = 5
        for row in rows {
            row.frame = CGRect(x: 5, y: y, width: max(0, bounds.width - 10), height: Self.rowHeight)
            row.layout()
            y += Self.rowHeight
        }
    }

    private final class MentionRow: Widget {
        var onPress: () -> Void = {}
        private let bg = RectangleWidget()
        private let nameLabel: Label
        private let pathLabel: Label
        private var nameText = ""
        private var folderText = ""
        private var isSelected = false
        private var hovered = false { didSet { if hovered != oldValue { setNeedsLayout() } } }

        init(renderer: TextRenderer, boldRenderer: TextRenderer) {
            nameLabel = Label(boldRenderer, "", size: 12, role: .primary)
            pathLabel = Label(renderer, "", size: 11, role: .muted)
            super.init()
            clipsToBounds = true
            cursor = .pointingHand
            for w in [bg, nameLabel, pathLabel] as [Widget] {
                w.isHitTestVisible = false
                addChild(w)
            }
        }

        func configure(name: String, folder: String, selected: Bool) {
            nameText = name
            folderText = folder
            isSelected = selected
            accessibilityLabel = folder.isEmpty ? name : "\(name) in \(folder)"
            setNeedsLayout()
        }

        override func environmentDidChange() {
            super.environmentDidChange()
            setNeedsLayout()
        }

        override func layoutSubviews() {
            let palette = ChillPalette.of(theme)
            bg.frame = bounds
            bg.cornerRadius = 5
            bg.color = isSelected ? palette.tabSelected : (hovered ? palette.hover : .zero)

            let innerW = max(0, bounds.width - 16)
            let naturalNameW = ceil(nameLabel.width(of: nameText)) + 2
            let nameW = folderText.isEmpty ? innerW : min(naturalNameW, innerW * 0.65)
            nameLabel.setString(nameText, truncatingTo: nameW)
            nameLabel.frame = CGRect(x: 8, y: 0, width: nameW, height: bounds.height)
            nameLabel.layout()

            if !folderText.isEmpty {
                let pathX = 8 + nameW + 8
                let pathW = max(0, bounds.width - 8 - pathX)
                pathLabel.setString(folderText, truncatingTo: pathW)
                pathLabel.frame = CGRect(x: pathX, y: 0, width: pathW, height: bounds.height)
                pathLabel.layout()
            } else {
                pathLabel.frame = .zero
            }
        }

        override var wantsHover: Bool { true }
        override func hoverBegan() { hovered = true }
        override func hoverEnded() { hovered = false }
        override func touchBegan(at localPoint: CGPoint) -> Bool {
            if bounds.contains(localPoint) { onPress() }
            return true
        }
    }
}

/// A small button with a title, and an icon or a chevron when it is an option.
final class AIActionPill: Widget {
    var onPress: () -> Void = {}
    var title: String {
        didSet {
            guard title != oldValue else { return }
            label.string = title
            accessibilityLabel = title
            setNeedsLayout()
        }
    }
    /// On, e.g. for an option.
    var isActiveTint = false { didSet { if isActiveTint != oldValue { setNeedsLayout() } } }
    /// Opens a menu: a chevron follows the title.
    var showsChevron = false {
        didSet {
            guard showsChevron != oldValue else { return }
            if showsChevron { addChild(chevron) } else { chevron.removeFromParent() }
            setNeedsLayout()
        }
    }
    /// The title stays away for want of room; the hint has it.
    var showsOnlyIcon = false { didSet { if showsOnlyIcon != oldValue { setNeedsLayout() } } }
    private var shownTitle: String { showsOnlyIcon && icon != nil ? "" : title }
    /// The size of the chat in the middle of the window.
    var isLarge = false {
        didSet {
            guard isLarge != oldValue else { return }
            label.fontSize = isLarge ? 12.5 : prominent ? 12 : 11
            setNeedsLayout()
        }
    }
    var icon: AssetIcon.Source? {
        didSet {
            iconWidget?.removeFromParent()
            iconWidget = icon.map { source in
                let widget = AssetIcon(source, size: 14)
                widget.isHitTestVisible = false
                addChild(widget)
                return widget
            }
            if case .file = icon { hasOwnColors = true } else { hasOwnColors = false }
            setNeedsLayout()
        }
    }

    private let chevron = AssetIcon(.glyph("chevron-down"), size: 12)
    private var iconWidget: AssetIcon?
    private var hasOwnColors = false
    private let prominent: Bool
    private let bg = RectangleWidget()
    private let label: Label
    private var hovered = false { didSet { if hovered != oldValue { setNeedsLayout() } } }

    init(renderer: TextRenderer, title: String, prominent: Bool) {
        self.title = title
        self.prominent = prominent
        label = Label(renderer, title, size: prominent ? 12 : 11, role: prominent ? .primary : .secondary)
        super.init()
        clipsToBounds = true
        cursor = .pointingHand
        accessibilityLabel = title
        for w in [bg, label] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
    }

    private var side: CGFloat { isLarge ? 9 : 7 }
    private var iconRoom: CGFloat { icon == nil ? 0 : shownTitle.isEmpty ? 14 : 19 }
    private var chevronRoom: CGFloat { showsChevron ? 15 : 0 }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: min(proposed.width, (shownTitle.isEmpty ? 0 : ceil(label.width(of: shownTitle)) + 1) + 2 * side + iconRoom + chevronRoom),
               height: isLarge ? 28 : prominent ? 24 : 22)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme), isOn = prominent || isActiveTint
        bg.frame = bounds
        bg.cornerRadius = isLarge ? 8 : 5
        bg.color = hovered ? palette.hover : isOn ? palette.chip : .zero
        label.role = isOn || hovered ? .primary : .secondary
        if let iconWidget {
            if !hasOwnColors { iconWidget.color = isOn || hovered ? palette.text : palette.textSecondary }
            iconWidget.frame = CGRect(x: side, y: ((bounds.height - 14) / 2).rounded(), width: 14, height: 14)
            iconWidget.layout()
        }
        let room = max(0, bounds.width - 2 * side - iconRoom - chevronRoom)
        label.setString(shownTitle, truncatingTo: room + 1)
        label.frame = CGRect(x: side + iconRoom, y: 0, width: room, height: bounds.height)
        label.layout()
        if showsChevron {
            chevron.isHitTestVisible = false
            chevron.color = palette.textSecondary
            chevron.frame = CGRect(x: bounds.width - side - 11, y: ((bounds.height - 12) / 2).rounded(), width: 12, height: 12)
            chevron.layout()
        }
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if bounds.contains(localPoint) { onPress() }
        return true
    }
}

private final class AITranscriptContent: Widget, KeyInputReceiver {
    struct MessageModel {
        let isUser: Bool
        let content: String
        let reasoning: String
        let metrics: AIStreamMetrics?
        let error: String?
        let isStreaming: Bool
        /// Seconds without any token yet (the server is reading the prompt).
        var waitingSeconds: Int? = nil
        var agent: AgentModel? = nil
        var actions: Set<Action> = []
        /// The buttons of the last message are always there, the others come under the pointer.
        var isLast = false
    }

    enum Action { case copy, edit, again, delete }

    /// What an agent reply shows besides its text.
    struct AgentModel: Equatable {
        var steps: [String]
        var plan: [String]
        var changes: [String]
        var images: [URL]
        var canUndo: Bool
        /// The changes are in the chat's own copy of the project: what the button for a pull request says.
        var requestTitle: String?
        var question: String?
        var status: String?
    }

    var onCopy: (String) -> Void = { _ in }
    var onInsert: (String) -> Void = { _ in }
    var onReplace: (String) -> Void = { _ in }
    var onUndo: (Int) -> Void = { _ in }
    var onTake: () -> Void = {}
    var onReview: (CGPoint) -> Void = { _ in }
    var onRequest: () -> Void = {}
    var onOpenImage: (URL) -> Void = { _ in }
    var onCopyMessage: (Int) -> Void = { _ in }
    var onEdit: (Int) -> Void = { _ in }
    var onAgain: (Int, Widget) -> Void = { _, _ in }
    var onDelete: (Int, Widget) -> Void = { _, _ in }
    /// A right click on a message: its index, the place in the window and the selected text.
    var onMenu: (Int, CGPoint, String) -> Void = { _, _, _ in }
    /// Keys typed while the transcript has the focus belong to the composer.
    var onTyping: (KeyEvent) -> Bool = { _ in false }
    /// The selection is dragged past the edge of what is shown.
    var onDragPast: (CGFloat) -> Void = { _ in }
    var viewport: () -> CGRect = { .zero }
    var imageStore: UIImageStore?
    /// Lines longer than this are hard to read; the messages stay in the middle.
    var maxWidth: CGFloat = .infinity {
        didSet {
            guard maxWidth != oldValue else { return }
            clearSelection()
            for card in cards { card.metrics = metrics }
            setNeedsLayout()
        }
    }

    private func margin(_ width: CGFloat) -> CGFloat {
        max(maxWidth.isFinite ? 20 : 10, maxWidth.isFinite ? ((width - maxWidth) / 2).rounded() : 0)
    }
    private var metrics: ChatMetrics { maxWidth.isFinite ? .wide : .panel }
    /// Below a card. A question stands closer to its answer than to the one before.
    private func space(below card: AIMessageCard) -> CGFloat {
        card.isUser ? (metrics == .wide ? 8 : 4) : (metrics == .wide ? 22 : 12)
    }

    private let renderer: TextRenderer
    private let boldRenderer: TextRenderer
    private let monoRenderer: TextRenderer
    private let emptyTitle: Label
    private let emptyDetail: Label
    var onResize: () -> Void = {}
    private var cards: [AIMessageCard] = []

    init(renderer: TextRenderer, boldRenderer: TextRenderer, monoRenderer: TextRenderer) {
        self.renderer = renderer
        self.boldRenderer = boldRenderer
        self.monoRenderer = monoRenderer
        emptyTitle = Label(boldRenderer, L("What are you working on?"), size: 17, role: .primary)
        emptyDetail = Label(
            renderer,
            L("Ask about your code, attach a file with @ or switch to Agent to make changes."),
            size: 12,
            role: .muted
        )
        emptyDetail.wrapsContent = true
        super.init()
        emptyTitle.isHitTestVisible = false
        emptyDetail.isHitTestVisible = false
        addChild(emptyTitle)
        addChild(emptyDetail)
        selectionLayer.isHitTestVisible = false
        addChild(selectionLayer)
    }

    // MARK: - Selection

    struct Place: Comparable {
        var card: Int
        var key: Int
        var offset: Int
        static func < (a: Place, b: Place) -> Bool { (a.card, a.key, a.offset) < (b.card, b.key, b.offset) }
    }

    private let selectionLayer = Widget()
    private var highlights: [RectangleWidget] = []
    private var anchorPlace: Place?
    private var headPlace: Place?
    private var isSelecting = false
    private var dragPoint: CGPoint = .zero

    private var selection: (from: Place, to: Place)? {
        guard let anchorPlace, let headPlace, anchorPlace != headPlace else { return nil }
        return (min(anchorPlace, headPlace), max(anchorPlace, headPlace))
    }

    private func texts() -> [(card: Int, text: SelectableText)] {
        cards.enumerated().flatMap { index, card in card.texts.map { (index, $0) } }
    }

    private func frame(of text: SelectableText) -> CGRect {
        let own = absoluteFrame.origin
        return text.widget.absoluteFrame.offsetBy(dx: -own.x, dy: -own.y)
    }

    private func place(at point: CGPoint) -> Place? {
        for index in cards.indices where cards[index].frame.maxY >= point.y {
            let texts = cards[index].texts.map { ($0, frame(of: $0)) }
            guard let (first, top) = texts.first(where: { $0.1.maxY >= point.y }) else { continue }
            guard point.y >= top.minY else { return Place(card: index, key: first.key, offset: 0) }
            // The pieces of one line, from left to right.
            let line = texts.filter { abs($0.1.midY - top.midY) < 6 }
            let (text, frame) = line.last { $0.1.minX <= point.x } ?? line.first ?? (first, top)
            let y = text.isLine ? frame.height / 2 : point.y - frame.minY
            return Place(card: index, key: text.key, offset: TextGeometry(text.widget).offset(at: CGPoint(x: point.x - frame.minX, y: y)))
        }
        return texts().last.map { Place(card: $0.card, key: $0.text.key, offset: $0.text.widget.string.count) }
    }

    /// The part of a piece of text inside the selection.
    private func selectedRange(_ card: Int, _ text: SelectableText) -> Range<Int>? {
        guard let selection else { return nil }
        let count = text.widget.string.count, here = (card, text.key)
        guard here >= (selection.from.card, selection.from.key), here <= (selection.to.card, selection.to.key) else { return nil }
        let from = here == (selection.from.card, selection.from.key) ? min(count, selection.from.offset) : 0
        let to = here == (selection.to.card, selection.to.key) ? min(count, selection.to.offset) : count
        return from < to ? from..<to : nil
    }

    var selectedText: String {
        var result = "", lastCard = -1
        for (card, text) in texts() {
            guard let range = selectedRange(card, text) else { continue }
            if !result.isEmpty {
                result += card != lastCard ? "\n\n" : text.separator ?? (text.startsParagraph ? "\n\n" : "\n")
            }
            if range.lowerBound == 0 { result += text.prefix }
            result += String(Array(text.widget.string)[range])
            lastCard = card
        }
        return result
    }

    func clearSelection() {
        anchorPlace = nil
        headPlace = nil
        isSelecting = false
        showSelection()
    }

    func selectAll() {
        let all = texts()
        guard let first = all.first, let last = all.last else { return }
        anchorPlace = Place(card: first.card, key: first.text.key, offset: 0)
        headPlace = Place(card: last.card, key: last.text.key, offset: last.text.widget.string.count)
        showSelection()
    }

    private func showSelection() {
        var rects: [CGRect] = []
        if selection != nil {
            for (card, text) in texts() {
                guard let range = selectedRange(card, text) else { continue }
                let origin = frame(of: text).origin
                let height = text.isLine ? text.widget.frame.height : nil
                rects += TextGeometry(text.widget).rects(for: range).map {
                    CGRect(x: origin.x + $0.minX, y: origin.y + (height == nil ? $0.minY : 0), width: $0.width, height: height ?? $0.height)
                }
            }
        }
        var color = ChillPalette.of(theme).accent
        color.w = 0.28
        while highlights.count < rects.count {
            let mark = RectangleWidget()
            mark.isHitTestVisible = false
            highlights.append(mark)
            selectionLayer.addChild(mark)
        }
        for (index, mark) in highlights.enumerated() {
            mark.frame = index < rects.count ? rects[index] : .zero
            mark.color = color
        }
    }

    override var preventsScrollSteal: Bool { true }

    override func cursor(at localPoint: CGPoint) -> UICursor? {
        if isSelecting { return .iBeam }
        guard let card = cards.first(where: { $0.frame.contains(localPoint) }) else { return nil }
        return card.texts.contains { frame(of: $0).contains(localPoint) } ? .iBeam : nil
    }

    override func pointerDown(_ event: PointerEvent) -> Bool {
        guard event.kind != .touch, !cards.isEmpty else { return false }
        if event.button == .secondary {
            guard let index = cards.lastIndex(where: { $0.frame.minY <= event.position.y }) else { return false }
            let own = absoluteFrame.origin
            onMenu(index, CGPoint(x: own.x + event.position.x, y: own.y + event.position.y), selectedText)
            return true
        }
        guard event.button == .primary else { return false }
        resolvedInputHandler?.becomeFirstResponder(self)
        guard let place = place(at: event.position) else { return true }
        if event.modifiers.contains(.shift), anchorPlace != nil {
            headPlace = place
        } else if event.clickCount >= 2, let index = cards[place.card].texts.firstIndex(where: { $0.key == place.key }) {
            let texts = cards[place.card].texts
            var first = index, last = index
            var range = TextGeometry.word(in: texts[index].widget.string, at: place.offset)
            if event.clickCount > 2 {
                // The paragraph with all its lines and fonts.
                while first > 0, texts[first].separator == "" { first -= 1 }
                while last + 1 < texts.count, texts[last + 1].separator == "" { last += 1 }
                range = 0..<texts[last].widget.string.count
            }
            anchorPlace = Place(card: place.card, key: texts[first].key, offset: range.lowerBound)
            headPlace = Place(card: place.card, key: texts[last].key, offset: range.upperBound)
            showSelection()
            return true
        } else {
            anchorPlace = place
            headPlace = place
        }
        isSelecting = true
        dragPoint = viewPoint(event.position)
        showSelection()
        return true
    }

    override func pointerMoved(_ event: PointerEvent) -> Bool {
        guard isSelecting else { return true }
        dragPoint = viewPoint(event.position)
        extendSelection()
        if dragDistance != 0 { requestAnimationTick() }
        return true
    }

    override func pointerUp(_ event: PointerEvent) -> Bool {
        isSelecting = false
        return true
    }

    override func touchCancelled() { isSelecting = false }

    /// In window coordinates, which stay put while the transcript scrolls under the pointer.
    private func viewPoint(_ point: CGPoint) -> CGPoint {
        let own = absoluteFrame.origin
        return CGPoint(x: own.x + point.x, y: own.y + point.y)
    }

    private func extendSelection() {
        let own = absoluteFrame.origin
        guard let place = place(at: CGPoint(x: dragPoint.x - own.x, y: dragPoint.y - own.y)) else { return }
        headPlace = place
        showSelection()
    }

    /// How far the pointer is above or below what is shown.
    private var dragDistance: CGFloat {
        let shown = viewport()
        return dragPoint.y < shown.minY ? dragPoint.y - shown.minY : max(0, dragPoint.y - shown.maxY)
    }

    override func updateAnimation(dt: Float) {
        super.updateAnimation(dt: dt)
        guard isSelecting, dragDistance != 0 else { return }
        requestAnimationTick()
        onDragPast(max(-40, min(40, dragDistance)) * CGFloat(min(dt, 0.05)) * 14)
        extendSelection()
    }

    // MARK: - Keyboard

    var isMultiline: Bool { true }
    func didResignFirstResponder() { clearSelection() }

    func handleKey(_ event: KeyEvent) -> Bool {
        guard event.phase == .down else { return false }
        if event.modifiers.contains(.primary) {
            switch event.physicalKey {
            case .character("c"):
                let text = selectedText
                if !text.isEmpty { resolvedInputHandler?.platform.clipboardString = text }
            case .character("a"): selectAll()
            default: return false
            }
            return true
        }
        guard case .character = event.key, event.modifiers.intersection([.control, .command]).isEmpty else { return false }
        return onTyping(event)
    }

    func insertCharacter(_ char: Character) { _ = onTyping(KeyEvent(key: .character(char), characters: String(char))) }
    func deleteBackward() {}
    func moveCursor(by delta: Int) {}
    func moveCursorUp() {}
    func moveCursorDown() {}
    func submit() {}

    struct Anchor {
        let card: Int
        /// Measured from the answer's text rather than from the card's top, where the steps fold away.
        let fromBody: Bool
        let position: CGFloat
    }

    /// What stands at a height of the transcript, to find it again after a change.
    func anchor(at y: CGFloat) -> Anchor? {
        guard let index = cards.lastIndex(where: { $0.frame.minY <= y }) else { return nil }
        let card = cards[index], body = card.frame.minY + card.bodyTop
        return y >= body ? Anchor(card: index, fromBody: true, position: body) : Anchor(card: index, fromBody: false, position: card.frame.minY)
    }

    func position(of anchor: Anchor) -> CGFloat? {
        guard cards.indices.contains(anchor.card) else { return nil }
        let card = cards[anchor.card]
        return card.frame.minY + (anchor.fromBody ? card.bodyTop : 0)
    }

    func setMessages(_ models: [MessageModel]) {
        // Reuse existing card widgets where possible to minimize allocations during streaming.
        while cards.count > models.count {
            cards.removeLast().removeFromParent()
        }
        while cards.count < models.count {
            let card = AIMessageCard(renderer: renderer, boldRenderer: boldRenderer, monoRenderer: monoRenderer)
            card.metrics = metrics
            card.onCopy = { [weak self] in self?.onCopy($0) }
            card.onInsert = { [weak self] in self?.onInsert($0) }
            card.onReplace = { [weak self] in self?.onReplace($0) }
            let position = cards.count
            card.onTake = { [weak self] in self?.onTake() }
            card.onReview = { [weak self] in self?.onReview($0) }
            card.onRequest = { [weak self] in self?.onRequest() }
            card.onUndo = { [weak self] in self?.onUndo(position) }
            card.onCopyMessage = { [weak self] in self?.onCopyMessage(position) }
            card.onEdit = { [weak self] in self?.onEdit(position) }
            card.onAgain = { [weak self] in self?.onAgain(position, $0) }
            card.onDelete = { [weak self] in self?.onDelete(position, $0) }
            card.onOpenImage = { [weak self] in self?.onOpenImage($0) }
            card.onResize = { [weak self] in self?.setNeedsLayout(); self?.onResize() }
            cards.append(card)
            addChild(card)
            // Above every message.
            selectionLayer.removeFromParent()
            addChild(selectionLayer)
        }
        for (index, model) in models.enumerated() {
            cards[index].imageStore = imageStore
            cards[index].configure(model)
        }
        setNeedsLayout()
    }

    private var topSpace: CGFloat { metrics == .wide ? 24 : 10 }
    private var laidOutWidth: CGFloat = 0

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let cardW = max(100, proposed.width - margin(proposed.width) * 2)
        if cards.isEmpty {
            return CGSize(width: proposed.width, height: max(140, metrics == .wide ? viewport().height - 1 : 0))
        }
        var y = topSpace
        for card in cards {
            y += card.sizeThatFits(CGSize(width: cardW, height: .greatestFiniteMagnitude)).height + space(below: card)
        }
        return CGSize(width: proposed.width, height: y + 4)
    }

    override func layoutSubviews() {
        let pad = margin(bounds.width)
        let w = max(100, bounds.width - pad * 2)
        if cards.isEmpty {
            let isWide = metrics == .wide
            emptyTitle.fontSize = isWide ? 24 : 17
            emptyDetail.fontSize = isWide ? 14 : 12
            let titleW = isWide ? ceil(emptyTitle.width(of: emptyTitle.string)) + 1 : w
            let detailW = isWide ? min(w, ceil(emptyDetail.width(of: emptyDetail.string)) + 2) : w
            let top = isWide ? max(26, (bounds.height * 0.42).rounded()) : 26
            emptyTitle.frame = CGRect(x: isWide ? ((bounds.width - titleW) / 2).rounded() : pad, y: top, width: titleW, height: isWide ? 30 : 20)
            emptyTitle.layout()
            let detailSize = emptyDetail.layoutSize(CGSize(width: detailW, height: 120))
            emptyDetail.frame = CGRect(x: isWide ? ((bounds.width - detailW) / 2).rounded() : pad, y: emptyTitle.frame.maxY + (isWide ? 10 : 4),
                                       width: detailW, height: detailSize.height)
            emptyDetail.layout()
            return
        }
        emptyTitle.frame = .zero
        emptyDetail.frame = .zero

        var y = topSpace
        for card in cards {
            let s = card.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude))
            card.frame = CGRect(x: pad, y: y, width: w, height: s.height)
            card.layout()
            y += s.height + space(below: card)
        }
        selectionLayer.frame = bounds
        // The lines broke anew: the places of a selection are in other pieces now.
        if laidOutWidth != w, anchorPlace != nil, !isSelecting { anchorPlace = nil; headPlace = nil }
        laidOutWidth = w
        showSelection()
    }
}

private final class AIMessageCard: Widget {
    var onCopy: (String) -> Void = { _ in }
    var onInsert: (String) -> Void = { _ in }
    var onReplace: (String) -> Void = { _ in }
    var onUndo: () -> Void = {}
    var onTake: () -> Void = {}
    var onReview: (CGPoint) -> Void = { _ in }
    var onRequest: () -> Void = {}
    var onCopyMessage: () -> Void = {}
    var onEdit: () -> Void = {}
    var onAgain: (Widget) -> Void = { _ in }
    var onDelete: (Widget) -> Void = { _ in }
    var onOpenImage: (URL) -> Void = { _ in }
    var imageStore: UIImageStore?

    private let renderer: TextRenderer
    private let boldRenderer: TextRenderer
    private let monoRenderer: TextRenderer

    private let bg = RectangleWidget()
    private let metricsLabel: Label
    private let reasoningLabel: Label
    private var bodyWidgets: [Widget] = []
    /// What the body widgets show, one for one.
    private var segments: [AIResponseSegment] = []
    private(set) var isUser = false
    private var isLast = false
    private var lastContentSignature = ""
    private var lastModel: AITranscriptContent.MessageModel?
    private var fonts: ChatFonts { ChatFonts(text: renderer, strong: boldRenderer, code: monoRenderer) }
    var metrics = ChatMetrics.panel {
        didSet {
            guard metrics != oldValue else { return }
            applyMetrics()
            if let lastModel { configure(lastModel) }
        }
    }
    // Agent sections: above the answer the plan and steps, below it the changed files, images and undo.
    private let planLabel: Label
    private let stepsLabel: Label
    private let questionLabel: Label
    private let changesLabel: Label
    private let undoPill: AIActionPill
    private let takePill: AIActionPill
    private let reviewPill: AIActionPill
    private let requestPill: AIActionPill
    private var imageWidgets: [(url: URL, widget: AIImagePreview)] = []
    private var agent: AITranscriptContent.AgentModel?

    init(renderer: TextRenderer, boldRenderer: TextRenderer, monoRenderer: TextRenderer) {
        self.renderer = renderer
        self.boldRenderer = boldRenderer
        self.monoRenderer = monoRenderer
        metricsLabel = Label(renderer, "", size: 10, role: .muted)
        reasoningLabel = Label(renderer, "", size: 11, role: .muted)
        reasoningLabel.wrapsContent = true
        planLabel = Label(renderer, "", size: 11, role: .primary)
        planLabel.wrapsContent = true
        stepsLabel = Label(monoRenderer, "", size: 11, role: .secondary)
        stepsLabel.wrapsContent = true
        questionLabel = Label(boldRenderer, "", size: 12, role: .primary)
        questionLabel.wrapsContent = true
        changesLabel = Label(renderer, "", size: 11, role: .secondary)
        changesLabel.wrapsContent = true
        takePill = AIActionPill(renderer: renderer, title: L("Take the changes into the project"), prominent: false)
        reviewPill = AIActionPill(renderer: renderer, title: L("Review the changes"), prominent: false)
        requestPill = AIActionPill(renderer: renderer, title: "", prominent: false)
        undoPill = AIActionPill(renderer: renderer, title: L("Undo changes"), prominent: false)
        super.init()
        for w in [bg, metricsLabel, reasoningLabel, planLabel, stepsLabel, questionLabel, changesLabel] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
        for button in [copyReply, edit, again, details, delete] { addChild(button) }
        copyReply.onPress = { [weak self] in self?.onCopyMessage() }
        edit.onPress = { [weak self] in self?.onEdit() }
        again.onPress = { [weak self] in
            guard let self else { return }
            onAgain(again)
        }
        delete.onPress = { [weak self] in
            guard let self else { return }
            onDelete(delete)
        }
        details.onPress = { [weak self] in
            guard let self else { return }
            expanded.toggle()
            details.isOn = expanded
            setNeedsLayout()
            onResize()
        }
        addChild(undoPill)
        undoPill.onPress = { [weak self] in self?.onUndo() }
        addChild(takePill)
        takePill.onPress = { [weak self] in self?.onTake() }
        addChild(reviewPill)
        reviewPill.onPress = { [weak self] in
            guard let frame = self?.reviewPill.absoluteFrame else { return }
            self?.onReview(CGPoint(x: frame.minX, y: frame.maxY + 4))
        }
        addChild(requestPill)
        requestPill.onPress = { [weak self] in self?.onRequest() }
        for pill in [takePill, reviewPill, requestPill] { pill.isActiveTint = true }
        for button in [copyReply, edit, again, details, delete] {
            button.onHover = { [weak self] in
                self?.overButton = $0
                self?.showButtons()
            }
        }
    }

    private var hovered = false
    private var overButton = false

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true; showButtons() }
    override func hoverEnded() { hovered = false; showButtons() }

    private func showButtons() {
        let shown: Float = isLast || hovered || overButton || expanded ? 1 : 0
        for button in [copyReply, edit, again, details, delete] where button.opacity != shown {
            button.opacity = shown
            setNeedsLayout()
        }
    }

    private func applyMetrics() {
        let isWide = metrics == .wide
        for label in [reasoningLabel, planLabel, stepsLabel, changesLabel] { label.fontSize = isWide ? 12.5 : 11 }
        stepsLabel.fontSize = isWide ? 12 : 11
        metricsLabel.fontSize = isWide ? 11.5 : 10
        questionLabel.fontSize = isWide ? 14 : 12
        for pill in [undoPill, takePill, reviewPill, requestPill] { pill.isLarge = isWide }
        lastContentSignature = ""
        for w in bodyWidgets { w.removeFromParent() }
        bodyWidgets = []
        segments = []
    }

    private let details = IconButton(.info, side: 24, iconSize: 14, accessibility: L("Response details")) {}
    private let copyReply = IconButton(.file, glyph: "copy", side: 24, iconSize: 14, accessibility: L("Copy message")) {}
    private let edit = IconButton(.pencil, side: 24, iconSize: 14, accessibility: L("Edit and send again")) {}
    private let again = IconButton(.refresh, side: 24, iconSize: 14, accessibility: L("Answer again")) {}
    private let delete = IconButton(.trash, side: 24, iconSize: 14, accessibility: L("Delete message")) {}
    private var actions: Set<AITranscriptContent.Action> = []

    /// The buttons below the message.
    private var buttons: [IconButton] {
        [actions.contains(.copy) ? copyReply : nil, actions.contains(.edit) ? edit : nil, actions.contains(.again) ? again : nil,
         hasDetails ? details : nil, actions.contains(.delete) ? delete : nil].compactMap { $0 }
    }

    /// The text of the message from top to bottom.
    var texts: [SelectableText] {
        var result = [SelectableText(widget: planLabel, key: 0)]
        if !hasDetails { result.append(SelectableText(widget: stepsLabel, key: 1)) }
        for (index, widget) in bodyWidgets.enumerated() {
            let key = 1_000_000 * (index + 1)
            switch widget {
            case let prose as ChatProse: result += prose.texts(from: key)
            case let block as ChatCodeBlock: result += block.texts(from: key)
            case let label as Label: result.append(SelectableText(widget: label, key: key))
            default: break
            }
        }
        result += [questionLabel, changesLabel].enumerated().map { SelectableText(widget: $1, key: .max - 10 + $0, startsParagraph: true) }
        if hasDetails { result += [stepsLabel, reasoningLabel].enumerated().map { SelectableText(widget: $1, key: .max - 5 + $0, startsParagraph: true) } }
        return result.filter { !$0.widget.frame.isEmpty && !$0.widget.string.isEmpty }
    }

    private var expanded = false
    private var hasDetails = false
    private(set) var bodyTop: CGFloat = 0
    var onResize: () -> Void = {}

    private func configureAgent(_ model: AITranscriptContent.AgentModel?) {
        agent = model
        planLabel.string = model.map { $0.plan.isEmpty ? "" : L("Plan\n") + $0.plan.joined(separator: "\n") } ?? ""
        stepsLabel.string = model?.steps.joined(separator: "\n") ?? ""
        questionLabel.string = model?.question.map { L("Question: ") + $0 + L("\nAnswer in the box below.") } ?? ""
        changesLabel.string = model.map { $0.changes.isEmpty ? "" : L("Changed files\n") + $0.changes.joined(separator: "\n") } ?? ""
        undoPill.title = L("Undo changes")
        if let title = model?.requestTitle { requestPill.title = title }
        let urls = model?.images ?? []
        if imageWidgets.map(\.url) != urls {
            for item in imageWidgets { item.widget.removeFromParent() }
            imageWidgets = urls.compactMap { url in
                guard let texture = imageStore?.image(contentsOf: url) else { return nil }
                let preview = AIImagePreview(texture: texture)
                preview.onPress = { [weak self] in self?.onOpenImage(url) }
                addChild(preview)
                return (url, preview)
            }
        }
    }

    /// Agent sections as (widget, height) in order for a given inner width: before the body, then after it.
    private func agentSections(width: CGFloat) -> (before: [(Widget, CGFloat)], after: [(Widget, CGFloat)]) {
        guard let agent else { return ([], []) }
        func label(_ l: Label) -> (Widget, CGFloat)? {
            l.string.isEmpty ? nil : (l, l.layoutSize(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        }
        let before = [label(planLabel), !hasDetails ? label(stepsLabel) : nil].compactMap { $0 }
        var after = [label(questionLabel), label(changesLabel)].compactMap { $0 }
        for item in imageWidgets { after.append((item.widget, min(260, width / max(0.2, item.widget.ratio)))) }
        if agent.requestTitle != nil { after += [(reviewPill, 22), (requestPill, 22), (takePill, 22)] }
        if agent.canUndo { after.append((undoPill, 22)) }
        return (before, after)
    }

    func configure(_ model: AITranscriptContent.MessageModel) {
        lastModel = model
        isUser = model.isUser
        isLast = model.isLast
        configureAgent(model.agent)
        defer { showButtons() }
        if let status = model.agent?.status {
            metricsLabel.string = status
        } else if !model.isStreaming, let m = model.metrics {
            metricsLabel.string = String(format: L("%.0f tok/s · %d tok"), m.tokensPerSecond, m.completionTokens)
        } else {
            metricsLabel.string = ""
        }

        reasoningLabel.string = model.reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
        actions = model.actions
        hasDetails = !model.isStreaming && (!reasoningLabel.string.isEmpty || !metricsLabel.string.isEmpty
            || model.agent?.steps.isEmpty == false)

        let displayBody: String
        if let err = model.error {
            displayBody = L("Error: \(err)")
        } else if let seconds = model.waitingSeconds {
            displayBody = seconds < 1 ? L("Sending…") : L("Reading the context… \(seconds) s")
        } else if model.content.isEmpty && model.isStreaming {
            displayBody = model.agent == nil ? L("Thinking…") : ""
        } else {
            displayBody = model.content
        }

        let sig = "\(model.isUser)|\(displayBody)"
        guard sig != lastContentSignature else {
            setNeedsLayout()
            return
        }
        lastContentSignature = sig

        let isPlain = model.isUser || model.error != nil || model.waitingSeconds != nil
        let next = isPlain ? [AIResponseSegment.text(displayBody)] : AIContextBuilder.parseResponseSegments(displayBody)
        // An answer grows at its end: what comes before the changed part stays as it is.
        let canKeep = !isPlain && !showsPlain
        var kept = canKeep ? zip(segments, next).prefix { $0 == $1 }.count : 0
        showsPlain = isPlain
        if canKeep, kept < min(next.count, bodyWidgets.count), let prose = bodyWidgets[kept] as? ChatProse, case .text(let text) = next[kept] {
            prose.show(text)
            kept += 1
        }
        for w in bodyWidgets.dropFirst(kept) { w.removeFromParent() }
        bodyWidgets = Array(bodyWidgets.prefix(kept))
        for segment in next.dropFirst(bodyWidgets.count) {
            let widget: Widget
            switch segment {
            case .text(let text) where model.isUser:
                widget = ChatProse(plain: text, fonts: fonts, metrics: metrics)
            case .text(let text) where isPlain:
                let label = Label(renderer, text, size: metrics.text, role: model.error == nil ? .muted : .secondary)
                label.wrapsContent = true
                label.isHitTestVisible = false
                widget = label
            case .text(let text):
                let prose = ChatProse(fonts: fonts, metrics: metrics)
                prose.show(text)
                widget = prose
            case .code(let language, let code):
                let block = ChatCodeBlock(fonts: fonts, metrics: metrics, language: language, code: code)
                block.onCopy = { [weak self] in self?.onCopy(code) }
                block.onInsert = { [weak self] in self?.onInsert(code) }
                block.onReplace = { [weak self] in self?.onReplace(code) }
                widget = block
            }
            bodyWidgets.append(widget)
            addChild(widget)
        }
        segments = next
        setNeedsLayout()
    }

    private var showsPlain = false

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: proposed.width, height: arrange(proposed.width) { _, _ in })
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    /// Goes through the parts of the message from top to bottom and returns its height.
    private func arrange(_ width: CGFloat, _ place: (Widget, CGRect) -> Void) -> CGFloat {
        let isWide = metrics == .wide
        let side: CGFloat = isUser ? (isWide ? 16 : 12) : (isWide ? 0 : 5)
        var room = max(1, width - 2 * side), left = side
        var y: CGFloat = 0
        func add(_ widget: Widget, _ height: CGFloat, below gap: CGFloat) {
            var size = CGSize(width: room, height: height)
            if let pill = widget as? AIActionPill { size = pill.sizeThatFits(CGSize(width: room, height: 28)) }
            place(widget, CGRect(x: left, y: y, width: size.width, height: size.height))
            y += size.height + gap
        }
        func height(_ widget: Widget) -> CGFloat {
            let size = CGSize(width: room, height: .greatestFiniteMagnitude)
            return (widget is Label ? widget.layoutSize(size) : widget.sizeThatFits(size)).height
        }

        if isUser {
            let edge: CGFloat = isWide ? 10 : 8
            if let prose = bodyWidgets.first as? ChatProse {
                room = prose.naturalWidth(isWide ? (width * 0.8).rounded() - 2 * side : width - 24 - 2 * side)
                left = width - side - room
            }
            y = edge
            for widget in bodyWidgets { add(widget, height(widget), below: 0) }
            y += edge
            place(bg, CGRect(x: left - side, y: 0, width: room + 2 * side, height: y))
            if !buttons.isEmpty {
                y += 4
                var x = width - CGFloat(buttons.count) * 26 + 2
                for button in buttons {
                    place(button, CGRect(x: x, y: y, width: 24, height: 24))
                    x += 26
                }
                y += 24
            }
            return y
        }

        if !hasDetails, !metricsLabel.string.isEmpty { add(metricsLabel, 16, below: 6) }
        let sections = agentSections(width: room)
        for (widget, height) in sections.before { add(widget, height, below: metrics.gap) }
        place(bodyMark, CGRect(x: 0, y: y, width: 0, height: 0))
        for widget in bodyWidgets { add(widget, height(widget), below: metrics.gap) }
        for (widget, height) in sections.after { add(widget, height, below: 8) }
        if !buttons.isEmpty {
            y -= isWide ? 3 : 4
            var x = left - 5
            for button in buttons {
                place(button, CGRect(x: x, y: y, width: 24, height: 24))
                x += 26
            }
            y += 24
        }
        if hasDetails, expanded {
            y += 6
            if !metricsLabel.string.isEmpty { add(metricsLabel, 16, below: 6) }
            for label in [stepsLabel, reasoningLabel] where !label.string.isEmpty { add(label, height(label), below: 6) }
        }
        return y
    }

    /// Stands where the answer begins, to find it when the message is laid out.
    private let bodyMark = Widget()

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        bg.cornerRadius = metrics == .wide ? 18 : 14
        bg.color = palette.tabSelected
        let parts = [bg, metricsLabel, reasoningLabel, planLabel, stepsLabel, questionLabel, changesLabel, undoPill, takePill, reviewPill, requestPill,
                     copyReply, edit, again, details, delete] + imageWidgets.map(\.widget) as [Widget]
        for part in parts { part.frame = .zero }
        for button in [copyReply, edit, again, details, delete] { button.iconTint = palette.textSecondary }
        var placed: [(Widget, CGRect)] = []
        _ = arrange(bounds.width) { placed.append(($0, $1)) }
        for (widget, frame) in placed {
            if widget === bodyMark { bodyTop = frame.minY; continue }
            widget.frame = frame
            widget.layout()
        }
    }
}

/// A generated picture in an agent reply; a click opens the file.
private final class AIImagePreview: Widget {
    var onPress: () -> Void = {}
    let ratio: CGFloat
    private let image: ImageWidget

    init(texture: any GfxTexture) {
        ratio = CGFloat(texture.width) / CGFloat(max(1, texture.height))
        image = ImageWidget(texture: texture)
        super.init()
        image.contentMode = .fit
        image.cornerRadius = 6
        image.isHitTestVisible = false
        cursor = .pointingHand
        accessibilityLabel = L("Generated image")
        addChild(image)
    }

    override func layoutSubviews() {
        let height = bounds.height
        let width = min(bounds.width, height * ratio)
        image.frame = CGRect(x: 0, y: 0, width: width, height: height)
        image.layout()
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if bounds.contains(localPoint) { onPress() }
        return true
    }
}
