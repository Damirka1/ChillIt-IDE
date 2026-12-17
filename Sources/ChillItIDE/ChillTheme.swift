import AlloyApp
import ChillItCore
import Foundation
import Synchronization

enum Appearance: String {
    case light, dark

    static let defaultsKey = "workspace.appearance"

    static var saved: Appearance {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(Appearance.init(rawValue:)) ?? .light
    }

    func save() { Preferences.set(rawValue, forKey: Self.defaultsKey) }

    var toggled: Appearance { self == .light ? .dark : .light }
}

/// Design tokens for one appearance (JetBrains New UI / Islands hierarchy).
/// AlloyUI draws theme colors as sRGB values, so hex values land on screen unchanged.
struct ChillPalette {
    // Surfaces
    var frame: SIMD4<Float>
    var island: SIMD4<Float>
    var islandAlt: SIMD4<Float>
    var overlay: SIMD4<Float>
    var scrim: SIMD4<Float>

    // Lines & interactive fills
    var border: SIMD4<Float>
    var hover: SIMD4<Float>
    var pressed: SIMD4<Float>
    var selectionInactive: SIMD4<Float>
    var selectionActive: SIMD4<Float>
    /// Highlight behind selected text in text fields (stronger than row selection).
    var textSelection: SIMD4<Float>
    var tabSelected: SIMD4<Float>
    var tabSelectedBorder: SIMD4<Float>

    // Text & icons
    var text: SIMD4<Float>
    var textHeading: SIMD4<Float>
    var textSecondary: SIMD4<Float>
    var textMuted: SIMD4<Float>

    // Editor chrome
    var lineNumber: SIMD4<Float>
    var activeLine: SIMD4<Float>
    var indentGuide: SIMD4<Float>
    var rightMargin: SIMD4<Float>

    // Semantic accents
    var accent: SIMD4<Float>
    var link: SIMD4<Float>
    var onAccent: SIMD4<Float>
    var success: SIMD4<Float>
    var warning: SIMD4<Float>
    var danger: SIMD4<Float>
    var info: SIMD4<Float>

    // Syntax highlighting
    var syntax: [SyntaxRole: SIMD4<Float>]
    var jsonSyntax: [SyntaxRole: SIMD4<Float>]

    static let light = ChillPalette(
        frame: hex(0xEBECF0),
        island: hex(0xFFFFFF),
        islandAlt: hex(0xF7F8FA),
        overlay: hex(0xFFFFFF),
        scrim: hex(0x000000, alpha: 0.25),
        border: hex(0xDFE1E5),
        hover: hex(0xDFE1E5),
        pressed: hex(0xD3D5DB),
        selectionInactive: hex(0xDFE1E5),
        selectionActive: hex(0xDCE6FD),
        textSelection: hex(0xB9D3FF),
        tabSelected: hex(0xEDF3FF),
        tabSelectedBorder: hex(0xC2D6FC),
        text: hex(0x000000),
        textHeading: hex(0x1E1E1E),
        textSecondary: hex(0x6C707E),
        textMuted: hex(0x818594),
        lineNumber: hex(0xA8ADBD),
        activeLine: hex(0xF5F8FE),
        indentGuide: hex(0xEBECF0),
        rightMargin: hex(0xD8D8D8),
        accent: hex(0x3574F0),
        link: hex(0x315FBD),
        onAccent: hex(0xFFFFFF),
        success: hex(0x208A3C),
        warning: hex(0xFFAF0F),
        danger: hex(0xDB3B4B),
        info: hex(0x3574F0),
        syntax: [
            .plain: hex(0x080808),
            .bracketOne: hex(0x9A5900), .bracketTwo: hex(0x7638AC), .bracketThree: hex(0x00777B),
            .todo: hex(0x005EB8), .fixme: hex(0xBA292F), .hack: hex(0xA15500),
            .keyword: hex(0x0033B3),
            .type: hex(0x167568), .interface: hex(0x427322), .structure: hex(0x007C80),
            .namespace: hex(0x536580), .enumeration: hex(0x80560A), .constant: hex(0xA04919),
            .parameter: hex(0x954B08), .variable: hex(0x20548E), .field: hex(0x7645A0),
            .typeParameter: hex(0x796312), .event: hex(0xAA3366),
            .function: hex(0x00627A),
            .property: hex(0x871094),
            .string: hex(0x067D17),
            .number: hex(0x1750EB),
            .comment: hex(0x8C8C8C),
            .attribute: hex(0x9E880D)
        ],
        jsonSyntax: [
            .plain: hex(0x3C3738),
            .keyword: hex(0x0E53D5),
            .type: hex(0x0093A1),
            .function: hex(0x00627A),
            .property: hex(0x0093A1),
            .string: hex(0x8C6C41),
            .number: hex(0xAB2F6B),
            .comment: hex(0x8C8C8C),
            .attribute: hex(0x9E880D)
        ]
    )

