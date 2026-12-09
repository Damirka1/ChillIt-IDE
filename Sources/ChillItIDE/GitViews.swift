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

/// Filled accent button for the primary action of a panel.
final class PrimaryButton: Widget {
    var title: String { didSet { label.string = title; setNeedsLayout() } }
    var onPress: () -> Void
    private let background = RectangleWidget()
    private let label: Label
    private var hovered = false { didSet { setNeedsLayout() } }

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
        CGSize(width: label.layoutSize(CGSize(width: 300, height: 28)).width + 28, height: 28)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        background.frame = bounds
        background.cornerRadius = 6
        var fill = palette.accent
        if hovered { fill = SIMD4(fill.x * 0.9, fill.y * 0.9, fill.z * 0.9, fill.w) }
        background.color = fill
        label.spans = [TextSpan(title, color: palette.onAccent)]
        let size = label.layoutSize(bounds.size)
        label.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: 0, width: size.width, height: bounds.height)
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

/// The Commit tool window: changed files with include checkboxes, a message and Commit.
final class CommitPane: Widget {
    var onOpenDiff: (String) -> Void = { _ in }
    var onCommit: (String, [String]) -> Void = { _, _ in }
    var onRefresh: () -> Void = {}

    let messageField: TextField
    private let renderer: TextRenderer
    private let title: Label
    private let refresh: IconButton
    private let list: VirtualListWidget
    private let emptyLabel: Label
    private let commitButton: PrimaryButton
    private let divider = Surface(.divider)
    private var changes: [GitFileStatus] = []
    private var excluded: Set<String> = []
    private var isRepository = false

    init(renderer: TextRenderer) {
        self.renderer = renderer
        title = Label(renderer, "Commit", size: 13, role: .primary)
        refresh = IconButton(.refresh, side: 24, iconSize: 14, accessibility: "Refresh changes") {}
        list = VirtualListWidget(itemCount: 0, rowHeight: 24, rowSpacing: 0) { _ in Widget() }
        emptyLabel = Label(renderer, "", size: 12, role: .muted)
        messageField = TextField(textRenderer: renderer, placeholder: "Commit message")
        commitButton = PrimaryButton(renderer, title: "Commit") {}
        super.init()
        clipsToBounds = true
        messageField.isMultiline = true
        messageField.fontSize = 13
        emptyLabel.isHitTestVisible = false
        for w in [title, refresh, list, emptyLabel, divider, messageField, commitButton] as [Widget] { addChild(w) }
        refresh.onPress = { [weak self] in self?.onRefresh() }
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
        emptyLabel.string = isRepository ? "No local changes" : "Not a Git repository"
        emptyLabel.opacity = self.changes.isEmpty ? 1 : 0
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

    private func updateButton() {
        let count = selectedPaths.count
        commitButton.title = count == 0 ? "Commit" : "Commit \(count) file\(count == 1 ? "" : "s")"
        commitButton.isEnabled = isRepository && count > 0
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func layoutSubviews() {
        let header: CGFloat = 38
        let titleSize = title.layoutSize(CGSize(width: 200, height: header))
        title.frame = CGRect(x: 12, y: 0, width: titleSize.width, height: header)
        title.layout()
        refresh.frame = CGRect(x: bounds.width - 34, y: 7, width: 24, height: 24)
        refresh.layout()

        let footer: CGFloat = 132
        let listHeight = max(0, bounds.height - header - footer)
        list.frame = CGRect(x: 6, y: header, width: max(0, bounds.width - 12), height: listHeight)
        list.layout()
        emptyLabel.frame = CGRect(x: 14, y: header + 4, width: max(0, bounds.width - 28), height: 20)
        emptyLabel.layout()

        let footerTop = header + listHeight
        divider.frame = CGRect(x: 0, y: footerTop, width: bounds.width, height: 1)
        divider.layout()
        messageField.frame = CGRect(x: 10, y: footerTop + 10, width: max(0, bounds.width - 20), height: 72)
        messageField.layout()
        let buttonSize = commitButton.sizeThatFits(.zero)
        commitButton.frame = CGRect(x: 10, y: footerTop + 92, width: buttonSize.width, height: 28)
        commitButton.layout()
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
    private let check = IconWidget(.check, size: 10)
    private let name: Label
    private let folder: Label
    private var hovered = false { didSet { setNeedsLayout() } }

    init(renderer: TextRenderer, change: GitFileStatus, isIncluded: Bool,
         onToggle: @escaping () -> Void, onOpen: @escaping () -> Void) {
        self.change = change
        self.isIncluded = isIncluded
        self.onToggle = onToggle
        self.onOpen = onOpen
        let parts = change.path.split(separator: "/")
        fileName = String(parts.last ?? "")
        name = Label(renderer, fileName, size: 13, role: .primary)
        folder = Label(renderer, parts.dropLast().joined(separator: "/"), size: 12, role: .muted)
        super.init()
        cursor = .pointingHand
        accessibilityLabel = change.path
        for w in [background, box, boxFill, check, name, folder] as [Widget] {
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
        background.frame = bounds
        background.cornerRadius = 4
        background.color = hovered ? palette.hover : .zero
        let boxRect = CGRect(x: 6, y: ((bounds.height - 14) / 2).rounded(), width: 14, height: 14)
        box.frame = boxRect
        box.cornerRadius = 3
        box.color = isIncluded ? palette.accent : palette.border
        boxFill.frame = boxRect.insetBy(dx: 1, dy: 1)
        boxFill.cornerRadius = 2
        boxFill.color = isIncluded ? palette.accent : palette.island
        check.color = palette.onAccent
        check.frame = isIncluded ? CGRect(x: boxRect.minX + 2, y: boxRect.minY + 2, width: 10, height: 10) : .zero
        check.layout()
        name.spans = [TextSpan(fileName, color: palette.gitColor(change.kind))]
        let nameSize = name.layoutSize(CGSize(width: bounds.width, height: bounds.height))
        name.frame = CGRect(x: 28, y: 0, width: min(nameSize.width, bounds.width - 34), height: bounds.height)
        name.layout()
        let folderX = name.frame.maxX + 8
        folder.frame = CGRect(x: folderX, y: 0, width: max(0, bounds.width - folderX - 6), height: bounds.height)
        folder.layout()
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        guard bounds.contains(localPoint) else { return true }
        if localPoint.x < 26 { onToggle() } else { onOpen() }
        return true
    }
}
