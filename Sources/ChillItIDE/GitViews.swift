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
    override var hoverHintText: String? { HoverHint.of(hoverHint) ?? (accessibilityLabel == title ? nil : HoverHint.of(accessibilityLabel)) }
    /// `.primary`: accent fill with semibold white text, one per group.
    /// `.secondary`: island fill with a 1 px border, for the other actions next to it.
    enum Style { case primary, secondary }

    var title: String {
        didSet {
            label.string = title
            if accessibilityLabel == oldValue { accessibilityLabel = title }
            setNeedsLayout()
        }
    }
    var onPress: () -> Void
    let style: Style
    private let border = RectangleWidget()
    private let background = RectangleWidget()
    private let label: Label
    /// Optional glyph before the title, tinted like the text.
    private let icon: AssetIcon?
    private var hovered = false { didSet { if hovered != oldValue { requestAnimationTick() } } }
    private var pressed = false { didSet { setNeedsLayout() } }
    private var hoverAmount: Float = 0

    init(_ renderer: TextRenderer, title: String, style: Style = .primary, icon glyph: String? = nil,
         onPress: @escaping () -> Void) {
        self.title = title
        self.onPress = onPress
        self.style = style
        // Semibold white on the accent reads as a button, not as a highlighted label.
        let font = style == .primary ? FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer : renderer
        label = Label(font, title, size: 13, role: .primary)
        icon = glyph.map { AssetIcon(.glyph($0), size: 16) }
        super.init()
        cursor = .pointingHand
        accessibilityLabel = title
        border.isHitTestVisible = false
        background.isHitTestVisible = false
        label.isHitTestVisible = false
        addChild(border)
        addChild(background)
        addChild(label)
        if let icon { addChild(icon) }
    }

    private var iconSpace: CGFloat { icon == nil ? 0 : 22 }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        // The title itself: the label holds a cut one after a layout without room, such as while the button was hidden.
        CGSize(width: max(84, min(300, label.width(of: title)) + 28 + iconSpace), height: 28)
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
        let darken: Float = pressed ? 0.18 : (0.10 * hoverAmount)
        switch style {
        case .primary:
            border.frame = .zero
            background.frame = bounds
            background.cornerRadius = 6
            let fill = palette.accent
            background.color = SIMD4(fill.x * (1 - darken), fill.y * (1 - darken), fill.z * (1 - darken), fill.w)
            label.spans = [TextSpan(title, color: palette.onAccent)]
        case .secondary:
            border.frame = bounds
            border.cornerRadius = 6
            border.color = palette.pressed
            background.frame = bounds.insetBy(dx: 1, dy: 1)
            background.cornerRadius = 5
            background.color = pressed ? palette.pressed : (hoverAmount > 0.5 ? palette.hover : palette.island)
            label.spans = [TextSpan(title, color: palette.text)]
        }
        // A narrow row of buttons cuts the title instead of drawing over the next one.
        let room = max(1, bounds.width - 12 - iconSpace)
        if label.width(of: title) > room, let color = label.spans.first?.color {
            label.setString(title, truncatingTo: room)
            label.spans = [TextSpan(label.string, color: color)]
        }
        let size = label.layoutSize(bounds.size)
        // Icon and title are centred together.
        let left = ((bounds.width - size.width - iconSpace) / 2).rounded()
        if let icon {
            icon.color = style == .primary ? palette.onAccent : palette.text
            icon.frame = CGRect(x: left, y: ((bounds.height - 16) / 2).rounded(), width: 16, height: 16)
            icon.layout()
        }
        label.frame = CGRect(x: left + iconSpace, y: 0, width: size.width, height: bounds.height)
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

/// Small modal or context-menu-style popover asking for one line of text.
final class TextPromptOverlay: Widget {
    let field: TextField
    private let onSubmit: (String) -> Void
    private let onDismiss: () -> Void
    private let anchor: CGPoint?
    private let submitButton: IconButton?
    private let scrim = RectangleWidget()
    private let shadow = ShadowWidget()
    private let borderRect = RectangleWidget()
    private let cardBg = RectangleWidget()
    private let inputBorder = RectangleWidget()
    private let inputBg = RectangleWidget()
    private let title: Label
    private let hint: Label
    private let titleText: String
    private var appearProgress: Float = 0

    init(renderer: TextRenderer, title: String, placeholder: String, hint: String, allowsEmpty: Bool = false,
         anchor: CGPoint? = nil, submitIcon: IconSymbol? = nil,
         onSubmit: @escaping (String) -> Void, onDismiss: @escaping () -> Void) {
        let isPopover = anchor != nil
        field = TextField(textRenderer: renderer, placeholder: placeholder)
        self.titleText = title
        self.title = Label(renderer, title, size: isPopover ? 11.5 : 14, role: isPopover ? .secondary : .primary)
        self.hint = Label(renderer, hint, size: isPopover ? 10.5 : 12, role: .muted)
        self.anchor = anchor
        self.submitButton = submitIcon.map {
            IconButton($0, glyph: $0 == .play ? "run" : nil, side: isPopover ? 26 : 32, iconSize: isPopover ? 12 : 14, accessibility: title) {}
        }
        self.onSubmit = onSubmit
        self.onDismiss = onDismiss
        super.init()
        if !isPopover { _ = self.title.font(.custom("semibold")) }
        field.fontSize = isPopover ? 12 : 13
        field.showsBackground = !isPopover
        if isPopover {
            opacity = 0
            requestAnimationTick()
        } else {
            appearProgress = 1
        }
        for w in [scrim, borderRect, cardBg, inputBorder, inputBg, self.title, self.hint] as [Widget] { w.isHitTestVisible = false }
        for w in [scrim, shadow, borderRect, cardBg, inputBorder, inputBg, self.title, field, self.hint] as [Widget] { addChild(w) }
        if let submitButton { addChild(submitButton) }
        let submit = { [weak self] in
            guard let self else { return }
            let trimmed = self.field.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard allowsEmpty || !trimmed.isEmpty else { return }
            self.onSubmit(trimmed)
        }
        field.onSubmit = { _ in submit() }
        submitButton?.onPress = submit
    }

