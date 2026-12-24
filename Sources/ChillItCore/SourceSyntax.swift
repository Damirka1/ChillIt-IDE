import Foundation

/// A language the editor recognizes by file name, used for highlighting and the status bar.
public enum SourceLanguage: String, Sendable, CaseIterable {
    case swift, kotlin, java, csharp, cpp, python, javascript, typescript, html, css, scss, json, markdown, sql, plainText

    public init(fileName: String) {
        let ext = (fileName as NSString).pathExtension.lowercased()
        switch ext {
        case "swift": self = .swift
        case "kt", "kts": self = .kotlin
        case "java": self = .java
        case "cs": self = .csharp
        case "c", "cc", "cpp", "cxx", "h", "hh", "hpp", "hxx", "m", "mm": self = .cpp
        case "py", "pyi": self = .python
        case "js", "mjs", "cjs", "jsx": self = .javascript
        case "ts", "mts", "cts", "tsx": self = .typescript
        case "html", "htm", "xhtml", "vue", "svelte": self = .html
        case "css": self = .css
        case "scss", "sass", "less": self = .scss
        case "json": self = .json
        case "md", "markdown": self = .markdown
        case "sql", "ddl", "psql": self = .sql
        default: self = .plainText
        }
    }

    /// The language named after the ``` of a block of code: a file extension or the name itself.
    public init(fence: String) {
        let name = fence.lowercased().prefix { !$0.isWhitespace && $0 != "{" && $0 != ":" }
        switch name {
        case "c#", "csharp": self = .csharp
        case "c++", "objc", "objective-c": self = .cpp
        case "jsonc", "json5": self = .json
        case "xml", "xaml", "svg": self = .html
        case "postgres", "postgresql", "mysql", "sqlite", "tsql", "plsql": self = .sql
        default: self = SourceLanguage(rawValue: String(name)) ?? SourceLanguage(fileName: "code." + name)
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
        case .javascript: "JavaScript"
        case .typescript: "TypeScript"
        case .html: "HTML"
        case .css: "CSS"
        case .scss: "SCSS"
        case .json: "JSON"
        case .markdown: "Markdown"
        case .sql: "SQL"
        case .plainText: L("Plain Text")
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
        case .javascript, .typescript:
            Self.javaScriptKeywords.union(self == .typescript ? Self.typeScriptKeywords : [])
        case .json: ["true", "false", "null"]
        case .html, .css, .scss, .markdown, .sql, .plainText: []
        }
    }

    public var lineComment: String? {
        switch self {
        case .python: "#"
        case .sql: "--"
        case .json, .markdown, .plainText, .html, .css: nil
        default: "//"
        }
    }

    private static let javaScriptKeywords: Set<String> = [
        "async", "await", "break", "case", "catch", "class", "const", "continue", "debugger", "default",
        "delete", "do", "else", "export", "extends", "false", "finally", "for", "from", "function", "get",
        "if", "import", "in", "instanceof", "let", "new", "null", "of", "return", "set", "static", "super",
        "switch", "this", "throw", "true", "try", "typeof", "undefined", "var", "void", "while", "with", "yield"
    ]

    private static let typeScriptKeywords: Set<String> = [
        "abstract", "any", "as", "asserts", "bigint", "boolean", "declare", "enum", "implements", "infer",
        "interface", "is", "keyof", "module", "namespace", "never", "number", "object", "override", "private",
        "protected", "public", "readonly", "satisfies", "string", "symbol", "type", "unique", "unknown"
    ]
}

