import ChillItCore
import AlloyApp
import Foundation

/// Compact account switch in the window title bar. The identity comes from users/me.
final class OpenProjectAccountButton: Widget {
    override var hoverHintText: String? { HoverHint.of(hoverHint ?? accessibilityLabel) }
    var onPress: () -> Void = {}
    var name = "" {
        didSet {
            let words = name.split(whereSeparator: \.isWhitespace)
            let letters = [words.first?.first, words.count > 1 ? words.last?.first : nil]
            initials.string = name.isEmpty ? "OP" : String(letters.compactMap { $0 }).uppercased()
            accessibilityLabel = name.isEmpty ? L("Sign in to OpenProject") : L("OpenProject profile · ") + name
            setNeedsLayout()
        }
    }
    private let circle = RectangleWidget()
    private let initials: TextWidget
    private let dot = RectangleWidget()
    private var hovered = false { didSet { setNeedsLayout() } }

    init(_ renderer: TextRenderer) {
        initials = TextWidget(textRenderer: FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer)
        initials.fontSize = 11
        initials.string = "OP"
        super.init()
        cursor = .pointingHand
        accessibilityLabel = L("Sign in to OpenProject")
        for part in [circle, initials, dot] as [Widget] {
            part.isHitTestVisible = false
            addChild(part)
        }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { CGSize(width: 34, height: 32) }
    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if bounds.contains(localPoint) { onPress() }
        return true
    }
    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }
    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let diameter: CGFloat = hovered ? 30 : 26
        circle.frame = CGRect(x: bounds.midX - diameter / 2, y: bounds.midY - diameter / 2, width: diameter, height: diameter)
        circle.cornerRadius = Float(diameter / 2)
        circle.color = name.isEmpty ? palette.selectionInactive : palette.accent
        initials.color = name.isEmpty ? palette.textSecondary : palette.onAccent
        let size = initials.layoutSize(bounds.size)
        initials.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: 0, width: size.width, height: bounds.height)
        initials.layout()
        dot.frame = name.isEmpty ? .zero : CGRect(x: 23, y: 22, width: 8, height: 8)
        dot.color = palette.success
        dot.cornerRadius = 4
    }
}
