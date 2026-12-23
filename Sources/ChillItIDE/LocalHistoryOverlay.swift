import AlloyApp
import ChillItCore
import Foundation

/// Modal overlay showing local file or folder history with a live `DiffViewerWidget`
/// and Revert / Restore Deleted File actions.
final class LocalHistoryOverlay: Widget {
    var onClose: () -> Void = {}
    var onRevert: (LocalHistoryEntry, String) -> Void = { _, _ in }

    private let renderer: TextRenderer
    private let store: LocalHistoryStore
    private let targetTitle: String
    private let isFolder: Bool
    private let currentTextProvider: (LocalHistoryEntry) -> String?
    private var entries: [LocalHistoryEntry]
    private var selectedIndex: Int = 0

    private let scrim = RectangleWidget()
    private let border = RectangleWidget()
    private let card = RectangleWidget()
    private let headerDivider = Surface(.divider)
    private let sidebarDivider = Surface(.divider)
    private let titleLabel: Label
    private let subtitleLabel: Label
    private let closeButton: IconButton
    private let revertButton: PrimaryButton
    private let list: VirtualListWidget
    private var diffView: DiffViewerWidget?
    private let emptyLabel: Label

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Localization.locale
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    init(
        renderer: TextRenderer,
        store: LocalHistoryStore,
        title: String,
        isFolder: Bool,
        entries: [LocalHistoryEntry],
        currentTextProvider: @escaping (LocalHistoryEntry) -> String?
    ) {
        self.renderer = renderer
        self.store = store
        self.targetTitle = title
        self.isFolder = isFolder
        self.entries = entries
        self.currentTextProvider = currentTextProvider

        self.titleLabel = Label(renderer, L("Local History · \(title)"), size: 14, role: .primary)
        self.subtitleLabel = Label(renderer, L("\(entries.count) snapshot\(entries.count == 1 ? "" : "s")"), size: 12, role: .muted)
        self.closeButton = IconButton(.close, side: 26, iconSize: 13, accessibility: L("Close")) {}
        self.revertButton = PrimaryButton(renderer, title: L("Revert")) {}
        self.list = VirtualListWidget(itemCount: entries.count, rowHeight: 46, rowSpacing: 2) { _ in Widget() }
        self.emptyLabel = Label(renderer, L("No local history recorded yet."), size: 13, role: .muted)
        super.init()

        for w in [scrim, border, card, headerDivider, sidebarDivider, titleLabel, subtitleLabel,
                  closeButton, revertButton, list, emptyLabel] as [Widget] {
            addChild(w)
        }
        scrim.isHitTestVisible = false
        border.isHitTestVisible = false
        card.isHitTestVisible = false
        titleLabel.isHitTestVisible = false
        subtitleLabel.isHitTestVisible = false
        emptyLabel.isHitTestVisible = false

        closeButton.onPress = { [weak self] in self?.onClose() }
        revertButton.onPress = { [weak self] in self?.performRevert() }

        reloadList()
        select(0)
    }

    private func reloadList() {
        list.reloadData(itemCount: entries.count) { [weak self] index in
            guard let self, self.entries.indices.contains(index) else { return Widget() }
            let entry = self.entries[index]
            let isDeletedNow = !FileManager.default.fileExists(atPath: entry.path)
            let subtitle = Self.dateFormatter.string(from: entry.timestamp)
                + (self.isFolder ? " · \(entry.fileName)" : "")
                + (isDeletedNow ? " (deleted)" : "")
            return LocalHistoryRow(
                renderer: self.renderer,
                title: entry.label,
                subtitle: subtitle,
                isDeleted: isDeletedNow,
                isSelected: index == self.selectedIndex
            ) { [weak self] in
                self?.select(index)
            }
        }
    }

    private func select(_ index: Int) {
        diffView?.removeFromParent()
        diffView = nil
        guard entries.indices.contains(index) else {
            revertButton.isEnabled = false
            setNeedsLayout()
            return
        }
        selectedIndex = index
        let entry = entries[index]
        let isDeletedNow = !FileManager.default.fileExists(atPath: entry.path)
        revertButton.title = isDeletedNow ? L("Restore Deleted File") : L("Revert")
        revertButton.isEnabled = true

        let currentText = currentTextProvider(entry) ?? ""
        let rawDiff = store.unifiedDiff(entry: entry, against: currentText)
        let viewer = DiffViewerWidget(renderer: renderer, path: entry.fileName, rawDiff: rawDiff, comparison: .history)
        addChild(viewer)
        diffView = viewer
        reloadList()
        setNeedsLayout()
    }

