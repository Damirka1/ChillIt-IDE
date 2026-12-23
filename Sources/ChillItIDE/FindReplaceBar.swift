import ChillItCore
import AlloyApp
import Foundation

/// A small text button that stays highlighted while on (e.g. "Aa" for match case).
final class TextToggle: Widget {
    override var hoverHintText: String? { HoverHint.of(hoverHint ?? accessibilityLabel) }
    var isOn: Bool { didSet { if isOn != oldValue { setNeedsLayout(); onChange(isOn) } } }
    var onChange: (Bool) -> Void
    private let label: Label
    private let background = RectangleWidget()
    private var hovered = false { didSet { setNeedsLayout() } }

    init(_ renderer: TextRenderer, _ text: String, accessibility: String, isOn: Bool = false,
         onChange: @escaping (Bool) -> Void) {
        self.isOn = isOn
        self.onChange = onChange
        label = Label(renderer, text, size: 12, role: .secondary)
        super.init()
        clipsToBounds = true
        cursor = .pointingHand
        accessibilityLabel = accessibility
        background.isHitTestVisible = false
        label.isHitTestVisible = false
        addChild(background)
        addChild(label)
    }

    /// Shows another state without telling about it.
    func setOn(_ on: Bool) {
        let tell = onChange
        onChange = { _ in }
        isOn = on
        onChange = tell
    }

    func setTitle(_ text: String) {
        label.string = text
        accessibilityLabel = text
        setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: max(26, ceil(label.layoutSize(CGSize(width: 400, height: 24)).width) + 14), height: 24)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        background.frame = bounds
        background.cornerRadius = 5
        background.color = isOn ? palette.tabSelected : (hovered ? palette.hover : .zero)
        label.role = isOn ? .accent : .secondary
        let size = label.layoutSize(bounds.size)
        label.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: 0, width: size.width, height: bounds.height)
        label.layout()
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if bounds.contains(localPoint) { isOn.toggle() }
        return true
    }
}

/// A text link-style button ("Replace", "Replace All").
/// Secondary button: island fill with a 1 px border, next to `PrimaryButton` or on its own.
final class TextButton: Widget {
    var onPress: () -> Void
    var title: String {
        get { label.string }
        set { label.string = newValue; accessibilityLabel = newValue; setNeedsLayout() }
    }
    private let label: Label
    private let border = RectangleWidget()
    private let background = RectangleWidget()
    private var hovered = false { didSet { setNeedsLayout() } }
    private var pressed = false { didSet { setNeedsLayout() } }

    init(_ renderer: TextRenderer, _ title: String, onPress: @escaping () -> Void) {
        self.onPress = onPress
        label = Label(renderer, title, size: 12, role: .primary)
        super.init()
        clipsToBounds = true
        cursor = .pointingHand
        accessibilityLabel = title
        border.isHitTestVisible = false
        background.isHitTestVisible = false
        label.isHitTestVisible = false
        addChild(border)
        addChild(background)
        addChild(label)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let textW = ceil(label.layoutSize(CGSize(width: 240, height: 24)).width)
        return CGSize(width: textW + 24, height: 28)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        cursor = isEnabled ? .pointingHand : .arrow
        opacity = isEnabled ? 1.0 : 0.42
        let palette = ChillPalette.of(theme)
        border.frame = bounds
        border.cornerRadius = 6
        border.color = palette.pressed
        background.frame = bounds.insetBy(dx: 1, dy: 1)
        background.cornerRadius = 5
        background.color = pressed ? palette.pressed : (hovered ? palette.hover : palette.island)
        let textW = min(max(0, bounds.width - 12), ceil(label.layoutSize(CGSize(width: 240, height: bounds.height)).width) + 2)
        label.frame = CGRect(x: ((bounds.width - textW) / 2).rounded(), y: 0, width: textW, height: bounds.height)
        label.layout()
    }

    override var wantsHover: Bool { isEnabled }
    override func hoverBegan() { hovered = true }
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

/// Find (Ctrl+F) and Replace (Ctrl+H) bar shown above the editor.
final class FindReplaceBar: Widget {
    let findField: TextField
    let replaceField: TextField
    var onClose: () -> Void = {}
    var onBeforeReplaceAll: (() -> Void)?
    private(set) var showsReplace = false
    private(set) var isOpen = false

    private weak var editor: CodeEditorWidget?
    private let background = RectangleWidget()
    private let divider = Surface(.divider)
    private let searchIcon = AssetIcon(.search, size: 14)
    private let matchCase: TextToggle
    private let wholeWord: TextToggle
    private let isRegex: TextToggle
    private let countLabel: Label
    private let previous: IconButton
    private let next: IconButton
    private let close: IconButton
    private let replaceOne: TextButton
    private let replaceAll: TextButton
    private var matchCount = 0
    private var currentIndex = 0

