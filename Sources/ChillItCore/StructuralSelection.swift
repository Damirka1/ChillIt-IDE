import Foundation

/// A `(line, column)` position in Swift `Character` columns.
public struct TextPos: Comparable, Hashable, Sendable {
    public var line: Int
    public var column: Int

    public init(line: Int, column: Int) {
        self.line = line
        self.column = column
    }

    public static func < (lhs: TextPos, rhs: TextPos) -> Bool {
        if lhs.line != rhs.line { return lhs.line < rhs.line }
        return lhs.column < rhs.column
    }
}

/// A normalized half-open range `[start, end)` in document coordinates.
public struct TextSpanRange: Equatable, Hashable, Sendable {
    public var start: TextPos
    public var end: TextPos

    public init(start: TextPos, end: TextPos) {
        if start <= end {
            self.start = start
            self.end = end
        } else {
            self.start = end
            self.end = start
        }
    }

    public func strictlyContains(_ other: TextSpanRange) -> Bool {
        start <= other.start && end >= other.end && self != other
    }
}

/// Syntax-aware fallback for structural selection expansion (word -> chain -> quotes ->
/// argument -> bracket contents -> brackets -> line -> indent/brace block -> document).
public enum StructuralSelection {
    /// Returns the smallest syntactic range strictly larger than `current`, or `nil` if already full document.
    public static func expand(
        lines: [String],
        current: TextSpanRange,
        language: SourceLanguage
    ) -> TextSpanRange? {
        guard !lines.isEmpty else { return nil }
        let candidates = candidateRanges(lines: lines, anchor: current, language: language)
            .filter { $0.strictlyContains(current) }
        return candidates.min { a, b in
            if a.strictlyContains(b) { return false }
            if b.strictlyContains(a) { return true }
            return spanSize(a, in: lines) < spanSize(b, in: lines)
        }
    }

    private static func spanSize(_ r: TextSpanRange, in lines: [String]) -> Int {
        if r.start.line == r.end.line { return max(0, r.end.column - r.start.column) }
        var total = max(0, lines[r.start.line].count - r.start.column) + 1
        if r.start.line + 1 < r.end.line {
            for l in (r.start.line + 1)..<r.end.line {
                total += lines[l].count + 1
            }
        }
        total += r.end.column
        return total
    }

