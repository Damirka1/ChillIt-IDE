import AlloyApp
import ChillItCore
import Foundation

/// Breakpoint settings in a small card next to the gutter dot: enabled, condition, hit count
/// and log message. Changes apply on Done, Enter, Escape or a click outside; Remove deletes it.
final class BreakpointPopup: Widget {
    var onApply: (SourceBreakpoint) -> Void = { _ in }
    var onRemove: () -> Void = {}
    var onDismiss: () -> Void = {}

    private static let headerHeight: CGFloat = 32
    private static let width: CGFloat = 360

    private let chrome = PopupCardChrome()
    private let titleLabel: TextWidget
    private let closeBtn: IconButton
    private let enabledBox: CheckboxWidget
    private let conditionLabel: Label
    private let hitLabel: Label
    private let logLabel: Label
    private let logHint: Label
    let conditionField: TextField
    private let hitField: TextField
    private let logField: TextField
    private let removeButton: PrimaryButton
    private let doneButton: PrimaryButton
    private let line: Int
    private let anchor: CGPoint
    private var isFinished = false
    private(set) var cardFrame: CGRect = .zero

    init(renderer: TextRenderer, fileName: String, breakpoint: SourceBreakpoint, anchor: CGPoint, palette: ChillPalette) {
        self.line = breakpoint.line
        self.anchor = anchor
        let mono = FontRegistry.shared.renderer(for: .mono) ?? renderer
        titleLabel = TextWidget(textRenderer: renderer)
        titleLabel.fontSize = 12
        titleLabel.isHitTestVisible = false
        titleLabel.spans = [
            TextSpan(L("Breakpoint  "), color: palette.textHeading),
            TextSpan("\(fileName):\(breakpoint.line + 1)", color: palette.textMuted)
        ]
        closeBtn = IconButton(.close, side: 22, iconSize: 12, accessibility: L("Close")) {}
        enabledBox = CheckboxWidget(textRenderer: renderer, isOn: breakpoint.isEnabled)
        enabledBox.label = L("Enabled")
        enabledBox.boxSize = 15
        conditionLabel = Label(renderer, L("Condition"), size: 11, role: .secondary)
        hitLabel = Label(renderer, L("Hit count"), size: 11, role: .secondary)
        logLabel = Label(renderer, L("Log message"), size: 11, role: .secondary)
        logHint = Label(renderer, L("Prints instead of stopping · {expression} is evaluated"), size: 10.5, role: .muted)
        conditionField = TextField(textRenderer: mono, placeholder: "i == 3")
        hitField = TextField(textRenderer: mono, placeholder: "3   or   >= 10")
        logField = TextField(textRenderer: mono, placeholder: "count = {count}")
        removeButton = PrimaryButton(renderer, title: L("Remove"), style: .secondary) {}
        doneButton = PrimaryButton(renderer, title: L("Done")) {}
        super.init()

        for field in [conditionField, hitField, logField] {
            field.fontSize = 12
            field.onSubmit = { [weak self] _ in self?.finish() }
        }
        conditionField.text = breakpoint.condition ?? ""
        hitField.text = breakpoint.hitCondition ?? ""
        logField.text = breakpoint.logMessage ?? ""
        enabledBox.tint = palette.accent
        for label in [conditionLabel, hitLabel, logLabel, logHint] { label.isHitTestVisible = false }

        chrome.install(in: self)
        for child in [titleLabel, closeBtn, enabledBox, conditionLabel, conditionField, hitLabel, hitField,
                      logLabel, logField, logHint, removeButton, doneButton] as [Widget] {
            addChild(child)
        }
        closeBtn.onPress = { [weak self] in self?.finish() }
        doneButton.onPress = { [weak self] in self?.finish() }
        removeButton.onPress = { [weak self] in
            guard let self, !self.isFinished else { return }
            self.isFinished = true
            self.onRemove()
        }
    }

    /// The breakpoint as edited so far.
    var breakpoint: SourceBreakpoint {
        SourceBreakpoint(line: line, condition: conditionField.text, hitCondition: hitField.text,
                         logMessage: logField.text, isEnabled: enabledBox.isOn)
    }

    /// Applies the edits and closes; safe to call more than once.
    func finish() {
        guard !isFinished else { return }
        isFinished = true
        onApply(breakpoint)
        onDismiss()
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func hitTest(_ point: CGPoint) -> Widget? {
        // Outside the card the popup takes the click, to apply and close.
        guard cardFrame.contains(point) else { return self }
        return super.hitTest(point) ?? self
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool {
        if !cardFrame.contains(localPoint) { finish() }
        return true
    }

    override func layoutSubviews() {
        let headerH = Self.headerHeight
        let pad: CGFloat = 12
        let fieldH: CGFloat = 26
        let labelH: CGFloat = 16
        let h = headerH + 1 + 10 + 22 + 3 * (8 + labelH + 2 + fieldH) + 2 + 16 + 14 + 28 + 12
        let w = Self.width
        let x = max(8, min(anchor.x, bounds.width - w - 8))
        let below = anchor.y + 4
        let y = below + h <= bounds.height - 8 ? below : max(8, anchor.y - h - 26)
        cardFrame = CGRect(x: x.rounded(), y: y.rounded(), width: w, height: h)
        chrome.layout(card: cardFrame, headerHeight: headerH, highlighted: false, theme: theme)

        let c = cardFrame
        closeBtn.frame = CGRect(x: c.maxX - 28, y: c.minY + 5, width: 22, height: 22)
        closeBtn.layout()
        titleLabel.frame = CGRect(x: c.minX + pad, y: c.minY, width: c.width - 48, height: headerH)
        titleLabel.layout()

        var cy = c.minY + headerH + 1 + 10
        enabledBox.frame = CGRect(x: c.minX + pad, y: cy, width: 120, height: 22)
        enabledBox.layout()
        cy += 22
        for (label, field) in [(conditionLabel, conditionField), (hitLabel, hitField), (logLabel, logField)] {
            cy += 8
            label.frame = CGRect(x: c.minX + pad, y: cy, width: c.width - 2 * pad, height: labelH)
            label.layout()
            cy += labelH + 2
            field.frame = CGRect(x: c.minX + pad, y: cy, width: c.width - 2 * pad, height: fieldH)
            field.layout()
            cy += fieldH
        }
        cy += 2
        logHint.frame = CGRect(x: c.minX + pad, y: cy, width: c.width - 2 * pad, height: 16)
        logHint.layout()
        cy += 16 + 14

        let doneSize = doneButton.sizeThatFits(CGSize(width: 120, height: 28))
        doneButton.frame = CGRect(x: c.maxX - pad - doneSize.width, y: cy, width: doneSize.width, height: 28)
        doneButton.layout()
        let removeSize = removeButton.sizeThatFits(CGSize(width: 120, height: 28))
        removeButton.frame = CGRect(x: c.minX + pad, y: cy, width: removeSize.width, height: 28)
        removeButton.layout()
    }
}
