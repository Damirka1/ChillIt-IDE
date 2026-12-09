import AlloyApp
import ChillItCore
import Foundation

extension ChillPalette {
    /// File name color for a VCS status, as in JetBrains IDEs.
    func gitColor(_ kind: GitFileStatus.Kind) -> SIMD4<Float> {
        switch kind {
        case .modified, .renamed: info
        case .added: success
        case .untracked: danger
        case .deleted: textMuted
        case .conflicted: warning
        }
    }
}

private extension GitFileStatus.Kind {
    var shortBadge: String {
        switch self {
        case .modified: "M"
        case .renamed: "R"
        case .added: "A"
        case .untracked: "?"
        case .deleted: "D"
        case .conflicted: "!"
        }
    }
}

enum DiffHighlighter {
    /// Colors unified diff lines: additions, removals, hunk headers and file headers.
    static func make() -> SyntaxHighlighter {
        { line, theme in
            let palette = ChillPalette.of(theme)
            let color: SIMD4<Float>
            if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ") || line.hasPrefix("index ")
                || line.hasPrefix("new file") {
                color = palette.textMuted
            } else if line.hasPrefix("@@") {
                color = palette.accent
            } else if line.hasPrefix("+") {
                color = palette.success
            } else if line.hasPrefix("-") {
                color = palette.danger
            } else {
                color = palette.text
            }
            return [TextSpan(line, color: color)]
        }
    }
}

/// Filled accent button for the primary action of a panel, with smooth hover and disabled state.
final class PrimaryButton: Widget {
    var title: String { didSet { label.string = title; setNeedsLayout() } }
    var onPress: () -> Void
    private let background = RectangleWidget()
    private let label: Label
    private var hovered = false { didSet { if hovered != oldValue { requestAnimationTick() } } }
    private var pressed = false { didSet { setNeedsLayout() } }
    private var hoverAmount: Float = 0

    init(_ renderer: TextRenderer, title: String, onPress: @escaping () -> Void) {
        self.title = title
        self.onPress = onPress
        label = Label(renderer, title, size: 13, role: .primary)
        super.init()
        cursor = .pointingHand
        accessibilityLabel = title
        background.isHitTestVisible = false
        label.isHitTestVisible = false
        addChild(background)
        addChild(label)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: max(92, label.layoutSize(CGSize(width: 300, height: 30)).width + 28), height: 30)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func updateAnimation(dt: Float) {
        super.updateAnimation(dt: dt)
        let target: Float = (hovered && isEnabled) ? 1 : 0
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
        cursor = isEnabled ? .pointingHand : .arrow
        opacity = isEnabled ? 1.0 : 0.42
        let palette = ChillPalette.of(theme)
        background.frame = bounds
        background.cornerRadius = 6
        var fill = palette.accent
        let darken: Float = pressed ? 0.18 : (0.10 * hoverAmount)
        fill = SIMD4(fill.x * (1 - darken), fill.y * (1 - darken), fill.z * (1 - darken), fill.w)
        background.color = fill
        label.spans = [TextSpan(title, color: palette.onAccent)]
        let size = label.layoutSize(bounds.size)
        label.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: 0, width: size.width, height: bounds.height)
        label.layout()
    }

    override var wantsHover: Bool { isEnabled }
    override func hoverBegan() { if isEnabled { hovered = true } }
    override func hoverEnded() { hovered = false }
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

/// Small modal asking for one line of text (e.g. a new branch name).
final class TextPromptOverlay: Widget {
    let field: TextField
    private let onSubmit: (String) -> Void
    private let onDismiss: () -> Void
    private let scrim = RectangleWidget()
    private let shadow = ShadowWidget()
    private let borderRect = RectangleWidget()
    private let cardBg = RectangleWidget()
    private let title: Label
    private let hint: Label

