import AlloyApp
import ChillItCore
import Foundation

/// Interactive rebase: the commits oldest first, each with what happens to it.
final class RebaseOverlay: Widget {
    var onShowMenu: (_ anchor: CGPoint, _ items: [DropdownMenuOverlay.Item]) -> Void = { _, _ in }
    /// Asks for a new first line of the message.
    var onRename: (_ subject: String, _ done: @escaping (String) -> Void) -> Void = { _, _ in }
    private(set) var steps: [GitRebaseStep]
    private(set) var selected = 0
    private let start: ([GitRebaseStep]) -> Void
    private let onCancel: () -> Void
    private let renderer: TextRenderer
    private let scrim = RectangleWidget()
    private let shadow = ShadowWidget()
    private let border = RectangleWidget()
    private let card = RectangleWidget()
    private let title: Label
    private let hint: Label
    private let note: Label
    private let list: VirtualListWidget
    private let startButton: PrimaryButton
    private let cancelButton: PrimaryButton
    private static let rowHeight: CGFloat = 32

    init(renderer: TextRenderer, steps: [GitRebaseStep], branch: String, isPushed: Bool,
         start: @escaping ([GitRebaseStep]) -> Void, onCancel: @escaping () -> Void) {
        self.renderer = renderer
        self.steps = steps
        self.start = start
        self.onCancel = onCancel
        title = Label(FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer, L("Rebase \(steps.count) commits of \(branch)"), size: 14)
        hint = Label(renderer, L("Oldest first. Move with Alt+↑ and Alt+↓; P pick, R rename, S squash, F fixup, D drop."), size: 12, role: .muted)
        note = Label(renderer, isPushed ? L("These commits are pushed already: the branch will need a force push.") : "", size: 12, role: .warning)
        list = VirtualListWidget(itemCount: 0, rowHeight: Self.rowHeight, rowSpacing: 0) { _ in Widget() }
        startButton = PrimaryButton(renderer, title: L("Start Rebase")) {}
        cancelButton = PrimaryButton(renderer, title: L("Cancel"), style: .secondary, onPress: onCancel)
        warning = note.string
        super.init()
        accessibilityLabel = title.string
        for w in [scrim, border, card, title, hint, note] as [Widget] { w.isHitTestVisible = false }
        for w in [scrim, shadow, border, card, title, hint, note, list, startButton, cancelButton] as [Widget] { addChild(w) }
        startButton.onPress = { [weak self] in self?.run() }
        reload()
    }

    private let warning: String

    private func run() {
        guard GitRebaseStep.problem(steps) == nil else { return }
        start(steps)
    }

    func set(_ action: GitRebaseStep.Action, at index: Int) {
        guard steps.indices.contains(index) else { return }
        steps[index].action = action
        selected = index
        reload()
    }

    func move(_ index: Int, by delta: Int) {
        guard steps.indices.contains(index), steps.indices.contains(index + delta) else { return }
        steps.swapAt(index, index + delta)
        selected = index + delta
        reload()
    }

    func rename(_ index: Int) {
        guard steps.indices.contains(index) else { return }
        let step = steps[index], old = step.message ?? step.commit.message
        let parts = old.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        onRename(parts.first.map(String.init) ?? "") { [weak self] subject in
            guard let self, let index = steps.firstIndex(where: { $0.commit.hash == step.commit.hash }) else { return }
            let message = subject + (parts.count > 1 ? "\n" + parts[1] : "")
            steps[index].message = message == step.commit.message ? nil : message
            if steps[index].action == .fixup || steps[index].action == .drop { steps[index].action = .pick }
            selected = index
            reload()
        }
    }

