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

/// Right-panel AI Assistant with model switching, context awareness, high-FPS streaming
/// (throttled for 70-90+ tok/s models), and one-click Copy / Insert / Replace code actions.
final class AIPane: Widget {
    var onSelectProfile: (String) -> Void = { _ in }
    var onToggleFileContext: (Bool) -> Void = { _ in }
    var onOpenSettings: () -> Void = {}
    var onOpenInlineEdit: () -> Void = {}
    var onCopyCode: (String) -> Void = { _ in }
    var onInsertCode: (String) -> Void = { _ in }
    var onReplaceSelection: (String) -> Void = { _ in }
    var contextProvider: () -> AIEditorContext? = { nil }
    var envProvider: () -> [String: String] = { [:] }
    var wake: @Sendable () -> Void = {}

    private(set) var aiSettings = AISettings()
    private(set) var isStreaming = false

    private let renderer: TextRenderer
    private let boldRenderer: TextRenderer
    private let monoRenderer: TextRenderer

    // Top model & action bar
    private let modelPill: AIActionPill
    private let statusDot = RectangleWidget()
    private let newChatButton: IconButton
    private let testButton: IconButton
    private let editButton: IconButton
    private let settingsButton: IconButton
    private let topDivider = Surface(.divider)

    // Context & quick prompts strip
    private let contextPill: AIActionPill
    private let quickButtons: [AIActionPill]
    private let statusBanner: Label
    private let stripDivider = Surface(.divider)

    // Chat transcript
    private let scroll = ScrollViewWidget()
    private let transcript: AITranscriptContent
    private var entries: [AIMessageEntry] = []

    // Bottom composer
    private let composerDivider = Surface(.divider)
    private let composerBg = RectangleWidget()
    private let composerBorder = RectangleWidget()
    let promptField: TextField
    private let sendButton: IconButton

    // Streaming state (lock-protected bridge from background URLSession task -> UI tick)
    private let streamBuffer = AIStreamBuffer()
    private var streamTask: Task<Void, Never>?
    private var lastStreamFlush = Date.distantPast

    private var connectionStatusText = ""
    private var connectionOK: Bool?
    private var lastContextBadge = ""

    /// When the current answer was requested, to show how long the server has been reading.
    private var streamStartedAt = Date()
    private var lastWaitSecond = -1

    private struct AIMessageEntry {
        let isUser: Bool
        let title: String
        var content: String
        var reasoning: String
        var metrics: AIStreamMetrics?
        var error: String?
    }

