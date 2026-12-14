import Foundation

/// An enclosing code block or symbol header eligible for sticky scroll.
public struct StickyScope: Sendable, Equatable {
    public let startLine: Int
    public let endLine: Int
    public let depth: Int

    public init(startLine: Int, endLine: Int, depth: Int) {
        self.startLine = startLine
        self.endLine = endLine
        self.depth = depth
    }
}

/// Computes enclosing scopes from LSP `documentSymbol` or syntax (braces / indentation)
/// and resolves which header lines should be pinned for a given top visible line.
public enum StickyScopes {
    public static let defaultMaxLines = 5

    /// Converts hierarchical LSP symbols that span multiple lines into sticky scopes.
    public static func fromSymbols(_ symbols: [LSPSymbol]) -> [StickyScope] {
        // Container/function/type kinds: module, namespace, package, class, method,
        // constructor, enum, interface, function, struct, object.
        let containerKinds: Set<Int> = [2, 3, 4, 5, 6, 9, 10, 11, 12, 19, 23]
        return symbols.compactMap { sym in
            guard sym.endLine > sym.line, containerKinds.contains(sym.kind) else { return nil }
            return StickyScope(startLine: sym.line, endLine: sym.endLine, depth: sym.depth)
        }
    }

    /// Syntax-based fallback: tracks `{ ... }` blocks for brace languages and indented `:` blocks for Python.
    public static func fromSyntax(
        lines: [String],
        language: SourceLanguage,
        cancelled: () -> Bool = { false }
    ) -> [StickyScope] {
        guard !lines.isEmpty else { return [] }
        switch language {
        case .plainText, .markdown, .html:
            return []
        case .python:
            return pythonScopes(lines: lines, cancelled: cancelled)
        default:
            return braceScopes(lines: lines, language: language, cancelled: cancelled)
        }
    }

    /// Merges LSP symbol scopes with syntax block scopes (e.g. `if`/`for` inside a method),
    /// preferring unique `startLine` entries.
    public static func merge(symbols: [StickyScope], syntax: [StickyScope]) -> [StickyScope] {
        if symbols.isEmpty { return syntax }
        if syntax.isEmpty { return symbols }
        var byStart: [Int: StickyScope] = [:]
        for s in syntax {
            byStart[s.startLine] = s
        }
        for s in symbols {
            byStart[s.startLine] = s
        }
        return byStart.values.sorted {
            if $0.startLine != $1.startLine { return $0.startLine < $1.startLine }
            return $0.endLine > $1.endLine
        }
    }

    /// Resolves up to `maxLines` pinned header lines enclosing `topLine`.
    public static func activeLines(
        forTopLine topLine: Int,
        scopes: [StickyScope],
        maxLines: Int = defaultMaxLines
    ) -> [Int] {
        guard topLine > 0, maxLines > 0, !scopes.isEmpty else { return [] }
        let candidates = scopes
            .filter { $0.startLine < topLine && $0.endLine >= topLine }
            .sorted {
                if $0.startLine != $1.startLine { return $0.startLine < $1.startLine }
                return $0.endLine > $1.endLine
            }
        var pinned: [Int] = []
        pinned.reserveCapacity(min(maxLines, candidates.count))
        for scope in candidates {
            if pinned.last != scope.startLine {
                pinned.append(scope.startLine)
            }
            if pinned.count >= maxLines { break }
        }
        return pinned
    }

    // MARK: - Syntax scanners

