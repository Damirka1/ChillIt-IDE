import AlloyApp
import ChillItCore
import Foundation

enum Appearance: String {
    case light, dark

    static let defaultsKey = "workspace.appearance"

    static var saved: Appearance {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(Appearance.init(rawValue:)) ?? .light
    }

    func save() { UserDefaults.standard.set(rawValue, forKey: Self.defaultsKey) }

    var toggled: Appearance { self == .light ? .dark : .light }
}

/// ChillIt's color roles for one appearance. AlloyUI draws theme colors as
/// sRGB values, so the hex values below land on screen unchanged.
struct ChillPalette {
    var editor: SIMD4<Float>
    var panel: SIMD4<Float>
    var chrome: SIMD4<Float>
    var text: SIMD4<Float>
    var textSecondary: SIMD4<Float>
    var textMuted: SIMD4<Float>
    var accent: SIMD4<Float>
    var onAccent: SIMD4<Float>
    var selection: SIMD4<Float>
    var activeLine: SIMD4<Float>
    var divider: SIMD4<Float>
    var hover: SIMD4<Float>
    var pressed: SIMD4<Float>
    var success: SIMD4<Float>
    var warning: SIMD4<Float>
    var danger: SIMD4<Float>
    var info: SIMD4<Float>
    var overlay: SIMD4<Float>
    var scrim: SIMD4<Float>
    var syntax: [SyntaxRole: SIMD4<Float>]

    static let light = ChillPalette(
        editor: hex(0xFFFFFF),
        panel: hex(0xF4F6FA),
        chrome: hex(0xEBEEF4),
        text: hex(0x182130),
        textSecondary: hex(0x526176),
        textMuted: hex(0x8A96A8),
        accent: hex(0x1D55B3),
        onAccent: hex(0xFFFFFF),
        selection: hex(0xDDE9FF),
        activeLine: hex(0x1D55B3, alpha: 0.045),
        divider: hex(0xDDE2EA),
        hover: hex(0x182130, alpha: 0.06),
        pressed: hex(0x182130, alpha: 0.11),
        success: hex(0x1A7F4B),
        warning: hex(0x875000),
        danger: hex(0xB42318),
        info: hex(0x0B6BCB),
        overlay: hex(0xFFFFFF),
        scrim: hex(0x182130, alpha: 0.35),
        syntax: [
            .plain: hex(0x182130),
            .keyword: hex(0xA0237F),
            .type: hex(0x0B6E8A),
            .function: hex(0x3A47B0),
            .string: hex(0xB4410C),
            .number: hex(0x1750EB),
            .comment: hex(0x6B7789),
            .attribute: hex(0x7A5A00)
        ]
    )

    static let dark = ChillPalette(
        editor: hex(0x11151D),
        panel: hex(0x191F2A),
        chrome: hex(0x151A23),
        text: hex(0xE5EBF4),
        textSecondary: hex(0xA3AFC1),
        textMuted: hex(0x6E7A8D),
        accent: hex(0x8EB4FF),
        onAccent: hex(0x0E1830),
        selection: hex(0x263C63),
        activeLine: hex(0xFFFFFF, alpha: 0.04),
        divider: hex(0x262E3B),
        hover: hex(0xFFFFFF, alpha: 0.06),
        pressed: hex(0xFFFFFF, alpha: 0.10),
        success: hex(0x7DD3A0),
        warning: hex(0xFFCB75),
        danger: hex(0xFF8A80),
        info: hex(0x7CC4FA),
        overlay: hex(0x1E2532),
        scrim: hex(0x05070A, alpha: 0.6),
        syntax: [
            .plain: hex(0xE5EBF4),
            .keyword: hex(0xF38BC5),
            .type: hex(0x6CD3F0),
            .function: hex(0xA9B8FF),
            .string: hex(0xF0A47E),
            .number: hex(0xD9C67C),
            .comment: hex(0x7D899C),
            .attribute: hex(0xE6B566)
        ]
    )

    static func of(_ appearance: Appearance) -> ChillPalette { appearance == .light ? light : dark }

    /// The palette a widget theme was built from (the highlighter only receives the theme).
    static func of(_ theme: WidgetTheme) -> ChillPalette {
        theme.cardBackground == dark.editor ? dark : light
    }

    var widgetTheme: WidgetTheme {
        var theme = WidgetTheme.light
        theme.textPrimary = text
        theme.textSecondary = textSecondary
        theme.accent = accent
        theme.accentBackground = SIMD4(accent.x, accent.y, accent.z, 0.14)
        theme.success = success
        theme.info = info
        theme.danger = danger
        theme.panelBackground = panel
        theme.cardBackground = editor
        theme.selectedBackground = selection
        theme.dividerColor = divider
        theme.controlFill = hover
        theme.controlFillHover = hover
        theme.controlFillPressed = pressed
        theme.overlayCardBackground = overlay
        theme.scrim = scrim
        theme.trackColor = divider
        theme.cornerRadiusSmall = 5
        theme.cornerRadiusMedium = 10
        return theme
    }

    var clearColor: GfxClearColor {
        GfxClearColor(red: Double(panel.x), green: Double(panel.y), blue: Double(panel.z), alpha: 1)
    }

    private static func hex(_ value: UInt32, alpha: Float = 1) -> SIMD4<Float> {
        SIMD4(
            Float((value >> 16) & 0xFF) / 255,
            Float((value >> 8) & 0xFF) / 255,
            Float(value & 0xFF) / 255,
            alpha
        )
    }
}

enum ChillHighlighter {
    static func make(for language: SourceLanguage) -> SyntaxHighlighter {
        { line, theme in
            let colors = ChillPalette.of(theme).syntax
            return SyntaxTokenizer.tokenize(line, language: language).map {
                TextSpan($0.text, color: colors[$0.role] ?? theme.textPrimary)
            }
        }
    }
}
