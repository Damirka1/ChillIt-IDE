import Foundation

/// User preferences for the editor, persisted as JSON. Values are clamped on
/// load so a hand-edited or older store cannot put the editor in a broken state.
public struct EditorSettings: Codable, Equatable, Sendable {
    public enum AutoSave: String, Codable, CaseIterable, Sendable {
        /// Save only on Ctrl+S.
        case off
        /// Save a document when you switch away from it (another tab, close, quit).
        case onSwitch
        /// Save shortly after typing stops.
        case afterDelay
    }

    public static let fontSizes = 10...24
    public static let tabWidths = [2, 4, 8]
    public static let autoSaveDelay: TimeInterval = 1.0

    public var fontSize: Int
    public var tabWidth: Int
    /// Column of the right margin guide; nil hides it.
    public var rightMargin: Int?
    public var showIndentGuides: Bool
    /// Soft wrap long lines instead of scrolling sideways.
    public var wrapLines: Bool = false
    public var autoSave: AutoSave

    public init(fontSize: Int = 13, tabWidth: Int = 4, rightMargin: Int? = 120,
                showIndentGuides: Bool = true, autoSave: AutoSave = .off) {
        self.fontSize = fontSize
        self.tabWidth = tabWidth
        self.rightMargin = rightMargin
        self.showIndentGuides = showIndentGuides
        self.autoSave = autoSave
        normalize()
    }

    /// Line height that keeps the editor's ~1.7 rhythm at any font size.
    public var lineHeight: Int { Int((Double(fontSize) * 1.7).rounded()) }

    public mutating func normalize() {
        fontSize = min(max(fontSize, Self.fontSizes.lowerBound), Self.fontSizes.upperBound)
        if !Self.tabWidths.contains(tabWidth) { tabWidth = 4 }
        if let margin = rightMargin, !(40...400).contains(margin) { rightMargin = 120 }
    }

    // Missing keys fall back to defaults, so new settings never invalidate an old store.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = EditorSettings()
        self.init(
            fontSize: try c.decodeIfPresent(Int.self, forKey: .fontSize) ?? d.fontSize,
            tabWidth: try c.decodeIfPresent(Int.self, forKey: .tabWidth) ?? d.tabWidth,
            rightMargin: c.contains(.rightMargin) ? try c.decodeIfPresent(Int.self, forKey: .rightMargin) : d.rightMargin,
            showIndentGuides: try c.decodeIfPresent(Bool.self, forKey: .showIndentGuides) ?? d.showIndentGuides,
            autoSave: (try? c.decodeIfPresent(AutoSave.self, forKey: .autoSave)) ?? d.autoSave
        )
        wrapLines = (try? c.decodeIfPresent(Bool.self, forKey: .wrapLines)) ?? false
    }

    private enum CodingKeys: String, CodingKey {
        case fontSize, tabWidth, rightMargin, showIndentGuides, autoSave, wrapLines
    }

    // A hidden right margin is stored as an explicit null: a missing key means "default".
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(fontSize, forKey: .fontSize)
        try c.encode(tabWidth, forKey: .tabWidth)
        try c.encode(rightMargin, forKey: .rightMargin)
        try c.encode(showIndentGuides, forKey: .showIndentGuides)
        try c.encode(autoSave, forKey: .autoSave)
        try c.encode(wrapLines, forKey: .wrapLines)
    }

    public static func load(from data: Data?) -> EditorSettings {
        guard let data, let settings = try? JSONDecoder().decode(EditorSettings.self, from: data) else {
            return EditorSettings()
        }
        return settings
    }

    public func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)) ?? Data()
    }
}
