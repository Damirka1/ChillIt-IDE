/// Sparse RGB overrides. A missing language entry inherits the theme-wide
/// override, then the language's built-in palette (including JSON).
public struct SyntaxColors: Codable, Equatable, Sendable {
    private var values: [String: UInt32] = [:]

    public init() {}

    private func key(_ role: SyntaxRole, _ language: SourceLanguage?, _ dark: Bool) -> String {
        "\(dark ? "dark" : "light").\(language?.rawValue ?? "*").\(role.rawValue)"
    }

    public subscript(role: SyntaxRole, language: SourceLanguage?, dark: Bool) -> UInt32? {
        get {
            guard let value = values[key(role, language, dark)], value <= 0xFFFFFF else { return nil }
            return value
        }
        set {
            values[key(role, language, dark)] = newValue.flatMap { $0 <= 0xFFFFFF ? $0 : nil }
        }
    }

    public func resolved(_ role: SyntaxRole, language: SourceLanguage?, dark: Bool) -> UInt32? {
        self[role, language, dark] ?? self[role, nil, dark]
    }

    public mutating func reset(language: SourceLanguage?, dark: Bool) {
        for role in SyntaxRole.allCases { self[role, language, dark] = nil }
    }
}