    private static func candidateRanges(
        lines: [String],
        anchor: TextSpanRange,
        language: SourceLanguage
    ) -> [TextSpanRange] {
        var result: [TextSpanRange] = []
        let lineIdx = max(0, min(lines.count - 1, anchor.start.line))
        let chars = Array(lines[lineIdx])
        let col = max(0, min(chars.count, anchor.start.column))

        // 1. Word / identifier on the start line.
        if anchor.start.line == anchor.end.line {
            if let word = wordRange(in: chars, at: col) {
                result.append(TextSpanRange(
                    start: TextPos(line: lineIdx, column: word.lowerBound),
                    end: TextPos(line: lineIdx, column: word.upperBound)
                ))
            }
            // 2. Dotted member chain (e.g. `self.user.name`).
            if let chain = chainRange(in: chars, at: col) {
                result.append(TextSpanRange(
                    start: TextPos(line: lineIdx, column: chain.lowerBound),
                    end: TextPos(line: lineIdx, column: chain.upperBound)
                ))
            }
            // 3. Quoted string on the current line (inner, then including quotes).
            for q in quoteRanges(in: chars, containing: anchor.start.column..<anchor.end.column, language: language) {
                if q.inner.lowerBound < q.inner.upperBound {
                    result.append(TextSpanRange(
                        start: TextPos(line: lineIdx, column: q.inner.lowerBound),
                        end: TextPos(line: lineIdx, column: q.inner.upperBound)
                    ))
                }
                result.append(TextSpanRange(
                    start: TextPos(line: lineIdx, column: q.outer.lowerBound),
                    end: TextPos(line: lineIdx, column: q.outer.upperBound)
                ))
            }
            // 4. Trimmed line and full line.
            let leading = chars.prefix(while: { $0 == " " || $0 == "\t" }).count
            var trailing = chars.count
            while trailing > leading && (chars[trailing - 1] == " " || chars[trailing - 1] == "\t") {
                trailing -= 1
            }
            if leading < trailing {
                result.append(TextSpanRange(
                    start: TextPos(line: lineIdx, column: leading),
                    end: TextPos(line: lineIdx, column: trailing)
                ))
            }
            result.append(TextSpanRange(
                start: TextPos(line: lineIdx, column: 0),
                end: TextPos(line: lineIdx, column: chars.count)
            ))
        }

        // 5. Enclosing bracket pairs `()`, `[]`, `{}` across the document + comma-separated argument.
        let pairs = enclosingBracketPairs(lines: lines, containing: anchor, language: language)
        for pair in pairs {
            let innerStart = advanceOne(pair.open, in: lines)
            let innerEnd = pair.close
            let outerEnd = advanceOne(pair.close, in: lines)
            if innerStart <= innerEnd {
                result.append(TextSpanRange(start: innerStart, end: innerEnd))
            }
            result.append(TextSpanRange(start: pair.open, end: outerEnd))

            // Comma-separated argument inside `(...)` or `[...]` on the same line.
            if (pair.openChar == "(" || pair.openChar == "["),
               pair.open.line == pair.close.line,
               anchor.start.line == pair.open.line,
               anchor.end.line == pair.open.line {
                if let arg = argumentRange(in: chars, inside: innerStart.column..<innerEnd.column,
                                           selection: anchor.start.column..<anchor.end.column) {
                    result.append(TextSpanRange(
                        start: TextPos(line: pair.open.line, column: arg.lowerBound),
                        end: TextPos(line: pair.open.line, column: arg.upperBound)
                    ))
                }
            }
        }

        // 6. Enclosing syntax scopes (brace blocks with their header line, or Python indentation blocks).
        let scopes = StickyScopes.fromSyntax(lines: lines, language: language)
        for scope in scopes {
            guard scope.startLine <= anchor.start.line && scope.endLine >= anchor.end.line else { continue }
            let endCol = lines[scope.endLine].count
            result.append(TextSpanRange(
                start: TextPos(line: scope.startLine, column: 0),
                end: TextPos(line: scope.endLine, column: endCol)
            ))
            if scope.startLine + 1 <= scope.endLine {
                result.append(TextSpanRange(
                    start: TextPos(line: scope.startLine + 1, column: 0),
                    end: TextPos(line: scope.endLine, column: endCol)
                ))
            }
        }

        // 7. Full document.
        let lastLine = lines.count - 1
        result.append(TextSpanRange(
            start: TextPos(line: 0, column: 0),
            end: TextPos(line: lastLine, column: lines[lastLine].count)
        ))
        return result
    }