    private func reload() {
        let problem = GitRebaseStep.problem(steps)
        note.string = problem ?? warning
        startButton.isEnabled = problem == nil
        list.reloadData(itemCount: steps.count) { [weak self] index in
            guard let self, steps.indices.contains(index) else { return Widget() }
            let row = RebaseRow(renderer: renderer, step: steps[index], isSelected: index == selected)
            row.onSelect = { [weak self] in self?.selected = index; self?.reload() }
            row.onMove = { [weak self] in self?.move(index, by: $0) }
            row.onMenu = { [weak self] in self?.showMenu(index, $0) }
            row.onRename = { [weak self] in self?.rename(index) }
            return row
        }
        setNeedsLayout()
    }

    private func showMenu(_ index: Int, _ anchor: CGPoint) {
        let now = steps[index].action
        onShowMenu(anchor, GitRebaseStep.Action.allCases.map { action in
            .action(icon: action == now ? .check : nil, title: action.title, shortcut: action.key) { [weak self] in self?.set(action, at: index) }
        } + [.separator, .action(icon: .pencil, title: L("Rename…"), shortcut: "R") { [weak self] in self?.rename(index) }])
    }

    /// Every key belongs to the dialog while it is open.
    func handleKey(_ event: KeyEvent) {
        guard event.phase == .down else { return }
        switch event.physicalKey {
        case .escape: onCancel()
        case .return: run()
        case .up, .down:
            let delta = event.physicalKey == .up ? -1 : 1
            if event.modifiers.contains(.alt) { move(selected, by: delta) } else {
                selected = min(max(0, selected + delta), steps.count - 1)
                reload()
            }
            list.scrollToRow(selected, margin: 4)
        case .character(let c):
            guard event.modifiers.isEmpty else { return }
            switch c.lowercased() {
            case "p": set(.pick, at: selected)
            case "s": set(.squash, at: selected)
            case "f": set(.fixup, at: selected)
            case "d": set(.drop, at: selected)
            case "r": rename(selected)
            default: break
            }
        default: break
        }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let width = min(720, max(320, bounds.width - 48))
        let noteH: CGFloat = note.string.isEmpty ? 0 : 22
        let chrome: CGFloat = 68 + noteH + 60
        let listH = min(CGFloat(steps.count) * Self.rowHeight, max(Self.rowHeight * 2, bounds.height - 80 - chrome))
        let frame = CGRect(x: ((bounds.width - width) / 2).rounded(), y: max(24, ((bounds.height - listH - chrome) * 0.35).rounded()),
                           width: width, height: listH + chrome)
        scrim.frame = bounds
        scrim.color = palette.scrim
        shadow.frame = frame
        shadow.cornerRadius = 10
        shadow.blurRadius = 20
        shadow.offsetY = 6
        border.frame = frame
        border.cornerRadius = 10
        border.color = palette.border
        card.frame = frame.insetBy(dx: 1, dy: 1)
        card.cornerRadius = 9
        card.color = palette.overlay
        title.frame = CGRect(x: frame.minX + 18, y: frame.minY + 14, width: width - 36, height: 22)
        hint.frame = CGRect(x: frame.minX + 18, y: frame.minY + 38, width: width - 36, height: 18)
        list.frame = CGRect(x: frame.minX + 8, y: frame.minY + 66, width: width - 16, height: listH)
        note.frame = noteH > 0 ? CGRect(x: frame.minX + 18, y: list.frame.maxY + 6, width: width - 36, height: 18) : .zero
        let startSize = startButton.sizeThatFits(.zero), cancelSize = cancelButton.sizeThatFits(.zero)
        startButton.frame = CGRect(x: frame.maxX - 18 - startSize.width, y: frame.maxY - 44, width: startSize.width, height: 28)
        cancelButton.frame = CGRect(x: startButton.frame.minX - 8 - cancelSize.width, y: frame.maxY - 44, width: cancelSize.width, height: 28)
        for child in children { child.layout() }
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool { true }
}

extension GitRebaseStep.Action {
    var title: String {
        switch self {
        case .pick: L("Pick")
        case .squash: L("Squash, keep its message")
        case .fixup: L("Fixup, drop its message")
        case .drop: L("Drop")
        }
    }
    var word: String {
        switch self {
        case .pick: L("pick")
        case .squash: L("squash")
        case .fixup: L("fixup")
        case .drop: L("drop")
        }
    }
    var key: String {
        switch self {
        case .pick: "P"
        case .squash: "S"
        case .fixup: "F"
        case .drop: "D"
        }
    }
}

private final class RebaseRow: Widget {
    var onSelect: () -> Void = {}
    var onMove: (Int) -> Void = { _ in }
    var onMenu: (CGPoint) -> Void = { _ in }
    var onRename: () -> Void = {}
    private let step: GitRebaseStep
    private let isSelected: Bool
    private let background = RectangleWidget()
    private let pill = RectangleWidget()
    private let action: Label
    private let hash: Label
    private let subject: Label
    private let up: IconButton
    private let down: IconButton

