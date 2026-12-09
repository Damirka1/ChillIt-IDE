import AlloyApp
import Foundation

/// A filled rectangle that takes its color from the current theme, so it
/// follows a theme switch without the owner recoloring it.
final class Surface: Widget {
    enum Role { case panel, editor, divider }

    private let fill = RectangleWidget()
    private let role: Role

    init(_ role: Role) {
        self.role = role
        super.init()
        isHitTestVisible = false
        addChild(fill)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        switch role {
        case .panel: fill.color = theme.panelBackground
        case .editor: fill.color = theme.cardBackground
        case .divider: fill.color = theme.dividerColor
        }
        fill.frame = bounds
    }
}

/// Rounded "island" panel resting on the window frame (10 px radius, subtle 1 px border).
final class Island: Widget {
    private let borderRect = RectangleWidget()
    private let fillRect = RectangleWidget()
    private let content: Widget
    var cornerRadius: Float = 10

    init(_ content: Widget, cornerRadius: Float = 10) {
        self.content = content
        self.cornerRadius = cornerRadius
        super.init()
        clipsToBounds = true
        borderRect.isHitTestVisible = false
        fillRect.isHitTestVisible = false
        addChild(borderRect)
        addChild(fillRect)
        addChild(content)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        borderRect.frame = bounds
        borderRect.cornerRadius = cornerRadius
        borderRect.color = palette.border

        let inset: CGFloat = 1
        let inner = CGRect(
            x: inset, y: inset,
            width: max(0, bounds.width - inset * 2),
            height: max(0, bounds.height - inset * 2)
        )
        fillRect.frame = inner
        fillRect.cornerRadius = max(0, cornerRadius - Float(inset))
        fillRect.color = palette.island

        // Keep content inset from the rounded corners so scrolled rows don't poke past the curve.
        content.frame = CGRect(
            x: inset, y: inset,
            width: inner.width,
            height: inner.height
        )
        content.layout()
    }
}

/// Toolbar project switcher widget: 20×20 colored badge + project name + chevron.
final class ProjectWidget: Widget {
    var projectName: String {
        didSet {
            guard projectName != oldValue else { return }
            updateLabels()
            setNeedsLayout()
        }
    }
    var onPress: () -> Void

    private let hoverBg = RectangleWidget()
    private let badgeBg = RectangleWidget()
    private let badgeLetter: TextWidget
    private let nameLabel: Label
    private let chevron = IconWidget(.chevronDown, size: 12)
    private var hovered = false { didSet { setNeedsLayout() } }
    private var pressed = false { didSet { setNeedsLayout() } }

    init(_ renderer: TextRenderer, projectName: String, onPress: @escaping () -> Void) {
        self.projectName = projectName
        self.onPress = onPress
        let boldRenderer = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        self.badgeLetter = TextWidget(textRenderer: boldRenderer)
        self.badgeLetter.fontSize = 12
        self.badgeLetter.color = SIMD4(1, 1, 1, 1)
        self.nameLabel = Label(renderer, projectName, size: 13, role: .primary)
        super.init()
        accessibilityLabel = "Project \(projectName)"
        hoverBg.isHitTestVisible = false
        badgeBg.isHitTestVisible = false
        badgeLetter.isHitTestVisible = false
        nameLabel.isHitTestVisible = false
        chevron.isHitTestVisible = false
        addChild(hoverBg)
        addChild(badgeBg)
        addChild(badgeLetter)
        addChild(nameLabel)
        addChild(chevron)
        updateLabels()
    }

    private func updateLabels() {
        let initial = projectName.first.map { String($0).uppercased() } ?? "C"
        badgeLetter.string = initial
        nameLabel.string = projectName
        accessibilityLabel = "Project \(projectName)"
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let nameW = nameLabel.layoutSize(CGSize(width: 220, height: 28)).width
        return CGSize(width: 6 + 20 + 8 + nameW + 4 + 12 + 6, height: 28)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        hoverBg.frame = bounds
        hoverBg.cornerRadius = 6
        hoverBg.color = pressed ? palette.pressed : (hovered ? palette.hover : .zero)

        let badgeY = ((bounds.height - 20) / 2).rounded()
        badgeBg.frame = CGRect(x: 6, y: badgeY, width: 20, height: 20)
        badgeBg.cornerRadius = 4
        badgeBg.color = ChillPalette.projectAccent(for: projectName)

        let letterSize = badgeLetter.layoutSize(CGSize(width: 20, height: 20))
        badgeLetter.frame = CGRect(
            x: 6 + ((20 - letterSize.width) / 2).rounded(),
            y: badgeY,
            width: letterSize.width,
            height: 20
        )
        badgeLetter.layout()

        let nameSize = nameLabel.layoutSize(CGSize(width: max(0, bounds.width - 56), height: bounds.height))
        nameLabel.frame = CGRect(x: 34, y: 0, width: nameSize.width, height: bounds.height)
        nameLabel.layout()

        chevron.color = palette.textSecondary
        chevron.frame = CGRect(x: 34 + nameSize.width + 4, y: ((bounds.height - 12) / 2).rounded(), width: 12, height: 12)
        chevron.layout()
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { pressed = true; return true }
    override func touchCancelled() { pressed = false }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        pressed = false
        if bounds.contains(localPoint) { onPress() }
        return true
    }
}