    private static func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }

    private static func wordRange(in chars: [Character], at col: Int) -> Range<Int>? {
        guard !chars.isEmpty else { return nil }
        var probe = col
        if probe == chars.count || !isWord(chars[probe]) {
            if probe > 0 && isWord(chars[probe - 1]) {
                probe -= 1
            } else {
                return nil
            }
        }
        var lo = probe
        var hi = probe + 1
        while lo > 0 && isWord(chars[lo - 1]) { lo -= 1 }
        while hi < chars.count && isWord(chars[hi]) { hi += 1 }
        return lo..<hi
    }

    private static func chainRange(in chars: [Character], at col: Int) -> Range<Int>? {
        guard let word = wordRange(in: chars, at: col) else { return nil }
        var lo = word.lowerBound
        var hi = word.upperBound
        while lo >= 2 && chars[lo - 1] == "." && isWord(chars[lo - 2]) {
            lo -= 2
            while lo > 0 && isWord(chars[lo - 1]) { lo -= 1 }
        }
        while hi + 1 < chars.count && chars[hi] == "." && isWord(chars[hi + 1]) {
            hi += 2
            while hi < chars.count && isWord(chars[hi]) { hi += 1 }
        }
        return (lo < word.lowerBound || hi > word.upperBound) ? lo..<hi : nil
    }

    private static func quoteRanges(
        in chars: [Character],
        containing sel: Range<Int>,
        language: SourceLanguage
    ) -> [(inner: Range<Int>, outer: Range<Int>)] {
        var quotes: [Character] = ["\""]
        if language != .swift && language != .json { quotes.append("'") }
        if language == .javascript || language == .typescript { quotes.append("`") }

        var result: [(Range<Int>, Range<Int>)] = []
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if quotes.contains(c) {
                let start = i
                i += 1
                var escaped = false
                while i < chars.count {
                    if escaped { escaped = false }
                    else if chars[i] == "\\" { escaped = true }
                    else if chars[i] == c {
                        let outer = start..<(i + 1)
                        let inner = (start + 1)..<i
                        if outer.lowerBound <= sel.lowerBound && outer.upperBound >= sel.upperBound {
                            result.append((inner, outer))
                        }
                        i += 1
                        break
                    }
                    i += 1
                }
            } else {
                i += 1
            }
        }
        return result
    }

    private static func argumentRange(
        in chars: [Character],
        inside bounds: Range<Int>,
        selection: Range<Int>
    ) -> Range<Int>? {
        var depth = 0
        var segStart = bounds.lowerBound
        var segments: [Range<Int>] = []
        for i in bounds {
            let c = chars[i]
            if c == "(" || c == "[" || c == "{" { depth += 1 }
            else if c == ")" || c == "]" || c == "}" { depth = max(0, depth - 1) }
            else if c == "," && depth == 0 {
                segments.append(segStart..<i)
                segStart = i + 1
            }
        }
        segments.append(segStart..<bounds.upperBound)
        guard segments.count > 1 else { return nil }
        for seg in segments {
            var lo = seg.lowerBound
            var hi = seg.upperBound
            while lo < hi && chars[lo].isWhitespace { lo += 1 }
            while hi > lo && chars[hi - 1].isWhitespace { hi -= 1 }
            let trimmed = lo..<hi
            if trimmed.lowerBound <= selection.lowerBound && trimmed.upperBound >= selection.upperBound {
                return trimmed
            }
        }
        return nil
    }

    private struct BracketPair {
        let open: TextPos
        let close: TextPos
        let openChar: Character
    }

    private static func enclosingBracketPairs(
        lines: [String],
        containing anchor: TextSpanRange,
        language: SourceLanguage
    ) -> [BracketPair] {
        let openers: [Character: Character] = ["(": ")", "[": "]", "{": "}"]
        let lineComment = language.lineComment.map(Array.init)
        let singleQuotes = language != .swift && language != .json
        var stack: [(char: Character, expected: Character, pos: TextPos)] = []
        var pairs: [BracketPair] = []

        for (row, line) in lines.enumerated() {
            let chars = Array(line)
            var i = 0
            while i < chars.count {
                let c = chars[i]
                if let lc = lineComment, i + lc.count <= chars.count, Array(chars[i..<(i + lc.count)]) == lc {
                    break
                }
                if c == "\"" || (singleQuotes && c == "'") {
                    let q = c
                    i += 1
                    while i < chars.count {
                        if chars[i] == "\\" { i += 2 }
                        else if chars[i] == q { i += 1; break }
                        else { i += 1 }
                    }
                    continue
                }
                if let expected = openers[c] {
                    stack.append((c, expected, TextPos(line: row, column: i)))
                } else if let top = stack.last, top.expected == c {
                    stack.removeLast()
                    let closePos = TextPos(line: row, column: i)
                    let outerEnd = advanceOne(closePos, in: lines)
                    if top.pos <= anchor.start && outerEnd >= anchor.end {
                        pairs.append(BracketPair(open: top.pos, close: closePos, openChar: top.char))
                    }
                }
                i += 1
            }
        }
        return pairs
    }

    private static func advanceOne(_ pos: TextPos, in lines: [String]) -> TextPos {
        if pos.column + 1 <= lines[pos.line].count {
            return TextPos(line: pos.line, column: pos.column + 1)
        }
        if pos.line + 1 < lines.count {
            return TextPos(line: pos.line + 1, column: 0)
        }
        return pos
    }
}
