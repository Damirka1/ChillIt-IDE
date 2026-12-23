import AlloyApp
import ChillItCore
import Foundation

/// Floating Cmd+I / Ctrl+I inline edit-by-prompt modal overlay.
/// Streams replacement code for the active selection (or current line) and applies it as a
/// single undoable edit when accepted.
final class AIInlineEditOverlay: Widget {
    let field: TextField
    var onAccept: (String) -> Void = { _ in }
    var onDismiss: () -> Void = {}

    private let renderer: TextRenderer
    private let monoRenderer: TextRenderer
    private let profile: AIModelProfile
    private let fileName: String
    private let language: String
    private let selectedCode: String
    private let surroundingBefore: String
    private let surroundingAfter: String
    private let wake: @Sendable () -> Void

    private let scrim = RectangleWidget()
    private let shadow = ShadowWidget()
    private let borderRect = RectangleWidget()
    private let cardBg = RectangleWidget()
    private let titleLabel: Label
    private let modelBadge: Label
    private let closeButton: IconButton
    private let headerDivider = Surface(.divider)

    private let inputBorder = RectangleWidget()
    private let inputBg = RectangleWidget()
    private let generateButton: AIModalButton

    private let previewBorder = RectangleWidget()
    private let previewBg = RectangleWidget()
    private let previewScroll = ScrollViewWidget()
    private let previewLabel: Label

    private let statusLabel: Label
    private let acceptButton: AIModalButton
    private let rejectButton: AIModalButton

    // Thread-safe streaming bridge
    private let streamBuffer = AIStreamBuffer()
    private var streamTask: Task<Void, Never>?
    private var rawBuffer = ""
    private var lastFlush = Date.distantPast

    private(set) var isGenerating = false
    private(set) var generatedCode = ""
    private var appearProgress: Float = 0

    init(
        renderer: TextRenderer,
        profile: AIModelProfile,
        fileName: String,
        language: String,
        lineRangeDescription: String,
        selectedCode: String,
        surroundingBefore: String,
        surroundingAfter: String,
        wake: @escaping @Sendable () -> Void
    ) {
        self.renderer = renderer
        self.monoRenderer = FontRegistry.shared.renderer(for: .mono) ?? renderer
        self.profile = profile
        self.fileName = fileName
        self.language = language
        self.selectedCode = selectedCode
        self.surroundingBefore = surroundingBefore
        self.surroundingAfter = surroundingAfter
        self.wake = wake

        let bold = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        titleLabel = Label(bold, L("Edit with AI · \(fileName) (\(lineRangeDescription))"), size: 13, role: .primary)
        modelBadge = Label(renderer, "\(profile.name) · \(profile.contextBadge)", size: 11, role: .muted)
        closeButton = IconButton(.close, side: 24, iconSize: 12, accessibility: L("Close AI Edit")) {}

        field = TextField(textRenderer: renderer, placeholder: L("Describe the edit… (Enter to generate)"))
        field.fontSize = 13
        field.showsBackground = false
        generateButton = AIModalButton(renderer: bold, title: L("Generate"), primary: true)

        previewLabel = Label(monoRenderer, selectedCode.isEmpty ? L("Generated code will stream here…") : selectedCode, size: 12, role: .secondary)
        previewLabel.wrapsContent = true

        statusLabel = Label(renderer, L("Press Enter to generate · \(KeyHint.of(.return, .primary)) to accept · Esc to cancel"), size: 11, role: .muted)
        acceptButton = AIModalButton(renderer: bold, title: L("Accept"), primary: true)
        rejectButton = AIModalButton(renderer: renderer, title: L("Cancel"), primary: false)

        super.init()
        opacity = 0
        requestAnimationTick()
        accessibilityLabel = L("AI Inline Edit")
        acceptButton.isEnabled = false

        for w in [scrim, borderRect, cardBg, titleLabel, modelBadge, inputBorder, inputBg, previewBorder, previewBg, previewLabel, statusLabel] as [Widget] {
            w.isHitTestVisible = false
        }

        previewScroll.axes = .vertical
        previewScroll.showsHorizontalIndicator = false
        previewScroll.addChild(previewLabel)

        for w in [
            scrim, shadow, borderRect, cardBg, titleLabel, modelBadge, closeButton, headerDivider,
            inputBorder, inputBg, field, generateButton,
            previewBorder, previewBg, previewScroll,
            statusLabel, rejectButton, acceptButton
        ] as [Widget] {
            addChild(w)
        }

        closeButton.onPress = { [weak self] in self?.cancelAndDismiss() }
        rejectButton.onPress = { [weak self] in self?.cancelAndDismiss() }
        acceptButton.onPress = { [weak self] in self?.acceptIfReady() }
        generateButton.onPress = { [weak self] in
            guard let self else { return }
            if self.isGenerating {
                self.stopGenerating()
            } else {
                self.startGenerating()
            }
        }
        field.onSubmit = { [weak self] _ in
            self?.startGenerating()
        }
    }