/// Toolbar VCS branch indicator (shown only when a git branch is active).
final class BranchWidget: Widget {
    var branch: String = "" {
        didSet {
            guard branch != oldValue else { return }
            label.string = branch
            opacity = branch.isEmpty ? 0 : 1
            setNeedsLayout()
        }
    }

    private let icon = IconWidget(.gitBranch, size: 14)
    private let label: Label
    private let chevron = IconWidget(.chevronDown, size: 12)

    init(_ renderer: TextRenderer) {
        self.label = Label(renderer, "", size: 13, role: .primary)
        super.init()
        opacity = 0
        icon.isHitTestVisible = false
        label.isHitTestVisible = false
        chevron.isHitTestVisible = false
        addChild(icon)
        addChild(label)
        addChild(chevron)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        guard !branch.isEmpty else { return .zero }
        let labelW = label.layoutSize(CGSize(width: 180, height: 28)).width
        return CGSize(width: 6 + 14 + 6 + labelW + 4 + 12 + 6, height: 28)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        icon.color = palette.textSecondary
        icon.frame = CGRect(x: 6, y: ((bounds.height - 14) / 2).rounded(), width: 14, height: 14)
        icon.layout()

        let labelSize = label.layoutSize(CGSize(width: 180, height: bounds.height))
        label.frame = CGRect(x: 26, y: 0, width: labelSize.width, height: bounds.height)
        label.layout()

        chevron.color = palette.textSecondary
        chevron.frame = CGRect(x: 26 + labelSize.width + 4, y: ((bounds.height - 12) / 2).rounded(), width: 12, height: 12)
        chevron.layout()
    }
}

/// Tool window stripe icon button (30×30 hit/pill area inside the 40 px side stripe, 20 px icon).
final class ToolStripeButton: Widget {
    var isActive: Bool = false { didSet { if isActive != oldValue { setNeedsLayout() } } }
    var onPress: () -> Void

    private let background = RectangleWidget()
    private let icon: IconWidget
    private var hovered = false { didSet { setNeedsLayout() } }
    private var pressed = false { didSet { setNeedsLayout() } }

    init(_ symbol: IconSymbol, accessibility: String, isActive: Bool = false, onPress: @escaping () -> Void) {
        self.isActive = isActive
        self.onPress = onPress
        self.icon = IconWidget(symbol, size: 20)
        super.init()
        accessibilityLabel = accessibility
        background.isHitTestVisible = false
        icon.isHitTestVisible = false
        addChild(background)
        addChild(icon)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { CGSize(width: 30, height: 30) }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        background.frame = bounds
        background.cornerRadius = 6
        if pressed {
            background.color = palette.pressed
        } else if isActive || hovered {
            background.color = palette.hover
        } else {
            background.color = .zero
        }
        icon.color = (isActive || hovered || pressed) ? palette.textHeading : palette.textSecondary
        icon.frame = CGRect(x: ((bounds.width - 20) / 2).rounded(), y: ((bounds.height - 20) / 2).rounded(),
                            width: 20, height: 20)
        icon.layout()
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { pressed = true; return true }
    override func touchCancelled() { pressed = false }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        pressed = false
        if bounds.contains(localPoint) { onPress() }
        return true
    }
}

/// Floating "Search Everywhere" command popup triggered by the toolbar search button or Ctrl+O.
final class SearchEverywhereOverlay: Widget {
    let field: TextField
    var onSubmit: (String) -> Void
    var onDismiss: () -> Void

    private let scrim = RectangleWidget()
    private let borderRect = RectangleWidget()
    private let cardBg = RectangleWidget()
    private let searchIcon = IconWidget(.search, size: 16)
    private let hintLabel: Label