    init(renderer: TextRenderer) {
        findField = TextField(textRenderer: renderer, placeholder: L("Find"))
        replaceField = TextField(textRenderer: renderer, placeholder: L("Replace"))
        countLabel = Label(renderer, "", size: 12, role: .muted)
        matchCase = TextToggle(renderer, "Aa", accessibility: L("Match case")) { _ in }
        wholeWord = TextToggle(renderer, "W", accessibility: L("Whole words")) { _ in }
        isRegex = TextToggle(renderer, ".*", accessibility: L("Regular expression")) { _ in }
        previous = IconButton(.arrowUp, glyph: "arrow-up", side: 24, iconSize: 13, accessibility: L("Previous occurrence (Shift+F3)")) {}
        next = IconButton(.arrowDown, side: 24, iconSize: 13, accessibility: L("Next occurrence (F3)")) {}
        close = IconButton(.close, side: 24, iconSize: 11, accessibility: L("Close search (Esc)")) {}
        replaceOne = TextButton(renderer, L("Replace")) {}
        replaceAll = TextButton(renderer, L("Replace All")) {}
        super.init()
        findField.fontSize = 13
        replaceField.fontSize = 13
        background.isHitTestVisible = false
        searchIcon.isHitTestVisible = false
        countLabel.isHitTestVisible = false
        for child in [background, divider, searchIcon, findField, matchCase, wholeWord, isRegex, countLabel, previous, next, close,
                      replaceField, replaceOne, replaceAll] as [Widget] {
            addChild(child)
        }
        findField.onChange = { [weak self] _ in self?.refresh(selectNearest: true) }
        findField.onSubmit = { [weak self] _ in self?.findNext() }
        replaceField.onSubmit = { [weak self] _ in self?.replaceCurrent() }
        for toggle in [matchCase, wholeWord, isRegex] {
            toggle.onChange = { [weak self] _ in self?.refresh(selectNearest: true) }
        }
        previous.onPress = { [weak self] in self?.findPrevious() }
        next.onPress = { [weak self] in self?.findNext() }
        close.onPress = { [weak self] in self?.onClose() }
        replaceOne.onPress = { [weak self] in self?.replaceCurrent() }
        replaceAll.onPress = { [weak self] in self?.replaceEverything() }
    }

    var preferredHeight: CGFloat { isOpen ? (showsReplace ? 72 : 38) : 0 }

    func attach(_ editor: CodeEditorWidget?) {
        self.editor = editor
        if isOpen { refresh(selectNearest: false) }
    }

    /// Opens the bar; a single-line selection in the editor becomes the query.
    func open(replace: Bool) {
        isOpen = true
        showsReplace = replace
        if let selected = editor?.selectedText, !selected.isEmpty, !selected.contains("\n") {
            findField.text = selected
        }
        refresh(selectNearest: false)
        setNeedsLayout()
    }

    func dismiss() {
        isOpen = false
        showsReplace = false
        setNeedsLayout()
    }

    private var query: String { findField.text }

    /// Nil while the regular expression is not finished.
    private var matcher: TextMatcher? {
        try? TextMatcher(query, .init(caseSensitive: matchCase.isOn, wholeWord: wholeWord.isOn, isRegex: isRegex.isOn))
    }

    private func matches(in editor: CodeEditorWidget) -> [(start: CodePosition, end: CodePosition)] {
        guard let matcher else { return [] }
        return editor.lines.enumerated().flatMap { index, line in
            matcher.ranges(in: line).map { range in
                let start = line.distance(from: line.startIndex, to: range.lowerBound)
                return (CodePosition(line: index, column: start),
                        CodePosition(line: index, column: start + line.distance(from: range.lowerBound, to: range.upperBound)))
            }
        }
    }

    func refresh(selectNearest: Bool) {
        guard let editor, !query.isEmpty else {
            matchCount = 0
            updateCount()
            return
        }
        let matches = matches(in: editor)
        matchCount = matches.count
        if selectNearest, !matches.isEmpty {
            let caret = editor.selectionRange?.start ?? CodePosition(line: editor.cursorLine, column: editor.cursorColumn)
            currentIndex = matches.firstIndex { $0.start >= caret } ?? 0
            select(matches[currentIndex])
        } else {
            currentIndex = min(currentIndex, max(0, matches.count - 1))
        }
        updateCount()
    }

    func findNext() { step(1) }
    func findPrevious() { step(-1) }

    private func step(_ delta: Int) {
        guard let editor, !query.isEmpty else { return }
        let matches = matches(in: editor)
        matchCount = matches.count
        guard !matches.isEmpty else { updateCount(); return }
        currentIndex = (currentIndex + delta + matches.count) % matches.count
        select(matches[currentIndex])
        updateCount()
    }

    private func select(_ match: (start: CodePosition, end: CodePosition)) {
        editor?.select(from: match.start, to: match.end)
    }

