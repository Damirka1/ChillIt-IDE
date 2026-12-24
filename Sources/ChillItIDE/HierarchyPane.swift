import AlloyApp
import ChillItCore
import Foundation

/// Who calls a function, or what it calls; the types above or under a type. Levels are read when they are opened.
final class HierarchyPane: Widget {
    var onCollapse: () -> Void = {}
    var onOpen: (LSPLocation) -> Void = { _ in }
    var onExpand: (Int, LSPHierarchy.Item) -> Void = { _, _ in }
    var onChange: (LSPHierarchy) -> Void = { _ in }
    var kind = LSPHierarchy.callers { didSet { updateTitle() } }
    private(set) var roots: [LSPHierarchy.Item]?
    private struct Entry { let item: LSPHierarchy.Item; let path: [String]; var children: [Int]? }
    private var entries: [Entry] = []
    private var top: [Int] = []
    let tree: TreeViewWidget
    private let titleLabel: Label
    private var title = ""
    private let first: TextToggle
    private let second: TextToggle
    private let collapseButton: IconButton

    init(renderer: TextRenderer) {
        tree = TreeViewWidget(textRenderer: renderer, rowHeight: 24)
        titleLabel = Label(renderer, L("Hierarchy"), size: 13)
        first = TextToggle(renderer, L("Callers"), accessibility: L("Callers"), isOn: true) { _ in }
        second = TextToggle(renderer, L("Callees"), accessibility: L("Callees")) { _ in }
        collapseButton = IconButton(.minus, side: 24, iconSize: 14, accessibility: L("Hide Hierarchy")) {}
        super.init()
        clipsToBounds = true
        titleLabel.isHitTestVisible = false
        for w in [titleLabel, first, second, collapseButton, tree] as [Widget] { addChild(w) }
        first.onChange = { [weak self] _ in self?.choose(first: true) }
        second.onChange = { [weak self] _ in self?.choose(first: false) }
        collapseButton.onPress = { [weak self] in self?.onCollapse() }
        tree.onExpansionChange = { [weak self] id, expanded in
            guard let self, expanded, let node = id.base as? Int, entries.indices.contains(node), entries[node].children == nil else { return }
            onExpand(node, entries[node].item)
        }
        tree.onActivate = { [weak self] id in
            guard let self, let node = id.base as? Int, entries.indices.contains(node) else { return }
            onOpen(entries[node].item.place)
        }
        updateTitle()
    }

    private func choose(first isFirst: Bool) {
        let wanted: LSPHierarchy = kind.isCalls ? (isFirst ? .callers : .callees) : (isFirst ? .supertypes : .subtypes)
        if wanted != kind { onChange(wanted) } else { updateTitle() }
    }

    private func updateTitle() {
        let isFirst = kind == .callers || kind == .supertypes
        first.setTitle(kind.isCalls ? L("Callers") : L("Supertypes"))
        second.setTitle(kind.isCalls ? L("Callees") : L("Subtypes"))
        first.setOn(isFirst)
        second.setOn(!isFirst)
        title = roots?.first.map { $0.name } ?? L("Hierarchy")
        setNeedsLayout()
    }

    func start(_ items: [LSPHierarchy.Item]) {
        roots = items
        entries = items.map { Entry(item: $0, path: [$0.key], children: nil) }
        top = Array(entries.indices)
        tree.expandedIDs = Set(top.map(AnyHashable.init))
        reload()
        updateTitle()
        for (index, item) in items.enumerated() { onExpand(index, item) }
    }

    func add(_ items: [LSPHierarchy.Item], under node: Int) {
        guard entries.indices.contains(node), entries[node].children == nil else { return }
        let start = entries.count, path = entries[node].path
        entries += items.map { item in
            // A function that leads to itself ends there: the tree would never end.
            Entry(item: item, path: path + [item.key], children: path.contains(item.key) ? [] : nil)
        }
        entries[node].children = Array(start..<entries.count)
        reload()
    }

    private func reload() {
        let palette = ChillPalette.of(theme)
        func node(_ index: Int) -> TreeViewWidget.Node {
            let entry = entries[index], item = entry.item
            var spans = [TextSpan(item.name + (item.count > 1 ? " ×\(item.count)" : ""), color: palette.text)]
            // The place first: what it belongs to may be long.
            spans.append(TextSpan("  \(item.place.url.lastPathComponent):\(item.place.line + 1)", color: palette.textSecondary))
            if let detail = item.detail, !detail.isEmpty { spans.append(TextSpan("  " + detail, color: palette.textMuted)) }
            return .init(id: index, title: spans.map(\.text).joined(), isExpandable: entry.children?.isEmpty != true,
                         isExpandedByDefault: false, children: (entry.children ?? []).map(node), titleSpans: spans)
        }
        tree.nodes = top.map(node)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }
    override func environmentDidChange() { super.environmentDidChange(); reload(); setNeedsLayout() }

    override func layoutSubviews() {
        let header: CGFloat = 36
        titleLabel.setString(title, truncatingTo: max(1, bounds.width * 0.45))
        let width = ceil(titleLabel.width(of: titleLabel.string)) + 1
        titleLabel.frame = CGRect(x: 12, y: 0, width: width, height: header)
        let one = first.sizeThatFits(.zero).width, two = second.sizeThatFits(.zero).width
        first.frame = CGRect(x: titleLabel.frame.maxX + 14, y: 6, width: one, height: 24)
        second.frame = CGRect(x: first.frame.maxX + 4, y: 6, width: two, height: 24)
        collapseButton.frame = CGRect(x: bounds.width - 32, y: 6, width: 24, height: 24)
        tree.frame = CGRect(x: 6, y: header, width: max(0, bounds.width - 12), height: max(0, bounds.height - header - 4))
        for child in children { child.layout() }
    }
}
