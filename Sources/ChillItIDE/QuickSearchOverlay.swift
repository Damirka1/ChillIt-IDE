import AlloyApp
import ChillItCore
import Foundation

/// Search Everywhere popup with two modes: Files (fuzzy file names, Ctrl+O)
/// and Text (find in files, Ctrl+Shift+F). The owner supplies results; the
/// overlay handles layout, selection and keyboard navigation.
final class QuickSearchOverlay: Widget {
    /// `symbols` searches the language servers' workspace symbols. `usages` lists
    /// the results of Find Usages and `structure` the current file's symbols; the
    /// field filters them.
    enum Mode: Int {
        case files, text, symbols, usages, structure, recent, actions
        /// Files, Text and Symbols share the mode switch; the other modes are lists of results.
        var isSearch: Bool { rawValue <= Mode.symbols.rawValue }
    }

    struct Item {
        var title: [TextSpan]
        var detail: String
        var badge: (text: String?, icon: IconSymbol, color: SIMD4<Float>?)
    }

    let field: TextField
    private(set) var mode: Mode
    var onQueryChange: (Mode, String) -> Void = { _, _ in }
    /// Index of the chosen item, or nil when Enter was pressed with no results.
    var onActivate: (Mode, Int?) -> Void = { _, _ in }
    var onDismiss: () -> Void = {}

    private static let visibleRows = 12
    private static let rowHeight: CGFloat = 28

    private let renderer: TextRenderer
    private let scrim = RectangleWidget()
    private let shadow = ShadowWidget()
    private let borderRect = RectangleWidget()
    private let cardBg = RectangleWidget()
    private let searchIcon = IconWidget(.search, size: 16)
    private let modeControl: ChoiceControl
    private let divider = Surface(.divider)
    private let statusLabel: Label
    private var rows: [QuickSearchRow] = []
    private var items: [Item] = []
    private var selected = 0
    private var firstVisible = 0
    private var appearProgress: Float = 0

    init(renderer: TextRenderer, mode: Mode) {
        self.renderer = renderer
        self.mode = mode
        field = TextField(textRenderer: renderer, placeholder: "")
        statusLabel = Label(renderer, "", size: 12, role: .muted)
        modeControl = ChoiceControl(renderer, options: [L("Files"), L("Text"), L("Symbols")], selectedIndex: min(mode.rawValue, 2)) { _ in }
        super.init()
        opacity = 0
        requestAnimationTick()
        accessibilityLabel = L("Search Everywhere")
        field.fontSize = 14
        for w in [scrim, borderRect, cardBg] { w.isHitTestVisible = false }
        searchIcon.isHitTestVisible = false
        statusLabel.isHitTestVisible = false
        addChild(scrim)
        addChild(shadow)
        addChild(borderRect)
        addChild(cardBg)
        addChild(searchIcon)
        addChild(field)
        addChild(modeControl)
        addChild(divider)
        addChild(statusLabel)
        for _ in 0..<Self.visibleRows {
            let row = QuickSearchRow(renderer: renderer)
            row.onPress = { [weak self, weak row] in
                guard let self, let row, let index = row.itemIndex else { return }
                self.onActivate(self.mode, index)
            }
            rows.append(row)
            addChild(row)
        }
        updatePlaceholder()
        field.onChange = { [weak self] text in
            guard let self else { return }
            self.onQueryChange(self.mode, text)
        }
        field.onSubmit = { [weak self] _ in self?.activateSelection() }
        modeControl.onChange = { [weak self] index in
            guard let self, let mode = Mode(rawValue: index) else { return }
            self.setMode(mode)
        }
    }

    func setMode(_ mode: Mode) {
        guard mode != self.mode else { return }
        self.mode = mode
        if mode.isSearch { modeControl.select(mode.rawValue) }
        setNeedsLayout()
        updatePlaceholder()
        setItems([], status: "")
        onQueryChange(mode, field.text)
    }

    private func updatePlaceholder() {
        field.placeholder = switch mode {
        case .files: L("Go to file by name, or type a path…")
        case .text: L("Find text in project files…")
        case .symbols: L("Go to class, function or symbol…")
        case .usages: L("Filter usages…")
        case .structure: L("Go to symbol in file…")
        case .recent: L("Recent files…")
        case .actions: L("Find an action…")
        }
    }

    func setItems(_ items: [Item], status: String) {
        self.items = items
        selected = 0
        firstVisible = 0
        statusLabel.string = status
        setNeedsLayout()
    }

    func moveSelection(_ delta: Int) {
        guard !items.isEmpty else { return }
        selected = (selected + delta + items.count) % items.count
        if selected < firstVisible { firstVisible = selected }
        if selected >= firstVisible + Self.visibleRows { firstVisible = selected - Self.visibleRows + 1 }
        setNeedsLayout()
    }

    func activateSelection() {
        onActivate(mode, items.isEmpty ? nil : selected)
    }