    /// One line per line of the hint.
    private var hintHeight: CGFloat { 4 + 16 * CGFloat(min(6, max(1, hint.string.split(separator: "\n").count))) }

    private var cardFrame: CGRect {
        if let anchor {
            let width = min(350, max(250, bounds.width - 24))
            let height: CGFloat = 72
            let x = min(max(8, anchor.x), max(8, bounds.width - width - 8))
            let y = min(max(8, anchor.y), max(8, bounds.height - height - 8))
            return CGRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
        }
        let width = min(420, max(280, bounds.width - 48))
        return CGRect(x: ((bounds.width - width) / 2).rounded(), y: 90, width: width, height: 116 + hintHeight - 20)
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
        let isPopover = anchor != nil
        scrim.frame = bounds
        scrim.color = isPopover ? .zero : palette.scrim
        let card = cardFrame
        let radius: Float = isPopover ? 8 : 10
        shadow.frame = card
        shadow.cornerRadius = radius
        shadow.blurRadius = isPopover ? 18 : 20
        shadow.offsetY = 6
        shadow.color = SIMD4(0, 0, 0, isDark ? 0.42 : 0.16)
        borderRect.frame = card
        borderRect.cornerRadius = radius
        borderRect.color = palette.border
        cardBg.frame = card.insetBy(dx: 1, dy: 1)
        cardBg.cornerRadius = radius - 1
        cardBg.color = palette.overlay

        if isPopover {
            let pad: CGFloat = 10
            let hintW = hint.string.isEmpty ? 0 : min(110, ceil(hint.width(of: hint.string)) + 4)
            let titleW = max(40, card.width - pad * 2 - (hintW > 0 ? hintW + 8 : 0))
            title.setString(titleText, truncatingTo: titleW)
            title.frame = CGRect(x: card.minX + pad, y: card.minY + 7, width: titleW, height: 18)
            title.layout()
            if hintW > 0 {
                hint.frame = CGRect(x: card.maxX - pad - hintW, y: card.minY + 7, width: hintW, height: 18)
                hint.layout()
            } else {
                hint.frame = .zero
            }
            let inputRect = CGRect(x: card.minX + pad, y: card.minY + 30, width: card.width - pad * 2, height: 32)
            inputBorder.frame = inputRect
            inputBorder.cornerRadius = 6
            inputBorder.color = palette.border
            inputBg.frame = inputRect.insetBy(dx: 1, dy: 1)
            inputBg.cornerRadius = 5
            inputBg.color = palette.islandAlt
            let btnSpace: CGFloat = submitButton == nil ? 4 : 32
            field.frame = CGRect(x: inputRect.minX + 4, y: inputRect.minY + 1, width: max(40, inputRect.width - 4 - btnSpace), height: inputRect.height - 2)
            field.layout()
            if let submitButton {
                submitButton.frame = CGRect(x: inputRect.maxX - 3 - 26, y: inputRect.minY + 3, width: 26, height: 26)
                submitButton.layout()
            }
        } else {
            inputBorder.frame = .zero
            inputBg.frame = .zero
            title.frame = CGRect(x: card.minX + 18, y: card.minY + 14, width: card.width - 36, height: 22)
            title.layout()
            let btnSpace: CGFloat = submitButton == nil ? 0 : 38
            field.frame = CGRect(x: card.minX + 18, y: card.minY + 44, width: max(40, card.width - 36 - btnSpace), height: 32)
            field.layout()
            if let submitButton {
                submitButton.frame = CGRect(x: card.maxX - 18 - 32, y: card.minY + 44, width: 32, height: 32)
                submitButton.layout()
            }
            hint.frame = CGRect(x: card.minX + 18, y: card.minY + 84, width: card.width - 36, height: hintHeight)
            hint.layout()
        }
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
        self.titleLabel.string = L("Changes")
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
    /// Right click on a changed file (window coordinates).
    var onFileMenu: (GitFileStatus, CGPoint) -> Void = { _, _ in }
    var onCommit: (String, [String]) -> Void = { _, _ in }
    var onCommitAndPush: (String, [String]) -> Void = { _, _ in }
    var onInitRepository: () -> Void = {}
    /// The selected files and where the menu opens.
    var onStashMenu: ([String], CGPoint) -> Void = { _, _ in }
    /// The last commit is changed instead of adding one: its message is asked for when it is switched on.
    var onAmend: (Bool) -> Void = { _ in }
    private(set) var isAmending = false
    private let amendToggle: TextToggle
    private let stashButton: IconButton
    private var draft = ""

    func setAmending(_ on: Bool, message: String = "") {
        guard on != isAmending || on else { return }
        if on, !isAmending { draft = messageField.text }
        isAmending = on
        amendToggle.isOn = on
        messageField.text = on && !message.isEmpty && draft.isEmpty ? message : on ? messageField.text : draft
        if !on { draft = "" }
        updateButton()
        setNeedsLayout()
    }
    /// Write the message with AI (or stop): the text typed so far and the selected files.
    var onWriteMessage: (String, [String]) -> Void = { _, _ in }
    var isWriting = false {
        didSet {
            guard isWriting != oldValue else { return }
            writeButton.setGlyph(isWriting ? "stop" : "bulb")
            writeButton.accessibilityLabel = isWriting ? L("Stop") : L("Write with AI")
            messageField.isEnabled = !isWriting
            updateButton()
            setNeedsLayout()
        }
    }
    var onRefresh: () -> Void = {}
    /// Shown while a merge, rebase, cherry-pick or revert waits.
    let operationCard: GitOperationCard

    let messageField: TextField
    private let renderer: TextRenderer
    private let title: Label
    private let refresh: IconButton
    private let groupHeader: CommitGroupHeader
    private let list: VirtualListWidget
    private let emptyIcon = AssetIcon(.status("inspection-ok"), size: 18, fallbackSymbol: .check)
    private let emptyLabel: Label
    private let initRepoButton: PrimaryButton
    private let divider = Surface(.divider)
    private let messageBorder = RectangleWidget()
    private let messageBg = RectangleWidget()
    private let commitButton: PrimaryButton
    private let commitAndPushButton: TextButton
    private let writeButton: IconButton
    private let hintLabel: Label
    private var changes: [GitFileStatus] = []
    private var excluded: Set<String> = []
    private var isRepository = false
    private var messageFocused = false
    /// The task of the checked-out branch: its number is added to the message.
    var taskID: Int? {
        didSet { if taskID != oldValue { hintLabel.string = taskID.map { L("Adds #\($0)") } ?? L("Click file for diff") } }
    }

    init(renderer: TextRenderer) {
        self.renderer = renderer
        title = Label(renderer, L("Commit"), size: 13, role: .primary)
        refresh = IconButton(.refresh, side: 24, iconSize: 14, accessibility: L("Refresh changes")) {}
        operationCard = GitOperationCard(renderer: renderer)
        groupHeader = CommitGroupHeader(renderer: renderer) {}
        amendToggle = TextToggle(renderer, L("Amend"), accessibility: L("Change the last commit instead of adding one"), isOn: false) { _ in }
        stashButton = IconButton(.folder, glyph: "stash", side: 24, iconSize: 16, accessibility: L("Stash")) {}
        list = VirtualListWidget(itemCount: 0, rowHeight: 26, rowSpacing: 1) { _ in Widget() }
        emptyLabel = Label(renderer, "", size: 12, role: .muted)
        initRepoButton = PrimaryButton(renderer, title: L("Initialize Git Repository")) {}
        messageField = TextField(textRenderer: renderer, placeholder: L("Commit message…"))
        commitButton = PrimaryButton(renderer, title: L("Commit")) {}
        commitAndPushButton = TextButton(renderer, L("Commit & Push")) {}
        writeButton = IconButton(.code, glyph: "bulb", accessibility: L("Write with AI")) {}
        hintLabel = Label(renderer, L("Click file for diff"), size: 11, role: .muted)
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
        for w in [title, refresh, operationCard, groupHeader, list, emptyIcon, emptyLabel, initRepoButton, divider,
                  messageBorder, messageBg, messageField, commitButton, commitAndPushButton, writeButton, hintLabel,
                  amendToggle, stashButton] as [Widget] {
            addChild(w)
        }
        amendToggle.onChange = { [weak self] in self?.onAmend($0) }
        stashButton.onPress = { [weak self] in
            guard let self else { return }
            let frame = stashButton.absoluteFrame
            onStashMenu(selectedPaths, CGPoint(x: frame.minX, y: frame.maxY + 4))
        }
        refresh.onPress = { [weak self] in self?.onRefresh() }
        initRepoButton.onPress = { [weak self] in self?.onInitRepository() }
        groupHeader.onToggleAll = { [weak self] in self?.toggleAll() }
        commitButton.onPress = { [weak self] in
            guard let self else { return }
            self.onCommit(self.messageField.text, self.selectedPaths)
        }
        writeButton.onPress = { [weak self] in
            guard let self else { return }
            self.onWriteMessage(self.messageField.text, self.selectedPaths)
        }
        commitAndPushButton.onPress = { [weak self] in
            guard let self else { return }
            self.onCommitAndPush(self.messageField.text, self.selectedPaths)
        }
        update(nil)
    }

    var selectedPaths: [String] { changes.map(\.path).filter { !excluded.contains($0) } }

    /// nil: the folder is not in a Git repository.
    func update(_ changes: [GitFileStatus]?, operation: GitOperation?) {
        operationCard.update(operation, conflicts: changes?.count { $0.kind == .conflicted } ?? 0)
        update(changes)
    }

    private func update(_ changes: [GitFileStatus]?) {
        isRepository = changes != nil
        self.changes = changes ?? []
        excluded = excluded.filter { path in self.changes.contains { $0.path == path } }
        emptyLabel.string = isRepository ? L("Working tree is clean") : L("Not a Git repository")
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
            let row = CommitFileRow(renderer: self.renderer, change: change, isIncluded: !self.excluded.contains(change.path),
                                    onToggle: { [weak self] in self?.toggle(change.path) },
                                    onOpen: { [weak self] in self?.onOpenDiff(change.path) })
            row.onContextMenu = { [weak self] point in self?.onFileMenu(change, point) }
            return row
        }
        setNeedsLayout()
    }

