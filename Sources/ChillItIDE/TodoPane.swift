import AlloyApp
import ChillItCore
import Foundation

/// The bookmarks and the TODO comments of the project, by file.
final class TodoPane: Widget {
    struct Mark: Equatable {
        let url: URL
        let path: String
        let line: Int
        let column: Int
        let text: String
        var isBookmark = false
    }

    var onCollapse: () -> Void = {}
    var onRefresh: () -> Void = {}
    var onOpen: (Mark) -> Void = { _ in }
    var onMenu: (Mark, CGPoint) -> Void = { _, _ in }
    private enum Row { case title(String, Int), mark(Mark) }
    private let renderer: TextRenderer
    private let titleLabel: Label
    private let note: Label
    private let empty: Label
    private let list: VirtualListWidget
    private let refreshButton: IconButton
    private let collapseButton: IconButton
    private var rows: [Row] = []
    private(set) var bookmarks: [Mark] = []
    private(set) var todos: [Mark] = []
    private var isTruncated = false

    init(renderer: TextRenderer) {
        self.renderer = renderer
        titleLabel = Label(renderer, "TODO", size: 13)
        note = Label(renderer, "", size: 11.5, role: .muted)
        empty = Label(renderer, "", size: 12, role: .muted)
        list = VirtualListWidget(itemCount: 0, rowHeight: 24, rowSpacing: 0) { _ in Widget() }
        refreshButton = IconButton(.refresh, side: 24, iconSize: 14, accessibility: L("Search Again")) {}
        collapseButton = IconButton(.minus, side: 24, iconSize: 14, accessibility: L("Hide TODO")) {}
        super.init()
        clipsToBounds = true
        for w in [titleLabel, note, empty] as [Widget] { w.isHitTestVisible = false }
        for w in [titleLabel, note, refreshButton, collapseButton, list, empty] as [Widget] { addChild(w) }
        refreshButton.onPress = { [weak self] in self?.onRefresh() }
        collapseButton.onPress = { [weak self] in self?.onCollapse() }
        reload()
    }

    func show(todos: [Mark], isTruncated: Bool) {
        self.todos = todos
        self.isTruncated = isTruncated
        reload()
    }

    func show(bookmarks: [Mark]) {
        guard bookmarks != self.bookmarks else { return }
        self.bookmarks = bookmarks
        reload()
    }

    private func reload() {
        rows = []
        if !bookmarks.isEmpty {
            rows.append(.title(L("Bookmarks"), bookmarks.count))
            rows += bookmarks.map(Row.mark)
        }
        var path: String?
        for (index, mark) in todos.enumerated() {
            if mark.path != path {
                path = mark.path
                rows.append(.title(mark.path, todos[index...].prefix { $0.path == mark.path }.count))
            }
            rows.append(.mark(mark))
        }
        note.string = todos.isEmpty ? "" : isTruncated ? L("the first \(todos.count)") : "\(todos.count)"
        empty.string = rows.isEmpty ? L("No TODO or FIXME comments and no bookmarks") : ""
        list.reloadData(itemCount: rows.count) { [weak self] index in
            guard let self, rows.indices.contains(index) else { return Widget() }
            switch rows[index] {
            case .title(let text, let count): return TodoTitleRow(renderer: renderer, text: text, count: count)
            case .mark(let mark):
                let row = TodoRow(renderer: renderer, mark: mark)
                row.onPress = { [weak self] in self?.onOpen(mark) }
                row.onMenu = { [weak self] in self?.onMenu(mark, $0) }
                return row
            }
        }
        setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }
    override func environmentDidChange() { super.environmentDidChange(); setNeedsLayout() }

