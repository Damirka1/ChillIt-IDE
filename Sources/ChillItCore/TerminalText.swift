import Foundation

/// A place in a terminal's text: a line (scrollback first, then the screen) and a column.
public struct TerminalPosition: Comparable, Hashable, Sendable {
    public var line: Int
    public var column: Int

    public init(line: Int, column: Int) {
        self.line = line
        self.column = column
    }

    public static func < (a: Self, b: Self) -> Bool {
        (a.line, a.column) < (b.line, b.column)
    }
}

/// Something in the output that can be opened.
public enum TerminalLinkTarget: Equatable, Sendable {
    case url(String)
    /// A file path as printed (maybe relative) with a 0-based line and column when one follows it.
    case file(path: String, line: Int?, column: Int?)
}

/// A link in the terminal and the cells it covers: `start` up to, not including, `end`.
public struct TerminalLink: Equatable, Sendable {
    public var target: TerminalLinkTarget
    public var start: TerminalPosition
    public var end: TerminalPosition
}

extension TerminalScreen {
    /// Scrollback lines followed by the screen lines.
    public var lineCount: Int { scrollback.count + rows }

    public func line(at index: Int) -> [TerminalCell] {
        index < scrollback.count ? scrollback[index] : lines[index - scrollback.count]
    }

    /// The text from `start` up to `end` (exclusive). Lines end with a newline unless the text
    /// wrapped onto the next one; blanks at the end of a line are left out.
    public func text(from start: TerminalPosition, to end: TerminalPosition) -> String {
        let (start, end) = start <= end ? (start, end) : (end, start)
        let first = max(0, start.line), last = min(lineCount - 1, end.line)
        guard first <= last else { return "" }
        var result = ""
        for index in first...last {
            let cells = line(at: index)
            let from = index == start.line ? min(start.column, cells.count) : 0
            let to = index == end.line ? min(max(from, end.column), cells.count) : cells.count
            let wraps = index < last && cells.last?.wraps == true && to == cells.count
            var chars = cells[Self.wholeCharacters(from..<to, in: cells)].filter { $0.width != .filler }.map(\.character)
            if !wraps { while chars.last == " " { chars.removeLast() } }
            result.append(String(chars))
            if index < last, !wraps { result.append("\n") }
        }
        return result
    }

    /// All the text, as `text(from:to:)` gives it.
    public var allText: String {
        var text = text(from: TerminalPosition(line: 0, column: 0),
                        to: TerminalPosition(line: lineCount - 1, column: Int.max))
        while text.hasSuffix("\n") { text.removeLast() }
        return text
    }

    /// The columns of the word at a position: a run of characters that are not blanks or
    /// delimiters, so a path or URL is one word. On a blank it is the run of blanks.
    public func wordRange(at position: TerminalPosition) -> Range<Int> {
        guard position.line >= 0, position.line < lineCount else { return 0..<0 }
        let cells = line(at: position.line)
        guard !cells.isEmpty else { return 0..<0 }
        let index = min(max(0, position.column), cells.count - 1)
        func kind(_ column: Int) -> Int {
            let c = cells[column].width == .filler && column > 0 ? cells[column - 1].character : cells[column].character
            return c.isWhitespace ? 0 : Self.wordDelimiters.contains(c) ? 1 : 2
        }
        let wanted = kind(index)
        if wanted == 1 { return index..<index + 1 }
        var low = index, high = index + 1
        while low > 0, kind(low - 1) == wanted { low -= 1 }
        while high < cells.count, kind(high) == wanted { high += 1 }
        return low..<high
    }

    private static let wordDelimiters = Set("()[]{}<>\"'`,;|")

    /// The lines that make up the line at `index` once wrapping is undone.
    public func logicalLine(containing index: Int) -> ClosedRange<Int> {
        guard index >= 0, index < lineCount else { return index...index }
        var first = index, last = index
        while first > 0, line(at: first - 1).last?.wraps == true { first -= 1 }
        while last < lineCount - 1, line(at: last).last?.wraps == true { last += 1 }
        return first...last
    }

