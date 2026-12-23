import AlloyApp
import ChillItCore
import Foundation

/// Modal preview overlay for LSP `WorkspaceEdit` (Rename & Code Actions):
/// lists affected files and resource operations with checkboxes on the left,
/// shows the unified/side-by-side diff on the right, and lets the user Apply or Cancel.
final class RefactoringPreviewOverlay: Widget {
    var onApply: (LSPWorkspaceEdit) -> Void = { _ in }
    var onCancel: () -> Void = {}

    private let renderer: TextRenderer
    private let titleText: String
    private var changes: [RefactoringFileChange]
    private var selectedIndex: Int = 0

    private let scrim = RectangleWidget()
    private let border = RectangleWidget()
    private let card = RectangleWidget()
    private let headerDivider = Surface(.divider)
    private let sidebarDivider = Surface(.divider)
    private let titleLabel: Label
    private let summaryLabel: Label
    private let cancelButton: PrimaryButton
    private let applyButton: PrimaryButton
    private let list: VirtualListWidget
    private var diffView: DiffViewerWidget?
    private let infoLabel: Label

    init(renderer: TextRenderer, title: String, changes: [RefactoringFileChange]) {
        self.renderer = renderer
        self.titleText = title
        self.changes = changes
        self.titleLabel = Label(renderer, L("Preview · \(title)"), size: 14, role: .primary)
        self.summaryLabel = Label(renderer, "", size: 12, role: .muted)
        self.cancelButton = PrimaryButton(renderer, title: L("Cancel"), style: .secondary) {}
        self.applyButton = PrimaryButton(renderer, title: L("Apply")) {}
        self.list = VirtualListWidget(itemCount: changes.count, rowHeight: 38, rowSpacing: 2) { _ in Widget() }
        self.infoLabel = Label(renderer, "", size: 13, role: .muted)
        super.init()

        for w in [scrim, border, card, headerDivider, sidebarDivider, titleLabel, summaryLabel,
                  cancelButton, applyButton, list, infoLabel] as [Widget] {
            addChild(w)
        }
        for w in [scrim, border, card, titleLabel, summaryLabel, infoLabel] as [Widget] {
            w.isHitTestVisible = false
        }

        cancelButton.onPress = { [weak self] in self?.onCancel() }
        applyButton.onPress = { [weak self] in
            guard let self else { return }
            self.onApply(RefactoringPlan.filteredEdit(from: self.changes))
        }

        updateSummary()
        reloadList()
        select(0)
    }

    private func updateSummary() {
        let included = changes.filter(\.isIncluded).count
        summaryLabel.string = L("\(included) of \(changes.count) selected")
        applyButton.isEnabled = included > 0
    }

    private func reloadList() {
        list.reloadData(itemCount: changes.count) { [weak self] index in
            guard let self, self.changes.indices.contains(index) else { return Widget() }
            let item = self.changes[index]
            return RefactoringFileRow(
                renderer: self.renderer,
                title: item.displayTitle,
                isChecked: item.isIncluded,
                isSelected: index == self.selectedIndex,
                onToggle: { [weak self] in
                    guard let self, self.changes.indices.contains(index) else { return }
                    self.changes[index].isIncluded.toggle()
                    self.updateSummary()
                    self.reloadList()
                },
                onSelect: { [weak self] in
                    self?.select(index)
                }
            )
        }
    }