    init(renderer: TextRenderer, title: String, placeholder: String, hint: String,
         onSubmit: @escaping (String) -> Void, onDismiss: @escaping () -> Void) {
        field = TextField(textRenderer: renderer, placeholder: placeholder)
        self.title = Label(renderer, title, size: 14, role: .primary)
        self.hint = Label(renderer, hint, size: 12, role: .muted)
        self.onSubmit = onSubmit
        self.onDismiss = onDismiss
        super.init()
        _ = self.title.font(.custom("semibold"))
        field.fontSize = 13
        for w in [scrim, borderRect, cardBg, self.title, self.hint] as [Widget] { w.isHitTestVisible = false }
        for w in [scrim, shadow, borderRect, cardBg, self.title, field, self.hint] as [Widget] { addChild(w) }
        field.onSubmit = { [weak self] text in
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return }
            self?.onSubmit(trimmed)
        }
    }

    private var cardFrame: CGRect {
        let width = min(420, max(280, bounds.width - 48))
        return CGRect(x: ((bounds.width - width) / 2).rounded(), y: 90, width: width, height: 116)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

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
        title.frame = CGRect(x: card.minX + 18, y: card.minY + 14, width: card.width - 36, height: 22)
        title.layout()
        field.frame = CGRect(x: card.minX + 18, y: card.minY + 44, width: card.width - 36, height: 32)
        field.layout()
        hint.frame = CGRect(x: card.minX + 18, y: card.minY + 84, width: card.width - 36, height: 20)
        hint.layout()
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool {
        if !cardFrame.contains(localPoint) { onDismiss() }
        return true
    }
}

/// Interactive "Changes (N)" group header with a Select All / Deselect All checkbox.
private final class CommitGroupHeader: Widget {
    var count: Int = 0 { didSet { updateText() } }
    var allSelected: Bool = true { didSet { setNeedsLayout() } }
    var someSelected: Bool = false { didSet { setNeedsLayout() } }
    var onToggleAll: () -> Void

    private let bg = RectangleWidget()
    private let box = RectangleWidget()
    private let boxFill = RectangleWidget()
    private let checkIcon = AssetIcon(.glyph("check"), size: 10, fallbackSymbol: .check)
    private let minusBar = RectangleWidget()
    private let titleLabel: TextWidget
    private let countPill = RectangleWidget()
    private let countLabel: Label
    private var hovered = false { didSet { setNeedsLayout() } }

    init(renderer: TextRenderer, onToggleAll: @escaping () -> Void) {
        self.onToggleAll = onToggleAll
        let boldRenderer = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        self.titleLabel = TextWidget(textRenderer: boldRenderer)
        self.titleLabel.string = "Changes"
        self.titleLabel.fontSize = 12
        self.countLabel = Label(renderer, "0", size: 11, role: .secondary)
        super.init()
        cursor = .pointingHand
        for w in [bg, box, boxFill, checkIcon, minusBar, titleLabel, countPill, countLabel] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
    }

    private func updateText() {
        countLabel.string = "\(count)"
        setNeedsLayout()
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        cursor = isEnabled ? .pointingHand : .arrow
        opacity = isEnabled ? 1.0 : 0.42
        let palette = ChillPalette.of(theme)
        bg.frame = bounds
        bg.cornerRadius = 5
        bg.color = hovered ? palette.hover : .zero

        let boxRect = CGRect(x: 8, y: ((bounds.height - 15) / 2).rounded(), width: 15, height: 15)
        let active = count > 0 && (allSelected || someSelected)
        box.frame = boxRect
        box.cornerRadius = 4
        box.color = active ? palette.accent : palette.border
        boxFill.frame = boxRect.insetBy(dx: 1, dy: 1)
        boxFill.cornerRadius = 3
        boxFill.color = active ? palette.accent : palette.island

        if count > 0 && allSelected {
            checkIcon.color = palette.onAccent
            checkIcon.frame = CGRect(x: boxRect.minX + 2.5, y: boxRect.minY + 2.5, width: 10, height: 10)
            checkIcon.layout()
            minusBar.frame = .zero
        } else if count > 0 && someSelected {
            checkIcon.frame = .zero
            minusBar.color = palette.onAccent
            minusBar.frame = CGRect(x: boxRect.minX + 3, y: boxRect.midY - 0.75, width: 9, height: 1.5)
        } else {
            checkIcon.frame = .zero
            minusBar.frame = .zero
        }

        titleLabel.color = palette.textHeading
        let titleW = titleLabel.layoutSize(CGSize(width: 120, height: bounds.height)).width
        titleLabel.frame = CGRect(x: 31, y: 0, width: titleW, height: bounds.height)
        titleLabel.layout()

        let countW = countLabel.layoutSize(CGSize(width: 40, height: 18)).width
        let pillW = max(20, countW + 10)
        let pillRect = CGRect(x: 31 + titleW + 8, y: ((bounds.height - 18) / 2).rounded(), width: pillW, height: 18)
        countPill.frame = pillRect
        countPill.cornerRadius = 9
        countPill.color = palette.islandAlt
        countLabel.frame = CGRect(x: pillRect.minX + ((pillW - countW) / 2).rounded(), y: pillRect.minY,
                                  width: countW, height: 18)
        countLabel.layout()
    }