    private func replaceCurrent() {
        guard let editor, editor.isEditable, let matcher else { return }
        let found = matches(in: editor)
        let caret = editor.selectionRange?.start ?? CodePosition(line: editor.cursorLine, column: editor.cursorColumn)
        guard let match = found.first(where: { $0.start >= caret }) ?? found.first else { return }
        let line = editor.lines[match.start.line]
        let replacements = matcher.replacements(in: line, with: replaceField.text)
        guard let text = replacements.first(where: { line.distance(from: line.startIndex, to: $0.range.lowerBound) == match.start.column })?.text
        else { return }
        select(match)
        editor.insertString(text)
        refresh(selectNearest: true)
    }

    private func replaceEverything() {
        guard let editor, editor.isEditable, let matcher, matchCount > 0 else { return }
        onBeforeReplaceAll?()
        var count = 0
        editor.replaceText(editor.lines.map { line in
            let replacements = matcher.replacements(in: line, with: replaceField.text)
            guard !replacements.isEmpty else { return line }
            count += replacements.count
            var result = "", end = line.startIndex
            for (range, text) in replacements {
                result += line[end..<range.lowerBound] + text
                end = range.upperBound
            }
            return result + line[end...]
        }.joined(separator: "\n"))
        refresh(selectNearest: false)
        countLabel.string = count == 1 ? L("1 replaced") : L("\(count) replaced")
        countLabel.role = .muted
        setNeedsLayout()
    }

    private func updateCount() {
        if query.isEmpty {
            countLabel.string = ""
        } else if matcher == nil {
            countLabel.string = L("Bad pattern")
        } else if matchCount == 0 {
            countLabel.string = L("No results")
        } else {
            countLabel.string = "\(currentIndex + 1)/\(matchCount)"
        }
        countLabel.role = !query.isEmpty && matchCount == 0 ? .accent : .muted
        replaceOne.isEnabled = matchCount > 0
        replaceAll.isEnabled = matchCount > 0
        setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: proposed.width.isFinite ? proposed.width : 600, height: preferredHeight)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let all: [Widget] = [background, divider, searchIcon, findField, matchCase, wholeWord, isRegex, countLabel, previous, next, close,
                             replaceField, replaceOne, replaceAll]
        guard isOpen, bounds.height > 0 else {
            for child in all { child.frame = .zero }
            return
        }
        let palette = ChillPalette.of(theme)
        background.frame = bounds
        background.color = palette.island
        divider.frame = CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
        divider.layout()
        searchIcon.color = palette.textSecondary

        let rowH: CGFloat = 26
        let closeX = max(8, bounds.width - 32)
        let countSize = countLabel.layoutSize(CGSize(width: 120, height: rowH))
        let countW = max(56, ceil(countSize.width) + 4)
        // Reserve room for right-side controls so buttons never overflow or overlap close.
        let oneSize = replaceOne.sizeThatFits(.zero)
        let allSize = replaceAll.sizeThatFits(.zero)
        let topControlsW: CGFloat = 6 + 26 + 28 + 28 + 6 + countW + 6 + 24 + 2 + 24 + 8 + 32
        let replaceControlsW: CGFloat = showsReplace ? (6 + oneSize.width + 6 + allSize.width + 12) : 0
        let maxFieldW = max(100, bounds.width - 32 - max(topControlsW, replaceControlsW))
        let fieldW = min(360, min(maxFieldW, max(120, bounds.width * 0.42)))

        var y: CGFloat = 6
        searchIcon.frame = CGRect(x: 12, y: y + 6, width: 14, height: 14)
        searchIcon.layout()
        findField.frame = CGRect(x: 32, y: y, width: fieldW, height: rowH)
        findField.layout()
        var x = 32 + fieldW + 6
        for toggle in [matchCase, wholeWord, isRegex] {
            toggle.frame = CGRect(x: x, y: y + 1, width: 26, height: 24)
            toggle.layout()
            x += 28
        }
        x += 4
        countLabel.frame = CGRect(x: x, y: y, width: countW, height: rowH)
        countLabel.layout()
        x += countW + 6
        previous.frame = CGRect(x: x, y: y + 1, width: 24, height: 24)
        previous.layout()
        next.frame = CGRect(x: x + 26, y: y + 1, width: 24, height: 24)
        next.layout()
        close.frame = CGRect(x: closeX, y: y + 1, width: 24, height: 24)
        close.layout()

        if showsReplace {
            y += 34
            replaceField.frame = CGRect(x: 32, y: y, width: fieldW, height: rowH)
            replaceField.layout()
            replaceOne.frame = CGRect(x: 32 + fieldW + 6, y: y + 1, width: oneSize.width, height: 24)
            replaceOne.layout()
            replaceAll.frame = CGRect(x: replaceOne.frame.maxX + 6, y: y + 1, width: allSize.width, height: 24)
            replaceAll.layout()
        } else {
            for child in [replaceField, replaceOne, replaceAll] as [Widget] { child.frame = .zero }
        }
    }
}
