import Foundation

/// What Quick Documentation shows for a symbol.
public struct SymbolDocumentation: Sendable, Equatable {
    /// The declaration without its body.
    public var signature: String
    /// The comment above it (or the Python docstring) as readable text; empty when there is none.
    public var text: String
    public var line: Int

    /// The same Markdown shape language servers answer with.
    public var markdown: String { "```\n\(signature)\n```" + (text.isEmpty ? "" : "\n\n" + text) }
}

/// Finds declarations and the comments written above them without a language server,
/// for any language whose comments look like `//`, `/* */`, `#`, `--`, `<!-- -->` or a docstring.
public enum DocComment {
    /// The declaration of `name` in the file: documented ones first, then the closest to `near`.
    public static func find(_ name: String, in lines: [String], language: SourceLanguage, near: Int? = nil) -> SymbolDocumentation? {
        guard !name.isEmpty, let patterns = Patterns(name, language) else { return nil }
        var best: (rank: (Int, Int, Int), found: SymbolDocumentation)?
        for (index, line) in lines.enumerated() where line.count < 2_000 && line.contains(name) {
            guard !isComment(line, language), let tier = patterns.tier(line) else { continue }
            let found = documentation(at: index, in: lines, language: language)
            if index == near { return found }
            let rank = (tier, found.text.isEmpty ? 1 : 0, abs(index - (near ?? 0)))
            if best == nil || rank < best!.rank { best = (rank, found) }
        }
        return best?.found
    }

    /// The declaration on `line` with its comment.
    public static func documentation(at line: Int, in lines: [String], language: SourceLanguage) -> SymbolDocumentation {
        guard lines.indices.contains(line) else { return .init(signature: "", text: "", line: line) }
        var text = language == .python ? docstring(after: line, in: lines) ?? "" : ""
        if text.isEmpty { text = comment(above: line, in: lines, language: language) }
        return .init(signature: signature(at: line, in: lines, language: language), text: text, line: line)
    }

