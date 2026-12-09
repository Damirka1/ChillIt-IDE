import Foundation

/// A language the editor recognizes by file name, used for highlighting and the status bar.
public enum SourceLanguage: String, Sendable, CaseIterable {
    case swift, kotlin, java, csharp, cpp, python, json, markdown, plainText

    public init(fileName: String) {
        let ext = (fileName as NSString).pathExtension.lowercased()
        switch ext {
        case "swift": self = .swift
        case "kt", "kts": self = .kotlin
        case "java": self = .java
        case "cs": self = .csharp
        case "c", "cc", "cpp", "cxx", "h", "hh", "hpp", "hxx", "m", "mm": self = .cpp
        case "py", "pyi": self = .python
        case "json": self = .json
        case "md", "markdown": self = .markdown
        default: self = .plainText
        }
    }

    public var displayName: String {
        switch self {
        case .swift: "Swift"
        case .kotlin: "Kotlin"
        case .java: "Java"
        case .csharp: "C#"
        case .cpp: "C++"
        case .python: "Python"
        case .json: "JSON"
        case .markdown: "Markdown"
        case .plainText: "Plain Text"
        }
    }

    fileprivate var keywords: Set<String> {
        switch self {
        case .swift: [
            "actor", "any", "as", "associatedtype", "async", "await", "break", "case", "catch", "class",
            "continue", "default", "defer", "deinit", "do", "else", "enum", "extension", "fallthrough",
            "false", "fileprivate", "final", "for", "func", "get", "guard", "if", "import", "in", "init",
            "inout", "internal", "is", "lazy", "let", "mutating", "nil", "nonisolated", "open", "operator",
            "override", "private", "protocol", "public", "repeat", "rethrows", "return", "self", "Self",
            "set", "some", "static", "struct", "subscript", "super", "switch", "throw", "throws", "true",
            "try", "typealias", "var", "weak", "where", "while", "willSet", "didSet", "unowned", "consuming",
            "borrowing", "sending"
        ]
        case .kotlin: [
            "abstract", "as", "break", "by", "class", "companion", "const", "continue", "data", "do", "else",
            "enum", "false", "final", "for", "fun", "if", "import", "in", "init", "inline", "interface",
            "internal", "is", "lateinit", "null", "object", "open", "operator", "override", "package",
            "private", "protected", "public", "return", "sealed", "super", "suspend", "this", "throw", "true",
            "try", "typealias", "val", "var", "when", "while"
        ]
        case .java: [
            "abstract", "assert", "boolean", "break", "byte", "case", "catch", "char", "class", "const",
            "continue", "default", "do", "double", "else", "enum", "extends", "false", "final", "finally",
            "float", "for", "if", "implements", "import", "instanceof", "int", "interface", "long", "new",
            "null", "package", "private", "protected", "public", "record", "return", "short", "static",
            "super", "switch", "synchronized", "this", "throw", "throws", "true", "try", "var", "void",
            "volatile", "while", "yield"
        ]
        case .csharp: [
            "abstract", "as", "async", "await", "base", "bool", "break", "byte", "case", "catch", "char",
            "class", "const", "continue", "decimal", "default", "delegate", "do", "double", "else", "enum",
            "event", "false", "finally", "float", "for", "foreach", "get", "if", "in", "init", "int",
            "interface", "internal", "is", "long", "namespace", "new", "null", "object", "out", "override",
            "params", "private", "protected", "public", "readonly", "record", "ref", "return", "sealed", "set",
            "static", "string", "struct", "switch", "this", "throw", "true", "try", "using", "var", "virtual",
            "void", "while", "yield"
        ]
        case .cpp: [
            "auto", "bool", "break", "case", "catch", "char", "class", "const", "constexpr", "continue",
            "default", "delete", "do", "double", "else", "enum", "explicit", "extern", "false", "float", "for",
            "friend", "if", "inline", "int", "long", "namespace", "new", "noexcept", "nullptr", "operator",
            "override", "private", "protected", "public", "return", "short", "signed", "sizeof", "static",
            "struct", "switch", "template", "this", "throw", "true", "try", "typedef", "typename", "union",
            "unsigned", "using", "virtual", "void", "volatile", "while"
        ]
        case .python: [
            "False", "None", "True", "and", "as", "assert", "async", "await", "break", "class", "continue",
            "def", "del", "elif", "else", "except", "finally", "for", "from", "global", "if", "import", "in",
            "is", "lambda", "match", "case", "nonlocal", "not", "or", "pass", "raise", "return", "self", "try",
            "while", "with", "yield"
        ]
        case .json: ["true", "false", "null"]
        case .markdown, .plainText: []
        }
    }

    fileprivate var lineComment: String? {
        switch self {
        case .python: "#"
        case .json, .markdown, .plainText: nil
        default: "//"
        }
    }
}

/// The role of a run of source text; the theme maps each role to a color.
public enum SyntaxRole: Sendable, Equatable {
    case plain, keyword, type, function, property, string, number, comment, attribute
}

public struct SyntaxToken: Sendable, Equatable {
    public var text: String
    public var role: SyntaxRole
    public var underline: Bool