    init(renderer: TextRenderer) {
        self.renderer = renderer
        self.boldRenderer = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        self.monoRenderer = FontRegistry.shared.renderer(for: .mono) ?? renderer

        modelPill = AIActionPill(renderer: boldRenderer, title: "DeepSeek V4.1 Flash · 1M", prominent: true)
        newChatButton = IconButton(.plus, glyph: "plus", side: 24, iconSize: 13, accessibility: "New AI Chat") {}
        testButton = IconButton(.refresh, glyph: "refresh", side: 24, iconSize: 13, accessibility: "Test AI Connection") {}
        editButton = IconButton(.pencil, glyph: "edit", side: 24, iconSize: 13, accessibility: "Inline Edit with AI (\(KeyHint.primary("k")))") {}
        settingsButton = IconButton(.settings, glyph: "settings", side: 24, iconSize: 13, accessibility: "AI Settings") {}

        contextPill = AIActionPill(renderer: renderer, title: "No file", prominent: false)
        let quickSpecs: [(String, String)] = [
            ("Explain", "Explain what the current code does clearly and concisely."),
            ("Refactor", "Suggest a cleaner, more performant refactoring for the current code."),
            ("Fix", "Find potential bugs or edge cases in the current code and show how to fix them."),
            ("Tests", "Write focused unit tests for the current code.")
        ]
        quickButtons = quickSpecs.map { AIActionPill(renderer: renderer, title: $0.0, prominent: false) }
        statusBanner = Label(renderer, "", size: 11, role: .muted)
        statusBanner.wrapsContent = true

        transcript = AITranscriptContent(renderer: renderer, boldRenderer: boldRenderer, monoRenderer: monoRenderer)
        promptField = TextField(textRenderer: renderer, placeholder: "Ask AI about your code… (Enter)")
        sendButton = IconButton(.play, glyph: "run", side: 28, iconSize: 14, accessibility: "Send prompt") {}

        super.init()
        clipsToBounds = true
        promptField.fontSize = 12
        promptField.showsBackground = false
        statusDot.isHitTestVisible = false
        statusBanner.isHitTestVisible = false
        composerBg.isHitTestVisible = false
        composerBorder.isHitTestVisible = false

        scroll.axes = .vertical
        scroll.showsHorizontalIndicator = false
        scroll.addChild(transcript)

        for w in [
            modelPill, statusDot, newChatButton, testButton, editButton, settingsButton, topDivider,
            contextPill, statusBanner, stripDivider, scroll,
            composerDivider, composerBorder, composerBg, promptField, sendButton
        ] as [Widget] {
            addChild(w)
        }
        for btn in quickButtons { addChild(btn) }

        modelPill.onPress = { [weak self] in self?.cycleActiveProfile() }
        newChatButton.onPress = { [weak self] in self?.clearChat() }
        testButton.onPress = { [weak self] in self?.testConnection() }
        editButton.onPress = { [weak self] in self?.onOpenInlineEdit() }
        settingsButton.onPress = { [weak self] in self?.onOpenSettings() }
        contextPill.onPress = { [weak self] in
            guard let self else { return }
            self.onToggleFileContext(!self.aiSettings.includeActiveFileContext)
        }

        for (index, spec) in quickSpecs.enumerated() {
            quickButtons[index].onPress = { [weak self] in
                self?.sendPrompt(spec.1)
            }
        }

        promptField.onSubmit = { [weak self] text in
            self?.sendPrompt(text)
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
    }

    func syncSettings(_ settings: AISettings) {
        aiSettings = settings
        let profile = settings.activeChatProfile
        modelPill.title = "\(profile.name) · \(profile.contextBadge)"
        let hasKey = !profile.resolvedAPIKey(env: envProvider()).isEmpty || !profile.baseURL.contains("deepseek.com")
        if connectionOK == nil {
            connectionStatusText = hasKey
                ? "\(profile.modelID) ready"
                : "API key missing (set in Settings or .env)"
        }
        statusBanner.string = connectionStatusText
        refreshContextPill()
        setNeedsLayout()
    }

    func refreshContextPill() {
        let ctx = contextProvider()
        let nextTitle: String
        if !aiSettings.includeActiveFileContext {
            nextTitle = "Context: Off"
        } else if let ctx {
            if let sel = ctx.selectedText, !sel.isEmpty {
                let lineCount = sel.split(separator: "\n", omittingEmptySubsequences: false).count
                nextTitle = "\(ctx.fileName) · \(lineCount)L sel"
            } else {
                nextTitle = ctx.fileName
            }
        } else {
            nextTitle = "No file"
        }
        if nextTitle != lastContextBadge {
            lastContextBadge = nextTitle
            contextPill.title = nextTitle
            contextPill.isActiveTint = aiSettings.includeActiveFileContext && ctx != nil
            setNeedsLayout()
        }
    }

    func clearChat() {
        stopStreaming()
        entries.removeAll()
        rebuildTranscript(scrollToBottom: true)
    }

    func stopStreaming() {
        streamTask?.cancel()
        streamTask = nil
        _ = streamBuffer.reset()
        if isStreaming {
            isStreaming = false
            updateSendButton()
        }
    }

    func testConnection() {
        let profile = aiSettings.activeChatProfile
        let env = envProvider()
        connectionStatusText = "Testing \(profile.name)…"
        statusBanner.string = connectionStatusText
        setNeedsLayout()

        let wake = self.wake
        let box = AIStreamBuffer()
        let gen = box.reset()
        pendingTestBox = box
        Task.detached(priority: .userInitiated) {
            do {
                let result = try await AIClient.shared.fetchModels(profile: profile, env: env)
                let names = result.models.prefix(3).map(\.id).joined(separator: ", ")
                let summary = result.models.isEmpty
                    ? "Connected (\(result.latencyMs) ms)"
                    : "Connected · \(result.models.count) models (\(result.latencyMs) ms): \(names)"
                box.append(.delta(content: summary, reasoning: "", metrics: AIStreamMetrics()), generation: gen)
                box.append(.completed(AIStreamMetrics()), generation: gen)
            } catch {
                box.append(.failed("Connection failed: \(error.localizedDescription)"), generation: gen)
            }
            wake()
        }
    }

    private var pendingTestBox: AIStreamBuffer?

    func sendPrompt(_ rawText: String) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard aiSettings.enabled else {
            connectionStatusText = "AI is disabled in Settings."
            statusBanner.string = connectionStatusText
            setNeedsLayout()
            return
        }

        stopStreaming()
        promptField.text = ""

        let profile = aiSettings.activeChatProfile
        let env = envProvider()
        let ctx = contextProvider()

        entries.append(AIMessageEntry(isUser: true, title: "You", content: text, reasoning: "", metrics: nil, error: nil))
        entries.append(AIMessageEntry(isUser: false, title: profile.name, content: "", reasoning: "", metrics: nil, error: nil))

        let history: [AIChatMessage] = entries.dropLast().map { entry in
            AIChatMessage(role: entry.isUser ? .user : .assistant, content: entry.content)
        }
        let messages = AIContextBuilder.buildChatMessages(
            profile: profile,
            history: history,
            editorContext: ctx,
            includeFileContext: aiSettings.includeActiveFileContext,
            fileContextBytes: aiSettings.fileContextKB * 1024
        )

        isStreaming = true
        streamStartedAt = Date()
        lastWaitSecond = -1
        updateSendButton()
        rebuildTranscript(scrollToBottom: true)

        let gen = streamBuffer.reset()
        lastStreamFlush = .distantPast

        let buffer = streamBuffer
        let wake = self.wake
        streamTask = AIClient.shared.streamChat(profile: profile, messages: messages, env: env,
                                                thinking: aiSettings.chatThinking) { event in
            buffer.append(event, generation: gen)
            wake()
        }
    }

