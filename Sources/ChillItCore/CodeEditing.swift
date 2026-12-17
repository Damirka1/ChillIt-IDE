import Foundation

/// Editing commands that look at the code's structure: Move Statement, Join Lines, matching brackets,
/// the enclosing block, case toggling and block comments. Pure functions over the document's lines.
public enum CodeEditing {
    /// Positions are 0-based (line, column in Characters).
    public typealias Position = (line: Int, column: Int)

    // MARK: - Brackets

    private static let openers: [Character: Character] = ["(": ")", "[": "]", "{": "}"]
    private static let closers: [Character: Character] = [")": "(", "]": "[", "}": "{"]

    /// The characters of a line that count as code: string and character literals and a trailing
    /// `//` or `#` comment are blanked, so brackets inside them are ignored.
    static func codeCharacters(_ line: String) -> [Character] {
        var result = Array(line)
        var quote: Character?
        var i = 0
        while i < result.count {
            let c = result[i]
            if let open = quote {
                if c == "\\" { result[i] = " "; if i + 1 < result.count { result[i + 1] = " " }; i += 2; continue }
                if c == open { quote = nil }
                result[i] = " "
            } else if c == "\"" || c == "'" || c == "`" {
                quote = c
                result[i] = " "
            } else if c == "/", i + 1 < result.count, result[i + 1] == "/" {
                for j in i..<result.count { result[j] = " " }
                break
            }
            i += 1
        }
        return result
    }

    /// Opened minus closed curly braces on a line.
    static func braceBalance(_ line: String) -> Int {
        codeCharacters(line).reduce(0) { $0 + ($1 == "{" ? 1 : $1 == "}" ? -1 : 0) }
    }

    /// The bracket matching the one at `column`, or just before it (where the caret often is).
    public static func matchingBracket(_ lines: [String], at position: Position) -> Position? {
        guard lines.indices.contains(position.line) else { return nil }
        let code = codeCharacters(lines[position.line])
        var column = position.column
        if !(code.indices.contains(column) && (openers[code[column]] != nil || closers[code[column]] != nil)) {
            column -= 1
        }
        guard code.indices.contains(column) else { return nil }
        let bracket = code[column]
        if let close = openers[bracket] {
            return scan(lines, from: (position.line, column + 1), forward: true, open: bracket, close: close)
        }
        if let open = closers[bracket] {
            return scan(lines, from: (position.line, column - 1), forward: false, open: open, close: bracket)
        }
        return nil
    }

    /// The `{` that opens the block around a position (`end` false) or the `}` that closes it.
    public static func enclosingBrace(_ lines: [String], at position: Position, end: Bool) -> Position? {
        guard lines.indices.contains(position.line) else { return nil }
        return end
            ? scan(lines, from: (position.line, position.column), forward: true, open: "{", close: "}")
            : scan(lines, from: (position.line, position.column - 1), forward: false, open: "{", close: "}")
    }

    /// Walks from `start` (inclusive) until a bracket closes the depth it started at.
    private static func scan(_ lines: [String], from start: Position, forward: Bool,
                             open: Character, close: Character) -> Position? {
        var depth = 0
        var line = start.line
        var column = start.column
        while lines.indices.contains(line) {
            let code = codeCharacters(lines[line])
            if !forward && column >= code.count { column = code.count - 1 }
            while forward ? column < code.count : column >= 0 {
                let c = code[column]
                if c == (forward ? open : close) {
                    depth += 1
                } else if c == (forward ? close : open) {
                    if depth == 0 { return (line, column) }
                    depth -= 1
                }
                column += forward ? 1 : -1
            }
            line += forward ? 1 : -1
            column = forward ? 0 : Int.max
        }
        return nil
    }

    // MARK: - Move Statement

    /// The lines of the statement starting at `line`: through the matching close when it opens a
    /// `{` block, through the more indented lines when it ends with `:` (Python), else the line.
    public static func statementRange(_ lines: [String], at line: Int) -> ClosedRange<Int> {
        guard lines.indices.contains(line) else { return line...line }
        var balance = braceBalance(lines[line])
        if balance > 0 {
            var end = line
            while balance > 0, end + 1 < lines.count {
                end += 1
                balance += braceBalance(lines[end])
            }
            return line...end
        }
        let trimmed = lines[line].trimmingCharacters(in: .whitespaces)
        if trimmed.hasSuffix(":") {
            let indent = indentation(lines[line])
            var end = line
            while end + 1 < lines.count {
                let next = lines[end + 1]
                if next.trimmingCharacters(in: .whitespaces).isEmpty || indentation(next) > indent { end += 1 } else { break }
            }
            while end > line, lines[end].trimmingCharacters(in: .whitespaces).isEmpty { end -= 1 }
            return line...end
        }
        return line...line
    }

