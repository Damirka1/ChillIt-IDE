import AlloyApp
import ChillItCore
import Foundation

/// Compact toolbar group for Run Configuration + Run / Debug / Stop actions
/// (JetBrains New UI style; hooks are ready for a build/run/debug backend).
final class RunToolbarGroup: Widget {
    var targetName: String {
        didSet {
            if targetName != oldValue {
                configButton.title = targetName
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

    /// A program started with Run (not Debug) is alive: the Run button restarts it.
    var showsRerun: Bool = false {
        didSet {
            guard showsRerun != oldValue else { return }
            if showsRerun {
                runButton.setGlyph("restart", fallback: .refresh, accessibility: L("Rerun (Shift+F10)"))
            } else {
                runButton.setGlyph("run", fallback: .play, accessibility: L("Run (Shift+F10)"))
            }
        }
    }

    /// The Android device the app runs on; nil hides the picker.
    var device: (name: String, isRunning: Bool)? {
        didSet {
            guard device?.name != oldValue?.name || device?.isRunning != oldValue?.isRunning else { return }
            if let device {
                if deviceButton.parent == nil { addChild(deviceButton) }
                deviceButton.title = device.name
                deviceButton.isActive = device.isRunning
            } else {
                deviceButton.removeFromParent()
            }
            setNeedsLayout()
        }
    }
    /// Where the device menu opens.
    var deviceMenuAnchor: CGFloat { deviceButton.absoluteFrame.minX }

    var onSelectConfig: () -> Void = {}
    var onSelectDevice: () -> Void = {}
    var onRun: () -> Void = {}
    var onDebug: () -> Void = {}
    var onStop: () -> Void = {}

    var configChevron: MenuChevron { configButton.chevron }
    private let configButton: RunConfigPill
    private let configLabel: Label
    private let deviceButton: RunConfigPill
    private let runButton: TintedGlyphButton
    private let debugButton: TintedGlyphButton
    private let stopButton: TintedGlyphButton
    private let separator = RectangleWidget()

    init(renderer: TextRenderer, targetName: String = "ChillIt") {
        self.targetName = targetName
        self.configLabel = Label(renderer, targetName, size: 12, role: .primary)
        self.configButton = RunConfigPill(label: configLabel)
        configButton.title = targetName
        self.deviceButton = RunConfigPill(label: Label(renderer, "", size: 12, role: .primary), purpose: L("Android Device"))
        self.runButton = TintedGlyphButton(glyph: "run", fallback: .play, accessibility: L("Run (Shift+F10)"), tintRole: .success)
        self.debugButton = TintedGlyphButton(glyph: "debug", fallback: .bug, accessibility: L("Debug (Shift+F9)"), tintRole: .success)
        self.stopButton = TintedGlyphButton(glyph: "stop", fallback: .stop, accessibility: L("Stop"), tintRole: .danger)
        super.init()
        stopButton.isEnabled = false
        separator.isHitTestVisible = false
        for w in [configButton, runButton, debugButton, stopButton, separator] as [Widget] {
            addChild(w)
        }
        configButton.onPress = { [weak self] in self?.onSelectConfig() }
        deviceButton.onPress = { [weak self] in self?.onSelectDevice() }
        runButton.onPress = { [weak self] in self?.onRun() }
        debugButton.onPress = { [weak self] in self?.onDebug() }
        stopButton.onPress = { [weak self] in self?.onStop() }
    }

    override var wantsHover: Bool { true }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let cfg = configButton.sizeThatFits(CGSize(width: RunConfigPill.maxTextWidth, height: 28))
        let deviceWidth = device != nil ? deviceButton.sizeThatFits(CGSize(width: RunConfigPill.maxTextWidth, height: 28)).width + 4 : 0
        return CGSize(width: cfg.width + 4 + deviceWidth + 28 * 3 + 4 + 1 + 6, height: 28)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let cfgSize = configButton.sizeThatFits(CGSize(width: RunConfigPill.maxTextWidth, height: bounds.height))
        var x: CGFloat = 0
        configButton.frame = CGRect(x: x, y: 0, width: cfgSize.width, height: bounds.height)
        configButton.layout()
        x += cfgSize.width + 4
        if device != nil {
            let size = deviceButton.sizeThatFits(CGSize(width: RunConfigPill.maxTextWidth, height: bounds.height))
            deviceButton.frame = CGRect(x: x, y: 0, width: size.width, height: bounds.height)
            deviceButton.layout()
            x += size.width + 4
        }

        for btn in [runButton, debugButton, stopButton] {
            btn.frame = CGRect(x: x, y: 0, width: 28, height: bounds.height)
            btn.layout()
            x += 28
        }

        separator.frame = CGRect(x: x + 4, y: ((bounds.height - 16) / 2).rounded(), width: 1, height: 16)
        separator.color = palette.border
    }
}

final class RunConfigPill: Widget {
    override var hoverHintText: String? { HoverHint.of(hoverHint ?? accessibilityLabel) }
    /// Longest name shown in full; longer ones end with "…" (the menu shows them whole).
    static let maxTextWidth: CGFloat = 260
    var onPress: () -> Void = {}
    var title = "" {
        didSet {
            accessibilityLabel = purpose + ": " + title
            setNeedsLayout()
        }
    }
    private let background = RectangleWidget()
    private let dot = RectangleWidget()
    private let label: Label
    let chevron = MenuChevron()
    private var hovered = false { didSet { if hovered != oldValue { requestAnimationTick() } } }
    private var hoverAmount: Float = 0
    private let purpose: String
    /// Grey dot when false: a device that is switched off.
    var isActive = true { didSet { if isActive != oldValue { setNeedsLayout() } } }
    /// Room for the dot and its gap.
    private let dotSpace: CGFloat

    init(label: Label, purpose: String = L("Run Configuration"), showsDot: Bool = true) {
        self.label = label
        dotSpace = showsDot ? 14 : 0
        self.purpose = purpose
        super.init()
        clipsToBounds = true
        cursor = .pointingHand
        accessibilityLabel = purpose
        for w in [background, dot, label, chevron] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let textW = min(Self.maxTextWidth, ceil(label.width(of: title)) + 2)
        return CGSize(width: 8 + dotSpace + textW + 2 + 16 + 6, height: 28)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func updateAnimation(dt: Float) {
        let target: Float = hovered ? 1 : 0
        // Only a fade in progress changes the picture; a settled button must not
        // invalidate the tree every tick (that keeps the window drawing forever).
        if hoverAmount != target {
            let delta = min(1, max(0, dt) / 0.12)
            hoverAmount += (target - hoverAmount) * delta
            if abs(target - hoverAmount) < 0.01 { hoverAmount = target } else { requestAnimationTick() }
            setNeedsLayout()
        }
        super.updateAnimation(dt: dt)
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        background.frame = bounds
        background.cornerRadius = 6
        background.color = SIMD4(palette.hover.x, palette.hover.y, palette.hover.z, palette.hover.w * hoverAmount)

        dot.frame = dotSpace > 0 ? CGRect(x: 8, y: ((bounds.height - 8) / 2).rounded(), width: 8, height: 8) : .zero
        dot.cornerRadius = 4
        dot.color = isActive ? palette.accent : palette.textMuted

        let textMaxW = max(0, bounds.width - 30 - dotSpace)
        label.setString(title, truncatingTo: textMaxW)
        let textW = min(textMaxW, ceil(label.width(of: label.string)) + 2)
        label.frame = CGRect(x: 8 + dotSpace, y: 0, width: textW, height: bounds.height)
        label.layout()

        chevron.color = palette.textSecondary
        chevron.frame = CGRect(x: 8 + dotSpace + textW + 2, y: ((bounds.height - 16) / 2).rounded(), width: 16, height: 16)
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
    override var hoverHintText: String? { HoverHint.of(hoverHint ?? accessibilityLabel) }
    enum TintRole { case success, danger, secondary }

    var onPress: () -> Void = {}
    private let tintRole: TintRole
    private let background = RectangleWidget()
    private var icon: AssetIcon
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

    func setGlyph(_ glyph: String, fallback: IconSymbol, accessibility: String) {
        icon.removeFromParent()
        icon = AssetIcon(.glyph(glyph), size: 16, fallbackSymbol: fallback)
        icon.isHitTestVisible = false
        addChild(icon)
        accessibilityLabel = accessibility
        setNeedsLayout()
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func updateAnimation(dt: Float) {
        let target: Float = (isEnabled && hovered) ? 1 : 0
        // Only a fade in progress changes the picture; a settled button must not
        // invalidate the tree every tick (that keeps the window drawing forever).
        if hoverAmount != target {
            let delta = min(1, max(0, dt) / 0.12)
            hoverAmount += (target - hoverAmount) * delta
            if abs(target - hoverAmount) < 0.01 { hoverAmount = target } else { requestAnimationTick() }
            setNeedsLayout()
        }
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
        case ai
        case database
        case notifications
        case structure
        case monitoring
        case android

        var title: String {
            switch self {
            case .ai: L("AI Assistant")
            case .database: L("Database")
            case .notifications: L("Notifications")
            case .structure: L("Structure")
            case .monitoring: L("Monitoring")
            case .android: "Android"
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

    let aiPane: AIPane
    let databasePane: DatabasePane
    let androidPane: AndroidPane

    // Monitoring view: the IDE, then the launched program with its child processes.
    private let monitoringMessage: Label
    private let monitoringSub: Label
    private let metricCards: [MetricCard]
    private var monitoredPID: UInt32?
    private let appDivider = Surface(.divider)
    private let appTitle: Label
    private let appSub: Label
    private let appHint: Label
    private let appCards: [MetricCard]
    private var appPID: UInt32?
    private var appName = ""

    // Notifications / Structure empty view
    private let emptyIcon = AssetIcon(.glyph("tool-notifications"), size: 22, fallbackSymbol: .info)
    private let emptyTitle: Label
    private let emptyDetail: Label

    init(renderer: TextRenderer) {
        let boldRenderer = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        titleLabel = TextWidget(textRenderer: boldRenderer)
        titleLabel.fontSize = 13
        collapseButton = IconButton(.minus, glyph: "minus", side: 24, iconSize: 14, accessibility: L("Hide right panel")) {}
        monitoringMessage = Label(boldRenderer, "", size: 13, role: .primary)
        monitoringSub = Label(renderer, "", size: 12, role: .muted)
        metricCards = [
            MetricCard(renderer: renderer, title: L("CPU / core")),
            MetricCard(renderer: renderer, title: L("Memory")),
            MetricCard(renderer: renderer, title: L("Threads")),
        ]
        appTitle = Label(boldRenderer, "", size: 13, role: .primary)
        appSub = Label(renderer, "", size: 12, role: .muted)
        appHint = Label(renderer, L("Run or debug a configuration to see its CPU and memory here."), size: 12, role: .muted)
        appHint.wrapsContent = true
        appCards = [
            MetricCard(renderer: renderer, title: L("CPU / core")),
            MetricCard(renderer: renderer, title: L("Memory")),
            MetricCard(renderer: renderer, title: L("Threads")),
        ]
        emptyTitle = Label(renderer, "", size: 13, role: .secondary)
        emptyDetail = Label(renderer, "", size: 12, role: .muted)
        aiPane = AIPane(renderer: renderer)
        databasePane = DatabasePane(renderer: renderer)
        androidPane = AndroidPane(renderer: renderer)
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
        for w in [appDivider, appTitle, appSub, appHint] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
        for card in appCards { addChild(card) }
        addChild(emptyIcon)
        addChild(emptyTitle)
        addChild(emptyDetail)
        addChild(aiPane)
        addChild(databasePane)
        addChild(androidPane)
        collapseButton.onPress = { [weak self] in self?.onCollapse() }
        syncTool()
    }

    /// Starts showing the IDE and, when given, the launched program (root PID and its name).
    func monitor(ide pid: UInt32, app: (pid: UInt32, name: String)?) {
        monitoredPID = pid
        monitoringMessage.string = "ChillIt IDE"
        monitoringSub.string = "PID \(pid)"
        for card in metricCards { card.value = L("Measuring…") }
        appPID = app?.pid
        appName = app?.name ?? ""
        appSub.string = app.map { "PID \($0.pid)" } ?? ""
        for card in appCards { card.value = L("Measuring…") }
        setNeedsLayout()
    }

    func updateMetrics(ide metrics: ProcessMetrics?, app: ProcessTreeMetrics?) {
        if let monitoredPID {
            monitoringSub.string = metrics == nil ? L("PID \(monitoredPID) · unavailable") : "PID \(monitoredPID)"
            metricCards[0].value = metrics?.cpuPercent.map { String(format: "%.1f%%", $0) }
                ?? (metrics == nil ? L("Unavailable") : L("Measuring…"))
            metricCards[1].value = metrics?.residentBytes.map(Self.memory) ?? L("Unavailable")
            metricCards[2].value = metrics?.threadCount.map(String.init) ?? L("Unavailable")
        }
        if let appPID {
            if let app {
                var parts = ["PID \(appPID)"]
                parts.append(app.processCount == 1 ? L("1 process") : L("\(app.processCount) processes"))
                if let main = app.mainProcess, !main.isEmpty { parts.append(main) }
                appSub.string = parts.joined(separator: " · ")
                appCards[0].value = app.cpuPercent.map { String(format: "%.1f%%", $0) } ?? L("Measuring…")
                appCards[1].value = Self.memory(app.residentBytes)
                appCards[2].value = String(app.threadCount)
            } else {
                appSub.string = L("PID \(appPID) · exited")
                for card in appCards { card.value = "—" }
            }
        }
        setNeedsLayout()
    }

    private static func memory(_ bytes: UInt64) -> String {
        let mib = Double(bytes) / 1_048_576
        return mib >= 1024 ? String(format: L("%.2f GiB"), mib / 1024) : String(format: L("%.1f MiB"), mib)
    }

    /// The chat was in the middle of the window and comes back.
    func takeBack(_ pane: AIPane) {
        pane.removeFromParent()
        addChild(pane)
        setNeedsLayout()
    }

    private func syncTool() {
        titleLabel.string = tool.title
        switch tool {
        case .ai, .database:
            break
        case .monitoring, .android:
            break
        case .notifications:
            emptyIcon.source = .glyph("tool-notifications")
            emptyTitle.string = L("No notifications")
            emptyDetail.string = L("Build, Git, and runtime events appear here.")
        case .structure:
            emptyIcon.source = .glyph("tool-structure")
            emptyTitle.string = L("No structure")
            emptyDetail.string = L("Open a file to inspect its symbols.")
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

        androidPane.isHitTestVisible = tool == .android
        androidPane.frame = tool == .android ? CGRect(x: 0, y: contentTop, width: bounds.width, height: contentH) : .zero
        androidPane.layout()

        databasePane.isHitTestVisible = tool == .database
        databasePane.frame = tool == .database ? CGRect(x: 0, y: contentTop, width: bounds.width, height: contentH) : .zero
        databasePane.layout()

        if tool == .ai || tool == .android || tool == .database {
            emptyIcon.frame = .zero
            emptyTitle.frame = .zero
            emptyDetail.frame = .zero
            monitoringMessage.frame = .zero
            monitoringSub.frame = .zero
            for card in metricCards + appCards { card.frame = .zero }
            for w in [appDivider, appTitle, appSub, appHint] as [Widget] { w.frame = .zero }

            if aiPane.parent === self {
                aiPane.isHitTestVisible = tool == .ai
                aiPane.frame = tool == .ai ? CGRect(x: 0, y: contentTop, width: bounds.width, height: contentH) : .zero
                aiPane.layout()
            }
        } else if tool == .monitoring {
            if aiPane.parent === self {
                aiPane.isHitTestVisible = false
                aiPane.frame = .zero
            }
            emptyIcon.frame = .zero
            emptyTitle.frame = .zero
            emptyDetail.frame = .zero

            let width = max(0, bounds.width - 24)
            monitoringMessage.frame = CGRect(x: 12, y: contentTop + 11, width: width, height: 21)
            monitoringSub.frame = CGRect(x: 12, y: contentTop + 32, width: width, height: 18)
            monitoringMessage.layout()
            monitoringSub.layout()
            var cardY = contentTop + 58
            for card in metricCards {
                card.frame = CGRect(x: 12, y: cardY, width: width, height: 40)
                card.layout()
                cardY += 46
            }
            appDivider.frame = CGRect(x: 12, y: cardY + 6, width: width, height: 1)
            appDivider.layout()
            let appTop = cardY + 18
            if appPID != nil {
                appHint.frame = .zero
                appTitle.setString(appName, truncatingTo: width)
                appTitle.frame = CGRect(x: 12, y: appTop, width: width, height: 21)
                appSub.setString(appSub.string, truncatingTo: width)
                appSub.frame = CGRect(x: 12, y: appTop + 21, width: width, height: 18)
                var y = appTop + 47
                for card in appCards {
                    card.frame = CGRect(x: 12, y: y, width: width, height: 40)
                    card.layout()
                    y += 46
                }
            } else {
                appTitle.frame = .zero
                appSub.frame = .zero
                for card in appCards { card.frame = .zero }
                appHint.frame = CGRect(x: 12, y: appTop, width: width, height: appHint.layoutSize(CGSize(width: width, height: 60)).height)
            }
            appTitle.layout()
            appSub.layout()
            appHint.layout()
        } else {
            if aiPane.parent === self {
                aiPane.isHitTestVisible = false
                aiPane.frame = .zero
            }
            monitoringMessage.frame = .zero
            monitoringSub.frame = .zero
            for card in metricCards + appCards { card.frame = .zero }
            for w in [appDivider, appTitle, appSub, appHint] as [Widget] { w.frame = .zero }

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

private final class MetricCard: Widget {
    var value: String {
        get { valueLabel.string }
        set { if valueLabel.string != newValue { valueLabel.string = newValue; setNeedsLayout() } }
    }

    private let border = RectangleWidget()
    private let bg = RectangleWidget()
    private let titleLabel: Label
    private let valueLabel: Label

    init(renderer: TextRenderer, title: String) {
        titleLabel = Label(renderer, title, size: 12, role: .secondary)
        valueLabel = Label(renderer, "", size: 16, role: .primary)
        super.init()
        for widget in [border, bg, titleLabel, valueLabel] as [Widget] {
            widget.isHitTestVisible = false
            addChild(widget)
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
        titleLabel.frame = CGRect(x: 10, y: 0, width: 63, height: bounds.height)
        titleLabel.layout()
        let width = min(max(0, bounds.width - 81), valueLabel.layoutSize(bounds.size).width)
        valueLabel.frame = CGRect(x: bounds.width - 10 - width, y: 0, width: width, height: bounds.height)
        valueLabel.layout()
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
        collapseButton = IconButton(.minus, glyph: "minus", side: 24, iconSize: 14, accessibility: L("Hide \(title)")) {}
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