    /// Called from the IDE's frame loop. Flushes buffered streaming deltas at <=30 Hz so
    /// 70-90+ tok/s models render smoothly without layout thrashing.
    func tick() {
        refreshContextPill()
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
        guard isStreaming else { return }

        let now = Date()
        // No token yet: the server is still reading the prompt. Keep a visible timer going.
        if let last = entries.last, !last.isUser, last.content.isEmpty, last.reasoning.isEmpty, last.error == nil {
            requestAnimationTick()
            let second = Int(now.timeIntervalSince(streamStartedAt))
            if second != lastWaitSecond {
                lastWaitSecond = second
                rebuildTranscript(scrollToBottom: true)
            }
        }
        guard let snap = streamBuffer.drainIfReady(forceIntervalReached: now.timeIntervalSince(lastStreamFlush) >= 0.033) else {
            return
        }

        lastStreamFlush = now
        if !entries.isEmpty {
            let lastIdx = entries.count - 1
            if !snap.content.isEmpty { entries[lastIdx].content += snap.content }
            if !snap.reasoning.isEmpty { entries[lastIdx].reasoning += snap.reasoning }
            if let metrics = snap.metrics { entries[lastIdx].metrics = metrics }
            if let err = snap.error { entries[lastIdx].error = err }
        }

        if snap.finished {
            isStreaming = false
            streamTask = nil
            connectionOK = snap.error == nil
            if let err = snap.error {
                connectionStatusText = err
                statusBanner.string = err
            } else if let metrics = snap.metrics {
                connectionStatusText = String(
                    format: "%.1f tok/s · %d tok · %.1fs",
                    metrics.tokensPerSecond,
                    metrics.completionTokens,
                    metrics.elapsedSeconds
                )
                statusBanner.string = connectionStatusText
            }
            updateSendButton()
        }

        // Only auto-scroll if user is already near the bottom.
        let nearBottom = scroll.contentOffset.y + scroll.bounds.height >= scroll.contentSize.height - 48
        rebuildTranscript(scrollToBottom: nearBottom || snap.finished)
    }

    private func cycleActiveProfile() {
        let profiles = aiSettings.profiles
        guard profiles.count > 1 else { return }
        let currentIndex = profiles.firstIndex(where: { $0.id == aiSettings.activeChatProfileID }) ?? 0
        let next = profiles[(currentIndex + 1) % profiles.count]
        connectionOK = nil
        onSelectProfile(next.id)
    }

    private func updateSendButton() {
        if isStreaming {
            sendButton.accessibilityLabel = "Stop generation"
            sendButton.symbol = .stop
        } else {
            sendButton.accessibilityLabel = "Send prompt"
            sendButton.symbol = .play
        }
        setNeedsLayout()
    }

    private func rebuildTranscript(scrollToBottom: Bool) {
        let items = entries.map { entry in
            AITranscriptContent.MessageModel(
                isUser: entry.isUser,
                title: entry.title,
                content: entry.content,
                reasoning: entry.reasoning,
                metrics: entry.metrics,
                error: entry.error,
                isStreaming: isStreaming && entry.content.isEmpty && !entry.isUser && entry.error == nil,
                waitingSeconds: isStreaming && entry.content.isEmpty && entry.reasoning.isEmpty && !entry.isUser
                    && entry.error == nil ? max(0, lastWaitSecond) : nil
            )
        }
        transcript.setMessages(items)
        layoutTranscript(scrollToBottom: scrollToBottom)
    }

