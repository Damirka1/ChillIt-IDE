import Foundation

/// A language of the interface.
public enum InterfaceLanguage: String, Codable, Sendable, CaseIterable {
    /// The first language of the computer that the IDE speaks.
    case system, english, russian

    /// What `system` means on this computer.
    public static func resolved(_ choice: InterfaceLanguage, preferred: [String] = Locale.preferredLanguages) -> InterfaceLanguage {
        guard choice == .system else { return choice }
        for code in preferred.map({ $0.lowercased() }) {
            if code.hasPrefix("ru") { return .russian }
            if code.hasPrefix("en") { return .english }
        }
        return .english
    }
}

/// The text of the interface in the chosen language. English text is the key, so a text without a translation
/// shows in English. The language is set once, before the first window: widgets keep the text they were made with.
public enum Localization {
    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var language = InterfaceLanguage.english
        var table: [String: String] = [:]
    }
    private static let storage = Storage()

    public static var language: InterfaceLanguage {
        get { storage.lock.withLock { storage.language } }
        set {
            let language = InterfaceLanguage.resolved(newValue)
            let table = language == .russian ? parse(russianInterface) : [:]
            storage.lock.withLock {
                storage.language = language
                storage.table = table
            }
        }
    }

    /// Dates follow the language of the interface, not the list of languages of the app.
    public static var locale: Locale { language == .russian ? Locale(identifier: "ru_RU") : .current }

    public static func dateAndTime(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, timeZone: LocalTimeZone.resolved))
    }

    /// The time in a sentence: "at 14:20", "yesterday at 14:20", or the whole date.
    public static func moment(_ date: Date, now: Date = Date()) -> String {
        var calendar = Calendar.current
        calendar.timeZone = LocalTimeZone.resolved
        let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: calendar.timeZone))
        if calendar.isDate(date, inSameDayAs: now) { return L("at \(time)") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return L("yesterday at \(time)")
        }
        return dateAndTime(date)
    }

    /// The translation of a whole text, e.g. the raw value of an enum.
    public static func text(_ key: String) -> String {
        storage.lock.withLock { storage.table[key] } ?? key
    }

    fileprivate static func text(_ key: String, _ values: [String], english: String) -> String {
        guard let pattern = storage.lock.withLock({ storage.table[key] }) else { return english }
        return values.isEmpty ? pattern : fill(pattern, values)
    }

    /// Lines of `English=Translation`, with `\n`, `\"` and `\u{1B}` written as in Swift. `=` in the English text is `\=`.
    static func parse(_ lines: String) -> [String: String] {
        var table: [String: String] = [:]
        for line in lines.split(whereSeparator: \.isNewline) {
            var key = "", value = "", inKey = true, escaped = false
            var rest = line[...]
            while let character = rest.popFirst() {
                var piece = String(character)
                if escaped {
                    escaped = false
                    switch character {
                    case "n": piece = "\n"
                    case "r": piece = "\r"
                    case "t": piece = "\t"
                    case "u":
                        let code = rest.dropFirst().prefix { $0 != "}" }
                        rest = rest.dropFirst(code.count + 2)
                        piece = UInt32(code, radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? ""
                    default: break
                    }
                } else if character == "\\" {
                    escaped = true
                    continue
                } else if character == "=", inKey {
                    inKey = false
                    continue
                }
                if inKey { key += piece } else { value += piece }
            }
            if !inKey { table[key] = value }
        }
        return table
    }

    /// Puts values into a translation: `{}` is the next one, `{2}` the second, and `{1|файл|файла|файлов}` the
    /// form that goes with the number in the first.
    static func fill(_ pattern: String, _ values: [String]) -> String {
        var result = "", next = 0, rest = pattern[...]
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            result += rest[..<open]
            let parts = rest[rest.index(after: open)..<close].split(separator: "|", omittingEmptySubsequences: false)
            if parts.first == "" {
                if values.indices.contains(next) { result += values[next] }
                next += 1
            } else if let index = parts.first.flatMap({ Int($0) }), values.indices.contains(index - 1) {
                let value = values[index - 1]
                result += parts.count == 4 ? String(parts[1 + russianForm(value)]) : value
            } else {
                result += rest[open...close]
            }
            rest = rest[rest.index(after: close)...]
        }
        return result + rest
    }

    /// 0 for 1, 21, 31…; 1 for 2–4, 22–24…; 2 for the rest.
    static func russianForm(_ number: String) -> Int {
        guard let value = Int(number.filter(\.isNumber)) else { return 2 }
        if (11...14).contains(value % 100) { return 2 }
        switch value % 10 {
        case 1: return 0
        case 2...4: return 1
        default: return 2
        }
    }
}

/// A text with values in it: `L("Opened \(name)")` is looked up as "Opened {}".
public struct LocalizedText: ExpressibleByStringInterpolation {
    let key: String
    let values: [String]
    let english: String

    public init(stringLiteral value: String) {
        key = value
        values = []
        english = value
    }

    public init(stringInterpolation parts: Parts) {
        key = parts.key
        values = parts.values
        english = parts.english
    }

    public struct Parts: StringInterpolationProtocol {
        var key = ""
        var values: [String] = []
        var english = ""
        public init(literalCapacity: Int, interpolationCount: Int) {}
        public mutating func appendLiteral(_ literal: String) {
            key += literal
            english += literal
        }
        public mutating func appendInterpolation<T>(_ value: T) {
            let text = "\(value)"
            key += "{}"
            values.append(text)
            english += text
        }
    }
}

/// A text whose translation depends on where it stands: "Open" on a button and "Open" as a filter of tasks.
public func L(_ text: String, context: String) -> String {
    let key = text + "#" + context
    let translated = Localization.text(key)
    return translated == key ? text : translated
}

/// A text of the interface in the chosen language.
public func L(_ text: LocalizedText) -> String {
    Localization.text(text.key, text.values, english: text.english)
}