    static let dark = ChillPalette(
        frame: hex(0x191A1C),
        island: hex(0x1E1F22),
        islandAlt: hex(0x2B2D30),
        overlay: hex(0x2B2D30),
        scrim: hex(0x000000, alpha: 0.55),
        border: hex(0x393B40),
        hover: hex(0x393B40),
        pressed: hex(0x43454A),
        selectionInactive: hex(0x393B40),
        selectionActive: hex(0x2E436E),
        textSelection: hex(0x214283),
        tabSelected: hex(0x25324D),
        tabSelectedBorder: hex(0x35538F),
        text: hex(0xDFE1E5),
        textHeading: hex(0xDFE1E5),
        textSecondary: hex(0x868A91),
        textMuted: hex(0x6F737A),
        lineNumber: hex(0x4E5157),
        activeLine: hex(0x26282E),
        indentGuide: hex(0x313438),
        rightMargin: hex(0x393B40),
        accent: hex(0x3574F0),
        link: hex(0x548AF7),
        onAccent: hex(0xFFFFFF),
        success: hex(0x5FB865),
        warning: hex(0xF2C55C),
        danger: hex(0xDB5C5C),
        info: hex(0x548AF7),
        syntax: [
            .plain: hex(0xBCBEC4),
            .bracketOne: hex(0xF1C75B), .bracketTwo: hex(0xCB95F4), .bracketThree: hex(0x60CBE7),
            .todo: hex(0x70B9FF), .fixme: hex(0xFF8086), .hack: hex(0xFFB266),
            .keyword: hex(0xCF8E6D),
            .type: hex(0x59C7B6), .interface: hex(0xACCE80), .structure: hex(0x74D7CD),
            .namespace: hex(0x9CAEC8), .enumeration: hex(0xE5C27B), .constant: hex(0xF4AF79),
            .parameter: hex(0xE9A368), .variable: hex(0xA5C9E9), .field: hex(0xB69CE3),
            .typeParameter: hex(0xDCCE85), .event: hex(0xED96BB),
            .function: hex(0x56A8F5),
            .property: hex(0xC77DBB),
            .string: hex(0x6AAB73),
            .number: hex(0x2AACB8),
            .comment: hex(0x7A7E85),
            .attribute: hex(0xB3AE60)
        ],
        jsonSyntax: [
            .plain: hex(0xBCBEC4),
            .keyword: hex(0xCF8E6D),
            .type: hex(0xC77DBB),
            .function: hex(0x56A8F5),
            .property: hex(0xC77DBB),
            .string: hex(0x6AAB73),
            .number: hex(0x2AACB8),
            .comment: hex(0x7A7E85),
            .attribute: hex(0xB3AE60)
        ]
    )

    static func of(_ appearance: Appearance) -> ChillPalette { appearance == .light ? light : dark }

    /// The palette a widget theme was built from (the highlighter only receives the theme).
    static func of(_ theme: WidgetTheme) -> ChillPalette {
        theme.cardBackground == dark.island ? dark : light
    }

    func syntaxColors(for language: SourceLanguage?, overrides: SyntaxColors) -> [SyntaxRole: SIMD4<Float>] {
        var colors = syntax
        if language == .json { colors.merge(jsonSyntax) { _, json in json } }
        let dark = island == Self.dark.island
        for role in SyntaxRole.allCases {
            if let value = overrides.resolved(role, language: language, dark: dark) {
                colors[role] = Self.hex(value)
            }
        }
        return colors
    }

    var widgetTheme: WidgetTheme {
        var theme = WidgetTheme.light
        theme.textPrimary = text
        theme.textSecondary = textSecondary
        theme.accent = accent
        theme.accentBackground = tabSelected
        theme.success = success
        theme.info = info
        theme.danger = danger
        theme.panelBackground = frame
        theme.cardBackground = island
        theme.selectedBackground = selectionActive
        theme.textSelection = textSelection
        theme.dividerColor = border
        theme.controlFill = activeLine
        theme.controlFillHover = hover
        theme.controlFillPressed = pressed
        theme.overlayCardBackground = overlay
        theme.scrim = scrim
        theme.trackColor = border
        theme.cornerRadiusSmall = 6
        theme.cornerRadiusMedium = 8
        return theme
    }

