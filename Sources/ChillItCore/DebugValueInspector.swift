import Foundation

/// Display modes supported by the debugger value inspector popup and floating window.
public enum DebugValueViewMode: String, CaseIterable, Equatable, Sendable {
    case tree = "Tree"
    case text = "Text"
    case json = "JSON"
    case number = "Hex / Bin"
}

/// Pure debugger value inspection helpers: expression extraction at hover position,
/// full expression path construction, JSON detection/formatting, and integer base conversion.
public enum DebugValueInspector {
    private static let ignoredKeywords: Set<String> = [
        "if", "else", "for", "while", "do", "switch", "case", "default", "break", "continue",
        "return", "throw", "try", "catch", "finally", "guard", "defer", "where", "in", "as", "is",
        "let", "var", "const", "static", "final", "public", "private", "protected", "internal", "fileprivate",
        "open", "override", "virtual", "abstract", "async", "await", "yield", "using", "import", "namespace",
        "class", "struct", "enum", "interface", "protocol", "extension", "record", "func", "def", "fn",
        "function", "void", "bool", "int", "long", "short", "byte", "char", "float", "double", "decimal",
        "string", "object", "new", "delete", "sizeof", "typeof", "nameof", "true", "false", "null", "nil",
        "None", "True", "False", "and", "or", "not", "pass", "lambda", "with", "from", "package", "out", "ref"
    ]

    /// Extracts the evaluatable expression under `(column)` in `line`, supporting member access
    /// (`obj.field`, `ptr->member`, `obj?.prop`) and indexing (`arr[0]`, `res.Items[3].Name`).
    /// Returns nil when hovering over whitespace, comments, string literals, or language keywords.
    public static func expression(in line: String, at column: Int, language: SourceLanguage) -> String? {
        let chars = Array(line)
        guard !chars.isEmpty else { return nil }
        let clamped = max(0, min(chars.count - 1, column))

        // Ignore line comments and string literals at the hovered column.
        if isInsideCommentOrString(chars: chars, at: clamped, language: language) {
            return nil
        }

        // Find the identifier token under or immediately touching `clamped`.
        var probe = clamped
        if !isIdentChar(chars[probe]) {
            if probe > 0 && isIdentChar(chars[probe - 1]) {
                probe -= 1
            } else {
                return nil
            }
        }

        var identStart = probe
        while identStart > 0 && isIdentChar(chars[identStart - 1]) {
            identStart -= 1
        }
        var identEnd = probe + 1
        while identEnd < chars.count && isIdentChar(chars[identEnd]) {
            identEnd += 1
        }
        let hoveredIdent = String(chars[identStart..<identEnd])
        guard !hoveredIdent.isEmpty,
              let first = hoveredIdent.first, !first.isNumber,
              !ignoredKeywords.contains(hoveredIdent) else {
            return nil
        }

        // Walk backward through chained member accesses (`.`, `?.`, `->`, `::`) and bracketed indices (`[...]`).
        var exprStart = identStart
        while exprStart > 0 {
            var k = exprStart - 1
            while k >= 0 && (chars[k] == " " || chars[k] == "\t") { k -= 1 }
            guard k >= 0 else { break }

            // Member separator: `.`, `?.`, `->`, `::`
            var sepStart = -1
            if chars[k] == "." {
                sepStart = (k > 0 && chars[k - 1] == "?") ? k - 1 : k
            } else if chars[k] == ">" && k > 0 && chars[k - 1] == "-" {
                sepStart = k - 1
            } else if chars[k] == ":" && k > 0 && chars[k - 1] == ":" {
                sepStart = k - 1
            }
            guard sepStart > 0 else { break }

            var left = sepStart - 1
            while left >= 0 && (chars[left] == " " || chars[left] == "\t") { left -= 1 }
            guard left >= 0 else { break }

            // Skip balanced `[...]` suffix(es) before the separator (e.g. `Items[3].Name`).
            while left >= 0 && chars[left] == "]" {
                var depth = 1
                left -= 1
                while left >= 0 && depth > 0 {
                    if chars[left] == "]" { depth += 1 }
                    else if chars[left] == "[" { depth -= 1 }
                    // A call inside an index would run on hover.
                    else if chars[left] == "(" || chars[left] == ")" { return nil }
                    left -= 1
                }
                guard depth == 0 else { return hoveredIdent }
                while left >= 0 && (chars[left] == " " || chars[left] == "\t") { left -= 1 }
            }

            // `GetUser().Name`: the receiver is a call result, and evaluating the bare member
            // would show an unrelated variable with the same name.
            if left >= 0 && (chars[left] == ")" || chars[left] == "\"") { return nil }
            guard left >= 0 && isIdentChar(chars[left]) else { break }
            while left > 0 && isIdentChar(chars[left - 1]) {
                left -= 1
            }
            let prevIdent = String(chars[left...])
            let prevWord = String(prevIdent.prefix(while: isIdentChar))
            if ignoredKeywords.contains(prevWord) && prevWord != "this" && prevWord != "self" {
                break
            }
            exprStart = left
        }

        // If the hovered identifier is immediately followed by `[...]`, include the index if cursor was on/before it?
        // Keep the expression ending at `identEnd` so hovering `Items` in `res.Items[3]` inspects `res.Items`,
        // while hovering `Name` in `res.Items[3].Name` inspects `res.Items[3].Name`.
        let raw = String(chars[exprStart..<identEnd]).trimmingCharacters(in: .whitespaces)
        return raw.isEmpty ? nil : raw
    }