/// The role of a run of source text; the theme maps each role to a color.
public enum SyntaxRole: String, Sendable, CaseIterable {
    case plain, keyword, type, function, property, string, number, comment, attribute
    case namespace, interface, structure, enumeration, parameter, variable, constant, typeParameter, field, event
    case bracketOne, bracketTwo, bracketThree, todo, fixme, hack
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
        case .sql: return sql(line)
        case .html: return html(Array(line))
        case .css, .scss: return stylesheet(Array(line), scss: language == .scss)
        default: return code(Array(line), language: language)
        }
    }

    private static func markdown(_ line: String) -> [SyntaxToken] {
        let trimmed = line.drop { $0 == " " }
        if trimmed.hasPrefix("#") { return [SyntaxToken(line, .keyword)] }
        if trimmed.hasPrefix("```") || trimmed.hasPrefix(">") { return [SyntaxToken(line, .comment)] }
        return [SyntaxToken(line, .plain)]
    }

    private static func sql(_ line: String) -> [SyntaxToken] {
        SQLScript.tokens(line, engine: .postgresql).map { token in
            let role: SyntaxRole
            switch token.kind {
            case .comment: role = .comment
            case .quoted: role = .string
            case .number: role = .number
            case .word where SQLScript.keywords.contains(token.text.uppercased()): role = .keyword
            default: role = .plain
            }
            return SyntaxToken(token.text, role)
        }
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
            if c == "\"" || (c == "'" && language != .swift && language != .json)
                || (c == "`" && (language == .javascript || language == .typescript)) {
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

    /// One line of HTML: tags and their names, attribute names and values, comments, text.
    private static func html(_ chars: [Character]) -> [SyntaxToken] {
        var tokens: [SyntaxToken] = []
        func emit(_ text: String, _ role: SyntaxRole) {
            if let last = tokens.last, last.role == role { tokens[tokens.count - 1].text += text } else { tokens.append(SyntaxToken(text, role)) }
        }
        var i = 0
        var inTag = false
        while i < chars.count {
            let c = chars[i]
            if !inTag, c == "<", i + 3 < chars.count, chars[i + 1] == "!", chars[i + 2] == "-", chars[i + 3] == "-" {
                var end = i + 4
                while end + 2 < chars.count, !(chars[end] == "-" && chars[end + 1] == "-" && chars[end + 2] == ">") { end += 1 }
                end = min(chars.count, end + 3)
                emit(String(chars[i..<end]), .comment)
                i = end
                continue
            }
            if !inTag, c == "<", i + 1 < chars.count, chars[i + 1].isLetter || chars[i + 1] == "/" || chars[i + 1] == "!" {
                var end = i + 1
                if chars[end] == "/" || chars[end] == "!" { end += 1 }
                while end < chars.count, chars[end].isLetter || chars[end].isNumber || chars[end] == "-" || chars[end] == ":" || chars[end] == "." { end += 1 }
                emit(String(chars[i..<end]), .keyword)
                i = end
                inTag = true
                continue
            }
            if inTag {
                if c == ">" || (c == "/" && i + 1 < chars.count && chars[i + 1] == ">") {
                    let end = c == ">" ? i + 1 : i + 2
                    emit(String(chars[i..<end]), .keyword)
                    i = end
                    inTag = false
                    continue
                }
                if c == "\"" || c == "'" {
                    var end = i + 1
                    while end < chars.count, chars[end] != c { end += 1 }
                    end = min(chars.count, end + 1)
                    emit(String(chars[i..<end]), .string)
                    i = end
                    continue
                }
                if c.isLetter || c == "@" || c == ":" || c == "_" || c == "#" || c == "[" || c == "(" || c == "*" {
                    var end = i + 1
                    while end < chars.count, !" =>/\t".contains(chars[end]) { end += 1 }
                    emit(String(chars[i..<end]), .property)
                    i = end
                    continue
                }
            } else if c == "&" {
                var end = i + 1
                while end < chars.count, chars[end].isLetter || chars[end].isNumber || chars[end] == "#" { end += 1 }
                if end < chars.count, chars[end] == ";" {
                    emit(String(chars[i...end]), .number)
                    i = end + 1
                    continue
                }
            }
            emit(String(c), .plain)
            i += 1
        }
        return tokens
    }

    /// One line of CSS or SCSS: selectors, properties, values, at-rules, variables, comments.
    private static func stylesheet(_ chars: [Character], scss: Bool) -> [SyntaxToken] {
        var tokens: [SyntaxToken] = []
        func emit(_ text: String, _ role: SyntaxRole) {
            if let last = tokens.last, last.role == role { tokens[tokens.count - 1].text += text } else { tokens.append(SyntaxToken(text, role)) }
        }
        // A line with a colon outside parentheses before any brace is a declaration.
        var isDeclaration: Bool = {
            var depth = 0
            for c in chars {
                if c == "(" { depth += 1 } else if c == ")" { depth -= 1 }
                if c == "{" || c == ";" && depth == 0 { return false }
                if c == ":" && depth == 0 { return true }
            }
            return false
        }() && !chars.contains("{")
        var i = 0
        var seenColon = false
        while i < chars.count {
            let c = chars[i]
            if c == "/", i + 1 < chars.count, chars[i + 1] == "*" {
                var end = i + 2
                while end + 1 < chars.count, !(chars[end] == "*" && chars[end + 1] == "/") { end += 1 }
                end = min(chars.count, end + 2)
                emit(String(chars[i..<end]), .comment)
                i = end
                continue
            }
            if scss, c == "/", i + 1 < chars.count, chars[i + 1] == "/" {
                emit(String(chars[i...]), .comment)
                break
            }
            if c == "\"" || c == "'" {
                var end = i + 1
                while end < chars.count, chars[end] != c { end += 1 }
                end = min(chars.count, end + 1)
                emit(String(chars[i..<end]), .string)
                i = end
                continue
            }
            if c == "@" || (scss && c == "$") {
                var end = i + 1
                while end < chars.count, chars[end].isLetter || chars[end].isNumber || chars[end] == "-" || chars[end] == "_" { end += 1 }
                emit(String(chars[i..<end]), c == "@" ? .keyword : .attribute)
                i = end
                continue
            }
            if c == "#", seenColon {
                var end = i + 1
                while end < chars.count, chars[end].isHexDigit { end += 1 }
                emit(String(chars[i..<end]), .number)
                i = end
                continue
            }
            if c.isNumber || (c == "." && i + 1 < chars.count && chars[i + 1].isNumber && seenColon) {
                var end = i + 1
                while end < chars.count, chars[end].isNumber || chars[end] == "." || chars[end].isLetter || chars[end] == "%" { end += 1 }
                emit(String(chars[i..<end]), .number)
                i = end
                continue
            }
            if c.isLetter || c == "-" || c == "_" || c == "." || c == "#" || c == "&" || c == ":" && !isDeclaration {
                var end = i + 1
                while end < chars.count, chars[end].isLetter || chars[end].isNumber || "-_".contains(chars[end]) { end += 1 }
                let word = String(chars[i..<end])
                let role: SyntaxRole
                if isDeclaration && !seenColon {
                    role = .property
                } else if isDeclaration {
                    role = end < chars.count && chars[end] == "(" ? .function : .plain
                } else {
                    role = c == "." || c == "#" || c == ":" || c == "&" ? .attribute : .type
                }
                emit(word, role)
                i = end
                continue
            }
            switch c {
            case "{": isDeclaration = true; seenColon = false
            case "}": isDeclaration = false; seenColon = false
            case ";": seenColon = false
            case ":": seenColon = true
            default: break
            }
            emit(String(c), .plain)
            i += 1
        }
        return tokens
    }
}