    init(renderer: TextRenderer, onSubmit: @escaping (String) -> Void, onDismiss: @escaping () -> Void) {
        self.field = TextField(textRenderer: renderer, placeholder: "Open file or folder path…")
        self.hintLabel = Label(renderer, "Enter to open  ·  Esc to close", size: 11, role: .muted)
        self.onSubmit = onSubmit
        self.onDismiss = onDismiss
        super.init()
        field.fontSize = 13
        field.onSubmit = { [weak self] text in
            self?.onSubmit(text)
        }
        scrim.isHitTestVisible = false
        borderRect.isHitTestVisible = false
        cardBg.isHitTestVisible = false
        searchIcon.isHitTestVisible = false
        hintLabel.isHitTestVisible = false
        addChild(scrim)
        addChild(borderRect)
        addChild(cardBg)
        addChild(searchIcon)
        addChild(field)
        addChild(hintLabel)
    }

    private var cardFrame: CGRect {
        let w = min(540, max(280, bounds.width - 48))
        return CGRect(x: ((bounds.width - w) / 2).rounded(), y: 56, width: w, height: 74)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        scrim.frame = bounds
        scrim.color = palette.scrim

        let card = cardFrame
        borderRect.frame = card
        borderRect.cornerRadius = 10
        borderRect.color = palette.border

        cardBg.frame = CGRect(x: card.minX + 1, y: card.minY + 1, width: card.width - 2, height: card.height - 2)
        cardBg.cornerRadius = 9
        cardBg.color = palette.overlay

        searchIcon.color = palette.textSecondary
        searchIcon.frame = CGRect(x: card.minX + 14, y: card.minY + 15, width: 16, height: 16)
        searchIcon.layout()

        field.frame = CGRect(x: card.minX + 38, y: card.minY + 8, width: card.width - 50, height: 32)
        field.layout()

        let hintSize = hintLabel.layoutSize(CGSize(width: card.width - 28, height: 20))
        hintLabel.frame = CGRect(x: card.minX + 14, y: card.maxY - 24, width: hintSize.width, height: 18)
        hintLabel.layout()
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool {
        if !cardFrame.contains(localPoint) {
            onDismiss()
        }
        return true
    }
}

/// Text colored by role from the current theme.
final class Label: TextWidget {
    enum Role { case primary, secondary, muted, accent }

    var role: Role { didSet { setNeedsLayout() } }

    init(_ renderer: TextRenderer, _ text: String = "", size: Float = 13, role: Role = .primary) {
        self.role = role
        super.init(textRenderer: renderer)
        string = text
        fontSize = size
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        switch role {
        case .primary: color = palette.text
        case .secondary: color = palette.textSecondary
        case .muted: color = palette.textMuted
        case .accent: color = palette.link
        }
        super.layoutSubviews()
    }
}

/// A square, borderless icon button with hover and pressed states.
final class IconButton: Widget {
    var symbol: IconSymbol { didSet { icon.symbol = symbol } }
    var onPress: () -> Void

    private let background = RectangleWidget()
    private let icon: IconWidget
    private let side: CGFloat
    private var hovered = false { didSet { setNeedsLayout() } }
    private var pressed = false { didSet { setNeedsLayout() } }

    init(_ symbol: IconSymbol, side: CGFloat = 28, iconSize: CGFloat = 16, accessibility: String,
         onPress: @escaping () -> Void) {
        self.symbol = symbol
        self.onPress = onPress
        self.side = side
        icon = IconWidget(symbol, size: iconSize)
        super.init()
        accessibilityLabel = accessibility
        addChild(background)
        addChild(icon)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { CGSize(width: side, height: side) }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        background.frame = bounds
        background.cornerRadius = Float(theme.cornerRadiusSmall)
        background.color = pressed ? theme.controlFillPressed : (hovered ? theme.controlFillHover : .zero)
        icon.color = hovered || pressed ? theme.textPrimary : theme.textSecondary
        let size = icon.sizeThatFits(bounds.size)
        icon.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded(),
                            width: size.width, height: size.height)
        icon.layout()
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { pressed = true; return true }
    override func touchCancelled() { pressed = false }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        pressed = false
        if bounds.contains(localPoint) { onPress() }
        return true
    }
}

/// A native-style 46×40 Windows 11 caption button (minimize, maximize/restore, close).
final class WindowCaptionButton: Widget {
    enum Kind { case minimize, maximize, close }

    let kind: Kind
    var isMaximized = false { didSet { if isMaximized != oldValue { setNeedsLayout() } } }
    var onPress: () -> Void