    /// Builds a full evaluatable expression path for a child variable under `parentExpression`.
    public static func childExpression(parent: String, child: DebugVariable) -> String {
        if let eval = child.evaluateName, !eval.isEmpty {
            return eval
        }
        let name = child.name.trimmingCharacters(in: .whitespaces)
        guard !parent.isEmpty else { return name }
        if name.hasPrefix("[") {
            return parent + name
        }
        if name.hasPrefix(".") || name.hasPrefix("->") {
            return parent + name
        }
        return "\(parent).\(name)"
    }

    /// How a debugger value reads, for coloring it like source code.
    public enum ValueKind: Equatable, Sendable {
        case string, number, keyword, object, other
    }

    public static func valueKind(_ value: String) -> ValueKind {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first else { return .other }
        if first == "\"" || first == "'" || trimmed.hasPrefix("@\"") || trimmed.hasPrefix("$\"") { return .string }
        if ["null", "nil", "None", "true", "false", "True", "False", "nullptr", "undefined"].contains(trimmed) { return .keyword }
        if parseInteger(trimmed) != nil || Double(trimmed) != nil { return .number }
        if first == "{" || first == "[" || first == "(" { return .object }
        return .other
    }

    /// The type without namespaces, keeping generic arguments readable:
    /// `System.Collections.Generic.List<SapSigur.Item>` becomes `List<Item>`.
    public static func shortTypeName(_ type: String) -> String {
        var result = ""
        var segment = ""
        func flush() { result += segment; segment = "" }
        for ch in type {
            switch ch {
            case ".":
                segment = ""
            case "<", ">", ",", "[", "]", "(", ")", " ":
                flush()
                result.append(ch)
            default:
                segment.append(ch)
            }
        }
        flush()
        return result
    }

    /// The value as shown in a tree row: object summaries such as `{SapSigur.ZsigurPernr}`
    /// lose their namespace, and very long values are cut (the Text view shows them whole).
    public static func displayValue(_ value: String, limit: Int = 240) -> String {
        var shown = value
        if shown.hasPrefix("{"), shown.hasSuffix("}"), !shown.contains(" "), shown.count > 2 {
            shown = "{" + shortTypeName(String(shown.dropFirst().dropLast())) + "}"
        }
        shown = shown.replacingOccurrences(of: "\r\n", with: "⏎").replacingOccurrences(of: "\n", with: "⏎")
        if shown.count > limit { shown = String(shown.prefix(limit)) + "…" }
        return shown
    }

    /// Determines which display modes are relevant for a value.
    public static func availableModes(value: String, type: String?, hasChildren: Bool) -> [DebugValueViewMode] {
        var modes: [DebugValueViewMode] = [.tree, .text]
        if prettyJSON(value) != nil {
            modes.append(.json)
        }
        if parseInteger(value) != nil {
            modes.append(.number)
        }
        return modes
    }

    /// Unquotes a debugger-formatted string literal (e.g. `"hello\nworld"` -> `hello\nworld`).
    public static func unquoteString(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return trimmed }
        let quote: Character?
        if trimmed.first == "\"" && trimmed.last == "\"" { quote = "\"" }
        else if trimmed.first == "'" && trimmed.last == "'" { quote = "'" }
        else { quote = nil }
        guard let q = quote else { return trimmed }