    func clearMessage() {
        draft = ""
        if isAmending { setAmending(false) }
        messageField.text = ""
    }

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
        commitButton.title = isAmending ? L("Amend Commit") : count == 0 ? L("Commit") : L("Commit \(count) file\(count == 1 ? "" : "s")")
        commitButton.isEnabled = isRepository && (count > 0 || isAmending) && !isWriting
        commitAndPushButton.isEnabled = commitButton.isEnabled && !isAmending
        writeButton.isEnabled = isRepository && count > 0
        writeButton.opacity = writeButton.isEnabled ? 1.0 : 0.42
        commitAndPushButton.opacity = commitAndPushButton.isEnabled ? 1.0 : 0.42
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let titleHeight: CGFloat = 38
        let titleSize = title.layoutSize(CGSize(width: 200, height: titleHeight))
        title.frame = CGRect(x: 12, y: 0, width: titleSize.width, height: titleHeight)
        title.layout()
        refresh.frame = CGRect(x: bounds.width - 34, y: 7, width: 24, height: 24)
        refresh.layout()
        stashButton.frame = isRepository ? CGRect(x: bounds.width - 62, y: 7, width: 24, height: 24) : .zero
        stashButton.layout()
        let cardWidth = max(0, bounds.width - 20), cardHeight = operationCard.preferredHeight(forWidth: cardWidth)
        operationCard.frame = CGRect(x: 10, y: titleHeight, width: cardWidth, height: cardHeight)
        operationCard.layout()
        let header = titleHeight + (cardHeight > 0 ? cardHeight + 8 : 0)