    private func layoutTranscript(scrollToBottom: Bool) {
        let scrollW = max(120, scroll.bounds.width)
        let size = transcript.sizeThatFits(CGSize(width: scrollW, height: .greatestFiniteMagnitude))
        transcript.frame = CGRect(x: 0, y: 0, width: scrollW, height: max(size.height, scroll.bounds.height))
        transcript.layout()
        scroll.contentSize = CGSize(width: scrollW, height: size.height)
        if scrollToBottom {
            let maxOffset = max(0, size.height - scroll.bounds.height)
            scroll.contentOffset = CGPoint(x: 0, y: maxOffset)
        }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let pad: CGFloat = 10
        let w = max(0, bounds.width)

        // Row 1: Model selector + action icons
        let row1H: CGFloat = 34
        let actionsW: CGFloat = 24 * 4 + 4 * 3
        let dotSize: CGFloat = 7
        statusDot.frame = CGRect(x: pad, y: ((row1H - dotSize) / 2).rounded(), width: dotSize, height: dotSize)
        statusDot.cornerRadius = 3.5
        statusDot.color = switch connectionOK {
        case true?: palette.success
        case false?: palette.danger
        case nil: palette.accent
        }

        let pillMaxW = max(60, w - pad * 2 - dotSize - 8 - actionsW - 8)
        let pillSize = modelPill.sizeThatFits(CGSize(width: pillMaxW, height: 24))
        modelPill.frame = CGRect(x: pad + dotSize + 6, y: 5, width: min(pillMaxW, pillSize.width), height: 24)
        modelPill.layout()

        var ax = w - pad - 24
        for btn in [settingsButton, editButton, testButton, newChatButton] {
            btn.frame = CGRect(x: ax, y: 5, width: 24, height: 24)
            btn.layout()
            ax -= 28
        }

        topDivider.frame = CGRect(x: 0, y: row1H, width: w, height: 1)
        topDivider.layout()

        // Row 2: Context chip + quick prompt pills + status line
        var y = row1H + 7
        var px = pad
        let allPills = [contextPill] + quickButtons
        for pill in allPills {
            let s = pill.sizeThatFits(CGSize(width: max(40, w - pad * 2), height: 22))
            if px > pad && px + s.width > w - pad {
                px = pad
                y += 26
            }
            pill.frame = CGRect(x: px, y: y, width: min(s.width, max(40, w - pad * 2)), height: 22)
            pill.layout()
            px += pill.frame.width + 6
        }
        y += 26

        if !statusBanner.string.isEmpty {
            let bSize = statusBanner.layoutSize(CGSize(width: max(40, w - pad * 2), height: 32))
            statusBanner.frame = CGRect(x: pad, y: y, width: max(40, w - pad * 2), height: min(32, bSize.height))
            statusBanner.layout()
            y += statusBanner.frame.height + 5
        } else {
            statusBanner.frame = .zero
        }

        stripDivider.frame = CGRect(x: 0, y: y, width: w, height: 1)
        stripDivider.layout()
        y += 1

        // Bottom composer
        let composerH: CGFloat = 48
        let composerTop = max(y + 40, bounds.height - composerH)

        composerDivider.frame = CGRect(x: 0, y: composerTop, width: w, height: 1)
        composerDivider.layout()

        let fieldBox = CGRect(x: pad, y: composerTop + 8, width: max(40, w - pad * 2 - 34), height: 32)
        composerBorder.frame = fieldBox
        composerBorder.cornerRadius = 7
        composerBorder.color = palette.border
        composerBg.frame = fieldBox.insetBy(dx: 1, dy: 1)
        composerBg.cornerRadius = 6
        composerBg.color = palette.islandAlt

        promptField.frame = fieldBox.insetBy(dx: 6, dy: 2)
        promptField.layout()

        sendButton.frame = CGRect(x: w - pad - 28, y: composerTop + 10, width: 28, height: 28)
        sendButton.layout()

        // Scrollable transcript in between
        scroll.frame = CGRect(x: 0, y: y, width: w, height: max(0, composerTop - y))
        scroll.layout()
        layoutTranscript(scrollToBottom: false)
    }
}

// MARK: - Supporting Widgets

private final class AIActionPill: Widget {
    var onPress: () -> Void = {}
    var title: String {
        didSet {
            guard title != oldValue else { return }
            label.string = title
            accessibilityLabel = title
            setNeedsLayout()
        }
    }
    var isActiveTint = false { didSet { if isActiveTint != oldValue { setNeedsLayout() } } }

    private let prominent: Bool
    private let bg = RectangleWidget()
    private let border = RectangleWidget()
    private let label: Label
    private var hovered = false { didSet { if hovered != oldValue { setNeedsLayout() } } }