    private var cardFrame: CGRect {
        let width = min(680, max(320, bounds.width - 48))
        let shown = min(items.count, Self.visibleRows)
        let height = 52 + 1 + CGFloat(shown) * Self.rowHeight + (shown > 0 ? 8 : 0) + 30
        return CGRect(x: ((bounds.width - width) / 2).rounded(), y: 52, width: width, height: height)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func updateAnimation(dt: Float) {
        super.updateAnimation(dt: dt)
        if appearProgress < 1 {
            appearProgress = min(1, appearProgress + dt / 0.12)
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
        scrim.frame = bounds
        scrim.color = palette.scrim
        let card = cardFrame
        shadow.frame = card
        shadow.cornerRadius = 10
        shadow.blurRadius = 20
        shadow.offsetY = 6
        shadow.color = SIMD4(0, 0, 0, isDark ? 0.42 : 0.16)
        borderRect.frame = card
        borderRect.cornerRadius = 10
        borderRect.color = palette.border
        cardBg.frame = card.insetBy(dx: 1, dy: 1)
        cardBg.cornerRadius = 9
        cardBg.color = palette.overlay

        searchIcon.color = palette.textSecondary
        searchIcon.frame = CGRect(x: card.minX + 16, y: card.minY + 18, width: 16, height: 16)
        searchIcon.layout()
        let modeSize = !mode.isSearch ? .zero : modeControl.sizeThatFits(.zero)
        modeControl.frame = CGRect(x: card.maxX - 14 - modeSize.width, y: card.minY + 12,
                                   width: modeSize.width, height: modeSize.height)
        modeControl.layout()
        field.frame = CGRect(x: card.minX + 40, y: card.minY + 10, width: modeControl.frame.minX - card.minX - 52, height: 32)
        field.layout()
        divider.frame = CGRect(x: card.minX + 1, y: card.minY + 52, width: card.width - 2, height: 1)
        divider.layout()

        var y = card.minY + 57
        for (slot, row) in rows.enumerated() {
            let index = firstVisible + slot
            guard index < items.count else {
                row.itemIndex = nil
                row.frame = .zero
                continue
            }
            row.configure(items[index], index: index, isSelected: index == selected)
            row.frame = CGRect(x: card.minX + 6, y: y, width: card.width - 12, height: Self.rowHeight)
            row.layout()
            y += Self.rowHeight
        }
        let statusSize = statusLabel.layoutSize(CGSize(width: card.width - 32, height: 20))
        statusLabel.frame = CGRect(x: card.minX + 16, y: card.maxY - 26, width: min(statusSize.width, card.width - 32), height: 20)
        statusLabel.layout()
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool {
        if !cardFrame.contains(localPoint) { onDismiss() }
        return true
    }
}

/// One result row: file badge, title (matched characters highlighted) and a muted detail.
private final class QuickSearchRow: Widget {
    var itemIndex: Int?
    var onPress: () -> Void = {}
    private let background = RectangleWidget()
    private let icon = IconWidget(.file, size: 14)
    private let badge: Label
    private let title: Label
    private let detail: Label
    private var isSelected = false
    private var hovered = false { didSet { setNeedsLayout() } }
    private var badgeColor: SIMD4<Float>?
    private var badgeText = ""

    init(renderer: TextRenderer) {
        badge = Label(renderer, "", size: 10, role: .secondary)
        title = Label(renderer, "", size: 13, role: .primary)
        detail = Label(renderer, "", size: 12, role: .muted)
        super.init()
        clipsToBounds = true
        cursor = .pointingHand
        _ = badge.font(.custom("semibold"))
        for w in [background, icon, badge, title, detail] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
    }

    func configure(_ item: QuickSearchOverlay.Item, index: Int, isSelected: Bool) {
        itemIndex = index
        self.isSelected = isSelected
        title.spans = item.title
        detail.string = item.detail
        badgeText = item.badge.text ?? ""
        icon.symbol = item.badge.icon
        badgeColor = item.badge.color
        setNeedsLayout()
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        background.frame = bounds
        background.cornerRadius = 6
        background.color = isSelected ? palette.selectionActive : (hovered ? palette.hover : .zero)
        let markColor = badgeColor ?? palette.textSecondary
        if badgeText.isEmpty {
            badge.frame = .zero
            icon.color = markColor
            icon.frame = CGRect(x: 10, y: (bounds.height - 14) / 2, width: 14, height: 14)
            icon.layout()
        } else {
            icon.frame = .zero
            // Spans keep their color; Label recolors plain text by role.
            badge.spans = [TextSpan(badgeText, color: markColor)]
            let size = badge.layoutSize(CGSize(width: 30, height: bounds.height))
            badge.frame = CGRect(x: 10 + (16 - size.width) / 2, y: 0, width: size.width, height: bounds.height)
            badge.layout()
        }
        let titleSize = title.layoutSize(CGSize(width: bounds.width * 0.6, height: bounds.height))
        let titleWidth = min(ceil(titleSize.width) + 2, bounds.width * 0.6)
        title.frame = CGRect(x: 34, y: 0, width: titleWidth, height: bounds.height)
        title.layout()
        let detailX = 34 + titleWidth + 12
        detail.frame = CGRect(x: detailX, y: 0, width: max(0, bounds.width - detailX - 10), height: bounds.height)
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