    private func performRevert() {
        guard entries.indices.contains(selectedIndex) else { return }
        let entry = entries[selectedIndex]
        guard let restored = store.text(for: entry) else { return }
        onRevert(entry, restored)
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool {
        if !card.frame.contains(localPoint) {
            onClose()
            return true
        }
        return true
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        scrim.frame = bounds
        scrim.color = palette.scrim

        let w = min(max(640, bounds.width - 80), 1160)
        let h = min(max(420, bounds.height - 80), 760)
        let rect = CGRect(x: ((bounds.width - w) / 2).rounded(), y: ((bounds.height - h) / 2).rounded(), width: w, height: h)
        border.frame = rect.insetBy(dx: -1, dy: -1)
        border.cornerRadius = 11
        border.color = palette.border

        card.frame = rect
        card.cornerRadius = 10
        card.color = palette.overlay

        let headerH: CGFloat = 46
        titleLabel.frame = CGRect(x: rect.minX + 16, y: rect.minY + 12, width: rect.width - 280, height: 22)
        titleLabel.layout()

        let subSize = subtitleLabel.layoutSize(CGSize(width: 140, height: 20))
        subtitleLabel.frame = CGRect(x: rect.maxX - 180 - subSize.width, y: rect.minY + 13, width: subSize.width, height: 20)
        subtitleLabel.layout()

        let revertSize = revertButton.sizeThatFits(CGSize(width: 160, height: 28))
        revertButton.frame = CGRect(x: rect.maxX - 44 - revertSize.width, y: rect.minY + 9, width: revertSize.width, height: 28)
        revertButton.layout()

        closeButton.frame = CGRect(x: rect.maxX - 36, y: rect.minY + 10, width: 26, height: 26)
        closeButton.layout()

        headerDivider.frame = CGRect(x: rect.minX, y: rect.minY + headerH, width: rect.width, height: 1)

        let bodyY = rect.minY + headerH + 1
        let bodyH = max(0, rect.height - headerH - 1)
        let sidebarW: CGFloat = min(280, max(200, rect.width * 0.28))

        if entries.isEmpty {
            list.frame = .zero
            sidebarDivider.frame = .zero
            let eSize = emptyLabel.layoutSize(CGSize(width: rect.width - 40, height: 30))
            emptyLabel.frame = CGRect(x: rect.midX - eSize.width / 2, y: bodyY + bodyH / 2 - eSize.height / 2,
                                      width: eSize.width, height: eSize.height)
            emptyLabel.layout()
        } else {
            emptyLabel.frame = .zero
            list.frame = CGRect(x: rect.minX + 8, y: bodyY + 8, width: sidebarW - 16, height: max(0, bodyH - 16))
            list.layout()
            sidebarDivider.frame = CGRect(x: rect.minX + sidebarW, y: bodyY, width: 1, height: bodyH)
            if let diffView {
                diffView.frame = CGRect(x: rect.minX + sidebarW + 1, y: bodyY,
                                        width: max(0, rect.width - sidebarW - 1), height: bodyH)
                diffView.layout()
            }
        }
    }
}

private final class LocalHistoryRow: Widget {
    private let bg = RectangleWidget()
    private let titleLabel: Label
    private let subtitleLabel: Label
    private let isSelected: Bool
    private let onPress: () -> Void
    private var hovered = false { didSet { if hovered != oldValue { setNeedsLayout() } } }

    init(renderer: TextRenderer, title: String, subtitle: String, isDeleted: Bool, isSelected: Bool,
         onPress: @escaping () -> Void) {
        self.titleLabel = Label(renderer, title, size: 12, role: isDeleted ? .accent : .primary)
        self.subtitleLabel = Label(renderer, subtitle, size: 11, role: .muted)
        self.isSelected = isSelected
        self.onPress = onPress
        super.init()
        cursor = .pointingHand
        bg.isHitTestVisible = false
        titleLabel.isHitTestVisible = false
        subtitleLabel.isHitTestVisible = false
        addChild(bg)
        addChild(titleLabel)
        addChild(subtitleLabel)
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        bg.frame = bounds
        bg.cornerRadius = 6
        bg.color = isSelected ? palette.tabSelected : (hovered ? palette.hover : .zero)
        titleLabel.frame = CGRect(x: 10, y: 5, width: max(0, bounds.width - 20), height: 18)
        titleLabel.layout()
        subtitleLabel.frame = CGRect(x: 10, y: 24, width: max(0, bounds.width - 20), height: 16)
        subtitleLabel.layout()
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
