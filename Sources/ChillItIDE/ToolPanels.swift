import AlloyApp
import Foundation

/// Compact toolbar group for Run Configuration + Run / Debug / Stop actions
/// (JetBrains New UI style; hooks are ready for a build/run/debug backend).
final class RunToolbarGroup: Widget {
    var targetName: String {
        didSet {
            if targetName != oldValue {
                configLabel.string = targetName
                setNeedsLayout()
            }
        }
    }
    var isRunning: Bool = false {
        didSet {
            if isRunning != oldValue {
                stopButton.isEnabled = isRunning
                setNeedsLayout()
            }
        }
    }

    var onSelectConfig: () -> Void = {}
    var onRun: () -> Void = {}
    var onDebug: () -> Void = {}
    var onStop: () -> Void = {}

    private let configButton: RunConfigPill
    private let configLabel: Label
    private let runButton: TintedGlyphButton
    private let debugButton: TintedGlyphButton
    private let stopButton: TintedGlyphButton
    private let separator = RectangleWidget()

    init(renderer: TextRenderer, targetName: String = "ChillIt") {
        self.targetName = targetName
        self.configLabel = Label(renderer, targetName, size: 12, role: .primary)
        self.configButton = RunConfigPill(label: configLabel)
        self.runButton = TintedGlyphButton(glyph: "run", fallback: .play, accessibility: "Run (Shift+F10)", tintRole: .success)
        self.debugButton = TintedGlyphButton(glyph: "debug", fallback: .bug, accessibility: "Debug (Shift+F9)", tintRole: .success)
        self.stopButton = TintedGlyphButton(glyph: "stop", fallback: .stop, accessibility: "Stop", tintRole: .danger)
        super.init()
        stopButton.isEnabled = false
        separator.isHitTestVisible = false
        for w in [configButton, runButton, debugButton, stopButton, separator] as [Widget] {
            addChild(w)
        }
        configButton.onPress = { [weak self] in self?.onSelectConfig() }
        runButton.onPress = { [weak self] in self?.onRun() }
        debugButton.onPress = { [weak self] in self?.onDebug() }
        stopButton.onPress = { [weak self] in self?.onStop() }
    }

    override var wantsHover: Bool { true }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let cfg = configButton.sizeThatFits(CGSize(width: 180, height: 28))
        return CGSize(width: cfg.width + 4 + 28 * 3 + 4 + 1 + 6, height: 28)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let cfgSize = configButton.sizeThatFits(CGSize(width: 180, height: bounds.height))
        var x: CGFloat = 0
        configButton.frame = CGRect(x: x, y: 0, width: cfgSize.width, height: bounds.height)
        configButton.layout()
        x += cfgSize.width + 4

        for btn in [runButton, debugButton, stopButton] {
            btn.frame = CGRect(x: x, y: 0, width: 28, height: bounds.height)
            btn.layout()
            x += 28
        }

        separator.frame = CGRect(x: x + 4, y: ((bounds.height - 16) / 2).rounded(), width: 1, height: 16)
        separator.color = palette.border
    }
}

private final class RunConfigPill: Widget {
    var onPress: () -> Void = {}
    private let background = RectangleWidget()
    private let dot = RectangleWidget()
    private let label: Label
    private let chevron = AssetIcon(.glyph("chevron-down"), size: 16, fallbackSymbol: .chevronDown)
    private var hovered = false { didSet { if hovered != oldValue { requestAnimationTick() } } }
    private var hoverAmount: Float = 0