    override var wantsHover: Bool { count > 0 }
    override func hoverBegan() { if count > 0 { hovered = true } }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { count > 0 }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if count > 0 && bounds.contains(localPoint) { onToggleAll() }
        return count > 0
    }
}

/// JetBrains New UI Commit tool window: grouped changed files with file-type icons,
/// status badges, framed commit message editor, and primary Commit action.
final class CommitPane: Widget {
    var onOpenDiff: (String) -> Void = { _ in }
    var onCommit: (String, [String]) -> Void = { _, _ in }
    var onRefresh: () -> Void = {}

    let messageField: TextField
    private let renderer: TextRenderer
    private let title: Label
    private let refresh: IconButton
    private let groupHeader: CommitGroupHeader
    private let list: VirtualListWidget
    private let emptyIcon = AssetIcon(.status("inspection-ok"), size: 18, fallbackSymbol: .check)
    private let emptyLabel: Label
    private let divider = Surface(.divider)
    private let messageBorder = RectangleWidget()
    private let messageBg = RectangleWidget()
    private let commitButton: PrimaryButton
    private let hintLabel: Label
    private var changes: [GitFileStatus] = []
    private var excluded: Set<String> = []
    private var isRepository = false
    private var messageFocused = false

    init(renderer: TextRenderer) {
        self.renderer = renderer
        title = Label(renderer, "Commit", size: 13, role: .primary)
        refresh = IconButton(.refresh, side: 24, iconSize: 14, accessibility: "Refresh changes") {}
        groupHeader = CommitGroupHeader(renderer: renderer) {}
        list = VirtualListWidget(itemCount: 0, rowHeight: 26, rowSpacing: 1) { _ in Widget() }
        emptyLabel = Label(renderer, "", size: 12, role: .muted)
        messageField = TextField(textRenderer: renderer, placeholder: "Commit message…")
        commitButton = PrimaryButton(renderer, title: "Commit") {}
        hintLabel = Label(renderer, "Click file for diff", size: 11, role: .muted)
        super.init()
        clipsToBounds = true
        messageField.isMultiline = true
        messageField.showsBackground = false
        messageField.fontSize = 13
        messageField.onFocusChange = { [weak self] focused in
            guard let self else { return }
            self.messageFocused = focused
            self.setNeedsLayout()
        }
        emptyIcon.isHitTestVisible = false
        emptyLabel.isHitTestVisible = false
        messageBorder.isHitTestVisible = false
        messageBg.isHitTestVisible = false
        hintLabel.isHitTestVisible = false
        for w in [title, refresh, groupHeader, list, emptyIcon, emptyLabel, divider,
                  messageBorder, messageBg, messageField, commitButton, hintLabel] as [Widget] {
            addChild(w)
        }
        refresh.onPress = { [weak self] in self?.onRefresh() }
        groupHeader.onToggleAll = { [weak self] in self?.toggleAll() }
        commitButton.onPress = { [weak self] in
            guard let self else { return }
            self.onCommit(self.messageField.text, self.selectedPaths)
        }
        update(nil)
    }

    var selectedPaths: [String] { changes.map(\.path).filter { !excluded.contains($0) } }