    /// The statement that ends on `line` (a `}` line belongs to the block it closes).
    static func statementEnding(_ lines: [String], at line: Int) -> ClosedRange<Int> {
        var balance = 0
        var start = line
        while start >= 0 {
            balance += braceBalance(lines[start])
            if balance >= 0 { break }
            start -= 1
        }
        return max(0, start)...line
    }

    private static func indentation(_ line: String) -> Int {
        line.prefix { $0 == " " || $0 == "\t" }.count
    }

    /// Moves the statements in `range` (widened to whole blocks) past the neighbouring statement,
    /// keeping them inside their block: nil at the document's edge or the block's braces.
    public static func moveStatement(_ lines: [String], range: ClosedRange<Int>, up: Bool) -> LineEditing.Edit? {
        guard !lines.isEmpty else { return nil }
        let first = max(0, min(range.lowerBound, lines.count - 1))
        var last = max(first, min(range.upperBound, lines.count - 1))
        var line = first
        while line <= last {
            last = max(last, statementRange(lines, at: line).upperBound)
            line += 1
        }
        let block = Array(lines[first...last])
        if up {
            guard first > 0 else { return nil }
            let above = first - 1
            // Not out of the enclosing block.
            guard braceBalance(lines[above]) <= 0 || statementRange(lines, at: above).upperBound < first else { return nil }
            let neighbour = statementEnding(lines, at: above)
            let moved = Array(lines[neighbour])
            return LineEditing.Edit(range: neighbour.lowerBound...last, replacement: block + moved,
                                    selection: neighbour.lowerBound...(neighbour.lowerBound + block.count - 1), caretShift: 0)
        }
        guard last + 1 < lines.count else { return nil }
        let below = last + 1
        guard braceBalance(lines[below]) >= 0 else { return nil }
        let neighbour = statementRange(lines, at: below)
        let moved = Array(lines[neighbour])
        return LineEditing.Edit(range: first...neighbour.upperBound, replacement: moved + block,
                                selection: (first + moved.count)...(neighbour.upperBound), caretShift: 0)
    }

    // MARK: - Folding

    /// Files whose blocks are shown by indentation rather than brackets.
    public static func foldsByIndentation(fileName: String) -> Bool {
        ["py", "pyw", "pyi", "yaml", "yml", "coffee", "nim"].contains((fileName as NSString).pathExtension.lowercased())
    }

    /// The blocks that can fold, each from its first line to its closing line. With brackets, a
    /// `{`, `[` or `(` that closes on a later line makes a block. By indentation, a line followed by
    /// more indented lines does; its range ends on the line after them (possibly `lines.count`).
    public static func foldRanges(_ lines: [String], byIndentation: Bool) -> [ClosedRange<Int>] {
        byIndentation ? indentationFolds(lines) : bracketFolds(lines)
    }

    private static func bracketFolds(_ lines: [String]) -> [ClosedRange<Int>] {
        var result: [ClosedRange<Int>] = []
        var stack: [(bracket: Character, line: Int)] = []
        for (index, line) in lines.enumerated() {
            for c in codeCharacters(line) {
                if openers[c] != nil {
                    stack.append((c, index))
                } else if let open = closers[c] {
                    guard let match = stack.lastIndex(where: { $0.bracket == open }) else { continue }
                    let start = stack[match].line
                    stack.removeSubrange(match...)
                    if index - start >= 2 { result.append(start...index) }
                }
            }
        }
        return result
    }

    private static func indentationFolds(_ lines: [String]) -> [ClosedRange<Int>] {
        let blank = lines.map { $0.trimmingCharacters(in: .whitespaces).isEmpty }
        var result: [ClosedRange<Int>] = []
        for start in lines.indices where !blank[start] {
            let base = indentation(lines[start])
            var last = start
            var next = start + 1
            while next < lines.count {
                if blank[next] { next += 1; continue }
                guard indentation(lines[next]) > base else { break }
                last = next
                next += 1
            }
            if last > start { result.append(start...(last + 1)) }
        }
        return result
    }

