import AlloyApp
import ChillItCore
import Foundation

/// What is under the tabs: one file, or two next to each other. The commands go to the active half.
final class EditorSplit: Widget {
    /// A half was chosen by its header, or closed.
    var onSelect: (String) -> Void = { _ in }
    var onClose: (String) -> Void = { _ in }
    private let halves: [EditorHalf]
    private(set) var active = 0
    private var splitter: SplitViewWidget?
    private(set) var axis: WidgetAxis = .horizontal

    init(renderer: TextRenderer) {
        halves = [EditorHalf(renderer: renderer), EditorHalf(renderer: renderer)]
        super.init()
        addChild(halves[0])
        for half in halves {
            half.onSelect = { [weak self, weak half] in half?.id.map { self?.onSelect($0) } }
            half.onClose = { [weak self, weak half] in half?.id.map { self?.onClose($0) } }
        }
    }

    /// Where the active file is, without the header of its half.
    var activeContent: CGRect {
        guard isSplit else { return bounds }
        let half = halves[active].absoluteFrame, header = EditorHalf.headerHeight
        return CGRect(x: half.minX - absoluteFrame.minX, y: half.minY - absoluteFrame.minY + header,
                      width: half.width, height: max(0, half.height - header))
    }
    var isSplit: Bool { splitter != nil }
    /// The file in the half without the commands.
    var otherID: String? { isSplit ? halves[1 - active].id : nil }
    var isActiveSecond: Bool { isSplit && active == 1 }
    var fraction: CGFloat { splitter?.fraction ?? 0.5 }

    func setActive(id: String?, title: String, _ widget: Widget) { halves[active].set(id: id, title: title, widget) }

    /// The half with this file takes the commands. False when neither has it.
    func activate(_ id: String) -> Bool {
        guard isSplit, let index = halves.firstIndex(where: { $0.id == id }) else { return false }
        active = index
        for (i, half) in halves.enumerated() { half.isActive = i == active }
        return true
    }

    /// Opens the other half with this file next to the active one.
    func split(_ axis: WidgetAxis, otherID: String, title: String, _ widget: Widget, otherFirst: Bool, fraction: CGFloat = 0.5) {
        if !isSplit, otherFirst != (active == 1) {
            // The active half keeps its content and moves over.
            let (id, title, content) = halves[active].take()
            active = otherFirst ? 1 : 0
            if let content { halves[active].set(id: id, title: title, content) }
        }
        halves[1 - active].set(id: otherID, title: title, widget)
        arrange(axis, fraction: fraction)
    }

    func turn() { if isSplit { arrange(axis == .horizontal ? .vertical : .horizontal, fraction: fraction) } }

    private func arrange(_ axis: WidgetAxis, fraction: CGFloat) {
        self.axis = axis
        removeAllChildren()
        for half in halves { half.removeFromParent() }
        let splitter = SplitViewWidget(axis: axis, fraction: fraction, first: halves[0], second: halves[1])
        splitter.minFirst = 120
        splitter.minSecond = 120
        splitter.dividerThickness = 5
        splitter.dividerLineThickness = 1
        splitter.onFractionChange = { [weak self] _ in self?.parent?.setNeedsLayout() }
        self.splitter = splitter
        addChild(splitter)
        for (i, half) in halves.enumerated() { half.isSplit = true; half.isActive = i == active }
        setNeedsLayout()
    }

    /// Back to one file: the active one.
    func unsplit() {
        guard isSplit else { return }
        _ = halves[1 - active].take()
        removeAllChildren()
        halves[active].removeFromParent()
        splitter = nil
        halves[active].isSplit = false
        addChild(halves[active])
        setNeedsLayout()
    }

    /// The file of the half that holds this widget.
    func id(holding widget: Widget) -> String? {
        var next: Widget? = widget
        while let current = next {
            if let half = current as? EditorHalf { return half.id }
            next = current.parent
        }
        return nil
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }
    override func environmentDidChange() { super.environmentDidChange(); setNeedsLayout() }
    override func layoutSubviews() {
        splitter?.dividerColor = ChillPalette.of(theme).border
        for child in children { child.frame = bounds; child.layout() }
    }
}

private final class EditorHalf: Widget {
    var onSelect: () -> Void = {}
    var onClose: () -> Void = {}
    private(set) var id: String?
    var isSplit = false { didSet { setNeedsLayout() } }
    var isActive = false { didSet { setNeedsLayout() } }
    private let content = ZStackWidget()
    private let line = RectangleWidget()
    private let title: Label
    private let close: IconButton
    static let headerHeight: CGFloat = 24

    init(renderer: TextRenderer) {
        title = Label(renderer, "", size: 11.5)
        close = IconButton(.close, side: 18, iconSize: 10, accessibility: L("Close This Half")) {}
        super.init()
        clipsToBounds = true
        for w in [line, title] as [Widget] { w.isHitTestVisible = false }
        for w in [line, title, close, content] as [Widget] { addChild(w) }
        close.onPress = { [weak self] in self?.onClose() }
    }

    func set(id: String?, title: String, _ widget: Widget) {
        self.id = id
        self.title.string = title
        content.removeAllChildren()
        widget.removeFromParent()
        content.addChild(widget)
        setNeedsLayout()
    }

    func take() -> (String?, String, Widget?) {
        let result = (id, title.string, content.children.first)
        content.removeAllChildren()
        id = nil
        return result
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }
    override func environmentDidChange() { super.environmentDidChange(); setNeedsLayout() }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme), h: CGFloat = isSplit ? Self.headerHeight : 0
        title.role = isActive ? .primary : .muted
        title.frame = isSplit ? CGRect(x: 12, y: 0, width: max(0, bounds.width - 44), height: h) : .zero
        close.frame = isSplit ? CGRect(x: bounds.width - 26, y: 3, width: 18, height: 18) : .zero
        line.frame = isSplit ? CGRect(x: 0, y: h - 1, width: bounds.width, height: 1) : .zero
        line.color = isActive ? palette.accent : palette.border
        content.frame = CGRect(x: 0, y: h, width: bounds.width, height: max(0, bounds.height - h))
        for child in children { child.layout() }
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool { isSplit && localPoint.y < Self.headerHeight }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        guard isSplit, localPoint.y < Self.headerHeight else { return false }
        onSelect()
        return true
    }
}