    private func select(_ index: Int) {
        diffView?.removeFromParent()
        diffView = nil
        guard changes.indices.contains(index) else {
            infoLabel.string = L("No changes to preview.")
            setNeedsLayout()
            return
        }
        selectedIndex = index
        let item = changes[index]
        if !item.unifiedDiff.isEmpty {
            infoLabel.string = ""
            let viewer = DiffViewerWidget(renderer: renderer, path: item.url.lastPathComponent, rawDiff: item.unifiedDiff, comparison: .preview)
            addChild(viewer)
            diffView = viewer
        } else {
            infoLabel.string = item.displayTitle
        }
        reloadList()
        setNeedsLayout()
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool {
        if !card.frame.contains(localPoint) {
            onCancel()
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
        titleLabel.frame = CGRect(x: rect.minX + 16, y: rect.minY + 12, width: rect.width - 320, height: 22)
        titleLabel.layout()

        let applyW = applyButton.sizeThatFits(CGSize(width: 110, height: 28)).width
        let cancelW = cancelButton.sizeThatFits(CGSize(width: 110, height: 28)).width
        applyButton.frame = CGRect(x: rect.maxX - 16 - applyW, y: rect.minY + 9, width: applyW, height: 28)
        applyButton.layout()
        cancelButton.frame = CGRect(x: applyButton.frame.minX - 8 - cancelW, y: rect.minY + 9, width: cancelW, height: 28)
        cancelButton.layout()

        let sumSize = summaryLabel.layoutSize(CGSize(width: 160, height: 20))
        summaryLabel.frame = CGRect(x: cancelButton.frame.minX - 14 - sumSize.width, y: rect.minY + 13,
                                    width: sumSize.width, height: 20)
        summaryLabel.layout()

        headerDivider.frame = CGRect(x: rect.minX, y: rect.minY + headerH, width: rect.width, height: 1)

        let bodyY = rect.minY + headerH + 1
        let bodyH = max(0, rect.height - headerH - 1)
        let sidebarW: CGFloat = min(290, max(210, rect.width * 0.28))

        list.frame = CGRect(x: rect.minX + 8, y: bodyY + 8, width: sidebarW - 16, height: max(0, bodyH - 16))
        list.layout()
        sidebarDivider.frame = CGRect(x: rect.minX + sidebarW, y: bodyY, width: 1, height: bodyH)

        if let diffView {
            infoLabel.frame = .zero
            diffView.frame = CGRect(x: rect.minX + sidebarW + 1, y: bodyY,
                                    width: max(0, rect.width - sidebarW - 1), height: bodyH)
            diffView.layout()
        } else {
            let iSize = infoLabel.layoutSize(CGSize(width: max(0, rect.width - sidebarW - 40), height: 30))
            infoLabel.frame = CGRect(x: rect.minX + sidebarW + (rect.width - sidebarW - iSize.width) / 2,
                                     y: bodyY + bodyH / 2 - iSize.height / 2,
                                     width: iSize.width, height: iSize.height)
            infoLabel.layout()
        }
    }
}

private final class RefactoringFileRow: Widget {
    private let bg = RectangleWidget()
    private let checkBox = RectangleWidget()
    private let checkIcon = AssetIcon(.check, size: 10)
    private let titleLabel: Label
    private let isChecked: Bool
    private let isSelected: Bool
    private let onToggle: () -> Void
    private let onSelect: () -> Void
    private var hovered = false { didSet { if hovered != oldValue { setNeedsLayout() } } }

    init(renderer: TextRenderer, title: String, isChecked: Bool, isSelected: Bool,
         onToggle: @escaping () -> Void, onSelect: @escaping () -> Void) {
        self.titleLabel = Label(renderer, title, size: 12, role: isChecked ? .primary : .muted)
        self.isChecked = isChecked
        self.isSelected = isSelected
        self.onToggle = onToggle
        self.onSelect = onSelect
        super.init()
        cursor = .pointingHand
        for w in [bg, checkBox, checkIcon, titleLabel] as [Widget] { w.isHitTestVisible = false; addChild(w) }
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        bg.frame = bounds
        bg.cornerRadius = 6
        bg.color = isSelected ? palette.tabSelected : (hovered ? palette.hover : .zero)

        checkBox.frame = CGRect(x: 8, y: ((bounds.height - 15) / 2).rounded(), width: 15, height: 15)
        checkBox.cornerRadius = 3
        checkBox.color = isChecked ? palette.accent : palette.border
        if isChecked {
            checkIcon.color = palette.onAccent
            checkIcon.frame = checkBox.frame.insetBy(dx: 2.5, dy: 2.5)
            checkIcon.layout()
        } else {
            checkIcon.frame = .zero
        }
        titleLabel.frame = CGRect(x: 30, y: 0, width: max(0, bounds.width - 36), height: bounds.height)
        titleLabel.layout()
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        guard bounds.contains(localPoint) else { return true }
        if localPoint.x < 28 {
            onToggle()
        } else {
            onSelect()
        }
        return true
    }
}

/// Inline rename field anchored directly at the symbol's position in the editor.
final class InlineRenamePopup: Widget {
    let field: TextField
    private let anchor: CGPoint
    private let border = RectangleWidget()
    private let card = RectangleWidget()
    private let hintLabel: Label
    private let onSubmit: (String) -> Void
    private let onDismiss: () -> Void

    init(
        renderer: TextRenderer,
        symbolName: String,
        anchor: CGPoint,
        onSubmit: @escaping (String) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.anchor = anchor
        self.onSubmit = onSubmit
        self.onDismiss = onDismiss
        let mono = FontRegistry.shared.renderer(for: .mono) ?? renderer
        self.field = TextField(textRenderer: mono, placeholder: L("New name"))
        self.hintLabel = Label(renderer, L("Enter to rename · Esc to cancel"), size: 10.5, role: .muted)
        super.init()

        border.isHitTestVisible = false
        card.isHitTestVisible = false
        hintLabel.isHitTestVisible = false
        field.text = symbolName
        field.fontSize = 13
        field.onSubmit = { [weak self] value in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { self?.onSubmit(trimmed) } else { self?.onDismiss() }
        }

        addChild(border)
        addChild(card)
        addChild(field)
        addChild(hintLabel)
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool {
        if !card.frame.contains(localPoint) {
            onDismiss()
        }
        return true
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let width: CGFloat = 260
        let height: CGFloat = 54
        var x = anchor.x - 4
        var y = anchor.y - 4
        if x + width > bounds.width - 12 { x = max(12, bounds.width - width - 12) }
        if y + height > bounds.height - 12 { y = max(12, anchor.y - height - 4) }
        let rect = CGRect(x: x.rounded(), y: y.rounded(), width: width, height: height)

        border.frame = rect.insetBy(dx: -1, dy: -1)
        border.cornerRadius = 8
        border.color = palette.accent
        card.frame = rect
        card.cornerRadius = 7
        card.color = palette.overlay

        field.frame = CGRect(x: rect.minX + 6, y: rect.minY + 6, width: rect.width - 12, height: 26)
        field.layout()
        hintLabel.frame = CGRect(x: rect.minX + 8, y: rect.minY + 34, width: rect.width - 16, height: 15)
        hintLabel.layout()
    }
}