    private let background = RectangleWidget()
    private let bars: [RectangleWidget]
    private let closeIcon: IconWidget?
    private var hovered = false { didSet { setNeedsLayout() } }
    private var pressed = false { didSet { setNeedsLayout() } }

    private static let closeHoverFill = SIMD4<Float>(0xC4 / 255.0, 0x2B / 255.0, 0x1C / 255.0, 1.0)
    private static let closePressedFill = SIMD4<Float>(0xB2 / 255.0, 0x24 / 255.0, 0x16 / 255.0, 1.0)
    private static let white = SIMD4<Float>(1, 1, 1, 1)

    init(_ kind: Kind, accessibility: String, onPress: @escaping () -> Void) {
        self.kind = kind
        self.onPress = onPress
        switch kind {
        case .minimize:
            self.bars = [RectangleWidget()]
            self.closeIcon = nil
        case .maximize:
            // Up to 6 crisp 1px edges for single square (maximize) or overlapping squares (restore).
            self.bars = (0..<6).map { _ in RectangleWidget() }
            self.closeIcon = nil
        case .close:
            self.bars = []
            self.closeIcon = IconWidget(.close, size: 10)
        }
        super.init()
        accessibilityLabel = accessibility
        addChild(background)
        for bar in bars {
            bar.isHitTestVisible = false
            addChild(bar)
        }
        if let closeIcon {
            closeIcon.isHitTestVisible = false
            addChild(closeIcon)
        }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { CGSize(width: 46, height: 40) }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        background.frame = bounds
        background.cornerRadius = 0
        if kind == .close {
            background.color = pressed ? Self.closePressedFill : (hovered ? Self.closeHoverFill : .zero)
        } else {
            background.color = pressed ? theme.controlFillPressed : (hovered ? theme.controlFillHover : .zero)
        }

        let fg: SIMD4<Float>
        if kind == .close && (hovered || pressed) {
            fg = Self.white
        } else {
            fg = hovered || pressed ? theme.textPrimary : theme.textSecondary
        }

        let cx = (bounds.width / 2).rounded()
        let cy = (bounds.height / 2).rounded()

        switch kind {
        case .minimize:
            bars[0].color = fg
            bars[0].frame = CGRect(x: cx - 5, y: cy, width: 10, height: 1)
        case .maximize:
            for bar in bars { bar.color = fg }
            if !isMaximized {
                let x = cx - 5, y = cy - 5, s: CGFloat = 10
                bars[0].frame = CGRect(x: x, y: y, width: s, height: 1)
                bars[1].frame = CGRect(x: x, y: y + s - 1, width: s, height: 1)
                bars[2].frame = CGRect(x: x, y: y, width: 1, height: s)
                bars[3].frame = CGRect(x: x + s - 1, y: y, width: 1, height: s)
                bars[4].frame = .zero
                bars[5].frame = .zero
            } else {
                // Front 8x8 square + back top/right L-edges (2px offset)
                let x = cx - 5, y = cy - 3, s: CGFloat = 8
                bars[0].frame = CGRect(x: x, y: y, width: s, height: 1)
                bars[1].frame = CGRect(x: x, y: y + s - 1, width: s, height: 1)
                bars[2].frame = CGRect(x: x, y: y, width: 1, height: s)
                bars[3].frame = CGRect(x: x + s - 1, y: y, width: 1, height: s)
                bars[4].frame = CGRect(x: x + 2, y: y - 2, width: s, height: 1)
                bars[5].frame = CGRect(x: x + s + 1, y: y - 2, width: 1, height: s)
            }
        case .close:
            if let closeIcon {
                closeIcon.color = fg
                closeIcon.frame = CGRect(x: cx - 5, y: cy - 5, width: 10, height: 10)
                closeIcon.layout()
            }
        }
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { pressed = true; return true }
    override func touchCancelled() { pressed = false }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        pressed = false
        if bounds.contains(localPoint) { onPress() }
        return true
    }
}

/// Horizontal group of Minimize, Maximize/Restore, and Close buttons (138×40).
final class WindowCaptionButtons: Widget {
    let minimizeButton: WindowCaptionButton
    let maximizeButton: WindowCaptionButton
    let closeButton: WindowCaptionButton

    var isMaximized: Bool {
        get { maximizeButton.isMaximized }
        set { maximizeButton.isMaximized = newValue }
    }

