import Foundation

/// Source coordinates use Swift Character columns, the same as CodeEditorWidget.
public struct SourceHighlights: Sendable {
    public struct Point: Hashable, Sendable {
        public let line: Int
        public let column: Int
        public init(_ line: Int, _ column: Int) { self.line = line; self.column = column }
    }

    public struct Mark: Sendable, Equatable {
        public let range: Range<Int>
        public let role: SyntaxRole
        public var isTask: Bool { role == .todo || role == .fixme || role == .hack }
    }

    public private(set) var marks: [Int: [Mark]] = [:]
    private var pairs: [Point: Point] = [:]
    private var excluded: [Int: [Range<Int>]] = [:]
    private let language: SourceLanguage

    public init(lines: [String], language: SourceLanguage, cancelled: () -> Bool = { false }) {
        self.language = language
        let prose = language == .plainText || language == .markdown
        let markup = language == .html || language == .markdown
        let block = !prose && !markup && language != .python && language != .json
        let nested = language == .swift || language == .kotlin
        let triples = [.python, .swift, .java, .kotlin, .csharp].contains(language)
        let backticks = [.javascript, .typescript, .markdown].contains(language)
        let comment = language.lineComment.map(Array.init)
        let colors: [SyntaxRole] = [.bracketOne, .bracketTwo, .bracketThree]
        var stack: [(end: Character, point: Point)] = []
        var blockDepth = 0
        var literal: [Character] = []
        var verbatim = false
        var inTag = false
        for (row, line) in lines.enumerated() {
            if cancelled() { return }
            let chars = Array(line)
            var i = 0
            func starts(_ token: [Character]) -> Bool { chars[i...].starts(with: token) }
            while i < chars.count {
                let start = i
                let c = chars[i]
                if blockDepth == 0 && literal.isEmpty {
                    if let comment, c == comment.first, starts(comment) {
                        recordComment(chars, row, i..<chars.count)
                        break
                    }
                    if block && c == "/" && starts(["/", "*"]) {
                        blockDepth = 1
                        i += 2
                    } else if markup && c == "<" && starts(["<", "!", "-", "-"]) {
                        blockDepth = 1
                        i += 4
                    } else if language == .html && (c == "<" || c == ">") {
                        inTag = c == "<"
                    } else if (backticks && c == "`") ||
                                (!prose && (language != .html || inTag) &&
                                 (c == "\"" || (c == "'" && language != .json && language != .swift))) {
                        verbatim = language == .csharp && i > 0 && chars[i - 1] == "@"
                        literal = triples && starts([c, c, c]) ? [c, c, c] : [c]
                        i += literal.count
                    }
                }
                if blockDepth > 0 {
                    while i < chars.count {
                        if markup && starts(["-", "-", ">"]) {
                            i += 3; blockDepth = 0; break
                        } else if !markup && starts(["*", "/"]) {
                            i += 2; blockDepth -= 1
                            if blockDepth == 0 { break }
                        } else if nested && starts(["/", "*"]) {
                            i += 2; blockDepth += 1
                        } else { i += 1 }
                    }
                    recordComment(chars, row, start..<i)
                    continue
                }
                if !literal.isEmpty {
                    while i < chars.count {
                        if verbatim && starts(["\"", "\""]) { i += 2 }
                        else if !verbatim && chars[i] == "\\" { i = min(chars.count, i + 2) }
                        else if starts(literal) {
                            i += literal.count
                            literal = []
                            break
                        } else { i += 1 }
                    }
                    if literal.count == 1 && literal[0] != "`" && !verbatim { literal = [] }
                    // JSON names are quoted. Keep property names searchable
                    // but ignore bracket characters and task tags inside them.
                    let key = language == .json && chars[i...].first(where: { !$0.isWhitespace }) == ":"
                    if !key { excluded[row, default: []].append(start..<i) }
                    continue
                }
                if prose && c.isUppercase {
                    if let tag = task(chars, at: i) {
                        marks[row, default: []].append(tag)
                        i = tag.range.upperBound
                        continue
                    }
                }
                let point = Point(row, i)
                if let end = Self.closers[c] {
                    marks[row, default: []].append(Mark(range: i..<(i+1), role: colors[stack.count % colors.count]))
                    stack.append((end, point))
                } else if stack.last?.end == c, let open = stack.popLast() {
                    pairs[point] = open.point
                    pairs[open.point] = point
                    marks[row, default: []].append(Mark(range: i..<(i+1), role: colors[stack.count % colors.count]))
                }
                i += 1
            }
        }
    }

    private static let closers: [Character: Character] = ["(": ")", "[": "]", "{": "}"]

    private func wordPart(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "_" ||
            (c == "$" && [.javascript, .typescript, .java, .scss].contains(language))
    }

    private func task(_ chars: [Character], at i: Int) -> Mark? {
        guard i == 0 || !wordPart(chars[i-1]) else { return nil }
        let role: SyntaxRole
        switch chars[i] {
        case "T": role = .todo
        case "F": role = .fixme
        case "H": role = .hack
        default: return nil
        }
        let tag = role.rawValue.uppercased()
        let end = i + tag.count
        guard chars[i...].starts(with: tag), end == chars.count || !wordPart(chars[end]) else { return nil }
        return Mark(range: i..<end, role: role)
    }

    private mutating func recordComment(_ chars: [Character], _ row: Int, _ range: Range<Int>) {
        excluded[row, default: []].append(range)
        for i in range where chars[i].isUppercase {
            if let tag = task(chars, at: i), tag.range.upperBound <= range.upperBound {
                marks[row, default: []].append(tag)
            }
        }
    }

    public func pair(at caret: Point) -> [Point] {
        if let mate = pairs[caret] { return [caret, mate] }
        let previous = Point(caret.line, caret.column - 1)
        if let mate = pairs[previous] { return [previous, mate] }
        return []
    }

    public func word(in line: String, at caret: Point, selection: Range<Int>? = nil) -> String? {
        let chars = Array(line)
        var start = min(max(0, caret.column), chars.count)
        if start == chars.count || !wordPart(chars[start]) { start -= 1 }
        guard start >= 0, wordPart(chars[start]),
              excluded[caret.line]?.contains(where: { $0.contains(start) }) != true else { return nil }
        var end = start + 1
        while start > 0 && wordPart(chars[start - 1]) { start -= 1 }
        while end < chars.count && wordPart(chars[end]) { end += 1 }
        guard selection == nil || selection == start..<end, !chars[start].isNumber else { return nil }
        return String(chars[start..<end])
    }

    public func occurrences(of word: String, in line: String, row: Int) -> [Range<Int>] {
        guard !word.isEmpty, line.contains(word) else { return [] }
        let chars = Array(line)
        let skip = excluded[row] ?? []
        var ranges: [Range<Int>] = []
        var i = 0, region = 0
        while i < chars.count {
            if region < skip.count && i >= skip[region].lowerBound {
                i = max(i, skip[region].upperBound)
                region += 1
            } else if wordPart(chars[i]) {
                let start = i
                repeat { i += 1 } while i < chars.count && wordPart(chars[i])
                if chars[start..<i].elementsEqual(word) { ranges.append(start..<i) }
            } else { i += 1 }
        }
        return ranges
    }
}