        let groupH: CGFloat = changes.isEmpty ? 0 : 28
        if groupH > 0 {
            groupHeader.frame = CGRect(x: 6, y: header, width: max(0, bounds.width - 12), height: groupH)
            groupHeader.layout()
        } else {
            groupHeader.frame = .zero
        }

        let footer: CGFloat = 178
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
            if !isRepository {
                let initSize = initRepoButton.sizeThatFits(.zero)
                let initW = min(max(0, bounds.width - 24), initSize.width)
                initRepoButton.frame = CGRect(x: 12, y: header + 34, width: initW, height: 30)
                initRepoButton.layout()
            } else {
                initRepoButton.frame = .zero
            }
        } else {
            emptyIcon.frame = .zero
            emptyLabel.frame = .zero
            initRepoButton.frame = .zero
        }

        let footerTop = listTop + listHeight
        divider.frame = CGRect(x: 0, y: footerTop, width: bounds.width, height: 1)
        divider.layout()

        // Framed commit message editor (JetBrains New UI style: clean island surface, accent border on focus)
        let amendSize = amendToggle.sizeThatFits(CGSize(width: bounds.width, height: 22))
        amendToggle.frame = isRepository ? CGRect(x: 10, y: footerTop + 9, width: amendSize.width, height: 22) : .zero
        amendToggle.layout()
        let msgCard = CGRect(x: 10, y: footerTop + 40, width: max(0, bounds.width - 20), height: 84)
        let borderThickness: CGFloat = messageFocused ? 1.5 : 1.0
        messageBorder.frame = msgCard
        messageBorder.cornerRadius = 6
        messageBorder.color = messageFocused ? palette.accent : palette.border
        messageBg.frame = msgCard.insetBy(dx: borderThickness, dy: borderThickness)
        messageBg.cornerRadius = 5
        messageBg.color = palette.island
        messageField.frame = msgCard.insetBy(dx: 2, dy: 2)
        messageField.layout()

        let buttonY = footerTop + 134
        let buttonSize = commitButton.sizeThatFits(.zero)
        commitButton.frame = CGRect(x: 10, y: buttonY, width: buttonSize.width, height: 28)
        commitButton.layout()

        let pushSize = commitAndPushButton.sizeThatFits(.zero)
        let pushX = commitButton.frame.maxX + 8
        let writeSide: CGFloat = 28
        if pushX + pushSize.width + 6 + writeSide <= bounds.width - 10 {
            commitAndPushButton.frame = CGRect(x: pushX, y: buttonY, width: pushSize.width, height: 28)
            commitAndPushButton.layout()
        } else {
            commitAndPushButton.frame = .zero
        }

        let lastButton = commitAndPushButton.frame.isEmpty ? commitButton : commitAndPushButton
        writeButton.frame = CGRect(x: lastButton.frame.maxX + 6, y: buttonY, width: writeSide, height: writeSide)
        writeButton.layout()
        let afterButtons = writeButton.frame.maxX
        let hintW = hintLabel.layoutSize(CGSize(width: 140, height: 20)).width
        let hintX = max(afterButtons + 10, bounds.width - 12 - hintW)
        if hintX + hintW <= bounds.width - 8 && bounds.width - afterButtons > hintW + 18 {
            hintLabel.frame = CGRect(x: hintX, y: buttonY + 4, width: hintW, height: 20)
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
    /// Right click, with the point in window coordinates.
    var onContextMenu: (CGPoint) -> Void = { _ in }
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
        name.setString(fileName, truncatingTo: max(1, rightLimit - 54))
        name.spans = [TextSpan(name.string, color: statusColor)]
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
    override func pointerDown(_ event: PointerEvent) -> Bool {
        if event.button == .secondary {
            let origin = absoluteFrame.origin
            onContextMenu(CGPoint(x: origin.x + event.position.x, y: origin.y + event.position.y))
            return true
        }
        return super.pointerDown(event)
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        guard bounds.contains(localPoint) else { return true }
        if localPoint.x < 30 { onToggle() } else { onOpen() }
        return true
    }
}