    override func layoutSubviews() {
        let header: CGFloat = 36
        let size = titleLabel.layoutSize(CGSize(width: 200, height: header))
        titleLabel.frame = CGRect(x: 12, y: 0, width: size.width, height: header)
        note.frame = CGRect(x: titleLabel.frame.maxX + 8, y: 0, width: 160, height: header)
        collapseButton.frame = CGRect(x: bounds.width - 32, y: 6, width: 24, height: 24)
        refreshButton.frame = CGRect(x: bounds.width - 60, y: 6, width: 24, height: 24)
        list.frame = CGRect(x: 6, y: header, width: max(0, bounds.width - 12), height: max(0, bounds.height - header - 4))
        empty.frame = empty.string.isEmpty ? .zero : CGRect(x: 12, y: header + 4, width: max(0, bounds.width - 24), height: 20)
        for child in children { child.layout() }
    }
}

private final class TodoTitleRow: Widget {
    private let label: Label
    private let count: Label

    init(renderer: TextRenderer, text: String, count: Int) {
        label = Label(renderer, text, size: 12, role: .secondary)
        self.count = Label(renderer, "\(count)", size: 11, role: .muted)
        super.init()
        isHitTestVisible = false
        addChild(label)
        addChild(self.count)
    }

    override func layoutSubviews() {
        let width = min(ceil(label.layoutSize(CGSize(width: 2000, height: 24)).width), max(0, bounds.width - 60))
        label.frame = CGRect(x: 8, y: 0, width: width, height: bounds.height)
        count.frame = CGRect(x: label.frame.maxX + 8, y: 0, width: 40, height: bounds.height)
        for child in children { child.layout() }
    }
}

private final class TodoRow: Widget {
    var onPress: () -> Void = {}
    var onMenu: (CGPoint) -> Void = { _ in }
    private let mark: TodoPane.Mark
    private let background = RectangleWidget()
    private let line: Label
    private let text: Label
    private var hovered = false { didSet { setNeedsLayout() } }

    init(renderer: TextRenderer, mark: TodoPane.Mark) {
        self.mark = mark
        let mono = FontRegistry.shared.renderer(for: .mono) ?? renderer
        line = Label(renderer, mark.isBookmark ? "\(mark.url.lastPathComponent):\(mark.line + 1)" : "\(mark.line + 1)", size: 11, role: .muted)
        text = Label(mono, "", size: 12)
        super.init()
        cursor = .pointingHand
        accessibilityLabel = mark.text
        for w in [background, line, text] as [Widget] { w.isHitTestVisible = false; addChild(w) }
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        background.frame = bounds
        background.cornerRadius = 5
        background.color = hovered ? palette.hover : .zero
        let lineWidth: CGFloat = mark.isBookmark ? 170 : 40
        line.frame = CGRect(x: 22, y: 0, width: lineWidth, height: bounds.height)
        // The word itself stands out: a TODO is for later, a FIXME is wrong now.
        let words = [("FIXME", palette.danger), ("TODO", palette.warning)]
        if !mark.isBookmark, let (range, color) = words.lazy.compactMap({ word, color in self.mark.text.range(of: word).map { ($0, color) } }).first {
            var before = String(mark.text[..<range.lowerBound])
            // The comment counts: code before it gives way when the line is too long.
            if text.width(of: mark.text) > bounds.width - lineWidth - 38,
               let comment = ["//", "#", "/*", "--", "<!--"].compactMap({ before.range(of: $0, options: .backwards)?.lowerBound }).max(), comment > before.startIndex {
                before = "… " + before[comment...]
            }
            text.spans = [TextSpan(before, color: palette.textMuted), TextSpan(String(mark.text[range]), color: color),
                          TextSpan(String(mark.text[range.upperBound...]), color: palette.text)]
        } else { text.string = mark.text }
        text.frame = CGRect(x: line.frame.maxX + 8, y: 0, width: max(0, bounds.width - line.frame.maxX - 16), height: bounds.height)
        for child in children { child.layout() }
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func pointerDown(_ event: PointerEvent) -> Bool {
        if event.button == .secondary { onMenu(CGPoint(x: absoluteFrame.minX + event.position.x, y: absoluteFrame.minY + event.position.y)) }
        return true
    }
    override func pointerUp(_ event: PointerEvent) -> Bool {
        if event.button == .primary, bounds.contains(event.position) { onPress() }
        return true
    }
}