    func handleKey(_ event: KeyEvent) -> Bool {
        guard event.phase == .down else { return false }
        if event.key == .escape {
            cancelAndDismiss()
            return true
        }
        if event.key == .return && event.modifiers.contains(.primary) {
            if !generatedCode.isEmpty && !isGenerating {
                acceptIfReady()
                return true
            }
        }
        return false
    }

    func tick() {
        guard isGenerating else { return }
        let now = Date()
        guard let snap = streamBuffer.drainIfReady(forceIntervalReached: now.timeIntervalSince(lastFlush) >= 0.033) else {
            // New text may have come too early for another frame.
            let due = lastFlush.addingTimeInterval(0.034)
            if due > now { Widget.requestAnimationTick(at: due) }
            return
        }

        lastFlush = now
        if !snap.content.isEmpty {
            rawBuffer += snap.content
            let clean = AIContextBuilder.sanitizeCodeOutput(rawBuffer)
            generatedCode = clean
            previewLabel.role = .primary
            previewLabel.string = clean
        }

        if let metrics = snap.metrics {
            statusLabel.string = String(
                format: L("%@ · %.1f tok/s · %d tok"),
                snap.finished ? L("Ready") : L("Generating"),
                metrics.tokensPerSecond,
                metrics.completionTokens
            )
        }

        if snap.finished {
            isGenerating = false
            streamTask = nil
            generateButton.title = L("Regenerate")
            if let err = snap.error {
                statusLabel.string = L("Error: \(err)")
                acceptButton.isEnabled = false
            } else {
                acceptButton.isEnabled = !generatedCode.isEmpty
            }
        }

        layoutPreview()
        setNeedsLayout()
    }

    func cancelAndDismiss() {
        stopGenerating()
        onDismiss()
    }

    private func acceptIfReady() {
        guard !generatedCode.isEmpty else { return }
        stopGenerating()
        onAccept(generatedCode)
    }

    private func stopGenerating() {
        streamTask?.cancel()
        streamTask = nil
        _ = streamBuffer.reset()
        if isGenerating {
            isGenerating = false
            generateButton.title = L("Generate")
            setNeedsLayout()
        }
    }

    private func startGenerating() {
        let instruction = field.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty else { return }
        stopGenerating()

        let messages = AIContextBuilder.buildInlineEditMessages(
            fileName: fileName,
            language: language,
            instruction: instruction,
            selectedCode: selectedCode,
            surroundingBefore: surroundingBefore,
            surroundingAfter: surroundingAfter,
            contextWindow: profile.contextWindow
        )

        isGenerating = true
        rawBuffer = ""
        generatedCode = ""
        acceptButton.isEnabled = false
        generateButton.title = L("Stop")
        previewLabel.role = .muted
        previewLabel.string = L("Generating…")
        statusLabel.string = L("Streaming from \(profile.name)…")

        let gen = streamBuffer.reset()
        lastFlush = .distantPast
        setNeedsLayout()

        let buffer = streamBuffer
        let wake = self.wake
        streamTask = AIClient.shared.streamChat(
            profile: profile,
            messages: messages,
            maxTokens: min(profile.maxOutputTokens, 4096),
            temperature: 0.1,
            // The edit itself is wanted, not a reasoning preamble before it.
            thinking: false
        ) { event in
            buffer.append(event, generation: gen)
            wake()
        }
    }