    init(renderer: TextRenderer, step: GitRebaseStep, isSelected: Bool) {
        self.step = step
        self.isSelected = isSelected
        action = Label(FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer, step.action.word, size: 11)
        hash = Label(FontRegistry.shared.renderer(for: .mono) ?? renderer, String(step.commit.hash.prefix(7)), size: 11, role: .muted)
        subject = Label(renderer, "", size: 12.5)
        up = IconButton(.arrowUp, glyph: "arrow-up", side: 22, iconSize: 12, accessibility: L("Move Up")) {}
        down = IconButton(.arrowDown, glyph: "arrow-down", side: 22, iconSize: 12, accessibility: L("Move Down")) {}
        super.init()
        accessibilityLabel = step.commit.subject
        for w in [background, pill, action, hash, subject] as [Widget] { w.isHitTestVisible = false }
        for w in [background, pill, action, hash, subject, up, down] as [Widget] { addChild(w) }
        up.onPress = { [weak self] in self?.onMove(-1) }
        down.onPress = { [weak self] in self?.onMove(1) }
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme), h = bounds.height
        background.frame = bounds.insetBy(dx: 0, dy: 1)
        background.cornerRadius = 6
        background.color = isSelected ? palette.selectionActive : .zero
        let color = switch step.action {
        case .pick: palette.success
        case .squash, .fixup: palette.info
        case .drop: palette.danger
        }
        // What joins the commit above it is set in under it.
        let inset: CGFloat = step.action == .squash || step.action == .fixup ? 18 : 0
        pill.frame = CGRect(x: 8 + inset, y: 6, width: 74, height: h - 12)
        pill.cornerRadius = 5
        pill.color = SIMD4(color.x, color.y, color.z, 0.18)
        action.spans = [TextSpan(step.action.word, color: color)]
        let size = action.layoutSize(CGSize(width: 74, height: h))
        action.frame = CGRect(x: pill.frame.midX - (size.width / 2).rounded(), y: 0, width: size.width, height: h)
        hash.frame = CGRect(x: pill.frame.maxX + 10, y: 0, width: 60, height: h)
        let text = step.message?.split(separator: "\n").first.map(String.init) ?? step.commit.subject
        let x = hash.frame.maxX + 4, width = max(0, bounds.width - x - 60)
        subject.role = step.action == .drop ? .muted : step.message == nil ? .primary : .accent
        subject.setString(text, truncatingTo: width)
        subject.frame = CGRect(x: x, y: 0, width: width, height: h)
        up.frame = CGRect(x: bounds.width - 52, y: 5, width: 22, height: 22)
        down.frame = CGRect(x: bounds.width - 28, y: 5, width: 22, height: 22)
        for child in children { child.layout() }
    }

    override func pointerUp(_ event: PointerEvent) -> Bool {
        guard bounds.contains(event.position) else { return true }
        if pill.frame.contains(event.position) {
            onMenu(CGPoint(x: absoluteFrame.minX + pill.frame.minX, y: absoluteFrame.maxY))
        } else if event.clickCount > 1 { onRename() } else { onSelect() }
        return true
    }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
}
