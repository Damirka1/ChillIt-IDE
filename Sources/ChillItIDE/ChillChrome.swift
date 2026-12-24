import ChillItCore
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
    let chevron = MenuChevron()
    private var hovered = false { didSet { if hovered != oldValue { requestAnimationTick() } } }
    private var pressed = false { didSet { setNeedsLayout() } }
    private var hoverAmount: Float = 0

    init(_ renderer: TextRenderer, projectName: String, onPress: @escaping () -> Void) {
        self.projectName = projectName
        self.onPress = onPress
        let boldRenderer = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        self.badgeLetter = TextWidget(textRenderer: boldRenderer)
        self.badgeLetter.fontSize = 12
        self.badgeLetter.color = SIMD4(1, 1, 1, 1)
        self.nameLabel = Label(renderer, projectName, size: 13, role: .primary)
        super.init()
        cursor = .pointingHand
        accessibilityLabel = L("Project \(projectName)")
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
        accessibilityLabel = L("Project \(projectName)")
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let nameW = ceil(nameLabel.width(of: projectName))
        return CGSize(width: 6 + 20 + 8 + nameW + 2 + 16 + 4, height: 28)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func updateAnimation(dt: Float) {
        super.updateAnimation(dt: dt)
        let target: Float = hovered ? 1 : 0
        if abs(hoverAmount - target) > 0.005 {
            let step = dt / 0.12
            hoverAmount = target > hoverAmount ? min(1, hoverAmount + step) : max(0, hoverAmount - step)
            setNeedsLayout()
            Widget.animationTickRequested = true
        } else if hoverAmount != target {
            hoverAmount = target
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        hoverBg.frame = bounds
        hoverBg.cornerRadius = 6
        if pressed {
            hoverBg.color = palette.pressed
        } else if hoverAmount > 0.001 {
            var c = palette.hover
            c.w *= hoverAmount
            hoverBg.color = c
        } else {
            hoverBg.color = .zero
        }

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

        nameLabel.setString(projectName, truncatingTo: max(1, bounds.width - 56))
        let nameSize = nameLabel.layoutSize(CGSize(width: max(0, bounds.width - 56), height: bounds.height))
        nameLabel.frame = CGRect(x: 34, y: 0, width: nameSize.width, height: bounds.height)
        nameLabel.layout()

        chevron.color = palette.textSecondary
        chevron.frame = CGRect(x: 34 + nameSize.width + 2, y: ((bounds.height - 16) / 2).rounded(), width: 16, height: 16)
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
    override var hoverHintText: String? { branch.isEmpty ? nil : L("Git branch: ") + branch }
    var branch: String = "" {
        didSet {
            guard branch != oldValue else { return }
            label.string = branch
            opacity = branch.isEmpty ? 0 : 1
            setNeedsLayout()
            parent?.setNeedsLayout()
        }
    }
    var ahead: Int = 0 {
        didSet {
            guard ahead != oldValue else { return }
            updateTrackingText()
        }
    }
    var behind: Int = 0 {
        didSet {
            guard behind != oldValue else { return }
            updateTrackingText()
        }
    }

    var onPress: () -> Void = {}
    private let background = RectangleWidget()
    private let icon = AssetIcon(.glyph("branch"), size: 16, fallbackSymbol: .gitBranch)
    private let label: Label
    private let trackingLabel: Label
    let chevron = MenuChevron()
    private var hovered = false { didSet { setNeedsLayout() } }

    init(_ renderer: TextRenderer) {
        self.label = Label(renderer, "", size: 13, role: .primary)
        self.trackingLabel = Label(renderer, "", size: 11, role: .secondary)
        super.init()
        opacity = 0
        cursor = .pointingHand
        accessibilityLabel = L("Git branch")
        background.isHitTestVisible = false
        addChild(background)
        icon.isHitTestVisible = false
        label.isHitTestVisible = false
        trackingLabel.isHitTestVisible = false
        chevron.isHitTestVisible = false
        addChild(icon)
        addChild(label)
        addChild(trackingLabel)
        addChild(chevron)
    }

    private func updateTrackingText() {
        var parts: [String] = []
        if ahead > 0 { parts.append("↑\(ahead)") }
        if behind > 0 { parts.append("↓\(behind)") }
        trackingLabel.string = parts.joined(separator: " ")
        setNeedsLayout()
        parent?.setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        guard !branch.isEmpty else { return .zero }
        let labelW = ceil(label.width(of: branch)) + 2
        let trackW: CGFloat = trackingLabel.string.isEmpty ? 0 : (6 + ceil(trackingLabel.layoutSize(CGSize(width: 80, height: 28)).width))
        return CGSize(width: 6 + 16 + 5 + labelW + trackW + 2 + 16 + 4, height: 28)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        background.frame = bounds
        background.cornerRadius = 6
        background.color = hovered ? palette.hover : .zero
        let iconTint = (palette.text + palette.textSecondary) * 0.5
        icon.color = iconTint
        icon.frame = CGRect(x: 6, y: ((bounds.height - 16) / 2).rounded(), width: 16, height: 16)
        icon.layout()

        let tracking = trackingLabel.string.isEmpty ? 0 : 8 + ceil(trackingLabel.width(of: trackingLabel.string))
        label.setString(branch, truncatingTo: max(1, bounds.width - 49 - tracking))
        let labelW = ceil(label.width(of: label.string)) + 2
        label.frame = CGRect(x: 27, y: 0, width: labelW, height: bounds.height)
        label.layout()

        var nextX = 27 + labelW
        if !trackingLabel.string.isEmpty {
            let trackW = ceil(trackingLabel.layoutSize(CGSize(width: 80, height: bounds.height)).width) + 2
            trackingLabel.frame = CGRect(x: nextX + 4, y: 0, width: trackW, height: bounds.height)
            trackingLabel.layout()
            nextX += 4 + trackW
        } else {
            trackingLabel.frame = .zero
        }

        chevron.color = iconTint
        chevron.frame = CGRect(x: nextX + 2, y: ((bounds.height - 16) / 2).rounded(), width: 16, height: 16)
        chevron.layout()
    }

    override var wantsHover: Bool { !branch.isEmpty }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if bounds.contains(localPoint) { onPress() }
        return true
    }
}

/// Tool window stripe icon button (30×30 hit/pill area inside the 40 px side stripe, 20 px icon).
final class ToolStripeButton: Widget {
    override var hoverHintText: String? { HoverHint.of(hoverHint ?? accessibilityLabel) }
    var isActive: Bool = false { didSet { if isActive != oldValue { setNeedsLayout() } } }
    var isHidden: Bool = false {
        didSet {
            guard isHidden != oldValue else { return }
            isHitTestVisible = !isHidden
            opacity = isHidden ? 0 : 1
            if isHidden { hovered = false; pressed = false }
            parent?.setNeedsLayout()
        }
    }
    var onPress: () -> Void

    private let background = RectangleWidget()
    private let icon: AssetIcon
    private var hovered = false { didSet { if hovered != oldValue { requestAnimationTick() } } }
    private var pressed = false { didSet { setNeedsLayout() } }
    private var hoverAmount: Float = 0

    init(_ symbol: IconSymbol, glyph: String? = nil, accessibility: String, isActive: Bool = false, onPress: @escaping () -> Void) {
        self.isActive = isActive
        self.onPress = onPress
        self.icon = AssetIcon(.glyph(glyph ?? ChillIcons.glyphName(for: symbol)), size: 20, fallbackSymbol: symbol)
        super.init()
        cursor = .pointingHand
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

    override func updateAnimation(dt: Float) {
        super.updateAnimation(dt: dt)
        let target: Float = hovered ? 1 : 0
        if abs(hoverAmount - target) > 0.005 {
            let step = dt / 0.12
            hoverAmount = target > hoverAmount ? min(1, hoverAmount + step) : max(0, hoverAmount - step)
            setNeedsLayout()
            Widget.animationTickRequested = true
        } else if hoverAmount != target {
            hoverAmount = target
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        background.frame = bounds
        background.cornerRadius = 6
        if pressed {
            background.color = palette.pressed
        } else if isActive {
            background.color = palette.hover
        } else if hoverAmount > 0.001 {
            var c = palette.hover
            c.w *= hoverAmount
            background.color = c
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

/// 28×28 hamburger menu button using the `menu` glyph from `Assets/Icons/png/`.
final class HamburgerMenuButton: Widget {
    override var hoverHintText: String? { HoverHint.of(hoverHint ?? accessibilityLabel) }
    var onPress: () -> Void
    private let bg = RectangleWidget()
    private let icon = AssetIcon(.glyph("menu"), size: 16)
    private var hovered = false { didSet { if hovered != oldValue { requestAnimationTick() } } }
    private var pressed = false { didSet { setNeedsLayout() } }
    private var hoverAmount: Float = 0

    init(onPress: @escaping () -> Void) {
        self.onPress = onPress
        super.init()
        cursor = .pointingHand
        accessibilityLabel = L("Main Menu")
        bg.isHitTestVisible = false
        addChild(bg)
        addChild(icon)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { CGSize(width: 28, height: 28) }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func updateAnimation(dt: Float) {
        super.updateAnimation(dt: dt)
        let target: Float = hovered ? 1 : 0
        if abs(hoverAmount - target) > 0.005 {
            let step = dt / 0.12
            hoverAmount = target > hoverAmount ? min(1, hoverAmount + step) : max(0, hoverAmount - step)
            setNeedsLayout()
            Widget.animationTickRequested = true
        } else if hoverAmount != target {
            hoverAmount = target
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        bg.frame = bounds
        bg.cornerRadius = 6
        if pressed {
            bg.color = palette.pressed
        } else if hoverAmount > 0.001 {
            var c = palette.hover
            c.w *= hoverAmount
            bg.color = c
        } else {
            bg.color = .zero
        }
        icon.color = (hovered || pressed) ? palette.textHeading : palette.textSecondary
        icon.frame = CGRect(x: ((bounds.width - 16) / 2).rounded(), y: ((bounds.height - 16) / 2).rounded(),
                            width: 16, height: 16)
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

/// JetBrains-style floating dropdown menu anchored below a toolbar button.
final class DropdownMenuOverlay: Widget {
    enum Item {
        case action(icon: IconSymbol? = nil, dot: SIMD4<Float>? = nil, avatar: String? = nil, badgeProject: String? = nil, title: String,
                    shortcut: String = "", enabled: Bool = true, handler: () -> Void)
        case separator
    }

    private let anchor: CGPoint
    private let menuWidth: CGFloat
    private let onDismiss: () -> Void
    private let shadow = ShadowWidget()
    private let borderRect = RectangleWidget()
    private let cardBg = RectangleWidget()
    private let rows: [Widget]
    /// Long menus (many branches or run configurations) scroll inside a capped card.
    private let scroll = ScrollViewWidget()
    private let stack = DropdownRowStack()
    private static let maxHeight: CGFloat = 520
    private var appearProgress: Float = 0
    /// The top of the control that opened the menu: a menu that does not fit below opens above it instead.
    var anchorTop: CGFloat?

    init(renderer: TextRenderer, anchor: CGPoint, width: CGFloat = 240,
         items: [Item], onDismiss: @escaping () -> Void) {
        self.anchor = anchor
        self.menuWidth = width
        self.onDismiss = onDismiss
        var built: [Widget] = []
        for item in items {
            switch item {
            case .separator:
                built.append(DropdownSeparatorRow())
            case .action(let icon, let dot, let avatar, let badgeProject, let title, let shortcut, let enabled, let handler):
                built.append(DropdownActionRow(
                    renderer: renderer,
                    icon: icon,
                    dot: dot, avatar: avatar, badgeProject: badgeProject,
                    title: title,
                    shortcut: shortcut,
                    enabled: enabled
                ) {
                    onDismiss()
                    handler()
                })
            }
        }
        self.rows = built
        super.init()
        opacity = 0
        requestAnimationTick()
        borderRect.isHitTestVisible = false
        cardBg.isHitTestVisible = false
        addChild(shadow)
        addChild(borderRect)
        addChild(cardBg)
        stack.rows = rows
        for r in rows { stack.addChild(r) }
        scroll.setContent(stack)
        addChild(scroll)
    }

    /// Width that shows every title whole, clamped to `minimum...maximum`.
    static func fittingWidth(renderer: TextRenderer, items: [Item], minimum: CGFloat, maximum: CGFloat) -> CGFloat {
        let probe = Label(renderer, "", size: 13, role: .primary)
        let shortcutProbe = Label(renderer, "", size: 11, role: .muted)
        var widest: CGFloat = 0
        for item in items {
            guard case .action(let icon, let dot, let avatar, let badge, let title, let shortcut, _, _) = item else { continue }
            let lead: CGFloat = 10 + (badge != nil || dot != nil || avatar != nil ? 24 : (icon != nil ? 22 : 0))
            let trail: CGFloat = shortcut.isEmpty ? 10 : shortcutProbe.width(of: shortcut) + 22
            widest = max(widest, lead + probe.width(of: title) + 4 + trail + 10)
        }
        return min(maximum, max(minimum, ceil(widest)))
    }

    private var menuFrame: CGRect {
        let rowsH: CGFloat = rows.reduce(12) { $0 + $1.sizeThatFits(CGSize(width: menuWidth, height: 40)).height }
        let totalH = min(rowsH, Self.maxHeight, max(80, bounds.height - 16))
        let x = min(max(8, anchor.x), max(8, bounds.width - menuWidth - 8))
        var y = min(max(8, anchor.y), max(8, bounds.height - totalH - 8))
        if let top = anchorTop, anchor.y + totalH > bounds.height - 8, top - totalH - 4 >= 8 { y = top - totalH - 4 }
        return CGRect(x: x.rounded(), y: y.rounded(), width: menuWidth, height: totalH)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func updateAnimation(dt: Float) {
        super.updateAnimation(dt: dt)
        if appearProgress < 1 {
            appearProgress = min(1, appearProgress + dt / 0.11)
            opacity = appearProgress
            Widget.animationTickRequested = true
        }
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let isDark = palette.island == ChillPalette.dark.island
        let card = menuFrame

        shadow.frame = card
        shadow.cornerRadius = 8
        shadow.blurRadius = 18
        shadow.offsetY = 6
        shadow.color = SIMD4(0, 0, 0, isDark ? 0.42 : 0.16)

        borderRect.frame = card
        borderRect.cornerRadius = 8
        borderRect.color = palette.border

        cardBg.frame = CGRect(x: card.minX + 1, y: card.minY + 1,
                              width: max(0, card.width - 2), height: max(0, card.height - 2))
        cardBg.cornerRadius = 7
        cardBg.color = palette.overlay

        scroll.frame = CGRect(x: card.minX + 5, y: card.minY + 6, width: max(0, card.width - 10), height: max(0, card.height - 12))
        scroll.layout()
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool {
        if !menuFrame.contains(localPoint) {
            onDismiss()
        }
        return true
    }
}

/// Menu rows stacked top to bottom at their own heights.
private final class DropdownRowStack: Widget {
    var rows: [Widget] = []

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let width = proposed.width.isFinite ? proposed.width : 240
        let height = rows.reduce(0) { $0 + $1.sizeThatFits(CGSize(width: width, height: 40)).height }
        return CGSize(width: width, height: height)
    }

    override func layoutSubviews() {
        var y: CGFloat = 0
        for row in rows {
            let h = row.sizeThatFits(CGSize(width: bounds.width, height: 40)).height
            row.frame = CGRect(x: 0, y: y, width: bounds.width, height: h)
            row.layout()
            y += h
        }
    }
}

private final class DropdownSeparatorRow: Widget {
    private let line = Surface(.divider)
    override init() {
        super.init()
        isHitTestVisible = false
        addChild(line)
    }
    override func sizeThatFits(_ proposed: CGSize) -> CGSize { CGSize(width: proposed.width, height: 9) }
    override func layoutSubviews() {
        line.frame = CGRect(x: 6, y: 4, width: max(0, bounds.width - 12), height: 1)
        line.layout()
    }
}

private final class DropdownActionRow: Widget {
    private let bg = RectangleWidget()
    private let icon: AssetIcon?
    private let badgeBg: RectangleWidget?
    private let badgeLetter: TextWidget?
    private let marker = RectangleWidget()
    private let avatarName: String?
    private let badgeProject: String?
    private let titleLabel: Label
    private let title: String
    private let shortcutLabel: Label?
    private let enabled: Bool
    private let onPress: () -> Void
    private var hovered = false { didSet { if hovered != oldValue { setNeedsLayout() } } }

    init(renderer: TextRenderer, icon: IconSymbol?, dot: SIMD4<Float>?, avatar: String?, badgeProject: String?, title: String,
         shortcut: String, enabled: Bool, onPress: @escaping () -> Void) {
        self.icon = icon.map { AssetIcon(.glyph(ChillIcons.glyphName(for: $0)), size: 16, fallbackSymbol: $0) }
        self.avatarName = avatar
        self.badgeProject = avatar ?? badgeProject
        if let badgeProject = avatar ?? badgeProject {
            self.badgeBg = RectangleWidget()
            let boldRenderer = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
            let l = TextWidget(textRenderer: boldRenderer)
            l.string = avatar.map(opInitials(for:)) ?? badgeProject.first.map { String($0).uppercased() } ?? "P"
            l.fontSize = 10
            l.color = SIMD4(1, 1, 1, 1)
            self.badgeLetter = l
        } else {
            self.badgeBg = nil
            self.badgeLetter = nil
        }
        self.titleLabel = Label(renderer, title, size: 13, role: .primary)
        self.title = title
        self.shortcutLabel = shortcut.isEmpty ? nil : Label(renderer, shortcut, size: 11, role: .muted)
        self.enabled = enabled
        self.onPress = onPress
        super.init()
        clipsToBounds = true
        cursor = enabled ? .pointingHand : .arrow
        opacity = enabled ? 1.0 : 0.4
        accessibilityLabel = title
        bg.isHitTestVisible = false
        addChild(bg)
        if let dot { marker.color = dot; marker.cornerRadius = 4; marker.isHitTestVisible = false; addChild(marker) }
        if let icon = self.icon { icon.isHitTestVisible = false; addChild(icon) }
        if let badgeBg { badgeBg.isHitTestVisible = false; addChild(badgeBg) }
        if let badgeLetter { badgeLetter.isHitTestVisible = false; addChild(badgeLetter) }
        titleLabel.isHitTestVisible = false
        addChild(titleLabel)
        if let shortcutLabel { shortcutLabel.isHitTestVisible = false; addChild(shortcutLabel) }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: proposed.width, height: 28)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        bg.frame = bounds
        bg.cornerRadius = 5
        bg.color = (enabled && hovered) ? palette.hover : .zero

        var x: CGFloat = 10
        if marker.parent != nil { marker.frame = CGRect(x: x + 4, y: bounds.midY - 4, width: 8, height: 8); x += 24 }
        if let badgeBg, let badgeLetter, let badgeProject {
            let by = ((bounds.height - 16) / 2).rounded()
            badgeBg.frame = CGRect(x: x, y: by, width: 16, height: 16)
            badgeBg.cornerRadius = avatarName == nil ? 4 : 8
            badgeBg.color = avatarName.map(opAvatarColor(for:)) ?? ChillPalette.projectAccent(for: badgeProject)
            let ls = badgeLetter.layoutSize(CGSize(width: 16, height: 16))
            badgeLetter.frame = CGRect(x: x + ((16 - ls.width) / 2).rounded(), y: by, width: ls.width, height: 16)
            badgeLetter.layout()
            x += 24
        } else if let icon {
            icon.color = palette.textSecondary
            icon.frame = CGRect(x: x, y: ((bounds.height - 14) / 2).rounded(), width: 14, height: 14)
            icon.layout()
            x += 22
        }

        var rightX = bounds.width - 10
        if let shortcutLabel {
            let sw = ceil(shortcutLabel.layoutSize(CGSize(width: 100, height: bounds.height)).width) + 2
            rightX -= sw
            shortcutLabel.frame = CGRect(x: rightX, y: 0, width: sw, height: bounds.height)
            shortcutLabel.layout()
            rightX -= 10
        }
        titleLabel.setString(title, truncatingTo: max(0, rightX - x))
        titleLabel.frame = CGRect(x: x, y: 0, width: max(0, rightX - x), height: bounds.height)
        titleLabel.layout()
    }

    override var wantsHover: Bool { enabled }
    override func hoverBegan() { if enabled { hovered = true } }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { enabled }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if enabled && bounds.contains(localPoint) { onPress() }
        return enabled
    }
}

/// Hoverable pill segment in the status bar (2.8).
final class StatusSegment: Widget {
    var text: String {
        didSet {
            guard text != oldValue else { return }
            label.string = text
            setNeedsLayout()
        }
    }
    var onPress: (() -> Void)?

    private let bg = RectangleWidget()
    private let label: Label
    private var hovered = false { didSet { setNeedsLayout() } }

    init(_ renderer: TextRenderer, _ text: String = "", onPress: (() -> Void)? = nil) {
        self.text = text
        self.onPress = onPress
        self.label = Label(renderer, text, size: 12, role: .secondary)
        super.init()
        bg.isHitTestVisible = false
        label.isHitTestVisible = false
        addChild(bg)
        addChild(label)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        guard !text.isEmpty else { return .zero }
        let s = label.layoutSize(CGSize(width: 240, height: 22))
        return CGSize(width: s.width + 12, height: 22)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        bg.frame = bounds
        bg.cornerRadius = 4
        bg.color = hovered ? palette.hover : .zero
        label.frame = CGRect(x: 6, y: 0, width: max(0, bounds.width - 12), height: bounds.height)
        label.layout()
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { onPress != nil }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if bounds.contains(localPoint) { onPress?() }
        return onPress != nil
    }
}

/// JetBrains New UI status bar (26 px, rests on the window frame without a top divider):
/// breadcrumbs on the left (`Project › Folder › {} file`), hoverable segments on the right.
final class ChillStatusBar: Widget {
    private let renderer: TextRenderer
    private let breadcrumbRow = HStackWidget()
    private let positionSeg: StatusSegment
    private let lineEndingSeg: StatusSegment
    private let encodingSeg: StatusSegment
    private let indentSeg: StatusSegment
    private let languageSeg: StatusSegment
    private let rightSegments: [StatusSegment]

    init(renderer: TextRenderer) {
        self.renderer = renderer
        positionSeg = StatusSegment(renderer)
        lineEndingSeg = StatusSegment(renderer)
        encodingSeg = StatusSegment(renderer)
        indentSeg = StatusSegment(renderer)
        languageSeg = StatusSegment(renderer)
        rightSegments = [positionSeg, lineEndingSeg, encodingSeg, indentSeg, languageSeg]
        super.init()
        breadcrumbRow.alignment = .center
        breadcrumbRow.spacing = 6
        addChild(breadcrumbRow)
        for seg in rightSegments { addChild(seg) }
        positionSeg.hoverHint = L("Line and column")
        lineEndingSeg.hoverHint = L("Line endings")
        encodingSeg.hoverHint = L("Encoding")
        indentSeg.hoverHint = L("Indentation")
        languageSeg.hoverHint = L("Language")
    }

    /// What the bar shows when there is no message.
    private var breadcrumbs: (parts: [String], fileBadge: (badge: String?, color: SIMD4<Float>?)?) = ([], nil)

    func setBreadcrumbs(_ parts: [String], fileBadge: (badge: String?, color: SIMD4<Float>?)? = nil) {
        breadcrumbs = (parts, fileBadge)
        show(parts, fileBadge: fileBadge)
    }

    private func show(_ parts: [String], fileBadge: (badge: String?, color: SIMD4<Float>?)?) {
        shown = (parts, fileBadge != nil)
        fitted = nil
        setNeedsLayout()
    }

    private var shown: (parts: [String], hasIcon: Bool) = ([], false)
    /// The parts in the row now, and for which width.
    private var fitted: (parts: [String], width: CGFloat)?
    private lazy var ruler = Label(renderer, "", size: 12)

    /// The folders after the project give way to "…" when there is no room, then the project, then the end of the file's name.
    private func fit(_ width: CGFloat) {
        guard fitted?.width != width else { return }
        let parts = shown.parts
        func length(_ parts: [String]) -> CGFloat {
            parts.reduce(shown.hasIcon ? 20 : 0) { $0 + ceil(ruler.width(of: $1)) } + CGFloat(max(0, parts.count - 1)) * (12 + ceil(ruler.width(of: "›")))
        }
        var fitting = parts
        if length(parts) > width, parts.count > 1 {
            let shorter = (1..<parts.count).map { Array(parts.prefix(1)) + ["…"] + parts.dropFirst($0 + 1) }.dropLast() + [["…", parts[parts.count - 1]]]
            fitting = shorter.first { length($0) <= width } ?? [parts[parts.count - 1]]
        }
        if let last = fitting.last, fitting.count == 1 {
            ruler.setString(last, truncatingTo: max(1, width - (shown.hasIcon ? 20 : 0)))
            fitting = [ruler.string]
        }
        let isSame = fitted?.parts == fitting
        fitted = (fitting, width)
        if !isSame { build(fitting) }
    }

    private func build(_ parts: [String]) {
        breadcrumbRow.removeAllChildren()
        for (idx, part) in parts.enumerated() {
            if idx > 0 {
                breadcrumbRow.addChild(Label(renderer, "›", size: 12, role: .muted))
            }
            let isLast = idx == parts.count - 1
            if isLast && shown.hasIcon {
                breadcrumbRow.addChild(AssetIcon(.file(shown.parts.last ?? part), size: 14, fallbackSymbol: .file))
            }
            breadcrumbRow.addChild(Label(renderer, part, size: 12, role: .secondary))
        }
    }

    /// Shown in place of the breadcrumbs until they change; an empty text brings them back.
    func setMessage(_ text: String) {
        if text.isEmpty { show(breadcrumbs.parts, fileBadge: breadcrumbs.fileBadge) } else { show([text], fileBadge: nil) }
    }

    func setPosition(line: Int, column: Int) {
        positionSeg.text = line > 0 ? "\(line):\(column)" : ""
        setNeedsLayout()
    }

    func setDocumentMeta(lineEnding: String, encoding: String, indent: String, language: String) {
        lineEndingSeg.text = lineEnding
        encodingSeg.text = encoding
        indentSeg.text = indent
        languageSeg.text = language
        setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: proposed.width.isFinite ? proposed.width : 800, height: 26)
    }

    override func layoutSubviews() {
        var right = bounds.width - 10
        for seg in rightSegments.reversed() {
            let size = seg.sizeThatFits(bounds.size)
            if size.width <= 0 {
                seg.frame = .zero
                continue
            }
            right -= size.width
            seg.frame = CGRect(x: right, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
            seg.layout()
            right -= 4
        }
        let leftW = max(0, right - 14)
        fit(leftW)
        breadcrumbRow.frame = CGRect(x: 12, y: 0, width: leftW, height: bounds.height)
        breadcrumbRow.setNeedsLayout()
        breadcrumbRow.layout()
    }
}

/// Pill-style sub-tab button inside the bottom tool window header (2.7).
private final class ToolPillTab: Widget {
    var isSelected: Bool { didSet { if isSelected != oldValue { setNeedsLayout() } } }
    var onPress: () -> Void
    var title: String {
        get { label.string }
        set { label.string = newValue; setNeedsLayout(); parent?.setNeedsLayout() }
    }

    private let bg = RectangleWidget()
    private let label: Label
    private var hovered = false { didSet { setNeedsLayout() } }

    init(_ renderer: TextRenderer, title: String, isSelected: Bool, onPress: @escaping () -> Void) {
        self.isSelected = isSelected
        self.onPress = onPress
        self.label = Label(renderer, title, size: 12, role: .primary)
        super.init()
        clipsToBounds = true
        cursor = .pointingHand
        bg.isHitTestVisible = false
        label.isHitTestVisible = false
        addChild(bg)
        addChild(label)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let s = label.layoutSize(CGSize(width: 180, height: 24))
        return CGSize(width: ceil(s.width) + 22, height: 24)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        bg.frame = bounds
        bg.cornerRadius = 6
        if isSelected {
            bg.color = palette.hover
            label.role = .primary
        } else if hovered {
            bg.color = palette.islandAlt
            label.role = .primary
        } else {
            bg.color = .zero
            label.role = .secondary
        }
        let textW = min(max(0, bounds.width - 12), ceil(label.layoutSize(CGSize(width: 180, height: bounds.height)).width) + 2)
        label.frame = CGRect(x: ((bounds.width - textW) / 2).rounded(), y: 0, width: textW, height: bounds.height)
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

/// Bottom tool window island (2.7): "Problems" with Errors & Activity Log pill tabs,
/// left vertical mini-action column (clear, collapse), and virtualized entry list.
final class BottomToolPanel: Widget {
    enum Tab { case code, problems, log }

    struct Entry {
        enum Severity { case info, warning, error }
        var severity: Severity
        var message: String
        var timestamp: String
        /// Where the problem is; rows with a location open it when clicked.
        var location: (url: URL, line: Int, column: Int)? = nil
    }

    var onCollapse: (() -> Void)?
    var onOpenLocation: ((URL, Int, Int) -> Void)?

    private let renderer: TextRenderer
    private let titleLabel: Label
    private let codeTab: ToolPillTab
    private let problemsTab: ToolPillTab
    private let logTab: ToolPillTab
    private let clearButton: IconButton
    private let collapseButton: IconButton
    private let actionDivider = Surface(.divider)
    private let list: VirtualListWidget
    private let emptyLabel: Label

    private var activeTab: Tab = .code { didSet { refreshList() } }
    private var diagnostics: [Entry] = []
    private var problems: [Entry] = []
    private var logs: [Entry] = []

    init(renderer: TextRenderer, onCollapse: @escaping () -> Void) {
        self.renderer = renderer
        self.onCollapse = onCollapse
        self.titleLabel = Label(renderer, L("Problems"), size: 13, role: .primary)
        self.codeTab = ToolPillTab(renderer, title: L("Code Analysis"), isSelected: true) {}
        self.problemsTab = ToolPillTab(renderer, title: L("File Errors"), isSelected: false) {}
        self.logTab = ToolPillTab(renderer, title: L("Log"), isSelected: false) {}
        self.clearButton = IconButton(.trash, side: 24, iconSize: 14, accessibility: L("Clear entries")) {}
        self.collapseButton = IconButton(.minus, side: 24, iconSize: 14, accessibility: L("Hide bottom panel")) {}
        self.emptyLabel = Label(renderer, L("No problems detected."), size: 12, role: .muted)
        emptyLabel.isHitTestVisible = false
        self.list = VirtualListWidget(itemCount: 0, rowHeight: 24, rowSpacing: 0) { _ in Widget() }
        super.init()
        clipsToBounds = true

        codeTab.onPress = { [weak self] in self?.select(.code) }
        problemsTab.onPress = { [weak self] in self?.select(.problems) }
        logTab.onPress = { [weak self] in self?.select(.log) }
        clearButton.onPress = { [weak self] in self?.clearActive() }
        collapseButton.onPress = { [weak self] in self?.onCollapse?() }

        addChild(titleLabel)
        addChild(codeTab)
        addChild(problemsTab)
        addChild(logTab)
        addChild(clearButton)
        addChild(collapseButton)
        addChild(actionDivider)
        addChild(list)
        addChild(emptyLabel)
        refreshList()
    }

    func recordProblem(_ message: String, severity: Entry.Severity = .error) {
        problems.insert(Entry(severity: severity, message: message, timestamp: Self.nowString()), at: 0)
        if activeTab == .problems { refreshList() }
    }

    /// Replaces the language-server diagnostics shown on the Code Analysis tab.
    func setDiagnostics(_ entries: [Entry]) {
        diagnostics = entries
        codeTab.title = entries.isEmpty ? L("Code Analysis") : L("Code Analysis \(entries.count)")
        if activeTab == .code { refreshList() }
        setNeedsLayout()
    }

    func recordLog(_ message: String) {
        logs.insert(Entry(severity: .info, message: message, timestamp: Self.nowString()), at: 0)
        if logs.count > 200 { logs.removeLast() }
        if activeTab == .log { refreshList() }
    }

    private func select(_ tab: Tab) {
        activeTab = tab
        codeTab.isSelected = tab == .code
        problemsTab.isSelected = tab == .problems
        logTab.isSelected = tab == .log
    }

    private func clearActive() {
        switch activeTab {
        case .code: break // Diagnostics follow the language servers.
        case .problems: problems.removeAll()
        case .log: logs.removeAll()
        }
        refreshList()
    }

    private func refreshList() {
        let items: [Entry]
        switch activeTab {
        case .code:
            items = diagnostics
            emptyLabel.string = L("No problems found by language servers in open files.")
        case .problems:
            items = problems
            emptyLabel.string = L("No problems detected.")
        case .log:
            items = logs
            emptyLabel.string = L("No background activity yet.")
        }
        emptyLabel.opacity = items.isEmpty ? 1 : 0
        list.reloadData(itemCount: items.count) { [weak self] idx in
            guard let self, idx >= 0, idx < items.count else { return Widget() }
            let entry = items[idx]
            return BottomToolEntryRow(renderer: self.renderer, entry: entry) { [weak self] in
                if let location = entry.location { self?.onOpenLocation?(location.url, location.line, location.column) }
            }
        }
        setNeedsLayout()
    }

    private static func nowString() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: Date())
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func layoutSubviews() {
        let headerH: CGFloat = 36
        let titleSize = titleLabel.layoutSize(CGSize(width: 140, height: headerH))
        titleLabel.frame = CGRect(x: 12, y: 0, width: titleSize.width, height: headerH)
        titleLabel.layout()

        var tabX = 12 + titleSize.width + 14
        let cSize = codeTab.sizeThatFits(bounds.size)
        codeTab.frame = CGRect(x: tabX, y: ((headerH - cSize.height) / 2).rounded(), width: cSize.width, height: cSize.height)
        codeTab.layout()
        tabX += cSize.width + 6
        let pSize = problemsTab.sizeThatFits(bounds.size)
        problemsTab.frame = CGRect(x: tabX, y: ((headerH - pSize.height) / 2).rounded(), width: pSize.width, height: pSize.height)
        problemsTab.layout()
        tabX += pSize.width + 6

        let lSize = logTab.sizeThatFits(bounds.size)
        logTab.frame = CGRect(x: tabX, y: ((headerH - lSize.height) / 2).rounded(), width: lSize.width, height: lSize.height)
        logTab.layout()

        collapseButton.frame = CGRect(x: bounds.width - 32, y: ((headerH - 24) / 2).rounded(), width: 24, height: 24)
        collapseButton.layout()

        // Left mini-action column (32 px)
        let actionColW: CGFloat = 32
        clearButton.frame = CGRect(x: 4, y: headerH + 6, width: 24, height: 24)
        clearButton.layout()
        actionDivider.frame = CGRect(x: actionColW, y: headerH, width: 1, height: max(0, bounds.height - headerH))
        actionDivider.layout()

        let contentRect = CGRect(
            x: actionColW + 6,
            y: headerH + 2,
            width: max(0, bounds.width - actionColW - 12),
            height: max(0, bounds.height - headerH - 6)
        )
        list.frame = contentRect
        list.layout()
        emptyLabel.frame = CGRect(x: contentRect.minX + 6, y: contentRect.minY + 6, width: contentRect.width, height: 20)
        emptyLabel.layout()
    }
}

private final class BottomToolEntryRow: Widget {
    private let icon: AssetIcon
    private let timeLabel: Label
    private let msgLabel: Label
    private let severity: BottomToolPanel.Entry.Severity
    private let onPress: (() -> Void)?
    private let background = RectangleWidget()
    private var hovered = false { didSet { setNeedsLayout() } }

    init(renderer: TextRenderer, entry: BottomToolPanel.Entry, onPress: (() -> Void)? = nil) {
        self.severity = entry.severity
        self.onPress = entry.location == nil ? nil : onPress
        let (statusName, sym): (String, IconSymbol) = switch entry.severity {
        case .error: ("error", .error)
        case .warning: ("warning", .warning)
        case .info: ("info", .info)
        }
        self.icon = AssetIcon(.status(statusName), size: 14, fallbackSymbol: sym)
        self.timeLabel = Label(renderer, entry.timestamp, size: 11, role: .muted)
        self.msgLabel = Label(renderer, entry.message, size: 12, role: .primary)
        super.init()
        if self.onPress != nil { cursor = .pointingHand }
        background.isHitTestVisible = false
        addChild(background)
        addChild(icon)
        addChild(timeLabel)
        addChild(msgLabel)
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        switch severity {
        case .error: icon.color = palette.danger
        case .warning: icon.color = palette.warning
        case .info: icon.color = palette.info
        }
        icon.frame = CGRect(x: 4, y: ((bounds.height - 13) / 2).rounded(), width: 13, height: 13)
        icon.layout()
        let timeW = timeLabel.layoutSize(CGSize(width: 80, height: bounds.height)).width
        timeLabel.frame = CGRect(x: 24, y: 0, width: timeW, height: bounds.height)
        timeLabel.layout()
        let msgX = 24 + timeW + 10
        msgLabel.frame = CGRect(x: msgX, y: 0, width: max(0, bounds.width - msgX - 6), height: bounds.height)
        msgLabel.layout()
        background.frame = bounds
        background.cornerRadius = 4
        background.color = hovered && onPress != nil ? palette.hover : .zero
    }

    override var wantsHover: Bool { onPress != nil }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { onPress != nil }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if bounds.contains(localPoint) { onPress?() }
        return true
    }
}

/// Clickable link action inside a notification balloon (2.9).
final class BalloonLinkButton: Widget {
    private let label: TextWidget
    private let onPress: () -> Void
    /// Secondary text color until hovered, for links that should not compete with the main one.
    private let muted: Bool
    private var hovered = false { didSet { setNeedsLayout() } }

    init(_ renderer: TextRenderer, title: String, fontSize: Float = 13, muted: Bool = false, onPress: @escaping () -> Void) {
        self.label = TextWidget(textRenderer: renderer)
        self.onPress = onPress
        self.muted = muted
        super.init()
        cursor = .pointingHand
        label.fontSize = fontSize
        label.string = title
        label.isHitTestVisible = false
        addChild(label)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let s = label.layoutSize(CGSize(width: 200, height: 22))
        return CGSize(width: s.width, height: 22)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let color = muted && !hovered ? palette.textMuted : palette.link
        label.spans = [TextSpan(label.string, color: color, underline: hovered)]
        label.frame = bounds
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

/// JetBrains-style floating notification balloon (2.9): 340 px wide, 8 px radius,
/// soft shadow, 1 px border, severity icon, SemiBold title, wrapping body, and link actions.
final class NotificationBalloon: Widget {
    enum Kind { case info, warning, error }

    struct Action {
        var title: String
        var handler: () -> Void
    }

    let autoDismissSeconds: Float?
    let posted = Date()
    var appearProgress: Float = 0
    var onDismiss: () -> Void

    private let kind: Kind
    private let shadow = ShadowWidget()
    private let borderRect = RectangleWidget()
    private let cardBg = RectangleWidget()
    private let icon: AssetIcon
    private let titleLabel: TextWidget
    private let bodyLabel: Label
    private let closeButton: IconButton
    private let actionButtons: [BalloonLinkButton]

    init(renderer: TextRenderer, kind: Kind, title: String, message: String,
         actions: [Action] = [], staysOpen: Bool = false, onDismiss: @escaping () -> Void) {
        self.kind = kind
        // Errors stay until explicitly dismissed; info/warning auto-hide after ~8 s.
        self.autoDismissSeconds = (kind == .error || staysOpen) ? nil : 8.0
        self.onDismiss = onDismiss
        let (statusName, sym): (String, IconSymbol) = switch kind {
        case .info: ("info", .info)
        case .warning: ("warning", .warning)
        case .error: ("error", .error)
        }
        self.icon = AssetIcon(.status(statusName), size: 16, fallbackSymbol: sym)
        let boldRenderer = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        self.titleLabel = TextWidget(textRenderer: boldRenderer)
        self.titleLabel.string = title
        self.titleLabel.fontSize = 13
        self.bodyLabel = Label(renderer, message, size: 13, role: .secondary)
        self.bodyLabel.wrapsContent = true
        self.closeButton = IconButton(.close, side: 22, iconSize: 10, accessibility: L("Dismiss notification"),
                                      onPress: onDismiss)
        self.actionButtons = actions.map { action in
            BalloonLinkButton(renderer, title: action.title) {
                action.handler()
                onDismiss()
            }
        }
        super.init()
        clipsToBounds = false
        borderRect.isHitTestVisible = false
        cardBg.isHitTestVisible = false
        icon.isHitTestVisible = false
        titleLabel.isHitTestVisible = false
        bodyLabel.isHitTestVisible = false

        addChild(shadow)
        addChild(borderRect)
        addChild(cardBg)
        addChild(icon)
        addChild(titleLabel)
        addChild(bodyLabel)
        addChild(closeButton)
        for btn in actionButtons { addChild(btn) }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let w: CGFloat = 340
        let textW = w - 42 - 28
        let bodyH = bodyLabel.sizeThatFits(CGSize(width: textW, height: .infinity)).height
        let actionsH: CGFloat = actionButtons.isEmpty ? 0 : 28
        return CGSize(width: w, height: (14 + 20 + 4 + bodyH + actionsH + 12).rounded(.up))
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
        shadow.color = SIMD4(0, 0, 0, isDark ? 0.38 : 0.14)

        borderRect.frame = bounds
        borderRect.cornerRadius = 8
        borderRect.color = palette.border

        cardBg.frame = CGRect(x: 1, y: 1, width: max(0, bounds.width - 2), height: max(0, bounds.height - 2))
        cardBg.cornerRadius = 7
        cardBg.color = palette.overlay

        switch kind {
        case .info: icon.color = palette.info
        case .warning: icon.color = palette.warning
        case .error: icon.color = palette.danger
        }
        icon.frame = CGRect(x: 14, y: 15, width: 16, height: 16)
        icon.layout()

        closeButton.frame = CGRect(x: bounds.width - 28, y: 10, width: 22, height: 22)
        closeButton.layout()

        let textX: CGFloat = 38
        let textW = max(0, bounds.width - textX - 30)
        titleLabel.color = palette.textHeading
        titleLabel.frame = CGRect(x: textX, y: 12, width: textW, height: 20)
        titleLabel.layout()

        let bodySize = bodyLabel.sizeThatFits(CGSize(width: textW, height: .infinity))
        bodyLabel.frame = CGRect(x: textX, y: 34, width: textW, height: bodySize.height)
        bodyLabel.layout()

        var ax = textX
        let ay = 34 + bodySize.height + 8
        for btn in actionButtons {
            let bs = btn.sizeThatFits(bounds.size)
            btn.frame = CGRect(x: ax, y: ay, width: bs.width, height: bs.height)
            btn.layout()
            ax += bs.width + 16
        }
    }
}

/// Bottom-right notification stack anchored above the status bar; transparent to hits outside balloons.
final class NotificationStack: Widget {
    private let renderer: TextRenderer
    private let wake: @Sendable () -> Void
    private var balloons: [NotificationBalloon] = []

    /// `wake` runs a frame when a balloon's time is up; the window sleeps until then.
    init(renderer: TextRenderer, wake: @escaping @Sendable () -> Void) {
        self.renderer = renderer
        self.wake = wake
        super.init()
        clipsToBounds = false
    }

    var hasTimedBalloons: Bool {
        balloons.contains { $0.autoDismissSeconds != nil }
    }

    func post(kind: NotificationBalloon.Kind, title: String, message: String,
              actions: [NotificationBalloon.Action] = [], staysOpen: Bool = false) {
        var balloonRef: NotificationBalloon?
        let balloon = NotificationBalloon(renderer: renderer, kind: kind, title: title, message: message,
                                          actions: actions, staysOpen: staysOpen) { [weak self] in
            if let b = balloonRef { self?.dismiss(b) }
        }
        balloonRef = balloon
        balloons.append(balloon)
        if balloons.count > 3 {
            let oldest = balloons.removeFirst()
            oldest.removeFromParent()
        }
        addChild(balloon)
        setNeedsLayout()
        if let limit = balloon.autoDismissSeconds {
            DispatchQueue.global().asyncAfter(deadline: .now() + Double(limit) + 0.02) { [wake] in wake() }
        }
    }

    private func dismiss(_ balloon: NotificationBalloon) {
        balloons.removeAll { $0 === balloon }
        balloon.removeFromParent()
        setNeedsLayout()
    }

    override func updateAnimation(dt: Float) {
        super.updateAnimation(dt: dt)
        let now = Date()
        var expired: [NotificationBalloon] = []
        var needsRelayout = false
        for b in balloons {
            if b.appearProgress < 1 {
                b.appearProgress = min(1, b.appearProgress + dt / 0.13)
                b.opacity = b.appearProgress
                needsRelayout = true
                Widget.animationTickRequested = true
            }
            if let limit = b.autoDismissSeconds, now.timeIntervalSince(b.posted) >= Double(limit) {
                expired.append(b)
            }
        }
        for b in expired { dismiss(b) }
        if needsRelayout { setNeedsLayout() }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func hitTest(_ point: CGPoint) -> Widget? {
        guard isHitTestVisible, isEnabled else { return nil }
        let local = CGPoint(x: point.x - frame.origin.x, y: point.y - frame.origin.y)
        for b in balloons.reversed() {
            if let hit = b.hitTest(local) { return hit }
        }
        return nil
    }

    override func layoutSubviews() {
        var bottomY = bounds.height - 36
        for b in balloons.reversed() {
            let size = b.sizeThatFits(bounds.size)
            bottomY -= size.height
            b.frame = CGRect(x: max(12, bounds.width - size.width - 18), y: bottomY, width: size.width, height: size.height)
            b.layout()
            bottomY -= 10
        }
    }
}

/// Text colored by role from the current theme.
final class Label: TextWidget {
    enum Role { case primary, secondary, muted, accent, warning, danger }

    var role: Role { didSet { if role != oldValue { setNeedsLayout() } } }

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
        case .warning: color = palette.warning
        case .danger: color = palette.danger
        }
        super.layoutSubviews()
    }
}

/// A square, borderless icon button with hover and pressed states.
final class IconButton: Widget {
    override var hoverHintText: String? { HoverHint.of(hoverHint ?? accessibilityLabel) }
    var iconTint: SIMD4<Float>? { didSet { if iconTint != oldValue { setNeedsLayout() } } }
    var symbol: IconSymbol {
        didSet {
            assetIcon?.source = .glyph(ChillIcons.glyphName(for: symbol))
            vectorIcon?.symbol = symbol
        }
    }
    /// Another icon file than the symbol's own.
    func setGlyph(_ name: String) { assetIcon?.source = .glyph(name) }
    var onPress: () -> Void
    /// Toggle buttons (e.g. a pin) show their on state with the accent color.
    var isOn = false { didSet { if isOn != oldValue { setNeedsLayout() } } }

    private let background = RectangleWidget()
    private let assetIcon: AssetIcon?
    private let vectorIcon: IconWidget?
    private let side: CGFloat
    private let iconSize: CGFloat
    /// Tells a parent that shows its buttons only under the pointer.
    var onHover: ((Bool) -> Void)?
    private var hovered = false {
        didSet {
            guard hovered != oldValue else { return }
            requestAnimationTick()
            onHover?(hovered)
        }
    }
    private var pressed = false { didSet { setNeedsLayout() } }
    private var hoverAmount: Float = 0

    init(_ symbol: IconSymbol, glyph: String? = nil, side: CGFloat = 28, iconSize: CGFloat = 16,
         useAsset: Bool = true, accessibility: String,
         onPress: @escaping () -> Void) {
        self.symbol = symbol
        self.onPress = onPress
        self.side = side
        self.iconSize = iconSize
        if useAsset {
            assetIcon = AssetIcon(.glyph(glyph ?? ChillIcons.glyphName(for: symbol)), size: iconSize, fallbackSymbol: symbol)
            vectorIcon = nil
        } else {
            assetIcon = nil
            vectorIcon = IconWidget(symbol, size: iconSize)
        }
        super.init()
        cursor = .pointingHand
        accessibilityLabel = accessibility
        addChild(background)
        if let assetIcon { addChild(assetIcon) }
        if let vectorIcon { addChild(vectorIcon) }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { CGSize(width: side, height: side) }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func updateAnimation(dt: Float) {
        super.updateAnimation(dt: dt)
        let target: Float = hovered ? 1 : 0
        if abs(hoverAmount - target) > 0.005 {
            let step = dt / 0.12
            hoverAmount = target > hoverAmount ? min(1, hoverAmount + step) : max(0, hoverAmount - step)
            setNeedsLayout()
            Widget.animationTickRequested = true
        } else if hoverAmount != target {
            hoverAmount = target
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        background.frame = bounds
        background.cornerRadius = Float(theme.cornerRadiusSmall)
        if pressed {
            background.color = theme.controlFillPressed
        } else if hoverAmount > 0.001 {
            var c = theme.controlFillHover
            c.w *= hoverAmount
            background.color = c
        } else if isOn {
            background.color = SIMD4(theme.accent.x, theme.accent.y, theme.accent.z, 0.14)
        } else {
            background.color = .zero
        }
        let fg = iconTint ?? (isOn ? theme.accent : (hovered || pressed ? theme.textPrimary : theme.textSecondary))
        if let assetIcon {
            assetIcon.color = fg
            let size = assetIcon.sizeThatFits(bounds.size)
            assetIcon.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded(),
                                     width: size.width, height: size.height)
            assetIcon.layout()
        } else if let vectorIcon {
            vectorIcon.color = fg
            vectorIcon.frame = CGRect(x: ((bounds.width - iconSize) / 2).rounded(), y: ((bounds.height - iconSize) / 2).rounded(),
                                      width: iconSize, height: iconSize)
            vectorIcon.layout()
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

/// A native-style 46×40 Windows 11 caption button (crisp 1 px minimize, maximize/restore, close).
final class WindowCaptionButton: Widget {
    enum Kind { case minimize, maximize, close }

    let kind: Kind
    var isMaximized = false { didSet { if isMaximized != oldValue { setNeedsLayout() } } }
    var onPress: () -> Void

    private let background = RectangleWidget()
    private let bars: [RectangleWidget]
    private let closeImage: ImageWidget?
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
            self.closeImage = nil
        case .maximize:
            // Up to 6 crisp 1 px edges for single square (maximize) or overlapping squares (restore).
            self.bars = (0..<6).map { _ in RectangleWidget() }
            self.closeImage = nil
        case .close:
            self.bars = []
            let img = ImageWidget(texture: ChillIcons.shared.nativeWindowCloseGlyph())
            img.renderMode = .template
            img.contentMode = .fit
            self.closeImage = img
        }
        super.init()
        accessibilityLabel = accessibility
        addChild(background)
        for bar in bars {
            bar.isHitTestVisible = false
            addChild(bar)
        }
        if let closeImage {
            closeImage.isHitTestVisible = false
            addChild(closeImage)
        }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        #if os(Linux)
        CGSize(width: 34, height: 40)
        #else
        CGSize(width: 46, height: 40)
        #endif
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        #if os(Linux)
        // Circular Breeze/Adwaita-style pill centered in the 34×40 slot.
        let pillSize: CGFloat = 26
        background.frame = CGRect(
            x: ((bounds.width - pillSize) / 2).rounded(),
            y: ((bounds.height - pillSize) / 2).rounded(),
            width: pillSize,
            height: pillSize
        )
        background.cornerRadius = Float(pillSize / 2)
        if kind == .close {
            background.color = pressed ? Self.closePressedFill : (hovered ? Self.closeHoverFill : .zero)
        } else {
            background.color = pressed ? theme.controlFillPressed : (hovered ? theme.controlFillHover : .zero)
        }
        #else
        background.frame = bounds
        background.cornerRadius = 0
        if kind == .close {
            background.color = pressed ? Self.closePressedFill : (hovered ? Self.closeHoverFill : .zero)
        } else {
            background.color = pressed ? theme.controlFillPressed : (hovered ? theme.controlFillHover : .zero)
        }
        #endif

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
            if let closeImage {
                if closeImage.texture == nil {
                    closeImage.texture = ChillIcons.shared.nativeWindowCloseGlyph()
                }
                closeImage.tintColor = fg
                closeImage.frame = CGRect(x: cx - 5, y: cy - 5, width: 10, height: 10)
                closeImage.layout()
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
        minimizeButton = WindowCaptionButton(.minimize, accessibility: L("Minimize"), onPress: onMinimize)
        maximizeButton = WindowCaptionButton(.maximize, accessibility: L("Maximize"), onPress: onToggleMaximize)
        closeButton = WindowCaptionButton(.close, accessibility: L("Close"), onPress: onClose)
        super.init()
        addChild(minimizeButton)
        addChild(maximizeButton)
        addChild(closeButton)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        #if os(Linux)
        CGSize(width: 34 * 3 + 8, height: 40)
        #else
        CGSize(width: 46 * 3, height: 40)
        #endif
    }

    override func layoutSubviews() {
        #if os(Linux)
        let w: CGFloat = 34
        #else
        let w: CGFloat = 46
        #endif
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
    private let icon: AssetIcon
    private let title: Label
    private let detail: Label
    private let onPress: () -> Void
    private var hovered = false { didSet { setNeedsLayout() } }

    init(_ renderer: TextRenderer, icon symbol: IconSymbol, title: String, detail: String,
         onPress: @escaping () -> Void) {
        icon = AssetIcon(symbol, size: 16)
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

/// Recent project row for the JetBrains-style Welcome screen: colored 28×28 badge + name + path.
private final class RecentProjectRow: Widget {
    private let bg = RectangleWidget()
    private let badgeBg = RectangleWidget()
    private let badgeLetter: TextWidget
    private let nameLabel: Label
    private let pathLabel: Label
    private let projectName: String
    private let onPress: () -> Void
    private var hovered = false { didSet { setNeedsLayout() } }
    private var pressed = false { didSet { setNeedsLayout() } }

    init(_ renderer: TextRenderer, path: String, onPress: @escaping () -> Void) {
        let name = (path as NSString).lastPathComponent
        self.projectName = name.isEmpty ? path : name
        self.onPress = onPress
        let boldRenderer = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        self.badgeLetter = TextWidget(textRenderer: boldRenderer)
        self.badgeLetter.string = self.projectName.first.map { String($0).uppercased() } ?? "P"
        self.badgeLetter.fontSize = 13
        self.badgeLetter.color = SIMD4(1, 1, 1, 1)
        self.nameLabel = Label(renderer, self.projectName, size: 13, role: .primary)
        self.pathLabel = Label(renderer, path, size: 11, role: .muted)
        super.init()
        clipsToBounds = true
        cursor = .pointingHand
        accessibilityLabel = self.projectName
        bg.isHitTestVisible = false
        badgeBg.isHitTestVisible = false
        badgeLetter.isHitTestVisible = false
        nameLabel.isHitTestVisible = false
        pathLabel.isHitTestVisible = false
        addChild(bg)
        addChild(badgeBg)
        addChild(badgeLetter)
        addChild(nameLabel)
        addChild(pathLabel)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: proposed.width.isFinite ? proposed.width : 340, height: 48)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        bg.frame = bounds
        bg.cornerRadius = 8
        bg.color = pressed ? palette.pressed : (hovered ? palette.hover : .zero)

        let badgeY = ((bounds.height - 28) / 2).rounded()
        badgeBg.frame = CGRect(x: 10, y: badgeY, width: 28, height: 28)
        badgeBg.cornerRadius = 6
        badgeBg.color = ChillPalette.projectAccent(for: projectName)

        let letterSize = badgeLetter.layoutSize(CGSize(width: 28, height: 28))
        badgeLetter.frame = CGRect(x: 10 + ((28 - letterSize.width) / 2).rounded(), y: badgeY,
                                   width: letterSize.width, height: 28)
        badgeLetter.layout()

        let textX: CGFloat = 48
        let textW = max(0, bounds.width - textX - 10)
        nameLabel.frame = CGRect(x: textX, y: 7, width: textW, height: 18)
        nameLabel.layout()
        pathLabel.frame = CGRect(x: textX, y: 25, width: textW, height: 16)
        pathLabel.layout()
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

/// Large action card on the Welcome screen (active or clearly disabled at 40% opacity with no hover).
private final class WelcomeActionCard: Widget {
    private let borderRect = RectangleWidget()
    private let bg = RectangleWidget()
    private let icon: AssetIcon
    private let titleLabel: TextWidget
    private let subtitleLabel: Label
    private let enabled: Bool
    private let onPress: () -> Void
    private var hovered = false { didSet { setNeedsLayout() } }
    private var pressed = false { didSet { setNeedsLayout() } }

    init(_ renderer: TextRenderer, icon symbol: IconSymbol, title: String, subtitle: String,
         enabled: Bool = true, onPress: @escaping () -> Void) {
        self.icon = AssetIcon(symbol, size: 18)
        let boldRenderer = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        self.titleLabel = TextWidget(textRenderer: boldRenderer)
        self.titleLabel.string = title
        self.titleLabel.fontSize = 13
        self.subtitleLabel = Label(renderer, subtitle, size: 12, role: .muted)
        self.enabled = enabled
        self.onPress = onPress
        super.init()
        clipsToBounds = true
        cursor = enabled ? .pointingHand : .arrow
        opacity = enabled ? 1.0 : 0.4
        accessibilityLabel = title
        borderRect.isHitTestVisible = false
        bg.isHitTestVisible = false
        icon.isHitTestVisible = false
        titleLabel.isHitTestVisible = false
        subtitleLabel.isHitTestVisible = false
        addChild(borderRect)
        addChild(bg)
        addChild(icon)
        addChild(titleLabel)
        addChild(subtitleLabel)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: proposed.width.isFinite ? proposed.width : 220, height: 60)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        borderRect.frame = bounds
        borderRect.cornerRadius = 8
        borderRect.color = (enabled && hovered) ? palette.accent : palette.border

        bg.frame = CGRect(x: 1, y: 1, width: max(0, bounds.width - 2), height: max(0, bounds.height - 2))
        bg.cornerRadius = 7
        if enabled && pressed {
            bg.color = palette.pressed
        } else if enabled && hovered {
            bg.color = palette.islandAlt
        } else {
            bg.color = palette.islandAlt
        }

        icon.color = enabled ? palette.accent : palette.textSecondary
        icon.frame = CGRect(x: 14, y: ((bounds.height - 18) / 2).rounded(), width: 18, height: 18)
        icon.layout()

        titleLabel.color = palette.textHeading
        let textX: CGFloat = 44
        let textW = max(0, bounds.width - textX - 12)
        titleLabel.frame = CGRect(x: textX, y: 12, width: textW, height: 18)
        titleLabel.layout()
        subtitleLabel.frame = CGRect(x: textX, y: 31, width: textW, height: 16)
        subtitleLabel.layout()
    }

    override var wantsHover: Bool { enabled }
    override func hoverBegan() { if enabled { hovered = true } }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool {
        guard enabled else { return false }
        pressed = true
        return true
    }
    override func touchCancelled() { pressed = false }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        pressed = false
        if enabled && bounds.contains(localPoint) { onPress() }
        return enabled
    }
}

/// JetBrains-style Welcome screen shown when no file is open:
/// app icon + title, recent projects with colored badges on the left, large action cards on the right.
final class WelcomeView: Widget {
    private let renderer: TextRenderer
    private let appIcon = AssetIcon(.appIcon(64), size: 44)
    private let titleLabel: TextWidget
    private let subtitleLabel: Label
    private let recentHeader: Label
    private let emptyRecentLabel: Label
    private let recentStack = VStackWidget()
    private let recentScroll = ScrollViewWidget()
    private let actionsHeader: Label
    private let openCard: WelcomeActionCard
    private let newProjectCard: WelcomeActionCard
    private let divider = Surface(.divider)
    private let onRecent: (String) -> Void

    init(renderer: TextRenderer, onOpen: @escaping () -> Void, onNewProject: @escaping () -> Void = {},
         onRecent: @escaping (String) -> Void) {
        self.renderer = renderer
        self.onRecent = onRecent
        let boldRenderer = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        self.titleLabel = TextWidget(textRenderer: boldRenderer)
        self.titleLabel.string = "ChillIt IDE"
        self.titleLabel.fontSize = 24
        self.subtitleLabel = Label(renderer, L("Calm, fast editing for every project."), size: 13, role: .secondary)
        self.recentHeader = Label(renderer, L("Recent Projects"), size: 12, role: .secondary)
        self.emptyRecentLabel = Label(renderer, L("No recent projects yet. Open a folder to get started."), size: 12, role: .muted)
        self.actionsHeader = Label(renderer, L("Get Started"), size: 12, role: .secondary)
        #if os(macOS)
        let openSubtitle = L("File or folder (\(KeyHint.primary("o")))")
        #else
        let openSubtitle = L("File or folder (Ctrl+O)")
        #endif
        self.openCard = WelcomeActionCard(renderer, icon: .folder, title: L("Open…"),
                                          subtitle: openSubtitle, enabled: true, onPress: onOpen)
        self.newProjectCard = WelcomeActionCard(renderer, icon: .plus, title: L("New Project"),
                                                subtitle: "Swift, Python, C#, C++, Kotlin, Java", enabled: true,
                                                onPress: onNewProject)
        super.init()
        recentStack.spacing = 4
        addChild(appIcon)
        addChild(titleLabel)
        addChild(subtitleLabel)
        addChild(recentHeader)
        addChild(emptyRecentLabel)
        recentScroll.setContent(recentStack)
        addChild(recentScroll)
        addChild(divider)
        addChild(actionsHeader)
        addChild(openCard)
        addChild(newProjectCard)
        setRecent([])
    }

    func setRecent(_ paths: [String]) {
        recentStack.removeAllChildren()
        emptyRecentLabel.opacity = paths.isEmpty ? 1 : 0
        for path in paths {
            recentStack.addChild(RecentProjectRow(renderer, path: path) { [weak self] in
                self?.onRecent(path)
            })
        }
        setNeedsLayout()
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        titleLabel.color = palette.textHeading

        let totalW = min(640, max(320, bounds.width - 64))
        let startX = ((bounds.width - totalW) / 2).rounded()
        let startY = max(40, ((bounds.height - 320) * 0.36).rounded())

        appIcon.frame = CGRect(x: startX, y: startY + 4, width: 44, height: 44)
        appIcon.layout()
        titleLabel.frame = CGRect(x: startX + 56, y: startY, width: totalW - 56, height: 32)
        titleLabel.layout()
        subtitleLabel.frame = CGRect(x: startX + 56, y: startY + 34, width: totalW - 56, height: 20)
        subtitleLabel.layout()

        let colsY = startY + 78
        let rightW: CGFloat = min(256, totalW * 0.42)
        let gap: CGFloat = 28
        let leftW = max(140, totalW - rightW - gap)

        recentHeader.frame = CGRect(x: startX, y: colsY, width: leftW, height: 20)
        recentHeader.layout()
        // Scrolls when the projects do not fit above the window's bottom edge.
        let recentH = max(48, bounds.height - colsY - 26 - 16)
        emptyRecentLabel.frame = CGRect(x: startX, y: colsY + 28, width: leftW, height: 20)
        emptyRecentLabel.layout()
        recentScroll.frame = CGRect(x: startX - 6, y: colsY + 26, width: leftW + 6, height: recentH)
        recentScroll.setNeedsLayout()
        recentScroll.layout()

        let divX = startX + leftW + (gap / 2).rounded()
        divider.frame = CGRect(x: divX, y: colsY, width: 1, height: 180)
        divider.layout()

        let rightX = startX + leftW + gap
        actionsHeader.frame = CGRect(x: rightX, y: colsY, width: rightW, height: 20)
        actionsHeader.layout()
        openCard.frame = CGRect(x: rightX, y: colsY + 28, width: rightW, height: 60)
        openCard.layout()
        newProjectCard.frame = CGRect(x: rightX, y: colsY + 98, width: rightW, height: 60)
        newProjectCard.layout()
    }
}

/// Shortcut labels are written Windows-style ("Ctrl+Shift+F"); on macOS the primary
/// modifier is Command, so they are shown with the Mac symbols ("⇧⌘F").
enum ShortcutLabel {
    static func text(_ windows: String) -> String {
        #if os(macOS)
        var parts = windows.split(separator: "+").map(String.init)
        guard let key = parts.popLast() else { return windows }
        let symbols: [(String, String)] = [("Alt", "⌥"), ("Shift", "⇧"), ("Ctrl", "⌘")]
        return symbols.filter { parts.contains($0.0) }.map(\.1).joined() + key
        #else
        return windows
        #endif
    }
}

/// The text shown when the pointer rests on a button.
enum HoverHint {
    static func style(_ theme: WidgetTheme?) -> TooltipStyle {
        guard let theme else { return TooltipStyle() }
        let palette = ChillPalette.of(theme)
        return TooltipStyle(background: palette.overlay, border: palette.border, text: palette.text)
    }

    /// A label, with the shortcut at its end in the platform's style: "Terminal (Alt+F12)" is "Terminal (⌥F12)" on macOS.
    static func of(_ label: String?) -> String? {
        guard let label, !label.isEmpty else { return nil }
        guard label.hasSuffix(")"), let open = label.lastIndex(of: "(") else { return label }
        let keys = label[label.index(after: open)...].dropLast()
        guard keys.contains("+"), !keys.contains(" ") else { return label }
        return label[...open] + ShortcutLabel.text(String(keys)) + ")"
    }
}

/// Shadow, border, fill and header divider of a popup card (value inspector, usages, breakpoint settings). Purely decorative and never
/// hit-tested: interactive widgets are the card owner's own children, drawn above these layers.
final class PopupCardChrome {
    private let shadow = ShadowWidget()
    private let border = RectangleWidget()
    private let fill = RectangleWidget()
    private let divider = RectangleWidget()

    func install(in owner: Widget) {
        for layer in [shadow, border, fill, divider] as [Widget] {
            layer.isHitTestVisible = false
            owner.addChild(layer)
        }
    }

    func layout(card: CGRect, headerHeight: CGFloat, highlighted: Bool, theme: WidgetTheme) {
        let palette = ChillPalette.of(theme)
        let isDark = palette.island == ChillPalette.dark.island
        shadow.frame = card
        shadow.cornerRadius = 8
        shadow.blurRadius = 18
        shadow.offsetY = 6
        shadow.color = SIMD4(0, 0, 0, isDark ? 0.42 : 0.16)
        border.frame = card
        border.cornerRadius = 8
        border.color = highlighted ? palette.accent : palette.border
        fill.frame = card.insetBy(dx: 1, dy: 1)
        fill.cornerRadius = 7
        fill.color = palette.overlay
        divider.frame = CGRect(x: card.minX + 1, y: card.minY + headerHeight, width: max(0, card.width - 2), height: 1)
        divider.color = palette.border
    }
}

/// Shortcut labels for hints and tooltips in the platform's style: "Ctrl+K" on Windows and
/// Linux, "⌘K" on macOS. Primary is Cmd on macOS and Ctrl elsewhere; Alt is Option on macOS.
enum KeyHint {
    static func of(_ key: Key, _ modifiers: KeyModifiers = []) -> String {
        KeyChord(key, modifiers: modifiers).displayString
    }
    static func primary(_ character: Character) -> String { of(.character(character), .primary) }
    /// Tool windows: Alt+digit, Cmd+digit on macOS.
    static func toolWindow(_ digit: Character) -> String {
        #if os(macOS)
        of(.character(digit), .command)
        #else
        of(.character(digit), .alt)
        #endif
    }

    /// Structural selection: Ctrl+W / Ctrl+Shift+W, or Option+Up / Option+Down on macOS.
    static var structuralSelection: String {
        #if os(macOS)
        of(.up, .alt) + " / " + of(.down, .alt)
        #else
        primary("w") + " / " + of(.character("w"), [.primary, .shift])
        #endif
    }
}