    init(renderer: TextRenderer, title: String, prominent: Bool) {
        self.title = title
        self.prominent = prominent
        self.label = Label(renderer, title, size: prominent ? 12 : 11, role: prominent ? .primary : .secondary)
        super.init()
        clipsToBounds = true
        cursor = .pointingHand
        accessibilityLabel = title
        for w in [border, bg, label] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let textW = ceil(label.width(of: title)) + 2
        return CGSize(width: min(proposed.width, textW + 16), height: prominent ? 24 : 22)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        border.frame = bounds
        border.cornerRadius = 6
        border.color = isActiveTint ? palette.tabSelectedBorder : palette.border
        bg.frame = bounds.insetBy(dx: 1, dy: 1)
        bg.cornerRadius = 5
        bg.color = if hovered {
            palette.hover
        } else if isActiveTint || prominent {
            palette.tabSelected
        } else {
            palette.islandAlt
        }
        label.role = (prominent || isActiveTint) ? .primary : .secondary
        let maxTextW = max(0, bounds.width - 12)
        label.setString(title, truncatingTo: maxTextW)
        label.frame = CGRect(x: 6, y: 0, width: maxTextW, height: bounds.height)
        label.layout()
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

private final class AITranscriptContent: Widget {
    struct MessageModel {
        let isUser: Bool
        let title: String
        let content: String
        let reasoning: String
        let metrics: AIStreamMetrics?
        let error: String?
        let isStreaming: Bool
        /// Seconds without any token yet (the server is reading the prompt).
        var waitingSeconds: Int? = nil
    }

    var onCopy: (String) -> Void = { _ in }
    var onInsert: (String) -> Void = { _ in }
    var onReplace: (String) -> Void = { _ in }

    private let renderer: TextRenderer
    private let boldRenderer: TextRenderer
    private let monoRenderer: TextRenderer
    private let emptyTitle: Label
    private let emptyDetail: Label
    private var cards: [AIMessageCard] = []

    init(renderer: TextRenderer, boldRenderer: TextRenderer, monoRenderer: TextRenderer) {
        self.renderer = renderer
        self.boldRenderer = boldRenderer
        self.monoRenderer = monoRenderer
        emptyTitle = Label(boldRenderer, "ChillIt AI Assistant", size: 13, role: .primary)
        emptyDetail = Label(
            renderer,
            "Ask about the open file, use quick actions above, or press \(KeyHint.primary("k")) in the editor for inline prompt edits. Tab accepts ghost-text completions.",
            size: 12,
            role: .muted
        )
        emptyDetail.wrapsContent = true
        super.init()
        emptyTitle.isHitTestVisible = false
        emptyDetail.isHitTestVisible = false
        addChild(emptyTitle)
        addChild(emptyDetail)
    }

    func setMessages(_ models: [MessageModel]) {
        // Reuse existing card widgets where possible to minimize allocations during streaming.
        while cards.count > models.count {
            cards.removeLast().removeFromParent()
        }
        while cards.count < models.count {
            let card = AIMessageCard(renderer: renderer, boldRenderer: boldRenderer, monoRenderer: monoRenderer)
            card.onCopy = { [weak self] in self?.onCopy($0) }
            card.onInsert = { [weak self] in self?.onInsert($0) }
            card.onReplace = { [weak self] in self?.onReplace($0) }
            cards.append(card)
            addChild(card)
        }
        for (index, model) in models.enumerated() {
            cards[index].configure(model)
        }
        setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let pad: CGFloat = 10
        let cardW = max(100, proposed.width - pad * 2)
        if cards.isEmpty {
            return CGSize(width: proposed.width, height: 140)
        }
        var y: CGFloat = pad
        for card in cards {
            let s = card.sizeThatFits(CGSize(width: cardW, height: .greatestFiniteMagnitude))
            y += s.height + 8
        }
        return CGSize(width: proposed.width, height: y + 4)
    }

    override func layoutSubviews() {
        let pad: CGFloat = 10
        let w = max(100, bounds.width - pad * 2)
        if cards.isEmpty {
            emptyTitle.frame = CGRect(x: pad, y: 26, width: w, height: 20)
            emptyTitle.layout()
            let detailSize = emptyDetail.layoutSize(CGSize(width: w, height: 120))
            emptyDetail.frame = CGRect(x: pad, y: 50, width: w, height: detailSize.height)
            emptyDetail.layout()
            return
        }
        emptyTitle.frame = .zero
        emptyDetail.frame = .zero

        var y: CGFloat = pad
        for card in cards {
            let s = card.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude))
            card.frame = CGRect(x: pad, y: y, width: w, height: s.height)
            card.layout()
            y += s.height + 8
        }
    }
}