    /// nil: the folder is not in a Git repository.
    func update(_ changes: [GitFileStatus]?) {
        isRepository = changes != nil
        self.changes = changes ?? []
        excluded = excluded.filter { path in self.changes.contains { $0.path == path } }
        emptyLabel.string = isRepository ? "Working tree is clean" : "Not a Git repository"
        emptyLabel.opacity = self.changes.isEmpty ? 1 : 0
        emptyIcon.opacity = (isRepository && self.changes.isEmpty) ? 1 : 0

        let selCount = selectedPaths.count
        groupHeader.count = self.changes.count
        groupHeader.allSelected = !self.changes.isEmpty && selCount == self.changes.count
        groupHeader.someSelected = selCount > 0 && selCount < self.changes.count

        updateButton()
        list.reloadData(itemCount: self.changes.count) { [weak self] index in
            guard let self, self.changes.indices.contains(index) else { return Widget() }
            let change = self.changes[index]
            return CommitFileRow(renderer: self.renderer, change: change, isIncluded: !self.excluded.contains(change.path),
                                 onToggle: { [weak self] in self?.toggle(change.path) },
                                 onOpen: { [weak self] in self?.onOpenDiff(change.path) })
        }
        setNeedsLayout()
    }

    func clearMessage() { messageField.text = "" }

    private func toggle(_ path: String) {
        if !excluded.insert(path).inserted { excluded.remove(path) }
        update(isRepository ? changes : nil)
    }

    private func toggleAll() {
        if selectedPaths.count == changes.count {
            excluded = Set(changes.map(\.path))
        } else {
            excluded.removeAll()
        }
        update(isRepository ? changes : nil)
    }

    private func updateButton() {
        let count = selectedPaths.count
        commitButton.title = count == 0 ? "Commit" : "Commit \(count) file\(count == 1 ? "" : "s")"
        commitButton.isEnabled = isRepository && count > 0
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let header: CGFloat = 38
        let titleSize = title.layoutSize(CGSize(width: 200, height: header))
        title.frame = CGRect(x: 12, y: 0, width: titleSize.width, height: header)
        title.layout()
        refresh.frame = CGRect(x: bounds.width - 34, y: 7, width: 24, height: 24)
        refresh.layout()

        let groupH: CGFloat = changes.isEmpty ? 0 : 28
        if groupH > 0 {
            groupHeader.frame = CGRect(x: 6, y: header, width: max(0, bounds.width - 12), height: groupH)
            groupHeader.layout()
        } else {
            groupHeader.frame = .zero
        }

        let footer: CGFloat = 148
        let listTop = header + groupH + (groupH > 0 ? 2 : 0)
        let listHeight = max(0, bounds.height - listTop - footer)
        list.frame = CGRect(x: 6, y: listTop, width: max(0, bounds.width - 12), height: listHeight)
        list.layout()

        if changes.isEmpty {
            let iconW: CGFloat = isRepository ? 24 : 0
            emptyIcon.frame = isRepository ? CGRect(x: 14, y: header + 9, width: 16, height: 16) : .zero
            emptyIcon.layout()
            emptyLabel.frame = CGRect(x: 14 + iconW, y: header + 7, width: max(0, bounds.width - 28 - iconW), height: 20)
            emptyLabel.layout()
        } else {
            emptyIcon.frame = .zero
            emptyLabel.frame = .zero
        }

        let footerTop = listTop + listHeight
        divider.frame = CGRect(x: 0, y: footerTop, width: bounds.width, height: 1)
        divider.layout()

        // Framed commit message editor (JetBrains New UI style: clean island surface, accent border on focus)
        let msgCard = CGRect(x: 10, y: footerTop + 10, width: max(0, bounds.width - 20), height: 84)
        let borderThickness: CGFloat = messageFocused ? 1.5 : 1.0
        messageBorder.frame = msgCard
        messageBorder.cornerRadius = 6
        messageBorder.color = messageFocused ? palette.accent : palette.border
        messageBg.frame = msgCard.insetBy(dx: borderThickness, dy: borderThickness)
        messageBg.cornerRadius = 5
        messageBg.color = palette.island
        messageField.frame = msgCard.insetBy(dx: 2, dy: 2)
        messageField.layout()

        let buttonY = footerTop + 104
        let buttonSize = commitButton.sizeThatFits(.zero)
        commitButton.frame = CGRect(x: 10, y: buttonY, width: buttonSize.width, height: 30)
        commitButton.layout()

        let hintW = hintLabel.layoutSize(CGSize(width: 140, height: 20)).width
        let hintX = max(commitButton.frame.maxX + 10, bounds.width - 12 - hintW)
        if hintX + hintW <= bounds.width - 8 && bounds.width - commitButton.frame.maxX > hintW + 18 {
            hintLabel.frame = CGRect(x: hintX, y: buttonY + 5, width: hintW, height: 20)
            hintLabel.layout()
        } else {
            hintLabel.frame = .zero
        }
    }
}

