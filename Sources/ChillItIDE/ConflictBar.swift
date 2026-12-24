import AlloyApp
import ChillItCore
import Foundation

/// Bar above a file with Git conflicts: goes through them, takes one version or both, and at the end
/// tells Git that the file is done. Editing the text by hand works at any time.
final class ConflictBar: Widget {
    var onResolved: () -> Void = {}
    /// The conflicts of the shown file, for their colors in the text.
    private(set) var blocks: [ConflictBlock] = []
    /// During a rebase the user's version is the second one.
    private(set) var swapsSides = false

    private weak var editor: CodeEditorWidget?
    private let background = RectangleWidget()
    private let divider = Surface(.divider)
    private let icon = AssetIcon(.status("warning"), size: 14, fallbackSymbol: .warning)
    private let doneIcon = AssetIcon(.status("inspection-ok"), size: 14, fallbackSymbol: .check)
    private let label: Label
    private let mine: TextButton
    private let theirs: TextButton
    private let both: TextButton
    private let previous: IconButton
    private let next: IconButton
    private let done: TextButton

    init(renderer: TextRenderer) {
        label = Label(renderer, "", size: 12, role: .primary)
        mine = TextButton(renderer, L("Take Mine")) {}
        theirs = TextButton(renderer, L("Take Theirs")) {}
        both = TextButton(renderer, L("Take Both")) {}
        previous = IconButton(.arrowUp, glyph: "arrow-up", side: 24, iconSize: 13, accessibility: L("Previous conflict")) {}
        next = IconButton(.arrowDown, side: 24, iconSize: 13, accessibility: L("Next conflict")) {}
        done = TextButton(renderer, L("Mark as Resolved")) {}
        super.init()
        clipsToBounds = true
        for widget in [background, icon, doneIcon, label] as [Widget] { widget.isHitTestVisible = false }
        for child in all { addChild(child) }
        mine.onPress = { [weak self] in self.map { $0.take($0.swapsSides ? .theirs : .ours) } }
        theirs.onPress = { [weak self] in self.map { $0.take($0.swapsSides ? .ours : .theirs) } }
        both.onPress = { [weak self] in self?.take(.both) }
        previous.onPress = { [weak self] in self?.move(-1) }
        next.onPress = { [weak self] in self?.move(1) }
        done.onPress = { [weak self] in self?.onResolved() }
    }

    private var all: [Widget] { [background, divider, icon, doneIcon, label, mine, theirs, both, previous, next, done] }

    var isOpen: Bool { editor != nil }
    var preferredHeight: CGFloat { isOpen ? 38 : 0 }

    /// Shows the bar for a file Git reports as conflicted; nil hides it.
    func attach(_ editor: CodeEditorWidget?, swapsSides: Bool) {
        self.editor = editor
        self.swapsSides = swapsSides
        refresh()
    }

    /// After an edit or a move of the caret.
    func refresh() {
        blocks = editor.map { ConflictBlock.find(in: $0.lines) } ?? []
        updateLabel()
        setNeedsLayout()
    }

    func showFirst() {
        if let first = blocks.first { reveal(first) }
    }

    private var text = "" { didSet { if text != oldValue { label.string = text; setNeedsLayout() } } }

    func updateLabel() {
        guard let index = current else {
            text = L("No conflicts left in this file")
            return
        }
        let block = blocks[index]
        let names = swapsSides ? (block.theirsLabel, block.oursLabel) : (block.oursLabel, block.theirsLabel)
        text = L("Conflict \(index + 1) of \(blocks.count)  ·  mine: \(names.0)  ·  theirs: \(names.1)")
    }

    /// The conflict at the caret, or the next one below it.
    private var current: Int? {
        guard let editor, !blocks.isEmpty else { return nil }
        return blocks.firstIndex { $0.lines.upperBound >= editor.cursorLine } ?? blocks.count - 1
    }

    private func move(_ step: Int) {
        guard let editor, !blocks.isEmpty else { return }
        let line = editor.cursorLine
        let target = step > 0 ? blocks.first { $0.lines.lowerBound > line } ?? blocks[0]
            : blocks.last { $0.lines.upperBound < line } ?? blocks[blocks.count - 1]
        reveal(target)
    }

    private func reveal(_ block: ConflictBlock) {
        // First the end, so that as much of the conflict as possible is on the screen.
        let end = CodePosition(line: block.lines.upperBound, column: 0), start = CodePosition(line: block.lines.lowerBound, column: 0)
        editor?.select(from: end, to: end)
        editor?.select(from: start, to: start)
        updateLabel()
    }