private final class AIMessageCard: Widget {
    var onCopy: (String) -> Void = { _ in }
    var onInsert: (String) -> Void = { _ in }
    var onReplace: (String) -> Void = { _ in }

    private let renderer: TextRenderer
    private let boldRenderer: TextRenderer
    private let monoRenderer: TextRenderer

    private let border = RectangleWidget()
    private let bg = RectangleWidget()
    private let headerLabel: Label
    private let metricsLabel: Label
    private let reasoningLabel: Label
    private var bodyWidgets: [Widget] = []
    private var isUser = false
    private var lastContentSignature = ""

    init(renderer: TextRenderer, boldRenderer: TextRenderer, monoRenderer: TextRenderer) {
        self.renderer = renderer
        self.boldRenderer = boldRenderer
        self.monoRenderer = monoRenderer
        headerLabel = Label(boldRenderer, "", size: 11, role: .secondary)
        metricsLabel = Label(renderer, "", size: 10, role: .muted)
        reasoningLabel = Label(renderer, "", size: 11, role: .muted)
        reasoningLabel.wrapsContent = true
        super.init()
        for w in [border, bg, headerLabel, metricsLabel, reasoningLabel] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
    }

    func configure(_ model: AITranscriptContent.MessageModel) {
        isUser = model.isUser
        headerLabel.string = model.title
        if let m = model.metrics {
            metricsLabel.string = String(format: "%.0f tok/s · %d tok", m.tokensPerSecond, m.completionTokens)
        } else if model.waitingSeconds != nil {
            metricsLabel.string = "Reading context…"
        } else if model.isStreaming {
            metricsLabel.string = "Thinking…"
        } else {
            metricsLabel.string = ""
        }

        if !model.reasoning.isEmpty {
            let preview = model.reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
            if model.isStreaming {
                // While thinking, the latest thoughts show progress better than the first ones.
                let tail = preview.count > 220 ? "…" + String(preview.suffix(220)) : preview
                reasoningLabel.string = "Thinking: " + tail.replacingOccurrences(of: "\n", with: " ")
            } else {
                let flat = preview.replacingOccurrences(of: "```", with: "").split(whereSeparator: \.isNewline).joined(separator: " ")
                let clipped = flat.count > 160 ? String(flat.prefix(160)) + "…" : flat
                reasoningLabel.string = "Thought (\(preview.count) chars): \(clipped)"
            }
        } else {
            reasoningLabel.string = ""
        }

        let displayBody: String
        if let err = model.error {
            displayBody = "Error: \(err)"
        } else if let seconds = model.waitingSeconds {
            displayBody = seconds < 1 ? "Sending…" : "Reading the context… \(seconds) s"
        } else if model.content.isEmpty && model.isStreaming {
            displayBody = "Generating…"
        } else {
            displayBody = model.content
        }

        let sig = "\(model.isUser)|\(displayBody)"
        guard sig != lastContentSignature else {
            setNeedsLayout()
            return
        }
        lastContentSignature = sig

        for w in bodyWidgets { w.removeFromParent() }
        bodyWidgets.removeAll(keepingCapacity: true)

        if model.isUser {
            let label = Label(renderer, displayBody, size: 12, role: .primary)
            label.wrapsContent = true
            label.isHitTestVisible = false
            bodyWidgets.append(label)
            addChild(label)
        } else {
            let segments = AIContextBuilder.parseResponseSegments(displayBody)
            for seg in segments {
                switch seg {
                case .text(let text) where model.error == nil && model.waitingSeconds == nil:
                    let prose = AIMarkdownTextWidget(renderer: renderer, text: text)
                    bodyWidgets.append(prose)
                    addChild(prose)
                case .text(let text):
                    let label = Label(renderer, text, size: 12, role: model.error == nil ? .primary : .secondary)
                    label.wrapsContent = true
                    label.isHitTestVisible = false
                    bodyWidgets.append(label)
                    addChild(label)
                case .code(let language, let code):
                    let block = AICodeBlockWidget(
                        renderer: renderer,
                        monoRenderer: monoRenderer,
                        language: language,
                        code: code
                    )
                    block.onCopy = { [weak self] in self?.onCopy(code) }
                    block.onInsert = { [weak self] in self?.onInsert(code) }
                    block.onReplace = { [weak self] in self?.onReplace(code) }
                    bodyWidgets.append(block)
                    addChild(block)
                }
            }
        }
        setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let pad: CGFloat = 10
        let innerW = max(80, proposed.width - pad * 2)
        var y: CGFloat = pad + 18
        if !reasoningLabel.string.isEmpty {
            let rs = reasoningLabel.layoutSize(CGSize(width: innerW, height: 64))
            y += min(64, rs.height) + 6
        }
        for w in bodyWidgets {
            let s: CGSize
            if let label = w as? Label {
                s = label.layoutSize(CGSize(width: innerW, height: .greatestFiniteMagnitude))
            } else {
                s = w.sizeThatFits(CGSize(width: innerW, height: .greatestFiniteMagnitude))
            }
            y += s.height + 6
        }
        return CGSize(width: proposed.width, height: max(44, y + 4))
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let pad: CGFloat = 10
        let innerW = max(80, bounds.width - pad * 2)

        border.frame = bounds
        border.cornerRadius = 8
        border.color = isUser ? palette.tabSelectedBorder : palette.border
        bg.frame = bounds.insetBy(dx: 1, dy: 1)
        bg.cornerRadius = 7
        bg.color = isUser ? palette.tabSelected : palette.islandAlt

        let metricsW = metricsLabel.string.isEmpty ? 0 : min(130, ceil(metricsLabel.width(of: metricsLabel.string)) + 4)
        headerLabel.frame = CGRect(x: pad, y: pad - 2, width: max(40, innerW - metricsW - 6), height: 16)
        headerLabel.layout()

        if metricsW > 0 {
            metricsLabel.frame = CGRect(x: bounds.width - pad - metricsW, y: pad - 2, width: metricsW, height: 16)
            metricsLabel.layout()
        } else {
            metricsLabel.frame = .zero
        }

        var y: CGFloat = pad + 18
        if !reasoningLabel.string.isEmpty {
            let rs = reasoningLabel.layoutSize(CGSize(width: innerW, height: 64))
            reasoningLabel.frame = CGRect(x: pad, y: y, width: innerW, height: min(64, rs.height))
            reasoningLabel.layout()
            y += reasoningLabel.frame.height + 6
        } else {
            reasoningLabel.frame = .zero
        }

        for w in bodyWidgets {
            let h: CGFloat
            if let label = w as? Label {
                h = label.layoutSize(CGSize(width: innerW, height: .greatestFiniteMagnitude)).height
            } else {
                h = w.sizeThatFits(CGSize(width: innerW, height: .greatestFiniteMagnitude)).height
            }
            w.frame = CGRect(x: pad, y: y, width: innerW, height: h)
            w.layout()
            y += h + 6
        }
    }
}