    /// The link under a position: an OSC 8 hyperlink, else a URL or path found in the text.
    /// Text links may run across wrapped lines.
    public func link(at position: TerminalPosition) -> TerminalLink? {
        guard position.line >= 0, position.line < lineCount else { return nil }
        let rows = logicalLine(containing: position.line)
        var cells: [TerminalCell] = []
        var starts: [Int] = []
        for index in rows {
            starts.append(cells.count)
            cells += line(at: index)
        }
        let offset = starts[position.line - rows.lowerBound] + position.column
        guard cells.indices.contains(offset) else { return nil }
        func place(_ offset: Int, isEnd: Bool = false) -> TerminalPosition {
            var row = starts.count - 1
            while row > 0, starts[row] > offset { row -= 1 }
            // The end of a link that fills a line is the end of that line, not the next one's start.
            if isEnd, row > 0, starts[row] == offset { row -= 1 }
            return TerminalPosition(line: rows.lowerBound + row, column: offset - starts[row])
        }

        let id = cells[offset].style.hyperlink
        if id > 0, hyperlinks.indices.contains(Int(id) - 1) {
            var low = offset, high = offset + 1
            while low > 0, cells[low - 1].style.hyperlink == id { low -= 1 }
            while high < cells.count, cells[high].style.hyperlink == id { high += 1 }
            return TerminalLink(target: .url(hyperlinks[Int(id) - 1]), start: place(low), end: place(high, isEnd: true))
        }

        // The detector counts characters, which differ from cells where wide ones stand.
        // Emoji become a sign that cannot join its neighbour into one character.
        let columns = cells.indices.filter { cells[$0].width != .filler }
        let text = String(columns.map { column -> Character in
            let character = cells[column].character
            return character.unicodeScalars.contains(where: \.properties.isEmojiPresentation) ? "\u{FFFD}" : character
        })
        for found in TerminalLinkDetector.links(in: text) where columns.indices.contains(found.range.upperBound - 1) {
            let start = columns[found.range.lowerBound], last = columns[found.range.upperBound - 1]
            let end = last + (cells[last].width == .wide ? 2 : 1)
            guard (start..<end).contains(offset) else { continue }
            return TerminalLink(target: found.target, start: place(start), end: place(end, isEnd: true))
        }
        return nil
    }

    /// Turns an index into a line number that does not change as old lines are trimmed.
    public func absoluteLine(_ index: Int) -> Int { index + droppedLines }
    /// The index of an absolute line number; negative once the line was trimmed.
    public func lineIndex(_ absolute: Int) -> Int { absolute - droppedLines }
}