    private static func braceScopes(
        lines: [String],
        language: SourceLanguage,
        cancelled: () -> Bool
    ) -> [StickyScope] {
        let blockComments = language != .json
        let nestedComments = language == .swift || language == .kotlin
        let lineComment = language.lineComment.map(Array.init)
        let backticks = language == .javascript || language == .typescript
        let singleQuotes = language != .swift && language != .json

        var scopes: [StickyScope] = []
        var stack: [(headerLine: Int, depth: Int)] = []
        var blockCommentDepth = 0
        var lastNonBlankLine: Int?

        for (row, line) in lines.enumerated() {
            if cancelled() { return [] }
            let chars = Array(line)
            var i = 0
            var hasCodeOnLine = false

            func starts(_ token: [Character]) -> Bool {
                i + token.count <= chars.count && Array(chars[i..<(i + token.count)]) == token
            }

            while i < chars.count {
                let c = chars[i]
                if blockCommentDepth > 0 {
                    if starts(["*", "/"]) {
                        blockCommentDepth -= 1
                        i += 2
                    } else if nestedComments && starts(["/", "*"]) {
                        blockCommentDepth += 1
                        i += 2
                    } else {
                        i += 1
                    }
                    continue
                }
                if let lineComment, starts(lineComment) { break }
                if blockComments && starts(["/", "*"]) {
                    blockCommentDepth = 1
                    i += 2
                    continue
                }
                if c == "\"" || (singleQuotes && c == "'") || (backticks && c == "`") {
                    hasCodeOnLine = true
                    let quote = c
                    i += 1
                    while i < chars.count {
                        if chars[i] == "\\" { i += 2 }
                        else if chars[i] == quote { i += 1; break }
                        else { i += 1 }
                    }
                    continue
                }
                if c == "{" {
                    // If `{` is the first code token on the line (Allman style), pin the preceding header line.
                    let header = hasCodeOnLine ? row : (lastNonBlankLine ?? row)
                    stack.append((headerLine: header, depth: stack.count))
                    hasCodeOnLine = true
                    i += 1
                    continue
                }
                if c == "}" {
                    if let open = stack.popLast(), row > open.headerLine {
                        scopes.append(StickyScope(startLine: open.headerLine, endLine: row, depth: open.depth))
                    }
                    hasCodeOnLine = true
                    i += 1
                    continue
                }
                if !c.isWhitespace { hasCodeOnLine = true }
                i += 1
            }
            if hasCodeOnLine { lastNonBlankLine = row }
        }
        return scopes.sorted {
            if $0.startLine != $1.startLine { return $0.startLine < $1.startLine }
            return $0.endLine > $1.endLine
        }
    }

    private static func pythonScopes(lines: [String], cancelled: () -> Bool) -> [StickyScope] {
        var scopes: [StickyScope] = []
        var stack: [(startLine: Int, indent: Int)] = []

        func indentWidth(_ line: String) -> Int {
            var w = 0
            for c in line {
                if c == " " { w += 1 }
                else if c == "\t" { w += 4 }
                else { break }
            }
            return w
        }

        func codeWithoutComment(_ line: String) -> String {
            var inSingle = false
            var inDouble = false
            var escaped = false
            var out = ""
            for c in line {
                if escaped {
                    out.append(c)
                    escaped = false
                    continue
                }
                if c == "\\" && (inSingle || inDouble) {
                    out.append(c)
                    escaped = true
                    continue
                }
                if c == "'" && !inDouble { inSingle.toggle() }
                else if c == "\"" && !inSingle { inDouble.toggle() }
                else if c == "#" && !inSingle && !inDouble { break }
                out.append(c)
            }
            return out.trimmingCharacters(in: .whitespaces)
        }

        var lastNonBlank = 0
        for (row, line) in lines.enumerated() {
            if cancelled() { return [] }
            let code = codeWithoutComment(line)
            if code.isEmpty { continue }
            let indent = indentWidth(line)
            while let top = stack.last, indent <= top.indent {
                stack.removeLast()
                if lastNonBlank > top.startLine {
                    scopes.append(StickyScope(startLine: top.startLine, endLine: lastNonBlank, depth: stack.count))
                }
            }
            if code.hasSuffix(":") {
                stack.append((startLine: row, indent: indent))
            }
            lastNonBlank = row
        }
        while let top = stack.popLast() {
            if lastNonBlank > top.startLine {
                scopes.append(StickyScope(startLine: top.startLine, endLine: lastNonBlank, depth: stack.count))
            }
        }
        return scopes.sorted {
            if $0.startLine != $1.startLine { return $0.startLine < $1.startLine }
            return $0.endLine > $1.endLine
        }
    }
}
