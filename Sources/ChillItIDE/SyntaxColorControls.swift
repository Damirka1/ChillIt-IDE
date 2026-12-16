import AlloyApp
import ChillItCore
import Foundation

/// One set of controls edits the selected scope. Resetting a language
/// reveals the current shared overrides without copying them into that scope.
final class SyntaxColorControls {
    private let renderer: TextRenderer
    private var values: SyntaxColors
    private var appearance: Appearance
    private var language: SourceLanguage?
    private var controls: [SyntaxRole: SyntaxColorRow] = [:]
    private let changed: (SyntaxColors) -> Void
    private var commitAfter: Date?

    init(_ renderer: TextRenderer, values: SyntaxColors, appearance: Appearance,
         changed: @escaping (SyntaxColors) -> Void) {
        self.renderer = renderer
        self.values = values
        self.appearance = appearance
        self.changed = changed
    }

    func select(_ appearance: Appearance) {
        self.appearance = appearance
        refresh()
    }

    func languagePicker() -> Widget {
        let languages = SourceLanguage.allCases
        let picker = Picker(textRenderer: renderer, label: "", items: [L("All languages")] + languages.map(\.displayName))
        picker.onChange = { [weak self] index in
            self?.language = index == 0 ? nil : languages[index - 1]
            self?.refresh()
        }
        return picker
    }

    func resetButton() -> Widget {
        TextButton(renderer, L("Reset this scope")) { [weak self] in
            guard let self else { return }
            self.values.reset(language: self.language, dark: self.appearance == .dark)
            self.refresh()
            self.commitAfter = nil
            self.changed(self.values)
        }
    }

    func control(_ role: SyntaxRole) -> Widget {
        let row = SyntaxColorRow(renderer) { [weak self] value in
            guard let self else { return }
            self.values[role, self.language, self.appearance == .dark] = value
            if value == nil { self.refresh() }
            // A drag emits many HSV samples. Update the hex field immediately
            // and persist only after the pointer pauses.
            self.commitAfter = Date().addingTimeInterval(0.15)
            Widget.animationTickRequested = true
        }
        controls[role] = row
        return row
    }

    func commitIfNeeded(force: Bool = false) {
        guard let deadline = commitAfter else { return }
        if !force && Date() < deadline {
            Widget.animationTickRequested = true
            return
        }
        commitAfter = nil
        changed(values)
    }

    func refresh() {
        let colors = ChillPalette.of(appearance).syntaxColors(for: language, overrides: values)
        for (role, row) in controls {
            if let rgb = colors[role] { row.show(SIMD3(rgb.x, rgb.y, rgb.z)) }
        }
    }
}

private final class SyntaxColorRow: Widget {
    private let renderer: TextRenderer
    private let field: TextField
    private let reset: TextButton
    private var well: ColorWell?
    private let changed: (UInt32?) -> Void

    init(_ renderer: TextRenderer, changed: @escaping (UInt32?) -> Void) {
        self.renderer = renderer
        self.changed = changed
        field = TextField(textRenderer: renderer, placeholder: "#RRGGBB")
        reset = TextButton(renderer, L("Reset")) { changed(nil) }
        super.init()
        field.fontSize = 12
        field.onSubmit = { [weak self] text in
            guard let self, let color = self.well?.color else { return }
            let digits = text.hasPrefix("#") ? String(text.dropFirst()) : text
            guard digits.count == 6, digits.allSatisfy(\.isHexDigit), let rgb = UInt32(digits, radix: 16) else {
                self.field.text = Self.hex(color)
                return
            }
            self.show(SIMD3(Float(rgb >> 16), Float((rgb >> 8) & 255), Float(rgb & 255)) / 255)
            changed(rgb)
        }
        addChild(field)
        addChild(reset)
    }

    private static func packed(_ color: SIMD3<Float>) -> UInt32 {
        let rgb = (color * Float(255)).rounded(.toNearestOrAwayFromZero)
        return (UInt32(rgb.x) << 16) | (UInt32(rgb.y) << 8) | UInt32(rgb.z)
    }

    private static func hex(_ color: SIMD3<Float>) -> String {
        String(format: "#%06X", packed(color))
    }

    func show(_ color: SIMD3<Float>) {
        field.text = Self.hex(color)
        guard well?.color != color else { return }
        well?.removeFromParent()
        let swatch = ColorWell(textRenderer: renderer, label: "", color: color)
        swatch.onChange = { [weak self] rgb in
            self?.field.text = Self.hex(rgb)
            self?.changed(Self.packed(rgb))
        }
        addChild(swatch)
        well = swatch
        setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: min(250, proposed.width), height: 30)
    }

    override func layoutSubviews() {
        let width = bounds.width
        well?.frame = CGRect(x: 0, y: 0, width: 64, height: 30)
        field.frame = CGRect(x: 70, y: 1, width: max(0, width - 140), height: 28)
        reset.frame = CGRect(x: width - 64, y: 1, width: 64, height: 28)
        for child in children { child.layout() }
    }
}