    init(label: Label) {
        self.label = label
        super.init()
        clipsToBounds = true
        cursor = .pointingHand
        accessibilityLabel = "Run Configuration"
        for w in [background, dot, label, chevron] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let textW = min(160, ceil(label.layoutSize(CGSize(width: 160, height: 28)).width) + 2)
        return CGSize(width: 8 + 8 + 6 + textW + 2 + 16 + 6, height: 28)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func updateAnimation(dt: Float) {
        let target: Float = hovered ? 1 : 0
        let delta = min(1, max(0, dt) / 0.12)
        hoverAmount += (target - hoverAmount) * delta
        if abs(target - hoverAmount) < 0.01 { hoverAmount = target } else { requestAnimationTick() }
        setNeedsLayout()
        super.updateAnimation(dt: dt)
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        background.frame = bounds
        background.cornerRadius = 6
        background.color = SIMD4(palette.hover.x, palette.hover.y, palette.hover.z, palette.hover.w * hoverAmount)

        dot.frame = CGRect(x: 8, y: ((bounds.height - 8) / 2).rounded(), width: 8, height: 8)
        dot.cornerRadius = 4
        dot.color = palette.accent

        let textMaxW = max(0, bounds.width - 44)
        let textSize = label.layoutSize(CGSize(width: textMaxW, height: bounds.height))
        let textW = min(textMaxW, textSize.width)
        label.frame = CGRect(x: 22, y: 0, width: textW, height: bounds.height)
        label.layout()

        chevron.color = palette.textSecondary
        chevron.frame = CGRect(x: 22 + textW + 2, y: ((bounds.height - 16) / 2).rounded(), width: 16, height: 16)
        chevron.layout()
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

private final class TintedGlyphButton: Widget {
    enum TintRole { case success, danger, secondary }

    var onPress: () -> Void = {}
    private let tintRole: TintRole
    private let background = RectangleWidget()
    private let icon: AssetIcon
    private var hovered = false { didSet { if hovered != oldValue { requestAnimationTick() } } }
    private var pressed = false { didSet { setNeedsLayout() } }
    private var hoverAmount: Float = 0

    init(glyph: String, fallback: IconSymbol, accessibility: String, tintRole: TintRole) {
        self.tintRole = tintRole
        self.icon = AssetIcon(.glyph(glyph), size: 16, fallbackSymbol: fallback)
        super.init()
        cursor = .pointingHand
        accessibilityLabel = accessibility
        background.isHitTestVisible = false
        icon.isHitTestVisible = false
        addChild(background)
        addChild(icon)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { CGSize(width: 28, height: 28) }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func updateAnimation(dt: Float) {
        let target: Float = (isEnabled && hovered) ? 1 : 0
        let delta = min(1, max(0, dt) / 0.12)
        hoverAmount += (target - hoverAmount) * delta
        if abs(target - hoverAmount) < 0.01 { hoverAmount = target } else { requestAnimationTick() }
        setNeedsLayout()
        super.updateAnimation(dt: dt)
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        cursor = isEnabled ? .pointingHand : .arrow
        opacity = isEnabled ? 1.0 : 0.40
        background.frame = bounds
        background.cornerRadius = 6
        if !isEnabled {
            background.color = .zero
        } else if pressed {
            background.color = palette.pressed
        } else {
            background.color = SIMD4(palette.hover.x, palette.hover.y, palette.hover.z, palette.hover.w * hoverAmount)
        }
        icon.color = switch tintRole {
        case .success: isEnabled ? palette.success : palette.textSecondary
        case .danger: isEnabled ? palette.danger : palette.textSecondary
        case .secondary: palette.textSecondary
        }
        icon.frame = CGRect(x: ((bounds.width - 16) / 2).rounded(), y: ((bounds.height - 16) / 2).rounded(), width: 16, height: 16)
        icon.layout()
    }

    override var wantsHover: Bool { isEnabled }
    override func hoverBegan() { if isEnabled { hovered = true } }
    override func hoverEnded() { hovered = false; pressed = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool {
        guard isEnabled else { return false }
        pressed = true
        return true
    }
    override func touchCancelled() { pressed = false }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        pressed = false
        if isEnabled && bounds.contains(localPoint) { onPress() }
        return isEnabled
    }
}

/// Right-side drawer island (Monitoring / Notifications / Structure),
/// styled after JetBrains New UI right tool windows.
final class RightToolPanel: Widget {
    enum Tool: String {
        case notifications
        case structure
        case monitoring

        var title: String {
            switch self {
            case .notifications: "Notifications"
            case .structure: "Structure"
            case .monitoring: "Monitoring"
            }
        }
    }

    var tool: Tool = .monitoring {
        didSet {
            if tool != oldValue {
                syncTool()
                setNeedsLayout()
            }
        }
    }
    var onCollapse: () -> Void = {}

    private let titleLabel: TextWidget
    private let collapseButton: IconButton
    private let headerDivider = Surface(.divider)

    // Monitoring view
    private let monitoringMessage: Label
    private let monitoringSub: Label
    private let metricCards: [MetricPlaceholderCard]

    // Notifications / Structure empty view
    private let emptyIcon = AssetIcon(.glyph("tool-notifications"), size: 22, fallbackSymbol: .info)
    private let emptyTitle: Label
    private let emptyDetail: Label

    init(renderer: TextRenderer) {
        let boldRenderer = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        titleLabel = TextWidget(textRenderer: boldRenderer)
        titleLabel.fontSize = 13
        collapseButton = IconButton(.minus, glyph: "minus", side: 24, iconSize: 14, accessibility: "Hide right panel") {}
        monitoringMessage = Label(renderer, "To view real-time performance insights,", size: 12, role: .muted)
        monitoringSub = Label(renderer, "run or debug your application", size: 12, role: .muted)
        metricCards = [
            MetricPlaceholderCard(renderer: renderer, title: "CPU", value: "—"),
            MetricPlaceholderCard(renderer: renderer, title: "Memory", value: "—"),
            MetricPlaceholderCard(renderer: renderer, title: "Threads", value: "—"),
        ]
        emptyTitle = Label(renderer, "", size: 13, role: .secondary)
        emptyDetail = Label(renderer, "", size: 12, role: .muted)
        super.init()
        clipsToBounds = true
        for w in [titleLabel, headerDivider, monitoringMessage, monitoringSub, emptyIcon, emptyTitle, emptyDetail] as [Widget] {
            w.isHitTestVisible = false
        }
        addChild(titleLabel)
        addChild(collapseButton)
        addChild(headerDivider)
        addChild(monitoringMessage)
        addChild(monitoringSub)
        for card in metricCards { addChild(card) }
        addChild(emptyIcon)
        addChild(emptyTitle)
        addChild(emptyDetail)
        collapseButton.onPress = { [weak self] in self?.onCollapse() }
        syncTool()
    }

    private func syncTool() {
        titleLabel.string = tool.title
        switch tool {
        case .monitoring:
            break
        case .notifications:
            emptyIcon.source = .glyph("tool-notifications")
            emptyTitle.string = "No notifications"
            emptyDetail.string = "Build, Git, and runtime events appear here."
        case .structure:
            emptyIcon.source = .glyph("tool-structure")
            emptyTitle.string = "No structure"
            emptyDetail.string = "Open a file to inspect its symbols."
        }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let headerH: CGFloat = 38
        titleLabel.color = palette.text
        let titleSize = titleLabel.layoutSize(CGSize(width: max(0, bounds.width - 54), height: headerH))
        titleLabel.frame = CGRect(x: 12, y: 0, width: titleSize.width, height: headerH)
        titleLabel.layout()

        collapseButton.frame = CGRect(x: bounds.width - 32, y: 7, width: 24, height: 24)
        collapseButton.layout()

        headerDivider.frame = CGRect(x: 0, y: headerH, width: bounds.width, height: 1)
        headerDivider.layout()

        let contentTop = headerH + 1
        let contentH = max(0, bounds.height - contentTop)

        if tool == .monitoring {
            emptyIcon.frame = .zero
            emptyTitle.frame = .zero
            emptyDetail.frame = .zero

            var cardY = contentTop + 14
            for card in metricCards {
                card.frame = CGRect(x: 12, y: cardY, width: max(0, bounds.width - 24), height: 48)
                card.layout()
                cardY += 56
            }

            let msgTop = max(cardY + 24, contentTop + (contentH - 40) * 0.56)
            let msg1Size = monitoringMessage.layoutSize(CGSize(width: max(0, bounds.width - 24), height: 20))
            let msg2Size = monitoringSub.layoutSize(CGSize(width: max(0, bounds.width - 24), height: 20))
            monitoringMessage.frame = CGRect(
                x: ((bounds.width - msg1Size.width) / 2).rounded(),
                y: msgTop,
                width: min(bounds.width - 24, msg1Size.width),
                height: 18
            )
            monitoringMessage.layout()
            monitoringSub.frame = CGRect(
                x: ((bounds.width - msg2Size.width) / 2).rounded(),
                y: msgTop + 18,
                width: min(bounds.width - 24, msg2Size.width),
                height: 18
            )
            monitoringSub.layout()
        } else {
            monitoringMessage.frame = .zero
            monitoringSub.frame = .zero
            for card in metricCards { card.frame = .zero }

            let centerY = contentTop + max(36, (contentH - 70) * 0.42)
            emptyIcon.color = palette.textMuted
            emptyIcon.frame = CGRect(x: ((bounds.width - 22) / 2).rounded(), y: centerY, width: 22, height: 22)
            emptyIcon.layout()

            let tSize = emptyTitle.layoutSize(CGSize(width: max(0, bounds.width - 24), height: 20))
            emptyTitle.frame = CGRect(x: ((bounds.width - tSize.width) / 2).rounded(), y: centerY + 30, width: min(bounds.width - 24, tSize.width), height: 20)
            emptyTitle.layout()

            let dSize = emptyDetail.layoutSize(CGSize(width: max(0, bounds.width - 28), height: 36))
            emptyDetail.frame = CGRect(x: ((bounds.width - dSize.width) / 2).rounded(), y: centerY + 52, width: min(bounds.width - 28, dSize.width), height: 20)
            emptyDetail.layout()
        }
    }
}

private final class MetricPlaceholderCard: Widget {
    private let border = RectangleWidget()
    private let bg = RectangleWidget()
    private let titleLabel: Label
    private let valueLabel: Label
    private let track = RectangleWidget()

    init(renderer: TextRenderer, title: String, value: String) {
        titleLabel = Label(renderer, title, size: 11, role: .secondary)
        valueLabel = Label(renderer, value, size: 12, role: .muted)
        super.init()
        for w in [border, bg, titleLabel, valueLabel, track] as [Widget] {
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
        border.frame = bounds
        border.cornerRadius = 7
        border.color = palette.border
        bg.frame = bounds.insetBy(dx: 1, dy: 1)
        bg.cornerRadius = 6
        bg.color = palette.islandAlt

        let tSize = titleLabel.layoutSize(CGSize(width: 120, height: 18))
        titleLabel.frame = CGRect(x: 10, y: 7, width: tSize.width, height: 18)
        titleLabel.layout()

        let vSize = valueLabel.layoutSize(CGSize(width: 80, height: 18))
        valueLabel.frame = CGRect(x: bounds.width - 10 - vSize.width, y: 7, width: vSize.width, height: 18)
        valueLabel.layout()

        track.frame = CGRect(x: 10, y: bounds.height - 13, width: max(0, bounds.width - 20), height: 4)
        track.cornerRadius = 2
        track.color = palette.border
    }
}

/// Placeholder bottom tool window pane for upcoming features (Build, Run, Debug, Git Log).
final class PlaceholderToolPane: Widget {
    var onCollapse: () -> Void = {}

    private let titleLabel: TextWidget
    private let collapseButton: IconButton
    private let divider = Surface(.divider)
    private let icon: AssetIcon
    private let message: Label

    init(renderer: TextRenderer, title: String, glyph: String, fallback: IconSymbol, emptyMessage: String) {
        let boldRenderer = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        titleLabel = TextWidget(textRenderer: boldRenderer)
        titleLabel.string = title
        titleLabel.fontSize = 13
        collapseButton = IconButton(.minus, glyph: "minus", side: 24, iconSize: 14, accessibility: "Hide \(title)") {}
        icon = AssetIcon(.glyph(glyph), size: 16, fallbackSymbol: fallback)
        message = Label(renderer, emptyMessage, size: 12, role: .muted)
        super.init()
        clipsToBounds = true
        for w in [titleLabel, divider, icon, message] as [Widget] { w.isHitTestVisible = false }
        addChild(titleLabel)
        addChild(collapseButton)
        addChild(divider)
        addChild(icon)
        addChild(message)
        collapseButton.onPress = { [weak self] in self?.onCollapse() }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let headerH: CGFloat = 36
        titleLabel.color = palette.text
        let titleSize = titleLabel.layoutSize(CGSize(width: 200, height: headerH))
        titleLabel.frame = CGRect(x: 12, y: 0, width: titleSize.width, height: headerH)
        titleLabel.layout()

        collapseButton.frame = CGRect(x: bounds.width - 32, y: 6, width: 24, height: 24)
        collapseButton.layout()

        divider.frame = CGRect(x: 0, y: headerH, width: bounds.width, height: 1)
        divider.layout()

        icon.color = palette.textMuted
        icon.frame = CGRect(x: 14, y: headerH + 14, width: 16, height: 16)
        icon.layout()

        message.frame = CGRect(x: 38, y: headerH + 12, width: max(0, bounds.width - 52), height: 20)
        message.layout()
    }
}