    override func updateAnimation(dt: Float) {
        if appearProgress < 1 {
            appearProgress = min(1, appearProgress + max(0, dt) / 0.12)
            opacity = appearProgress
            if appearProgress < 1 { requestAnimationTick() }
        }
        super.updateAnimation(dt: dt)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    private func layoutPreview() {
        let w = max(120, previewScroll.bounds.width - 16)
        let s = previewLabel.layoutSize(CGSize(width: w, height: .greatestFiniteMagnitude))
        previewLabel.frame = CGRect(x: 8, y: 8, width: w, height: s.height)
        previewLabel.layout()
        previewScroll.contentSize = CGSize(width: previewScroll.bounds.width, height: s.height + 16)
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        scrim.frame = bounds
        scrim.color = palette.scrim

        let cardW = min(680, max(360, bounds.width - 80))
        let cardH = min(460, max(280, bounds.height - 120))
        let card = CGRect(
            x: ((bounds.width - cardW) / 2).rounded(),
            y: max(48, ((bounds.height - cardH) * 0.32).rounded()),
            width: cardW,
            height: cardH
        )

        shadow.frame = card
        shadow.cornerRadius = 12
        borderRect.frame = card
        borderRect.cornerRadius = 12
        borderRect.color = palette.border
        cardBg.frame = card.insetBy(dx: 1, dy: 1)
        cardBg.cornerRadius = 11
        cardBg.color = palette.overlay

        let pad: CGFloat = 14
        let headerH: CGFloat = 40
        let badgeW = min(200, ceil(modelBadge.width(of: modelBadge.string)) + 4)
        titleLabel.frame = CGRect(x: card.minX + pad, y: card.minY + 10, width: max(80, card.width - pad * 2 - badgeW - 36), height: 20)
        titleLabel.layout()

        modelBadge.frame = CGRect(x: card.maxX - pad - 28 - badgeW, y: card.minY + 12, width: badgeW, height: 18)
        modelBadge.layout()

        closeButton.frame = CGRect(x: card.maxX - pad - 24, y: card.minY + 8, width: 24, height: 24)
        closeButton.layout()

        headerDivider.frame = CGRect(x: card.minX + 1, y: card.minY + headerH, width: card.width - 2, height: 1)
        headerDivider.layout()

        // Prompt row
        let promptY = card.minY + headerH + 12
        let genBtnW: CGFloat = 94
        let inputBox = CGRect(x: card.minX + pad, y: promptY, width: card.width - pad * 2 - genBtnW - 8, height: 32)
        inputBorder.frame = inputBox
        inputBorder.cornerRadius = 7
        inputBorder.color = palette.border
        inputBg.frame = inputBox.insetBy(dx: 1, dy: 1)
        inputBg.cornerRadius = 6
        inputBg.color = palette.islandAlt

        field.frame = inputBox.insetBy(dx: 8, dy: 2)
        field.layout()

        generateButton.frame = CGRect(x: inputBox.maxX + 8, y: promptY, width: genBtnW, height: 32)
        generateButton.layout()

        // Preview area
        let footerH: CGFloat = 46
        let previewTop = promptY + 42
        let previewRect = CGRect(
            x: card.minX + pad,
            y: previewTop,
            width: card.width - pad * 2,
            height: max(80, card.maxY - footerH - previewTop - 8)
        )
        previewBorder.frame = previewRect
        previewBorder.cornerRadius = 7
        previewBorder.color = palette.border
        previewBg.frame = previewRect.insetBy(dx: 1, dy: 1)
        previewBg.cornerRadius = 6
        previewBg.color = palette.island

        previewScroll.frame = previewRect.insetBy(dx: 2, dy: 2)
        previewScroll.layout()
        layoutPreview()

        // Footer
        let footerY = card.maxY - footerH + 8
        let btnW: CGFloat = 84
        acceptButton.frame = CGRect(x: card.maxX - pad - btnW, y: footerY, width: btnW, height: 28)
        acceptButton.layout()
        rejectButton.frame = CGRect(x: acceptButton.frame.minX - 8 - btnW, y: footerY, width: btnW, height: 28)
        rejectButton.layout()

        statusLabel.frame = CGRect(x: card.minX + pad, y: footerY + 5, width: max(40, rejectButton.frame.minX - card.minX - pad - 12), height: 18)
        statusLabel.layout()
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if !cardBg.frame.contains(localPoint) {
            cancelAndDismiss()
        }
        return true
    }
}

private final class AIModalButton: Widget {
    var onPress: () -> Void = {}
    var title: String {
        didSet {
            guard title != oldValue else { return }
            label.string = title
            accessibilityLabel = title
            setNeedsLayout()
        }
    }

    private let primary: Bool
    private let bg = RectangleWidget()
    private let border = RectangleWidget()
    private let label: TextWidget
    private var hovered = false { didSet { if hovered != oldValue { setNeedsLayout() } } }

    init(renderer: TextRenderer, title: String, primary: Bool) {
        self.title = title
        self.primary = primary
        self.label = TextWidget(textRenderer: renderer)
        self.label.string = title
        self.label.fontSize = 12
        super.init()
        cursor = .pointingHand
        accessibilityLabel = title
        for w in [border, bg, label] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        opacity = isEnabled ? 1.0 : 0.45
        cursor = isEnabled ? .pointingHand : .arrow
        border.frame = bounds
        border.cornerRadius = 6
        border.color = primary ? palette.accent : palette.border
        bg.frame = bounds.insetBy(dx: 1, dy: 1)
        bg.cornerRadius = 5
        if primary {
            bg.color = hovered && isEnabled ? palette.link : palette.accent
            label.color = palette.onAccent
        } else {
            bg.color = hovered && isEnabled ? palette.hover : palette.islandAlt
            label.color = palette.text
        }
        let tw = min(bounds.width - 12, ceil(label.width(of: title)) + 2)
        label.frame = CGRect(x: ((bounds.width - tw) / 2).rounded(), y: 0, width: tw, height: bounds.height)
        label.layout()
    }

    override var wantsHover: Bool { isEnabled }
    override func hoverBegan() { if isEnabled { hovered = true } }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { isEnabled }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if isEnabled && bounds.contains(localPoint) { onPress() }
        return isEnabled
    }
}