    private func take(_ choice: ConflictBlock.Choice) {
        guard let editor, let current else { return }
        let block = blocks[current]
        editor.replaceText(block.resolved(choice, in: editor.lines).joined(separator: "\n"))
        refresh()
        if let following = blocks.first(where: { $0.lines.lowerBound >= block.lines.lowerBound }) ?? blocks.first {
            reveal(following)
        } else {
            let line = min(block.lines.lowerBound, editor.lines.count - 1)
            editor.select(from: CodePosition(line: line, column: 0), to: CodePosition(line: line, column: 0))
        }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: proposed.width.isFinite ? proposed.width : 600, height: preferredHeight)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        for child in all { child.frame = .zero }
        guard isOpen, bounds.height > 0 else { return }
        let palette = ChillPalette.of(theme)
        background.frame = bounds
        background.color = palette.island
        divider.frame = CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
        divider.layout()
        icon.color = palette.warning
        doneIcon.color = palette.success
        let shown = blocks.isEmpty ? doneIcon : icon
        shown.frame = CGRect(x: 12, y: 12, width: 14, height: 14)
        shown.layout()
        // From the right, so that the label gives way to the buttons.
        var x = bounds.width - 12
        for button in (blocks.isEmpty ? [done] : [next, previous, both, theirs, mine]) as [Widget] {
            let width = button is IconButton ? 24 : button.sizeThatFits(.zero).width
            x -= width
            button.frame = CGRect(x: x, y: 7, width: width, height: 24)
            button.layout()
            x -= button === previous ? 10 : 6
        }
        label.setString(text, truncatingTo: max(1, x - 40))
        label.frame = CGRect(x: 34, y: 6, width: max(0, x - 40), height: 26)
        label.layout()
    }
}

/// Card in the Commit tool window while a merge, rebase, cherry-pick or revert waits.
final class GitOperationCard: Widget {
    var onContinue: () -> Void = {}
    var onSkip: () -> Void = {}
    var onAbort: () -> Void = {}

    private let border = RectangleWidget()
    private let background = RectangleWidget()
    private let title: Label
    private let detail: Label
    private let proceed: PrimaryButton
    private let skip: TextButton
    private let abort: TextButton
    private var operation: GitOperation?

    init(renderer: TextRenderer) {
        title = Label(renderer, "", size: 13, role: .primary)
        detail = Label(renderer, "", size: 12, role: .secondary)
        proceed = PrimaryButton(renderer, title: L("Continue")) {}
        skip = TextButton(renderer, L("Skip Commit")) {}
        abort = TextButton(renderer, L("Abort…")) {}
        super.init()
        clipsToBounds = true
        for widget in [border, background, title, detail] as [Widget] { widget.isHitTestVisible = false }
        for child in [border, background, title, detail, proceed, skip, abort] as [Widget] { addChild(child) }
        proceed.onPress = { [weak self] in self?.onContinue() }
        skip.onPress = { [weak self] in self?.onSkip() }
        abort.onPress = { [weak self] in self?.onAbort() }
    }

    func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        guard operation != nil else { return 0 }
        return (buttonFrames(width).map(\.frame.maxY).max() ?? 48) + 10
    }

    /// In a narrow window the buttons go on in the next row.
    private func buttonFrames(_ width: CGFloat) -> [(button: Widget, frame: CGRect)] {
        var x: CGFloat = 10, y: CGFloat = 56
        return ([proceed, skip, abort] as [Widget]).compactMap { button in
            guard button !== skip || operation?.canSkip == true else { return nil }
            let size = button.sizeThatFits(.zero).width
            if x > 10, x + size > width - 10 { (x, y) = (10, y + 34) }
            defer { x += size + 8 }
            return (button, CGRect(x: x, y: y, width: size, height: 28))
        }
    }

    func update(_ operation: GitOperation?, conflicts: Int) {
        self.operation = operation
        if let operation {
            title.string = Self.title(operation)
            detail.string = conflicts == 0 ? L("No conflicts left")
                : L("\(conflicts) file\(conflicts == 1 ? "" : "s") with conflicts")
            detail.role = conflicts == 0 ? .secondary : .warning
        }
        setNeedsLayout()
    }

    static func title(_ operation: GitOperation) -> String {
        switch operation.kind {
        case .merge: L("Merge in progress")
        case .rebase where operation.total > 0: L("Rebase: commit \(operation.step) of \(operation.total)")
        case .rebase: L("Rebase in progress")
        case .cherryPick: L("Cherry-pick in progress")
        case .revert: L("Revert in progress")
        }
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        border.frame = bounds
        border.cornerRadius = 6
        border.color = palette.border
        background.frame = bounds.insetBy(dx: 1, dy: 1)
        background.cornerRadius = 5
        background.color = palette.island
        title.frame = CGRect(x: 10, y: 6, width: max(0, bounds.width - 20), height: 22)
        title.layout()
        detail.frame = CGRect(x: 10, y: 28, width: max(0, bounds.width - 20), height: 20)
        detail.layout()
        skip.frame = .zero
        for (button, frame) in buttonFrames(bounds.width) {
            button.frame = frame
            button.layout()
        }
    }
}