final class GitLogPane: Widget {
    /// Right click on a commit, in window coordinates.
    var onCommitMenu: (GitCommit, CGPoint) -> Void = { _, _ in }
    var onCollapse: () -> Void = {}
    /// Request id, branch ref, message search, file path filter, page offset.
    var onHistory: (UUID, String?, String, String?, Int) -> Void = { _, _, _, _, _ in }
    var onFiles: (URL, UUID, GitCommit) -> Void = { _, _, _ in }
    var onDiff: (URL, UUID, GitCommit, GitCommitFile?) -> Void = { _, _, _, _ in }

    private let renderer: TextRenderer
    private let title: Label
    private let status: Label
    private let search: TextField
    private let refresh = IconButton(.refresh, side: 24, iconSize: 14, accessibility: L("Refresh Git history")) {}
    private let collapse = IconButton(.minus, side: 24, iconSize: 14, accessibility: L("Hide Git history")) {}
    private let commitsList = VirtualListWidget(itemCount: 0, rowHeight: 44, rowSpacing: 0) { _ in Widget() }
    private let filesList = VirtualListWidget(itemCount: 0, rowHeight: 28) { _ in Widget() }
    private let headerDivider = Surface(.divider)
    private let filesDivider = Surface(.divider)
    private let previewDivider = Surface(.divider)
    private let preview: CodeEditorWidget
    private var branchPicker: Picker?
    private var branches: [String] = []
    private var branch: String?
    private var query = ""
    /// Shows only commits that touched this repository-relative path.
    private var pathFilter: String?
    private let pathChip: Label
    private let clearPath = IconButton(.close, side: 24, iconSize: 12, accessibility: L("Show history of all files")) {}
    private var root: URL?
    private var hasWorkspace = false
    private var commits: [GitCommit] = []
    private var graph = GitHistoryGraph(commits: [], continuesPastPage: false)
    private var nextOffset: Int?
    private var selectedCommit: GitCommit?
    private var files: [GitCommitFile] = []
    // Row 0 opens commit details and row 1 opens the full patch.
    private var selectedFileRow = 0
    private var filesLoaded = false
    private var historyRequest: UUID?
    private var detailsRequest: UUID?

    init(renderer: TextRenderer) {
        self.renderer = renderer
        title = Label(renderer, L("Git Log"), size: 13)
        status = Label(renderer, L("Open a folder to view Git history"), size: 12, role: .muted)
        search = TextField(textRenderer: renderer, placeholder: L("Search messages · Enter"))
        pathChip = Label(renderer, "", size: 12, role: .accent)
        preview = CodeEditorWidget(textRenderer: renderer, text: "")
        super.init()
        clipsToBounds = true
        search.fontSize = 12
        search.isEnabled = false
        refresh.isEnabled = false
        preview.isEditable = false
        preview.showIndentGuides = false
        preview.rightMarginColumn = nil
        preview.separatesGutter = false
        preview.backgroundCornerRadius = 0
        preview.gutterWidth = 38
        preview.fontSize = 12
        preview.lineHeight = 18
        preview.wrapsLines = true
        for widget in [title, status, search, pathChip, clearPath, refresh, collapse, commitsList, filesList, preview,
                       headerDivider, filesDivider, previewDivider] as [Widget] {
            addChild(widget)
        }
        clearPath.onPress = { [weak self] in
            self?.pathFilter = nil
            self?.reload()
        }
        refresh.onPress = { [weak self] in self?.reload() }
        collapse.onPress = { [weak self] in self?.onCollapse() }
        search.onSubmit = { [weak self] _ in self?.reload() }
        updateBranches([], selected: nil)
    }

    func setWorkspaceAvailable(_ available: Bool) {
        hasWorkspace = available
        pathFilter = nil
        search.text = ""
        search.isEnabled = false
        refresh.isEnabled = available
        historyRequest = nil
        root = nil
        nextOffset = nil
        commits = []
        rebuildGraph()
        updateBranches([], selected: nil)
        selectCommit(nil)
        status.string = available ? "" : L("Open a folder to view Git history")
    }

    func reload() {
        guard hasWorkspace else { return }
        query = search.text.trimmingCharacters(in: .whitespacesAndNewlines)
        nextOffset = nil
        commits = []
        rebuildGraph()
        commitsList.contentOffset = .zero
        selectCommit(nil)
        requestHistory(offset: 0)
    }