private final class AICodeBlockWidget: Widget {
    var onCopy: () -> Void = {}
    var onInsert: () -> Void = {}
    var onReplace: () -> Void = {}

    private let border = RectangleWidget()
    private let bg = RectangleWidget()
    private let headerBg = RectangleWidget()
    private let langLabel: Label
    private let copyBtn: AIActionPill
    private let insertBtn: AIActionPill
    private let replaceBtn: AIActionPill
    private let codeLabel: Label

    init(renderer: TextRenderer, monoRenderer: TextRenderer, language: String, code: String) {
        langLabel = Label(renderer, language.isEmpty ? "code" : language, size: 10, role: .muted)
        copyBtn = AIActionPill(renderer: renderer, title: "Copy", prominent: false)
        insertBtn = AIActionPill(renderer: renderer, title: "Insert", prominent: false)
        replaceBtn = AIActionPill(renderer: renderer, title: "Apply", prominent: false)
        codeLabel = Label(monoRenderer, code, size: 11.5, role: .primary)
        codeLabel.wrapsContent = true
        super.init()
        clipsToBounds = true
        for w in [border, bg, headerBg, langLabel, codeLabel] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
        for b in [copyBtn, insertBtn, replaceBtn] { addChild(b) }
        copyBtn.onPress = { [weak self] in self?.onCopy() }
        insertBtn.onPress = { [weak self] in self?.onInsert() }
        replaceBtn.onPress = { [weak self] in self?.onReplace() }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let codeW = max(60, proposed.width - 16)
        let codeSize = codeLabel.layoutSize(CGSize(width: codeW, height: .greatestFiniteMagnitude))
        return CGSize(width: proposed.width, height: 28 + codeSize.height + 14)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        border.frame = bounds
        border.cornerRadius = 6
        border.color = palette.border
        bg.frame = bounds.insetBy(dx: 1, dy: 1)
        bg.cornerRadius = 5
        bg.color = palette.island

        headerBg.frame = CGRect(x: 1, y: 1, width: max(0, bounds.width - 2), height: 26)
        headerBg.color = palette.frame

        langLabel.frame = CGRect(x: 8, y: 4, width: 80, height: 18)
        langLabel.layout()

        var rx = bounds.width - 4
        for btn in [replaceBtn, insertBtn, copyBtn] {
            let s = btn.sizeThatFits(CGSize(width: 70, height: 20))
            rx -= s.width
            btn.frame = CGRect(x: rx, y: 3, width: s.width, height: 20)
            btn.layout()
            rx -= 4
        }

        let codeW = max(60, bounds.width - 16)
        let codeH = max(0, bounds.height - 34)
        codeLabel.frame = CGRect(x: 8, y: 31, width: codeW, height: codeH)
        codeLabel.layout()
    }
}