        let inner = trimmed.dropFirst().dropLast()
        var out = ""
        out.reserveCapacity(inner.count)
        var i = inner.startIndex
        while i < inner.endIndex {
            let ch = inner[i]
            if ch == "\\" {
                let next = inner.index(after: i)
                if next < inner.endIndex {
                    switch inner[next] {
                    case "n": out.append("\n")
                    case "r": out.append("\r")
                    case "t": out.append("\t")
                    case "\\": out.append("\\")
                    case "\"": out.append("\"")
                    case "'": out.append("'")
                    case let other:
                        if other == q { out.append(q) }
                        else { out.append("\\"); out.append(other) }
                    }
                    i = inner.index(after: next)
                    continue
                }
            }
            out.append(ch)
            i = inner.index(after: i)
        }
        return out
    }

    /// Detects if `raw` (either raw or quoted string literal) is valid JSON object/array
    /// and returns pretty-printed JSON.
    public static func prettyJSON(_ raw: String) -> String? {
        let unquoted = unquoteString(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard (unquoted.hasPrefix("{") && unquoted.hasSuffix("}"))
                || (unquoted.hasPrefix("[") && unquoted.hasSuffix("]")) else {
            return nil
        }
        guard let data = unquoted.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: pretty, encoding: .utf8) else {
            return nil
        }
        return text
    }

    /// Parses an integer value from debugger output (`42`, `-100`, `0x2a`, `42 (0x2a)`).
    public static func parseInteger(_ raw: String) -> Int64? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let token = trimmed.split(separator: " ", maxSplits: 1).first.map(String.init) ?? trimmed
        if token.hasPrefix("0x") || token.hasPrefix("0X") {
            return Int64(token.dropFirst(2), radix: 16)
        }
        if token.hasPrefix("-0x") || token.hasPrefix("-0X") {
            guard let mag = Int64(token.dropFirst(3), radix: 16) else { return nil }
            return -mag
        }
        return Int64(token)
    }

    /// Formats an integer in decimal, hexadecimal, and binary representations.
    public static func formatIntegerBases(_ value: Int64) -> String {
        let hex: String
        let bin: String
        if value < 0 {
            let bits = UInt64(bitPattern: value)
            hex = "-0x" + String(-value, radix: 16, uppercase: true) + " (two's comp: 0x" + String(bits, radix: 16, uppercase: true) + ")"
            bin = "-0b" + groupedBinary(UInt64(-value))
        } else {
            hex = "0x" + String(value, radix: 16, uppercase: true)
            bin = "0b" + groupedBinary(UInt64(value))
        }
        return "Dec: \(value)\nHex: \(hex)\nBin: \(bin)"
    }

    private static func groupedBinary(_ value: UInt64) -> String {
        let raw = String(value, radix: 2)
        let pad = (4 - (raw.count % 4)) % 4
        let padded = String(repeating: "0", count: pad) + raw
        var groups: [String] = []
        var i = padded.startIndex
        while i < padded.endIndex {
            let end = padded.index(i, offsetBy: 4, limitedBy: padded.endIndex) ?? padded.endIndex
            groups.append(String(padded[i..<end]))
            i = end
        }
        return groups.joined(separator: "_")
    }

    private static func isIdentChar(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || ch == "_" || ch == "$"
    }

    private static func isInsideCommentOrString(chars: [Character], at target: Int, language: SourceLanguage) -> Bool {
        var inDouble = false
        var inSingle = false
        var escaped = false
        var i = 0
        while i <= target && i < chars.count {
            let ch = chars[i]
            if escaped {
                escaped = false
                i += 1
                continue
            }
            if inDouble {
                if ch == "\\" { escaped = true }
                else if ch == "\"" { inDouble = false }
                if i == target { return true }
                i += 1
                continue
            }
            if inSingle {
                if ch == "\\" { escaped = true }
                else if ch == "'" { inSingle = false }
                if i == target { return true }
                i += 1
                continue
            }
            if ch == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
                return true
            }
            if language == .python && ch == "#" {
                return true
            }
            if ch == "\"" {
                inDouble = true
                if i == target { return true }
            } else if ch == "'" {
                inSingle = true
                if i == target { return true }
            }
            i += 1
        }
        return false
    }
}