    private func requestHistory(offset: Int) {
        let id = UUID()
        historyRequest = id
        status.string = L("Loading history…")
        updateCommits()
        onHistory(id, branch, query, pathFilter, offset)
    }

    /// History of one file or folder (repository-relative path).
    func showHistory(of path: String) {
        guard hasWorkspace else { return }
        pathFilter = path
        search.text = ""
        reload()
        setNeedsLayout()
    }

    func applyHistory(_ id: UUID, _ result: Result<WorkspaceIO.GitHistory?, any Error>) {
        guard historyRequest == id else { return }
        historyRequest = nil
        switch result {
        case .success(let history?):
            root = history.root
            search.isEnabled = true
            updateBranches(history.branches, selected: history.branch)
            if history.offset == 0 {
                commits = history.page.commits
                commitsList.contentOffset = .zero
            } else {
                let existing = Set(commits.map(\.hash))
                commits += history.page.commits.filter { !existing.contains($0.hash) }
            }
            nextOffset = history.page.hasMore ? history.offset + history.page.commits.count : nil
            rebuildGraph()
            if history.offset == 0 { selectCommit(commits.first) }
            status.string = commits.isEmpty ? (query.isEmpty ? L("No commits yet") : L("No matching commits")) : ""
        case .success(nil):
            setWorkspaceAvailable(true)
            status.string = L("No Git repository found")
        case .failure(let error):
            status.string = error.localizedDescription
        }
        updateCommits()
    }

    private func rebuildGraph() {
        graph = GitHistoryGraph(commits: commits, continuesPastPage: query.isEmpty && nextOffset != nil)
    }

