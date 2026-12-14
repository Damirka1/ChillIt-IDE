import Foundation

/// One variable's inline display entry on a source line while debugging is paused.
public struct DebugInlineEntry: Sendable, Equatable {
    public let name: String
    public let value: String
    public let changed: Bool

    public init(name: String, value: String, changed: Bool) {
        self.name = name
        self.value = value
        self.changed = changed
    }
}

/// Pure logic for matching paused-frame DAP variables to identifiers on visible source lines.
public enum DebugInlineValues {
    public static let maxValueLength = 60

    /// Collapses whitespace/newlines and truncates long values with an ellipsis.
    public static func truncate(_ value: String, limit: Int = maxValueLength) -> String {
        let singleLine = value
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespaces)
        guard limit > 1, singleLine.count > limit else { return singleLine }
        let prefix = singleLine.prefix(limit - 1).trimmingCharacters(in: .whitespaces)
        return prefix + "…"
    }

    /// Extracts unique code identifiers on `line` in appearance order, skipping strings, comments,
    /// numbers, keywords and attributes.
    public static func identifiers(in line: String, language: SourceLanguage) -> [String] {
        guard !line.isEmpty else { return [] }
        let tokens = SyntaxTokenizer.tokenize(line, language: language)
        var result: [String] = []
        var seen: Set<String> = []
        for token in tokens {
            switch token.role {
            case .comment, .string, .number, .keyword, .attribute:
                continue
            default:
                break
            }
            let chars = Array(token.text)
            var i = 0
            while i < chars.count {
                let c = chars[i]
                if c.isLetter || c == "_" {
                    var end = i + 1
                    while end < chars.count, (chars[end].isLetter || chars[end].isNumber || chars[end] == "_") {
                        end += 1
                    }
                    let word = String(chars[i..<end])
                    if seen.insert(word).inserted {
                        result.append(word)
                    }
                    i = end
                } else {
                    i += 1
                }
            }
        }
        return result
    }

    /// Captures variable name -> raw value for change detection on the next step.
    public static func snapshotValues(from variables: [DebugVariable]) -> [String: String] {
        var map: [String: String] = [:]
        map.reserveCapacity(variables.count)
        for variable in variables where !variable.name.isEmpty && !variable.value.isEmpty {
            if map[variable.name] == nil {
                map[variable.name] = variable.value
            }
        }
        return map
    }

    /// Computes per-line inline entries for `lineRange` (clamped to `lines.indices`).
    public static func annotations(
        forLines lines: [String],
        lineRange: Range<Int>,
        language: SourceLanguage,
        variables: [DebugVariable],
        previousValues: [String: String] = [:],
        maxValueLength: Int = maxValueLength
    ) -> [Int: [DebugInlineEntry]] {
        guard !lines.isEmpty, !variables.isEmpty else { return [:] }
        let varByName = snapshotValues(from: variables)
        guard !varByName.isEmpty else { return [:] }

        let lo = max(0, lineRange.lowerBound)
        let hi = min(lines.count, lineRange.upperBound)
        guard lo < hi else { return [:] }

        var result: [Int: [DebugInlineEntry]] = [:]
        for lineIndex in lo..<hi {
            let names = identifiers(in: lines[lineIndex], language: language)
            guard !names.isEmpty else { continue }
            var entries: [DebugInlineEntry] = []
            for name in names {
                guard let raw = varByName[name] else { continue }
                let changed = previousValues[name].map { $0 != raw } ?? false
                entries.append(DebugInlineEntry(
                    name: name,
                    value: truncate(raw, limit: maxValueLength),
                    changed: changed
                ))
            }
            if !entries.isEmpty {
                result[lineIndex] = entries
            }
        }
        return result
    }
}
