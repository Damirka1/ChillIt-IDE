import Foundation

/// Pure calculation of vertical indent-guide column positions and active-block highlight range.
/// Mirrors `CodeEditorWidget.indentGuideColumns` / `activeIndentGuide` so the rules stay
/// deterministic and unit-tested in `ChillItCore`.
public enum IndentGuides {
    public struct ActiveBlock: Equatable, Sendable {
        public let column: Int
        public let lines: Range<Int>

        public init(column: Int, lines: Range<Int>) {
            self.column = column
            self.lines = lines
        }
    }

    /// Returns columns (`0, step, 2*step, ...` strictly `< effectiveIndent`) where vertical
    /// indent guides should be rendered for `lines[index]`, never touching the first text glyph.
    public static func columns(forLineAt index: Int, in lines: [String], step: Int) -> [Int] {
        guard step > 0, lines.indices.contains(index) else { return [] }
        let spaces = effectiveIndentSpaces(forLineAt: index, in: lines, step: step)
        guard spaces > 0 else { return [] }
        let count = min(12, (spaces - 1) / step + 1)
        return (0..<count).map { $0 * step }
    }

    /// Returns the active indent guide `(column, lines)` enclosing `cursorLine`.
    public static func activeBlock(cursorLine: Int, in lines: [String], step: Int) -> ActiveBlock? {
        guard step > 0, lines.indices.contains(cursorLine) else { return nil }
        let curSpaces = effectiveIndentSpaces(forLineAt: cursorLine, in: lines, step: step)
        let nextSpaces = cursorLine + 1 < lines.count
            ? effectiveIndentSpaces(forLineAt: cursorLine + 1, in: lines, step: step)
            : 0
        let targetCol: Int
        let seedLine: Int
        if nextSpaces >= curSpaces + step {
            targetCol = (curSpaces / step) * step
            seedLine = cursorLine + 1
        } else if curSpaces >= step {
            targetCol = ((curSpaces - 1) / step) * step
            seedLine = cursorLine
        } else {
            return nil
        }
        let minSpaces = targetCol + 1
        var lo = seedLine
        while lo > 0 && effectiveIndentSpaces(forLineAt: lo - 1, in: lines, step: step) >= minSpaces {
            lo -= 1
        }
        var hi = seedLine
        while hi + 1 < lines.count && effectiveIndentSpaces(forLineAt: hi + 1, in: lines, step: step) >= minSpaces {
            hi += 1
        }
        return ActiveBlock(column: targetCol, lines: lo..<(hi + 1))
    }

    static func leadingSpaces(_ line: String, step: Int) -> (spaces: Int, isBlank: Bool) {
        var count = 0
        for ch in line {
            if ch == " " { count += 1 }
            else if ch == "\t" { count = ((count / step) + 1) * step }
            else { return (count, false) }
        }
        return (count, true)
    }

    static func effectiveIndentSpaces(forLineAt index: Int, in lines: [String], step: Int) -> Int {
        let cur = leadingSpaces(lines[index], step: step)
        if !cur.isBlank { return cur.spaces }
        var prevSpaces = 0
        var i = index - 1
        while i >= 0 {
            let probe = leadingSpaces(lines[i], step: step)
            if !probe.isBlank { prevSpaces = probe.spaces; break }
            i -= 1
        }
        var nextSpaces = 0
        var j = index + 1
        while j < lines.count {
            let probe = leadingSpaces(lines[j], step: step)
            if !probe.isBlank { nextSpaces = probe.spaces; break }
            j += 1
        }
        guard prevSpaces > 0 && nextSpaces > 0 else { return 0 }
        return max(prevSpaces, nextSpaces)
    }
}