    private func updateBranches(_ refs: [String], selected: String?) {
        let selectedIndex = selected.flatMap { refs.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        branch = selected
        guard refs != branches || branchPicker?.selectedIndex != selectedIndex else { return }
        branches = refs
        branchPicker?.removeFromParent()
        let names = refs.map { ref in
            if ref.hasPrefix("refs/heads/") { return String(ref.dropFirst("refs/heads/".count)) }
            return String(ref.dropFirst("refs/remotes/".count)) + " (remote)"
        }
        let picker = Picker(textRenderer: renderer, label: "", items: [L("All refs")] + names, selectedIndex: selectedIndex)
        picker.accessibilityLabel = L("Filter Git history by branch")
        picker.isEnabled = !refs.isEmpty
        picker.clipsToBounds = true
        picker.onChange = { [weak self, weak picker] index in
            guard let self, let picker, self.branchPicker === picker else { return }
            self.branch = index == 0 ? nil : self.branches[index - 1]
            self.reload()
        }
        branchPicker = picker
        addChild(picker)
        setNeedsLayout()
    }

    private func updateCommits() {
        let canLoadMore = nextOffset != nil && historyRequest == nil
        commitsList.reloadData(itemCount: commits.count + (canLoadMore ? 1 : 0)) { [weak self] index in
            guard let self else { return Widget() }
            if index == self.commits.count {
                return GitLogRow(renderer: self.renderer, title: L("Load older commits")) { [weak self] in
                    guard let self, let offset = self.nextOffset, self.historyRequest == nil else { return }
                    self.requestHistory(offset: offset)
                }
            }
            let commit = self.commits[index]
            let subtitle = ([String(commit.hash.prefix(8)), commit.author] + commit.refs).joined(separator: " · ")
            let graph = GitHistoryGraphRow(self.graph.rows[index], columnCount: self.graph.columnCount)
            let row = GitLogRow(renderer: self.renderer, title: commit.subject, subtitle: subtitle,
                                selected: commit.hash == self.selectedCommit?.hash, graph: graph) { [weak self] in
                self?.selectCommit(commit)
            }
            row.onContextMenu = { [weak self] in self?.onCommitMenu(commit, $0) }
            return row
        }
        setNeedsLayout()
    }

    private func selectCommit(_ commit: GitCommit?) {
        selectedCommit = commit
        detailsRequest = nil
        files = []
        filesLoaded = false
        selectedFileRow = 0
        filesList.contentOffset = .zero
        updateCommits()
        updateFiles()
        guard let commit, let root else {
            showPreview("")
            return
        }
        showCommitDetails(commit, fileStatus: L("Loading changed files…"))
        let id = UUID()
        detailsRequest = id
        onFiles(root, id, commit)
    }

    func applyFiles(_ id: UUID, _ result: Result<[GitCommitFile], any Error>) {
        guard detailsRequest == id, let selectedCommit else { return }
        detailsRequest = nil
        switch result {
        case .success(let files):
            self.files = files
            filesLoaded = true
            showCommitDetails(selectedCommit)
            updateFiles()
        case .failure(let error):
            showCommitDetails(selectedCommit, fileStatus: error.localizedDescription)
        }
    }

    private func updateFiles() {
        let rowCount = selectedCommit == nil ? 0 : 1 + (filesLoaded ? files.count + 1 : 0)
        filesList.reloadData(itemCount: rowCount) { [weak self] index in
            guard let self else { return Widget() }
            let title: String
            switch index {
            case 0: title = L("Commit Details")
            case 1: title = L("All Changes (\(self.files.count))")
            default:
                let file = self.files[index - 2]
                let path = file.oldPath.map { $0 + " → " + file.path } ?? file.path
                title = "\(file.status)  \(path)"
            }
            return GitLogRow(renderer: self.renderer, title: title, selected: self.selectedFileRow == index) { [weak self] in
                self?.selectFileRow(index)
            }
        }
        setNeedsLayout()
    }

    private func selectFileRow(_ index: Int) {
        guard let commit = selectedCommit, let root else { return }
        if index == 0 && selectedFileRow == 0 { return }
        selectedFileRow = index
        updateFiles()
        if index == 0 {
            detailsRequest = nil
            showCommitDetails(commit)
            return
        }
        let id = UUID()
        detailsRequest = id
        showPreview(L("Loading diff…"))
        onDiff(root, id, commit, index == 1 ? nil : files[index - 2])
    }

    func applyDiff(_ id: UUID, _ result: Result<String, any Error>) {
        guard detailsRequest == id else { return }
        detailsRequest = nil
        switch result {
        case .success(let diff):
            showPreview(diff.isEmpty ? L("No changes in this commit") : diff, isDiff: true)
        case .failure(let error):
            showPreview(error.localizedDescription)
        }
    }

    private func showCommitDetails(_ commit: GitCommit, fileStatus: String? = nil) {
        let date = Localization.dateAndTime(commit.date)
        var lines = [commit.hash, commit.author + " · " + date]
        if !commit.refs.isEmpty { lines.append(commit.refs.joined(separator: ", ")) }
        if let fileStatus { lines.append(fileStatus) }
        else if files.isEmpty { lines.append(L("No changed files")) }
        showPreview(lines.joined(separator: "\n") + "\n\n" + commit.message)
    }

    private func showPreview(_ text: String, isDiff: Bool = false) {
        preview.highlighter = isDiff ? DiffHighlighter.make() : { line, theme in
            [TextSpan(line, color: ChillPalette.of(theme).text)]
        }
        preview.text = text.replacingOccurrences(of: "\r\n", with: "\n")
        preview.select(from: CodePosition(line: 0, column: 0), to: CodePosition(line: 0, column: 0))
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func layoutSubviews() {
        let width = bounds.width
        let height = bounds.height
        let header: CGFloat = 37
        let commitsWidth = floor(width * 0.36)
        let filesWidth = floor(width * 0.23)
        let previewX = commitsWidth + filesWidth
        let bodyHeight = max(0, height - header)
        let statusHeight: CGFloat = status.string.isEmpty ? 0 : 24
        let pickerWidth = min(180, floor(width * 0.27))
        let titleWidth = ceil(title.width(of: title.string)) + 2
        let searchX = 26 + titleWidth + pickerWidth
        title.frame = CGRect(x: 10, y: 0, width: titleWidth, height: header)
        branchPicker?.frame = CGRect(x: 20 + titleWidth, y: 4, width: pickerWidth, height: 28)
        search.frame = CGRect(x: searchX, y: 4, width: min(300, max(0, width - searchX - 64)), height: 28)
        if pathFilter != nil {
            let chipX = search.frame.maxX + 10
            let room = max(0, width - 70 - chipX - 26)
            pathChip.setString(L("File: ") + (pathFilter ?? ""), truncatingTo: room)
            let chipW = min(room, ceil(pathChip.width(of: pathChip.string)) + 2)
            pathChip.frame = CGRect(x: chipX, y: 4, width: chipW, height: 28)
            clearPath.frame = CGRect(x: chipX + chipW + 2, y: 6, width: 24, height: 24)
        } else {
            pathChip.frame = .zero
            clearPath.frame = .zero
        }
        refresh.frame = CGRect(x: width - 60, y: 6, width: 24, height: 24)
        collapse.frame = CGRect(x: width - 32, y: 6, width: 24, height: 24)
        headerDivider.frame = CGRect(x: 0, y: header - 1, width: width, height: 1)
        status.frame = CGRect(x: 10, y: header, width: max(0, commitsWidth - 20), height: statusHeight)
        commitsList.frame = CGRect(x: 0, y: header + statusHeight, width: commitsWidth, height: max(0, bodyHeight - statusHeight))
        filesDivider.frame = CGRect(x: commitsWidth, y: header, width: 1, height: bodyHeight)
        filesList.frame = CGRect(x: commitsWidth + 1, y: header, width: max(0, filesWidth - 1), height: bodyHeight)
        previewDivider.frame = CGRect(x: previewX, y: header, width: 1, height: bodyHeight)
        preview.frame = CGRect(x: previewX + 1, y: header, width: max(0, width - previewX - 1), height: bodyHeight)
        for child in children { child.layout() }
    }
}

private final class GitHistoryGraphRow: Widget {
    private struct Segment {
        let rect = RectangleWidget()
        let lane: GitHistoryGraph.Lane
        let fromColumn: Int
        let fromY: CGFloat
        let toY: CGFloat
    }

    private let node = RectangleWidget()
    private let mergeCenter = RectangleWidget()
    private let row: GitHistoryGraph.Row
    private let columnCount: Int
    private var segments: [Segment] = []

    var preferredWidth: CGFloat { CGFloat(columnCount) * 12 + 8 }

    init(_ row: GitHistoryGraph.Row, columnCount: Int) {
        self.row = row
        self.columnCount = columnCount
        super.init()
        isHitTestVisible = false

        for lane in row.passing { addSegment(lane, from: 0, to: 1) }
        if row.hasIncoming { addSegment(row.node, from: 0, to: 0.5) }
        for (index, parent) in row.parents.enumerated() {
            let lane = parent.lane
            let elbowY = lane.column == row.node.column ? 0.5 : min(0.72, 0.56 + CGFloat(index) * 0.05)
            if lane.column != row.node.column {
                addSegment(row.node, from: 0.5, to: elbowY)
                addSegment(lane, fromColumn: row.node.column, from: elbowY, to: elbowY)
            }
            if parent.continues {
                addSegment(lane, from: elbowY, to: 1)
            } else {
                addSegment(lane, from: elbowY, to: elbowY + 0.08)
                addSegment(lane, from: elbowY + 0.14, to: elbowY + 0.20)
            }
        }
        addChild(node)
        if row.parents.count > 1 { addChild(mergeCenter) }
    }

    private func addSegment(_ lane: GitHistoryGraph.Lane, fromColumn: Int? = nil, from: CGFloat, to: CGFloat) {
        let segment = Segment(lane: lane, fromColumn: fromColumn ?? lane.column, fromY: from, toY: to)
        segments.append(segment)
        addChild(segment.rect)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let colors = [palette.accent, palette.success, palette.danger, palette.warning, palette.textSecondary]
        let spacing = bounds.width / CGFloat(max(1, columnCount))
        let stroke = min(1.5, spacing * 0.24)

        func x(_ column: Int) -> CGFloat { (CGFloat(column) + 0.5) * spacing }
        for segment in segments {
            let startX = x(segment.fromColumn)
            let endX = x(segment.lane.column)
            let startY = segment.fromY * bounds.height
            let endY = segment.toY * bounds.height
            segment.rect.color = colors[segment.lane.color % colors.count]
            segment.rect.frame = CGRect(x: min(startX, endX) - stroke / 2, y: max(0, startY - stroke / 2),
                                        width: abs(endX - startX) + stroke,
                                        height: min(bounds.height, endY + stroke / 2) - max(0, startY - stroke / 2))
        }
        let diameter = min(9, spacing * 0.76)
        node.frame = CGRect(x: x(row.node.column) - diameter / 2, y: (bounds.height - diameter) / 2,
                            width: diameter, height: diameter)
        node.cornerRadius = Float(diameter / 2)
        node.color = colors[row.node.color % colors.count]
        if row.parents.count > 1 {
            mergeCenter.frame = node.frame.insetBy(dx: diameter * 0.28, dy: diameter * 0.28)
            mergeCenter.cornerRadius = Float(mergeCenter.frame.width / 2)
            mergeCenter.color = palette.island
        }
    }
}

private final class GitLogRow: Widget {
    private let background = RectangleWidget()
    private let title: Label
    private let subtitle: Label?
    private let texts: (title: String, subtitle: String)
    private let graph: GitHistoryGraphRow?
    private let selected: Bool
    private let onPress: () -> Void
    var onContextMenu: ((CGPoint) -> Void)?
    private var hovered = false { didSet { setNeedsLayout() } }

    override func pointerDown(_ event: PointerEvent) -> Bool {
        guard event.button == .secondary, let onContextMenu else { return super.pointerDown(event) }
        onContextMenu(CGPoint(x: absoluteFrame.minX + event.position.x, y: absoluteFrame.minY + event.position.y))
        return true
    }

    init(renderer: TextRenderer, title: String, subtitle: String? = nil, selected: Bool = false,
         graph: GitHistoryGraphRow? = nil,
         onPress: @escaping () -> Void) {
        texts = (title.isEmpty ? L("(No subject)") : title, subtitle ?? "")
        self.title = Label(renderer, texts.title, size: 12)
        self.subtitle = subtitle.map { Label(renderer, $0, size: 11, role: .muted) }
        self.selected = selected
        self.graph = graph
        self.onPress = onPress
        super.init()
        accessibilityLabel = [self.title.string, subtitle].compactMap { $0 }.joined(separator: ", ")
        cursor = .pointingHand
        clipsToBounds = true
        let parts: [Widget?] = [background, graph, self.title, self.subtitle]
        for widget in parts.compactMap({ $0 }) {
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
        background.frame = bounds
        background.color = selected ? palette.selectionActive : (hovered ? palette.hover : .zero)
        let graphWidth = graph.map { min($0.preferredWidth, floor(bounds.width * 0.45)) } ?? 0
        graph?.frame = CGRect(x: 0, y: 0, width: graphWidth, height: bounds.height)
        graph?.layout()
        let textX = graphWidth + (graph == nil ? 10 : 4)
        let width = max(0, bounds.width - textX - 10)
        title.setString(texts.title, truncatingTo: max(1, width))
        subtitle?.setString(texts.subtitle, truncatingTo: max(1, width))
        title.frame = CGRect(x: textX, y: subtitle == nil ? 0 : 4, width: width,
                             height: subtitle == nil ? bounds.height : 20)
        title.layout()
        subtitle?.frame = CGRect(x: textX, y: 23, width: width, height: 16)
        subtitle?.layout()
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if bounds.contains(localPoint) { onPress() }
        return true
    }

    override var isAccessibilityElement: Bool { true }
    override func accessibilityActivate() -> Bool {
        onPress()
        return true
    }
}