/// Finds URLs and file paths in a line of output.
public enum TerminalLinkDetector {
    /// Links in `text`, as character offsets.
    public static func links(in text: String) -> [(range: Range<Int>, target: TerminalLinkTarget)] {
        let characters = Array(text)
        var result: [(range: Range<Int>, target: TerminalLinkTarget)] = []
        func offset(_ index: String.Index) -> Int { text.distance(from: text.startIndex, to: index) }
        func overlaps(_ range: Range<Int>) -> Bool { result.contains { $0.range.overlaps(range) } }

        for match in text.matches(of: urlPattern) {
            var range = offset(match.range.lowerBound)..<offset(match.range.upperBound)
            range = trimURL(characters, range)
            guard range.count > 8 else { continue }
            result.append((range, .url(String(characters[range]))))
        }

        // Absolute Windows paths may hold spaces, so they are taken only when a line number follows.
        for pattern in [windowsPathWithLine, pathPattern] {
            for match in text.matches(of: pattern) {
                var range = offset(match.range.lowerBound)..<offset(match.range.upperBound)
                if range.lowerBound > 0, isPathCharacter(characters[range.lowerBound - 1]) { continue }
                while let last = characters[range].last, ".:".contains(last) { range = range.lowerBound..<range.upperBound - 1 }
                guard !overlaps(range), let target = fileTarget(String(characters[range])) else { continue }
                result.append((range, target))
            }
        }
        return result.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    // `try!`: the patterns are constants and are covered by tests.
    nonisolated(unsafe) private static let urlPattern = try! Regex(#"(?:https?|file|ftp)://[^\s<>"'`]+"#)
    nonisolated(unsafe) private static let windowsPathWithLine =
        try! Regex(#"[A-Za-z]:[\\/][^:*?"<>|\r\n]*?\.[A-Za-z0-9]+(?::\d+(?::\d+)?|\(\d+(?:,\d+)?\))"#)
    nonisolated(unsafe) private static let pathPattern =
        try! Regex(#"(?:[A-Za-z]:)?(?:[\w.~-]*[\\/])*[\w.-]+\.[A-Za-z][A-Za-z0-9]{0,9}(?::\d+(?::\d+)?|\(\d+(?:,\d+)?\))?"#)

    private static func isPathCharacter(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || "_.-~/\\:".contains(c)
    }

    /// Drops punctuation that ends a sentence rather than the URL, and closing brackets
    /// that were not opened inside it.
    private static func trimURL(_ characters: [Character], _ range: Range<Int>) -> Range<Int> {
        var end = range.upperBound
        while end > range.lowerBound {
            let last = characters[end - 1]
            if ".,;:!?".contains(last) { end -= 1; continue }
            let pairs: [Character: Character] = [")": "(", "]": "[", "}": "{"]
            if let open = pairs[last] {
                let inside = characters[range.lowerBound..<end - 1]
                if inside.filter({ $0 == open }).count < inside.filter({ $0 == last }).count + 1 { end -= 1; continue }
            }
            break
        }
        return range.lowerBound..<end
    }

    /// A file target when the text names a folder or a line; a lone "name.ext" is too often
    /// something else (a version, a domain, a type name).
    private static func fileTarget(_ text: String) -> TerminalLinkTarget? {
        var path = text, location: (line: Int, column: Int)?, hasColumn = false
        if path.hasSuffix(")"), let open = path.lastIndex(of: "(") {
            let numbers = path[path.index(after: open)..<path.index(before: path.endIndex)]
            hasColumn = numbers.contains(",")
            location = LineEditing.parseLocation(numbers.replacingOccurrences(of: ",", with: ":"))
            path = String(path[..<open])
        } else {
            // "file:12:5" or "file:12"; the colon of a drive letter is not a location.
            let parts = path.split(separator: ":", omittingEmptySubsequences: false)
            var numbers: [Substring] = []
            for part in parts.reversed() where numbers.count < 2 {
                guard Int(part) != nil else { break }
                numbers.insert(part, at: 0)
            }
            if !numbers.isEmpty, numbers.count < parts.count {
                hasColumn = numbers.count == 2
                location = LineEditing.parseLocation(numbers.joined(separator: ":"))
                path = parts.dropLast(numbers.count).joined(separator: ":")
            }
        }
        guard location != nil || path.contains("/") || path.contains("\\") else { return nil }
        guard !path.hasPrefix("//") else { return nil }
        return .file(path: path, line: location?.line, column: hasColumn ? location?.column : nil)
    }
}

/// Where the search text was found in the output, in absolute lines.
public struct TerminalMatch: Equatable, Sendable {
    public var start: TerminalPosition
    public var end: TerminalPosition
}

extension TerminalScreen {
    /// Every place `query` appears, ignoring case, line by line.
    public func matches(of query: String, limit: Int = 10_000) -> [TerminalMatch] {
        let needle = Array(query.lowercased())
        guard !needle.isEmpty else { return [] }
        var result: [TerminalMatch] = []
        for index in 0..<lineCount {
            let (characters, columns) = TerminalScreen.characters(of: line(at: index))
            guard characters.count >= needle.count else { continue }
            let text = characters.map { $0.isUppercase ? $0.lowercased().first ?? $0 : $0 }
            var column = 0
            while column + needle.count <= text.count {
                if Array(text[column..<column + needle.count]) == needle {
                    let line = absoluteLine(index)
                    result.append(TerminalMatch(start: TerminalPosition(line: line, column: columns[column]),
                                                end: TerminalPosition(line: line, column: columns[column + needle.count])))
                    if result.count >= limit { return result }
                    column += needle.count
                } else {
                    column += 1
                }
            }
        }
        return result
    }
}
