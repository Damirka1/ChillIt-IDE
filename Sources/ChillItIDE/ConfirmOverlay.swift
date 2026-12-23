import AlloyApp
import ChillItCore
import Foundation

/// Small modal question with up to three answers. Enter gives the main answer, Escape cancels.
final class ConfirmOverlay: Widget {
    /// The filled button; nil when no answer is the safe one.
    private let confirm: (() -> Void)?
    private let onCancel: () -> Void
    private let scrim = RectangleWidget()
    private let shadow = ShadowWidget()
    private let border = RectangleWidget()
    private let card = RectangleWidget()
    private let title: Label
    private let message: Label
    private let confirmButton: PrimaryButton?
    private let discardButton: PrimaryButton
    private let cancelButton: PrimaryButton

    init(renderer: TextRenderer, title: String, message: String, confirm: (title: String, action: () -> Void)?,
         discard: (title: String, action: () -> Void), onCancel: @escaping () -> Void) {
        self.confirm = confirm?.action
        self.onCancel = onCancel
        self.title = Label(renderer, title, size: 14, role: .primary)
        self.message = Label(renderer, message, size: 12, role: .muted)
        confirmButton = confirm.map { PrimaryButton(renderer, title: $0.title, onPress: $0.action) }
        discardButton = PrimaryButton(renderer, title: discard.title, style: .secondary, onPress: discard.action)
        cancelButton = PrimaryButton(renderer, title: L("Cancel"), style: .secondary, onPress: onCancel)
        super.init()
        _ = self.title.font(.custom("semibold"))
        accessibilityLabel = title
        for widget in [scrim, border, card, self.title, self.message] as [Widget] { widget.isHitTestVisible = false }
        for widget in [scrim, shadow, border, card, self.title, self.message, discardButton, cancelButton] as [Widget] { addChild(widget) }
        if let confirmButton { addChild(confirmButton) }
    }

    /// Every key belongs to the question while it is open.
    func handleKey(_ event: KeyEvent) {
        guard event.phase == .down, !event.isRepeat else { return }
        if event.key == .escape { onCancel() } else if event.key == .return { confirm?() }
    }

    private var messageHeight: CGFloat { 16 * CGFloat(max(1, message.string.split(separator: "\n", omittingEmptySubsequences: false).count)) }

    private var cardFrame: CGRect {
        let width = min(440, max(300, bounds.width - 48))
        let height = 14 + 22 + 10 + messageHeight + 18 + 28 + 16
        return CGRect(x: ((bounds.width - width) / 2).rounded(), y: max(24, ((bounds.height - height) * 0.35).rounded()), width: width, height: height)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let frame = cardFrame
        scrim.frame = bounds
        scrim.color = palette.scrim
        shadow.frame = frame
        shadow.cornerRadius = 10
        shadow.blurRadius = 20
        shadow.offsetY = 6
        shadow.color = SIMD4(0, 0, 0, palette.island == ChillPalette.dark.island ? 0.42 : 0.16)
        border.frame = frame
        border.cornerRadius = 10
        border.color = palette.border
        card.frame = frame.insetBy(dx: 1, dy: 1)
        card.cornerRadius = 9
        card.color = palette.overlay
        title.frame = CGRect(x: frame.minX + 18, y: frame.minY + 14, width: frame.width - 36, height: 22)
        title.layout()
        message.frame = CGRect(x: frame.minX + 18, y: frame.minY + 46, width: frame.width - 36, height: messageHeight)
        message.layout()
        let y = frame.maxY - 16 - 28
        var right = frame.maxX - 18
        for button in [confirmButton, cancelButton].compactMap({ $0 }) {
            let width = button.sizeThatFits(bounds.size).width
            button.frame = CGRect(x: right - width, y: y, width: width, height: 28)
            button.layout()
            right -= width + 8
        }
        discardButton.frame = CGRect(x: frame.minX + 18, y: y, width: discardButton.sizeThatFits(bounds.size).width, height: 28)
        discardButton.layout()
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
}