    init(onMinimize: @escaping () -> Void, onToggleMaximize: @escaping () -> Void, onClose: @escaping () -> Void) {
        minimizeButton = WindowCaptionButton(.minimize, accessibility: "Minimize", onPress: onMinimize)
        maximizeButton = WindowCaptionButton(.maximize, accessibility: "Maximize", onPress: onToggleMaximize)
        closeButton = WindowCaptionButton(.close, accessibility: "Close", onPress: onClose)
        super.init()
        addChild(minimizeButton)
        addChild(maximizeButton)
        addChild(closeButton)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { CGSize(width: 46 * 3, height: 40) }

    override func layoutSubviews() {
        let w: CGFloat = 46
        let h = bounds.height
        minimizeButton.frame = CGRect(x: 0, y: 0, width: w, height: h)
        maximizeButton.frame = CGRect(x: w, y: 0, width: w, height: h)
        closeButton.frame = CGRect(x: w * 2, y: 0, width: w, height: h)
        minimizeButton.layout()
        maximizeButton.layout()
        closeButton.layout()
    }
}

/// A full-width clickable row: icon, title, and a trailing detail (path or shortcut).
final class ActionRow: Widget {
    private let background = RectangleWidget()
    private let icon: IconWidget
    private let title: Label
    private let detail: Label
    private let onPress: () -> Void
    private var hovered = false { didSet { setNeedsLayout() } }

    init(_ renderer: TextRenderer, icon symbol: IconSymbol, title: String, detail: String,
         onPress: @escaping () -> Void) {
        icon = IconWidget(symbol, size: 16)
        self.title = Label(renderer, title, size: 13, role: .accent)
        self.detail = Label(renderer, detail, size: 12, role: .muted)
        self.onPress = onPress
        super.init()
        accessibilityLabel = title
        addChild(background)
        addChild(icon)
        addChild(self.title)
        addChild(self.detail)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: proposed.width.isFinite ? proposed.width : 420, height: 32)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        background.frame = bounds
        background.cornerRadius = Float(theme.cornerRadiusSmall)
        background.color = hovered ? theme.controlFillHover : .zero
        icon.color = theme.accent
        icon.frame = CGRect(x: 8, y: (bounds.height - 16) / 2, width: 16, height: 16)
        icon.layout()
        let titleSize = title.layoutSize(bounds.size)
        title.frame = CGRect(x: 34, y: 0, width: titleSize.width, height: bounds.height)
        title.layout()
        let detailX = 34 + titleSize.width + 12
        let detailSize = detail.layoutSize(bounds.size)
        let detailWidth = min(detailSize.width, max(0, bounds.width - detailX - 8))
        detail.frame = CGRect(x: bounds.width - 8 - detailWidth, y: 0, width: detailWidth, height: bounds.height)
        detail.layout()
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

/// Shown in the editor area when no file is open: start actions and recent workspaces.
final class WelcomeView: Widget {
    private let renderer: TextRenderer
    private let content: VStackWidget = {
        let stack = VStackWidget()
        stack.spacing = 6
        return stack
    }()
    private let onOpen: () -> Void
    private let onRecent: (String) -> Void

    init(renderer: TextRenderer, onOpen: @escaping () -> Void, onRecent: @escaping (String) -> Void) {
        self.renderer = renderer
        self.onOpen = onOpen
        self.onRecent = onRecent
        super.init()
        addChild(Surface(.editor))
        addChild(content)
        setRecent([])
    }

    func setRecent(_ paths: [String]) {
        content.removeAllChildren()
        content.addChild(Label(renderer, "ChillIt IDE", size: 26, role: .primary))
        content.addChild(Label(renderer, "Calm, fast editing for every project.", size: 13, role: .secondary))
        content.addChild(SpacerWidget().frame(height: 22))
        content.addChild(Label(renderer, "START", size: 11, role: .muted))
        content.addChild(ActionRow(renderer, icon: .folder, title: "Open File or Folder…",
                                   detail: "Ctrl+O", onPress: onOpen))
        if !paths.isEmpty {
            content.addChild(SpacerWidget().frame(height: 16))
            content.addChild(Label(renderer, "RECENT", size: 11, role: .muted))
            for path in paths {
                let name = (path as NSString).lastPathComponent
                content.addChild(ActionRow(renderer, icon: .folder, title: name, detail: path) { [weak self] in
                    self?.onRecent(path)
                })
            }
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        children.first?.frame = bounds
        children.first?.layout()
        let width = min(520, max(0, bounds.width - 48))
        let size = content.sizeThatFits(CGSize(width: width, height: .infinity))
        let y = max(24, (bounds.height - size.height) * 0.4)
        content.frame = CGRect(x: ((bounds.width - width) / 2).rounded(), y: y.rounded(), width: width, height: size.height)
        content.layout()
    }
}
