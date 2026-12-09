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

/// Text colored by role from the current theme.
final class Label: TextWidget {
    enum Role { case primary, secondary, muted, accent }

    var role: Role { didSet { setNeedsLayout() } }

    init(_ renderer: TextRenderer, _ text: String = "", size: Float = 12, role: Role = .primary) {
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
        switch role {
        case .primary: color = theme.textPrimary
        case .secondary: color = theme.textSecondary
        case .muted:
            var muted = theme.textSecondary
            muted.w *= 0.7
            color = muted
        case .accent: color = theme.accent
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