    /// Lines that declare a type or a function: blocks that open with something other than a
    /// statement (if, for, a variable's value…). For moving between methods with Alt+Up/Down.
    public static func declarationLines(_ lines: [String], byIndentation: Bool) -> [Int] {
        let statements: Set<String> = ["if", "else", "for", "foreach", "while", "do", "switch", "case", "default", "try",
                                       "catch", "finally", "return", "using", "lock", "guard", "defer", "repeat", "with",
                                       "elif", "except", "match", "when", "let", "var", "val", "const", "await", "yield",
                                       "throw", "unsafe", "checked", "fixed"]
        let starts = Set(foldRanges(lines, byIndentation: byIndentation).map(\.lowerBound))
        return starts.sorted().filter { index in
            let text = lines[index].trimmingCharacters(in: .whitespaces)
            guard let first = text.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "_") }).first,
                  text.first?.isLetter == true || text.first == "@" || text.first == "_" else { return false }
            if statements.contains(first.lowercased()) { return false }
            // `x = [` and `call(` continuation lines are values, not declarations.
            if text.hasSuffix("[") || text.hasSuffix("(") || text.hasSuffix(",") { return false }
            if let equals = text.firstIndex(of: "="), !text[..<equals].contains("("), !text.contains("=>") { return false }
            return true
        }
    }

    // MARK: - Join Lines

    /// Joins the lines of `range` (or the line with the next one) with single spaces, dropping the
    /// joined lines' indentation. Returns the edit and the caret's column on the joined line.
    public static func joinLines(_ lines: [String], range: ClosedRange<Int>) -> (edit: LineEditing.Edit, caretColumn: Int)? {
        let first = max(0, range.lowerBound)
        let last = range.count > 1 ? min(range.upperBound, lines.count - 1) : first + 1
        guard first < last, last < lines.count else { return nil }
        var joined = lines[first]
        var caret = joined.count
        for index in (first + 1)...last {
            let next = String(lines[index].drop { $0 == " " || $0 == "\t" })
            while joined.last == " " || joined.last == "\t" { joined.removeLast() }
            caret = joined.count
            if next.isEmpty { continue }
            let glue = joined.isEmpty || joined.hasSuffix("(") || joined.hasSuffix("[") || next.hasPrefix(")") || next.hasPrefix("]")
                || next.hasPrefix(",") || next.hasPrefix(".") ? "" : " "
            joined += glue + next
        }
        return (LineEditing.Edit(range: first...last, replacement: [joined], selection: first...first, caretShift: 0), caret)
    }

    // MARK: - Case and comments

    /// Upper case unless the text has no lower-case letters, then lower case.
    public static func toggledCase(_ text: String) -> String {
        text.contains { $0.isLowercase } ? text.uppercased() : text.lowercased()
    }

    /// The block comment of a file's language, if it has one.
    public static func blockComment(fileName: String) -> (open: String, close: String)? {
        let ext = (fileName as NSString).pathExtension.lowercased()
        let cStyle: Set<String> = ["swift", "c", "h", "cc", "cpp", "hpp", "m", "mm", "cs", "java", "kt", "kts", "scala", "groovy",
                                   "gradle", "js", "jsx", "mjs", "cjs", "ts", "tsx", "go", "rs", "dart", "php", "css", "scss",
                                   "less", "sql", "json5", "proto", "glsl", "hlsl", "metal", "vert", "frag"]
        let markup: Set<String> = ["html", "htm", "xml", "xaml", "axaml", "svg", "csproj", "fsproj", "vbproj", "props",
                                   "targets", "plist", "md", "markdown", "vue", "razor", "cshtml"]
        if cStyle.contains(ext) { return ("/*", "*/") }
        if markup.contains(ext) { return ("<!--", "-->") }
        return nil
    }

    /// Wraps `text` in the comment, or unwraps it when it already is one (spaces around kept).
    public static func toggleBlockComment(_ text: String, open: String, close: String) -> String {
        let leading = text.prefix { $0.isWhitespace }
        let trailing = String(text.reversed().prefix { $0.isWhitespace }.reversed())
        let core = text.dropFirst(leading.count).dropLast(trailing.count)
        if core.hasPrefix(open), core.hasSuffix(close), core.count >= open.count + close.count {
            var inner = String(core.dropFirst(open.count).dropLast(close.count))
            if inner.hasPrefix(" ") && inner.hasSuffix(" ") && inner.count >= 2 { inner = String(inner.dropFirst().dropLast()) }
            return leading + inner + trailing
        }
        return leading + open + " " + core + " " + close + trailing
    }
}