    /// The name under the pointer. CSS names contain dashes.
    public static func symbol(in line: String, at column: Int, language: SourceLanguage) -> (column: Int, name: String)? {
        guard language == .css || language == .scss else { return LSPText.identifier(in: line, at: column) }
        let characters = Array(line)
        func isPart(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" || c == "-" }
        var start = min(max(0, column), characters.count), end = start
        while start > 0, isPart(characters[start - 1]) { start -= 1 }
        while end < characters.count, isPart(characters[end]) { end += 1 }
        guard start < end, !characters[start].isNumber else { return nil }
        return (start, String(characters[start..<end]))
    }

    /// Whether a word is a name worth explaining: not inside a comment or a string, not a keyword or a number.
    public static func isName(in line: String, at column: Int, language: SourceLanguage) -> Bool {
        guard language != .markdown, language != .json, !isComment(line, language) else { return false }
        var position = 0
        for token in SyntaxTokenizer.tokenize(line, language: language) {
            position += token.text.count
            guard column < position else { continue }
            return ![.comment, .string, .number, .keyword, .todo, .fixme, .hack].contains(token.role)
        }
        return true
    }

    // MARK: - Declarations

    private struct Patterns {
        /// Most certain first.
        private let expressions: [NSRegularExpression]
        private static let statements: Set<Substring> = [
            "return", "new", "throw", "await", "else", "case", "yield", "in", "is", "as", "not", "and", "or", "if", "while",
            "for", "switch", "import", "from", "using", "goto", "delete", "typeof", "print", "echo", "try", "do", "raise", "package"
        ]

        init?(_ name: String, _ language: SourceLanguage) {
            let n = "(?<![\\w$-])" + NSRegularExpression.escapedPattern(for: name) + "(?![\\w-])"
            let word = "(?<![\\w])" + NSRegularExpression.escapedPattern(for: name) + "(?![\\w])"
            var sources: [String]
            switch language {
            case .markdown, .json: return nil
            case .css, .scss:
                let css = NSRegularExpression.escapedPattern(for: name) + "(?![\\w-])"
                sources = ["^\\s*(?:@mixin|@function|@keyframes|%)\\s*\(css)", "^\\s*\\$?\(css)\\s*:(?!:)", "^[^{};:]*[.#]\(css)[^;]*[{,]?\\s*$"]
                if !name.hasPrefix("--") { sources[1] = "^\\s*\\$\(css)\\s*:" }
            case .sql:
                sources = ["(?i)^\\s*(?:create|alter)\\s+(?:or\\s+(?:replace|alter)\\s+)?(?:\\w+\\s+){0,3}?(?:table|view|procedure|proc|function|trigger|index|type|sequence|schema)\\s+(?:if\\s+not\\s+exists\\s+)?(?:[\\[\"`]?\\w+[\\]\"`]?\\.)?[\\[\"`]?\(word)",
                           "(?i)^\\s*[\\[\"`]?\(word)[\\]\"`]?\\s+(?:\\w*int|\\w*char|text|bool\\w*|date\\w*|time\\w*|numeric|decimal|real|float|double|uuid|json\\w*|bytea|blob|bit|money|serial|bigserial)\\b"]
            case .html: sources = ["\\bid\\s*=\\s*[\"']\(n)[\"']"]
            default:
                let keyword = "(?:func|fun|def|class|struct|enum|interface|protocol|trait|type|typealias|record|object|actor|module|namespace|fn|function|let|var|val|const|static|mod|union|macro|associatedtype|case|event|precedencegroup|#define|@interface|@protocol)"
                sources = ["(?:^|[\\s;{(])\(keyword)[\\s*&]+(?:\(keyword)\\s+)*(?:<[^>]*>\\s*)?(?:\\([^)]*\\)\\s*)?(?:[\\w<>?]+(?:\\.|::))*`?\(word)"]
                switch language {
                case .java, .csharp, .cpp, .plainText:
                    sources.append("^\\s*(?:[\\w$<>\\[\\],.:&*?~]+\\s+)+[*&]*(?:[\\w<>]+::)*~?\(word)\\s*(?:<[^>]*>)?\\s*\\(")
                    sources.append("^\\s*(?:\\w+::)+~?\(word)\\s*\\(")
                    sources.append("^\\s*(?:[\\w$<>\\[\\],.:&*?]+\\s+)+[*&]*\(word)\\s*(?:=(?!=)|;|\\{|=>|$)")
                case .javascript, .typescript:
                    let modifiers = "(?:(?:async|static|get|set|public|private|protected|readonly|override|abstract|export|default|declare)\\s+)*"
                    sources.append("^\\s*\(modifiers)[*#]?\(n)\\s*(?:<[^>]*>)?\\([^;]*(?:\\{|,|\\()\\s*$")
                    sources.append("^\\s*\(modifiers)#?\(n)[?!]?\\s*(?::|=(?!=))")
                default: break
                }
                if language == .plainText { sources.append("^\\s*\(word)\\s*\\(\\)\\s*\\{?") }
                if language == .python || language == .plainText { sources.append("^\\s*\(word)\\s*(?::[^=]+)?=(?!=)") }
                if language == .java || language == .csharp || language == .kotlin { sources.append("^\\s*\(word)\\s*(?:\\([^;]*\\))?\\s*[,;{]?\\s*$") }
            }
            expressions = sources.compactMap { try? NSRegularExpression(pattern: $0) }
        }

        func tier(_ line: String) -> Int? {
            let range = NSRange(line.startIndex..., in: line)
            guard let tier = expressions.firstIndex(where: { $0.firstMatch(in: line, range: range) != nil }) else { return nil }
            // `return foo(` looks like `Type foo(`.
            let first = line.drop(while: \.isWhitespace).prefix { $0.isLetter }
            return tier > 0 && Self.statements.contains(first) ? nil : tier
        }
    }

    private static func signature(at line: Int, in lines: [String], language: SourceLanguage) -> String {
        var depth = 0
        var result: [String] = []
        let indent = lines[line].prefix(while: \.isWhitespace).count
        let keepsBraces = language == .css || language == .scss
        for index in line..<min(lines.count, line + 12) {
            var kept = "", ended = false
            var quote: Character?
            for character in lines[index] {
                if let open = quote { if character == open { quote = nil } }
                else if character == "\"" || character == "`" { quote = character }
                else if "([".contains(character) { depth += 1 }
                else if ")]".contains(character) { depth = max(0, depth - 1) }
                else if depth == 0, character == "{" || character == ";" { ended = true; break }
                kept.append(character)
            }
            let own = kept.prefix(while: \.isWhitespace).count
            result.append(String(kept.dropFirst(min(own, indent)).prefix(240)))
            if ended || depth == 0 || keepsBraces { break }
        }
        var text = result.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if language == .python, text.hasSuffix(":") { text.removeLast() }
        if language == .csharp, let arrow = text.range(of: "=>") { text = String(text[..<arrow.lowerBound]).trimmingCharacters(in: .whitespaces) }
        if text.hasSuffix("=>") { text = String(text.dropLast(2)).trimmingCharacters(in: .whitespaces) }
        return text
    }

    // MARK: - Comments

    private static func usesHash(_ language: SourceLanguage) -> Bool { language == .python || language == .plainText }
    private static func usesDashes(_ language: SourceLanguage) -> Bool { language == .sql || language == .plainText }

    private static func lineMarker(_ text: Substring, _ language: SourceLanguage) -> String? {
        if text.hasPrefix("//") { return "//" }
        if usesDashes(language), text.hasPrefix("--") { return "--" }
        if usesHash(language), text.hasPrefix("#"), !text.hasPrefix("#["), !text.hasPrefix("#!"), !text.hasPrefix("#define"), !text.hasPrefix("#include") { return "#" }
        return nil
    }

    private static func isComment(_ line: String, _ language: SourceLanguage) -> Bool {
        let text = line.drop(while: \.isWhitespace)
        if language == .css, text.hasPrefix("*") { return !text.contains("{") }
        return lineMarker(text, language) != nil || text.hasPrefix("/*") || text.hasPrefix("* ") || text.hasPrefix("*/") || text.hasPrefix("<!--")
    }

    private static func isAttribute(_ text: String, _ language: SourceLanguage) -> Bool {
        if text.hasPrefix("@") { return language != .css && language != .scss }
        return text.hasPrefix("#[") || (text.hasPrefix("[") && text.hasSuffix("]")) || text.hasPrefix("template<") || text.hasPrefix("template <")
            || text.hasPrefix("__attribute__")
    }

    private static func comment(above line: Int, in lines: [String], language: SourceLanguage) -> String {
        var index = line - 1
        func text(_ index: Int) -> String { lines[index].trimmingCharacters(in: .whitespaces) }
        while index >= 0, isAttribute(text(index), language) { index -= 1 }
        guard index >= 0 else { return "" }
        let last = text(index)
        for (open, close) in [("/*", "*/"), ("<!--", "-->")] where last.hasSuffix(close) {
            var start = index
            while start >= 0, !text(start).contains(open) { start -= 1 }
            guard start >= 0, text(start).hasPrefix(open) else { return "" }
            return clean((start...index).map { block(text($0), open: open, close: close) })
        }
        var collected: [String] = []
        while index >= 0, let marker = lineMarker(Substring(text(index)), language) {
            var body = text(index).dropFirst(marker.count)
            while let next = body.first, "/!#-".contains(next), marker.contains(next) || next == "!" { body = body.dropFirst() }
            if body.first == " " { body = body.dropFirst() }
            collected.append(String(body))
            index -= 1
        }
        return clean(collected.reversed().filter { line in
            !["MARK:", "swiftlint:", "eslint-", "@ts-", "noqa", "pragma", "region", "endregion", "nolint"].contains { line.hasPrefix($0) }
        })
    }

    private static func block(_ line: String, open: String, close: String) -> String {
        var text = Substring(line)
        if text.hasPrefix(open) {
            text = text.dropFirst(open.count)
            while text.first == "*" || text.first == "!" { text = text.dropFirst() }
        }
        if text.hasSuffix(close) {
            text = text.dropLast(close.count)
            while text.last == "*" { text = text.dropLast() }
        }
        if open == "/*", text.hasPrefix("*") { text = text.dropFirst() }
        if text.first == " " { text = text.dropFirst() }
        return String(text)
    }

    private static func docstring(after line: Int, in lines: [String]) -> String? {
        let declaration = lines[line].trimmingCharacters(in: .whitespaces)
        guard ["def ", "class ", "async "].contains(where: declaration.hasPrefix) else { return nil }
        var index = line, depth = 0
        while index < min(lines.count, line + 40) {
            for character in lines[index] {
                if "([{".contains(character) { depth += 1 } else if ")]}".contains(character) { depth -= 1 }
            }
            let code = lines[index].components(separatedBy: " #")[0].trimmingCharacters(in: .whitespaces)
            index += 1
            if depth <= 0, code.hasSuffix(":") { break }
        }
        while index < lines.count, lines[index].allSatisfy(\.isWhitespace) { index += 1 }
        guard index < lines.count else { return nil }
        var first = Substring(lines[index].trimmingCharacters(in: .whitespaces))
        while let prefix = first.first, "rRuU".contains(prefix) { first = first.dropFirst() }
        guard let quote = ["\"\"\"", "'''"].first(where: first.hasPrefix) else { return nil }
        first = first.dropFirst(3)
        if let end = first.range(of: quote) { return clean([String(first[..<end.lowerBound])]) }
        var body: [String] = []
        index += 1
        while index < lines.count {
            if let end = lines[index].range(of: quote) { body.append(String(lines[index][..<end.lowerBound])); break }
            body.append(lines[index])
            index += 1
        }
        let indent = body.filter { !$0.allSatisfy(\.isWhitespace) }.map { $0.prefix(while: \.isWhitespace).count }.min() ?? 0
        return clean([String(first)] + body.map { String($0.dropFirst(indent)) })
    }

    // MARK: - Tags

    /// Javadoc, JSDoc, KDoc, Doxygen and C# XML tags as plain text.
    static func clean(_ lines: [String]) -> String {
        var text = lines.map { String($0.reversed().drop(while: \.isWhitespace).reversed()) }.joined(separator: "\n")
        func replace(_ pattern: String, _ template: String) {
            text = text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        replace("\\{@(?:code|literal|link|linkplain)\\s+([^}]*)\\}", "`$1`")
        replace("<param(?:ref)? name=\"([^\"]*)\"\\s*/>", "`$1`")
        replace("<(?:see|seealso|paramref|typeparamref) (?:cref|langword|name|href)=\"(?:[A-Z]:)?([^\"]*)\"\\s*/>", "`$1`")
        replace("\\s*</summary>", "")
        replace("\\s*<(?:type)?param name=\"([^\"]*)\">\\s*", "\n- `$1` — ")
        replace("\\s*<returns>\\s*", "\n\n" + L("Returns:") + " ")
        replace("\\s*<exception cref=\"(?:[A-Z]:)?([^\"]*)\">\\s*", "\n\n" + L("Throws:") + " `$1` — ")
        replace("\\s*<remarks>\\s*", "\n\n")
        replace("</?(?:c|code|tt)>", "`")
        replace("</?(?:p|para|br)\\s*/?>", "\n")
        replace("<li>\\s*", "\n- ")
        replace("</?(?:summary|remarks|returns|param|typeparam|exception|value|example|inheritdoc|b|i|em|strong|ul|ol|li|pre)\\b[^>]*>", "")
        replace("(?m)^[ \\t]*[@\\\\](?:t?param)(?:\\[[^\\]]*\\])?\\s+(?:\\{([^}]*)\\}\\s*)?\\[?([\\w.$]+)[^\\s\\]]*\\]?[ \\t]*[-–—:]?[ \\t]*", "- `$2` — ")
        replace("(?m)^[ \\t]*[@\\\\]returns?\\b[ \\t]*(?:\\{[^}]*\\}[ \\t]*)?", "\n" + L("Returns:") + " ")
        replace("(?m)^[ \\t]*[@\\\\](?:throws|exception)\\b[ \\t]*", "\n" + L("Throws:") + " ")
        replace("(?m)^[ \\t]*[@\\\\]deprecated\\b[ \\t]*", "\n" + L("Deprecated:") + " ")
        replace("(?m)^[ \\t]*[@\\\\]see\\b[ \\t]*", "\n" + L("See also:") + " ")
        replace("(?m)^[ \\t]*[@\\\\](?:brief|description|desc|summary)\\b[ \\t]*", "")
        for (entity, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&nbsp;", " "), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        replace("(?m) — [ \\t]*$", "")
        replace("\\n{3,}", "\n\n")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A documentation answer split for display: code keeps its line breaks, prose flows.
public struct DocumentationSections: Sendable, Equatable {
    public enum Section: Sendable, Equatable { case code(String, language: String), text(String) }
    public private(set) var sections: [Section] = []

    public var hasProse: Bool { sections.contains { if case .text = $0 { true } else { false } } }

    public init(_ markdown: String) {
        var prose: [String] = [], code: [String]?, tag = ""
        func flush() {
            let text = Self.flow(prose)
            if !text.isEmpty { sections.append(.text(text)) }
            prose = []
        }
        for line in markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                if let lines = code {
                    let text = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
                    if !text.isEmpty { sections.append(.code(text, language: tag)) }
                    code = nil
                } else {
                    flush()
                    tag = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased()
                    code = []
                }
            } else if code != nil { code!.append(line) }
            else if ["---", "***", "___"].contains(trimmed) { flush() }
            else { prose.append(line) }
        }
        if let code, !code.isEmpty { sections.append(.code(code.joined(separator: "\n"), language: tag)) }
        flush()
    }

    /// Joins lines wrapped in the source; blank lines, lists and indented blocks keep their breaks.
    static func flow(_ lines: [String]) -> String {
        var result: [String] = []
        var joins = false
        for line in lines {
            var text = line.trimmingCharacters(in: .whitespaces)
            if text.isEmpty {
                if result.last?.isEmpty == false { result.append("") }
                joins = false
                continue
            }
            let isList = text.range(of: "^(?:[-*+•]|\\d+[.)])\\s", options: .regularExpression) != nil
            let isHeading = text.hasPrefix("#")
            if isList, let first = text.first, "-*+".contains(first) { text = "• " + text.dropFirst(2) }
            if isHeading { text = text.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces) }
            text = text.replacingOccurrences(of: "!?\\[([^\\]]+)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
                .replacingOccurrences(of: "\\*\\*([^*]+)\\*\\*", with: "$1", options: .regularExpression)
                .replacingOccurrences(of: "\\\\([\\\\`*_{}\\[\\]()#+.!<>|~-])", with: "$1", options: .regularExpression)
                .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
            if joins, !isList, !isHeading { result[result.count - 1] += " " + text } else { result.append(text) }
            joins = !isHeading && !line.hasSuffix("  ")
        }
        while result.last?.isEmpty == true { result.removeLast() }
        return result.joined(separator: "\n")
    }
}