    public init(_ text: String, _ role: SyntaxRole, underline: Bool = false) {
        self.text = text
        self.role = role
        self.underline = underline
    }
}

/// Single-line tokenizer: fast enough to run for every visible row on each redraw.
/// Block comments and strings that span lines are not tracked yet.
public enum SyntaxTokenizer {
    public static func tokenize(_ line: String, language: SourceLanguage) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        switch language {
        case .plainText: return [SyntaxToken(line, .plain)]
        case .markdown: return markdown(line)
        default: return code(Array(line), language: language)
        }
    }

    private static func markdown(_ line: String) -> [SyntaxToken] {
        let trimmed = line.drop { $0 == " " }
        if trimmed.hasPrefix("#") { return [SyntaxToken(line, .keyword)] }
        if trimmed.hasPrefix("```") || trimmed.hasPrefix(">") { return [SyntaxToken(line, .comment)] }
        return [SyntaxToken(line, .plain)]
    }

    private static func code(_ chars: [Character], language: SourceLanguage) -> [SyntaxToken] {
        var tokens: [SyntaxToken] = []
        let keywords = language.keywords
        let comment = language.lineComment.map(Array.init)
        var i = 0

        func emit(_ range: Range<Int>, _ role: SyntaxRole, underline: Bool = false) {
            let text = String(chars[range])
            if let last = tokens.last, last.role == role, last.underline == underline {
                tokens[tokens.count - 1].text += text
            } else {
                tokens.append(SyntaxToken(text, role, underline: underline))
            }
        }
        func emitStringWithURLs(_ range: Range<Int>) {
            // Split out http:// and https:// URLs inside string literals so they can be underlined.
            var cursor = range.lowerBound
            let upper = range.upperBound
            while cursor < upper {
                let isHTTPS = starts(["h", "t", "t", "p", "s", ":", "/", "/"], at: cursor)
                let isHTTP = !isHTTPS && starts(["h", "t", "t", "p", ":", "/", "/"], at: cursor)
                if isHTTPS || isHTTP {
                    var urlEnd = cursor + (isHTTPS ? 8 : 7)
                    while urlEnd < upper {
                        let ch = chars[urlEnd]
                        if ch == "\"" || ch == "'" || ch == " " || ch == "\t" || ch == ")" || ch == ">" { break }
                        urlEnd += 1
                    }
                    emit(cursor..<urlEnd, .string, underline: true)
                    cursor = urlEnd
                } else {
                    emit(cursor..<cursor + 1, .string, underline: false)
                    cursor += 1
                }
            }
        }
        func starts(_ prefix: [Character], at index: Int) -> Bool {
            index + prefix.count <= chars.count && Array(chars[index..<index + prefix.count]) == prefix
        }
        func isIdentifierStart(_ c: Character) -> Bool { c.isLetter || c == "_" }
        func isIdentifierPart(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }

        while i < chars.count {
            let c = chars[i]

            if let comment, starts(comment, at: i) {
                emit(i..<chars.count, .comment)
                break
            }
            if language != .python, language != .json, starts(["/", "*"], at: i) {
                var end = i + 2
                while end < chars.count, !starts(["*", "/"], at: end) { end += 1 }
                end = min(chars.count, end + 2)
                emit(i..<end, .comment)
                i = end
                continue
            }
            if c == "\"" || (c == "'" && language != .swift && language != .json) {
                var end = i + 1
                var escaped = false
                while end < chars.count {
                    let s = chars[end]
                    end += 1
                    if escaped { escaped = false } else if s == "\\" { escaped = true } else if s == c { break }
                }
                // A JSON string followed by `:` is an object key.
                var after = end
                while after < chars.count, chars[after] == " " { after += 1 }
                let isKey = language == .json && after < chars.count && chars[after] == ":"
                if isKey {
                    emit(i..<end, .property)
                } else {
                    emitStringWithURLs(i..<end)
                }
                i = end
                continue
            }
            if (c == "@" || c == "#") && i + 1 < chars.count && isIdentifierStart(chars[i + 1]) {
                var end = i + 1
                while end < chars.count, isIdentifierPart(chars[end]) { end += 1 }
                emit(i..<end, .attribute)
                i = end
                continue
            }
            if c.isNumber {
                var end = i + 1
                while end < chars.count, chars[end].isHexDigit || "._xXoObB".contains(chars[end]) { end += 1 }
                emit(i..<end, .number)
                i = end
                continue
            }
            if isIdentifierStart(c) {
                var end = i + 1
                while end < chars.count, isIdentifierPart(chars[end]) { end += 1 }
                let word = String(chars[i..<end])
                var next = end
                while next < chars.count, chars[next] == " " { next += 1 }
                let role: SyntaxRole
                if keywords.contains(word) {
                    role = .keyword
                } else if next < chars.count, chars[next] == "(" {
                    role = word.first!.isUppercase ? .type : .function
                } else if word.first!.isUppercase, language != .json {
                    role = .type
                } else {
                    role = .plain
                }
                emit(i..<end, role)
                i = end
                continue
            }
            emit(i..<i + 1, .plain)
            i += 1
        }
        return tokens
    }
}