/// Markdown prose of an answer: headings, paragraphs and list items stacked, with strong and
/// inline-code runs colored. Fenced code blocks are separate `AICodeBlockWidget`s.
private final class AIMarkdownTextWidget: Widget {
    private struct Row {
        let label: TextWidget
        let marker: TextWidget?
        let indent: CGFloat
        let spacingBefore: CGFloat
    }

    private let blocks: [AIMarkdown.Block]
    private let renderer: TextRenderer
    private var rows: [Row] = []

    init(renderer: TextRenderer, text: String) {
        self.renderer = renderer
        self.blocks = AIMarkdown.blocks(text)
        super.init()
        isHitTestVisible = false
        var pendingGap = false
        for block in blocks {
            switch block {
            case .gap:
                pendingGap = true
            case .heading(let runs):
                let label = TextWidget(textRenderer: FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer)
                label.fontSize = 13
                addRow(label, runs: runs, heading: true, marker: nil, indent: 0, gap: pendingGap ? 8 : 4)
                pendingGap = false
            case .paragraph(let runs):
                addRow(TextWidget(textRenderer: renderer), runs: runs, heading: false, marker: nil, indent: 0,
                       gap: pendingGap ? 8 : 2)
                pendingGap = false
            case .listItem(let marker, let level, let runs):
                let markerLabel = TextWidget(textRenderer: renderer)
                markerLabel.string = marker
                markerLabel.fontSize = 12
                addRow(TextWidget(textRenderer: renderer), runs: runs, heading: false, marker: markerLabel,
                       indent: CGFloat(level) * 14 + (marker == "•" ? 14 : 20), gap: pendingGap ? 8 : 2)
                pendingGap = false
            }
        }
    }

    private var runsByLabel: [ObjectIdentifier: (runs: [AIMarkdown.Run], heading: Bool)] = [:]

    private func addRow(_ label: TextWidget, runs: [AIMarkdown.Run], heading: Bool, marker: TextWidget?,
                        indent: CGFloat, gap: CGFloat) {
        if !heading { label.fontSize = 12 }
        label.wrapsContent = true
        label.isHitTestVisible = false
        runsByLabel[ObjectIdentifier(label)] = (runs, heading)
        addChild(label)
        if let marker {
            marker.isHitTestVisible = false
            addChild(marker)
        }
        rows.append(Row(label: label, marker: marker, indent: indent, spacingBefore: rows.isEmpty ? 0 : gap))
    }

    private func applyColors() {
        let palette = ChillPalette.of(theme)
        for row in rows {
            guard let entry = runsByLabel[ObjectIdentifier(row.label)] else { continue }
            let base = entry.heading ? palette.textHeading : palette.text
            row.label.spans = entry.runs.map { run in
                switch run {
                case .plain(let text): TextSpan(text, color: base)
                case .strong(let text): TextSpan(text, color: palette.textHeading)
                case .code(let text): TextSpan(text, color: palette.syntax[.function] ?? palette.link)
                }
            }
            row.marker?.color = palette.textSecondary
        }
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        applyColors()
        var height: CGFloat = 0
        for row in rows {
            let width = max(40, proposed.width - row.indent)
            height += row.spacingBefore + row.label.layoutSize(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        }
        return CGSize(width: proposed.width, height: height)
    }

    override func layoutSubviews() {
        applyColors()
        var y: CGFloat = 0
        for row in rows {
            y += row.spacingBefore
            let width = max(40, bounds.width - row.indent)
            let height = row.label.layoutSize(CGSize(width: width, height: .greatestFiniteMagnitude)).height
            row.label.frame = CGRect(x: row.indent, y: y, width: width, height: height)
            row.label.layout()
            if let marker = row.marker {
                let markerWidth = marker.layoutSize(CGSize(width: 40, height: 20)).width
                marker.frame = CGRect(x: row.indent - markerWidth - 5, y: y, width: markerWidth, height: min(height, 18))
                marker.layout()
            }
            y += height
        }
    }
}
