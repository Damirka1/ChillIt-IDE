import AlloyApp
import ChillItCore
import Foundation

/// Usages of a declaration in a small card under its CodeLens link: file icon, the line with
/// the symbol highlighted, and `File.cs:12` on the right. Enter or a click opens a usage; the
/// search button moves the list to the Find Usages window for filtering.
final class UsagesPopup: Widget {
    struct Item {
        let url: URL
        let line: Int
        let column: Int
        let preview: String
        let location: String
    }

    var onOpen: (Item) -> Void = { _ in }
    var onShowAll: () -> Void = {}
    var onDismiss: () -> Void = {}

    private static let headerHeight: CGFloat = 32
    private static let rowPitch: CGFloat = 25

    private let chrome = PopupCardChrome()
    private let titleLabel: TextWidget
    private let showAllBtn: IconButton
    private let closeBtn: IconButton
    private let list: TreeViewWidget
    private let items: [Item]
    private let anchor: CGPoint
    private(set) var cardFrame: CGRect = .zero

    init(renderer: TextRenderer, symbol: String, items: [Item], anchor: CGPoint, dark: Bool, palette: ChillPalette) {
        self.items = items
        self.anchor = anchor
        titleLabel = TextWidget(textRenderer: renderer)
        titleLabel.fontSize = 12
        titleLabel.isHitTestVisible = false
        let mono = FontRegistry.shared.renderer(for: .mono) ?? renderer
        list = TreeViewWidget(textRenderer: mono, rowHeight: 24)
        showAllBtn = IconButton(.search, side: 22, iconSize: 13, accessibility: L("Show in Find Usages")) {}
        closeBtn = IconButton(.close, side: 22, iconSize: 12, accessibility: L("Close")) {}
        super.init()

        let count = items.count
        titleLabel.spans = [
            TextSpan(L("\(count) usage\(count == 1 ? "" : "s") of "), color: palette.textSecondary),
            TextSpan(symbol, color: palette.textHeading)
        ]
        list.fontSize = 12
        list.nodes = items.enumerated().map { index, item in
            let name = item.url.lastPathComponent
            let badge = ChillPalette.fileBadge(for: name)
            return TreeViewWidget.Node(
                id: AnyHashable(index),
                title: item.preview,
                icon: badge.icon,
                iconColor: badge.color,
                badgeText: badge.badge,
                iconTexture: ChillIcons.shared.fileIcon(forFileName: name, dark: dark),
                titleSpans: Self.highlight(symbol, in: item.preview, palette: palette),
                trailingText: item.location
            )
        }
        list.isPanelFocused = true
        if !items.isEmpty { list.selectedID = AnyHashable(0) }
        // A click activates; `onSelect` also fires for arrow keys, which must only move.
        list.onActivate = { [weak self] id in self?.open(id) }

        chrome.install(in: self)
        addChild(titleLabel)
        addChild(showAllBtn)
        addChild(closeBtn)
        addChild(list)
        showAllBtn.onPress = { [weak self] in self?.onShowAll() }
        closeBtn.onPress = { [weak self] in self?.onDismiss() }
    }

    private static func highlight(_ symbol: String, in preview: String, palette: ChillPalette) -> [TextSpan] {
        guard !symbol.isEmpty, let range = preview.range(of: symbol) else {
            return [TextSpan(preview, color: palette.text)]
        }
        return [
            TextSpan(String(preview[..<range.lowerBound]), color: palette.text),
            TextSpan(String(preview[range]), color: palette.accent),
            TextSpan(String(preview[range.upperBound...]), color: palette.text)
        ]
    }

    private func open(_ id: AnyHashable) {
        guard let index = id.base as? Int, items.indices.contains(index) else { return }
        onOpen(items[index])
    }

    /// Enter opens the selected usage; arrows move through the list.
    func handleKey(_ event: KeyEvent) -> Bool {
        guard event.phase == .down else { return false }
        let current = (list.selectedID?.base as? Int) ?? 0
        switch event.key {
        case .return:
            open(AnyHashable(current))
        case .down:
            list.selectedID = AnyHashable(min(items.count - 1, current + 1))
        case .up:
            list.selectedID = AnyHashable(max(0, current - 1))
        default:
            return false
        }
        return true
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func hitTest(_ point: CGPoint) -> Widget? {
        // Outside the card the popup takes the click, to close itself.
        guard cardFrame.contains(point) else { return self }
        return super.hitTest(point) ?? self
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool {
        if !cardFrame.contains(localPoint) { onDismiss() }
        return true
    }

    override func layoutSubviews() {
        let headerH = Self.headerHeight
        let w = min(640, max(380, bounds.width * 0.5))
        let rows = CGFloat(min(12, max(1, items.count)))
        let h = headerH + 1 + rows * Self.rowPitch + 10
        let x = max(8, min(anchor.x - 8, bounds.width - w - 8))
        let below = anchor.y + 2
        let y = below + h <= bounds.height - 8 ? below : max(8, anchor.y - 18 - h)
        cardFrame = CGRect(x: x.rounded(), y: y.rounded(), width: w, height: h)
        chrome.layout(card: cardFrame, headerHeight: headerH, highlighted: false, theme: theme)

        let c = cardFrame
        closeBtn.frame = CGRect(x: c.maxX - 28, y: c.minY + 5, width: 22, height: 22)
        closeBtn.layout()
        showAllBtn.frame = CGRect(x: c.maxX - 52, y: c.minY + 5, width: 22, height: 22)
        showAllBtn.layout()
        titleLabel.frame = CGRect(x: c.minX + 12, y: c.minY, width: max(40, c.width - 72), height: headerH)
        titleLabel.layout()
        list.frame = CGRect(x: c.minX + 4, y: c.minY + headerH + 5, width: c.width - 8, height: max(0, c.height - headerH - 10))
        list.layout()
    }
}