private final class CommitFileRow: Widget {
    private let change: GitFileStatus
    private let fileName: String
    private let isIncluded: Bool
    private let onToggle: () -> Void
    private let onOpen: () -> Void
    private let background = RectangleWidget()
    private let box = RectangleWidget()
    private let boxFill = RectangleWidget()
    private let check = AssetIcon(.glyph("check"), size: 10, fallbackSymbol: .check)
    private let fileIcon: AssetIcon
    private let name: Label
    private let folder: Label
    private let statusBadge: TextWidget
    private var hovered = false { didSet { setNeedsLayout() } }

    init(renderer: TextRenderer, change: GitFileStatus, isIncluded: Bool,
         onToggle: @escaping () -> Void, onOpen: @escaping () -> Void) {
        self.change = change
        self.isIncluded = isIncluded
        self.onToggle = onToggle
        self.onOpen = onOpen
        let parts = change.path.split(separator: "/")
        fileName = String(parts.last ?? "")
        fileIcon = AssetIcon(.file(fileName), size: 16, fallbackSymbol: .file)
        name = Label(renderer, fileName, size: 13, role: .primary)
        folder = Label(renderer, parts.dropLast().joined(separator: "/"), size: 11, role: .muted)
        let boldRenderer = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        statusBadge = TextWidget(textRenderer: boldRenderer)
        statusBadge.string = change.kind.shortBadge
        statusBadge.fontSize = 11
        super.init()
        cursor = .pointingHand
        accessibilityLabel = change.path
        for w in [background, box, boxFill, check, fileIcon, name, folder, statusBadge] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        cursor = isEnabled ? .pointingHand : .arrow
        opacity = isEnabled ? 1.0 : 0.42
        let palette = ChillPalette.of(theme)
        let statusColor = palette.gitColor(change.kind)
        background.frame = bounds
        background.cornerRadius = 5
        background.color = hovered ? palette.hover : .zero

        let boxRect = CGRect(x: 10, y: ((bounds.height - 15) / 2).rounded(), width: 15, height: 15)
        box.frame = boxRect
        box.cornerRadius = 4
        box.color = isIncluded ? palette.accent : palette.border
        boxFill.frame = boxRect.insetBy(dx: 1, dy: 1)
        boxFill.cornerRadius = 3
        boxFill.color = isIncluded ? palette.accent : palette.island
        check.color = palette.onAccent
        check.frame = isIncluded ? CGRect(x: boxRect.minX + 2.5, y: boxRect.minY + 2.5, width: 10, height: 10) : .zero
        check.layout()

        fileIcon.frame = CGRect(x: 32, y: ((bounds.height - 16) / 2).rounded(), width: 16, height: 16)
        fileIcon.layout()

        let badgeW: CGFloat = 18
        statusBadge.color = statusColor
        let bSize = statusBadge.layoutSize(CGSize(width: badgeW, height: bounds.height))
        statusBadge.frame = CGRect(x: bounds.width - 8 - bSize.width, y: 0, width: bSize.width, height: bounds.height)
        statusBadge.layout()

        let rightLimit = bounds.width - 20 - bSize.width
        name.spans = [TextSpan(fileName, color: statusColor)]
        let nameSize = name.layoutSize(CGSize(width: max(0, rightLimit - 54), height: bounds.height))
        name.frame = CGRect(x: 54, y: 0, width: min(nameSize.width, max(0, rightLimit - 54)), height: bounds.height)
        name.layout()

        let folderX = name.frame.maxX + 6
        let folderW = max(0, rightLimit - folderX)
        if folderW > 24 {
            folder.frame = CGRect(x: folderX, y: 0, width: folderW, height: bounds.height)
            folder.layout()
        } else {
            folder.frame = .zero
        }
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        guard bounds.contains(localPoint) else { return true }
        if localPoint.x < 30 { onToggle() } else { onOpen() }
        return true
    }
}