    var clearColor: GfxClearColor {
        GfxClearColor(red: Double(frame.x), green: Double(frame.y), blue: Double(frame.z), alpha: 1)
    }

    /// Deterministic project badge accent color derived from the folder name (8–10 calm JetBrains-like tones).
    static func projectAccent(for name: String) -> SIMD4<Float> {
        let palette: [UInt32] = [
            0x9E53E0, // lavender purple (Rider reference)
            0x3574F0, // cobalt blue
            0x0E9AA7, // teal
            0x2E9E5B, // emerald
            0xD9822B, // warm amber
            0xD65A5A, // coral red
            0x7B61FF, // iris violet
            0x3D8BF2, // sky blue
            0xB8569F  // plum
        ]
        var hash: UInt64 = 14695981039346656037
        for byte in name.lowercased().utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return hex(palette[Int(hash % UInt64(palette.count))])
    }

    /// Soft toolbar gradient start color tinted by the project accent over `frame`.
    func toolbarTint(for projectName: String) -> SIMD4<Float> {
        let accent = Self.projectAccent(for: projectName)
        let isDark = island == Self.dark.island
        let strength: Float = isDark ? 0.16 : 0.15
        return SIMD4(
            frame.x * (1 - strength) + accent.x * strength,
            frame.y * (1 - strength) + accent.y * strength,
            frame.z * (1 - strength) + accent.z * strength,
            1
        )
    }

    /// Language-colored compact file badge for the project tree and editor tabs.
    static func fileBadge(for fileName: String) -> (badge: String?, icon: IconSymbol, color: SIMD4<Float>?) {
        switch SourceLanguage(fileName: fileName) {
        case .swift: return ("Sw", .code, hex(0xE85D2F))
        case .csharp: return ("C#", .code, hex(0x2E9E5B))
        case .json: return ("{}", .code, hex(0x8E54E9))
        case .python: return ("Py", .code, hex(0x2E7EB8))
        case .kotlin: return ("Kt", .code, hex(0x7F52FF))
        case .java: return ("J", .code, hex(0xD65A5A))
        case .cpp: return ("C+", .code, hex(0x3574F0))
        case .javascript: return ("JS", .code, hex(0xC9A100))
        case .typescript: return ("TS", .code, hex(0x3178C6))
        case .html: return ("<>", .code, hex(0xE4572E))
        case .css: return ("#", .code, hex(0x2965F1))
        case .scss: return ("S", .code, hex(0xC6538C))
        case .markdown: return ("M", .file, hex(0x4E7EC7))
        case .sql: return ("SQL", .file, hex(0xD9822B))
        case .plainText: return (nil, .file, nil)
        }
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
    typealias Palette = [SyntaxRole: SIMD4<Float>]
    private static let palettes = Mutex((light: [SourceLanguage: Palette](), dark: [SourceLanguage: Palette]()))

    /// Build once on a scheme change, outside the visible-row drawing path.
    static func configure(_ overrides: SyntaxColors) {
        palettes.withLock { cache in
            for language in SourceLanguage.allCases {
                cache.light[language] = ChillPalette.light.syntaxColors(for: language, overrides: overrides)
                cache.dark[language] = ChillPalette.dark.syntaxColors(for: language, overrides: overrides)
            }
        }
    }

    static func colors(for language: SourceLanguage, theme: WidgetTheme) -> Palette {
        let palette = ChillPalette.of(theme)
        let dark = palette.island == ChillPalette.dark.island
        return palettes.withLock { dark ? $0.dark[language] : $0.light[language] }
            ?? palette.syntaxColors(for: language, overrides: SyntaxColors())
    }

    static func make(for language: SourceLanguage, semantic: SemanticHighlighting? = nil) -> SyntaxHighlighter {
        { line, theme in
            let colors = colors(for: language, theme: theme)
            let fallback = colors[.plain] ?? theme.textPrimary
            let tokens = semantic?.tokens(for: line, language: language) ?? SyntaxTokenizer.tokenize(line, language: language)
            return tokens.map {
                TextSpan($0.text, color: colors[$0.role] ?? fallback, underline: $0.underline)
            }
        }
    }
}
